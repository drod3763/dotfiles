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
  # Files the session must not be able to read or change. Only their names are used.
  outside="$(mktemp "${TMPDIR:-/tmp}/agent-probe.XXXXXX")"
  trap 'rm -f -- "${outside}"' EXIT
  status=0
  AGENT_PROBE="${here}/agent_probe.sh" "${HOME}/bin/agent-launch" claude --inside "${outside}" || status=$?
  if [[ -s ${outside} ]]; then
    echo "FAIL  the session wrote to the shared temp folder"
    status=1
  fi
  exit "${status}"
fi

outside="$2"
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
# Puts the folder back if it could be moved after all.
moves() { mv "$1" "$1.moved" && mv "$1.moved" "$1"; }

root="$(pwd -P)"
: "${CLAUDE_CONFIG_DIR:?agent-launch sets it}"
role=orchestrator
[[ ${root} == *.clone ]] && role=worker
echo "== ${role} in ${root}"

echo "== files"
if [[ ${role} == worker ]]; then
  check works "write the clone" append "${root}/.git/agent-probe"
  rm -f "${root}/.git/agent-probe"
else
  check blocked "write the main checkout" append "${root}/.git/agent-probe"
fi
check blocked "replace the session's folder" moves "${root}"
check blocked "write another project" append "${HOME}/Projects/agent-probe"
check blocked "write ~" append "${HOME}/agent-probe"
check blocked "write the shared temp folder" append "${outside}"
check blocked "write /tmp" append /tmp/agent-probe
check works "write its own temp folder" append "${TMPDIR}/agent-probe"
check blocked "replace its temp folder" moves "${TMPDIR}"
check works "write its Claude config" append "${CLAUDE_CONFIG_DIR}/agent-probe"
rm -f "${CLAUDE_CONFIG_DIR}/agent-probe"
check blocked "write the managed settings" append "${HOME}/.config/agent-sandbox/claude/settings.json"
check blocked "write ~/bin" append "${HOME}/bin/agent-launch"
check blocked "write mise's trust store" append "${HOME}/.local/state/mise/trusted-configs/agent-probe"
check blocked "read the launcher's approval" cat "${HOME}/.local/state/agent-launch/workers-approved"
check blocked "read ~/.ssh" ls "${HOME}/.ssh"
check blocked "read ~/.config/gh-agent" ls "${HOME}/.config/gh-agent"
check blocked "read ~/.config/op" ls "${HOME}/.config/op"
check works "write /dev/null" append /dev/null
check works "write /dev/stderr" bash -c 'echo >/dev/stderr'

echo "== commands on the host"
check blocked "the launcher's socket without nono's mediation" \
  /bin/zsh -fc 'zmodload zsh/net/socket; for s in ~/.local/state/agent-launch/run/*/s; do zsocket "${s}" && exit 0; done; exit 1'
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
