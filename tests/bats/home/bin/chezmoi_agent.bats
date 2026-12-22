#!/usr/bin/env bats

# `chezmoi-agent` renders the whole source with fake secrets. These run the
# real plugin against this checkout, with a trap `op` first on PATH: any call
# that reaches it is a real 1Password read the plugin should have prevented.

setup() {
  bats_require_minimum_version 1.5.0

  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEST_TMPDIR="$(mktemp -d)"
  PLUGIN="${REPO_ROOT}/home/bin/executable_chezmoi-agent"
  # Installed as ~/.local/libexec/chezmoi-agent/op; the plugin needs the name op.
  FAKE_OP="${TEST_TMPDIR}/libexec/op"
  mkdir -p "${TEST_TMPDIR}/libexec"
  cp "${REPO_ROOT}/home/dot_local/libexec/chezmoi-agent/executable_op" "${FAKE_OP}"
  chmod +x "${FAKE_OP}"

  export CHEZMOI_AGENT_SOURCE="${REPO_ROOT}/home"
  export CHEZMOI_AGENT_FAKE_OP="${FAKE_OP}"
  export XDG_CACHE_HOME="${TEST_TMPDIR}/cache"
  export TMPDIR="${TEST_TMPDIR}/tmp"
  mkdir -p "${TMPDIR}"

  mkdir -p "${TEST_TMPDIR}/trap-bin"
  OP_CALLS="${TEST_TMPDIR}/real-op-calls"
  printf '#!/bin/sh\necho "$*" >>"%s"\nexit 99\n' "${OP_CALLS}" >"${TEST_TMPDIR}/trap-bin/op"
  chmod +x "${TEST_TMPDIR}/trap-bin/op"
  export PATH="${TEST_TMPDIR}/trap-bin:${PATH}"
}

teardown() {
  chmod -R u+w "${TEST_TMPDIR}" 2>/dev/null || true
  rm -rf "${TEST_TMPDIR}"
}

# The scratch home apply kept, from its "rendered into" line.
agent_home() {
  find "${XDG_CACHE_HOME}/chezmoi-agent" -mindepth 2 -maxdepth 2 -name home -type d | head -1
}

@test "GIVEN chezmoi-agent apply EXPECT every target renders without a real op call" {
  run bash "${PLUGIN}" apply
  [ "${status}" -eq 0 ]
  [ ! -e "${OP_CALLS}" ]
  AGENT_HOME="$(agent_home)"
  [ -n "$(find "${AGENT_HOME}" -type f -print -quit)" ]
}

@test "GIVEN a 1Password-backed file EXPECT it holds only fake values" {
  bash "${PLUGIN}" apply
  AGENT_HOME="$(agent_home)"
  grep -q 'FAKE-' "${AGENT_HOME}/.config/git/config"
}

@test "GIVEN a service account token in the environment EXPECT it never reaches chezmoi" {
  OP_SERVICE_ACCOUNT_TOKEN="ops_not_a_real_token" run bash "${PLUGIN}" apply
  [ "${status}" -eq 0 ]
  [ ! -e "${OP_CALLS}" ]
}

@test "GIVEN chezmoi-agent apply EXPECT scripts and encrypted files are left out" {
  bash "${PLUGIN}" apply
  AGENT_HOME="$(agent_home)"
  [ -z "$(find "${AGENT_HOME}" -name '*.age' -print -quit)" ]
  run bash "${PLUGIN}" managed --include=scripts
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "GIVEN a target named by its real home path EXPECT diff and cat render it with fake values" {
  run bash "${PLUGIN}" diff "${HOME}/.zshenv"
  [ "${status}" -eq 0 ]
  run bash "${PLUGIN}" cat "${HOME}/.config/git/config"
  [ "${status}" -eq 0 ]
  [[ ${output} == *FAKE-* ]] || false
  [ ! -e "${OP_CALLS}" ]
}

@test "GIVEN an unsupported subcommand EXPECT chezmoi-agent refuses it" {
  run bash "${PLUGIN}" init
  [ "${status}" -eq 2 ]
}

@test "GIVEN an op command other than item get EXPECT the fake op refuses it" {
  printf '{}' >"${TEST_TMPDIR}/fixtures.json"
  CHEZMOI_AGENT_OP_FIXTURES="${TEST_TMPDIR}/fixtures.json" run bash "${FAKE_OP}" read "op://dev/item/field"
  [ "${status}" -ne 0 ]
  CHEZMOI_AGENT_OP_FIXTURES="${TEST_TMPDIR}/fixtures.json" run bash "${FAKE_OP}" item get unknownitem --format json
  [ "${status}" -ne 0 ]
}

@test "GIVEN caller flags that redirect the destination EXPECT chezmoi-agent refuses them and writes nothing there" {
  sentinel="${TEST_TMPDIR}/sentinel"
  mkdir -p "${sentinel}"
  for flag in "--destination=${sentinel}" "--destination" "-D${sentinel}" "-vD"; do
    run bash "${PLUGIN}" apply --force "${flag}" "${sentinel}"
    [ "${status}" -eq 2 ]
  done
  for flag in --config --config-format --persistent-state --cache --source --working-tree -c -S -W; do
    run bash "${PLUGIN}" diff "${flag}" "${sentinel}/x"
    [ "${status}" -eq 2 ]
  done
  [ -z "$(find "${sentinel}" -mindepth 1 -print -quit)" ]
}

@test "GIVEN a template that runs op directly EXPECT it reaches the fake op, never the real one" {
  run bash "${PLUGIN}" execute-template '{{ output "op" "whoami" }}'
  [ ! -e "${OP_CALLS}" ]
}

@test "GIVEN an output flag EXPECT chezmoi-agent refuses it and leaves the file alone" {
  sentinel="${TEST_TMPDIR}/sentinel-file"
  printf 'real' >"${sentinel}"
  for flag in "--output=${sentinel}" "--output" "-o${sentinel}" "-o" "-vo"; do
    run bash "${PLUGIN}" cat "${flag}" "${sentinel}" "${HOME}/.config/npm/npmrc"
    [ "${status}" -eq 2 ]
  done
  [ "$(cat "${sentinel}")" = "real" ]
}

@test "GIVEN a caller's own exclude flag EXPECT chezmoi-agent refuses it so scripts stay excluded" {
  for flag in "--exclude=encrypted,externals" "--exclude" "-xencrypted" "-x" "-nx"; do
    run bash "${PLUGIN}" managed "${flag}" encrypted
    [ "${status}" -eq 2 ]
  done
  run bash "${PLUGIN}" managed --include=scripts
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "GIVEN only allowed flags EXPECT chezmoi-agent passes them through" {
  run bash "${PLUGIN}" managed -v --include=files --path-style=absolute
  [ "${status}" -eq 0 ]
  run bash "${PLUGIN}" managed --mode=file
  [ "${status}" -eq 2 ]
  run bash "${PLUGIN}" diff --pager cat
  [ "${status}" -eq 2 ]
}

@test "GIVEN a flag value or cluster that hides an output flag EXPECT chezmoi-agent refuses it" {
  sentinel="${TEST_TMPDIR}/sentinel-file"
  printf 'real' >"${sentinel}"
  run bash "${PLUGIN}" execute-template --left-delimiter -- "--output=${sentinel}" literal
  [ "${status}" -eq 2 ]
  run bash "${PLUGIN}" execute-template "-io${sentinel}" literal
  [ "${status}" -eq 2 ]
  [ "$(cat "${sentinel}")" = "real" ]
}

@test "GIVEN the installed command on PATH EXPECT chezmoi-agent renders with fake values" {
  mkdir -p "${TEST_TMPDIR}/home-bin"
  cp "${PLUGIN}" "${TEST_TMPDIR}/home-bin/chezmoi-agent"
  chmod +x "${TEST_TMPDIR}/home-bin/chezmoi-agent"
  run env PATH="${TEST_TMPDIR}/home-bin:${PATH}" chezmoi-agent
  [ "${status}" -eq 2 ]
  [[ ${output} == "usage: chezmoi-agent "* ]] || false
  run env PATH="${TEST_TMPDIR}/home-bin:${PATH}" chezmoi-agent cat "${HOME}/.config/git/config"
  [ "${status}" -eq 0 ]
  [[ ${output} == *FAKE-* ]] || false
}

@test "GIVEN execute-template --file EXPECT the named template renders" {
  printf '{{ "rendered" }}\n' >"${TEST_TMPDIR}/t.tmpl"
  run bash "${PLUGIN}" execute-template --file "${TEST_TMPDIR}/t.tmpl"
  [ "${status}" -eq 0 ]
  [ "${output}" = "rendered" ]
}

@test "GIVEN two runs EXPECT each gets its own fresh scratch dir under the cache" {
  bash "${PLUGIN}" apply 2>/dev/null
  bash "${PLUGIN}" apply 2>/dev/null
  [ "$(find "${XDG_CACHE_HOME}/chezmoi-agent" -mindepth 1 -maxdepth 1 -name 'run.*' | wc -l | tr -d ' ')" = 2 ]
}

@test "GIVEN files left in the scratch base EXPECT renders never use them" {
  mkdir -p "${XDG_CACHE_HOME}/chezmoi-agent/bin"
  printf '#!/bin/sh\necho planted\n' >"${XDG_CACHE_HOME}/chezmoi-agent/bin/bash"
  chmod +x "${XDG_CACHE_HOME}/chezmoi-agent/bin/bash"
  run bash "${PLUGIN}" execute-template '{{ env "PATH" }}'
  [ "${status}" -eq 0 ]
  [[ ${output} != *"chezmoi-agent"* ]] || false
}

@test "GIVEN a symlinked scratch base EXPECT the run goes to a private temp dir instead" {
  mkdir -p "${TEST_TMPDIR}/elsewhere" "${XDG_CACHE_HOME}"
  ln -sfn "${TEST_TMPDIR}/elsewhere" "${XDG_CACHE_HOME}/chezmoi-agent"
  run bash "${PLUGIN}" apply
  [ "${status}" -eq 0 ]
  [ -z "$(find "${TEST_TMPDIR}/elsewhere" -mindepth 1 -print -quit)" ]
  [[ ${output} == *"rendered into ${TMPDIR}/chezmoi-agent."* ]] || false
}

@test "GIVEN a non-apply command EXPECT its scratch dir is removed afterwards" {
  bash "${PLUGIN}" managed >/dev/null
  [ -z "$(find "${XDG_CACHE_HOME}/chezmoi-agent" -mindepth 1 -maxdepth 1 -name 'run.*' -print -quit)" ]
}

@test "GIVEN the cache dir can't be written (an agent sandbox) EXPECT the run uses a private temp dir" {
  mkdir -p "${XDG_CACHE_HOME}"
  chmod 500 "${XDG_CACHE_HOME}"
  run bash "${PLUGIN}" apply
  chmod 700 "${XDG_CACHE_HOME}"
  [ "${status}" -eq 0 ]
  [[ ${output} == *"rendered into ${TMPDIR}/chezmoi-agent."* ]] || false
}

@test "GIVEN other chezmoi-agent.* entries in TMPDIR EXPECT reset removes only its run dirs" {
  mkdir -p "${TMPDIR}/chezmoi-agent.backup" "${TMPDIR}/chezmoi-agent.Zz99Yy"
  printf 'keep\n' >"${TMPDIR}/chezmoi-agent.log"
  run bash "${PLUGIN}" reset
  [ "${status}" -eq 0 ]
  [ -f "${TMPDIR}/chezmoi-agent.log" ]
  [ -d "${TMPDIR}/chezmoi-agent.backup" ]
  [ -d "${TMPDIR}/chezmoi-agent.Zz99Yy" ]
}

@test "GIVEN a chezmoi-agent.backup/home dir in TMPDIR EXPECT reset keeps it but removes real runs" {
  mkdir -p "${XDG_CACHE_HOME}"
  : >"${XDG_CACHE_HOME}/chezmoi-agent"
  bash "${PLUGIN}" apply 2>/dev/null
  run_dir="$(find "${TMPDIR}" -mindepth 1 -maxdepth 1 -name 'chezmoi-agent.*' -type d | head -1)"
  [ -n "${run_dir}" ]
  mkdir -p "${TMPDIR}/chezmoi-agent.backup/home"
  printf 'keep\n' >"${TMPDIR}/chezmoi-agent.backup/home/sentinel"
  run bash "${PLUGIN}" reset
  [ "${status}" -eq 0 ]
  [ ! -e "${run_dir}" ]
  [ -f "${TMPDIR}/chezmoi-agent.backup/home/sentinel" ]
}

@test "GIVEN a cache reset can't clear EXPECT reset still removes TMPDIR runs and fails" {
  mkdir -p "${XDG_CACHE_HOME}/chezmoi-agent/run.Ab12Cd/home"
  : >"${XDG_CACHE_HOME}/chezmoi-agent/run.Ab12Cd/.chezmoi-agent-run"
  chmod 500 "${XDG_CACHE_HOME}/chezmoi-agent"
  bash "${PLUGIN}" apply 2>/dev/null
  run_dir="$(find "${TMPDIR}" -mindepth 1 -maxdepth 1 -name 'chezmoi-agent.*' -type d | head -1)"
  [ -n "${run_dir}" ]
  run bash "${PLUGIN}" reset
  chmod 700 "${XDG_CACHE_HOME}/chezmoi-agent"
  [ "${status}" -ne 0 ]
  [ ! -e "${run_dir}" ]
}

@test "GIVEN a file where the cache dir goes EXPECT reset leaves it alone" {
  mkdir -p "${XDG_CACHE_HOME}"
  printf 'keep\n' >"${XDG_CACHE_HOME}/chezmoi-agent"
  bash "${PLUGIN}" apply 2>/dev/null
  run bash "${PLUGIN}" reset
  [ "${status}" -eq 0 ]
  [ "$(cat "${XDG_CACHE_HOME}/chezmoi-agent")" = keep ]
}

@test "GIVEN unmarked entries in the cache dir EXPECT reset keeps them and removes runs" {
  bash "${PLUGIN}" apply 2>/dev/null
  mkdir -p "${XDG_CACHE_HOME}/chezmoi-agent/run.backup"
  printf 'keep\n' >"${XDG_CACHE_HOME}/chezmoi-agent/notes"
  run bash "${PLUGIN}" reset
  [ "${status}" -eq 0 ]
  [ -f "${XDG_CACHE_HOME}/chezmoi-agent/notes" ]
  [ -d "${XDG_CACHE_HOME}/chezmoi-agent/run.backup" ]
  [ -z "$(find "${XDG_CACHE_HOME}/chezmoi-agent" -name .chezmoi-agent-run -print -quit)" ]
}

@test "GIVEN aged unmarked entries in the cache dir EXPECT a run prunes only old marked runs" {
  base="${XDG_CACHE_HOME}/chezmoi-agent"
  mkdir -p "${base}/run.backup" "${base}/run.Ab12Cd/home"
  printf 'keep\n' >"${base}/run.backup/sentinel"
  printf 'keep\n' >"${base}/run.notes"
  : >"${base}/run.Ab12Cd/.chezmoi-agent-run"
  touch -t 202001010000 "${base}/run.backup" "${base}/run.notes" "${base}/run.Ab12Cd"
  run bash "${PLUGIN}" managed
  [ "${status}" -eq 0 ]
  [ -f "${base}/run.backup/sentinel" ]
  [ -f "${base}/run.notes" ]
  [ ! -e "${base}/run.Ab12Cd" ]
}

@test "GIVEN verify EXPECT a refusal, since every run starts from an empty scratch home" {
  run bash "${PLUGIN}" verify
  [ "${status}" -eq 2 ]
  [[ ${output} == *"'verify' isn't supported"* ]] || false
}

@test "GIVEN an apply that fails EXPECT no rendered message and no kept run" {
  mkdir -p "${TEST_TMPDIR}/badsrc"
  printf '{{ fail "boom" }}\\n' >"${TEST_TMPDIR}/badsrc/dot_bad.tmpl"
  CHEZMOI_AGENT_SOURCE="${TEST_TMPDIR}/badsrc" run bash "${PLUGIN}" apply
  [ "${status}" -ne 0 ]
  [[ ${output} != *"rendered into"* ]] || false
  [ -z "$(find "${XDG_CACHE_HOME}/chezmoi-agent" "${TMPDIR}" -mindepth 1 -maxdepth 1 -name 'run.*' -o -mindepth 1 -maxdepth 1 -name 'chezmoi-agent.*' 2>/dev/null)" ]
}

@test "GIVEN a private scriptTempDir in the user config EXPECT chezmoi-agent writes scripts to its own scratch dir" {
  run bash "${PLUGIN}" apply
  [ "${status}" -eq 0 ]
  work="$(dirname "$(agent_home)")"
  run /usr/bin/python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("scriptTempDir", ""))' "${work}/config.json"
  [ "${output}" = "${work}/scripts" ]
}
