#!/bin/bash
# nono session hook (session_hooks.before in the overlay the `agent` launcher
# writes). It runs on the host, outside the sandbox, before the agent starts,
# and trusts the session repository's worktrees whose mise configs are
# byte-identical to ones already trusted in its main checkout. Nothing inside
# the session can write mise's trust store: the agent could rewrite a config
# between the check and the trust, and worktrees are created from the host.
set -euo pipefail

[[ -n ${NONO_WORKDIR:-} && -d ${NONO_WORKDIR} ]] || exit 0
[[ -x "${HOME}/bin/mise-trust-worktrees" ]] || exit 0
# A failure here must not stop the session: the worst case is a mise trust prompt.
"${HOME}/bin/mise-trust-worktrees" "${NONO_WORKDIR}" || true
