#!/usr/bin/env bats

# Claude started on Linux without CLAUDE_CONFIG_DIR (systemd, cron, a
# non-interactive bash) reads ~/.claude, so the sandbox has to be there too.

load "${BATS_TEST_DIRNAME}/../../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  FAKE_HOME="${BATS_TEST_TMPDIR}/home"
  SETTINGS="${FAKE_HOME}/.claude/settings.json"
  SOURCE="${FAKE_HOME}/.local/share/chezmoi"
  mkdir -p "${SOURCE}/home/private_dot_config" "${FAKE_HOME}/.config/chezmoi"
  cp "${REPO_ROOT}/.chezmoiroot" "${SOURCE}/"
  cp -R "${REPO_ROOT}/home/.chezmoidata" "${REPO_ROOT}/home/.chezmoitemplates" \
    "${REPO_ROOT}/home/.chezmoiignore" "${SOURCE}/home/"
  cp -R "${REPO_ROOT}/home/private_dot_config/claude" "${SOURCE}/home/private_dot_config/"
  if [[ -d "${REPO_ROOT}/home/private_dot_claude" ]]; then
    cp -R "${REPO_ROOT}/home/private_dot_claude" "${SOURCE}/home/"
  fi
  cat >"${FAKE_HOME}/.config/chezmoi/chezmoi.toml" <<TOML
scriptTempDir = "${FAKE_HOME}/.local/state/chezmoi-private"
[onepassword]
mode = "account"
[data]
personal = true
transient = false
headless = true
shell = "bash"
TOML
}

# A real apply into the scratch home, as the given OS.
apply_as() {
  printf '{"chezmoi":{"os":"%s"}}\n' "$1" >"${BATS_TEST_TMPDIR}/os.json"
  env -u XDG_CONFIG_HOME -u XDG_DATA_HOME HOME="${FAKE_HOME}" PATH="${CHEZMOI_HELPERS_DIR}/bin:${PATH}" \
    chezmoi apply --force --exclude scripts --override-data-file "${BATS_TEST_TMPDIR}/os.json"
}

@test "GIVEN Linux EXPECT Claude's default folder has the sandbox, without CLAUDE_CONFIG_DIR" {
  apply_as linux
  jq -e '.sandbox.enabled and .sandbox.failIfUnavailable and .permissions.defaultMode == "plan"
    and (.hooks.PreToolUse[0].hooks[0].command | contains("claude-session-guard"))' "${SETTINGS}"
  # The same sandbox as the managed folder.
  jq -e --slurpfile managed "${FAKE_HOME}/.config/claude/settings.json" \
    '.sandbox == $managed[0].sandbox' "${SETTINGS}"
  # Plugins are pinned only in the managed folder, so none are turned on here.
  jq -e '.enabledPlugins == {} and .extraKnownMarketplaces == {}' "${SETTINGS}"
}

@test "GIVEN settings already in ~/.claude on Linux EXPECT them kept with the sandbox added" {
  mkdir -p "${FAKE_HOME}/.claude"
  chmod 700 "${FAKE_HOME}/.claude"
  printf '{"model":"opus","sandbox":{"enabled":false},"enabledPlugins":{"mine@market":true}}\n' >"${SETTINGS}"
  apply_as linux
  apply_as linux
  jq -e '.model == "opus" and .enabledPlugins == {"mine@market": true}
    and .sandbox.enabled and .sandbox.failIfUnavailable' "${SETTINGS}"
  [ "$(python3 -I -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "${FAKE_HOME}/.claude")" = 0o700 ]
}

@test "GIVEN macOS EXPECT ~/.claude is left alone" {
  apply_as darwin
  [ -e "${FAKE_HOME}/.config/claude/settings.json" ]
  [ ! -e "${FAKE_HOME}/.claude" ]
}
