#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE_PATH="${REPO_ROOT}/home/.chezmoiscripts/macOS/run_onchange_after_98a_configure-brew-apps.sh.tmpl"
  REAL_CHEZMOI_BIN="$(command -v chezmoi)"

  TEST_TMPDIR="$(mktemp -d)"
  MOCK_BIN_DIR="${TEST_TMPDIR}/bin"
  TEST_HOME="${TEST_TMPDIR}/home"
  mkdir -p "${MOCK_BIN_DIR}" "${TEST_HOME}/.config/yazi/flavors/catppuccin-mocha.yazi"

  cat > "${MOCK_BIN_DIR}/tldr" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

  cat > "${MOCK_BIN_DIR}/defaults" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${MOCK_DEFAULTS_CALLS_FILE:?}"
exit 0
EOF

  cat > "${MOCK_BIN_DIR}/ya" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${MOCK_YA_CALLS_FILE:?}"
exit 0
EOF

  cat > "${MOCK_BIN_DIR}/java" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

  cat > "${MOCK_BIN_DIR}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${MOCK_CURL_CALLS_FILE:?}"
printf '%s\n' "touch \"${MOCK_ITERM_MARKER_FILE:?}\""
EOF

  cat > "${MOCK_BIN_DIR}/sudo" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "-n" && "${2:-}" == "true" ]]; then
  exit 0
fi

if [[ "${1:-}" == "-v" ]]; then
  exit 0
fi

printf '%s\n' "$*" >> "${MOCK_SUDO_CALLS_FILE:?}"
exit 0
EOF

  # Never reach the real Homebrew: the Power Protect fallback checks
  # /Applications/Amphetamine.app, which exists on a real Mac. Report it as
  # already installed unless a test says otherwise.
  cat > "${MOCK_BIN_DIR}/brew" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${MOCK_BREW_CALLS_FILE:?}"
if [[ "${1:-}" == "list" ]]; then
  exit "${MOCK_BREW_LIST_STATUS:-0}"
fi
exit 0
EOF

  # The sudo keepalive's `sleep 10` outlives stop_sudo_keepalive and holds bats' fds open for 10s.
  cat > "${MOCK_BIN_DIR}/sleep" <<'EOF'
#!/usr/bin/env bash
/bin/sleep 0.01
EOF

  chmod +x "${MOCK_BIN_DIR}/tldr" "${MOCK_BIN_DIR}/defaults" "${MOCK_BIN_DIR}/ya" "${MOCK_BIN_DIR}/java" "${MOCK_BIN_DIR}/sudo" "${MOCK_BIN_DIR}/curl" "${MOCK_BIN_DIR}/sleep" "${MOCK_BIN_DIR}/brew"

  export PATH="${MOCK_BIN_DIR}:${PATH}"
  export MOCK_YA_CALLS_FILE="${TEST_TMPDIR}/ya.calls"
  export MOCK_SUDO_CALLS_FILE="${TEST_TMPDIR}/sudo.calls"
  export MOCK_DEFAULTS_CALLS_FILE="${TEST_TMPDIR}/defaults.calls"
  export MOCK_CURL_CALLS_FILE="${TEST_TMPDIR}/curl.calls"
  export MOCK_BREW_CALLS_FILE="${TEST_TMPDIR}/brew.calls"
  export MOCK_ITERM_MARKER_FILE="${TEST_TMPDIR}/iterm-installer.ran"

  RENDERED_SCRIPT="${TEST_TMPDIR}/run_after_98a_configure-brew-apps.sh"
  render_script '{"personal":true}'
}

render_script() {
  local override_json="$1"
  local override_file="${TEST_TMPDIR}/override.json"
  printf '%s\n' "${override_json}" > "${override_file}"
  chezmoi_execute_template --override-data-file "${override_file}" < "${TEMPLATE_PATH}" > "${RENDERED_SCRIPT}"
  chmod +x "${RENDERED_SCRIPT}"
}

render_non_personal_script() {
  render_script '{"personal":false}'
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

@test "GIVEN personal profile EXPECT script executes without sudo-required work steps" {
  run env HOME="${TEST_HOME}" PATH="${PATH}" bash "${RENDERED_SCRIPT}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN yazi flavor missing EXPECT script installs catppuccin flavor" {
  rm -rf "${TEST_HOME}/.config/yazi/flavors/catppuccin-mocha.yazi"

  run env HOME="${TEST_HOME}" PATH="${PATH}" bash "${RENDERED_SCRIPT}"

  [[ "${status}" -eq 0 ]]
  run grep -q '^pkg add yazi-rs/flavors:catppuccin-mocha$' "${MOCK_YA_CALLS_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN non-personal with java EXPECT script runs sudo java symlink command" {
  render_non_personal_script

  run env HOME="${TEST_HOME}" PATH="${PATH}" bash "${RENDERED_SCRIPT}"

  [[ "${status}" -eq 0 ]]
  run grep -q 'ln -sfn /opt/homebrew/opt/openjdk@11/libexec/openjdk.jdk /Library/Java/JavaVirtualMachines/openjdk-11.jdk' "${MOCK_SUDO_CALLS_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN forced hosts update path EXPECT script writes hosts entry via sudo tee" {
  render_non_personal_script
  forced_script="${TEST_TMPDIR}/run_after_98a_configure-brew-apps-forced-hosts.sh"
  cp "${RENDERED_SCRIPT}" "${forced_script}"
  printf '\nprintf %s\\n "127.0.0.1 corp.local" | with_sudo tee -a /etc/hosts >/dev/null\n' "'%s'" >> "${forced_script}"
  chmod +x "${forced_script}"

  run env HOME="${TEST_HOME}" PATH="${PATH}" bash "${forced_script}"

  [[ "${status}" -eq 0 ]]
  run grep -q '^tee -a /etc/hosts$' "${MOCK_SUDO_CALLS_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN forced iTerm branch EXPECT script runs integration installer pipeline" {
  forced_script="${TEST_TMPDIR}/run_after_98a_configure-brew-apps-forced-iterm.sh"
  cp "${RENDERED_SCRIPT}" "${forced_script}"
  printf '\ncurl --location https://iterm2.com/shell_integration/install_shell_integration_and_utilities.sh | bash\n' >> "${forced_script}"
  chmod +x "${forced_script}"

  run env HOME="${TEST_HOME}" PATH="${PATH}" bash "${forced_script}"

  [[ "${status}" -eq 0 ]]
  run test -f "${MOCK_ITERM_MARKER_FILE}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN personal profile EXPECT Power Protect first-apply fallback is rendered" {
  render_script '{"personal":true,"transient":false}'
  run grep -q 'brew install --cask drod3763/tap/amphetamine-power-protect' "${RENDERED_SCRIPT}"
  [[ "${status}" -eq 0 ]]
}

@test "GIVEN Homebrew not on PATH EXPECT Power Protect fallback finds brew and installs" {
  local brew_prefix="${TEST_TMPDIR}/homebrew"
  local fake_app="${TEST_TMPDIR}/Applications/Amphetamine.app"
  mkdir -p "${brew_prefix}/bin" "${fake_app}"
  mv "${MOCK_BIN_DIR}/brew" "${brew_prefix}/bin/brew"
  render_script '{"personal":true,"transient":false}'
  sed "s|/Applications/Amphetamine.app|${fake_app}|g" "${RENDERED_SCRIPT}" >"${RENDERED_SCRIPT}.tmp"
  mv "${RENDERED_SCRIPT}.tmp" "${RENDERED_SCRIPT}"

  run env -u SSH_CONNECTION HOME="${TEST_HOME}" PATH="${MOCK_BIN_DIR}:/usr/bin:/bin:/usr/sbin:/sbin" \
    CHEZMOI_HOMEBREW_PREFIXES="${brew_prefix}" MOCK_BREW_LIST_STATUS=1 bash "${RENDERED_SCRIPT}"

  [[ "${status}" -eq 0 ]] || false
  grep -qx 'install --cask drod3763/tap/amphetamine-power-protect' "${MOCK_BREW_CALLS_FILE}"
}

@test "GIVEN transient machine EXPECT no Power Protect fallback" {
  render_script '{"personal":true,"transient":true}'
  run grep -q 'amphetamine-power-protect' "${RENDERED_SCRIPT}"
  [[ "${status}" -ne 0 ]]
}
