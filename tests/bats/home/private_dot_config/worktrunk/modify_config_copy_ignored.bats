#!/usr/bin/env bats

# The worktrunk user config gives this dotfiles repo a pre-start hook that
# copies node_modules from the main checkout into each new worktree, with the
# copy list set in user config. These tests cover how the modify template
# merges that into the live file, and what real wt runs copy in this repo and
# in another one.

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE="${REPO_ROOT}/home/private_dot_config/worktrunk/modify_config.toml"
  CONFIG="${BATS_TEST_TMPDIR}/config.toml"
  printf '[data]\npersonal = true\n' >"${CONFIG}"
  HOOK='wt step copy-ignored'
  ENTRY='projects."github.com/drod3763/dotfiles"'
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

@test "GIVEN no live file EXPECT the hook and include list under this repo's projects entry" {
  run render ''
  [ "${status}" -eq 0 ]
  [[ ${output} == *"[${ENTRY}.pre-start]"* ]] || false
  [[ ${output} == *"copy-ignored = \"${HOOK}\""* ]] || false
  [[ ${output} == *"[${ENTRY}.step.copy-ignored]"* ]] || false
  [[ ${output} == *'include = ["node_modules/"]'* ]] || false
  [[ ${output} != *$'\n[pre-start]'* ]] || false
}

@test "GIVEN a live pre-start table for this repo with another hook EXPECT both hooks" {
  run render "[${ENTRY}.pre-start]"$'\ninstall = "make deps"\n'
  [ "${status}" -eq 0 ]
  [[ ${output} == *"install = "*"make deps"* ]] || false
  [[ ${output} == *"copy-ignored = \"${HOOK}\""* ]] || false
}

@test "GIVEN a live pre-start string for this repo EXPECT it is kept and the include list is set" {
  run render "[${ENTRY}]"$'\npre-start = "make deps"\n'
  [ "${status}" -eq 0 ]
  [[ ${output} == *"pre-start = "*"make deps"* ]] || false
  [[ ${output} != *"copy-ignored = "* ]] || false
  [[ ${output} == *'include = ["node_modules/"]'* ]] || false
}

@test "GIVEN a live include list for this repo that adds .env EXPECT it is replaced" {
  run render "[${ENTRY}.step.copy-ignored]"$'\ninclude = ["node_modules/", ".env"]\n'
  [ "${status}" -eq 0 ]
  [[ ${output} == *'include = ["node_modules/"]'* ]] || false
  [[ ${output} != *'.env'* ]] || false
}

@test "GIVEN a live file with other projects and a top-level hook EXPECT them kept" {
  run render $'pre-start = "echo hi"\n\n[projects."github.com/someone/other"]\nlist.full = true\n'
  [ "${status}" -eq 0 ]
  [[ ${output} == *'pre-start = "echo hi"'* ]] || false
  [[ ${output} == *'github.com/someone/other'*'full = true'* ]] || false
  [[ ${output} == *"[${ENTRY}.pre-start]"* ]] || false
}

@test "GIVEN a live file with the managed settings EXPECT it passes through unchanged" {
  live="# my comment"$'\n'"worktree-path = \"$(managed_path)\""$'\n\n'"[${ENTRY}.pre-start]"$'\n'"copy-ignored = \"${HOOK}\""$'\n\n'"[${ENTRY}.step.copy-ignored]"$'\ninclude = ["node_modules/"]\n'
  run render "${live}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${live%$'\n'}" ]
}

@test "GIVEN a live file at the managed path but without the hook EXPECT the hook is added" {
  run render "worktree-path = \"$(managed_path)\""$'\n'
  [ "${status}" -eq 0 ]
  [[ ${output} == *"copy-ignored = \"${HOOK}\""* ]] || false
}

# Renders the user config into a file for real wt runs, with worktrees under
# the test's own folder, and makes a repo at $1 with $2 as its origin remote,
# its .worktreeinclude listing .env, and node_modules plus an ignored .env.
wt_fixture() {
  local repo="$1" remote="$2"
  render '' | sed "s|^worktree-path = .*|worktree-path = \"${BATS_TEST_TMPDIR}/{{ repo }}.{{ branch \| sanitize }}\"|" \
    >"${BATS_TEST_TMPDIR}/wt.toml"
  git init -q -b main "${repo}"
  git -C "${repo}" remote add origin "${remote}"
  printf 'node_modules/\n.env\n' >"${repo}/.gitignore"
  printf 'node_modules/\n.env\n' >"${repo}/.worktreeinclude"
  git -C "${repo}" add .
  git -C "${repo}" -c user.name=t -c user.email=t@example.com commit -q -m init
  mkdir -p "${repo}/node_modules/prettier"
  printf 'module\n' >"${repo}/node_modules/prettier/index.js"
  printf 'SECRET=1\n' >"${repo}/.env"
}

@test "GIVEN another repo whose .worktreeinclude lists .env EXPECT a new worktree gets nothing copied" {
  command -v wt >/dev/null 2>&1 || skip "wt is not installed"
  wt_fixture "${BATS_TEST_TMPDIR}/other" "https://github.com/someone/other.git"
  cd "${BATS_TEST_TMPDIR}/other"
  run env WORKTRUNK_CONFIG_PATH="${BATS_TEST_TMPDIR}/wt.toml" wt switch --create feat --no-cd
  [ "${status}" -eq 0 ]
  [ -d "${BATS_TEST_TMPDIR}/other.feat" ]
  [ ! -e "${BATS_TEST_TMPDIR}/other.feat/.env" ]
  [ ! -e "${BATS_TEST_TMPDIR}/other.feat/node_modules" ]
}

@test "GIVEN this dotfiles repo with a .worktreeinclude that lists .env EXPECT only node_modules copied" {
  command -v wt >/dev/null 2>&1 || skip "wt is not installed"
  wt_fixture "${BATS_TEST_TMPDIR}/dotfiles" "https://github.com/drod3763/dotfiles.git"
  cd "${BATS_TEST_TMPDIR}/dotfiles"
  run env WORKTRUNK_CONFIG_PATH="${BATS_TEST_TMPDIR}/wt.toml" wt switch --create feat --no-cd
  [ "${status}" -eq 0 ]
  [ -f "${BATS_TEST_TMPDIR}/dotfiles.feat/node_modules/prettier/index.js" ]
  [ ! -e "${BATS_TEST_TMPDIR}/dotfiles.feat/.env" ]
}
