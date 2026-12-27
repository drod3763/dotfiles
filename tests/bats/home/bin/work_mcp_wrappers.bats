#!/usr/bin/env bats

# The wrappers work Macs start MCP servers with. security, curl and Node's
# server script are stand-ins; each logs its arguments, which is what a process
# list would show.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../../helpers/chezmoi"
load "${BATS_TEST_DIRNAME}/../../helpers/mcp_pins"

GITHUB=bin/executable_work-github-mcp-headers.tmpl
LAUNCHDARKLY=bin/executable_work-launchdarkly-mcp.tmpl

setup() {
  mcp_pins_setup
  BIN="${BATS_TEST_TMPDIR}/bin"
  export ARGV_LOG="${BATS_TEST_TMPDIR}/argv" CURL_STDIN="${BATS_TEST_TMPDIR}/curl-stdin"
  mkdir -p "${BIN}"
  : >"${ARGV_LOG}"
  cat >"${BIN}/security" <<'SH'
#!/bin/bash
printf 'security %s\n' "$*" >>"${ARGV_LOG}"
[[ ${SECURITY_EXIT:-0} -eq 0 ]] || exit "${SECURITY_EXIT}"
printf '%s\n' "${FAKE_TOKEN-mock_token-1}"
SH
  cat >"${BIN}/curl" <<'SH'
#!/bin/bash
printf 'curl %s\n' "$*" >>"${ARGV_LOG}"
cat >"${CURL_STDIN}"
printf '%s' "${HTTP_STATUS:-200}"
exit "${CURL_EXIT:-0}"
SH
  chmod +x "${BIN}/security" "${BIN}/curl"
}

# wrapper TEMPLATE: renders it for a work Mac, with the stand-ins.
wrapper() {
  render "${1}" false | sed -e "s|/usr/bin/security|${BIN}/security|" -e "s|/usr/bin/curl|${BIN}/curl|" >"${BIN}/wrapper"
  chmod +x "${BIN}/wrapper"
}

# Puts a real Node and a stand-in server where the pinned ones would be.
fake_server() {
  local installs entry node
  if ! node="$(command -v node)" || ! "${node}" --version >/dev/null 2>&1; then
    [[ -z "${CI:-}" ]] || return 1
    skip "needs node"
  fi
  installs="$(mise_data_dir)/installs"
  entry="${installs}/$(mcp_pins | jq -r '"npm-launchdarkly-mcp-server/\(.servers.launchdarkly.version)/node_modules/\(.servers.launchdarkly | .package + "/" + .entry)"')"
  mkdir -p "$(dirname "${entry}")" "${installs}/node/$(mcp_pins | jq -r .node_major)/bin"
  printf '{"type":"module"}\n' >"$(dirname "${entry}")/package.json"
  # Reports what the server sees, and what the process list shows for it.
  cat >"${entry}" <<'JS'
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
let ps = ""; // Stays empty where a sandbox blocks ps.
try {
  ps = execFileSync("/bin/ps", ["-ww", "-o", "args=", "-p", String(process.pid)], { encoding: "utf8" });
} catch {}
console.log(JSON.stringify({
  args: process.argv.slice(2), cwd: process.cwd(), stdin: readFileSync(0, "utf8"),
  shown: ps.includes("mock_token"), listed: ps.includes("--scope"),
  env: JSON.stringify(process.env).includes("mock_token"),
}));
JS
  # A script, not a link, so a version manager's shim still works.
  printf '#!/bin/bash\nexec %q "$@"\n' "${node}" >"${installs}/node/$(mcp_pins | jq -r .node_major)/bin/node"
  chmod +x "${installs}/node/"*/bin/node
}

@test "GIVEN a token in the Keychain EXPECT the GitHub header and no token in any argument" {
  wrapper "${GITHUB}"
  run --separate-stderr "${BIN}/wrapper"
  [[ "${status}" -eq 0 ]] || false
  jq -e '. == {"Authorization": "Bearer mock_token-1"}' <<<"${output}"
  [[ "$(cat "${CURL_STDIN}")" == "Authorization: Bearer mock_token-1" ]] || false
  grep -Fxq 'security find-generic-password -a chezmoi -s dotfiles-mcp-github -w' "${ARGV_LOG}"
  run ! grep -F mock_token "${ARGV_LOG}"
}

@test "GIVEN a token in the Keychain EXPECT LaunchDarkly gets it inside Node only" {
  fake_server
  wrapper "${LAUNCHDARKLY}"
  run --separate-stderr "${BIN}/wrapper" <<<'mcp message'
  echo "${output} ${stderr}"
  [[ "${status}" -eq 0 ]] || false
  jq -e '.args == ["start", "--scope", "read", "--api-key", "mock_token-1"]' <<<"${output}"
  jq -e '.stdin == "mcp message\n" and .cwd == "/"' <<<"${output}"
  jq -e '.shown == false and .env == false' <<<"${output}"
  jq -e '.listed == true' <<<"${output}" || skip "ps doesn't work in this sandbox"
  [[ "$(cat "${CURL_STDIN}")" == "Authorization: mock_token-1" ]] || false
  run ! grep -F mock_token "${ARGV_LOG}"
}

@test "GIVEN no usable token EXPECT an error naming the 1Password item and chezmoi apply" {
  local template vars item
  for template in "${GITHUB}" "${LAUNCHDARKLY}"; do
    wrapper "${template}"
    item='"github" (op://ylehyg24v4ktnhshngeyvl4fye/pwe3o2nzdxbccxtx5uyueegqdu/'
    [[ "${template}" == "${GITHUB}" ]] || item='"work_domain" (op://ydxim6il3bd3reztx5kioejcmu/wuo6jezj45c2bdzyttgfvxygzu/launchdarkly reader token)'
    # Missing, locked, empty, malformed and rejected.
    for vars in SECURITY_EXIT=44 SECURITY_EXIT=36 FAKE_TOKEN= 'FAKE_TOKEN=mock_token"x' HTTP_STATUS=401; do
      run --separate-stderr env "${vars}" "${BIN}/wrapper"
      echo "${template} ${vars}: ${stderr}"
      [[ "${status}" -eq 1 && -z "${output}" ]] || false
      [[ "${stderr}" == *"1Password item ${item}"* && "${stderr}" == *"chezmoi apply"* ]] || false
      [[ "${stderr}" != *mock_token* ]] || false
    done
  done
}

@test "GIVEN the token check can't get an answer EXPECT the server to start anyway" {
  wrapper "${GITHUB}"
  for vars in "HTTP_STATUS=000 CURL_EXIT=28" "HTTP_STATUS=503"; do
    # shellcheck disable=SC2086 # Two assignments.
    run --separate-stderr env ${vars} "${BIN}/wrapper"
    [[ "${status}" -eq 0 && "${output}" == *Bearer* ]] || false
  done
}

@test "GIVEN the wrappers EXPECT every program called by absolute path" {
  wrapper "${GITHUB}"
  PATH=/nonexistent run "${BIN}/wrapper"
  # The stand-in curl needs PATH itself, so only the wrapper's own lookups count.
  [[ "${output}" != *"wrapper: line"*"command not found"* ]] || false
}

@test "GIVEN the rendered wrappers EXPECT shellcheck to pass" {
  command -v shellcheck >/dev/null || skip "needs shellcheck"
  for template in "${GITHUB}" "${LAUNCHDARKLY}"; do
    render "${template}" false >"${BATS_TEST_TMPDIR}/rendered.sh"
    shellcheck "${BATS_TEST_TMPDIR}/rendered.sh"
  done
}

@test "GIVEN a personal machine EXPECT no wrappers" {
  for template in "${GITHUB}" "${LAUNCHDARKLY}"; do
    run --separate-stderr render "${template}" true
    [[ "${status}" -eq 0 && -z "${output}" ]] || false
  done
}
