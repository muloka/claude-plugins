---
description: Cleans up a jj repository by fetching remote state — which prunes bookmarks deleted on the remote — and forgetting stale workspaces.
allowed-tools: Bash(jj bookmark list:*), Bash(jj workspace:*), Bash(jj git fetch:*), Bash(ls -d:*)
---

**CRITICAL: This is a jj (Jujutsu) plugin. You MUST NOT use ANY raw git commands — not even for context discovery. This includes git checkout, git commit, git diff, git log, git status, git add, git branch, git remote, git rev-parse, git config, git show, git fetch, git pull, git push, git merge, git rebase, git stash, git reset, git tag, or any other `git` invocation. Do not run `ls .git`, `git log`, `git remote -v` or similar to detect repo state. Always use jj equivalents (jj log, jj status, jj diff, etc.). The only exceptions are `jj git` subcommands (e.g. `jj git push`, `jj git fetch`) and `gh` CLI for GitHub operations.**

## Context

- Bookmarks **before** the fetch (JSON): !`jj bookmark list --all -T 'json(self) ++ "\n"'`
- Workspaces (name, RECORDED root — not proof the directory exists): !`jj workspace list --ignore-working-copy --no-pager -T 'self.name() ++ "\t" ++ self.root() ++ "\n"'`
- Current workspace (never a candidate): !`jj workspace list --ignore-working-copy --no-pager -T 'if(self.target().current_working_copy(), self.name() ++ "\n", "")'`
- Git colocation (step 3's note applies only if colocated): !`jj git colocation status --ignore-working-copy`

## Your Task

Clean up a jj repository. There are two halves and they are not symmetric: **the
bookmark half is one command, and the workspace half is the only part that needs
you to find anything.**

## Commands to Execute

1. **Fetch the latest remote state — this *is* the bookmark cleanup**
   ```bash
   jj git fetch
   ```

   `jj git fetch` prunes deleted remote-tracking refs *and* drops the local
   bookmark that tracked them. There is no `--prune` flag because there is
   nothing to opt into, and there is **no follow-up `jj bookmark delete`** —
   after this step no stale bookmark remains to find.

   Its output names what went, so read it rather than re-deriving it:
   ```
   bookmark: feature-gone@origin [deleted] untracked
   ```

   **Do not go hunting for "local bookmarks whose remote was deleted."** That is
   the `git fetch --prune` + `git branch -d` habit, and jj does not need it.
   Running `jj bookmark delete <name>` on a bookmark fetch already removed just
   prints `Warning: No matching bookmarks for names: <name>` and exits 0 —
   a no-op that reads like a successful cleanup.

   If fetch also reports `Abandoned N commits that are no longer reachable`,
   that is jj dropping commits the deleted bookmark was the only path to —
   **including work you just merged, if it was squash-merged.** A squash-merge
   rebuilds the work as a *new* commit, so your local one is not an ancestor of
   trunk and the deleted bookmark was indeed its only path; only a true merge
   commit leaves it reachable. The content is safe in trunk, but `@` re-parents
   onto the pre-merge base and the merged files read as reverted on disk — run
   `jj new trunk()`. This is why `/finish` step 6 deletes the remote branch
   *last*: while it exists, the fetch is inert and the work can be verified
   before anything is dropped.

2. **Find stale workspaces — ask the filesystem, not jj**

   This half is real work. A workspace whose directory has been deleted stays
   registered indefinitely — no ordinary jj command clears it, and nothing in
   step 1 touches it.

   **The Context listing cannot tell you which ones are stale.** `self.root()`
   renders the *recorded* path whether or not the directory still exists —
   exit 0, no warning (jj 0.46+). jj 0.44 rendered it empty, and this command
   used to key on that, so on a current jj it read every deleted workspace as
   live and found nothing to clean. jj's templates have no existence check, so
   ask the filesystem: take every root from the Context list **except
   `default` and the current workspace**, and check them in one command:
   ```bash
   ls -d -- <root> <root> ...
   ```
   Every root `ls` reports as missing (`No such file or directory`) is
   **STALE**; every root it prints is live. A row with an empty root has no
   recorded path, so there is nothing to check: report it and leave it. With
   no candidates, skip the `ls` — nothing is stale.

   A workspace the user **moved** by hand also reads as STALE: jj never
   updates a recorded root, not even after running in the new location
   (measured on 0.48). That is why step 3's report names each path.

3. **Forget stale workspaces — all of them in one command**
   ```bash
   jj workspace forget <stale-name> <stale-name> ...
   ```
   One command is one operation, so a single `jj undo` restores every
   registration it removed. Forgetting them one at a time would leave one undo
   per workspace.

   **In a colocated repo, Git keeps each forgotten workspace's worktree
   registration.** jj 0.46+ makes every new workspace of a colocated repo a Git
   worktree too, and `jj workspace forget` unlinks that only while the
   directory still exists — which, for a stale workspace, it no longer does.
   The leftover is harmless except at its own path: a new workspace at
   *exactly* that path fails with *"is a missing but already registered
   worktree"*. The WorktreeCreate hook clears it for its own
   `/tmp/jj-workspaces/` paths (project-setup-jj 0.21.3+); anywhere else, use a
   different directory name. Do not reach into the Git directory to clear it
   yourself.

## Expected Behavior

After executing these commands, you will:

- Have the latest remote state fetched, with bookmarks deleted on the remote
  already pruned as part of that fetch
- Have identified stale workspaces from the filesystem and forgotten them
- Report what was cleaned up — for bookmarks, that is whatever the fetch output
  named (compare against the pre-fetch list in Context if you want the delta);
  for workspaces, each forgotten name **with its recorded path**, plus one line:
  if any of them was moved rather than deleted, `jj undo` (run next, before any
  other jj command) brings the forgotten registrations back. If the Context's
  colocation line says the repo is colocated, add that a new workspace at
  exactly one of those paths will fail (step 3)

If the fetch pruned nothing and no stale workspaces are found, report that no
cleanup was needed.
