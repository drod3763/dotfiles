#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  HELPER="${REPO_ROOT}/home/bin/executable_gh-agent-mcp-headers"
  TEST_HOME="$(mktemp -d)"
  mkdir -p "${TEST_HOME}/.config/gh-agent"
}

teardown() {
  rm -rf "${TEST_HOME}"
}

@test "GIVEN the agent token file EXPECT an Authorization header as JSON" {
  printf '%s' 'github_pat_mock_123' >"${TEST_HOME}/.config/gh-agent/token"

  run env HOME="${TEST_HOME}" bash "${HELPER}"

  [[ "${status}" -eq 0 ]]
  run jq -e '. == {"Authorization": "Bearer github_pat_mock_123"}' <<<"${output}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN no agent token file EXPECT the helper fails" {
  run env HOME="${TEST_HOME}" bash "${HELPER}"

  [[ "${status}" -ne 0 ]]
}

@test "GIVEN a token file holding something else EXPECT the helper fails without printing it" {
  printf '%s' 'not"a token' >"${TEST_HOME}/.config/gh-agent/token"

  run env HOME="${TEST_HOME}" bash "${HELPER}"

  [[ "${status}" -ne 0 ]]
  [[ "${output}" != *'not"a token'* ]]
}
