#!/usr/bin/env bash
# Cross-harness raw-git wall (#191): Claude reference row, Codex wrapper.
# An Antigravity section is appended below by a later task; the fixture
# builder, payload builders, restricted-PATH helper and run_* helpers here are
# shared on purpose. Never executes git: commands are payload strings only.
#
# Principle under test: inside a jj checkout a wall that cannot evaluate a
# command BLOCKS; outside one it passes through.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS="$PLUGIN/scripts"
TEMPLATES="$PLUGIN/templates"

pass=0
fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; }

# check <name> <condition-result: 0|1>
check() { if [ "$2" -eq 0 ]; then ok "$1"; else bad "$1"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# --- shared helpers (Task 5 extends below) -------------------------------

# make_fixture <name> <jj|plain>: echoes a project dir whose path contains a
# space (Review Focus 1), with the guard scripts installed under .codex/hooks.
make_fixture() {
  local p="$TMP/$1/proj with space"
  mkdir -p "$p/.codex/hooks" "$p/sub/dir"
  [ "$2" = jj ] && mkdir -p "$p/.jj"
  cp "$SCRIPTS/block-raw-git.sh" "$SCRIPTS/check-jj-flags.sh" \
     "$SCRIPTS/codex-guard.sh" "$p/.codex/hooks/"
  echo "$p"
}

# codex_payload <cmd> <cwd>
codex_payload() {
  jq -nc --arg cmd "$1" --arg cwd "$2" \
    '{session_id:"s",turn_id:"t",transcript_path:null,cwd:$cwd,hook_event_name:"PreToolUse",model:"m",permission_mode:"default",tool_name:"Bash",tool_use_id:"u",tool_input:{command:$cmd}}'
}

# restricted_path_dir <dir> <tool...>: symlink only the named tools (absolute
# paths resolved now) so a run with PATH=<dir> lacks everything else, e.g. jq.
restricted_path_dir() {
  local d="$1" t p
  shift
  mkdir -p "$d"
  for t in "$@"; do
    p="$(command -v "$t")"
    ln -sf "$p" "$d/$t"
  done
}

# run_cx <cmd-string> <start-dir> <stdin> [PATH]: run as Codex would (sh -c,
# cwd = session dir). Sets OUT, ERR, RC.
run_cx() {
  local cmd="$1" start="$2" stdin="$3" path="${4:-$PATH}"
  OUT="$(cd "$start" && printf '%s' "$stdin" | env PATH="$path" /bin/sh -c "$cmd" 2>"$TMP/err")"
  RC=$?
  ERR="$(cat "$TMP/err")"
}

# run_claude <cmd> <cwd>: block-raw-git fed a Claude-shaped payload directly.
run_claude() {
  OUT="$(codex_payload "$1" "$2" | bash "$SCRIPTS/block-raw-git.sh" 2>"$TMP/err")"
  RC=$?
  ERR="$(cat "$TMP/err")"
}

is_deny() { printf '%s' "$OUT" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; }

CX_STRICT="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$TEMPLATES/codex-hooks.json" 2>/dev/null)"
CX_ADV="$(jq -r '.hooks.PreToolUse[0].hooks[1].command' "$TEMPLATES/codex-hooks.json" 2>/dev/null)"

# --- template shape -------------------------------------------------------
echo "# template"
jq empty "$TEMPLATES/codex-hooks.json" 2>/dev/null; check "codex-hooks.json is valid JSON" $?
[ "$(jq -r '.hooks.PreToolUse | length' "$TEMPLATES/codex-hooks.json" 2>/dev/null)" = 1 ]; check "one PreToolUse group" $?
[ "$(jq -r '.hooks.PreToolUse[0].matcher' "$TEMPLATES/codex-hooks.json" 2>/dev/null)" = Bash ]; check "matcher is Bash" $?
[ "$(jq -r '.hooks.PreToolUse[0].hooks[0].onFailure' "$TEMPLATES/codex-hooks.json" 2>/dev/null)" = block ]; check "strict handler has onFailure block" $?
[ "$(jq -r '.hooks.PreToolUse[0].hooks[1].onFailure // "none"' "$TEMPLATES/codex-hooks.json" 2>/dev/null)" = none ]; check "advisory handler has no onFailure" $?
case "$CX_STRICT$CX_ADV" in *.codex/hooks/codex-guard.sh*.codex/hooks/codex-guard.sh*) r=0 ;; *) r=1 ;; esac
check "both commands carry .codex/hooks/codex-guard.sh" $r

# --- Claude reference row -------------------------------------------------
echo "# claude (reference)"
JJ="$(make_fixture jj jj)"
run_claude "git status" "$JJ"; is_deny; check "claude: git status denied" $?
run_claude "jj log" "$JJ"; [ -z "$OUT" ] && [ "$RC" -eq 0 ]; check "claude: jj log silent" $?
run_claude "jj git push --bookmark x" "$JJ"; [ -z "$OUT" ] && [ "$RC" -eq 0 ]; check "claude: jj git push silent" $?

# --- Codex ----------------------------------------------------------------
echo "# codex"
run_cx "$CX_STRICT" "$JJ" "$(codex_payload "git status" "$JJ")"
is_deny && [ "$RC" -eq 0 ]; check "codex: git status denied (path with space)" $?
run_cx "$CX_STRICT" "$JJ" "$(codex_payload "jj log" "$JJ")"
[ -z "$OUT" ] && [ "$RC" -eq 0 ]; check "codex: jj log passes" $?
run_cx "$CX_STRICT" "$JJ" "$(codex_payload "jj git push --bookmark x" "$JJ")"
[ -z "$OUT" ] && [ "$RC" -eq 0 ]; check "codex: jj git push passes" $?

SUB="$JJ/sub/dir"
run_cx "$CX_STRICT" "$SUB" "$(codex_payload "git status" "$SUB")"
is_deny && [ "$RC" -eq 0 ]; check "codex: git status denied from a subdirectory" $?

run_cx "$CX_STRICT" "$JJ" '{not json'
[ "$RC" -eq 2 ] && [ -n "$ERR" ]; check "codex: malformed stdin -> rc 2 + stderr" $?
run_cx "$CX_STRICT" "$JJ" '{"tool_input":{}}'
[ "$RC" -eq 2 ]; check "codex: missing command -> rc 2" $?
run_cx "$CX_STRICT" "$JJ" '{"cwd":"x","tool_input":{"command":42}}'
[ "$RC" -eq 2 ]; check "codex: non-string command -> rc 2" $?

NOJQ="$TMP/nojq-bin"
restricted_path_dir "$NOJQ" sh bash dirname cat grep sed tr
run_cx "$CX_STRICT" "$JJ" "$(codex_payload "git status" "$JJ")" "$NOJQ"
[ "$RC" -eq 2 ] && [ -n "$ERR" ]; check "codex: no jq inside jj checkout -> rc 2" $?

MISS="$(make_fixture missing jj)"
rm "$MISS/.codex/hooks/codex-guard.sh"
run_cx "$CX_STRICT" "$MISS" "$(codex_payload "git status" "$MISS")"
[ "$RC" -eq 2 ]; check "codex: script missing in jj checkout -> rc 2" $?
case "$ERR" in *"re-run /project-setup"*) r=0 ;; *) r=1 ;; esac
check "codex: missing-script stderr names re-run /project-setup" $r

PLAIN_MISS="$(make_fixture plainmiss plain)"
rm "$PLAIN_MISS/.codex/hooks/codex-guard.sh"
run_cx "$CX_STRICT" "$PLAIN_MISS" "$(codex_payload "git status" "$PLAIN_MISS")"
[ "$RC" -eq 0 ] && [ -z "$OUT" ]; check "codex: script missing, plain git -> pass" $?

PLAIN="$(make_fixture plain plain)"
run_cx "$CX_STRICT" "$PLAIN" "$(codex_payload "git status" "$PLAIN")"
[ "$RC" -eq 0 ] && [ -z "$OUT" ]; check "codex: plain-git project passes git status" $?
run_cx "$CX_STRICT" "$PLAIN" '{not json'
[ "$RC" -eq 0 ] && [ -z "$OUT" ]; check "codex: plain-git project ignores bad stdin" $?

# strict mode: a guard that crashes or is absent must block inside a jj checkout
CR="$(make_fixture crash jj)"
printf '#!/usr/bin/env bash\nexit 7\n' > "$CR/.codex/hooks/block-raw-git.sh"
run_cx "$CX_STRICT" "$CR" "$(codex_payload "git status" "$CR")"
[ "$RC" -eq 2 ] && [ -n "$ERR" ] && [ -z "$OUT" ]; check "codex strict: crashing guard -> rc 2 + stderr" $?
NOG="$(make_fixture noguard jj)"
rm "$NOG/.codex/hooks/block-raw-git.sh"
run_cx "$CX_STRICT" "$NOG" "$(codex_payload "git status" "$NOG")"
[ "$RC" -eq 2 ] && [ -n "$ERR" ]; check "codex strict: guard deleted, wrapper present -> rc 2" $?

# payload cwd that is relative/empty must not open the wall: block-raw-git
# gates on payload .cwd, the wrapper on $PWD
for c in "x" "" "." "/no/such/dir"; do
  run_cx "$CX_STRICT" "$SUB" "$(codex_payload "git status" "$c")"
  is_deny && [ "$RC" -eq 0 ]; check "codex: git status denied with payload cwd '$c'" $?
done
run_cx "$CX_STRICT" "$SUB" '{"tool_input":{"command":"git status"}}'
is_deny; check "codex: git status denied with no cwd key" $?

ADV="$(make_fixture adv jj)"
printf '#!/usr/bin/env bash\nexit 7\n' > "$ADV/.codex/hooks/check-jj-flags.sh"
run_cx "$CX_ADV" "$ADV" "$(codex_payload "jj log" "$ADV")"
[ "$RC" -eq 0 ] && [ -z "$OUT" ]; check "codex advisory: failing guard -> rc 0, silent" $?
run_cx "$CX_ADV" "$ADV" '{not json'
[ "$RC" -eq 0 ] && [ -z "$OUT" ]; check "codex advisory: malformed stdin -> rc 0, silent" $?

# --- Antigravity section: added by Task 5 ----------------------------------

echo
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
