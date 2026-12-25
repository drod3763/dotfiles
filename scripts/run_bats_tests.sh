#!/usr/bin/env bash
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"

if ! command -v bats >/dev/null 2>&1; then
  echo "bats is required to run shell tests. Install bats-core first." >&2
  exit 1
fi

# Lists every entry with its mode, size, mtime and ctime. The folder itself is
# included, which also catches a file that was added and then removed. The
# second pass follows symlinks, because writing through one leaves the link
# itself unchanged; GNU stat fails on a dangling link, which is fine.
snapshot_bin() {
  local -a stat_cmd=(stat -c '%n %f %s %.Y %.Z')
  if [[ ${OSTYPE} == darwin* ]]; then
    stat_cmd=(/usr/bin/stat -f '%N %p %z %Fm %Fc')
  fi
  [[ -d ${real_bin} ]] || return 0
  find -H "${real_bin}" -exec "${stat_cmd[@]}" {} + | LC_ALL=C sort
  { find -H "${real_bin}" -exec "${stat_cmd[@]}" -L {} + 2>/dev/null || true; } | LC_ALL=C sort
}

# A test that forgets to set a temp HOME can replace the user's real tools,
# such as ~/.local/bin/chezmoi. Fail the run if anything there changed.
real_bin="${HOME}/.local/bin"
snapshot_dir="$(mktemp -d)"
trap 'rm -rf "${snapshot_dir}"' EXIT
snapshot_bin >"${snapshot_dir}/before"

status=0
bats -r "${repo_root}/tests/bats" || status=$?

snapshot_bin >"${snapshot_dir}/after"
if ! changes="$(diff "${snapshot_dir}/before" "${snapshot_dir}/after")"; then
  {
    echo "ERROR: ${real_bin} changed while the bats suite ran."
    echo "A test probably wrote to the real home; it must set HOME to a temp folder."
    echo "Check that the tools there still work. Entries before (<) and after (>):"
    printf '%s\n' "${changes}"
  } >&2
  exit 1
fi

exit "${status}"
