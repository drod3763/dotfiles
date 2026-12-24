#!/bin/bash
# Compares workspace layouts for agent sessions (drod3763/dotfiles#127):
#
#   worktree   linked worktrees of one repository (git worktree add)
#   clone      independent clones with their own object copies
#              (git clone --no-local --no-hardlinks)
#   apfs       independent clones whose packs are APFS copy-on-write copies
#              of the source's (cp -c), then a local fetch for the refs
#   alternate  clones that borrow the source's objects read-only
#              (git clone --shared, objects/info/alternates)
#
# For each layout it creates N sessions at once, makes one commit in each,
# runs maintenance on the source, checks that every session still works,
# hands every session's branch to the host, and cleans up. It reports wall
# time for each step, logical size (du) and physical disk use (the volume's
# free-space change, which is what APFS clones save). Repositories are
# synthetic and live in a fresh folder under $TMPDIR; it never touches a
# real repository or your git config.
#
# Usage:
#   scripts/trials/mediated_git/bench_layouts.sh [small|large] [sessions]
#
# Sizes (override any with the environment):
#   small: MGIT_BENCH_FILES=300   MGIT_BENCH_FILE_KB=4  MGIT_BENCH_COMMITS=20
#   large: MGIT_BENCH_FILES=20000 MGIT_BENCH_FILE_KB=16 MGIT_BENCH_COMMITS=40
# Other settings:
#   MGIT_BENCH_LAYOUTS="worktree clone apfs alternate"
#   MGIT_BENCH_KEEP=1   keep the folder afterwards
#
# The free-space numbers come from df, so anything else writing to the same
# volume during a run skews them. Run it on an idle machine, and twice.
#
# Steps call functions in `if`, `||` and $(...) on purpose; none rely on set -e.
# shellcheck disable=SC2310,SC2311
set -euo pipefail

SIZE="${1:-small}"
SESSIONS="${2:-4}"
case "${SIZE}" in
small)
  : "${MGIT_BENCH_FILES:=300}" "${MGIT_BENCH_FILE_KB:=4}" "${MGIT_BENCH_COMMITS:=20}"
  ;;
large)
  : "${MGIT_BENCH_FILES:=20000}" "${MGIT_BENCH_FILE_KB:=16}" "${MGIT_BENCH_COMMITS:=40}"
  ;;
*)
  echo "usage: bench_layouts.sh [small|large] [sessions]" >&2
  exit 2
  ;;
esac
[[ ${SESSIONS} =~ ^[1-9][0-9]*$ ]] || {
  echo "sessions must be a positive number" >&2
  exit 2
}
LAYOUTS="${MGIT_BENCH_LAYOUTS:-worktree clone apfs alternate}"

for tool in git perl df du; do
  command -v "${tool}" >/dev/null 2>&1 || {
    echo "bench_layouts.sh needs ${tool}." >&2
    exit 2
  }
done
GIT="$(command -v git)"

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/mgit-bench.XXXXXX")"
ROOT="$(cd -P -- "${ROOT}" && pwd -P)"
cleanup() {
  if [[ ${MGIT_BENCH_KEEP:-0} == "1" ]]; then
    echo "Kept ${ROOT}"
  else
    rm -rf "${ROOT}"
  fi
}
trap cleanup EXIT
mkdir -p "${ROOT}/home" "${ROOT}/tmp"
printf '[user]\n\tname = bench\n\temail = bench@example.invalid\n[init]\n\tdefaultBranch = main\n[gc]\n\tauto = 0\n[maintenance]\n\tauto = false\n' \
  >"${ROOT}/home/.gitconfig"

# git with an empty environment and the benchmark's own HOME.
bgit() {
  /usr/bin/env -i PATH=/usr/bin:/bin HOME="${ROOT}/home" TMPDIR="${ROOT}/tmp" \
    GIT_CONFIG_NOSYSTEM=1 "${GIT}" "$@"
}

now_ms() {
  perl -MTime::HiRes=time -e 'printf "%d\n", time() * 1000'
}

free_kb() {
  sync
  df -k "${ROOT}" | awk 'NR == 2 { print $4 }'
}

du_kb() {
  du -sk "$@" 2>/dev/null | awk '{ sum += $1 } END { print sum + 0 }'
}

# The synthetic source repository: random (incompressible) files, then
# history that changes a few percent of them per commit, packed with gc.
make_source() {
  local src="$1"
  bgit init -q "${src}"
  perl -e '
    my ($dir, $files, $kb) = @ARGV;
    for my $i (1 .. $files) {
      my $sub = sprintf("%s/d%03d", $dir, $i % 100);
      mkdir $sub unless -d $sub;
      open(my $fh, ">", "$sub/f$i.txt") or die $!;
      my $s = "";
      $s .= chr(97 + int(rand(26))) for 1 .. $kb * 1024;
      print $fh $s;
      close $fh;
    }' "${src}" "${MGIT_BENCH_FILES}" "${MGIT_BENCH_FILE_KB}"
  bgit -C "${src}" add -A
  bgit -C "${src}" commit -q -m "initial"
  local c
  for ((c = 2; c <= MGIT_BENCH_COMMITS; c++)); do
    perl -e '
      my ($dir, $files, $n) = @ARGV;
      for (1 .. $n) {
        my $i = 1 + int(rand($files));
        my $f = sprintf("%s/d%03d/f%d.txt", $dir, $i % 100, $i);
        open(my $fh, ">>", $f) or die $!;
        print $fh "change $_\n";
        close $fh;
      }' "${src}" "${MGIT_BENCH_FILES}" "$((MGIT_BENCH_FILES / 50 + 1))"
    bgit -C "${src}" commit -q -a -m "change ${c}"
  done
  # A branch that only the sessions start from. Deleting it later shows
  # whether source maintenance can break a session.
  bgit -C "${src}" switch -q -c base
  printf 'base only\n' >"${src}/base-only.txt"
  bgit -C "${src}" add base-only.txt
  bgit -C "${src}" commit -q -m "base only"
  bgit -C "${src}" switch -q main
  bgit -C "${src}" gc -q
}

# create <layout> <src> <session dir> <i>
create_session() {
  local layout="$1" src="$2" dst="$3" i="$4"
  case "${layout}" in
  worktree)
    bgit -C "${src}" worktree add -q -b "session-${i}" "${dst}" base
    ;;
  clone)
    bgit clone -q --template= --no-local --no-hardlinks --branch base "${src}" "${dst}"
    bgit -C "${dst}" switch -q -c "session-${i}"
    ;;
  apfs)
    bgit init -q --template= "${dst}"
    mkdir -p "${dst}/.git/objects/pack"
    # APFS clonefile: the pack files share blocks with the source's until
    # either side rewrites them. Without APFS this is a plain copy.
    cp -c "${src}/.git/objects/pack/"* "${dst}/.git/objects/pack/" 2>/dev/null ||
      cp "${src}/.git/objects/pack/"* "${dst}/.git/objects/pack/"
    # Every object is already there, so this fetch only writes the ref.
    bgit -C "${dst}" fetch -q --no-tags "${src}" "base:refs/heads/session-${i}"
    bgit -C "${dst}" switch -q "session-${i}"
    ;;
  alternate)
    bgit clone -q --template= --shared --branch base "${src}" "${dst}"
    bgit -C "${dst}" switch -q -c "session-${i}"
    ;;
  *) return 1 ;;
  esac
}

# A little work in a session: change a few files and commit.
work_session() {
  local dst="$1" i="$2" f n=0
  for f in "${dst}"/d00*/f*.txt; do
    printf 'session %s\n' "${i}" >>"${f}"
    n=$((n + 1))
    [[ ${n} -lt 5 ]] || break
  done
  bgit -C "${dst}" commit -q -a -m "session ${i} work"
}

# Handing a session's branch to the host: worktrees share refs already;
# clones are fetched into refs/agent/<i> in the source.
handoff_session() {
  local layout="$1" src="$2" dst="$3" i="$4"
  case "${layout}" in
  worktree) bgit -C "${src}" rev-parse -q --verify "refs/heads/session-${i}" >/dev/null ;;
  *) bgit -C "${src}" fetch -q --no-tags "${dst}" "session-${i}:refs/agent/session-${i}" ;;
  esac
}

cleanup_session() {
  local layout="$1" src="$2" dst="$3"
  case "${layout}" in
  worktree) bgit -C "${src}" worktree remove --force "${dst}" ;;
  *) rm -rf "${dst}" ;;
  esac
}

# Runs <function> for every session in parallel and fails if any fails.
parallel() {
  local fn="$1" layout="$2" src="$3" i rc=0
  local -a pids=()
  for ((i = 1; i <= SESSIONS; i++)); do
    "${fn}" "${layout}" "${src}" "${ROOT}/${layout}/s${i}" "${i}" &
    pids+=($!)
  done
  for i in "${pids[@]}"; do
    wait "${i}" || rc=1
  done
  return "${rc}"
}

work_one() { work_session "$3" "$4"; }

echo "== ${SIZE}: ${MGIT_BENCH_FILES} files x ${MGIT_BENCH_FILE_KB} KB, ${MGIT_BENCH_COMMITS} commits, ${SESSIONS} sessions"
git_version="$(bgit --version)"
echo "== in ${ROOT} (${git_version})"
printf '%-10s %9s %9s %9s %9s %9s %11s %11s %8s %8s\n' layout create_ms work_ms maint_ms handoff_ms clean_ms du_kb physical_kb intact handed

for layout in ${LAYOUTS}; do
  src="${ROOT}/${layout}/source"
  mkdir -p "${ROOT}/${layout}"
  make_source "${src}"

  free_before="$(free_kb)"
  t0="$(now_ms)"
  parallel create_session "${layout}" "${src}" || {
    echo "${layout}: creating sessions failed" >&2
    continue
  }
  t1="$(now_ms)"
  free_after="$(free_kb)"
  sessions_du="$(du_kb "${ROOT}/${layout}"/s*)"

  parallel work_one "${layout}" "${src}" || echo "${layout}: a session's commit failed" >&2
  t2="$(now_ms)"

  # Source maintenance while sessions are still open: the host deletes the
  # branch the sessions started from (say, it was merged) and prunes. The
  # sessions' own branches still need that commit as a parent.
  bgit -C "${src}" branch -q -D base
  bgit -C "${src}" reflog expire --expire=now --all
  bgit -C "${src}" gc -q --prune=now
  t3="$(now_ms)"
  usable=0
  for ((i = 1; i <= SESSIONS; i++)); do
    if bgit -C "${ROOT}/${layout}/s${i}" fsck --connectivity-only --no-dangling >/dev/null 2>&1 &&
      bgit -C "${ROOT}/${layout}/s${i}" log --format=%H >/dev/null 2>&1; then
      usable=$((usable + 1))
    fi
  done

  # Handoffs run one at a time: they all write the source's refs.
  t4="$(now_ms)"
  handed=0
  for ((i = 1; i <= SESSIONS; i++)); do
    if handoff_session "${layout}" "${src}" "${ROOT}/${layout}/s${i}" "${i}" >/dev/null 2>&1; then
      handed=$((handed + 1))
    fi
  done
  t5="$(now_ms)"
  parallel cleanup_session "${layout}" "${src}" || echo "${layout}: cleanup failed" >&2
  t6="$(now_ms)"

  printf '%-10s %9d %9d %9d %9d %9d %11d %11d %8s %8s\n' "${layout}" \
    "$((t1 - t0))" "$((t2 - t1))" "$((t3 - t2))" "$((t5 - t4))" "$((t6 - t5))" \
    "${sessions_du}" "$((free_before - free_after))" "${usable}/${SESSIONS}" "${handed}/${SESSIONS}"
  rm -rf "${ROOT:?}/${layout}"
done

cat <<'EOF'

create_ms    wall time to create every session at once (checkout included)
work_ms      wall time for one small commit in every session at once
maint_ms     the source deleting the sessions' base branch, expiring
             reflogs and running gc --prune=now, with sessions still open
handoff_ms   making every session's branch visible to the host, one by one
clean_ms     removing every session at once
du_kb        logical size of all sessions (du; counts APFS clones in full)
physical_kb  drop in the volume's free space while creating them
intact       sessions whose history is still complete (fsck) after the
             source's gc; an alternate clone loses objects the source pruned
handed       sessions whose branch reached the host afterwards
EOF
