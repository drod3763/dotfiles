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

# Docker is a work-only package, and its config names the work AWS account's
# ECR registry. Personal Macs must not get it.
render_ignore() {
  local override_file="${BATS_TEST_TMPDIR}/override.json"
  printf '{"personal":%s}\n' "$1" >"${override_file}"
  chezmoi_execute_template --source "${REPO_ROOT}/home" --override-data-file "${override_file}" \
    <"${REPO_ROOT}/home/.chezmoiignore" 2>/dev/null
}

@test "GIVEN a personal Mac EXPECT the Docker config is ignored" {
  run render_ignore true
  [ "${status}" -eq 0 ]
  printf '%s\n' "${output}" | grep -qx '.config/docker'
}

@test "GIVEN a work Mac EXPECT the Docker config is managed" {
  run render_ignore false
  [ "${status}" -eq 0 ]
  ! printf '%s\n' "${output}" | grep -qx '.config/docker'
}

render_remove() {
  local override_file="${BATS_TEST_TMPDIR}/override.json"
  printf '{"personal":%s}\n' "$1" >"${override_file}"
  chezmoi_execute_template --source "${REPO_ROOT}/home" --override-data-file "${override_file}" \
    <"${REPO_ROOT}/home/.chezmoiremove" 2>/dev/null
}

@test "GIVEN a personal Mac EXPECT an existing Docker config is removed" {
  run render_remove true
  [ "${status}" -eq 0 ]
  printf '%s\n' "${output}" | grep -qx '.config/docker/config.json'
}

@test "GIVEN a work Mac EXPECT its Docker config is kept" {
  run render_remove false
  [ "${status}" -eq 0 ]
  ! printf '%s\n' "${output}" | grep -qx '.config/docker/config.json'
}

# The removal is for the copy older applies wrote on personal Macs. A machine
# that has Docker installed some other way keeps its own config.
@test "GIVEN Docker installed outside the package catalog EXPECT its config is kept" {
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/sh\n' >"${BATS_TEST_TMPDIR}/bin/docker"
  chmod +x "${BATS_TEST_TMPDIR}/bin/docker"

  PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run render_remove true
  [ "${status}" -eq 0 ]
  ! printf '%s\n' "${output}" | grep -qx '.config/docker/config.json'
}
