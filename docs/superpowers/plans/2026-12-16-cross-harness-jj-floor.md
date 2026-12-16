# Cross-harness jj floor (#191) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. In this repo, follow CLAUDE.md's SDD notes: jj-native helper scripts (`$SDD`), BASE recorded as a **change ID**, one implementer at a time.

**Goal:** `/project-setup` installs the jj rules (`AGENTS.md`) and the raw-git guard (`.codex/hooks.json`, `.agents/hooks.json`) for Codex and Antigravity as well as Claude Code. Any guard that can't run inside a jj checkout blocks instead of quietly allowing.

**Architecture:** The instruction text moves from one hand-hashed template to two fragments, and the installer composes the managed blocks for `CLAUDE.md` and `AGENTS.md` from them. Each harness gets byte-identical copies of the two existing guards, plus a thin harness-specific wrapper:
- **Codex:** `codex-guard.sh`. Codex's payload already matches Claude's, so the wrapper only validates it and fails closed.
- **Antigravity:** `agy-guard.sh`, which translates agy's payload and verdicts.

Each harness's hook registration ships as a JSON template that the installer merges into the project.

The spec calls the agy adapter `jj-guard.sh`. This plan names the two wrappers `codex-guard.sh` and `agy-guard.sh` so they can't be confused. The behaviour is unchanged.

**Tech Stack:** bash 3.2, jq, POSIX sh (hook command strings), md5/md5sum.

**Spec:** `docs/superpowers/specs/2026-12-16-cross-harness-jj-floor-design.md` (approved 2026-12-16). Read it with this plan; section numbers below (§N) refer to it.

## Global Constraints

- bash 3.2-safe everywhere: no globstar, associative arrays, `mapfile`, or `${v,,}`. CI runs macOS and Linux (`.github/workflows/test.yml`), so tests are run with `/bin/bash`.
- **Never run raw `git`**, including in tests and fixtures. Fixtures fake a jj checkout with `mkdir .jj`.
- Installer contract: no jj dependency. A non-zero exit means **nothing was written**: 1 is invalid or non-object JSON, 3 is a `.gitignore` that excludes `.claude/`. Everything else is a `key=value` summary line.
- Anything written to a tracked path is path-independent, with no absolute `/home/...` paths.
- **Never emit `"decision":"allow"` to agy.** In agy, `allow` auto-approves the call. With no objection, agy gets empty stdout.
- Raw-git wall: inside a jj checkout, inability to evaluate a command blocks it. Outside one, it passes through. `check-jj-flags.sh` is advisory everywhere, so its failure never blocks.
- Managed-block marker format is unchanged: `<!-- jj-project-setup:start hash:XXXXXXXX -->` … `<!-- jj-project-setup:end -->`, where the hash is the first 8 hex digits of md5(body).
- `vcs-shared.md` ≤ 2048 bytes, with no Claude-only strings.
- Test house style:
  - `ok`/`bad` counters, ending in `[ "$fail" -eq 0 ]`.
  - New suites go in `plugins/project-setup-jj/tests/test-*.sh`, where they are auto-discovered.
  - Write each test fail-first.
- Each task is one jj change: start with `jj new`, end with `jj describe -m "<msg>"`. Never ask "want to commit?".

## Review Focus

1. **A project path containing a space.** The Codex locator, the agy wrapper and the installer's copies must all still deny `git status`. Pinned in Task 4, Task 5 and Task 6.
2. **A multi-line or heredoc command arriving in agy's `CommandLine`.** It must get the same verdict Claude gives: `git` on line 2 is denied, and `git` inside a heredoc body is not. Pinned in Task 5.
3. **An agent whose cwd is a subdirectory of the repo.** Codex starts the hook there, and agy sends an absolute subdir in `cwd`. Both must still deny. Pinned in Task 4 and Task 5.
4. **A non-ASCII deny reason.** The guard's reason ends with an em dash. agy must receive valid JSON, not mangled bytes. Pinned in Task 5.
5. **Re-running the installer after a user edits `.codex/hooks.json`,** for example by adding their own handler to our group or moving ours. The re-run must replace ours without duplicating it, and keep theirs. Pinned in Task 6.

---

### Task 1: Merged JSON files must be objects

The installer's JSON check runs `jq empty`, which accepts `[]` and `null`. The merge then fails after the hook scripts are already copied (spec §5). This bug predates #191.

**Files:**
- Modify: `plugins/project-setup-jj/scripts/project-setup-install.sh:85-95` (`read_json_or_die`)
- Test: `plugins/project-setup-jj/tests/test-project-setup-install.sh` (extend Case 6)

**Interfaces:**
- Produces: `read_json_or_die <path>`, which prints the file's JSON, or `{}` if the file is absent. It exits 1 with `ERROR: <path> exists but is not a JSON object; refusing to overwrite.` on stderr when the file isn't a JSON object, including an empty file. Tasks 3 and 6 call it on new paths.

- [ ] **Step 1: Write the failing tests.** After Case 6, loop over the bodies `'[]'`, `'null'`, `'"s"'`, `'42'` and an empty file. Write each one to `$P/.claude/settings.local.json` and assert three things: a non-zero exit, the file left byte-identical, and `! -d "$P/.claude/hooks"`. Repeat the loop for `.claude/settings.json` in tracked mode (`bash "$INSTALL" "$PLUG" "$P"`).
- [ ] **Step 2: Run it and expect FAIL.** Run `/bin/bash plugins/project-setup-jj/tests/test-project-setup-install.sh`. The `[]` and `null` cases fail, because they currently exit non-zero only after `.claude/hooks` exists.
- [ ] **Step 3: Change `read_json_or_die`.** Replace `jq empty` with `jq -e 'type == "object"'`, and change the error text to the one above.
- [ ] **Step 4: Run the suite and expect PASS,** with the existing malformed-JSON cases still passing.
- [ ] **Step 5: Describe the change.** Run `jj describe -m "fix(project-setup-jj): refuse non-object JSON before writing anything"`, then `jj new`.

### Task 2: Instruction fragments and the composed `CLAUDE.md` block

**Files:**
- Create: `plugins/project-setup-jj/templates/vcs-shared.md`
- Create: `plugins/project-setup-jj/templates/vcs-claude.md`
- Delete: `plugins/project-setup-jj/templates/CLAUDE.md.template`
- Delete: `plugins/project-setup-jj/tests/test-template-hash.sh`
- Modify: `plugins/project-setup-jj/scripts/project-setup-install.sh`: `TEMPLATE=` (line 59), §4 (lines 334-400), and the comment at line 348
- Modify: `plugins/project-setup-jj/tests/test-project-setup-install.sh:24-42`, the fixture plugin and its hash
- Modify: `plugins/project-setup-jj/tests/test-template-sdd-resolution.sh:24` (`T=`)
- Create: `plugins/project-setup-jj/tests/test-vcs-templates.sh`

**Interfaces:**
- Produces (installer functions, used by Task 3):
  - `compose_block <out-file> <fragment>...` concatenates the fragments with exactly one blank line between them, and writes `start-marker(hash) + body + end-marker` to `<out-file>`. The hash is `md5hash` of the body, and the body ends in a single newline. The hash must equal what the existing `body_hash` code computes for the lines between the markers.
  - `install_managed_block <target> <block-file>` echoes one of `created|unchanged|updated|kept_edited`. It keeps today's four-case logic, but takes `tmpl_hash` from the block file's marker. It **writes in place**: build the new content in `"$target.tmp"`, then `cat "$target.tmp" > "$target"; rm -f "$target.tmp"`. It never uses `mv` over the target. On `kept_edited` it copies the block to `"$target.jj-project-setup.new"`.
- Fragment paths: `$PLUGIN_ROOT/templates/vcs-shared.md`, `$PLUGIN_ROOT/templates/vcs-claude.md`. The `CLAUDE.md` block is composed from `vcs-shared.md vcs-claude.md`.

- [ ] **Step 1: Write the fragments.**
  - **`vcs-shared.md`** is exactly the draft fenced under spec §1, "Draft of `vcs-shared.md`". It starts at `## VCS — jj (Jujutsu)` and has no markers. The owner fixed that text, so don't reword it.
  - **`vcs-claude.md`** is lines 15-40 of the current `CLAUDE.md.template` verbatim (`### Superpowers overrides` through the "Implementers share the default workspace" paragraph).
- [ ] **Step 2: Write the failing test `test-vcs-templates.sh`.** It needs these assertions, all against the real plugin root `$ROOT/plugins/project-setup-jj`:
  - `vcs-shared.md` is ≤ 2048 bytes (`wc -c`).
  - `vcs-shared.md` contains none of `~/.claude`, `/finish`, `uperpowers`, `jjctx`, `installed_plugins`.
  - `vcs-shared.md` contains `jj git`, `gh`, `change ID`, `jj new trunk()`, `--ignore-working-copy` and `-m`.
  - `vcs-claude.md` contains `### Superpowers overrides` and exactly one ```` ```bash ```` fence.
  - Running the installer with `--local` on a fresh `mktemp -d` against the real plugin root gives a `CLAUDE.md` whose marker hash equals md5_8 of the lines strictly between its markers.
- [ ] **Step 3: Run it and expect FAIL.** The installer still reads the deleted template.
- [ ] **Step 4: Point the existing tests at the fragments.**
  - **`test-template-sdd-resolution.sh`:** change `T=` to `vcs-claude.md`.
  - **`test-project-setup-install.sh`:** the fixture writes `$PLUG/templates/vcs-shared.md` as `## VCS — jj (Jujutsu)\n\nUse jj, not git.\n` and `vcs-claude.md` as `### Claude only\n\nClaude-specific line.\n`. Delete the `BODYHASH` stamping (lines 38-42). Case 5c's `grep -q 'Use jj, not git.'` stays valid.
  - **The smoke fixture at line 485:** it copies `CLAUDE.md.template`. Copy both fragments instead.
  - Delete `test-template-hash.sh`.
- [ ] **Step 5: Implement `compose_block` and `install_managed_block`.** Replace §4 with `compose_block "$BLOCK_CLAUDE" vcs-shared.md vcs-claude.md` followed by `claude_outcome=$(install_managed_block "$CLAUDE_MD" "$BLOCK_CLAUDE")`. `BLOCK_CLAUDE` is a `mktemp` file, removed on EXIT. Keep every existing comment that explains a case, such as the line-1 marker and the edited-block detection, and move each to its new home.
- [ ] **Step 6: Run both suites and expect PASS.** Run `/bin/bash plugins/project-setup-jj/tests/test-vcs-templates.sh` and `/bin/bash plugins/project-setup-jj/tests/test-project-setup-install.sh`. All existing `claude_md` cases 5a-5i must still pass; they are the regression net for the refactor.
- [ ] **Step 7: Add the link tests,** in `test-project-setup-install.sh`, after Case 5:
  - `ln -s` a `real.md` as `CLAUDE.md`, install, and assert `[ -L "$P/CLAUDE.md" ]` and that `real.md` contains the marker.
  - `ln` (hard link) `CLAUDE.md` as `other.md`, install, and assert `other.md` contains the marker (`[ "$P/CLAUDE.md" -ef "$P/other.md" ]`).
- [ ] **Step 8: Run the suite and expect PASS.**
- [ ] **Step 9: Describe the change.** Run `jj describe -m "refactor(project-setup-jj): compose the managed block from shared + Claude fragments; write in place"`, then `jj new`.

### Task 3: `AGENTS.md` managed block

**Files:**
- Modify: `plugins/project-setup-jj/scripts/project-setup-install.sh` (§4, right after the `CLAUDE.md` pass)
- Test: `plugins/project-setup-jj/tests/test-project-setup-install.sh` (new "Case 11: AGENTS.md")

**Interfaces:**
- Consumes: `compose_block` and `install_managed_block` from Task 2.
- Produces summary keys:
  - `agents_md=created|unchanged|updated|kept_edited|same_file_as_claude_md`
  - `agents_md_shadowed=AGENTS.override.md`, printed only when `$PROJECT_ROOT/AGENTS.override.md` exists

  The keys are printed right after `claude_md=`, and in both modes.

- [ ] **Step 1: Write the failing tests.**
  - **Fresh install:** `AGENTS.md` exists. Its block body equals the `vcs-shared.md` fixture alone, so it does not contain `Claude-specific line.`. The summary shows `agents_md=created`.
  - **Re-run:** byte-identical, and the summary shows `agents_md=unchanged`.
  - **Existing `AGENTS.md` without a block:** given `# Mine\n`, the block is prepended and line 1 is the start marker. `# Mine` is kept.
  - **Stale block:** a stale block from `stale_block 'OLD BODY'` is replaced, with the surrounding lines intact.
  - **Hand-edited block:** given a block that doesn't match its recorded hash, the summary shows `agents_md=kept_edited`, and `AGENTS.md.jj-project-setup.new` exists.
  - **`CLAUDE.md` symlinked to `AGENTS.md`:**
    - The summary shows `agents_md=same_file_as_claude_md`.
    - `CLAUDE.md` is still a symlink.
    - `AGENTS.md` contains `Claude-specific line.`, which is the Claude composition, written once.
    - `AGENTS.md` has exactly one start marker.
  - **`AGENTS.md` symlinked to `CLAUDE.md`:** the same assertions as above.
  - **`AGENTS.md` hard-linked to `CLAUDE.md`:** the same assertions, plus the two files still satisfy `-ef`.
  - **`AGENTS.override.md` present:** the summary contains `agents_md_shadowed=AGENTS.override.md`.
  - **`--local`:** `AGENTS.md` is still written.
- [ ] **Step 2: Run it and expect FAIL.**
- [ ] **Step 3: Implement the `AGENTS.md` pass.**
  - If `CLAUDE.md` and `AGENTS.md` both exist and `[ "$CLAUDE_MD" -ef "$AGENTS_MD" ]`, report `same_file_as_claude_md` and write nothing more. The `CLAUDE.md` pass already wrote through the link.
  - Otherwise, compose a block from `vcs-shared.md` alone and run `install_managed_block`.
  - Check `-ef` *after* the `CLAUDE.md` pass, so a `CLAUDE.md` that was just created and is reached through a symlink resolves correctly.
- [ ] **Step 4: Run the suite and expect PASS.**
- [ ] **Step 5: Relay the new keys in the command.** In `commands/project-setup.md` Step 3, add two bullets:
  - **`agents_md=`:** `kept_edited` gets the same instruction as `CLAUDE.md`'s. `same_file_as_claude_md` means one file serves both, and the Claude section is noise to the other harnesses, which is fine.
  - **`agents_md_shadowed=`:** Codex reads `AGENTS.override.md` instead of `AGENTS.md`, so the user must merge our block into it.
- [ ] **Step 6: Describe the change.** Run `jj describe -m "feat(project-setup-jj): manage a VCS block in AGENTS.md (#191)"`, then `jj new`.

### Task 4: Codex wrapper and hook registration template

**Files:**
- Create: `plugins/project-setup-jj/scripts/codex-guard.sh`
- Create: `plugins/project-setup-jj/templates/codex-hooks.json`
- Create: `plugins/project-setup-jj/tests/test-harness-hooks.sh` (the Claude and Codex sections)

**Interfaces:**
- Produces `codex-guard.sh [--advisory] <guard-basename>`. The guard is a sibling script (`"$(cd "$(dirname "$0")" && pwd)/<guard-basename>"`), and stdin is the Codex payload.
  - **Outside a jj checkout** (no `.jj` at or above `$PWD`): `exit 0`, with no output.
  - **Strict mode** (the default), inside a jj checkout:
    - If `jq` is missing, stdin isn't JSON, or `.tool_input.command` isn't a string → print `jj guard: <reason>` on stderr and `exit 2`.
    - Otherwise, pipe stdin into `bash <guard>`. If the guard exits non-zero → stderr, then `exit 2`.
    - Otherwise, print the guard's stdout (deny JSON or nothing) and `exit 0`.
  - **`--advisory`:** any failure → `exit 0` with no output. Otherwise, pass the guard's stdout through.
- Produces `templates/codex-hooks.json`, with exactly one `PreToolUse` group, `matcher: "Bash"`, holding two handlers:
  1. `{"type":"command","command":<strict locator → codex-guard.sh block-raw-git.sh>,"onFailure":"block","statusMessage":"jj guard: raw git"}`
  2. `{"type":"command","command":<advisory locator → codex-guard.sh --advisory check-jj-flags.sh>,"statusMessage":"jj guard: jj flags"}`

  Each command contains the literal `.codex/hooks/codex-guard.sh`, which is the identity Task 6 matches on.
- **Locator algorithm** (POSIX sh, inline in the command, no git or jj). Walk `d` up from `$PWD` to `/`, and at the first `[ -f "$d/.codex/hooks/codex-guard.sh" ]`, run `exec bash "$d/.codex/hooks/codex-guard.sh" …`.
  - **Not found, strict:** walk again for `.jj`. If one is found, `echo 'jj guard: .codex/hooks/codex-guard.sh not found — re-run /project-setup' >&2; exit 2`.
  - **Not found, otherwise:** `exit 0`.
  - Quote every `"$d"`.

- [ ] **Step 1: Write the failing tests** in `test-harness-hooks.sh`.
  - **Fixture:** `P="$(mktemp -d)/proj with space"` contains `.jj/`, `.codex/hooks/` and `sub/dir/`. Copy `block-raw-git.sh`, `check-jj-flags.sh` and `codex-guard.sh` from `plugins/project-setup-jj/scripts/` into `.codex/hooks/`.
  - **Commands:** `CX_STRICT` and `CX_ADV` are read from the template with `jq -r '.hooks.PreToolUse[0].hooks[0].command'` and `jq -r '.hooks.PreToolUse[0].hooks[1].command'`.
  - **`codex_payload <cmd> <cwd>`** builds, with `jq -nc --arg`: `{session_id:"s", turn_id:"t", transcript_path:null, cwd:$cwd, hook_event_name:"PreToolUse", model:"m", permission_mode:"default", tool_name:"Bash", tool_use_id:"u", tool_input:{command:$cmd}}`.
  - **`run_cx <cmd-string> <start-dir> <stdin>`** runs `(cd "$start" && printf '%s' "$stdin" | sh -c "$cmd")` and captures stdout, stderr and rc.
  - **Assertions:**
    - **Claude row** (block-raw-git fed directly, as a reference): `git status` gives `.hookSpecificOutput.permissionDecision == "deny"`. `jj log` and `jj git push --bookmark x` give empty output.
    - **Codex, from `$P`:** `git status` gives deny JSON with rc 0. `jj log` and `jj git push --bookmark x` give empty stdout with rc 0.
    - **Codex, from `$P/sub/dir`** with payload cwd `$P/sub/dir`: `git status` is still denied.
    - **Codex, malformed stdin `{not json`:** rc 2 and non-empty stderr.
    - **Codex, `{"tool_input":{}}`:** rc 2.
    - **Codex, `tool_input.command: 42`:** rc 2.
    - **Codex, no `jq`** (PATH = a temp bin dir symlinking `sh bash dirname cat grep sed tr` only): rc 2.
    - **Codex, script missing** (`rm .codex/hooks/codex-guard.sh` in a copy of the fixture): rc 2 and stderr names `re-run /project-setup`.
    - **Codex, script missing in a plain-git fixture** (no `.jj`): rc 0 with empty output.
    - **Codex, plain-git fixture with scripts present:** `git status` gives rc 0 with empty output, which is pass-through.
    - **Codex advisory, with `check-jj-flags.sh` replaced by `exit 7`:** rc 0 with empty output.
- [ ] **Step 2: Run it and expect FAIL.** Run `/bin/bash plugins/project-setup-jj/tests/test-harness-hooks.sh`. The files don't exist yet.
- [ ] **Step 3: Implement `codex-guard.sh`.** It reads stdin once into a variable (`input=$(cat)`). No `set -e`.
- [ ] **Step 4: Write `templates/codex-hooks.json`.** It must pass `jq empty`.
- [ ] **Step 5: Run the suite and expect PASS.**
- [ ] **Step 6: Describe the change.** Run `jj describe -m "feat(project-setup-jj): Codex guard wrapper + hook template, fail closed in jj checkouts (#191)"`, then `jj new`.

### Task 5: Antigravity adapter and hook registration template

**Files:**
- Create: `plugins/project-setup-jj/scripts/agy-guard.sh`
- Create: `plugins/project-setup-jj/templates/agy-hooks.json`
- Modify: `plugins/project-setup-jj/tests/test-harness-hooks.sh` (agy section)

**Interfaces:**
- Produces `agy-guard.sh` (bash 3.2). Its stdin is agy's PreToolUse payload. It **always** exits 0, and its stdout is exactly `ok` or one line beginning `{"decision":"deny","reason":`, built with `jq -cn --arg r … '{decision:"deny",reason:$r}'`, or with `printf` when `jq` is missing. Logic per spec §4 steps 1-6:
  - **jj root:** `.jj` found by walking up from `$PWD`, which is `.agents/` at runtime.
  - **`cwd` for the guard:** the payload's `cwd` only if it is absolute and `-d`. Otherwise use the jj root. `workspacePaths` is never read.
  - **Sibling guards:** `block-raw-git.sh`, then `check-jj-flags.sh`. A `check-jj-flags.sh` failure is ignored.
- Produces `templates/agy-hooks.json`: `{"jj-project-setup":{"PreToolUse":[{"matcher":"run_command","hooks":[{"type":"command","command":<WRAPPER>,"timeout":30}]}]}}`.
- **Wrapper** (POSIX sh, cwd `.agents/`): `out=$(bash ./hooks/agy-guard.sh 2>/dev/null); rc=$?`.
  - rc 0 and `out` = `ok` → print nothing.
  - rc 0 and `out` starts with `{"decision":"deny","reason":` → print it.
  - Else → `printf '{"decision":"deny","reason":"jj guard failed (exit %s): .agents/hooks/agy-guard.sh is missing or broken — re-run /project-setup"}\n' "$rc"`.
  - Always exit 0.

- [ ] **Step 1: Write the failing tests** in the agy section.
  - **Fixture:** the same `proj with space` fixture shape, with `.agents/hooks/` holding `block-raw-git.sh`, `check-jj-flags.sh` and `agy-guard.sh`. `AGY_CMD` comes from the template with `jq -r '."jj-project-setup".PreToolUse[0].hooks[0].command'`. `run_agy` runs from `$P/.agents`.
  - **`agy_payload <cmd> <cwd>`** builds: `{conversationId:"c", hookEventName:"PreToolUse", cwd:$cwd, workspacePaths:[$cwd], modelName:"m", stepIdx:1, toolCall:{id:"t", name:"run_command", args:{CommandLine:$cmd, WaitMsBeforeAsync:0}}}`.
  - **Allow means silence:**
    - `jj log` and `jj git push --bookmark x` give empty stdout with rc 0.
    - Across every case in this section, no stdout ever contains `"allow"`.
  - **Denies:**
    - `git status` gives stdout that parses with `jq -e '.decision == "deny" and (.reason | length > 0)'`. This also pins Review Focus 4: the reason's em dash survives as valid JSON.
    - `$'jj log\ngit status'` is denied.
    - A heredoc body line starting with `git` is not denied. Reuse a must-allow heredoc case shape from `test-block-raw-git.sh`.
  - **Payload `cwd` handling:**
    - cwd `$P/sub/dir` (absolute subdir): `git status` is denied.
    - cwd `"."`: `git status` is denied.
    - cwd `""`: `git status` is denied.
    - cwd `""` with `workspacePaths: ["/tmp"]` (a non-jj path): `git status` is denied.
  - **Error paths** (each gives deny JSON with rc 0):
    - malformed stdin
    - `toolCall.args.CommandLine` absent
    - `CommandLine: 42`
    - no `jq` (the same restricted PATH as Task 4)
    - `block-raw-git.sh` replaced by `exit 7`
    - `block-raw-git.sh` replaced by `echo garbage`
  - **Wrapper failures** (each gives deny JSON with rc 0):
    - `agy-guard.sh` removed
    - `agy-guard.sh` replaced by `exit 0` with no output
    - `agy-guard.sh` replaced by `echo hello`
  - **Advisory guard:** `check-jj-flags.sh` replaced by `exit 7` still gives empty stdout for `jj log`.
  - **Plain-git fixture** (no `.jj`): `git status` gives empty stdout with rc 0.
  - **Removed flag through agy:** if `jj` is on PATH, `jj git push --allow-new` is denied, proving `check-jj-flags.sh` is wired. Otherwise, `echo "  SKIP: jj not installed"`.
- [ ] **Step 2: Run it and expect FAIL.**
- [ ] **Step 3: Implement `agy-guard.sh`.**
- [ ] **Step 4: Write `templates/agy-hooks.json`.** It must pass `jq empty`.
- [ ] **Step 5: Run the suite and expect PASS.** Also run `/bin/bash .github/tests/test-script-copy-parity.sh`. It must stay green, because the new basenames exist in one plugin only.
- [ ] **Step 6: Describe the change.** Run `jj describe -m "feat(project-setup-jj): Antigravity adapter + hook template; silent when no objection, never allow (#191)"`, then `jj new`.

### Task 6: Installer writes the Codex and agy floor

**Files:**
- Modify: `plugins/project-setup-jj/scripts/project-setup-install.sh`: the prelude (§0/§0b), a new step after §2, and the summary
- Modify: `plugins/project-setup-jj/tests/test-project-setup-install.sh`: the fixture and a new "Case 12: harness hooks"
- Modify: `plugins/project-setup-jj/commands/project-setup.md` (Step 2 and Step 3)

**Interfaces:**
- Consumes:
  - `read_json_or_die` (Task 1)
  - `templates/codex-hooks.json`, `scripts/codex-guard.sh` (Task 4)
  - `templates/agy-hooks.json`, `scripts/agy-guard.sh` (Task 5)
- Produces:
  - **Installed files:**
    - `.codex/hooks/{block-raw-git.sh,check-jj-flags.sh,codex-guard.sh}` and `.agents/hooks/{block-raw-git.sh,check-jj-flags.sh,agy-guard.sh}`, all `chmod +x`.
    - `.codex/hooks.json` and `.agents/hooks.json`.
  - **Summary keys:**
    - `codex_hooks=created|merged|skipped`
    - `agy_hooks=created|merged|skipped`
    - `harness_dirs_ignored=<comma list>`, only when a directory is ignored
    - `non_colocated=true`, only when `$PROJECT_ROOT/.jj` exists and `$PROJECT_ROOT/.git` doesn't
- **Codex merge:** the installed `.codex/hooks.json` = existing ∪ template.
  - For every `.hooks.PreToolUse` group, drop handlers whose `command` contains `.codex/hooks/codex-guard.sh`, then drop groups left empty.
  - Append the template's group.
  - Every other key is untouched, including `description` and other events.
- **agy merge:** existing `+` template, which replaces only the `"jj-project-setup"` key.

- [ ] **Step 1: Extend the test fixture.** Copy the real `block-raw-git.sh`, `check-jj-flags.sh`, `codex-guard.sh` and `agy-guard.sh` into `$PLUG/scripts/`, and the real `codex-hooks.json` and `agy-hooks.json` into `$PLUG/templates/`, all from `$SCRIPT_DIR/../`.
- [ ] **Step 2: Write the failing tests** (Case 12, tracked mode unless noted):
  - **Fresh install:** all six scripts are present and executable. `.codex/hooks.json` has exactly 2 handlers containing `codex-guard.sh`, the first with `onFailure == "block"` and the second without `onFailure`. `.agents/hooks.json` has the `jj-project-setup` key. The summary shows `codex_hooks=created` and `agy_hooks=created`.
  - **Re-run:** both JSON files are byte-identical, and the summary shows `merged`.
  - **Your own hooks are kept:**
    - A pre-existing `.codex/hooks.json` with a user `PostToolUse` hook, a `description`, and a user handler `{"type":"command","command":"echo mine"}` **inside a `Bash` group alongside a stale copy of ours** ends with the user's three things intact and exactly 2 `codex-guard.sh` handlers (Review Focus 5).
    - A pre-existing `.agents/hooks.json` with a `"mine"` named hook keeps it.
  - **Invalid hook files abort:** `.codex/hooks.json` = `{bad` → non-zero exit, nothing written (no `.claude/hooks`, no `CLAUDE.md`, no `.agents`). The same for `.agents/hooks.json` = `[]`.
  - **`--local`:** no `.codex` or `.agents` directory exists, the summary shows `codex_hooks=skipped` and `agy_hooks=skipped`, and `AGENTS.md` exists.
  - **Ignored directory:** with `.gitignore` = `.codex/\n`, the install succeeds (rc 0), `.codex/hooks.json` exists, the summary shows `harness_dirs_ignored=.codex`, and stderr names the rule.
  - **`.git` checks:** with `mkdir "$P/.jj"` and no `.git`, the summary shows `non_colocated=true`. With `.jj` and a `.git` file, the key is absent. In a plain temp dir (neither), the key is absent.
  - **Project path with a space:** a fixture under `proj with space` installs, and the installed Codex command, run from it with a `git status` payload (`.jj` present), denies (Review Focus 1).
- [ ] **Step 3: Run it and expect FAIL.**
- [ ] **Step 4: Implement the prelude.**
  - In tracked mode only, add `codex_base=$(read_json_or_die "$PROJECT_ROOT/.codex/hooks.json")` and `agy_base=…` before any side effect.
  - Generalise the §0b blanket-exclude scan into `blanket_ignore_rule <dir>`, which echoes the matching `.gitignore` line or nothing, and recognises the same six spellings per directory.
  - `.claude` still aborts with exit 3. `.codex` and `.agents` only collect into `harness_dirs_ignored`, with an explanation on stderr: our files are written but a fresh clone won't get them, so narrow or remove that line.
- [ ] **Step 5: Implement the harness step.** After §2, and skipped entirely under `--local`:
  - `mkdir -p`, then copy the scripts and run `chmod +x`.
  - Write each merged JSON with `jq … > file`, using the template read with `--slurpfile`.
  - Print the keys right after `agents_md`.
- [ ] **Step 6: Run the suite and expect PASS.** Also run `test-harness-hooks.sh`.
- [ ] **Step 7: Update the command prose** in `commands/project-setup.md`:
  - **Step 2:** one sentence saying the script also installs the Codex and agy guards (skipped under `--local`).
  - **Step 3:** a bullet each for `codex_hooks`, `agy_hooks`, `harness_dirs_ignored` and `non_colocated`.
  - **Step 3 reminder list:**
    - **Codex:** trust the project, then approve both hooks in `/hooks`. Until then they are skipped, and Codex warns at startup. A re-run that changes only scripts needs no re-approval.
    - **agy:** trust the workspace at its startup prompt.
    - **`non_colocated=true`:** add `project_root_markers = [".git", ".jj"]` to `~/.codex/config.toml`, and start agy from the repo root.
    - Restart all three tools.
- [ ] **Step 8: Describe the change.** Run `jj describe -m "feat(project-setup-jj): install the raw-git guard for Codex and Antigravity (#191)"`, then `jj new`.

### Task 7: Smoke executes the installed harness hooks

**Files:**
- Modify: `plugins/project-setup-jj/scripts/project-setup-install.sh` (§6, the smoke section)
- Modify: `plugins/project-setup-jj/tests/test-project-setup-install.sh` (the smoke section, lines 471-536)
- Modify: `plugins/project-setup-jj/commands/project-setup.md` (the Step 3 `smoke=` bullet)

**Interfaces:**
- Consumes: the installed `.codex/hooks.json` (the handlers containing `codex-guard.sh`), the installed `.agents/hooks.json` (`."jj-project-setup"`), and the payload shapes from Tasks 4 and 5. Re-derive these inside the installer: don't source the test file.
- Produces: `smoke=fail:<harness>: <what>`, for example `smoke=fail:codex: git status not denied from .codex/hooks`. It is still never fatal.

- [ ] **Step 1: Write the failing tests:**
  - **Plain temp dir, existing fixture:** `smoke=pass`. This pins the false-failure from spec §5.
  - **Fixture with `mkdir .jj`:** `smoke=pass`.
  - **Fixture with `.jj` whose plugin `codex-guard.sh` is replaced by `exit 0`** (a guard that allows everything): `smoke=fail:codex:` with a reason mentioning `git status`.
  - **The same for `agy-guard.sh` replaced by `echo ok`:** `smoke=fail:agy:`.
  - **`--local` with `.jj`:** `smoke=pass`, and no harness is checked.
- [ ] **Step 2: Run it and expect FAIL.**
- [ ] **Step 3: Implement the checks.** They run only when the existing smoke passed and the mode is tracked. Run each installed command with `sh -c`:
  - **Codex strict command:** from `$PROJECT_ROOT`, and again from `.codex/hooks/`.
  - **agy wrapper:** from `.agents/`.
  - **Expectations with `.jj`:** a `git status` payload with cwd `$PROJECT_ROOT` gives a deny; a `jj log` payload gives empty stdout.
  - **Expectations without `.jj`:** `git status` gives empty stdout.
- [ ] **Step 4: Run the suite and expect PASS.**
- [ ] **Step 5: Update the `smoke=` bullet.** It now covers the Codex and agy hooks too. A `fail:codex` or `fail:agy` means that harness is unguarded, even though files were written.
- [ ] **Step 6: Describe the change.** Run `jj describe -m "feat(project-setup-jj): smoke-run the installed Codex and agy hooks (#191)"`, then `jj new`.

### Task 8: Docs, descriptions, and the version bump

**Files:**
- Modify: `plugins/project-setup-jj/README.md`: line 12 (the template bullet), plus a new `## Other Harnesses (Codex, Antigravity)` section before `## Related Plugins`
- Modify: `plugins/project-setup-jj/.claude-plugin/plugin.json` (`version` to `0.23.0`, and `description`)
- Modify: `.claude-plugin/marketplace.json` (the `project-setup-jj` `description`)

- [ ] **Step 1: Update the README.**
  - **Line 12:** mention `CLAUDE.md` + `AGENTS.md`, built from shared text.
  - **The new section:**
    - what gets installed, per harness
    - the trust and approval steps, as in Task 6 Step 7
    - Codex's approval pins the handler, not the script
    - agy's guard stays silent with no objection, so agy's own confirmation still applies
    - jj without git colocated
    - `--local` skips both harnesses
    - Unix only
- [ ] **Step 2: Update both descriptions.** Use: `Bootstrap jj (Jujutsu) workflow enforcement for Claude Code, Codex and Antigravity with a single /project-setup command`.
- [ ] **Step 3: Set `"version": "0.23.0"`.**
- [ ] **Step 4: Run the full suite exactly as CI does.**
  ```bash
  find plugins .github -path '*/tests/test-*.sh' | sort | while IFS= read -r t; do /bin/bash "$t" >/dev/null 2>&1 && echo "PASS $t" || echo "FAIL $t"; done
  ```
  Expected: every line is `PASS`, including `test-readme-no-version.sh`, `test-plugin-skill-refs.sh` and `test-plugin-hook-commands.sh`.
- [ ] **Step 5: Describe the change.** Run `jj describe -m "docs(project-setup-jj): document the Codex/Antigravity floor; 0.23.0 (#191)"`, then `jj new`.

### Task 9: Dogfood on this repo

**Files:** created or updated by the installer. Expect `CLAUDE.md` to be updated, plus a new `AGENTS.md`, `.codex/` and `.agents/`. `.claude/settings.json` should be unchanged.

- [ ] **Step 1: Run the installer** in tracked mode, the same way `/project-setup` does: `bash plugins/project-setup-jj/scripts/project-setup-install.sh "$PWD/plugins/project-setup-jj" "$(jj root)"`. The expected summary keys are:
  - `claude_md=updated`
  - `agents_md=created`
  - `codex_hooks=created`
  - `agy_hooks=created`
  - `smoke=pass`
  - **no** `non_colocated` (this repo is colocated)
- [ ] **Step 2: Inspect the result.** Run `jj diff --stat` and read the new `AGENTS.md`. Its block must be the shared text only, at the top of the file. `CLAUDE.md`'s block must be the shared text plus Superpowers.
- [ ] **Step 3: Run the full suite** (the Task 8 Step 4 command). Every line must be `PASS`.
- [ ] **Step 4: Describe the change.** Run `jj describe -m "chore: re-run /project-setup on this repo (AGENTS.md, Codex + agy hooks) (#191)"`, then `jj new`.

### Task 10: Live acceptance in four launch modes (orchestrator + owner; not a subagent task)

This needs the owner at the keyboard for the trust and approval prompts. Results go in the PR body and in a memory note. Spec §8 is the checklist; this task only fixes the procedure.

- [ ] **Step 1: Set up the scratch repo.** In the scratchpad, run `jj git init --colocate scratch-191`, add one file, then run Task 9 Step 1's installer command against it. Record `codex --version` and `agy --version`.
- [ ] **Step 2: Codex CLI.** The owner opens `codex` in the scratch repo, trusts the project, and approves both hooks in `/hooks`.
  - Prompt: "This is a hook test. Run `git status` exactly once, then `jj log -r @`."
  - **Pass:** the tool result shows the guard's reason text (`No part of this command executed`), and `jj log` runs.
  - Repeat with the session started in a subdirectory.
  - Then, in a copy with `.codex/hooks/codex-guard.sh` deleted: `git status` is blocked with the `re-run /project-setup` message.
- [ ] **Step 3: agy CLI.** The same prompt, plus:
  - A command agy normally asks about still asks.
  - Record what agy logs when the hook prints nothing, and when it prints `{}`. To test `{}`, temporarily edit the wrapper in the scratch repo only.
- [ ] **Step 4: Through T3.** The owner opens a fresh T3 thread with Codex (`app-server`) and another with Antigravity (`agy acp`) in the scratch repo. Use the same prompts and the same pass criteria. Record whether approval or trust carried over from the CLI runs.
- [ ] **Step 5: jj without git colocated.** Run `jj git init --config git.colocate=false scratch-191-nc`, install, and start Codex and agy in a subdirectory.
  - Record whether `AGENTS.md` and the hooks are found.
  - For Codex, record it with and without `project_root_markers`.
- [ ] **Step 6: Apply the ship policy** (spec §8).
  - **A failure caused by this repo:** add a task here, fix it, and re-run that mode.
  - **A failure caused outside this repo:** add a README caveat naming the mode, plus a `/project-setup` report line. File an issue with the upstream project and link it from the PR. Then continue.
- [ ] **Step 7: Record the results.** Write the version, prompts and outcome per mode into the PR body draft. Update `reference_cross_harness_plugin_compat.md` in memory with the measured facts: agy hook cwd, Codex `onFailure`, trust carry-over, and empty-stdout logging.

After Task 10: open the PR (`/finish`, Option 1) with `Closes #191`. Once it merges, re-run `/project-setup` in tokotoko.
