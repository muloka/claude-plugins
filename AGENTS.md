<!-- jj-project-setup:start hash:6a8738fd -->
## VCS — jj (Jujutsu)

This project uses **jj (Jujutsu)** as its VCS. Never run raw `git` commands, and don't read `.git/` directly — use jj equivalents (`jj status`, `jj log`, `jj diff`). The only exceptions are `jj git` subcommands (e.g. `jj git push`) and the `gh` CLI.

In jj the working copy IS a commit: `@` is your current change, `@-` its parent. There is no uncommitted state, so never ask "want to commit?" — start a new change with `jj new` and set its intent with `jj describe -m "…"`. Always pass `-m` to `jj describe`, `jj commit` and `jj squash`; without it jj opens an editor and the command hangs. To get your bearings: `jj status`, `jj log -r 'ancestors(@, 5)'`, `jj diff`.

### Gotchas that surprise git users

- **Hand revisions between steps as change IDs, not commit IDs.** A change ID (`kouorrnv`) survives every rewrite; a commit ID (`92ef691b`) is replaced by each one. Read one with `jj log -r <rev> --no-graph -T 'change_id.short()'`. Commit IDs are fine for a one-shot query.
- **Agents in the same workspace share `@`.** `jj new`, `jj describe` or `jj edit` moves it for everyone working there — coordinate before running them alongside another agent.
- **A squash-merge rebuilds your change as a new commit, so once the remote branch is gone `jj git fetch` drops the original and leaves `@` on the pre-merge base, where every merged file reads as reverted.** The work is safe: run `jj new trunk()`, and delete the remote branch last so you can verify the merge landed first.
- **`--ignore-working-copy` skips the snapshot, so it hides edits you just made.** Use it for background tooling, never to review your own work.
<!-- jj-project-setup:end -->
