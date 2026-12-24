#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# The `agent` launcher (shell_manifest/tool/agent-launcher.toml) starts Claude
# inside nono. These tests run it in dry-run mode, which prints the overlay
# profile and the nono command line instead of running them.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TMP="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)"
  FAKE_HOME="${TMP}/home"
  APP="${FAKE_HOME}/Projects/app"
  mkdir -p "${APP}/sub" "${FAKE_HOME}/Desktop" "${FAKE_HOME}/bin" "${FAKE_HOME}/.config/nono/hooks" "${FAKE_HOME}/.config/nono/profiles" "${TMP}/bin"
  git -C "${APP}" init -q
  # The launcher extends the installed claude-agent profile and refuses to
  # start without it.
  printf '{}\n' >"${FAKE_HOME}/.config/nono/profiles/claude-agent.json"
  # A machine that applied an earlier version may still have these. The
  # launcher must not wire either into the session.
  printf '#!/bin/sh\n' >"${FAKE_HOME}/bin/mise-trust-worktrees"
  printf '#!/bin/sh\n' >"${FAKE_HOME}/.config/nono/hooks/mise-trust-worktrees-before.sh"
  chmod +x "${FAKE_HOME}/bin/mise-trust-worktrees" "${FAKE_HOME}/.config/nono/hooks/mise-trust-worktrees-before.sh"
  # The manifest entry renders only where nono is installed.
  printf '#!/bin/sh\nexit 0\n' >"${TMP}/bin/nono"
  chmod +x "${TMP}/bin/nono"
  CONFIG="${TMP}/config.toml"
  printf '[data]\npersonal = true\nshell = "zsh"\n' >"${CONFIG}"
  FUNCTIONS="${TMP}/functions.zsh"
  PATH="${TMP}/bin:${PATH}" chezmoi_execute_template --config "${CONFIG}" --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/.chezmoitemplates/functions.tmpl" >"${FUNCTIONS}"
}

# Runs `agent "$@"` in dry-run mode from folder $1, with the fake home.
agent_in() {
  local dir="$1"
  shift
  (cd "${dir}" && HOME="${FAKE_HOME}" AGENT_DRY_RUN=1 AGENT_CHEZMOI_SOURCE="${SOURCE:-${FAKE_HOME}/.local/share/chezmoi}" \
    XDG_STATE_HOME="${FAKE_HOME}/Library/Logs" XDG_RUNTIME_DIR="" \
    zsh -f -c 'source "$1"; shift; agent "$@"' agent "${FUNCTIONS}" "$@")
}

# The overlay JSON from a dry run's output.
overlay() {
  sed -n '/^# overlay /,/^# environment /{/^# /d;p;}' <<<"$1"
}

@test "GIVEN the manifest EXPECT agent, its alias and the live source export render" {
  grep -q '^agent() {' "${FUNCTIONS}"
  PATH="${TMP}/bin:${PATH}" run chezmoi_execute_template --config "${CONFIG}" --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/.chezmoitemplates/aliases.tmpl"
  [[ ${output} == *"alias claude='agent claude'"* ]]
  PATH="${TMP}/bin:${PATH}" run chezmoi_execute_template --config "${CONFIG}" --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/.chezmoitemplates/exports.tmpl"
  [[ ${output} == *'export AGENT_CHEZMOI_SOURCE='* ]]
}

# nono is installed on every Mac, but chezmoi renders the claude-agent profile
# only on personal Macs in 1Password account mode. Elsewhere `claude` must stay
# the real binary.
@test "GIVEN a work Mac EXPECT neither agent nor its alias render" {
  printf '[data]\npersonal = false\nshell = "zsh"\n' >"${CONFIG}"
  PATH="${TMP}/bin:${PATH}" run chezmoi_execute_template --config "${CONFIG}" --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/.chezmoitemplates/functions.tmpl"
  [ "${status}" -eq 0 ]
  [[ ${output} != *"agent() {"* ]]
  PATH="${TMP}/bin:${PATH}" run chezmoi_execute_template --config "${CONFIG}" --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/.chezmoitemplates/aliases.tmpl"
  [ "${status}" -eq 0 ]
  [[ ${output} != *"agent claude"* ]]
}

@test "GIVEN no installed claude-agent profile EXPECT the launcher refuses with guidance" {
  rm -f "${FAKE_HOME}/.config/nono/profiles/claude-agent.json"
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 1 ]
  [[ ${stderr} == *"claude-agent.json isn't installed"* ]]
  [[ ${stderr} == *"command claude"* ]]
  [[ ${output} != *"nono run"* ]]
}

# Reftable keeps every ref and reflog in one shared reftable folder, so the
# per-branch grants and denies can't apply. The launcher refuses it up front.
@test "GIVEN a reftable repository EXPECT the launcher refuses" {
  local rt="${FAKE_HOME}/Projects/rt"
  git init -q --ref-format=reftable "${rt}"
  run --separate-stderr agent_in "${rt}" claude
  [ "${status}" -eq 1 ]
  [[ ${stderr} == *"reftable"* ]]
  [[ ${output} != *"nono run"* ]]
}

@test "GIVEN ~, ~/Desktop or a folder outside ~/Projects EXPECT the launcher refuses" {
  for dir in "${FAKE_HOME}" "${FAKE_HOME}/Desktop" "${TMP}"; do
    run --separate-stderr agent_in "${dir}" claude
    [ "${status}" -eq 1 ]
    [[ ${stderr} == *"refusing to start"* ]]
    [ -z "${output}" ]
  done
}

@test "GIVEN the live chezmoi source EXPECT the launcher refuses" {
  SOURCE="${APP}" run --separate-stderr agent_in "${APP}/sub" claude
  [ "${status}" -eq 1 ]
  [[ ${stderr} == *"live chezmoi source"* ]]
}

@test "GIVEN a folder in ~/Projects outside any git repository EXPECT the launcher refuses" {
  mkdir -p "${FAKE_HOME}/Projects/loose"
  run --separate-stderr agent_in "${FAKE_HOME}/Projects/loose" claude
  [ "${status}" -eq 1 ]
  [[ ${stderr} == *"isn't inside a git repository"* ]]
}

@test "GIVEN an agent other than claude EXPECT the launcher refuses" {
  run --separate-stderr agent_in "${APP}" codex
  [ "${status}" -eq 2 ]
}

# nono grants a link's target, so a symlinked Claude config dir, its lock or
# another folder the profile makes writable would let a session write wherever
# the link points (#142). The launcher checks them, and every folder from ~
# down to them, each time it starts.
@test "GIVEN a symlink where the agent config grants writes EXPECT the launcher refuses" {
  mkdir -p "${TMP}/elsewhere/dir" "${FAKE_HOME}/.config/nono/profiles"
  printf '{"filesystem":{"allow":["$HOME/extra"],"allow_file":["$HOME/extra.lock"]}}\n' \
    >"${FAKE_HOME}/.config/nono/profiles/claude-agent.json"
  local link
  for link in .config/agent-sandbox/claude .config/agent-sandbox/claude.lock .config/agent-sandbox \
    Library/Caches/claude-cli-nodejs extra extra.lock; do
    rm -rf "${FAKE_HOME}/.config/agent-sandbox" "${FAKE_HOME}/Library" "${FAKE_HOME}/extra" "${FAKE_HOME}/extra.lock"
    mkdir -p "${FAKE_HOME}/.config/agent-sandbox/claude" "${FAKE_HOME}/Library/Caches/claude-cli-nodejs" "${FAKE_HOME}/extra"
    rm -rf "${FAKE_HOME:?}/${link}"
    mkdir -p "$(dirname "${FAKE_HOME}/${link}")"
    ln -s "${TMP}/elsewhere/dir" "${FAKE_HOME}/${link}"
    run --separate-stderr agent_in "${APP}" claude
    [ "${status}" -eq 1 ] || { echo "not refused: ${link}"; return 1; }
    [[ ${stderr} == *"${FAKE_HOME}/${link} is a symlink"* ]]
    [[ ${output} != *"nono run"* ]]
  done
  # Real folders and a missing lock are fine.
  rm -rf "${FAKE_HOME}/.config/agent-sandbox" "${FAKE_HOME}/Library" "${FAKE_HOME}/extra" "${FAKE_HOME}/extra.lock"
  mkdir -p "${FAKE_HOME}/.config/agent-sandbox/claude" "${FAKE_HOME}/Library/Caches/claude-cli-nodejs" "${FAKE_HOME}/extra"
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
}

@test "GIVEN a repository EXPECT the nono command line grants its root and runs Claude with nono as the sandbox" {
  run --separate-stderr agent_in "${APP}/sub" claude -p hi
  [ "${status}" -eq 0 ]
  local line
  line="$(grep '^nono run' <<<"${output}")"
  [[ ${line} == "nono run -p "*"/claude-agent-launch.json --trust-proxy-ca --proxy-ca-validity 90 --allow ${APP} --allow-cwd -- ${FAKE_HOME}/bin/agent-session-env claude --settings '{\"sandbox\":{\"enabled\":false}}' -p hi" ]]
  [[ ${output} == *"# environment CLAUDE_CONFIG_DIR=${FAKE_HOME}/.config/agent-sandbox/claude"* ]]
  [[ ${output} == *"# environment PATH=${FAKE_HOME}/.local/shims:"* ]]
}

# Whether a dry run's session could write path $2: under one of its --allow
# grants and not under a deny rule. $1 is the dry run's output.
writable() {
  local out="$1" p="$2" json line grant re q
  json="$(overlay "${out}")"
  line="$(grep '^nono run' <<<"${out}")"
  local -a words
  read -r -a words <<<"${line}"
  local granted=1 i
  for ((i = 0; i < ${#words[@]}; i++)); do
    [[ ${words[i]} == --allow ]] || continue
    grant="${words[i + 1]}"
    [[ ${p} == "${grant}" || ${p} == "${grant}"/* ]] && granted=0
  done
  [[ ${granted} -eq 0 ]] || return 1
  while IFS= read -r re; do
    [[ -n ${re} && ${p} =~ ${re} ]] && return 1
  done < <(jq -r '.unsafe_macos_seatbelt_rules[] | select(startswith("(deny file-write* (regex #\"")) | capture("#\"(?<r>.*)\"\\)\\)$").r' <<<"${json}")
  jq -e --arg p "${p}" '.unsafe_macos_seatbelt_rules | index("(deny file-write* (literal \"\($p)\"))")' <<<"${json}" >/dev/null && return 1
  q="${p}"
  while [[ ${q} == /* ]]; do
    jq -e --arg q "${q}" '.unsafe_macos_seatbelt_rules | index("(deny file-write* (subpath \"\($q)\"))")' <<<"${json}" >/dev/null && return 1
    q="${q%/*}"
  done
  return 0
}

@test "GIVEN a sibling worktree EXPECT the nono command line grants only its share of the git dir" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "${APP}" worktree add -q "${FAKE_HOME}/Projects/app.wt" -b wt
  run --separate-stderr agent_in "${FAKE_HOME}/Projects/app.wt" claude
  [ "${status}" -eq 0 ]
  local line
  line="$(grep '^nono run' <<<"${output}")"
  # Objects, refs and logs are shared; the worktree's HEAD and index live in
  # its own entry. Not the rest of the main checkout's .git.
  [[ ${line} == *" --allow ${FAKE_HOME}/Projects/app.wt --allow ${APP}/.git/objects --allow ${APP}/.git/refs --allow ${APP}/.git/logs --allow ${APP}/.git/worktrees/app.wt --allow-cwd "* ]]
}

# nono grants a link's target, so a symlinked objects, refs or logs folder in
# the shared git dir would open whatever it points at to a sibling session.
@test "GIVEN a sibling worktree whose shared git dir has a symlinked grant EXPECT the launcher refuses" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "${APP}" worktree add -q "${FAKE_HOME}/Projects/app.wt" -b wt
  mkdir -p "${FAKE_HOME}/Projects/other"
  local sub
  for sub in objects refs logs; do
    mv "${APP}/.git/${sub}" "${FAKE_HOME}/Projects/other/${sub}"
    ln -s "${FAKE_HOME}/Projects/other/${sub}" "${APP}/.git/${sub}"
    run --separate-stderr agent_in "${FAKE_HOME}/Projects/app.wt" claude
    rm "${APP}/.git/${sub}"
    mv "${FAKE_HOME}/Projects/other/${sub}" "${APP}/.git/${sub}"
    [ "${status}" -eq 1 ] || { echo "not refused: ${sub}"; return 1; }
    [[ ${stderr} == *"${APP}/.git/${sub} is a symlink"* ]]
    [[ ${output} != *"nono run"* ]]
  done
}

@test "GIVEN a sibling worktree EXPECT the other checkouts' git state is out of reach and its own isn't" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  local main_branch
  main_branch="$(git -C "${APP}" symbolic-ref --short HEAD)"
  git -C "${APP}" worktree add -q "${FAKE_HOME}/Projects/app.wt" -b wt
  git -C "${APP}" worktree add -q "${FAKE_HOME}/Projects/app.other" -b other
  run --separate-stderr agent_in "${FAKE_HOME}/Projects/app.wt" claude
  [ "${status}" -eq 0 ]
  local path
  for path in "${APP}/.git/index" "${APP}/.git/HEAD" "${APP}/.git/ORIG_HEAD" "${APP}/.git/logs/HEAD" \
    "${APP}/.git/rebase-merge/git-rebase-todo" "${APP}/.git/rebase-apply/patch" "${APP}/.git/sequencer/todo" \
    "${APP}/.git/worktrees/app.other/index" "${APP}/.git/worktrees/app.other/HEAD" \
    "${APP}/.git/refs/heads/${main_branch}" "${APP}/.git/refs/heads/other" "${APP}/.git/logs/refs/heads/other" \
    "${APP}/.git/packed-refs" "${APP}/.git/info/exclude" "${APP}/README"; do
    ! writable "${output}" "${path}" || { echo "writable: ${path}"; return 1; }
  done
  # What a commit in app.wt writes.
  for path in "${APP}/.git/worktrees/app.wt/index" "${APP}/.git/worktrees/app.wt/HEAD" \
    "${APP}/.git/refs/heads/wt" "${APP}/.git/logs/refs/heads/wt" "${APP}/.git/objects/ab/cdef"; do
    writable "${output}" "${path}" || { echo "not writable: ${path}"; return 1; }
  done
}

@test "GIVEN a bare repository with its checkouts inside it EXPECT the other checkouts stay out of reach" {
  local bare="${FAKE_HOME}/Projects/bare" commit
  git init -q --bare "${bare}"
  commit="$(git -C "${bare}" -c user.name=t -c user.email=t@t commit-tree "$(git -C "${bare}" mktree </dev/null)" -m init)"
  git -C "${bare}" update-ref refs/heads/main "${commit}"
  git -C "${bare}" worktree add -q "${bare}/main" main
  git -C "${bare}" worktree add -q "${bare}/feature" -b feature main
  run --separate-stderr agent_in "${bare}/feature" claude
  [ "${status}" -eq 0 ]
  ! writable "${output}" "${bare}/main/README"
  ! writable "${output}" "${bare}/HEAD"
  ! writable "${output}" "${bare}/refs/heads/main"
  writable "${output}" "${bare}/feature/README"
  writable "${output}" "${bare}/refs/heads/feature"
}

@test "GIVEN a checkout with a separate git dir outside the root EXPECT the launcher refuses" {
  local sep="${FAKE_HOME}/Projects/sep"
  mkdir -p "${FAKE_HOME}/gitdirs"
  git init -q --separate-git-dir "${FAKE_HOME}/gitdirs/sep" "${sep}"
  run --separate-stderr agent_in "${sep}" claude
  [ "${status}" -ne 0 ]
  [[ ${stderr} == *"${FAKE_HOME}/gitdirs/sep"* ]]
  [[ ${output} != *"nono run"* ]]
}

@test "GIVEN the main checkout with an external sibling worktree EXPECT the sibling's git state is out of reach" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  local main_branch
  main_branch="$(git -C "${APP}" symbolic-ref --short HEAD)"
  git -C "${APP}" worktree add -q "${FAKE_HOME}/Projects/app.wt" -b wt
  git -C "${APP}" worktree add -q "${APP}/.worktrees/n" -b n
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local path
  for path in "${APP}/.git/worktrees/app.wt/index" "${APP}/.git/worktrees/app.wt/HEAD" \
    "${APP}/.git/worktrees/app.wt/rebase-merge/git-rebase-todo" \
    "${APP}/.git/refs/heads/wt" "${APP}/.git/logs/refs/heads/wt"; do
    ! writable "${output}" "${path}" || { echo "writable: ${path}"; return 1; }
  done
  # The main checkout's own state, and a worktree nested under it.
  for path in "${APP}/.git/index" "${APP}/.git/HEAD" "${APP}/.git/refs/heads/${main_branch}" \
    "${APP}/.git/worktrees/n/index" "${APP}/.git/refs/heads/n" "${APP}/.git/objects/ab/cdef"; do
    writable "${output}" "${path}" || { echo "not writable: ${path}"; return 1; }
  done
}

@test "GIVEN a nested repository with a worktree outside the root EXPECT that worktree's git state is out of reach" {
  local lib="${APP}/vendor/lib"
  mkdir -p "${lib}"
  git -C "${lib}" init -q
  git -C "${lib}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  local lib_branch
  lib_branch="$(git -C "${lib}" symbolic-ref --short HEAD)"
  git -C "${lib}" worktree add -q "${FAKE_HOME}/Projects/lib.wt" -b lwt
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local path
  for path in "${lib}/.git/worktrees/lib.wt/index" "${lib}/.git/worktrees/lib.wt/HEAD" \
    "${lib}/.git/refs/heads/lwt" "${lib}/.git/logs/refs/heads/lwt" "${lib}/.git/packed-refs"; do
    ! writable "${output}" "${path}" || { echo "writable: ${path}"; return 1; }
  done
  # The nested repository's own checkout stays the session's.
  for path in "${lib}/.git/index" "${lib}/.git/refs/heads/${lib_branch}" "${lib}/.git/objects/ab/cdef"; do
    writable "${output}" "${path}" || { echo "not writable: ${path}"; return 1; }
  done
}

# A nested reftable repository keeps its refs in one reftable folder the root
# grant opens, so its outside checkouts' branches can't be protected either.
@test "GIVEN a nested reftable repository EXPECT the launcher refuses" {
  local lib="${APP}/vendor/lib"
  mkdir -p "${lib}"
  git init -q --ref-format=reftable "${lib}"
  git -C "${lib}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "${lib}" worktree add -q "${FAKE_HOME}/Projects/lib.wt" -b lwt
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 1 ]
  [[ ${stderr} == *"${lib}"*"reftable"* ]]
  [[ ${output} != *"nono run"* ]]
}

@test "GIVEN the main checkout and a sibling's packed branch EXPECT packed-refs is denied, and only then" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  # No checkout outside the root: packing and deleting branches still work.
  writable "${output}" "${APP}/.git/packed-refs"
  git -C "${APP}" worktree add -q "${FAKE_HOME}/Projects/app.wt" -b wt
  git -C "${APP}" pack-refs --all
  [ ! -e "${APP}/.git/refs/heads/wt" ]
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  # The sibling's branch now lives only in packed-refs.
  ! writable "${output}" "${APP}/.git/packed-refs"
}

@test "GIVEN a sibling worktree whose worktree list fails EXPECT the launcher refuses" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "${APP}" worktree add -q "${FAKE_HOME}/Projects/app.wt" -b wt
  local real_git
  real_git="$(command -v git)"
  mkdir -p "${TMP}/wrap"
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = worktree ] && exit 128; done\nexec "%s" "$@"\n' "${real_git}" >"${TMP}/wrap/git"
  chmod +x "${TMP}/wrap/git"
  PATH="${TMP}/wrap:${PATH}" run --separate-stderr agent_in "${FAKE_HOME}/Projects/app.wt" claude
  [ "${status}" -ne 0 ]
  [[ ${stderr} == *"couldn't list the worktrees"* ]]
  [[ ${output} != *"nono run"* ]]
}

@test "GIVEN a repository EXPECT the overlay denies writes to .git hooks, config and the agent settings" {
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local json
  json="$(overlay "${output}")"
  [ "$(jq -r .extends <<<"${json}")" = claude-agent ]
  for rule in \
    "(deny file-write* (literal \"${APP}/.git\"))" \
    "(deny file-write* (subpath \"${APP}/.git/hooks\"))" \
    "(deny file-write* (literal \"${APP}/.git/config\"))" \
    "(deny file-write* (literal \"${FAKE_HOME}/.config/agent-sandbox/claude/settings.json\"))"; do
    jq -e --arg r "${rule}" '.unsafe_macos_seatbelt_rules | index($r)' <<<"${json}" >/dev/null
  done
  # Objects and refs stay writable, so commits work.
  run jq -e '[.unsafe_macos_seatbelt_rules[] | select(test("objects|refs"))] | length == 0' <<<"${json}"
  [ "${status}" -eq 0 ]
}

@test "GIVEN a repository EXPECT the overlay denies writes to the main git dir's commondir and config.worktree" {
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local json
  json="$(overlay "${output}")"
  # git reads commondir and config.worktree in the main git dir too, not only
  # in linked worktree entries.
  for name in commondir config.worktree; do
    jq -e --arg r "(deny file-write* (literal \"${APP}/.git/${name}\"))" '.unsafe_macos_seatbelt_rules | index($r)' <<<"${json}" >/dev/null
  done
}

@test "GIVEN a nested worktree EXPECT the overlay denies replacing any .git entry under the root" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "${APP}" worktree add -q "${APP}/.worktrees/wt" -b wt
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local json re
  json="$(overlay "${output}")"
  # A nested checkout's .git file says which git dir host git uses there.
  re="$(jq -r '.unsafe_macos_seatbelt_rules[] | select(startswith("(deny file-write* (regex #\"")) | capture("#\"(?<r>.*)\"\\)\\)$").r | select(endswith("\\.git$"))' <<<"${json}")"
  [ -n "${re}" ]
  for path in "${APP}/.git" "${APP}/.worktrees/wt/.git" "${APP}/sub/.git"; do
    [[ ${path} =~ ${re} ]]
  done
  for path in "${APP}/.worktrees/wt/.gitignore" "${APP}/.git/objects/ab" "${APP}/.worktrees/wt/src.git/x"; do
    [[ ! ${path} =~ ${re} ]]
  done
}

# Files a git config includes are read like the config itself, so a session
# that could write one could set core.hooksPath or an alias for host git.
@test "GIVEN git config includes inside the root EXPECT every include target is denied" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "${APP}" config include.path config.local
  git config --file "${APP}/.git/config.local" include.path "${APP}/more.local"
  git -C "${APP}" config "includeIf.onbranch:nope.path" cond.local
  git config --file "${APP}/.git/cond.local" include.path cond2.local
  git -C "${APP}" config "includeIf.gitdir:${APP}/.path" missing.local
  mkdir -p "${APP}/vendor/lib"
  git -C "${APP}/vendor/lib" init -q
  git -C "${APP}/vendor/lib" config include.path ../../../lib.local
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local path
  for path in "${APP}/.git/config.local" "${APP}/more.local" "${APP}/.git/cond.local" "${APP}/.git/cond2.local" \
    "${APP}/.git/missing.local" "${APP}/lib.local"; do
    ! writable "${output}" "${path}" || { echo "writable: ${path}"; return 1; }
  done
  for path in "${APP}/.git/objects/ab/cdef" "${APP}/README" "${APP}/vendor/lib/.git/index"; do
    writable "${output}" "${path}" || { echo "not writable: ${path}"; return 1; }
  done
}

@test "GIVEN nested repositories and submodules EXPECT their trusted git files are denied and their objects aren't" {
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local json
  json="$(overlay "${output}")"
  local -a res=()
  local re_line
  while IFS= read -r re_line; do res+=("${re_line}"); done < <(jq -r '.unsafe_macos_seatbelt_rules[] | select(startswith("(deny file-write* (regex #\"")) | capture("#\"(?<r>.*)\"\\)\\)$").r' <<<"${json}")
  denied() {
    local re
    for re in "${res[@]}"; do [[ $1 =~ ${re} ]] && return 0; done
    return 1
  }
  for path in \
    "${APP}/vendor/lib/.git/config" "${APP}/vendor/lib/.git/config.worktree" "${APP}/vendor/lib/.git/hooks" \
    "${APP}/vendor/lib/.git/hooks/pre-commit" "${APP}/vendor/lib/.git/worktrees/w/commondir" \
    "${APP}/.git/modules/sub/config" "${APP}/.git/modules/sub/hooks/post-checkout" \
    "${APP}/.git/modules/a/modules/b/config" "${APP}/vendor/lib/.git/modules/s/hooks/pre-push"; do
    denied "${path}" || { echo "not denied: ${path}"; return 1; }
  done
  for path in \
    "${APP}/vendor/lib/.git/objects/ab/cdef" "${APP}/vendor/lib/.git/refs/heads/main" "${APP}/vendor/lib/.git/index" \
    "${APP}/.git/modules/sub/objects/ab/cdef" "${APP}/.git/modules/sub/index" "${APP}/.git/refs/heads/main" "${APP}/src/config"; do
    ! denied "${path}" || { echo "denied: ${path}"; return 1; }
  done
}

@test "GIVEN core.hooksPath inside the checkout EXPECT the overlay denies writes to that hooks folder" {
  git -C "${APP}" config core.hooksPath .githooks
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local json
  json="$(overlay "${output}")"
  for rule in \
    "(deny file-write* (literal \"${APP}/.githooks\"))" \
    "(deny file-write* (subpath \"${APP}/.githooks\"))"; do
    jq -e --arg r "${rule}" '.unsafe_macos_seatbelt_rules | index($r)' <<<"${json}" >/dev/null
  done
}

@test "GIVEN a relative core.hooksPath and nested checkouts EXPECT each checkout's hooks folder is denied" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "${APP}" config core.hooksPath .githooks
  git -C "${APP}" worktree add -q "${APP}/.worktrees/wt" -b wt
  git init -q "${APP}/vendor/lib"
  git -C "${APP}/vendor/lib" config core.hooksPath .husky
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local json
  json="$(overlay "${output}")"
  local -a res=()
  local re_line
  while IFS= read -r re_line; do res+=("${re_line}"); done < <(jq -r '.unsafe_macos_seatbelt_rules[] | select(startswith("(deny file-write* (regex #\"")) | capture("#\"(?<r>.*)\"\\)\\)$").r' <<<"${json}")
  denied() {
    local re
    for re in "${res[@]}"; do [[ $1 =~ ${re} ]] && return 0; done
    jq -e --arg p "$1" '.unsafe_macos_seatbelt_rules[] | select(. == "(deny file-write* (subpath \"\($p)\"))" or . == "(deny file-write* (literal \"\($p)\"))")' <<<"${json}" >/dev/null
  }
  # The nested worktree resolves .githooks against its own root.
  denied "${APP}/.worktrees/wt/.githooks" || { echo "not denied: wt/.githooks"; return 1; }
  denied "${APP}/.worktrees/wt/.githooks/pre-commit" || { echo "not denied: wt/.githooks/pre-commit"; return 1; }
  # An independent nested repository with its own hooks folder.
  denied "${APP}/vendor/lib/.husky" || { echo "not denied: vendor/lib/.husky"; return 1; }
  ! denied "${APP}/.worktrees/wt/src/main.c" || { echo "denied: wt/src/main.c"; return 1; }
  ! denied "${APP}/.githooks-notes" || { echo "denied: .githooks-notes"; return 1; }
}

@test "GIVEN a nested repository whose separate git dir is inside the root EXPECT its trusted files are denied" {
  mkdir -p "${APP}/gitdirs"
  git init -q --separate-git-dir "${APP}/gitdirs/sep" "${APP}/vendor/sep"
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local path
  for path in "${APP}/gitdirs/sep/config" "${APP}/gitdirs/sep/config.worktree" "${APP}/gitdirs/sep/commondir" \
    "${APP}/gitdirs/sep/hooks/pre-commit"; do
    ! writable "${output}" "${path}" || { echo "writable: ${path}"; return 1; }
  done
  for path in "${APP}/gitdirs/sep/objects/ab/cdef" "${APP}/gitdirs/sep/index" "${APP}/gitdirs/sep/refs/heads/main"; do
    writable "${output}" "${path}" || { echo "not writable: ${path}"; return 1; }
  done
}

@test "GIVEN a linked worktree EXPECT the guard covers the shared git dir and its worktree config" {
  git -C "${APP}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "${APP}" worktree add -q "${FAKE_HOME}/Projects/app.wt" -b wt
  run --separate-stderr agent_in "${FAKE_HOME}/Projects/app.wt" claude
  [ "${status}" -eq 0 ]
  local json
  json="$(overlay "${output}")"
  jq -e --arg r "(deny file-write* (subpath \"${APP}/.git/hooks\"))" '.unsafe_macos_seatbelt_rules | index($r)' <<<"${json}" >/dev/null
  # Every worktree entry's config.worktree, commondir and gitdir, by regex.
  local re
  re="$(jq -r '.unsafe_macos_seatbelt_rules[] | select(startswith("(deny file-write* (regex #\"")) | capture("#\"(?<r>.*)\"\\)\\)$").r | select(contains("/worktrees/"))' <<<"${json}")"
  [ "${re}" = "^${APP//./\\.}/\\.git/worktrees/[^/]+/(config\\.worktree|commondir|gitdir)\$" ]
  for name in config.worktree commondir gitdir; do
    [[ ${APP}/.git/worktrees/app.wt/${name} =~ ${re} ]]
  done
  for name in HEAD index logs/HEAD; do
    [[ ! ${APP}/.git/worktrees/app.wt/${name} =~ ${re} ]]
  done
}

@test "GIVEN a path with regex metacharacters EXPECT the worktree rule escapes them" {
  local repo="${FAKE_HOME}/Projects/a.b+c(d)"
  mkdir -p "${repo}"
  git -C "${repo}" init -q
  run --separate-stderr agent_in "${repo}" claude
  [ "${status}" -eq 0 ]
  overlay "${output}" | jq -e --arg r "(deny file-write* (regex #\"^${FAKE_HOME//./\\.}/Projects/a\\.b\\+c\\(d\\)/\\.git/worktrees/[^/]+/(config\\.worktree|commondir|gitdir)\$\"))" \
    '.unsafe_macos_seatbelt_rules | index($r)' >/dev/null
}

@test "GIVEN a repository EXPECT no command or session hook trusts mise configs" {
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local json
  json="$(overlay "${output}")"
  # mise trust reads the file by path, so a trust could cover contents a
  # running session swapped in after the check, whether the trust runs inside
  # the new session or on the host before it starts. Even with the old hook
  # script still on disk, the overlay leaves trust to the user.
  [ "$(jq -c '.command_policies // {}' <<<"${json}")" = '{}' ]
  [ "$(jq -c '.session_hooks // {}' <<<"${json}")" = '{}' ]
}

@test "GIVEN a repository EXPECT the overlay sets the git environment ~/.zshenv gives agent shells" {
  run --separate-stderr agent_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local vars
  vars="$(overlay "${output}" | jq '.environment.set_vars')"
  [ "$(jq -r .GIT_ASKPASS <<<"${vars}")" = /usr/bin/false ]
  [ "$(jq -r .GIT_TERMINAL_PROMPT <<<"${vars}")" = 0 ]
  [[ $(jq -r .GIT_SSH_COMMAND <<<"${vars}") == *"IdentityAgent=none"* ]]
  [ "$(jq -r .NPM_CONFIG_USERCONFIG <<<"${vars}")" = "${FAKE_HOME}/.config/npm/agent.npmrc" ]
  [ "$(jq -r .GIT_CONFIG_COUNT <<<"${vars}")" = 4 ]
  [ "$(jq -r '[.GIT_CONFIG_KEY_0, .GIT_CONFIG_VALUE_0] | join("=")' <<<"${vars}")" = "credential.helper=" ]
  [ "$(jq -r '[.GIT_CONFIG_KEY_1, .GIT_CONFIG_VALUE_1] | join("=")' <<<"${vars}")" = "credential.https://github.com.helper=" ]
}

@test "GIVEN the github_git route EXPECT agent-session-env points GitHub remotes at it" {
  run env -i PATH=/usr/bin:/bin GIT_CONFIG_COUNT=4 GITHUB_GIT_BASE_URL=http://127.0.0.1:4321/ GITHUB_GIT_TOKEN=phantom-test \
    /bin/bash "${REPO_ROOT}/home/bin/executable_agent-session-env" /usr/bin/env
  [ "${status}" -eq 0 ]
  [[ ${output} == *"GIT_CONFIG_COUNT=9"* ]]
  [[ ${output} == *"GIT_CONFIG_KEY_4=url.http://127.0.0.1:4321/.insteadOf"* ]]
  [[ ${output} == *"GIT_CONFIG_VALUE_5=git@github.com:"* ]]
  [[ ${output} == *"GIT_CONFIG_KEY_8=http.http://127.0.0.1:4321/.extraHeader"* ]]
  [[ ${output} == *"GIT_CONFIG_VALUE_8=Authorization: Basic $(printf 'x:phantom-test' | base64)"* ]]
  # Without the route, nothing is added.
  run env -i PATH=/usr/bin:/bin GIT_CONFIG_COUNT=4 /bin/bash "${REPO_ROOT}/home/bin/executable_agent-session-env" /usr/bin/env
  [[ ${output} == *"GIT_CONFIG_COUNT=4"* ]]
  [[ ${output} != *"GIT_CONFIG_KEY_4"* ]]
}

@test "GIVEN nono EXPECT it accepts the overlay" {
  local nono="${NONO_BIN:-}"
  [[ -n ${nono} ]] || nono="$(PATH="${PATH#"${TMP}/bin:"}" command -v nono || true)"
  [[ -n ${nono} && ${nono} != "${TMP}/bin/nono" ]] || skip "nono isn't installed (set NONO_BIN to a nono binary)"
  run --separate-stderr agent_in "${APP}" claude
  # The real base profile lives in ~/.config/nono; validate against the built-in default.
  overlay "${output}" | jq '.extends = "default"' >"${TMP}/overlay.json"
  run "${nono}" profile validate "${TMP}/overlay.json"
  [ "${status}" -eq 0 ]
  [[ ${output} == *"Result: valid"* ]]
}
