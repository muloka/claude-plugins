#!/usr/bin/env bash
# Every `<plugin>:<name>` reference to a plugin in THIS repo must resolve to a
# skill, command or agent that exists.
#
# Why this exists: the project CLAUDE.md, and the template /project-setup
# installs into other repos, route work to skills by that name. A route to a
# skill that no longer exists fails silently: the model looks for it, finds
# nothing, and improvises. Retiring workspace-jj:kaisen (2026-12-15) would have
# left exactly that shape behind in both files.
#
# docs/ is excluded on purpose: specs and plans are a historical record and
# name things that have since been renamed or retired.
#
# bash 3.2 safe: no globstar, no associative arrays, no \b in grep -E.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; }

plugins=$(cd "$ROOT/plugins" && ls -d */ | tr -d / | paste -sd'|' -)

resolves() {   # $1 = plugin:name
  r_p=${1%%:*}; r_n=${1#*:}; r_d="$ROOT/plugins/$r_p"
  [ -f "$r_d/skills/$r_n/SKILL.md" ] || [ -f "$r_d/commands/$r_n.md" ] || [ -f "$r_d/agents/$r_n.md" ]
}

# The resolver must be able to say both yes and no, or an empty scan below
# proves nothing.
if resolves commit-commands-jj:finish && ! resolves commit-commands-jj:no-such-thing; then
  ok "resolver tells an existing command from a missing one"
else
  bad "resolver is broken: commit-commands-jj:finish should resolve and commit-commands-jj:no-such-thing should not"
fi

extract() { grep -oE "($plugins):[A-Za-z0-9_-]+" | sort -u; }

# ...and so must the extractor. The live scan can legitimately find nothing
# (none of these files names a plugin:skill route today), so prove on a fixture
# that it would find one, in the table-cell shape the retired route had.
fx=$(printf '| `subagent-driven-development` | `workspace-jj:kaisen` — for parallel plans |\n' | extract)
if [ "$fx" = "workspace-jj:kaisen" ] && ! resolves "$fx"; then
  ok "extractor finds a plugin:name route in a table cell, and the retired kaisen route is flagged"
else
  bad "extractor is broken: from the fixture route it found '$fx'"
fi

refs=$( { cat "$ROOT/CLAUDE.md" "$ROOT/README.md"
          find "$ROOT/plugins" \( -name '*.md' -o -name '*.template' \) -exec cat {} + ; } 2>/dev/null \
        | extract)
for ref in $refs; do
  if resolves "$ref"; then
    ok "$ref resolves"
  else
    bad "$ref names no skill, command or agent in plugins/${ref%%:*} — a route to something that does not exist"
  fi
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
test "$FAIL" -eq 0
