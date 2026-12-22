CHEZMOI_HELPERS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# In an AI agent shell, ~/.local/shims/chezmoi sends rendering commands to
# chezmoi-agent, which refuses the --source and --override-data-file flags these
# tests rely on. Tests drive the real chezmoi against this checkout with a fake
# op, so drop the shim from PATH.
chezmoi_strip_shims() {
  local dir out=""
  local IFS=:
  for dir in ${PATH}; do
    [[ ${dir} == "${HOME}/.local/shims" || ${dir} == "${HOME}/.local/shims/" ]] && continue
    out="${out:+${out}:}${dir}"
  done
  printf '%s' "${out}"
}
PATH="$(chezmoi_strip_shims)"
export PATH

# Renders read 1Password through the fake `op` in helpers/bin: real `op` needs app approval,
# hits the network and can spawn a daemon that inherits bats' pipes and hangs the suite.
# Tests render from a worktree, which agent_source_dir.tmpl rightly refuses as
# a live source. CHEZMOI_SOURCE_CHECK=off (honored only by execute-template)
# makes it name the default location instead; tests of the check set it on.
chezmoi_execute_template() {
  CHEZMOI_SOURCE_CHECK="${CHEZMOI_SOURCE_CHECK-off}" PATH="${CHEZMOI_HELPERS_DIR}/bin:${PATH}" \
    "${REAL_CHEZMOI_BIN:-chezmoi}" execute-template "$@"
}

# A copy of the user's chezmoi config with scriptTempDir set to the private
# folder, as `chezmoi init` writes it. Templates that embed secrets refuse to
# render without it, and tests mustn't depend on when the user last ran init.
chezmoi_private_config() {
  local out="$1"
  "${REAL_CHEZMOI_BIN:-chezmoi}" dump-config --format json 2>/dev/null |
    /usr/bin/python3 -I -c '
import json, os, sys
c = json.load(sys.stdin)
c["scriptTempDir"] = os.path.join(os.environ["HOME"], ".local/state/chezmoi-private")
json.dump(c, open(sys.argv[1], "w"))' "${out}"
}
