#!/usr/bin/env bash
# Writes a chezmoi config for CI: what .chezmoi.toml.tmpl writes on a real
# machine, with fixed test data. It has no hooks, so chezmoi never installs the
# 1Password CLI or asks for a service account token.
#
# It runs only on a GitHub Actions runner and never replaces an existing
# config, so running it on a laptop can't clobber the real one.
#
# Usage: write_chezmoi_config.sh [personal]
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

if [[ ${GITHUB_ACTIONS:-} != "true" || -z ${GITHUB_WORKSPACE:-} ]]; then
  echo "This writes a test-data chezmoi config for CI and runs only in GitHub Actions." >&2
  exit 1
fi

config_dir="${HOME}/.config/chezmoi"
config_file="${config_dir}/chezmoi.toml"
private_tmp="${HOME}/.local/state/chezmoi-private"

if [[ -e ${config_file} ]]; then
  echo "${config_file} already exists; not replacing it." >&2
  exit 1
fi

mkdir -p "${config_dir}" "${private_tmp}"

cat >"${config_file}" <<TOML
encryption = "age"
sourceDir = "${GITHUB_WORKSPACE}"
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
