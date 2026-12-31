#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../../../helpers/chezmoi"

# The nono profile Claude agents run in. It must open the same home paths as
# Claude's own sandbox (agent_sandbox.toml) and nothing that holds a secret,
# and route each token through nono's proxy under the env var names the
# launcher and Claude's settings expect.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEMPLATE="${REPO_ROOT}/home/private_dot_config/nono/profiles/claude-agent.json.tmpl"
  DATA="${REPO_ROOT}/home/.chezmoidata/agent_sandbox.toml"
  CHEZMOI_BIN="$(command -v chezmoi)"
  FAKE_HOME="${BATS_TEST_TMPDIR}/home"
  PROFILE="${BATS_TEST_TMPDIR}/claude-agent.json"
  mkdir -p "${FAKE_HOME}/.config/mise"
  # One file and one folder from the read list, so both lists get an entry.
  : >"${FAKE_HOME}/.zshenv"
}

# Renders a template from the source in a scratch home with its own minimal
# chezmoi config, so the user's config and home don't leak into the result.
# $1 is the 1Password mode, $2 is personal (true/false), $3 is PATH.
render() {
  local template="$1" mode="$2" personal="$3" path="$4"
  local config="${BATS_TEST_TMPDIR}/chezmoi.toml"
  # The fake op in helpers/bin stands in for Homebrew's 1password-cli cask.
  printf '[onepassword]\nmode = "%s"\n[data]\npersonal = %s\ntransient = false\nshell = "zsh"\n[data.agent_sandbox.nono]\nop_dirs = ["%s/"]\n' \
    "${mode}" "${personal}" "$(realpath "${CHEZMOI_HELPERS_DIR}/bin")" >"${config}"
  HOME="${FAKE_HOME}" CHEZMOI_SOURCE_CHECK=off PATH="${path}" \
    "${CHEZMOI_BIN}" execute-template --config "${config}" --source "${REPO_ROOT}" <"${template}"
}

# The fake op in helpers/bin answers every 1Password lookup.
render_profile() {
  render "${TEMPLATE}" account true "${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin" >"${PROFILE}"
}

# Prints the agent_sandbox data as JSON.
sandbox_data() {
  python3 -I -c 'import json, sys, tomllib; print(json.dumps(tomllib.load(open(sys.argv[1], "rb"))["agent_sandbox"]))' "${DATA}"
}

@test "GIVEN the rendered profile EXPECT valid JSON that extends the default profile" {
  render_profile
  run jq -e '.extends == "default" and .meta.name == "claude-agent"' "${PROFILE}"
  [ "${status}" -eq 0 ]
}

@test "GIVEN the agent_sandbox read list EXPECT every entry nono doesn't deny is readable" {
  render_profile
  run python3 -I -c '
import json, sys
data = json.load(sys.stdin)
fs = json.load(open(sys.argv[1]))["filesystem"]
granted = set(fs.get("read", []) + fs.get("read_file", []))
nono = data["nono"]
def denied(p):
    return any(p == d or p.startswith(d.rstrip("/") + "/") for d in nono["deny"])
wanted = [p for p in data["work_dirs"] + data["read"] if not denied(p)]
wanted += nono["read"] + nono["read_file"]
for p in wanted:
    if "$HOME/" + p not in granted:
        print("missing:", p)
' "${PROFILE}" <<<"$(sandbox_data)"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "GIVEN a read entry that is a file EXPECT it is granted with read_file" {
  render_profile
  run jq -e '(.filesystem.read_file | index("$HOME/.zshenv")) and (.filesystem.read | index("$HOME/.config/mise"))' "${PROFILE}"
  [ "${status}" -eq 0 ]
}

# Prints each secret path (relative to ~) that a grant in the profile reaches
# and no deny covers.
exposed() {
  python3 -I - "${PROFILE}" "${FAKE_HOME}" "$@" <<'PY'
import json, sys
fs = json.load(open(sys.argv[1]))["filesystem"]
home = sys.argv[2]
def rel(p):
    p = p.replace("$HOME", home, 1)
    return p[len(home) + 1:] if p.startswith(home + "/") else None
def under(path, root):
    return root is not None and (path == root or path.startswith(root.rstrip("/") + "/"))
granted = [rel(p) for k in ("read", "read_file", "allow", "allow_file", "write", "unix_socket") for p in fs.get(k, [])]
denied = [rel(p) for p in fs.get("deny", [])]
for secret in sys.argv[3:]:
    if any(under(secret, g) for g in granted) and not any(under(secret, d) for d in denied):
        print(secret)
PY
}

@test "GIVEN the rendered profile EXPECT no known secret file is reachable" {
  render_profile
  run exposed \
    .ssh/id_ed25519 \
    .aws/credentials \
    .config/aws/credentials \
    .saml2aws \
    .config/op/config \
    .config/gh/hosts.yml \
    .config/gh-agent/token \
    .config/git/credentials \
    .git-credentials \
    .codex/auth.json \
    .cursor/mcp.json \
    .config/claude/.claude.json \
    .config/claude/.credentials.json \
    .config/claude/settings.json \
    .config/zsh/.zsh_history \
    .config/chezmoi/age-identities/identities.txt \
    .config/chezmoi/chezmoistate.boltdb \
    .local/state/chezmoi-private/script.sh \
    .config/npm/auth.npmrc \
    .config/npm/npmrc \
    .config/pnpm/rc \
    .config/.bunfig.toml \
    .config/dotnet/.nuget/NuGet/NuGet.Config \
    .kube/config \
    .docker/config.json \
    .cargo/credentials.toml \
    .omp/agent/agent.db \
    .wallaby/key.lic \
    rarreg.key \
    "Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock" \
    Library/Keychains/login.keychain-db
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

# agent-launch grants each session its own clone, Claude config and temp folder.
@test "GIVEN the rendered profile EXPECT it writes only Claude's log cache and a few devices" {
  render_profile
  run jq -c '.filesystem | [.allow, .allow_file, .write]' "${PROFILE}"
  [ "${status}" -eq 0 ]
  [ "${output}" = '[["$HOME/Library/Caches/claude-cli-nodejs"],["/dev/null","/dev/tty","/dev/dtracehelper"],["/dev/fd"]]' ]
}

# That group opens all of /tmp, /var/folders and /dev, which every session and
# host program shares.
@test "GIVEN the rendered profile EXPECT no write access to the shared temp folders" {
  render_profile
  run jq -c '.groups' "${PROFILE}"
  [ "${output}" = '{"exclude":["system_write_macos"]}' ]
}

# Sessions share the cache folder. One that replaced it with a link would choose
# what the next one's grant opens.
@test "GIVEN the shared cache folder EXPECT no session can replace the folder itself" {
  render_profile
  run jq -r '.unsafe_macos_seatbelt_rules[]' "${PROFILE}"
  [ "${output}" = "(deny file-write* (literal \"${FAKE_HOME}/Library/Caches/claude-cli-nodejs\"))" ]
}

# nono skips a folder grant whose path doesn't exist yet.
@test "GIVEN the folder the profile lets agents write EXPECT chezmoi creates it" {
  [ -f "${REPO_ROOT}/home/private_Library/private_Caches/private_claude-cli-nodejs/.keep" ]
}

# nono may start anywhere, ~ included. Even read access there would open
# secrets the allow list leaves out (~/.config/gh/hosts.yml, the chezmoi age
# key), so the launch directory gets no access: the read list covers ~/Projects
# and the launcher grants the session's own repo. A child's "none" inherits the
# base profile's value, and nono's default profile sets none.
@test "GIVEN the rendered profile EXPECT no access to the launch directory" {
  render_profile
  run jq -r '[.extends, (.workdir.access // "none")] | join(" ")' "${PROFILE}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "default none" ]
}

# Your own Claude config holds settings.json hooks a later session outside
# nono would run. Agents get only its installed plugins, read-only.
@test "GIVEN the rendered profile EXPECT your own Claude config only through its plugins, read-only" {
  render_profile
  run jq -r '.filesystem | to_entries[] | .key as $k | .value[] | select(startswith("$HOME/.config/claude")) | "\($k) \(.)"' "${PROFILE}"
  [ "${status}" -eq 0 ]
  [ "${output}" = 'read $HOME/.config/claude/plugins' ]
}

@test "GIVEN the four credential routes EXPECT the contract env var names" {
  render_profile
  run jq -e '
    .network.credentials == ["anthropic", "github_api", "github_mcp", "github_git"]
    and (.network.custom_credentials | (
      .anthropic.env_var == "CLAUDE_CODE_OAUTH_TOKEN"
      and .anthropic.upstream == "https://api.anthropic.com"
      and .github_api.env_var == "GH_TOKEN"
      and .github_api.phantom_format == "ghp_{}"
      and .github_mcp.env_var == "GITHUB_MCP_TOKEN"
      and .github_git.env_var == "GITHUB_GIT_TOKEN"
      and .github_git.inject_mode == "basic_auth"
      and .github_git.credential_key == "cmd://github_git"))' "${PROFILE}"
  [ "${status}" -eq 0 ]
}

@test "GIVEN onepassword.toml EXPECT every op:// reference is built from its Agent vault items" {
  render_profile
  run python3 -I - "${PROFILE}" "${REPO_ROOT}/home/.chezmoidata/onepassword.toml" <<'PY'
import json, sys, tomllib
profile = json.load(open(sys.argv[1]))
op = tomllib.load(open(sys.argv[2], "rb"))["onepassword"]
def ref(key):
    item = op["items"][key]
    return f'op://{op["vaults"][item["vault"]]}/{item["item"]}/{item["fields"]["credential"]}'
routes = profile["network"]["custom_credentials"]
assert routes["anthropic"]["credential_key"] == ref("agent_claude_token"), routes["anthropic"]
assert routes["github_api"]["credential_key"] == ref("agent_github_token"), routes["github_api"]
assert routes["github_mcp"]["credential_key"] == ref("agent_github_token"), routes["github_mcp"]
assert ref("agent_github_token") in profile["credential_capture"]["github_git"]["command"]
PY
  [ "${status}" -eq 0 ]
}

@test "GIVEN op on PATH EXPECT the git credential capture calls it by absolute path" {
  render_profile
  run jq -r '.credential_capture.github_git.command[-1]' "${PROFILE}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${CHEZMOI_HELPERS_DIR}/bin/op" ]
}

# A link in the middle of the chain (here in a repo under ~/Projects) could be
# swapped after the render, so the capture calls the resolved file, not the
# path PATH gave.
@test "GIVEN op reached through a link in an agent-writable folder EXPECT the capture calls the resolved file" {
  mkdir -p "${FAKE_HOME}/Projects/repo/bin" "${BATS_TEST_TMPDIR}/trusted"
  ln -s "${CHEZMOI_HELPERS_DIR}/bin/op" "${FAKE_HOME}/Projects/repo/bin/op"
  ln -s "${FAKE_HOME}/Projects/repo/bin/op" "${BATS_TEST_TMPDIR}/trusted/op"
  render "${TEMPLATE}" account true "${BATS_TEST_TMPDIR}/trusted:/usr/bin:/bin" >"${PROFILE}"
  run jq -r '.credential_capture.github_git.command[-1]' "${PROFILE}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "$(realpath "${CHEZMOI_HELPERS_DIR}/bin/op")" ]
}

# nono runs the git credential capture outside the sandbox. An op an agent can
# replace (in a repo under ~/Projects, or in a temp folder) would run there too.
@test "GIVEN op first on PATH from an agent-writable folder EXPECT the render fails" {
  mkdir -p "${FAKE_HOME}/Projects/repo/bin"
  cp "${CHEZMOI_HELPERS_DIR}/bin/op" "${FAKE_HOME}/Projects/repo/bin/op"
  run render "${TEMPLATE}" account true "${FAKE_HOME}/Projects/repo/bin:${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin"
  [ "${status}" -ne 0 ]
  [[ ${output} == *"agents can't write"* ]] || false
}

@test "GIVEN op linked into an agent-writable folder EXPECT the render fails" {
  mkdir -p "${FAKE_HOME}/Projects/repo/bin" "${BATS_TEST_TMPDIR}/trusted"
  cp "${CHEZMOI_HELPERS_DIR}/bin/op" "${FAKE_HOME}/Projects/repo/bin/op"
  ln -s "${FAKE_HOME}/Projects/repo/bin/op" "${BATS_TEST_TMPDIR}/trusted/op"
  run render "${TEMPLATE}" account true "${BATS_TEST_TMPDIR}/trusted:/usr/bin:/bin"
  [ "${status}" -ne 0 ]
  [[ ${output} == *"agents can't write"* ]] || false
}

# macOS reaches every folder through the Data volume too, and realpath doesn't
# collapse it. APFS also ignores case. Neither may hide a work dir.
@test "GIVEN op linked into a work dir through the Data volume or another case EXPECT the render fails" {
  [[ "$(uname -s)" == Darwin ]] || skip "macOS only"
  local real_home target
  mkdir -p "${FAKE_HOME}/Projects/repo/bin" "${BATS_TEST_TMPDIR}/data" "${BATS_TEST_TMPDIR}/case"
  cp "${CHEZMOI_HELPERS_DIR}/bin/op" "${FAKE_HOME}/Projects/repo/bin/op"
  real_home="$(realpath "${FAKE_HOME}")"
  ln -s "/System/Volumes/Data${real_home}/Projects/repo/bin/op" "${BATS_TEST_TMPDIR}/data/op"
  run render "${TEMPLATE}" account true "${BATS_TEST_TMPDIR}/data:/usr/bin:/bin"
  [ "${status}" -ne 0 ]
  [[ ${output} == *"agents can't write"* ]] || false
  target="$(printf '%s' "${real_home}/Projects/repo/bin/op" | tr '[:lower:]' '[:upper:]')"
  ln -s "${target}" "${BATS_TEST_TMPDIR}/case/op"
  run render "${TEMPLATE}" account true "${BATS_TEST_TMPDIR}/case:/usr/bin:/bin"
  [ "${status}" -ne 0 ]
  [[ ${output} == *"agents can't write"* ]] || false
}

# The check itself runs outside any sandbox, so it may not run a realpath an
# agent could plant earlier on PATH.
@test "GIVEN a realpath in an agent-writable folder first on PATH EXPECT the render never runs it" {
  mkdir -p "${FAKE_HOME}/Projects/repo/bin"
  printf '#!/bin/sh\n: >"%s"\nexec /bin/realpath "$@"\n' "${BATS_TEST_TMPDIR}/ran" >"${FAKE_HOME}/Projects/repo/bin/realpath"
  chmod +x "${FAKE_HOME}/Projects/repo/bin/realpath"
  render "${TEMPLATE}" account true "${FAKE_HOME}/Projects/repo/bin:${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin" >"${PROFILE}"
  [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
}

# A writable root can itself be a link (here Claude's cache), and PATH can
# name its target directly. Only the trusted install folders are accepted.
@test "GIVEN op in the target of a linked writable folder EXPECT the render fails" {
  mkdir -p "${FAKE_HOME}/Library/Caches" "${BATS_TEST_TMPDIR}/cache"
  ln -s "${BATS_TEST_TMPDIR}/cache" "${FAKE_HOME}/Library/Caches/claude-cli-nodejs"
  cp "${CHEZMOI_HELPERS_DIR}/bin/op" "${BATS_TEST_TMPDIR}/cache/op"
  run render "${TEMPLATE}" account true "${BATS_TEST_TMPDIR}/cache:/usr/bin:/bin"
  [ "${status}" -ne 0 ]
  [[ ${output} == *"agents can't write"* ]] || false
}

# chezmoi-agent renders into a scratch home with its fake op first on PATH and
# never touches the real profile, so the default op_dirs mustn't stop it.
@test "GIVEN a chezmoi-agent render with the default op_dirs EXPECT the profile renders" {
  local config="${BATS_TEST_TMPDIR}/agent.toml"
  printf '[onepassword]\nmode = "account"\n[data]\npersonal = true\ntransient = false\nshell = "zsh"\nchezmoiAgent = true\n' >"${config}"
  HOME="${FAKE_HOME}" CHEZMOI_SOURCE_CHECK=off PATH="${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin" \
    "${CHEZMOI_BIN}" execute-template --config "${config}" --source "${REPO_ROOT}" <"${TEMPLATE}" >"${PROFILE}"
  run jq -e '.meta.name == "claude-agent"' "${PROFILE}"
  [ "${status}" -eq 0 ]
}

# nono would grant a link's target. A writable path linked into your own
# Claude config (or anything else) would let agents write there.
@test "GIVEN a writable path or a folder above it is a symlink EXPECT the render fails" {
  local link
  for link in Library/Caches/claude-cli-nodejs Library/Caches Library .config; do
    rm -rf "${FAKE_HOME}/.config" "${FAKE_HOME}/Library" "${BATS_TEST_TMPDIR}/target"
    mkdir -p "${BATS_TEST_TMPDIR}/target" "${FAKE_HOME}/.config/agent-sandbox" "${FAKE_HOME}/Library/Caches"
    rm -rf "${FAKE_HOME:?}/${link}"
    ln -s "${BATS_TEST_TMPDIR}/target" "${FAKE_HOME}/${link}"
    run render "${TEMPLATE}" account true "${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin"
    [ "${status}" -ne 0 ] || { echo "rendered with ${link} linked" >&2; false; }
    [[ ${output} == *"is a symlink"* ]] || false
  done
}

# The profile holds the command nono runs outside the sandbox. Linked into a
# repo an agent can write, it could be swapped.
@test "GIVEN the profile or a folder above it is a symlink EXPECT the render fails" {
  local link
  for link in .config/nono .config/nono/profiles .config/nono/profiles/claude-agent.json; do
    rm -rf "${FAKE_HOME}/.config/nono" "${BATS_TEST_TMPDIR}/target"
    mkdir -p "${BATS_TEST_TMPDIR}/target" "${FAKE_HOME}/.config/nono/profiles"
    rm -rf "${FAKE_HOME:?}/${link}"
    ln -s "${BATS_TEST_TMPDIR}/target" "${FAKE_HOME}/${link}"
    run render "${TEMPLATE}" account true "${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin"
    [ "${status}" -ne 0 ] || { echo "rendered with ${link} linked" >&2; false; }
    [[ ${output} == *"is a symlink"* ]] || false
  done
}

@test "GIVEN no op on PATH EXPECT the render fails and says why" {
  run render "${TEMPLATE}" account true /usr/bin:/bin
  [ "${status}" -ne 0 ]
  [[ ${output} == *"needs the 1Password CLI (op)"* ]] || false
}

@test "GIVEN the rendered profile EXPECT the sandbox environment" {
  render_profile
  run jq -e --arg gh "${FAKE_HOME}/.config/agent-sandbox/gh" '
    .environment.set_vars == {
      "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
      "GH_CONFIG_DIR": $gh,
      "GH_NO_UPDATE_NOTIFIER": "1",
      "MISE_OFFLINE": "1"
    }
    and (.environment.allow_vars | index("CLAUDE_CONFIG_DIR"))' "${PROFILE}"
  [ "${status}" -eq 0 ]
}

@test "GIVEN Claude's allowed domains and the nono extras EXPECT them all in allow_domain" {
  render_profile
  run python3 -I -c '
import json, sys
data = json.load(sys.stdin)
net = json.load(open(sys.argv[1]))["network"]
assert net["network_profile"] == "claude-code"
assert net["allow_domain"] == data["allowed_domains"] + data["nono"]["allow_domain"], net["allow_domain"]
assert "api.githubcopilot.com" in net["allow_domain"] and "mcp.cloudflare.com" in net["allow_domain"]
' "${PROFILE}" <<<"$(sandbox_data)"
  [ "${status}" -eq 0 ]
}

# gh verifies TLS only against the macOS trust store, so the proxy CA must be
# a trusted one. Its validity matches the launcher's --proxy-ca-validity 90.
@test "GIVEN the rendered profile EXPECT a Keychain-trusted proxy CA valid for 90 days" {
  render_profile
  run jq -c '.network.tls_intercept' "${PROFILE}"
  [ "${status}" -eq 0 ]
  [ "${output}" = '{"ca_lifecycle":"trusted","ca_validity":"90d"}' ]
}

# Claude's own sandbox lists its hosts in its settings template. Both lists
# must name the same hosts.
@test "GIVEN Claude's settings template EXPECT its allowed domains match agent_sandbox.allowed_domains" {
  run python3 -I -c '
import json, re, sys
data = json.load(sys.stdin)
text = open(sys.argv[1]).read()
block = re.search(r"\"allowedDomains\": \[(.*?)\]", text, re.S).group(1)
domains = re.findall(r"\"([^\"]+)\"", block)
assert sorted(domains) == sorted(data["allowed_domains"]), (domains, data["allowed_domains"])
' "${REPO_ROOT}/home/.chezmoitemplates/claude_code_settings.json.tmpl" <<<"$(sandbox_data)"
  [ "${status}" -eq 0 ]
}

# nono validates the profile when it is installed. NONO_BIN points the test at
# another build, such as a trial binary.
@test "GIVEN nono is installed EXPECT it validates the rendered profile" {
  local nono="${NONO_BIN:-$(command -v nono || true)}"
  [[ -n ${nono} && -x ${nono} ]] || skip "nono is not installed"
  render_profile
  run env -u XDG_RUNTIME_DIR "${nono}" profile validate "${PROFILE}"
  [ "${status}" -eq 0 ]
  [[ ${output} == *"Result: valid"* ]] || false
}

# Only personal Macs in 1Password account mode can read the agent tokens.
ignores_profile() {
  printf '%s\n' "${output}" | grep -qx '.config/nono/profiles/claude-agent.json'
}

@test "GIVEN a personal Mac in account mode EXPECT the profile is managed" {
  run render "${REPO_ROOT}/home/.chezmoiignore" account true "${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin"
  [ "${status}" -eq 0 ]
  ! ignores_profile
}

@test "GIVEN a work Mac EXPECT the profile and the agent gh config are ignored" {
  run render "${REPO_ROOT}/home/.chezmoiignore" account false "${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin"
  [ "${status}" -eq 0 ]
  ignores_profile
  printf '%s\n' "${output}" | grep -qx '.config/agent-sandbox/gh'
  printf '%s\n' "${output}" | grep -qx '.config/agent-sandbox/claude'
}

@test "GIVEN a personal Mac with a service account EXPECT the profile is ignored" {
  run render "${REPO_ROOT}/home/.chezmoiignore" service true "${CHEZMOI_HELPERS_DIR}/bin:/usr/bin:/bin"
  [ "${status}" -eq 0 ]
  ignores_profile
}
