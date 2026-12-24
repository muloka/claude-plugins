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

# make_fixture <name> <jj|plain> [codex|agy]: echoes a project dir whose path
# contains a space (Review Focus 1), with the guard scripts installed under
# .codex/hooks (default) or .agents/hooks (agy).
make_fixture() {
  local p="$TMP/$1/proj with space" h=.codex adapter=codex-guard.sh
  if [ "${3:-codex}" = agy ]; then h=.agents; adapter=agy-guard.sh; fi
  mkdir -p "$p/$h/hooks" "$p/sub/dir"
  [ "$2" = jj ] && mkdir -p "$p/.jj"
  cp "$SCRIPTS/block-raw-git.sh" "$SCRIPTS/check-jj-flags.sh" \
     "$SCRIPTS/$adapter" "$p/$h/hooks/"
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

# an emptied or conflicted tracked guard copy must not open the wall (strict
# blocks inside jj; advisory and plain git never block)
# conflict_at <file> <line>: insert a jj-style conflict hunk after that line.
conflict_at() {
  awk -v n="$2" '{ print } NR == n { print "<<<<<<< Conflict 1 of 1"; print "%%%%%%% Changes from base to side #1"; print "+++++++ Contents of side #2"; print ">>>>>>> Conflict 1 of 1 ends" }' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}
EZ="$(make_fixture emptyg jj)"
: > "$EZ/.codex/hooks/block-raw-git.sh"
run_cx "$CX_STRICT" "$EZ" "$(codex_payload "git status" "$EZ")"
[ "$RC" -eq 2 ] && [ -n "$ERR" ] && [ -z "$OUT" ]; check "codex strict: zero-byte guard -> rc 2 + stderr" $?
CF="$(make_fixture conflictg jj)"
conflict_at "$CF/.codex/hooks/block-raw-git.sh" 100
run_cx "$CX_STRICT" "$CF" "$(codex_payload "git status" "$CF")"
[ "$RC" -eq 2 ] && [ -n "$ERR" ] && [ -z "$OUT" ]; check "codex strict: conflicted guard -> rc 2 + stderr" $?
case "$ERR" in *"re-run /project-setup"*) r=0 ;; *) r=1 ;; esac
check "codex strict: conflicted-guard stderr names re-run /project-setup" $r
CW="$(make_fixture conflictw jj)"
conflict_at "$CW/.codex/hooks/codex-guard.sh" "$(grep -n 'unusable "\$0"' "$CW/.codex/hooks/codex-guard.sh" | head -1 | cut -d: -f1)"
run_cx "$CX_STRICT" "$CW" "$(codex_payload "git status" "$CW")"
[ "$RC" -eq 2 ] && [ -z "$OUT" ]; check "codex strict: conflicted wrapper itself -> rc 2" $?
CA="$(make_fixture conflictadv jj)"
conflict_at "$CA/.codex/hooks/check-jj-flags.sh" 20
run_cx "$CX_ADV" "$CA" "$(codex_payload "jj log" "$CA")"
[ "$RC" -eq 0 ] && [ -z "$OUT" ]; check "codex advisory: conflicted guard -> rc 0, silent" $?
EP="$(make_fixture emptyplain plain)"
: > "$EP/.codex/hooks/block-raw-git.sh"
run_cx "$CX_STRICT" "$EP" "$(codex_payload "git status" "$EP")"
[ "$RC" -eq 0 ] && [ -z "$OUT" ]; check "codex: plain git, zero-byte guard -> rc 0, silent" $?

# a zero-byte installed codex-guard.sh: the strict locator must not exec it
ZW="$(make_fixture emptywrap jj)"
: > "$ZW/.codex/hooks/codex-guard.sh"
run_cx "$CX_STRICT" "$ZW" "$(codex_payload "git status" "$ZW")"
[ "$RC" -eq 2 ] && [ -n "$ERR" ]; check "codex strict: zero-byte codex-guard.sh -> rc 2" $?
ZP="$(make_fixture emptywrapplain plain)"
: > "$ZP/.codex/hooks/codex-guard.sh"
run_cx "$CX_STRICT" "$ZP" "$(codex_payload "git status" "$ZP")"
[ "$RC" -eq 0 ] && [ -z "$OUT" ]; check "codex: plain git, zero-byte codex-guard.sh -> rc 0, silent" $?

# --- Antigravity ----------------------------------------------------------
echo "# antigravity"
AGY_TPL="$TEMPLATES/agy-hooks.json"
jq empty "$AGY_TPL" 2>/dev/null; check "agy-hooks.json is valid JSON" $?
[ "$(jq -r '."jj-project-setup".PreToolUse[0].matcher' "$AGY_TPL" 2>/dev/null)" = run_command ]; check "agy: matcher is run_command" $?
[ "$(jq -r '."jj-project-setup".PreToolUse[0].hooks[0].timeout' "$AGY_TPL" 2>/dev/null)" = 30 ]; check "agy: timeout 30" $?
AGY_CMD="$(jq -r '."jj-project-setup".PreToolUse[0].hooks[0].command' "$AGY_TPL" 2>/dev/null)"

# agy_payload <cmd> <cwd> [workspacePath]
agy_payload() {
  jq -nc --arg cmd "$1" --arg cwd "$2" --arg ws "${3-$2}" \
    '{conversationId:"c",hookEventName:"PreToolUse",cwd:$cwd,workspacePaths:[$ws],modelName:"m",stepIdx:1,toolCall:{id:"t",name:"run_command",args:{CommandLine:$cmd,WaitMsBeforeAsync:0}}}'
}

# Ruling 2: agy treats "allow" as auto-approve, so no stdout may ever carry it.
# Parse-based (the check-jj-flags reason legitimately says --allow-new).
ALLOW_BAD=0
run_agy() { # <project-dir> <stdin> [PATH]: as agy runs it, cwd = .agents
  local p="$1" stdin="$2" path="${3:-$PATH}"
  OUT="$(cd "$p/.agents" && printf '%s' "$stdin" | env PATH="$path" /bin/sh -c "$AGY_CMD" 2>"$TMP/err")"
  RC=$?
  ERR="$(cat "$TMP/err")"
  if [ -n "$OUT" ]; then
    printf '%s' "$OUT" | jq -e '.decision != "allow"' >/dev/null 2>&1 || ALLOW_BAD=1
    case "$OUT" in *'"decision":"allow"'*) ALLOW_BAD=1 ;; esac
  fi
}
# agy_deny <reason-predicate>: deny JSON whose .reason satisfies the jq
# predicate, so each assertion names the layer that spoke (git wall / adapter /
# wrapper fallback) and one layer cannot masquerade as another.
agy_deny() { [ "$RC" -eq 0 ] && printf '%s' "$OUT" | jq -e ".decision == \"deny\" and (.reason | length > 0) and (.reason | $1)" >/dev/null 2>&1; }
GITWALL='startswith("BLOCKED: Raw git") and contains("\u2014")'
ADAPTER='startswith("jj guard:")'
WRAPPER='startswith("jj guard failed (exit")'
agy_silent() { [ "$RC" -eq 0 ] && [ -z "$OUT" ]; }

AJ="$(make_fixture agyjj jj agy)"
run_agy "$AJ" "$(agy_payload "jj log" "$AJ")"; agy_silent; check "agy: jj log is silent" $?
run_agy "$AJ" "$(agy_payload "jj git push --bookmark x" "$AJ")"; agy_silent; check "agy: jj git push is silent" $?
run_agy "$AJ" "$(agy_payload "git status" "$AJ")"; agy_deny "$GITWALL"; check "agy: git status denied, valid JSON (path with space, em dash)" $?
run_agy "$AJ" "$(agy_payload $'jj log\ngit status' "$AJ")"; agy_deny "$GITWALL"; check "agy: git on line 2 denied" $?
run_agy "$AJ" "$(agy_payload $'jj describe -m "$(cat <<\'EOF\'\nfix: hook parsing\n\ngit push was failing because the hook matched the body.\nEOF\n)"' "$AJ")"
agy_silent; check "agy: git in a heredoc body is not denied" $?

# payload cwd: absolute subdir, ".", "" and a non-jj workspacePath must not open the wall
run_agy "$AJ" "$(agy_payload "git status" "$AJ/sub/dir")"; agy_deny "$GITWALL"; check "agy: absolute subdir cwd denied" $?
run_agy "$AJ" "$(agy_payload "git status" ".")"; agy_deny "$GITWALL"; check "agy: cwd '.' denied" $?
run_agy "$AJ" "$(agy_payload "git status" "")"; agy_deny "$GITWALL"; check "agy: empty cwd denied" $?
run_agy "$AJ" "$(agy_payload "git status" "" "/tmp")"; agy_deny "$GITWALL"; check "agy: empty cwd + non-jj workspacePaths denied" $?
run_agy "$AJ" "$(agy_payload "git status" "/no/such/dir")"; agy_deny "$GITWALL"; check "agy: nonexistent cwd denied" $?

# error paths inside a jj checkout: deny, never fail open
run_agy "$AJ" '{not json'; agy_deny "$ADAPTER"; check "agy: malformed stdin -> deny" $?
run_agy "$AJ" '{"cwd":"","toolCall":{"args":{}}}'; agy_deny "$ADAPTER"; check "agy: CommandLine absent -> deny" $?
run_agy "$AJ" '{"cwd":"","toolCall":{"args":{"CommandLine":42}}}'; agy_deny "$ADAPTER"; check "agy: CommandLine 42 -> deny" $?
run_agy "$AJ" "$(agy_payload "git status" "$AJ")" "$NOJQ"; agy_deny "$ADAPTER"; check "agy: no jq -> deny JSON" $?

CR="$(make_fixture agycrash jj agy)"
printf '#!/usr/bin/env bash\nexit 7\n' > "$CR/.agents/hooks/block-raw-git.sh"
run_agy "$CR" "$(agy_payload "jj log" "$CR")"; agy_deny "$ADAPTER"; check "agy: block-raw-git exit 7 -> deny" $?
printf '#!/usr/bin/env bash\necho garbage\n' > "$CR/.agents/hooks/block-raw-git.sh"
run_agy "$CR" "$(agy_payload "jj log" "$CR")"; agy_deny "$ADAPTER"; check "agy: block-raw-git garbage -> deny" $?

# wrapper failures: the adapter itself is missing or broken
W="$(make_fixture agywrap jj agy)"
rm "$W/.agents/hooks/agy-guard.sh"
run_agy "$W" "$(agy_payload "jj log" "$W")"; agy_deny "$WRAPPER"; check "agy wrapper: adapter removed -> deny" $?
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/.agents/hooks/agy-guard.sh"
run_agy "$W" "$(agy_payload "jj log" "$W")"; agy_deny "$WRAPPER"; check "agy wrapper: adapter silent exit 0 -> deny" $?
printf '#!/usr/bin/env bash\necho hello\n' > "$W/.agents/hooks/agy-guard.sh"
run_agy "$W" "$(agy_payload "jj log" "$W")"; agy_deny "$WRAPPER"; check "agy wrapper: adapter prints hello -> deny" $?

# no .jj anywhere above the wrapper's cwd: a broken adapter must not block a
# plain-git checkout that merely carries the tracked hooks.json (Ruling 5)
PW="$(make_fixture agywrapplain plain agy)"
rm "$PW/.agents/hooks/agy-guard.sh"
run_agy "$PW" "$(agy_payload "git status" "$PW")"; agy_silent; check "agy wrapper: plain git, adapter removed -> silent" $?
printf '#!/usr/bin/env bash\necho hello\n' > "$PW/.agents/hooks/agy-guard.sh"
run_agy "$PW" "$(agy_payload "git status" "$PW")"; agy_silent; check "agy wrapper: plain git, adapter prints hello -> silent" $?

# an emptied or conflicted tracked guard copy denies inside jj (adapter
# speaks); a conflicted advisory guard is skipped; plain git is untouched
AZ="$(make_fixture agyempty jj agy)"
: > "$AZ/.agents/hooks/block-raw-git.sh"
run_agy "$AZ" "$(agy_payload "jj log" "$AZ")"; agy_deny "$ADAPTER"; check "agy: zero-byte block-raw-git -> deny" $?
AC="$(make_fixture agyconf jj agy)"
conflict_at "$AC/.agents/hooks/block-raw-git.sh" 100
run_agy "$AC" "$(agy_payload "jj log" "$AC")"; agy_deny "$ADAPTER"; check "agy: conflicted block-raw-git -> deny" $?
case "$OUT" in *"re-run /project-setup"*) r=0 ;; *) r=1 ;; esac
check "agy: conflicted-guard reason names re-run /project-setup" $r
AS="$(make_fixture agyconfself jj agy)"
conflict_at "$AS/.agents/hooks/agy-guard.sh" "$(( $(grep -n 'unusable "\$0"' "$AS/.agents/hooks/agy-guard.sh" | head -1 | cut -d: -f1) + 2 ))"
run_agy "$AS" "$(agy_payload "jj log" "$AS")"; agy_deny "$ADAPTER"; check "agy: conflicted adapter itself -> deny (self-check)" $?
AF="$(make_fixture agyconfadv jj agy)"
conflict_at "$AF/.agents/hooks/check-jj-flags.sh" 20
run_agy "$AF" "$(agy_payload "git status" "$AF")"; agy_deny "$GITWALL"; check "agy: conflicted check-jj-flags, git status still git-walled" $?
run_agy "$AF" "$(agy_payload "jj log" "$AF")"; agy_silent; check "agy: conflicted check-jj-flags, jj log silent" $?
AE="$(make_fixture agyemptyplain plain agy)"
: > "$AE/.agents/hooks/block-raw-git.sh"
run_agy "$AE" "$(agy_payload "git status" "$AE")"; agy_silent; check "agy: plain git, zero-byte guard -> silent" $?
AM="$(make_fixture agymissing jj agy)"
rm "$AM/.agents/hooks/block-raw-git.sh"
run_agy "$AM" "$(agy_payload "jj log" "$AM")"; agy_deny "$ADAPTER"; check "agy: block-raw-git.sh missing -> deny" $?

# advisory guard failure never blocks
AD="$(make_fixture agyadv jj agy)"
printf '#!/usr/bin/env bash\nexit 7\n' > "$AD/.agents/hooks/check-jj-flags.sh"
run_agy "$AD" "$(agy_payload "jj log" "$AD")"; agy_silent; check "agy: check-jj-flags exit 7 -> still silent" $?

# plain git project: pass through
AP="$(make_fixture agyplain plain agy)"
run_agy "$AP" "$(agy_payload "git status" "$AP")"; agy_silent; check "agy: plain-git project passes git status" $?

# check-jj-flags is wired through agy
if command -v jj >/dev/null 2>&1; then
  run_agy "$AJ" "$(agy_payload "jj git push --allow-new" "$AJ")"; agy_deny 'contains("--allow-new")'; check "agy: removed flag --allow-new denied" $?
else
  echo "  SKIP: jj not installed"
fi

[ "$ALLOW_BAD" -eq 0 ]; check "agy: no stdout ever carried decision allow" $?

echo
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
