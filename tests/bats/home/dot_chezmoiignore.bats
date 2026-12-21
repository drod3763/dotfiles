#!/usr/bin/env bats

load "../helpers/chezmoi"

# The agent GitHub token is a plaintext secret written at apply time. A
# recursive `chezmoi add ~/.config` must never import it into the source, and
# git must never stage it if it lands there anyway.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
}

@test "GIVEN the rendered .chezmoiignore EXPECT the agent token directory is ignored" {
  run chezmoi_execute_template --source "${REPO_ROOT}/home" <"${REPO_ROOT}/home/.chezmoiignore"
  [ "${status}" -eq 0 ]
  printf '%s\n' "${output}" | grep -qx '.config/gh-agent'
  printf '%s\n' "${output}" | grep -qx '.config/gh-agent/\*\*'
}

@test "GIVEN the agent token added to the source EXPECT git ignores it" {
  run git -C "${REPO_ROOT}" check-ignore -q --no-index \
    home/private_dot_config/private_gh-agent/private_token
  [ "${status}" -eq 0 ]
  run git -C "${REPO_ROOT}" check-ignore -q --no-index \
    home/private_dot_config/gh-agent/token
  [ "${status}" -eq 0 ]
}

@test "GIVEN the rendered .chezmoiignore EXPECT the age identities directory is ignored" {
  run chezmoi_execute_template --source "${REPO_ROOT}/home" <"${REPO_ROOT}/home/.chezmoiignore"
  [ "${status}" -eq 0 ]
  printf '%s\n' "${output}" | grep -qx '.config/chezmoi/age-identities'
  printf '%s\n' "${output}" | grep -qx '.config/chezmoi/age-identities/\*\*'
}

@test "GIVEN age identities added to the source EXPECT git ignores them" {
  run git -C "${REPO_ROOT}" check-ignore -q --no-index \
    home/private_dot_config/chezmoi/private_age-identities/private_identities.txt
  [ "${status}" -eq 0 ]
  run git -C "${REPO_ROOT}" check-ignore -q --no-index \
    home/private_dot_config/chezmoi/age-identities/identities.txt
  [ "${status}" -eq 0 ]
}
