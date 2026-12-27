#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE_PATH="${REPO_ROOT}/home/private_dot_config/claude/modify_private_dot_claude.json.tmpl"
  REAL_CHEZMOI_BIN="$(command -v chezmoi)"

  TEST_TMPDIR="$(mktemp -d)"
  MOCK_BIN_DIR="${TEST_TMPDIR}/bin"
  mkdir -p "${MOCK_BIN_DIR}"

  export PATH="${MOCK_BIN_DIR}:${PATH}"

  RENDERED_SCRIPT="${TEST_TMPDIR}/modify_dot_claude"
  render_script false
}

# The GitHub MCP auth depends on the profile: personal Macs in account mode read
# the agent PAT at connect time, and work Macs the MCP PAT. The fake op returns
# sk-mock, ghp_mock and ld_mock for the tokens, which must never be rendered. These tests run in
# account mode, as on a personal Mac.
render_script() {
  local override_file="${TEST_TMPDIR}/override.json"
  printf '{"personal":%s}\n' "${1}" >"${override_file}"
  chezmoi_private_config "${TEST_TMPDIR}/config.json"
  chezmoi_execute_template --config "${TEST_TMPDIR}/config.json" --config-format json --source "${REPO_ROOT}/home" --override-data-file "${override_file}" <"${TEMPLATE_PATH}" >"${RENDERED_SCRIPT}"
  chmod +x "${RENDERED_SCRIPT}"
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

@test "GIVEN existing claude state EXPECT only mcpServers is replaced" {
  input_file="${TEST_TMPDIR}/input.json"
  output_file="${TEST_TMPDIR}/output.json"
  cat >"${input_file}" <<'JSON'
{
  "keep": true,
  "mcpServers": {
    "old": {
      "command": "old"
    }
  }
}
JSON

  run env HOME="${TEST_TMPDIR}" bash -c '"${0}" <"${1}" >"${2}"' "${RENDERED_SCRIPT}" "${input_file}" "${output_file}"

  [[ "${status}" -eq 0 ]]
  run jq -e '.keep == true' "${output_file}"
  [[ "${status}" -eq 0 ]]
  run jq -e '.mcpServers.old == null' "${output_file}"
  [[ "${status}" -eq 0 ]]
  run jq -e --arg helper "${HOME}/bin/work-github-mcp-headers" '.mcpServers.github.headersHelper == $helper' "${output_file}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN invalid claude state EXPECT script creates json object with mcpServers" {
  output_file="${TEST_TMPDIR}/output.json"

  run env HOME="${TEST_TMPDIR}" bash -c 'printf "%s\n" "not-json" | "${0}" >"${1}"' "${RENDERED_SCRIPT}" "${output_file}"

  [[ "${status}" -eq 0 ]]
  run jq -e --arg helper "${HOME}/bin/work-github-mcp-headers" '.mcpServers.github.headersHelper == $helper' "${output_file}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a work Mac EXPECT wrappers instead of rendered tokens" {
  output_file="${TEST_TMPDIR}/output.json"
  run env HOME="${TEST_TMPDIR}" bash -c 'printf "{}\n" | "${0}" >"${1}"' "${RENDERED_SCRIPT}" "${output_file}"
  [[ "${status}" -eq 0 ]] || false

  run jq -e --arg bin "${HOME}/bin" '.mcpServers
    | (.github | .headersHelper == "\($bin)/work-github-mcp-headers" and (has("headers") | not))
    and .launchdarkly == {type: "stdio", command: "\($bin)/work-launchdarkly-mcp", env: {}}' "${output_file}"
  [[ "${status}" -eq 0 ]] || false
  run grep -cE 'ghp_mock|ld_mock|sk-mock' "${RENDERED_SCRIPT}"
  [[ "${output}" == 0 ]]
}

@test "GIVEN a personal Mac EXPECT the GitHub MCP server reads the agent PAT at connect time" {
  render_script true

  output_file="${TEST_TMPDIR}/output.json"

  run env HOME="${TEST_TMPDIR}" bash -c 'printf "{}\n" | "${0}" >"${1}"' "${RENDERED_SCRIPT}" "${output_file}"

  [[ "${status}" -eq 0 ]]
  run jq -e --arg helper "${HOME}/bin/gh-agent-mcp-headers" \
    '.mcpServers.github.headersHelper == $helper and .mcpServers.github.headers == null' "${output_file}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a personal Mac EXPECT the rendered script holds no agent token" {
  render_script true

  run grep -c sk-mock "${RENDERED_SCRIPT}"
  [[ "${output}" == 0 ]]
}

# A personal Mac still bootstrapping uses a 1Password service account, which
# can't read the agent PAT. It must not fall back to the broader MCP PAT.
@test "GIVEN a personal Mac in service-account mode EXPECT no MCP PAT is rendered" {
  config="${TEST_TMPDIR}/chezmoi.toml"
  printf 'scriptTempDir = "%s/.local/state/chezmoi-private"\n[onepassword]\nmode = "service"\n[data]\npersonal = true\n' "${HOME}" >"${config}"

  OP_SERVICE_ACCOUNT_TOKEN=mock chezmoi_execute_template --config "${config}" \
    --source "${REPO_ROOT}/home" <"${TEMPLATE_PATH}" >"${RENDERED_SCRIPT}"

  run grep -c ghp_mock "${RENDERED_SCRIPT}"
  [[ "${output}" == 0 ]]
}
