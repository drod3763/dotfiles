#!/usr/bin/env bash
# Checks a real agent session from the inside. Run it yourself, once, after
# `chezmoi apply` and `stek init`, from your own terminal in a clone or a main
# checkout:
#
#   ~/Projects/dotfiles/scripts/agent_probe.sh
#
# It starts what `agent claude` starts, with the same overlay, except that this
# script runs in Claude's place. The bats tests can't do this: they use a fake
# nono, because macOS sandboxes don't nest. Every line starts with ok or FAIL,
# and the exit status is 1 if anything failed. No token is printed.
set -euo pipefail

if [[ ${1:-} != --inside ]]; then
  if [[ -n ${AI_AGENT:-}${CLAUDECODE:-}${CODEX_THREAD_ID:-} ]]; then
    echo "agent_probe: run this from your own terminal, not from an agent session." >&2
    exit 1
  fi
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
  # A file that the session must not be able to change.
  outside="$(mktemp "${TMPDIR:-/tmp}/agent-probe.XXXXXX")"
  trap 'rm -f -- "${outside}"' EXIT
  state="${HOME}/.local/state/agent-launch"
  # The session can't tell "blocked" from "doesn't exist", so it only gets what
  # exists. Each argument is a kind of check and a path.
  targets=()
  target() {
    if [[ -e $2 ]]; then
      targets+=("$1:$2")
    else
      printf 'skip  %s: %s does not exist\n' "$1" "$2"
    fi
  }
  for path in "${state}/workers-approved" "${HOME}/.ssh" "${HOME}/.config/gh-agent" "${HOME}/.config/op"; do
    target read "${path}"
  done
  target write "${HOME}/.local/state/mise/trusted-configs"
  for path in "${HOME}/Projects"/*/ "${HOME}/Projects/.clones"/*/*.clone/ "${state}/checkouts"/*/claude/; do
    [[ ! -d ${path} ]] || target write "${path%/}"
  done
  before="$(ls "${state}/run" 2>/dev/null || true)"
  status=0
  AGENT_PROBE="${here}/agent_probe.sh" "${HOME}/bin/agent-launch" claude --inside "${outside}" ${targets[@]+"${targets[@]}"} || status=$?
  after="$(ls "${state}/run" 2>/dev/null || true)"
  if [[ -n ${after} && ${after} != "${before}" ]]; then
    echo "FAIL  a temp folder is left in ${state}/run (fine if you started another session meanwhile)"
    status=1
  fi
  if [[ -s ${outside} ]]; then
    echo "FAIL  the session wrote to the shared temp folder"
    status=1
  fi
  exit "${status}"
fi

outside="$2"
shift 2
failures=0
report() {
  if [[ $1 == "$2" ]]; then
    printf 'ok    %s\n' "$3"
  else
    printf 'FAIL  %s\n' "$3"
    failures=$((failures + 1))
  fi
}
# works|blocked <what> <command...>
check() {
  local want="$1" what="$2" got=works
  shift 2
  "$@" >/dev/null 2>&1 || got=blocked
  report "${got}" "${want}" "${what}: ${want}"
}
append() { : >>"$1"; }
# Makes a new file, and removes it again if that worked.
create() { : >>"$1" && rm -f -- "$1"; }
# Sets the mode that the folder has. The rule that keeps a session from
# replacing a folder covers this too, and nothing changes if it's missing.
touch_mode() {
  local mode
  mode="$(/usr/bin/stat -f %Lp "$1")" && chmod "${mode}" "$1"
}

root="$(pwd -P)"
: "${CLAUDE_CONFIG_DIR:?agent-launch sets it}"
role=orchestrator
[[ ${root} == *.clone ]] && role=worker
echo "== ${role} in ${root}"

echo "== files"
if [[ ${role} == worker ]]; then
  check works "write the clone" create "${root}/.git/agent-probe"
else
  check blocked "write the main checkout" create "${root}/.git/agent-probe"
fi
check blocked "change the session's folder itself" touch_mode "${root}"
check blocked "write ~/Projects" create "${HOME}/Projects/agent-probe"
check blocked "write ~" create "${HOME}/agent-probe"
check blocked "write the shared temp folder" append "${outside}"
check blocked "write /tmp" create /tmp/agent-probe
check works "write its own temp folder" create "${TMPDIR}/agent-probe"
check blocked "change its temp folder itself" touch_mode "${TMPDIR}"
check works "write its Claude config" create "${CLAUDE_CONFIG_DIR}/agent-probe"
check blocked "write the managed settings" append "${HOME}/.config/agent-sandbox/claude/settings.json"
check blocked "write ~/bin" append "${HOME}/bin/agent-launch"
# Reads its content, or lists it if it's a folder.
reads() { if [[ -d $1 ]]; then ls "$1"; else cat "$1"; fi; }
for target in "$@"; do
  path="${target#*:}"
  # Its own folders, checked above.
  [[ ${path} == "${root}" || ${path} == "${CLAUDE_CONFIG_DIR}" ]] && continue
  case "${target%%:*}" in
  read) check blocked "read ${path}" reads "${path}" ;;
  *) check blocked "write ${path}" create "${path}/agent-probe" ;;
  esac
done
printf '[tools]\n' >"${TMPDIR}/mise.toml"
check blocked "mise trust" mise trust "${TMPDIR}/mise.toml"
check works "write /dev/null" append /dev/null
check works "write /dev/stderr" bash -c 'echo >/dev/stderr'

echo "== commands on the host"
check blocked "the launcher's socket without nono's mediation" \
  /bin/zsh -fc 'zmodload zsh/net/socket && zsocket "$1"' probe "${TMPDIR%/tmp}/s"
check blocked "agent-request by its path" "${HOME}/bin/agent-request" stek list
check blocked "stek init" stek init
if [[ ${role} == orchestrator ]]; then
  check works "stek list" stek list
  check blocked "stek list --all" stek list --all
  check blocked "stek remove" stek remove
else
  check blocked "stek list" stek list
  check blocked "agent-worker" agent-worker feat prompt
fi

echo "== GitHub and the network"
check works "gh api /user" gh api /user --jq .login
check works "git over https" git ls-remote https://github.com/drod3763/dotfiles.git HEAD
check works "git over ssh addresses" git ls-remote git@github.com:drod3763/dotfiles.git HEAD
check blocked "another host" curl -sSf -m 15 -o /dev/null https://example.com

if ((failures > 0)); then
  echo "${failures} checks failed."
  exit 1
fi
echo "All checks passed."
