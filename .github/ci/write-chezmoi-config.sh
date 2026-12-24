#!/usr/bin/env bash
# Writes a chezmoi config for CI: what .chezmoi.toml.tmpl writes on a real
# machine, with fixed test data. It has no hooks, so chezmoi never installs the
# 1Password CLI or asks for a service account token.
#
# Usage: write-chezmoi-config.sh [personal]
#   personal  true or false (default false), the profile to render
set -euo pipefail

personal="${1:-false}"
case "${personal}" in
true | false) ;;
*)
  echo "Usage: $0 [true|false]" >&2
  exit 2
  ;;
esac

config_dir="${HOME}/.config/chezmoi"
private_tmp="${HOME}/.local/state/chezmoi-private"
mkdir -p "${config_dir}" "${private_tmp}"

cat >"${config_dir}/chezmoi.toml" <<TOML
encryption = "age"
sourceDir = "${GITHUB_WORKSPACE:?}"
scriptTempDir = "${private_tmp}"
[onepassword]
    mode = "account"
[data]
chassisType = "laptop"
cpuCores = 4
cpuThreads = 4
enablePasswordlessSsh = false
headless = false
hostname = "ci"
osID = "darwin"
personal = ${personal}
shell = "zsh"
sshTailnetOnly = true
transient = false
TOML
