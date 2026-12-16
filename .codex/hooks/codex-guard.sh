#!/usr/bin/env bash
# Codex PreToolUse wrapper: codex-guard.sh [--advisory] <guard-basename>
#
# Codex runs hook commands with the session cwd and no project-dir variable,
# and its payload matches Claude's, so block-raw-git.sh and check-jj-flags.sh
# can be reused as-is. What they cannot do is fail closed: block-raw-git.sh
# prints nothing (a silent allow) when jq is missing, stdin is not JSON, or the
# command is absent. On Claude that is a tolerable corner; on Codex it would
# turn a broken environment into an open wall. This wrapper closes the gap.
#
# The rule is the same everywhere: INSIDE a jj checkout, a wall that cannot
# evaluate a command must BLOCK (exit 2 + stderr reason, which Codex treats as
# a deny). OUTSIDE one it passes through, because blocking git in a plain-git
# project is collateral damage (#45). --advisory is for check-jj-flags.sh,
# whose job is a hint: its own failure must never block anything.
#
# The jj-checkout test is a plain `.jj` walk from $PWD (the session cwd), not
# a jj call, so it works with no jj and no jq. bash 3.2-safe, no `set -e`
# (every failure path here is a decision, not an accident).

advisory=false
if [ "$1" = "--advisory" ]; then
  advisory=true
  shift
fi
guard_name="$1"

# Always drain stdin once, so the guard can be fed the same bytes.
input=$(cat)

# Walk up from $PWD looking for .jj. Stops at a dirname fixed point, which
# checks "/" too and cannot loop on an empty or relative $PWD.
in_jj=false
dir="$PWD"
while :; do
  if [ -d "$dir/.jj" ]; then
    in_jj=true
    break
  fi
  next=$(dirname "$dir")
  [ "$next" = "$dir" ] && break
  dir="$next"
done
[ "$in_jj" = true ] || exit 0

# fail <reason>: advisory stays silent and allows; strict blocks.
fail() {
  [ "$advisory" = true ] && exit 0
  echo "jj guard: $1" >&2
  exit 2
}

# The tracked guard copies are mergeable, and jj materialises a conflict as
# markers in the file; an emptied or conflicted copy can parse as a no-op and
# silently allow. Treat either as a failure (strict blocks, advisory allows).
unusable() { [ ! -s "$1" ] || grep -qE '^(<{7,}|>{7,})( |$)' "$1"; }
unusable "$0" && fail "codex-guard.sh is empty or has conflict markers - re-run /project-setup"

[ -n "$guard_name" ] || fail "no guard script named"

command -v jq >/dev/null 2>&1 || fail "jq not found, cannot evaluate the command"

# `-e` makes a non-string (or missing) command a non-zero exit; invalid JSON
# fails jq itself. Either way the command could not be read, so strict blocks.
if ! printf '%s' "$input" | jq -e '.tool_input.command | type == "string"' >/dev/null 2>&1; then
  fail "stdin is not JSON with a string tool_input.command"
fi

guard="$(cd "$(dirname "$0")" && pwd)/$guard_name"
[ -f "$guard" ] || fail "$guard_name not found next to codex-guard.sh"
if unusable "$guard"; then
  fail "$guard_name is empty or has conflict markers - re-run /project-setup"
fi

# block-raw-git.sh gates on the payload's .cwd, but this wrapper gated on $PWD
# above. If the two disagree the wall silently opens: a relative cwd ("x", ".")
# resolves against the guard's own $PWD at best and nowhere useful at worst, and
# a nonexistent one finds no .jj at all. So hand the guard a payload whose .cwd
# is the original only when it is an absolute path to an existing directory,
# else $PWD (the session cwd, which we just proved is inside a jj checkout).
pcwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null)
case "$pcwd" in
  /*) [ -d "$pcwd" ] || pcwd="$PWD" ;;
  *) pcwd="$PWD" ;;
esac
input=$(printf '%s' "$input" | jq -c --arg cwd "$pcwd" '.cwd = $cwd') || fail "could not normalise payload cwd"

# Guard stderr flows through for strict (it is the deny reason Codex shows);
# advisory discards it.
if [ "$advisory" = true ]; then
  out=$(printf '%s' "$input" | bash "$guard" 2>/dev/null)
else
  out=$(printf '%s' "$input" | bash "$guard")
fi
rc=$?
[ "$rc" -eq 0 ] || fail "$guard_name exited $rc"
[ -z "$out" ] || printf '%s\n' "$out"
exit 0
