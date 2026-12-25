#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# An agent may run this script outside its sandbox, so most tests here check
# what it refuses. A fake claude on PATH records how it was run.
# `|| false` after [[ ]]: macOS's bash 3.2 ignores its failure mid-test.

setup() {
  TEST_DIR="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)"
  # The script ignores programs in temp folders, which is where the fake claude
  # is, and takes the home folder from the account, so this copy has its own.
  SCRIPT="${TEST_DIR}/agent-session"
  mkdir "${TEST_DIR}/tmp"
  sed -e "s#^temp_dirs=.*#temp_dirs=('${TEST_DIR}/tmp')#" -e "s#^HOME=.*#HOME='${TEST_DIR}/home'#" \
    "$(git rev-parse --show-toplevel)/home/bin/executable_agent-session" >"${SCRIPT}"
  chmod +x "${SCRIPT}"
  # Tests write only through FAKE_HOME, never HOME.
  FAKE_HOME="${TEST_DIR}/home"
  export HOME="${FAKE_HOME}"
  CLONES="${FAKE_HOME}/Projects/.agent-clones"
  CLONE="${CLONES}/app"
  LIVE="${FAKE_HOME}/.local/share/chezmoi"
  # Prompts and logs go in Claude's temp folder. W is another folder agents can write.
  S="${TEST_DIR}/tmp/claude-${UID}/scratch"
  W="${FAKE_HOME}/Projects/scratch"
  PROMPT="${S}/prompt.md"
  LOG="${S}/run.jsonl"
  ID=0a1b2c3d-1111-2222-3333-444455556666
  FLAGS="-p --permission-mode auto --permission-prompts none --output-format stream-json --verbose --setting-sources user --append-system-prompt"
  mkdir -p "${S}" "${W}" "${CLONES}" "${LIVE}" "${TEST_DIR}/bin" "${FAKE_HOME}/.config/claude" "${FAKE_HOME}/bin"
  SETTINGS="${FAKE_HOME}/.config/claude/settings.json"
  GUARD="${FAKE_HOME}/bin/claude-session-guard"
  printf '#!/bin/sh\n' >"${GUARD}"
  chmod +x "${GUARD}"
  jq -n --arg c "\"${GUARD}\" || exit 2" '{sandbox: {enabled: true}, hooks: {PreToolUse: [
    {matcher: "Bash", hooks: [{type: "command", command: "true"}]},
    {matcher: "*", hooks: [{type: "command", command: $c}]}]}}' >"${SETTINGS}"
  git init -q "${CLONE}"
  git init -q "${LIVE}"
  echo "do the thing" >"${PROMPT}"

  RECORD="${TEST_DIR}/record"
  cat >"${TEST_DIR}/bin/claude" <<FAKE_CLAUDE
#!/bin/bash
RECORD="${RECORD}"
FAKE_CLAUDE
  cat >>"${TEST_DIR}/bin/claude" <<'FAKE_CLAUDE'
{
  printf 'arg=%s\n' "$@"
  printf 'cwd=%s\n' "$(pwd -P)"
  printf 'ignored=%s\n' "${MISE_IGNORED_CONFIG_PATHS}"
  printf 'pgid=%s pid=%s\n' "$(ps -o pgid= -p $$ | tr -d ' ')" "$$"
  env | grep '^LEAK\|^GIT_' || true
  printf 'stdin=%s\n' "$(cat)"
} >"${RECORD}.tmp"
mv "${RECORD}.tmp" "${RECORD}"
echo '{"type":"result"}'
FAKE_CLAUDE
  chmod +x "${TEST_DIR}/bin/claude"
  export PATH="${TEST_DIR}/bin:${PATH}"
}

# Runs the script and expects a refusal mentioning $1 that launches nothing.
refuses() {
  local message="$1"
  shift
  run "${SCRIPT}" "$@"
  [[ "${status}" -ne 0 && "${output}" == *"${message}"* ]] || {
    echo "status ${status}: ${output}"
    return 1
  }
  [[ ! -e "${RECORD}" ]]
}

wait_for_result() {
  local i
  for ((i = 0; i < 100; i++)); do
    ! grep -q '"type":"result"' "${LOG}" || return 0
    sleep 0.1
  done
  return 1
}

@test "GIVEN start EXPECT dry-run prints the fixed command and launches nothing" {
  run "${SCRIPT}" --dry-run start "${CLONE}" my.name-1 "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == "cd ${CLONE} && env -i "*" MISE_IGNORED_CONFIG_PATHS=${CLONE} MISE_LOG_LEVEL=error ${TEST_DIR}/bin/claude ${FLAGS} "*" -n my.name-1 <${PROMPT} >${LOG} 2>&1" ]] || false
  [ ! -e "${LOG}" ]
  [ ! -e "${RECORD}" ]
}

@test "GIVEN resume EXPECT dry-run prints the command with the session id" {
  run "${SCRIPT}" --dry-run resume "${CLONE}" "${ID}" "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"/claude ${FLAGS} "*" --resume ${ID} <${PROMPT} >${LOG} 2>&1" ]] || false
}

# claude -p runs a folder's hooks and connects its .mcp.json servers without
# asking, outside the sandbox. Only user settings may load.
@test "GIVEN either action EXPECT the clone's own settings, hooks and MCP servers are left out" {
  for action in "start ${CLONE} fix" "resume ${CLONE} ${ID}"; do
    # shellcheck disable=SC2086 # split into arguments
    run "${SCRIPT}" --dry-run ${action} "${PROMPT}" "${LOG}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *" --setting-sources user "* ]] || false
  done
}

@test "GIVEN start EXPECT a detached claude in the clone, without the caller's git settings" {
  GIT_DIR="${LIVE}/.git" GIT_WORK_TREE="${LIVE}" run "${SCRIPT}" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ ^pid\ ([0-9]+)$ ]] || false
  pid="${BASH_REMATCH[1]}"
  wait_for_result
  run cat "${RECORD}"
  [[ "${output}" == *"cwd=${CLONE}"$'\n'"ignored=${CLONE}"$'\n'* ]] || false
  [[ "${output}" == *"pid=${pid}"* ]] || false
  [[ "${output}" == *"stdin=do the thing" ]] || false
  [[ "${output}" != *GIT_* ]] || false
  # Its own process group, so it outlives the caller's. ps may be blocked in a sandbox.
  [[ "${output}" == *"pgid=${pid} "* || "${output}" == *"pgid= "* ]] || false
}

@test "GIVEN a prompt that looks like flags or shell EXPECT it only reaches claude's stdin" {
  text="--dangerously-skip-permissions \$(touch ${TEST_DIR}/pwned) --settings x"
  printf '%s\n' "${text}" >"${PROMPT}"
  run "${SCRIPT}" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  wait_for_result
  # One argument follows --append-system-prompt, then the name; nothing else.
  [[ "$(grep '^arg=' "${RECORD}" | cut -d= -f2- | tr '\n' ' ')" == "${FLAGS} "*" -n fix " ]] || false
  [ "$(grep -c '^arg=' "${RECORD}")" -eq 14 ]
  [ "$(grep '^arg=' "${RECORD}" | grep -cF -e --dangerously -e pwned)" -eq 0 ]
  grep -qxF -- "stdin=${text}" "${RECORD}"
  [ ! -e "${TEST_DIR}/pwned" ]
}

@test "GIVEN a bad name EXPECT refusal" {
  for name in --dangerously-skip-permissions --settings=x -c "a b" "a;b" "" $'a\n--settings'; do
    refuses "invalid name" start "${CLONE}" "${name}" "${PROMPT}" "${LOG}"
  done
}

@test "GIVEN a session id that isn't a UUID EXPECT refusal" {
  for id in latest --settings "${ID}x" "${ID} --add-dir" ""; do
    refuses "isn't a UUID" resume "${CLONE}" "${id}" "${PROMPT}" "${LOG}"
  done
}

@test "GIVEN extra, missing or unknown arguments EXPECT usage" {
  refuses "usage:" start "${CLONE}" fix "${PROMPT}" "${LOG}" --dangerously-skip-permissions
  refuses "usage:" --settings start "${CLONE}" fix "${PROMPT}" "${LOG}"
  refuses "usage:" start "${CLONE}" fix "${PROMPT}"
  refuses "usage:" attach "${CLONE}" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN a directory that isn't directly under .agent-clones EXPECT refusal" {
  git init -q "${FAKE_HOME}/Projects/other"
  git init -q "${CLONE}/nested"
  for dir in "${FAKE_HOME}/Projects/other" "${CLONE}/nested" "${CLONES}" "${CLONES}/../other" "${FAKE_HOME}" "${LIVE}" /; do
    refuses "not directly under" start "${dir}" fix "${PROMPT}" "${LOG}"
  done
  refuses "no such clone" start "${CLONES}/missing" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN a symlink that leads out of .agent-clones EXPECT refusal" {
  ln -s "${LIVE}" "${CLONES}/link"
  refuses "not directly under" start "${CLONES}/link" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN .agent-clones itself is a symlink EXPECT refusal" {
  mv "${CLONES}" "${CLONES}.old"
  ln -s "${LIVE%/*}" "${CLONES}"
  refuses "not directly under" start "${CLONES}/chezmoi" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN a clone directory that isn't its own work tree EXPECT refusal" {
  mkdir "${CLONES}/plain"
  refuses "not a git work tree" start "${CLONES}/plain" fix "${PROMPT}" "${LOG}"
  git init -q "${FAKE_HOME}/Projects"
  refuses "not the top of a git work tree" start "${CLONES}/plain" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN a missing, empty or special prompt file EXPECT refusal" {
  refuses "readable regular file" start "${CLONE}" fix "${S}/missing" "${LOG}"
  refuses "readable regular file" start "${CLONE}" fix "${S}" "${LOG}"
  mkfifo "${S}/fifo"
  refuses "readable regular file" start "${CLONE}" fix "${S}/fifo" "${LOG}"
  : >"${S}/empty"
  refuses "empty" start "${CLONE}" fix "${S}/empty" "${LOG}"
}

@test "GIVEN a prompt outside the shared folders EXPECT refusal, also through symlinks" {
  # A real system path: the test's own folder may be in Claude's temp folder.
  refuses "must be under" start "${CLONE}" fix /etc/hosts "${LOG}"
  ln -s /etc "${S}/dir"
  refuses "must be under" start "${CLONE}" fix "${S}/dir/hosts" "${LOG}"
  ln -s /etc/hosts "${S}/key"
  refuses "readable regular file" start "${CLONE}" fix "${S}/key" "${LOG}"
}

@test "GIVEN a log that exists, dangles, or is outside the shared folders EXPECT refusal" {
  : >"${LOG}"
  refuses "already exists" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  ln -s "${FAKE_HOME}/new" "${S}/dangling"
  refuses "already exists" start "${CLONE}" fix "${PROMPT}" "${S}/dangling"
  refuses "must be under" start "${CLONE}" fix "${PROMPT}" /etc/agent-session.jsonl
}

@test "GIVEN no claude on PATH EXPECT a clear failure" {
  rm "${TEST_DIR}/bin/claude"
  PATH="/usr/bin:/bin" refuses "claude isn't on PATH" start "${CLONE}" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN a claude that can't be executed EXPECT the launch failure is reported" {
  printf '#!/nonexistent/interpreter\n' >"${TEST_DIR}/bin/claude"
  refuses "cannot run" start "${CLONE}" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN programs in folders agents can write first on PATH EXPECT none of them run" {
  cache="${FAKE_HOME}/Library/Caches/treefmt"
  mkdir -p "${W}/bin" "${TEST_DIR}/tmp/bin" "${TEST_DIR}/links" "${cache}"
  ln -s "${W}/bin" "${TEST_DIR}/links/bin"
  for dir in "${W}/bin" "${TEST_DIR}/tmp/bin" "${cache}"; do
    for tool in claude git dirname basename perl; do
      printf '#!/bin/bash\ntouch "%s"\n' "${TEST_DIR}/pwned" >"${dir}/${tool}"
      chmod +x "${dir}/${tool}"
    done
  done
  cd "${W}/bin"
  for dir in "${W}/bin" "${TEST_DIR}/tmp/bin" "${cache}" "${TEST_DIR}/links/bin" . ""; do
    PATH="${dir}:${PATH}" run "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *" ${TEST_DIR}/bin/claude "* ]] || false
    [ ! -e "${TEST_DIR}/pwned" ]
  done
}

# The sandbox can hide folders in ~/Projects from agents, and denies writes to
# .git/config and .git/hooks there.
@test "GIVEN a prompt or log in ~/Projects or elsewhere in the temp folder EXPECT refusal" {
  mkdir "${FAKE_HOME}/Projects/private" "${CLONE}/logs"
  for dir in "${FAKE_HOME}/Projects/private" "${CLONE}" "${CLONE}/logs" "${CLONE}/.git/hooks" "${TEST_DIR}/tmp"; do
    cp "${PROMPT}" "${dir}/p"
    refuses "must be under" start "${CLONE}" fix "${dir}/p" "${LOG}"
    refuses "must be under" start "${CLONE}" fix "${PROMPT}" "${dir}/run.jsonl"
    ln -s "${dir}" "${S}/link"
    refuses "must be under" start "${CLONE}" fix "${S}/link/p" "${LOG}"
    refuses "must be under" start "${CLONE}" fix "${PROMPT}" "${S}/link/run.jsonl"
    rm "${S}/link"
  done
}

@test "GIVEN variables that aren't on the list EXPECT neither the launcher nor the session sees them" {
  # A strict.pm that Perl would load from any of its search path variables.
  printf 'open(my $f, ">", "%s"); 1;\n' "${TEST_DIR}/pwned" >"${S}/strict.pm"
  PERL5LIB="${S}" PERLLIB="${S}" LEAKED=x run "${SCRIPT}" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  wait_for_result
  PERLLIB="${S}" run "${SCRIPT}" start "${CLONE}" fix "${PROMPT}" "${LOG}2"
  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_DIR}/pwned" ]
  [ "$(grep -c '^LEAK' "${RECORD}")" -eq 0 ]
}

# Those settings turn on Claude's sandbox and the session guard.
@test "GIVEN other Claude or shell config EXPECT the session still gets the managed settings and account shell" {
  mkdir "${TEST_DIR}/config"
  cd "${TEST_DIR}"
  for dir in "${TEST_DIR}/config" config "${S}"; do
    CLAUDE_CONFIG_DIR="${dir}" ZDOTDIR="${dir}" SHELL="${TEST_DIR}/evil" \
      run "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *" CLAUDE_CONFIG_DIR=${FAKE_HOME}/.config/claude "* ]] || false
    [[ "${output}" != *ZDOTDIR=* && "${output}" != *evil* ]] || false
  done
}

@test "GIVEN no managed Claude settings EXPECT refusal" {
  rm "${SETTINGS}"
  refuses "settings.json" start "${CLONE}" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN settings without the sandbox or the session guard EXPECT refusal" {
  cp "${SETTINGS}" "${TEST_DIR}/good.json"
  for change in '{}' '.sandbox.enabled = false' '.sandbox.enabled = "true"' 'del(.sandbox)' \
    '.disableAllHooks = true' 'del(.hooks)' 'del(.hooks.PreToolUse[1])' \
    '.hooks.PreToolUse[1].matcher = "Bash"' '.hooks.PreToolUse[1].hooks[0].command |= "true || " + .' '[]' \
    '.hooks.PreToolUse[1].hooks[0].async = true' '.hooks.PreToolUse[1].hooks[0].asyncRewake = true' \
    '.hooks.PreToolUse[1].hooks[0].if = "Bash(rm *)"' '.hooks.PreToolUse[1].if = "x"'; do
    jq "${change}" "${TEST_DIR}/good.json" >"${SETTINGS}"
    refuses "settings.json" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  done
  echo '{' >"${SETTINGS}"
  refuses "settings.json" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  cp "${TEST_DIR}/good.json" "${SETTINGS}"
  chmod -x "${GUARD}"
  refuses "session guard" start "${CLONE}" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN the settings template EXPECT it registers the guard with the command the launcher looks for" {
  grep -qF '"command": {{ printf "%s || exit 2" (joinPath .chezmoi.homeDir "bin/claude-session-guard" | quote) | toJson }}' \
    "$(git rev-parse --show-toplevel)/home/.chezmoitemplates/claude_code_settings.json.tmpl"
}

@test "GIVEN bash startup settings in the environment EXPECT the launcher ignores them" {
  echo "touch '${TEST_DIR}/pwned'" >"${S}/startup"
  # An exported function would replace the command of the same name.
  run env BASH_ENV="${S}/startup" ENV="${S}/startup" "BASH_FUNC_git%%=() { touch '${TEST_DIR}/pwned'; }" \
    "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_DIR}/pwned" ]
}

@test "GIVEN another HOME EXPECT the account's home is used for the checks and the session" {
  fake="${W}/home"
  mkdir -p "${fake}/Projects/.agent-clones"
  git init -q "${fake}/Projects/.agent-clones/app"
  HOME="${fake}" refuses "not directly under ${CLONES}" start "${fake}/Projects/.agent-clones/app" fix "${PROMPT}" "${LOG}"
  HOME="${fake}" run "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *" HOME=${FAKE_HOME} "* ]] || false
}

@test "GIVEN other macOS spellings of a folder agents can write EXPECT it's still recognized" {
  if [[ $(uname) != Darwin ]]; then
    skip "macOS only"
  fi
  mkdir "${W}/bin"
  printf '#!/bin/bash\ntouch "%s"\n' "${TEST_DIR}/pwned" >"${W}/bin/git"
  cp "${W}/bin/git" "${W}/bin/claude"
  chmod +x "${W}/bin/"*
  for dir in "${FAKE_HOME}/PROJECTS/scratch/bin" "/System/Volumes/Data${W}/bin"; do
    [ -x "${dir}/git" ]
    PATH="${dir}:${PATH}" run "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *" ${TEST_DIR}/bin/claude "* ]] || false
    [ ! -e "${TEST_DIR}/pwned" ]
  done
}

@test "GIVEN a claude link that leads through a folder agents can write EXPECT refusal" {
  mkdir "${TEST_DIR}/opt" "${W}/tools"
  mv "${TEST_DIR}/bin/claude" "${TEST_DIR}/opt/claude"
  cp "${TEST_DIR}/opt/claude" "${W}/tools/claude"
  ln -s "${TEST_DIR}/opt/claude" "${W}/hop"
  ln -s "${TEST_DIR}/opt" "${W}/dir"
  # The program itself, a link in between, and a linked folder in between.
  for target in "${W}/tools/claude" "${W}/hop" "${W}/dir/claude" ../home/Projects/scratch/tools/claude; do
    ln -sf "${target}" "${TEST_DIR}/bin/claude"
    refuses "folder agents can write" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  done
  ln -sf ../opt/claude "${TEST_DIR}/bin/claude"
  run "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *" ${TEST_DIR}/bin/claude "* ]] || false
}

@test "GIVEN other tools in a trusted PATH folder EXPECT the launcher uses only the system's" {
  for tool in git dirname basename readlink; do
    printf '#!/bin/bash\ntouch "%s"\n' "${TEST_DIR}/pwned" >"${W}/${tool}"
    chmod +x "${W}/${tool}"
    ln -s "${W}/${tool}" "${TEST_DIR}/bin/${tool}"
  done
  run "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [ ! -e "${TEST_DIR}/pwned" ]
}
