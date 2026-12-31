"""Checks rendered agent config against the security rules.

Usage: agent_config_rules.py <rule> <rendered-dir> <home> <repo-root> [allow-list]

<rendered-dir> holds a personal/ and a work/ folder, as agent_config_rules.bats
renders them, and <home> is the home directory they were rendered for. Prints
one line per violation and exits 1 if there are any. What's allowed comes from
tests/bats/home/agent_config_allowlist.toml, unless a test passes its own.
"""

import json
import os
import re
import shlex
import subprocess
import sys
import tomllib
from pathlib import Path

RULE, RENDERED, HOME, REPO = sys.argv[1], Path(sys.argv[2]), sys.argv[3], Path(sys.argv[4])
PROFILES = ("personal", "work")
# As mise_data_dir.tmpl sets it.
MISE_DATA = "Library/Application Support/mise" if sys.platform == "darwin" else ".local/share/mise"
ALLOW_LIST = Path(sys.argv[5]) if len(sys.argv) > 5 else REPO / "tests/bats/home/agent_config_allowlist.toml"
ALLOWED = tomllib.loads(ALLOW_LIST.read_text())
SANDBOX_DATA = tomllib.loads((REPO / "home/.chezmoidata/agent_sandbox.toml").read_text())["agent_sandbox"]

TOKEN = re.compile(
    r"(?<![A-Za-z0-9])(?:gh[pousr]_[A-Za-z0-9]|github_pat_|sk-[A-Za-z0-9]|xox[a-z]-|(?:AKIA|ASIA)[A-Z0-9]{16})"
)


def fake_op_secrets():
    """The secrets the fake op returns, with their labels. One in the output
    means that a real apply writes the real token there, whatever its format."""
    out = subprocess.run(
        [REPO / "tests/bats/helpers/bin/op", "item", "get", "any"], check=True, capture_output=True, text=True
    ).stdout
    return {f["value"]: f["label"] for f in json.loads(out)["fields"] if f["label"] not in ("email", "username")}


SECRETS = fake_op_secrets()


def load(profile, name):
    return json.loads((RENDERED / profile / name).read_text())


def tidy(value):
    """Writes the home directory, mise's data folder and 1Password values the way
    the allow list does. Each secret keeps its label, so one can't stand in for
    another."""
    if isinstance(value, dict):
        return {k: tidy(v) for k, v in value.items()}
    if isinstance(value, list):
        return [tidy(v) for v in value]
    if isinstance(value, str):
        value = value.replace(f"{HOME}/{MISE_DATA}", "<mise>").replace(HOME, "~")
        for secret, label in SECRETS.items():
            value = value.replace(secret, f"<1password: {label}>")
    return value


def compare(label, got, want):
    """Violations for two lists that must hold the same entries."""
    got, want = got or [], want or []
    yield from (f"{label}: {g!r} isn't allowed" for g in got if g not in want)
    yield from (f"{label}: {w!r} is missing" for w in want if w not in got)


def expected_allow_write():
    paths = [f"~/{d}" for d in SANDBOX_DATA["write_dirs"]] + ALLOWED["sandbox"]["extra_allow_write"]
    if sys.platform == "darwin":
        temp = subprocess.run(
            ["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], check=True, capture_output=True, text=True
        ).stdout.strip()
        paths += [p.replace("<darwin-user-temp-dir>", temp) for p in ALLOWED["sandbox"]["extra_allow_write_macos"]]
    return paths


def under(path, root):
    # macOS volumes ignore case by default.
    path, root = path.casefold(), root.casefold().rstrip("/")
    return path == root or path.startswith(root + "/")


def hook_problem(command, writable):
    """Why a hook command isn't safe, or None. It must be one program, plain
    arguments and at most a trailing "|| exit <n>"."""
    if re.search(r"[\n\r$`\\]", command):
        return "uses shell expansion, an escape or more than one line"
    lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
    lexer.commenters = ""
    try:
        words = list(lexer)
    except ValueError:
        return "doesn't parse"
    if len(words) > 3 and words[-3:-1] == ["||", "exit"] and words[-1].isdigit():
        words = words[:-3]
    if not words:
        return "is empty"
    program, args = words[0], words[1:]
    if not all(re.fullmatch(r"[A-Za-z0-9_=:.,@-]+", a) for a in args):
        return "has an argument that isn't a plain word (a path or shell syntax)"
    if program != os.path.normpath(program):
        return "doesn't name its program by a plain absolute path"
    if any(under(program, w.replace("~", HOME, 1)) for w in writable):
        return "runs a program agents can write"
    if program.startswith(f"{HOME}/.config/claude/plugins/"):
        return None
    if os.path.dirname(program) != f"{HOME}/bin":
        return "runs a program outside ~/bin and the plugin folders"
    # A symlink_ entry could point into a repo, so only a real file counts.
    name = re.compile(rf"(?:private_|readonly_)*executable_{re.escape(os.path.basename(program))}(?:\.tmpl)?")
    if not any(name.fullmatch(f.name) for f in (REPO / "home/bin").iterdir()):
        return "runs a program that home/bin doesn't manage"
    return None


def hooks(profile):
    settings = load(profile, "settings.json")
    writable = settings["sandbox"]["filesystem"]["allowWrite"] + expected_allow_write()
    # A session writes the project it starts in, whichever that is.
    writable += [f"~/{d}" for d in SANDBOX_DATA["work_dirs"]]
    for event, groups in settings.get("hooks", {}).items():
        for group in groups:
            for hook in group["hooks"]:
                if hook.get("type") != "command":
                    yield f"{event} hook has type {hook.get('type')!r}, not 'command'"
                    continue
                problem = hook_problem(hook["command"], writable)
                if problem:
                    yield f"{event} hook {tidy(hook['command'])!r} {problem}"
    # Everything else in the settings that runs a command.
    for key in ("statusLine", "subagentStatusLine", "fileSuggestion", "apiKeyHelper", "otelHeadersHelper",
                "awsAuthRefresh", "awsCredentialExport", "gcpAuthRefresh"):
        value = settings.get(key)
        command = value.get("command") if isinstance(value, dict) else value
        if tidy(command) != ALLOWED["command_settings"].get(key):
            yield f"{key} runs {tidy(command)!r}, not the reviewed command"


def broad(rule):
    """A Bash rule with nothing but wildcards, or a bare tool wildcard."""
    match = re.fullmatch(r"\s*(\w+|\*)\s*(?:\((.*)\))?\s*", rule, re.S)
    return bool(match) and match[1] in ("Bash", "*") and not re.search(r"[^\s*:]", match[2] or "")


def sandbox(profile):
    settings = load(profile, "settings.json")
    box = settings.get("sandbox", {})
    files = box.get("filesystem", {})
    if box.get("enabled") is not True:
        yield "sandbox.enabled isn't true"
    yield from compare("sandbox.excludedCommands", tidy(box.get("excludedCommands")), ALLOWED["sandbox"]["excluded_commands"])
    yield from compare("sandbox.filesystem.allowWrite", files.get("allowWrite"), expected_allow_write())
    yield from compare("sandbox.filesystem.denyRead", files.get("denyRead"), [f"~/{d}" for d in SANDBOX_DATA["deny"]])
    # An extra denyWrite entry only narrows access, so just the ones that must
    # be there are checked.
    for work_dir in SANDBOX_DATA["work_dirs"]:
        for path in (f"~/{work_dir}/*/.git/hooks", f"~/{work_dir}/*/.git/config"):
            if path not in files.get("denyWrite", []):
                yield f"sandbox.filesystem.denyWrite: {path!r} is missing"

    permissions = settings.get("permissions", {})
    # Sandboxed commands can write these as well.
    yield from compare("permissions.additionalDirectories", permissions.get("additionalDirectories"),
                       [f"{HOME}/{d}" for d in SANDBOX_DATA["write_dirs"]])
    if permissions.get("defaultMode") == "bypassPermissions":
        yield "permissions.defaultMode is bypassPermissions"
    lists = {
        "permissions.allow": (permissions.get("allow", []), ALLOWED["permissions"]["allow"]),
        "autoMode.allow": (settings.get("autoMode", {}).get("allow", []), ALLOWED["permissions"]["auto_mode_allow"]),
    }
    for label, (got, want) in lists.items():
        yield from compare(label, got, want)
        # Even the allow list can't approve one of these.
        yield from (f"{label}: {rule!r} allows every command" for rule in got if broad(rule))


def mcp_servers(profile):
    if load(profile, "settings.json").get("enableAllProjectMcpServers"):
        yield "settings.json: enableAllProjectMcpServers approves any server a repo's .mcp.json defines"
    allowed = ALLOWED["mcp"][profile]
    seen = set()
    for server, config in load(profile, "claude.json")["mcpServers"].items():
        seen.add(server)
        if server not in allowed:
            yield f"claude.json: MCP server {server!r} isn't on the allow list"
        elif tidy(config) != allowed[server]:
            yield f"claude.json: MCP server {server!r} differs from its allow list entry"
        # Checked apart from the allow list, so an entry can't approve it.
        if "url" in config and not config["url"].startswith("https://"):
            yield f"claude.json: MCP server {server!r} has a URL that isn't https"
        if any(re.search(r"\b(?:http|ws)://", str(a), re.I) for a in config.get("args", [])):
            yield f"claude.json: MCP server {server!r} passes an unencrypted URL to its command"
    yield from (f"allow list entry for MCP server {s!r} is unused" for s in allowed if s not in seen)


def marketplaces(profile):
    settings = load(profile, "settings.json")
    markets = settings["extraKnownMarketplaces"]
    rules = ALLOWED["marketplaces"]
    for name, market in markets.items():
        source = market["source"]
        owner = source.get("repo", "").split("/")[0]
        own = source == {"source": "github", "repo": source.get("repo")} and owner in rules["trusted_github_owners"]
        if name in rules["builtin"]:
            yield f"marketplace {name!r} replaces a built-in one"
        elif not own and source != rules["third_party"].get(name):
            yield f"marketplace {name!r} has a source that isn't on the allow list: {json.dumps(source, sort_keys=True)}"
    known = set(markets) | set(rules["builtin"])
    installed = load(profile, "installed_plugins.json")["plugins"]
    for plugin in sorted(set(settings["enabledPlugins"]) | set(installed)):
        if plugin.split("@")[-1] not in known:
            yield f"plugin {plugin!r} comes from an unknown marketplace"
        if plugin not in installed:
            yield f"plugin {plugin!r} has no pinned version"
        for entry in installed.get(plugin, []):
            if not entry.get("version") or not re.fullmatch(r"[0-9a-f]{40}", entry.get("gitCommitSha", "")):
                yield f"plugin {plugin!r} isn't pinned to a version and a full commit SHA"


def unused_marketplaces():
    used = {name for p in PROFILES for name in load(p, "settings.json")["extraKnownMarketplaces"]}
    for name in ALLOWED["marketplaces"]["third_party"]:
        if name not in used:
            yield f"allow list entry for marketplace {name!r} is unused"


def tidy_nono(value):
    """Writes op:// references by their onepassword.toml item, and the op the
    profile resolved, the way the allow list does."""
    if isinstance(value, dict):
        return {k: tidy_nono(v) for k, v in value.items()}
    if isinstance(value, list):
        return [tidy_nono(v) for v in value]
    if value == os.path.realpath(REPO / "tests/bats/helpers/bin/op"):
        return "<op>"
    data = tomllib.loads((REPO / "home/.chezmoidata/onepassword.toml").read_text())["onepassword"]
    for key in ("agent_claude_token", "agent_github_token"):
        item = data["items"][key]
        if value == f"op://{data['vaults'][item['vault']]}/{item['item']}/{item['fields']['credential']}":
            return f"<op-reference: {key}>"
    return value


def nono_credentials(profile):
    # Work machines get no nono profile.
    if profile != "personal":
        return
    nono = load(profile, "nono.json")
    # Compared in full: a route decides which host gets a token, and nono runs
    # a capture command outside the sandbox.
    for label, got, want in (
        ("route", nono["network"]["custom_credentials"], ALLOWED["nono"]["routes"]),
        ("capture", nono.get("credential_capture", {}), ALLOWED["nono"]["captures"]),
    ):
        got = tidy_nono(got)
        for name in sorted(set(got) | set(want)):
            if got.get(name) != want.get(name):
                yield f"credential {label} {name!r} differs from the allow list"


def strings(value, path=()):
    """Every string in a JSON value with its path, object keys included."""
    if isinstance(value, dict):
        for key, item in value.items():
            yield path, key
            yield from strings(item, (*path, key))
    elif isinstance(value, list):
        for index, item in enumerate(value):
            yield from strings(item, (*path, str(index)))
    elif isinstance(value, str):
        yield path, value


def literal_tokens(profile):
    for file in sorted((RENDERED / profile).iterdir()):
        text = file.read_text()
        if file.suffix == ".json":
            found = [(".".join(path), s) for path, s in strings(json.loads(text))]
        else:
            found = [(f"line {n}", line) for n, line in enumerate(text.splitlines(), 1)]
        for where, s in found:
            # Never print the token itself.
            if TOKEN.search(s) or any(secret in s for secret in SECRETS):
                yield f"{file.name}: token at {where}"


def sources():
    found = set()
    for file in (REPO / "home").rglob("*"):
        if not file.is_file():
            continue
        name = file.relative_to(REPO).as_posix()
        text = file.read_bytes()
        if re.search(rb"mcpServers\b|\bmcp_servers\b|\bcontext_servers\b", text) or re.search(r"dot_codex(/|$)", name):
            found.add(name)
    yield from compare("agent config files", sorted(found), ALLOWED["sources"]["files"])


PER_PROFILE = {
    "hooks": hooks,
    "sandbox": sandbox,
    "mcp-servers": mcp_servers,
    "marketplaces": marketplaces,
    "nono-credentials": nono_credentials,
    "literal-tokens": literal_tokens,
}
OVERALL = {"marketplaces": unused_marketplaces, "sources": sources}

if RULE not in PER_PROFILE and RULE not in OVERALL:
    sys.exit(f"Unknown rule: {RULE}")

violations = [f"{p}: {v}" for p in PROFILES if RULE in PER_PROFILE for v in PER_PROFILE[RULE](p)]
violations += OVERALL[RULE]() if RULE in OVERALL else []
for exception in ALLOWED.get("known_exceptions", []):
    if exception["rule"] != RULE:
        continue
    for p in exception["profiles"]:
        expected = f"{p}: {exception['violation']}"
        if expected in violations:
            violations.remove(expected)
        else:
            violations.append(f"known exception no longer applies, remove it: {expected}")

print("\n".join(violations), end="\n" if violations else "")
sys.exit(1 if violations else 0)
