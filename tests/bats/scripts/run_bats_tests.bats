#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  RUN_SCRIPT="${REPO_ROOT}/scripts/run_bats_tests.sh"

  TEST_TMPDIR="$(mktemp -d)"
  export HOME="${TEST_TMPDIR}/home"
  MOCK_BIN_DIR="${TEST_TMPDIR}/bin"
  mkdir -p "${HOME}/.local/bin" "${MOCK_BIN_DIR}"
  printf 'real\n' >"${HOME}/.local/bin/chezmoi"

  # Stands in for the suite: does what MOCK_SUITE says, then exits.
  cat >"${MOCK_BIN_DIR}/bats" <<'MOCK'
#!/usr/bin/env bash
eval "${MOCK_SUITE:-}"
exit "${MOCK_BATS_STATUS:-0}"
MOCK
  chmod +x "${MOCK_BIN_DIR}/bats"
  export PATH="${MOCK_BIN_DIR}:${PATH}"
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

@test "GIVEN tests leave ~/.local/bin alone EXPECT runner passes" {
  run bash "${RUN_SCRIPT}"

  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "GIVEN a failing test EXPECT runner returns the bats status" {
  run env MOCK_BATS_STATUS=3 bash "${RUN_SCRIPT}"

  [ "${status}" -eq 3 ]
}

@test "GIVEN a test overwrites a file in ~/.local/bin EXPECT runner fails and names it" {
  # Same size as the original, so only the times differ.
  run env MOCK_SUITE='printf "mock\n" >"${HOME}/.local/bin/chezmoi"' bash "${RUN_SCRIPT}"

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"ERROR: ${HOME}/.local/bin changed"* ]] || false
  [[ "${output}" == *"${HOME}/.local/bin/chezmoi "* ]] || false
}

@test "GIVEN a test adds and removes a file in ~/.local/bin EXPECT runner fails" {
  run env MOCK_SUITE='touch "${HOME}/.local/bin/new"; rm "${HOME}/.local/bin/new"' bash "${RUN_SCRIPT}"

  [ "${status}" -eq 1 ]
}

@test "GIVEN a test writes through a symlink in ~/.local/bin EXPECT runner fails" {
  printf 'real\n' >"${TEST_TMPDIR}/target"
  ln -s "${TEST_TMPDIR}/target" "${HOME}/.local/bin/linked"

  run env MOCK_SUITE='printf "mock\n" >"${HOME}/.local/bin/linked"' bash "${RUN_SCRIPT}"

  [ "${status}" -eq 1 ]
}

@test "GIVEN no ~/.local/bin and a test creates it EXPECT runner fails" {
  rm -rf "${HOME}/.local"

  run env MOCK_SUITE='mkdir -p "${HOME}/.local/bin"' bash "${RUN_SCRIPT}"

  [ "${status}" -eq 1 ]
}
