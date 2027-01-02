# Chezmoi Dotfiles - Agent Instructions

## Repository Overview

This is a sophisticated chezmoi-managed dotfiles repository with cross-platform support, templating, and encryption.

## Shell Manifest First

The shell manifest under `home/.chezmoidata/shell_manifest/` is central to this repository.

- Treat `shell_manifest/**/*.toml` as the primary source of truth for shell functions, aliases, exports, and init snippets.
- When tracing a shell command or function, check the shell manifest data before assuming it lives in `zshrc`, `functions.tmpl`, or rendered dotfiles.
- `home/.chezmoitemplates/{functions,aliases,exports,init}.tmpl` are render layers, not the canonical source of most shell behavior.
- `home/private_dot_config/zsh/dot_zshrc.tmpl` and `home/dot_bashrc.tmpl` source rendered shell sections; they usually do not contain the real function definitions.
- Tool-specific shell behavior is commonly defined in `home/.chezmoidata/shell_manifest/tool/*.toml`.

## Build/Test/Lint Commands

### Primary Commands

```bash
# Format all files (primary linting command)
mise exec -- treefmt --config-file home/treefmt.toml

# Lint staged shell script templates after rendering them (also runs in the pre-commit hook)
scripts/check_rendered_shell_templates.sh

# Validate chezmoi templates
chezmoi execute-template < file.tmpl

# Test changes without applying
chezmoi diff

# Apply changes safely
chezmoi apply --dry-run
chezmoi apply
```

### Common Chezmoi Commands

```bash
# Preview pending changes
chezmoi diff

# Simulate apply without writing files
chezmoi apply --dry-run

# Render and copy managed files into $HOME
chezmoi apply

# Show managed files that differ from source state
chezmoi status

# Edit the source template for a destination file
chezmoi edit ~/.zshrc

# Inspect full template data
chezmoi data
```

### Single Test Commands

```bash
# Validate specific template
chezmoi execute-template < home/private_dot_config/zsh/dot_zshrc.tmpl

# Check a specific shell script template (render first; shellcheck can't parse template syntax)
chezmoi execute-template < home/.chezmoiscripts/macOS/run_onchange_before_install-packages.sh.tmpl | mise exec -- shellcheck -s bash -

# Format specific file
mise exec -- treefmt --config-file home/treefmt.toml AGENTS.md
```

### Development Workflow

```bash
# Add new dotfile
chezmoi add ~/.config/example

# Edit with template syntax
chezmoi edit ~/.config/example

# Preview changes
chezmoi diff

# Apply changes
chezmoi apply
```

## Code Style Guidelines

### Shell Scripts

```bash
#!/bin/bash
set -euo pipefail  # Always use strict mode
```

**Indentation**: 2 spaces (enforced by shfmt)
**Conditionals**: Prefer `[[` over `[`
**Variables**: Always quote and brace: `"${var}"`
**Functions**: Use snake_case naming
**Comments**: Use `#` for single line, avoid block comments

### Go Templates (Chezmoi)

**Syntax**: Standard Go template syntax with chezmoi functions
**Variables**: Use `{{ .variable }}` for chezmoi variables
**Logic**: `{{ if eq .os "darwin" }}...{{ end }}` for platform detection
**Includes**: Use `{{- template "aliases.tmpl" . -}}` for reusability
**Spacing**: Remove extra whitespace with `{{-` and `-}}`

### File Naming Conventions

| Prefix/Suffix | Purpose                            | Example                |
| ------------- | ---------------------------------- | ---------------------- |
| `dot_`        | Creates dotfiles                   | `dot_zshrc` → `.zshrc` |
| `private_`    | Restricted permissions (0600/0700) | `private_dot_config`   |
| `encrypted_`  | Age-encrypted content              | `encrypted_ssh_config` |
| `executable_` | Executable permissions             | `executable_script`    |
| `.tmpl`       | Go template file                   | `config.tmpl`          |

### Configuration Patterns

**Feature flags**: Use `$headless`, `$transient`, `$personal` for machine types
**External files**: Manage via `.chezmoiexternal.toml.tmpl`
**Lifecycle scripts**: Use `run_before`, `run_after`, `run_onchange` hooks
**Platform detection**: Use `{{ if eq .os "darwin" }}` for macOS-specific code

## Error Handling

### Shell Scripts

- Always use `set -euo pipefail`
- Check command existence: `if command -v brew >/dev/null 2>&1; then`
- Handle failures gracefully with explicit error messages
- Use `>&2` for error output

### Templates

- Provide default values: `{{ or .variable "default" }}`
- Check for required variables: `{{ if not .variable }}{{ error "variable required" }}{{ end }}`
- Use conditional rendering for optional features

## Import/Include Patterns

### Template Includes

```go
{{- template "aliases.tmpl" . -}}
{{- template "functions.tmpl" . -}}
{{- template "path.tmpl" . -}}
{{- template "exports.tmpl" . -}}
```

### Shell Script Sourcing

```bash
if [[ -f "${HOME}/.config/aliases" ]]; then
  # shellcheck source=/dev/null
  source "${HOME}/.config/aliases"
fi
```

## Security Practices

- Use `private_` prefix for sensitive files (automatically sets 0600/0700)
- Encrypt secrets with `encrypted_` prefix using age
- Never commit plaintext secrets
- Use 1Password integration for credential storage
- Personal Linux machines run 1Password in service mode: their bootstrap service account (`OP_SERVICE_ACCOUNT_TOKEN`) must be able to read the Agent vault, or `chezmoi apply` can't write the agents' GitHub token (`~/.config/gh-agent/token`)
- On Linux, give `OP_SERVICE_ACCOUNT_TOKEN` only to the chezmoi command that needs it. Never export it from a shell profile or a session you start agents in: agent shells inherit it and could read everything that account can
- Agents on Linux aren't sandboxed: this repo installs Claude's settings (sandbox, allowed hosts, hooks) and nono on macOS only. An agent there can read any file you can, the GitHub token included, and send it to any host
- Hardware key requirements for non-transient machines

## Platform-Specific Guidelines

### macOS (Darwin)

- Use `defaults` command for system preferences
- Configure Finder, Dock, and system settings
- Use Homebrew for package management
- Handle PopClip extensions and Mac App Store apps

### Linux

- Use appropriate package manager (paru, apt, etc.)
- Adapt paths and configurations for Linux filesystem hierarchy
- Consider different desktop environments

### Windows

- Keep PowerShell hooks under `home/.chezmoiscripts/windows/`
- Prefer native PowerShell patterns for Windows setup/remove flows
- Keep Windows-specific logic out of shared shell templates

## File Organization

- `home/` - Main dotfiles directory
- `home/.chezmoiscripts/` - Platform-specific setup scripts
- `home/.chezmoidata/` - Domain-scoped template data and package manifests
- `home/.chezmoidata/shell_manifest/` - Canonical shell behavior definitions for aliases, exports, functions, and init
- `home/.chezmoitemplates/` - Reusable template partials
- `home/private_*` - Restricted permission files
- `flake.nix` - Nix flakes configuration

## Destination Mapping

- Files under `home/` render into `$HOME`
- `home/private_dot_config/zsh/dot_zshrc.tmpl` maps to `~/.config/zsh/.zshrc` (`home/private_dot_zshenv` sets `ZDOTDIR`)
- `home/dot_bashrc.tmpl` maps to `~/.bashrc`
- `home/private_dot_config/...` maps to `~/.config/...`
- `home/private_Library/...` maps to `~/Library/...`
- `home/.chezmoiscripts/...` are chezmoi lifecycle hooks, not ordinary copied config files

## Common Patterns

### Adding New Configuration

1. Add file with appropriate prefix (`dot_`, `private_`, etc.)
2. Create template if needed (add `.tmpl` extension)
3. Update `.chezmoiexternal.toml.tmpl` if external file
4. Add platform-specific logic if needed
5. Test with `chezmoi diff` before applying

### Tracing Shell Behavior

1. Start with `home/.chezmoidata/shell_manifest/**/*.toml`
2. Check the relevant entry under `shell_manifest.entries.*`
3. Use `home/.chezmoitemplates/shell_manifest_renderer.tmpl` to understand how entries are merged and filtered
4. Use `home/.chezmoitemplates/{functions,aliases,exports,init}.tmpl` to see where the rendered sections come from
5. Only then inspect `dot_zshrc.tmpl`, `dot_bashrc.tmpl`, or rendered files for sourcing behavior

### Platform Detection

```go
{{ if eq .os "darwin" }}# macOS specific{{ end }}
{{ if eq .os "linux" }}# Linux specific{{ end }}
{{ if eq .distribution "arch" }}# Arch Linux specific{{ end }}
```

### Feature Detection

```go
{{ if lookPath "brew" }}# Homebrew available{{ end }}
{{ if lookPath "git" }}# Git available{{ end }}
```

## Quality Tools

- **treefmt**: Multi-language formatter (primary formatting tool)
- **shellcheck**: Static shell analysis (run by treefmt on `*.sh`/`*.bash`, and on rendered templates by `scripts/check_rendered_shell_templates.sh`)
- **chezmoi**: Template validation and diff capabilities
- **nix flake**: nix-darwin system configuration for the personal MacBook (dev tools come from `mise.toml`)

## Testing Approach

- Bats suite: `scripts/run_bats_tests.sh` (runs `bats -r tests/bats`; see the `testing` skill). It fails if anything in the real `~/.local/bin` changes during the run, so tests that run scripts writing under `$HOME` must set a temp `HOME`
- Agent config security rules: `tests/bats/home/agent_config_rules.bats` checks the rendered Claude and nono config. A hook that runs anything outside `~/bin` or a plugin fails, and so does a new MCP server, writable path or plugin marketplace until it's reviewed and added to `tests/bats/home/agent_config_allowlist.toml`
- Rendered shell-template lint: `scripts/check_rendered_shell_templates.sh` (also in `.githooks/pre-commit`)
- Template validation via `chezmoi execute-template`
- Dry-run with `chezmoi apply --dry-run`
- Manual testing on target machines for platform-specific behavior (macOS/Linux/Windows)
