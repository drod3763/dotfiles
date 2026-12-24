#!/usr/bin/env bats

# The worktrunk user config adds a pre-start hook that copies the ignored files
# listed in a repo's .worktreeinclude into each new worktree. These tests cover
# how the modify template merges that hook into the live file, and what this
# repo's .worktreeinclude lets it copy.

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE="${REPO_ROOT}/home/private_dot_config/worktrunk/modify_config.toml"
  CONFIG="${BATS_TEST_TMPDIR}/config.toml"
  printf '[data]\npersonal = true\n' >"${CONFIG}"
  HOOK='wt step copy-ignored --require-include'
}

# Renders the template with $1 as the live file's contents.
render() {
  printf '%s' "$1" | chezmoi_execute_template --config "${CONFIG}" --source="${REPO_ROOT}/home" \
    --with-stdin --file "${TEMPLATE}"
}

# Prints the managed worktree-path, read from a render of an empty live file.
managed_path() {
  render '' | sed -n 's/^worktree-path = "\(.*\)"$/\1/p'
}

@test "GIVEN no live file EXPECT the copy-ignored pre-start hook" {
  run render ''
  [ "${status}" -eq 0 ]
  [[ ${output} == *"[pre-start]"* ]] || false
  [[ ${output} == *"copy-ignored = '${HOOK}'"* || ${output} == *"copy-ignored = \"${HOOK}\""* ]] || false
}

@test "GIVEN a live pre-start table with another hook EXPECT both hooks" {
  run render $'[pre-start]\ninstall = "make deps"\n'
  [ "${status}" -eq 0 ]
  [[ ${output} == *"install = "*"make deps"* ]] || false
  [[ ${output} == *"copy-ignored = "*"${HOOK}"* ]] || false
}

@test "GIVEN a live pre-start string EXPECT it is kept and no hook is added" {
  run render $'pre-start = "make deps"\n'
  [ "${status}" -eq 0 ]
  [[ ${output} == *"pre-start = "*"make deps"* ]] || false
  [[ ${output} != *copy-ignored* ]] || false
}

@test "GIVEN a live file at the managed path but without the hook EXPECT the hook is added" {
  run render "worktree-path = \"$(managed_path)\""$'\n'
  [ "${status}" -eq 0 ]
  [[ ${output} == *"copy-ignored = "*"${HOOK}"* ]] || false
}

@test "GIVEN a live file with the managed path and hook EXPECT it passes through unchanged" {
  live="# my comment"$'\n'"worktree-path = \"$(managed_path)\""$'\n\n[pre-start]\n'"copy-ignored = \"${HOOK}\""$'\n'
  run render "${live}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${live%$'\n'}" ]
}

@test "GIVEN the repo .worktreeinclude EXPECT it lists node_modules only" {
  run grep -v -e '^#' -e '^[[:space:]]*$' "${REPO_ROOT}/.worktreeinclude"
  [ "${status}" -eq 0 ]
  [ "${output}" = "node_modules/" ]
}

@test "GIVEN the hook in a repo with this .worktreeinclude EXPECT node_modules copied and secrets not" {
  command -v wt >/dev/null 2>&1 || skip "wt is not installed"
  repo="${BATS_TEST_TMPDIR}/repo"
  git init -q -b main "${repo}"
  cp "${REPO_ROOT}/.worktreeinclude" "${repo}/"
  printf 'node_modules/\n.env\n*.local*\n' >"${repo}/.gitignore"
  git -C "${repo}" add .
  git -C "${repo}" -c user.name=t -c user.email=t@example.com commit -q -m init
  mkdir -p "${repo}/node_modules/prettier" "${repo}/.claude"
  printf 'module\n' >"${repo}/node_modules/prettier/index.js"
  printf 'SECRET=1\n' >"${repo}/.env"
  printf '{}\n' >"${repo}/.claude/settings.local.json"
  git -C "${repo}" worktree add -q -b feature "${BATS_TEST_TMPDIR}/feature"

  run wt -C "${BATS_TEST_TMPDIR}/feature" step copy-ignored --require-include
  [ "${status}" -eq 0 ]
  [ -f "${BATS_TEST_TMPDIR}/feature/node_modules/prettier/index.js" ]
  [ ! -e "${BATS_TEST_TMPDIR}/feature/.env" ]
  [ ! -e "${BATS_TEST_TMPDIR}/feature/.claude/settings.local.json" ]
}
