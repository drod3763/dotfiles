#!/usr/bin/env bats

load "../helpers/chezmoi"

# Claude Code runs shell commands in its Bash sandbox, so anything an agent
# shell is expected to run has to be able to write where it needs to.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEST_TMPDIR="$(mktemp -d)"
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

allow_write() {
  chezmoi_execute_template --source "${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/.chezmoitemplates/claude_code_settings.json.tmpl" 2>/dev/null |
    /usr/bin/python3 -c 'import json, sys; print("\n".join(json.load(sys.stdin)["sandbox"]["filesystem"]["allowWrite"]))'
}

@test "GIVEN XDG_STATE_HOME EXPECT the sandbox can write chezmoi-agent's scratch dir under it" {
  XDG_STATE_HOME="${TEST_TMPDIR}/state" run allow_write
  [ "${status}" -eq 0 ]
  printf '%s\n' "${output}" | grep -qx "${TEST_TMPDIR}/state/chezmoi-agent"
}

@test "GIVEN no XDG_STATE_HOME EXPECT the sandbox can write ~/.local/state/chezmoi-agent" {
  run env -u XDG_STATE_HOME bash -c "$(declare -f allow_write chezmoi_execute_template); CHEZMOI_HELPERS_DIR='${CHEZMOI_HELPERS_DIR}' REPO_ROOT='${REPO_ROOT}' allow_write"
  [ "${status}" -eq 0 ]
  printf '%s\n' "${output}" | grep -qx "${HOME}/.local/state/chezmoi-agent"
}
