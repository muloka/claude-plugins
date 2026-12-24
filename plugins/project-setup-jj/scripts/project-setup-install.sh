#!/usr/bin/env bash
set -euo pipefail

# project-setup-install.sh [--local] <plugin-root> <project-root>
# Deterministic installer for /project-setup (#78). No jj dependency.
# Copies the three consumer hook scripts, deep-merges hooks+permissions into the
# project's settings (replace-by-identity at HOOK granularity; PreCompact by
# value; permissions union-deduped), installs/updates the CLAUDE.md and AGENTS.md
# sections (4-case hash logic), installs the Codex (.codex/) and Antigravity
# (.agents/) raw-git guard hooks, and prints a key=value summary. Aborts without any side
# effect if an existing settings file is invalid JSON. bash 3.2-safe.
#
# WHERE THE SETTINGS GO (#97)
#
# Default is TRACKED: hooks and permissions.deny go to .claude/settings.json,
# which is meant to be committed. Everything personal — permissions.allow, and
# statusLine if /statusline-jj-setup is used — stays in settings.local.json.
#
# The reason is that untracked enforcement does not travel. A fresh clone, or a
# `jj workspace add` checkout, gets CLAUDE.md declaring the jj rules and none of
# the wiring that enforces them, so the rules are weakest exactly where
# parallel agents work in workspaces of their own. Tracked CLAUDE.md plus
# untracked enforcement is a declaration and a behaviour disagreeing.
#
# The two defaults also fail asymmetrically. Default-tracked fails VISIBLY: an
# unwanted settings.json shows up in `jj status` and is deleted in seconds.
# Default-local fails INVISIBLY, and nobody finds out until an agent runs raw
# git in a workspace that never had the wall.
#
# `--local` keeps the old behaviour — everything in settings.local.json, nothing
# written to a tracked path. It is the escape hatch for a repo you do not want to
# commit to, and for the `.gitignore` abort below.
#
# HOOKS MUST LIVE IN EXACTLY ONE FILE. Measured 2026-07-29: hooks registered at
# both project and local scope BOTH fire, once each — they merge additively
# rather than overriding, unlike most settings. So a tracked install must also
# STRIP the managed hooks out of settings.local.json, or every migrating project
# runs every handler twice. permissions.deny is the easy half: it merges by
# documented design and is union-deduped, so a duplicate there is harmless.

MODE="tracked"
USAGE='usage: project-setup-install.sh [--local] <plugin-root> <project-root>'
# Positionals are kept as separate words (never re-split): a project path may
# contain a space.
PLUGIN_ROOT=""; PROJECT_ROOT=""; npos=0
while [ $# -gt 0 ]; do
  case "$1" in
    --local) MODE="local"; shift ;;
    --) shift; break ;;
    -*) printf 'unknown option: %s\n' "$1" >&2
        printf '%s\n' "$USAGE" >&2
        exit 64 ;;
    *) npos=$((npos+1))
       case "$npos" in 1) PLUGIN_ROOT="$1" ;; 2) PROJECT_ROOT="$1" ;; esac
       shift ;;
  esac
done
while [ $# -gt 0 ]; do   # anything after `--`
  npos=$((npos+1))
  case "$npos" in 1) PLUGIN_ROOT="$1" ;; 2) PROJECT_ROOT="$1" ;; esac
  shift
done
if [ -z "$PLUGIN_ROOT" ] || [ -z "$PROJECT_ROOT" ]; then
  printf '%s\n' "$USAGE" >&2
  exit 1
fi

SRC="$PLUGIN_ROOT/scripts"
TEMPLATES="$PLUGIN_ROOT/templates"
CLAUDE_DIR="$PROJECT_ROOT/.claude"
# Project hook handlers live in .claude/hooks/ — the location every example in
# the Claude Code hooks docs uses. Nothing auto-discovers it (hooks are always
# registered in a settings file), so this is convention rather than mechanism,
# but it is the convention every reader arrives with. LEGACY_DST is where this
# installer used to put them; it is migrated from, never written to.
DST="$CLAUDE_DIR/hooks"
LEGACY_DST="$CLAUDE_DIR/scripts"
SETTINGS="$CLAUDE_DIR/settings.local.json"
SETTINGS_TRACKED="$CLAUDE_DIR/settings.json"
CLAUDE_MD="$PROJECT_ROOT/CLAUDE.md"

# The three handlers this installer owns. Named once: the copy loop, the settings
# upsert identities, and the legacy cleanup must never disagree about the set.
MANAGED_SCRIPTS="jj-session-start.sh jj-workspace-create.sh jj-workspace-remove.sh"

# Handlers earlier versions installed and this one takes away, from either
# layout. require-jj-new.sh printed plain stdout from a PreToolUse hook, which
# Claude Code writes to its debug log and never shows the model, so it advised
# no one while running jj, and snapshotting the working copy, on every edit.
RETIRED_SCRIPTS="require-jj-new.sh"

# --- 0. fail-safe: validate existing settings files BEFORE any side effect ---
# (must run before the copy loop so a malformed settings file aborts touching
# nothing on disk — not just leaving the settings file itself unchanged.)
read_json_or_die() {
  if [ -f "$1" ]; then
    if ! jq -se 'length == 1 and (.[0] | type == "object")' "$1" >/dev/null 2>&1; then
      echo "ERROR: $1 exists but is not a JSON object; refusing to overwrite." >&2
      exit 1
    fi
    cat "$1"
  else
    printf '{}'
  fi
}

base=$(read_json_or_die "$SETTINGS")
if [ -f "$SETTINGS" ]; then settings_outcome="merged"; else settings_outcome="created"; fi

tracked_base='{}'
tracked_outcome="skipped"
if [ "$MODE" = "tracked" ]; then
  tracked_base=$(read_json_or_die "$SETTINGS_TRACKED")
  if [ -f "$SETTINGS_TRACKED" ]; then tracked_outcome="merged"; else tracked_outcome="created"; fi
fi

# Codex and agy hook files (tracked mode only). Validated AND merged here, before
# any side effect, so a bad .agents/hooks.json leaves .claude/, CLAUDE.md and
# AGENTS.md untouched too. The merges are computed now and written in step 2b.
#
# Codex: our handlers are identified by a command containing
# .codex/hooks/codex-guard.sh. Codex keys each hook's approval by its group and
# handler POSITION (and the file's absolute path), and `codex exec` and
# app-server clients skip an unapproved hook without a word — so a re-run must
# not move ours (measured on codex 0.178). The first group made only of our
# handlers is replaced by the template's group where it sits; any other copy of
# ours is stripped, and a group that leaves empty is dropped. With no such
# group, ours is appended. The user's handlers, even ones sharing a group with a
# stale copy of ours, survive, and a re-run never duplicates ours. agy: the
# template's only key, "jj-project-setup", replaces itself in place; every other
# key is the user's. A merge that reproduces the file byte for byte is reported
# `unchanged` and not written.
CODEX_MERGED=""; AGY_MERGED=""
codex_outcome="skipped"; agy_outcome="skipped"
if [ "$MODE" = "tracked" ]; then
  CODEX_JSON="$PROJECT_ROOT/.codex/hooks.json"
  AGY_JSON="$PROJECT_ROOT/.agents/hooks.json"
  codex_base=$(read_json_or_die "$CODEX_JSON")
  agy_base=$(read_json_or_die "$AGY_JSON")
  CODEX_MERGED=$(printf '%s' "$codex_base" | jq --slurpfile t "$TEMPLATES/codex-hooks.json" '
    def ours: (.command // "") | contains(".codex/hooks/codex-guard.sh");
    def has_ours: any((.hooks // [])[]; ours);
    def strip_ours: if has_ours then (.hooks |= map(select(ours | not))) | select((.hooks | length) > 0) else . end;
    .hooks = (.hooks // {})
    | (.hooks.PreToolUse // []) as $g
    | ($g | map(has_ours and all(.hooks[]; ours)) | index(true)) as $i
    | .hooks.PreToolUse = (
        if $i == null then ($g | map(strip_ours)) + $t[0].hooks.PreToolUse
        else [range($g | length) as $k | if $k == $i then $t[0].hooks.PreToolUse[] else ($g[$k] | strip_ours) end]
        end)' 2>/dev/null) || { echo "ERROR: $CODEX_JSON has an unexpected shape; refusing to overwrite." >&2; exit 1; }
  AGY_MERGED=$(printf '%s' "$agy_base" | jq --slurpfile t "$TEMPLATES/agy-hooks.json" '. + $t[0]' 2>/dev/null) || { echo "ERROR: $AGY_JSON has an unexpected shape; refusing to overwrite." >&2; exit 1; }
  if [ ! -f "$CODEX_JSON" ]; then codex_outcome="created"
  elif printf '%s\n' "$CODEX_MERGED" | cmp -s - "$CODEX_JSON"; then codex_outcome="unchanged"
  else codex_outcome="merged"; fi
  if [ ! -f "$AGY_JSON" ]; then agy_outcome="created"
  elif printf '%s\n' "$AGY_MERGED" | cmp -s - "$AGY_JSON"; then agy_outcome="unchanged"
  else agy_outcome="merged"; fi
fi

# --- 0b. tracked mode requires .gitignore not to exclude the .claude DIRECTORY ---
# git (and jj) cannot re-include a file whose parent directory is excluded, so a
# blanket `.claude/` makes `!.claude/settings.json` inert — measured on jj 0.43.0:
# with the blanket rule plus negations, NOTHING under .claude/ is tracked.
#
# That is why appending negations is not a fix, and why this aborts instead of
# rewriting: an append-only implementation would report success while changing
# nothing, leaving a fresh clone enforcing nothing — the same silent-success shape
# as #82. Rewriting a user's ignore rules is the most invasive thing this
# installer could do in someone else's repository, so it refuses and explains.
#
# Abort BEFORE the copy loop: no scripts, no settings, no CLAUDE.md edit.
# blanket_ignore_rule <dir>: echoes the first .gitignore line that excludes the
# DIRECTORY <dir> itself (nothing if none, or no .gitignore).
blanket_ignore_rule() {
  bir_d="$1"
  [ -f "$PROJECT_ROOT/.gitignore" ] || return 0
  while IFS= read -r gi_line || [ -n "$gi_line" ]; do
    gi_line="${gi_line%$'\r'}"
    # trim trailing whitespace; leading whitespace is not meaningful in gitignore
    while :; do
      case "$gi_line" in
        *' '|*"$(printf '\t')") gi_line="${gi_line%?}" ;;
        *) break ;;
      esac
    done
    case "$gi_line" in
      ''|'#'*) continue ;;
      # Every spelling that excludes the DIRECTORY itself. Matching only the
      # literal `<dir>/` would let the same trap through in four other forms.
      "$bir_d/"|"$bir_d"|"/$bir_d/"|"/$bir_d"|"$bir_d/**"|"/$bir_d/**")
        echo "$gi_line"; return 0 ;;
    esac
  done < "$PROJECT_ROOT/.gitignore"
  return 0
}

harness_ignored=""
if [ "$MODE" = "tracked" ]; then
  blanket=$(blanket_ignore_rule .claude)
  for hd in .codex .agents; do
    hr=$(blanket_ignore_rule "$hd")
    if [ -n "$hr" ]; then
      harness_ignored="${harness_ignored:+$harness_ignored,}$hd"
      harness_rules="${harness_rules:-}  $hd: \"$hr\"
"
    fi
  done
else
  blanket=""
fi

if [ -n "$blanket" ]; then
    cat >&2 <<EOF
ERROR: .gitignore excludes the .claude directory ("$blanket"), so a tracked
       .claude/settings.json can never be committed. Nothing was changed.

Neither git nor jj can re-include a file whose parent directory is excluded, so
adding "!.claude/settings.json" below that line has no effect at all.

Replace the "$blanket" line with:

  .claude/*
  !.claude/settings.json
  !.claude/hooks/
  .claude/settings.local.json

Then re-run /project-setup. Or, to keep everything untracked as before:

  /project-setup --local
EOF
    exit 3
fi

# --- 1. dirs + copy the consumer hook scripts ---
mkdir -p "$DST"
for s in $MANAGED_SCRIPTS; do
  cp "$SRC/$s" "$DST/$s"
  chmod +x "$DST/$s"
done
echo "session_start=copied"
echo "workspace_hooks=copied"

# --- 2. settings.local.json merge ---
# Hook commands are written $CLAUDE_PROJECT_DIR-relative rather than as absolute
# paths. An absolute /Users/... path is machine-specific: it pins the settings file
# to one checkout, so it cannot be shared with collaborators and breaks in any clone
# or jj workspace living at a different path. Claude Code expands
# $CLAUDE_PROJECT_DIR to the project root when the hook runs.
# The endswith() upsert below matches on the shared suffix, so re-running the
# installer over a pre-existing absolute-path entry replaces it in place instead of
# leaving a duplicate (covered by the "stale" case in test-project-setup-install.sh).
#
# The upsert strips a LIST of suffixes, not one. Handlers moved from
# .claude/scripts/ to .claude/hooks/, and a project installed before that move
# carries a registration under the OLD path. If identity were matched on the new
# suffix alone, that old registration would not match, would survive untouched,
# and the fresh entry would be appended beside it — leaving TWO registrations per
# event, both of which fire. Listing the legacy suffix alongside the current one
# makes a single run REPLACE the old registration instead of joining it.
HOOK_DIR='$CLAUDE_PROJECT_DIR/.claude/hooks'
SS="$HOOK_DIR/jj-session-start.sh"
WSC="$HOOK_DIR/jj-workspace-create.sh"
WSR="$HOOK_DIR/jj-workspace-remove.sh"

# Shared jq definitions. `upsert`/`upsert_value` add a registration; `strip`/
# `strip_value` remove one. Both directions are needed now that hooks may have to
# be moved OUT of settings.local.json rather than only into a file.
JQ_DEFS='
  # hook-granularity replace-by-identity: strip hooks whose command ends with ANY
  # suffix in $sfxs from every entry of event $ev, drop emptied entries, append
  # $new. $sfxs carries both the current .claude/hooks/ path and the legacy
  # .claude/scripts/ one, so a project on either layout ends with exactly one
  # registration rather than one per layout it has ever been installed under.
  def upsert($ev; $sfxs; $new):
    .hooks[$ev] = (
      ((.hooks[$ev] // [])
        | map(.hooks = ((.hooks // []) | map(
            . as $h | select($sfxs | any(. as $s | ($h.command // "") | endswith($s)) | not))))
        | map(select((.hooks // []) | length > 0)))
      + [$new]
    );
  def upsert_value($ev; $new):
    .hooks[$ev] = (((.hooks[$ev] // []) | map(select(. != $new))) + [$new]);
  # Removal counterparts. An event left with no entries is deleted rather than
  # left as an empty array, so a migrated local file does not accumulate hollow
  # keys that read as "this file registers hooks" to anyone inspecting it.
  def strip($ev; $sfxs):
    if (.hooks | type) == "object" then
      .hooks[$ev] = (((.hooks[$ev] // [])
        | map(.hooks = ((.hooks // []) | map(
            . as $h | select($sfxs | any(. as $s | ($h.command // "") | endswith($s)) | not))))
        | map(select((.hooks // []) | length > 0))))
      | (if ((.hooks[$ev] // []) | length) == 0 then del(.hooks[$ev]) else . end)
    else . end;
  def strip_value($ev; $v):
    if (.hooks | type) == "object" then
      .hooks[$ev] = (((.hooks[$ev] // []) | map(select(. != $v))))
      | (if ((.hooks[$ev] // []) | length) == 0 then del(.hooks[$ev]) else . end)
    else . end;
  def all_hooks: .
    | upsert("SessionStart";
        ["/.claude/hooks/jj-session-start.sh", "/.claude/scripts/jj-session-start.sh"];
        {matcher:"startup|resume|clear|compact", hooks:[{type:"command", command:$ss, async:false}]})
    | strip("PreToolUse";
        ["/.claude/hooks/require-jj-new.sh", "/.claude/scripts/require-jj-new.sh"])
    | upsert("WorktreeCreate";
        ["/.claude/hooks/jj-workspace-create.sh", "/.claude/scripts/jj-workspace-create.sh"];
        {hooks:[{type:"command", command:$wsc}]})
    | upsert("WorktreeRemove";
        ["/.claude/hooks/jj-workspace-remove.sh", "/.claude/scripts/jj-workspace-remove.sh"];
        {hooks:[{type:"command", command:$wsr}]})
    | upsert_value("PreCompact";
        {hooks:[{type:"command", command:"jj status >/dev/null 2>&1 || true"}]});
  def strip_all_hooks: .
    | strip("SessionStart";  ["/.claude/hooks/jj-session-start.sh", "/.claude/scripts/jj-session-start.sh"])
    | strip("PreToolUse";    ["/.claude/hooks/require-jj-new.sh", "/.claude/scripts/require-jj-new.sh"])
    | strip("WorktreeCreate";["/.claude/hooks/jj-workspace-create.sh", "/.claude/scripts/jj-workspace-create.sh"])
    | strip("WorktreeRemove";["/.claude/hooks/jj-workspace-remove.sh", "/.claude/scripts/jj-workspace-remove.sh"])
    | strip_value("PreCompact"; {hooks:[{type:"command", command:"jj status >/dev/null 2>&1 || true"}]})
    | (if ((.hooks // {}) | length) == 0 then del(.hooks) else . end);
  def add_allow: (.permissions //= {})
    | .permissions.allow = (((.permissions.allow // []) + [
        "Bash(jj status*)","Bash(jj diff*)","Bash(jj log*)","Bash(jj new*)",
        "Bash(jj commit*)","Bash(jj describe*)","Bash(jj bookmark*)","Bash(jj git push*)",
        "Bash(jj git fetch*)","Bash(jj rebase*)","Bash(jj squash*)","Bash(jj edit*)",
        "Bash(jj abandon*)","Bash(jj undo*)","Bash(jj op log*)","Bash(jj resolve*)",
        "Bash(jj root*)","Bash(jj file*)","Bash(jj split*)","Bash(jj config*)",
        "Bash(jj git remote*)","Bash(gh *)"
      ]) | unique);
  def add_deny: (.permissions //= {})
    | .permissions.deny = (((.permissions.deny // []) + ["Bash(git *)"]) | unique);
  def drop_deny:
    if (.permissions | type) == "object" and (.permissions.deny | type) == "array" then
      .permissions.deny = (.permissions.deny | map(select(. != "Bash(git *)")))
      | (if (.permissions.deny | length) == 0 then del(.permissions.deny) else . end)
      | (if (.permissions | length) == 0 then del(.permissions) else . end)
    else . end;
'


mkdir -p "$CLAUDE_DIR"

if [ "$MODE" = "tracked" ]; then
  # Tracked file owns hooks + the deny floor: the enforcement everyone in the
  # repo should get identically.
  merged_tracked=$(printf '%s' "$tracked_base" | jq \
    --arg ss "$SS" --arg wsc "$WSC" --arg wsr "$WSR" \
    "$JQ_DEFS"' (.hooks //= {}) | all_hooks | add_deny')
  printf '%s\n' "$merged_tracked" > "$SETTINGS_TRACKED"

  # Local file keeps only what is personal, and must SHED the hooks — hooks merge
  # additively across scopes, so leaving them here runs every handler twice. The
  # managed deny entry is dropped too, so a single file owns it; permissions merge
  # across scopes, so the tracked one still applies.
  merged_local=$(printf '%s' "$base" | jq \
    "$JQ_DEFS"' strip_all_hooks | drop_deny | add_allow')
  printf '%s\n' "$merged_local" > "$SETTINGS"
else
  # --local: the pre-#97 behaviour, everything in one untracked file.
  merged_local=$(printf '%s' "$base" | jq \
    --arg ss "$SS" --arg wsc "$WSC" --arg wsr "$WSR" \
    "$JQ_DEFS"' (.hooks //= {}) | all_hooks | add_allow | add_deny')
  printf '%s\n' "$merged_local" > "$SETTINGS"
fi

echo "mode=$MODE"
echo "settings=$settings_outcome"
echo "settings_tracked=$tracked_outcome"

# --- 2b. Codex + Antigravity floor (#191) ---
# Tracked mode only: these are repo-level files, and --local writes nothing
# tracked. The two guard wrappers fail closed inside a jj checkout; the shared
# block-raw-git.sh / check-jj-flags.sh are copied beside each so a harness reads
# only its own directory. Merges were computed in the prelude.
if [ "$MODE" = "tracked" ]; then
  mkdir -p "$PROJECT_ROOT/.codex/hooks" "$PROJECT_ROOT/.agents/hooks"
  for s in block-raw-git.sh check-jj-flags.sh codex-guard.sh; do
    cp "$SRC/$s" "$PROJECT_ROOT/.codex/hooks/$s"; chmod +x "$PROJECT_ROOT/.codex/hooks/$s"
  done
  for s in block-raw-git.sh check-jj-flags.sh agy-guard.sh; do
    cp "$SRC/$s" "$PROJECT_ROOT/.agents/hooks/$s"; chmod +x "$PROJECT_ROOT/.agents/hooks/$s"
  done
  [ "$codex_outcome" = unchanged ] || printf '%s\n' "$CODEX_MERGED" > "$CODEX_JSON"
  [ "$agy_outcome" = unchanged ] || printf '%s\n' "$AGY_MERGED" > "$AGY_JSON"
  if [ -n "$harness_ignored" ]; then
    {
      echo "NOTE: .gitignore excludes a directory the Codex/Antigravity guard lives in:"
      printf '%s' "$harness_rules"
      echo "The files were written, but a fresh clone or jj workspace will NOT get them,"
      echo "so the guard is absent there. Narrow or remove that .gitignore line, then re-run."
    } >&2
  fi
fi

# --- 3. legacy cleanup: retire .claude/scripts/ ---
# Runs AFTER the settings write, deliberately. Until settings point at the new
# location, the old files are still the live handlers; deleting them first would
# leave a window where the registered command names a file that no longer exists.
#
# Only files this installer owns or has retired are removed, by name. `.claude/scripts/`
# is NOT ours exclusively — /statusline-jj-setup installs statusline-jj.sh there,
# and users may keep their own scripts alongside. A blanket `rm -rf` would delete
# a file installed by a different command, silently breaking a statusline the
# person never asked this command to touch.
#
# The directory itself goes only when it is empty, and `rmdir` is what enforces
# that: it refuses on a non-empty directory, so the emptiness check and the
# removal are the same atomic operation. A test-then-remove would race, and a
# `-rf` would not check at all.
# Retired handlers go from the current layout too. This also runs after the
# settings write, which no longer registers them.
retired_outcome="absent"
for s in $RETIRED_SCRIPTS; do
  if [ -e "$DST/$s" ]; then rm -f "$DST/$s"; retired_outcome="removed"; fi
done
echo "retired_hooks=$retired_outcome"

legacy_outcome="absent"
if [ -d "$LEGACY_DST" ]; then
  for s in $MANAGED_SCRIPTS $RETIRED_SCRIPTS; do
    rm -f "$LEGACY_DST/$s"
  done
  if rmdir "$LEGACY_DST" 2>/dev/null; then
    legacy_outcome="removed"
  else
    legacy_outcome="kept_not_empty"
  fi
fi
echo "legacy_scripts=$legacy_outcome"

# --- 4. CLAUDE.md (4-case hash logic) ---
md5hash() { if command -v md5 >/dev/null 2>&1; then md5 -q; else md5sum; fi | cut -c1-8; }

# compose_block <out-file> <fragment>...
# Concatenates the fragments (names under templates/) with exactly one blank
# line between them and writes start-marker(hash) + body + end-marker to
# <out-file>. The hash is computed HERE, from the body, so no maintainer ever
# hand-stamps it. The body ends in a single newline, and the hash equals what
# the body_hash code in install_managed_block computes for the lines between
# the markers of an installed file.
compose_block() {
  cb_out="$1"; shift
  cb_body="$cb_out.body"
  : > "$cb_body"
  cb_first=1
  for cb_f in "$@"; do
    [ "$cb_first" -eq 1 ] || echo >> "$cb_body"
    cb_first=0
    cat "$TEMPLATES/$cb_f" >> "$cb_body"
  done
  cb_hash=$(md5hash < "$cb_body")
  {
    echo "<!-- jj-project-setup:start hash:$cb_hash -->"
    cat "$cb_body"
    echo "<!-- jj-project-setup:end -->"
  } > "$cb_out"
  rm -f "$cb_body"
}

# Markers are matched by "this LINE is a marker", never by "this line mentions
# the marker". A plain substring search treats prose such as
#   never edit inside the jj-project-setup:start block
# as the marker itself. When that sentence sits above the real block it becomes
# s_line, and everything from it down to the real end marker is replaced —
# silently destroying the prose and anything between. A real project documents
# the convention in exactly this way (just below its block rather than above),
# so the ordering that triggers it is one edit away.
START_RE='^[[:space:]]*<!--[[:space:]]*jj-project-setup:start'
END_RE='^[[:space:]]*<!--[[:space:]]*jj-project-setup:end'

# install_managed_block <target> <block-file>
# Echoes one of created|unchanged|updated|kept_edited|write_failed (the write's
# own error is on stderr; this runs inside $(...) where set -e is off, so every
# write must report its own failure). The fresh hash is read
# from the block file's own marker.
#
# Writes IN PLACE: the new content is built in "$target.tmp" and then copied
# over the target with `cat >`. `mv` over the target would swap in a new inode,
# which turns a symlinked file into a regular one and silently detaches a
# hard-linked one.
install_managed_block() {
  imb_target="$1"; imb_block="$2"
  tmpl_hash=$(head -1 "$imb_block" | grep -o 'hash:[0-9a-f]*' | sed 's/hash://')
  if [ ! -f "$imb_target" ]; then
    cat "$imb_block" > "$imb_target" || { echo "write_failed"; return 0; }
    echo "created"
  elif grep -qE "$START_RE" "$imb_target"; then
    installed_hash=$(grep -E "$START_RE" "$imb_target" | head -1 | grep -o 'hash:[0-9a-f]*' | sed 's/hash://')
    if [ -n "$installed_hash" ] && [ "$installed_hash" = "$tmpl_hash" ]; then
      echo "unchanged"
    else
      s_line=$(grep -nE "$START_RE" "$imb_target" | head -1 | cut -d: -f1)
      e_line=$(grep -nE "$END_RE" "$imb_target" | head -1 | cut -d: -f1)
      # A body that no longer hashes to the RECORDED hash was edited by the
      # project after install: marker and body ship together from the template,
      # so at install time they agree, and nothing but a hand edit breaks that.
      # Comparing the recorded hash only with the TEMPLATE's cannot see it — a
      # real project hardened the `SDD=` line inside its block and a later
      # template bump silently reverted it. Keep the edited block, write the
      # fresh one beside the file for the user to merge, and say so in the
      # summary. Exit stays 0: the rest of the install is written, and non-zero
      # is the contract for "nothing was".
      body_hash=$(sed -n "$((s_line+1)),$((e_line-1))p" "$imb_target" | md5hash)
      if [ -n "$installed_hash" ] && [ "$body_hash" != "$installed_hash" ]; then
        cp "$imb_block" "$imb_target.jj-project-setup.new" || { echo "write_failed"; return 0; }
        echo "kept_edited"
      else
        # The prefix slice must be skipped entirely when the marker is on line 1.
        # `sed -n "1,0p"` is an inverted range, and BSD sed prints line 1 for it
        # rather than nothing — which re-emitted the stale start marker above the
        # fresh one. The file then carried two start markers, and since the hash is
        # read from the FIRST one, every later run saw a stale hash and duplicated
        # the pair again. Observed in a real project before this guard existed.
        # The tail slice needs no such guard: `sed -n "N,\$p"` with N past the last
        # line correctly prints nothing.
        {
          [ "$s_line" -gt 1 ] && sed -n "1,$((s_line-1))p" "$imb_target"
          cat "$imb_block"
          sed -n "$((e_line+1)),\$p" "$imb_target"
        } > "$imb_target.tmp" || { rm -f "$imb_target.tmp"; echo "write_failed"; return 0; }
        cat "$imb_target.tmp" > "$imb_target" || { rm -f "$imb_target.tmp"; echo "write_failed"; return 0; }
        rm -f "$imb_target.tmp"
        echo "updated"
      fi
    fi
  else
    { cat "$imb_block"; echo; cat "$imb_target"; } > "$imb_target.tmp" || { rm -f "$imb_target.tmp"; echo "write_failed"; return 0; }
    cat "$imb_target.tmp" > "$imb_target" || { rm -f "$imb_target.tmp"; echo "write_failed"; return 0; }
    rm -f "$imb_target.tmp"
    echo "updated"
  fi
}

BLOCK_CLAUDE=$(mktemp)
BLOCK_AGENTS=$(mktemp)
trap 'rm -f "$BLOCK_CLAUDE" "$BLOCK_CLAUDE.body" "$BLOCK_AGENTS" "$BLOCK_AGENTS.body"' EXIT
compose_block "$BLOCK_CLAUDE" vcs-shared.md vcs-claude.md
claude_outcome=$(install_managed_block "$CLAUDE_MD" "$BLOCK_CLAUDE")
echo "claude_md=$claude_outcome"

# AGENTS.md: Codex and Antigravity read it, not CLAUDE.md. Shared fragment only.
# Checked AFTER the CLAUDE.md pass so a CLAUDE.md just created through a link
# resolves; if both names are one file the Claude pass already wrote it.
AGENTS_MD="$PROJECT_ROOT/AGENTS.md"
if [ -e "$CLAUDE_MD" ] && [ -e "$AGENTS_MD" ] && [ "$CLAUDE_MD" -ef "$AGENTS_MD" ]; then
  agents_outcome="same_file_as_claude_md"
else
  compose_block "$BLOCK_AGENTS" vcs-shared.md
  agents_outcome=$(install_managed_block "$AGENTS_MD" "$BLOCK_AGENTS")
fi
echo "agents_md=$agents_outcome"
# Codex reads AGENTS.override.md INSTEAD of AGENTS.md, so our block is invisible there.
[ -e "$PROJECT_ROOT/AGENTS.override.md" ] && echo "agents_md_shadowed=AGENTS.override.md"
echo "codex_hooks=$codex_outcome"
echo "agy_hooks=$agy_outcome"
[ -z "$harness_ignored" ] || echo "harness_dirs_ignored=$harness_ignored"
if [ -e "$PROJECT_ROOT/.jj" ] && [ ! -e "$PROJECT_ROOT/.git" ]; then
  echo "non_colocated=true"
fi

# --- 6. smoke: prove the copied handlers actually run ---
#
# The suites cover this INSTALLER thoroughly and covered the INSTALLED RESULT
# not at all — the gap #88 lived in for a month, where a handler was copied,
# registered, announced, and dead. An installer that reports success without
# once executing what it installed is reporting that the copy succeeded, which
# is not what the user asked.
#
# Deliberately NOT fatal: the files are already written and correctly
# registered, and a failing smoke does not make them less written. It is a
# summary key like every other, and the command prose relays it — exiting
# non-zero here would collide with the contract that non-zero means NOTHING was
# written (invalid JSON, excluded .gitignore).
smoke_fail=""
for s in $MANAGED_SCRIPTS; do
  if ! bash -n "$DST/$s" 2>/dev/null; then smoke_fail="syntax error in $s"; break; fi
  if [ ! -x "$DST/$s" ]; then smoke_fail="$s is not executable"; break; fi
done

# Only jj-session-start.sh is actually EXECUTED. It reads nothing from stdin and
# mutates nothing, so running it is free. The workspace pair mutates
# workspaces — for those, syntax and the exec bit is as far as a smoke test can
# honestly go.
if [ -z "$smoke_fail" ]; then
  smoke_out=$( (cd "$PROJECT_ROOT" && bash "$DST/jj-session-start.sh" </dev/null) 2>/dev/null ) \
    || smoke_fail="jj-session-start.sh exited non-zero"
  # Empty is legitimate: the handler exits silently outside a jj repo. Non-empty
  # must parse — a briefing that is not valid JSON is dropped whole, and the
  # session starts with no context at all rather than with a visible error.
  if [ -z "$smoke_fail" ] && [ -n "$smoke_out" ]; then
    printf '%s' "$smoke_out" | jq -e . >/dev/null 2>&1 \
      || smoke_fail="jj-session-start.sh emitted invalid JSON"
  fi
fi

# Codex and agy: run the INSTALLED hook commands the way each harness would
# (sh -c, payload on stdin, the harness's own cwd) and check the verdicts. Files
# written and registered prove nothing if the wrapper cannot find or run its
# guard (#191). Tracked mode only, and only after the Claude checks passed (the
# first failure is the one reported). Writes nothing: payloads go in on a pipe.
if [ -z "$smoke_fail" ] && [ "$MODE" = "tracked" ]; then
  if [ -e "$PROJECT_ROOT/.jj" ]; then sm_jj=yes; else sm_jj=no; fi
  sm_run() { # <start-dir> <command> <payload>: sets SM_OUT, SM_RC
    SM_RC=0
    SM_OUT=$( (cd "$1" && printf '%s' "$3" | sh -c "$2") 2>/dev/null ) || SM_RC=$?
  }
  sm_cx_payload() {
    jq -cn --arg c "$1" --arg d "$PROJECT_ROOT" \
      '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}'
  }
  sm_agy_payload() {
    jq -cn --arg c "$1" --arg d "$PROJECT_ROOT" \
      '{toolCall:{name:"run_command",args:{CommandLine:$c}},cwd:$d}'
  }

  # Codex: select the strict handler by content, never by array position.
  cx_cmd=$(jq -r '[.hooks.PreToolUse[]?.hooks[]?
      | select((.command // "") | contains(".codex/hooks/codex-guard.sh"))
      | select(.onFailure == "block")][0].command // empty' \
      "$PROJECT_ROOT/.codex/hooks.json" 2>/dev/null) || cx_cmd=""
  if [ -z "$cx_cmd" ]; then
    smoke_fail="codex: no strict handler for codex-guard.sh in .codex/hooks.json"
  else
    for cx_dir in "" ".codex/hooks"; do
      cx_from="${cx_dir:-the project root}"
      sm_run "$PROJECT_ROOT${cx_dir:+/$cx_dir}" "$cx_cmd" "$(sm_cx_payload "git status")"
      if [ "$sm_jj" = yes ]; then
        if ! printf '%s' "$SM_OUT" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
          smoke_fail="codex: git status not denied from $cx_from (exit $SM_RC)"; break
        fi
        sm_run "$PROJECT_ROOT${cx_dir:+/$cx_dir}" "$cx_cmd" "$(sm_cx_payload "jj log")"
        if [ "$SM_RC" -ne 0 ] || [ -n "$SM_OUT" ]; then
          smoke_fail="codex: jj log not allowed from $cx_from (exit $SM_RC)"; break
        fi
      elif [ "$SM_RC" -ne 0 ] || [ -n "$SM_OUT" ]; then
        smoke_fail="codex: git status blocked outside a jj checkout, from $cx_from (exit $SM_RC)"; break
      fi
    done
  fi

  # agy: the wrapper runs from the directory holding hooks.json (.agents/).
  # Silence means no objection; "allow" is never acceptable (it auto-approves).
  if [ -z "$smoke_fail" ]; then
    agy_cmd=$(jq -r '[."jj-project-setup".PreToolUse[]?.hooks[]?.command][0] // empty' \
      "$PROJECT_ROOT/.agents/hooks.json" 2>/dev/null) || agy_cmd=""
    if [ -z "$agy_cmd" ]; then
      smoke_fail="agy: no jj-project-setup command in .agents/hooks.json"
    else
      sm_run "$PROJECT_ROOT/.agents" "$agy_cmd" "$(sm_agy_payload "git status")"
      if [ "$sm_jj" = yes ]; then
        if ! printf '%s' "$SM_OUT" | jq -e '.decision == "deny"' >/dev/null 2>&1; then
          smoke_fail="agy: git status not denied from .agents (exit $SM_RC)"
        else
          sm_run "$PROJECT_ROOT/.agents" "$agy_cmd" "$(sm_agy_payload "jj log")"
          if [ "$SM_RC" -ne 0 ] || [ -n "$SM_OUT" ]; then
            smoke_fail="agy: jj log not allowed from .agents (exit $SM_RC)"
          fi
        fi
      elif [ "$SM_RC" -ne 0 ] || [ -n "$SM_OUT" ]; then
        smoke_fail="agy: git status blocked outside a jj checkout, from .agents (exit $SM_RC)"
      fi
    fi
  fi
fi

if [ -n "$smoke_fail" ]; then
  echo "smoke=fail:$smoke_fail"
else
  echo "smoke=pass"
fi

echo "restart_required=true"
