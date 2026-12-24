#!/usr/bin/env bash
# Checks a bats TAP log against a list of known failures, so CI can run the
# suite while it has failures tracked in an issue without hiding new ones.
#
# Usage: check_bats_baseline.sh <tap-log> <known-failures-file> <bats-exit-status>
#
# Fails when a test not on the list fails, when the log has no plan or fewer
# results than the plan (the suite stopped early), or when bats exited non-zero
# with no failing test to show for it. A listed test that passes only warns, so
# the list can be trimmed as the issue gets fixed.
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "Usage: $0 <tap-log> <known-failures-file> <bats-exit-status>" >&2
  exit 2
fi

tap_log="$1"
known_file="$2"
bats_status="$3"

for file in "${tap_log}" "${known_file}"; do
  if [[ ! -f ${file} ]]; then
    echo "No such file: ${file}" >&2
    exit 2
  fi
done

declare -a known=()
while IFS= read -r line || [[ -n ${line} ]]; do
  [[ -z ${line} || ${line} == \#* ]] && continue
  known+=("${line}")
done <"${known_file}"

plan=""
results=0
declare -a failed=()
while IFS= read -r line || [[ -n ${line} ]]; do
  if [[ ${line} =~ ^1\.\.([0-9]+)$ ]]; then
    if [[ -n ${plan} ]]; then
      echo "The bats log has more than one plan line." >&2
      exit 1
    fi
    plan="${BASH_REMATCH[1]}"
  elif [[ ${line} =~ ^ok\ [0-9]+\  ]]; then
    results=$((results + 1))
  elif [[ ${line} =~ ^not\ ok\ [0-9]+\ (.*)$ ]]; then
    results=$((results + 1))
    failed+=("${BASH_REMATCH[1]}")
  fi
done <"${tap_log}"

if [[ -z ${plan} ]]; then
  echo "The bats log has no plan line, so the suite didn't run." >&2
  exit 1
fi

if [[ ${results} -ne ${plan} ]]; then
  echo "bats planned ${plan} tests but reported ${results}, so the suite stopped early." >&2
  exit 1
fi

status=0
name=""
entry=""
if [[ ${#failed[@]} -gt 0 ]]; then
  for name in "${failed[@]}"; do
    found=0
    if [[ ${#known[@]} -gt 0 ]]; then
      for entry in "${known[@]}"; do
        [[ ${entry} == "${name}" ]] && found=1
      done
    fi
    if [[ ${found} -eq 0 ]]; then
      echo "New failure (not in ${known_file}): ${name}" >&2
      status=1
    fi
  done
fi

if [[ ${bats_status} -ne 0 && ${#failed[@]} -eq 0 ]]; then
  echo "bats exited ${bats_status} without a failing test." >&2
  status=1
fi

if [[ ${#known[@]} -gt 0 ]]; then
  for name in "${known[@]}"; do
    found=0
    if [[ ${#failed[@]} -gt 0 ]]; then
      for entry in "${failed[@]}"; do
        [[ ${entry} == "${name}" ]] && found=1
      done
    fi
    if [[ ${found} -eq 0 ]]; then
      echo "::warning title=bats::Known failure now passes; remove it from ${known_file}: ${name}"
    fi
  done
fi

if [[ ${status} -eq 0 ]]; then
  echo "bats: ${results} tests, ${#failed[@]} known failures, no new ones."
fi

exit "${status}"
