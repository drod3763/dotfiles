#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# An agent may run this script outside its sandbox, so most tests here check
# what it refuses. A fake claude in the fake home records how it was run.
# `|| false` after [[ ]]: macOS's bash 3.2 ignores its failure mid-test.

setup() {
  TEST_DIR="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)"
  SCRIPT="${TEST_DIR}/agent-session"
  # Tests write only through FAKE_HOME, never HOME.
  FAKE_HOME="${TEST_DIR}/home"
  export HOME="${FAKE_HOME}"
  CLONES="${FAKE_HOME}/Projects/.agent-clones"
  CLONE="${CLONES}/app"
  LIVE="${FAKE_HOME}/.local/share/chezmoi"
  # Prompts and logs go in Claude's temp folder. W is another folder agents can write.
  mkdir "${TEST_DIR}/tmp"
  S="${TEST_DIR}/tmp/claude-${UID}/scratch"
  W="${FAKE_HOME}/Projects/scratch"
  PROMPT="${S}/prompt.md"
  LOG="${S}/run.jsonl"
  ID=0a1b2c3d-1111-2222-3333-444455556666
  FLAGS="-p --permission-mode auto --permission-prompts none --output-format stream-json --verbose --setting-sources user --strict-mcp-config --append-system-prompt"
  mkdir -p "${S}" "${W}" "${CLONES}" "${LIVE}" "${FAKE_HOME}/.config/claude" "${FAKE_HOME}/bin"
  SETTINGS="${FAKE_HOME}/.config/claude/settings.json"
  GUARD="${FAKE_HOME}/bin/claude-session-guard"
  printf '#!/bin/sh\n' >"${GUARD}"
  chmod +x "${GUARD}"
  jq -n --arg c "\"${GUARD}\" || exit 2" '{sandbox: {enabled: true}, hooks: {PreToolUse: [
    {matcher: "Bash", hooks: [{type: "command", command: "true"}]},
    {matcher: "*", hooks: [{type: "command", command: $c}]}]}}' >"${SETTINGS}"
  cp "$(git rev-parse --show-toplevel)/home/private_dot_zshenv" "${FAKE_HOME}/.zshenv"
  git init -q "${CLONE}"
  git init -q "${LIVE}"
  echo "do the thing" >"${PROMPT}"

  RECORD="${TEST_DIR}/record"
  cat >"${FAKE_HOME}/bin/claude" <<FAKE_CLAUDE
#!/bin/bash
RECORD="${RECORD}"
FAKE_CLAUDE
  cat >>"${FAKE_HOME}/bin/claude" <<'FAKE_CLAUDE'
{
  printf 'arg=%s\n' "$@"
  printf 'cwd=%s\n' "$(pwd -P)"
  printf 'ignored=%s\n' "${MISE_IGNORED_CONFIG_PATHS}"
  printf 'pgid=%s pid=%s\n' "$(ps -o pgid= -p $$ | tr -d ' ')" "$$"
  env | sed 's/^/env=/'
  printf 'stdin=%s\n' "$(cat)"
} >"${RECORD}.tmp"
mv "${RECORD}.tmp" "${RECORD}"
echo '{"type":"result"}'
FAKE_CLAUDE
  chmod +x "${FAKE_HOME}/bin/claude"
  render
}

# Renders the script as chezmoi would with the fake home, but with a temp folder
# of the test's own instead of /tmp. `render no-system` also takes Homebrew's
# folders and /usr/local out of the search, since a real claude may be there.
render() {
  local template
  template="$(cat "$(git rev-parse --show-toplevel)/home/bin/executable_agent-session.tmpl")"
  if [[ ${1:-} == no-system ]]; then
    template="$(sed -E 's#"(/opt/homebrew|/usr/local)/s?bin"##g' <<<"${template}")"
  fi
  mkdir -p "${TEST_DIR}/source"
  printf '[data]\n' >"${TEST_DIR}/chezmoi.toml"
  HOME="${FAKE_HOME}" chezmoi_execute_template --config "${TEST_DIR}/chezmoi.toml" --source "${TEST_DIR}/source" \
    <<<"${template}" >"${TEST_DIR}/rendered" || return 1
  sed "s#^tmp_root=.*#tmp_root='${TEST_DIR}/tmp'#" "${TEST_DIR}/rendered" >"${SCRIPT}"
  chmod +x "${SCRIPT}"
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
  [[ "${output}" == "cd ${CLONE} && env -i "*" MISE_IGNORED_CONFIG_PATHS=${CLONE} MISE_LOG_LEVEL=error ${FAKE_HOME}/bin/claude ${FLAGS} "*" -n my.name-1 <${PROMPT} >${LOG} 2>&1" ]] || false
  [ ! -e "${LOG}" ]
  [ ! -e "${RECORD}" ]
}

@test "GIVEN resume EXPECT dry-run prints the command with the session id" {
  run "${SCRIPT}" --dry-run resume "${CLONE}" "${ID}" "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"/claude ${FLAGS} "*" --resume ${ID} <${PROMPT} >${LOG} 2>&1" ]] || false
}

# claude -p runs a folder's hooks and connects its .mcp.json servers without
# asking, outside the sandbox. Only user settings may load. The user's MCP servers
# are left out too, since bunx would run a clone's copy of one.
@test "GIVEN either action EXPECT the clone's settings and hooks, and all MCP servers, are left out" {
  for action in "start ${CLONE} fix" "resume ${CLONE} ${ID}"; do
    # shellcheck disable=SC2086 # split into arguments
    run "${SCRIPT}" --dry-run ${action} "${PROMPT}" "${LOG}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *" --setting-sources user --strict-mcp-config "* ]] || false
    [[ "${output}" != *" --mcp-config"* ]] || false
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
  # Its own process group, so it outlives the caller's. ps may be blocked in a sandbox.
  [[ "${output}" == *"pgid=${pid} "* || "${output}" == *"pgid= "* ]] || false
}

# By default, Claude runs commands unsandboxed when its sandbox can't start.
@test "GIVEN either action EXPECT claude is told to exit if its sandbox can't start" {
  for action in "start ${CLONE} fix" "resume ${CLONE} ${ID}"; do
    rm -f "${RECORD}" "${LOG}"
    # shellcheck disable=SC2086 # split into arguments
    run "${SCRIPT}" ${action} "${PROMPT}" "${LOG}"
    [ "${status}" -eq 0 ]
    wait_for_result
    value="$(grep -A1 -xF 'arg=--settings' "${RECORD}" | sed -n '2s/^arg=//p')"
    jq -e '. == {sandbox: {enabled: true, failIfUnavailable: true}}' <<<"${value}"
  done
}

@test "GIVEN a prompt that looks like flags or shell EXPECT it only reaches claude's stdin" {
  text="--dangerously-skip-permissions \$(touch ${TEST_DIR}/pwned) --settings x"
  printf '%s\n' "${text}" >"${PROMPT}"
  run "${SCRIPT}" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  wait_for_result
  # The system prompt, --settings and its value, then the name; nothing else.
  [[ "$(grep '^arg=' "${RECORD}" | cut -d= -f2- | tr '\n' ' ')" == "${FLAGS} "*" -n fix " ]] || false
  [ "$(grep -c '^arg=' "${RECORD}")" -eq 17 ]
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

@test "GIVEN a claude that can't be executed EXPECT the launch failure is reported" {
  printf '#!/nonexistent/interpreter\n' >"${FAKE_HOME}/bin/claude"
  refuses "cannot run" start "${CLONE}" fix "${PROMPT}" "${LOG}"
}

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

# Those settings turn on Claude's sandbox and the session guard.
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

# ~/.zshenv gives agent shells their own GitHub credentials, and only zsh reads it.
@test "GIVEN any account shell EXPECT the session uses zsh" {
  run "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ \ SHELL=(/usr)?/bin/zsh\  ]] || false
  # Fixed at render time, not looked up in the account.
  grep -qE "^shell='(/usr)?/bin/zsh'$" "${SCRIPT}"
}

@test "GIVEN no agent credential setup in ~/.zshenv EXPECT refusal" {
  echo "ZDOTDIR=~/.config/zsh" >"${FAKE_HOME}/.zshenv"
  refuses ".zshenv" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  rm "${FAKE_HOME}/.zshenv"
  refuses ".zshenv" resume "${CLONE}" "${ID}" "${PROMPT}" "${LOG}"
}

@test "GIVEN the settings template EXPECT it registers the guard with the command the launcher looks for" {
  grep -qF '"command": {{ printf "%s || exit 2" (joinPath .chezmoi.homeDir "bin/claude-session-guard" | quote) | toJson }}' \
    "$(git rev-parse --show-toplevel)/home/.chezmoitemplates/claude_code_settings.json.tmpl"
}

# The launcher uses nothing from its caller's environment, so there's nothing to
# filter: whatever the caller sets, the session gets the same one.
@test "GIVEN a hostile environment EXPECT none of it reaches the launcher or the session" {
  evil="${W}/evil"
  mkdir -p "${evil}/Projects/.agent-clones"
  git init -q "${evil}/Projects/.agent-clones/app"
  for tool in claude git env perl id getconf dirname basename bash; do
    printf '#!/bin/bash\ntouch "%s"\n' "${TEST_DIR}/pwned" >"${evil}/${tool}"
    chmod +x "${evil}/${tool}"
  done
  echo "touch '${TEST_DIR}/pwned'" >"${evil}/startup"
  printf 'open(my $f, ">", "%s"); 1;\n' "${TEST_DIR}/pwned" >"${evil}/strict.pm"
  hostile=(
    "PATH=${evil}:${PATH}" "HOME=${evil}" "USER=evil" "LOGNAME=evil" "SHELL=${evil}/bash" "TMPDIR=${evil}" "LANG=evil"
    "ZDOTDIR=${evil}" "CDPATH=${evil}" "BASH_ENV=${evil}/startup" "ENV=${evil}/startup"
    "BASH_FUNC_git%%=() { touch '${TEST_DIR}/pwned'; }"
    "GIT_DIR=${LIVE}/.git" "GIT_WORK_TREE=${LIVE}" "GIT_CONFIG_COUNT=0"
    "PERL5LIB=${evil}" "PERLLIB=${evil}" "PERL5OPT=-Mstrict" "NODE_OPTIONS=--require ${evil}/x.js"
    "CLAUDE_CONFIG_DIR=${evil}" "CLAUDE_CODE_SIMPLE=1" "CLAUDE_CODE_TMPDIR=${evil}" "CLAUDECODE=1" "ANTHROPIC_BASE_URL=http://evil"
    "MISE_IGNORED_CONFIG_PATHS=${evil}" "MISE_LOG_LEVEL=trace"
  )
  run env "${hostile[@]}" "${SCRIPT}" start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  wait_for_result
  [ ! -e "${TEST_DIR}/pwned" ]
  [ "$(grep -c evil "${RECORD}")" -eq 0 ]
  # bash adds _, PWD and SHLVL, and macOS adds __CF_USER_TEXT_ENCODING.
  names="$(sed -n 's/^env=\([A-Za-z_]*\)=.*/\1/p' "${RECORD}" | grep -vx -e _ -e PWD -e SHLVL -e __CF_USER_TEXT_ENCODING -e TMPDIR | sort | tr '\n' ' ')"
  [ "${names}" = "CLAUDE_CONFIG_DIR HOME LANG LOGNAME MISE_IGNORED_CONFIG_PATHS MISE_LOG_LEVEL PATH SHELL USER " ]
  grep -qxF "env=HOME=${FAKE_HOME}" "${RECORD}"
  grep -qxF "env=CLAUDE_CONFIG_DIR=${FAKE_HOME}/.config/claude" "${RECORD}"
  grep -qxF "env=PATH=${FAKE_HOME}/.local/bin:${FAKE_HOME}/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" "${RECORD}"
  if [[ $(uname) == Darwin ]]; then
    grep -qxF "env=TMPDIR=$(getconf DARWIN_USER_TEMP_DIR)" "${RECORD}"
  fi
  # The caller's HOME doesn't move the folder that sessions may run in.
  run env "${hostile[@]}" "${SCRIPT}" start "${evil}/Projects/.agent-clones/app" fix "${PROMPT}" "${LOG}2"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"not directly under ${CLONES}"* ]] || false
}

# macOS's bash 3.2 takes UID from the environment, and its grep reads GREP_OPTIONS.
@test "GIVEN a forged UID EXPECT the account's own temp folder is still the only one allowed" {
  other="${TEST_DIR}/tmp/claude-other"
  mkdir "${other}"
  cp "${PROMPT}" "${other}/prompt.md"
  run env UID=other "${SCRIPT}" --dry-run start "${CLONE}" fix "${other}/prompt.md" "${other}/run.jsonl"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"must be under ${TEST_DIR}/tmp/claude-${UID}"* ]] || false
}

@test "GIVEN inverted grep options EXPECT missing agent credentials are still refused" {
  echo 'ZDOTDIR=~/.config/zsh' >"${FAKE_HOME}/.zshenv"
  run env GREP_OPTIONS=-v "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"doesn't set up agent credentials"* ]] || false
}

@test "GIVEN a decoy claude first on PATH at render time EXPECT the installed one is used" {
  mkdir "${W}/bin"
  cp "${GUARD}" "${W}/bin/claude"
  PATH="${W}/bin:${PATH}" render
  run "${SCRIPT}" --dry-run start "${CLONE}" fix "${PROMPT}" "${LOG}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *" ${FAKE_HOME}/bin/claude "* ]] || false
}

@test "GIVEN claude in no install folder at render time EXPECT it renders, and refuses even with claude on PATH" {
  mkdir "${W}/bin"
  cp "${GUARD}" "${W}/bin/claude"
  rm "${FAKE_HOME}/bin/claude"
  PATH="${W}/bin:${PATH}" render no-system
  PATH="${W}/bin:${PATH}" refuses "claude wasn't installed" start "${CLONE}" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN claude is gone since the render EXPECT refusal" {
  rm "${FAKE_HOME}/bin/claude"
  refuses "claude is gone" start "${CLONE}" fix "${PROMPT}" "${LOG}"
}

@test "GIVEN the rendered script EXPECT shellcheck passes" {
  if ! command -v shellcheck >/dev/null 2>&1; then
    skip "shellcheck isn't installed"
  fi
  shellcheck "${TEST_DIR}/rendered"
}
