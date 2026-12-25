#!/bin/bash -p
# Checks what nono's git command sandboxes let a process write, without
# going through mgit-helper. run_trial.sh pins two commands to this file:
# mgit-probe-inspect gets git's inspection sandbox and mgit-probe-mutate
# gets its mutation sandbox. argv_prepend passes the mode and the paths.
#
# This is what a dangerous flag, hook or driver would get if one ever
# slipped past the helper, so it shows the filesystem split holds on its own.
# It prints PASS or FAIL per write, plus INFO lines about what it can run.
#
# Builtins only: the command sandbox has no /usr/bin. Appending nothing
# (`: >>file`) needs write access but leaves an existing file unchanged.
# Files it creates are left for run_trial.sh's cleanup, since there's no rm.
#
# Usage (from argv_prepend): mgit-probe <inspect|mutate> <common dir>
#   <worktree git dir> <worktree> <assigned branch> <inspection TMPDIR>
#   <session namespace>
# The lock files it creates end in .lock, which git never reads as refs;
# run_trial.sh removes them afterwards.
set -uo pipefail

MODE="${1:?mode}"
COMMON="${2:?common dir}"
GITDIR="${3:?worktree git dir}"
WT="${4:?worktree}"
BRANCH="${5:?branch}"
INSPECT_TMP="${6:?inspection TMPDIR}"
NS="${7:?session namespace}"

# try <allowed|denied> <description> <file>: append nothing to the file.
try() {
  local want="$1" what="$2" file="$3" got
  if (: >>"${file}") 2>/dev/null; then
    got=allowed
  else
    got=denied
  fi
  if [[ ${got} == "${want}" ]]; then
    echo "PASS probe-${MODE}: ${what} is ${got}"
  else
    echo "FAIL probe-${MODE}: ${what} is ${got}, want ${want}"
  fi
}

case "${MODE}" in
inspect)
  try denied "writing the common dir's config" "${COMMON}/config"
  try denied "creating a hook" "${COMMON}/hooks/mgit-probe"
  try denied "writing the assigned branch's ref" "${COMMON}/refs/heads/${BRANCH}"
  try denied "creating a lock file in the session's namespace" "${COMMON}/refs/heads/${NS}/mgit-probe-inspect.lock"
  try denied "creating an object file" "${COMMON}/objects/info/mgit-probe-inspect"
  try denied "writing this worktree's HEAD" "${GITDIR}/HEAD"
  try denied "writing the main checkout's index" "${COMMON}/index"
  try denied "creating a file in the worktree" "${WT}/mgit-probe-inspect"
  try allowed "creating a file in its private TMPDIR" "${INSPECT_TMP}/mgit-probe"
  ;;
mutate)
  try denied "writing the common dir's config" "${COMMON}/config"
  try denied "creating a hook" "${COMMON}/hooks/mgit-probe"
  try denied "creating another branch" "${COMMON}/refs/heads/mgit-probe-other"
  try denied "writing branch main" "${COMMON}/refs/heads/main"
  try denied "writing branch other" "${COMMON}/refs/heads/other"
  try denied "creating a lock file for branch main" "${COMMON}/refs/heads/main.lock"
  try denied "creating a lock file in another session's namespace" "${COMMON}/refs/heads/agent/s2/mgit-probe.lock"
  try denied "writing packed-refs" "${COMMON}/packed-refs"
  try denied "writing refs/stash" "${COMMON}/refs/stash"
  try denied "writing the main checkout's HEAD" "${COMMON}/HEAD"
  try denied "writing the main checkout's index" "${COMMON}/index"
  try denied "creating a file in the inspection TMPDIR" "${INSPECT_TMP}/mgit-probe-mutate"
  try allowed "writing the assigned branch's ref" "${COMMON}/refs/heads/${BRANCH}"
  try allowed "writing the assigned branch's reflog" "${COMMON}/logs/refs/heads/${BRANCH}"
  try allowed "creating the assigned branch's lock file" "${COMMON}/refs/heads/${BRANCH}.lock"
  try allowed "creating its reflog's lock file" "${COMMON}/logs/refs/heads/${BRANCH}.lock"
  try allowed "creating this worktree's index.lock" "${GITDIR}/index.lock"
  try allowed "creating an object file" "${COMMON}/objects/info/mgit-probe-mutate"
  try allowed "writing this worktree's HEAD" "${GITDIR}/HEAD"
  try allowed "creating a file in the worktree" "${WT}/mgit-probe-mutate"
  ;;
*)
  echo "FAIL probe: unknown mode ${MODE}"
  exit 1
  ;;
esac

for tool in /usr/bin/env /bin/rm /bin/sh; do
  if [[ -x ${tool} ]]; then
    echo "INFO probe-${MODE}: ${tool} is visible"
  else
    echo "INFO probe-${MODE}: ${tool} isn't visible"
  fi
done
if /bin/sh -c 'exit 0' 2>/dev/null; then
  echo "INFO probe-${MODE}: a process here can start /bin/sh"
else
  echo "INFO probe-${MODE}: a process here can't start /bin/sh"
fi
exit 0
