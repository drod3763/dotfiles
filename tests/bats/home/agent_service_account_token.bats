#!/usr/bin/env bats

# The agents service account token must never appear in rendered source state:
# `chezmoi diff` prints rendered files and scripts, and agents run it routinely.

load "${BATS_TEST_DIRNAME}/../helpers/chezmoi"

setup() {
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  TEST_TMPDIR="$(mktemp -d)"
  # Renders go through the fake op; a token inherited from an agent shell would
  # make chezmoi refuse its account-mode config.
  unset OP_SERVICE_ACCOUNT_TOKEN
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

@test "GIVEN sources that use the agent token EXPECT no rendered output contains it" {
  # helpers/bin/op answers every `item get` with credential "sk-mock".
  sources=()
  while IFS= read -r path; do
    sources+=("${path}")
  done < <(grep -rl 'agent_service_account_token' "${REPO_ROOT}/home" --include='*.tmpl')
  [ "${#sources[@]}" -gt 0 ]

  for src in "${sources[@]}"; do
    rendered="${TEST_TMPDIR}/rendered"
    chezmoi_execute_template --source "${REPO_ROOT}" <"${src}" >"${rendered}"
    if grep -q 'sk-mock' "${rendered}"; then
      echo "token rendered into ${src#"${REPO_ROOT}"/}" >&2
      return 1
    fi
  done
}

@test "GIVEN the token script runs EXPECT a 0600 token file with the credential" {
  script_src="${REPO_ROOT}/home/.chezmoiscripts/macOS/run_onchange_after_96_write-agent-op-token.sh.tmpl"
  rendered="${TEST_TMPDIR}/write-token.sh"
  chezmoi_execute_template --source "${REPO_ROOT}" <"${script_src}" >"${rendered}"
  [ "$(head -n 1 "${rendered}")" = "#!/bin/bash" ]

  # Run-time op: --fields returns the bare value, as the real CLI does.
  mock_bin="${TEST_TMPDIR}/bin"
  mkdir -p "${mock_bin}"
  printf '#!/bin/sh\nprintf "ops_mock_token\\n"\n' >"${mock_bin}/op"
  chmod +x "${mock_bin}/op"

  run env HOME="${TEST_TMPDIR}/home" PATH="${mock_bin}:/usr/bin:/bin" bash "${rendered}"
  [ "${status}" -eq 0 ]
  token_file="${TEST_TMPDIR}/home/.config/op/agent-service-account-token"
  [ "$(cat "${token_file}")" = "ops_mock_token" ]
  [ "$(stat -f '%Lp' "${token_file}")" = "600" ]
  [ "$(stat -f '%Lp' "${TEST_TMPDIR}/home/.config/op")" = "700" ]
}
