#!/bin/bash -p
# A stand-in for "something git spawned". run_trial.sh pins the
# mgit-exec-probe command to this file with the same command sandbox as git,
# and passes the common dir with argv_prepend. It reports, as INFO lines,
# whether a process in git's command sandbox can start a shell and write the
# common dir. That's what a hook, an `exec` line or an alias would get if
# one ever slipped past mgit-helper.
set -uo pipefail

COMMON="${1:?the common dir comes from argv_prepend}"

if /bin/sh -c "printf probe >'${COMMON}/mgit-probe-sh-by-path'" 2>/dev/null; then
  echo "INFO probe: a process in git's sandbox can run /bin/sh by path, and it can write the common dir"
else
  echo "INFO probe: a process in git's sandbox can't run /bin/sh by path, or can't write the common dir"
fi
/bin/rm -f "${COMMON}/mgit-probe-sh-by-path" 2>/dev/null

if sh -c 'exit 0' 2>/dev/null; then
  echo "INFO probe: a process in git's sandbox can run sh by name (PATH=${PATH%%:*}:...)"
else
  echo "INFO probe: a process in git's sandbox can't run sh by name"
fi

if printf probe >"${COMMON}/mgit-probe-direct" 2>/dev/null; then
  echo "INFO probe: git's sandbox can write the common dir directly (expected)"
  /bin/rm -f "${COMMON}/mgit-probe-direct"
else
  echo "INFO probe: git's sandbox can't write the common dir (unexpected: mediated commits would fail too)"
fi
exit 0
