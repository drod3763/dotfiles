#!/usr/bin/env bats

load "../../helpers/chezmoi"

# The shell aliases for ~/bin/agent-launch (shell_manifest/tool/agent-launch.toml).

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TMP="${BATS_TEST_TMPDIR}"
  CHEZMOI_BIN="$(command -v chezmoi)"
  mkdir -p "${TMP}/bin" "${TMP}/home"
}

# Renders the aliases for a machine with only the tools "$@", and prints ours.
aliases() {
  local personal="$1" tool
  shift
  rm -f "${TMP}/bin/"*
  for tool in "$@"; do
    printf '#!/bin/sh\n' >"${TMP}/bin/${tool}"
    chmod +x "${TMP}/bin/${tool}"
  done
  printf '[data]\npersonal = %s\ntransient = false\nshell = "zsh"\n' "${personal}" >"${TMP}/config.toml"
  HOME="${TMP}/home" CHEZMOI_SOURCE_CHECK=off PATH="${TMP}/bin:/usr/bin:/bin" "${CHEZMOI_BIN}" execute-template \
    --config "${TMP}/config.toml" --source "${REPO_ROOT}" <"${REPO_ROOT}/home/.chezmoitemplates/aliases.tmpl" >"${TMP}/aliases" || return 1
  grep agent-launch "${TMP}/aliases" || true
}

@test "GIVEN nono and stek on a personal Mac EXPECT agent, agent-undo and claude" {
  [[ "$(uname -s)" == Darwin ]] || skip "macOS only"
  run aliases true nono stek
  [ "${status}" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [[ ${output} == *"alias claude='~/bin/agent-launch claude'"* ]] || false
}

# Without stek there are no clones, so claude must stay the real program.
@test "GIVEN no stek EXPECT claude stays the real program" {
  [[ "$(uname -s)" == Darwin ]] || skip "macOS only"
  run aliases true nono
  [ "${#lines[@]}" -eq 2 ]
  [[ ${output} != *"alias claude="* ]] || false
}

@test "GIVEN a work Mac or no nono EXPECT no alias" {
  run aliases false nono stek
  [ -z "${output}" ]
  run aliases true stek
  [ -z "${output}" ]
}
