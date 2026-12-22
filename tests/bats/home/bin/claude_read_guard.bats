#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "../../helpers/chezmoi"

# In ~, Claude's file tools may read only ~/Projects, the chezmoi source and
# Claude's own files, wherever the session started.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  GUARD="${BATS_TEST_TMPDIR}/claude-read-guard"
  FAKE_HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${FAKE_HOME}/Projects/app" "${FAKE_HOME}/.ssh" "${FAKE_HOME}/.config/claude/projects" "${FAKE_HOME}/.cargo"
  : >"${FAKE_HOME}/.ssh/id_ed25519"
  : >"${FAKE_HOME}/.zshenv"
  : >"${FAKE_HOME}/.cargo/credentials.toml"
  : >"${FAKE_HOME}/Projects/app/main.go"
  chezmoi_execute_template --source="${REPO_ROOT}/home" \
    <"${REPO_ROOT}/home/bin/executable_claude-read-guard.tmpl" >"${GUARD}"
  chmod +x "${GUARD}"
}

# Prints "deny" or "allow" for a tool call.
decide() {
  local cwd="$1" tool="$2" input="$3"
  jq -n --arg cwd "${cwd}" --arg tool "${tool}" --argjson input "${input}" \
    --arg transcript "${FAKE_HOME}/.config/claude/projects/here/s1.jsonl" \
    '{cwd: $cwd, tool_name: $tool, tool_input: $input, hook_event_name: "PreToolUse",
      session_id: "s1", transcript_path: $transcript}' \
    | HOME="${FAKE_HOME}" "${GUARD}" >"${BATS_TEST_TMPDIR}/decision.json" || return 1
  # No output means the hook doesn't object.
  if [[ -s "${BATS_TEST_TMPDIR}/decision.json" ]]; then
    jq -r '.hookSpecificOutput.permissionDecision' "${BATS_TEST_TMPDIR}/decision.json"
  else
    echo allow
  fi
}

@test "GIVEN a session started in ~ EXPECT secret files are denied" {
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/.ssh/id_ed25519\"}"
  [ "${output}" = "deny" ]
  run decide "${FAKE_HOME}" Read '{"file_path": ".ssh/id_ed25519"}'
  [ "${output}" = "deny" ]
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/.cargo/credentials.toml\"}"
  [ "${output}" = "deny" ]
}

@test "GIVEN a session started in ~ EXPECT projects and Claude's own files are readable" {
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/.local/share/chezmoi/README.md\"}"
  [ "${output}" = "allow" ]
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/Projects/app/main.go\"}"
  [ "${output}" = "allow" ]
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/.config/claude/projects/here/memory/MEMORY.md\"}"
  [ "${output}" = "allow" ]
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/.config/claude/projects/here/s1/tool-results/out.txt\"}"
  [ "${output}" = "allow" ]
}

@test "GIVEN a session started in ~ EXPECT a search of all of ~ is denied" {
  run decide "${FAKE_HOME}" Grep '{"pattern": "token"}'
  [ "${output}" = "deny" ]
  run decide "${FAKE_HOME}" Glob "{\"pattern\": \"**/*.pem\", \"path\": \"${FAKE_HOME}\"}"
  [ "${output}" = "deny" ]
  run decide "${FAKE_HOME}" Grep "{\"pattern\": \"x\", \"path\": \"${FAKE_HOME}/Projects/app\"}"
  [ "${output}" = "allow" ]
}

@test "GIVEN a session started in a project EXPECT its files are readable and secrets aren't" {
  run decide "${FAKE_HOME}/Projects/app" Grep '{"pattern": "x"}'
  [ "${output}" = "allow" ]
  run decide "${FAKE_HOME}/Projects/app" Read '{"file_path": "main.go"}'
  [ "${output}" = "allow" ]
  run decide "${FAKE_HOME}/Projects/app" Read "{\"file_path\": \"${FAKE_HOME}/.ssh/id_ed25519\"}"
  [ "${output}" = "deny" ]
}

@test "GIVEN files off the list that shell commands may read EXPECT file tools can't" {
  run decide "${FAKE_HOME}/Projects/app" Read "{\"file_path\": \"${FAKE_HOME}/.zshenv\"}"
  [ "${output}" = "deny" ]
}

@test "GIVEN a symlink from an allowed path into a secret EXPECT it's denied" {
  ln -s "${FAKE_HOME}/.ssh/id_ed25519" "${FAKE_HOME}/Projects/app/key"
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/Projects/app/key\"}"
  [ "${output}" = "deny" ]
}

@test "GIVEN files outside ~ EXPECT the guard leaves them to Claude's own rules" {
  run decide "${FAKE_HOME}" Read '{"file_path": "/etc/hosts"}'
  [ "${output}" = "allow" ]
}

@test "GIVEN a session started in ~/.cargo EXPECT its credentials are denied" {
  run decide "${FAKE_HOME}/.cargo" Read '{"file_path": "credentials.toml"}'
  [ "${output}" = "deny" ]
}

@test "GIVEN a search rooted at a folder that holds credentials EXPECT it's denied" {
  run decide "${FAKE_HOME}" Grep "{\"pattern\": \"token\", \"path\": \"${FAKE_HOME}/.cargo\"}"
  [ "${output}" = "deny" ]
}

@test "GIVEN a differently capitalized path EXPECT the same decision as the real spelling" {
  if [[ $(uname) != Darwin ]]; then
    skip "case-insensitive filesystems only"
  fi
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/.CARGO/CREDENTIALS.TOML\"}"
  [ "${output}" = "deny" ]
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/PROJECTS/app/main.go\"}"
  [ "${output}" = "allow" ]
}

@test "GIVEN an allow-list entry replaced by a symlink to a secret folder EXPECT the secret is still denied" {
  mkdir -p "${FAKE_HOME}/.config/chezmoi"
  ln -s "${FAKE_HOME}/.ssh" "${FAKE_HOME}/.config/chezmoi/chezmoi-agent.toml"
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/.ssh/id_ed25519\"}"
  [ "${output}" = "deny" ]
  run decide "${FAKE_HOME}" Read "{\"file_path\": \"${FAKE_HOME}/.config/chezmoi/chezmoi-agent.toml/id_ed25519\"}"
  [ "${output}" = "deny" ]
}

@test "GIVEN Claude's session history EXPECT only this project's memory and this session's outputs are readable" {
  projects="${FAKE_HOME}/.config/claude/projects"
  for path in "${projects}/here/s1.jsonl" "${projects}/here/s0/tool-results/out.txt" \
    "${projects}/other/memory/MEMORY.md" "${projects}/other/s9.jsonl"; do
    run decide "${FAKE_HOME}" Read "{\"file_path\": \"${path}\"}"
    [ "${output}" = "deny" ]
  done
  run decide "${FAKE_HOME}" Grep "{\"pattern\": \"token\", \"path\": \"${projects}\"}"
  [ "${output}" = "deny" ]
}

@test "GIVEN the Data volume spelling of ~ EXPECT the same decision as the usual one" {
  if [[ ! -d /System/Volumes/Data ]]; then
    skip "macOS Data volume only"
  fi
  data_home="/System/Volumes/Data$(cd "${FAKE_HOME}" && pwd -P)"
  [[ -d ${data_home} ]] || skip "no Data volume path to the test home"
  run decide "${FAKE_HOME}/Projects/app" Read "{\"file_path\": \"${data_home}/.ssh/id_ed25519\"}"
  [ "${output}" = "deny" ]
  run decide "${data_home}" Grep '{"pattern": "token"}'
  [ "${output}" = "deny" ]
  run decide "${FAKE_HOME}/Projects/app" Grep '{"pattern": "token", "path": "/System/Volumes/Data"}'
  [ "${output}" = "deny" ]
  run decide "${FAKE_HOME}/Projects/app" Read "{\"file_path\": \"${data_home}/Projects/app/main.go\"}"
  [ "${output}" = "allow" ]
}
