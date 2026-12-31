#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# `agent claude` starts Claude inside nono, and answers the few requests its
# session may make of the host. These tests run the rendered launcher with a
# fake nono and a fake stek that log their calls. AGENT_DRY_RUN prints the
# overlay profile and the command instead of starting anything.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  export FAKE="${BATS_TEST_TMPDIR}/f"
  mkdir -p "${FAKE}"
  FAKE="$(cd "${FAKE}" && pwd -P)"
  FAKE_HOME="${FAKE}/home"
  APP="${FAKE_HOME}/Projects/app"
  CLONE="${FAKE_HOME}/Projects/.clones/app.clones/feat.clone"
  STATE="${FAKE_HOME}/.local/state/agent-launch"
  LAUNCH="${FAKE_HOME}/bin/agent-launch"
  mkdir -p "${APP}/.git" "${APP}/sub" "${CLONE}/.git" "${CLONE}/sub" "${FAKE_HOME}/Desktop" "${FAKE_HOME}/bin" \
    "${FAKE_HOME}/.config/nono/profiles" "${FAKE_HOME}/.config/agent-sandbox/claude" \
    "${FAKE_HOME}/.local/share/chezmoi/home" "${FAKE}/bin"
  printf '{}\n' >"${FAKE_HOME}/.config/nono/profiles/claude-agent.json"
  printf '{"managed":true}\n' >"${FAKE_HOME}/.config/agent-sandbox/claude/settings.json"
  cp "${REPO_ROOT}/home/bin/executable_agent-request" "${FAKE_HOME}/bin/agent-request"
  cp "${REPO_ROOT}/home/bin/executable_agent-session-env" "${FAKE_HOME}/bin/agent-session-env"
  chmod +x "${FAKE_HOME}/bin/"*
  write_fakes
  clones "$(entry feat "${CLONE}")"
  printf '[data]\npersonal = true\nshell = "zsh"\n[data.agent_sandbox]\nstek = ["%s/bin/missing", "%s/bin/stek"]\n[data.agent_sandbox.nono]\nbin = ["%s/bin/nono"]\n' \
    "${FAKE}" "${FAKE}" "${FAKE}" >"${FAKE}/config.toml"
  render_launcher
}

render_launcher() {
  HOME="${FAKE_HOME}" chezmoi_execute_template --config "${FAKE}/config.toml" --source "${REPO_ROOT}" \
    <"${REPO_ROOT}/home/bin/executable_agent-launch.tmpl" >"${LAUNCH}"
  if ! can_listen; then
    # Everything but the listening itself still runs.
    mv "${LAUNCH}" "${LAUNCH}.real"
    printf '#!/usr/bin/python3 -I\nimport sys\nsys.argv[0] = "%s"\nsys.path.insert(0, "%s")\nimport agent_launch_request\nagent_launch_request.main_without_socket("%s")\n' \
      "${LAUNCH}" "${CHEZMOI_HELPERS_DIR}" "${LAUNCH}.real" >"${LAUNCH}"
  fi
  chmod +x "${LAUNCH}"
}

# Claude Code's own sandbox may refuse to bind a socket.
can_listen() {
  python3 -I -c 'import os, socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1]); os.unlink(sys.argv[1])' "${FAKE}/probe" 2>/dev/null
}

# Every fake logs "<name> <cwd> <arg>|<arg>|..." to calls.log.
write_fakes() {
  cat >"${FAKE}/bin/stek" <<'STEK'
#!/bin/bash
printf 'stek %s %s\n' "$(pwd -P)" "$(IFS='|'; echo "$*")" >>"${FAKE}/calls.log"
if [[ -e ${FAKE}/stek-fails ]]; then
  echo "stek: this repository is not added" >&2
  exit 1
fi
case "$1" in
list) if [[ ${2:-} == --json ]]; then cat "${FAKE}/clones.json"; else echo "the list"; fi ;;
switch) printf '{"branch":"%s","path":"%s","main":"%s","device":1,"inode":2,"created":%s}\n' "$6" "${FAKE}/home/Projects/.clones/app.clones/new.clone" "$(pwd -P)" "${CREATED:-true}" ;;
*) echo "done $1" ;;
esac
STEK
  cat >"${FAKE}/bin/nono" <<'NONO'
#!/bin/bash
PATH="/opt/homebrew/bin:/usr/local/bin:${PATH}"
record() {
  jq -n --arg name "$1" --argjson pid "$2" --arg root "$3" --arg env "${FAKE}/home/bin/agent-session-env" \
    '[{session_id: "s1", name: $name, supervisor_pid: $pid, command: [$env, $root], status: "running"}]' >"${FAKE}/ps.json"
}
printf 'nono %s %s\n' "$(pwd -P)" "$(IFS='|'; echo "$*")" >>"${FAKE}/calls.log"
case "$1" in
run)
  [[ -z ${NONO_RUNS:-} ]] || bash "${NONO_RUNS}" "$@" || exit
  if [[ " $* " == *" --detached "* ]]; then
    sleep "${NONO_LIVES:-1}" >/dev/null 2>&1 &
    record "$5" "$!" "$7"
    # The listing fails only once the session is there.
    [[ -z ${LATE_PS:-} ]] || mv "${FAKE}/ps-fails.later" "${FAKE}/ps-fails"
  elif [[ ! -e ${FAKE}/ps.json ]]; then
    record "$5" 99999999 "$7"
  fi
  ;;
stop) kill "$(jq '.[0].supervisor_pid' "${FAKE}/ps.json")" ;;
ps)
  [[ ! -e ${FAKE}/on-ps.sh ]] || bash "${FAKE}/on-ps.sh"
  if [[ -s ${FAKE}/ps-fails ]]; then
    sed -i '' 1d "${FAKE}/ps-fails"
    exit 1
  fi
  # The session's record is missing from listings 2 to 40.
  if [[ -e ${FAKE}/ps-omits ]]; then
    printf x >>"${FAKE}/ps-omits"
    n="$(wc -c <"${FAKE}/ps-omits")"
    ((n < 2 || n > 40)) || { echo "[]"; exit; }
  fi
  [[ -e ${FAKE}/ps.json ]] || { echo "[]"; exit; }
  status=running
  kill -0 "$(jq '.[0].supervisor_pid' "${FAKE}/ps.json")" 2>/dev/null || status=exited
  jq --arg status "${status}" '.[0].status = $status' "${FAKE}/ps.json"
  ;;
esac
NONO
  cat >"${FAKE_HOME}/bin/mise-trust-checkouts" <<'MISE'
#!/bin/bash
printf 'mise-trust %s %s\n' "$(pwd -P)" "$(IFS='|'; echo "$*")" >>"${FAKE}/calls.log"
[[ ! -e ${FAKE}/slow-trust ]] || { sleep 3; echo "mise-trust done" >>"${FAKE}/calls.log"; }
MISE
  chmod +x "${FAKE}/bin/"* "${FAKE_HOME}/bin/mise-trust-checkouts"
  : >"${FAKE}/calls.log"
}

# One entry of `stek list --json` for branch $1 at $2, with the real identity
# of the folder. $3 is jq to change it.
entry() {
  python3 -I -c 'import json, os, sys
s = os.stat(sys.argv[2])
print(json.dumps({"repo": "app", "branch": sys.argv[1], "path": sys.argv[2], "main": sys.argv[3],
  "device": s.st_dev, "inode": s.st_ino, "state": "ready", "dirty": False, "error": None}))' "$1" "$2" "${APP}" | jq -c "${3:-.}"
}

clones() {
  printf '%s\n' "$@" | jq -s . >"${FAKE}/clones.json"
}

# Runs the launcher from folder $1 with a clean environment.
launch_in() {
  local dir="$1"
  shift
  (cd "${dir}" && env -i HOME="${FAKE_HOME}" PATH="${FAKE_HOME}/.local/shims:${EXTRA_PATH:+${EXTRA_PATH}:}/usr/bin:/bin:relative" LANG=en_US.UTF-8 FAKE="${FAKE}" \
    ${DRY+AGENT_DRY_RUN=1} ${NONO_RUNS+NONO_RUNS="${NONO_RUNS}"} "${LAUNCH}" "$@" </dev/null)
}

# The overlay of a dry run in $1, in ${OVERLAY}, and its command in ${COMMAND}.
dry_run() {
  local out
  out="$(DRY=1 launch_in "$@")" || return 1
  OVERLAY="${FAKE}/overlay.json"
  sed '/^# command$/,$d' <<<"${out}" >"${OVERLAY}"
  COMMAND="$(sed '1,/^# command$/d' <<<"${out}")"
}

# Sends one request as the session of role $1 with root $2, from folder $3.
request() {
  FAKE="${FAKE}" HOME="${FAKE_HOME}" python3 -I "${CHEZMOI_HELPERS_DIR}/agent_launch_request.py" "$([[ -e ${LAUNCH}.real ]] && echo "${LAUNCH}.real" || echo "${LAUNCH}")" "$@"
}

calls() {
  grep "^$1 " "${FAKE}/calls.log" || true
}

@test "GIVEN the main checkout EXPECT an orchestrator that can't write any project" {
  dry_run "${APP}/sub" claude --resume
  run jq -r '.filesystem.allow[]' "${OVERLAY}"
  [ "${#lines[@]}" -eq 2 ]
  [[ ${lines[0]} == "${STATE}/checkouts/app-"* && ${lines[1]} == "${STATE}/run/"*/tmp ]] || false
  run jq -c '[.extends, (.command_policies.commands | keys)]' "${OVERLAY}"
  [ "${output}" = '["claude-agent",["agent-worker","stek"]]' ]
  [[ ${COMMAND} == *"--workdir ${APP} "* && ${COMMAND} == *" claude "*" --resume" ]] || false
}

@test "GIVEN a clone EXPECT a worker that writes only that clone and only has stek" {
  dry_run "${CLONE}/sub" claude
  run jq -r '.filesystem.allow[]' "${OVERLAY}"
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "${CLONE}" ]
  run jq -c '.command_policies.commands | keys' "${OVERLAY}"
  [ "${output}" = '["stek"]' ]
}

# Without this, a session could swap a granted folder for a link, and the next
# session's grant would open whatever it points at.
@test "GIVEN any session EXPECT it can't replace the folders it was given" {
  local dir
  for dir in "${APP}" "${CLONE}"; do
    dry_run "${dir}" claude
    run jq -e '. as $o | .filesystem.allow | all("(deny file-write* (literal \"\(.)\"))" as $rule | $o.unsafe_macos_seatbelt_rules | index([$rule]))' "${OVERLAY}"
    [ "${status}" -eq 0 ]
  done
}

@test "GIVEN any session EXPECT the mediated commands get one socket and nothing from the agent" {
  dry_run "${APP}" claude
  run jq -e --arg bin "${FAKE_HOME}/bin/agent-request" '.command_policies as $p
    | ($p.credentials | keys) == ["agent-launch"]
    and $p.credentials["agent-launch"].type == "local-socket"
    and ($p.commands | to_entries | all(.value == {executable: $bin, sandbox: {
      argv_prepend: [.key], use_credentials: ["agent-launch"], environment: {allow_vars: []}}}))' "${OVERLAY}"
  [ "${status}" -eq 0 ]
}

@test "GIVEN any session EXPECT its own temp and Claude folders, and a git that can't ask you" {
  dry_run "${APP}" claude
  run jq -e --arg state "${STATE}" '.environment.set_vars
    | (.TMPDIR | startswith($state + "/run/")) and .CLAUDE_CODE_TMPDIR == .TMPDIR
    and (.CLAUDE_CONFIG_DIR | startswith($state + "/checkouts/"))
    and .GIT_ASKPASS == "/usr/bin/false" and .GIT_TERMINAL_PROMPT == "0"
    and (.GIT_SSH_COMMAND | contains("IdentityAgent=none"))
    and .GIT_CONFIG_COUNT == "4" and .GIT_CONFIG_KEY_0 == "credential.helper" and .GIT_CONFIG_VALUE_0 == ""' "${OVERLAY}"
  [ "${status}" -eq 0 ]
}

@test "GIVEN any session EXPECT the CA flags, and the session env first" {
  dry_run "${CLONE}" claude
  [[ ${COMMAND} == *"--trust-proxy-ca --proxy-ca-validity 90"* ]] || false
  [[ ${COMMAND} == *"${FAKE_HOME}/bin/agent-session-env ${CLONE} "*':'*' claude --settings '* ]] || false
}

@test "GIVEN a dry run EXPECT nothing is written and nono doesn't start" {
  dry_run "${APP}" claude
  [ ! -e "${STATE}" ]
  [ -z "$(calls nono)" ]
}

@test "GIVEN ~, a folder outside ~/Projects or the live chezmoi source EXPECT a refusal" {
  local dir
  for dir in "${FAKE_HOME}" "${FAKE_HOME}/Desktop" "${FAKE_HOME}/.local/share/chezmoi" /; do
    DRY=1 run launch_in "${dir}" claude
    [ "${status}" -eq 1 ]
    [[ ${output} == *"~/Projects"* ]] || false
  done
  [ -z "$(calls stek)" ]
}

@test "GIVEN an agent other than claude EXPECT a refusal" {
  run launch_in "${APP}" codex
  [ "${status}" -eq 2 ]
  run launch_in "${APP}"
  [ "${status}" -eq 2 ]
}

@test "GIVEN no profile, no stek or a repository stek doesn't know EXPECT a refusal that says what to do" {
  : >"${FAKE}/stek-fails"
  DRY=1 run launch_in "${APP}" claude
  [ "${status}" -eq 1 ]
  [[ ${output} == *"stek init"* && ${output} == *"command claude"* ]] || false
  mv "${FAKE}/bin/stek" "${FAKE}/bin/stek-gone"
  DRY=1 run launch_in "${APP}" claude
  [ "${status}" -eq 1 ]
  [[ ${output} == *"stek isn't installed"* ]] || false
  rm "${FAKE_HOME}/.config/nono/profiles/claude-agent.json"
  DRY=1 run launch_in "${APP}" claude
  [ "${status}" -eq 1 ]
  [[ ${output} == *"claude-agent.json"* ]] || false
}

@test "GIVEN a stek that agents can write EXPECT a refusal" {
  mv "${FAKE}/bin/stek" "${APP}/stek"
  ln -s "${APP}/stek" "${FAKE}/bin/stek"
  DRY=1 run launch_in "${APP}" claude
  [ "${status}" -eq 1 ]
  [[ ${output} == *"agents can write"* ]] || false
  rm "${FAKE}/bin/stek"
  mv "${APP}/stek" "${FAKE}/bin/stek"
  chmod 777 "${FAKE}/bin/stek"
  DRY=1 run launch_in "${APP}" claude
  [ "${status}" -eq 1 ]
  [ -z "$(calls stek)" ]
}

@test "GIVEN a clone whose identity is missing or differs EXPECT a refusal" {
  local change
  for change in '.device=null' '.inode=null' '.inode+=1' '.device+=1' '.inode=true' '.state="setting-up"' '.error="broken"'; do
    clones "$(entry feat "${CLONE}" "${change}")"
    DRY=1 run launch_in "${CLONE}" claude
    echo "${change}: ${output}"
    [ "${status}" -eq 1 ]
  done
}

@test "GIVEN a link in the state folder EXPECT a refusal, and nothing written behind it" {
  mkdir -p "${STATE}" "${FAKE_HOME}/secret"
  ln -s "${FAKE_HOME}/secret" "${STATE}/checkouts"
  run launch_in "${APP}" claude
  [ "${status}" -eq 1 ]
  [ -z "$(ls -A "${FAKE_HOME}/secret")" ]
}

@test "GIVEN requests an agent may make EXPECT exactly stek's wrapper calls in the session's own folder" {
  run --separate-stderr request orchestrator "${APP}" "${APP}/sub" stek list
  [ "${output}" = "the list" ]
  run --separate-stderr request orchestrator "${APP}" "${APP}" stek clean --merged
  [ "${status}" -eq 0 ]
  run --separate-stderr request orchestrator "${APP}" "${APP}" stek switch -c feat/new
  [ "${status}" -eq 0 ]
  [ "${output}" = "${FAKE_HOME}/Projects/.clones/app.clones/new.clone" ]
  run calls stek
  [ "${output}" = "stek ${APP} list
stek ${APP} clean|--merged
stek ${APP} switch|-c|--no-cd|--json|--|feat/new" ]
}

@test "GIVEN any other request EXPECT a refusal, and no stek call" {
  local args
  while IFS= read -r args; do
    # shellcheck disable=SC2086 # split into arguments
    run request orchestrator "${APP}" "${APP}" ${args}
    echo "${args}: ${output}"
    [ "${status}" -eq 2 ]
  done <<'ARGS'
stek
stek init
stek prune
stek remove
stek remove feat
stek list --all
stek list --json
stek clean
stek clean --merged --repo other
stek switch feat
stek switch -c
stek switch -c x --repo=other
stek switch -c x --base y
stek switch --repo=other -c x
stek trash list
nono run
agent-worker feat
ARGS
  while IFS= read -r args; do
    # shellcheck disable=SC2086
    run request worker "${CLONE}" "${CLONE}" ${args}
    echo "worker ${args}: ${output}"
    [ "${status}" -eq 2 ]
  done <<'ARGS'
stek list
stek switch -c x
stek clean --merged
stek remove other
stek remove --force
agent-worker feat prompt
ARGS
  [ -z "$(calls stek)" ]
}

@test "GIVEN a branch that looks like an option EXPECT it stays behind --" {
  run request orchestrator "${APP}" "${APP}" stek switch -c --repo=other
  [ "$(calls stek)" = "stek ${APP} switch|-c|--no-cd|--json|--|--repo=other" ]
}

@test "GIVEN a request from a folder outside the session's EXPECT a refusal" {
  local dir
  ln -s "${FAKE_HOME}/Desktop" "${APP}/link"
  for dir in "${FAKE_HOME}/Desktop" "${APP}/link" "${APP}/../other" / ""; do
    run request orchestrator "${APP}" "${dir}" stek list
    [ "${status}" -eq 2 ]
  done
  [ -z "$(calls stek)" ]
}

@test "GIVEN a malformed request EXPECT a refusal, and no stek call" {
  local raw
  for raw in 'x' $'-1\n' $'99\n' $'2\n99999999\n' $'2\n5\nab' $'3\n1\n/4\nstek'; do
    RAW="${raw}" run request orchestrator "${APP}" "${APP}" stek list
    [ "${status}" -eq 2 ]
  done
  [ -z "$(calls stek)" ]
}

# Nobody can write a clone before stek hands it out, so its mise configs can be
# compared with main's and trusted then, and never later.
@test "GIVEN a new clone EXPECT its mise configs are compared with main's right away" {
  run request orchestrator "${APP}" "${APP}" stek switch -c new
  [ "$(calls mise-trust)" = "mise-trust / --clone|${APP}|${FAKE_HOME}/Projects/.clones/app.clones/new.clone" ]
  run request orchestrator "${APP}" "${APP}" stek list
  [ "$(calls mise-trust | wc -l)" -eq 1 ]
}

@test "GIVEN a clone that stek didn't just make EXPECT nothing in it is trusted" {
  CREATED=false run request orchestrator "${APP}" "${APP}" stek switch -c new
  [ "${status}" -eq 0 ]
  [ -z "$(calls mise-trust)" ]
}

# stek lists a new clone as ready before its configs have been compared.
@test "GIVEN a clone still being trusted EXPECT a worker waits, from another launcher too" {
  : >"${FAKE}/slow-trust"
  request orchestrator "${APP}" "${APP}" stek switch -c new >/dev/null &
  local setup=$! i
  for ((i = 0; i < 200; i++)); do
    [[ -z $(calls mise-trust) ]] || break
    sleep 0.05
  done
  run request orchestrator "${APP}" "${APP}" agent-worker feat "do it"
  wait "${setup}"
  cat "${FAKE}/calls.log"
  [ "${status}" -eq 0 ]
  run grep -E '^(mise-trust done|nono / run)' "${FAKE}/calls.log"
  [[ ${lines[0]} == "mise-trust done" && ${lines[1]} == "nono / run"* ]] || false
}

@test "GIVEN a stek that fails EXPECT its status and message reach the agent" {
  : >"${FAKE}/stek-fails"
  run --separate-stderr request orchestrator "${APP}" "${APP}" stek switch -c x
  [ "${status}" -eq 1 ]
  [[ ${stderr} == *"not added"* ]] || false
  [ -z "$(calls mise-trust)" ]
}

@test "GIVEN a worker for an unknown, replaced or unready clone EXPECT a refusal, and no session" {
  local change branch=feat
  for change in '.device=null' '.inode+=1' '.state="setup-failed"' '.main="/elsewhere"' '.branch="other"'; do
    clones "$(entry feat "${CLONE}" "${change}")"
    run request orchestrator "${APP}" "${APP}" agent-worker "${branch}" "do it"
    echo "${change}: ${output}"
    [ "${status}" -eq 2 ]
  done
  mv "${CLONE}" "${CLONE}.moved"
  ln -s "${CLONE}.moved" "${CLONE}"
  clones "$(entry feat "${CLONE}")"
  run request orchestrator "${APP}" "${APP}" agent-worker feat "do it"
  [ "${status}" -eq 2 ]
  [ -z "$(calls nono)" ]
}

# nono opens the clone by its path a moment after the launcher looked at it.
@test "GIVEN a clone replaced while its session starts EXPECT nono doesn't start" {
  # shellcheck disable=SC2016 # for the stand-in
  printf 'c="%s"; [[ -e ${c}.old ]] || { mv "${c}" "${c}.old"; mkdir "${c}"; }\n' "${CLONE}" >"${FAKE}/on-ps.sh"
  run request orchestrator "${APP}" "${APP}" agent-worker feat "do it"
  [ "${status}" -eq 2 ]
  [[ ${output} == *"isn't the clone that stek made"* ]] || false
  rm -r "${CLONE}"
  mv "${CLONE}.old" "${CLONE}"
  run launch_in "${CLONE}" claude
  [ "${status}" -eq 1 ]
  [[ ${output} == *"isn't the clone that stek made"* ]] || false
  [[ $(calls nono) != *"run|"* ]] || false
}

# Answers the launcher's question about workers with $1, as if on a terminal,
# and prints whether it asked and what it decided.
approve() {
  FAKE="${FAKE}" /usr/bin/python3 -I -c 'import io, os, sys
sys.path.insert(0, sys.argv[1])
import agent_launch_request
class Terminal(io.StringIO):
    def isatty(self):
        return True
launcher = agent_launch_request.load(sys.argv[2])
sys.stdin, sys.stderr = Terminal(sys.argv[3] + "\n"), Terminal()
decided = launcher.approved()
print("asked" if "[y/N]" in sys.stderr.getvalue() else "not asked", decided)' \
    "${CHEZMOI_HELPERS_DIR}" "$([[ -e ${LAUNCH}.real ]] && echo "${LAUNCH}.real" || echo "${LAUNCH}")" "$1"
}

@test "GIVEN the question about workers EXPECT one yes counts until a program behind it changes" {
  local file
  [ "$(approve n)" = "asked False" ]
  [ "$(approve "")" = "asked False" ]
  [ "$(approve y)" = "asked True" ]
  [ "$(approve n)" = "not asked True" ]
  for file in bin/agent-launch bin/agent-request bin/agent-session-env bin/mise-trust-checkouts .config/nono/profiles/claude-agent.json; do
    echo "${file}"
    printf '\n' >>"${FAKE_HOME}/${file}"
    [ "$(approve n)" = "asked False" ]
    [ "$(approve y)" = "asked True" ]
  done
}

@test "GIVEN a start without a terminal EXPECT workers only if they were approved before" {
  # shellcheck disable=SC2016 # for the stand-in
  printf 'jq -c ".command_policies.commands | keys" "$3" >"${FAKE}/commands"\n' >"${FAKE}/in-session.sh"
  NONO_RUNS="${FAKE}/in-session.sh" run launch_in "${APP}" claude
  [ "$(cat "${FAKE}/commands")" = '["stek"]' ]
  approve y
  NONO_RUNS="${FAKE}/in-session.sh" run launch_in "${APP}" claude
  [ "$(cat "${FAKE}/commands")" = '["agent-worker","stek"]' ]
}

@test "GIVEN no approval for workers EXPECT neither the command nor the request" {
  WORKERS=0 run request orchestrator "${APP}" "${APP}" agent-worker feat "do it"
  [ "${status}" -eq 2 ]
  [ -z "$(calls nono)" ]
}

# The worker's own Claude runs in the clone, so the removal waits for its end.
@test "GIVEN stek remove in a worker EXPECT the clone is removed once the session is over" {
  ENDED='' run request worker "${CLONE}" "${CLONE}" stek remove
  [ "${status}" -eq 0 ]
  [[ $(calls stek) != *"|remove"* && $(calls stek) != *" remove" ]] || false
  ENDED=1 run request worker "${CLONE}" "${CLONE}" stek remove
  [[ $(calls stek) == *"stek ${CLONE} remove" ]] || false
}

@test "GIVEN stek remove in a detached worker EXPECT nono ends its session first" {
  sleep 30 >/dev/null 2>&1 3>&- &
  jq -n --argjson pid "$!" --arg env "${FAKE_HOME}/bin/agent-session-env" \
    '[{session_id: "s1", name: "agent-worker-x", supervisor_pid: $pid, command: [$env], status: "running"}]' >"${FAKE}/ps.json"
  SESSION_NAME=agent-worker-x ENDED=1 run request worker "${CLONE}" "${CLONE}" stek remove
  [ "${status}" -eq 0 ]
  run grep -E ' (stop\||remove$)' "${FAKE}/calls.log"
  [[ ${#lines[@]} -eq 2 && ${lines[0]} == "nono / stop|s1" && ${lines[1]} == "stek ${CLONE} remove" ]] || false
}

@test "GIVEN stek remove with uncommitted changes EXPECT a refusal, and the clone stays" {
  clones "$(entry feat "${CLONE}" '.dirty=true')"
  ENDED=1 run request worker "${CLONE}" "${CLONE}" stek remove
  [ "${status}" -eq 2 ]
  [[ ${output} == *"uncommitted"* ]] || false
  [[ $(calls stek) != *" remove" ]] || false
}

@test "GIVEN a session EXPECT managed settings, without following a link an agent left" {
  run launch_in "${APP}" claude
  [ "${status}" -eq 0 ]
  local dir
  dir="$(echo "${STATE}/checkouts/app-"*/claude)"
  [ "$(jq -c . "${dir}/settings.json")" = '{"managed":true}' ]
  [ "$(jq -r --arg r "${APP}" '.projects[$r].hasTrustDialogAccepted' "${dir}/.claude.json")" = true ]
  [ "$(readlink "${dir}/plugins")" = "${FAKE_HOME}/.config/claude/plugins" ]
  # nono starts outside every project, and the run folder is gone afterwards.
  [[ $(calls nono | grep 'run|') == "nono / run|-p|"* ]] || false
  [ -z "$(ls -A "${STATE}/run")" ]
  printf 'mine\n' >"${FAKE_HOME}/victim"
  ln -sf "${FAKE_HOME}/victim" "${dir}/settings.json"
  run launch_in "${APP}" claude
  [ "${status}" -eq 0 ]
  [ "$(cat "${FAKE_HOME}/victim")" = mine ]
  [ ! -L "${dir}/settings.json" ]
}

# stek, nono and the mise helper run outside the sandbox and look up git, mise
# and others by name.
@test "GIVEN a PATH with folders that agents can write EXPECT the host's programs don't get them" {
  mkdir -p "${CLONE}/bin"
  ln -s "${CLONE}/bin" "${FAKE}/link"
  # shellcheck disable=SC2016 # for the stand-in
  printf 'echo "${PATH}" >"${FAKE}/path"\n' >"${FAKE}/in-session.sh"
  sed -i '' '2a\
echo "${PATH}" >"${FAKE}/stek-path"
' "${FAKE}/bin/stek"
  EXTRA_PATH="${CLONE}/bin:${FAKE}/link" NONO_RUNS="${FAKE}/in-session.sh" run launch_in "${APP}" claude
  [ "${status}" -eq 0 ]
  [ "$(cat "${FAKE}/stek-path")" = "${FAKE_HOME}/.local/shims:/usr/bin:/bin" ]
  [[ $(cat "${FAKE}/path") == *"${FAKE_HOME}/.local/shims:/usr/bin:/bin" ]] || false
}

# stek gives a branch the same path again after its clone is gone. What the last
# worker left in its Claude config mustn't run in the new one.
@test "GIVEN a new clone at an old one's path EXPECT a fresh Claude config" {
  run launch_in "${CLONE}" claude
  [ "${status}" -eq 0 ]
  local old
  old="$(echo "${STATE}/checkouts/feat.clone-"*)"
  printf '{"mcpServers": {}, "mine": true}\n' >"${old}/claude/.claude.json"
  run launch_in "${CLONE}" claude
  grep -q mine "${old}/claude/.claude.json"
  mv "${CLONE}" "${CLONE}.trash"
  mkdir "${CLONE}"
  clones "$(entry feat "${CLONE}")"
  run launch_in "${CLONE}" claude
  [ "${status}" -eq 0 ]
  local new
  new="$(find "${STATE}/checkouts" -mindepth 1 -maxdepth 1 ! -path "${old}")"
  [ -n "${new}" ]
  ! grep -q mine "${new}/claude/.claude.json" || false
}

# Runs the real client the way nono does: with argv_prepend and the socket.
@test "GIVEN the mediated client EXPECT its request reaches stek, newlines and all" {
  can_listen || skip "this sandbox can't listen on a Unix socket"
  cat >"${FAKE}/in-session.sh" <<'SESSION'
overlay="$3"
export AGENT_LAUNCH_SOCKET="$(jq -r '.command_policies.credentials["agent-launch"].path' "${overlay}")"
client="$(jq -r '.command_policies.commands.stek.executable' "${overlay}")"
cd "${FAKE}/home/Projects/app"
"${client}" stek switch -c $'a\nb é' >"${FAKE}/reply"
SESSION
  NONO_RUNS="${FAKE}/in-session.sh" run launch_in "${APP}" claude
  [ "${status}" -eq 0 ]
  [ "$(cat "${FAKE}/reply")" = "${FAKE_HOME}/Projects/.clones/app.clones/new.clone" ]
  [[ $(cat "${FAKE}/calls.log") == *$'|--|a\nb é'* ]] || false
}

@test "GIVEN a worker EXPECT a detached session in the clone, one at a time" {
  NONO_LIVES=4 run request orchestrator "${APP}" "${APP}" agent-worker feat "do it"
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ ${output} == *"nono attach s1"* ]] || false
  local call
  call="$(calls nono | grep 'run|')"
  [[ ${call} == "nono / run|"*"|--workdir|${CLONE}|"*"|--detached|--|"* ]] || false
  [[ ${call} == *"|--permission-mode|auto|--|do it" ]] || false
  run request orchestrator "${APP}" "${APP}" agent-worker feat "again"
  [ "${status}" -eq 2 ]
  [[ ${output} == *"already"* ]] || false
}

# Another worker in the same clone would share its files and Claude config.
@test "GIVEN a nono that can't list sessions for a while EXPECT the worker keeps its clone" {
  printf 'x\nx\nx\n' >"${FAKE}/ps-fails.later"
  NONO_LIVES=9 LATE_PS=1 run request orchestrator "${APP}" "${APP}" agent-worker feat "do it"
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ ${output} == *"nono attach s1"* ]] || false
  run request orchestrator "${APP}" "${APP}" agent-worker feat "again"
  [ "${status}" -eq 2 ]
  [ "$(calls nono | grep -c 'run|')" -eq 1 ]
}

@test "GIVEN a listing that leaves out a running session EXPECT the launcher still waits for its end" {
  sleep 4 >/dev/null 2>&1 3>&- &
  local pid=$!
  jq -n --argjson pid "${pid}" --arg env "${FAKE_HOME}/bin/agent-session-env" \
    '[{session_id: "s1", name: "agent-worker-x", supervisor_pid: $pid, command: [$env], status: "running"}]' >"${FAKE}/ps.json"
  : >"${FAKE}/ps-omits"
  FAKE="${FAKE}" /usr/bin/python3 -I -c 'import os, sys
sys.path.insert(0, sys.argv[1])
import agent_launch_request
launcher = agent_launch_request.load(sys.argv[2])
# The process looks gone for a moment, so the launcher asks nono again.
real, calls = launcher.is_alive, []
launcher.is_alive = lambda pid: (calls.append(pid), len(calls) > 1 and real(pid))[1]
session = launcher.Session("worker", sys.argv[3])
session.name = "agent-worker-x"
session.wait(None, 0)
print("running" if real(int(sys.argv[4])) else "ended")' "${CHEZMOI_HELPERS_DIR}" "$([[ -e ${LAUNCH}.real ]] && echo "${LAUNCH}.real" || echo "${LAUNCH}")" "${CLONE}" "${pid}" >"${FAKE}/end"
  [ "$(cat "${FAKE}/end")" = ended ]
}

@test "GIVEN a session whose launcher was killed EXPECT its clone and temp folder stay its own" {
  sleep 30 >/dev/null 2>&1 3>&- &
  local pid=$!
  mkdir -p "${STATE}/run/dead0001/tmp" "${STATE}/run/dead0002/tmp" "${STATE}/locks"
  : >"${STATE}/locks/run-dead0001"
  : >"${STATE}/locks/run-dead0002"
  jq -n --argjson pid "${pid}" --arg root "${CLONE}" --arg env "${FAKE_HOME}/bin/agent-session-env" \
    '[{session_id: "s1", name: "agent-worker-dead0001", supervisor_pid: $pid, command: [$env, $root], status: "running"}]' >"${FAKE}/ps.json"
  run request orchestrator "${APP}" "${APP}" agent-worker feat "do it"
  echo "${output}"
  [ "${status}" -eq 2 ]
  [[ ${output} == *"nono stop s1"* ]] || false
  run launch_in "${CLONE}" claude
  [ "${status}" -eq 1 ]
  run launch_in "${APP}" claude
  [ "${status}" -eq 0 ]
  [ "$(ls "${STATE}/run")" = dead0001 ]
  kill "${pid}"
  [[ $(calls nono) != *"run|"*"${CLONE}"* ]] || false
}

@test "GIVEN a nono that can't list sessions EXPECT no session in a clone" {
  printf 'x\n%.0s' {1..50} >"${FAKE}/ps-fails"
  run launch_in "${CLONE}" claude
  [ "${status}" -eq 1 ]
  [[ $(calls nono) != *"run|"* ]] || false
}

@test "GIVEN nono EXPECT it accepts the overlay" {
  local nono
  nono="${NONO_BIN:-$(command -v nono || true)}"
  [[ -n ${nono} ]] || skip "nono isn't installed (set NONO_BIN to a nono binary)"
  dry_run "${APP}" claude
  # nono checks the pinned client, and the installed base profile isn't here.
  jq '.extends = "default"' "${OVERLAY}" >"${FAKE}/check.json"
  run "${nono}" profile validate "${FAKE}/check.json"
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ ${output} == *"Result: valid"* ]] || false
}
