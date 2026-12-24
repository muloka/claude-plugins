# Project Setup Plugin (jj)

Bootstrap jj (Jujutsu) workflow enforcement for Claude Code, Codex and Antigravity with a single `/project-setup` command.

## Overview

When starting a new Claude Code project that uses jj, there's no automated way to set up jj workflow enforcement. This plugin adds a `/project-setup` command that configures everything in one step:

- **SessionStart hook** — shows the current jj change, the local stack (`trunk()..@`), conflicts, workspaces, status and workflow reminder when a session starts
- **PreToolUse guard hook** — advises Claude to run `jj new` before editing into a non-empty change (informational — does not block)
- **PreCompact hook** — snapshots the working copy before context compaction so `jj undo` / `jj op restore` can always reach the pre-compaction state
- **CLAUDE.md and AGENTS.md** — slim jj VCS policy directive, built from shared text (AGENTS.md is read by Codex and Antigravity)
- **Permissions** — pre-allows jj commands and gh CLI, denies raw git

The plugin itself (independent of running `/project-setup`) also registers a `PreToolUse` hook on all `Bash` calls that blocks raw `git` commands and git internals access, backed by `scripts/block-raw-git.sh`. This is active as soon as the plugin is enabled.

**Scope of the hook.** It denies `git` where the shell would start a command: on its own, after `;` `&&` `||` `|` or a newline, inside `$(…)` or `<(…)`, inside `(…)` or `{ …; }`, and after a keyword, wrapper or `VAR=value` prefix. A clause beginning `jj git …` is never denied.

It matches text rather than parsing the shell, which cuts both ways.

- **Not caught** (deliberately): backtick substitution, an interpreter handed git as data (`bash -c 'git status'`), wrappers carrying their own options (`eval "git …"`, `sudo -u me git`, `timeout 5 git`), and spellings other than the bare word (`/usr/bin/git`).
- **Over-caught**: it is quote-blind, so a git command named after a separator *inside* a quoted string still reads as command position — `jj describe -m 'first; git status next'` is denied. Prose that merely mentions git is fine; prose that puts it right after a separator is not.

**Scope of the git-internals rule.** A second, separately-coded branch denies reading or writing the git directory. `.git` must appear as a *whole path component*: `ls .git`, `cat .git/HEAD` and `cat /repo/.git/HEAD` are denied.

- **Not caught**: longer names that merely start with the same letters — `.gitignore`, `.gitattributes` and `.github/` all pass, which matters because this repo's own CI lives in `.github/`.
- **Not caught**: a `.git` *suffix* on a URL or directory name. `jj git clone https://host/o/r.git dir`, `gh repo clone o/r.git dir` and `npm i https://host/o/r.git --save` all pass. An earlier unanchored version of this rule denied all three — including `jj git clone`, which this very hook recommends.
- **Over-caught**: quote-blind here too, so prose naming the directory (`jj describe -m 'the .git directory'`) is denied.

Git plumbing commands are *not* special-cased. `git config` and `git rev-parse` are denied by the raw-git rule above like any other subcommand, and get advice specific to them.

The authoritative list is the comment block in `scripts/block-raw-git.sh`, which is byte-identical across this plugin and `peer-review-jj` and pinned by assertions in `project-setup-jj/tests/test-block-raw-git.sh`. `commit-commands-jj` depends on this plugin for the wall rather than shipping its own copy (#128), so those assertions guard its commands too. Every jj command the deny messages recommend is checked to exist *and* be runnable by `.github/tests/test-jj-recommendations.sh`. It is a guardrail against habit, not a sandbox — anyone who needs git can disable the plugin.

## Flags the Installed jj Does Not Have

The plugin registers a second `PreToolUse` hook on `Bash`, `scripts/check-jj-flags.sh`, also active as soon as the plugin is enabled. It rejects a long flag that the jj on this machine does not accept.

`jj git push --allow-new` is the case it was written for: correct for years, now removed — pushing a new bookmark is the default. The habit outlives the flag, and jj's own error actively misleads:

```
error: unexpected argument '--allow-new' found
  tip: a similar argument exists: '--all'
```

`--all` pushes **every** bookmark. Anyone reaching for the old `--allow-new` wanted one new bookmark pushed, which is now just `--bookmark <name>`, so taking that suggestion turns a no-op flag into a repo-wide push. Answering precisely is most of the hook's value.

**The decision is a property, not a list.** There is no table of removed flags to fall out of date: the check asks the installed binary what it accepts via `--help` and denies only what that binary does not list. It is correct across jj upgrades by construction and self-corrects if a flag returns.

**Scope is deliberately narrow.** Like every hook of this kind the matcher is quote-blind, and most jj subcommands take free text that routinely names flags — `jj describe -m "the fixture uses jj new --no-edit"` would be denied by a general version of this check, as would several of this repo's own commit messages. So it runs only for subcommands with no free-text argument anywhere in their surface. `jj git push` is the archetype and currently the whole list. Widening that scope is a claim about a subcommand's argument surface; the boundary note in the script says what the claim has to be.

Pinned by `tests/test-check-jj-flags.sh`, where every deny case is paired with a must-allow case — a hook that denied everything would otherwise pass the deny half of the suite.

## Installation

```bash
claude plugins add muloka/claude-plugins:project-setup-jj
```

## Usage

Run the setup command in any jj project:

```
/project-setup
```

This creates/updates the following in your project:

| File | Purpose |
|------|---------|
| `.claude/hooks/jj-session-start.sh` | SessionStart hook showing jj context |
| `.claude/hooks/jj-workspace-create.sh` | WorktreeCreate hook — creates the jj workspace for `claude --worktree`, `EnterWorktree`, and subagents dispatched with `isolation: "worktree"` under `/tmp/jj-workspaces/<repo>/<name>`, based on `trunk()` (falling back to `@-`, then `@` itself, in a repo with no remote — each guarded against resolving to the root commit, which would give an empty workspace) (an isolated subagent therefore starts from trunk, not from the orchestrator's local stack). In a colocated repo on jj 0.46+ the workspace is also a Git worktree; a stale Git registration left at the same path (a workspace whose directory vanished before it was forgotten) is cleared first, or the add would fail |
| `.claude/hooks/jj-workspace-remove.sh` | WorktreeRemove hook — forgets the workspace and removes the directory. Also callable as `jj-workspace-remove.sh <worktree_path> <cwd>` (used by `/finish` after ExitWorktree); refuses any path outside `/tmp/jj-workspaces/` (or containing `..`). Also clears the workspace's Git worktree registration when `jj workspace forget` could not (jj 0.46+ colocated, directory already gone) — only that path's, never a locked or live one |
| `.claude/settings.json` | Hooks (SessionStart, PreToolUse, PreCompact, WorktreeCreate, WorktreeRemove) + the `Bash(git *)` deny floor — **commit this**, it is what makes fresh clones and jj workspaces enforce the rules (#97) |
| `.claude/settings.local.json` | Personal settings: jj/gh allow-list. **Not** the statusline — that lives in the tracked `settings.json` so jj workspaces inherit it |
| `CLAUDE.md` | jj VCS policy directive inside a managed `jj-project-setup` block (created or updated). A block you have **hand-edited** is never overwritten: when the template later changes, the installer keeps your block, writes the fresh one to `CLAUDE.md.jj-project-setup.new`, and reports `kept_edited` for you to merge by hand |

The SessionStart briefing also warns when the session is in a harness-isolated workspace (one the WorktreeCreate hook made): every `jj git` command is refused there. SessionStart does not re-run on a mid-session `EnterWorktree`, so that case is covered by `/finish`, which leaves the worktree before pushing.

**Restart Claude Code** after running `/project-setup` for the SessionStart hook to take effect.

## What the SessionStart Hook Shows

On every session start, you'll see:

```
== jj Session Context ==

Current change (@):
<current change as JSON>

Local stack (trunk()..@):
qnmwxqnp @ [empty] (no description)     # one compact line per change ahead of
yxurtlwx (main) feat(...): ...          # trunk; markers for @, [empty],
                                        # [conflict] and bookmarks.
                                        # Or "(none — @ is at trunk)"

Conflicts: none            # or "CONFLICTS PRESENT" + the conflicted paths

Workspaces:
<jj workspace list — which workspace @ belongs to, and who else is live>

== Worktree isolation ==   # only when the workspace root is under /tmp/jj-workspaces/
This workspace was created by the WorktreeCreate hook, so the harness guard
is active: every `jj git` command (push, fetch, remote) will be refused here,
and so will compound shell commands (pipes, &&, subshells). Before any remote
step, call ExitWorktree with action keep and continue from the main checkout;
bookmarks and changes are repo-global. Or hand the command to the user as
`! jj git ...`.

Working copy status:
<modified/added files>

Identity:
<user.email>

== jj Workflow Reminder ==
- Use `jj new` to start a fresh change before making edits
- Use `jj describe -m "..."` to set intent on the current change
- Use `jj diff` to review working copy changes
- Never use raw git commands — use jj equivalents
```

## Statusline

Two more commands manage a jj-aware statusline, independent of `/project-setup`:

```
/statusline-jj-setup
```

Copies `.claude/hooks/statusline-jj.sh` into the project and sets it as the `statusLine` command in the **tracked** `.claude/settings.json`. The statusline is a powerline-style bar showing the model, bookmark, change ID, change description, trunk-sync status, context-window percentage, and Anthropic service status.

Both halves are tracked on purpose: a `claude -w` session runs in a jj workspace, which materialises only tracked files, so a statusline configured in the gitignored `.claude/settings.local.json` — or pointing at a script under the gitignored `.claude/scripts/` — silently disappears in every side thread. The configured command resolves the *live* workspace (`$CLAUDE_PROJECT_DIR`, falling back to `jj root`) rather than hardcoding an absolute path to the main checkout.

```
/statusline-jj-remove
```

Removes `statusline-jj.sh` and deletes the `statusLine` key from **both** `.claude/settings.json` and `.claude/settings.local.json`. It clears both `.claude/hooks/` and the legacy `.claude/scripts/`, so a project set up before either move can still uninstall cleanly — and because both scopes apply, removing only one would leave the statusline running.

## Idempotent

Running `/project-setup` multiple times is safe. It will:
- Overwrite scripts with the latest version
- Merge settings without duplicating entries
- Update the jj section in CLAUDE.md and AGENTS.md (via markers) without touching other content

## Other Harnesses (Codex, Antigravity)

In tracked mode `/project-setup` also installs the raw-git guard for Codex and Antigravity (agy), alongside the Claude one. `AGENTS.md` carries the same VCS policy text for both.

| Harness | Files | Before the guard is live |
|---------|-------|--------------------------|
| Codex | `.codex/hooks.json`, `.codex/hooks/` | Trust the project, then approve both hooks in `/hooks`. Until then Codex skips them, and only its terminal app warns at startup: `codex exec` and app-server clients such as T3 Code run without the guard and say nothing ([openai/codex#46210](https://github.com/openai/codex/issues/46210)). |
| Antigravity | `.agents/hooks.json`, `.agents/hooks/` | Trust the workspace at the CLI's startup prompt. |

Commit these files, like `.claude/settings.json`. Restart each harness after setup.

- **Codex's approval pins the handler, not the script.** A re-run that only updates the scripts needs no re-approval; one that changes the hook's `command` does.
- **Codex records each approval by checkout path and by the hook's position in `hooks.json`.** Each clone and each jj workspace needs its own trust and `/hooks` approval, and moving a hook un-approves it even if it is otherwise unchanged ([openai/codex#58011](https://github.com/openai/codex/issues/58011)). A re-run of `/project-setup` keeps its own hook group where it is and reports `codex_hooks=unchanged` when the file needed no change.
- **Codex's sandbox makes `.git` read-only.** In a colocated repo, a jj command that has to snapshot the working copy fails with "Read-only file system" until you approve running it outside the sandbox.
- **agy's CLI sandbox hides your home directory.** Commands agy runs in its terminal sandbox can't see it, so a jj installed there (mise, cargo, `~/.local/bin`) fails with "jj: command not found". The guard itself runs outside the sandbox and still works. Measured on agy 1.6; sessions over `agy acp` (T3 Code) ran jj normally.
- **agy's guard stays silent when it has no objection.** It never answers `allow`, because in agy that auto-approves the call, so agy's own confirmation still applies to everything the guard lets through.
- **jj without git colocated.** Both harnesses find the repository root by `.git`. For Codex, add `project_root_markers = [".git", ".jj"]` to `~/.codex/config.toml`. For agy, start sessions from the repo root. The installer reports `non_colocated=true` in this case.
- **`--local`** skips both harnesses' hooks, but still writes `AGENTS.md`.
- **A conflicted or emptied guard copy fails closed.** An emptied or conflicted `block-raw-git.sh`, `codex-guard.sh` or `agy-guard.sh` blocks (Codex) or denies (agy) shell commands inside the jj checkout until `/project-setup` is re-run; `check-jj-flags.sh` is advisory and is skipped. The tracked copies are mergeable and jj writes conflict markers into them. A conflicted `.codex/hooks.json` or `.agents/hooks.json` is rejected whole by the harness, so resolve those conflicts before relying on the guard.
- Unix only.

## Related Plugins

- **[workspace-jj](../workspace-jj)** — workspace listing and the serial-SDD script replacements
- **[commit-commands-jj](../commit-commands-jj)** — commit, push, and PR workflows for jj

## Requirements

- [jj (Jujutsu)](https://martinvonz.github.io/jj/) must be installed
- [jq](https://jqlang.github.io/jq/) must be installed (for JSON merging)

## Author

[muloka](https://github.com/muloka)
