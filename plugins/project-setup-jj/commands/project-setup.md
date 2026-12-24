---
description: Bootstrap jj (Jujutsu) workflow enforcement for this project
allowed-tools: Bash(jj:*), Bash(bash:*)
---

## Your Task

Bootstrap jj (Jujutsu) workflow enforcement for the current project: install the SessionStart / PreCompact / PreToolUse / Worktree hooks, jj permissions, and the CLAUDE.md VCS section.

**CRITICAL: This is a jj (Jujutsu) plugin. You MUST NOT use ANY raw git commands — always use jj equivalents. The only exceptions are `jj git` subcommands and `gh` CLI.**

## Steps

### Step 1: Gate on a jj repo

Run `jj root`. If it fails, tell the user `/project-setup` requires a jj repository and stop. Otherwise capture the project root.

### Step 2: Run the installer

All install work is done by a deterministic script — do not hand-merge settings or edit CLAUDE.md yourself. Run:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/project-setup-install.sh" "${CLAUDE_PLUGIN_ROOT}" "$(jj root)"
```

If the user passed `--local` to `/project-setup`, forward it as the first argument:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/project-setup-install.sh" --local "${CLAUDE_PLUGIN_ROOT}" "$(jj root)"
```

The script copies the four hook handlers into `.claude/hooks/` and creates/updates the CLAUDE.md `## VCS` section. Settings are split (#97):

- **`.claude/settings.json`** — hooks and `permissions.deny`. Meant to be committed, so a fresh clone or `jj workspace add` checkout enforces the same rules. This is the default.
- **`.claude/settings.local.json`** — `permissions.allow`, plus `statusLine` if `/statusline-jj-setup` is used. Personal, stays untracked.

Both merges are idempotent — re-running never duplicates entries and never touches unrelated config. A tracked install also **removes** the managed hooks from `settings.local.json`: hooks merge additively across scopes, so a registration present in both files fires twice.

`--local` writes all the hook settings to `settings.local.json` and skips the Codex and Antigravity hooks (the pre-#97 behaviour for settings), but it still manages the `CLAUDE.md` and `AGENTS.md` blocks, which are tracked files.

In tracked mode the script also installs the raw-git guard for Codex (`.codex/hooks/`, `.codex/hooks.json`) and Antigravity (`.agents/hooks/`, `.agents/hooks.json`); `--local` skips both.

It prints a `key=value` summary and exits non-zero without writing if an existing settings file, `.codex/hooks.json` or `.agents/hooks.json` is not valid JSON (report the error and stop — do not attempt to repair it automatically).

**Exit 3 — `.gitignore` excludes `.claude/`.** Tracked mode aborts, having written nothing, because neither git nor jj can re-include a file under an excluded directory: a tracked `settings.json` there could never be committed, and adding `!.claude/settings.json` below the blanket rule has no effect. The script prints the replacement rules. Relay them, and offer the two options — narrow the ignore rule and re-run, or re-run with `--local`. Do not edit the user's `.gitignore` yourself.

Earlier versions installed these handlers into `.claude/scripts/`. The script migrates such a project in one run: it re-points the registrations (replacing the old ones rather than adding a second copy beside them) and deletes the four files it owns from `.claude/scripts/`, removing that directory only if nothing else is left in it. Files it does not own — notably `statusline-jj.sh` from `/statusline-jj-setup` — are left alone.

### Step 3: Report

Read the script's `key=value` summary and confirm to the user what was set up:

- Hook handlers installed in `.claude/hooks/` (SessionStart, workspace create/remove); a re-run also removes the retired require-jj-new hook
- Which layout was used — value from `mode=` (`tracked` or `local`)
- `.claude/settings.json` — hooks (SessionStart, PreCompact, PreToolUse, WorktreeCreate, WorktreeRemove) + the `Bash(git *)` deny floor — value from `settings_tracked=` (`created`, `merged`, or `skipped` in `--local` mode). **Tell the user to commit this file** — that is what makes fresh clones and jj workspaces enforce the rules.
- `.claude/settings.local.json` — jj/gh allow-list, and in `--local` mode the hooks too — value from `settings=`
- Legacy `.claude/scripts/` — per the `legacy_scripts=` value: `removed` (migrated and the empty directory cleaned up), `kept_not_empty` (our files removed, directory kept because other files such as `statusline-jj.sh` remain), or `absent` (nothing to migrate)
- CLAUDE.md — per the `claude_md=` value: `created`, `updated`, `unchanged`, `kept_edited`, or `write_failed`. **`kept_edited` means the managed block was hand-edited after install and the template has since changed: the installer left the edited block in place and wrote the fresh one to `CLAUDE.md.jj-project-setup.new`.** Tell the user to merge the two by hand (their hardening plus the new template text), delete the `.new` file, and re-run `/project-setup` — do not merge it for them, and do not present the setup as up to date.
- AGENTS.md — per the `agents_md=` value: `created`, `updated`, `unchanged`, `kept_edited`, or `same_file_as_claude_md`. `kept_edited` gets the same instruction as CLAUDE.md's (merge by hand using `AGENTS.md.jj-project-setup.new`, delete it, re-run, do not present the setup as up to date). `same_file_as_claude_md` means one file serves both harnesses (symlink or hard link); it carries the Claude section too, which is noise to Codex and Antigravity and fine.
- `claude_md=write_failed` / `agents_md=write_failed` — the file could not be written (read-only, or a broken symlink). Relay it as an error with the script's stderr text; the file is unchanged. Do not present the setup as complete.
- `agents_md_shadowed=AGENTS.override.md` (only printed when that file exists) — Codex reads `AGENTS.override.md` instead of `AGENTS.md`, so our block never reaches it. Tell the user to merge the block from `AGENTS.md` into `AGENTS.override.md` by hand.
- `codex_hooks=` — `created`, `merged`, `unchanged` (the hook file already matched and was not rewritten), or `skipped` (`--local`). The guard scripts and hook file for Codex (`.codex/`). **Tell the user to commit them**, like `.claude/settings.json`.
- `agy_hooks=` — `created`, `merged`, `unchanged`, or `skipped` (`--local`). The guard scripts and hook file for Antigravity (`.agents/`). **Tell the user to commit them**, like `.claude/settings.json`.
- `harness_dirs_ignored=<list>` (only printed when a directory is ignored) — `.gitignore` excludes `.codex` and/or `.agents`. The files were written, but a fresh clone or jj workspace will not get them, so the guard is absent there. Tell the user which `.gitignore` line to narrow or remove (the script names it on stderr). Do not edit `.gitignore` yourself.
- `non_colocated=true` (only printed when `.jj` exists and `.git` does not) — see the reminder below.
- Smoke test — value from `smoke=`. `pass` means the copied handlers parse, are
  executable, `jj-session-start.sh` actually ran and emitted valid JSON, and (tracked
  mode) the installed Codex and agy hook commands were run and gave the right
  verdicts. `fail:codex: ...` or `fail:agy: ...` means that harness is unguarded
  even though its files were written.
  `fail:<reason>` means the install is written and registered but a handler does
  not work — report the reason verbatim rather than the summary word, and do not
  present the setup as ready. This key exists because #88 shipped a handler that
  was copied, registered, announced, and dead, with every suite green: they
  covered the installer, not the installed result.

Then remind the user to:
- **Restart Claude Code** for the hooks to take effect
- **Codex** (only if `codex_hooks` is not `skipped`): trust the project, then approve both hooks in `/hooks`. Until then Codex skips them, and only its terminal app warns at startup: `codex exec` and app-server clients such as T3 Code run without the guard and say nothing. Approval is per checkout path, so each clone and each jj workspace needs it once. On `unchanged`, a checkout that was already approved stays approved; on `merged`, check `/hooks` for a hook to re-approve. A re-run that changes only scripts needs no re-approval.
- **Antigravity (agy)** (only if `agy_hooks` is not `skipped`): trust the workspace at its startup prompt.
- **If `non_colocated=true`:** add `project_root_markers = [".git", ".jj"]` to `~/.codex/config.toml`, and start agy from the repo root.
- Restart Codex and Antigravity too.
- Optionally add `.claude/hooks/` to their ignore patterns if they don't want these tracked
