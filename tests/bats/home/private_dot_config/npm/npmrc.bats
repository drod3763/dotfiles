#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../../helpers/chezmoi"

# npmrc stays readable by agents so ignore-scripts applies to them. Any feed
# password lives in auth.npmrc, which agents can't read.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  OVERRIDE="${BATS_TEST_TMPDIR}/override.json"
}

render() {
  printf '{"personal": %s}\n' "$1" >"${OVERRIDE}"
  chezmoi_execute_template --source "${REPO_ROOT}/home" --override-data-file "${OVERRIDE}" \
    <"${REPO_ROOT}/home/private_dot_config/npm/$2"
}

@test "GIVEN a personal Mac EXPECT npmrc has ignore-scripts and no credentials" {
  run --separate-stderr render true executable_npmrc.tmpl
  [ "${status}" -eq 0 ]
  [[ ${output} == *ignore-scripts=true* ]] || false
  [[ ${output} != *_authToken* ]] || false
  [[ ${output} != *_password* ]] || false
  [[ ${output} != *globalconfig* ]] || false
}

@test "GIVEN a personal Mac EXPECT auth.npmrc renders empty, so chezmoi removes it" {
  run --separate-stderr render true private_auth.npmrc.tmpl
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "GIVEN a work Mac EXPECT npmrc loads auth.npmrc and holds no password itself" {
  run --separate-stderr render false executable_npmrc.tmpl
  [ "${status}" -eq 0 ]
  [[ ${output} == *ignore-scripts=true* ]] || false
  [[ ${output} == *'globalconfig=${XDG_CONFIG_HOME}/npm/auth.npmrc'* ]] || false
  [[ ${output} != *_password* ]] || false
}

@test "GIVEN a work Mac EXPECT auth.npmrc holds the feed credentials" {
  run --separate-stderr render false private_auth.npmrc.tmpl
  [ "${status}" -eq 0 ]
  [[ ${output} == *:_password=* ]] || false
}

# Scope mappings aren't secret. Kept in npmrc, they still route private scopes
# to the private feed when an agent can't read auth.npmrc, so a lookup fails
# there instead of falling back to the public registry.
@test "GIVEN a work Mac EXPECT private scopes map to the private feed in npmrc itself" {
  run --separate-stderr render false executable_npmrc.tmpl
  [ "${status}" -eq 0 ]
  [[ ${output} == *$'\n@mbx:registry=https:'* ]] || false
  run --separate-stderr render false private_auth.npmrc.tmpl
  [[ ${output} != *:registry=* ]] || false
}

# bun doesn't follow npm's globalconfig, but it reads
# $XDG_CONFIG_HOME/.bunfig.toml, and its scopes win over npmrc's.
@test "GIVEN a work Mac EXPECT bun gets the feed's scopes and login from a private bunfig" {
  run --separate-stderr render false ../private_dot_bunfig.toml.tmpl
  [ "${status}" -eq 0 ]
  printf '%s' "${output}" | python3 -I -c '
import sys, tomllib
s = tomllib.loads(sys.stdin.read())["install"]["scopes"]
m = s["mbx"]
assert m["url"].startswith("https:") and m["url"].endswith("registry/") and m["username"] and m["password"], m'
}

@test "GIVEN a personal Mac EXPECT no bunfig is written" {
  run --separate-stderr render true ../private_dot_bunfig.toml.tmpl
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "GIVEN the deny list EXPECT agents can't read the bunfig" {
  grep -qx '  ".config/.bunfig.toml",' "${REPO_ROOT}/home/.chezmoidata/agent_sandbox.toml"
}
