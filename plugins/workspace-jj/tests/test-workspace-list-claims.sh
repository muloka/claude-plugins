#!/usr/bin/env bash
# The jj behaviours workspace-list.md's prose relies on must still be true,
# checked through the command's OWN Context templates (extracted from the file,
# not copied here), so the suite and the command cannot drift apart.
#
# Why it exists: the "Stale workspaces" section waited for a root rendered as
# `<Error: Failed to resolve workspace root: ...>`. Since jj 0.46
# (`jj workspace list` "no longer omits unreachable paths") a deleted
# workspace's root renders as its plain recorded path, exit 0, no warning, so
# the command never flagged anything stale and nothing noticed. /clean_stale
# had the same blind spot (fixed alongside, in commit-commands-jj).
#
# Sandbox HOME/XDG_CONFIG_HOME under `env -i`, so the developer's own
# ~/.config/jj is never read or written (#118).
#
# bash 3.2 safe: no globstar, no associative arrays.
set -uo pipefail

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; }

if ! command -v jj >/dev/null 2>&1; then
  printf 'FAIL - jj must be installed\n0 passed, 1 failed\n'; exit 1
fi

CMD="$(cd "$(dirname "$0")/.." && pwd)/commands/workspace-list.md"
TMPROOT=$(mktemp -d)
trap 'rm -rf "$TMPROOT"' EXIT

mkdir -p "$TMPROOT/home/.config/jj" "$TMPROOT/repo"
printf '[user]\nname = "test"\nemail = "test@example.com"\n\n[ui]\npaginate = "never"\n' \
  > "$TMPROOT/home/.config/jj/config.toml"
R() { ( cd "$TMPROOT/repo" && env -i PATH="$PATH" HOME="$TMPROOT/home" \
    XDG_CONFIG_HOME="$TMPROOT/home/.config" TMPDIR="${TMPDIR:-/tmp}" TERM=dumb "$@" ); }

R jj git init . >/dev/null 2>&1
printf 'x\n' > "$TMPROOT/repo/f"
R jj describe -m seed >/dev/null 2>&1
R jj workspace add "$TMPROOT/live" --name live -r @ >/dev/null 2>&1
R jj workspace add "$TMPROOT/gone" --name gone -r @ >/dev/null 2>&1
rm -rf "$TMPROOT/gone"

# The command's `jj workspace list` Context lines, verbatim.
ctx() { grep -o '!`jj workspace list[^`]*`' "$CMD" | sed 's/^!`//; s/`$//'; }
roots_cmd=$(ctx | grep 'self.root()' | head -1)
current_cmd=$(ctx | grep 'current_working_copy' | head -1)

if [ -z "$roots_cmd" ]; then
  bad "workspace-list.md has no roots Context line (self.root()) to check"
else
  gone_line=$(R bash -c "$roots_cmd" 2>/dev/null | grep '^gone: ')
  gone_root=${gone_line#gone: }
  case "$gone_line" in
    *'<Error'*|'gone: ')
      bad "the roots line renders a deleted workspace as '$gone_line' again — the 'list cannot tell' prose is stale" ;;
    'gone: '*)
      ok "the roots line renders a deleted workspace's recorded path like a live one (jj 0.46+)" ;;
    *)
      bad "the roots line has no row for the deleted workspace: '$gone_line'" ;;
  esac
  if [ -n "$gone_root" ] && ! ls -d -- "$gone_root" >/dev/null 2>&1; then
    ok "ls -d reports the deleted workspace's recorded root as missing (the prescribed check works)"
  else
    bad "ls -d did not report the deleted workspace's root '$gone_root' as missing"
  fi
  live_root=$(R bash -c "$roots_cmd" 2>/dev/null | grep '^live: ')
  live_root=${live_root#live: }
  if [ -n "$live_root" ] && ls -d -- "$live_root" >/dev/null 2>&1; then
    ok "ls -d finds a live workspace's recorded root"
  else
    bad "ls -d could not find the live workspace's root '$live_root'"
  fi
fi

if [ -z "$current_cmd" ]; then
  bad "workspace-list.md has no current-workspace Context line — it must never suggest forgetting the session's own workspace"
elif [ "$(R bash -c "$current_cmd" 2>/dev/null)" = "default" ]; then
  ok "the current-workspace line names the workspace the command runs in"
else
  bad "the current-workspace line rendered '$(R bash -c "$current_cmd" 2>&1)', expected 'default'"
fi

if grep -q 'Failed to resolve workspace root' "$CMD"; then
  bad "workspace-list.md still waits for a 'Failed to resolve workspace root' error, which jj 0.46+ never renders"
else
  ok "workspace-list.md does not key staleness on a root error"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
test "$FAIL" -eq 0
