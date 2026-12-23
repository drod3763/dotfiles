#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# scripts/nono_probe.sh builds a scratch repository under ~/Projects and runs a
# nono session against it. These tests only cover its setup and cleanup, with
# stand-ins for nono, zsh and mise, so they never start a session.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TMP="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)"
  FAKE_HOME="${TMP}/home"
  mkdir -p "${FAKE_HOME}/Projects" "${TMP}/bin"
  printf '#!/bin/sh\nexit 0\n' >"${TMP}/bin/nono"
  printf '#!/bin/sh\nexit 0\n' >"${TMP}/bin/mise"
  # The launcher's dry run fails, so the probe stops right after its setup.
  printf '#!/bin/sh\nexit 1\n' >"${TMP}/bin/zsh"
  chmod +x "${TMP}/bin/nono" "${TMP}/bin/mise" "${TMP}/bin/zsh"
  PROBE_PATH="${TMP}/bin:$(dirname "$(command -v jq)"):$(dirname "$(command -v git)"):/usr/bin:/bin"
}

run_probe() {
  env -u AI_AGENT -u CLAUDECODE -u CODEX_THREAD_ID -u AGENT \
    HOME="${FAKE_HOME}" PATH="${PROBE_PATH}" TMPDIR="${TMP}" "$@" \
    bash "${REPO_ROOT}/scripts/nono_probe.sh"
}

@test "GIVEN an inherited mtw_tmp EXPECT the probe's cleanup leaves its parent alone" {
  mkdir -p "${TMP}/victim/sub"
  touch "${TMP}/victim/keep"
  run --separate-stderr run_probe mtw_tmp="${TMP}/victim/sub"
  [ "${status}" -eq 1 ]
  [[ ${stderr} == *"agent dry run failed"* ]]
  [ -f "${TMP}/victim/keep" ]
}

@test "GIVEN a probe run EXPECT it removes only the scratch repository it created" {
  touch "${FAKE_HOME}/Projects/keep"
  run --separate-stderr run_probe
  [ "${status}" -eq 1 ]
  [ -f "${FAKE_HOME}/Projects/keep" ]
  [ -z "$(find "${FAKE_HOME}/Projects" -maxdepth 1 -name 'nono-probe*')" ]
}
