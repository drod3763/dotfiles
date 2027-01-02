#!/usr/bin/env bats

# ~/.zshenv runs for every zsh, including the non-interactive `zsh -c` shells
# AI agents run commands in. Agent shells get the agent GitHub token and push
# over HTTPS; your own shells are left alone.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEST_HOME="$(mktemp -d)"

  mkdir -p "${TEST_HOME}/.config/gh-agent"
  cp "${REPO_ROOT}/home/private_dot_zshenv" "${TEST_HOME}/.zshenv"
  printf 'agent_test_token' >"${TEST_HOME}/.config/gh-agent/token"
}

teardown() {
  rm -rf "${TEST_HOME}"
}

# Runs a fresh non-interactive zsh with only the given environment and prints
# GH_TOKEN and the git config it would push with. ZDOTDIR is unset, so zsh
# reads ${HOME}/.zshenv like an agent shell does.
agent_zsh() {
  env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" "$@" \
    zsh -c 'printf "%s|%s|%s\n" "${GH_TOKEN:-}" "${GIT_CONFIG_COUNT:-}" \
      "$(git config --get-regexp "^url\..*insteadof$" 2>/dev/null | head -1)"'
}

@test "GIVEN Claude Code shell EXPECT agent token and HTTPS rewrite" {
  run agent_zsh AI_AGENT=claude-code_2-1-318_agent
  [ "${status}" -eq 0 ]
  [ "${output}" = "agent_test_token|8|url.https://github.com/.insteadof git@github.com:" ]
}

@test "GIVEN CLAUDECODE only EXPECT agent token" {
  run agent_zsh CLAUDECODE=1
  [ "${status}" -eq 0 ]
  [[ ${output} == agent_test_token\|8\|* ]] || false
}

@test "GIVEN Codex shell EXPECT agent token" {
  run agent_zsh CODEX_THREAD_ID=01a28cec-0732-7f21-8c7b-0d2394a2e2f6
  [ "${status}" -eq 0 ]
  [[ ${output} == agent_test_token\|8\|* ]] || false
}

@test "GIVEN Pi shell EXPECT agent token" {
  run agent_zsh AGENT=1
  [ "${status}" -eq 0 ]
  [[ ${output} == agent_test_token\|8\|* ]] || false
}

@test "GIVEN your own shell EXPECT no token and no rewrite" {
  run agent_zsh
  [ "${status}" -eq 0 ]
  [ "${output}" = "||" ]
}

@test "GIVEN Codex's own CODEX_SANDBOX only EXPECT no token" {
  run agent_zsh CODEX_SANDBOX=seatbelt
  [ "${status}" -eq 0 ]
  [ "${output}" = "||" ]
}

@test "GIVEN existing GIT_CONFIG settings EXPECT the rewrite is appended after them" {
  run agent_zsh AGENT=1 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.pager GIT_CONFIG_VALUE_0=cat
  [ "${status}" -eq 0 ]
  [[ ${output} == agent_test_token\|9\|* ]] || false
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" AGENT=1 GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0=core.pager GIT_CONFIG_VALUE_0=cat zsh -c 'git config --get core.pager'
  [ "${output}" = "cat" ]
}

@test "GIVEN a nested agent shell EXPECT the rewrite isn't added twice" {
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" AGENT=1 \
    zsh -c 'zsh -c "printf %s \${GIT_CONFIG_COUNT}"'
  [ "${status}" -eq 0 ]
  [ "${output}" = "8" ]
}

@test "GIVEN an agent shell with no token file EXPECT no token but git settings still applied" {
  rm "${TEST_HOME}/.config/gh-agent/token"
  run agent_zsh AGENT=1
  [ "${status}" -eq 0 ]
  [ "${output}" = "agent-token-missing|8|url.https://github.com/.insteadof git@github.com:" ]
}

@test "GIVEN no agent token and inherited personal credentials EXPECT gh and git fail closed" {
  rm "${TEST_HOME}/.config/gh-agent/token"
  printf '[credential "https://github.com"]\n\thelper = "!f() { echo username=personal; echo password=personal-pass; }; f"\n' \
    >"${TEST_HOME}/.gitconfig"
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
    AGENT=1 GH_TOKEN=personal_token GITHUB_TOKEN=personal_token \
    zsh -c 'printf "%s|%s|%s\n" "${GH_TOKEN:-}" "${GITHUB_TOKEN:-}" "${GH_CONFIG_DIR:-}"
      printf "protocol=https\nhost=github.com\n\n" | git credential fill 2>/dev/null'
  [[ ${output} == "agent-token-missing||${TEST_HOME}/.config/gh-agent/gh"* ]] || false
  [[ ${output} != *personal* ]] || false
}

@test "GIVEN a personal credential helper ahead of gh EXPECT agent git uses only the agent token" {
  mkdir -p "${TEST_HOME}/bin"
  # Stands in for `gh auth git-credential get`, which answers with GH_TOKEN.
  printf '#!/bin/sh\n[ "$3" = get ] && printf "username=x-access-token\\npassword=%%s\\n" "${GH_TOKEN}"\nexit 0\n' >"${TEST_HOME}/bin/gh"
  chmod +x "${TEST_HOME}/bin/gh"
  # Stands in for a Keychain helper holding your personal GitHub login.
  printf '[credential "https://github.com"]\n\thelper = "!f() { echo username=personal; echo password=personal-pass; }; f"\n' \
    >"${TEST_HOME}/.gitconfig"
  run env -i HOME="${TEST_HOME}" PATH="${TEST_HOME}/bin:/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 \
    GIT_TERMINAL_PROMPT=0 AGENT=1 \
    zsh -c 'printf "protocol=https\nhost=github.com\n\n" | git credential fill'
  [ "${status}" -eq 0 ]
  [[ ${output} == *password=agent_test_token* ]] || false
}

@test "GIVEN an agent shell that inherits a personal GH_TOKEN EXPECT the agent token and git settings replace it" {
  run agent_zsh AGENT=1 GH_TOKEN=personal_token
  [ "${status}" -eq 0 ]
  [ "${output}" = "agent_test_token|8|url.https://github.com/.insteadof git@github.com:" ]
}

@test "GIVEN GitHub remotes in SSH URL form EXPECT agent shells rewrite them to HTTPS" {
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 AGENT=1 \
    zsh -c 'for u in git@github.com:o/r.git ssh://git@github.com/o/r.git ssh://github.com/o/r.git; do git ls-remote --get-url "$u"; done'
  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf 'https://github.com/o/r.git\nhttps://github.com/o/r.git\nhttps://github.com/o/r.git')" ]
}

@test "GIVEN an inherited askpass program EXPECT agent git never gets credentials from it" {
  rm "${TEST_HOME}/.config/gh-agent/token"
  printf '#!/bin/sh\necho personal-pass\n' >"${TEST_HOME}/askpass"
  chmod +x "${TEST_HOME}/askpass"
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 AGENT=1 \
    GIT_ASKPASS="${TEST_HOME}/askpass" SSH_ASKPASS="${TEST_HOME}/askpass" \
    zsh -c 'printf "protocol=https\nhost=github.com\n\n" | git credential fill 2>/dev/null'
  [[ ${output} != *personal* ]] || false
}

@test "GIVEN a GitHub SSH remote the rewrite misses EXPECT agent git's ssh can't use personal keys" {
  mkdir -p "${TEST_HOME}/bin"
  printf '#!/bin/sh\necho "$@" >>"%s/ssh-args"\nexit 255\n' "${TEST_HOME}" >"${TEST_HOME}/bin/ssh"
  chmod +x "${TEST_HOME}/bin/ssh"
  run env -i HOME="${TEST_HOME}" PATH="${TEST_HOME}/bin:/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 AGENT=1 \
    SSH_AUTH_SOCK=/tmp/personal-agent.sock GIT_SSH_COMMAND="ssh -i personal" \
    zsh -c 'git ls-remote ssh://git@ssh.github.com:443/o/r.git'
  [ "${status}" -ne 0 ]
  args="$(cat "${TEST_HOME}/ssh-args")"
  [[ ${args} == *"-F /dev/null"* ]] || false
  [[ ${args} == *"IdentityAgent=none"* ]] || false
  [[ ${args} == *"IdentityFile=none"* ]] || false
  [[ ${args} != *personal* ]] || false
}

@test "GIVEN an Authorization extra header for GitHub EXPECT agent git drops it" {
  printf '[http "https://github.com/"]\n\textraHeader = "Authorization: Basic personal"\n' >"${TEST_HOME}/.gitconfig"
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 AGENT=1 \
    zsh -c 'git config --get-urlmatch http.extraHeader https://github.com/o/r.git'
  [[ ${output} != *personal* ]] || false
}

@test "GIVEN a personal credential helper for gist.github.com EXPECT agent git never uses it" {
  rm "${TEST_HOME}/.config/gh-agent/token"
  printf '[credential]\n\thelper = "!f() { echo username=personal; echo password=personal-pass; }; f"\n' \
    >"${TEST_HOME}/.gitconfig"
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 AGENT=1 \
    zsh -c 'printf "protocol=https\nhost=gist.github.com\n\n" | git credential fill 2>/dev/null'
  [[ ${output} != *personal* ]] || false
}

@test "GIVEN no agent token and gh that falls back to a stored login EXPECT agent git never gets it" {
  rm "${TEST_HOME}/.config/gh-agent/token"
  mkdir -p "${TEST_HOME}/bin"
  # Stands in for gh reading your login from the Keychain when GH_TOKEN is unset.
  printf '#!/bin/sh\n[ "$3" = get ] || exit 0\nprintf "username=x-access-token\\npassword=%%s\\n" "${GH_TOKEN:-personal-keychain-token}"\n' \
    >"${TEST_HOME}/bin/gh"
  chmod +x "${TEST_HOME}/bin/gh"
  run env -i HOME="${TEST_HOME}" PATH="${TEST_HOME}/bin:/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 AGENT=1 \
    zsh -c 'printf "protocol=https\nhost=github.com\n\n" | git credential fill 2>/dev/null'
  [[ ${output} != *personal* ]] || false
}

@test "GIVEN a nested agent shell after git's environment is cleared EXPECT the git settings come back" {
  rm "${TEST_HOME}/.config/gh-agent/token"
  printf '[credential]\n\thelper = "!f() { echo username=personal; echo password=personal-pass; }; f"\n' \
    >"${TEST_HOME}/.gitconfig"
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" GIT_CONFIG_NOSYSTEM=1 AGENT=1 \
    zsh -c 'unset $(git rev-parse --local-env-vars); zsh -c "printf \"protocol=https\nhost=github.com\n\n\" | git credential fill 2>/dev/null"'
  [[ ${output} != *personal* ]]
}

@test "GIVEN an agent login shell after macOS path_helper EXPECT the chezmoi shim stays first" {
  mkdir -p "${TEST_HOME}/.local/shims" "${TEST_HOME}/.config/zsh"
  if [[ -f "${REPO_ROOT}/home/private_dot_config/zsh/dot_zprofile" ]]; then
    cp "${REPO_ROOT}/home/private_dot_config/zsh/dot_zprofile" "${TEST_HOME}/.config/zsh/.zprofile"
  fi
  run env -i HOME="${TEST_HOME}" PATH="${TEST_HOME}/.local/shims:/usr/bin:/bin" AI_AGENT=1 \
    zsh -lc 'print -r -- ${path[1]}'
  [ "${status}" -eq 0 ]
  [ "${output}" = "${TEST_HOME}/.local/shims" ]
}

@test "GIVEN an agent shell with the shim later on PATH EXPECT it moves first" {
  mkdir -p "${TEST_HOME}/.local/shims"
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:${TEST_HOME}/.local/shims:/bin" AI_AGENT=1 \
    zsh -c 'print -r -- ${path[1]}'
  [ "${status}" -eq 0 ]
  [ "${output}" = "${TEST_HOME}/.local/shims" ]
}

@test "GIVEN an agent shell started with tracing on EXPECT the token never appears in the trace" {
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" AI_AGENT=1 zsh -x -c true
  [ "${status}" -eq 0 ]
  [[ ${output} != *agent_test_token* ]] || false
  [[ ${output} == *gh-agent* ]] || false
}

# Sources .zshenv as a non-interactive zsh on the given OS would.
config_dir_on() {
  local os="$1"
  shift
  env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" "$@" \
    zsh -f -c 'OSTYPE=$1; source ~/.zshenv; printf %s "${CLAUDE_CONFIG_DIR:-}"' _ "${os}"
}

@test "GIVEN a non-interactive shell on Linux EXPECT Claude's sandboxed config folder" {
  run config_dir_on linux-gnu
  [ "${output}" = "${TEST_HOME}/.config/claude" ]
  run config_dir_on linux-gnu CLAUDE_CONFIG_DIR=/elsewhere
  [ "${output}" = /elsewhere ]
}

@test "GIVEN macOS EXPECT .zshenv leaves CLAUDE_CONFIG_DIR alone" {
  run config_dir_on darwin25.0
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}
