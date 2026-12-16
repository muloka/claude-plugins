---
allowed-tools: Bash(jj abandon:*), Bash(jj op log:*), Bash(jj log:*), Bash(jj status:*), Bash(jj diff:*), Bash(jj workspace list:*)
description: Discard a jj change (current or specified revision)
---

**CRITICAL: This is a jj (Jujutsu) plugin. You MUST NOT use ANY raw git commands — not even for context discovery. This includes git checkout, git commit, git diff, git log, git status, git add, git branch, git remote, git rev-parse, git config, git show, git fetch, git pull, git push, git merge, git rebase, git stash, git reset, git tag, or any other `git` invocation. Do not run `ls .git`, `git log`, `git remote -v` or similar to detect repo state. Always use jj equivalents (jj log, jj status, jj diff, etc.). The only exceptions are `jj git` subcommands (e.g. `jj git push`, `jj git fetch`) and `gh` CLI for GitHub operations.**

## Context

- Current change (JSON): !`jj log -r @ --no-graph -T 'json(self) ++ "\n"'`
- Current diff stats: !`jj diff --stat`
- Current status: !`jj status`
- This workspace: !`jj workspace list --no-pager -T 'if(self.current_workspace(), self.name() ++ "\n")'`

## Git → jj translation

| Git | jj |
|---|---|
| `git reset --hard HEAD~1` | `jj abandon` |
| `git checkout -- .` | `jj abandon` (then jj creates a new empty change) |
| `git diff --stat` | `jj diff --stat` |
| `git status` | `jj status` |

## Your task

In jj, `jj abandon` discards a change entirely. Descendants are rebased onto its parent. If you abandon the current working copy change, jj automatically creates a new empty change in its place.

1. Check if the current change has modifications (from the diff stats/status above)
   - If it does, warn the user that the change has uncommitted work that will be lost
2. Run `jj abandon`
   - If the user specified a revision, run `jj abandon <revision>` instead
3. **Record the abandon's operation id, straight away:**
   ```bash
   jj op log -n 1 --no-graph -T 'id.short() ++ " " ++ workspace_name ++ " " ++ description.first_line()'
   ```
   It should read `<id> <name>@ abandon commit …`, where `<name>` is the
   "This workspace" line above. If it reads anything else, find this
   workspace's `abandon commit` entry further down `jj op log`. Two things can
   land on top: a `snapshot working copy`, because files changed in between,
   and another workspace's command, which can be an abandon of its own. Every
   jj command snapshots the working copy before it acts, so the abandon already
   holds edits jj had not yet seen.
4. Show the result: `jj log --limit 5 --no-graph -T 'json(self) ++ "\n"'` and `jj status`
5. **Hand back the id from step 3, not a bare `jj undo`:**
   ```
   If you want it back: jj op revert <id>
   ```

Notes:
- Abandoning a change does NOT delete its content from the op log, so it stays
  recoverable — but **say how with the abandon's id, not with bare `jj undo`.**
  `jj undo` is *sequential*: it reverses whatever the most recent operation
  happens to be. Immediately after the abandon that is the abandon, so it works.
  Let one ordinary command run in between — a `jj describe`, anything — and it
  reverses that instead, **reporting success while the abandoned work stays
  gone.** `jj op revert <id>` names the abandon and reverses only that, however
  much has happened since, in this workspace or any other. Don't point at
  `/undo` either: it reverts this workspace's newest operation, which stops
  being the abandon as soon as anything else runs here
- **Not `jj op restore` either.** The operation log is shared by every workspace,
  so restoring to the moment before the abandon rewinds all of them: it brings
  the change back and silently takes away whatever else happened since,
  including another session's commits and bookmarks
- Straight after the abandon, the revert also puts `@` and its files back. Once
  later commands have run, the change comes back as a visible change while `@`
  stays where it is: `jj edit <change-id>` returns to it
- **If the abandoned change had descendants and one has changed since** (an
  edit in `@` counts), the revert brings the work back but leaves that
  descendant divergent: the restored original next to the copy with the later
  work, both marked `(divergent)` in `jj log`, with `/0` and `/1` after the
  change id. Keep the copy with the later work: `jj abandon <other-commit-id>`
  drops the restored original, and `jj rebase -s <kept-commit-id> -d <change-id>`
  puts the kept copy back on top of the restored change
- If the abandoned change carried a bookmark that had been **pushed**, the remote
  still holds its copy — `jj abandon` does not touch the remote. Only pushing
  the deletion removes it, and that push names the bookmark,
  `jj git push --bookmark <name>`. The `--deleted` flag pushes every deleted
  bookmark in the repo, including a branch another session discarded locally
  and kept on the remote. The revert still brings the change and its local
  bookmark back, and leaves jj's record of the remote alone, so
  `jj git push --bookmark <name>` then re-publishes it
- Descendants of the abandoned change are rebased onto its parent
- If you abandon the working copy change (`@`), jj creates a new empty change automatically
- To abandon multiple changes, use a revset: `jj abandon <revset>`
