#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# ~/.codex/config.toml is written by Codex itself. The modify template owns the
# agent permissions profiles and default_permissions, and keeps everything else.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE="$(cat "${REPO_ROOT}/home/dot_codex/modify_private_config.toml")"
}

render() {
  chezmoi_execute_template --source="${REPO_ROOT}/home" --with-stdin "${TEMPLATE}"
}

toml_get() {
  python3 -c '
import sys, tomllib
value = tomllib.loads(sys.stdin.read())
for key in sys.argv[1:]:
    value = value[key]
print(value)' "$@"
}

@test "GIVEN no Codex config yet EXPECT the agent profile is the default" {
  run --separate-stderr render </dev/null
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent" ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent extends)" = ":workspace" ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent-review extends)" = ":read-only" ]
}

@test "GIVEN the profiles EXPECT home is hidden and only the allow list is readable" {
  run --separate-stderr render </dev/null
  [ "${status}" -eq 0 ]
  for profile in agent agent-review; do
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem '~')" = "deny" ]
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem '~/Projects')" = "read" ]
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem '~/.zshenv')" = "read" ]
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem '~/.cargo/credentials.toml')" = "deny" ]
  done
}

@test "GIVEN rules someone added to an owned profile EXPECT they're replaced" {
  live=$'[permissions.agent]\nextends = ":danger-full-access"\n\n[permissions.agent.filesystem]\n"~" = "write"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent extends)" = ":workspace" ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem '~')" = "deny" ]
}

@test "GIVEN settings Codex wrote EXPECT they're kept" {
  live=$'model = "gpt-5.5"\n\n[projects."/tmp/example"]\ntrust_level = "trusted"\n\n[permissions.mine]\nextends = ":read-only"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get model)" = "gpt-5.5" ]
  [ "$(printf '%s' "${output}" | toml_get projects /tmp/example trust_level)" = "trusted" ]
  [ "$(printf '%s' "${output}" | toml_get permissions mine extends)" = ":read-only" ]
}

@test "GIVEN another profile selected EXPECT the agent profile is selected instead" {
  live=$'default_permissions = ":danger-full-access"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent" ]
}

@test "GIVEN agent-review selected EXPECT it stays selected" {
  live=$'default_permissions = "agent-review"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent-review" ]
}

@test "GIVEN a legacy sandbox setting EXPECT it's dropped, since Codex can't combine it with a profile" {
  live=$'sandbox_mode = "workspace-write"\n\n[sandbox_workspace_write]\nnetwork_access = true\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [[ ${output} != *sandbox_mode* ]] || false
  [[ ${output} != *sandbox_workspace_write* ]] || false
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent" ]
}

@test "GIVEN a legacy read-only sandbox EXPECT the read-only agent profile" {
  live=$'sandbox_mode = "read-only"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent-review" ]
}

@test "GIVEN a config already up to date EXPECT it's passed through byte for byte" {
  first="$(render </dev/null)"
  # Codex's own formatting: a comment and different spacing.
  live="# written by codex"$'\n'"${first}"
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${live}" ]
}

@test "GIVEN the built-in read-only profile selected EXPECT the read-only agent profile" {
  live=$'default_permissions = ":read-only"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent-review" ]
}

@test "GIVEN a selected custom profile built on read-only EXPECT the read-only agent profile" {
  live=$'default_permissions = "mine"\n\n[permissions.base]\nextends = ":read-only"\n\n[permissions.mine]\nextends = "base"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent-review" ]
}

@test "GIVEN a selected custom profile built on workspace EXPECT the agent profile" {
  live=$'default_permissions = "mine"\n\n[permissions.mine]\nextends = ":workspace"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent" ]
}

@test "GIVEN a selected profile whose parent can't be resolved EXPECT the read-only agent profile" {
  live=$'default_permissions = "mine"\n\n[permissions.mine]\nextends = "missing"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent-review" ]
}
