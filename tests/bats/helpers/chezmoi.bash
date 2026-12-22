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
# Renders as if the source were at its default location: tests run from a
# worktree, and templates that name the live source accept only the standard
# ones (agent_source_dir.tmpl). A later --working-tree in "$@" overrides it.
chezmoi_execute_template() {
  PATH="${CHEZMOI_HELPERS_DIR}/bin:${PATH}" "${REAL_CHEZMOI_BIN:-chezmoi}" execute-template \
    --working-tree="${CHEZMOI_TEST_WORKING_TREE:-${HOME}/.local/share/chezmoi}" "$@"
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
