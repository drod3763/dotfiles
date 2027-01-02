#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE_PATH="${REPO_ROOT}/home/private_dot_config/claude/modify_settings.json.tmpl"
  REAL_CHEZMOI_BIN="$(command -v chezmoi)"

  TEST_TMPDIR="$(mktemp -d)"
  RENDERED_SCRIPT="${TEST_TMPDIR}/modify_settings"
  MANAGED_FILE="${TEST_TMPDIR}/managed.json"
  OUTPUT_FILE="${TEST_TMPDIR}/output.json"

  chezmoi_execute_template --source "${REPO_ROOT}" <"${TEMPLATE_PATH}" >"${RENDERED_SCRIPT}"
  chmod +x "${RENDERED_SCRIPT}"
  "${RENDERED_SCRIPT}" </dev/null >"${MANAGED_FILE}"
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

run_modify() {
  run bash -c '"${0}" <"${1}" >"${2}"' "${RENDERED_SCRIPT}" "${1}" "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

# Render the script with chezmoi data on top of the repo's and this machine's, as JSON.
render_with_override() {
  override_file="${TEST_TMPDIR}/override.json"
  printf '%s\n' "${1}" >"${override_file}"
  RENDERED_SCRIPT="${TEST_TMPDIR}/modify_settings_override"
  chezmoi_execute_template --source "${REPO_ROOT}" --override-data-file "${override_file}" \
    <"${TEMPLATE_PATH}" >"${RENDERED_SCRIPT}"
  chmod +x "${RENDERED_SCRIPT}"
}

# Live file shaped like `moshi-hook install --target claude` output on top of the managed one.
write_moshi_live() {
  jq '
    .model = "opus"
    | .env.CLAUDE_CODE_PLUGIN_DIRS = "/home/u/.config/claude/moshi-plugin"
    | .hooks.Notification += [{"hooks": [{"async": true, "command": "'"'"'/opt/homebrew/bin/moshi-hook'"'"' claude-hook", "type": "command"}], "matcher": "permission_prompt"}]
    | .hooks.Stop = [{"hooks": [{"async": true, "command": "'"'"'/opt/homebrew/bin/moshi-hook'"'"' claude-hook", "type": "command"}]}]
  ' "${MANAGED_FILE}" >"${1}"
}

@test "GIVEN empty stdin EXPECT valid managed settings" {
  run jq -e '.statusLine.type == "command" and .includeCoAuthoredBy == false' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN invalid json EXPECT failure without output" {
  input_file="${TEST_TMPDIR}/input.json"
  printf '%s\n' "not-json" >"${input_file}"

  run bash -c '"${0}" <"${1}" >"${2}"' "${RENDERED_SCRIPT}" "${input_file}" "${OUTPUT_FILE}"

  [[ "${status}" -ne 0 ]]
  [[ ! -s "${OUTPUT_FILE}" ]]
}

@test "GIVEN concatenated json objects EXPECT failure without output" {
  input_file="${TEST_TMPDIR}/input.json"
  jq '.model = "opus"' "${MANAGED_FILE}" >"${input_file}"
  printf '%s\n' '{"second": true}' >>"${input_file}"

  run bash -c '"${0}" <"${1}" >"${2}"' "${RENDERED_SCRIPT}" "${input_file}" "${OUTPUT_FILE}"

  [[ "${status}" -ne 0 ]]
  [[ ! -s "${OUTPUT_FILE}" ]]
}

@test "GIVEN existing settings and no jq EXPECT failure without output" {
  input_file="${TEST_TMPDIR}/input.json"
  write_moshi_live "${input_file}"
  no_jq_bin="${TEST_TMPDIR}/no-jq-bin"
  mkdir -p "${no_jq_bin}"
  for tool in bash cat mktemp rm; do
    ln -s "$(command -v "${tool}")" "${no_jq_bin}/${tool}"
  done

  run env PATH="${no_jq_bin}" bash -c '"${0}" <"${1}" >"${2}"' "${RENDERED_SCRIPT}" "${input_file}" "${OUTPUT_FILE}"

  [[ "${status}" -ne 0 ]]
  [[ ! -s "${OUTPUT_FILE}" ]]
}

@test "GIVEN empty stdin and no jq EXPECT managed settings" {
  no_jq_bin="${TEST_TMPDIR}/no-jq-bin"
  mkdir -p "${no_jq_bin}"
  for tool in bash cat mktemp rm; do
    ln -s "$(command -v "${tool}")" "${no_jq_bin}/${tool}"
  done

  run env PATH="${no_jq_bin}" bash -c '"${0}" </dev/null >"${1}"' "${RENDERED_SCRIPT}" "${OUTPUT_FILE}"

  [[ "${status}" -eq 0 ]]
  cmp "${OUTPUT_FILE}" "${MANAGED_FILE}"
}

@test "GIVEN only reordered keys EXPECT live file passed through byte for byte" {
  input_file="${TEST_TMPDIR}/input.json"
  jq --sort-keys --indent 4 . "${MANAGED_FILE}" >"${input_file}"

  run_modify "${input_file}"

  cmp "${OUTPUT_FILE}" "${input_file}"
}

@test "GIVEN moshi-hook entries and model EXPECT them kept unchanged" {
  input_file="${TEST_TMPDIR}/input.json"
  write_moshi_live "${input_file}"

  run_modify "${input_file}"

  cmp "${OUTPUT_FILE}" "${input_file}"
}

@test "GIVEN moshi-hook entries and stale managed keys EXPECT managed keys restored and moshi kept" {
  input_file="${TEST_TMPDIR}/input.json"
  write_moshi_live "${TEST_TMPDIR}/moshi.json"
  jq '
    .includeCoAuthoredBy = true
    | .permissions.deny = ["stale"]
    | .env.DISABLE_TELEMETRY = "0"
    | del(.hooks.Notification[0])
  ' "${TEST_TMPDIR}/moshi.json" >"${input_file}"

  run_modify "${input_file}"

  run jq -e --slurpfile want "${TEST_TMPDIR}/moshi.json" '. == $want[0]' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
  run jq -e '.hooks.Notification[0].matcher == "" and .hooks.Notification[1].matcher == "permission_prompt"' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN retired keys and hook commands EXPECT them removed and third-party kept" {
  render_with_override '{"claude_code": {"retired_settings": {
    "keys": [["enabledPlugins", "retired@market"], ["env", "RETIRED_VAR"], ["statusLine"]],
    "hook_commands": ["retired-hook"]}}}'
  input_file="${TEST_TMPDIR}/input.json"
  write_moshi_live "${TEST_TMPDIR}/moshi.json"
  jq '
    .enabledPlugins["retired@market"] = true
    | .env.RETIRED_VAR = "1"
    | .hooks.Stop = [{"hooks": [{"command": "retired-hook", "type": "command"}]}] + .hooks.Stop
  ' "${TEST_TMPDIR}/moshi.json" >"${input_file}"

  run_modify "${input_file}"

  # statusLine is still managed by the template, so listing it as retired never removes it.
  run jq -e --slurpfile want "${TEST_TMPDIR}/moshi.json" '. == $want[0]' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN retired command sharing a group with a local hook EXPECT only the retired hook removed" {
  render_with_override '{"claude_code": {"retired_settings": {"keys": [], "hook_commands": ["retired-hook"]}}}'
  input_file="${TEST_TMPDIR}/input.json"
  jq '.hooks.Stop = [{"matcher": "x", "hooks": [{"command": "retired-hook", "type": "command"}, {"command": "local-hook", "type": "command"}]},
                     {"hooks": [{"command": "retired-hook", "type": "command"}]}]' "${MANAGED_FILE}" >"${input_file}"

  run_modify "${input_file}"

  run jq -e '.hooks.Stop == [{"matcher": "x", "hooks": [{"command": "local-hook", "type": "command"}]}]' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN empty retired list EXPECT local plugins and hooks kept" {
  render_with_override '{"claude_code": {"retired_settings": {"keys": [], "hook_commands": []}}}'
  input_file="${TEST_TMPDIR}/input.json"
  write_moshi_live "${TEST_TMPDIR}/moshi.json"
  jq '.enabledPlugins["local@market"] = true' "${TEST_TMPDIR}/moshi.json" >"${input_file}"

  run_modify "${input_file}"

  cmp "${OUTPUT_FILE}" "${input_file}"
}

@test "GIVEN live already holds managed hook groups EXPECT no duplicates" {
  input_file="${TEST_TMPDIR}/input.json"
  write_moshi_live "${input_file}"

  run_modify "${input_file}"

  run jq -e '(.hooks.Notification | length) == 2 and (.hooks.Stop | length) == 1' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a user plugin disabled in its manifest but enabled live EXPECT it disabled" {
  render_with_override '{"claude_code": {"plugins": {"codex@openai-codex": {"enabled": false}}}}'
  input_file="${TEST_TMPDIR}/input.json"
  jq '.enabledPlugins["codex@openai-codex"] = true | .enabledPlugins["local@market"] = true' "${MANAGED_FILE}" >"${input_file}"

  run_modify "${input_file}"

  run jq -e '.enabledPlugins["codex@openai-codex"] == false and .enabledPlugins["local@market"] == true' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a retired path ending at an array index EXPECT failure without output" {
  render_with_override '{"claude_code": {"retired_settings": {"keys": [["hooks", "Stop", 0]], "hook_commands": []}}}'
  input_file="${TEST_TMPDIR}/input.json"
  jq '.hooks.Stop = [{"hooks": [{"command": "local-hook", "type": "command"}]}]' "${MANAGED_FILE}" >"${input_file}"

  run bash -c '"${0}" <"${1}" >"${2}"' "${RENDERED_SCRIPT}" "${input_file}" "${OUTPUT_FILE}"

  [[ "${status}" -ne 0 ]]
  [[ ! -s "${OUTPUT_FILE}" ]]
}

@test "GIVEN managed settings EXPECT a Bash PostToolUse hook trusts matching worktree mise configs" {
  run jq -e --arg c "${HOME}/bin/mise-trust-worktrees --hook" \
    'any(.hooks.PostToolUse[]; .matcher == "Bash" and any(.hooks[]; .type == "command" and .command == $c))' \
    "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN managed settings EXPECT reads outside the working dirs are blocked, with the agent allow list" {
  run jq -e --arg home "${HOME}" --arg source "${HOME}/.local/share/chezmoi" '
    .permissions.blockReadsOutsideWorkingDirectories == true
    # The write block would remove EnterWorktree; the session guard limits
    # file-tool writes instead.
    and (.permissions | has("blockWritesOutsideWorkingDirectories") | not)
    and .permissions.additionalDirectories == [$home + "/Projects"]
    and (.sandbox.filesystem.allowRead | index($source) != null)
    and (.sandbox.filesystem.allowWrite | index($source) == null)
    and (.sandbox.filesystem.allowRead | index("~/.zshenv") != null)
    and (.sandbox.filesystem.allowRead | index("~/.config/gh-agent") != null)
    and .sandbox.filesystem.denyRead == []
  ' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN managed settings on macOS EXPECT agents can write the treefmt cache" {
  [[ "$(uname -s)" == "Darwin" ]] || skip "the treefmt cache entry is macOS only"
  run jq -e '.sandbox.filesystem.allowWrite | index("~/Library/Caches/treefmt") != null' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN managed settings EXPECT a repo's MCP servers aren't approved automatically" {
  run jq -e '[has("enableAllProjectMcpServers", "enabledMcpjsonServers")] | any | not' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN enableAllProjectMcpServers in the live settings EXPECT the apply removes it" {
  live_file="${TEST_TMPDIR}/live.json"
  jq '.enableAllProjectMcpServers = true | .model = "opus"' "${MANAGED_FILE}" >"${live_file}"
  run_modify "${live_file}"
  run jq -e '(has("enableAllProjectMcpServers") | not) and .model == "opus"' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a live allowRead entry the template doesn't list EXPECT it's replaced by the managed list" {
  live_file="${TEST_TMPDIR}/live.json"
  jq '.sandbox.filesystem.allowRead = ["~/.ssh"]' "${MANAGED_FILE}" >"${live_file}"
  run_modify "${live_file}"
  run jq -e '.sandbox.filesystem.allowRead | index("~/.ssh") == null' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN denyRead entries added by hand EXPECT they're kept after the managed ones" {
  live_file="${TEST_TMPDIR}/live.json"
  jq '.sandbox.filesystem.denyRead = ["~/Projects/private"]' "${MANAGED_FILE}" >"${live_file}"
  run_modify "${live_file}"
  run jq -e --slurpfile m "${MANAGED_FILE}" '
    .sandbox.filesystem.denyRead == ($m[0].sandbox.filesystem.denyRead + ["~/Projects/private"])
  ' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}


@test "GIVEN managed settings EXPECT every tool goes through the session guard" {
  # Exit 2 blocks the call, so a missing or broken guard refuses tools instead
  # of letting them through.
  # Quoted, so a home path with spaces still names one program.
  run jq -e --arg cmd "\"${HOME}/bin/claude-session-guard\" || exit 2" '
    any(.hooks.PreToolUse[]; .matcher == "*" and any(.hooks[]; .command == $cmd))
  ' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN hooks turned off in the live settings EXPECT the apply stops instead of turning them back on" {
  live_file="${TEST_TMPDIR}/live.json"
  jq '.disableAllHooks = true' "${MANAGED_FILE}" >"${live_file}"
  run bash -c '"${0}" <"${1}"' "${RENDERED_SCRIPT}" "${live_file}"
  [[ "${status}" -ne 0 ]]
  [[ ${output} == *disableAllHooks* ]] || false
}

@test "GIVEN managed settings EXPECT hooks aren't switched on or off" {
  run jq -e 'has("disableAllHooks") | not' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

# Renders the script for another machine, e.g. '{"chezmoi": {"os": "linux"}}',
# and writes what a fresh apply gives it to MANAGED_FILE.
render_for() {
  render_with_override "${1}"
  "${RENDERED_SCRIPT}" </dev/null >"${MANAGED_FILE}"
}

@test "GIVEN any Linux machine EXPECT the sandbox, and no start without it" {
  local machine
  for machine in '"personal": true, "headless": false' '"personal": true, "headless": true' \
    '"personal": false, "headless": false' '"personal": false, "headless": true, "transient": true'; do
    render_for "{\"chezmoi\": {\"os\": \"linux\"}, ${machine}}"
    echo "${machine}"
    jq -e '
      .sandbox.enabled == true
      and .sandbox.failIfUnavailable == true
      and (.sandbox.network.allowedDomains | length > 0)
      and .permissions.defaultMode == "plan"
      and .permissions.blockReadsOutsideWorkingDirectories == true
      and (.hooks.PreToolUse[0] | .matcher == "*" and (.hooks[0].command | endswith("/bin/claude-session-guard\" || exit 2")))
    ' "${MANAGED_FILE}"
  done
}

@test "GIVEN Linux EXPECT no macOS-only path in the read and write lists" {
  render_for '{"chezmoi": {"os": "linux"}}'
  jq -e '.sandbox.filesystem | (.allowRead + .allowWrite) as $paths
    | ($paths | index("~/Projects")) and ($paths | index("~/.config/gh-agent"))
      and ($paths | all(contains("/Library/") or startswith("/var/folders") | not))' "${MANAGED_FILE}"
}

@test "GIVEN Linux settings that let Claude run unsandboxed EXPECT an apply to restore the rule" {
  render_for '{"chezmoi": {"os": "linux"}}'
  jq '.sandbox.failIfUnavailable = false | .sandbox.enabled = false' "${MANAGED_FILE}" >"${TEST_TMPDIR}/input.json"
  run_modify "${TEST_TMPDIR}/input.json"
  jq -e '.sandbox.failIfUnavailable == true and .sandbox.enabled == true' "${OUTPUT_FILE}"
}

@test "GIVEN macOS EXPECT the Linux-only setting is absent and ~/Library is readable" {
  render_for '{"chezmoi": {"os": "darwin"}}'
  jq -e '(.sandbox | has("failIfUnavailable") | not) and .sandbox.enableWeakerNetworkIsolation == true
    and (.sandbox.filesystem.allowRead | index("~/Library/Caches/mise"))' "${MANAGED_FILE}"
}
