#!/usr/bin/env bats

# ~/.local/shims/chezmoi: your shells get the real chezmoi; agent shells get
# `chezmoi agent` for anything that renders, and a refusal for anything that
# could change this machine. A stub chezmoi records how it was called.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEST_DIR="$(mktemp -d)"
  mkdir -p "${TEST_DIR}/shims" "${TEST_DIR}/real-bin"
  cp "${REPO_ROOT}/home/dot_local/shims/executable_chezmoi" "${TEST_DIR}/shims/chezmoi"
  chmod +x "${TEST_DIR}/shims/chezmoi"
  printf '#!/bin/sh\necho "real $*"\n' >"${TEST_DIR}/real-bin/chezmoi"
  chmod +x "${TEST_DIR}/real-bin/chezmoi"
}

teardown() {
  rm -rf "${TEST_DIR}"
}

# Runs the shim with only the given environment, shims first on PATH.
shim() {
  env -i HOME="${TEST_DIR}" PATH="${TEST_DIR}/shims:${TEST_DIR}/real-bin:/usr/bin:/bin" "$@"
}

@test "GIVEN your own shell EXPECT every command reaches the real chezmoi" {
  run shim "${TEST_DIR}/shims/chezmoi" apply --force
  [ "${status}" -eq 0 ]
  [ "${output}" = "real apply --force" ]
}

@test "GIVEN an agent shell running diff EXPECT chezmoi agent" {
  run shim AI_AGENT=claude-code "${TEST_DIR}/shims/chezmoi" diff /home/x/.zshrc
  [ "${status}" -eq 0 ]
  [ "${output}" = "real agent diff /home/x/.zshrc" ]
}

@test "GIVEN each agent marker running apply EXPECT chezmoi agent" {
  for marker in AI_AGENT=x CLAUDECODE=1 CODEX_THREAD_ID=x AGENT=1; do
    run shim "${marker}" "${TEST_DIR}/shims/chezmoi" apply
    [ "${status}" -eq 0 ]
    [ "${output}" = "real agent apply" ]
  done
}

@test "GIVEN an agent shell running git EXPECT the real chezmoi" {
  run shim AGENT=1 "${TEST_DIR}/shims/chezmoi" git status
  [ "${status}" -eq 0 ]
  [ "${output}" = "real git status" ]
}

@test "GIVEN an agent shell running update or init EXPECT a refusal" {
  for cmd in update init edit purge; do
    run shim AGENT=1 "${TEST_DIR}/shims/chezmoi" "${cmd}"
    [ "${status}" -eq 2 ]
    [[ ${output} == *"isn't available in agent shells"* ]]
    [[ ${output} != real* ]]
  done
}

@test "GIVEN an agent shell with a flag before the command EXPECT a refusal" {
  run shim AGENT=1 "${TEST_DIR}/shims/chezmoi" --source /tmp apply
  [ "${status}" -eq 2 ]
  [[ ${output} != real* ]]
}
