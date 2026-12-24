#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  SCRIPT="${REPO_ROOT}/scripts/ci/write_chezmoi_config.sh"
  TEST_HOME="$(mktemp -d)"
  CONFIG="${TEST_HOME}/.config/chezmoi/chezmoi.toml"
}

teardown() {
  rm -rf "${TEST_HOME}"
}

@test "GIVEN no GitHub Actions environment EXPECT existing config left untouched" {
  mkdir -p "$(dirname "${CONFIG}")"
  printf '%s\n' 'sourceDir = "~/.local/share/chezmoi"' >"${CONFIG}"

  run env -u GITHUB_ACTIONS -u GITHUB_WORKSPACE HOME="${TEST_HOME}" bash "${SCRIPT}"

  [ "${status}" -ne 0 ]
  [ "$(cat "${CONFIG}")" = 'sourceDir = "~/.local/share/chezmoi"' ]
}

@test "GIVEN an existing config in GitHub Actions EXPECT script refuses to overwrite it" {
  mkdir -p "$(dirname "${CONFIG}")"
  printf '%s\n' 'sourceDir = "~/.local/share/chezmoi"' >"${CONFIG}"

  run env GITHUB_ACTIONS=true GITHUB_WORKSPACE=/work HOME="${TEST_HOME}" bash "${SCRIPT}"

  [ "${status}" -ne 0 ]
  [ "$(cat "${CONFIG}")" = 'sourceDir = "~/.local/share/chezmoi"' ]
}

@test "GIVEN a fresh GitHub Actions home EXPECT config written for the requested profile" {
  run env GITHUB_ACTIONS=true GITHUB_WORKSPACE=/work HOME="${TEST_HOME}" bash "${SCRIPT}" true

  [ "${status}" -eq 0 ]
  grep -qx 'sourceDir = "/work"' "${CONFIG}"
  grep -qx 'personal = true' "${CONFIG}"
}

@test "GIVEN an invalid profile EXPECT usage error and no config" {
  run env GITHUB_ACTIONS=true GITHUB_WORKSPACE=/work HOME="${TEST_HOME}" bash "${SCRIPT}" maybe

  [ "${status}" -eq 2 ]
  [ ! -e "${CONFIG}" ]
}
