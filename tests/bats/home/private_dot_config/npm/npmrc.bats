#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../../helpers/chezmoi"

# Agent shells read agent.npmrc, which has npmrc's settings (ignore-scripts
# included) and no login. Any feed password lives in auth.npmrc, which agents
# can't read.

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
# $XDG_CONFIG_HOME/.bunfig.toml, and its scopes win over npmrc's. The file is
# bun's general config, so only the work feed's scopes are managed in it.
render_bunfig() {
  printf '{"personal": %s}\n' "$1" >"${OVERRIDE}"
  chezmoi_execute_template --source "${REPO_ROOT}/home" --override-data-file "${OVERRIDE}" \
    --with-stdin "$(cat "${REPO_ROOT}/home/private_dot_config/modify_private_dot_bunfig.toml")"
}

@test "GIVEN a work Mac EXPECT bun gets the feed's scopes and login, and other settings are kept" {
  run --separate-stderr render_bunfig false <<<$'telemetry = false\n\n[install.scopes]\nother = "https://other.example/"\n'
  [ "${status}" -eq 0 ]
  printf '%s' "${output}" | python3 -I -c '
import sys, tomllib
c = tomllib.loads(sys.stdin.read())
s = c["install"]["scopes"]
m = s["mbx"]
assert m["url"].startswith("https:") and m["url"].endswith("registry/") and m["username"] and m["password"], m
assert c["telemetry"] is False and s["other"] == "https://other.example/", c'
}

@test "GIVEN a personal Mac with no bunfig EXPECT none is written" {
  run --separate-stderr render_bunfig true </dev/null
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "GIVEN a personal Mac with its own bunfig EXPECT it's left alone" {
  live=$'# mine\ntelemetry = false'
  run --separate-stderr render_bunfig true <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${live}" ]
}


# npm login writes tokens to the npmrc in NPM_CONFIG_USERCONFIG. Agent shells
# point it at agent.npmrc instead, so your own npmrc can stay out of their
# reach and anything a login adds to it stays hidden.
@test "GIVEN a work Mac EXPECT agent.npmrc keeps the settings and scope mappings, without the feed login" {
  run --separate-stderr render false agent.npmrc.tmpl
  [ "${status}" -eq 0 ]
  [[ ${output} == *'ignore-scripts=true'* ]] || false
  [[ ${output} == *'@mbx:registry=https:'* ]] || false
  [[ ${output} != *globalconfig* ]] || false
  [[ ${output} != *_password* ]] || false
}

@test "GIVEN a personal Mac EXPECT agent.npmrc matches npmrc" {
  agent="$(render true agent.npmrc.tmpl)"
  user="$(render true executable_npmrc.tmpl)"
  [ "${agent}" = "${user}" ]
}

@test "GIVEN an agent shell EXPECT npm and bun use agent.npmrc" {
  run env -i HOME="${BATS_TEST_TMPDIR}" CLAUDECODE=1 NPM_CONFIG_USERCONFIG=/elsewhere \
    zsh -c 'source "$1"; printf "%s\n" "${NPM_CONFIG_USERCONFIG}"' _ "${REPO_ROOT}/home/private_dot_zshenv"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${BATS_TEST_TMPDIR}/.config/npm/agent.npmrc" ]
}

@test "GIVEN your own shell EXPECT npm keeps your npmrc" {
  run env -i HOME="${BATS_TEST_TMPDIR}" NPM_CONFIG_USERCONFIG=/elsewhere \
    zsh -c 'source "$1"; printf "%s\n" "${NPM_CONFIG_USERCONFIG}"' _ "${REPO_ROOT}/home/private_dot_zshenv"
  [ "${output}" = "/elsewhere" ]
}

# pnpm ignores the globalconfig line in npmrc but reads NPM_CONFIG_GLOBALCONFIG
# from the environment (checked with pnpm 10.34.10), so work Macs export it:
# npm and pnpm then share auth.npmrc, and pnpm's own rc stays yours.
render_exports() {
  printf '{"personal": %s}\n' "$1" >"${OVERRIDE}"
  chezmoi_execute_template --source "${REPO_ROOT}/home" --override-data-file "${OVERRIDE}" \
    <"${REPO_ROOT}/home/private_dot_config/zsh/private_sections/private_exports.zsh.tmpl"
}

@test "GIVEN a work Mac EXPECT shells point npm and pnpm at auth.npmrc" {
  run --separate-stderr render_exports false
  [ "${status}" -eq 0 ]
  [[ ${output} == *'NPM_CONFIG_GLOBALCONFIG="${XDG_CONFIG_HOME}/npm/auth.npmrc"'* ]] || false
}

@test "GIVEN a personal Mac EXPECT no global npm config is set" {
  run --separate-stderr render_exports true
  [ "${status}" -eq 0 ]
  [[ ${output} != *NPM_CONFIG_GLOBALCONFIG* ]] || false
}

@test "GIVEN an agent shell EXPECT the global npm config is dropped, since agents can't read it" {
  run env -i HOME="${BATS_TEST_TMPDIR}" CLAUDECODE=1 NPM_CONFIG_GLOBALCONFIG=/somewhere \
    zsh -c 'source "$1"; printf "%s\n" "${NPM_CONFIG_GLOBALCONFIG-unset}"' _ "${REPO_ROOT}/home/private_dot_zshenv"
  [ "${output}" = "unset" ]
}

@test "GIVEN the source EXPECT chezmoi doesn't manage pnpm's rc" {
  [[ ! -e "${REPO_ROOT}/home/private_dot_config/pnpm" ]] || false
}
