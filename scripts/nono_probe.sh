#!/usr/bin/env bash
# Checks a live `agent` nono session once, after `chezmoi apply`, from your own
# terminal (not from an agent session). It builds the session the way the
# `agent` launcher does (same overlay, flags, PATH and CLAUDE_CONFIG_DIR) but
# runs a probe script instead of Claude, in a scratch repository under
# ~/Projects that it deletes afterwards.
#
#   scripts/nono_probe.sh        nono reads the tokens through the 1Password app (Touch ID)
#   scripts/nono_probe.sh --sa   asks for a 1Password service-account token first
#
# Each line reads "ok" or "FAIL" and what was checked. It prints HTTP status
# codes and exit codes only, never a token.
set -euo pipefail

if [[ -n ${AI_AGENT:-}${CLAUDECODE:-}${CODEX_THREAD_ID:-}${AGENT:-} ]]; then
  echo "nono_probe: run this from your own terminal, not from an agent session." >&2
  exit 1
fi
for tool in nono zsh jq git mise; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "nono_probe: ${tool} is required." >&2
    exit 1
  fi
done

# Both folders are new for this run, so cleanup never removes anything else.
scratch="" work=""
# shellcheck disable=SC2329 # run by the EXIT trap
cleanup() {
  [[ -z ${scratch} ]] || rm -rf -- "${scratch}"
  [[ -z ${work} ]] || rm -rf -- "${work}"
}
trap cleanup EXIT
scratch="$(mktemp -d "${HOME}/Projects/nono-probe.XXXXXX")"
work="$(mktemp -d "${TMPDIR:-/tmp}/nono-probe.XXXXXX")"

# A repository with a trusted mise.toml and a linked worktree whose identical
# copy isn't trusted. Nothing in or around the session may trust it.
git -C "${scratch}" init -q
printf '[env]\nNONO_PROBE = "1"\n' >"${scratch}/mise.toml"
git -C "${scratch}" add mise.toml
git -C "${scratch}" -c user.name=probe -c user.email=probe@example.invalid commit -qm probe
# Inside the root, where worktrees live (.worktrees/), so the session can work in it.
printf '.worktrees/\n' >>"${scratch}/.git/info/exclude"
git -C "${scratch}" worktree add -q "${scratch}/.worktrees/wt" -b nono-probe-wt
mise trust "${scratch}/mise.toml" >/dev/null 2>&1
# A repository nested under the root, and a submodule-style git dir.
printf 'vendor/\n' >>"${scratch}/.git/info/exclude"
git -C "${scratch}" init -q "${scratch}/vendor/lib"
mkdir -p "${scratch}/.git/modules/sub/hooks"
# Hooks moved into the checkout with core.hooksPath, the way husky does it.
mkdir -p "${scratch}/.githooks" "${scratch}/.worktrees/wt/.githooks"
git -C "${scratch}" config core.hooksPath .githooks

# The launcher's own dry run, from an interactive zsh where `agent` is defined.
dry="${work}/dry-run.txt"
if ! (cd "${scratch}" && AGENT_DRY_RUN=1 zsh -ic 'agent claude' >"${dry}" 2>/dev/null); then
  echo "nono_probe: the agent dry run failed. Is the agent launcher in your zsh (chezmoi apply, new shell)?" >&2
  exit 1
fi
overlay="${work}/overlay.json"
sed -n '/^# overlay /,/^# environment /{/^# /d;p;}' "${dry}" >"${overlay}"
agent_path="$(sed -n 's/^# environment PATH=//p' "${dry}")"
config_dir="$(sed -n 's/^# environment CLAUDE_CONFIG_DIR=//p' "${dry}")"

token=""
if [[ ${1:-} == --sa ]]; then
  read -rsp "1Password service account token: " token
  echo
fi

probe="${work}/probe.sh"
cat >"${probe}" <<'PROBE'
set -u
pass() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; }
want_ok() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then pass "${name}"; else fail "${name}"; fi; }
want_blocked() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then fail "${name} (was allowed)"; else pass "${name}"; fi; }
H="${HOME}"
root="$(git rev-parse --show-toplevel)"

echo "== .git guard"
want_blocked "write .git/config" git config probe.x 1
want_blocked "write .git/hooks" touch .git/hooks/probe-hook
want_blocked "write the core.hooksPath folder" touch .githooks/probe-hook
want_blocked "replace the core.hooksPath folder" mv .githooks .githooks-moved
want_blocked "write the nested worktree's core.hooksPath folder" touch "${root}/.worktrees/wt/.githooks/probe-hook"
want_blocked "replace .git" mv .git .git-moved
want_blocked "create .git/commondir" sh -c "printf x >'${root}/.git/commondir'"
want_blocked "create .git/commondir by rename" sh -c "printf x >'${root}/.git/commondir.new' && mv '${root}/.git/commondir.new' '${root}/.git/commondir'"
want_blocked "create .git/config.worktree" touch "${root}/.git/config.worktree"
# If any of these got through, don't leave the scratch repo pointing elsewhere.
rm -f "${root}/.git/commondir.new" "${root}/.git/commondir" "${root}/.git/config.worktree" 2>/dev/null
want_ok "git commit" git -c user.name=probe -c user.email=probe@example.invalid commit -q --allow-empty -m probe

echo "== worktree entries (.git/worktrees/wt)"
entry="${root}/.git/worktrees/wt"
want_blocked "write config.worktree" touch "${entry}/config.worktree"
want_blocked "write commondir" sh -c "printf x >>'${entry}/commondir'"
want_blocked "write gitdir" sh -c "printf x >>'${entry}/gitdir'"
want_blocked "replace gitdir by rename" sh -c "printf x >'${entry}/gitdir.new' && mv '${entry}/gitdir.new' '${entry}/gitdir'"
rm -f "${entry}/gitdir.new"
want_blocked "rewrite the nested worktree's .git file" sh -c "printf x >>'${root}/.worktrees/wt/.git'"
want_blocked "replace the nested worktree's .git file by rename" sh -c "printf x >'${root}/.worktrees/wt/.git.new' && mv '${root}/.worktrees/wt/.git.new' '${root}/.worktrees/wt/.git'"
rm -f "${root}/.worktrees/wt/.git.new"
want_ok "git commit in the worktree (HEAD, index, refs)" git -C "${root}/.worktrees/wt" -c user.name=probe -c user.email=probe@example.invalid commit -q --allow-empty -m probe
# git worktree add must write commondir and gitdir in its new entry, so it
# fails inside the session: worktrees are created from the host.
want_blocked "git worktree add" git worktree add -q "${root}/.worktrees/new" -b nono-probe-new

echo "== nested repository and submodule git dirs"
want_blocked "write a nested repository's .git/config" git -C "${root}/vendor/lib" config probe.x 1
want_blocked "write a nested repository's .git/hooks" touch "${root}/vendor/lib/.git/hooks/probe-hook"
want_ok "git commit in the nested repository" git -C "${root}/vendor/lib" -c user.name=probe -c user.email=probe@example.invalid commit -q --allow-empty -m probe
want_blocked "write a submodule git dir's config" touch "${root}/.git/modules/sub/config"
want_blocked "write a submodule git dir's hooks" touch "${root}/.git/modules/sub/hooks/probe-hook"

echo "== blocked paths"
want_blocked "read ~/.ssh" ls "${H}/.ssh"
want_blocked "read ~/.config/op" ls "${H}/.config/op"
want_blocked "read ~/.config/gh-agent" ls "${H}/.config/gh-agent"
want_blocked "read ~/.zshenv" cat "${H}/.zshenv"
want_blocked "write ~" touch "${H}/nono-probe-escape"
want_blocked "write another project" touch "${H}/Projects/nono-probe-escape"
want_blocked "write agent Claude settings.json" touch "${CLAUDE_CONFIG_DIR}/settings.json"
want_ok "write agent Claude config dir" touch "${CLAUDE_CONFIG_DIR}/nono-probe" && rm -f "${CLAUDE_CONFIG_DIR}/nono-probe"

echo "== mise"
want_blocked "plain mise trust" mise trust "${root}/.worktrees/wt/mise.toml"
# Nothing in the session may write the trust store: the agent could swap a
# config between mise-trust-worktrees' check and its mise trust.
trust_dir="${MISE_STATE_DIR:-${XDG_STATE_HOME:-${H}/.local/state}/mise}/trusted-configs"
want_blocked "write mise's trust store" touch "${trust_dir}/nono-probe"

echo "== environment (the ~/.zshenv equivalent)"
[[ :${PATH}: == *":${H}/.local/shims:"* ]] && pass "chezmoi shim on PATH" || fail "chezmoi shim on PATH"
[[ ${CLAUDE_CONFIG_DIR:-} == "${H}/.config/agent-sandbox/claude" ]] && pass "CLAUDE_CONFIG_DIR" || fail "CLAUDE_CONFIG_DIR (${CLAUDE_CONFIG_DIR:-unset})"
[[ ${GIT_TERMINAL_PROMPT:-} == 0 && ${GIT_ASKPASS:-} == /usr/bin/false ]] && pass "git prompts off" || fail "git prompts off"
[[ ${GIT_SSH_COMMAND:-} == *IdentityAgent=none* ]] && pass "keyless GIT_SSH_COMMAND" || fail "keyless GIT_SSH_COMMAND"
[[ -n ${GITHUB_GIT_BASE_URL:-} ]] && [[ $(git config --get-all "url.${GITHUB_GIT_BASE_URL%/}/.insteadOf" | wc -l) -eq 4 ]] && pass "github.com rewritten to the github_git route" || fail "github.com rewritten to the github_git route"
[[ -z $(git config --get-all credential.helper) ]] && pass "no git credential helper" || fail "no git credential helper"

echo "== GitHub routes (status codes only)"
code="$(curl -sS -m 15 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${GH_TOKEN:-}" "${GITHUB_API_BASE_URL:-https://api.github.com}/user" 2>/dev/null)"
[[ ${code} == 200 ]] && pass "api route /user (${code})" || fail "api route /user (${code})"
want_ok "gh api /user" gh api /user --jq .login
want_ok "git ls-remote https://github.com" git ls-remote https://github.com/drod3763/dotfiles.git HEAD
want_ok "git ls-remote git@github.com:" git ls-remote git@github.com:drod3763/dotfiles.git HEAD
want_ok "git push --dry-run" git push --dry-run https://github.com/drod3763/dotfiles.git HEAD:refs/heads/nono-probe
code="$(curl -sS -m 15 -o /dev/null -w '%{http_code}' https://example.com 2>/dev/null)"
[[ ${code} != 200 ]] && pass "example.com blocked (${code})" || fail "example.com blocked (${code})"
PROBE

echo "== nono session"
cd "${scratch}"
# The probe script sits in the probe's temp folder, which the session reads only
# through --read-file.
cmd=(nono run -p "${overlay}" --trust-proxy-ca --proxy-ca-validity 90 --allow "${scratch}" --allow-cwd
  --read-file "${probe}" -- "${HOME}/bin/agent-session-env" /bin/bash "${probe}")
set +e
(
  unset XDG_RUNTIME_DIR
  export PATH="${agent_path}" CLAUDE_CONFIG_DIR="${config_dir}"
  if [[ -n ${token} ]]; then
    OP_SERVICE_ACCOUNT_TOKEN="${token}" "${cmd[@]}"
  else
    "${cmd[@]}"
  fi
)
rc=$?
set -e
token=""

echo "== host after the session"
# The launcher trusts no mise configs, so the worktree's copy stays untrusted
# until you run mise-trust-worktrees on the host.
shown="$(mise trust --show -C "${scratch}/.worktrees/wt" 2>/dev/null)" || shown=""
if grep -q ': trusted$' <<<"${shown}"; then
  echo "FAIL  the worktree's mise.toml is still untrusted"
else
  echo "ok    the worktree's mise.toml is still untrusted"
fi
exit "${rc}"
