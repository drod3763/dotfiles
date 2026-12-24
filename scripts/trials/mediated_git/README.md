# Mediated git trial

A spike for [#127](https://github.com/drod3763/dotfiles/issues/127): agents get write access to their linked worktree only, and every git command goes through `mgit-helper.sh`, which nono runs in git's own command sandbox with write access to the common git dir.

Run it from a normal terminal, outside any sandbox:

```bash
scripts/trials/mediated_git/run_trial.sh
```

It builds a throwaway repository and worktree under `$TMPDIR`, runs the checks inside nono with `--block-net`, prints `PASS`, `FAIL` or `INFO` per check, and deletes everything afterwards. `MGIT_TRIAL_PUSH=1` adds a push through nono's terminal approval, and `MGIT_TRIAL_KEEP=1` keeps the folder.

| File               | What it is                                                         |
| ------------------ | ------------------------------------------------------------------ |
| `mgit-helper.sh`   | The hardened git front end nono pins `git` to                      |
| `lib.sh`           | Builds the throwaway repo, the helper config and the nono profile |
| `agent_checks.sh`  | The checks that run inside the session                             |
| `exec_probe.sh`    | Reports what a process in git's command sandbox can run and write  |
| `run_trial.sh`     | Runs it all, then checks the results from the host                 |

The helper's argument checks, pointer check, hooks and environment handling are also covered without nono by `tests/bats/scripts/trials/mediated_git.bats`.
