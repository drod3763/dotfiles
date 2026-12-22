#!/usr/bin/env bats

# Agents read only the paths agent_sandbox.toml lists. None of them may reach a
# file that holds a secret.

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
}

# Prints each secret path (relative to ~) that a listed path exposes.
exposed() {
  python3 - "${REPO_ROOT}/home/.chezmoidata/agent_sandbox.toml" "$@" <<'PY'
import sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))["agent_sandbox"]
readable = data["work_dirs"] + data["read"] + data.get("claude_read", [])
denied = data.get("deny", [])

def under(path, root):
    return path == root or path.startswith(root.rstrip("/") + "/")

for secret in sys.argv[2:]:
    if any(under(secret, r) for r in readable) and not any(under(secret, d) for d in denied):
        print(secret)
PY
}

@test "GIVEN the allow list EXPECT no known secret file is readable" {
  run exposed \
    .config/chezmoi/age-identities/identities.txt \
    .config/chezmoi/chezmoistate.boltdb \
    .local/state/chezmoi-private/script.sh \
    .config/aws/credentials \
    .aws/credentials \
    .saml2aws \
    .config/npm/auth.npmrc \
    .config/npm/npmrc \
    .config/.bunfig.toml \
    .config/dotnet/.nuget/NuGet/NuGet.Config \
    .kube/config \
    .ssh/id_ed25519 \
    .codex/auth.json \
    .cursor/mcp.json \
    .config/claude/.claude.json \
    .config/claude/.credentials.json \
    .config/claude/settings.json \
    .config/gh/hosts.yml \
    .config/git/credentials \
    .git-credentials \
    .config/op/config \
    .omp/agent/agent.db \
    .cargo/credentials.toml \
    .docker/config.json \
    .wallaby/key.lic \
    rarreg.key
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "GIVEN cargo registry tokens EXPECT they stay hidden" {
  run exposed .cargo/credentials .cargo/credentials.toml .cargo/config.toml
  [ -z "${output}" ]
}

# Prints each required path (relative to ~) the allow list doesn't cover.
hidden() {
  python3 - "${REPO_ROOT}/home/.chezmoidata/agent_sandbox.toml" "$@" <<'PY'
import sys, tomllib
data = tomllib.load(open(sys.argv[1], "rb"))["agent_sandbox"]
readable = data["work_dirs"] + data["read"] + data.get("claude_read", [])
for path in sys.argv[2:]:
    if not any(path == r or path.startswith(r.rstrip("/") + "/") for r in readable):
        print(path)
PY
}

# Agent shells rely on these to load the agent token and put the chezmoi shim
# first on PATH (.zprofile redoes that after macOS login shells reorder PATH).
@test "GIVEN the allow list EXPECT the agent shell setup files are readable" {
  run hidden .zshenv .config/zsh/.zprofile .config/gh-agent/token .local/shims/chezmoi
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}
