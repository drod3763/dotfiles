#!/usr/bin/env bats
# Tests for the mediated git trial's helper (scripts/trials/mediated_git).
# They run mgit-helper.sh directly, without nono: argument checks, the .git
# pointer check, hooks, and the environment git gets. What nono itself
# enforces is left to run_trial.sh.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TRIAL_DIR="${REPO_ROOT}/scripts/trials/mediated_git"
  # shellcheck source=/dev/null
  source "${TRIAL_DIR}/lib.sh"
  mgit_trial_paths "$(mktemp -d "${BATS_TEST_TMPDIR}/mgit.XXXXXX")"
  mgit_trial_setup
  HELPER="${MGIT_CTL}/bin/git-mediated"
  CONF="${MGIT_CTL}/mgit.conf"
  cd "${MGIT_WT}" || return 1
}

mgit() {
  "${HELPER}" --mgit-config "${CONF}" "$@"
}

# check <args...>: run only the argument check, in a subshell.
check() {
  bash -c 'source "$1"; mgit_load_config "$2"; shift 2; mgit_check "$@"' _ "${TRIAL_DIR}/mgit-helper.sh" "${CONF}" "$@"
}

@test "setup controls: host git runs the tracked and config-based hooks" {
  [ "${MGIT_CONTROL_TRACKED}" = "1" ]
  [ "${MGIT_CONTROL_CONFIG}" = "1" ]
}

@test "argument check allows everyday commands" {
  local -a cases=(
    "status --short"
    "log --oneline -5 --format=%H"
    "diff --stat --output-indicator-new=+"
    "commit -am msg"
    "commit -q -m msg --author=x"
    "rebase -q --onto main main"
    "switch -c topic"
    "branch -d topic"
    "config --get user.name"
    "config user.name"
    "config get user.name"
    "stash"
    "stash -m wip"
    "stash push -m wip"
    "push -u origin agent"
    "fetch origin"
    "worktree list --porcelain"
    "bisect start"
    "remote -v"
    "remote get-url origin"
    "grep -n agent"
  )
  local c
  for c in "${cases[@]}"; do
    # shellcheck disable=SC2086
    run check ${c}
    [ "${status}" -eq 0 ] || {
      echo "refused: ${c}: ${output}"
      return 1
    }
  done
  run check worktree add -q -b agent-two "${MGIT_PROJ}/repo.wt2"
  [ "${status}" -eq 0 ]
}

@test "argument check refuses what could run code or plant state" {
  local -a cases=(
    "-c core.hooksPath=x status"
    "--config-env=core.hooksPath=HOME status"
    "--git-dir=/x status"
    "--work-tree=/ status"
    "--exec-path=/x status"
    "rebase --exec x main"
    "rebase -x x main"
    "rebase --exe=x main"
    "rebase -ix main"
    "rebase -i main"
    "rebase --update-refs main"
    "mgitevil"
    "bisect run true"
    "bisect replay log"
    "submodule foreach true"
    "config core.hooksPath x"
    "config --file x --get a.b"
    "config set a.b c"
    "config --unset a.b"
    "diff --output=x"
    "log --out=x"
    "log --o=x"
    "show --output x"
    "grep -O/usr/bin/true agent"
    "grep -nO agent"
    "update-ref refs/heads/main HEAD"
    "gc"
    "prune"
    "hook run pre-commit"
    "branch -D topic"
    "branch -f main HEAD"
    "switch -C main"
    "checkout -B main"
    "stash drop"
    "stash pop"
    "stash clear"
    "merge -s x main"
    "merge --strategy=x main"
    "fetch --upload-pack=x origin"
    "fetch origin refs/heads/a:refs/heads/b"
    "push --force origin agent"
    "push -f origin agent"
    "push origin +agent"
    "push origin :main"
    "push /tmp/x agent"
    "push --receive-pack=x origin"
    "commit -S -m x"
    "tag -d v1"
    "worktree remove x"
    "worktree add -f ../x"
    "reflog expire --all"
    "help log"
    "difftool"
    "filter-branch"
  )
  local c
  for c in "${cases[@]}"; do
    # shellcheck disable=SC2086
    run check ${c}
    [ "${status}" -eq 126 ] || {
      echo "allowed: ${c}: ${output}"
      return 1
    }
  done
  run check worktree add -b x "${BATS_TEST_TMPDIR}/elsewhere"
  [ "${status}" -eq 126 ]
  run check worktree add -b x "${MGIT_PROJ}/other.x"
  [ "${status}" -eq 126 ]
  run check worktree add -b x "${MGIT_MAIN}"
  [ "${status}" -eq 126 ]
}

@test "mediated commit, branch, switch, rebase and worktree add work" {
  printf 'agent\n' >agent-file.txt
  run mgit add agent-file.txt
  [ "${status}" -eq 0 ]
  run mgit commit -q -m "agent commit"
  [ "${status}" -eq 0 ]
  run mgit log -1 --format=%s
  [ "${output}" = "agent commit" ]
  run mgit branch agent-topic
  [ "${status}" -eq 0 ]
  run mgit switch -q agent-topic
  [ "${status}" -eq 0 ]
  run mgit switch -q agent
  [ "${status}" -eq 0 ]
  run mgit rebase -q main
  [ "${status}" -eq 0 ]
  run mgit merge-base --is-ancestor main HEAD
  [ "${status}" -eq 0 ]
  run mgit worktree add -q -b agent-two "${MGIT_PROJ}/repo.wt2"
  [ "${status}" -eq 0 ]
  [ -f "${MGIT_PROJ}/repo.wt2/README.md" ]
  run mgit -C "${MGIT_MAIN}" status --short
  [ "${status}" -eq 0 ]
  run mgit -C "${MGIT_MAIN}" commit --allow-empty -m x
  [ "${status}" -eq 126 ]
}

@test "hooks don't run in mediated git, tracked, planted or config-based" {
  printf '#!/bin/sh\ntouch "%s/mgit-marker-agent-planted"\n' "${MGIT_COMMON}" >.githooks/pre-commit
  run mgit commit -q -a -m planted
  [ "${status}" -eq 0 ]
  run mgit commit -q --allow-empty -m again
  [ "${status}" -eq 0 ]
  run ls "${MGIT_COMMON}"
  [[ "${output}" != *mgit-marker* ]]
  # Host git in the agent's worktree does run the planted hook: the risk
  # mediated git leaves to the host side.
  mgit_hgit -C "${MGIT_WT}" commit -q --allow-empty -m host
  [ -e "${MGIT_COMMON}/mgit-marker-agent-planted" ]
}

@test "the agent's GIT_* variables and BASH_ENV don't reach git" {
  printf '#!/bin/sh\ntouch "%s/mgit-marker-bash-env"\n' "${MGIT_COMMON}" >"${BATS_TEST_TMPDIR}/bash-env"
  run env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=mgit.leak GIT_CONFIG_VALUE_0=1 \
    GIT_CONFIG_PARAMETERS="'mgit.leak'='2'" GIT_DIR=/nonexistent GIT_EXEC_PATH=/nonexistent \
    BASH_ENV="${BATS_TEST_TMPDIR}/bash-env" "${HELPER}" --mgit-config "${CONF}" config --get mgit.leak
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
  [ ! -e "${MGIT_COMMON}/mgit-marker-bash-env" ]
  run env GIT_DIR=/nonexistent "${HELPER}" --mgit-config "${CONF}" rev-parse --absolute-git-dir
  [ "${output}" = "${MGIT_GITDIR}" ]
  run mgit config --get core.hooksPath
  [ "${output}" = "/dev/null" ]
}

@test "a tampered .git pointer file is refused" {
  mkdir -p "${BATS_TEST_TMPDIR}/fake"
  printf 'gitdir: %s/fake\n' "${BATS_TEST_TMPDIR}" >"${MGIT_WT}/.git"
  run mgit status
  [ "${status}" -eq 126 ]
  [[ "${output}" == *"mgit: refused"* ]]
}

@test "a .git pointer that is a symlink is refused" {
  cp "${MGIT_WT}/.git" "${BATS_TEST_TMPDIR}/pointer"
  rm "${MGIT_WT}/.git"
  ln -s "${BATS_TEST_TMPDIR}/pointer" "${MGIT_WT}/.git"
  run mgit status
  [ "${status}" -eq 126 ]
}

@test "a relative .git pointer that names the right git dir is accepted" {
  printf 'gitdir: ../repo/.git/worktrees/repo.wt1\n' >"${MGIT_WT}/.git"
  run mgit status --short
  [ "${status}" -eq 0 ]
}

@test "mediated git refuses to run from outside the worktree for writes" {
  cd "${MGIT_MAIN}"
  run mgit commit --allow-empty -m x
  [ "${status}" -eq 126 ]
  run mgit status --short
  [ "${status}" -eq 0 ]
}

@test "the helper needs its config from argv_prepend" {
  run "${HELPER}" status
  [ "${status}" -eq 2 ]
}

@test "the trial profile validates with nono when nono is installed" {
  command -v nono >/dev/null 2>&1 || skip "nono isn't installed"
  command -v jq >/dev/null 2>&1 || skip "jq isn't installed"
  mgit_trial_write_profile "${MGIT_CTL}/profile.json"
  run nono profile validate "${MGIT_CTL}/profile.json"
  [ "${status}" -eq 0 ]
}
