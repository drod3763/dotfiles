#!/usr/bin/env bats

# The Linux and macOS write-agent-github-token scripts: the gates differ, the
# body is shared (.chezmoitemplates/write_agent_github_token.sh.tmpl).

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  RENDERED_SCRIPT="${BATS_TEST_TMPDIR}/write-agent-github-token.sh"
  TEST_HOME="${BATS_TEST_TMPDIR}/home"
  TOKEN_FILE="${TEST_HOME}/.config/gh-agent/token"
  MOCK_BIN_DIR="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${TEST_HOME}" "${MOCK_BIN_DIR}"

  # The op the rendered script runs; the render uses the one in helpers/bin.
  export MOCK_OP_CALLS_FILE="${BATS_TEST_TMPDIR}/op.calls"
  cat >"${MOCK_BIN_DIR}/op" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"${MOCK_OP_CALLS_FILE:?}"
printf '%s' "${MOCK_OP_TOKEN:-}"
exit "${MOCK_OP_STATUS:-0}"
MOCK
  chmod +x "${MOCK_BIN_DIR}/op"
}

# render FOLDER OS MODE PERSONAL TRANSIENT
# Always headless: the gate must not leave out a remote box with no screen.
render() {
  local config="${BATS_TEST_TMPDIR}/config.json" override="${BATS_TEST_TMPDIR}/override.json"
  printf '{"onepassword":{"mode":"%s"}}\n' "$3" >"${config}"
  printf '{"chezmoi":{"os":"%s"},"personal":%s,"transient":%s,"headless":true}\n' \
    "$2" "$4" "$5" >"${override}"
  # chezmoi needs a service account token in service mode, and refuses one in
  # account mode.
  local service_token=""
  [[ $3 != service ]] || service_token=ops_mock
  OP_SERVICE_ACCOUNT_TOKEN="${service_token}" chezmoi_execute_template \
    --config "${config}" --config-format json \
    --source "${REPO_ROOT}/home" --override-data-file "${override}" \
    <"${REPO_ROOT}/home/.chezmoiscripts/$1/run_onchange_after_96_write-agent-github-token.sh.tmpl" \
    >"${RENDERED_SCRIPT}"
}

# chezmoi doesn't run a script that renders to whitespace only.
renders_empty() {
  render "$@" || return 1
  ! grep -q '[^[:space:]]' "${RENDERED_SCRIPT}"
}

run_script() {
  run env HOME="${TEST_HOME}" PATH="${MOCK_BIN_DIR}:${PATH}" "$@" bash "${RENDERED_SCRIPT}"
}

mode_of() {
  python3 -I -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$1"
}

@test "GIVEN a headless personal Linux machine in service mode EXPECT a valid script" {
  render linux linux service true false
  [[ "$(head -n 1 "${RENDERED_SCRIPT}")" == '#!/bin/bash' ]] || false
  bash -n "${RENDERED_SCRIPT}"
}

@test "GIVEN a rendered script EXPECT only the token's hash in it, not its value" {
  local hash
  hash="$(python3 -I -c 'import hashlib; print(hashlib.sha256(b"sk-mock").hexdigest())')"
  render linux linux service true false
  grep -qx "# token sha256: ${hash}" "${RENDERED_SCRIPT}"
  run grep -F -e 'sk-mock' -e 'ops_mock' "${RENDERED_SCRIPT}"
  [ "${status}" -eq 1 ]

  render macOS darwin account true false
  grep -qx "# token sha256: ${hash}" "${RENDERED_SCRIPT}"
  run grep -F 'sk-mock' "${RENDERED_SCRIPT}"
  [ "${status}" -eq 1 ]
}

@test "GIVEN a machine outside the gate EXPECT the Linux script renders empty" {
  renders_empty linux linux service false false # not personal
  renders_empty linux linux service true true   # transient
  renders_empty linux linux account true false  # account mode
  renders_empty linux darwin service true false # not Linux
}

@test "GIVEN a machine outside the gate EXPECT the macOS script renders empty" {
  renders_empty macOS linux service true false
  renders_empty macOS darwin service true false
  renders_empty macOS darwin account false false
}

@test "GIVEN both platforms EXPECT the same commands" {
  render linux linux service true false
  grep -v '^#' "${RENDERED_SCRIPT}" >"${BATS_TEST_TMPDIR}/linux"
  render macOS darwin account true false
  grep -v '^#' "${RENDERED_SCRIPT}" >"${BATS_TEST_TMPDIR}/macos"
  [ -s "${BATS_TEST_TMPDIR}/linux" ]
  diff "${BATS_TEST_TMPDIR}/linux" "${BATS_TEST_TMPDIR}/macos"
}

@test "GIVEN 1Password returns a token EXPECT a 0600 file in a 0700 folder" {
  render linux linux service true false
  mkdir -p "${TEST_HOME}/.config/gh-agent"
  chmod 755 "${TEST_HOME}/.config/gh-agent"
  printf 'old' >"${TOKEN_FILE}"
  chmod 644 "${TOKEN_FILE}"

  run_script MOCK_OP_TOKEN=github_pat_new
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
  [ "$(<"${TOKEN_FILE}")" = github_pat_new ]
  [ "$(mode_of "${TOKEN_FILE}")" = 0o600 ]
  [ "$(mode_of "${TEST_HOME}/.config/gh-agent")" = 0o700 ]
  [ "$(ls -A "${TEST_HOME}/.config/gh-agent")" = token ]

  # It asks for the item in the Agent vault, by ID.
  run cat "${MOCK_OP_CALLS_FILE}"
  [ "${output}" = "item get xoz3xbpwjblx5fy2xqykjq57oy --vault iligr77fijqg2mogtygrgdxwfa --fields credential --reveal" ]
}

@test "GIVEN 1Password returns nothing or fails EXPECT an error and the old token kept" {
  render linux linux service true false
  mkdir -p "${TEST_HOME}/.config/gh-agent"
  printf 'old' >"${TOKEN_FILE}"

  run_script MOCK_OP_TOKEN=
  [ "${status}" -eq 1 ]
  [[ ${output} == *"1Password returned nothing"* ]] || false
  [ "$(<"${TOKEN_FILE}")" = old ]

  run_script MOCK_OP_STATUS=6
  [ "${status}" -eq 6 ]
  [ "$(<"${TOKEN_FILE}")" = old ]
  [ "$(ls -A "${TEST_HOME}/.config/gh-agent")" = token ]
}
