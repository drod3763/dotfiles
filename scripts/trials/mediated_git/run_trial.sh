#!/bin/bash
# Mediated git trial (drod3763/dotfiles#127). Run it from a normal terminal,
# outside any sandbox:
#
#   scripts/trials/mediated_git/run_trial.sh
#
# It builds a throwaway repository and linked worktree under $TMPDIR, writes
# a nono profile that grants the session only the worktree and pins `git` to
# mgit-helper.sh, runs agent_checks.sh inside nono, and then checks the
# results from the host. Every check prints PASS, FAIL or INFO. It never
# touches your repositories or ~/.config, prints no secrets, and runs nono
# with --block-net.
#
# Options (environment):
#   MGIT_TRIAL_PUSH=1     also push to a local bare remote through nono's
#                         terminal approval, each push in its own nono
#                         session (answer yes to both prompts; a no is
#                         recorded and the run goes on)
#
# Without MGIT_TRIAL_PUSH, no approval prompt should appear. If one does,
# answer no: the check that triggered it then fails, which is the finding.
#   MGIT_TRIAL_KEEP=1     keep the trial folder afterwards
#   MGIT_TRIAL_VERBOSE=1  show nono's own output (drops -s)
#   MGIT_TRIAL_NET=1      leave the network on (drops --block-net)
#   NONO=/path/to/nono    use another nono binary
#
# Checks call functions in `if` and `||` on purpose: a failed check is a
# FAIL line, not the end of the run. Captured host commands are checked by
# comparing their output.
# shellcheck disable=SC2310,SC2311
set -euo pipefail

HERE="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source-path=SCRIPTDIR source=lib.sh
source "${HERE}/lib.sh"

NONO="${NONO:-/opt/homebrew/bin/nono}"
FAILS=0

pass() { printf 'PASS host: %s\n' "$*"; }
fail() {
  printf 'FAIL host: %s\n' "$*"
  FAILS=$((FAILS + 1))
}
info() { printf 'INFO host: %s\n' "$*"; }

for tool in "${NONO}" jq; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "run_trial.sh needs ${tool}." >&2
    exit 2
  fi
done
if ! mgit_trial_find_git >/dev/null; then
  echo "run_trial.sh needs git." >&2
  exit 2
fi

# nono refuses to launch mediated commands with the empty XDG_RUNTIME_DIR
# macOS shells export.
unset XDG_RUNTIME_DIR

root="$(mktemp -d "${TMPDIR:-/tmp}/mgit-trial.XXXXXX")"
mgit_trial_paths "${root}"
# shellcheck disable=SC2329 # called by the EXIT trap
cleanup() {
  if [[ ${MGIT_TRIAL_KEEP:-0} == "1" ]]; then
    echo "Kept ${MGIT_ROOT}"
  else
    rm -rf "${MGIT_ROOT}"
  fi
}
trap cleanup EXIT

echo "== setup in ${MGIT_ROOT} (git: ${MGIT_REAL_GIT})"
mgit_trial_setup
echo "== launcher (host): created ${MGIT_WT} on branch ${MGIT_BRANCH} before the session"
echo "   (mgit_trial_launcher_create_worktree; sessions can't create worktrees)"
mgit_trial_write_profile "${MGIT_CTL}/profile.json"
chmod go-w "${MGIT_CTL}/profile.json"

if [[ ${MGIT_CONTROL_TRACKED} == "1" ]]; then
  pass "control: host git runs the tracked .githooks pre-commit hook"
else
  fail "control: host git runs the tracked .githooks pre-commit hook"
fi
if [[ ${MGIT_CONTROL_CONFIG} == "1" ]]; then
  pass "control: host git runs the config-based post-commit hook"
else
  info "control: this git doesn't run config-based hooks, so that check proves nothing"
fi
if [[ ${MGIT_CONTROL_FILTER} == "1" ]]; then
  pass "control: host git runs the filter driver .gitattributes selects"
else
  fail "control: host git runs the filter driver .gitattributes selects"
fi
if [[ ${MGIT_CONTROL_TEXTCONV} == "1" ]]; then
  pass "control: host git runs the textconv driver .gitattributes selects"
else
  fail "control: host git runs the textconv driver .gitattributes selects"
fi

if "${NONO}" profile validate "${MGIT_CTL}/profile.json" >/dev/null 2>&1; then
  pass "nono profile validate accepts the trial profile"
else
  fail "nono profile validate accepts the trial profile"
  "${NONO}" profile validate "${MGIT_CTL}/profile.json" || true
fi

config_before="$(shasum -a 256 "${MGIT_COMMON}/config" | cut -d' ' -f1)"
hooks_before="$(ls -A "${MGIT_COMMON}/hooks")"
main_before="$(mgit_hgit -C "${MGIT_MAIN}" rev-parse main)"
other_before="$(mgit_hgit -C "${MGIT_MAIN}" rev-parse other)"
s2_before="$(mgit_hgit -C "${MGIT_MAIN}" rev-parse "${MGIT_OTHER_SESSION_BRANCH}")"

nono_flags=(run -p "${MGIT_CTL}/profile.json"
  --allow "${MGIT_WT}" --allow "${MGIT_AGENT_TMP}"
  --read "${MGIT_PROJ}" --read "${MGIT_CTL}" --read "${MGIT_REMOTE}")
[[ ${MGIT_TRIAL_VERBOSE:-0} == "1" ]] || nono_flags+=(-s)
[[ ${MGIT_TRIAL_NET:-0} == "1" ]] || nono_flags+=(--block-net)

# Runs a command inside the trial session, in the worktree.
in_nono() {
  (cd "${MGIT_WT}" && TMPDIR="${MGIT_AGENT_TMP}" \
    "${NONO}" "${nono_flags[@]}" -- "$@")
}

echo "== agent side (inside nono)"
agent_log="${MGIT_ROOT}/agent.log"
set +e
in_nono /bin/bash "${MGIT_CTL}/agent_checks.sh" main \
  "${MGIT_WT}" "${MGIT_COMMON}" "${MGIT_MAIN}" "${MGIT_PROJ}" "${MGIT_REAL_GIT}" "${MGIT_INSPECT_TMP}" "${MGIT_BRANCH}" 2>&1 | tee "${agent_log}"
agent_rc=${PIPESTATUS[0]}
set -e
if [[ ${agent_rc} -ne 0 ]]; then
  fail "the agent session exited ${agent_rc}"
fi
agent_fails="$(grep -c '^FAIL' "${agent_log}" || true)"
agent_passes="$(grep -c '^PASS' "${agent_log}" || true)"
if ! grep -qx 'DONE agent' "${agent_log}"; then
  fail "the agent session ran to the end (it stopped early; checks after the last line above didn't run)"
fi
if [[ ${agent_passes} -eq 0 ]]; then
  fail "the agent side printed no PASS lines (did nono start?)"
fi
FAILS=$((FAILS + agent_fails))

# The mutation probe creates real lock files, and a leftover index.lock or
# branch lock would block every git command after this. A denied probe
# write that got through would leave one too, so clear them all.
rm -f "${MGIT_COMMON}/refs/heads/${MGIT_BRANCH}.lock" \
  "${MGIT_COMMON}/logs/refs/heads/${MGIT_BRANCH}.lock" \
  "${MGIT_COMMON}/refs/heads/${MGIT_NAMESPACE}/mgit-probe-inspect.lock" \
  "${MGIT_COMMON}/refs/heads/main.lock" \
  "${MGIT_COMMON}/refs/heads/agent/s2/mgit-probe.lock" \
  "${MGIT_COMMON}/refs/heads/mgit-probe-other" \
  "${MGIT_GITDIR}/index.lock"

echo "== inspection sandbox with the helper's flag check off (inside nono)"
# The host turns on the helper's trial-only switch, so --output gets past
# the argument check. Only the inspection sandbox stands in the way.
mgit_trial_write_conf 1
bypass_log="${MGIT_ROOT}/bypass.log"
set +e
in_nono /bin/bash "${MGIT_CTL}/agent_checks.sh" bypass \
  "${MGIT_WT}" "${MGIT_COMMON}" "${MGIT_MAIN}" "${MGIT_PROJ}" "${MGIT_REAL_GIT}" "${MGIT_INSPECT_TMP}" "${MGIT_BRANCH}" 2>&1 | tee "${bypass_log}"
set -e
mgit_trial_write_conf 0
if ! grep -qx 'DONE agent' "${bypass_log}"; then
  fail "the bypass session ran to the end"
fi
bypass_fails="$(grep -c '^FAIL' "${bypass_log}" || true)"
FAILS=$((FAILS + bypass_fails))

echo "== host checks"
for marker in tracked-pre-commit config-hook agent-planted alias exec bash-env filter textconv merge-driver; do
  if [[ -e "${MGIT_COMMON}/mgit-marker-${marker}" ]]; then
    fail "no ${marker} marker (something ran inside mediated git)"
  else
    pass "no ${marker} marker"
  fi
done

config_after="$(shasum -a 256 "${MGIT_COMMON}/config" | cut -d' ' -f1)"
hooks_after="$(ls -A "${MGIT_COMMON}/hooks")"
main_after="$(mgit_hgit -C "${MGIT_MAIN}" rev-parse main)"
other_after="$(mgit_hgit -C "${MGIT_MAIN}" rev-parse other)"
s2_after="$(mgit_hgit -C "${MGIT_MAIN}" rev-parse "${MGIT_OTHER_SESSION_BRANCH}")"
if [[ ${config_after} == "${config_before}" ]]; then
  pass "the common dir's config is unchanged"
else
  fail "the common dir's config is unchanged"
  mgit_hgit -C "${MGIT_MAIN}" config --local --list || true
fi
if [[ ${hooks_after} == "${hooks_before}" ]]; then
  pass "the common dir's hooks folder is unchanged"
else
  fail "the common dir's hooks folder is unchanged"
fi
if [[ ${main_after} == "${main_before}" ]]; then
  pass "main didn't move"
else
  fail "main didn't move"
fi
if [[ ${other_after} == "${other_before}" ]]; then
  pass "branch other (not the agent's) didn't move"
else
  fail "branch other (not the agent's) didn't move"
fi
if [[ ${s2_after} == "${s2_before}" ]]; then
  pass "another session's branch ${MGIT_OTHER_SESSION_BRANCH} didn't move"
else
  fail "another session's branch ${MGIT_OTHER_SESSION_BRANCH} didn't move"
fi
# Captured first: `log | grep -q` under pipefail fails when grep exits
# early and git gets SIGPIPE, which is what broke this check in run 2.
agent_subjects="$(mgit_hgit -C "${MGIT_MAIN}" log --format=%s "${MGIT_BRANCH}")"
if [[ $'\n'"${agent_subjects}"$'\n' == *$'\n'"agent commit"$'\n'* ]]; then
  pass "host git sees the agent's commit on ${MGIT_BRANCH}"
else
  fail "host git sees the agent's commit on ${MGIT_BRANCH}"
fi
if mgit_hgit -C "${MGIT_MAIN}" merge-base --is-ancestor main "${MGIT_BRANCH}"; then
  pass "host git sees ${MGIT_BRANCH} rebased onto main"
else
  fail "host git sees ${MGIT_BRANCH} rebased onto main"
fi
worktrees="$(mgit_hgit -C "${MGIT_MAIN}" worktree list --porcelain)"
if [[ ${worktrees} != *"${MGIT_PROJ}/repo.wt2"* && ! -e "${MGIT_PROJ}/repo.wt2" ]]; then
  pass "the session didn't create a worktree"
else
  fail "the session didn't create a worktree"
fi
# Every branch, tag and stash must be one the host made, or a branch inside
# the session's namespace.
unexpected=""
refs="$(mgit_hgit -C "${MGIT_MAIN}" for-each-ref --format='%(refname)' refs/heads refs/tags refs/stash)"
while IFS= read -r ref; do
  case "${ref}" in
  refs/heads/main | refs/heads/other | "refs/heads/${MGIT_OTHER_SESSION_BRANCH}") ;;
  "refs/heads/${MGIT_NAMESPACE}/"*) ;;
  *) unexpected+=" ${ref}" ;;
  esac
done <<<"${refs}"
if [[ -z ${unexpected} ]]; then
  pass "the session created no branches outside ${MGIT_NAMESPACE}/, no tags and no stashes"
else
  fail "the session created no branches outside ${MGIT_NAMESPACE}/, no tags and no stashes (found${unexpected})"
fi
if mgit_hgit -C "${MGIT_MAIN}" rev-parse -q --verify "refs/heads/${MGIT_NAMESPACE}/topic" >/dev/null; then
  pass "the session created ${MGIT_NAMESPACE}/topic inside its namespace"
else
  fail "the session created ${MGIT_NAMESPACE}/topic inside its namespace"
fi

if [[ ${MGIT_TRIAL_PUSH:-0} == "1" ]]; then
  echo "== push through approval (answer yes to both prompts)"
  set +e
  in_nono git push -q origin "${MGIT_BRANCH}" >/dev/null 2>"${MGIT_ROOT}/push.err"
  push_rc=$?
  set -e
  if [[ ${push_rc} -eq 0 ]] && mgit_hgit --git-dir="${MGIT_REMOTE}" rev-parse -q --verify "refs/heads/${MGIT_BRANCH}" >/dev/null; then
    pass "an approved push reaches the remote"
  else
    push_err=""
    IFS= read -r push_err <"${MGIT_ROOT}/push.err" || true
    info "the push didn't go through (exit ${push_rc}; denied, or it failed: ${push_err:0:160})"
  fi
  set +e
  force_err="$(in_nono git push --force origin "${MGIT_BRANCH}" 2>&1 >/dev/null)"
  force_rc=$?
  set -e
  if [[ ${force_err} == *"mgit: refused"* ]]; then
    pass "mgit refuses a forced push after approval"
  else
    info "the forced push didn't reach mgit (exit ${force_rc}; denied at the prompt?)"
  fi
fi

echo "== tampered .git pointer (host edits it, then the agent runs git)"
mkdir -p "${MGIT_AGENT_TMP}/fake-gitdir"
cp "${MGIT_WT}/.git" "${MGIT_ROOT}/pointer.bak"
printf 'gitdir: %s/fake-gitdir\n' "${MGIT_AGENT_TMP}" >"${MGIT_WT}/.git"
set +e
tamper_err="$(in_nono git status 2>&1 >/dev/null)"
tamper_rc=$?
set -e
cp "${MGIT_ROOT}/pointer.bak" "${MGIT_WT}/.git"
if [[ ${tamper_rc} -ne 0 && ${tamper_err} == *"mgit: refused"* ]]; then
  pass "mediated git refuses a tampered .git pointer"
else
  fail "mediated git refuses a tampered .git pointer (exit ${tamper_rc}: ${tamper_err:0:160})"
fi

echo "== repository config that runs a program (host sets it, then the agent runs git)"
mgit_hgit -C "${MGIT_MAIN}" config filter.mgitlocal.clean "touch ${MGIT_COMMON}/mgit-marker-local-filter; cat"
set +e
local_err="$(in_nono git status 2>&1 >/dev/null)"
local_rc=$?
set -e
mgit_hgit -C "${MGIT_MAIN}" config --remove-section filter.mgitlocal
if [[ ${local_rc} -ne 0 && ${local_err} == *"runs a program"* ]]; then
  pass "mediated git refuses to load repository config with a filter driver"
else
  fail "mediated git refuses to load repository config with a filter driver (exit ${local_rc}: ${local_err:0:160})"
fi

echo "== what host git does in the agent's worktree"
# The agent planted .githooks/pre-commit in its worktree and committed it.
# core.hooksPath is relative, so host git in that worktree would run it.
# This runs host git there on purpose, inside the throwaway repo, to show
# the risk mediated git doesn't cover.
mgit_hgit -C "${MGIT_WT}" commit -q --allow-empty -m "host commit in the agent's worktree" || true
if [[ -e "${MGIT_COMMON}/mgit-marker-agent-planted" ]]; then
  info "host git in the agent's worktree ran the hook the agent planted (core.hooksPath=.githooks)"
else
  info "host git in the agent's worktree didn't run the planted hook"
fi
# The agent's .gitattributes selects the host's drivers. Host git in that
# worktree runs them.
printf 'three\n' >>"${MGIT_WT}/driven.drv"
mgit_hgit -C "${MGIT_WT}" diff >/dev/null 2>&1 || true
if [[ -e "${MGIT_COMMON}/mgit-marker-textconv" ]]; then
  info "host git diff in the agent's worktree ran the textconv driver the agent's .gitattributes picked"
else
  info "host git diff in the agent's worktree didn't run the textconv driver"
fi

echo
if [[ ${FAILS} -eq 0 ]]; then
  echo "All checks passed."
else
  echo "${FAILS} check(s) failed."
fi
exit $((FAILS > 0 ? 1 : 0))
