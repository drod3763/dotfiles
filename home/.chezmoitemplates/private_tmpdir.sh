# Secrets copied to temporary files go to a folder agents can't read (see
# .chezmoidata/agent_sandbox.toml), never the shared $TMPDIR they can.
TMPDIR="${HOME}/.local/state/chezmoi-private"
mkdir -p "${TMPDIR}"
chmod 700 "${TMPDIR}"
export TMPDIR
