#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../../../../helpers/chezmoi"

# Claude's settings inside nono, which agent-launch copies into each session's
# own config folder: the user's, minus Claude's own sandbox and the hooks. nono
# is the sandbox there. The user's own settings keep both.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TMP="${BATS_TEST_TMPDIR}"
  # A minimal config, so the render needs neither the real one nor 1Password.
  printf '[data]\npersonal = true\nshell = "zsh"\n' >"${TMP}/config.toml"
  render_settings "${REPO_ROOT}/home/private_dot_config/agent-sandbox/private_claude/modify_settings.json.tmpl" "${TMP}/agent.json"
  render_settings "${REPO_ROOT}/home/private_dot_config/claude/modify_settings.json.tmpl" "${TMP}/user.json"
}

# Renders modify script $1 and writes the settings it makes from nothing to $2.
render_settings() {
  chezmoi_execute_template --config "${TMP}/config.toml" --source "${REPO_ROOT}" <"$1" >"${TMP}/modify"
  bash "${TMP}/modify" </dev/null >"$2"
}

@test "GIVEN the agent settings EXPECT no Claude sandbox block" {
  run --separate-stderr jq -e 'has("sandbox") | not' "${TMP}/agent.json"
  [ "${status}" -eq 0 ]
}

@test "GIVEN the agent settings EXPECT no hook that runs a command" {
  run --separate-stderr jq -c '[.hooks[][].hooks[]]' "${TMP}/agent.json"
  [ "${output}" = "[]" ]
}

@test "GIVEN the agent settings EXPECT the status line from the agent config dir" {
  run --separate-stderr jq -r '.statusLine.command' "${TMP}/agent.json"
  [[ ${output} == *"/.config/agent-sandbox/claude/statusline.sh" ]]
}

@test "GIVEN the user settings EXPECT the sandbox block and hook paths are unchanged" {
  run --separate-stderr jq -e '.sandbox.enabled == true and (.sandbox.filesystem.denyWrite | length) == 2' "${TMP}/user.json"
  [ "${status}" -eq 0 ]
  run --separate-stderr jq -r '.hooks.PostToolUse[] | select(.matcher == "Bash") | .hooks[].command' "${TMP}/user.json"
  [[ ${output} == /*"/bin/mise-trust-checkouts --hook" ]]
  run --separate-stderr jq -r '.statusLine.command' "${TMP}/user.json"
  [[ ${output} == *"/.config/claude/statusline.sh" ]]
}

@test "GIVEN both settings EXPECT they differ only in the sandbox block, the extra folders, the hooks and the status line" {
  run --separate-stderr jq -n --slurpfile a "${TMP}/agent.json" --slurpfile u "${TMP}/user.json" '
    def strip: del(.sandbox, .permissions.additionalDirectories, .statusLine, .hooks.PostToolUse, .hooks.PreToolUse);
    ($a[0] | strip) == ($u[0] | strip)'
  [ "${output}" = true ]
}

# Its new name covers clones too. A hook left under the old one would run a
# program that's gone.
@test "GIVEN live settings with the old mise hook EXPECT apply replaces it" {
  local home
  home="$(jq -r '.hooks.PostToolUse[0].hooks[0].command | sub("/bin/mise-trust-checkouts --hook$"; "")' "${TMP}/user.json")"
  jq --arg old "${home}/bin/mise-trust-worktrees --hook" '.hooks.PostToolUse[0].hooks[0].command = $old' "${TMP}/user.json" >"${TMP}/live.json"
  bash "${TMP}/modify" <"${TMP}/live.json" >"${TMP}/new.json"
  run --separate-stderr jq -c '[.hooks.PostToolUse[].hooks[].command | split("/") | last]' "${TMP}/new.json"
  [ "${output}" = '["mise-trust-checkouts --hook"]' ]
}
