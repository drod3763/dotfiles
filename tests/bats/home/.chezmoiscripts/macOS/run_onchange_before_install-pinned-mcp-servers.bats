#!/usr/bin/env bats

# Uses a fake mise (see mcp_pins.bash), never the real one.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"
load "${BATS_TEST_DIRNAME}/../../../helpers/mcp_pins"

SCRIPTS=.chezmoiscripts/macOS
TEMPLATE="${SCRIPTS}/run_onchange_before_install-pinned-mcp-servers.sh.tmpl"

setup() {
  mcp_pins_setup
  SCRIPT="${BATS_TEST_TMPDIR}/install.sh"
  fake_mise_setup
  render "${TEMPLATE}" false >"${SCRIPT}"
}

run_script() {
  HOME="${FAKE_HOME}" MISE_DATA_DIR=/elsewhere MISE_NPM_PROVENANCE=false \
    PATH="${BATS_TEST_TMPDIR}/bin:/usr/bin:/bin" bash "${SCRIPT}"
}

@test "GIVEN a work machine EXPECT exactly the pinned specs installed" {
  run run_script
  [[ "${status}" -eq 0 ]] || false

  expected="$(mcp_pins | jq -r '"install node@\(.node_major)", (.servers[] | "install npm:\(.package)@\(.version)")' | sort)"
  [[ "$(cut -d'|' -f1 "${MISE_LOG}" | sort)" == "${expected}" ]] || false
}

@test "GIVEN other mise settings in the shell EXPECT the script's own folder and provenance checks" {
  run run_script
  [[ "${status}" -eq 0 ]] || false

  run cut -d'|' -f2- "${MISE_LOG}"
  [[ "$(sort -u <<<"${output}")" == "/|$(mise_data_dir)|aube|true|true" ]] || false
}

@test "GIVEN a failed install EXPECT the script to fail" {
  MISE_EXIT=1 run run_script
  [[ "${status}" -ne 0 ]] || false
}

@test "GIVEN a server that's already there EXPECT only the missing ones installed" {
  run run_script
  [[ "${status}" -eq 0 ]] || false
  rm "$(grep -F launchdarkly "${MISE_FILES}" | cut -d'|' -f2)"
  : >"${MISE_LOG}"

  # mise still counts the version as installed, so it takes a forced install.
  run run_script
  [[ "${status}" -eq 0 ]] || false
  spec="$(mcp_pins | jq -r '.servers.launchdarkly | "npm:\(.package)@\(.version)"')"
  [[ "$(cut -d'|' -f1 "${MISE_LOG}")" == "install ${spec}"$'\n'"install --force ${spec}" ]] || false
}

@test "GIVEN an install that leaves an entry script missing EXPECT the script to fail and name it" {
  entry="$(grep -F launchdarkly "${MISE_FILES}" | cut -d'|' -f2)"
  # mise puts the file somewhere the configs don't expect.
  sed -i.bak '/launchdarkly/d' "${MISE_FILES}"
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
