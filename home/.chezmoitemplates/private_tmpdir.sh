{{- if not (index . "chezmoiAgent") -}}
{{- /* chezmoi writes this script, with any secrets rendered into it, to
         scriptTempDir before running it. Existing Macs keep their old config
         until `chezmoi init`, so refuse to render until it points at the
         private folder. */ -}}
{{-   $private := joinPath .chezmoi.homeDir ".local/state/chezmoi-private" -}}
{{- /* chezmoi stores the setting with forward slashes, even on Windows. */ -}}
{{-   if ne (replace "\\" "/" (toString .chezmoi.config.scriptTempDir)) (replace "\\" "/" $private) -}}
{{-     fail (printf "chezmoi writes scripts that hold secrets to scriptTempDir, which must be %s so agents can't read them. Run `chezmoi init`, then apply again." $private) -}}
{{-   end -}}
# Secrets copied to temporary files go to a folder agents can't read (see
# .chezmoidata/agent_sandbox.toml), never the shared $TMPDIR they can.
# chezmoi-agent renders fake secrets only, so it skips this.
TMPDIR="${HOME}/.local/state/chezmoi-private"
mkdir -p "${TMPDIR}"
chmod 700 "${TMPDIR}"
export TMPDIR
{{- end }}
