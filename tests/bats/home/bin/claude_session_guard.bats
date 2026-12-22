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
  CONFIG="${HOME}/.config/chezmoi/chezmoi.toml"
  render_guard "${FAKE_HOME}/.local/share/chezmoi"
}

# Renders the guard for a live source (chezmoi's working tree) at $1, with
# the fake home as chezmoi's home.
render_guard() {
  HOME="${FAKE_HOME}" chezmoi_execute_template --config "${CONFIG}" --source="${REPO_ROOT}/home" \
    --working-tree="$1" <"${REPO_ROOT}/home/bin/executable_claude-session-guard.tmpl" >"${GUARD}" || return 1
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
# sandbox, so agents may read it but only change it through a worktree.
@test "GIVEN a session in the live chezmoi source EXPECT read-only tools and EnterWorktree only" {
  source_dir="${FAKE_HOME}/.local/share/chezmoi"
  mkdir -p "${source_dir}/.git" "${source_dir}/home"
  for tool in Read Grep Glob EnterWorktree AskUserQuestion; do
    run decide "${source_dir}" "${tool}"
    [ "${output}" = "allow" ]
  done
  for tool in Bash Edit Write NotebookEdit mcp__fs__write_file; do
    run decide "${source_dir}" "${tool}"
    [ "${output}" = "deny" ]
    run decide "${source_dir}/home" "${tool}"
    [ "${output}" = "deny" ]
  done
}

@test "GIVEN a worktree inside the chezmoi source EXPECT tools run" {
  worktree="${FAKE_HOME}/.local/share/chezmoi/.claude/worktrees/fix"
  mkdir -p "${FAKE_HOME}/.local/share/chezmoi/.git" "${worktree}/home"
  printf 'gitdir: %s\n' "${FAKE_HOME}/.local/share/chezmoi/.git/worktrees/fix" >"${worktree}/.git"
  run decide "${worktree}/home" Bash
  [ "${output}" = "allow" ]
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
