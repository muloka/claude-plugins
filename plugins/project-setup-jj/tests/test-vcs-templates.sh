#!/usr/bin/env bash
# Pins the instruction fragments the installer composes into the managed block:
# vcs-shared.md (every harness) and vcs-claude.md (Claude only). The shared
# fragment must stay small and free of Claude-only strings, because Codex and
# Antigravity read it too. bash 3.2-safe.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
PR="$ROOT/plugins/project-setup-jj"
SHARED="$PR/templates/vcs-shared.md"
CLAUDE="$PR/templates/vcs-claude.md"
INSTALL="$PR/scripts/project-setup-install.sh"

pass=0; fail=0
ok()  { echo "  PASS: $1"; pass=$((pass+1)); }
bad() { echo "  FAIL: $1 — $2"; fail=$((fail+1)); }
md5hash() { if command -v md5 >/dev/null 2>&1; then md5 -q; else md5sum; fi | cut -c1-8; }

[ -f "$SHARED" ] && ok "vcs-shared.md exists" || bad "vcs-shared.md exists" "missing"
[ -f "$CLAUDE" ] && ok "vcs-claude.md exists" || bad "vcs-claude.md exists" "missing"

size=$(wc -c < "$SHARED" 2>/dev/null | tr -d ' ')
[ -n "$size" ] && [ "$size" -gt 0 ] && [ "$size" -le 2048 ] \
  && ok "vcs-shared.md <= 2048 bytes ($size)" || bad "vcs-shared.md size" "got '$size'"

for s in '~/.claude' '/finish' 'uperpowers' 'jjctx' 'installed_plugins'; do
  if [ -f "$SHARED" ] && ! grep -qF -- "$s" "$SHARED"; then ok "vcs-shared.md omits '$s'"
  else bad "vcs-shared.md omits '$s'" "found or missing file"; fi
done
for s in 'jj git' 'gh' 'change ID' 'jj new trunk()' '--ignore-working-copy' '-m'; do
  grep -qF -- "$s" "$SHARED" 2>/dev/null && ok "vcs-shared.md has '$s'" || bad "vcs-shared.md has '$s'" "absent"
done

grep -qF '### Superpowers overrides' "$CLAUDE" 2>/dev/null \
  && ok "vcs-claude.md has Superpowers overrides" || bad "vcs-claude.md heading" "absent"
fences=$(grep -c '^```bash$' "$CLAUDE" 2>/dev/null)
[ "$fences" = "1" ] && ok "vcs-claude.md has exactly one bash fence" || bad "bash fence count" "got $fences"

# compose_block would glue the end marker onto a fragment's last line without a trailing newline.
for f in "$PR"/templates/*.md; do
  last=$(tail -c1 "$f" | od -An -c | tr -d ' ')
  prev=$(tail -c2 "$f" | head -c1 | od -An -c | tr -d ' ')
  [ "$last" = '\n' ] && [ "$prev" != '\n' ] \
    && ok "$(basename "$f") ends in exactly one newline" || bad "$(basename "$f") trailing newline" "last='$last' prev='$prev'"
done

# Installer output: marker hash == md5 of the lines strictly between markers.
P="$(mktemp -d)"; trap 'rm -rf "$P"' EXIT
OUT=$(bash "$INSTALL" --local "$PR" "$P" 2>&1)
if [ -f "$P/CLAUDE.md" ]; then
  rec=$(head -1 "$P/CLAUDE.md" | grep -o 'hash:[0-9a-f]*' | sed 's/hash://')
  act=$(sed '1d;$d' "$P/CLAUDE.md" | md5hash)
  [ -n "$rec" ] && [ "$rec" = "$act" ] \
    && ok "installed CLAUDE.md marker hash matches its body" \
    || bad "installed marker hash" "recorded '$rec' vs body '$act'"
else
  bad "installed marker hash" "no CLAUDE.md written: $OUT"
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
