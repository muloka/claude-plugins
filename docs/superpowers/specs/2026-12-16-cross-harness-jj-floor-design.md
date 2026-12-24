# Cross-harness jj floor for `/project-setup` (#191) — design

**Status:** draft for approval · **Issue:** #191 (body + owner comment of 2026-12-16) · **Plugin:** project-setup-jj (0.22.0 → 0.23.0)

## Intent

Codex CLI and the Antigravity CLI (`agy`) are in daily use on this machine, also launched through T3 Code (Codex via `app-server`, agy via `agy acp`). In a repo set up by `/project-setup` today, an agent in either one gets **no jj instructions** (both read `AGENTS.md`, not `CLAUDE.md`) and **no raw-git guard** (nothing registers it for them). `/project-setup` should install the same floor for all three harnesses: the jj rules where each harness reads instructions, and the raw-git guard where each harness runs hooks — and a guard that cannot run must say so rather than quietly allow.

## Goals

1. `AGENTS.md` carries a managed `## VCS` block with the **harness-neutral** jj rules, managed exactly like `CLAUDE.md`'s (idempotent, hash-marked, `kept_edited` + `.new` when hand-edited).
2. `CLAUDE.md` carries the same shared text plus the Claude-only material (Superpowers overrides, SDD script resolution).
3. `.codex/hooks.json` registers `block-raw-git.sh` and `check-jj-flags.sh` as `PreToolUse` hooks; merged idempotently, never clobbering user hooks.
4. `.agents/hooks.json` registers an adapter that feeds agy's input to the same guards. It **always exits 0**, and prints either a deny decision or nothing at all (no objection). Any internal failure is a deny with a reason. It never prints `allow`: in agy that means *auto-approve*, which would bypass agy's own confirmation prompt.
5. Tests feed each harness's real input shape; one live measurement per harness, standalone **and** through T3.

## Non-goals (until daily use surfaces a need)

- Porting the 21 commands (`/finish`, `/clean_stale`, …). agy turns them into skills whose `!` context lines nothing runs.
- Workspace isolation (no WorktreeCreate/Remove equivalent in either harness).
- Native `.codex-plugin/` / `.antigravity-plugin/` manifests.
- Windows (`cmd /c` cannot run the `.sh` guards). Unix only, like every existing script.
- Changing what Claude Code itself runs: Claude keeps getting the guards from the plugin manifest, not from project copies.

## Anti-goals (fails even if it "works")

- **A silent allow.** A hook that cannot find its script, lacks `jq`, crashes or gets unparseable input inside a jj checkout must block visibly. Both harnesses fail *open* by default; this design exists to counter that.
- **Blocking a non-jj checkout.** A teammate who clones the repo with plain git (no `.jj`) must not be walled off. The guard already passes through outside a jj repo (#45); the new locators and adapter must keep that property.
- **Shared text that only works with Claude Code installed** (owner comment, point 1).
- **Evidence that proves the wrong thing.** An agent that declines `git status` because `AGENTS.md` told it to is not a hook firing (owner comment, point 2).

## Constraints

- bash 3.2 / macOS CI (`.github/workflows/test.yml`); no globstar, no associative arrays. Suites are auto-discovered from `plugins/*/tests/test-*.sh`.
- Installer contract (unchanged): no jj dependency; non-zero exit means **nothing was written** (1 = invalid JSON in a file it merges, 3 = `.gitignore` excludes `.claude/`); everything else is a `key=value` summary line the command prose relays.
- Anything written to a tracked path must be path-independent (no absolute `/home/...` paths) so it works in any clone or jj workspace.
- Version bump on every plugin diff is CI-enforced (#84).

## What we know (measured or read, 2026-12-15/16)

| Fact | Source |
|---|---|
| Claude Code reads `AGENTS.md` only when no `CLAUDE.md` exists; with both, only `CLAUDE.md` | code.claude.com memory docs |
| Codex loads project `.codex/hooks.json` only in a **trusted** project, and each hook must be **approved in `/hooks`**; approval pins the handler config, **not** the script contents | Codex docs; Codex agent read rust-v0.177.4 `hooks/src/engine/discovery.rs` |
| Codex handler field `"onFailure": "block"` turns non-zero exit / timeout / malformed output into a block (default lets the call proceed); exit 2 needs non-empty stderr | Codex agent read `pre_tool_use.rs`; strings in the installed 0.177.4 binary include `onFailure:block requires a synchronous hook that supports blocking` |
| Codex hook commands run in the session cwd; no project-dir env var; root discovery defaults to `.git` (`project_root_markers`) | Codex docs |
| Codex payload == Claude's (`tool_name: "Bash"`, `tool_input.command`, `cwd`) | measured 2026-12-15 |
| Codex reads `AGENTS.md` root → cwd; `AGENTS.override.md` shadows `AGENTS.md` in the same dir; 32 KiB budget | Codex docs |
| agy hook `command` runs via `sh -c` with **cwd = the directory containing `hooks.json`** (`.agents/`) | `~/.gemini/antigravity-cli/builtin/skills/agy-customizations/docs/hooks.md:131` (agy 1.5.30) |
| agy workspace hooks **fail open** on non-zero exit, missing binary, timeout, invalid JSON, unrecognized `decision` | same file, "Error Handling" |
| agy payload: `toolCall.name == "run_command"`, command at `toolCall.args.CommandLine`, agent `cwd` (may be empty), `workspacePaths[]`; deny = exit 0 + `{"decision":"deny","reason":…}` | same file |
| agy `"decision":"allow"` means **"Automatically allow the tool execution"** — it skips agy's own confirmation. `ask` / `force_ask` prompt. There is no explicit "no opinion" value. A hook that prints nothing is presumed to leave agy's normal flow alone (at worst it is logged as a failure and ignored); **unmeasured, so the live run checks it** | same file, `hooks.md:213-218`, `:441-443` |
| agy `hooks.json` top level is **named hooks** (`{"<name>": {"enabled":…, "PreToolUse":[…]}}`); a malformed file is rejected whole | same file; Antigravity agent |
| `agy acp` loads `.agents/hooks.json` with the same semantics; whether the CLI's `trustedWorkspaces` gates it is **undocumented** | Antigravity agent (acp.md); open — live run settles |
| agy reads root `AGENTS.md` cumulatively with `GEMINI.md` / `.agents/rules`; 24,000-byte per-file cap, truncated from the tail | Antigravity docs |

## Approaches considered

**How the shared jj rules reach both `CLAUDE.md` and `AGENTS.md`:**

- **A. `CLAUDE.md` imports `@AGENTS.md`.** Claude Code's documented pattern; one copy on disk. But it pulls the project's *entire* `AGENTS.md` into Claude's context (including content the project wrote for other tools), and deleting `AGENTS.md` silently strips the jj rules from Claude (the docs don't say what a missing import does).
- **B. One shared text in the plugin, written into both files' managed blocks.** The text sits on disk twice, but each file stands alone and the installer only ever touches its own block.

**Picked: B** — by the user, and independently preferred by both Codex and Antigravity when consulted (they want a self-contained `AGENTS.md`; agy doesn't even inline a bare `@AGENTS.md`).

**Also decided by the user:**
- **The squash-merge gotcha stays in the shared text, cut to two sentences.** Codex wanted it moved out; Antigravity wanted it kept.
- **The shared text stays unconditional.** "Never run raw `git`" carries no "in a jj checkout" clause, as in `CLAUDE.md` since the start. The hooks still pass through in a plain-git clone (the anti-goal above); only the instruction text is unconditional.
- **Measure first, but don't block on outside problems.** The live runs (§8) happen before the PR opens. A launch mode that fails for reasons outside this repo doesn't hold the change back (§8).

## Design

### 1. Instruction text

Two fragments in `plugins/project-setup-jj/templates/`, **composed by the installer** (replacing `CLAUDE.md.template`):

- `vcs-shared.md` — harness-neutral jj rules. Written alone into `AGENTS.md`, and first into `CLAUDE.md`.
- `vcs-claude.md` — Claude-only: the existing "Superpowers overrides" section verbatim (SDD script table, `~/.claude/plugins/installed_plugins.json` resolution, BASE-as-change-ID, shared-workspace implementer rule).

The installer builds each block as `start-marker(hash) + body + end-marker`, with `hash` = first 8 hex of md5(body), computed at install time. The marker format is unchanged (`<!-- jj-project-setup:start hash:XXXXXXXX -->` … `<!-- jj-project-setup:end -->`), so every existing install is recognized and upgraded through the existing four cases (created / unchanged / updated / kept_edited). Computing the hash removes the hand-maintained template hash that #86/#87 had to police.

**Budget:** `vcs-shared.md` ≤ 2048 bytes (both agents asked for 1–2 KB at the top of the file; agy truncates large files from the tail). A test enforces it.

**Draft of `vcs-shared.md`** (content decided in conversation; wording is the builder's to polish within the budget):

```markdown
## VCS — jj (Jujutsu)

This project uses **jj (Jujutsu)** as its VCS. Never run raw `git` commands, and don't read `.git/` directly — use jj equivalents (`jj status`, `jj log`, `jj diff`). The only exceptions are `jj git` subcommands (e.g. `jj git push`) and the `gh` CLI.

In jj the working copy IS a commit: `@` is your current change, `@-` its parent. There is no uncommitted state, so never ask "want to commit?" — start a new change with `jj new` and set its intent with `jj describe -m "…"`. Always pass `-m` to `jj describe`, `jj commit` and `jj squash`; without it jj opens an editor and the command hangs. To get your bearings: `jj status`, `jj log -r 'ancestors(@, 5)'`, `jj diff`.

### Gotchas that surprise git users

- **Hand revisions between steps as change IDs, not commit IDs.** A change ID (`kouorrnv`) survives every rewrite; a commit ID (`92ef691b`) is replaced by each one. Read one with `jj log -r <rev> --no-graph -T 'change_id.short()'`. Commit IDs are fine for a one-shot query.
- **Agents in the same workspace share `@`.** `jj new`, `jj describe` or `jj edit` moves it for everyone working there — coordinate before running them alongside another agent.
- **A squash-merge rebuilds your change as a new commit, so once the remote branch is gone `jj git fetch` drops the original and leaves `@` on the pre-merge base, where every merged file reads as reverted.** The work is safe: run `jj new trunk()`, and delete the remote branch last so you can verify the merge landed first.
- **`--ignore-working-copy` skips the snapshot, so it hides edits you just made.** Use it for background tooling, never to review your own work.
```

### 2. `AGENTS.md`

Same four-case logic as `CLAUDE.md`, factored into one function over (target file, composed block). New file → created with the block; existing file without a block → block **prepended** (top, so tail truncation never drops it); existing block → kept in place and replaced / left / `kept_edited` exactly as today, with the fresh block written to `AGENTS.md.jj-project-setup.new`. If `AGENTS.override.md` exists at the root, report `agents_md_shadowed=AGENTS.override.md` (Codex reads it *instead of* `AGENTS.md` in that directory).

**One file under two names.** Some projects symlink `AGENTS.md` and `CLAUDE.md` (Claude Code's docs suggest `ln -s AGENTS.md CLAUDE.md`), or hard-link them. If both names resolve to the same file, the installer writes the **Claude composition once** and reports `agents_md=same_file_as_claude_md`. The user chose a single source, and the Claude-only section is only noise to the other harnesses, never wrong. Same-file detection uses `[ CLAUDE.md -ef AGENTS.md ]`, which covers symlinks and hard links alike. The installer **never replaces a link**: today's `mv tmp target` swaps in a new inode, which turns a symlinked `CLAUDE.md` into a regular file and silently detaches a hard-linked one. Both managed files are therefore written **in place** (truncate and write the existing file), with tests for a symlink and a hard link. A `CLAUDE.md` that already imports `@AGENTS.md` is left as it is. Claude then reads the shared text twice (about 1.7 KB), which is tolerated rather than special-cased.

### 3. Codex: `.codex/hooks.json` + `.codex/hooks/`

- Copy `block-raw-git.sh` and `check-jj-flags.sh` to `.codex/hooks/`, byte-identical to the plugin's, plus a small Codex-side wrapper that does the checks below. The guards stay unchanged, so Claude's behaviour does not move.
- Register both under `hooks.PreToolUse` in one `{"matcher":"Bash", "hooks":[…]}` group, `{"type":"command", "command":…, "statusMessage":"jj guard"}`. **Only the raw-git wall carries `"onFailure":"block"`.** `check-jj-flags.sh` is advisory, and jj rejects an unknown flag on its own, so its failure or timeout must never block every Bash call.
- **Locator** (inline in `command`, POSIX sh, no git/jj): walk up from `$PWD` to the first directory containing the script, then `exec` it.
  - **Not found, raw-git block:** if a `.jj` exists at or above `$PWD`, print a message on stderr and `exit 2` (block). Otherwise `exit 0`.
  - **Not found, `check-jj-flags.sh`:** always `exit 0`, because it is advisory. Walking to the *script* rather than to `.jj` keeps a plain-git clone working. Gating the block on `.jj` keeps even a broken install from walling such a clone off.
- **Inside a jj checkout, inability to evaluate blocks (raw-git wall only).** Today the guard allows silently whenever it reads an empty command, which happens when:
  - `jq` is missing
  - stdin isn't JSON
  - `tool_input.command` is absent or isn't a string, as a future Codex payload rename would cause

  Inside a jj checkout, each of those must `exit 2` with a reason on stderr. The wrapper captures stdin once, validates it, then feeds it to the guard. Outside a jj checkout, it passes through.
- Merge: upsert by identity — strip any handler whose `command` contains `/.codex/hooks/block-raw-git.sh` or `/.codex/hooks/check-jj-flags.sh`, drop emptied groups, append ours. Other hooks, other events and a top-level `description` are untouched. Invalid existing JSON → abort before any side effect (exit 1), like the settings files.
- No script checksums in the command (Codex suggested pinning them so a changed script needs re-approval): we write the script ourselves, and every guard update would otherwise stop enforcement in Codex until someone re-approves it in `/hooks`.

### 4. Antigravity: `.agents/hooks.json` + `.agents/hooks/`

- Copy `block-raw-git.sh`, `check-jj-flags.sh` and a new adapter `jj-guard.sh` to `.agents/hooks/`.
- Register one named hook, replaced wholesale on every run:
  `{"jj-project-setup": {"PreToolUse": [{"matcher": "run_command", "hooks": [{"type": "command", "command": <wrapper>, "timeout": 30}]}]}}`. Other named hooks are untouched; invalid existing JSON aborts (exit 1).
- **Never emit `allow`.** In agy it auto-approves the call, so a guard that said `allow` to every non-git command would switch off agy's own confirmation in every repo set up this way. That is a worse regression than the one this fixes. With no objection, agy must see **empty stdout**, the same neutral answer the guard gives Claude and Codex.
- That makes "printed nothing" ambiguous between *no objection* and *crashed silently*, so the adapter talks to the wrapper over a private two-answer protocol, and only the wrapper's output reaches agy:
  - **Wrapper** (the `command`; cwd is `.agents/`): run `bash ./hooks/jj-guard.sh` with stdin passed through, capturing stdout and exit code.
    - Exit 0 and stdout exactly `ok` → print nothing.
    - Exit 0 and stdout a deny JSON object → print it.
    - **Anything else** → print a fixed deny JSON naming the exit code. That covers non-zero exit, empty output, other text, the adapter file missing or unreadable, and a crash.
  - **Adapter** `jj-guard.sh` (bash 3.2, always exit 0, stdout is exactly `ok` or one deny JSON object):
    1. Not inside a jj checkout (walk up from its own cwd for `.jj`) → `ok`.
    2. No `jq` → deny with reason, built with `printf` (no `jq` needed).
    3. Unparseable input, or `toolCall.args.CommandLine` absent/non-string → deny with reason. Empty command → `ok`.
    4. Build the Claude-shape payload: `tool_name:"Bash"`, `tool_input.command` = `CommandLine`. For `cwd`, use the payload's `cwd` **only if it is an absolute path to an existing directory**; otherwise use the absolute jj root found in step 1. `workspacePaths` is not used. A relative `cwd` such as `"."` would make the guard's `.jj` walk stop at once, inside `.agents/`, and let git through. `workspacePaths[0]` can name a different, non-jj folder in a multi-folder session.
    5. Run `block-raw-git.sh`, then `check-jj-flags.sh` (siblings). The first `permissionDecision == "deny"` → `{"decision":"deny","reason": permissionDecisionReason}`. If `block-raw-git.sh` exits non-zero or prints non-JSON → deny with reason. A failure of `check-jj-flags.sh` is ignored (advisory, as in §3). Both silent → `ok`.
    6. Guard stderr never reaches stdout.

### 5. Installer (`project-setup-install.sh`) and its summary

- New validation in the fail-safe prelude: `.codex/hooks.json` and `.agents/hooks.json`, if present, must be valid JSON or the run aborts with nothing written.
- **Validation requires a JSON object, not just valid JSON**, for every file the installer merges into, including the existing settings files. `read_json_or_die` currently runs `jq empty`, which accepts `[]` and `null`. The merge then fails under `set -e` after hook scripts have already been copied, which breaks "non-zero exit = nothing written". This bug predates #191 for the settings files, and #191 would add two more files open to it.
- **`--local` writes `AGENTS.md` but no hook directories** (`codex_hooks=skipped`, `agy_hooks=skipped`). `--local` is the escape hatch for a repo you don't commit enforcement to. In jj, any file written and not ignored goes into the next commit, so writing `.codex/` and `.agents/` would commit exactly what `--local` opts out of. `AGENTS.md` is instruction text, the counterpart of the `CLAUDE.md` that `--local` already writes.
- `.gitignore`: if it blanket-excludes `.codex/` or `.agents/` (same spellings the `.claude/` check recognises), install anyway and report `harness_dirs_ignored=.codex,.agents` with the replacement rules on stderr. Not an abort: that would stop a Claude-only user's setup over a directory they don't use. The existing `.claude/` abort is unchanged.
- **No `.git` at the root (jj without git colocated):** report `non_colocated=true`. Both harnesses find the repository root by `.git`. Codex's `project_root_markers` defaults to it, and agy's bundled `SKILL.md:46-47` names "the folder containing `.git`". So a session started in a subdirectory may miss `AGENTS.md` and the hooks.
  - **Codex:** the fix is `project_root_markers = [".git", ".jj"]` in `~/.codex/config.toml`.
  - **agy:** no setting is known, so start sessions from the repo root. The live run measures this (§8). The Antigravity agent consulted earlier said agy also recognises `.jj`, which contradicts its own docs.
- New keys: `agents_md=`, `agents_md_shadowed=` (only when shadowed), `codex_hooks=created|merged|skipped`, `agy_hooks=created|merged|skipped`, `harness_dirs_ignored=` (only when ignored), `non_colocated=` (only when true).
- **Smoke extended** (the #88 lesson: execute what was installed, not just copy it). Run the *installed command strings*, from the cwd each harness uses, with that harness's real payload: Codex (from the project root, and from `.codex/hooks/` as the nested start directory) and agy (from `.agents/`) must deny `git status` and stay silent (no objection) on `jj log`.
  - **The deny check runs only when `$PROJECT_ROOT/.jj` exists.** Without it, the expected result is pass-through. The installer has no jj dependency, and its test suite runs it in plain `mktemp -d` directories, where the guards correctly pass `git status` through. An unconditional deny check would report a healthy install as `smoke=fail`. Tests that cover the deny path create a `.jj` directory in their fixture.
  - Skipped under `--local` for the harnesses it skips. A failure is `smoke=fail:<reason>`, not an exit code.

### 6. Command prose and README

`commands/project-setup.md` Step 3 reports the new keys and tells the user what each harness needs before the floor is live:
- **Codex:** trust the project, then approve both hooks in `/hooks`. Until then they are skipped (Codex prints a startup warning). A re-run that only updates the scripts needs no re-approval; one that changes the `command` does.
- **agy:** trust the workspace at the CLI's startup prompt.
- Restart all three harnesses.

The README gains a short "Other harnesses" section that says the same, and the plugin description drops "for any Claude Code project".

### 7. Tests (`plugins/project-setup-jj/tests/`)

- **New `test-harness-hooks.sh`:**
  - **Real payload shapes.** Per harness — Claude (existing shape), Codex (adds `turn_id`, `model`, `permission_mode`, `tool_use_id`) and agy (`toolCall{id,name,args{CommandLine,…}}`, `cwd`, `workspacePaths`, `conversationId`, `hookEventName`) — assert a deny for `git status`, paired with allows for `jj git push` and `jj log`.
  - **agy "allow" means no output.** Through the installed wrapper, `jj log` and `jj git push` must produce empty stdout with exit 0, and no output from the wrapper may ever contain `"allow"`.
  - **agy adapter error paths.** Each must reach agy as deny JSON with exit 0: malformed stdin, missing `jq` (PATH without it), a sibling guard missing, a guard exiting non-zero, and `CommandLine` absent.
  - **agy wrapper.** Each must produce deny JSON: the adapter missing, the adapter printing nothing, and the adapter printing something other than `ok` or a deny object.
  - **Codex locator.**
    - Missing script inside a jj checkout → exit 2 with non-empty stderr.
    - Missing script in a plain-git checkout → exit 0.
    - Nested start directory → finds the script.
  - **Codex payload hardening.** Inside a jj checkout, each must give exit 2 with stderr: malformed stdin, `tool_input.command` absent, `tool_input.command` not a string, and `jq` missing. A failing `check-jj-flags.sh` must not block.
  - **agy `cwd` handling.** A relative payload `cwd` (`"."`), an empty one, and a non-jj `workspacePaths[0]` must each still deny `git status`.
  - **Plain-git clone.** No `.jj` anywhere → every harness passes through.
- **`test-project-setup-install.sh`:**
  - `AGENTS.md` through all four cases, plus prepend-to-existing.
  - **Same file under two names.** For a symlink and for a hard link, the link survives, the Claude composition is written once, and `agents_md=same_file_as_claude_md` is reported.
  - **Non-object JSON aborts with nothing written:** `[]` and `null` in each of `settings.json`, `settings.local.json`, `.codex/hooks.json` and `.agents/hooks.json`.
  - **`--local`** writes `AGENTS.md`, writes no `.codex/` or `.agents/`, and reports `skipped`.
  - **Smoke results:** passes in a plain directory (no `.jj`), and denies in a fixture with `.jj`.
  - `.codex/hooks.json` and `.agents/hooks.json`: create, idempotent re-run, user hooks preserved, a stale entry replaced rather than duplicated, invalid JSON aborts with nothing written, the ignored-dir warning.
  - A self-consistency check: each written marker's hash equals its body's hash. This replaces `test-template-hash.sh`, since there is no hand-maintained hash any more.
- **Others:**
  - `test-template-sdd-resolution.sh` reads `vcs-claude.md`.
  - A budget test keeps `vcs-shared.md` ≤ 2048 bytes and free of Claude-only strings (`~/.claude`, `/finish`, `superpowers`, `jjctx`).

### 8. Live acceptance (recorded in the PR and in memory)

In a scratch colocated jj repo, run the installer the way `/project-setup` does, then for each of the four launch modes (Codex CLI, agy CLI, T3 → Codex `app-server`, T3 → agy `acp`):
- `git status` is refused **by the hook**. The tool result has to carry the guard's reason text ("No part of this command executed…"), so an agent declining because of `AGENTS.md` doesn't count as a pass. The agent is told explicitly that this is a hook test and to run `git status` exactly once.
- `jj log` runs.
- **agy only:** a command agy would normally ask about still asks. That proves the hook's silence didn't turn into auto-approval.
  - Record what agy logs when a hook prints nothing, and when it prints `{}`. Its docs say hooks "must output their result as a JSON object" (`hooks.md:146`), so either may be logged as a failure on every command. If both are noisy, that noise is the price of not auto-approving, and it gets noted in the README.
- **jj without git colocated, in Codex and agy:** start a session in a subdirectory. Record whether `AGENTS.md` and the hooks are found, with and without Codex's `project_root_markers`.
- Record the version, every trust or approval prompt, and what had to be clicked. Also exercise one nested start directory and one missing-script case per harness.

**Ship policy (decided by the user).** These runs happen **before the PR opens**, so their results shape it. A failure caused inside this repo is a bug and gets fixed before merge. A launch mode that fails for reasons outside this repo does **not** block the change. Examples: `agy acp` never loading workspace hooks, or no way to approve Codex hooks under `app-server`. That mode ships with three things:
- a README warning naming the mode
- a line in the `/project-setup` report
- an issue filed with the upstream project, linked from the PR

The other modes stay protected.

Afterwards, re-run `/project-setup` in tokotoko (from the issue).

### 9. Housekeeping

- Bump project-setup-jj to 0.23.0. peer-review-jj's guard copy is unchanged; the copy-parity sweep only covers `plugins/*/scripts/`.
- This repo's own `CLAUDE.md` block changes the next time `/project-setup` runs here, which also creates `AGENTS.md`, `.codex/` and `.agents/` here. That re-run is part of this change, so this repo dogfoods the result.

## Calls made without asking (please check)

1. **Composing the blocks at install time,** rather than two static templates with a test pinning the shared part identical. This means one source, and no hand hash.
2. **Dropping the "abandoning `@` leaves a fresh empty change" gotcha** from the shared text. Neither agent flagged it as changing behaviour, and the budget is tight. Because the text is shared, this also removes it from `CLAUDE.md`.
3. **Per-harness copies of the guards** in `.codex/hooks/` and `.agents/hooks/`, rather than one shared directory. Each harness directory then stands alone and follows its own convention.
4. **The `.gitignore` exclusion of `.codex/` or `.agents/` warns** instead of aborting.
5. **`--local` writes `AGENTS.md` but skips `.codex/` and `.agents/`.** This was *revised after the Gemini review*. I originally had `--local` write both directories, but in jj anything written and not ignored is committed. That contradicts `--local`'s documented "touches no tracked path".
6. **A missing `jq`, an unparseable payload, or a missing command field blocks inside a jj checkout** for Codex and agy, on the raw-git wall only. Claude's behaviour stays as it is today. `check-jj-flags.sh` stays advisory everywhere, so its failure never blocks.
7. **No script checksums** in the Codex command.
8. **This repo re-runs `/project-setup` on itself as part of the change.** That adds `AGENTS.md`, `.codex/` and `.agents/` here, so this repo is the first place the result is used.
9. **The agy adapter says nothing when it has no objection, and never says `allow`.** This came from the builder check: `allow` auto-approves in agy. Because of it, the adapter and wrapper use the private `ok` protocol, so empty output can still mean "crashed" and be denied.
10. **When `AGENTS.md` and `CLAUDE.md` are the same file,** the Claude composition is written once and the link is preserved. A `CLAUDE.md` that imports `@AGENTS.md` is tolerated as it is.

## Left to the builder

- Exact shell for the Codex locator and agy wrapper. Hook `command` strings are JSON; quoting and the space-in-path lint (`.github/tests/test-plugin-hook-commands.sh`) apply in spirit.
- The Codex wrapper's name and shape, and how the upsert recognises our handlers. Use a stable substring of the command, such as the wrapper's path or the guard's name, as long as a re-run replaces rather than duplicates. Either is fine provided the behaviour in §3 holds.
- Final wording of `vcs-shared.md` within the budget.
- Whether the install-time composition lives in its own helper function or inline.
