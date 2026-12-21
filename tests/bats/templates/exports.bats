#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  REAL_CHEZMOI_BIN="$(command -v chezmoi)"
}

@test "GIVEN age is installed EXPECT exports silence its post-quantum warning" {
  command -v age >/dev/null || skip "age isn't installed here"

  run --separate-stderr chezmoi_execute_template --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/.chezmoitemplates/exports.tmpl"

  [[ "${status}" -eq 0 ]]
  [[ "${output}" == *'export AGE_PQC_WARNINGS="SILENCE_I_KNOW_ITS_NOT_SAFE"'* ]]
}
