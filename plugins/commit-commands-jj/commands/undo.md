---
allowed-tools: Bash(jj op log:*), Bash(jj op revert:*), Bash(jj op restore:*), Bash(jj log:*), Bash(jj status:*), Bash(jj evolog:*), Bash(jj describe:*), Bash(jj workspace list:*)
description: Undo the last jj operation
---

**CRITICAL: This is a jj (Jujutsu) plugin. You MUST NOT use ANY raw git commands — not even for context discovery. This includes git checkout, git commit, git diff, git log, git status, git add, git branch, git remote, git rev-parse, git config, git show, git fetch, git pull, git push, git merge, git rebase, git stash, git reset, git tag, or any other `git` invocation. Do not run `ls .git`, `git log`, `git remote -v` or similar to detect repo state. Always use jj equivalents (jj log, jj status, jj diff, etc.). The only exceptions are `jj git` subcommands (e.g. `jj git push`, `jj git fetch`) and `gh` CLI for GitHub operations.**

## Context

- Recent operations (JSON, every workspace): !`jj op log --limit 10 --no-graph -T 'json(self) ++ "\n"'`
- This workspace: !`jj workspace list --no-pager -T 'if(self.current_workspace(), self.name() ++ "\n")'`
- Current change (JSON): !`jj log -r @ --no-graph -T 'json(self) ++ "\n"'`
- Current status: !`jj status`

## Git → jj translation

| Git | jj |
|---|---|
| `git reflog` | `jj op log` |
| `git reset HEAD~1` | `jj op revert` |
| `git status` | `jj status` |
| `git log --oneline -5` | `jj log --limit 5` |

## Your task

In jj, every operation is recorded in the operation log, and `jj op revert <op-id>` reverses one of them. Most of the work is choosing the right one and knowing what reverting it does to files the user edited afterwards.

1. **Find the operation to undo.** It is the newest entry in the log above with `"is_snapshot": false` **and** a `workspace_name` matching the "This workspace" line. The operation log is shared by every workspace of the repo, so the newest entry overall may be another session's work: never revert an entry from another workspace unless the user names it. If no such entry is listed (an entry from this workspace that is only a snapshot doesn't count), look further back with `jj op log --limit 50 --no-graph -T 'json(self) ++ "\n"'`. If there is still none, stop: this workspace has nothing to undo. A new workspace owns no operation until it runs one, because jj records `add workspace` and the workspace's first commit under the workspace that ran the add. An entry with `"is_snapshot": true` ("snapshot working copy") is jj recording file edits made since the previous jj command. This command's own Context created the top one if anything had changed. Reverting a snapshot entry deletes those edits from disk. Bare `jj undo` does the same, because it reverts the newest entry whatever it is, from whichever workspace made it.
2. **If no snapshot entry from this workspace is newer than it**, run `jj op revert <op-id>`. Newer entries from other workspaces don't stop it: the revert applies on top of them and leaves their work alone. The exception is an operation another workspace has built on since, such as a `jj git fetch` whose new trunk it started from, or a move of a shared bookmark like `main` that it moved again. Reverting that moves the ground under their work, so if a newer entry from another workspace looks like that, tell the user before reverting.
3. **If one is**, the user edited files after that operation, and reverting it now gives a confusing result: usually a divergent change, a restored copy without the edits next to the current copy with them; for a `jj new`, a reported success that changes nothing. Don't revert it. When the operation's effect is simple to reverse directly, do that instead. A `describe`, for example, is undone by describing the same revision again with its previous message. The operation's description names the commit it described: `jj log -r <commit-id> --no-graph -T 'change_id.short()'` gives its change, `jj evolog -r <change-id>` shows the earlier message, and `jj describe -r <change-id>` sets it back. Otherwise, tell the user what the operation did and that they edited files since, and offer the revert, with the result above. Offer `jj op restore`, which also discards the later edits, **only if every newer entry is from this workspace**, and restore to the operation's parent (the `parents` id in its JSON line, whichever workspace made it), not to this workspace's previous entry. Run `jj op log` again just before restoring: if another workspace has acted while the user decided, don't restore. A restore rewinds the whole repo, so it would also take away whatever another workspace did since, and that workspace's next `jj workspace update-stale` would delete those files from its disk.
4. Confirm the result with `jj status` and `jj log --limit 5 --no-graph -T 'json(self) ++ "\n"'`.
5. Report what was undone and how, in a sentence or two.

Notes:
- `jj op restore <op-id>` rewinds the whole repo, every workspace included, to an older state. Reach for it only when every entry since that point is this workspace's; otherwise revert the operations you mean, one by one
- The revert itself is an operation and can be reverted
- No commit is ever lost: `jj op log` keeps every state, so even a wrong revert can be walked back by reverting the revert
- Prefer `jj op revert <op-id>` over bare `jj undo` here. `jj undo` is *not*
  deprecated — it is current — but it is **sequential**: calling it twice walks
  two operations back, not one. An agent that retries after an ambiguous result
  will undo more than it meant to. It is also **repo-wide**: it reverts the
  newest operation from any workspace, so with two sessions open it can undo
  the other one's work. `jj op revert <op-id>` names exactly what it reverses,
  so it says the same thing every time it runs
- `jj op undo` **was** deprecated in favour of `jj op revert`, and has been
  removed. Don't confuse it with bare `jj undo`, which still exists
