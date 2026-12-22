#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# ~/.codex/config.toml is written by Codex itself. The modify template owns the
# chezmoi-agent permissions profiles and default_permissions, and keeps
# everything else.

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

@test "GIVEN no Codex config yet EXPECT the managed agent profile is the default" {
  run --separate-stderr render </dev/null
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "chezmoi-agent" ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent extends)" = ":read-only" ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent-review extends)" = ":read-only" ]
}

@test "GIVEN the profiles EXPECT home is hidden and only the allow list is readable" {
  run --separate-stderr render </dev/null
  [ "${status}" -eq 0 ]
  for profile in chezmoi-agent chezmoi-agent-review; do
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem '~')" = "deny" ]
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem '~/.zshenv')" = "read" ]
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem '~/.cargo/bin')" = "read" ]
    [ "$(printf '%s' "${output}" | toml_get permissions "${profile}" filesystem "${HOME}/.local/share/chezmoi")" = "read" ]
  done
}

@test "GIVEN rules added to a managed profile EXPECT they're replaced" {
  live=$'[permissions.chezmoi-agent]\nextends = ":danger-full-access"\n\n[permissions.chezmoi-agent.filesystem]\n"~" = "write"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent extends)" = ":read-only" ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent filesystem '~')" = "deny" ]
}

@test "GIVEN settings Codex wrote and profiles of your own EXPECT they're kept" {
  live=$'model = "gpt-5.5"\n\n[projects."/tmp/example"]\ntrust_level = "trusted"\n\n[permissions.agent]\nextends = ":read-only"\n\n[permissions.agent.filesystem]\n"~/Projects/private" = "deny"\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get model)" = "gpt-5.5" ]
  [ "$(printf '%s' "${output}" | toml_get projects /tmp/example trust_level)" = "trusted" ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent extends)" = ":read-only" ]
  [ "$(printf '%s' "${output}" | toml_get permissions agent filesystem '~/Projects/private')" = "deny" ]
}

@test "GIVEN a managed profile selected EXPECT it stays selected" {
  for profile in chezmoi-agent chezmoi-agent-review; do
    run --separate-stderr render <<<"default_permissions = \"${profile}\""
    [ "${status}" -eq 0 ]
    [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "${profile}" ]
  done
}

@test "GIVEN the built-in read-only profile selected EXPECT the managed read-only profile" {
  run --separate-stderr render <<<'default_permissions = ":read-only"'
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "chezmoi-agent-review" ]
}

@test "GIVEN a built-in writable profile selected EXPECT the managed agent profile" {
  for builtin in :workspace :danger-full-access; do
    run --separate-stderr render <<<"default_permissions = \"${builtin}\""
    [ "${status}" -eq 0 ]
    [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "chezmoi-agent" ]
  done
}

@test "GIVEN a profile of your own selected EXPECT the apply stops and names it" {
  for live in \
    $'default_permissions = "agent"\n\n[permissions.agent]\nextends = ":read-only"\n' \
    $'default_permissions = "mine"\n\n[permissions.mine]\nextends = ":read-only"\n\n[permissions.mine.filesystem]\n"~/Projects/private" = "deny"\n' \
    $'default_permissions = "missing"\n'; do
    run --separate-stderr render <<<"${live}"
    [ "${status}" -ne 0 ]
    [[ ${stderr} == *'default_permissions'* ]] || false
  done
}

@test "GIVEN a legacy sandbox setting EXPECT it's dropped, since Codex can't combine it with a profile" {
  live=$'sandbox_mode = "workspace-write"\n\n[sandbox_workspace_write]\nnetwork_access = true\n'
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [[ ${output} != *sandbox_mode* ]] || false
  [[ ${output} != *sandbox_workspace_write* ]] || false
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "chezmoi-agent" ]
}

@test "GIVEN a legacy read-only sandbox EXPECT the managed read-only profile" {
  run --separate-stderr render <<<'sandbox_mode = "read-only"'
  [ "${status}" -eq 0 ]
  [ "$(printf '%s' "${output}" | toml_get default_permissions)" = "chezmoi-agent-review" ]
}

@test "GIVEN a config already up to date EXPECT it's passed through byte for byte" {
  first="$(render </dev/null)"
  # Codex's own formatting: a comment and different spacing.
  live="# written by codex"$'\n'"${first}"
  run --separate-stderr render <<<"${live}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${live}" ]
}

# Codex writes where it starts under :workspace; started in the live source,
# that would beat the source's read entry. So nothing extends :workspace, and
# writes go to ~/Projects (and the source's .git, for worktrees) only.
@test "GIVEN the writable profile EXPECT writes only in ~/Projects and the source's .git, never its hooks or config" {
  run --separate-stderr render </dev/null
  [ "${status}" -eq 0 ]
  source_dir="${HOME}/.local/share/chezmoi"
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent filesystem '~/Projects')" = "write" ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent filesystem "${source_dir}")" = "read" ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent filesystem "${source_dir}/.git")" = "write" ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent filesystem "${source_dir}/.git/hooks")" = "read" ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent filesystem "${source_dir}/.git/config")" = "read" ]
  [ "$(printf '%s' "${output}" | toml_get permissions chezmoi-agent-review filesystem '~/Projects')" = "read" ]
}
