# Shared by the tests of the pinned MCP servers. Everything renders into a
# scratch home with its own minimal work-machine config, so neither the user's
# config nor their home leaks in.

# Bash 3.2 (macOS) ignores a failed [[ ]] unless it ends the test, so each one
# here ends in `|| false`.

mcp_pins_setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  REAL_CHEZMOI_BIN="$(command -v chezmoi)"
  export REAL_CHEZMOI_BIN
  FAKE_HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${FAKE_HOME}"
}

# render TEMPLATE PERSONAL [OVERRIDE_JSON]
render() {
  local config="${BATS_TEST_TMPDIR}/chezmoi.toml"
  local override="${BATS_TEST_TMPDIR}/override.json"
  printf 'scriptTempDir = "%s/.local/state/chezmoi-private"\n[onepassword]\nmode = "account"\n[data]\npersonal = %s\ntransient = false\nshell = "zsh"\n' \
    "${FAKE_HOME}" "${2}" >"${config}"
  printf '%s\n' "${3:-"{}"}" >"${override}"
  HOME="${FAKE_HOME}" chezmoi_execute_template --config "${config}" \
    --source "${REPO_ROOT}/home" --override-data-file "${override}" <"${REPO_ROOT}/home/${1}"
}

# The pins, as JSON: {node_major, servers: {name: {package, version, entry, args}}}
mcp_pins() {
  printf '%s' '{{ dict "node_major" .mcp.node_major "servers" .mcp.shared.servers | toJson }}' \
    >"${BATS_TEST_TMPDIR}/pins.tmpl"
  chezmoi_execute_template --config /dev/null --config-format toml \
    --source "${REPO_ROOT}/home" <"${BATS_TEST_TMPDIR}/pins.tmpl" |
    jq '.servers |= (with_entries(select(.value.type == "stdio") | .value = .value.npm + {args: .value.args}))'
}

# mise's data folder on this OS, where the shell exports put it.
mise_data_dir() {
  if [[ "$(uname -s)" == Darwin ]]; then
    printf '%s' "${FAKE_HOME}/Library/Application Support/mise"
  else
    printf '%s' "${FAKE_HOME}/.local/share/mise"
  fi
}
