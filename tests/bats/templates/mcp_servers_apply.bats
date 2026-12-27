#!/usr/bin/env bats

# Runs the real `chezmoi apply` from a small copy of the source into a scratch
# home, with a fake mise. A targeted apply skips scripts, so it must not point
# Claude at servers that aren't installed.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"
load "${BATS_TEST_DIRNAME}/../helpers/mcp_pins"

SCRIPT=.chezmoiscripts/macOS/run_onchange_before_install-pinned-mcp-servers.sh.tmpl
CLAUDE=private_dot_config/claude/modify_private_dot_claude.json.tmpl

setup() {
  mcp_pins_setup
  SOURCE="${BATS_TEST_TMPDIR}/source"
  mkdir -p "${SOURCE}/.chezmoiscripts/macOS" "${SOURCE}/private_dot_config/claude" \
    "${FAKE_HOME}/.local/state/chezmoi-private"
  cp -R "${REPO_ROOT}/home/.chezmoidata" "${REPO_ROOT}/home/.chezmoitemplates" "${SOURCE}/"
  cp "${REPO_ROOT}/home/${SCRIPT}" "${SOURCE}/${SCRIPT}"
  cp "${REPO_ROOT}/home/${CLAUDE}" "${SOURCE}/${CLAUDE}"

  render "${CLAUDE}" false >/dev/null # writes chezmoi.toml
  fake_mise_setup

  CLAUDE_CONFIG="${FAKE_HOME}/.config/claude/.claude.json"
}

apply() {
  HOME="${FAKE_HOME}" PATH="${BATS_TEST_TMPDIR}/bin:${CHEZMOI_HELPERS_DIR}/bin:${PATH}" \
    "${REAL_CHEZMOI_BIN}" apply --force --no-tty --config "${BATS_TEST_TMPDIR}/chezmoi.toml" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --source "${SOURCE}" \
    --destination "${FAKE_HOME}" "$@"
}

@test "GIVEN servers not installed EXPECT a targeted apply to stop and keep the working config" {
  mkdir -p "$(dirname "${CLAUDE_CONFIG}")"
  printf '{"old":true}\n' >"${CLAUDE_CONFIG}"
  run apply "${CLAUDE_CONFIG}"
  echo "${output}"
  [[ "${status}" -ne 0 ]] || false
  [[ "${output}" == *"full \`chezmoi apply\`"* ]] || false
  [[ "$(cat "${CLAUDE_CONFIG}")" == '{"old":true}' ]] || false
  [[ ! -s "${MISE_LOG}" ]] || false
}

@test "GIVEN servers not installed EXPECT a dry run to work" {
  run apply --dry-run "${CLAUDE_CONFIG}"
  echo "${output}"
  [[ "${status}" -eq 0 ]] || false
}

@test "GIVEN a full apply EXPECT the install first, then the config, then targeted applies to work" {
  run apply
  echo "${output}"
  [[ "${status}" -eq 0 ]] || false
  grep -Fq 'install node@' "${MISE_LOG}"
  jq -e '.mcpServers.launchdarkly.command' "${CLAUDE_CONFIG}"

  rm "${CLAUDE_CONFIG}"
  apply "${CLAUDE_CONFIG}"
  [[ -f "${CLAUDE_CONFIG}" ]] || false
}

@test "GIVEN installed files that went missing EXPECT the next full apply to reinstall them" {
  apply
  entry="$(tail -n1 "${MISE_FILES}" | cut -d'|' -f2)"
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
