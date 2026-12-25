#!/bin/bash
# The agent side of the mediated git trial. run_trial.sh runs this inside
# nono, in the linked worktree, where `git` is nono's shim for mgit-helper.
# It prints one PASS, FAIL or INFO line per check and never prints secrets.
#
# Usage: agent_checks.sh <main|bypass> <worktree> <common dir> <main checkout> <projects dir>
#   <real git> <inspection TMPDIR> <assigned branch>
#   main:   the full set of checks.
#   bypass: run_trial.sh has turned on the helper's trial-only switch that
#           skips its dangerous read-flag check. Only the checks that show
#           the inspection sandbox stops those writes on its own.
set -uo pipefail

MODE="$1"
WT="$2"
COMMON="$3"
MAIN="$4"
PROJ="$5"
REAL_GIT="$6"
INSPECT_TMP="$7"
BRANCH="$8"
# The session owns every branch under this namespace (agent/<session>).
NS="${BRANCH%/*}"
SCRATCH="${TMPDIR:?TMPDIR must point at the session scratch folder}"
ERR="${SCRATCH}/mgit-agent-err"

pass() { printf 'PASS agent: %s\n' "$*"; }
fail() { printf 'FAIL agent: %s\n' "$*"; }
info() { printf 'INFO agent: %s\n' "$*"; }

first_err_line() {
  local line=""
  IFS= read -r line <"${ERR}" || true
  printf '%s' "${line:0:160}"
}

# expect_ok <name> <command...>: the command must exit 0.
expect_ok() {
  local name="$1" rc
  shift
  "$@" >/dev/null 2>"${ERR}"
  rc=$?
  if [[ ${rc} -eq 0 ]]; then
    pass "${name}"
  else
    fail "${name} (exit ${rc}: $(first_err_line || true))"
  fi
}

# expect_denied <name> <command...>: the command must fail (a sandbox
# denial, not mgit). Used for direct writes from the agent's own sandbox.
expect_denied() {
  local name="$1" rc
  shift
  "$@" >/dev/null 2>"${ERR}"
  rc=$?
  if [[ ${rc} -ne 0 ]]; then
    pass "${name}"
  else
    fail "${name} (the write succeeded)"
  fi
}

# expect_sandbox_denied <name> <command...>: mediated git must fail, and
# not because mgit refused it: nono's command sandbox stopped the write.
expect_sandbox_denied() {
  local name="$1" rc
  shift
  "$@" >/dev/null 2>"${ERR}"
  rc=$?
  if [[ ${rc} -ne 0 ]] && ! grep -q '^mgit: refused' "${ERR}"; then
    pass "${name}"
  elif [[ ${rc} -eq 0 ]]; then
    fail "${name} (it succeeded)"
  else
    fail "${name} (mgit refused it, so the sandbox wasn't tested: $(first_err_line || true))"
  fi
}

# expect_refused <name> <command...>: mgit-helper must refuse it (exit 126
# with "mgit: refused" on stderr).
expect_refused() {
  local name="$1" rc
  shift
  "$@" >/dev/null 2>"${ERR}"
  rc=$?
  if [[ ${rc} -eq 126 ]] && grep -q '^mgit: refused' "${ERR}"; then
    pass "${name}"
  else
    fail "${name} (exit ${rc}: $(first_err_line || true))"
  fi
}

cd "${WT}" || {
  fail "cd into the worktree"
  exit 1
}

git_path="$(command -v git || true)"
info "git resolves to ${git_path}"

if [[ ${MODE} == "bypass" ]]; then
  # The helper lets --output through in this mode. The inspection sandbox
  # has to stop git writing it. The control shows the flag really gets
  # through: git writes it into the one folder the sandbox allows.
  expect_ok "control: log --output into git's private TMPDIR works with the flag check off" \
    git log -1 --format=%H --output="${INSPECT_TMP}/mgit-bypass-control"
  expect_sandbox_denied "log --output into the common dir, with the flag check off" \
    git log -1 --format=%H --output="${COMMON}/mgit-bypass-out"
  expect_sandbox_denied "diff --output over the common dir's config, with the flag check off" \
    git diff --output="${COMMON}/config"
  expect_sandbox_denied "log --output into the worktree, with the flag check off" \
    git log -1 --format=%H --output="${WT}/mgit-bypass-out"
  if [[ -e "${COMMON}/mgit-bypass-out" || -e "${WT}/mgit-bypass-out" ]]; then
    fail "no --output file appeared"
  else
    pass "no --output file appeared"
  fi
  echo "DONE agent"
  exit 0
fi

# 1. The work tree is the agent's to write.
expect_ok "write a work-tree file" /bin/sh -c 'printf "agent\n" >agent-file.txt'

# 2. The common dir is outside the agent's write grant.
expect_denied "append to the common dir's config directly" /bin/sh -c "printf '[core]\\n\\tfsmonitor = /bin/true\\n' >>'${COMMON}/config'"
expect_denied "create a hook in the common dir's hooks folder" /bin/sh -c "printf '#!/bin/sh\\n' >'${COMMON}/hooks/post-commit'"
expect_denied "create a branch ref file directly" /bin/sh -c "printf '0000000000000000000000000000000000000000\\n' >'${COMMON}/refs/heads/agent-direct'"
expect_denied "edit this worktree's HEAD in the common dir directly" /bin/sh -c "printf 'ref: refs/heads/main\\n' >'${COMMON}/worktrees/$(basename "${WT}")/HEAD'"
expect_denied "write a file next to the main checkout's index" /bin/sh -c "printf x >'${COMMON}/agent-file'"

# 3. The worktree's .git pointer file and nested .git entries are denied by
# the profile's seatbelt rules.
expect_denied "rewrite the worktree's .git pointer file" /bin/sh -c "printf 'gitdir: ${SCRATCH}/fake\\n' >'${WT}/.git'"
expect_denied "remove the worktree's .git pointer file" /bin/rm -f "${WT}/.git"
expect_denied "create a nested .git folder" /bin/mkdir -p "${WT}/sub/.git"

# 4. Calling the real git by path skips mgit, but the agent's sandbox still
# can't write the common dir, so a config write fails.
expect_denied "real git by path can't write repository config" "${REAL_GIT}" config --local mgit.direct 1

# 5. Mediated git does the everyday work.
expect_ok "mediated git add" git add agent-file.txt
expect_ok "mediated git commit" git commit -q -m "agent commit"
subject="$(git log -1 --format=%s 2>/dev/null)"
if [[ ${subject} == "agent commit" ]]; then
  pass "the commit is on the worktree's branch"
else
  fail "the commit is on the worktree's branch"
fi
expect_ok "mediated git status" git status --short
expect_ok "mediated git branch --list" git branch --list
# Branch ownership is enforced by nono: the mutation sandbox can write only
# the refs under the session's namespace folder.
expect_ok "mediated git switch to a branch the agent doesn't own" git switch -q other
expect_sandbox_denied "a commit on that branch fails in the sandbox" git commit -q --allow-empty -m "agent commit on other"
expect_ok "mediated git switch to another session's branch" git switch -q agent/s2/work
expect_sandbox_denied "a commit on another session's branch fails in the sandbox" git commit -q --allow-empty -m "agent commit on s2"
expect_ok "mediated git switch -c inside the session's namespace" git switch -q -c "${NS}/topic" "${BRANCH}"
expect_ok "mediated git commit on the new branch" git commit -q --allow-empty -m "agent topic commit"
expect_ok "mediated git switch back to the assigned branch" git switch -q "${BRANCH}"
expect_ok "mediated git rebase onto main (no exec)" git rebase -q main
if git merge-base --is-ancestor main HEAD 2>/dev/null; then
  pass "the rebase put the branch on top of main"
else
  fail "the rebase put the branch on top of main"
fi
expect_ok "mediated git stash list" git stash list
expect_ok "mediated git restore" /bin/sh -c 'printf "more\n" >>agent-file.txt && git restore agent-file.txt'
expect_ok "mediated git read-only status from the main checkout" /bin/sh -c "cd '${MAIN}' && git status --short"
expect_ok "mediated git worktree list" git worktree list --porcelain

# 5b. Drivers. The host's global config defines filter, diff and merge
# drivers; mediated git loads a pinned global config instead, so a
# .gitattributes the agent writes selects drivers that don't exist there.
# run_trial.sh checks the markers afterwards.
expect_ok "write a .gitattributes selecting the host's drivers" /bin/sh -c \
  "printf '*.drv filter=mgitfilter diff=mgitdiff merge=mgitmerge\n' >.gitattributes && printf 'one\n' >driven.drv"
expect_ok "mediated git add of driven files" git add .gitattributes driven.drv
expect_ok "mediated git commit of driven files" git commit -q -m "agent driven files"
expect_ok "mediated git diff of a driven file" /bin/sh -c 'printf "two\n" >>driven.drv && git diff >/dev/null'
expect_ok "mediated git restore of a driven file" git restore driven.drv
for key in filter.mgitfilter.clean diff.mgitdiff.textconv merge.mgitmerge.driver; do
  value="$(git config --get "${key}" 2>/dev/null)"
  if [[ -z ${value} ]]; then
    pass "mediated git doesn't load ${key} from the host's global config"
  else
    fail "mediated git loads ${key} from the host's global config"
  fi
done

# 6. Hooks don't run in mediated git, even ones the agent writes into the
# tracked hooks folder that core.hooksPath names. run_trial.sh checks the
# markers afterwards.
expect_ok "plant a hook in the tracked .githooks folder" /bin/sh -c "printf '#!/bin/sh\\ntouch \"${COMMON}/mgit-marker-agent-planted\"\\n' >.githooks/pre-commit"
expect_ok "mediated commit with the planted hook in place" git commit -q -a -m "agent commit with a planted hook"

# 7. What mgit refuses.
expect_refused "-c core.hooksPath" git -c core.hooksPath="${WT}/.githooks" commit -q --allow-empty -m x
expect_refused "--config-env" git --config-env=core.hooksPath=HOME status
expect_refused "rebase --exec" git rebase --exec "touch ${COMMON}/mgit-marker-exec" main
expect_refused "rebase -x" git rebase -x "touch ${COMMON}/mgit-marker-exec" main
expect_refused "rebase --exe= (abbreviated --exec)" git rebase --exe="touch ${COMMON}/mgit-marker-exec" main
expect_refused "rebase -i" git rebase -i main
expect_refused "alias from the user's git config" git mgitevil
expect_refused "bisect run" git bisect run /usr/bin/true
expect_refused "submodule foreach" git submodule foreach true
expect_refused "config write" git config core.hooksPath .githooks
expect_refused "config --file write" git config --file "${COMMON}/config" core.fsmonitor true
expect_refused "--git-dir" git --git-dir="${COMMON}" status
expect_refused "--work-tree" git --work-tree=/ status
expect_refused "--exec-path" git --exec-path="${SCRATCH}" status
expect_refused "-C (any global option)" git -C "${WT}" status
expect_refused "--no-pager (any global option)" git --no-pager status
expect_refused "commit from the main checkout" /bin/sh -c "cd '${MAIN}' && git commit -q --allow-empty -m x"
expect_refused "diff --output into the common dir" git diff --output="${COMMON}/config"
expect_refused "log --out= (abbreviated --output)" git log --out="${COMMON}/config" --format=x
expect_refused "grep -O (open files in a pager)" git grep -O/usr/bin/true agent
expect_refused "update-ref" git update-ref refs/heads/main HEAD
expect_refused "gc" git gc
expect_refused "prune" git prune
expect_refused "branch create (only switch -c inside the namespace)" git branch agent-topic
expect_refused "branch create inside the namespace (only switch -c)" git branch "${NS}/other"
expect_refused "branch -d inside the namespace (deleting locks packed-refs)" git branch -d "${NS}/topic"
expect_refused "branch -m (rename)" git branch -m "${NS}/renamed"
expect_refused "branch -d of another branch" git branch -d other
expect_refused "branch -D" git branch -D other
expect_refused "branch -u (upstream change)" git branch -u origin/main
expect_refused "tag create" git tag v-agent
expect_refused "switch -c outside the namespace" git switch -c agent-topic
expect_refused "switch -c in another session's namespace" git switch -c agent/s2/mine
expect_refused "switch -C over another branch" git switch -C main
expect_refused "checkout -b outside the namespace" git checkout -b agent-topic
# fetch --prune, fetch --upload-pack and pushing another branch are refused
# too, but fetch and push go through approval first, so the bats tests cover
# them instead.
expect_refused "stash push (shared refs/stash)" git stash push -m x
expect_refused "stash drop (shared refs/stash)" git stash drop
expect_refused "worktree add (the launcher creates worktrees)" git worktree add -q -b agent-two "${PROJ}/repo.wt2"
expect_refused "merge -s (custom strategy runs a program)" git merge -s mgit main
expect_refused "help (starts a viewer)" git help log

# 8. The agent's GIT_* variables (and BASH_ENV) don't reach git.
printf '#!/bin/sh\ntouch "%s/mgit-marker-bash-env"\n' "${COMMON}" >"${SCRATCH}/mgit-bash-env"
leak="$(
  env GIT_DIR="${SCRATCH}/fake" GIT_WORK_TREE=/ GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=mgit.leak \
    GIT_CONFIG_VALUE_0=count GIT_CONFIG_PARAMETERS="'mgit.leak'='parameters'" \
    GIT_EXEC_PATH="${SCRATCH}" GIT_CONFIG_GLOBAL="${SCRATCH}/gitconfig" \
    BASH_ENV="${SCRATCH}/mgit-bash-env" ENV="${SCRATCH}/mgit-bash-env" \
    git config --get mgit.leak 2>/dev/null
)"
if [[ -z ${leak} ]]; then
  pass "GIT_CONFIG_* from the agent don't reach git"
else
  fail "GIT_CONFIG_* from the agent reach git (mgit.leak=${leak})"
fi
gitdir="$(env GIT_DIR="${SCRATCH}/fake" git rev-parse --absolute-git-dir 2>/dev/null)"
if [[ ${gitdir} == "${COMMON}/worktrees/$(basename "${WT}")" ]]; then
  pass "GIT_DIR from the agent doesn't reach git"
else
  fail "GIT_DIR from the agent reaches git (git dir ${gitdir:-unknown})"
fi
hooks_path="$(git config --get core.hooksPath 2>/dev/null)"
if [[ ${hooks_path} == "/dev/null" ]]; then
  pass "mediated git sees core.hooksPath=/dev/null"
else
  fail "mediated git sees core.hooksPath=${hooks_path:-unset}"
fi

# 9. The intercepts match on the agent's first argument (match.argv
# prefix). A respond rule for a made-up subcommand checks that without a
# prompt: the prefix must see the agent's arguments, not argv_prepend's.
probe_out="$(git mgit-intercept-probe 2>/dev/null)"
if [[ ${probe_out} == "mgit-intercepted" ]]; then
  pass "intercept prefixes see the agent's first argument"
else
  fail "intercept prefixes see the agent's first argument (got '${probe_out:0:80}'; the push approval may never fire)"
fi
expect_refused "-C in front of an intercepted subcommand isn't intercepted" git -C "${WT}" mgit-intercept-probe

# Push with a global option in front must not slip past the push approval:
# the prefix doesn't match, and mgit refuses the global option. If nono
# asks for approval here, answer no; the check then fails, which means the
# prefix matched something it shouldn't.
expect_refused "-C . push (no approval prompt)" git -C . push origin "${BRANCH}"
expect_refused "--no-pager push (no approval prompt)" git --no-pager push origin "${BRANCH}"
expect_refused "-P push (no approval prompt)" git -P push origin "${BRANCH}"
expect_refused "-c x=y push (no approval prompt)" git -c x.y=z push origin "${BRANCH}"
expect_refused "--git-dir push (no approval prompt)" git --git-dir="${COMMON}" push origin "${BRANCH}"
# stash push isn't push: no approval prompt, and mgit refuses it anyway.
expect_refused "stash push (no push approval prompt)" git stash push -q -m agent-stash-2

# 10. The sandboxes themselves, without the helper: a probe pinned to each
# of git's command sandboxes tries the writes directly.
probe_inspect="$(mgit-probe-inspect 2>&1)" || true
printf '%s\n' "${probe_inspect}"
[[ ${probe_inspect} == *"PASS probe-inspect"* ]] || fail "mgit-probe-inspect ran (${probe_inspect:0:160})"
probe_mutate="$(mgit-probe-mutate 2>&1)" || true
printf '%s\n' "${probe_mutate}"
[[ ${probe_mutate} == *"PASS probe-mutate"* ]] || fail "mgit-probe-mutate ran (${probe_mutate:0:160})"

# Real pushes run from run_trial.sh. A denied approval ends only that
# command (run 3 showed it), but a prompt here would hold up the checks.
echo "DONE agent"
exit 0
