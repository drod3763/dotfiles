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

# Render the script with a retired_settings override, as the repo data would supply it.
render_with_retired() {
  override_file="${TEST_TMPDIR}/override.json"
  printf '%s\n' "${1}" >"${override_file}"
  RENDERED_SCRIPT="${TEST_TMPDIR}/modify_settings_retired"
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
  render_with_retired '{"claude_code": {"retired_settings": {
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
  render_with_retired '{"claude_code": {"retired_settings": {"keys": [], "hook_commands": ["retired-hook"]}}}'
  input_file="${TEST_TMPDIR}/input.json"
  jq '.hooks.Stop = [{"matcher": "x", "hooks": [{"command": "retired-hook", "type": "command"}, {"command": "local-hook", "type": "command"}]},
                     {"hooks": [{"command": "retired-hook", "type": "command"}]}]' "${MANAGED_FILE}" >"${input_file}"

  run_modify "${input_file}"

  run jq -e '.hooks.Stop == [{"matcher": "x", "hooks": [{"command": "local-hook", "type": "command"}]}]' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN empty retired list EXPECT local plugins and hooks kept" {
  render_with_retired '{"claude_code": {"retired_settings": {"keys": [], "hook_commands": []}}}'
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
  render_with_retired '{"claude_code": {"plugins": {"codex@openai-codex": {"enabled": false}}}}'
  input_file="${TEST_TMPDIR}/input.json"
  jq '.enabledPlugins["codex@openai-codex"] = true | .enabledPlugins["local@market"] = true' "${MANAGED_FILE}" >"${input_file}"

  run_modify "${input_file}"

  run jq -e '.enabledPlugins["codex@openai-codex"] == false and .enabledPlugins["local@market"] == true' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a retired path ending at an array index EXPECT failure without output" {
  render_with_retired '{"claude_code": {"retired_settings": {"keys": [["hooks", "Stop", 0]], "hook_commands": []}}}'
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

@test "GIVEN managed settings EXPECT agents can't read the files in agent_sandbox.toml" {
  run jq -e '
    (.sandbox.filesystem.denyRead | index("~/.config/aws") != null)
    and (.sandbox.filesystem.denyRead | index("~/.config/chezmoi/age-identities/identities.txt") != null)
    and (.permissions.deny | index("Read(~/.config/aws/**)") != null)
    and (.permissions.deny | index("Read(~/.codex/auth.json)") != null)
  ' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN read denials added outside the template EXPECT they're kept alongside the managed ones" {
  input_file="${TEST_TMPDIR}/input.json"
  jq '.sandbox.filesystem.denyRead = ["~/mine", "~/.kube"] | .permissions.deny += ["Read(~/mine/**)"]' \
    "${MANAGED_FILE}" >"${input_file}"
  run_modify "${input_file}"
  run jq -e '
    (.sandbox.filesystem.denyRead | index("~/mine") != null and index("~/.config/aws") != null)
    and (.sandbox.filesystem.denyRead | map(select(. == "~/.kube")) | length == 1)
    and (.permissions.deny | index("Read(~/mine/**)") != null and index("Read(~/.codex/auth.json)") != null)
  ' "${OUTPUT_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN managed settings EXPECT agents can't read the MCP configs that carry work tokens" {
  run jq -e '
    (.sandbox.filesystem.denyRead | index("~/.cursor/mcp.json") != null and index("~/.config/claude/.claude.json") != null)
    and (.permissions.deny | index("Read(~/.cursor/mcp.json)") != null and index("Read(~/.config/claude/.claude.json)") != null)
  ' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN managed settings EXPECT agents can't read Claude's config backups" {
  run jq -e '
    (.sandbox.filesystem.denyRead | index("~/.config/claude/.claude.json.backup") != null and index("~/.config/claude/backups") != null)
    and (.permissions.deny | index("Read(~/.config/claude/backups/**)") != null)
  ' "${MANAGED_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN live allowRead exceptions inside denied paths EXPECT they're dropped and others kept" {
  input_file="${TEST_TMPDIR}/input.json"
  jq --arg home "${HOME}" '.sandbox.filesystem.allowRead = ["~/.config/aws/credentials", ($home + "/.Config//aws"), "~/.kube/./config", "~", "~/Projects/notes"]' \
    "${MANAGED_FILE}" >"${input_file}"
  run_modify "${input_file}"
  run jq -c '.sandbox.filesystem.allowRead' "${OUTPUT_FILE}"
  [[ "${output}" == '["~/Projects/notes"]' ]] || { echo "${output}"; false; }
}

@test "GIVEN allowRead exceptions spelled with .., ./, doubled slashes or as an absolute ancestor EXPECT they're dropped" {
  input_file="${TEST_TMPDIR}/input.json"
  parent="$(dirname "${HOME}")"
  jq --arg home "${HOME}" --arg parent "${parent}" '.sandbox.filesystem.allowRead = [
      "~/.config/claude/../aws/credentials", "~/.config/././aws/credentials",
      ($parent + "//" + ($home | split("/") | last) + "/.config/aws/credentials"),
      $parent, "relative/path", "~/Projects/notes"]' \
    "${MANAGED_FILE}" >"${input_file}"
  run_modify "${input_file}"
  run jq -c '.sandbox.filesystem.allowRead' "${OUTPUT_FILE}"
  [[ "${output}" == '["~/Projects/notes"]' ]] || { echo "${output}"; false; }
}
