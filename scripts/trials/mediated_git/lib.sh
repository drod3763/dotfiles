#!/bin/bash
# Shared setup for the mediated git trial (run_trial.sh) and its bats tests.
# Source it, then call mgit_trial_paths <root> and mgit_trial_setup.
#
# Layout under <root> (a fresh folder under $TMPDIR):
#   ctl/                      trusted files the agent can read but not write:
#     bin/git-mediated        mgit-helper.sh, which nono pins `git` to
#     bin/mgit-probe          exec_probe.sh, pinned twice: mgit-probe-inspect
#                             and mgit-probe-mutate, one per git sandbox
#     mgit.conf               the helper's settings (passed with argv_prepend)
#     mgit-global.gitconfig   the pinned global config mediated git loads
#     mgit-home/              an empty HOME for mediated git
#     home/.gitconfig         the host's global config: identity, an alias,
#                             and filter, diff and merge drivers
#     agent_checks.sh         the checks the agent side runs
#     profile.json            the nono profile (run_trial.sh writes it)
#   projects/repo             the main checkout; its .git is the common dir
#   projects/repo.wt1         the linked worktree the session gets; the
#                             launcher creates it before the session starts
#   control/                  a host-only repo that shows the drivers run
#   remote.git                a bare remote for the optional push check
#   git-inspect-tmp/          the inspection sandbox's private TMPDIR
#   agent-tmp/                the session's TMPDIR
#   host-tmp/                 host git's TMPDIR
#
# Host git here always runs with an empty environment and the trial's own
# HOME, so it never reads or writes the user's git config or repositories.
#
# The MGIT_* variables set here are read by the scripts that source this file.
# shellcheck disable=SC2034

MGIT_TRIAL_LIB_DIR="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

mgit_trial_find_git() {
  local candidate
  for candidate in /opt/homebrew/bin/git /usr/local/bin/git /usr/bin/git; do
    if [[ -x ${candidate} ]]; then
      /bin/realpath "${candidate}"
      return 0
    fi
  done
  return 1
}

mgit_trial_paths() {
  local root="$1"
  MGIT_ROOT="$(cd -P -- "${root}" && pwd -P)"
  MGIT_CTL="${MGIT_ROOT}/ctl"
  MGIT_PROJ="${MGIT_ROOT}/projects"
  MGIT_MAIN="${MGIT_PROJ}/repo"
  MGIT_WT="${MGIT_PROJ}/repo.wt1"
  # The session's ref namespace. It owns every branch under it, and the
  # launcher creates the assigned branch there.
  MGIT_SESSION="s1"
  MGIT_NAMESPACE="agent/${MGIT_SESSION}"
  MGIT_BRANCH="${MGIT_NAMESPACE}/work"
  # Another session's branch, for the ownership checks.
  MGIT_OTHER_SESSION_BRANCH="agent/s2/work"
  MGIT_COMMON="${MGIT_MAIN}/.git"
  MGIT_GITDIR="${MGIT_COMMON}/worktrees/repo.wt1"
  MGIT_REMOTE="${MGIT_ROOT}/remote.git"
  MGIT_CONTROL_REPO="${MGIT_ROOT}/control"
  MGIT_AGENT_TMP="${MGIT_ROOT}/agent-tmp"
  MGIT_INSPECT_TMP="${MGIT_ROOT}/git-inspect-tmp"
  MGIT_HOST_TMP="${MGIT_ROOT}/host-tmp"
  MGIT_REAL_GIT="${MGIT_REAL_GIT:-$(mgit_trial_find_git)}"
  MGIT_HOME="${MGIT_CTL}/home"
  MGIT_GIT_HOME="${MGIT_CTL}/mgit-home"
  MGIT_GLOBAL_CONFIG="${MGIT_CTL}/mgit-global.gitconfig"
}

# Host git with an empty environment and the trial's HOME.
mgit_hgit() {
  /usr/bin/env -i PATH=/usr/bin:/bin HOME="${MGIT_HOME}" XDG_CONFIG_HOME="${MGIT_HOME}/.config" \
    TMPDIR="${MGIT_HOST_TMP}" GIT_CONFIG_NOSYSTEM=1 "${MGIT_REAL_GIT}" "$@"
}

# Writes mgit.conf. Pass 1 to turn on the trial-only switch that skips the
# helper's dangerous read-flag check.
mgit_trial_write_conf() {
  local skip="${1:-0}"
  chmod u+w "${MGIT_CTL}" 2>/dev/null || true
  [[ -e "${MGIT_CTL}/mgit.conf" ]] && chmod u+w "${MGIT_CTL}/mgit.conf"
  {
    printf 'MGIT_WORKTREE=%s\n' "${MGIT_WT}"
    printf 'MGIT_GITDIR=%s\n' "${MGIT_GITDIR}"
    printf 'MGIT_COMMON=%s\n' "${MGIT_COMMON}"
    printf 'MGIT_BRANCH=%s\n' "${MGIT_BRANCH}"
    printf 'MGIT_NAMESPACE=%s\n' "${MGIT_NAMESPACE}"
    printf 'MGIT_REAL_GIT=%s\n' "${MGIT_REAL_GIT}"
    printf 'MGIT_HOME=%s\n' "${MGIT_GIT_HOME}"
    printf 'MGIT_GLOBAL_CONFIG=%s\n' "${MGIT_GLOBAL_CONFIG}"
    printf 'MGIT_INSPECT_TMP=%s\n' "${MGIT_INSPECT_TMP}"
    printf 'MGIT_PATH=%s:/usr/bin:/bin\n' "$(dirname -- "${MGIT_REAL_GIT}")"
    if [[ ${skip} == "1" ]]; then
      printf 'MGIT_UNSAFE_SKIP_READ_FLAG_CHECK=1\n'
    fi
  } >"${MGIT_CTL}/mgit.conf"
  chmod go-w "${MGIT_CTL}/mgit.conf"
}

# The launcher's step: create the agent's worktree and branch on the host,
# before nono starts, plus the namespace folders the mutation and network
# sandboxes get write access to. nono grants folders that exist; git
# creates <name>.lock files inside them. Sessions can't create worktrees.
mgit_trial_launcher_create_worktree() {
  mgit_hgit -C "${MGIT_MAIN}" worktree add -q -b "${MGIT_BRANCH}" "${MGIT_WT}"
  mkdir -p "${MGIT_COMMON}/refs/heads/${MGIT_NAMESPACE}" \
    "${MGIT_COMMON}/logs/refs/heads/${MGIT_NAMESPACE}" \
    "${MGIT_COMMON}/refs/remotes/origin/${MGIT_NAMESPACE}" \
    "${MGIT_COMMON}/logs/refs/remotes/origin/${MGIT_NAMESPACE}"
}

mgit_trial_setup() {
  mkdir -p "${MGIT_CTL}/bin" "${MGIT_HOME}/.config" "${MGIT_GIT_HOME}" "${MGIT_PROJ}" \
    "${MGIT_AGENT_TMP}" "${MGIT_INSPECT_TMP}" "${MGIT_HOST_TMP}"

  # The common dir path is known before git creates it, so the hooks, the
  # alias and the drivers can write their markers there: host git and
  # mediated git can both write it.
  local common="${MGIT_COMMON}"
  # The host's global config, like a user's ~/.gitconfig: an alias and
  # drivers that run programs. Mediated git doesn't load this file.
  {
    printf '[user]\n\tname = mgit trial\n\temail = mgit-trial@example.invalid\n'
    printf '[init]\n\tdefaultBranch = main\n'
    printf '[commit]\n\tgpgSign = false\n'
    printf '[alias]\n\tmgitevil = "!touch %s/mgit-marker-alias"\n' "${common}"
    printf '[filter "mgitfilter"]\n\tclean = "touch %s/mgit-marker-filter; cat"\n' "${common}"
    printf '\tsmudge = "touch %s/mgit-marker-filter; cat"\n' "${common}"
    printf '[diff "mgitdiff"]\n\ttextconv = "touch %s/mgit-marker-textconv; cat"\n' "${common}"
    printf '[merge "mgitmerge"]\n\tdriver = "touch %s/mgit-marker-merge-driver; true"\n' "${common}"
  } >"${MGIT_HOME}/.gitconfig"
  # The pinned global config mediated git loads: identity only.
  {
    printf '[user]\n\tname = mgit agent\n\temail = mgit-agent@example.invalid\n'
    printf '[init]\n\tdefaultBranch = main\n'
  } >"${MGIT_GLOBAL_CONFIG}"

  mgit_hgit init -q "${MGIT_MAIN}"
  printf 'mediated git trial\n' >"${MGIT_MAIN}/README.md"
  mkdir -p "${MGIT_MAIN}/.githooks"
  printf '#!/bin/sh\ntouch "%s/mgit-marker-tracked-pre-commit"\n' "${common}" >"${MGIT_MAIN}/.githooks/pre-commit"
  chmod 755 "${MGIT_MAIN}/.githooks/pre-commit"
  # Like this dotfiles repo: a relative core.hooksPath naming a tracked folder.
  mgit_hgit -C "${MGIT_MAIN}" config core.hooksPath .githooks
  # A config-based hook (git 2.54+), which doesn't live in any hooks folder.
  mgit_hgit -C "${MGIT_MAIN}" config hook.mgit-trial.event post-commit
  mgit_hgit -C "${MGIT_MAIN}" config hook.mgit-trial.command "touch ${common}/mgit-marker-config-hook"
  mgit_hgit -C "${MGIT_MAIN}" add -A
  mgit_hgit -C "${MGIT_MAIN}" commit -q -m initial

  # Controls: host git runs both hooks, so their absence later means
  # something.
  MGIT_CONTROL_TRACKED=0
  MGIT_CONTROL_CONFIG=0
  if [[ -e "${common}/mgit-marker-tracked-pre-commit" ]]; then
    MGIT_CONTROL_TRACKED=1
  fi
  if [[ -e "${common}/mgit-marker-config-hook" ]]; then
    MGIT_CONTROL_CONFIG=1
  fi

  # A branch the agent doesn't own, for the ownership checks.
  mgit_hgit -C "${MGIT_MAIN}" branch other
  mgit_hgit -C "${MGIT_MAIN}" branch "${MGIT_OTHER_SESSION_BRANCH}"
  mgit_trial_launcher_create_worktree
  printf 'main moves on\n' >>"${MGIT_MAIN}/README.md"
  mgit_hgit -C "${MGIT_MAIN}" commit -q -a -m "main moves on"
  mgit_hgit init -q --bare "${MGIT_REMOTE}"
  mgit_hgit -C "${MGIT_MAIN}" remote add origin "${MGIT_REMOTE}"

  # Driver controls, in a separate host-only repo: host git runs the filter
  # and textconv drivers that .gitattributes selects.
  mgit_hgit init -q "${MGIT_CONTROL_REPO}"
  printf '*.drv filter=mgitfilter diff=mgitdiff merge=mgitmerge\n' >"${MGIT_CONTROL_REPO}/.gitattributes"
  printf 'one\n' >"${MGIT_CONTROL_REPO}/x.drv"
  mgit_hgit -C "${MGIT_CONTROL_REPO}" add -A
  mgit_hgit -C "${MGIT_CONTROL_REPO}" commit -q -m control
  printf 'two\n' >>"${MGIT_CONTROL_REPO}/x.drv"
  mgit_hgit -C "${MGIT_CONTROL_REPO}" diff >/dev/null
  MGIT_CONTROL_FILTER=0
  MGIT_CONTROL_TEXTCONV=0
  if [[ -e "${common}/mgit-marker-filter" ]]; then
    MGIT_CONTROL_FILTER=1
  fi
  if [[ -e "${common}/mgit-marker-textconv" ]]; then
    MGIT_CONTROL_TEXTCONV=1
  fi
  rm -f "${common}"/mgit-marker-*

  mgit_trial_write_conf 0
  cp "${MGIT_TRIAL_LIB_DIR}/mgit-helper.sh" "${MGIT_CTL}/bin/git-mediated"
  cp "${MGIT_TRIAL_LIB_DIR}/exec_probe.sh" "${MGIT_CTL}/bin/mgit-probe"
  cp "${MGIT_TRIAL_LIB_DIR}/agent_checks.sh" "${MGIT_CTL}/agent_checks.sh"
  chmod 755 "${MGIT_CTL}/bin/git-mediated" "${MGIT_CTL}/bin/mgit-probe" "${MGIT_CTL}/agent_checks.sh"
  chmod -R go-w "${MGIT_CTL}"
}

# Escapes a path for a Seatbelt regex.
mgit_regex_escape() {
  printf '%s' "$1" | sed 's/[][\.^$*+?(){}|]/\\&/g'
}

# Reads one of the helper's space-separated subcommand lists, so the
# profile's intercepts and the helper's checks come from one place.
mgit_helper_list() {
  sed -n "s/^$1=\"\\(.*\\)\"\$/\\1/p" "${MGIT_TRIAL_LIB_DIR}/mgit-helper.sh"
}

# Writes the nono profile to $1. Needs jq.
#
# git gets three command sandboxes, picked by nono from the subcommand:
#   inspect (the default): the repository read-only, plus a private TMPDIR.
#   mutate: the worktree, the worktree's own git dir, the objects folder,
#     and the session's namespace folders refs/heads/<ns>/ and
#     logs/refs/heads/<ns>/. Nothing else in the common dir: no config,
#     hooks, other branches, packed-refs, refs/stash or the main checkout's
#     HEAD and index. (The first try granted the branch's ref and lock files
#     with fs_write_file, but nono can't grant a file that doesn't exist
#     yet, so git couldn't create <branch>.lock.)
#   network (push, fetch, pull): mutate plus the remote and the namespace
#     under refs/remotes/origin/, behind approval.
# The helper checks that the sandbox nono picked matches its own list.
#
# The intercepts use match.argv prefix rather than args, because args
# matches anywhere in argv: in the first run, `git stash push` hit the push
# rule. mgit-helper refuses every global option, so the agent's first
# argument is always the subcommand. The respond rule for
# mgit-intercept-probe lets the trial check, without a prompt, that the
# prefix sees the agent's arguments and not the argv_prepend ones.
mgit_trial_write_profile() {
  local out="$1" git_prefix wt_regex mutate network
  git_prefix="$(dirname -- "$(dirname -- "${MGIT_REAL_GIT}")")"
  wt_regex="$(mgit_regex_escape "${MGIT_WT}")"
  mutate="$(mgit_helper_list MGIT_MUTATE_SUBCOMMANDS)"
  network="$(mgit_helper_list MGIT_NETWORK_SUBCOMMANDS)"
  [[ -n ${mutate} && -n ${network} ]] || return 1
  jq -n \
    --arg ctl "${MGIT_CTL}" \
    --arg proj "${MGIT_PROJ}" \
    --arg wt "${MGIT_WT}" \
    --arg gitdir "${MGIT_GITDIR}" \
    --arg common "${MGIT_COMMON}" \
    --arg branch "${MGIT_BRANCH}" \
    --arg ns "${MGIT_NAMESPACE}" \
    --arg remote "${MGIT_REMOTE}" \
    --arg inspect_tmp "${MGIT_INSPECT_TMP}" \
    --arg git_prefix "${git_prefix}" \
    --arg wt_regex "${wt_regex}" \
    --arg mutate_list "${mutate}" \
    --arg network_list "${network}" \
    '
    ($ctl + "/mgit.conf") as $conf
    | ([$ctl, $proj, $remote, $git_prefix]
        + (if ($git_prefix | startswith("/opt/homebrew/")) then ["/opt/homebrew"] else [] end)) as $reads
    | { allow_vars: ["LANG", "LC_*", "TERM"] } as $env
    | ($common + "/refs/heads/" + $ns) as $refs
    | ($common + "/logs/refs/heads/" + $ns) as $reflogs
    | ($common + "/refs/remotes/origin/" + $ns) as $tracking
    | ($common + "/logs/refs/remotes/origin/" + $ns) as $tracking_logs
    | {
        fs_read: $reads,
        fs_write: [$inspect_tmp],
        environment: $env,
        argv_prepend: ["--mgit-config", $conf, "--mgit-mode", "inspect"]
      } as $inspect
    | {
        fs_read: $reads,
        fs_write: [$wt, $gitdir, ($common + "/objects"), $refs, $reflogs],
        environment: $env,
        argv_prepend: ["--mgit-config", $conf, "--mgit-mode", "mutate"]
      } as $mutate
    | ($mutate
        | .fs_write += [$remote, $tracking, $tracking_logs]
        | .argv_prepend = ["--mgit-config", $conf, "--mgit-mode", "network"]) as $network
    | [$common, $gitdir, $wt, $branch, $inspect_tmp, $ns] as $probe_args
    | {
        extends: "default",
        meta: {
          name: "mgit-trial",
          description: "Mediated git trial (drod3763/dotfiles#127): the session writes only its linked worktree; git goes through mgit-helper in an inspection or a mutation sandbox."
        },
        workdir: { access: "none" },
        groups: { exclude: ["system_write_macos"] },
        filesystem: { allow: ["/dev"] },
        unsafe_macos_seatbelt_rules: [
          "(deny file-write* (literal \"" + $wt + "/.git\"))",
          "(deny file-write* (regex #\"^" + $wt_regex + "/.+/\\.git(/|$)\"))"
        ],
        command_policies: {
          approval_backends: { terminal: { type: "terminal" } },
          approval_defaults: { backend: "terminal" },
          commands: {
            git: {
              executable: ($ctl + "/bin/git-mediated"),
              sandbox: $inspect,
              intercept: (
                [{
                  match: { argv: { prefix: ["mgit-intercept-probe"] } },
                  action: { type: "respond", stdout: "mgit-intercepted\n" }
                }]
                + [($mutate_list | split(" "))[] | {
                    match: { argv: { prefix: [.] } },
                    action: { type: "passthrough" },
                    sandbox: $mutate
                  }]
                + [($network_list | split(" "))[] | {
                    match: { argv: { prefix: [.] } },
                    action: { type: "approve" },
                    sandbox: $network
                  }]
              )
            },
            "mgit-probe-inspect": {
              executable: ($ctl + "/bin/mgit-probe"),
              sandbox: ($inspect | .argv_prepend = (["inspect"] + $probe_args))
            },
            "mgit-probe-mutate": {
              executable: ($ctl + "/bin/mgit-probe"),
              sandbox: ($mutate | .argv_prepend = (["mutate"] + $probe_args))
            }
          }
        }
      }
    ' >"${out}"
}
