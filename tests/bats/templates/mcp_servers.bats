#!/usr/bin/env bats

# The stdio MCP servers run outside the agent sandbox, so they must start
# the pinned install by absolute path and never go through a package
# runner, which would run whatever the working directory supplies.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"
load "${BATS_TEST_DIRNAME}/../helpers/mcp_pins"

CLAUDE=private_dot_config/claude/modify_private_dot_claude.json.tmpl
LAUNCHDARKLY=bin/executable_work-launchdarkly-mcp.tmpl

setup() {
  mcp_pins_setup
}

# Prints the mcpServers object Claude Code ends up with.
claude_servers() {
  render "${CLAUDE}" "$@" >"${BATS_TEST_TMPDIR}/modify"
  printf '{}\n' | HOME="${FAKE_HOME}" bash "${BATS_TEST_TMPDIR}/modify" | jq .mcpServers
}

@test "GIVEN a work machine EXPECT each pinned server started by absolute path with its own arguments" {
  # What the pins should turn into, worked out here without the template.
  expected="$(mcp_pins | jq -S --arg installs "$(mise_data_dir)/installs" '
    .node_major as $node | .servers | map_values({
      command: "\($installs)/node/\($node)/bin/node",
      args: (["\($installs)/npm-\(.package | ltrimstr("@") | gsub("/"; "-"))/\(.version)/node_modules/\(.package)/\(.entry)"] + .args)
    })')"
  [[ "$(jq length <<<"${expected}")" -eq 2 ]] || false
  jq -e '."azure-devops".args[1:] == ["mindbody"] and .launchdarkly.args[1:] == ["start", "--scope", "read"]' <<<"${expected}"

  claude_servers false >"${BATS_TEST_TMPDIR}/servers.json"
  jq -e --argjson want "${expected}" '."azure-devops" | {command, args} == $want."azure-devops"' "${BATS_TEST_TMPDIR}/servers.json"

  # LaunchDarkly starts through its wrapper, which holds the same command.
  render "${LAUNCHDARKLY}" false >"${BATS_TEST_TMPDIR}/wrapper"
  grep -Fq -- "exec '$(jq -r .launchdarkly.command <<<"${expected}")' " "${BATS_TEST_TMPDIR}/wrapper"
  grep -Fq -- "$(jq -r '.launchdarkly.args | map("\u0027\(.)\u0027") | join(" ")' <<<"${expected}") 3< <(" "${BATS_TEST_TMPDIR}/wrapper"
}

@test "GIVEN any machine EXPECT no package runner and no leftover pin in the config" {
  for personal in true false; do
    claude_servers "${personal}" >"${BATS_TEST_TMPDIR}/servers.json"
    run ! grep -E 'bunx|npx|dlx|aubx' "${BATS_TEST_TMPDIR}/servers.json"
    jq -e 'all(.[]; has("npm") | not) and all(.[] | select(.type == "stdio"); .command | startswith("/"))' \
      "${BATS_TEST_TMPDIR}/servers.json"
  done
}

@test "GIVEN a personal machine EXPECT no stdio servers" {
  claude_servers true | jq -e 'all(.[]; .type != "stdio")'
}

@test "GIVEN a server that isn't pinned EXPECT the render to fail" {
  local -a bad=(
    '{"mcp":{"shared":{"servers":{"launchdarkly":{"command":"bunx"}}}}}'
    '{"mcp":{"shared":{"servers":{"launchdarkly":{"npm":{"version":"latest"}}}}}}'
    '{"mcp":{"shared":{"servers":{"launchdarkly":{"npm":{"version":"0.7"}}}}}}'
    '{"mcp":{"shared":{"servers":{"launchdarkly":{"npm":{"entry":""}}}}}}'
    '{"mcp":{"shared":{"servers":{"launchdarkly":{"npm":{"entry":"../../x.js"}}}}}}'
    '{"mcp":{"shared":{"servers":{"new":{"type":"stdio","args":["x"]}}}}}'
    '{"mcp":{"node_major":"lts"}}'
  )
  for override in "${bad[@]}"; do
    run --separate-stderr render "${CLAUDE}" false "${override}"
    echo "${override}: ${stderr}"
    [[ "${status}" -ne 0 ]] || false
    [[ "${stderr}" == *mcp.toml:* ]] || false
  done
}

@test "GIVEN a work machine EXPECT the global mise config lists the pins so prune keeps them" {
  run --separate-stderr render private_dot_config/mise/mise.toml.tmpl false
  [[ "${status}" -eq 0 ]] || false

  while IFS= read -r line; do
    grep -Fqx -- "${line}" <<<"${output}"
  done < <(mcp_pins | jq -r '"node = \"\(.node_major)\"", (.servers[] | "\"npm:\(.package)\" = \"\(.version)\"")')
}
