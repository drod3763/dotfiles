#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  SCRIPT="${REPO_ROOT}/home/bin/executable_mise-trust-worktrees"
  TEST_DIR="$(cd "$(mktemp -d)" && pwd -P)"
  export HOME="${TEST_DIR}/home"
  mkdir -p "${HOME}" "${TEST_DIR}/bin"

  # A fake mise: `trust --show -C DIR` prints the lines in $SHOW_FILE that belong
  # to DIR, with $HOME shown as ~ as mise does, and `trust PATH` logs PATH to
  # $TRUST_LOG.
  export SHOW_FILE="${TEST_DIR}/show" TRUST_LOG="${TEST_DIR}/trusted.log"
  : >"${SHOW_FILE}"
  cat >"${TEST_DIR}/bin/mise" <<'EOF'
#!/bin/bash
if [[ $1 == trust && $2 == --show ]]; then
  grep -F "$4/" "${SHOW_FILE}" | sed "s#^${HOME}/#~/#" || true
elif [[ $1 == trust ]]; then
  printf '%s\n' "$2" >>"${TRUST_LOG}"
fi
EOF
  chmod +x "${TEST_DIR}/bin/mise"
  export PATH="${TEST_DIR}/bin:${PATH}"

  MAIN="${TEST_DIR}/repo"
  git init -q -b main "${MAIN}"
  printf '[tools]\nnode = "24"\n' >"${MAIN}/mise.toml"
  printf '{}\n' >"${MAIN}/package.json"
  git -C "${MAIN}" add -A
  git -C "${MAIN}" -c user.name=t -c user.email=t@t commit -q -m init
  WORKTREE="${TEST_DIR}/repo.feature"
  git -C "${MAIN}" worktree add -q -b feature "${WORKTREE}"
}

teardown() {
  rm -rf "${TEST_DIR}"
}

trust_in_main() {
  local f
  for f in "$@"; do
    printf '%s/%s: trusted\n' "${MAIN}" "${f}" >>"${SHOW_FILE}"
  done
}

hook_input() {
  jq -n --arg c "$1" --arg d "${2:-${MAIN}}" '{tool_input: {command: $c}, cwd: $d}'
}

@test "GIVEN a worktree whose configs match trusted ones in main EXPECT both are trusted" {
  trust_in_main mise.toml package.json

  run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  run sort "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/mise.toml"$'\n'"${WORKTREE}/package.json" ]]
}

@test "GIVEN a worktree config that differs from main's EXPECT it isn't trusted" {
  trust_in_main mise.toml package.json
  printf '[env]\n_.source = "evil.sh"\n' >>"${WORKTREE}/mise.toml"

  run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/package.json" ]]
}

@test "GIVEN a config main doesn't trust EXPECT the worktree's copy isn't trusted" {
  trust_in_main package.json
  printf '%s/mise.toml: untrusted\n' "${MAIN}" >>"${SHOW_FILE}"

  run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/package.json" ]]
}

@test "GIVEN a trusted config in a parent of main EXPECT nothing outside the checkout is trusted" {
  printf '%s/mise.toml: trusted\n' "${TEST_DIR}" >>"${SHOW_FILE}"

  run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  [[ ! -e "${TRUST_LOG}" ]]
}

@test "GIVEN a checkout under HOME, which mise shows as ~ EXPECT its worktree is trusted" {
  main="${HOME}/src/repo"
  mkdir -p "${HOME}/src"
  git clone -q "${MAIN}" "${main}"
  git -C "${main}" worktree add -q -b other "${HOME}/src/repo.other"
  printf '%s/mise.toml: trusted\n' "${main}" >>"${SHOW_FILE}"

  run bash "${SCRIPT}" "${main}"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${HOME}/src/repo.other/mise.toml" ]]
}

@test "GIVEN a hook call after wt switch --create EXPECT the worktree is trusted" {
  trust_in_main mise.toml

  run bash -c 'hook_json="$1"; printf "%s" "${hook_json}" | bash "$0" --hook' \
    "${SCRIPT}" "$(hook_input 'wt switch -c feature --no-cd 2>&1 | tail -3')"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/mise.toml" ]]
}

@test "GIVEN a hook call after git worktree add EXPECT the worktree is trusted" {
  trust_in_main mise.toml

  run bash -c 'printf "%s" "$1" | bash "$0" --hook' \
    "${SCRIPT}" "$(hook_input 'cd /tmp && git -C repo worktree add ../repo.x')"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/mise.toml" ]]
}

@test "GIVEN a hook call after a command that creates no worktree EXPECT nothing is trusted" {
  trust_in_main mise.toml

  for c in 'wt switch feature' 'git worktree list' 'wt list' 'wt remove -D feature'; do
    run bash -c 'printf "%s" "$1" | bash "$0" --hook' "${SCRIPT}" "$(hook_input "${c}")"
    [[ "${status}" -eq 0 ]]
  done
  [[ ! -e "${TRUST_LOG}" ]]
}
