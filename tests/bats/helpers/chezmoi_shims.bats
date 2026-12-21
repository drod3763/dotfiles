#!/usr/bin/env bats

# Template tests must reach the real chezmoi even in an agent shell, where
# ~/.local/shims/chezmoi would send them to chezmoi-agent.

setup() {
  TEST_HOME="$(mktemp -d)"
  mkdir -p "${TEST_HOME}/.local/shims"
  printf '#!/bin/sh\necho shim\nexit 2\n' >"${TEST_HOME}/.local/shims/chezmoi"
  chmod +x "${TEST_HOME}/.local/shims/chezmoi"
}

teardown() {
  rm -rf "${TEST_HOME}"
}

@test "GIVEN the agent shim first on PATH EXPECT the helper renders with the real chezmoi" {
  # The suite's own PATH may hold the real ~/.local/shims; use only the fake one.
  local base_path="${PATH//${HOME}\/.local\/shims:/}"
  run env HOME="${TEST_HOME}" PATH="${TEST_HOME}/.local/shims:${base_path}" AGENT=1 \
    bash -c "source '${BATS_TEST_DIRNAME}/chezmoi.bash'; command -v chezmoi; printf '{{ \"ok\" }}' | chezmoi_execute_template"
  [ "${status}" -eq 0 ]
  [[ ${output} != *shim* ]] || false
  [[ ${output} == *ok ]] || false
}
