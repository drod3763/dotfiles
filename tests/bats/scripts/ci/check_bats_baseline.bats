#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  CHECK_SCRIPT="${REPO_ROOT}/scripts/ci/check_bats_baseline.sh"
  TEST_TMPDIR="$(mktemp -d)"
  TAP="${TEST_TMPDIR}/bats.tap"
  KNOWN="${TEST_TMPDIR}/known.txt"
  printf '%s\n' '# tracked in an issue' 'GIVEN a known break EXPECT it fails' >"${KNOWN}"
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

@test "GIVEN only listed failures EXPECT checker passes" {
  printf '%s\n' '1..2' 'ok 1 GIVEN a good test EXPECT it passes' 'not ok 2 GIVEN a known break EXPECT it fails' '# (in test file x.bats, line 3)' >"${TAP}"

  run bash "${CHECK_SCRIPT}" "${TAP}" "${KNOWN}" 1

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"1 known failures, no new ones"* ]]
}

@test "GIVEN a failure not on the list EXPECT checker fails and names it" {
  printf '%s\n' '1..2' 'not ok 1 GIVEN a new break EXPECT it fails' 'not ok 2 GIVEN a known break EXPECT it fails' >"${TAP}"

  run bash "${CHECK_SCRIPT}" "${TAP}" "${KNOWN}" 1

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"New failure"*"GIVEN a new break EXPECT it fails"* ]]
}

@test "GIVEN fewer results than the plan EXPECT checker fails as stopped early" {
  printf '%s\n' '1..3' 'ok 1 GIVEN a good test EXPECT it passes' 'not ok 2 GIVEN a known break EXPECT it fails' >"${TAP}"

  run bash "${CHECK_SCRIPT}" "${TAP}" "${KNOWN}" 1

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"stopped early"* ]]
}

@test "GIVEN no plan line EXPECT checker fails" {
  printf '%s\n' 'bats: command not found' >"${TAP}"

  run bash "${CHECK_SCRIPT}" "${TAP}" "${KNOWN}" 127

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"no plan line"* ]]
}

@test "GIVEN bats exits non-zero with every test passing EXPECT checker fails" {
  printf '%s\n' '1..1' 'ok 1 GIVEN a good test EXPECT it passes' >"${TAP}"

  run bash "${CHECK_SCRIPT}" "${TAP}" "${KNOWN}" 1

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"exited 1 without a failing test"* ]]
}

@test "GIVEN a listed test that now passes EXPECT checker passes with a warning" {
  printf '%s\n' '1..1' 'ok 1 GIVEN a known break EXPECT it fails' >"${TAP}"

  run bash "${CHECK_SCRIPT}" "${TAP}" "${KNOWN}" 0

  [ "${status}" -eq 0 ]
  [[ "${output}" == *"::warning"*"now passes"*"GIVEN a known break EXPECT it fails"* ]]
}

@test "GIVEN a missing argument EXPECT checker exits with usage error" {
  run bash "${CHECK_SCRIPT}" "${TAP}"

  [ "${status}" -eq 2 ]
  [[ "${output}" == *"Usage:"* ]]
}
