#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../../../../helpers/chezmoi"

# Claude inside nono uses ~/.config/agent-sandbox/claude (the `agent` launcher
# sets CLAUDE_CONFIG_DIR). Its settings are the user's, minus Claude's own
# sandbox, with mise-trust-worktrees reached through nono's mediation. The
# user's ~/.config/claude settings keep their sandbox and hook paths.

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

@test "GIVEN the agent settings EXPECT the session guard and mise-trust-worktrees hooks" {
  run --separate-stderr jq -r '.hooks.PreToolUse[].hooks[].command' "${TMP}/agent.json"
  [[ ${output} == *"/bin/claude-session-guard\" || exit 2"* ]]
  # By name, so nono's command mediation runs it (a path would bypass it).
  run --separate-stderr jq -r '.hooks.PostToolUse[] | select(.matcher == "Bash") | .hooks[].command' "${TMP}/agent.json"
  [ "${output}" = "mise-trust-worktrees --hook" ]
}

@test "GIVEN the agent settings EXPECT the status line from the agent config dir" {
  run --separate-stderr jq -r '.statusLine.command' "${TMP}/agent.json"
  [[ ${output} == *"/.config/agent-sandbox/claude/statusline.sh" ]]
}

@test "GIVEN the user settings EXPECT the sandbox block and hook paths are unchanged" {
  run --separate-stderr jq -e '.sandbox.enabled == true and (.sandbox.filesystem.denyWrite | length) == 2' "${TMP}/user.json"
  [ "${status}" -eq 0 ]
  run --separate-stderr jq -r '.hooks.PostToolUse[] | select(.matcher == "Bash") | .hooks[].command' "${TMP}/user.json"
  [[ ${output} == /*"/bin/mise-trust-worktrees --hook" ]]
  run --separate-stderr jq -r '.statusLine.command' "${TMP}/user.json"
  [[ ${output} == *"/.config/claude/statusline.sh" ]]
}

@test "GIVEN both settings EXPECT they differ only in the sandbox block, the mise hook and the status line" {
  run --separate-stderr jq -n --slurpfile a "${TMP}/agent.json" --slurpfile u "${TMP}/user.json" '
    def strip: del(.sandbox, .statusLine, .hooks.PostToolUse);
    ($a[0] | strip) == ($u[0] | strip)'
  [ "${output}" = true ]
}
