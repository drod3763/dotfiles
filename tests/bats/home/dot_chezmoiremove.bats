#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"

# Applies the real removal list from a small source into a scratch home.
@test "GIVEN the Cursor files chezmoi managed EXPECT an apply to remove them and nothing else in ~/.cursor" {
  repo_root="$(git rev-parse --show-toplevel)"
  source="${BATS_TEST_TMPDIR}/source"
  fake_home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${source}" "${fake_home}/.cursor/rules"
  cp -R "${repo_root}/home/.chezmoidata" "${repo_root}/home/.chezmoitemplates" "${repo_root}/home/.chezmoiremove" "${source}/"
  printf '[data]\npersonal = false\ntransient = false\nheadless = false\nshell = "zsh"\n' >"${BATS_TEST_TMPDIR}/chezmoi.toml"

  files=(
    mcp.json
    commands/ado_create_tasks_from_plan.md
    rules/prompt-improve.mdc
    skills-cursor/create-rule/SKILL.md
    skills-cursor/create-skill/SKILL.md
    skills-cursor/create-subagent/SKILL.md
    skills-cursor/migrate-to-skills/SKILL.md
    skills-cursor/update-cursor-settings/SKILL.md
  )
  for file in "${files[@]}"; do
    mkdir -p "$(dirname "${fake_home}/.cursor/${file}")"
    printf 'old\n' >"${fake_home}/.cursor/${file}"
  done
  printf 'mine\n' >"${fake_home}/.cursor/rules/mine.mdc"

  HOME="${fake_home}" chezmoi apply --force --no-tty --config "${BATS_TEST_TMPDIR}/chezmoi.toml" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --source "${source}" --destination "${fake_home}"

  for file in "${files[@]}"; do
    [[ ! -e "${fake_home}/.cursor/${file}" ]] || return 1
  done
  [[ "$(cat "${fake_home}/.cursor/rules/mine.mdc")" == mine ]]
}
