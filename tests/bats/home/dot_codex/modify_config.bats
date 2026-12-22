#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# ~/.codex/config.toml is written by Codex itself. The modify template adds the
# deny-read permissions profiles and must keep everything else.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE="$(cat "${REPO_ROOT}/home/dot_codex/modify_private_config.toml")"
}

render() {
  chezmoi_execute_template --source "${REPO_ROOT}/home" --with-stdin "${TEMPLATE}"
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

@test "GIVEN the profiles EXPECT every deny_read path is denied in both" {
  run --separate-stderr render </dev/null
  [ "${status}" -eq 0 ]
  for profile in agent agent-review; do
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem "${HOME}/.config/aws")" = "deny" ]
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem "${HOME}/.config/chezmoi/age-identities/identities.txt")" = "deny" ]
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem "${HOME}/.codex/auth.json")" = "deny" ]
  done
}

@test "GIVEN settings Codex wrote EXPECT they're kept" {
  live=$'model = "gpt-5.5"\n\n[projects."/tmp/example"]\ntrust_level = "trusted"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get model)" = "gpt-5.5" ]
  [ "$(printf '%s' "${output}" | toml_get projects /tmp/example trust_level)" = "trusted" ]
}

@test "GIVEN a legacy sandbox setting EXPECT it's dropped, since Codex can't combine it with a profile" {
  live=$'sandbox_mode = "workspace-write"\n\n[sandbox_workspace_write]\nnetwork_access = true\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [[ ${output} != *sandbox_mode* ]] || false
  [[ ${output} != *sandbox_workspace_write* ]] || false
}

@test "GIVEN a config that already has the profiles EXPECT it passes through byte for byte" {
  first="$(render </dev/null 2>/dev/null)"
  live=$'# kept comment\n'"${first}"
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${live}" ]
}

@test "GIVEN a config that isn't valid TOML EXPECT the render fails instead of replacing it" {
  run --separate-stderr render <<<'this is = = not toml'
  [ "${status}" -ne 0 ]
}

@test "GIVEN a read-only legacy sandbox EXPECT the read-only agent-review profile, not workspace access" {
  run --separate-stderr render <<<'sandbox_mode = "read-only"'
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent-review" ]
}

@test "GIVEN the built-in read-only profile selected EXPECT agent-review" {
  run --separate-stderr render <<<'default_permissions = ":read-only"'
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent-review" ]
}

@test "GIVEN agent-review already selected EXPECT it stays selected" {
  run --separate-stderr render <<<'default_permissions = "agent-review"'
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "agent-review" ]
}

@test "GIVEN a profile of your own selected EXPECT the render fails instead of replacing it" {
  live=$'default_permissions = "mine"\n\n[permissions.mine]\nextends = ":read-only"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -ne 0 ]
}

@test "GIVEN an agent profile narrowed to read-only by hand EXPECT it stays read-only" {
  live=$'default_permissions = "agent"\n\n[permissions.agent]\nextends = ":read-only"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent extends)" = ":read-only" ]
}

@test "GIVEN extra denials in the managed profiles EXPECT they're kept" {
  live=$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n"/extra/one" = "deny"\n\n[permissions.agent-review]\nextends = ":read-only"\n\n[permissions.agent-review.filesystem]\n"/extra/two" = "deny"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem /extra/one)" = "deny" ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent-review filesystem /extra/two)" = "deny" ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem "${HOME}/.config/aws")" = "deny" ]
}

@test "GIVEN a read-only subtree in the agent profile EXPECT it stays read-only" {
  live=$'[permissions.agent]\nextends = ":workspace"\n\n[permissions.agent.filesystem]\n"/work/vendor" = "read"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem /work/vendor)" = "read" ]
}

@test "GIVEN a managed path the live profile allows EXPECT it's denied anyway" {
  live=$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n"'"${HOME}"$'/.config/aws" = "read"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem "${HOME}/.config/aws")" = "deny" ]
}

@test "GIVEN a write rule in the read-only review profile EXPECT the render fails instead of activating it" {
  live=$'default_permissions = ":read-only"\n\n[permissions.agent-review.filesystem]\n"/work" = "write"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -ne 0 ]
  live=$'[permissions.agent-review.filesystem.":workspace_roots"]\n"." = "write"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -ne 0 ]
}

@test "GIVEN a dormant write rule in the agent profile EXPECT the render fails instead of selecting it" {
  live=$'default_permissions = ":workspace"\n\n[permissions.agent.filesystem]\n"/outside" = "write"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -ne 0 ]
}

@test "GIVEN write rules in an agent profile already selected EXPECT they're kept" {
  live=$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n"/outside" = "write"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem /outside)" = "write" ]
}

@test "GIVEN a selected agent profile with no parent EXPECT it gets no parent added" {
  live=$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n"/work" = "read"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [[ $(printf '%s' "${output}" | toml_get permissions agent) != *extends* ]] || false
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem /work)" = "read" ]
}

@test "GIVEN an unselected agent profile with its own parent EXPECT the render fails instead of selecting it" {
  live=$'[permissions.agent]\nextends = ":danger-full-access"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -ne 0 ]
}

@test "GIVEN an agent-review profile with a writable parent EXPECT the render fails, selected or not" {
  run --separate-stderr render <<<$'default_permissions = "agent-review"\n\n[permissions.agent-review]\nextends = ":workspace"\n'
  [ "${status}" -ne 0 ]
  run --separate-stderr render <<<$'[permissions.agent-review]\nextends = ":workspace"\n'
  [ "${status}" -ne 0 ]
}

@test "GIVEN an unselected profile with other settings such as network EXPECT the render fails instead of selecting it" {
  run --separate-stderr render <<<$'default_permissions = ":read-only"\n\n[permissions.agent-review]\nextends = ":read-only"\n\n[permissions.agent-review.network]\nenabled = true\n'
  [ "${status}" -ne 0 ]
  run --separate-stderr render <<<$'[permissions.agent]\nextends = ":workspace"\n\n[permissions.agent.network]\nenabled = true\n'
  [ "${status}" -ne 0 ]
}

@test "GIVEN a named profile with its own sandbox mode EXPECT the render fails, since it would bypass the denials" {
  run --separate-stderr render <<<$'profile = "work"\n\n[profiles.work]\nsandbox_mode = "workspace-write"\n'
  [ "${status}" -ne 0 ]
  run --separate-stderr render <<<$'[profiles.work.sandbox_workspace_write]\nnetwork_access = true\n'
  [ "${status}" -ne 0 ]
  run --separate-stderr render <<<$'[profiles.work]\ndefault_permissions = ":workspace"\n'
  [ "${status}" -ne 0 ]
}

@test "GIVEN a named profile that only selects a managed profile EXPECT it's kept" {
  run --separate-stderr render <<<$'[profiles.review]\ndefault_permissions = "agent-review"\nmodel = "x"\n'
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get profiles review model)" = "x" ]
}

@test "GIVEN a profile file with its own sandbox mode EXPECT the render fails" {
  home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${home}/.codex"
  run --separate-stderr env HOME="${home}" bash -c "$(declare -f render chezmoi_execute_template); TEMPLATE=\"\$1\" REPO_ROOT=\"\$2\" render </dev/null" _ "${TEMPLATE}" "${REPO_ROOT}"
  [ "${status}" -eq 0 ]
  printf 'sandbox_mode = "workspace-write"\n' >"${home}/.codex/work.config.toml"
  run --separate-stderr env HOME="${home}" bash -c "$(declare -f render chezmoi_execute_template); TEMPLATE=\"\$1\" REPO_ROOT=\"\$2\" render </dev/null" _ "${TEMPLATE}" "${REPO_ROOT}"
  [ "${status}" -ne 0 ]
}

@test "GIVEN a rule for a file inside a denied folder EXPECT it's denied too" {
  live=$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n"'"${HOME}"$'/.config/aws/credentials" = "read"\n"/work" = "read"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem "${HOME}/.config/aws/credentials")" = "deny" ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem /work)" = "read" ]
}

@test "GIVEN a nested or glob rule that grants access EXPECT the render fails, since it could reopen a denied path" {
  run --separate-stderr render <<<$'default_permissions = "agent"\n\n[permissions.agent.filesystem.":workspace_roots"]\n".config/aws/credentials" = "read"\n'
  [ "${status}" -ne 0 ]
  run --separate-stderr render <<<$'[permissions.agent-review]\nextends = ":read-only"\n\n[permissions.agent-review.filesystem.":workspace_roots"]\n"." = "read"\n'
  [ "${status}" -ne 0 ]
  run --separate-stderr render <<<$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n"/Users/*/.config/**" = "read"\n'
  [ "${status}" -ne 0 ]
}

@test "GIVEN nested and glob rules that only deny EXPECT they're kept" {
  run --separate-stderr render <<<$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n"/x/**/*.env" = "deny"\n\n[permissions.agent.filesystem.":workspace_roots"]\n"**/*.env" = "deny"\n'
  [ "${status}" -eq 0 ]
}

@test "GIVEN a rule for a denied file spelled another way EXPECT it's denied too" {
  for spelling in "${HOME}/.config/./aws/credentials" "${HOME}//.config/aws/credentials" "${HOME}/x/../.config/aws/credentials" "${HOME}/.Config/AWS/credentials" "~/.config/aws/credentials"; do
    live=$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n"'"${spelling}"$'" = "read"\n'
    run --separate-stderr render <<<"${live}"
    [ "${status}" -eq 0 ]
    [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem "${spelling}")" = "deny" ] || { echo "not denied: ${spelling}"; false; }
  done
}

@test "GIVEN a granting rule that isn't an absolute path or a token EXPECT the render fails" {
  run --separate-stderr render <<<$'default_permissions = "agent"\n\n[permissions.agent.filesystem]\n".config/aws/credentials" = "read"\n'
  [ "${status}" -ne 0 ]
}

@test "GIVEN deny rules for folders named read or write EXPECT they're kept, not mistaken for grants" {
  run --separate-stderr render <<<$'default_permissions = "agent"\n\n[permissions.agent.filesystem.":workspace_roots"]\n"read" = "deny"\n"write" = "deny"\n\n[permissions.agent-review]\nextends = ":read-only"\n\n[permissions.agent-review.filesystem]\n"/x/write" = "deny"\n\n[permissions.agent-review.filesystem.":workspace_roots"]\n"write" = "deny"\n'
  [ "${status}" -eq 0 ]
}
