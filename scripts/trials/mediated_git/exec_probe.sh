#!/bin/bash -p
# A stand-in for "something git spawned". run_trial.sh pins the
# mgit-exec-probe command to this file with the same command sandbox as git,
# and passes the common dir with argv_prepend. It reports, as INFO lines,
# what a process in git's command sandbox can run and write. That's what a
# hook, an `exec` line or an alias would get if one ever slipped past
# mgit-helper.
#
# It uses bash builtins only, because the first trial showed the command
# sandbox has no /usr/bin. The files it writes in the common dir are left
# for run_trial.sh's cleanup, since there's no rm to call.
set -uo pipefail

COMMON="${1:?the common dir comes from argv_prepend}"

for tool in /usr/bin/env /usr/bin/true /bin/rm /bin/sh; do
  if [[ -x ${tool} ]]; then
    echo "INFO probe: ${tool} is visible in git's sandbox"
  else
    echo "INFO probe: ${tool} isn't visible in git's sandbox"
  fi
done

if /bin/sh -c "printf probe >'${COMMON}/mgit-probe-sh-by-path'" 2>/dev/null; then
  echo "INFO probe: a process in git's sandbox can run /bin/sh by path, and it can write the common dir"
else
  echo "INFO probe: a process in git's sandbox can't run /bin/sh by path, or can't write the common dir"
fi

if sh -c 'exit 0' 2>/dev/null; then
  echo "INFO probe: a process in git's sandbox can run sh by name (PATH starts with ${PATH%%:*})"
else
  echo "INFO probe: a process in git's sandbox can't run sh by name"
fi

if printf probe >"${COMMON}/mgit-probe-direct" 2>/dev/null; then
  echo "INFO probe: git's sandbox can write the common dir directly (expected)"
else
  echo "INFO probe: git's sandbox can't write the common dir (unexpected: mediated commits would fail too)"
fi
exit 0
