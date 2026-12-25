#!/usr/bin/env bats

# Uses a fake mise that only records its calls, never the real one.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"
load "${BATS_TEST_DIRNAME}/../../../helpers/mcp_pins"

SCRIPTS=.chezmoiscripts/macOS
TEMPLATE="${SCRIPTS}/run_onchange_before_install-pinned-mcp-servers.sh.tmpl"

setup() {
  mcp_pins_setup
  SCRIPT="${BATS_TEST_TMPDIR}/install.sh"
  export MISE_LOG="${BATS_TEST_TMPDIR}/mise.log"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  cat >"${BATS_TEST_TMPDIR}/bin/mise" <<'SH'
#!/bin/bash
printf '%s|%s|%s|%s|%s|%s\n' "$*" "${PWD}" "${MISE_DATA_DIR}" \
  "${MISE_NPM_PACKAGE_MANAGER}" "${MISE_NPM_PROVENANCE}" "${MISE_PROVENANCE_API_FAILURES_FATAL}" >>"${MISE_LOG}"
exit "${MISE_EXIT:-0}"
SH
  chmod +x "${BATS_TEST_TMPDIR}/bin/mise"
  render "${TEMPLATE}" false >"${SCRIPT}"
}

run_script() {
  HOME="${FAKE_HOME}" MISE_DATA_DIR=/elsewhere MISE_NPM_PROVENANCE=false \
    PATH="${BATS_TEST_TMPDIR}/bin:/usr/bin:/bin" bash "${SCRIPT}"
}

# Creates the files the MCP configs point at, as a real install would.
create_installed_files() {
  render dot_cursor/private_mcp.json.tmpl false |
    jq -r '.mcpServers[] | select(.type == "stdio") | .command, .args[0]' |
    while IFS= read -r file; do
      mkdir -p "$(dirname "${file}")"
      : >"${file}"
    done
}

@test "GIVEN a work machine EXPECT exactly the pinned specs installed" {
  create_installed_files
  run run_script
  [[ "${status}" -eq 0 ]] || false

  expected="$(mcp_pins | jq -r '"install node@\(.node_major)", (.servers[] | "install npm:\(.package)@\(.version)")' | sort)"
  [[ "$(cut -d'|' -f1 "${MISE_LOG}" | sort)" == "${expected}" ]] || false
}

@test "GIVEN other mise settings in the shell EXPECT the script's own folder and provenance checks" {
  create_installed_files
  run run_script
  [[ "${status}" -eq 0 ]] || false

  run cut -d'|' -f2- "${MISE_LOG}"
  [[ "$(sort -u <<<"${output}")" == "/|$(mise_data_dir)|aube|true|true" ]] || false
}

@test "GIVEN a failed install EXPECT the script to fail" {
  create_installed_files
  MISE_EXIT=1 run run_script
  [[ "${status}" -ne 0 ]] || false
}

@test "GIVEN an install that leaves an entry script missing EXPECT the script to fail and name it" {
  create_installed_files
  entry="$(render dot_cursor/private_mcp.json.tmpl false | jq -r '.mcpServers.launchdarkly.args[0]')"
  rm "${entry}"
  run run_script
  [[ "${status}" -eq 1 ]] || false
  [[ "${output}" == *"${entry} is missing"* ]] || false
}

@test "GIVEN a changed pin EXPECT the script content to change so chezmoi reruns it" {
  render "${TEMPLATE}" false '{"mcp":{"shared":{"servers":{"launchdarkly":{"npm":{"version":"99.0.0"}}}}}}' >"${SCRIPT}.new"
  grep -Fq 'npm:@launchdarkly/mcp-server@99.0.0' "${SCRIPT}.new"
  run ! cmp -s "${SCRIPT}" "${SCRIPT}.new"
}

@test "GIVEN a personal machine EXPECT an empty script, which chezmoi skips" {
  run --separate-stderr render "${TEMPLATE}" true
  [[ "${status}" -eq 0 ]] || false
  [[ -z "${output//[[:space:]]/}" ]] || false
}

# chezmoi runs before_ scripts in name order, and install-packages installs mise.
@test "GIVEN the script names EXPECT the packages script to run first" {
  [[ -f "${REPO_ROOT}/home/${SCRIPTS}/run_onchange_before_install-packages.sh.tmpl" ]] || false
  first="$(printf '%s\n' install-pinned-mcp-servers.sh install-packages.sh | LC_ALL=C sort | head -n1)"
  [[ "${first}" == install-packages.sh ]] || false
}
