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
      "$(git config --get-regexp "^url\..*insteadof$" 2>/dev/null)"'
}

@test "GIVEN Claude Code shell EXPECT agent token and HTTPS rewrite" {
  run agent_zsh AI_AGENT=claude-code_2-1-318_agent
  [ "${status}" -eq 0 ]
  [ "${output}" = "agent_test_token|1|url.https://github.com/.insteadof git@github.com:" ]
}

@test "GIVEN CLAUDECODE only EXPECT agent token" {
  run agent_zsh CLAUDECODE=1
  [ "${status}" -eq 0 ]
  [[ ${output} == agent_test_token\|1\|* ]]
}

@test "GIVEN Codex shell EXPECT agent token" {
  run agent_zsh CODEX_THREAD_ID=01a28cec-0732-7f21-8c7b-0d2394a2e2f6
  [ "${status}" -eq 0 ]
  [[ ${output} == agent_test_token\|1\|* ]]
}

@test "GIVEN Pi shell EXPECT agent token" {
  run agent_zsh AGENT=1
  [ "${status}" -eq 0 ]
  [[ ${output} == agent_test_token\|1\|* ]]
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
  [[ ${output} == agent_test_token\|2\|* ]]
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" AGENT=1 GIT_CONFIG_COUNT=1 \
    GIT_CONFIG_KEY_0=core.pager GIT_CONFIG_VALUE_0=cat zsh -c 'git config --get core.pager'
  [ "${output}" = "cat" ]
}

@test "GIVEN a nested agent shell EXPECT the rewrite isn't added twice" {
  run env -i HOME="${TEST_HOME}" PATH="/usr/bin:/bin" AGENT=1 \
    zsh -c 'zsh -c "printf %s \${GIT_CONFIG_COUNT}"'
  [ "${status}" -eq 0 ]
  [ "${output}" = "1" ]
}

@test "GIVEN an agent shell with no token file EXPECT nothing set" {
  rm "${TEST_HOME}/.config/gh-agent/token"
  run agent_zsh AGENT=1
  [ "${status}" -eq 0 ]
  [ "${output}" = "||" ]
}
