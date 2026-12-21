#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE_PATH="${REPO_ROOT}/home/dot_cursor/private_mcp.json.tmpl"
  REAL_CHEZMOI_BIN="$(command -v chezmoi)"
  TEST_TMPDIR="$(mktemp -d)"
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

# Renders in account mode, as on a personal Mac. The fake op returns sk-mock
# for the agent PAT, which must never be rendered, and ghp_mock for the MCP PAT.
render() {
  local override_file="${TEST_TMPDIR}/override.json"
  printf '{"personal":%s}\n' "${1}" >"${override_file}"
  chezmoi_execute_template --source "${REPO_ROOT}/home" --override-data-file "${override_file}" <"${TEMPLATE_PATH}"
}

@test "GIVEN a personal Mac EXPECT Cursor gets no GitHub MCP server" {
  run --separate-stderr render true

  [[ "${status}" -eq 0 ]]
  run jq -e '.mcpServers == {}' <<<"${output}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a work machine EXPECT Cursor's GitHub MCP server keeps the MCP PAT" {
  run --separate-stderr render false

  [[ "${status}" -eq 0 ]]
  run jq -e '.mcpServers.github.headers.Authorization == "Bearer ghp_mock"' <<<"${output}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN a personal Mac EXPECT Cursor's MCP config holds no agent token" {
  run --separate-stderr render true

  [[ "${status}" -eq 0 ]]
  [[ "${output}" != *sk-mock* ]]
}

# A personal Mac still bootstrapping uses a 1Password service account, which
# can't read the agent PAT. It must not fall back to the broader MCP PAT.
@test "GIVEN a personal Mac in service-account mode EXPECT no MCP PAT is rendered" {
  config="${TEST_TMPDIR}/chezmoi.toml"
  printf '[onepassword]\nmode = "service"\n[data]\npersonal = true\n' >"${config}"

  run --separate-stderr env OP_SERVICE_ACCOUNT_TOKEN=mock bash -c \
    'source "${0}/../../helpers/chezmoi.bash"; chezmoi_execute_template --config "${1}" --source "${2}/home" <"${3}"' \
    "${BATS_TEST_DIRNAME}" "${config}" "${REPO_ROOT}" "${TEMPLATE_PATH}"

  [[ "${status}" -eq 0 ]]
  [[ "${output}" != *ghp_mock* ]]
}
