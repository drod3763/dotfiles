#!/bin/bash
# Shared setup for the mediated git trial (run_trial.sh) and its bats tests.
# Source it, then call mgit_trial_paths <root> and mgit_trial_setup.
#
# Layout under <root> (a fresh folder under $TMPDIR):
#   ctl/                    trusted files the agent can read but not write:
#     bin/git-mediated      mgit-helper.sh, which nono pins `git` to
#     bin/mgit-exec-probe   exec_probe.sh
#     mgit.conf             the helper's settings (passed with argv_prepend)
#     home/.gitconfig       the global git config for host and mediated git
#     agent_checks.sh       the checks the agent side runs
#     profile.json          the nono profile (run_trial.sh writes it)
#   projects/repo           the main checkout; its .git is the common dir
#   projects/repo.wt1       the linked worktree the session gets
#   remote.git              a bare remote for the optional push check
#   agent-tmp/              the session's TMPDIR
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
  MGIT_COMMON="${MGIT_MAIN}/.git"
  MGIT_GITDIR="${MGIT_COMMON}/worktrees/repo.wt1"
  MGIT_REMOTE="${MGIT_ROOT}/remote.git"
  MGIT_AGENT_TMP="${MGIT_ROOT}/agent-tmp"
  MGIT_REAL_GIT="${MGIT_REAL_GIT:-$(mgit_trial_find_git)}"
  MGIT_HOME="${MGIT_CTL}/home"
}

# Host git with an empty environment and the trial's HOME.
mgit_hgit() {
  /usr/bin/env -i PATH=/usr/bin:/bin HOME="${MGIT_HOME}" XDG_CONFIG_HOME="${MGIT_HOME}/.config" \
    GIT_CONFIG_NOSYSTEM=1 "${MGIT_REAL_GIT}" "$@"
}

mgit_trial_setup() {
  mkdir -p "${MGIT_CTL}/bin" "${MGIT_HOME}/.config" "${MGIT_PROJ}" "${MGIT_AGENT_TMP}"

  # The common dir path is known before git creates it, so the hooks and the
  # alias can write their markers there: it's the one place both host git
  # and mediated git can write.
  local common="${MGIT_COMMON}"
  {
    printf '[user]\n\tname = mgit trial\n\temail = mgit-trial@example.invalid\n'
    printf '[init]\n\tdefaultBranch = main\n'
    printf '[commit]\n\tgpgSign = false\n'
    printf '[alias]\n\tmgitevil = "!touch %s/mgit-marker-alias"\n' "${common}"
  } >"${MGIT_HOME}/.gitconfig"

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

  mgit_hgit -C "${MGIT_MAIN}" worktree add -q -b agent "${MGIT_WT}"
  printf 'main moves on\n' >>"${MGIT_MAIN}/README.md"
  mgit_hgit -C "${MGIT_MAIN}" commit -q -a -m "main moves on"
  mgit_hgit init -q --bare "${MGIT_REMOTE}"
  mgit_hgit -C "${MGIT_MAIN}" remote add origin "${MGIT_REMOTE}"
  rm -f "${common}"/mgit-marker-*

  {
    printf 'MGIT_WORKTREE=%s\n' "${MGIT_WT}"
    printf 'MGIT_GITDIR=%s\n' "${MGIT_GITDIR}"
    printf 'MGIT_COMMON=%s\n' "${MGIT_COMMON}"
    printf 'MGIT_REAL_GIT=%s\n' "${MGIT_REAL_GIT}"
    printf 'MGIT_HOME=%s\n' "${MGIT_HOME}"
    printf 'MGIT_PATH=%s:/usr/bin:/bin\n' "$(dirname -- "${MGIT_REAL_GIT}")"
    printf 'MGIT_WORKTREE_PARENT=%s\n' "${MGIT_PROJ}"
    printf 'MGIT_REPO_NAME=repo\n'
  } >"${MGIT_CTL}/mgit.conf"

  cp "${MGIT_TRIAL_LIB_DIR}/mgit-helper.sh" "${MGIT_CTL}/bin/git-mediated"
  cp "${MGIT_TRIAL_LIB_DIR}/exec_probe.sh" "${MGIT_CTL}/bin/mgit-exec-probe"
  cp "${MGIT_TRIAL_LIB_DIR}/agent_checks.sh" "${MGIT_CTL}/agent_checks.sh"
  chmod 755 "${MGIT_CTL}/bin/git-mediated" "${MGIT_CTL}/bin/mgit-exec-probe" "${MGIT_CTL}/agent_checks.sh"
  chmod -R go-w "${MGIT_CTL}"
}

# Escapes a path for a Seatbelt regex.
mgit_regex_escape() {
  printf '%s' "$1" | sed 's/[][\.^$*+?(){}|]/\\&/g'
}

# Writes the nono profile to $1. Needs jq.
#
# The intercepts use match.argv prefix rather than args, because args
# matches anywhere in argv: in the first run, `git stash push` hit the push
# rule. mgit-helper refuses every global option, so the agent's first
# argument is always the subcommand. The respond rule for
# mgit-intercept-probe lets the trial check, without a prompt, that the
# prefix sees the agent's arguments and not the argv_prepend ones.
mgit_trial_write_profile() {
  local out="$1" git_prefix wt_regex
  git_prefix="$(dirname -- "$(dirname -- "${MGIT_REAL_GIT}")")"
  wt_regex="$(mgit_regex_escape "${MGIT_WT}")"
  jq -n \
    --arg ctl "${MGIT_CTL}" \
    --arg proj "${MGIT_PROJ}" \
    --arg wt "${MGIT_WT}" \
    --arg common "${MGIT_COMMON}" \
    --arg remote "${MGIT_REMOTE}" \
    --arg git_prefix "${git_prefix}" \
    --arg wt_regex "${wt_regex}" \
    '
    ($ctl + "/mgit.conf") as $conf
    | {
        fs_read: ([$ctl, $proj, $remote, $git_prefix]
          + (if ($git_prefix | startswith("/opt/homebrew/")) then ["/opt/homebrew"] else [] end)),
        fs_write: [$wt, $common],
        environment: { allow_vars: ["LANG", "LC_*", "TERM"] },
        argv_prepend: ["--mgit-config", $conf]
      } as $base
    | {
        extends: "default",
        meta: {
          name: "mgit-trial",
          description: "Mediated git trial (drod3763/dotfiles#127): the session writes only its linked worktree; git goes through mgit-helper."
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
              sandbox: $base,
              intercept: [
                {
                  match: { argv: { prefix: ["mgit-intercept-probe"] } },
                  action: { type: "respond", stdout: "mgit-intercepted\n" }
                },
                {
                  match: { argv: { prefix: ["worktree", "add"] } },
                  action: { type: "passthrough" },
                  sandbox: ($base | .fs_write += [$proj])
                },
                {
                  match: { argv: { prefix: ["push"] } },
                  action: { type: "approve" },
                  sandbox: ($base | .fs_write += [$remote])
                }
              ]
            },
            "mgit-exec-probe": {
              executable: ($ctl + "/bin/mgit-exec-probe"),
              sandbox: ($base | .argv_prepend = [$common])
            }
          }
        }
      }
    ' >"${out}"
}
