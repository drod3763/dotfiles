# Mediated git trial

A spike for [#127](https://github.com/drod3763/dotfiles/issues/127): agents get write access to their linked worktree only, and every git command goes through `mgit-helper.sh`. nono runs it in one of three command sandboxes:

- **inspect** (the default): the repository read-only, plus a private temp folder.
- **mutate** (add, commit, switch, rebase, ...): the worktree, its own git dir, the object store and the session's ref namespace (`refs/heads/agent/<session>/` and its reflog folder).
- **network** (fetch, pull, push): mutate plus the remote and the namespace under `refs/remotes/origin/`, behind terminal approval.

Each session owns the branches under `agent/<session>/`. The launcher creates the worktree on `agent/<session>/work` before the session starts, plus the namespace folders. The grants are folders because nono can't grant a file that doesn't exist yet, and git creates `<branch>.lock` next to the ref (run 3 showed a file grant on the ref works, but the lock file can't be created). Inside the namespace the agent may `switch -c`; deleting and renaming branches stay refused, because a delete has to lock `packed-refs`.

A denied approval ends only that command, not the session (run 3). The helper loads only a pinned global config, refuses repo config that runs programs, and turns off hooks, drivers, credential helpers and auto maintenance.

Run it from a normal terminal, outside any sandbox:

```bash
scripts/trials/mediated_git/run_trial.sh
```

It builds a throwaway repository and worktree under `$TMPDIR`, runs the checks inside nono with `--block-net`, prints `PASS`, `FAIL` or `INFO` per check, and deletes everything afterwards. It runs two sessions: the normal one, and a bypass one where the helper skips its read-flag checks so the inspect sandbox alone has to stop `--output` writes. `MGIT_TRIAL_PUSH=1` adds a push through nono's terminal approval, and `MGIT_TRIAL_KEEP=1` keeps the folder.

To compare workspace layouts (linked worktrees, independent clones, APFS copy-on-write clones, clones with an alternate, and Jujutsu workspaces of a colocated repo, which needs `jj`):

```bash
scripts/trials/mediated_git/bench_layouts.sh small 4
scripts/trials/mediated_git/bench_layouts.sh large 4
```

It uses synthetic repositories under `$TMPDIR` and never touches a real one. The size variables are documented at the top of the script.

| File               | What it is                                                                      |
| ------------------ | ------------------------------------------------------------------------------- |
| `mgit-helper.sh`   | The hardened git front end nono pins `git` to                                   |
| `lib.sh`           | Builds the throwaway repo, the helper config and the nono profile              |
| `agent_checks.sh`  | The checks that run inside the session (normal and bypass)                      |
| `exec_probe.sh`    | Tries writes from inside the inspect and mutate sandboxes and reports the result |
| `run_trial.sh`     | Runs it all, then checks the results from the host                              |
| `bench_layouts.sh` | Times and sizes the workspace layouts                                           |

The helper's argument checks, sandbox routing, config checks, pointer check and environment handling are also covered without nono by `tests/bats/scripts/trials/mediated_git.bats`.
