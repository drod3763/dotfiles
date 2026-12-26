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

# Puts a fake mise in ${BATS_TEST_TMPDIR}/bin. It logs each call to ${MISE_LOG}
# and creates the one file the configs start from that spec, listed in
# ${MISE_FILES} as "spec|file". Like the real mise, it skips a spec it already
# installed unless forced, even if the file is gone.
fake_mise_setup() {
  export MISE_LOG="${BATS_TEST_TMPDIR}/mise.log" MISE_FILES="${BATS_TEST_TMPDIR}/files"
  : >"${MISE_LOG}"
  mcp_pins | jq -r --arg installs "$(mise_data_dir)/installs" '
    "node@\(.node_major)|\($installs)/node/\(.node_major)/bin/node",
    (.servers[] | "npm:\(.package)@\(.version)|\($installs)/npm-\(.package | ltrimstr("@") | gsub("/"; "-"))/\(.version)/node_modules/\(.package)/\(.entry)")
  ' >"${MISE_FILES}"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  cat >"${BATS_TEST_TMPDIR}/bin/mise" <<'SH'
#!/bin/bash
printf '%s|%s|%s|%s|%s|%s\n' "$*" "${PWD}" "${MISE_DATA_DIR}" \
  "${MISE_NPM_PACKAGE_MANAGER}" "${MISE_NPM_PROVENANCE}" "${MISE_PROVENANCE_API_FAILURES_FATAL}" >>"${MISE_LOG}"
[[ -z "${MISE_EXIT:-}" ]] || exit "${MISE_EXIT}"
spec="${!#}"
if [[ "$*" != *--force* ]] && grep -Fqxs -- "${spec}" "${MISE_FILES}.installed"; then
  exit 0
fi
printf '%s\n' "${spec}" >>"${MISE_FILES}.installed"
file="$(grep -F -- "${spec}|" "${MISE_FILES}" | cut -d'|' -f2)"
[[ -n "${file}" ]] || exit 0
mkdir -p "$(dirname "${file}")"
: >"${file}"
SH
  chmod +x "${BATS_TEST_TMPDIR}/bin/mise"
}
