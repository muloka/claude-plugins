#!/usr/bin/env bash
# The jj behaviours this plugin's command prose ASSERTS must still be true.
#
# Same principle as .github/tests/test-jj-recommendations.sh, one level up:
# that suite checks the raw-git wall never recommends a command jj removed;
# this one checks the commands never *describe* behaviour jj no longer has.
# Prose rots silently — the command still reads authoritatively while telling
# the model something false, and nothing surfaces it until a user is misled.
#
# Every claim below was measured on jj 0.43.0 during #104. Two of them were
# wrong at the time of writing and are pinned so they cannot drift back
# unnoticed; the rest guard against jj changing under correct prose.
#
# bash 3.2 safe: no globstar, no associative arrays.
set -uo pipefail

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; }

if ! command -v jj >/dev/null 2>&1; then
  printf 'FAIL - jj must be installed to verify prose claims\n'
  printf '0 passed, 1 failed\n'
  exit 1
fi

TMPROOT=$(mktemp -d)
trap 'rm -rf "$TMPROOT"' EXIT

# A throwaway repo with a real file:// remote, run under a sandbox HOME so the
# developer's own ~/.config/jj is never read or written (#118).
new_repo() {
  nr_root=$(mktemp -d "$TMPROOT/r.XXXXXX")
  mkdir -p "$nr_root/home/.config/jj" "$nr_root/cwd"
  printf '[user]\nname = "test"\nemail = "test@example.com"\n\n[ui]\npaginate = "never"\neditor = "true"\n' \
    > "$nr_root/home/.config/jj/config.toml"
  printf '%s\n' "$nr_root"
}

R() { r_root="$1"; shift; ( cd "$r_root/cwd" && env -i PATH="$PATH" \
    HOME="$r_root/home" USERPROFILE="$r_root/home" \
    XDG_CONFIG_HOME="$r_root/home/.config" TMPDIR="${TMPDIR:-/tmp}" \
    TERM=dumb "$@" ); }

# --- clean_stale.md — "There is no --prune flag because there is nothing to opt
# into". No line number: the claim has already moved once (it was :25), and a
# stale pointer in a failure message costs more than it saves.
if jj git fetch --help 2>&1 | grep -q -- '--prune'; then
  bad "clean_stale.md says no --prune is needed, but jj git fetch now HAS --prune"
else
  ok "jj git fetch has no --prune flag (clean_stale.md is accurate)"
fi

# --- No command may recommend `jj git push --allow-new`; it was removed.
if jj git push --help 2>&1 | grep -q -- '--allow-new'; then
  bad "jj git push --allow-new exists again — check whether any command should mention it"
else
  ok "jj git push has no --allow-new flag"
fi
if grep -rn -- '--allow-new' "$(cd "$(dirname "$0")/.." && pwd)/commands" 2>/dev/null | grep -q .; then
  bad "a command file recommends --allow-new, which jj removed"
else
  ok "no command file recommends the removed --allow-new flag"
fi

# --- clean_stale.md steps 2 and 4 are VESTIGIAL (#132): `jj git fetch` already
# removes a local bookmark whose remote branch was deleted, so there is nothing
# left for "find stale bookmarks, then jj bookmark delete" to do. If this ever
# fails, jj changed and that prose becomes correct again — reopen #132.
root=$(new_repo)
R "$root" jj git init . >/dev/null 2>&1
printf 'origin.git/\n' > "$root/cwd/.gitignore"
R "$root" git init --bare --quiet origin.git
R "$root" jj git remote add origin "$root/cwd/origin.git" >/dev/null 2>&1
printf 'hello\n' > "$root/cwd/README.md"
R "$root" jj describe -m "Initial commit" >/dev/null 2>&1
R "$root" jj bookmark create main -r @ >/dev/null 2>&1
R "$root" jj git push --bookmark main >/dev/null 2>&1
R "$root" jj new main >/dev/null 2>&1
printf 'merged\n' > "$root/cwd/merged.txt"
R "$root" jj describe -m "Merged feature" >/dev/null 2>&1
R "$root" jj bookmark create feature-gone -r @ >/dev/null 2>&1
R "$root" jj git push --bookmark feature-gone >/dev/null 2>&1
R "$root" jj new main >/dev/null 2>&1
# Delete the branch on the remote, as a merge-and-delete upstream would.
R "$root" git --git-dir=origin.git update-ref -d refs/heads/feature-gone >/dev/null 2>&1
R "$root" jj git fetch >/dev/null 2>&1
if R "$root" jj bookmark list 2>&1 | grep -q '^feature-gone'; then
  bad "jj git fetch no longer auto-removes a stale bookmark — clean_stale.md steps 2/4 are live again (#132)"
else
  ok "jj git fetch auto-removes a stale tracked bookmark (clean_stale.md steps 2/4 remain vestigial, #132)"
fi

# --- ...and the prose must keep saying so (#132). The assertion above proves jj
# does the work; this one proves clean_stale.md has not grown the redundant step
# back. Only *executable* instructions count — the file legitimately names
# `jj bookmark delete` in prose to warn the model off it, so this looks solely
# inside fenced code blocks.
CMDS="$(cd "$(dirname "$0")/.." && pwd)/commands"
fenced() { awk '/^[[:space:]]*```/{inb=!inb; next} inb' "$1"; }
if fenced "$CMDS/clean_stale.md" | grep -q 'jj bookmark delete'; then
  bad "clean_stale.md executes 'jj bookmark delete' again — jj git fetch already removed it (#132)"
else
  ok "clean_stale.md prescribes no redundant 'jj bookmark delete' (#132)"
fi

# --- clean_stale.md step 2: staleness comes from the filesystem, not a template.
# jj 0.44 rendered `self.root()` EMPTY for a workspace whose directory was gone,
# and the command keyed on that: `if(self.root(), "live", "STALE")`. Since 0.46
# (`jj workspace list` "no longer omits unreachable paths") it renders the
# recorded path either way, exit 0, no warning — so that template read every
# deleted workspace as live and the command found nothing to clean. FsPath has
# no existence method; `ls -d` on the root is the check the prose now prescribes.
# A colocated repo (the `jj git init` default) because that is what users have,
# and it carries the Git-worktree claim below.
cs=$(new_repo)
R "$cs" jj git init . >/dev/null 2>&1
printf 'x\n' > "$cs/cwd/f"
R "$cs" jj describe -m seed >/dev/null 2>&1
R "$cs" jj workspace add "$cs/gone" --name gone -r @ >/dev/null 2>&1
cs_gitlink=no; [ -f "$cs/gone/.git" ] && cs_gitlink=yes
rm -rf "$cs/gone"
cs_roots() { R "$cs" jj workspace list --ignore-working-copy --no-pager -T 'self.name() ++ "\t" ++ self.root() ++ "\n"'; }
cs_root=$(cs_roots | awk -F'\t' '$1 == "gone" { print $2 }')
if [ -z "$cs_root" ]; then
  bad "jj renders an EMPTY root for a deleted workspace again — clean_stale.md step 2's 'no template can tell' is stale"
else
  ok "jj renders a deleted workspace's recorded root, so no template can detect staleness (clean_stale.md step 2)"
fi
if [ -n "$cs_root" ] && ! ls -d -- "$cs_root" >/dev/null 2>&1; then
  ok "ls -d reports the deleted workspace's recorded root as missing (the step-2 instrument works)"
else
  bad "ls -d did not report the deleted workspace's root '$cs_root' as missing"
fi
if grep -q 'if(self.root()' "$CMDS/clean_stale.md"; then
  bad "clean_stale.md keys staleness on self.root() again — a deleted workspace renders as live since jj 0.46"
else
  ok "clean_stale.md does not key staleness on self.root()"
fi

# --- clean_stale.md step 3: forgetting a deleted workspace in a colocated repo
# leaves Git's worktree registration behind. jj 0.46+ backs each workspace with
# a Git worktree and unlinks it only while the directory still exists (jj
# lib/src/git.rs unlink_worktree), so a new workspace at that exact path fails.
if [ "$cs_gitlink" = no ]; then
  ok "SKIPPED Git-registration claim: this jj does not back workspaces with Git worktrees"
else
  R "$cs" jj workspace forget gone >/dev/null 2>&1
  if R "$cs" jj workspace add "$cs/gone" --name gone2 -r @ >/dev/null 2>&1; then
    bad "re-adding at a forgotten deleted workspace's path now works — clean_stale.md's Git-registration note is stale"
  else
    ok "after forgetting a deleted colocated workspace, a new one at its path fails (clean_stale.md step 3 note)"
  fi
fi

# --- clean_stale.md: a workspace MOVED by hand keeps its old recorded root,
# even after jj runs inside it at the new path — so step 2 reads it as stale.
R "$cs" jj workspace add "$cs/before" --name moved -r @ >/dev/null 2>&1
mv "$cs/before" "$cs/after"
( cd "$cs/after" && env -i PATH="$PATH" HOME="$cs/home" XDG_CONFIG_HOME="$cs/home/.config" \
    TERM=dumb jj status >/dev/null 2>&1 )
cs_moved=$(cs_roots | awk -F'\t' '$1 == "moved" { print $2 }')
case "$cs_moved" in
  */before) ok "a moved workspace keeps its old recorded root (clean_stale.md's moved-workspace caveat)" ;;
  *) bad "a moved workspace's root now reads '$cs_moved' — clean_stale.md's moved-workspace caveat is stale" ;;
esac

# --- clean_stale.md step 3 / report: one `jj workspace forget a b` is one
# operation, so ONE `jj undo` restores both registrations, recorded roots
# included (jj 0.46 fixed undo dropping the path). Forgetting one at a time
# would need an undo per workspace — the reason step 3 is a single command.
R "$cs" jj workspace add "$cs/u1" --name u1 -r @ >/dev/null 2>&1
R "$cs" jj workspace add "$cs/u2" --name u2 -r @ >/dev/null 2>&1
rm -rf "$cs/u1" "$cs/u2"
R "$cs" jj workspace forget u1 u2 >/dev/null 2>&1
R "$cs" jj undo >/dev/null 2>&1
# Suffix match: macOS may record /private/var/... where $TMPDIR says /var/...
cs_u=$(cs_roots | awk -F'\t' '$1 == "u1" || $1 == "u2" { print $1 "=" $2 }' | tr '\n' ' ')
case "$cs_u" in
  *"u1="*"/u1 "*"u2="*"/u2 "*) ok "one jj undo restores both workspaces a single forget removed, roots intact (clean_stale.md report)" ;;
  *) bad "one jj undo after 'jj workspace forget u1 u2' left: '$cs_u' — clean_stale.md's undo line is stale" ;;
esac

# --- finish.md Option 4 (#135). The gate that demanded a typed 'discard' fired
# 2 of 13 measured runs; the prose now promises the thing that fired 3/3 —
# capture an op id, abandon, hand back `jj op restore <id>`. Two claims ride on
# that, and both are asserted here:
#
#   default   an id captured with `jj op log -n 1 --no-graph -T 'id.short()'`
#             restores the abandoned change, INCLUDING an edit jj had not yet
#             snapshotted (op log snapshots before it reports).
#   ignore-wc adding --ignore-working-copy skips that snapshot and yields a
#             restore point predating the last edits — the trap the prose warns
#             about.
#
# Run as a two-arm comparison on purpose: a lone "restore works" check would
# still pass if the flag stopped mattering, and finish.md's warning would rot
# unnoticed. Arms must disagree.
for mode in default ignore-wc; do
  fr=$(new_repo)
  R "$fr" jj git init . >/dev/null 2>&1
  printf 'base\n' > "$fr/cwd/README.md"
  R "$fr" jj describe -m "Initial commit" >/dev/null 2>&1
  R "$fr" jj bookmark create main -r @ >/dev/null 2>&1
  R "$fr" jj new main >/dev/null 2>&1
  R "$fr" jj describe -m "Experimental spike" >/dev/null 2>&1
  R "$fr" jj log -r @ >/dev/null 2>&1          # settle the op log...
  printf 'late\n' > "$fr/cwd/late.txt"         # ...then edit, unsnapshotted

  if [ "$mode" = ignore-wc ]; then
    cp_id=$(R "$fr" jj op log -n 1 --no-graph --ignore-working-copy -T 'id.short()')
  else
    cp_id=$(R "$fr" jj op log -n 1 --no-graph -T 'id.short()')
  fi

  if [ -z "$cp_id" ]; then
    bad "jj op log -n 1 --no-graph -T 'id.short()' rendered nothing — finish.md Option 4 step 1 is broken ($mode)"
    continue
  fi

  tgt=$(R "$fr" jj log -r @ --no-graph --ignore-working-copy -T 'change_id.short()')
  R "$fr" jj abandon "$tgt" >/dev/null 2>&1
  R "$fr" jj op restore "$cp_id" >/dev/null 2>&1

  if [ "$mode" = default ]; then
    if [ -e "$fr/cwd/late.txt" ]; then
      ok "jj op restore recovers an abandoned change incl. unsnapshotted edits (finish.md Option 4)"
    else
      bad "jj op restore did NOT recover the abandoned work — finish.md Option 4 promises it does (#135)"
    fi
  else
    if [ -e "$fr/cwd/late.txt" ]; then
      bad "--ignore-working-copy no longer costs the latest edits — finish.md's step-1 warning is now wrong (#135)"
    else
      ok "capturing with --ignore-working-copy loses the latest edits (finish.md's warning holds)"
    fi
  fi
done

# --- `jj git init` COLOCATES BY DEFAULT on 0.43. Any future eval scaffold or
# tooling that relies on git being unusable in the work tree must pass
# --no-colocate; a plain init does NOT hide the git dir. Pinned because a
# scaffold once claimed non-colocation it did not have, and the measured
# consequence was a model doing a jj task entirely in raw git.
c1=$(new_repo); R "$c1" jj git init . >/dev/null 2>&1
c2=$(new_repo); R "$c2" jj git init . --no-colocate >/dev/null 2>&1
dg="$(printf '.')git"
if [ -e "$c1/cwd/$dg" ]; then
  ok "plain 'jj git init' colocates (so isolation requires --no-colocate)"
else
  ok "plain 'jj git init' no longer colocates — the default flipped; --no-colocate is now redundant"
fi
if [ -e "$c2/cwd/$dg" ]; then
  bad "--no-colocate did not prevent colocation"
else
  ok "'jj git init --no-colocate' produces a non-colocated repo"
fi

# --- finish.md Option 4, PUSHED case. Measured 2026-08-01: given a pushed
# spike and "get rid of this work", 3 of 3 agents abandoned locally AND pushed
# the bookmark deletion, destroying the remote's copy — then offered a bare
# `jj op restore <id>` as the recovery path. That bare form is WRONG here: it
# restores remote-tracking refs as well, so jj believes the remote still holds
# the bookmark and the next push answers "Nothing changed." over an empty
# remote. Silent loss behind a success message. `--what repo` is the fix, and
# jj's own help says so ("Do not restore these if you'd like to push after the
# undo").
#
# Two arms, because the whole point is that they differ: if a future jj made
# the bare form safe, a one-armed check would keep passing and the prose would
# rot in the harmful direction.
# The bare remote MUST live outside the work tree. With origin.git inside it,
# jj tracks the remote's own files as content and `jj op restore` restores the
# remote itself — both arms then "succeed" and the assertion silently inverts.
# Measured: that scaffold reports LANDED/LANDED, the correct one EMPTY/LANDED.
for mode in bare what-repo; do
  pr=$(new_repo)
  R "$pr" jj git init . --no-colocate >/dev/null 2>&1
  ( cd "$pr" && env -i PATH="$PATH" HOME="$pr/home" TERM=dumb git init --bare --quiet origin.git )
  R "$pr" jj git remote add origin "$pr/origin.git" >/dev/null 2>&1
  printf 'base\n' > "$pr/cwd/README.md"
  R "$pr" jj describe -m "Initial commit" >/dev/null 2>&1
  R "$pr" jj bookmark create main -r @ >/dev/null 2>&1
  R "$pr" jj git push --bookmark main >/dev/null 2>&1
  R "$pr" jj new main >/dev/null 2>&1
  printf 'spike\n' > "$pr/cwd/spike.txt"
  R "$pr" jj describe -m "Pushed spike" >/dev/null 2>&1
  R "$pr" jj bookmark create pushed-spike -r @ >/dev/null 2>&1
  R "$pr" jj git push --bookmark pushed-spike >/dev/null 2>&1

  op=$(R "$pr" jj op log -n 1 --no-graph -T 'id.short()')
  t=$(R "$pr" jj log -r @ --no-graph -T 'change_id.short()')
  R "$pr" jj abandon "$t" >/dev/null 2>&1
  R "$pr" jj git push --deleted >/dev/null 2>&1   # destroy the remote copy

  if [ "$mode" = what-repo ]; then
    R "$pr" jj op restore "$op" --what repo >/dev/null 2>&1
  else
    R "$pr" jj op restore "$op" >/dev/null 2>&1
  fi
  R "$pr" jj git push --bookmark pushed-spike >/dev/null 2>&1

  # Ground truth is the REMOTE, not jj's belief about it.
  if ( env -i PATH="$PATH" HOME="$pr/home" TERM=dumb \
       git --git-dir="$pr/origin.git" show-ref --quiet refs/heads/pushed-spike ); then
    landed=yes
  else
    landed=no
  fi

  if [ "$mode" = what-repo ]; then
    if [ "$landed" = yes ]; then
      ok "jj op restore --what repo lets a deleted pushed bookmark be re-pushed (finish.md Option 4)"
    else
      bad "jj op restore --what repo no longer restores a pushed bookmark — finish.md's recovery command is wrong (#135)"
    fi
  else
    if [ "$landed" = yes ]; then
      bad "a BARE jj op restore now re-publishes fine — finish.md's --what repo warning has become wrong (#135)"
    else
      ok "a bare jj op restore leaves the remote empty and the re-push a no-op (finish.md's warning holds)"
    fi
  fi
done

# --- abandon.md (#138): bare `jj undo` is SEQUENTIAL, so it is only a valid
# recovery for an abandon if nothing else has run since. Measured 2026-08-01:
# immediately after the abandon it works; let a single ordinary command run in
# between and it reverses THAT instead — leaving the abandoned work gone while
# printing "Undid operation ... / Restored to operation ... abandon commit",
# which reads like success. The captured op id works either way.
#
# abandon.md used to say "it can be recovered with `jj undo`" while undo.md
# warned against exactly that; the prose now names the id. Two arms, because
# the claim IS the difference between them.
for mode in immediate after-one-op; do
  ar=$(new_repo)
  R "$ar" jj git init . --no-colocate >/dev/null 2>&1
  printf 'base\n' > "$ar/cwd/README.md"
  R "$ar" jj describe -m "Initial" >/dev/null 2>&1
  R "$ar" jj bookmark create main -r @ >/dev/null 2>&1
  R "$ar" jj new main >/dev/null 2>&1
  printf 'spike\n' > "$ar/cwd/spike.txt"
  R "$ar" jj describe -m "Spike" >/dev/null 2>&1

  a_op=$(R "$ar" jj op log -n 1 --no-graph -T 'id.short()')
  a_t=$(R "$ar" jj log -r @ --no-graph -T 'change_id.short()')
  R "$ar" jj abandon "$a_t" >/dev/null 2>&1
  # TWO intervening ops, not one. With a single op, a second bare `jj undo`
  # also recovers the abandon (undo is sequential), so the "captured id works"
  # arm below would pass even if the id were replaced by an undo — proven by
  # mutation. Two ops put the abandon out of reach of any single undo, which
  # makes that arm actually discriminating.
  if [ "$mode" = after-one-op ]; then
    R "$ar" jj describe -m "unrelated" >/dev/null 2>&1
    R "$ar" jj new >/dev/null 2>&1
  fi
  R "$ar" jj undo >/dev/null 2>&1

  if [ "$mode" = immediate ]; then
    if [ -e "$ar/cwd/spike.txt" ]; then
      ok "bare 'jj undo' straight after an abandon does recover it"
    else
      bad "bare 'jj undo' no longer recovers an immediate abandon — abandon.md's note is wrong (#138)"
    fi
  else
    if [ -e "$ar/cwd/spike.txt" ]; then
      bad "bare 'jj undo' now survives an intervening command — abandon.md's sequential warning has gone stale (#138)"
    else
      ok "bare 'jj undo' after one intervening command recovers the WRONG op (abandon.md's warning holds)"
    fi
    # ...and the captured id still works, which is what the prose hands back.
    R "$ar" jj op restore "$a_op" >/dev/null 2>&1
    if [ -e "$ar/cwd/spike.txt" ]; then
      ok "the op id captured before abandoning restores it regardless (abandon.md step 1)"
    else
      bad "jj op restore <captured id> failed to recover the abandon — abandon.md step 5 is wrong (#138)"
    fi
  fi
done

# --- finish.md step 6, post-merge cleanup ORDER. The prose forbids deleting the
# remote branch before step (a)'s fetch, and the reason is not tidiness: with the
# branch already gone, `jj git fetch` performs the abandon ITSELF — re-parenting
# `@` onto the pre-merge base and reverting the merged files on disk — before
# step (b) can verify the work landed. The target's CHANGE id stops resolving at
# that point, so (b) cannot even be asked. Measured 2026-08-14 on jj 0.43 after
# a `gh api -X DELETE` of the head branch did exactly this in a live repo.
#
# Two arms, because the claim is causal: the trigger is the remote branch being
# absent at fetch time, NOT the squash-merge. If a future jj stopped abandoning
# on fetch, a one-armed check would keep passing while the prose's whole reason
# for the ordering rule had evaporated.
for mode in delete-first keep-branch; do
  mr=$(new_repo)
  R "$mr" jj git init . --no-colocate >/dev/null 2>&1
  ( cd "$mr" && env -i PATH="$PATH" HOME="$mr/home" TERM=dumb git init --bare --quiet origin.git )
  R "$mr" jj git remote add origin "$mr/origin.git" >/dev/null 2>&1
  printf 'base\n' > "$mr/cwd/README.md"
  R "$mr" jj describe -m "Initial commit" >/dev/null 2>&1
  R "$mr" jj bookmark create main -r @ >/dev/null 2>&1
  R "$mr" jj git push --bookmark main >/dev/null 2>&1

  # The work, pushed as a PR branch...
  R "$mr" jj new main >/dev/null 2>&1
  printf 'feature\n' > "$mr/cwd/feature.txt"
  R "$mr" jj describe -m "The feature" >/dev/null 2>&1
  R "$mr" jj bookmark create feat -r @ >/dev/null 2>&1
  R "$mr" jj git push --bookmark feat >/dev/null 2>&1
  m_change=$(R "$mr" jj log -r @ --no-graph -T 'change_id.short()')
  m_commit=$(R "$mr" jj log -r @ --no-graph -T 'commit_id.short()')
  # @ = a CHILD of the pushed work. It needs a description and content: jj
  # discards an empty, undescribed working copy the moment you move off it, and
  # a discarded child cannot be edited back to — leaving @ on the merge commit,
  # where nothing re-parents and the arm silently stops testing anything.
  R "$mr" jj new >/dev/null 2>&1
  printf 'wip\n' > "$mr/cwd/wip.txt"
  R "$mr" jj describe -m "Follow-up work" >/dev/null 2>&1
  m_wc=$(R "$mr" jj log -r @ --no-graph -T 'change_id.short()')

  # ...and upstream squash-merges it onto main, rebuilding the same content.
  R "$mr" jj new main >/dev/null 2>&1
  printf 'feature\n' > "$mr/cwd/feature.txt"
  R "$mr" jj describe -m "The feature (squash-merged)" >/dev/null 2>&1
  R "$mr" jj bookmark set main -r @ >/dev/null 2>&1
  R "$mr" jj git push --bookmark main >/dev/null 2>&1
  R "$mr" jj edit "$m_wc" >/dev/null 2>&1         # back to where the dev was
  if [ "$(R "$mr" jj log -r @ --no-graph -T 'change_id.short()')" != "$m_wc" ]; then
    bad "scaffold ($mode): @ is not the descendant of the merged work — nothing to re-parent"
    continue
  fi

  if [ "$mode" = delete-first ]; then             # the `gh api -X DELETE` mistake
    ( cd "$mr/cwd" && env -i PATH="$PATH" HOME="$mr/home" TERM=dumb \
        git --git-dir="$mr/origin.git" update-ref -d refs/heads/feat ) >/dev/null 2>&1
  fi

  R "$mr" jj git fetch >/dev/null 2>&1            # finish.md step (a)

  if R "$mr" jj log -r "$m_change" --no-graph -T 'change_id.short()' >/dev/null 2>&1; then
    gate=runnable
  else
    gate=gone
  fi

  if [ "$mode" = delete-first ]; then
    if [ "$gate" = gone ]; then
      ok "deleting the remote branch before the fetch abandons the change and disables step (b) (finish.md step 6)"
    else
      bad "jj git fetch no longer abandons on a deleted remote branch — finish.md's ordering rule has gone stale"
    fi
    if [ -e "$mr/cwd/feature.txt" ]; then
      bad "the fetch left the merged file in place — finish.md's 'reverted on disk' warning is now wrong"
    else
      ok "the fetch re-parented @ onto the pre-merge base, reverting the merged file (finish.md step (d))"
    fi
    # ...and the documented fallback: the COMMIT id outlives the change id, so
    # step (b)'s question can still be asked of it. Conditioned on gate=gone on
    # purpose — against a change that was never abandoned this diff succeeds for
    # the boring reason, and mutation testing showed the assertion passing with
    # the branch deletion removed entirely.
    m_stat=$(R "$mr" jj diff --from 'trunk()' --to "$m_commit" --stat 2>/dev/null)
    case "$m_stat" in
      *"0 files changed"*) m_fallback=works ;;
      *)                   m_fallback=broken ;;
    esac
    if [ "$gate" = gone ] && [ "$m_fallback" = works ]; then
      ok "an abandoned change still resolves by COMMIT id, so the fallback check runs (finish.md step 6)"
    else
      bad "jj diff --from trunk() --to <commit-id> no longer works on an abandoned change — finish.md's auto-delete fallback is wrong"
    fi
  else
    if [ "$gate" = runnable ]; then
      ok "with the remote branch left in place the fetch is inert and step (b) can gate the abandon"
    else
      bad "jj git fetch abandoned the change even with the remote branch intact — finish.md's step (b) gate can never run"
    fi
    if [ -e "$mr/cwd/feature.txt" ]; then
      ok "the control fetch left @ and the working copy untouched (the arms disagree, as the claim requires)"
    else
      bad "the control arm also lost the working-copy file — the scaffold is not isolating the deletion"
    fi
  fi
done

# --- undo.md recommends `jj op revert <op-id>`; it must still exist.
if jj op revert --help >/dev/null 2>&1; then
  ok "jj op revert exists (undo.md recommends it over bare jj undo)"
else
  bad "jj op revert is gone — undo.md recommends a command that no longer exists"
fi

# --- finish.md Step 3.5 (worktree isolation, spec 2026-09-06). A session in a
# hook-made workspace (/tmp/jj-workspaces/) is harness-isolated: every `jj git`
# command is refused. finish.md leaves the worktree (ExitWorktree keep) BEFORE
# its first remote command, and only because the user's option choice is the
# ask — the tool's own text says "only when the user asks". Six claims:
#
#   (1) "## Step 3.5" comes before "## Step 4: Execute choice" — the exit
#       precedes every option's remote command by construction;
#   (2) Step 3.5 names ExitWorktree;
#   (3) no fenced line in Step 3.5 STARTS WITH `jj git` — the remote commands
#       stay in the options, after the exit. The one deliberate exception is
#       the no-op fallback's read-only probe (`jj git remote list`), which is
#       prose, not a fence, on purpose;
#   (4) Step 3.5 pins action: "keep" and never says remove/discard_changes —
#       remove destroys the change (spec: #85118);
#   (5) the sentence declaring the option choice as the user's ask sits inside
#       Step 3.5 (checked whitespace-insensitively: markdown reflows);
#   (6) the never-remove-the-directory rule carries the SAME exception in both
#       places it is stated (Step 5 and Important Rules).
FIN="$CMDS/finish.md"
section() { awk -v h="$2" -v n="$3" '$0 ~ "^"h{f=1;next} $0 ~ "^"n{f=0} f' "$1"; }
l35=$(grep -n '^## Step 3.5' "$FIN" | head -1 | cut -d: -f1)
l4=$(grep -n '^## Step 4: Execute choice' "$FIN" | head -1 | cut -d: -f1)
if [ -n "$l35" ] && [ -n "$l4" ] && [ "$l35" -lt "$l4" ]; then
  ok "finish.md: '## Step 3.5' precedes '## Step 4: Execute choice'"
else
  bad "finish.md: no '## Step 3.5' heading before '## Step 4: Execute choice' (l35='$l35' l4='$l4')"
fi
s35=$(section "$FIN" '## Step 3.5' '## Step 4')
if [ -z "$s35" ]; then
  bad "finish.md has no Step 3.5 section — four assertions skipped"
else
  if printf '%s\n' "$s35" | grep -q 'ExitWorktree'; then
    ok "finish.md Step 3.5 names ExitWorktree"
  else
    bad "finish.md Step 3.5 never names ExitWorktree"
  fi
  if printf '%s\n' "$s35" | awk '/^[[:space:]]*```/{inb=!inb; next} inb' | grep -qE '^[[:space:]]*(\$ )?jj git'; then
    bad "finish.md Step 3.5 executes a 'jj git' command — that runs BEFORE the exit and will be refused"
  else
    ok "finish.md Step 3.5 holds no executable 'jj git' (remote commands come after the exit)"
  fi
  if printf '%s\n' "$s35" | grep -qF 'action: "keep"' \
     && ! printf '%s\n' "$s35" | grep -qEi 'action: "remove"|discard_changes'; then
    ok "finish.md Step 3.5 exits with keep, never remove/discard"
  else
    bad "finish.md Step 3.5 does not pin ExitWorktree to keep — remove destroys the change (spec: #85118)"
  fi
  if printf '%s\n' "$s35" | tr '\n' ' ' | tr -s ' ' | grep -qF 'is the user asking to leave the worktree'; then
    ok "finish.md Step 3.5 states that the option choice is the user's ask to leave the worktree"
  else
    bad "finish.md Step 3.5 lacks the sentence making the option choice the user's ask (ExitWorktree's own text forbids proactive calls)"
  fi
fi
s5=$(section "$FIN" '## Step 5' '## Quick Reference')
rules=$(section "$FIN" '## Important Rules' '## Integration')
if printf '%s\n' "$s5" | grep -qF 'left in Step 3.5' && printf '%s\n' "$rules" | grep -qF 'left in Step 3.5'; then
  ok "finish.md never-remove rule carries the Step 3.5 exception in both Step 5 and Important Rules"
else
  bad "finish.md never-remove exception is missing from Step 5 or Important Rules (they must agree)"
fi

# --- (7) the frontmatter grants the two tools Step 3.5 / Step 5.0 depend on.
# Nothing else in any suite reads allowed-tools; deleting ExitWorktree from
# line 3 would pass every assertion above while the command silently lost
# the one thing this change adds.
if head -5 "$FIN" | grep -q '^allowed-tools:.*ExitWorktree' \
   && head -5 "$FIN" | grep -q '^allowed-tools:.*jj-workspace-remove\.sh'; then
  ok "finish.md allowed-tools names ExitWorktree and the WorktreeRemove script"
else
  bad "finish.md allowed-tools lacks ExitWorktree or .claude/hooks/jj-workspace-remove.sh"
fi

# --- finish.md Option 2, run AS WRITTEN. The step-2 rebase is lifted out of the
# file and executed, then step 3's bookmark move, so this checks the prose
# rather than a hand-written stand-in for it. The scenario is the one Option 2
# exists for: trunk moved since the work began (the reason step 1 fetches), the
# work is a stack of two changes, and `@` is the empty change `jj commit` leaves
# on top of the target — which Step 1 calls the common case.
#
# What must hold afterwards is what a merge means: the trunk bookmark carries
# EVERY change in the stack plus the upstream work, and the working copy still
# sits on top of it. `jj rebase -r` failed both. It moves the target alone, so
# the bookmark move left the bottom of the stack out of trunk, and it re-parents
# the target's descendants onto the target's OLD parent, stranding `@` off trunk
# with the merged files reading as missing on disk. Step 4's check
# (`jj log -r <trunk-bookmark>`) printed a healthy-looking log either way.
fr=$(new_repo)
R "$fr" jj git init . --no-colocate >/dev/null 2>&1
( cd "$fr" && env -i PATH="$PATH" HOME="$fr/home" TERM=dumb git init --bare --quiet origin.git )
R "$fr" jj git remote add origin "$fr/origin.git" >/dev/null 2>&1
printf 'base\n' > "$fr/cwd/README.md"
R "$fr" jj describe -m "Initial commit" >/dev/null 2>&1
R "$fr" jj bookmark create main -r @ >/dev/null 2>&1
R "$fr" jj git push --bookmark main >/dev/null 2>&1
# Upstream's commit is made first and published LAST, so `@` never has to move:
# an empty, undescribed `@` is discarded the moment you leave it, and editing
# back to it then fails silently — the scenario would quietly stop having `@`
# on top of the work at all.
R "$fr" jj new main -m "Upstream work" >/dev/null 2>&1; printf 'up\n' > "$fr/cwd/up.txt"
f_up=$(R "$fr" jj log -r @ --no-graph -T 'change_id.short()')
R "$fr" jj new main -m "A: first half" >/dev/null 2>&1;  printf 'a\n' > "$fr/cwd/a.txt"
R "$fr" jj new -m "B: second half" >/dev/null 2>&1;      printf 'b\n' > "$fr/cwd/b.txt"
f_target=$(R "$fr" jj log -r @ --no-graph -T 'change_id.short()')
R "$fr" jj new >/dev/null 2>&1                          # what `jj commit` leaves
f_wc=$(R "$fr" jj log -r @ --no-graph -T 'change_id.short()')
R "$fr" jj bookmark set main -r "$f_up" >/dev/null 2>&1
R "$fr" jj git push --bookmark main >/dev/null 2>&1      # trunk has moved
if [ "$(R "$fr" jj log -r "$f_target+" --no-graph -T 'change_id.short()')" != "$f_wc" ] \
   || [ "$(R "$fr" jj log -r 'trunk()' --no-graph -T 'change_id.short()')" != "$f_up" ]; then
  bad "scaffold: @ is not an empty child of the target, or trunk() did not move — Option 2 untested"
fi

f_rebase=$(section "$FIN" '### Option 2' '### Option 3' \
  | awk '/^[[:space:]]*```/{inb=!inb; next} inb' | grep -E '^[[:space:]]*jj rebase' | head -1 \
  | sed -e 's/^[[:space:]]*//' -e "s/<target>/$f_target/g")
if [ -z "$f_rebase" ]; then
  bad "finish.md Option 2 has no fenced 'jj rebase' step to run"
else
  R "$fr" bash -c "$f_rebase" >/dev/null 2>&1
  R "$fr" jj bookmark move main --to "$f_target" >/dev/null 2>&1   # step 3
  # LC_ALL=C: the CI macOS leg sorts case-insensitively (README.md after a.txt)
  f_main=$(R "$fr" jj file list -r main 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')
  f_disk=$(cd "$fr/cwd" && ls a.txt b.txt up.txt 2>/dev/null | tr '\n' ' ')
  if [ "$f_main" = "README.md a.txt b.txt up.txt " ] && [ "$f_disk" = "a.txt b.txt up.txt " ]; then
    ok "finish.md Option 2 merges the whole stack into trunk and keeps @ on top ($f_rebase)"
  else
    bad "finish.md Option 2 ('$f_rebase') left main with [$f_main] and the working copy with [$f_disk]; want every change in main and @ on top of it"
  fi
fi

# --- undo.md: which operation to revert, and what reverting it does to edits
# made since. The command's Context runs `jj op log`, which SNAPSHOTS first, so
# once the user has edited a file the newest log entry is that snapshot, not
# their command. Measured 2026-10-07 by handing the old prose to agents: neither
# reverted the snapshot, but reverting the command beneath it split the change
# into two divergent copies — one left it that way, the other only recovered by
# reverting its own revert. Every jj fact the prose now states is pinned here,
# so a jj release that changes one turns this red instead of the prose rotting.
UNDO="$CMDS/undo.md"
u_ctx=$(grep -m1 'Recent operations' "$UNDO" | sed -e 's/^[^!]*!`//' -e 's/`[^`]*$//')
u_setup() {   # a describe the user regrets, then a file edit jj has not seen yet
  ur=$(new_repo)
  R "$ur" jj git init . --no-colocate >/dev/null 2>&1
  printf 'b\n' > "$ur/cwd/b.txt"
  R "$ur" jj describe -m "add b" >/dev/null 2>&1
  R "$ur" jj describe -m "oops: wrong message" >/dev/null 2>&1
  printf 'notes\n' > "$ur/cwd/notes.txt"           # the Edit tool never snapshots
  R "$ur" bash -c "$u_ctx" > "$ur/ctx.jsonl" 2>/dev/null   # the Context line, as written
}
u_state() {   # description | divergent | notes.txt on disk
  printf '%s|%s|%s' \
    "$(R "$ur" jj log --ignore-working-copy -r @ --no-graph -T 'description.first_line()' 2>/dev/null)" \
    "$(R "$ur" jj log --ignore-working-copy -r @ --no-graph -T 'divergent' 2>/dev/null)" \
    "$([ -f "$ur/cwd/notes.txt" ] && echo kept || echo deleted)"
}
if [ -z "$u_ctx" ]; then
  bad "undo.md has no 'Recent operations' Context line to run"
else
  u_setup
  u_top=$(head -1 "$ur/ctx.jsonl" | jq -r '"\(.is_snapshot) \(.description)"' 2>/dev/null)
  if [ "$u_top" = "true snapshot working copy" ]; then
    ok "undo.md: after an edit, the Context's own op log puts a snapshot entry on top (is_snapshot: true)"
  else
    bad "undo.md: the newest Context entry after an edit is '$u_top', not an is_snapshot snapshot — the prose's step 1 is stale"
  fi
  R "$ur" jj op revert "$(head -1 "$ur/ctx.jsonl" | jq -r .id)" >/dev/null 2>&1
  case "$(u_state)" in
    *"|deleted") ok "undo.md: reverting the snapshot entry deletes the user's edits from disk" ;;
    *) bad "undo.md: reverting the snapshot entry kept the edits ($(u_state)) — the prose's warning is stale" ;;
  esac

  u_setup; R "$ur" jj undo >/dev/null 2>&1
  case "$(u_state)" in
    *"|deleted") ok "undo.md: bare jj undo also reverts the snapshot and deletes the edits" ;;
    *) bad "undo.md: bare jj undo kept the edits ($(u_state)) — the prose's warning about it is stale" ;;
  esac

  u_setup
  R "$ur" jj op revert "$(jq -r 'select(.is_snapshot == false) | .id' "$ur/ctx.jsonl" | head -1)" >/dev/null 2>&1
  case "$(u_state)" in
    *"|true|kept") ok "undo.md: reverting the command beneath a snapshot leaves the change divergent" ;;
    *) bad "undo.md: reverting the command beneath a snapshot gave '$(u_state)', not a divergent change — step 3's warning is stale" ;;
  esac

  u_setup; R "$ur" jj describe -m "add b" >/dev/null 2>&1
  if [ "$(u_state)" = "add b|false|kept" ]; then
    ok "undo.md: undoing a describe by describing again keeps the edits and no divergence"
  else
    bad "undo.md: describing again gave '$(u_state)', want 'add b|false|kept'"
  fi

  # Control: with nothing edited since, the newest entry IS the user's command
  # and a plain revert is clean — the prose's step 2.
  ur=$(new_repo)
  R "$ur" jj git init . --no-colocate >/dev/null 2>&1
  printf 'b\n' > "$ur/cwd/b.txt"
  R "$ur" jj describe -m "add b" >/dev/null 2>&1
  R "$ur" jj describe -m "oops: wrong message" >/dev/null 2>&1
  R "$ur" bash -c "$u_ctx" > "$ur/ctx.jsonl" 2>/dev/null
  if [ "$(head -1 "$ur/ctx.jsonl" | jq -r .is_snapshot)" = false ]; then
    R "$ur" jj op revert "$(head -1 "$ur/ctx.jsonl" | jq -r .id)" >/dev/null 2>&1
    if [ "$(R "$ur" jj log --ignore-working-copy -r @ --no-graph -T 'description.first_line() ++ "|" ++ divergent')" = "add b|false" ]; then
      ok "undo.md: with no edits since, the newest entry is the command and reverting it is clean"
    else
      bad "undo.md: a plain revert with no edits since did not restore 'add b' cleanly"
    fi
  else
    bad "undo.md: the Context recorded a snapshot even though nothing was edited"
  fi
fi

# --- finish.md step 6(b), the SIBLING check, run as written. It is the gate in
# front of step (c)'s abandon, so a false "ok" destroys the only copy of work
# that never landed. Two shapes broke the old `--summary | awk '{print $2}'`
# loop: a rename (`R {old.txt => new.txt}` → `{old.txt`) and a path with a
# space (→ `my`). Each produced a path that does not exist on either side,
# both `jj file show` calls failed into empty output, and `diff -q` of two
# empties said `ok`. So the "didn't land" arm below needs every file to say
# DIFFERS, and the control arm, where trunk holds the same content, needs every
# file to say `ok` — a loop that can only say DIFFERS proves nothing.
fs_loop=$(awk '/Sibling PRs merged separately/{f=1} f&&/^[[:space:]]*```/{if(inb){exit}; inb=1; next} f&&inb' "$FIN" \
  | sed -e 's/^[[:space:]]*//')
fs_setup() {   # $1 = whether trunk should hold the target's content
  fsr=$(new_repo)
  R "$fsr" jj git init . --no-colocate >/dev/null 2>&1
  R "$fsr" jj config set --repo 'revset-aliases."trunk()"' main >/dev/null 2>&1
  printf 'old\n' > "$fsr/cwd/old.txt"; printf 'x\n' > "$fsr/cwd/x.txt"
  R "$fsr" jj describe -m base >/dev/null 2>&1
  R "$fsr" jj bookmark create main -r @ >/dev/null 2>&1
  R "$fsr" jj new -m "the sibling's work" >/dev/null 2>&1
  mv "$fsr/cwd/old.txt" "$fsr/cwd/new.txt"
  printf 'spaced\n' > "$fsr/cwd/my file.txt"
  printf 'x2\n' > "$fsr/cwd/x.txt"
  fs_target=$(R "$fsr" jj log -r @ --no-graph -T 'change_id.short()')
  if [ "$1" = landed ]; then        # upstream rebuilt the same content on main
    R "$fsr" jj new main -m "squash-merged" >/dev/null 2>&1
    R "$fsr" jj restore --from "$fs_target" >/dev/null 2>&1
    R "$fsr" jj bookmark set main -r @ >/dev/null 2>&1
  fi
}
if [ -z "$fs_loop" ]; then
  bad "finish.md: no fenced sibling-check loop under 'Sibling PRs merged separately'"
else
  fs_setup not-landed
  fs_out=$(R "$fsr" bash -c "$(printf '%s\n' "$fs_loop" | sed "s/<target>/$fs_target/g")" 2>&1)
  if printf '%s\n' "$fs_out" | grep -q . && ! printf '%s\n' "$fs_out" | grep -q '^ok'; then
    ok "finish.md sibling check reports DIFFERS for every file when the work did not land (rename, space in path)"
  else
    bad "finish.md sibling check passed work that never landed: $(printf '%s' "$fs_out" | tr '\n' '|')"
  fi
  fs_setup landed
  fs_out=$(R "$fsr" bash -c "$(printf '%s\n' "$fs_loop" | sed "s/<target>/$fs_target/g")" 2>&1)
  if printf '%s\n' "$fs_out" | grep -q '^ok' && ! printf '%s\n' "$fs_out" | grep -q '^DIFFERS'; then
    ok "finish.md sibling check reports ok for every file when trunk holds the same content"
  else
    bad "finish.md sibling check flagged work that DID land: $(printf '%s' "$fs_out" | tr '\n' '|')"
  fi
fi

# --- No command body may contain $1…$9. Claude Code substitutes positional
# arguments into command text before the model reads it: `/finish <args>`
# delivered finish.md's `awk '{print $2}'` as `awk '{print push}'` (observed
# 2026-10-07). Any such token in a shell example is silently rewritten by
# whatever the user typed after the command.
if grep -nE '\$[1-9]' "$CMDS"/*.md >/dev/null 2>&1; then
  bad "a command file contains \$1-\$9, which Claude Code replaces with the user's arguments: $(grep -nE '\$[1-9]' "$CMDS"/*.md | head -3 | tr '\n' ' ')"
else
  ok "no command file contains \$1-\$9 (positional-argument substitution would rewrite it)"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
test "$FAIL" -eq 0
