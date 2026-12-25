#!/usr/bin/env bats

# Runs the real `chezmoi apply` from a small copy of the source into a scratch
# home, with a fake mise. A targeted apply skips scripts, so it must not point
# an app at servers that aren't installed.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"
load "${BATS_TEST_DIRNAME}/../helpers/mcp_pins"

SCRIPT=.chezmoiscripts/macOS/run_onchange_before_install-pinned-mcp-servers.sh.tmpl
CLAUDE=private_dot_config/claude/modify_private_dot_claude.json.tmpl

setup() {
  mcp_pins_setup
  SOURCE="${BATS_TEST_TMPDIR}/source"
  mkdir -p "${SOURCE}/.chezmoiscripts/macOS" "${SOURCE}/dot_cursor" "${SOURCE}/private_dot_config/claude" \
    "${BATS_TEST_TMPDIR}/bin" "${FAKE_HOME}/.local/state/chezmoi-private"
  cp -R "${REPO_ROOT}/home/.chezmoidata" "${REPO_ROOT}/home/.chezmoitemplates" "${SOURCE}/"
  cp "${REPO_ROOT}/home/${SCRIPT}" "${SOURCE}/${SCRIPT}"
  cp "${REPO_ROOT}/home/dot_cursor/private_mcp.json.tmpl" "${SOURCE}/dot_cursor/"
  cp "${REPO_ROOT}/home/${CLAUDE}" "${SOURCE}/${CLAUDE}"

  # The fake mise logs its call and creates the files a real install would.
  export MISE_LOG="${BATS_TEST_TMPDIR}/mise.log" MISE_FILES="${BATS_TEST_TMPDIR}/files"
  : >"${MISE_LOG}"
  render dot_cursor/private_mcp.json.tmpl false |
    jq -r '.mcpServers[] | select(.type == "stdio") | .command, .args[0]' >"${MISE_FILES}"
  cat >"${BATS_TEST_TMPDIR}/bin/mise" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >>"${MISE_LOG}"
while IFS= read -r file; do
  mkdir -p "$(dirname "${file}")"
  : >"${file}"
done <"${MISE_FILES}"
SH
  chmod +x "${BATS_TEST_TMPDIR}/bin/mise"

  CURSOR_CONFIG="${FAKE_HOME}/.cursor/mcp.json"
  CLAUDE_CONFIG="${FAKE_HOME}/.config/claude/.claude.json"
}

apply() {
  HOME="${FAKE_HOME}" PATH="${BATS_TEST_TMPDIR}/bin:${CHEZMOI_HELPERS_DIR}/bin:${PATH}" \
    "${REAL_CHEZMOI_BIN}" apply --force --no-tty --config "${BATS_TEST_TMPDIR}/chezmoi.toml" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --source "${SOURCE}" \
    --destination "${FAKE_HOME}" "$@"
}

@test "GIVEN servers not installed EXPECT a targeted apply to stop and keep the working config" {
  mkdir -p "$(dirname "${CURSOR_CONFIG}")" "$(dirname "${CLAUDE_CONFIG}")"
  for config in "${CURSOR_CONFIG}" "${CLAUDE_CONFIG}"; do
    printf '{"old":true}\n' >"${config}"
    run apply "${config}"
    echo "${output}"
    [[ "${status}" -ne 0 ]] || false
    [[ "${output}" == *"full \`chezmoi apply\`"* ]] || false
    [[ "$(cat "${config}")" == '{"old":true}' ]] || false
  done
  [[ ! -s "${MISE_LOG}" ]] || false
}

@test "GIVEN servers not installed EXPECT a dry run to work" {
  run apply --dry-run "${CURSOR_CONFIG}"
  echo "${output}"
  [[ "${status}" -eq 0 ]] || false
}

@test "GIVEN a full apply EXPECT the install first, then both configs, then targeted applies to work" {
  run apply
  echo "${output}"
  [[ "${status}" -eq 0 ]] || false
  grep -Fqx 'install node@24' "${MISE_LOG}"
  jq -e '.mcpServers.launchdarkly.command' "${CURSOR_CONFIG}" "${CLAUDE_CONFIG}"

  rm "${CURSOR_CONFIG}"
  apply "${CURSOR_CONFIG}"
  [[ -f "${CURSOR_CONFIG}" ]] || false
}

@test "GIVEN installed files that went missing EXPECT the next full apply to reinstall them" {
  apply
  entry="$(tail -n1 "${MISE_FILES}")"
  # Twice in a row: the script's content must differ each time files are missing.
  for _ in 1 2; do
    rm "${entry}"
    : >"${MISE_LOG}"
    apply
    [[ -s "${MISE_LOG}" ]] || false
    [[ -f "${entry}" ]] || false
  done
}

@test "GIVEN everything installed EXPECT later applies not to call mise" {
  apply
  apply
  : >"${MISE_LOG}"
  apply
  [[ ! -s "${MISE_LOG}" ]] || false
}
