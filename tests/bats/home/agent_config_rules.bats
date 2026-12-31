#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"

# Security rules for the agent config this repo renders: Claude's settings and
# MCP servers, the plugin manifest and the nono profile.
# helpers/agent_config_rules.py holds the rules and agent_config_allowlist.toml
# what they allow. nono/claude_agent_profile.bats covers what the nono profile
# opens, secret paths included. This repo renders no Codex config yet, and the
# "sources" rule fails when it starts to.
#
# Each rule has a test on the real render, and tests that break a copy of the
# render to prove the rule catches it.

# Never created: a fixed path keeps the render out of the temp folder, which
# agents can write.
RENDER_HOME="/Users/agent-config-rules"

# Renders a template for the profile in config.toml, away from the user's
# chezmoi config and home. The fake op answers every 1Password lookup.
render() {
  HOME="${RENDER_HOME}" CHEZMOI_SOURCE_CHECK=off PATH="${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin" \
    "${CHEZMOI_BIN}" execute-template --config "${BATS_FILE_TMPDIR}/config.toml" --source "${REPO_ROOT}" \
    <"${REPO_ROOT}/home/${1}"
}

# Runs a rendered modify script as on a new machine, with no file to modify.
run_modify_script() {
  HOME="${BATS_FILE_TMPDIR}/home" bash "${1}" </dev/null
}

render_agent_config() {
  local personal="$1" out="$2" scripts="${BATS_FILE_TMPDIR}/scripts"
  mkdir -p "${out}" "${scripts}" "${BATS_FILE_TMPDIR}/home"
  cat >"${BATS_FILE_TMPDIR}/config.toml" <<TOML
scriptTempDir = "${RENDER_HOME}/.local/state/chezmoi-private"
[onepassword]
mode = "account"
[data]
personal = ${personal}
transient = false
shell = "zsh"
[data.agent_sandbox.nono]
op_dirs = ["$(realpath "${CHEZMOI_HELPERS_DIR}/bin")/"]
TOML
  render private_dot_config/claude/modify_settings.json.tmpl >"${scripts}/settings"
  run_modify_script "${scripts}/settings" >"${out}/settings.json"
  render private_dot_config/claude/modify_private_dot_claude.json.tmpl >"${scripts}/claude"
  run_modify_script "${scripts}/claude" >"${out}/claude.json"
  render private_dot_config/claude/plugins/modify_installed_plugins.json >"${out}/installed_plugins.json"
  render bin/executable_claude-session-guard.tmpl >"${out}/claude-session-guard"
  cp "${REPO_ROOT}/home/bin/executable_gh-agent-mcp-headers" "${out}/gh-agent-mcp-headers"
  if [[ ${personal} == false ]]; then
    render bin/executable_work-github-mcp-headers.tmpl >"${out}/work-github-mcp-headers"
    render bin/executable_work-launchdarkly-mcp.tmpl >"${out}/work-launchdarkly-mcp"
    render .chezmoiscripts/macOS/run_onchange_before_store-mcp-tokens.sh.tmpl >"${out}/store-mcp-tokens"
  fi
  # Work machines get neither the nono profile nor its gh config.
  if [[ ${personal} == true ]]; then
    render private_dot_config/nono/profiles/claude-agent.json.tmpl >"${out}/nono.json"
    cp "${REPO_ROOT}/home/private_dot_config/agent-sandbox/gh/config.yml" "${out}/agent-gh-config.yml"
  fi
}

setup_file() {
  set -euo pipefail
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  CHEZMOI_BIN="$(command -v chezmoi)"
  export REPO_ROOT CHEZMOI_BIN
  render_agent_config true "${BATS_FILE_TMPDIR}/rendered/personal"
  render_agent_config false "${BATS_FILE_TMPDIR}/rendered/work"
}

setup() {
  RENDERED="${BATS_TEST_TMPDIR}/rendered"
  cp -R "${BATS_FILE_TMPDIR}/rendered" "${RENDERED}"
}

check() {
  run python3 -I "${CHEZMOI_HELPERS_DIR}/agent_config_rules.py" "${1}" "${RENDERED}" "${RENDER_HOME}" "${REPO_ROOT}" ${ALLOW_LIST:+"${ALLOW_LIST}"}
}

expect_clean() {
  check "${1}"
  echo "${output}"
  [[ ${status} -eq 0 && -z ${output} ]]
}

# Edits a rendered file with a jq filter ($home is the rendered home), then
# expects the rule to report only that, with the given text in it.
expect_caught() {
  local rule="$1" file="${RENDERED}/$2" filter="$3" message="$4"
  cp "${file}" "${BATS_TEST_TMPDIR}/original"
  jq --arg home "${RENDER_HOME}" "${filter}" "${BATS_TEST_TMPDIR}/original" >"${file}"
  check "${rule}"
  echo "${filter} -> ${output}"
  cp "${BATS_TEST_TMPDIR}/original" "${file}"
  [[ ${status} -eq 1 && ${#lines[@]} -eq 1 && ${output} == *"${message}"* ]]
}

@test "GIVEN the rendered agent config EXPECT hooks run only programs from ~/bin or a plugin" {
  expect_clean hooks
}

@test "GIVEN a hook from anywhere else EXPECT the hooks rule catches it" {
  local command
  # shellcheck disable=SC2016 # The hook commands hold literal $ and backticks.
  for command in \
    '/Users/agent-config-rules/Projects/repo/hook.sh' \
    '/Users/agent-config-rules/bin/../Projects/hook.sh' \
    '/tmp/hook.sh' \
    '$TMPDIR/hook.sh' \
    './hook.sh' \
    'claude-session-guard' \
    'bash /Users/agent-config-rules/bin/claude-session-guard' \
    '/Users/agent-config-rules/bin/not-managed' \
    '/Users/agent-config-rules/bin/claude-session-guard; /tmp/x' \
    '/Users/agent-config-rules/bin/claude-session-guard || /tmp/x' \
    '/Users/agent-config-rules/bin/claude-session-guard /tmp/x' \
    '/Users/agent-config-rules/bin/claude-session-guard `id`'; do
    expect_caught hooks work/settings.json \
      ".hooks.Stop = [{hooks: [{type: \"command\", command: $(jq -n --arg c "${command}" '$c')}]}]" "Stop hook"
  done
  expect_caught hooks work/settings.json '.hooks.Stop = [{hooks: [{type: "http", url: "https://example.com"}]}]' "has type"
}

@test "GIVEN a hook from a plugin folder EXPECT the hooks rule allows it" {
  jq --arg home "${RENDER_HOME}" '.hooks.Stop = [{hooks: [{type: "command", command: ($home + "/.config/claude/plugins/cache/m/p/hook.sh")}]}]' \
    "${BATS_FILE_TMPDIR}/rendered/work/settings.json" >"${RENDERED}/work/settings.json"
  expect_clean hooks
}

@test "GIVEN agents may write ~/bin EXPECT the hooks rule catches it" {
  jq '.sandbox.filesystem.allowWrite += ["~/bin"]' \
    "${BATS_FILE_TMPDIR}/rendered/work/settings.json" >"${RENDERED}/work/settings.json"
  check hooks
  [[ ${status} -eq 1 ]] || false
  [[ ${output} == *"runs a program agents can write"* ]] || false
}

@test "GIVEN another setting that runs a command EXPECT the hooks rule catches it" {
  expect_caught hooks work/settings.json '.statusLine.command = "bash /tmp/statusline.sh"' "statusLine runs"
  expect_caught hooks work/settings.json '.apiKeyHelper = "/tmp/key.sh"' "apiKeyHelper runs"
}

@test "GIVEN the rendered agent config EXPECT Claude's sandbox is on and opens only what was reviewed" {
  expect_clean sandbox
}

@test "GIVEN a weaker sandbox or a broad allow rule EXPECT the sandbox rule catches it" {
  expect_caught sandbox personal/settings.json '.sandbox.enabled = false' "sandbox.enabled"
  expect_caught sandbox personal/settings.json 'del(.sandbox.enabled)' "sandbox.enabled"
  expect_caught sandbox personal/settings.json '.sandbox.excludedCommands += ["git *"]' "excludedCommands: 'git *'"
  expect_caught sandbox personal/settings.json '.sandbox.filesystem.allowWrite += ["~/bin"]' "allowWrite: '~/bin'"
  expect_caught sandbox personal/settings.json '.sandbox.filesystem.allowWrite += ["~/Projects"]' "allowWrite: '~/Projects'"
  expect_caught sandbox personal/settings.json '.permissions.additionalDirectories += [$home + "/Projects"]' "additionalDirectories:"
  expect_caught sandbox personal/settings.json '.sandbox.filesystem.denyRead = ["~/other"]' "denyRead: '~/other'"
  expect_caught sandbox personal/settings.json '.sandbox.filesystem.denyWrite |= map(select(endswith("hooks") | not))' "denyWrite:"
  expect_caught sandbox personal/settings.json '.permissions.defaultMode = "bypassPermissions"' "bypassPermissions"
  expect_caught sandbox personal/settings.json '.permissions.allow = ["Bash(npm test)"]' "permissions.allow: 'Bash(npm test)'"
  local rule
  for rule in 'Bash(*)' 'Bash' 'Bash(:*)' '*'; do
    jq --arg rule "${rule}" '.permissions.allow = [$rule]' \
      "${BATS_FILE_TMPDIR}/rendered/personal/settings.json" >"${RENDERED}/personal/settings.json"
    check sandbox
    [[ ${status} -eq 1 ]] || false
    [[ ${output} == *"'${rule}' allows every command"* ]] || false
  done
}

@test "GIVEN the rendered agent config EXPECT only MCP servers from the allow list" {
  expect_clean mcp-servers
}

@test "GIVEN a new or changed MCP server EXPECT the MCP rule catches it" {
  expect_caught mcp-servers personal/claude.json '.mcpServers.new = {type: "http", url: "https://example.com/mcp"}' "'new' isn't on the allow list"
  expect_caught mcp-servers personal/claude.json '.mcpServers.notion = {type: "http", url: "https://mcp.notion.com/mcp"}' "'notion' isn't on the allow list"
  expect_caught mcp-servers work/claude.json '.mcpServers["azure-devops"].args[1] = "other"' "'azure-devops' differs"
  expect_caught mcp-servers work/claude.json '.mcpServers["azure-devops"].args[0] |= sub("/[0-9.]+/"; "/0.0.1/")' "'azure-devops' differs"
  expect_caught mcp-servers work/claude.json '.mcpServers.launchdarkly.command = "bunx"' "'launchdarkly' differs"
  expect_caught mcp-servers personal/claude.json 'del(.mcpServers.github)' "'github' is unused"
}

@test "GIVEN a token sent to another MCP server EXPECT the MCP rule catches it" {
  expect_caught mcp-servers work/claude.json '.mcpServers.launchdarkly.args = ["ghp_mock"]' "'launchdarkly' differs"
  expect_caught mcp-servers work/claude.json '.mcpServers.github.headers.Authorization = "Bearer ld_mock"' "'github' differs"
}

@test "GIVEN an MCP URL without https EXPECT the MCP rule catches it" {
  jq '.mcpServers.notion.url = "http://mcp.notion.com/mcp" | .mcpServers["azure-devops"].args += ["http://example.com"]' \
    "${BATS_FILE_TMPDIR}/rendered/work/claude.json" >"${RENDERED}/work/claude.json"
  check mcp-servers
  [[ ${status} -eq 1 ]] || false
  [[ ${output} == *"'notion' has a URL that isn't https"* ]] || false
  [[ ${output} == *"'azure-devops' passes an unencrypted URL"* ]] || false
}

@test "GIVEN every project MCP server approved EXPECT the MCP rule catches it" {
  expect_caught mcp-servers personal/settings.json '.enableAllProjectMcpServers = true' "enableAllProjectMcpServers approves any server"
}

@test "GIVEN a known exception that is fixed EXPECT its rule asks to remove it" {
  # Its own allow list, so this doesn't need a rule that's really broken.
  ALLOW_LIST="${BATS_TEST_TMPDIR}/allowlist.toml"
  cp "${REPO_ROOT}/tests/bats/home/agent_config_allowlist.toml" "${ALLOW_LIST}"
  cat >>"${ALLOW_LIST}" <<'TOML'
[[known_exceptions]]
rule = "literal-tokens"
profiles = ["work"]
violation = "claude.json: token at mcpServers.github.headers.Authorization"
issue = "https://github.com/drod3763/dotfiles/issues/181"
TOML
  jq '.mcpServers.github.headers.Authorization = "Bearer ghp_mock"' \
    "${BATS_FILE_TMPDIR}/rendered/work/claude.json" >"${RENDERED}/work/claude.json"
  expect_clean literal-tokens
  expect_caught literal-tokens work/claude.json 'del(.mcpServers.github.headers)' "known exception no longer applies"
}

@test "GIVEN the rendered agent config EXPECT only allowed marketplaces and pinned plugins" {
  expect_clean marketplaces
}

@test "GIVEN a new, changed or unpinned plugin source EXPECT the marketplace rule catches it" {
  expect_caught marketplaces work/settings.json '.extraKnownMarketplaces.new = {source: {source: "github", repo: "someone/plugins"}}' "marketplace 'new'"
  expect_caught marketplaces work/settings.json '.extraKnownMarketplaces.caveman.source.repo = "someone/caveman"' "marketplace 'caveman'"
  expect_caught marketplaces work/settings.json '.extraKnownMarketplaces.caveman.source.repo = "drod3763-x/caveman"' "marketplace 'caveman'"
  expect_caught marketplaces work/settings.json '.extraKnownMarketplaces["claude-plugins-official"] = {source: {source: "github", repo: "drod3763/x"}}' "replaces a built-in"
  expect_caught marketplaces work/installed_plugins.json '.plugins["caveman@caveman"][0].gitCommitSha = "main"' "isn't pinned"
  expect_caught marketplaces work/installed_plugins.json 'del(.plugins["caveman@caveman"])' "has no pinned version"
}

@test "GIVEN a marketplace the config dropped EXPECT the marketplace rule asks to remove its entry" {
  jq 'del(.extraKnownMarketplaces.arcus)' \
    "${BATS_FILE_TMPDIR}/rendered/work/settings.json" >"${RENDERED}/work/settings.json"
  check marketplaces
  [[ ${status} -eq 1 ]] || false
  [[ ${output} == *"allow list entry for marketplace 'arcus' is unused"* ]] || false
  [[ ${output} == *"plugin 'arcus-build@arcus' comes from an unknown marketplace"* ]] || false
}

@test "GIVEN the rendered nono profile EXPECT only reviewed credential routes, read from op://" {
  expect_clean nono-credentials
}

@test "GIVEN a nono credential from anywhere else EXPECT the nono rule catches it" {
  local routes='.network.custom_credentials'
  expect_caught nono-credentials personal/nono.json "${routes}.new = {credential_key: \"env://TOKEN\"}" "route 'new'"
  expect_caught nono-credentials personal/nono.json "${routes}.anthropic.credential_key = \"op://other/item/field\"" "route 'anthropic'"
  expect_caught nono-credentials personal/nono.json "del(${routes}.github_mcp)" "route 'github_mcp'"
  expect_caught nono-credentials personal/nono.json '.credential_capture.new = {command: ["/bin/cat", "/tmp/token"]}' "capture 'new'"
}

@test "GIVEN a nono credential sent to another host EXPECT the nono rule catches it" {
  expect_caught nono-credentials personal/nono.json '.network.custom_credentials.github_api.upstream = "https://example.com"' "route 'github_api'"
}

@test "GIVEN a nono capture command with another script or program EXPECT the nono rule catches it" {
  # Only the script changes. The op:// reference and op stay in the arguments.
  expect_caught nono-credentials personal/nono.json '.credential_capture.github_git.command[2] = "cat /tmp/token"' "capture 'github_git'"
  expect_caught nono-credentials personal/nono.json '.credential_capture.github_git.command[-1] = "/tmp/op"' "capture 'github_git'"
}

@test "GIVEN the rendered agent config EXPECT no literal token" {
  expect_clean literal-tokens
}

@test "GIVEN a literal token EXPECT the token rule catches it without printing it" {
  local token
  # Split, so secret scanners don't flag this file.
  for token in "ghp""_abc123" "github""_pat_abc123" "sk""-ant-abc123" "xox""b-123" "AKIA""ABCDEFGHIJKLMNOP" ld_mock; do
    expect_caught literal-tokens personal/settings.json ".env.NEW = \"x ${token}\"" "settings.json: token at env.NEW"
    [[ ${output} != *"${token}"* ]] || false
  done
  printf 'TOKEN=%s\n' "ghp""_abc123" >>"${RENDERED}/personal/claude-session-guard"
  check literal-tokens
  [[ ${status} -eq 1 ]] || false
  [[ ${output} == *"claude-session-guard: token at line"* ]] || false
}

@test "GIVEN the source tree EXPECT every file with MCP servers or Codex config is covered here" {
  expect_clean sources
}
