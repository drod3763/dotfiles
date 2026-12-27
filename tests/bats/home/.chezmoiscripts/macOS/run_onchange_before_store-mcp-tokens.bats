#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"
load "${BATS_TEST_DIRNAME}/../../../helpers/mcp_pins"

TEMPLATE=.chezmoiscripts/macOS/run_onchange_before_store-mcp-tokens.sh.tmpl

setup() {
  mcp_pins_setup
  SCRIPT="${BATS_TEST_TMPDIR}/store.sh"
  STORE="${BATS_TEST_TMPDIR}/keychain"
  SECURITY="${BATS_TEST_TMPDIR}/security"
  export STORE ARGV_LOG="${BATS_TEST_TMPDIR}/argv"
  mkdir -p "${STORE}"
  : >"${ARGV_LOG}"
  # A Keychain made of files. Like the real one, -i reads a command from stdin.
  cat >"${SECURITY}" <<'SH'
#!/bin/bash
printf 'security %s\n' "$*" >>"${ARGV_LOG}"
if [[ $1 == -i ]]; then
  [[ -z ${WRITE_EXIT:-} ]] || { cat; exit "${WRITE_EXIT}"; }
  read -r line
  [[ ${line} =~ ^add-generic-password\ -U\ -a\ chezmoi\ -s\ ([a-z-]+)\ -w\ \"(.*)\"$ ]] || exit 2
  printf '%s\n' "${BASH_REMATCH[2]}" >"${STORE}/${BASH_REMATCH[1]}"
  exit 0
fi
[[ "$1 $2 $3 $4" == "find-generic-password -a chezmoi -s" ]] || exit 2
[[ -f ${STORE}/$5 ]] || exit 44
if [[ ${6:-} == -w ]]; then cat "${STORE}/$5"; fi
SH
  chmod +x "${SECURITY}"
}

# Renders the script with the stand-in for security, which the template itself
# calls too.
render_store() {
  local source="${BATS_TEST_TMPDIR}/source"
  mkdir -p "${source}"
  cp -R "${REPO_ROOT}/home/.chezmoidata" "${REPO_ROOT}/home/.chezmoitemplates" "${source}/"
  sed -i.bak "s|/usr/bin/security|${SECURITY}|g" "${source}/.chezmoitemplates/mcp_missing_tokens.tmpl"
  sed "s|/usr/bin/security|${SECURITY}|g" "${REPO_ROOT}/home/${TEMPLATE}" >"${source}/store.tmpl"
  printf '[onepassword]\nmode = "account"\n[data]\npersonal = %s\n' "${1}" >"${BATS_TEST_TMPDIR}/chezmoi.toml"
  HOME="${FAKE_HOME}" chezmoi_execute_template --config "${BATS_TEST_TMPDIR}/chezmoi.toml" \
    --source "${source}" <"${source}/store.tmpl"
}

run_store() {
  render_store false >"${SCRIPT}"
  PATH="${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin" run bash "${SCRIPT}"
  echo "${output}"
}

@test "GIVEN both tokens in 1Password EXPECT them stored, never in an argument or the output" {
  run_store
  [[ "${status}" -eq 0 && -z "${output}" ]] || false
  [[ "$(cat "${STORE}/dotfiles-mcp-github")" == ghp_mock ]] || false
  [[ "$(cat "${STORE}/dotfiles-mcp-launchdarkly")" == ld_mock ]] || false
  run ! grep -E 'ghp_mock|ld_mock' "${ARGV_LOG}"
}

@test "GIVEN the rendered script EXPECT hashes and no token" {
  render_store false >"${SCRIPT}"
  grep -Fq "github sha256: $(printf ghp_mock | shasum -a 256 | cut -d' ' -f1)" "${SCRIPT}"
  grep -Fq "launchdarkly sha256: $(printf ld_mock | shasum -a 256 | cut -d' ' -f1)" "${SCRIPT}"
  run ! grep -E 'ghp_mock|ld_mock' "${SCRIPT}"
}

@test "GIVEN stored tokens EXPECT the same script, and a new one once an entry is gone" {
  run_store
  render_store false >"${SCRIPT}.1"
  render_store false >"${SCRIPT}.2"
  cmp "${SCRIPT}.1" "${SCRIPT}.2"
  run ! grep -F 'missing at' "${SCRIPT}.1"

  rm "${STORE}/dotfiles-mcp-github"
  render_store false >"${SCRIPT}.3"
  grep -Fq 'github missing at' "${SCRIPT}.3"
  run ! grep -F 'launchdarkly missing at' "${SCRIPT}.3"
}

@test "GIVEN a Keychain that can't be written EXPECT a failure that doesn't print the token" {
  export WRITE_EXIT=36
  run_store
  [[ "${status}" -ne 0 ]] || false
  [[ "${output}" == *"can't write dotfiles-mcp-github"*"exited 36"* && "${output}" != *ghp_mock* ]] || false
}

@test "GIVEN 1Password returns something that isn't a token EXPECT the entry left alone" {
  render_store false >"${SCRIPT}"
  mkdir "${BATS_TEST_TMPDIR}/op-bin"
  printf '#!/bin/bash\nprintf %%s "mock\\" value"\n' >"${BATS_TEST_TMPDIR}/op-bin/op"
  chmod +x "${BATS_TEST_TMPDIR}/op-bin/op"
  PATH="${BATS_TEST_TMPDIR}/op-bin:/usr/bin:/bin" run bash "${SCRIPT}"
  [[ "${status}" -ne 0 && "${output}" == *"doesn't hold a token"* && "${output}" != *'mock"'* ]] || false
  [[ ! -e "${STORE}/dotfiles-mcp-github" ]] || false
}

@test "GIVEN a personal machine EXPECT an empty script, which chezmoi skips" {
  run --separate-stderr render_store true
  [[ "${status}" -eq 0 && -z "${output//[[:space:]]/}" ]] || false
}

# The real security, on a throwaway Keychain. CI only: it needs a Keychain
# service that sandboxes block, and it mustn't touch anyone's own Keychains.
@test "GIVEN the real Keychain EXPECT a write, an update and reads without a prompt" {
  [[ "${GITHUB_ACTIONS:-}" == true ]] || skip "runs on CI's macOS runner only"
  export KEYCHAIN="${BATS_TEST_TMPDIR}/test.keychain-db"
  /usr/bin/security create-keychain -p mock "${KEYCHAIN}"
  /usr/bin/security unlock-keychain -p mock "${KEYCHAIN}"
  # Points each command at that Keychain instead of the default one.
  cat >"${SECURITY}" <<'SH'
#!/bin/bash
if [[ $1 == -i ]]; then
  sed "s|\$| \"${KEYCHAIN}\"|" | /usr/bin/security -i
else
  /usr/bin/security "$@" "${KEYCHAIN}"
fi
SH
  printf 'add-generic-password -U -a chezmoi -s dotfiles-mcp-github -w "old_mock"\n' | "${SECURITY}" -i
  run_store
  [[ "${status}" -eq 0 ]] || false

  # As a wrapper reads it. A prompt would block, so stop it after 20 seconds.
  run perl -e 'alarm 20; exec @ARGV' "${SECURITY}" find-generic-password -a chezmoi -s dotfiles-mcp-github -w
  [[ "${status}" -eq 0 && "${output}" == ghp_mock ]] || false
  run "${SECURITY}" find-generic-password -a chezmoi -s dotfiles-mcp-missing -w
  /usr/bin/security delete-keychain "${KEYCHAIN}"
  [[ "${status}" -eq 44 ]] || false
}
