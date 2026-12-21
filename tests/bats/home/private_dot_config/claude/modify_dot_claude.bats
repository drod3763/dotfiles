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

# The GitHub MCP token depends on the profile: personal Macs in account mode get
# the agent PAT (the fake op's "credential" field, sk-mock), others the MCP PAT
# (ghp_mock). These tests run in account mode, as on a personal Mac.
render_script() {
  local override_file="${TEST_TMPDIR}/override.json"
  printf '{"personal":%s}\n' "${1}" >"${override_file}"
  chezmoi_execute_template --source "${REPO_ROOT}/home" --override-data-file "${override_file}" <"${TEMPLATE_PATH}" >"${RENDERED_SCRIPT}"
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

  run bash -c '"${0}" <"${1}" >"${2}"' "${RENDERED_SCRIPT}" "${input_file}" "${output_file}"

  [[ "${status}" -eq 0 ]]
  run jq -e '.keep == true' "${output_file}"
  [[ "${status}" -eq 0 ]]
  run jq -e '.mcpServers.old == null' "${output_file}"
  [[ "${status}" -eq 0 ]]
  run jq -e '.mcpServers.github.headers.Authorization == "Bearer ghp_mock"' "${output_file}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN invalid claude state EXPECT script creates json object with mcpServers" {
  output_file="${TEST_TMPDIR}/output.json"

  run bash -c 'printf "%s\n" "not-json" | "${0}" >"${1}"' "${RENDERED_SCRIPT}" "${output_file}"

  [[ "${status}" -eq 0 ]]
  run jq -e '.mcpServers.github.headers.Authorization == "Bearer ghp_mock"' "${output_file}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a personal Mac EXPECT the GitHub MCP server uses the agent PAT" {
  render_script true

  output_file="${TEST_TMPDIR}/output.json"

  run bash -c 'printf "{}\n" | "${0}" >"${1}"' "${RENDERED_SCRIPT}" "${output_file}"

  [[ "${status}" -eq 0 ]]
  run jq -e '.mcpServers.github.headers.Authorization == "Bearer sk-mock"' "${output_file}"
  [[ "${status}" -eq 0 ]]
}
