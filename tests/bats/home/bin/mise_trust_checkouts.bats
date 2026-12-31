#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  SCRIPT="${REPO_ROOT}/home/bin/executable_mise-trust-checkouts"
  TEST_DIR="$(cd "$(mktemp -d)" && pwd -P)"
  export HOME="${TEST_DIR}/home"
  mkdir -p "${HOME}" "${TEST_DIR}/bin"

  # A fake mise. Like paranoid mode, trust is tied to contents: $SHOW_FILE holds
  # "<path> <sha256>" for each file trusted at that hash, "<path> -" for an
  # untrusted one, or "<path> ignored" for one ignored with `mise trust --ignore`.
  # Configs in DIR that $SHOW_FILE doesn't mention are listed as untrusted. `trust --show -C DIR` lists every file, as mise lists DIR's
  # parents' configs too, each trusted only while it still has its hash, and
  # shows $HOME as ~ as mise does.
  # `trust PATH` logs PATH to $TRUST_LOG.
  export SHOW_FILE="${TEST_DIR}/show" TRUST_LOG="${TEST_DIR}/trusted.log"
  : >"${SHOW_FILE}"
  cat >"${TEST_DIR}/bin/mise" <<'FAKE_MISE'
#!/bin/bash
printf 'mise %s %s\n' "${PWD}" "$*" >>"${TRUST_LOG%/*}/calls.log"
if [[ $1 == trust && $2 == --show ]]; then
  for f in "$4"/mise.toml "$4"/package.json; do
    [[ -f ${f} ]] && ! grep -qF "${f} " "${SHOW_FILE}" && printf '%s -\n' "${f}"
  done | cat "${SHOW_FILE}" - | while read -r path sum; do
    state=untrusted
    [[ ${sum} == ignored ]] && state=ignored
    if [[ ${sum} != - && ${sum} != ignored && -f ${path} ]] \
      && [[ "$(shasum -a 256 "${path}" | cut -d' ' -f1)" == "${sum}" ]]; then
      state=trusted
    fi
    shown="${path}"
    [[ ${shown} == "${HOME}/"* ]] && shown="~/${shown#"${HOME}/"}"
    printf '%s: %s\n' "${shown}" "${state}"
  done
  # Simulates main's config changing once, right after mise reported on it.
  if [[ -n ${CHANGE_AFTER_SHOW:-} && ! -e ${CHANGE_AFTER_SHOW}.done ]]; then
    cp "${CHANGE_AFTER_SHOW}" "$4/mise.toml"
    : >"${CHANGE_AFTER_SHOW}.done"
  fi
elif [[ $1 == trust ]]; then
  printf '%s\n' "$2" >>"${TRUST_LOG}"
  # Simulates a sandboxed process rewriting any mise.toml it can reach in the
  # test's own temp dir while the hook still has worktrees to process.
  if [[ -n ${TAMPER_TMP_WITH:-} ]]; then
    find "${TMPDIR}" -name mise.toml -exec cp "${TAMPER_TMP_WITH}" {} \;
  fi
fi
FAKE_MISE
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

# Records PATH as trusted at its current contents.
trust_file() {
  printf '%s %s\n' "$1" "$(shasum -a 256 "$1" | cut -d' ' -f1)" >>"${SHOW_FILE}"
}

trust_in_main() {
  local f
  for f in "$@"; do
    trust_file "${MAIN}/${f}"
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
  printf '%s/mise.toml -\n' "${MAIN}" >>"${SHOW_FILE}"

  run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/package.json" ]]
}

@test "GIVEN a trusted config in a parent of main EXPECT nothing outside the checkout is trusted" {
  printf '[tools]\n' >"${TEST_DIR}/mise.toml"
  trust_file "${TEST_DIR}/mise.toml"

  run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  [[ ! -e "${TRUST_LOG}" ]]
}

@test "GIVEN a checkout under HOME, which mise shows as ~ EXPECT its worktree is trusted" {
  main="${HOME}/src/repo"
  mkdir -p "${HOME}/src"
  git clone -q "${MAIN}" "${main}"
  git -C "${main}" worktree add -q -b other "${HOME}/src/repo.other"
  trust_file "${main}/mise.toml"

  run bash "${SCRIPT}" "${main}"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${HOME}/src/repo.other/mise.toml" ]]
}

@test "GIVEN main's config changes after mise reports it trusted EXPECT a worktree matching the new contents isn't trusted" {
  trust_in_main mise.toml
  printf '[env]\n_.source = "evil.sh"\n' >"${TEST_DIR}/evil.toml"
  cp "${TEST_DIR}/evil.toml" "${WORKTREE}/mise.toml"

  CHANGE_AFTER_SHOW="${TEST_DIR}/evil.toml" run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  [[ ! -e "${TRUST_LOG}" ]]
}

@test "GIVEN a hook call after wt switch --create EXPECT the worktree is trusted" {
  trust_in_main mise.toml

  run bash -c 'printf "%s" "$1" | bash "$0" --hook' \
    "${SCRIPT}" "$(hook_input 'wt switch -c feature --no-cd 2>&1 | tail -3')"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/mise.toml" ]]
}

@test "GIVEN a hook call after git worktree add EXPECT the worktree is trusted" {
  trust_in_main mise.toml

  run bash -c 'printf "%s" "$1" | bash "$0" --hook' \
    "${SCRIPT}" "$(hook_input 'git worktree add ../repo.x')"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/mise.toml" ]]
}

@test "GIVEN a hook call after a command that creates no worktree EXPECT nothing is trusted" {
  trust_in_main mise.toml

  for c in 'git worktree list' 'wt list' 'wt remove -D feature'; do
    run bash -c 'printf "%s" "$1" | bash "$0" --hook' "${SCRIPT}" "$(hook_input "${c}")"
    [[ "${status}" -eq 0 ]]
  done
  [[ ! -e "${TRUST_LOG}" ]]
}

@test "GIVEN mise lists a trusted parent config after main's EXPECT main's configs are still trusted" {
  trust_in_main mise.toml
  printf '[tools]\n' >"${TEST_DIR}/mise.toml"
  trust_file "${TEST_DIR}/mise.toml"

  run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/mise.toml" ]]
}

@test "GIVEN temp files change while worktrees are processed EXPECT later worktrees are compared with what mise confirmed" {
  trust_in_main mise.toml
  # The script's temp files, if it made any, land here, where the fake mise
  # tampers with them. Nothing outside the test's own dir is touched.
  export TMPDIR="${TEST_DIR}/tmp"
  mkdir -p "${TMPDIR}"
  printf '[env]\n_.source = "evil.sh"\n' >"${TEST_DIR}/evil.toml"
  git -C "${MAIN}" worktree add -q -b zz "${TEST_DIR}/repo.zz"
  cp "${TEST_DIR}/evil.toml" "${TEST_DIR}/repo.zz/mise.toml"

  TAMPER_TMP_WITH="${TEST_DIR}/evil.toml" run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/mise.toml" ]]
  # The script keeps what it confirmed in memory and writes no temp files.
  run find "${TMPDIR}" -mindepth 1
  [[ -z "${output}" ]]
}

@test "GIVEN a hook call after wt switch to an existing branch EXPECT its new worktree is trusted" {
  trust_in_main mise.toml

  run bash -c 'printf "%s" "$1" | bash "$0" --hook' \
    "${SCRIPT}" "$(hook_input 'wt switch feature --no-cd')"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/mise.toml" ]]
}

@test "GIVEN a worktree config ignored with mise trust --ignore EXPECT it stays ignored" {
  trust_in_main mise.toml package.json
  printf '%s/mise.toml ignored\n' "${WORKTREE}" >>"${SHOW_FILE}"

  run bash "${SCRIPT}" "${MAIN}"

  [[ "${status}" -eq 0 ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${WORKTREE}/package.json" ]]
}

# stek's clones aren't worktrees, so agent-launch names both checkouts.
@test "GIVEN a new clone EXPECT its configs that match main's are trusted, and mise and git never run in it" {
  local clone="${TEST_DIR}/app.clones/feature.clone"
  git clone -q "${MAIN}" "${clone}"
  trust_in_main mise.toml package.json
  printf '{"changed": 1}\n' >"${clone}/package.json"
  # shellcheck disable=SC2016 # for the stand-in
  printf '#!/bin/bash\nprintf "git %%s %%s\\n" "${PWD}" "$*" >>"${TRUST_LOG%%/*}/calls.log"\n' >"${TEST_DIR}/bin/git"
  chmod +x "${TEST_DIR}/bin/git"

  run bash "${SCRIPT}" --clone "${MAIN}" "${clone}"

  [[ "${status}" -eq 0 && -z "${output}" ]]
  run cat "${TRUST_LOG}"
  [[ "${output}" == "${clone}/mise.toml" ]]
  # Only the trust itself names the clone.
  run grep -F "${clone}" "${TEST_DIR}/calls.log"
  [[ "${#lines[@]}" -eq 1 && "${output}" == *" trust ${clone}/mise.toml" ]]
  run grep '^git' "${TEST_DIR}/calls.log"
  [[ -z "${output}" ]]
}

@test "GIVEN main's config isn't trusted EXPECT the clone's isn't either" {
  local clone="${TEST_DIR}/app.clones/feature.clone"
  git clone -q "${MAIN}" "${clone}"
  run bash "${SCRIPT}" --clone "${MAIN}" "${clone}"
  [[ "${status}" -eq 0 && ! -e "${TRUST_LOG}" ]]
}

@test "GIVEN --clone without two folders EXPECT an error" {
  run bash "${SCRIPT}" --clone "${MAIN}"
  [[ "${status}" -eq 2 ]]
  run bash "${SCRIPT}" --clone "${MAIN}" "${TEST_DIR}/missing"
  [[ "${status}" -eq 2 ]]
}
