#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE_PATH="${REPO_ROOT}/home/.chezmoiscripts/macOS/run_before_91b_retire-legacy-tailscale.sh.tmpl"
  TEST_TMPDIR="$(mktemp -d)"
  MOCK_BIN_DIR="${TEST_TMPDIR}/bin"
  mkdir -p "${MOCK_BIN_DIR}"

  export MOCK_CALLS_FILE="${TEST_TMPDIR}/calls"
  touch "${MOCK_CALLS_FILE}"

  cat >"${MOCK_BIN_DIR}/sudo" <<'EOF'
#!/bin/bash
[[ "$1" == "-n" || "$1" == "-v" ]] && exit 0
printf 'sudo %s\n' "$*" >>"${MOCK_CALLS_FILE:?}"
exec "$@"
EOF
  # MOCK_STUCK_LABELS: jobs bootout can't unload, so `print` still finds them.
  cat >"${MOCK_BIN_DIR}/launchctl" <<'EOF'
#!/bin/bash
label="${2#system/}"
stuck=0
[[ " ${MOCK_STUCK_LABELS:-} " == *" ${label} "* ]] && stuck=1
if [[ "$1" == print ]]; then
  # 0 loaded, 113 no such job (launchctl's own codes); MOCK_PRINT_FAILS: query errors.
  [[ -n "${MOCK_PRINT_FAILS:-}" ]] && exit 5
  [[ ${stuck} -eq 1 ]] && exit 0
  # MOCK_UNLOAD_LAG: after bootout, `print` still finds the job this many times.
  lag_file="${MOCK_CALLS_FILE}.lag.${label}"
  if [[ -f ${lag_file} ]]; then
    left="$(<"${lag_file}")"
    if ((left > 0)); then
      echo $((left - 1)) >"${lag_file}"
      exit 0
    fi
  fi
  exit 113
fi
[[ "$1" == bootout ]] && echo "${MOCK_UNLOAD_LAG:-0}" >"${MOCK_CALLS_FILE}.lag.${label}"
printf 'launchctl %s\n' "$*" >>"${MOCK_CALLS_FILE:?}"
[[ "$1" != bootout || ${stuck} -eq 0 ]]
EOF
  # MOCK_TAILSCALED_RUNNING set means a tailscaled process is still up;
  # MOCK_PGREP_STATUS makes pgrep itself fail with that exit code.
  # MOCK_EXIT_LAG: tailscaled is still running for this many pgrep calls.
  cat >"${MOCK_BIN_DIR}/pgrep" <<'EOF'
#!/bin/bash
[[ -z "${MOCK_PGREP_STATUS:-}" ]] || exit "${MOCK_PGREP_STATUS}"
if [[ -n "${MOCK_EXIT_LAG:-}" ]]; then
  lag_file="${MOCK_CALLS_FILE}.exitlag"
  [[ -f ${lag_file} ]] || echo "${MOCK_EXIT_LAG}" >"${lag_file}"
  left="$(<"${lag_file}")"
  ((left > 0)) || exit 1
  echo $((left - 1)) >"${lag_file}"
  exit 0
fi
[[ -n "${MOCK_TAILSCALED_RUNNING:-}" ]]
EOF
  # The sudo keepalive's `sleep 10` would otherwise hold bats' fds open.
  cat >"${MOCK_BIN_DIR}/sleep" <<'EOF'
#!/bin/bash
/bin/sleep 0.01
EOF
  chmod +x "${MOCK_BIN_DIR}"/*

  export PATH="${MOCK_BIN_DIR}:${PATH}"
  export CHEZMOI_LAUNCHCTL_BIN="${MOCK_BIN_DIR}/launchctl"
  export CHEZMOI_LAUNCHDAEMONS_DIR="${TEST_TMPDIR}/LaunchDaemons"
  export CHEZMOI_TAILNET_ROUTES_HELPER="${TEST_TMPDIR}/libexec/tailnet-routes"
  export CHEZMOI_RESOLVER_DIR="${TEST_TMPDIR}/resolver"
  mkdir -p "${CHEZMOI_LAUNCHDAEMONS_DIR}" "${TEST_TMPDIR}/libexec" "${CHEZMOI_RESOLVER_DIR}"

  # The standalone app's CLI; MOCK_APP_STATE is its BackendState, unset means not installed.
  export CHEZMOI_TAILSCALE_APP_CLI="${MOCK_BIN_DIR}/tailscale-app"
  cat >"${CHEZMOI_TAILSCALE_APP_CLI}" <<'EOF'
#!/bin/bash
[[ -n "${MOCK_APP_STATE:-}" ]] || exit 1
printf '{\n  "BackendState": "%s",\n' "${MOCK_APP_STATE}"
# The real status JSON goes on for a while after BackendState (peers, users).
# MOCK_APP_PEERS lines of it; a reader that stops early makes printf hit SIGPIPE.
for ((i = 0; i < ${MOCK_APP_PEERS:-0}; i++)); do
  printf '  "Peer%d": {"HostName": "host-%d", "Online": true},\n' "${i}" "${i}" || exit $?
done
printf '  "Self": {}\n}\n'
EOF
  chmod +x "${CHEZMOI_TAILSCALE_APP_CLI}"

  # brew mock: MOCK_CASK_INSTALLED set means the tailscale-app cask is installed.
  export CHEZMOI_BREW_BIN="${MOCK_BIN_DIR}/brew"
  cat >"${CHEZMOI_BREW_BIN}" <<'EOF'
#!/bin/bash
if [[ "$1" == unlink ]]; then
  printf 'brew %s\n' "$*" >>"${MOCK_CALLS_FILE:?}"
  exit 0
fi
[[ "$*" == "list --cask tailscale-app" && -n "${MOCK_CASK_INSTALLED:-}" ]]
EOF
  chmod +x "${CHEZMOI_BREW_BIN}"

  RENDERED_SCRIPT="${TEST_TMPDIR}/retire-legacy-tailscale.sh"
  render '{"personal": true}'
}

render() {
  printf '%s\n' "$1" >"${TEST_TMPDIR}/override.json"
  chezmoi_execute_template --override-data-file "${TEST_TMPDIR}/override.json" \
    <"${TEMPLATE_PATH}" >"${RENDERED_SCRIPT}"
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

run_script() {
  run env -u SSH_CONNECTION "$@" bash "${RENDERED_SCRIPT}"
}

@test "GIVEN brew tailscaled daemon and connected app EXPECT daemon booted out and plist removed" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script MOCK_APP_STATE=Running MOCK_CASK_INSTALLED=1

  [[ "${status}" -eq 0 ]] || false
  [[ "${output}" == *"Removed retired launch daemon sh.brew.tailscale."* ]] || false
  grep -qx "sudo ${CHEZMOI_LAUNCHCTL_BIN} bootout system/sh.brew.tailscale" "${MOCK_CALLS_FILE}"
  [[ ! -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
}

# On a real Mac the status JSON lists every peer after BackendState, so the
# CLI is still writing when a check that stops at the first match exits.
@test "GIVEN a connected app whose status lists many peers EXPECT daemon retired" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script MOCK_APP_STATE=Running MOCK_CASK_INSTALLED=1 MOCK_APP_PEERS=20000

  [[ "${status}" -eq 0 ]] || false
  [[ "${output}" == *"Removed retired launch daemon sh.brew.tailscale."* ]] || false
  [[ ! -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
}

# launchd can still list a job for a moment after bootout returns, and the
# daemon's tailscaled can take a moment to exit.
@test "GIVEN launchd lists the job briefly after bootout EXPECT plist removed in one apply" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script MOCK_APP_STATE=Running MOCK_CASK_INSTALLED=1 MOCK_UNLOAD_LAG=3

  [[ "${status}" -eq 0 ]] || false
  [[ "${output}" == *"Removed retired launch daemon sh.brew.tailscale."* ]] || false
  [[ ! -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
}

@test "GIVEN tailscaled exits shortly after its daemon is retired EXPECT apply continues" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script MOCK_APP_STATE=Running MOCK_CASK_INSTALLED=1 MOCK_EXIT_LAG=3

  [[ "${status}" -eq 0 ]] || false
  [[ "${output}" != *"tailscaled is still running"* ]] || false
}

@test "GIVEN legacy and install-system-daemon plists EXPECT both retired" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/homebrew.mxcl.tailscale.plist" \
    "${CHEZMOI_LAUNCHDAEMONS_DIR}/com.tailscale.tailscaled.plist"

  run_script MOCK_APP_STATE=Running MOCK_CASK_INSTALLED=1

  [[ "${status}" -eq 0 ]] || false
  [[ -z "$(ls -A "${CHEZMOI_LAUNCHDAEMONS_DIR}")" ]] || false
}

@test "GIVEN personal Mac without the app EXPECT brew tailscaled left in place" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script

  [[ "${status}" -eq 0 ]] || false
  [[ "${output}" == *"Keeping sh.brew.tailscale until"* ]] || false
  [[ -f "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
  run grep -q bootout "${MOCK_CALLS_FILE}"
  [[ "${status}" -ne 0 ]] || false
}

@test "GIVEN connected app not yet installed by the cask EXPECT brew tailscaled left in place" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script MOCK_APP_STATE=Running

  [[ "${status}" -eq 0 ]] || false
  [[ "${output}" == *"Keeping sh.brew.tailscale until"* ]] || false
  [[ -f "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
  run grep -q bootout "${MOCK_CALLS_FILE}"
  [[ "${status}" -ne 0 ]] || false
}

@test "GIVEN personal Mac with the app not signed in EXPECT brew tailscaled left in place" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script MOCK_APP_STATE=NeedsLogin

  [[ "${status}" -eq 0 ]] || false
  [[ -f "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
}

@test "GIVEN work Mac without the app EXPECT brew tailscaled retired" {
  render '{"personal": false}'
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script

  [[ "${status}" -eq 0 ]] || false
  [[ ! -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
}

@test "GIVEN brew tailscaled over SSH EXPECT daemon left running with guidance" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script SSH_CONNECTION="100.64.0.2 52000 100.64.0.1 22"

  [[ "${status}" -eq 0 ]] || false
  [[ "${output}" == *"Leaving sh.brew.tailscale running over SSH"* ]] || false
  [[ -f "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
  run grep -q bootout "${MOCK_CALLS_FILE}"
  [[ "${status}" -ne 0 ]] || false
}

@test "GIVEN work tailnet route helper EXPECT daemon and helper removed even over SSH" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/local.tailnet-routes.plist" "${CHEZMOI_TAILNET_ROUTES_HELPER}"

  run_script SSH_CONNECTION="10.0.0.2 52000 10.0.0.1 22"

  [[ "${status}" -eq 0 ]] || false
  grep -qx "sudo ${CHEZMOI_LAUNCHCTL_BIN} bootout system/local.tailnet-routes" "${MOCK_CALLS_FILE}"
  [[ ! -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/local.tailnet-routes.plist" ]] || false
  [[ ! -e "${CHEZMOI_TAILNET_ROUTES_HELPER}" ]] || false
}

@test "GIVEN tailnet resolvers EXPECT only chezmoi-managed ones removed" {
  printf '# managed by chezmoi: tailnet-dns\nnameserver 100.100.100.100\n' >"${CHEZMOI_RESOLVER_DIR}/tail1234.ts.net"
  printf '# managed by chezmoi: tailnet-dns\nsearch tail1234.ts.net\n' >"${CHEZMOI_RESOLVER_DIR}/search.tailnet-dns"
  printf 'nameserver 10.0.0.53\n' >"${CHEZMOI_RESOLVER_DIR}/corp.example"

  run_script

  [[ "${status}" -eq 0 ]] || false
  [[ "$(ls "${CHEZMOI_RESOLVER_DIR}")" == "corp.example" ]] || false
}

@test "GIVEN nothing to retire EXPECT silent no-op without sudo" {
  run_script

  [[ "${status}" -eq 0 ]] || false
  [[ -z "${output}" ]] || false
  [[ ! -s "${MOCK_CALLS_FILE}" ]] || false
}

# A keg `sudo brew services start` left partly root-owned. CHEZMOI_BREW_OWNER
# stands in for the user, so the test's own files count as someone else's.
# keg_removed and keg_kept check the outcome; the hook never chowns the keg.
make_root_owned_keg() {
  export CHEZMOI_BREW_PREFIX="${TEST_TMPDIR}/homebrew"
  mkdir -p "${CHEZMOI_BREW_PREFIX}/Cellar/tailscale/1.104.5/bin" "${CHEZMOI_BREW_PREFIX}/opt"
  touch "${CHEZMOI_BREW_PREFIX}/Cellar/tailscale/1.104.5/bin/tailscaled"
  ln -s ../Cellar/tailscale/1.104.5 "${CHEZMOI_BREW_PREFIX}/opt/tailscale"
}

keg_removed() {
  grep -qx "brew unlink tailscale" "${MOCK_CALLS_FILE}" &&
    grep -qx "sudo rm -rf ${CHEZMOI_BREW_PREFIX}/Cellar/tailscale ${CHEZMOI_BREW_PREFIX}/opt/tailscale" "${MOCK_CALLS_FILE}" &&
    [[ ! -e "${CHEZMOI_BREW_PREFIX}/Cellar/tailscale" && ! -L "${CHEZMOI_BREW_PREFIX}/opt/tailscale" ]]
}

keg_kept() {
  [[ -d "${CHEZMOI_BREW_PREFIX}/Cellar/tailscale" ]] && ! grep -q 'rm -rf .*tailscale\|chown' "${MOCK_CALLS_FILE}"
}

@test "GIVEN retired daemon and a root-owned tailscale keg EXPECT keg removed, never made writable" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"
  make_root_owned_keg

  run_script MOCK_APP_STATE=Running MOCK_CASK_INSTALLED=1 CHEZMOI_BREW_OWNER=nobody

  [[ "${status}" -eq 0 ]] || false
  keg_removed
}

@test "GIVEN daemon already gone on an earlier apply EXPECT root-owned keg still removed" {
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER=nobody

  [[ "${status}" -eq 0 ]] || false
  keg_removed
}

@test "GIVEN brew tailscaled kept for the app EXPECT keg left root-owned" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER=nobody

  [[ "${status}" -eq 0 ]] || false
  keg_kept
}

@test "GIVEN a keg the user already owns EXPECT keg left for Homebrew" {
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER="$(id -un)"

  [[ "${status}" -eq 0 ]] || false
  keg_kept
}

@test "GIVEN bootout fails and the job stays loaded EXPECT plist kept and keg left root-owned" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"
  make_root_owned_keg

  run_script MOCK_APP_STATE=Running MOCK_CASK_INSTALLED=1 CHEZMOI_BREW_OWNER=nobody \
    MOCK_STUCK_LABELS=sh.brew.tailscale

  [[ "${status}" -eq 0 ]] || false
  [[ -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
  [[ "${output}" != *"Removed retired launch daemon sh.brew.tailscale."* ]] || false
  keg_kept
}

@test "GIVEN a loaded tailscaled job with no plist EXPECT apply stopped before cleanup can remove the formula" {
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER=nobody MOCK_STUCK_LABELS=homebrew.mxcl.tailscale

  [[ "${status}" -ne 0 ]] || false
  [[ "${output}" == *"sudo launchctl bootout system/homebrew.mxcl.tailscale"* ]] || false
  keg_kept
}

@test "GIVEN tailscaled running with no daemon plist EXPECT apply stopped before cleanup can remove the formula" {
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER=nobody MOCK_TAILSCALED_RUNNING=1

  [[ "${status}" -ne 0 ]] || false
  [[ "${output}" == *"tailscaled is still running"* ]] || false
  keg_kept
}

@test "GIVEN pgrep fails with no daemon plist EXPECT keg kept and apply stopped" {
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER=nobody MOCK_PGREP_STATUS=3

  [[ "${status}" -ne 0 ]] || false
  [[ "${output}" == *"pgrep couldn't check whether tailscaled is running (exit 3)"* ]] || false
  keg_kept
}

@test "GIVEN tailscaled running with its daemon kept EXPECT apply continues" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"

  run_script MOCK_TAILSCALED_RUNNING=1

  [[ "${status}" -eq 0 ]] || false
  [[ -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
}

@test "GIVEN the route helper job won't unload EXPECT helper kept, keg left root-owned, apply stopped" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/local.tailnet-routes.plist" "${CHEZMOI_TAILNET_ROUTES_HELPER}"
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER=nobody MOCK_STUCK_LABELS=local.tailnet-routes

  [[ "${status}" -ne 0 ]] || false
  [[ -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/local.tailnet-routes.plist" ]] || false
  [[ -e "${CHEZMOI_TAILNET_ROUTES_HELPER}" ]] || false
  [[ "${output}" == *"sudo launchctl bootout system/local.tailnet-routes"* ]] || false
  keg_kept
}

@test "GIVEN the route helper and a root-owned keg EXPECT the helper unloaded before the keg is removed" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/local.tailnet-routes.plist" "${CHEZMOI_TAILNET_ROUTES_HELPER}"
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER=nobody

  [[ "${status}" -eq 0 ]] || false
  bootout_line=$(grep -n 'bootout system/local.tailnet-routes' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)
  rm_line=$(grep -n '^sudo rm -rf .*Cellar/tailscale' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)
  [[ -n ${bootout_line} && -n ${rm_line} && ${bootout_line} -lt ${rm_line} ]] || false
}

@test "GIVEN launchctl can't be queried and no plist EXPECT keg kept and apply stopped" {
  make_root_owned_keg

  run_script CHEZMOI_BREW_OWNER=nobody MOCK_PRINT_FAILS=1

  [[ "${status}" -ne 0 ]] || false
  [[ "${output}" == *"couldn't check"* ]] || false
  keg_kept
}

@test "GIVEN bootout runs but launchctl can't confirm the job is gone EXPECT plist kept and apply stopped" {
  touch "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist"
  make_root_owned_keg

  run_script MOCK_APP_STATE=Running MOCK_CASK_INSTALLED=1 CHEZMOI_BREW_OWNER=nobody MOCK_PRINT_FAILS=1

  [[ "${status}" -ne 0 ]] || false
  [[ -e "${CHEZMOI_LAUNCHDAEMONS_DIR}/sh.brew.tailscale.plist" ]] || false
  keg_kept
}
