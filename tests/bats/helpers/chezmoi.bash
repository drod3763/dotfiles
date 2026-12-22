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
chezmoi_execute_template() {
  PATH="${CHEZMOI_HELPERS_DIR}/bin:${PATH}" "${REAL_CHEZMOI_BIN:-chezmoi}" --source "${REPO_ROOT:-$(git rev-parse --show-toplevel)}" execute-template "$@"
}
