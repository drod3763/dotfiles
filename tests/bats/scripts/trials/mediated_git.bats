#!/usr/bin/env bats
# Tests for the mediated git trial's helper (scripts/trials/mediated_git).
# They run mgit-helper.sh directly, without nono: argument checks, the .git
# pointer check, hooks, trusted config and the environment git gets. What
# nono itself enforces (the inspection and mutation sandboxes, branch
# ownership) is left to run_trial.sh.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TRIAL_DIR="${REPO_ROOT}/scripts/trials/mediated_git"
  # shellcheck source=/dev/null
  source "${TRIAL_DIR}/lib.sh"
  mgit_trial_paths "$(mktemp -d "${BATS_TEST_TMPDIR}/mgit.XXXXXX")"
  mgit_trial_setup
  HELPER="${MGIT_CTL}/bin/git-mediated"
  CONF="${MGIT_CTL}/mgit.conf"
  MUTATE_LIST="$(mgit_helper_list MGIT_MUTATE_SUBCOMMANDS)"
  NETWORK_LIST="$(mgit_helper_list MGIT_NETWORK_SUBCOMMANDS)"
  cd "${MGIT_WT}" || return 1
}

# The sandbox nono would pick for a subcommand, from the same lists the
# profile uses.
mode_for() {
  case " ${MUTATE_LIST} " in
  *" $1 "*)
    echo mutate
    return
    ;;
  esac
  case " ${NETWORK_LIST} " in
  *" $1 "*)
    echo network
    return
    ;;
  esac
  echo inspect
}

# nono's command sandbox has no /usr/bin (the first trial run showed it),
# so the helper runs here with an empty environment and a PATH that finds
# nothing. Any external command it calls by name fails the test.
EMPTY_PATH=/var/empty

mgit() {
  /usr/bin/env -i PATH="${EMPTY_PATH}" "${HELPER}" --mgit-config "${CONF}" \
    --mgit-mode "$(mode_for "${1:-}")" "$@"
}

# check <args...>: run only the argument check, in a subshell.
check() {
  /usr/bin/env -i PATH="${EMPTY_PATH}" /bin/bash -c 'source "$1"; mgit_load_config "$2"; shift 2; mgit_check "$@"' _ "${TRIAL_DIR}/mgit-helper.sh" "${CONF}" "$@"
}

@test "setup controls: host git runs the hooks and the drivers" {
  [ "${MGIT_CONTROL_TRACKED}" = "1" ]
  [ "${MGIT_CONTROL_CONFIG}" = "1" ]
  [ "${MGIT_CONTROL_FILTER}" = "1" ]
  [ "${MGIT_CONTROL_TEXTCONV}" = "1" ]
}

@test "argument check allows everyday commands" {
  local -a cases=(
    "status --short"
    "log --oneline -5 --format=%H"
    "diff --stat --output-indicator-new=+"
    "commit -am msg"
    "commit -q -m msg --author=x"
    "rebase -q --onto main main"
    "switch other"
    "switch --detach main"
    "branch --list"
    "branch -vv"
    "branch --contains HEAD"
    "branch --list agent*"
    "tag"
    "tag -l v*"
    "config --get user.name"
    "config user.name"
    "config get user.name"
    "stash list"
    "stash show"
    "stash apply"
    "push"
    "push origin"
    "push origin agent/s1/work"
    "push origin agent/s1/topic"
    "switch -c agent/s1/topic"
    "switch -q -c agent/s1/topic agent/s1/work"
    "checkout -b agent/s1/topic main"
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
}

@test "argument check refuses what could run code or plant state" {
  local -a cases=(
    "-c core.hooksPath=x status"
    "branch topic"
    "branch topic main"
    "branch -d topic"
    "branch -m topic"
    "branch -u origin/main"
    "branch --set-upstream-to=origin/main"
    "branch --unset-upstream"
    "tag v1"
    "tag -a v1 -m x"
    "tag -d v1"
    "switch -c topic"
    "switch --create topic"
    "switch --orphan topic"
    "checkout -b topic"
    "checkout --orphan topic"
    "fetch --prune origin"
    "fetch -p origin"
    "fetch --depth=1 origin"
    "fetch --unshallow origin"
    "push origin main"
    "push origin agent/s1/work other"
    "push origin agent/s2/work"
    "push -u origin agent/s1/work"
    "switch -c agent/s2/x"
    "switch -c agent/s1"
    "switch -c agent/s1/"
    "switch -c agent/s1/x.lock"
    "switch -c agent/s1/../main"
    "switch -qc agent/s1/x"
    "switch --create agent/s1/x"
    "switch -c"
    "checkout -b agent/s2/x"
    "branch agent/s1/x"
    "branch -d agent/s1/work"
    "branch -m agent/s1/renamed"
    "stash"
    "stash -m wip"
    "stash push -m wip"
    "log --ext-diff"
    "diff --textconv"
    "log --show-signature"
    "worktree add -b x ../repo.x"
    "-C . push origin agent"
    "--no-pager push origin agent"
    "-P push origin agent"
    "-c x.y=z push origin agent"
    "--no-pager status"
    "-C . status"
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
  run check worktree add -b x "${MGIT_PROJ}/repo.wt2"
  [ "${status}" -eq 126 ]
}

@test "mediated commit, switch and rebase work" {
  printf 'agent\n' >agent-file.txt
  run mgit add agent-file.txt
  [ "${status}" -eq 0 ]
  run mgit commit -q -m "agent commit"
  [ "${status}" -eq 0 ]
  run mgit log -1 --format=%s
  [ "${output}" = "agent commit" ]
  run mgit switch -q other
  [ "${status}" -eq 0 ]
  run mgit switch -q agent/s1/work
  [ "${status}" -eq 0 ]
  run mgit switch -q -c agent/s1/topic
  [ "${status}" -eq 0 ]
  run mgit commit -q --allow-empty -m "topic commit"
  [ "${status}" -eq 0 ]
  run git -C "${MGIT_MAIN}" log -1 --format=%s refs/heads/agent/s1/topic
  [ "${output}" = "topic commit" ]
  # New branches get no upstream, which would be a config write.
  run git -C "${MGIT_MAIN}" config --get branch.agent/s1/topic.merge
  [ "${status}" -eq 1 ]
  run mgit switch -q agent/s1/work
  [ "${status}" -eq 0 ]
  run mgit rebase -q main
  [ "${status}" -eq 0 ]
  run mgit merge-base --is-ancestor main HEAD
  [ "${status}" -eq 0 ]
  run mgit -C "${MGIT_MAIN}" status --short
  [ "${status}" -eq 126 ]
}

@test "the helper refuses a subcommand nono ran in the wrong sandbox" {
  run /usr/bin/env -i PATH="${EMPTY_PATH}" "${HELPER}" --mgit-config "${CONF}" --mgit-mode inspect commit --allow-empty -m x
  [ "${status}" -eq 126 ]
  [[ "${output}" == *"belongs in the mutate sandbox"* ]]
  run /usr/bin/env -i PATH="${EMPTY_PATH}" "${HELPER}" --mgit-config "${CONF}" --mgit-mode mutate status
  [ "${status}" -eq 126 ]
  run /usr/bin/env -i PATH="${EMPTY_PATH}" "${HELPER}" --mgit-config "${CONF}" status
  [ "${status}" -eq 2 ]
}

@test "the host's drivers aren't loaded, so attributes the agent writes run nothing" {
  printf '*.drv filter=mgitfilter diff=mgitdiff merge=mgitmerge\n' >.gitattributes
  printf 'one\n' >driven.drv
  run mgit add .gitattributes driven.drv
  [ "${status}" -eq 0 ]
  run mgit commit -q -m driven
  [ "${status}" -eq 0 ]
  printf 'two\n' >>driven.drv
  run mgit diff
  [ "${status}" -eq 0 ]
  run mgit config --get filter.mgitfilter.clean
  [ "${status}" -eq 1 ]
  run ls "${MGIT_COMMON}"
  [[ "${output}" != *mgit-marker* ]]
}

@test "repository config that runs a program is refused" {
  local key
  for key in filter.x.clean filter.x.process diff.x.textconv diff.x.command diff.external \
    merge.x.driver credential.helper core.sshCommand core.askPass gpg.program \
    remote.origin.uploadpack url.ext::sh.insteadOf trace2.eventTarget; do
    mgit_hgit -C "${MGIT_MAIN}" config "${key}" "touch ${MGIT_COMMON}/mgit-marker-local"
    run mgit status
    [ "${status}" -eq 126 ] || {
      echo "not refused: ${key}: ${output}"
      return 1
    }
    [[ "${output}" == *"runs a program"* ]]
    mgit_hgit -C "${MGIT_MAIN}" config --unset "${key}"
  done
  run mgit status --short
  [ "${status}" -eq 0 ]
  [ ! -e "${MGIT_COMMON}/mgit-marker-local" ]
}

@test "mediated git turns automatic maintenance off" {
  run mgit config --get gc.auto
  [ "${output}" = "0" ]
  run mgit config --get maintenance.auto
  [ "${output}" = "false" ]
  run mgit config --get hook.pre-commit.enabled
  [ "${output}" = "false" ]
}

@test "the read-flag check can be skipped only through the host's config file" {
  run mgit log --output=x
  [ "${status}" -eq 126 ]
  mgit_trial_write_conf 1
  run check log --output=x
  [ "${status}" -eq 0 ]
  mgit_trial_write_conf 0
  run check log --output=x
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
  run /usr/bin/env -i PATH="${EMPTY_PATH}" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=mgit.leak GIT_CONFIG_VALUE_0=1 \
    GIT_CONFIG_PARAMETERS="'mgit.leak'='2'" GIT_DIR=/nonexistent GIT_EXEC_PATH=/nonexistent \
    BASH_ENV="${BATS_TEST_TMPDIR}/bash-env" "${HELPER}" --mgit-config "${CONF}" --mgit-mode inspect config --get mgit.leak
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
  [ ! -e "${MGIT_COMMON}/mgit-marker-bash-env" ]
  run /usr/bin/env -i PATH="${EMPTY_PATH}" GIT_DIR=/nonexistent "${HELPER}" --mgit-config "${CONF}" --mgit-mode inspect rev-parse --absolute-git-dir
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

@test "the helper's config must give a namespace that holds the branch" {
  grep -v '^MGIT_NAMESPACE=' "${CONF}" >"${BATS_TEST_TMPDIR}/no-ns.conf"
  run /usr/bin/env -i PATH="${EMPTY_PATH}" "${HELPER}" --mgit-config "${BATS_TEST_TMPDIR}/no-ns.conf" --mgit-mode inspect status
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"MGIT_NAMESPACE is invalid"* ]]
  sed 's|^MGIT_NAMESPACE=.*|MGIT_NAMESPACE=agent/s2|' "${CONF}" >"${BATS_TEST_TMPDIR}/wrong-ns.conf"
  run /usr/bin/env -i PATH="${EMPTY_PATH}" "${HELPER}" --mgit-config "${BATS_TEST_TMPDIR}/wrong-ns.conf" --mgit-mode inspect status
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"MGIT_BRANCH must be under MGIT_NAMESPACE/"* ]]
}

@test "the helper doesn't call programs by absolute path" {
  # The empty-PATH runs above catch programs called by name. This catches
  # /usr/bin/env-style calls, which an empty PATH doesn't, outside comments.
  run grep -nE '^[^#]*(/usr/|/bin/)' "${TRIAL_DIR}/mgit-helper.sh"
  [ "${status}" -eq 1 ]
}

@test "the probe runs with an empty PATH in both modes" {
  local mode
  for mode in inspect mutate; do
    run /usr/bin/env -i PATH="${EMPTY_PATH}" "${TRIAL_DIR}/exec_probe.sh" "${mode}" \
      "${MGIT_COMMON}" "${MGIT_GITDIR}" "${MGIT_WT}" "${MGIT_BRANCH}" "${MGIT_INSPECT_TMP}" "${MGIT_NAMESPACE}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"probe-${mode}"* ]]
    [[ "${output}" != *"command not found"* ]]
  done
  # Outside a sandbox the probe's writes succeed, so clear its lock files.
  rm -f "${MGIT_COMMON}/refs/heads/${MGIT_BRANCH}.lock" "${MGIT_COMMON}/logs/refs/heads/${MGIT_BRANCH}.lock" \
    "${MGIT_GITDIR}/index.lock" "${MGIT_COMMON}/refs/heads/main.lock"
  run "${TRIAL_DIR}/exec_probe.sh" bogus a b c d e f
  [ "${status}" -eq 1 ]
}

@test "the profile's intercepts match the first argument, not anywhere" {
  command -v jq >/dev/null 2>&1 || skip "jq isn't installed"
  mgit_trial_write_profile "${MGIT_CTL}/profile.json"
  run jq -e '[.command_policies.commands.git.intercept[] | select(has("args"))] | length == 0' "${MGIT_CTL}/profile.json"
  [ "${status}" -eq 0 ]
  run jq -r '[.command_policies.commands.git.intercept[] | select(.action.type == "approve") | .match.argv.prefix[0]] | join(" ")' "${MGIT_CTL}/profile.json"
  [ "${output}" = "fetch pull push" ]
}

@test "the profile splits inspection and mutation sandboxes" {
  command -v jq >/dev/null 2>&1 || skip "jq isn't installed"
  local p="${MGIT_CTL}/profile.json"
  mgit_trial_write_profile "${p}"
  # The default (inspection) sandbox writes only its private TMPDIR.
  run jq -r '.command_policies.commands.git.sandbox.fs_write | join(" ")' "${p}"
  [ "${output}" = "${MGIT_INSPECT_TMP}" ]
  run jq -r '.command_policies.commands.git.sandbox.argv_prepend[3]' "${p}"
  [ "${output}" = "inspect" ]
  # Every mutation subcommand gets the mutation sandbox, which writes the
  # worktree, its git dir, objects and the session's ref namespace only.
  local sub
  for sub in ${MUTATE_LIST}; do
    run jq -r --arg s "${sub}" '.command_policies.commands.git.intercept[] | select(.match.argv.prefix == [$s]) | .sandbox.argv_prepend[3]' "${p}"
    [ "${output}" = "mutate" ] || {
      echo "no mutate intercept for ${sub}"
      return 1
    }
  done
  run jq -r '.command_policies.commands.git.intercept[] | select(.match.argv.prefix == ["commit"]) | .sandbox.fs_write | join(" ")' "${p}"
  [ "${output}" = "${MGIT_WT} ${MGIT_GITDIR} ${MGIT_COMMON}/objects ${MGIT_COMMON}/refs/heads/agent/s1 ${MGIT_COMMON}/logs/refs/heads/agent/s1" ]
  run jq -r '.command_policies.commands.git.intercept[] | select(.match.argv.prefix == ["push"]) | .sandbox.fs_write | join(" ")' "${p}"
  [[ "${output}" == *" ${MGIT_REMOTE} ${MGIT_COMMON}/refs/remotes/origin/agent/s1 ${MGIT_COMMON}/logs/refs/remotes/origin/agent/s1" ]]
  # No single-file grants: nono can't grant a lock file that doesn't exist.
  run jq -e '[.. | .fs_write_file? // empty] | length == 0' "${p}"
  [ "${status}" -eq 0 ]
  # The launcher made every namespace folder the profile grants.
  local d
  for d in refs/heads logs/refs/heads refs/remotes/origin logs/refs/remotes/origin; do
    [ -d "${MGIT_COMMON}/${d}/agent/s1" ]
  done
  # No worktree add intercept, and nothing writes the projects folder.
  run jq -e '[.. | .fs_write? // empty | .[] | select(. == $proj)] | length == 0' --arg proj "${MGIT_PROJ}" "${p}"
  [ "${status}" -eq 0 ]
}

@test "the trial profile validates with nono when nono is installed" {
  command -v nono >/dev/null 2>&1 || skip "nono isn't installed"
  command -v jq >/dev/null 2>&1 || skip "jq isn't installed"
  mgit_trial_write_profile "${MGIT_CTL}/profile.json"
  run nono profile validate "${MGIT_CTL}/profile.json"
  [ "${status}" -eq 0 ]
}
