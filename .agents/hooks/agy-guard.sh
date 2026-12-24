#!/usr/bin/env bash
# Antigravity (agy) PreToolUse adapter: agy-guard.sh < payload
#
# agy's payload is not Claude's (toolCall.args.CommandLine, camelCase fields) and
# its reply contract is different: a deny is exit 0 + {"decision":"deny",...} on
# stdout. block-raw-git.sh and check-jj-flags.sh speak Claude, so this adapter
# translates in and out and reuses them untouched.
#
# stdout is EXACTLY `ok` (no objection) or one compact deny line. Never
# {"decision":"allow"}: in agy, allow means auto-approve, which would bypass
# agy's own confirmation prompt. The hook template's wrapper turns `ok` into
# empty stdout, which is the only thing agy should ever see for "no objection".
#
# agy workspace hooks fail OPEN (non-zero exit, bad JSON, timeout all pass the
# call), so this script always exits 0 and every failure INSIDE a jj checkout
# becomes a deny; OUTSIDE one it passes through (#45). check-jj-flags.sh is
# advisory: its own failure is ignored.
#
# bash 3.2-safe, no `set -e` (each failure path is a decision, not an accident).

# deny <reason>: ASCII-only reasons for the jq-less path so the printf JSON is
# valid without escaping. Exit 0 always.
deny_plain() {
  printf '{"decision":"deny","reason":"%s"}\n' "$1"
  exit 0
}
# deny_reason <reason>: any text; jq does the escaping (em dash survives as UTF-8).
deny_reason() {
  jq -cn --arg r "$1" '{decision:"deny",reason:$r}' 2>/dev/null || deny_plain "jj guard could not format its own deny - re-run /project-setup"
  exit 0
}

input=$(cat)

# jj-checkout test: plain `.jj` walk from $PWD (agy runs hooks with cwd = .agents/).
# Needs no jj and no jq. Stops at a dirname fixed point, so it cannot loop.
root=""
dir="$PWD"
while :; do
  if [ -d "$dir/.jj" ]; then
    root="$dir"
    break
  fi
  next=$(dirname "$dir")
  [ "$next" = "$dir" ] && break
  dir="$next"
done
if [ -z "$root" ]; then
  echo ok
  exit 0
fi

# Inside a jj checkout from here on: anything we cannot evaluate is a deny.
command -v jq >/dev/null 2>&1 || deny_plain "jj guard: jq not found, cannot evaluate the command - install jq or run /project-setup"

if ! printf '%s' "$input" | jq -e '.toolCall.args.CommandLine | type == "string"' >/dev/null 2>&1; then
  deny_reason "jj guard: payload is not JSON with a string toolCall.args.CommandLine, cannot evaluate the command"
fi

# block-raw-git.sh gates on the payload's .cwd. agy may send "" or a relative
# path, which would find no .jj and silently open the wall, so use the payload
# cwd only when it is an absolute existing directory, else the jj root we just
# found. workspacePaths is never read: it is agent-controlled input and need not
# be the checkout.
pcwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null)
case "$pcwd" in
  /*) [ -d "$pcwd" ] || pcwd="$root" ;;
  *) pcwd="$root" ;;
esac
claude_payload=$(printf '%s' "$input" | jq -c --arg cwd "$pcwd" '{cwd:$cwd,tool_input:{command:.toolCall.args.CommandLine}}' 2>/dev/null)
[ -n "$claude_payload" ] || deny_reason "jj guard: could not translate the payload"

guards="$(cd "$(dirname "$0")" && pwd)"

# An emptied or conflict-marked tracked copy can parse as a no-op and silently
# allow, so inside jj it is a deny (advisory check-jj-flags.sh: skipped).
unusable() { [ ! -s "$1" ] || grep -qE '^(<{7,}|>{7,})( |$)' "$1"; }
if unusable "$0"; then
  deny_reason "jj guard: agy-guard.sh is empty or has conflict markers - re-run /project-setup"
fi

# Strict guard: must exit 0 and print nothing or a Claude-shaped deny.
if [ ! -f "$guards/block-raw-git.sh" ]; then
  deny_reason "jj guard: block-raw-git.sh not found next to agy-guard.sh - re-run /project-setup"
fi
if unusable "$guards/block-raw-git.sh"; then
  deny_reason "jj guard: block-raw-git.sh is empty or has conflict markers - re-run /project-setup"
fi
out=$(printf '%s' "$claude_payload" | bash "$guards/block-raw-git.sh" 2>/dev/null)
rc=$?
[ "$rc" -eq 0 ] || deny_reason "jj guard: block-raw-git.sh exited $rc - re-run /project-setup"
if [ -n "$out" ]; then
  reason=$(printf '%s' "$out" | jq -er 'select(.hookSpecificOutput.permissionDecision == "deny") | .hookSpecificOutput.permissionDecisionReason | select(type == "string" and length > 0)' 2>/dev/null)
  [ -n "$reason" ] || deny_reason "jj guard: block-raw-git.sh produced unreadable output - re-run /project-setup"
  deny_reason "$reason"
fi

# Advisory guard: only a clean, parseable deny counts; everything else is ignored.
if [ -f "$guards/check-jj-flags.sh" ] && ! unusable "$guards/check-jj-flags.sh"; then
  out=$(printf '%s' "$claude_payload" | bash "$guards/check-jj-flags.sh" 2>/dev/null)
  if [ $? -eq 0 ] && [ -n "$out" ]; then
    reason=$(printf '%s' "$out" | jq -er 'select(.hookSpecificOutput.permissionDecision == "deny") | .hookSpecificOutput.permissionDecisionReason | select(type == "string" and length > 0)' 2>/dev/null)
    [ -z "$reason" ] || deny_reason "$reason"
  fi
fi

echo ok
exit 0
