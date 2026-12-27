#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  REAL_CHEZMOI_BIN="$(command -v chezmoi)"
  FAKE_HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${FAKE_HOME}/.cursor"
  printf '[onepassword]\nmode = "account"\n[data]\npersonal = false\ntransient = false\nheadless = false\nshell = "zsh"\n' \
    >"${BATS_TEST_TMPDIR}/chezmoi.toml"
}

# Succeeds if the rendered list has Cursor's MCP config on a line of its own.
removes_cursor_config() {
  HOME="${FAKE_HOME}" chezmoi_execute_template --config "${BATS_TEST_TMPDIR}/chezmoi.toml" \
    --source "${REPO_ROOT}/home" <"${REPO_ROOT}/home/.chezmoiremove" >"${BATS_TEST_TMPDIR}/list"
  # The entries around it must survive its whitespace trimming.
  grep -Fxq 'Library/LaunchAgents/homebrew.mxcl.herdr-mx.plist' "${BATS_TEST_TMPDIR}/list" || return 2
  grep -Fxq '.cursor/mcp.json' "${BATS_TEST_TMPDIR}/list"
}

@test "GIVEN the Cursor config a work machine rendered EXPECT it removed" {
  cat >"${FAKE_HOME}/.cursor/mcp.json" <<'JSON'
{
  "mcpServers": {
    "azure-devops": { "command": "node", "args": ["index.js", "mindbody"] },
    "github": { "headers": { "Authorization": "Bearer ghp_mock" } },
    "launchdarkly": { "command": "node", "args": ["start", "--api-key", "ld_mock"] }
  }
}
JSON
  removes_cursor_config
}

@test "GIVEN the empty Cursor config a personal machine rendered EXPECT it removed" {
  printf '{\n  "mcpServers": {}\n}\n' >"${FAKE_HOME}/.cursor/mcp.json"
  removes_cursor_config
}

@test "GIVEN a Cursor config from elsewhere, or none EXPECT nothing removed" {
  printf '{"mcpServers": {"mine": {"command": "mine"}}}\n' >"${FAKE_HOME}/.cursor/mcp.json"
  run removes_cursor_config
  [[ "${status}" -eq 1 ]] || false
  printf 'not json' >"${FAKE_HOME}/.cursor/mcp.json"
  run removes_cursor_config
  [[ "${status}" -eq 1 ]] || false
  rm "${FAKE_HOME}/.cursor/mcp.json"
  run removes_cursor_config
  [[ "${status}" -eq 1 ]]
}
