#!/usr/bin/env bats

# The stdio MCP servers run outside the agent sandbox, so both configs must
# start the pinned install by absolute path and never go through a package
# runner, which would run whatever the working directory supplies.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"
load "${BATS_TEST_DIRNAME}/../helpers/mcp_pins"

CURSOR=dot_cursor/private_mcp.json.tmpl
CLAUDE=private_dot_config/claude/modify_private_dot_claude.json.tmpl

setup() {
  mcp_pins_setup
}

# Prints the mcpServers object each app ends up with.
servers_of() {
  if [[ "${1}" == "${CURSOR}" ]]; then
    render "$@" | jq .mcpServers
  else
    render "$@" >"${BATS_TEST_TMPDIR}/modify"
    printf '{}\n' | HOME="${FAKE_HOME}" bash "${BATS_TEST_TMPDIR}/modify" | jq .mcpServers
  fi
}

@test "GIVEN a work machine EXPECT both apps start each pinned server by absolute path" {
  # What the pins should turn into, worked out here without the template.
  expected="$(mcp_pins | jq -S --arg installs "$(mise_data_dir)/installs" '
    .node_major as $node | .servers | map_values({
      command: "\($installs)/node/\($node)/bin/node",
      args: (["\($installs)/npm-\(.package | ltrimstr("@") | gsub("/"; "-"))/\(.version)/node_modules/\(.package)/\(.entry)"] + .args)
    })')"
  [[ "$(jq length <<<"${expected}")" -eq 2 ]] || false

  for app in "${CURSOR}" "${CLAUDE}"; do
    # LaunchDarkly's API key is added last, from 1Password; the pins don't hold it.
    actual="$(servers_of "${app}" false | jq -S '
      with_entries(select(.value.type == "stdio") | .value |= {command, args})
      | .launchdarkly.args |= .[:-1]')"
    [[ "${actual}" == "${expected}" ]] || {
      printf 'expected: %s\nactual: %s\n' "${expected}" "${actual}"
      return 1
    }
  done
}

@test "GIVEN a work machine EXPECT the servers keep their own arguments" {
  for app in "${CURSOR}" "${CLAUDE}"; do
    servers_of "${app}" false >"${BATS_TEST_TMPDIR}/servers.json"
    jq -e '."azure-devops".args[1:] == ["mindbody"]' "${BATS_TEST_TMPDIR}/servers.json"
    jq -e '.launchdarkly | .args[1:-1] == ["start", "--scope", "read", "--api-key"] and .env == {}' \
      "${BATS_TEST_TMPDIR}/servers.json"
  done
}

@test "GIVEN any machine EXPECT no package runner and no leftover pin in the configs" {
  for app in "${CURSOR}" "${CLAUDE}"; do
    for personal in true false; do
      servers_of "${app}" "${personal}" >"${BATS_TEST_TMPDIR}/servers.json"
      run ! grep -E 'bunx|npx|dlx|aubx' "${BATS_TEST_TMPDIR}/servers.json"
      jq -e 'all(.[]; has("npm") | not) and all(.[] | select(.type == "stdio"); .command | startswith("/"))' \
        "${BATS_TEST_TMPDIR}/servers.json"
    done
  done
}

@test "GIVEN a personal machine EXPECT no stdio servers" {
  for app in "${CURSOR}" "${CLAUDE}"; do
    servers_of "${app}" true | jq -e 'all(.[]; .type != "stdio")'
  done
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
    run --separate-stderr render "${CURSOR}" false "${override}"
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
