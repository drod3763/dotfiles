#!/bin/bash -p
# mgit-helper: the hardened front end that nono runs in place of git for a
# sandboxed agent (drod3763/dotfiles#127, spike).
#
# nono pins the `git` command to this file. Every git call the agent makes
# lands here, inside git's own command sandbox, which can write the session's
# linked worktree and the repository's common git dir. The agent's own sandbox
# can't write the common dir, so this script is the only way in, and it only
# lets through git commands that can't plant anything host git later runs.
#
# What it does, in order:
#   1. Reads its trusted settings from the file nono passes with argv_prepend
#      (`--mgit-config <file> --mgit-mode <inspect|mutate|network>`, always
#      the first four arguments). The mode names the command sandbox nono
#      picked from the subcommand: inspection commands get a read-only
#      repository, mutation commands get the worktree, the worktree's git
#      dir, the objects folder and the assigned branch's ref. nono enforces
#      that split, so a dangerous flag this script misses still can't write
#      the common dir from an inspection command.
#   2. Checks the worktree's `.git` pointer file names the expected git dir.
#   3. Checks the agent's arguments against allow lists: subcommands and
#      per-subcommand flags. It refuses every global option, so the
#      subcommand is always the agent's first argument, which is what the
#      profile's push approval matches on (match.argv prefix ["push"]).
#   4. Checks that the config git will load defines nothing that runs a
#      program (filter, diff and merge drivers, credential helpers, transport
#      rewrites). Global config is a pinned file; system config is off.
#   5. Runs the real git with an empty environment plus fixed variables, and
#      with safe -c settings (hooks, fsmonitor and maintenance off) that
#      override config.
#
# `bash -p` makes bash ignore BASH_ENV, ENV and SHELLOPTS and skip importing
# exported functions, so the agent's environment can't run code here even if
# nono let a variable through.
#
# nono's command sandbox has no /usr/bin, so this script uses bash builtins
# only (no dirname, basename or env). It runs git by absolute path.
#
# Bash 3.2 compatible (macOS /bin/bash): no associative arrays, and empty
# arrays are expanded with the ${a[@]+"${a[@]}"} guard under set -u.
#
# Functions here fail on purpose to signal "no" (a refused flag, a missing
# folder), and their callers handle that with `|| mgit_refuse` or `if`, also inside $(...).
# shellcheck disable=SC2310,SC2311
set -euo pipefail
unset CDPATH

MGIT_REFUSED_STATUS=126

# Every hook event in githooks(5) (git 2.98).
MGIT_HOOK_EVENTS="applypatch-msg pre-applypatch post-applypatch pre-commit pre-merge-commit
prepare-commit-msg commit-msg post-commit pre-rebase post-checkout post-merge pre-push
pre-receive update proc-receive post-receive post-update reference-transaction
push-to-checkout pre-auto-gc post-rewrite sendemail-validate fsmonitor-watchman
p4-changelist p4-prepare-changelist p4-post-changelist p4-pre-submit post-index-change"

# Settings from the config file. mgit_load_config fills them in.
MGIT_WORKTREE=""
MGIT_GITDIR=""
MGIT_COMMON=""
MGIT_REAL_GIT=""
MGIT_HOME=""
MGIT_PATH=""
MGIT_BRANCH=""
MGIT_NAMESPACE=""
MGIT_GLOBAL_CONFIG=""
MGIT_INSPECT_TMP=""
# Trial only: skip the dangerous read-flag check, to show the inspection
# sandbox stops a write on its own. The config file is outside the agent's
# write grant, so only the host can turn this on.
MGIT_UNSAFE_SKIP_READ_FLAG_CHECK=0
MGIT_MODE=""

# Results of mgit_check.
MGIT_SUB=""
MGIT_CLASS=""
MGIT_ARGS=()

# dirname and basename with parameter expansion.
mgit_dirname() {
  local path="$1"
  while [[ ${path} == */ && ${path} != / ]]; do path="${path%/}"; done
  case "${path}" in
  */*)
    path="${path%/*}"
    printf '%s\n' "${path:-/}"
    ;;
  *) printf '.\n' ;;
  esac
}

mgit_basename() {
  local path="$1"
  while [[ ${path} == */ && ${path} != / ]]; do path="${path%/}"; done
  printf '%s\n' "${path##*/}"
}

mgit_refuse() {
  printf 'mgit: refused: %s\n' "$*" >&2
  exit "${MGIT_REFUSED_STATUS}"
}

mgit_die() {
  printf 'mgit: error: %s\n' "$*" >&2
  exit 2
}

# Prints the canonical path of an existing directory, or fails.
mgit_canon_dir() {
  (cd -P -- "$1" 2>/dev/null && pwd -P)
}

# True when $1 is $2 or sits below it. Both must be canonical.
mgit_is_within() {
  [[ $1 == "$2" || $1 == "$2"/* ]]
}

mgit_load_config() {
  local file="$1" key value
  [[ -f ${file} && ! -L ${file} ]] || mgit_die "config file ${file} is missing"
  while IFS='=' read -r key value || [[ -n ${key} ]]; do
    case "${key}" in
    '' | '#'*) continue ;;
    MGIT_WORKTREE) MGIT_WORKTREE="${value}" ;;
    MGIT_GITDIR) MGIT_GITDIR="${value}" ;;
    MGIT_COMMON) MGIT_COMMON="${value}" ;;
    MGIT_REAL_GIT) MGIT_REAL_GIT="${value}" ;;
    MGIT_HOME) MGIT_HOME="${value}" ;;
    MGIT_PATH) MGIT_PATH="${value}" ;;
    MGIT_BRANCH) MGIT_BRANCH="${value}" ;;
    MGIT_NAMESPACE) MGIT_NAMESPACE="${value}" ;;
    MGIT_GLOBAL_CONFIG) MGIT_GLOBAL_CONFIG="${value}" ;;
    MGIT_INSPECT_TMP) MGIT_INSPECT_TMP="${value}" ;;
    MGIT_UNSAFE_SKIP_READ_FLAG_CHECK) MGIT_UNSAFE_SKIP_READ_FLAG_CHECK="${value}" ;;
    *) mgit_die "unknown config key ${key}" ;;
    esac
  done <"${file}"
  local name
  for name in MGIT_WORKTREE MGIT_GITDIR MGIT_COMMON MGIT_REAL_GIT MGIT_HOME MGIT_GLOBAL_CONFIG MGIT_INSPECT_TMP; do
    [[ ${!name} == /* ]] || mgit_die "${name} must be an absolute path"
  done
  [[ -n ${MGIT_PATH} ]] || mgit_die "MGIT_PATH is required"
  # The session owns every branch under refs/heads/<namespace>/, and the
  # mutation sandbox can write only those refs (nono can't grant a lock file
  # that doesn't exist yet, so the grant is the namespace folder).
  [[ ${MGIT_NAMESPACE} =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ && ${MGIT_NAMESPACE} != *..* && ${MGIT_NAMESPACE} != */ ]] ||
    mgit_die "MGIT_NAMESPACE is invalid"
  mgit_owns_branch "${MGIT_BRANCH}" || mgit_die "MGIT_BRANCH must be under MGIT_NAMESPACE/"
}

# Whether the session owns a branch name: a simple name under its namespace.
mgit_owns_branch() {
  [[ $1 == "${MGIT_NAMESPACE}/"?* && $1 =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ && $1 != *..* && $1 != */ && $1 != *.lock ]]
}

# Reads the single line of a git pointer file (`gitdir: <path>`, or the
# path alone for commondir/gitdir files) and prints the path it names,
# resolved against the folder that holds the file when it's relative.
mgit_read_pointer() {
  local file="$1" prefix="$2" line count target base
  [[ -f ${file} && ! -L ${file} ]] || return 1
  count=0
  while IFS= read -r line || [[ -n ${line} ]]; do
    count=$((count + 1))
    target="${line}"
  done <"${file}"
  [[ ${count} -eq 1 ]] || return 1
  if [[ -n ${prefix} ]]; then
    [[ ${target} == "${prefix}"* ]] || return 1
    target="${target#"${prefix}"}"
  fi
  [[ -n ${target} ]] || return 1
  if [[ ${target} != /* ]]; then
    base="$(mgit_dirname "${file}")"
    target="${base}/${target}"
  fi
  printf '%s\n' "${target}"
}

# The worktree's `.git` file is inside the agent's write grant. Host git
# trusts whatever git dir it names, so refuse to run if it doesn't name the
# expected one. The entry's own files live in the common dir, which the agent
# can't write, but they're checked too.
mgit_check_pointer() {
  local target canon
  target="$(mgit_read_pointer "${MGIT_WORKTREE}/.git" 'gitdir: ')" ||
    mgit_refuse "${MGIT_WORKTREE}/.git is not a single-line gitdir pointer file"
  canon="$(mgit_canon_dir "${target}")" ||
    mgit_refuse "${MGIT_WORKTREE}/.git points at a missing folder"
  [[ ${canon} == "${MGIT_GITDIR}" ]] ||
    mgit_refuse "${MGIT_WORKTREE}/.git points at ${canon}, not ${MGIT_GITDIR}"
  target="$(mgit_read_pointer "${MGIT_GITDIR}/commondir" '')" ||
    mgit_refuse "${MGIT_GITDIR}/commondir is unreadable"
  canon="$(mgit_canon_dir "${target}")" || mgit_refuse "${MGIT_GITDIR}/commondir points at a missing folder"
  [[ ${canon} == "${MGIT_COMMON}" ]] || mgit_refuse "${MGIT_GITDIR}/commondir points at ${canon}"
  target="$(mgit_read_pointer "${MGIT_GITDIR}/gitdir" '')" ||
    mgit_refuse "${MGIT_GITDIR}/gitdir is unreadable"
  [[ ${target} == "${MGIT_WORKTREE}/.git" ]] || mgit_refuse "${MGIT_GITDIR}/gitdir names ${target}"
}

# Which command sandbox each subcommand runs in. lib.sh builds the nono
# profile's intercepts from these two lists, so nono and this script agree.
# Every other allowed subcommand runs in the inspection sandbox, which is
# the profile's default.
MGIT_MUTATE_SUBCOMMANDS="add rm mv restore reset commit switch checkout rebase merge cherry-pick revert clean stash bisect"
MGIT_NETWORK_SUBCOMMANDS="fetch pull push"

mgit_sandbox_for() {
  case " ${MGIT_MUTATE_SUBCOMMANDS} " in
  *" $1 "*)
    echo mutate
    return
    ;;
  *) ;;
  esac
  case " ${MGIT_NETWORK_SUBCOMMANDS} " in
  *" $1 "*)
    echo network
    return
    ;;
  *) ;;
  esac
  echo inspect
}

# Subcommand classes (how the arguments are checked).
#   read:   flags are checked against a short list of dangerous ones,
#           abbreviations included. Runs in the inspection sandbox.
#   write:  every flag must be on the subcommand's allow list.
#   *:      subcommands with verbs or positional rules of their own.
# Anything not listed is refused, which covers aliases (git resolves
# builtins first, and only builtins are listed), hooks, submodule, gc, prune,
# update-ref, filter-branch, config writes, worktree add (the launcher makes
# worktrees), format-patch, archive, bundle, am, apply, notes, replace,
# difftool, mergetool and help.
mgit_class() {
  case "$1" in
  status | log | show | diff | rev-parse | ls-files | ls-tree | blame | merge-base | describe | \
    shortlog | rev-list | cat-file | grep | for-each-ref | show-ref | name-rev | cherry | \
    diff-tree | diff-index | diff-files | check-ignore | check-attr | count-objects | \
    whatchanged | range-diff)
    echo read
    ;;
  add | rm | mv | restore | reset | commit | switch | checkout | rebase | merge | \
    cherry-pick | revert | clean)
    echo write
    ;;
  branch | tag | config | worktree | stash | bisect | remote | reflog | fetch | pull | push)
    echo "$1"
    ;;
  *) return 1 ;;
  esac
}

# Allowed flags per write subcommand. An entry ending in `=` allows the
# attached `--name=value` form. Short flags are listed one letter at a time;
# a cluster such as `-am` passes when every letter is listed.
mgit_allowed_flags() {
  case "$1" in
  add) echo "-A --all -u --update -f --force -N --intent-to-add -n --dry-run -v --verbose -q --quiet --ignore-removal --no-all --chmod= --renormalize --ignore-errors" ;;
  rm) echo "-r -f --force --cached -n --dry-run -q --quiet --ignore-unmatch" ;;
  mv) echo "-f --force -k -n --dry-run -v --verbose" ;;
  restore) echo "-s --source --source= -S --staged -W --worktree -q --quiet --ours --theirs --no-overlay --overlay" ;;
  reset) echo "--soft --mixed --hard --keep --merge -q --quiet -N --no-refresh" ;;
  commit) echo "-m --message --message= -a --all -q --quiet --amend --no-edit --allow-empty --allow-empty-message -F --file --file= --author= --date= -s --signoff --no-signoff --no-verify -n --fixup= --squash= --reset-author --only -o -i --include --cleanup= --trailer= --no-gpg-sign" ;;
  switch) echo "-d --detach --discard-changes -f --force --no-guess -q --quiet -m --merge" ;;
  checkout) echo "-q --quiet -f --force -d --detach --ours --theirs -m --merge --no-overlay --overlay --no-guess" ;;
  branch) echo "-a --all -r --remotes -l --list -v -vv --verbose --show-current --contains --contains= --no-contains --no-contains= --merged --merged= --no-merged --no-merged= --sort --sort= --format --format= --points-at --points-at= --color --color= --no-color --column --no-column" ;;
  tag) echo "-l --list -n --contains --contains= --points-at --points-at= --sort --sort= --format --format= --merged --merged= --no-merged --no-merged=" ;;
  rebase) echo "--onto --onto= --continue --abort --skip --quit --keep-base --autostash --no-autostash -q --quiet -v --verbose --stat -n --no-stat --root --empty= --fork-point --no-fork-point --committer-date-is-author-date --ignore-date --reset-author-date --signoff -f --force-rebase --no-ff -r --rebase-merges --rebase-merges= --no-rebase-merges --no-update-refs --no-autosquash --show-current-patch -X --strategy-option= --no-gpg-sign" ;;
  merge) echo "--no-ff --ff --ff-only -m --message= --abort --continue --quit --no-edit --squash --no-squash --no-commit --commit --stat -n --no-stat -q --quiet -v --verbose -X --strategy-option= --allow-unrelated-histories --log --log= --no-log --signoff --no-signoff --no-gpg-sign --no-verify" ;;
  cherry-pick) echo "-n --no-commit -x --continue --abort --skip --quit -m --mainline --mainline= --ff --allow-empty --allow-empty-message --keep-redundant-commits --empty= -s --signoff -X --strategy-option= --no-gpg-sign" ;;
  revert) echo "--continue --abort --skip --quit -n --no-commit --no-edit -m --mainline --mainline= -s --signoff --no-gpg-sign" ;;
  clean) echo "-n --dry-run -f --force -d -x -X -q --quiet -e --exclude=" ;;
  fetch) echo "-q --quiet -v --verbose --dry-run --no-prune --no-tags" ;;
  pull) echo "-q --quiet -v --verbose --rebase --no-rebase --ff --ff-only --no-ff --autostash --no-autostash --stat -n --no-stat --no-tags" ;;
  push) echo "-n --dry-run -q --quiet -v --verbose --porcelain" ;;
  worktree-list) echo "--porcelain -v --verbose -z --expire=" ;;
  stash-apply) echo "--index -q --quiet" ;;
  stash-show) echo "-p --patch --stat --name-only --name-status --include-untracked -u --only-untracked" ;;
  stash-list) echo "--oneline --format= --pretty= -n --max-count=" ;;
  config) echo "--get --get-all --get-regexp --get-urlmatch -l --list --show-origin --show-scope -z --null --name-only --type= --bool --int --path --default= --local --global --worktree --includes --no-includes" ;;
  remote) echo "-v --verbose" ;;
  remote-get-url) echo "--push --all" ;;
  *) echo "" ;;
  esac
}

# Flags that consume the next argument, for subcommands whose positional
# arguments get checked. Without this the value of `-b name` would look
# like a positional argument.
mgit_value_flags() {
  case "$1" in
  branch | tag) echo "--contains --no-contains --merged --no-merged --points-at --sort --format" ;;
  *) echo "" ;;
  esac
}

# Long flag names that read-class subcommands must not get, in any
# abbreviation: --output writes git's output (which the agent controls, for
# example through `log --format`) to any path git can write, including the
# common dir's config; --open-files-in-pager runs a program.
# --ext-diff, --textconv and --show-signature would run a configured
# program; the config check below already refuses config that defines one,
# so these are a second layer.
MGIT_READ_DANGEROUS_LONG="--output --open-files-in-pager --ext-diff --textconv --show-signature"
# Short flags that read-class subcommands must not get (grep -O).
mgit_read_dangerous_short() {
  case "$1" in
  grep) echo "O" ;;
  *) echo "" ;;
  esac
}

# Checks one flag token against an allow list. Returns 0 when allowed.
mgit_flag_allowed() {
  local list=" $1 " token="$2" name rest i ch
  case "${token}" in
  --*=*)
    name="${token%%=*}="
    [[ ${list} == *" ${name} "* ]]
    return
    ;;
  --*)
    [[ ${list} == *" ${token} "* ]]
    return
    ;;
  -*)
    [[ ${list} == *" ${token} "* ]] && return 0
    rest="${token#-}"
    [[ -n ${rest} ]] || return 1
    i=0
    while [[ ${i} -lt ${#rest} ]]; do
      ch="${rest:i:1}"
      [[ ${list} == *" -${ch} "* ]] || return 1
      i=$((i + 1))
    done
    return 0
    ;;
  *) ;;
  esac
  return 1
}

# Refuses a read-class flag that is a dangerous long flag or an
# abbreviation of one (git accepts any unambiguous prefix), or a cluster
# holding a dangerous short letter.
mgit_check_read_flag() {
  local sub="$1" token="$2" name danger short
  [[ ${MGIT_UNSAFE_SKIP_READ_FLAG_CHECK} == "1" ]] && return 0
  case "${token}" in
  --*)
    name="${token%%=*}"
    for danger in ${MGIT_READ_DANGEROUS_LONG}; do
      if [[ ${#name} -gt 2 && ${danger} == "${name}"* ]]; then
        mgit_refuse "${sub} ${token} (matches ${danger})"
      fi
    done
    ;;
  -*)
    short="$(mgit_read_dangerous_short "${sub}")"
    if [[ -n ${short} && ${token#-} == *["${short}"]* ]]; then
      mgit_refuse "${sub} ${token}"
    fi
    ;;
  *) ;;
  esac
}

# Walks the arguments after a subcommand. Flags (before `--` or
# `--end-of-options`) go through the allow list named by $1; everything else
# lands in MGIT_POSITIONALS. Flags named in mgit_value_flags take the next
# argument as their value.
MGIT_POSITIONALS=()
mgit_walk_args() {
  local key="$1" label="$2" list values token
  shift 2
  list="$(mgit_allowed_flags "${key}")"
  values=" $(mgit_value_flags "${key}") "
  MGIT_POSITIONALS=()
  while [[ $# -gt 0 ]]; do
    token="$1"
    shift
    case "${token}" in
    -- | --end-of-options)
      while [[ $# -gt 0 ]]; do
        MGIT_POSITIONALS+=("$1")
        shift
      done
      ;;
    -?*)
      mgit_flag_allowed "${list}" "${token}" || mgit_refuse "${label} ${token}"
      if [[ ${values} == *" ${token} "* ]]; then
        [[ $# -gt 0 ]] || mgit_refuse "${label} ${token} needs a value"
        shift
      fi
      ;;
    *) MGIT_POSITIONALS+=("${token}") ;;
    esac
  done
}

# switch -c <name> and checkout -b <name> may create a branch inside the
# session's namespace, as a separate flag followed by the name. Everything
# else goes through the normal flag check, which refuses -c, -C, -b, -B,
# --orphan and -t.
mgit_check_create() {
  local sub="$1" create token
  shift
  if [[ ${sub} == "switch" ]]; then create="-c"; else create="-b"; fi
  local -a rest=()
  while [[ $# -gt 0 ]]; do
    token="$1"
    shift
    if [[ ${token} == "${create}" ]]; then
      [[ $# -gt 0 ]] || mgit_refuse "${sub} ${create} needs a branch name"
      mgit_owns_branch "$1" ||
        mgit_refuse "${sub} ${create} $1: new branches must be under ${MGIT_NAMESPACE}/ (the session owns only that namespace)"
      shift
      continue
    fi
    [[ ${token} != "--" ]] || {
      rest+=("${token}" "$@")
      break
    }
    rest+=("${token}")
  done
  mgit_walk_args "${sub}" "${sub}" ${rest[@]+"${rest[@]}"}
}

# Simple names only: a remote, a branch or a tag. No URLs, paths, refspecs
# (`+`, `:`, `*`) or anything that starts with a dash.
mgit_is_simple_name() {
  [[ $1 =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ && $1 != *..* ]]
}

mgit_check_subcommand() {
  local sub="$1" verb token
  shift
  case "${MGIT_CLASS}" in
  read)
    for token in "$@"; do
      case "${token}" in
      -- | --end-of-options) break ;;
      -?*) mgit_check_read_flag "${sub}" "${token}" ;;
      *) ;;
      esac
    done
    ;;
  write)
    case "${sub}" in
    switch | checkout) mgit_check_create "${sub}" "$@" ;;
    *) mgit_walk_args "${sub}" "${sub}" "$@" ;;
    esac
    ;;
  branch | tag)
    # Listing only. Creating, deleting, moving or retargeting a branch or
    # tag, and upstream changes (config writes), are refused: the agent owns
    # only its assigned branch, and it changes that one by committing.
    mgit_walk_args "${sub}" "${sub}" "$@"
    if [[ ${#MGIT_POSITIONALS[@]} -gt 0 ]]; then
      case " $* " in
      *" -l "* | *" --list "*) ;;
      *) mgit_refuse "${sub} ${MGIT_POSITIONALS[0]}: only listing is allowed (use switch -c ${MGIT_NAMESPACE}/<name> for a new branch)" ;;
      esac
    fi
    ;;
  config)
    # git picks the verb syntax only when the first argument is a verb.
    case "${1:-}" in
    -* | get | list) ;;
    *.*) ;;
    *) mgit_refuse "config ${1:-}: only reading is allowed" ;;
    esac
    mgit_walk_args config config "$@"
    local action=""
    for token in "$@"; do
      case "${token}" in
      --get | --get-all | --get-regexp | --get-urlmatch | -l | --list) action="${token}" ;;
      *) ;;
      esac
    done
    if [[ -z ${action} ]]; then
      # The newer verb syntax: `git config get <name>` and `git config list`.
      case "${MGIT_POSITIONALS[0]:-}" in
      get | list) action="${MGIT_POSITIONALS[0]}" ;;
      *) ;;
      esac
    fi
    # The old syntax with one name and no value reads it: `git config user.name`.
    if [[ -z ${action} && $# -eq 1 && $1 == *.* ]]; then
      action="get"
    fi
    [[ -n ${action} ]] || mgit_refuse "config: only --get, --get-all, --get-regexp, --list, get and list are allowed"
    ;;
  worktree)
    verb="${1:-}"
    [[ $# -gt 0 ]] && shift
    case "${verb}" in
    list)
      mgit_walk_args worktree-list "worktree list" "$@"
      [[ ${#MGIT_POSITIONALS[@]} -eq 0 ]] || mgit_refuse "worktree list takes no arguments"
      ;;
    # The launcher creates worktrees before a session starts.
    *) mgit_refuse "worktree ${verb}: only list is allowed (the launcher creates worktrees)" ;;
    esac
    ;;
  stash)
    # A bare `git stash`, or one that starts with a flag, is `stash push`.
    verb="${1:-push}"
    if [[ ${verb} == -* ]]; then
      verb=push
    elif [[ $# -gt 0 ]]; then
      shift
    fi
    case "${verb}" in
    apply)
      mgit_walk_args stash-apply "stash apply" "$@"
      [[ ${#MGIT_POSITIONALS[@]} -le 1 ]] || mgit_refuse "stash apply takes one stash"
      ;;
    show) mgit_walk_args stash-show "stash show" "$@" ;;
    list) mgit_walk_args stash-list "stash list" "$@" ;;
    # refs/stash is shared by every checkout: push would add to the user's
    # stash list, and pop, drop and clear could throw away their stashes.
    *) mgit_refuse "stash ${verb}: only apply, show and list are allowed (refs/stash is shared)" ;;
    esac
    ;;
  bisect)
    verb="${1:-}"
    case "${verb}" in
    start | bad | good | new | old | skip | reset | log | terms)
      shift
      for token in "$@"; do
        [[ ${token} != -* ]] || mgit_refuse "bisect ${verb} ${token}"
      done
      ;;
    # run executes a command; replay reads a script; visualize starts
    # a viewer.
    *) mgit_refuse "bisect ${verb}: run, replay and visualize aren't allowed" ;;
    esac
    ;;
  remote)
    if [[ ${1:-} == "get-url" ]]; then
      shift
      mgit_walk_args remote-get-url "remote get-url" "$@"
      [[ ${#MGIT_POSITIONALS[@]} -eq 1 ]] || mgit_refuse "remote get-url takes one remote"
    else
      mgit_walk_args remote remote "$@"
      [[ ${#MGIT_POSITIONALS[@]} -eq 0 ]] || mgit_refuse "remote: only listing and get-url are allowed"
    fi
    ;;
  reflog)
    verb="${1:-show}"
    case "${verb}" in
    expire | delete | drop) mgit_refuse "reflog ${verb}" ;;
    *) ;;
    esac
    for token in "$@"; do
      case "${token}" in
      -- | --end-of-options) break ;;
      -?*) mgit_check_read_flag reflog "${token}" ;;
      *) ;;
      esac
    done
    ;;
  fetch | pull | push)
    mgit_walk_args "${sub}" "${sub}" "$@"
    for token in ${MGIT_POSITIONALS[@]+"${MGIT_POSITIONALS[@]}"}; do
      mgit_is_simple_name "${token}" || mgit_refuse "${sub} ${token}: only a remote name and branch names"
    done
    if [[ ${#MGIT_POSITIONALS[@]} -gt 0 && ${MGIT_POSITIONALS[0]} == */* ]]; then
      mgit_refuse "${sub} ${MGIT_POSITIONALS[0]}: the first argument must be a remote name"
    fi
    # push: only the session's own branches, under their own names.
    if [[ ${sub} == "push" && ${#MGIT_POSITIONALS[@]} -gt 1 ]]; then
      for token in "${MGIT_POSITIONALS[@]:1}"; do
        mgit_owns_branch "${token}" || mgit_refuse "push ${token}: the agent may push only branches under ${MGIT_NAMESPACE}/"
      done
    fi
    ;;
  *) ;;
  esac
}

# Checks the agent's git arguments. Sets MGIT_SUB, MGIT_CLASS
# and MGIT_ARGS, or refuses.
mgit_check() {
  [[ $# -gt 0 ]] || mgit_refuse "no subcommand"
  # No global options at all, not even -C or --no-pager. nono's push
  # approval matches the first argument, so `git -C . push` must never
  # reach push. The helper adds --no-pager itself.
  case "$1" in
  -*) mgit_refuse "global option $1 (put the subcommand first; run git from the folder instead of -C)" ;;
  *) ;;
  esac
  MGIT_SUB="$1"
  shift
  MGIT_CLASS="$(mgit_class "${MGIT_SUB}")" || mgit_refuse "subcommand ${MGIT_SUB} isn't on the allow list"
  MGIT_ARGS=("$@")
  mgit_check_subcommand "${MGIT_SUB}" "$@"
}

# Read-only subcommands may run from another checkout of the same
# repository (worktrunk lists every checkout). Prints that checkout's root and
# git dir, from the common dir's own records, or fails.
mgit_find_checkout() {
  local dir="$1" entry target root
  root="$(mgit_dirname "${MGIT_COMMON}")"
  local common_base
  common_base="$(mgit_basename "${MGIT_COMMON}")"
  if [[ ${common_base} == ".git" ]] && mgit_is_within "${dir}" "${root}"; then
    # Inside the main checkout, unless inside a worktree nested there.
    local nested=""
    for entry in "${MGIT_COMMON}"/worktrees/*; do
      [[ -d ${entry} ]] || continue
      target="$(mgit_read_pointer "${entry}/gitdir" '')" || continue
      target="$(mgit_dirname "${target}")"
      if mgit_is_within "${dir}" "${target}"; then
        nested="${target}|${entry}"
      fi
    done
    if [[ -n ${nested} ]]; then
      printf '%s\n' "${nested}"
    else
      printf '%s|%s\n' "${root}" "${MGIT_COMMON}"
    fi
    return 0
  fi
  for entry in "${MGIT_COMMON}"/worktrees/*; do
    [[ -d ${entry} ]] || continue
    target="$(mgit_read_pointer "${entry}/gitdir" '')" || continue
    target="$(mgit_dirname "${target}")"
    if mgit_is_within "${dir}" "${target}"; then
      printf '%s|%s\n' "${target}" "${entry}"
      return 0
    fi
  done
  return 1
}

# Config keys that make git run a program. Git prints names with the
# section and key lowercased (subsections keep their case). Hooks aren't
# here: the forced hook.<event>.enabled=false settings turn them off.
mgit_is_exec_key() {
  case "$1" in
  filter.*.clean | filter.*.smudge | filter.*.process) return 0 ;;
  diff.external | diff.*.command | diff.*.textconv) return 0 ;;
  merge.*.driver) return 0 ;;
  credential.helper | credential.*.helper) return 0 ;;
  core.sshcommand | core.gitproxy | core.askpass | core.alternaterefscommand) return 0 ;;
  gpg.program | gpg.*.program) return 0 ;;
  remote.*.uploadpack | remote.*.receivepack | remote.*.vcs) return 0 ;;
  url.*.insteadof | url.*.pushinsteadof) return 0 ;;
  trace2.*) return 0 ;;
  *) return 1 ;;
  esac
}

# Lists every key in the config git will load (the pinned global file, the
# repository's and the worktree's, with includes) and refuses to run if any
# of them could run a program. Tracked files the agent writes, such as
# .gitattributes, can only pick drivers that config defines, so with none
# defined they can't make git run anything.
mgit_verify_config() {
  local names name
  names="$("${MGIT_REAL_GIT}" config --list --name-only --includes)" ||
    mgit_refuse "can't read the repository's git config"
  local old_ifs="${IFS}"
  IFS=$'\n'
  for name in ${names}; do
    if mgit_is_exec_key "${name}"; then
      IFS="${old_ifs}"
      mgit_refuse "git config sets ${name}, which runs a program; mediated git won't load it"
    fi
  done
  IFS="${old_ifs}"
}

mgit_main() {
  [[ $# -ge 4 && $1 == "--mgit-config" && $3 == "--mgit-mode" ]] ||
    mgit_die "nono must pass --mgit-config <file> --mgit-mode <mode> first (argv_prepend)"
  mgit_load_config "$2"
  MGIT_MODE="$4"
  shift 4

  mgit_check_pointer

  local cwd run_dir work_tree git_dir found sandbox
  cwd="$(pwd -P)"
  mgit_check "$@"

  # nono picked the sandbox from the subcommand. If it disagrees with this
  # script's list, the profile and the helper have drifted apart.
  sandbox="$(mgit_sandbox_for "${MGIT_SUB}")"
  [[ ${sandbox} == "${MGIT_MODE}" ]] ||
    mgit_refuse "${MGIT_SUB} belongs in the ${sandbox} sandbox, but nono ran it in ${MGIT_MODE}"

  run_dir="${cwd}"

  if mgit_is_within "${run_dir}" "${MGIT_WORKTREE}"; then
    work_tree="${MGIT_WORKTREE}"
    git_dir="${MGIT_GITDIR}"
  else
    [[ ${sandbox} == "inspect" ]] ||
      mgit_refuse "${MGIT_SUB} only runs inside ${MGIT_WORKTREE} (from ${run_dir})"
    found="$(mgit_find_checkout "${run_dir}")" ||
      mgit_refuse "${run_dir} isn't a checkout of this repository"
    work_tree="${found%%|*}"
    git_dir="${found#*|}"
  fi

  # Keep the few locale variables worth passing on, then clear the whole
  # environment with builtins: there's no env(1) in the command sandbox.
  local -a keep=()
  local var
  for var in LANG LC_ALL LC_CTYPE LC_MESSAGES TERM TZ; do
    if [[ -n ${!var:-} && ${!var} =~ ^[A-Za-z0-9._:/@+-]+$ ]]; then
      keep+=("${var}=${!var}")
    fi
  done
  for var in $(compgen -e); do
    unset -v "${var}" 2>/dev/null || mgit_die "can't clear ${var} from the environment"
  done

  local -a env_vars
  env_vars=(
    "HOME=${MGIT_HOME}"
    "XDG_CONFIG_HOME=${MGIT_HOME}/.config"
    "PATH=${MGIT_PATH}"
    "GIT_DIR=${git_dir}"
    "GIT_WORK_TREE=${work_tree}"
    "GIT_CONFIG_NOSYSTEM=1"
    "GIT_CONFIG_GLOBAL=${MGIT_GLOBAL_CONFIG}"
    "GIT_ATTR_NOSYSTEM=1"
    "GIT_TERMINAL_PROMPT=0"
    "GIT_EDITOR=:"
    "GIT_SEQUENCE_EDITOR=:"
    "GIT_PAGER=cat"
    "PAGER=cat"
  )
  if [[ ${sandbox} == "inspect" ]]; then
    # The inspection sandbox can't write the repository, so git mustn't try
    # to refresh the index, and its only writable folder is a private TMPDIR.
    env_vars+=("GIT_OPTIONAL_LOCKS=0" "TMPDIR=${MGIT_INSPECT_TMP}")
  fi
  env_vars+=(${keep[@]+"${keep[@]}"})
  local pair
  for pair in "${env_vars[@]}"; do
    export "${pair?}"
  done

  # Command-line -c settings beat every config file, so a hooksPath or
  # fsmonitor in repository or user config can't take effect here. The
  # agent can't add its own -c (mgit_check refuses it), so these are the
  # only ones.
  local -a forced
  forced=(
    -c core.hooksPath=/dev/null
    -c core.fsmonitor=false
    -c core.pager=cat
    -c core.editor=:
    -c sequence.editor=:
    -c commit.gpgSign=false
    -c tag.gpgSign=false
    -c rebase.updateRefs=false
    # New branches get no upstream: that would be a config write.
    -c branch.autoSetupMerge=false
    -c branch.autoSetupRebase=never
    -c rebase.autoSquash=false
    -c submodule.recurse=false
    -c fetch.recurseSubmodules=false
    -c protocol.allow=never
    -c protocol.https.allow=always
    -c protocol.ssh.allow=always
    -c protocol.file.allow=always
    -c credential.helper=
    -c maintenance.auto=false
    -c gc.auto=0
    -c gc.autoDetach=false
    -c fetch.writeCommitGraph=false
    -c log.showSignature=false
    -c safe.bareRepository=explicit
  )
  # Config-based hooks (hook.<name>.command, git 2.54+) don't live in the
  # hooks folder. hook.<event>.enabled=false turns off every hook for an
  # event, configured or not.
  local event
  for event in ${MGIT_HOOK_EVENTS}; do
    forced+=(-c "hook.${event}.enabled=false")
  done

  cd -P -- "${run_dir}"
  mgit_verify_config
  exec "${MGIT_REAL_GIT}" --no-pager "${forced[@]}" \
    "${MGIT_SUB}" ${MGIT_ARGS[@]+"${MGIT_ARGS[@]}"}
}

if [[ ${BASH_SOURCE[0]} == "${0}" ]]; then
  mgit_main "$@"
fi
