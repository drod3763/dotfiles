#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# Claude's file tools and sandbox open the folder a session starts in. Started
# in ~ (or a folder in ~ that isn't a project), that's all of ~, so the guard
# refuses every tool call there. Projects and the chezmoi source work normally.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  GUARD="${BATS_TEST_TMPDIR}/claude-session-guard"
  FAKE_HOME="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)/home"
  mkdir -p "${FAKE_HOME}/Projects/app" "${FAKE_HOME}/.local/share/chezmoi" "${FAKE_HOME}/Documents/notes" "${FAKE_HOME}/.config"
  # A minimal config: the real one names hooks in the real home.
  CONFIG="${BATS_TEST_TMPDIR}/config.toml"
  printf '[data]\npersonal = true\n' >"${CONFIG}"
  render_guard "${FAKE_HOME}/.local/share/chezmoi"
}

# Renders the guard as real chezmoi would for a live source whose working tree
# is $1 and source dir $2 (default $1/home), with the fake home as chezmoi's
# home. The source dir gets a copy of the templates and data the guard needs.
render_guard() {
  local tree="$1" source_dir="${2:-$1/home}"
  if [[ ! -d "${source_dir}/.chezmoitemplates" ]]; then
    mkdir -p "${source_dir}"
    cp -R "${REPO_ROOT}/home/.chezmoitemplates" "${REPO_ROOT}/home/.chezmoidata" "${source_dir}/"
  fi
  HOME="${FAKE_HOME}" CHEZMOI_SOURCE_CHECK=on chezmoi_execute_template --config "${CONFIG}" \
    --source="${source_dir}" --working-tree="${tree}" \
    <"${REPO_ROOT}/home/bin/executable_claude-session-guard.tmpl" >"${GUARD}" || return 1
  chmod +x "${GUARD}"
}

# Prints "deny" or "allow" for a call to tool $2 (default Bash) from a session in $1.
decide() {
  jq -n --arg cwd "$1" --arg tool "${2:-Bash}" '{cwd: $cwd, tool_name: $tool, tool_input: {}, hook_event_name: "PreToolUse"}' \
    | HOME="${FAKE_HOME}" "${GUARD}" >"${BATS_TEST_TMPDIR}/decision.json" || return 1
  # No output means the hook doesn't object.
  if [[ -s "${BATS_TEST_TMPDIR}/decision.json" ]]; then
    jq -r '.hookSpecificOutput.permissionDecision' "${BATS_TEST_TMPDIR}/decision.json"
  else
    echo allow
  fi
}

@test "GIVEN a session in a project or ~/Projects EXPECT tools run" {
  for dir in "${FAKE_HOME}/Projects/app" "${FAKE_HOME}/Projects"; do
    run decide "${dir}"
    [ "${output}" = "allow" ]
  done
}

@test "GIVEN a session in ~, above it, or elsewhere in ~ EXPECT tools are refused" {
  for dir in "${FAKE_HOME}" "$(dirname "${FAKE_HOME}")" / "${FAKE_HOME}/Documents/notes" "${FAKE_HOME}/.config"; do
    run decide "${dir}"
    [ "${output}" = "deny" ]
  done
}

@test "GIVEN a session outside ~ EXPECT tools run" {
  mkdir -p "${BATS_TEST_TMPDIR}/elsewhere"
  run decide "${BATS_TEST_TMPDIR}/elsewhere"
  [ "${output}" = "allow" ]
}

@test "GIVEN a symlink in a project pointing at ~ EXPECT a session there is refused" {
  ln -s "${FAKE_HOME}" "${FAKE_HOME}/Projects/home-link"
  run decide "${FAKE_HOME}/Projects/home-link"
  [ "${output}" = "deny" ]
}

@test "GIVEN another spelling of ~ EXPECT the same decision" {
  if [[ $(uname) != Darwin ]]; then
    skip "macOS only"
  fi
  run decide "${FAKE_HOME}/PROJECTS/app"
  [ "${output}" = "allow" ]
  run decide "/System/Volumes/Data${FAKE_HOME}"
  [ "${output}" = "deny" ]
}

# Real chezmoi runs the live source's scripts and templates outside any
# sandbox, so agents may only read it. They change dotfiles in their own clone.
@test "GIVEN a session in the live chezmoi source EXPECT read-only tools only" {
  source_dir="${FAKE_HOME}/.local/share/chezmoi"
  mkdir -p "${source_dir}/.git" "${source_dir}/home"
  for tool in Read Grep Glob AskUserQuestion ExitPlanMode; do
    run decide "${source_dir}" "${tool}"
    [ "${output}" = "allow" ]
  done
  for tool in Bash Edit Write NotebookEdit EnterWorktree mcp__fs__write_file; do
    run decide "${source_dir}" "${tool}"
    [ "${output}" = "deny" ]
    run decide "${source_dir}/home" "${tool}"
    [ "${output}" = "deny" ]
  done
}

@test "GIVEN a denied tool in the live chezmoi source EXPECT the reason points to the agents' clone" {
  mkdir -p "${FAKE_HOME}/.local/share/chezmoi/.git"
  run decide "${FAKE_HOME}/.local/share/chezmoi" Bash
  [ "${output}" = "deny" ]
  run jq -r '.hookSpecificOutput.permissionDecisionReason' "${BATS_TEST_TMPDIR}/decision.json"
  [[ ${output} == *"clone at ${FAKE_HOME}/Projects/dotfiles"* ]] || false
  [[ ${output} != *EnterWorktree* ]] || false
}

# Setup never creates the agents' clone, so until someone does, the denial has
# to say how. Once it exists, the reason just points at it.
@test "GIVEN no agents' clone yet EXPECT the denial in the live source says how to clone it" {
  source_dir="${FAKE_HOME}/.local/share/chezmoi"
  mkdir -p "${source_dir}/.git"
  run decide "${source_dir}" Bash
  [ "${output}" = "deny" ]
  run jq -r '.hookSpecificOutput.permissionDecisionReason' "${BATS_TEST_TMPDIR}/decision.json"
  [[ ${output} == *"git clone "* ]] || false

  mkdir -p "${FAKE_HOME}/Projects/dotfiles"
  run decide "${source_dir}" Bash
  [ "${output}" = "deny" ]
  run jq -r '.hookSpecificOutput.permissionDecisionReason' "${BATS_TEST_TMPDIR}/decision.json"
  [[ ${output} == *"clone at ${FAKE_HOME}/Projects/dotfiles"* ]] || false
  [[ ${output} != *"git clone"* ]] || false
}

# The command is pasted into a shell as printed, so it has to survive a shell
# parse with spaces in both paths (the macOS source always has one) and carry
# no trailing punctuation that would become part of the clone path.
@test "GIVEN no agents' clone and paths with spaces EXPECT the printed clone command pastes as is" {
  FAKE_HOME="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)/my home"
  source_dir="${FAKE_HOME}/Library/Application Support/chezmoi"
  mkdir -p "${FAKE_HOME}/Projects" "${source_dir}/.git"
  render_guard "${source_dir}"
  run decide "${source_dir}" Bash
  [ "${output}" = "deny" ]
  cmd="$(jq -r '.hookSpecificOutput.permissionDecisionReason' "${BATS_TEST_TMPDIR}/decision.json" | tail -n 1)"
  [[ ${cmd} == "git clone "* ]] || { echo "last line isn't the command: ${cmd}"; false; }

  # A stub git records each call's arguments, one per line, then the command
  # runs through bash exactly as pasted.
  args="${BATS_TEST_TMPDIR}/git-args"
  ARGS="${args}" run bash -c 'git() { printf "%s\n" "$@" >>"${ARGS}"; [[ $1 != -C ]] || echo https://example.invalid/dotfiles.git; }; eval "$1"' _ "${cmd}"
  [ "${status}" -eq 0 ]
  printf '%s\n' -C "${source_dir}" remote get-url origin \
    clone https://example.invalid/dotfiles.git "${FAKE_HOME}/Projects/dotfiles" >"${BATS_TEST_TMPDIR}/expected-args"
  run diff "${BATS_TEST_TMPDIR}/expected-args" "${args}"
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
}

# A folder in the source whose .git is a file looks like a linked worktree,
# but so does a stale marker or a nested checkout, so it gets no exception.
@test "GIVEN a worktree, stale .git file or nested repo inside the chezmoi source EXPECT tools are refused" {
  source_dir="${FAKE_HOME}/.local/share/chezmoi"
  worktree="${source_dir}/.claude/worktrees/fix"
  nested="${source_dir}/vendor/repo"
  mkdir -p "${source_dir}/.git" "${worktree}/home" "${nested}/.git"
  printf 'gitdir: %s\n' "${source_dir}/.git/worktrees/fix" >"${worktree}/.git"
  for dir in "${worktree}" "${worktree}/home" "${nested}"; do
    run decide "${dir}" Bash
    [ "${output}" = "deny" ]
    run decide "${dir}" Read
    [ "${output}" = "allow" ]
  done
}

@test "GIVEN the live chezmoi source spelled in other case EXPECT read-only tools still run" {
  if [[ $(uname) != Darwin ]]; then
    skip "macOS only"
  fi
  mkdir -p "${FAKE_HOME}/.local/share/chezmoi/.git"
  run decide "${FAKE_HOME}/.LOCAL/share/ChezMoi" Read
  [ "${output}" = "allow" ]
  run decide "${FAKE_HOME}/.LOCAL/share/ChezMoi" Bash
  [ "${output}" = "deny" ]
}

# Only the standard source locations render; anywhere else could sit inside a
# folder agents can write, or hold secrets.
@test "GIVEN a live source outside the standard locations EXPECT the guard doesn't render" {
  dev="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)/Dev"
  for tree in "${FAKE_HOME}/Projects/chezmoi" "${dev}/dotfiles" "${FAKE_HOME}/.config/chezmoi"; do
    mkdir -p "${tree}"
    run --separate-stderr render_guard "${tree}"
    [ "${status}" -ne 0 ] || { echo "rendered for ${tree}"; false; }
  done
}

@test "GIVEN the macOS location for the live source EXPECT it's read-only there" {
  source_dir="${FAKE_HOME}/Library/Application Support/chezmoi"
  mkdir -p "${source_dir}/.git"
  render_guard "${source_dir}"
  run decide "${source_dir}" Bash
  [ "${output}" = "deny" ]
  run decide "${source_dir}" Read
  [ "${output}" = "allow" ]
}

@test "GIVEN the standard source path, or a folder above it, is a symlink EXPECT nothing renders" {
  for link in .local/share/chezmoi .local/share; do
    target="${FAKE_HOME}/Projects/linked-${link//\//-}"
    rm -rf "${FAKE_HOME}/.local"
    mkdir -p "${target}/chezmoi" "$(dirname "${FAKE_HOME}/${link}")"
    ln -s "${target}" "${FAKE_HOME}/${link}"
    run --separate-stderr render_guard "${FAKE_HOME}/.local/share/chezmoi"
    [ "${status}" -ne 0 ] || { echo "rendered with ${link} a symlink"; false; }
    [[ ${stderr} == *symlink* ]] || false
  done
}

@test "GIVEN the source dir isn't a real folder inside the working tree EXPECT nothing renders" {
  tree="${FAKE_HOME}/.local/share/chezmoi"
  # The working tree's home/ linked into a project.
  rm -rf "${tree}/home"
  mkdir -p "${FAKE_HOME}/Projects/linked-home"
  ln -s "${FAKE_HOME}/Projects/linked-home" "${tree}/home"
  run --separate-stderr render_guard "${tree}"
  [ "${status}" -ne 0 ] || { echo "rendered with home/ a symlink"; false; }
  # A source dir configured apart from the working tree.
  rm -f "${tree}/home"
  run --separate-stderr render_guard "${tree}" "${FAKE_HOME}/Projects/src/home"
  [ "${status}" -ne 0 ] || { echo "rendered with the source outside the working tree"; false; }
}

@test "GIVEN HOME changed after the guard rendered EXPECT the real home is still protected" {
  other="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)/other-home"
  mkdir -p "${other}"
  for dir in "${FAKE_HOME}" "${FAKE_HOME}/.config"; do
    run bash -c 'jq -n --arg cwd "$1" '"'"'{cwd: $cwd, tool_name: "Bash", tool_input: {}}'"'"' | HOME="$2" "$3"' _ "${dir}" "${other}" "${GUARD}"
    [[ ${output} == *'"deny"'* ]] || { echo "allowed ${dir} with HOME=${other}"; false; }
  done
}

@test "GIVEN ~/Projects is a symlink EXPECT nothing renders, and a guard rendered before it refuses tools" {
  # Rendered while ~/Projects was a real folder, then swapped for a link.
  mv "${FAKE_HOME}/Projects" "${FAKE_HOME}/Projects.real"
  ln -s "${FAKE_HOME}" "${FAKE_HOME}/Projects"
  run decide "$(cd "${BATS_TEST_TMPDIR}" && pwd -P)" Bash
  [ "${output}" = "deny" ]
  run --separate-stderr render_guard "${FAKE_HOME}/.local/share/chezmoi"
  [ "${status}" -ne 0 ] || { echo "rendered with ~/Projects a symlink"; false; }
  [[ ${stderr} == *symlink* ]] || false
}

# chezmoi runs its hooks outside any sandbox. The only hook allowed is the one
# .chezmoi.toml.tmpl writes: bash running the source's own pre-read script.
hook_config() {
  printf '[data]\npersonal = true\n[hooks.read-source-state.pre]\n%b\n' "$1" >"${BATS_TEST_TMPDIR}/hook-config.toml"
  printf '%s' "${BATS_TEST_TMPDIR}/hook-config.toml"
}

@test "GIVEN the managed hook EXPECT it renders" {
  tree="${FAKE_HOME}/.local/share/chezmoi"
  mkdir -p "${tree}/scripts/hooks"
  : >"${tree}/scripts/hooks/read-source-state-pre.sh"
  for mode in account service; do
    CONFIG="$(hook_config "command = \"bash\"\nargs = [\"${tree}/scripts/hooks/read-source-state-pre.sh\", \"${mode}\"]")" render_guard "${tree}"
  done
}

@test "GIVEN any other hook EXPECT nothing renders" {
  tree="${FAKE_HOME}/.local/share/chezmoi"
  script="${tree}/scripts/hooks/read-source-state-pre.sh"
  mkdir -p "${tree}/scripts/hooks" "${FAKE_HOME}/Projects/hooks"
  : >"${script}"
  printf '#!/bin/sh\n' >"${FAKE_HOME}/Projects/hooks/pre.sh"
  chmod +x "${FAKE_HOME}/Projects/hooks/pre.sh"
  for hook in \
    "command = \"bash\"\nargs = [\"-c\", \"true ${FAKE_HOME}/Projects/hooks/pre.sh\"]" \
    "command = \"/usr/bin/true\"" \
    "command = \"${FAKE_HOME}/Projects/hooks/pre.sh\"" \
    "command = \"bash\"\nargs = [\"${FAKE_HOME}/Projects/hooks/pre.sh\", \"account\"]" \
    "command = \"bash\"\nargs = [\"${tree}/scripts/hooks/../../../../../Projects/hooks/pre.sh\", \"account\"]" \
    "command = \"bash\"\nargs = [\"${script}\", \"account\", \"extra\"]" \
    "command = \"bash\"\nargs = [\"${script}\", \"/tmp\"]" \
    "command = \"sh\"\nargs = [\"${script}\", \"account\"]"; do
    CONFIG="$(hook_config "${hook}")" run --separate-stderr render_guard "${tree}"
    [ "${status}" -ne 0 ] || { echo "rendered with: ${hook}"; false; }
    [[ ${stderr} == *hook* ]] || { echo "failed for another reason: ${stderr}"; false; }
  done
}

@test "GIVEN the managed hook's script reached through a symlink EXPECT nothing renders" {
  tree="${FAKE_HOME}/.local/share/chezmoi"
  mkdir -p "${FAKE_HOME}/Projects/hooks" "${tree}/scripts"
  : >"${FAKE_HOME}/Projects/hooks/read-source-state-pre.sh"
  ln -s "${FAKE_HOME}/Projects/hooks" "${tree}/scripts/hooks"
  CONFIG="$(hook_config "command = \"bash\"\nargs = [\"${tree}/scripts/hooks/read-source-state-pre.sh\", \"account\"]")" run --separate-stderr render_guard "${tree}"
  [ "${status}" -ne 0 ] || { echo "rendered with scripts/hooks a symlink"; false; }
  [[ ${stderr} == *symlink* ]] || false
}

# Prints "deny" or "allow" for tool $2 writing $3 from a session in $1.
decide_write() {
  jq -n --arg cwd "$1" --arg tool "$2" --arg path "$3" \
    --arg transcript "${FAKE_HOME}/.config/claude/projects/here/s1.jsonl" \
    '{cwd: $cwd, tool_name: $tool, tool_input: {file_path: $path, notebook_path: $path},
      hook_event_name: "PreToolUse", session_id: "s1", transcript_path: $transcript}' \
    | "${GUARD}" >"${BATS_TEST_TMPDIR}/decision.json" || return 1
  if [[ -s "${BATS_TEST_TMPDIR}/decision.json" ]]; then
    jq -r '.hookSpecificOutput.permissionDecision' "${BATS_TEST_TMPDIR}/decision.json"
  else
    echo allow
  fi
}

# Claude's own write block would remove EnterWorktree, so the guard limits
# file-tool writes in ~ to the work folders and Claude's plans and memory.
@test "GIVEN a project session EXPECT file tools write only in the work folders, plans and this project's memory" {
  app="${FAKE_HOME}/Projects/app"
  mkdir -p "${FAKE_HOME}/.config/claude/plans" "${FAKE_HOME}/.config/claude/projects/here/memory" "${FAKE_HOME}/.ssh"
  for tool in Write Edit NotebookEdit; do
    run decide_write "${app}" "${tool}" "${app}/main.go"
    [ "${output}" = "allow" ]
    run decide_write "${app}" "${tool}" "${FAKE_HOME}/Projects/other/x"
    [ "${output}" = "allow" ]
    run decide_write "${app}" "${tool}" "${FAKE_HOME}/.zshenv"
    [ "${output}" = "deny" ]
    run decide_write "${app}" "${tool}" "${FAKE_HOME}/bin/claude-session-guard"
    [ "${output}" = "deny" ]
    run decide_write "${app}" "${tool}" "${FAKE_HOME}/.config/claude/projects/other/memory/x.md"
    [ "${output}" = "deny" ]
  done
  run decide_write "${app}" Write "${FAKE_HOME}/.config/claude/plans/plan.md"
  [ "${output}" = "allow" ]
  run decide_write "${app}" Write "${FAKE_HOME}/.config/claude/projects/here/memory/note.md"
  [ "${output}" = "allow" ]
  run decide_write "${app}" Write "/tmp/outside-home"
  [ "${output}" = "allow" ]
  ln -s "${FAKE_HOME}/.ssh" "${app}/keys"
  run decide_write "${app}" Write "${app}/keys/authorized_keys"
  [ "${output}" = "deny" ]
}

@test "GIVEN a linked worktree inside the source EXPECT file tools write nothing there" {
  source_dir="${FAKE_HOME}/.local/share/chezmoi"
  worktree="${source_dir}/.claude/worktrees/fix"
  mkdir -p "${source_dir}/.git" "${worktree}/home"
  printf 'gitdir: %s\n' "${source_dir}/.git/worktrees/fix" >"${worktree}/.git"
  run decide_write "${worktree}" Edit "${worktree}/home/dot_zshrc"
  [ "${output}" = "deny" ]
  run decide_write "${worktree}" Edit "${source_dir}/home/dot_zshrc"
  [ "${output}" = "deny" ]
}
