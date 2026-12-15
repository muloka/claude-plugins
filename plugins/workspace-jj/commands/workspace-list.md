---
description: List all jj workspaces with JSON output
allowed-tools: Bash(jj:*), Bash(jq:*), Bash(ls -d:*)
---

**CRITICAL: This is a jj (Jujutsu) plugin. You MUST NOT use ANY raw git commands. Use jj equivalents instead (e.g. `jj log`, `jj status`, `jj diff`). The only exceptions are `jj git` subcommands (e.g. `jj git push`) and the `gh` CLI for GitHub operations.**

## Context

- Active workspaces (JSON): !`jj workspace list --ignore-working-copy --no-pager -T 'json(self) ++ "\n"'`
- Workspace roots (RECORDED — not proof the directory exists): !`jj workspace list --ignore-working-copy --no-pager -T 'self.name() ++ ": " ++ self.root() ++ "\n"'`
- Current workspace: !`jj workspace list --ignore-working-copy --no-pager -T 'if(self.target().current_working_copy(), self.name() ++ "\n", "")'`
- Live Claude Code sessions on this machine (name, status, cwd): !`jq -r '[.name,.status,.cwd]|@tsv' ~/.claude/sessions/*.json 2>/dev/null`

## Your Task

Present the workspace list to the user in a clear summary. For each workspace, show:

- **Name**: The workspace name
- **Root**: The absolute path to the workspace directory (from the roots list)
- **Change ID**: The target change ID
- **Description**: The change description (or "(no description)" if empty)
- **Author**: Who created it
- **Session**: See below

### Session occupancy

The sessions list covers **every project on this machine**, not just this one.
Attribute a session to a workspace when its `cwd` is that workspace's root or a
directory under it. That match is also the project filter — a session belonging
to another repository matches no root here and is simply not shown.

Do not match on the session name. Workspace directory names repeat across
projects (the same adjective-verb-noun scheme), so names from a different
repository look exactly like this one's and produce confident wrong answers.

On macOS `/tmp` is a symlink to `/private/tmp`. Treat the two spellings of a path
as the same location when matching.

Report occupancy in three states, and never let two of them look alike:

- **Occupied** — give the session name **verbatim in backticks, never
  abbreviated or reformatted**. The trailing suffix (e.g. `-15`) is part of the
  address. Say this is the name to use when messaging that session.
- **Unoccupied** — no session matched. Flag it. An unoccupied workspace holding
  a non-empty change is orphaned work nobody is watching, which is the most
  useful thing this column surfaces.
- **Unknown** — the sessions context line was empty or errored. Say occupancy
  could not be determined. Do **not** report those workspaces as unoccupied.

Close the summary with: this is a point-in-time read. A session that started
after the command ran does not appear, so an unoccupied workspace means "no
session was seen just now", never "safe to disturb".

### Stale workspaces

The roots list cannot show which workspaces are stale. It renders each
workspace's *recorded* path whether or not the directory still exists — exit 0,
no warning (jj 0.46+; older jj rendered an error or nothing, which this
section used to wait for). So check the directories in one command, over every
root except `default` and the current workspace:

```bash
ls -d -- <root> <root> ...
```

A root `ls` reports as missing (`No such file or directory`) is a **stale**
workspace: flag it and suggest `/clean_stale`, which forgets them all at once
(or `jj workspace forget <name>` from the main checkout). An empty root has no
recorded path; say it cannot be checked. A workspace the user **moved** by hand
also reads as stale — jj never updates a recorded root — so name the path, and
say so. Nothing can run in a directory that is gone, so a stale workspace also
shows as unoccupied; that is correct.

Never suggest forgetting `default` or the current workspace.

Separately, and only as a judgment call: note any live workspace that looks
idle (no recent description or activity). That is not staleness; do not
suggest forgetting it.
