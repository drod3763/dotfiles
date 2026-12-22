#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# Scripts that copy live secrets to temporary files stage them in a folder
# agents can't read, never in the shared $TMPDIR.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
}

@test "GIVEN each script that stages secrets EXPECT it uses the private folder" {
  config="${BATS_TEST_TMPDIR}/config.json"
  chezmoi_private_config "${config}"
  for f in \
    home/private_dot_config/aws/modify_private_credentials.tmpl \
    home/dot_aws/saml2aws/modify_storageState.json.tmpl \
    home/private_dot_config/claude/modify_private_dot_claude.json.tmpl; do
    run --separate-stderr chezmoi_execute_template --config "${config}" --config-format json --source "${REPO_ROOT}/home" <"${REPO_ROOT}/${f}"
    [ "${status}" -eq 0 ]
    [[ ${output} == *'TMPDIR="${HOME}/.local/state/chezmoi-private"'* ]] || { echo "missing in ${f}"; false; }
  done
}


@test "GIVEN the snippet runs EXPECT a folder only the owner can open, and TMPDIR pointing at it" {
  home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${home}"
  snippet="${BATS_TEST_TMPDIR}/snippet.sh"
  config="${BATS_TEST_TMPDIR}/config.json"
  chezmoi_private_config "${config}"
  chezmoi_execute_template --config "${config}" --config-format json --source "${REPO_ROOT}/home" '{{ template "private_tmpdir.sh" . }}' >"${snippet}" 2>/dev/null
  run bash -c 'HOME="$1"; source "$2"; printf "%s\n" "${TMPDIR}"; stat -f %Lp "${TMPDIR}"' _ "${home}" "${snippet}"
  [ "${status}" -eq 0 ]
  [ "${lines[0]}" = "${home}/.local/state/chezmoi-private" ]
  [ "${lines[1]}" = "700" ]
}

@test "GIVEN chezmoi-agent rendering fake secrets EXPECT the snippet is left out" {
  override="${BATS_TEST_TMPDIR}/override.json"
  printf '{"chezmoiAgent": true}\n' >"${override}"
  run --separate-stderr chezmoi_execute_template --source "${REPO_ROOT}/home" --override-data-file "${override}" '{{ template "private_tmpdir.sh" . }}'
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

# The age bootstrap is run_once: editing it reruns it on every existing Mac,
# where a partial 1Password lookup could replace a complete keyring. It runs
# on fresh machines only, so it stays as it is.
@test "GIVEN the run_once age bootstrap EXPECT it's unchanged, so existing Macs don't rerun it" {
  run git -C "${REPO_ROOT}" grep -q private_tmpdir -- home/.chezmoiscripts/macOS/run_once_before_90_bootstrap-age-identities.sh.tmpl
  [ "${status}" -ne 0 ]
}

# chezmoi writes each modify_ and run_ script, secrets included, to a temp file
# before running it. scriptTempDir keeps those copies out of the shared $TMPDIR.
@test "GIVEN the chezmoi config EXPECT scripts are written to the private folder" {
  grep -qx 'scriptTempDir = {{ joinPath .chezmoi.homeDir ".local/state/chezmoi-private" | quote }}' \
    "${REPO_ROOT}/home/.chezmoi.toml.tmpl"
}

# Existing Macs keep their old config until `chezmoi init`, and chezmoi writes
# each script, secrets included, to scriptTempDir before running it.
@test "GIVEN a config without the private scriptTempDir EXPECT secret-bearing scripts refuse to render" {
  config="${BATS_TEST_TMPDIR}/config.json"
  chezmoi_private_config "${config}"
  /usr/bin/python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1])); c.pop("scriptTempDir"); json.dump(c, open(sys.argv[1], "w"))' "${config}"
  run --separate-stderr chezmoi_execute_template --config "${config}" --config-format json --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/private_dot_config/aws/modify_private_credentials.tmpl"
  [ "${status}" -ne 0 ]
  [[ ${stderr} == *"chezmoi init"* ]] || false
}

@test "GIVEN the private folder or a parent is a symlink EXPECT nothing renders" {
  for link in .local/state/chezmoi-private .local/state; do
    home="${BATS_TEST_TMPDIR}/home-${link//\//-}"
    mkdir -p "${home}/Projects/leak" "$(dirname "${home}/${link}")"
    ln -s "${home}/Projects/leak" "${home}/${link}"
    config="${BATS_TEST_TMPDIR}/config.json"
    HOME="${home}" chezmoi_private_config "${config}"
    run --separate-stderr env HOME="${home}" bash -c 'source "$1"; chezmoi_execute_template --config "$2" --config-format json --source "$3" "{{ template \"private_tmpdir.sh\" . }}"' \
      _ "${REPO_ROOT}/tests/bats/helpers/chezmoi.bash" "${config}" "${REPO_ROOT}/home"
    [ "${status}" -ne 0 ] || { echo "rendered with ${link} a symlink"; false; }
    [[ ${stderr} == *symlink* ]] || false
  done
}

# The source-state hook runs outside any sandbox. Its path follows chezmoi's
# working tree, so the symlink checks in agent_source_dir.tmpl cover it
# wherever the source lives.
@test "GIVEN the config template EXPECT the hook path follows chezmoi's working tree" {
  run grep -c 'joinPath .chezmoi.workingTree "scripts/hooks/read-source-state-pre.sh"' "${REPO_ROOT}/home/.chezmoi.toml.tmpl"
  [ "${output}" = "1" ]
  run grep -c '\.local/share/chezmoi/scripts/hooks' "${REPO_ROOT}/home/.chezmoi.toml.tmpl"
  [ "${output}" = "0" ]
}
