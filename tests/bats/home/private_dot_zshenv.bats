#!/usr/bin/env bats

# ~/.zshenv runs for every zsh, including the non-interactive `zsh -c` shells
# AI agents run commands in, which never source .zshrc or its PATH section.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEST_HOME="$(mktemp -d)"
  REAL_BIN_DIR="${TEST_HOME}/real-bin"

  mkdir -p "${TEST_HOME}/.local/shims" "${TEST_HOME}/.config/op" "${REAL_BIN_DIR}"
  cp "${REPO_ROOT}/home/private_dot_zshenv" "${TEST_HOME}/.zshenv"
  printf 'ops_test_token' >"${TEST_HOME}/.config/op/agent-service-account-token"
  for dir in "${TEST_HOME}/.local/shims" "${REAL_BIN_DIR}"; do
    printf '#!/bin/sh\nexit 0\n' >"${dir}/chezmoi"
    chmod +x "${dir}/chezmoi"
  done
}

teardown() {
  rm -rf "${TEST_HOME}"
}

# Runs a fresh non-interactive zsh with only the given environment. ZDOTDIR is
# unset, so zsh reads ${HOME}/.zshenv like a login-less agent shell does.
agent_zsh() {
  env -i HOME="${TEST_HOME}" PATH="${REAL_BIN_DIR}:/usr/bin:/bin" "$@" \
    zsh -c 'printf "%s|%s\n" "$(command -v chezmoi)" "${OP_SERVICE_ACCOUNT_TOKEN:-}"'
}

@test "GIVEN agent shell whose inherited PATH lacks the shim EXPECT chezmoi resolves to the shim" {
  run agent_zsh AI_AGENT=claude-code
  [ "${status}" -eq 0 ]
  [ "${output}" = "${TEST_HOME}/.local/shims/chezmoi|ops_test_token" ]
}

@test "GIVEN non-agent shell EXPECT no token and PATH left alone" {
  run agent_zsh
  [ "${status}" -eq 0 ]
  [ "${output}" = "${REAL_BIN_DIR}/chezmoi|" ]
}
