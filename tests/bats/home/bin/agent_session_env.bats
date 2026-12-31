#!/usr/bin/env bats

# The first process inside an agent's nono session: it enters the session's
# folder, checks that it's the one agent-launch looked at, and points git's
# GitHub remotes at nono's proxy.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  SCRIPT="${REPO_ROOT}/home/bin/executable_agent-session-env"
  DIR="$(cd "${BATS_TEST_TMPDIR}" && pwd -P)/clone"
  mkdir "${DIR}"
  ID="$(python3 -I -c 'import os, sys; s = os.stat(sys.argv[1]); print(f"{s.st_dev}:{s.st_ino}")' "${DIR}")"
}

@test "GIVEN the checked folder EXPECT the agent starts in it" {
  run env -i PATH=/usr/bin:/bin /bin/bash "${SCRIPT}" "${DIR}" "${ID}" /bin/pwd
  [ "${status}" -eq 0 ]
  [ "${output}" = "${DIR}" ]
}

@test "GIVEN another folder at the path, or a link to one, EXPECT the agent doesn't start" {
  mv "${DIR}" "${DIR}.moved"
  mkdir "${DIR}.other" "${DIR}"
  run env -i PATH=/usr/bin:/bin /bin/bash "${SCRIPT}" "${DIR}" "${ID}" /bin/echo started
  [ "${status}" -eq 1 ]
  [[ ${output} != *started* ]] || false
  rmdir "${DIR}"
  ln -s "${DIR}.other" "${DIR}"
  run env -i PATH=/usr/bin:/bin /bin/bash "${SCRIPT}" "${DIR}" "${ID}" /bin/echo started
  [ "${status}" -eq 1 ]
}

@test "GIVEN the github_git route EXPECT GitHub remotes go through it" {
  run env -i PATH=/usr/bin:/bin GIT_CONFIG_COUNT=4 GITHUB_GIT_BASE_URL=http://127.0.0.1:4321/ GITHUB_GIT_TOKEN=phantom-test \
    /bin/bash "${SCRIPT}" "${DIR}" "${ID}" /usr/bin/env
  [ "${status}" -eq 0 ]
  [[ ${output} == *"GIT_CONFIG_COUNT=9"* ]] || false
  [[ ${output} == *"GIT_CONFIG_KEY_4=url.http://127.0.0.1:4321/.insteadOf"* ]] || false
  [[ ${output} == *"GIT_CONFIG_VALUE_5=git@github.com:"* ]] || false
  [[ ${output} == *"GIT_CONFIG_KEY_8=http.http://127.0.0.1:4321/.extraHeader"* ]] || false
  [[ ${output} == *"GIT_CONFIG_VALUE_8=Authorization: Basic $(printf 'x:phantom-test' | base64)"* ]] || false
}

@test "GIVEN no route EXPECT git's settings stay as they are" {
  run env -i PATH=/usr/bin:/bin GIT_CONFIG_COUNT=4 /bin/bash "${SCRIPT}" "${DIR}" "${ID}" /usr/bin/env
  [[ ${output} == *"GIT_CONFIG_COUNT=4"* && ${output} != *"GIT_CONFIG_KEY_4"* ]] || false
}
