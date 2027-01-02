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

@test "GIVEN Linux without Claude installed EXPECT a bash shell still gets its config folder" {
  printf '{"chezmoi":{"os":"linux"}}\n' >"${BATS_TEST_TMPDIR}/linux.json"
  # A PATH with no claude on it, and bash, which gets no XDG_CONFIG_HOME.
  PATH="$(dirname "$(command -v chezmoi)"):/usr/bin:/bin" \
    chezmoi_execute_template --override-data-file "${BATS_TEST_TMPDIR}/linux.json" \
    <"${REPO_ROOT}/home/.chezmoitemplates/exports.tmpl" >"${BATS_TEST_TMPDIR}/exports.sh"
  run env -i HOME=/home/me bash -c '. "$1"; printf %s "${CLAUDE_CONFIG_DIR}"' _ "${BATS_TEST_TMPDIR}/exports.sh"
  [ "${output}" = /home/me/.config/claude ]
}
