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
# render_ignore PERSONAL [OS]
render_ignore() {
  local override_file="${BATS_TEST_TMPDIR}/override.json"
  printf '{"personal":%s,"chezmoi":{"os":"%s"}}\n' "$1" "${2:-darwin}" >"${override_file}"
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

# Renders .chezmoiremove for a Mac in a scratch HOME, with its own minimal
# chezmoi config (the real one runs hooks that need Homebrew) and a PATH that
# has no docker unless the test adds one. $1 is personal (true/false), $2 is
# the contents of an existing ~/.config/docker/config.json (none if empty).
render_remove() {
  local home="${BATS_TEST_TMPDIR}/home" bin="${BATS_TEST_TMPDIR}/bin"
  local config="${BATS_TEST_TMPDIR}/chezmoi.toml" chezmoi_bin
  chezmoi_bin="$(command -v chezmoi)"
  mkdir -p "${home}" "${bin}"
  if [[ -n ${2:-} ]]; then
    mkdir -p "${home}/.config/docker"
    printf '%s\n' "$2" >"${home}/.config/docker/config.json"
  fi
  printf '[onepassword]\nmode = "account"\n[data]\npersonal = %s\ntransient = false\n' "$1" >"${config}"
  # chezmoi runs by its full path; its own directory stays off PATH, since
  # Homebrew may have put docker there too.
  HOME="${home}" PATH="${CHEZMOI_HELPERS_DIR}/bin:${bin}:/usr/bin:/bin" \
    "${chezmoi_bin}" execute-template --config "${config}" --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/.chezmoiremove" 2>/dev/null
}

ECR_CONFIG='{"credHelpers": {"123456789012.dkr.ecr.us-east-1.amazonaws.com": "ecr-login"}}'

removes_docker_config() {
  printf '%s\n' "${output}" | grep -qx '.config/docker/config.json'
}

@test "GIVEN a personal Mac with the work ECR Docker config EXPECT it's removed" {
  run render_remove true "${ECR_CONFIG}"
  [ "${status}" -eq 0 ]
  removes_docker_config
}

@test "GIVEN a work Mac EXPECT its Docker config is kept" {
  run render_remove false "${ECR_CONFIG}"
  [ "${status}" -eq 0 ]
  ! removes_docker_config
}

# The removal is only for the copy older applies wrote on personal Macs.
@test "GIVEN a personal Mac with a Docker config of its own EXPECT it's kept" {
  run render_remove true '{"credsStore": "osxkeychain"}'
  [ "${status}" -eq 0 ]
  ! removes_docker_config
}

@test "GIVEN Docker installed outside the package catalog EXPECT its config is kept" {
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/sh\n' >"${BATS_TEST_TMPDIR}/bin/docker"
  chmod +x "${BATS_TEST_TMPDIR}/bin/docker"

  run render_remove true "${ECR_CONFIG}"
  [ "${status}" -eq 0 ]
  ! removes_docker_config
}

@test "GIVEN Linux EXPECT Claude's settings are managed but not its MCP servers" {
  local personal
  for personal in true false; do
    render_ignore "${personal}" linux >"${BATS_TEST_TMPDIR}/ignore"
    run grep -xE '\.config/claude(/.*)?' "${BATS_TEST_TMPDIR}/ignore"
    [ "${output}" = ".config/claude/.claude.json" ]
  done
}

@test "GIVEN macOS EXPECT all of Claude's config is managed" {
  render_ignore true >"${BATS_TEST_TMPDIR}/ignore"
  run grep -xE '\.claude|\.config/claude(/.*)?' "${BATS_TEST_TMPDIR}/ignore"
  [ "${status}" -eq 1 ]
}

@test "GIVEN Windows EXPECT Claude's config stays ignored" {
  render_ignore false windows >"${BATS_TEST_TMPDIR}/ignore"
  grep -qx '.config/claude' "${BATS_TEST_TMPDIR}/ignore"
}
