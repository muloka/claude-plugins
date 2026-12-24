#!/usr/bin/env bash
set -euo pipefail

# Installer contract for project-setup-install.sh (#78): copies, settings
# deep-merge (replace-by-identity at hook granularity), CLAUDE.md 4-case,
# malformed-JSON no-clobber. No jj needed — explicit plugin/project roots.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL="$SCRIPT_DIR/../scripts/project-setup-install.sh"

# Everything below the "#97 tracked mode" section runs with --local, i.e. the
# single-file layout these assertions were written against. They are about MERGE
# semantics — replace-by-identity, preserving unrelated entries, retiring stale
# registrations, aborting on malformed JSON — and that logic is shared by both
# modes, so running them against one file keeps them focused. Which file owns
# what is the tracked-mode section's job.
INSTALL_MODE="--local"

pass=0; fail=0
ok()  { echo "  PASS: $1"; pass=$((pass+1)); }
bad() { echo "  FAIL: $1 — $2"; fail=$((fail+1)); }

# Fabricate a fake plugin root (scripts/ + templates/) once.
PLUG="$(mktemp -d)"
trap 'rm -rf "$PLUG"' EXIT
mkdir -p "$PLUG/scripts" "$PLUG/templates"
for s in jj-session-start.sh jj-workspace-create.sh jj-workspace-remove.sh; do
  printf '#!/usr/bin/env bash\n# stub %s\n' "$s" > "$PLUG/scripts/$s"
done
for s in block-raw-git.sh check-jj-flags.sh codex-guard.sh agy-guard.sh; do
  cp "$SCRIPT_DIR/../scripts/$s" "$PLUG/scripts/$s"
done
for t in codex-hooks.json agy-hooks.json; do
  cp "$SCRIPT_DIR/../templates/$t" "$PLUG/templates/$t"
done
printf '## VCS — jj (Jujutsu)\n\nUse jj, not git.\n' > "$PLUG/templates/vcs-shared.md"
printf '### Claude only\n\nClaude-specific line.\n' > "$PLUG/templates/vcs-claude.md"
# md5hash is still used by later cases (stale_block etc.).
md5hash() { if command -v md5 >/dev/null 2>&1; then md5 -q; else md5sum; fi | cut -c1-8; }

newproj() { mktemp -d; }   # fresh project root per case

# A stale-but-UNEDITED block: the marker records the hash of its own body,
# exactly as a real install does (marker and body ship together from the
# template). The earlier fixtures paired `hash:deadbeef` with `OLD BODY` — a
# block no installer ever produced. Once the installer tells hand edits apart
# from staleness by comparing the recorded hash with the body's actual hash,
# that dishonest fixture reads as "edited" and every stale case would pass for
# the wrong reason or fail for no reason. Fixture-is-honest, or the assertion
# built on it is not.
stale_block() {
  local body="$1" h
  h=$(printf '%s\n' "$body" | md5hash)
  printf '<!-- jj-project-setup:start hash:%s -->\n%s\n<!-- jj-project-setup:end -->\n' "$h" "$body"
}
OLDHASH=$(printf 'OLD BODY\n' | md5hash)

# ---- Case 1: fresh install ----
P=$(newproj)
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
for s in jj-session-start.sh jj-workspace-create.sh jj-workspace-remove.sh; do
  [ -x "$P/.claude/hooks/$s" ] && ok "fresh: $s copied +x" || bad "fresh" "$s not executable/copied"
done
[ ! -e "$P/.claude/hooks/require-jj-new.sh" ] && ok "fresh: retired require-jj-new.sh not installed" || bad "fresh" "require-jj-new.sh installed"
jq empty "$P/.claude/settings.local.json" 2>/dev/null && ok "fresh: settings valid JSON" || bad "fresh" "settings not valid JSON"
for ev in SessionStart PreCompact WorktreeCreate WorktreeRemove; do
  [ "$(jq --arg e "$ev" '(.hooks[$e]|length) > 0' "$P/.claude/settings.local.json")" = true ] \
    && ok "fresh: hooks.$ev present" || bad "fresh" "hooks.$ev missing"
done
[ "$(jq 'has("hooks") and (.hooks | has("PreToolUse"))' "$P/.claude/settings.local.json")" = false ] \
  && ok "fresh: no PreToolUse registration (its only handler was retired)" || bad "fresh" "PreToolUse still registered"
# Hook commands must be portable: $CLAUDE_PROJECT_DIR-relative, never an absolute
# machine path. An absolute path pins the settings file to one checkout — it cannot
# be shared with collaborators and resolves to nothing in a clone or jj workspace
# living elsewhere on disk.
allcmds=$(jq -r '[.hooks[][].hooks[].command] | .[]' "$P/.claude/settings.local.json")
n_abs=$(printf '%s\n' "$allcmds" | grep -c '^/' || true)
[ "$n_abs" -eq 0 ] && ok "fresh: no absolute hook paths" || bad "fresh" "$n_abs hook command(s) absolute: $allcmds"
n_portable=$(printf '%s\n' "$allcmds" | grep -c '^\$CLAUDE_PROJECT_DIR/\.claude/hooks/' || true)
[ "$n_portable" -eq 3 ] && ok "fresh: 3 hook paths use \$CLAUDE_PROJECT_DIR/.claude/hooks" || bad "fresh" "expected 3 portable hook paths under .claude/hooks, got $n_portable"
# Nothing may still point at the legacy .claude/scripts/ location.
n_legacy=$(printf '%s\n' "$allcmds" | grep -c '/\.claude/scripts/' || true)
[ "$n_legacy" -eq 0 ] && ok "fresh: no hook path points at legacy .claude/scripts/" || bad "fresh" "$n_legacy legacy hook path(s) remain"
[ "$(jq '.permissions.allow | index("Bash(gh *)") != null' "$P/.claude/settings.local.json")" = true ] && ok "fresh: allow has gh" || bad "fresh" "allow missing gh"
[ "$(jq '.permissions.deny | index("Bash(git *)") != null' "$P/.claude/settings.local.json")" = true ] && ok "fresh: deny has git" || bad "fresh" "deny missing git"
[ -f "$P/CLAUDE.md" ] && grep -q 'jj-project-setup:start' "$P/CLAUDE.md" && ok "fresh: CLAUDE.md created w/ marker" || bad "fresh" "CLAUDE.md missing marker"
printf '%s\n' "$OUT" | grep -qx 'settings=created' && ok "fresh: summary settings=created" || bad "fresh" "summary not created: $OUT"
printf '%s\n' "$OUT" | grep -qx 'claude_md=created' && ok "fresh: summary claude_md=created" || bad "fresh" "summary claude_md: $OUT"

# ---- Case 2: idempotent re-run (byte-identical) ----
BEFORE=$(cat "$P/.claude/settings.local.json")
OUT2=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
[ "$(cat "$P/.claude/settings.local.json")" = "$BEFORE" ] && ok "rerun: settings byte-identical" || bad "rerun" "settings changed on 2nd run"
printf '%s\n' "$OUT2" | grep -qx 'claude_md=unchanged' && ok "rerun: claude_md=unchanged" || bad "rerun" "claude_md not unchanged: $OUT2"

# ---- Case 3: unrelated hook + permission preserved ----
P=$(newproj); mkdir -p "$P/.claude"
cat > "$P/.claude/settings.local.json" <<'JSON'
{"hooks":{"SessionStart":[{"matcher":"x","hooks":[{"type":"command","command":"/opt/mine/other.sh"}]}]},"permissions":{"allow":["Bash(mytool:*)"]}}
JSON
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
[ "$(jq '[.hooks.SessionStart[].hooks[].command] | index("/opt/mine/other.sh") != null' "$P/.claude/settings.local.json")" = true ] && ok "preserve: unrelated hook survives" || bad "preserve" "unrelated hook dropped"
[ "$(jq '.permissions.allow | index("Bash(mytool:*)") != null' "$P/.claude/settings.local.json")" = true ] && ok "preserve: unrelated permission survives" || bad "preserve" "unrelated permission dropped"
[ "$(jq '[.hooks.SessionStart[].hooks[].command] | map(select(endswith("jj-session-start.sh"))) | length' "$P/.claude/settings.local.json")" = 1 ] && ok "preserve: our SessionStart added exactly once" || bad "preserve" "our hook count != 1"

# ---- Case 4: stale-version managed hook replaced, not duplicated ----
# The seeded command uses the LEGACY .claude/scripts/ path, so this case doubles
# as the narrowest migration proof: identity must be recognised across the move.
P=$(newproj); mkdir -p "$P/.claude"
cat > "$P/.claude/settings.local.json" <<JSON
{"hooks":{"SessionStart":[{"matcher":"OLD","hooks":[{"type":"command","command":"$P/.claude/scripts/jj-session-start.sh"}]}]}}
JSON
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
[ "$(jq '[.hooks.SessionStart[].hooks[].command] | map(select(endswith("jj-session-start.sh"))) | length' "$P/.claude/settings.local.json")" = 1 ] && ok "stale: exactly one of our SessionStart" || bad "stale" "duplicate/zero after upgrade"
[ "$(jq '[.hooks.SessionStart[] | select(.matcher=="OLD")] | length' "$P/.claude/settings.local.json")" = 0 ] && ok "stale: OLD matcher gone" || bad "stale" "OLD entry survived"

# ---- Case 5: CLAUDE.md variants ----
# 5a matching hash -> unchanged, body untouched
P=$(newproj)
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null           # creates CLAUDE.md w/ current hash
CM_BEFORE=$(cat "$P/CLAUDE.md")
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
[ "$(cat "$P/CLAUDE.md")" = "$CM_BEFORE" ] && printf '%s\n' "$OUT" | grep -qx 'claude_md=unchanged' && ok "claude_md 5a: matching hash unchanged" || bad "claude_md 5a" "changed or wrong summary"
# 5b no marker -> prepend, preserve existing
P=$(newproj); printf '# Existing\n\nkeep me\n' > "$P/CLAUDE.md"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
grep -q 'jj-project-setup:start' "$P/CLAUDE.md" && grep -q 'keep me' "$P/CLAUDE.md" && ok "claude_md 5b: prepended, existing kept" || bad "claude_md 5b" "marker or existing content missing"
# 5c differing hash -> section replaced, surrounding intact
P=$(newproj); mkdir -p "$P"
{ printf '# Top\n'; stale_block 'OLD BODY'; printf '# Bottom\n'; } > "$P/CLAUDE.md"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
grep -q 'Use jj, not git.' "$P/CLAUDE.md" && ! grep -q 'OLD BODY' "$P/CLAUDE.md" && grep -q '# Top' "$P/CLAUDE.md" && grep -q '# Bottom' "$P/CLAUDE.md" && ok "claude_md 5c: section replaced, surroundings intact" || bad "claude_md 5c" "replace wrong"
# 5d marker on LINE 1 -> replaced without duplicating the marker pair.
# 5c always has content above the marker, so the prefix slice is 1,N with N>=1
# and the boundary never gets exercised. With the marker on line 1 the slice
# becomes `sed -n "1,0p"`, and BSD sed prints line 1 for an inverted range
# instead of nothing — leaving the stale start marker above the fresh one.
# A real project hit this: the file grew a duplicate start marker carrying the
# OLD hash, and because the installer reads the FIRST marker's hash it would
# recur on every subsequent run.
P=$(newproj); mkdir -p "$P"
{ stale_block 'OLD BODY'; printf '# Bottom\n'; } > "$P/CLAUDE.md"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
s_count=$(grep -c 'jj-project-setup:start' "$P/CLAUDE.md")
e_count=$(grep -c 'jj-project-setup:end' "$P/CLAUDE.md")
if [ "$s_count" -eq 1 ] && [ "$e_count" -eq 1 ] && ! grep -q "$OLDHASH" "$P/CLAUDE.md" \
   && grep -q 'Use jj, not git.' "$P/CLAUDE.md" && ! grep -q 'OLD BODY' "$P/CLAUDE.md" \
   && grep -q '# Bottom' "$P/CLAUDE.md"; then
  ok "claude_md 5d: marker on line 1 replaced without duplication"
else
  bad "claude_md 5d" "start=$s_count end=$e_count (want 1/1, no stale hash $OLDHASH)"
fi
# 5e re-running over a line-1 marker stays at one pair (the defect compounded
# per run, so idempotence is the property that actually protects the file).
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
s_count2=$(grep -c 'jj-project-setup:start' "$P/CLAUDE.md")
if [ "$s_count2" -eq 1 ]; then
  ok "claude_md 5e: re-run over a line-1 marker stays at one pair"
else
  bad "claude_md 5e" "start markers after re-run: $s_count2 (want 1)"
fi
# 5f prose ABOVE the block that merely names the marker must not be mistaken
# for it. The installer located markers by substring, so a sentence like
# "never edit inside the jj-project-setup:start block" sitting above the real
# marker became s_line, and everything from it down to the real end marker was
# replaced — silently destroying the prose and any content between. A real
# project (sususisu) documents the convention in exactly this way, just below
# its block rather than above, so the reordering that triggers this is one edit
# away.
P=$(newproj); mkdir -p "$P"
{ printf 'Docs: never edit inside the jj-project-setup:start block.\n# Top\n'; stale_block 'OLD BODY'; printf '# Bottom\n'; } > "$P/CLAUDE.md"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
if grep -q 'Docs: never edit inside' "$P/CLAUDE.md" && grep -q '# Top' "$P/CLAUDE.md" \
   && grep -q '# Bottom' "$P/CLAUDE.md" && grep -q 'Use jj, not git.' "$P/CLAUDE.md" \
   && ! grep -q 'OLD BODY' "$P/CLAUDE.md"; then
  ok "claude_md 5f: prose above the block is not mistaken for the marker"
else
  bad "claude_md 5f" "prose/heading above the block was destroyed: $(head -3 "$P/CLAUDE.md" | tr '\n' '|')"
fi
# 5g prose BELOW the block (the shape a real project actually has) keeps
# working. Regression guard — expected to pass before and after the fix.
P=$(newproj); mkdir -p "$P"
{ stale_block 'OLD BODY'; printf '# Notes\nThis file has a jj-project-setup:start/end managed block.\n'; } > "$P/CLAUDE.md"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
if grep -q 'managed block' "$P/CLAUDE.md" && grep -q 'Use jj, not git.' "$P/CLAUDE.md" \
   && ! grep -q 'OLD BODY' "$P/CLAUDE.md" \
   && [ "$(grep -cE '^[[:space:]]*<!--[[:space:]]*jj-project-setup:start' "$P/CLAUDE.md")" -eq 1 ]; then
  ok "claude_md 5g: prose below the block still updates cleanly"
else
  bad "claude_md 5g" "below-block prose case broke"
fi
# 5h a HAND-EDITED block is kept, not clobbered, when the template moves on.
# The recorded hash says what the body WAS when installed; a body that no
# longer hashes to it was edited by the project. Observed in a real project: a
# hardened `SDD=` line inside the block was silently reverted by a template
# bump, because the installer compared the recorded hash only with the
# template's and never with the body in front of it. The fresh block goes
# beside the file, the summary says so, and the exit code stays 0 (the rest of
# the install is written; non-zero means NOTHING was).
P=$(newproj); mkdir -p "$P"
printf '# Top\n<!-- jj-project-setup:start hash:%s -->\nOLD BODY\nlocal hardening line\n<!-- jj-project-setup:end -->\n# Bottom\n' "$OLDHASH" > "$P/CLAUDE.md"
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P"); rc=$?
if grep -q 'local hardening line' "$P/CLAUDE.md" && ! grep -q 'Use jj, not git.' "$P/CLAUDE.md" \
   && grep -q '# Top' "$P/CLAUDE.md" && grep -q '# Bottom' "$P/CLAUDE.md" \
   && printf '%s\n' "$OUT" | grep -qx 'claude_md=kept_edited' \
   && [ -f "$P/CLAUDE.md.jj-project-setup.new" ] && grep -q 'Use jj, not git.' "$P/CLAUDE.md.jj-project-setup.new" \
   && [ "$rc" -eq 0 ]; then
  ok "claude_md 5h: hand-edited block kept, fresh block written beside it, summary kept_edited"
else
  bad "claude_md 5h" "edited block clobbered or misreported: rc=$rc $(printf '%s\n' "$OUT" | grep claude_md) new=$([ -f "$P/CLAUDE.md.jj-project-setup.new" ] && echo yes || echo no)"
fi
# 5i a hand-edited block with an UNCHANGED template stays exactly as it is —
# the pre-existing behaviour (recorded hash == template hash -> unchanged),
# pinned so the new edit-detection cannot regress it into a rewrite.
P=$(newproj)
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null           # installs the current block
printf 'local hardening line\n' >> "$P/CLAUDE.md"                # edit OUTSIDE the block first...
sed_tmp="$P/CLAUDE.md.tmp"; awk '{print} /^Use jj, not git\.$/{print "local hardening inside"}' "$P/CLAUDE.md" > "$sed_tmp"; mv "$sed_tmp" "$P/CLAUDE.md"   # ...and INSIDE it
CM_BEFORE=$(cat "$P/CLAUDE.md")
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
if [ "$(cat "$P/CLAUDE.md")" = "$CM_BEFORE" ] && printf '%s\n' "$OUT" | grep -qx 'claude_md=unchanged' \
   && [ ! -f "$P/CLAUDE.md.jj-project-setup.new" ]; then
  ok "claude_md 5i: edited block + unchanged template -> left alone, no .new file"
else
  bad "claude_md 5i" "edited block was touched although the template had not changed: $(printf '%s\n' "$OUT" | grep claude_md)"
fi

# ---- Case 5L: managed files are written IN PLACE (links survive) ----
# A symlinked CLAUDE.md must stay a symlink (the real file gets the block), and
# a hard-linked one must stay the same inode as its twin.
P=$(newproj)
printf '# my notes\n' > "$P/real.md"; ln -s real.md "$P/CLAUDE.md"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
if [ -L "$P/CLAUDE.md" ] && grep -q 'jj-project-setup:start' "$P/real.md"; then
  ok "claude_md link: symlinked CLAUDE.md stays a symlink, target gets the block"
else
  bad "claude_md link (symlink)" "symlink replaced or target lacks marker"
fi
P=$(newproj)
printf '# my notes\n' > "$P/CLAUDE.md"; ln "$P/CLAUDE.md" "$P/other.md"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
if [ "$P/CLAUDE.md" -ef "$P/other.md" ] && grep -q 'jj-project-setup:start' "$P/other.md"; then
  ok "claude_md link: hard-linked CLAUDE.md keeps its twin in sync"
else
  bad "claude_md link (hard link)" "hard link detached or twin lacks marker"
fi

# ---- Case 11: AGENTS.md managed block (Codex + Antigravity read it, not CLAUDE.md) ----
P=$(newproj)
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
if [ -f "$P/AGENTS.md" ] && grep -qF 'Use jj, not git.' "$P/AGENTS.md" && ! grep -qF 'Claude-specific line.' "$P/AGENTS.md" \
   && printf '%s\n' "$OUT" | grep -qx 'agents_md=created'; then
  ok "agents_md 11a: fresh -> shared fragment only, agents_md=created"
else bad "agents_md 11a" "missing, has Claude text, or wrong summary: $(printf '%s\n' "$OUT" | grep agents_md)"; fi
AG_BEFORE=$(cat "$P/AGENTS.md")
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
[ "$(cat "$P/AGENTS.md")" = "$AG_BEFORE" ] && printf '%s\n' "$OUT" | grep -qx 'agents_md=unchanged' \
  && ok "agents_md 11b: re-run byte-identical, agents_md=unchanged" || bad "agents_md 11b" "changed or wrong summary"
if ! printf '%s\n' "$OUT" | grep -q '^agents_md_shadowed='; then ok "agents_md 11c: no shadow key without AGENTS.override.md"
else bad "agents_md 11c" "shadow key printed"; fi

P=$(newproj); printf '# Mine\n' > "$P/AGENTS.md"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
if head -1 "$P/AGENTS.md" | grep -q '^<!-- jj-project-setup:start' && grep -qx '# Mine' "$P/AGENTS.md"; then
  ok "agents_md 11d: existing file gets block prepended, content kept"
else bad "agents_md 11d" "block not first or content lost"; fi

P=$(newproj); { printf '# Top\n'; stale_block 'OLD BODY'; printf '# Bottom\n'; } > "$P/AGENTS.md"
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
if grep -qx '# Top' "$P/AGENTS.md" && grep -qx '# Bottom' "$P/AGENTS.md" && ! grep -qF 'OLD BODY' "$P/AGENTS.md" \
   && grep -qF 'Use jj, not git.' "$P/AGENTS.md" && printf '%s\n' "$OUT" | grep -qx 'agents_md=updated'; then
  ok "agents_md 11e: stale block replaced, surroundings intact"
else bad "agents_md 11e" "not replaced cleanly: $(printf '%s\n' "$OUT" | grep agents_md)"; fi

P=$(newproj)
printf '<!-- jj-project-setup:start hash:deadbeef -->\nHAND EDITED\n<!-- jj-project-setup:end -->\n' > "$P/AGENTS.md"
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
if printf '%s\n' "$OUT" | grep -qx 'agents_md=kept_edited' && [ -f "$P/AGENTS.md.jj-project-setup.new" ] && grep -qF 'HAND EDITED' "$P/AGENTS.md"; then
  ok "agents_md 11f: hand-edited block kept, .new written"
else bad "agents_md 11f" "wrong outcome: $(printf '%s\n' "$OUT" | grep agents_md)"; fi

# 11g/h/i: one file serves both -> written once, with the Claude composition
agents_same() { # $1=label
  local out="$OUT" n
  n=$(grep -c 'jj-project-setup:start' "$P/AGENTS.md")
  if printf '%s\n' "$out" | grep -qx 'agents_md=same_file_as_claude_md' && grep -qF 'Claude-specific line.' "$P/AGENTS.md" && [ "$n" = 1 ]; then
    ok "agents_md $1"
  else bad "agents_md $1" "summary/content wrong (markers=$n): $(printf '%s\n' "$out" | grep agents_md)"; fi
}
P=$(newproj); printf '# real\n' > "$P/AGENTS.md"; ln -s AGENTS.md "$P/CLAUDE.md"
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
agents_same "11g: CLAUDE.md -> AGENTS.md symlink, written once"
[ -L "$P/CLAUDE.md" ] && ok "agents_md 11g: CLAUDE.md still a symlink" || bad "agents_md 11g" "symlink replaced"
P=$(newproj); printf '# real\n' > "$P/CLAUDE.md"; ln -s CLAUDE.md "$P/AGENTS.md"
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
agents_same "11h: AGENTS.md -> CLAUDE.md symlink, written once"
[ -L "$P/AGENTS.md" ] && ok "agents_md 11h: AGENTS.md still a symlink" || bad "agents_md 11h" "symlink replaced"
P=$(newproj); printf '# real\n' > "$P/CLAUDE.md"; ln "$P/CLAUDE.md" "$P/AGENTS.md"
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
agents_same "11i: hard link, written once"
[ "$P/CLAUDE.md" -ef "$P/AGENTS.md" ] && ok "agents_md 11i: still the same inode" || bad "agents_md 11i" "hard link detached"

P=$(newproj); printf '# override\n' > "$P/AGENTS.override.md"
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
printf '%s\n' "$OUT" | grep -qx 'agents_md_shadowed=AGENTS.override.md' \
  && ok "agents_md 11j: AGENTS.override.md reported as shadowing" || bad "agents_md 11j" "no shadow key"

P=$(newproj)
OUT=$(bash "$INSTALL" --local "$PLUG" "$P")
[ -f "$P/AGENTS.md" ] && printf '%s\n' "$OUT" | grep -qx 'agents_md=created' \
  && ok "agents_md 11k: --local still writes AGENTS.md" || bad "agents_md 11k" "absent in --local"

# ---- Case 6: malformed existing settings -> abort, no clobber ----
P=$(newproj); mkdir -p "$P/.claude"
printf '{not json' > "$P/.claude/settings.local.json"
RAW_BEFORE=$(cat "$P/.claude/settings.local.json")
if bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null 2>&1; then bad "malformed" "exited 0 on invalid JSON"; else ok "malformed: non-zero exit"; fi
[ "$(cat "$P/.claude/settings.local.json")" = "$RAW_BEFORE" ] && ok "malformed: file untouched" || bad "malformed" "file was clobbered"
[ ! -d "$P/.claude/hooks" ] && ok "malformed: no side effects (hooks/ not created)" || bad "malformed" ".claude/hooks created before abort"

# ---- Case 6b: valid JSON that is not an object -> abort before any write ----
# `jq empty` accepts [] and null, so the merge failed only AFTER the hook
# scripts were copied. Each body must be refused with nothing on disk changed.
for mode in "--local:.claude/settings.local.json" "tracked:.claude/settings.json"; do
  flag=${mode%%:*}; rel=${mode#*:}; [ "$flag" = tracked ] && flag=""
  for body in '[]' 'null' '"s"' '42' '' '{} {}'; do
    P=$(newproj); mkdir -p "$P/.claude"
    printf '%s' "$body" > "$P/$rel"
    BEFORE=$(cat "$P/$rel")
    label="non-object ${rel##*/} '$body'"
    if bash "$INSTALL" $flag "$PLUG" "$P" >/dev/null 2>&1; then bad "$label" "exited 0"; else ok "$label: non-zero exit"; fi
    [ "$(cat "$P/$rel")" = "$BEFORE" ] && ok "$label: file untouched" || bad "$label" "file was clobbered"
    [ ! -d "$P/.claude/hooks" ] && ok "$label: no side effects" || bad "$label" ".claude/hooks created before abort"
  done
done

# ---- Case 7: user hook co-located in same entry survives (hook granularity) ----
P=$(newproj); mkdir -p "$P/.claude"
cat > "$P/.claude/settings.local.json" <<JSON
{"hooks":{"SessionStart":[{"matcher":"startup|resume|clear|compact","hooks":[{"type":"command","command":"/opt/mine/user.sh"},{"type":"command","command":"$P/.claude/scripts/jj-session-start.sh"}]}]}}
JSON
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
[ "$(jq '[.hooks.SessionStart[].hooks[].command] | index("/opt/mine/user.sh") != null' "$P/.claude/settings.local.json")" = true ] && ok "colocated: user hook survives" || bad "colocated" "user hook dropped (entry-granularity bug)"
[ "$(jq '[.hooks.SessionStart[].hooks[].command] | map(select(endswith("jj-session-start.sh"))) | length' "$P/.claude/settings.local.json")" = 1 ] && ok "colocated: our hook present once" || bad "colocated" "our hook count != 1"

# ---- Case 8: a project on the OLD .claude/scripts/ layout migrates ----
# Project hook handlers belong in .claude/hooks/ — the directory every example in
# the hooks docs uses. The migration's whole risk is DUPLICATION: upsert strips a
# managed hook by matching its command suffix, so if it only knew the new
# .claude/hooks/ suffix the pre-existing .claude/scripts/ registration would
# survive untouched and the fresh one would be appended beside it. The project
# would then carry TWO registrations per event and BOTH would fire — the session
# banner printed twice, require-jj-new evaluated twice, the workspace hooks
# creating and removing a workspace twice. Hence every count assertion below
# matches on BASENAME, not on the new path: matching the new path alone would
# score a duplicate as a pass, which is the exact defect being guarded.
oldlayout() {   # oldlayout <project> — seed a project as the previous installer left it
  local p="$1"
  mkdir -p "$p/.claude/scripts"
  for s in jj-session-start.sh require-jj-new.sh jj-workspace-create.sh jj-workspace-remove.sh; do
    printf '#!/usr/bin/env bash\n# OLD %s\n' "$s" > "$p/.claude/scripts/$s"
    chmod +x "$p/.claude/scripts/$s"
  done
  cat > "$p/.claude/settings.local.json" <<JSON
{"hooks":{
  "SessionStart":[{"matcher":"startup|resume|clear|compact","hooks":[{"type":"command","command":"\$CLAUDE_PROJECT_DIR/.claude/scripts/jj-session-start.sh","async":false}]}],
  "PreToolUse":[{"matcher":"Edit|Write|NotebookEdit","hooks":[{"type":"command","command":"\$CLAUDE_PROJECT_DIR/.claude/scripts/require-jj-new.sh"}]}],
  "WorktreeCreate":[{"hooks":[{"type":"command","command":"\$CLAUDE_PROJECT_DIR/.claude/scripts/jj-workspace-create.sh"}]}],
  "WorktreeRemove":[{"hooks":[{"type":"command","command":"\$CLAUDE_PROJECT_DIR/.claude/scripts/jj-workspace-remove.sh"}]}]
}}
JSON
}

P=$(newproj); oldlayout "$P"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
# 8a scripts land in the new home
for s in jj-session-start.sh jj-workspace-create.sh jj-workspace-remove.sh; do
  [ -x "$P/.claude/hooks/$s" ] && ok "migrate: $s now in .claude/hooks/ +x" || bad "migrate" "$s not in .claude/hooks/"
done
# 8b settings point at the new home, and nothing points at the old one
mig_cmds=$(jq -r '[.hooks[][].hooks[].command] | .[]' "$P/.claude/settings.local.json")
m_new=$(printf '%s\n' "$mig_cmds" | grep -c '^\$CLAUDE_PROJECT_DIR/\.claude/hooks/' || true)
[ "$m_new" -eq 3 ] && ok "migrate: 3 hook commands point at .claude/hooks/" || bad "migrate" "expected 3 new-path commands, got $m_new"
m_old=$(printf '%s\n' "$mig_cmds" | grep -c '/\.claude/scripts/' || true)
[ "$m_old" -eq 0 ] && ok "migrate: zero commands still point at .claude/scripts/" || bad "migrate" "$m_old stale command(s) still registered"
# 8c exactly ONE registration per hook — the duplicate-registration guard
for pair in "SessionStart:jj-session-start.sh" \
            "WorktreeCreate:jj-workspace-create.sh" "WorktreeRemove:jj-workspace-remove.sh"; do
  ev="${pair%%:*}"; base="${pair##*:}"
  n=$(jq --arg e "$ev" --arg b "$base" '[.hooks[$e][].hooks[].command] | map(select(endswith($b))) | length' "$P/.claude/settings.local.json")
  [ "$n" = 1 ] && ok "migrate: exactly one $ev registration for $base" || bad "migrate" "$ev has $n registrations of $base (want 1 — both would fire)"
done
n=$(jq '[(.hooks // {})[][]?.hooks[]?.command] | map(select(endswith("require-jj-new.sh"))) | length' "$P/.claude/settings.local.json")
[ "$n" = 0 ] && ok "migrate: the retired require-jj-new registration is stripped" || bad "migrate" "$n require-jj-new registration(s) survive"
# 8d the four old files are gone
leftover=0
for s in jj-session-start.sh require-jj-new.sh jj-workspace-create.sh jj-workspace-remove.sh; do
  [ -e "$P/.claude/scripts/$s" ] && leftover=$((leftover+1))
done
[ "$leftover" -eq 0 ] && ok "migrate: all four legacy scripts removed from .claude/scripts/" || bad "migrate" "$leftover legacy script(s) left behind"
# 8e the legacy directory itself is gone once nothing else remains
[ ! -d "$P/.claude/scripts" ] && ok "migrate: empty .claude/scripts/ removed" || bad "migrate" ".claude/scripts/ survived while empty"

# ---- Case 9: a statusline installed by a DIFFERENT command must survive ----
# .claude/scripts/ is not ours alone: /statusline-jj-setup puts statusline-jj.sh
# there. A blanket `rm -rf .claude/scripts` during migration would silently break
# that user's statusline — a command they never ran deleting a file it does not
# own. The directory may only go when it is empty of everything else.
P=$(newproj); oldlayout "$P"
printf '#!/usr/bin/env bash\necho statusline\n' > "$P/.claude/scripts/statusline-jj.sh"
chmod +x "$P/.claude/scripts/statusline-jj.sh"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
[ -f "$P/.claude/scripts/statusline-jj.sh" ] && ok "coexist: statusline-jj.sh survives migration" || bad "coexist" "statusline-jj.sh was DELETED by /project-setup"
[ -x "$P/.claude/scripts/statusline-jj.sh" ] && ok "coexist: statusline-jj.sh still executable" || bad "coexist" "statusline lost +x"
[ -d "$P/.claude/scripts" ] && ok "coexist: .claude/scripts/ kept (not empty)" || bad "coexist" ".claude/scripts/ removed while statusline lived there"
s_left=0
for s in jj-session-start.sh require-jj-new.sh jj-workspace-create.sh jj-workspace-remove.sh; do
  [ -e "$P/.claude/scripts/$s" ] && s_left=$((s_left+1))
done
[ "$s_left" -eq 0 ] && ok "coexist: our four legacy scripts still removed" || bad "coexist" "$s_left legacy script(s) left behind"
[ -x "$P/.claude/hooks/jj-session-start.sh" ] && ok "coexist: hooks still installed to .claude/hooks/" || bad "coexist" "hooks not installed"

# ---- Case 10: re-running after migration is idempotent ----
P=$(newproj); oldlayout "$P"
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
MIG_BEFORE=$(cat "$P/.claude/settings.local.json")
bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P" >/dev/null
[ "$(cat "$P/.claude/settings.local.json")" = "$MIG_BEFORE" ] && ok "migrate-rerun: settings byte-identical" || bad "migrate-rerun" "settings churned on re-run after migration"
for pair in "SessionStart:jj-session-start.sh" \
            "WorktreeCreate:jj-workspace-create.sh" "WorktreeRemove:jj-workspace-remove.sh"; do
  ev="${pair%%:*}"; base="${pair##*:}"
  n=$(jq --arg e "$ev" --arg b "$base" '[.hooks[$e][].hooks[].command] | map(select(endswith($b))) | length' "$P/.claude/settings.local.json")
  [ "$n" = 1 ] && ok "migrate-rerun: $ev still has exactly one $base" || bad "migrate-rerun" "$ev grew to $n registrations of $base"
done
[ ! -d "$P/.claude/scripts" ] && ok "migrate-rerun: legacy dir stays gone" || bad "migrate-rerun" ".claude/scripts/ reappeared"

# ---------------------------------------------------------------------------
# #97 tracked mode — the DEFAULT. Which file owns what, and the migration.
# ---------------------------------------------------------------------------
INSTALL_MODE=""

echo "=== tracked (default): enforcement is tracked, preferences stay local ==="
P=$(mktemp -d)
OUT=$(bash "$INSTALL" "$PLUG" "$P")
T="$P/.claude/settings.json"
L="$P/.claude/settings.local.json"

[ -f "$T" ] && ok "tracked: settings.json created" || bad "tracked" "settings.json missing"
echo "$OUT" | grep -q '^mode=tracked$'            && ok "tracked: summary reports mode" || bad "tracked" "no mode= line"
echo "$OUT" | grep -q '^settings_tracked=created$' && ok "tracked: summary reports tracked outcome" || bad "tracked" "no settings_tracked= line"

for ev in SessionStart PreCompact WorktreeCreate WorktreeRemove; do
  [ "$(jq --arg e "$ev" '(.hooks[$e]|length) > 0' "$T")" = true ] \
    && ok "tracked: $ev registered in settings.json" || bad "tracked" "$ev missing from settings.json"
done
[ "$(jq '(.hooks // {}) | has("PreToolUse")' "$T")" = false ] \
  && ok "tracked: no PreToolUse registration" || bad "tracked" "PreToolUse registered in settings.json"
[ "$(jq '.permissions.deny | index("Bash(git *)") != null' "$T")" = true ] \
  && ok "tracked: deny floor is tracked" || bad "tracked" "deny missing from settings.json"

# The split. permissions.allow is a personal convenience list (Q2), so it must
# NOT be written to the file everyone shares.
[ "$(jq 'has("permissions") and (.permissions | has("allow"))' "$T")" = false ] \
  && ok "tracked: allow-list is NOT tracked" || bad "tracked" "allow-list leaked into settings.json"
[ "$(jq '.permissions.allow | index("Bash(gh *)") != null' "$L")" = true ] \
  && ok "tracked: allow-list stays local" || bad "tracked" "allow-list missing from settings.local.json"

# THE ONE THAT MATTERS. Hooks merge additively across scopes — measured, both
# fire — so a hook present in BOTH files runs twice. The local file must be
# hook-free after a tracked install.
[ "$(jq 'has("hooks")' "$L")" = false ] \
  && ok "tracked: no hooks in settings.local.json (would double-fire)" || bad "tracked" "hooks in BOTH files — every handler runs twice"

echo "=== tracked: migrating a project that already had local hooks ==="
# The realistic upgrade path: a project installed before #97 has all five
# registrations in settings.local.json. A tracked install must MOVE them, not
# copy them. This is the case a write-only implementation gets wrong.
P=$(mktemp -d)
bash "$INSTALL" --local "$PLUG" "$P" >/dev/null
[ "$(jq 'has("hooks")' "$P/.claude/settings.local.json")" = true ] || bad "migrate97" "precondition: local install had no hooks"
# Add an unrelated user hook that must survive the migration untouched.
tmp=$(jq '.hooks.SessionStart += [{hooks:[{type:"command",command:"/opt/mine/keepme.sh"}]}]' "$P/.claude/settings.local.json")
printf '%s\n' "$tmp" > "$P/.claude/settings.local.json"

bash "$INSTALL" "$PLUG" "$P" >/dev/null
L="$P/.claude/settings.local.json"; T="$P/.claude/settings.json"

for ev in SessionStart PreToolUse PreCompact WorktreeCreate WorktreeRemove; do
  moved_out=$(jq --arg e "$ev" '[(.hooks[$e] // [])[].hooks[]?.command] | map(select(test("jj-(session-start|workspace-create|workspace-remove)|require-jj-new|jj status"))) | length' "$L")
  [ "$moved_out" = "0" ] \
    && ok "migrate97: $ev no longer registered locally" || bad "migrate97" "$ev still local — double-fires with the tracked copy"
done
[ "$(jq '(.hooks.SessionStart|length) > 0' "$T")" = true ] \
  && ok "migrate97: hooks landed in settings.json" || bad "migrate97" "hooks did not move to settings.json"
[ "$(jq '[.hooks.SessionStart[].hooks[].command] | index("/opt/mine/keepme.sh") != null' "$L")" = true ] \
  && ok "migrate97: an unrelated user hook survives the move" || bad "migrate97" "user hook destroyed by the migration"
[ "$(jq '(.permissions.deny // []) | index("Bash(git *)")' "$L")" = "null" ] \
  && ok "migrate97: managed deny entry no longer duplicated locally" || bad "migrate97" "deny entry left in both files"

echo "=== retiring require-jj-new: an existing install is cleaned up on re-run ==="
# require-jj-new.sh printed plain stdout from a PreToolUse hook, which Claude Code
# writes to the debug log and never shows the model; it ran two jj processes and
# a working-copy snapshot on every edit for nothing. Every project installed so
# far has it registered and copied in, so re-running /project-setup must take
# both away — and must leave a user's own PreToolUse hook exactly where it was.
P=$(mktemp -d)
mkdir -p "$P/.claude/hooks"
for s in jj-session-start.sh require-jj-new.sh jj-workspace-create.sh jj-workspace-remove.sh; do
  printf '#!/usr/bin/env bash\n# previous install %s\n' "$s" > "$P/.claude/hooks/$s"; chmod +x "$P/.claude/hooks/$s"
done
cat > "$P/.claude/settings.json" <<JSON
{"hooks":{
  "SessionStart":[{"matcher":"startup|resume|clear|compact","hooks":[{"type":"command","command":"\$CLAUDE_PROJECT_DIR/.claude/hooks/jj-session-start.sh","async":false}]}],
  "PreToolUse":[{"matcher":"Edit|Write|NotebookEdit","hooks":[{"type":"command","command":"\$CLAUDE_PROJECT_DIR/.claude/hooks/require-jj-new.sh"}]},
                {"matcher":"Bash","hooks":[{"type":"command","command":"/opt/mine/bash-guard.sh"}]}]
}}
JSON
bash "$INSTALL" "$PLUG" "$P" >/dev/null
T="$P/.claude/settings.json"
[ ! -e "$P/.claude/hooks/require-jj-new.sh" ] && ok "retire: installed require-jj-new.sh removed" || bad "retire" "require-jj-new.sh still in .claude/hooks/"
n=$(jq '[(.hooks // {})[][]?.hooks[]?.command] | map(select(endswith("require-jj-new.sh"))) | length' "$T")
[ "$n" = 0 ] && ok "retire: its registration is stripped from settings.json" || bad "retire" "$n require-jj-new registration(s) remain"
[ "$(jq '[.hooks.PreToolUse[]?.hooks[]?.command] | index("/opt/mine/bash-guard.sh") != null' "$T")" = true ] \
  && ok "retire: a user's own PreToolUse hook survives" || bad "retire" "user PreToolUse hook removed"
RETIRE_BEFORE=$(cat "$T")
bash "$INSTALL" "$PLUG" "$P" >/dev/null
[ "$(cat "$T")" = "$RETIRE_BEFORE" ] && ok "retire: re-running is a no-op" || bad "retire" "settings churned on the second run"

echo "=== tracked: a blanket .claude/ ignore rule aborts with no side effects ==="
# Negations cannot re-include a file under an excluded directory, so writing a
# tracked settings.json into such a repo produces a file that can never be
# committed. Refuse, explain, and touch nothing — an append-only "fix" here would
# report success while changing nothing.
for rule in '.claude/' '.claude' '/.claude/' '.claude/**'; do
  P=$(mktemp -d)
  printf '%s\n' "$rule" > "$P/.gitignore"
  set +e
  ERR=$(bash "$INSTALL" "$PLUG" "$P" 2>&1 >/dev/null); rc=$?
  set -e
  if [ "$rc" -ne 0 ] && [ ! -d "$P/.claude" ] && [ ! -f "$P/CLAUDE.md" ]; then
    ok "gitignore($rule): aborts non-zero, nothing written"
  else
    bad "gitignore($rule)" "rc=$rc, .claude exists=$([ -d "$P/.claude" ] && echo yes || echo no)"
  fi
done
P=$(mktemp -d); printf '.claude/\n' > "$P/.gitignore"
set +e; ERR=$(bash "$INSTALL" "$PLUG" "$P" 2>&1 >/dev/null); set -e
printf '%s' "$ERR" | grep -q 'claude/\*' && ok "gitignore: names the replacement rules" || bad "gitignore" "abort message lacks the fix"
printf '%s' "$ERR" | grep -q -- '--local' && ok "gitignore: offers the --local escape hatch" || bad "gitignore" "abort message lacks --local"

# The escape hatch must actually work in the repo that just aborted.
P=$(mktemp -d); printf '.claude/\n' > "$P/.gitignore"
bash "$INSTALL" --local "$PLUG" "$P" >/dev/null 2>&1
[ -f "$P/.claude/settings.local.json" ] && [ ! -f "$P/.claude/settings.json" ] \
  && ok "gitignore: --local installs anyway and writes no tracked file" || bad "gitignore" "--local did not bypass the abort"

# A narrowed ignore file must NOT abort — otherwise the guard blocks the very fix
# it recommends.
P=$(mktemp -d)
printf '.claude/*\n!.claude/settings.json\n!.claude/hooks/\n.claude/settings.local.json\n' > "$P/.gitignore"
bash "$INSTALL" "$PLUG" "$P" >/dev/null 2>&1
[ -f "$P/.claude/settings.json" ] \
  && ok "gitignore: the recommended rule set is accepted" || bad "gitignore" "guard rejects its own recommendation"
# An unrelated ignore file is none of the guard's business.
P=$(mktemp -d); printf 'node_modules/\n*.log\n' > "$P/.gitignore"
bash "$INSTALL" "$PLUG" "$P" >/dev/null 2>&1
[ -f "$P/.claude/settings.json" ] && ok "gitignore: unrelated rules do not trip the guard" || bad "gitignore" "false positive on unrelated rules"

# ---- smoke=: the installer must EXECUTE what it installed ----
# #88 shipped a handler that was copied, registered, announced and dead, with
# every suite green — because the suites covered this installer and nothing
# covered the installed result. These cases pin the key that closes that gap.

P=$(newproj)
OUT=$(bash "$INSTALL" $INSTALL_MODE "$PLUG" "$P")
printf '%s' "$OUT" | grep -q '^smoke=pass$' \
  && ok "smoke: healthy handlers report pass" || bad "smoke" "expected smoke=pass, got: $(printf '%s' "$OUT" | grep '^smoke=' || echo none)"

# A handler that does not parse. `bash -n` is the cheapest possible check and it
# is the one the install path never ran.
BROKEN="$(mktemp -d)"; mkdir -p "$BROKEN/scripts" "$BROKEN/templates"
cp "$PLUG"/scripts/*.sh "$BROKEN/scripts/"
cp "$PLUG"/templates/*.md "$PLUG"/templates/*.json "$BROKEN/templates/"
printf '#!/usr/bin/env bash
if then fi
' > "$BROKEN/scripts/jj-session-start.sh"
P=$(newproj)
OUT=$(bash "$INSTALL" $INSTALL_MODE "$BROKEN" "$P")
printf '%s' "$OUT" | grep -q '^smoke=fail:syntax error in jj-session-start.sh$' \
  && ok "smoke: unparseable handler reports fail" || bad "smoke" "expected syntax fail, got: $(printf '%s' "$OUT" | grep '^smoke=' || echo none)"

# A handler that runs but exits non-zero.
printf '#!/usr/bin/env bash
exit 3
' > "$BROKEN/scripts/jj-session-start.sh"
P=$(newproj)
OUT=$(bash "$INSTALL" $INSTALL_MODE "$BROKEN" "$P")
printf '%s' "$OUT" | grep -q '^smoke=fail:jj-session-start.sh exited non-zero$' \
  && ok "smoke: non-zero handler reports fail" || bad "smoke" "expected exit fail, got: $(printf '%s' "$OUT" | grep '^smoke=' || echo none)"

# A handler that succeeds and emits garbage. This is the mode that matters most:
# the briefing is ONE JSON object, so a single bad byte does not corrupt a line,
# it drops the whole payload and the session starts with no context at all.
printf '#!/usr/bin/env bash
printf "not json at all\\n"
' > "$BROKEN/scripts/jj-session-start.sh"
P=$(newproj)
OUT=$(bash "$INSTALL" $INSTALL_MODE "$BROKEN" "$P")
printf '%s' "$OUT" | grep -q '^smoke=fail:jj-session-start.sh emitted invalid JSON$' \
  && ok "smoke: invalid-JSON handler reports fail" || bad "smoke" "expected JSON fail, got: $(printf '%s' "$OUT" | grep '^smoke=' || echo none)"

# Silence is legitimate — the real handler exits 0 with no output outside a jj
# repo, and that must not read as a failure.
printf '#!/usr/bin/env bash
exit 0
' > "$BROKEN/scripts/jj-session-start.sh"
P=$(newproj)
OUT=$(bash "$INSTALL" $INSTALL_MODE "$BROKEN" "$P")
printf '%s' "$OUT" | grep -q '^smoke=pass$' \
  && ok "smoke: silent handler is not a failure" || bad "smoke" "silence misreported: $(printf '%s' "$OUT" | grep '^smoke=' || echo none)"

# A failing smoke must NOT abort the install: the files are already written and
# correctly registered, and non-zero exit is reserved for "nothing was written".
printf '#!/usr/bin/env bash
exit 3
' > "$BROKEN/scripts/jj-session-start.sh"
P=$(newproj)
if bash "$INSTALL" $INSTALL_MODE "$BROKEN" "$P" >/dev/null 2>&1; then
  [ -f "$P/.claude/settings.local.json" ] \
    && ok "smoke: failure is reported, not fatal" || bad "smoke" "settings missing after smoke failure"
else
  bad "smoke" "a failing smoke aborted the install (exit non-zero)"
fi
rm -rf "$BROKEN"

# Harness smoke (#191): the installed Codex/agy commands are EXECUTED.
smk() { printf '%s' "$1" | grep '^smoke=' || echo "smoke=none"; }
P=$(newproj)
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
[ "$(smk "$OUT")" = "smoke=pass" ] && ok "harness smoke: plain dir passes (no false failure)" || bad "harness smoke" "plain dir: $(smk "$OUT")"
P=$(newproj); mkdir "$P/.jj"
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
[ "$(smk "$OUT")" = "smoke=pass" ] && ok "harness smoke: .jj checkout passes" || bad "harness smoke" ".jj: $(smk "$OUT")"
P="$(newproj)/a b"; mkdir -p "$P/.jj"
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
[ "$(smk "$OUT")" = "smoke=pass" ] && ok "harness smoke: path with a space passes" || bad "harness smoke" "space: $(smk "$OUT")"

BROKEN="$(mktemp -d)"; mkdir -p "$BROKEN/scripts" "$BROKEN/templates"
cp "$PLUG"/scripts/*.sh "$BROKEN/scripts/"; cp "$PLUG"/templates/* "$BROKEN/templates/"
printf '#!/usr/bin/env bash\nexit 0\n' > "$BROKEN/scripts/codex-guard.sh"
P=$(newproj); mkdir "$P/.jj"
OUT=$(bash "$INSTALL" "$BROKEN" "$P" 2>/dev/null)
smk "$OUT" | grep -q '^smoke=fail:codex:.*git status' \
  && ok "harness smoke: allow-everything Codex guard fails" || bad "harness smoke" "codex: $(smk "$OUT")"
cp "$PLUG"/scripts/codex-guard.sh "$BROKEN/scripts/codex-guard.sh"
printf '#!/usr/bin/env bash\necho ok\n' > "$BROKEN/scripts/agy-guard.sh"
P=$(newproj); mkdir "$P/.jj"
rc=0; OUT=$(bash "$INSTALL" "$BROKEN" "$P" 2>/dev/null) || rc=$?
smk "$OUT" | grep -q '^smoke=fail:agy:' && [ "$rc" -eq 0 ] \
  && ok "harness smoke: silent agy guard fails, not fatal" || bad "harness smoke" "agy: $(smk "$OUT") rc=$rc"
P=$(newproj); mkdir "$P/.jj"
OUT=$(bash "$INSTALL" --local "$BROKEN" "$P" 2>/dev/null)
[ "$(smk "$OUT")" = "smoke=pass" ] && [ ! -e "$P/.codex" ] && ok "harness smoke: --local checks no harness" || bad "harness smoke" "--local: $(smk "$OUT")"
rm -rf "$BROKEN"

# ---- Case 12: Codex + agy harness hooks (#191) ----
cg_count() { jq '[.. | objects | select((.command // "") | contains(".codex/hooks/codex-guard.sh"))] | length' "$1"; }
P=$(newproj)
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
allx=yes
for s in block-raw-git.sh check-jj-flags.sh codex-guard.sh; do [ -x "$P/.codex/hooks/$s" ] || allx=no; done
for s in block-raw-git.sh check-jj-flags.sh agy-guard.sh; do [ -x "$P/.agents/hooks/$s" ] || allx=no; done
[ "$allx" = yes ] && ok "harness 12a: six scripts installed +x" || bad "harness 12a" "a script is missing or not executable"
if [ "$(cg_count "$P/.codex/hooks.json")" = 2 ] \
   && [ "$(jq '[.hooks.PreToolUse[].hooks[] | select((.command // "") | contains("codex-guard.sh"))] | map(.onFailure) == ["block", null]' "$P/.codex/hooks.json")" = true ]; then
  ok "harness 12a: .codex/hooks.json has 2 handlers, first onFailure=block, second none"
else bad "harness 12a" "codex hooks.json wrong: $(cat "$P/.codex/hooks.json" 2>&1 | head -c 300)"; fi
[ "$(jq 'has("jj-project-setup")' "$P/.agents/hooks.json" 2>/dev/null)" = true ] && ok "harness 12a: .agents/hooks.json has jj-project-setup" || bad "harness 12a" "agy key missing"
printf '%s\n' "$OUT" | grep -qx 'codex_hooks=created' && printf '%s\n' "$OUT" | grep -qx 'agy_hooks=created' \
  && ok "harness 12a: summary created/created" || bad "harness 12a" "summary: $OUT"
if grep -rq "$P" "$P/.codex/hooks.json" "$P/.agents/hooks.json"; then bad "harness 12a" "absolute project path in a tracked file"; else ok "harness 12a: no absolute path in hook files"; fi

C1=$(cat "$P/.codex/hooks.json"); A1=$(cat "$P/.agents/hooks.json")
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
if [ "$(cat "$P/.codex/hooks.json")" = "$C1" ] && [ "$(cat "$P/.agents/hooks.json")" = "$A1" ] \
   && printf '%s\n' "$OUT" | grep -qx 'codex_hooks=unchanged' && printf '%s\n' "$OUT" | grep -qx 'agy_hooks=unchanged'; then
  ok "harness 12b: re-run byte-identical, summary unchanged"
else bad "harness 12b" "changed or wrong summary: $OUT"; fi

# 12j: Codex keys each hook approval by its group and handler POSITION, so a
# re-run must not move our group. Measured on codex 0.178: a moved group is
# skipped silently by `codex exec` and app-server clients until re-approved.
P=$(newproj)
bash "$INSTALL" "$PLUG" "$P" >/dev/null 2>&1
jq '.hooks.PreToolUse += [{"matcher":"Bash","hooks":[{"type":"command","command":"echo after"}]}]' \
  "$P/.codex/hooks.json" > "$P/cx.tmp" && cat "$P/cx.tmp" > "$P/.codex/hooks.json" && rm "$P/cx.tmp"
jq '. + {"mine":{"PreToolUse":[]}}' "$P/.agents/hooks.json" > "$P/ag.tmp" && cat "$P/ag.tmp" > "$P/.agents/hooks.json" && rm "$P/ag.tmp"
C1=$(cat "$P/.codex/hooks.json"); A1=$(cat "$P/.agents/hooks.json")
# read-only: an `unchanged` file must not be written at all
chmod 444 "$P/.codex/hooks.json" "$P/.agents/hooks.json"
rc=0; OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>"$P/err") || rc=$?
chmod 644 "$P/.codex/hooks.json" "$P/.agents/hooks.json"
if [ "$rc" -eq 0 ] && [ "$(cat "$P/.codex/hooks.json")" = "$C1" ] && [ "$(cat "$P/.agents/hooks.json")" = "$A1" ] \
   && printf '%s\n' "$OUT" | grep -qx 'codex_hooks=unchanged' && printf '%s\n' "$OUT" | grep -qx 'agy_hooks=unchanged' \
   && ! grep -q 'hooks.json' "$P/err"; then
  ok "harness 12j: a group after ours stays after it; both hook files unchanged and not written"
else bad "harness 12j" "rc=$rc summary: $(printf '%s\n' "$OUT" | grep -E 'codex_hooks|agy_hooks' | tr '\n' ' ') order: $(jq -c '[.hooks.PreToolUse[].hooks[0].command]' "$P/.codex/hooks.json") err: $(head -c 200 "$P/err")"; fi

# 12j'': duplicates and a mixed group: the FIRST pure group of ours is replaced in
# place, a second pure one is dropped, and a mixed group keeps only the user's handler
P=$(newproj); mkdir -p "$P/.codex"
cat > "$P/.codex/hooks.json" <<'JSON'
{"hooks":{"PreToolUse":[
 {"matcher":"Bash","hooks":[{"type":"command","command":"echo mixed"},{"type":"command","command":"old bash .codex/hooks/codex-guard.sh a"}]},
 {"matcher":"Bash","hooks":[{"type":"command","command":"old bash .codex/hooks/codex-guard.sh b"}]},
 {"matcher":"Read","hooks":[{"type":"command","command":"echo a"}]},
 {"matcher":"Bash","hooks":[{"type":"command","command":"old bash .codex/hooks/codex-guard.sh c"}]},
 {"matcher":"Bash","hooks":[{"type":"command","command":"echo b"}]}]}}
JSON
bash "$INSTALL" "$PLUG" "$P" >/dev/null 2>&1
if [ "$(jq -c '[.hooks.PreToolUse[] | [.hooks[] | if (.command | contains(".codex/hooks/codex-guard.sh")) then "ours" else .command end]]' "$P/.codex/hooks.json")" = '[["echo mixed"],["ours","ours"],["echo a"],["echo b"]]' ] \
   && [ "$(jq -c '.hooks.PreToolUse[1]' "$P/.codex/hooks.json")" = "$(jq -c '.hooks.PreToolUse[0]' "$PLUG/templates/codex-hooks.json")" ]; then
  ok "harness 12j'': first pure group of ours replaced in place, duplicate dropped, mixed group stripped"
else bad "harness 12j''" "$(jq -c '[.hooks.PreToolUse[] | [.hooks[].command]]' "$P/.codex/hooks.json")"; fi

# 12j': a stale group of ours between two of the user's is refreshed where it sits
P=$(newproj); mkdir -p "$P/.codex"
cat > "$P/.codex/hooks.json" <<'JSON'
{"hooks":{"PreToolUse":[
 {"matcher":"Read","hooks":[{"type":"command","command":"echo before"}]},
 {"matcher":"Bash","hooks":[{"type":"command","command":"old exec bash .codex/hooks/codex-guard.sh x"}]},
 {"matcher":"Bash","hooks":[{"type":"command","command":"echo after"}]}]}}
JSON
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
if [ "$(jq -c '[.hooks.PreToolUse[] | [.hooks[] | (.command | contains(".codex/hooks/codex-guard.sh"))]]' "$P/.codex/hooks.json")" = '[[false],[true,true],[false]]' ] \
   && [ "$(jq -c '.hooks.PreToolUse[1]' "$P/.codex/hooks.json")" = "$(jq -c '.hooks.PreToolUse[0]' "$PLUG/templates/codex-hooks.json")" ] \
   && [ "$(jq -r '.hooks.PreToolUse[0].hooks[0].command, .hooks.PreToolUse[2].hooks[0].command' "$P/.codex/hooks.json" | tr '\n' ' ')" = 'echo before echo after ' ] \
   && printf '%s\n' "$OUT" | grep -qx 'codex_hooks=merged'; then
  ok "harness 12j': stale group of ours refreshed in place, user's groups around it kept"
else bad "harness 12j'" "$(jq -c '.hooks.PreToolUse' "$P/.codex/hooks.json") / $(printf '%s\n' "$OUT" | grep codex_hooks)"; fi

# 12c: user's things kept; a stale copy of ours sharing a group with the user's handler
P=$(newproj); mkdir -p "$P/.codex" "$P/.agents"
cat > "$P/.codex/hooks.json" <<'JSON'
{"description":"mine","hooks":{
 "PostToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo post"}]}],
 "PreToolUse":[{"matcher":"Bash","hooks":[
   {"type":"command","command":"echo mine"},
   {"type":"command","command":"old exec bash .codex/hooks/codex-guard.sh x"}]}]}}
JSON
printf '{"mine":{"PreToolUse":[]}}\n' > "$P/.agents/hooks.json"
bash "$INSTALL" "$PLUG" "$P" >/dev/null 2>&1
if [ "$(cg_count "$P/.codex/hooks.json")" = 2 ] \
   && [ "$(jq -r '.description' "$P/.codex/hooks.json")" = mine ] \
   && [ "$(jq '.hooks.PostToolUse[0].hooks[0].command' "$P/.codex/hooks.json")" = '"echo post"' ] \
   && [ "$(jq '[.hooks.PreToolUse[].hooks[] | select(.command == "echo mine")] | length' "$P/.codex/hooks.json")" = 1 ]; then
  ok "harness 12c: user's PostToolUse, description and handler kept; exactly 2 ours"
else bad "harness 12c" "$(cat "$P/.codex/hooks.json")"; fi
[ "$(jq 'has("mine") and has("jj-project-setup")' "$P/.agents/hooks.json")" = true ] && ok "harness 12c: agy 'mine' hook kept" || bad "harness 12c" "agy mine lost"

# 12d: invalid hook files abort, nothing written
for pair in '.codex/hooks.json:{bad' '.agents/hooks.json:[]' '.codex/hooks.json:{} {}' '.agents/hooks.json:{} {}'; do
  f="${pair%%:*}"; content="${pair#*:}"
  P=$(newproj); mkdir -p "$P/$(dirname "$f")"; printf '%s' "$content" > "$P/$f"
  rc=0; bash "$INSTALL" "$PLUG" "$P" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 1 ] && [ ! -e "$P/.claude/hooks" ] && [ ! -e "$P/CLAUDE.md" ] && [ ! -e "$P/AGENTS.md" ] \
     && { if [ "$f" = ".agents/hooks.json" ]; then [ ! -e "$P/.codex" ]; else [ ! -e "$P/.agents" ]; fi; }; then
    ok "harness 12d: invalid $f aborts (rc=$rc), nothing written"
  else bad "harness 12d" "$f: rc=$rc, wrote something"; fi
done

# 12d': valid JSON object of the wrong shape: exit 1, names the file, nothing written
for pair in '.codex/hooks.json:{"hooks":[]}' '.codex/hooks.json:{"hooks":{"PreToolUse":[{"hooks":[{"command":5}]}]}}'; do
  f="${pair%%:*}"; content="${pair#*:}"
  P=$(newproj); mkdir -p "$P/$(dirname "$f")"; printf '%s' "$content" > "$P/$f"
  rc=0; bash "$INSTALL" "$PLUG" "$P" >/dev/null 2>"$P/err" || rc=$?
  if [ "$rc" -eq 1 ] && grep -qF "$f" "$P/err" && [ "$(cat "$P/$f")" = "$content" ] \
     && [ ! -e "$P/.claude/hooks" ] && [ ! -e "$P/CLAUDE.md" ] && [ ! -e "$P/AGENTS.md" ]; then
    ok "harness 12d': wrong-shape $f -> rc 1, names the file, nothing written"
  else bad "harness 12d'" "$f: rc=$rc err=$(head -c 200 "$P/err")"; fi
done

# 12i: a managed-block write that fails is reported, not claimed
P=$(newproj); printf 'mine\n' > "$P/AGENTS.md"; chmod 444 "$P/AGENTS.md"
if [ -w "$P/AGENTS.md" ]; then
  echo "  SKIP: harness 12i (file still writable, running as root?)"
else
  OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
  printf '%s\n' "$OUT" | grep -qx 'agents_md=write_failed' && [ "$(cat "$P/AGENTS.md")" = mine ] \
    && ok "harness 12i: read-only AGENTS.md -> agents_md=write_failed" || bad "harness 12i" "summary: $OUT"
fi
chmod 644 "$P/AGENTS.md"

# 12e: --local
P=$(newproj)
OUT=$(bash "$INSTALL" --local "$PLUG" "$P" 2>/dev/null)
if [ ! -e "$P/.codex" ] && [ ! -e "$P/.agents" ] && [ -f "$P/AGENTS.md" ] \
   && printf '%s\n' "$OUT" | grep -qx 'codex_hooks=skipped' && printf '%s\n' "$OUT" | grep -qx 'agy_hooks=skipped'; then
  ok "harness 12e: --local skips both, AGENTS.md still written"
else bad "harness 12e" "wrong: $OUT"; fi

# 12f: ignored directory
P=$(newproj); printf '.codex/\n' > "$P/.gitignore"
rc=0; OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>"$P/err") || rc=$?
if [ "$rc" -eq 0 ] && [ -f "$P/.codex/hooks.json" ] && printf '%s\n' "$OUT" | grep -qx 'harness_dirs_ignored=.codex' \
   && grep -qF '.codex/' "$P/err"; then
  ok "harness 12f: ignored .codex installs anyway, reported, rule named on stderr"
else bad "harness 12f" "rc=$rc out=$OUT err=$(cat "$P/err")"; fi
P=$(newproj)
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
printf '%s\n' "$OUT" | grep -q '^harness_dirs_ignored=' && bad "harness 12f" "key present without an ignore rule" || ok "harness 12f: key absent when nothing ignored"

# 12g: non_colocated
P=$(newproj); mkdir "$P/.jj"
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
printf '%s\n' "$OUT" | grep -qx 'non_colocated=true' && ok "harness 12g: .jj without .git -> non_colocated=true" || bad "harness 12g" "key missing"
P=$(newproj); mkdir "$P/.jj"; printf 'gitdir: /x\n' > "$P/.git"
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
printf '%s\n' "$OUT" | grep -q '^non_colocated=' && bad "harness 12g" "key present with .git file" || ok "harness 12g: .jj + .git file -> key absent"
P=$(newproj)
OUT=$(bash "$INSTALL" "$PLUG" "$P" 2>/dev/null)
printf '%s\n' "$OUT" | grep -q '^non_colocated=' && bad "harness 12g" "key present with neither" || ok "harness 12g: neither -> key absent"

# 12g': --local reports non_colocated too (AGENTS.md is still located via .git)
P=$(newproj); mkdir "$P/.jj"
OUT=$(bash "$INSTALL" --local "$PLUG" "$P" 2>/dev/null)
printf '%s\n' "$OUT" | grep -qx 'non_colocated=true' && ok "harness 12g: --local .jj without .git -> non_colocated=true" || bad "harness 12g" "--local key missing"

# 12h: path with a space; the installed Codex command must still deny git status
SP=$(mktemp -d); P="$SP/proj with space"; mkdir -p "$P/.jj"
bash "$INSTALL" "$PLUG" "$P" >/dev/null 2>&1
cmd=$(jq -r '.hooks.PreToolUse[].hooks[] | select(.onFailure == "block") | .command' "$P/.codex/hooks.json")
dout=$(cd "$P" && printf '{"tool_name":"Bash","tool_input":{"command":"git status"}}' | bash -c "$cmd" 2>/dev/null) || true
printf '%s' "$dout" | grep -q '"deny"' && ok "harness 12h: installed Codex command denies git status under a spaced path" || bad "harness 12h" "no deny: $dout"
rm -rf "$SP"

echo ""
echo "=== Results: $pass passed, $fail failed ==="
[ "$fail" -eq 0 ]
