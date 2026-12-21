#!/usr/bin/env bats

# ~/.local/shims/chezmoi: your shells get the real chezmoi; agent shells get
# `chezmoi-agent` for anything that renders, and a refusal for anything that
# could change this machine. A stub chezmoi records how it was called.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEST_DIR="$(mktemp -d)"
  mkdir -p "${TEST_DIR}/shims" "${TEST_DIR}/real-bin"
  cp "${REPO_ROOT}/home/dot_local/shims/executable_chezmoi" "${TEST_DIR}/shims/chezmoi"
  chmod +x "${TEST_DIR}/shims/chezmoi"
  printf '#!/bin/sh\necho "real $*"\n' >"${TEST_DIR}/real-bin/chezmoi"
  chmod +x "${TEST_DIR}/real-bin/chezmoi"
  # chezmoi-agent lives in ~/bin; the stub shows which chezmoi it was told to use.
  mkdir -p "${TEST_DIR}/bin"
  printf '#!/bin/sh\necho "agent $* (real=${CHEZMOI_AGENT_REAL_CHEZMOI})"\n' >"${TEST_DIR}/bin/chezmoi-agent"
  chmod +x "${TEST_DIR}/bin/chezmoi-agent"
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

@test "GIVEN an agent shell running diff EXPECT chezmoi-agent" {
  run shim AI_AGENT=claude-code "${TEST_DIR}/shims/chezmoi" diff /home/x/.zshrc
  [ "${status}" -eq 0 ]
  [ "${output}" = "agent diff /home/x/.zshrc (real=${TEST_DIR}/real-bin/chezmoi)" ]
}

@test "GIVEN each agent marker running apply EXPECT chezmoi-agent" {
  for marker in AI_AGENT=x CLAUDECODE=1 CODEX_THREAD_ID=x AGENT=1; do
    run shim "${marker}" "${TEST_DIR}/shims/chezmoi" apply
    [ "${status}" -eq 0 ]
    [ "${output}" = "agent apply (real=${TEST_DIR}/real-bin/chezmoi)" ]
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
    [[ ${output} == *"isn't available in agent shells"* ]] || false
    [[ ${output} != real* ]] || false
  done
}

@test "GIVEN an agent shell with a flag before the command EXPECT a refusal" {
  run shim AGENT=1 "${TEST_DIR}/shims/chezmoi" --source /tmp apply
  [ "${status}" -eq 2 ]
  [[ ${output} != real* ]] || false
}

@test "GIVEN an agent shell without chezmoi-agent installed EXPECT a clear error" {
  rm "${TEST_DIR}/bin/chezmoi-agent"
  run shim AGENT=1 "${TEST_DIR}/shims/chezmoi" diff
  [ "${status}" -eq 127 ]
  [[ ${output} == *"chezmoi-agent isn't installed"* ]] || false
}

@test "GIVEN an agent shell running add or chattr EXPECT a refusal, so live secrets can't enter the source" {
  for cmd in add chattr; do
    run shim AGENT=1 "${TEST_DIR}/shims/chezmoi" "${cmd}" "${TEST_DIR}/.config/npm/npmrc"
    [ "${status}" -eq 2 ]
    [[ ${output} != real* ]] || false
  done
}

@test "GIVEN an agent shell with a help or version flag followed by more arguments EXPECT a refusal" {
  for flag in --help -h --version; do
    run shim AGENT=1 "${TEST_DIR}/shims/chezmoi" "${flag}" --help=false execute-template '{{ .chezmoi.os }}'
    [ "${status}" -eq 2 ]
    [[ ${output} != real* ]] || false
  done
}

@test "GIVEN an agent shell with a bare help or version flag EXPECT the real chezmoi" {
  for flag in --help -h --version; do
    run shim AGENT=1 "${TEST_DIR}/shims/chezmoi" "${flag}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "real ${flag}" ]
  done
}
