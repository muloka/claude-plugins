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

# R, but in another directory under the same sandbox root — a second jj
# workspace (`jj workspace add ../b` from cwd lands at "$root/b") or a clone.
RD() { rd_root="$1"; rd_dir="$2"; shift 2; ( cd "$rd_root/$rd_dir" && env -i PATH="$PATH" \
    HOME="$rd_root/home" USERPROFILE="$rd_root/home" \
    XDG_CONFIG_HOME="$rd_root/home/.config" TMPDIR="${TMPDIR:-/tmp}" \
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

# --- abandon.md (#138): bare `jj undo` is SEQUENTIAL, so it is only a valid
# recovery for an abandon if nothing else has run since. Measured 2026-08-01:
# immediately after the abandon it works; let a single ordinary command run in
# between and it reverses THAT instead — leaving the abandoned work gone while
# printing "Undid operation ... / Restored to operation ... abandon commit",
# which reads like success. Two arms, because the claim IS the difference.
#
# ...and the recovery abandon.md hands back instead must survive both that AND
# another workspace working in between: the op log is REPO-GLOBAL. The old
# hand-back, `jj op restore <id captured before>`, rewound every workspace —
# measured 2026-12-15 on 0.48, it brought the spike back and silently took a
# second workspace's later commit and bookmark away with it. So the after-one-op
# arm runs abandon.md's own capture and hand-back AS WRITTEN, with workspace b
# committing between the abandon and the recovery.
AB="$CMDS/abandon.md"
ab_cap=$(fenced "$AB" | sed 's/^[[:space:]]*//' | grep -m1 '^jj op log -n 1')
ab_back=$(grep -m1 'If you want it back:' "$AB" | sed 's/^.*If you want it back:[[:space:]]*//')
for mode in immediate after-one-op; do
  ar=$(new_repo)
  R "$ar" jj git init . --no-colocate >/dev/null 2>&1
  printf 'base\n' > "$ar/cwd/README.md"
  R "$ar" jj describe -m "Initial" >/dev/null 2>&1
  R "$ar" jj bookmark create main -r @ >/dev/null 2>&1
  R "$ar" jj new main >/dev/null 2>&1
  R "$ar" jj workspace add ../b --name b >/dev/null 2>&1
  printf 'spike\n' > "$ar/cwd/spike.txt"
  R "$ar" jj describe -m "Spike" >/dev/null 2>&1

  a_t=$(R "$ar" jj log -r @ --no-graph -T 'change_id.short()')
  R "$ar" jj abandon "$a_t" >/dev/null 2>&1
  a_cap=$(R "$ar" bash -c "$ab_cap" 2>/dev/null)
  # TWO intervening ops, not one. With a single op, a second bare `jj undo`
  # also recovers the abandon (undo is sequential), so the hand-back arm below
  # would pass even if the id were replaced by an undo — proven by mutation.
  # Two ops put the abandon out of reach of any single undo, which makes that
  # arm actually discriminating.
  if [ "$mode" = after-one-op ]; then
    printf 'b\n' > "$ar/b/b.txt"
    RD "$ar" b jj describe -m "B: later work" >/dev/null 2>&1
    RD "$ar" b jj bookmark create b-feat -r @ >/dev/null 2>&1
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
    continue
  fi
  if [ -e "$ar/cwd/spike.txt" ]; then
    bad "bare 'jj undo' now survives an intervening command — abandon.md's sequential warning has gone stale (#138)"
  else
    ok "bare 'jj undo' after one intervening command recovers the WRONG op (abandon.md's warning holds)"
  fi
  case "$a_cap" in
    *" abandon commit "*) ok "abandon.md's capture, run straight after the abandon, names the abandon itself" ;;
    *) bad "abandon.md's capture printed '$a_cap' — it must name the operation (want '<id> abandon commit …') so a mismatch is visible" ;;
  esac
  if [ -z "$ab_back" ]; then
    bad "abandon.md has no 'If you want it back:' hand-back to run"
  else
    R "$ar" bash -c "$(printf '%s' "$ab_back" | sed "s/<id>/${a_cap%% *}/")" >/dev/null 2>&1
    a_files=$(R "$ar" jj log --ignore-working-copy -r "$a_t" --no-graph -T 'diff.files().map(|f| f.path()).join(",")' 2>/dev/null)
    a_b=$(R "$ar" jj log --ignore-working-copy -r 'b-feat' --no-graph -T 'description.first_line()' 2>/dev/null)
    a_div=$(R "$ar" jj log --ignore-working-copy -r 'divergent()' --no-graph -T 'change_id.short()' 2>/dev/null)
    if [ "$a_files" = spike.txt ] && [ "$a_b" = "B: later work" ] && [ -z "$a_div" ]; then
      ok "abandon.md's hand-back, run as written, brings the spike back and leaves another workspace's later work alone"
    else
      bad "abandon.md's hand-back '$ab_back' left spike='$a_files' b-feat='$a_b' divergent='$a_div' — want spike.txt, 'B: later work', none"
    fi
  fi
done

# --- abandon.md / finish.md Option 4: reverting the abandon is clean unless the
# abandoned change has descendants that changed after it. The usual /finish
# shape has one: the target at @- with an empty @ on top, and any edit in @
# counts. Then the revert brings the work back but leaves that descendant
# DIVERGENT, the restored original next to the copy with the later edit
# (caught in review, 2026-12-15). The prose says so; two arms pin it.
for mode in straight edited; do
  dr=$(new_repo)
  R "$dr" jj git init . --no-colocate >/dev/null 2>&1
  printf 'base\n' > "$dr/cwd/README.md"
  R "$dr" jj describe -m "base" >/dev/null 2>&1
  R "$dr" jj new >/dev/null 2>&1
  printf 't\n' > "$dr/cwd/t.txt"
  R "$dr" jj commit -m "target" >/dev/null 2>&1
  d_t=$(R "$dr" jj log -r @- --no-graph -T 'change_id.short()')
  R "$dr" jj abandon "$d_t" >/dev/null 2>&1
  d_cap=$(R "$dr" bash -c "$ab_cap" 2>/dev/null)
  [ "$mode" = edited ] && printf 'next\n' > "$dr/cwd/next.txt"
  R "$dr" bash -c "$(printf '%s' "$ab_back" | sed "s/<id>/${d_cap%% *}/")" >/dev/null 2>&1
  d_back=$(R "$dr" jj log -r "$d_t" --no-graph -T 'diff.files().map(|f| f.path()).join(",")' 2>/dev/null)
  d_div=$(R "$dr" jj log -r 'divergent()' --no-graph -T 'change_id.short() ++ " "' 2>/dev/null)
  if [ "$mode" = straight ]; then
    if [ "$d_back" = t.txt ] && [ -z "$d_div" ]; then
      ok "reverting an abandon whose descendant has not changed since is clean"
    else
      bad "a straight revert of the abandon gave target='$d_back' divergent='$d_div', want t.txt and none"
    fi
  else
    if [ "$d_back" = t.txt ] && [ -n "$d_div" ]; then
      ok "reverting an abandon after its descendant changed brings the work back but leaves the descendant divergent (abandon.md, finish.md Option 4)"
    else
      bad "after an edit in the descendant, the revert gave target='$d_back' divergent='$d_div' — the prose's divergence warning is stale"
    fi
    # How jj shows it, and the way out, both as abandon.md words them (caught
    # in review, 2026-12-15). jj 0.48 marks a divergent change `(divergent)`,
    # with /0, /1 on the change id; `??` marks a conflicted BOOKMARK. And the
    # fix names two different commits, so it needs two placeholders: one
    # `<commit-id>` for both reads as abandoning the copy it then rebases. The
    # placeholders are filled BY NAME, `<kept-commit-id>` with the copy holding
    # the later work, so a prose swap of the two is caught.
    d_mark=$(grep -o '`(divergent)`\|`??`' "$AB" | head -1)
    case "$(R "$dr" jj log 2>/dev/null)" in
      *"(divergent)"*) d_jj=yes ;;
      *) d_jj=no ;;
    esac
    if [ "$d_mark" = '`(divergent)`' ] && [ "$d_jj" = yes ]; then
      ok "abandon.md names the marker jj log actually shows on a divergent change, (divergent)"
    else
      bad "abandon.md quotes '$d_mark' as the divergence marker; jj log shows '(divergent)': $d_jj"
    fi
    d_drop=$(grep -o 'jj abandon <[a-z-]*commit-id>' "$AB" | head -1)
    d_reb=$(grep -o 'jj rebase -s <[a-z-]*commit-id> -d <change-id>' "$AB" | head -1)
    d_dph=$(printf '%s' "$d_drop" | grep -o '<[a-z-]*commit-id>')
    d_kph=$(printf '%s' "$d_reb" | grep -o '<[a-z-]*commit-id>')
    if [ -z "$d_drop" ] || [ -z "$d_reb" ] || [ "$d_dph" = "$d_kph" ] \
       || ! printf '%s %s' "$d_dph" "$d_kph" | grep -q '<kept-commit-id>' \
       || ! printf '%s %s' "$d_dph" "$d_kph" | grep -q '<other-commit-id>'; then
      bad "abandon.md's divergence fix needs 'jj abandon <…commit-id>' and 'jj rebase -s <…commit-id> -d <change-id>' using <kept-commit-id> and <other-commit-id> (got '$d_drop' / '$d_reb')"
    else
      d_rows=$(R "$dr" jj log -r 'divergent()' --no-graph -T 'commit_id.short() ++ " " ++ diff.files().map(|f| f.path()).join(",") ++ "\n"' 2>/dev/null)
      d_kept=$(printf '%s\n' "$d_rows" | awk '$2 == "next.txt" {print $1}')
      d_other=$(printf '%s\n' "$d_rows" | awk 'NF && $2 != "next.txt" {print $1}')
      d_fill() { sed -e "s/<kept-commit-id>/$d_kept/" -e "s/<other-commit-id>/$d_other/" -e "s/<change-id>/$d_t/"; }
      R "$dr" bash -c "$(printf '%s' "$d_drop" | d_fill)" >/dev/null 2>&1
      R "$dr" bash -c "$(printf '%s' "$d_reb" | d_fill)" >/dev/null 2>&1
      d_after="$(R "$dr" jj log -r 'divergent()' --no-graph -T 'change_id.short()' 2>/dev/null)|$(R "$dr" jj log -r @ --no-graph -T 'diff.files().map(|f| f.path()).join(",") ++ " " ++ parents.map(|p| p.change_id().short()).join(",")' 2>/dev/null)"
      if [ "$d_after" = "|next.txt $d_t" ]; then
        ok "abandon.md's divergence fix, run as written, keeps the edited copy on top of the restored change"
      else
        bad "abandon.md's divergence fix ('$d_drop'; '$d_reb') left '$d_after', want '|next.txt $d_t'"
      fi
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

# --- finish.md Option 2, run AS WRITTEN. Every fenced command in steps 2-4 is
# lifted out of the file and executed — the trunk-bookmark name read, the
# preview of what the merge brings in, the rebase, the bookmark move and step
# 4's check — so these scenarios check the prose rather than a hand-written
# stand-in for it. `<target>` and
# `<trunk-bookmark>` are filled in the way the model fills them in, the name
# from the prose's own name read.
o2=$(section "$FIN" '### Option 2' '### Option 3' \
  | awk '/^[[:space:]]*```/{inb=!inb; next} inb' | sed -e 's/^[[:space:]]*//')
o2_name=$(printf '%s\n' "$o2" | grep -E "^jj log -r 'trunk\(\)'" | head -1)
o2_rebase=$(printf '%s\n' "$o2" | grep -E '^jj rebase' | head -1)
o2_move=$(printf '%s\n' "$o2" | grep -E '^jj bookmark move' | head -1)
# The preview (step 2b) and step 4's check are found by POSITION, the first
# fenced command after their step's label, not by their text: a pattern
# matching the right revset would turn a wrong revset into "missing" instead
# of letting the scenarios below run it and fail on what it prints.
o2_after() {
  section "$FIN" '### Option 2' '### Option 3' \
    | awk -v lbl="$1" '$0 ~ lbl {s=1} s&&/^[[:space:]]*```/{if(inb){exit}; inb=1; next} s&&inb' \
    | sed -e 's/^[[:space:]]*//' | head -1
}
o2_brings=$(o2_after '^[[:space:]]*b[.] ')
o2_check=$(o2_after '^4[.] ')
for o2_part in "trunk-bookmark name read:$o2_name" "step-2b preview:$o2_brings" \
               "jj rebase:$o2_rebase" "jj bookmark move:$o2_move" "step-4 check:$o2_check"; do
  case "$o2_part" in
    *:) bad "finish.md Option 2 has no fenced ${o2_part%:} command to run" ;;
  esac
done
o2_read_name() {   # $1 repo — the trunk bookmark's name, read as the prose reads it
  if [ -n "$o2_name" ]; then R "$1" bash -c "$o2_name" 2>/dev/null; else printf 'main\n'; fi
}
o2_cmd() { printf '%s' "$1" | sed -e "s/<target>/$2/g" -e "s/<trunk-bookmark>/$o2_bm/g"; }
o2_id() { R "$1" jj log -r "$2" --no-graph -T 'change_id.short()' 2>/dev/null; }
# LC_ALL=C: the CI macOS leg sorts case-insensitively (README.md after a.txt)
o2_files() { R "$1" jj file list -r "$2" 2>/dev/null | LC_ALL=C sort | tr '\n' ' '; }
o2_origin() {   # $1 repo, $2 "colocated" or not: a file:// origin with `main` pushed
  if [ "${2:-}" = colocated ]; then
    R "$1" jj git init . >/dev/null 2>&1          # colocates by default (0.43+)
  else
    R "$1" jj git init . --no-colocate >/dev/null 2>&1
  fi
  ( cd "$1" && env -i PATH="$PATH" HOME="$1/home" TERM=dumb git init --bare --quiet origin.git )
  R "$1" jj git remote add origin "$1/origin.git" >/dev/null 2>&1
  printf 'base\n' > "$1/cwd/README.md"
  R "$1" jj describe -m "Initial commit" >/dev/null 2>&1
  R "$1" jj bookmark create main -r @ >/dev/null 2>&1
  R "$1" jj git push --bookmark main >/dev/null 2>&1
}

# (A) The scenario Option 2 exists for: trunk moved since the work began (the
# reason step 1 fetches), the work is a stack of two changes, and `@` is the
# empty change `jj commit` leaves on top of the target — which Step 1 calls the
# common case.
#
# What must hold afterwards is what a merge means: the trunk bookmark carries
# EVERY change in the stack plus the upstream work, and the working copy still
# sits on top of it. `jj rebase -r` failed both. It moves the target alone, so
# the bookmark move left the bottom of the stack out of trunk, and it re-parents
# the target's descendants onto the target's OLD parent, stranding `@` off trunk
# with the merged files reading as missing on disk.
fr=$(new_repo); o2_origin "$fr"
# Upstream's commit is made first and published LAST, so `@` never has to move:
# an empty, undescribed `@` is discarded the moment you leave it, and editing
# back to it then fails silently — the scenario would quietly stop having `@`
# on top of the work at all.
R "$fr" jj new main -m "Upstream work" >/dev/null 2>&1; printf 'up\n' > "$fr/cwd/up.txt"
f_up=$(o2_id "$fr" @)
R "$fr" jj new main -m "A: first half" >/dev/null 2>&1;  printf 'a\n' > "$fr/cwd/a.txt"
R "$fr" jj new -m "B: second half" >/dev/null 2>&1;      printf 'b\n' > "$fr/cwd/b.txt"
f_target=$(o2_id "$fr" @)
R "$fr" jj new >/dev/null 2>&1                          # what `jj commit` leaves
f_wc=$(o2_id "$fr" @)
R "$fr" jj bookmark set main -r "$f_up" >/dev/null 2>&1
R "$fr" jj git push --bookmark main >/dev/null 2>&1      # trunk has moved
if [ "$(o2_id "$fr" "$f_target+")" != "$f_wc" ] || [ "$(o2_id "$fr" 'trunk()')" != "$f_up" ]; then
  bad "scaffold: @ is not an empty child of the target, or trunk() did not move — Option 2 untested"
fi
o2_bm=$(o2_read_name "$fr")
if [ -z "$o2_name" ]; then :
elif [ "$o2_bm" = main ]; then
  ok "finish.md Option 2's name read prints the trunk bookmark's bare name"
else
  bad "finish.md Option 2's name read printed '$o2_bm', want 'main'"
fi
if [ -n "$o2_brings" ]; then
  f_brings=$(R "$fr" bash -c "$(o2_cmd "$o2_brings" "$f_target")" 2>/dev/null)
  if printf '%s\n' "$f_brings" | grep -q 'A: first half' && printf '%s\n' "$f_brings" | grep -q 'B: second half'; then
    ok "finish.md Option 2's preview lists every change in the stack"
  else
    bad "finish.md Option 2's preview did not list both halves of the stack: $(printf '%s' "$f_brings" | tr '\n' '|')"
  fi
fi
R "$fr" bash -c "$(o2_cmd "$o2_rebase" "$f_target")" >/dev/null 2>&1
R "$fr" bash -c "$(o2_cmd "$o2_move" "$f_target")" >/dev/null 2>&1
f_main=$(o2_files "$fr" main)
f_disk=$(cd "$fr/cwd" && ls a.txt b.txt up.txt 2>/dev/null | tr '\n' ' ')
if [ "$f_main" = "README.md a.txt b.txt up.txt " ] && [ "$f_disk" = "a.txt b.txt up.txt " ]; then
  ok "finish.md Option 2 merges the whole stack into trunk and keeps @ on top"
else
  bad "finish.md Option 2 left main with [$f_main] and the working copy with [$f_disk]; want every change in main and @ on top of it"
fi
if [ -n "$o2_check" ]; then
  f_check=$(R "$fr" bash -c "$(o2_cmd "$o2_check" "$f_target")" 2>/dev/null)
  if [ "$f_check" = "$f_target" ]; then
    ok "finish.md Option 2 step 4 prints the target's change ID after a real fast-forward"
  else
    bad "finish.md Option 2 step 4 printed '$f_check' after a real fast-forward, want '$f_target'"
  fi
fi

# (B) The local trunk bookmark AHEAD of the remote: an earlier Option 2 merged
# feat1 into it and nobody pushed (step 5: "Push only if the user asks"). The
# next piece of work starts from trunk(), as the WorktreeCreate hook and Option
# 1's `jj new trunk()` both start it, so it sits BESIDE feat1. trunk() is the
# REMOTE bookmark and still names the old base; rebasing onto it and then
# moving `main` to the target moved `main` sideways, and feat1 fell out of
# trunk. jj 0.48 only warns about a backwards or sideways move and exits 0.
# Measured 2026-12-15.
br=$(new_repo); o2_origin "$br"
R "$br" jj new main -m "feat1: merged locally, never pushed" >/dev/null 2>&1; printf 'f1\n' > "$br/cwd/f1.txt"
R "$br" jj bookmark move main --to @ >/dev/null 2>&1
R "$br" jj new 'trunk()' -m "feat2" >/dev/null 2>&1; printf 'f2\n' > "$br/cwd/f2.txt"
b_target=$(o2_id "$br" @)
R "$br" jj new >/dev/null 2>&1
R "$br" jj git fetch >/dev/null 2>&1                                     # step 1
if [ "$(o2_id "$br" 'trunk()')" = "$(o2_id "$br" main)" ] || [ "$(o2_files "$br" main)" != "README.md f1.txt " ]; then
  bad "scaffold: local main is not ahead of trunk() with feat1 — Option 2's ahead case untested"
fi
o2_bm=$(o2_read_name "$br")
if [ -z "$o2_name" ]; then :
elif [ "$o2_bm" = main ]; then
  ok "finish.md Option 2's name read prints the bare name with the local bookmark ahead of the remote"
else
  bad "finish.md Option 2's name read printed '$o2_bm' with the local bookmark ahead, want 'main'"
fi
R "$br" bash -c "$(o2_cmd "$o2_rebase" "$b_target")" >/dev/null 2>&1
R "$br" bash -c "$(o2_cmd "$o2_move" "$b_target")" >/dev/null 2>&1
b_main=$(o2_files "$br" main)
if [ "$b_main" = "README.md f1.txt f2.txt " ]; then
  ok "finish.md Option 2 keeps an earlier unpushed local merge in trunk (local bookmark ahead of trunk())"
else
  bad "finish.md Option 2 left main with [$b_main] when the local bookmark was ahead of trunk(); want README.md f1.txt f2.txt — the bookmark went sideways"
fi
# Still unpushed, the next piece of work starts on top of the merged bookmark.
# Step 2b's preview must list that work alone: feat1 and feat2 are already in
# trunk, though a preview against trunk() (the remote) would list them as new.
if [ -n "$o2_brings" ]; then
  R "$br" jj new main -m "feat3" >/dev/null 2>&1; printf 'f3\n' > "$br/cwd/f3.txt"
  b3_target=$(o2_id "$br" @)
  b_brings=$(R "$br" bash -c "$(o2_cmd "$o2_brings" "$b3_target")" 2>/dev/null)
  if printf '%s\n' "$b_brings" | grep -q 'feat3' && ! printf '%s\n' "$b_brings" | grep -qE 'feat1|feat2'; then
    ok "finish.md Option 2's preview lists the new work and not earlier merges already on the bookmark"
  else
    bad "finish.md Option 2's preview over an unpushed local merge printed: $(printf '%s' "$b_brings" | tr '\n' '|')"
  fi
fi

# (C) The bookmark moved by someone else between the rebase and the move —
# another workspace finishing its own Option 2. Step 3 must refuse rather than
# move `main` sideways onto the target, and step 4's check must then print
# nothing: the refused move still exits 0, so the check is the only signal.
cr=$(new_repo); o2_origin "$cr"
R "$cr" jj new main -m "work" >/dev/null 2>&1; printf 'w\n' > "$cr/cwd/w.txt"
c_target=$(o2_id "$cr" @)
R "$cr" jj new >/dev/null 2>&1
o2_bm=$(o2_read_name "$cr")
R "$cr" bash -c "$(o2_cmd "$o2_rebase" "$c_target")" >/dev/null 2>&1
R "$cr" jj new main --no-edit -m "another workspace's merge" >/dev/null 2>&1
c_other=$(o2_id "$cr" 'main+ ~ ::@')
R "$cr" jj bookmark set main -r "$c_other" >/dev/null 2>&1
if [ -z "$c_other" ] || [ "$(o2_id "$cr" main)" != "$c_other" ]; then
  bad "scaffold: main was not moved to a sibling of the target — Option 2's concurrent case untested"
fi
R "$cr" bash -c "$(o2_cmd "$o2_move" "$c_target")" >/dev/null 2>&1
if [ "$(o2_id "$cr" main)" = "$c_other" ]; then
  ok "finish.md Option 2 step 3 refuses to move the trunk bookmark sideways"
else
  bad "finish.md Option 2 step 3 moved main off another workspace's merge and onto the target (sideways)"
fi
if [ -n "$o2_check" ]; then
  c_check=$(R "$cr" bash -c "$(o2_cmd "$o2_check" "$c_target")" 2>/dev/null)
  if [ -z "$c_check" ]; then
    ok "finish.md Option 2 step 4 prints nothing when the bookmark never reached the target"
  else
    bad "finish.md Option 2 step 4 printed '$c_check' although main never reached the target"
  fi
fi

# (D) Local and remote BOTH moved: an unpushed local merge, and someone else
# pushed to the same bookmark, so step 1's fetch leaves `main` conflicted.
# Rebasing onto trunk() — the remote side alone — succeeded and silently picked
# a side. Naming a conflicted bookmark in a revset is an error, so with the
# local bookmark as the destination Option 2 stops right there, work untouched.
dr=$(new_repo); o2_origin "$dr"
R "$dr" jj new main -m "feat1: merged locally, never pushed" >/dev/null 2>&1; printf 'f1\n' > "$dr/cwd/f1.txt"
R "$dr" jj bookmark move main --to @ >/dev/null 2>&1
R "$dr" jj new 'trunk()' -m "work" >/dev/null 2>&1; printf 'w\n' > "$dr/cwd/w.txt"
d_target=$(o2_id "$dr" @); d_base=$(o2_id "$dr" @-)
R "$dr" jj new >/dev/null 2>&1
R "$dr" jj git clone --no-colocate "$dr/origin.git" "$dr/other" >/dev/null 2>&1
R "$dr" jj -R "$dr/other" bookmark track main@origin >/dev/null 2>&1
R "$dr" jj -R "$dr/other" new main -m "someone else's push" >/dev/null 2>&1
printf 'o\n' > "$dr/other/o.txt"
R "$dr" jj -R "$dr/other" bookmark move main --to @ >/dev/null 2>&1
R "$dr" jj -R "$dr/other" git push --bookmark main >/dev/null 2>&1
R "$dr" jj git fetch >/dev/null 2>&1                                     # step 1
if R "$dr" jj log -r main --no-graph -T '' >/dev/null 2>&1; then
  bad "scaffold: main is not conflicted after the fetch — Option 2's conflicted case untested"
fi
o2_bm=$(o2_read_name "$dr")
if R "$dr" bash -c "$(o2_cmd "$o2_rebase" "$d_target")" >/dev/null 2>&1; then
  bad "finish.md Option 2's rebase succeeded with the trunk bookmark conflicted — it picked a side silently"
elif [ "$(o2_id "$dr" "$d_target-")" = "$d_base" ]; then
  ok "finish.md Option 2's rebase errors on a conflicted trunk bookmark and leaves the work where it was"
else
  bad "finish.md Option 2's rebase failed on a conflicted trunk bookmark but still moved the work"
fi

# (F) A PR bookmark on trunk()'s commit — Option 1 pushed `feat0`, then main
# was fast-forwarded to it and pushed. A name read over every remote bookmark
# printed `feat0` before `main` (sorted by name), and running steps 2-4 with
# `feat0` moved the PR bookmark and step 4 reported success. Only names that
# trunk()'s own definition mentions may come back.
if [ -n "$o2_name" ]; then
  pr=$(new_repo); o2_origin "$pr"
  R "$pr" jj bookmark create feat0 -r main >/dev/null 2>&1
  R "$pr" jj git push --bookmark feat0 >/dev/null 2>&1
  if [ "$(R "$pr" jj log -r 'trunk()' --no-graph -T 'remote_bookmarks.map(|b| b.name()).join(",")' 2>/dev/null)" != "feat0,main" ]; then
    bad "scaffold: feat0@origin is not on trunk()'s commit beside main@origin — the PR-bookmark name read is untested"
  elif [ "$(o2_read_name "$pr")" = main ]; then
    ok "finish.md Option 2's name read leaves out a PR bookmark pushed to trunk()'s commit"
  else
    bad "finish.md Option 2's name read printed '$(o2_read_name "$pr" | tr '\n' '|')' with feat0@origin on trunk()'s commit, want 'main'"
  fi
fi

# (G) No local trunk bookmark at all, only the remote one. The rebase must fail
# (jj then hints at `main@origin` — following that hint is the original bug,
# which is why the prose forbids it) and leave the work where it was.
hr=$(new_repo); o2_origin "$hr"
R "$hr" jj bookmark untrack main@origin >/dev/null 2>&1
R "$hr" jj bookmark delete main >/dev/null 2>&1
R "$hr" jj new 'trunk()' -m "work" >/dev/null 2>&1; printf 'w\n' > "$hr/cwd/w.txt"
h_target=$(o2_id "$hr" @); h_base=$(o2_id "$hr" @-)
R "$hr" jj new >/dev/null 2>&1
if R "$hr" jj log -r main --no-graph -T '' >/dev/null 2>&1 || [ -z "$(o2_id "$hr" 'main@origin')" ]; then
  bad "scaffold: a local main still exists, or main@origin is gone — the no-local-bookmark case is untested"
fi
o2_bm=main
if R "$hr" bash -c "$(o2_cmd "$o2_rebase" "$h_target")" >/dev/null 2>&1; then
  bad "finish.md Option 2's rebase succeeded with no local trunk bookmark"
elif [ "$(o2_id "$hr" "$h_target-")" = "$h_base" ]; then
  ok "finish.md Option 2's rebase errors with no local trunk bookmark and leaves the work where it was"
else
  bad "finish.md Option 2's rebase failed with no local trunk bookmark but still moved the work"
fi

# (H) The bookmark already PAST the target: another workspace built on this
# work and merged first. Step 3 must not move the bookmark backwards, and step
# 4 must report the work as in trunk. Checking `<trunk-bookmark> & <target>`
# reported "the merge did not happen" here.
ir=$(new_repo); o2_origin "$ir"
R "$ir" jj new main -m "work" >/dev/null 2>&1; printf 'w\n' > "$ir/cwd/w.txt"
i_target=$(o2_id "$ir" @)
R "$ir" jj new >/dev/null 2>&1
o2_bm=$(o2_read_name "$ir")
R "$ir" bash -c "$(o2_cmd "$o2_rebase" "$i_target")" >/dev/null 2>&1
R "$ir" jj new "$i_target" --no-edit -m "built on the work, merged elsewhere" >/dev/null 2>&1
i_past=$(o2_id "$ir" "$i_target+ ~ ::@")
R "$ir" jj bookmark set main -r "$i_past" >/dev/null 2>&1
if [ -z "$i_past" ] || [ "$(o2_id "$ir" main)" != "$i_past" ]; then
  bad "scaffold: main was not moved past the target — Option 2's already-merged case untested"
fi
R "$ir" bash -c "$(o2_cmd "$o2_move" "$i_target")" >/dev/null 2>&1
if [ "$(o2_id "$ir" main)" = "$i_past" ]; then
  ok "finish.md Option 2 step 3 never moves the trunk bookmark backwards"
else
  bad "finish.md Option 2 step 3 moved main backwards from a merge built on the target"
fi
if [ -n "$o2_check" ]; then
  i_check=$(R "$ir" bash -c "$(o2_cmd "$o2_check" "$i_target")" 2>/dev/null)
  if [ "$i_check" = "$i_target" ]; then
    ok "finish.md Option 2 step 4 reports the work as in trunk when the bookmark is past the target"
  else
    bad "finish.md Option 2 step 4 printed '$i_check' with the bookmark past the target, want '$i_target'"
  fi
fi

# (E) The name read in a COLOCATED repo, where trunk()'s commit also carries
# `main@git`: a template over every remote bookmark printed `main` twice.
if [ -n "$o2_name" ]; then
  gr=$(new_repo); o2_origin "$gr" colocated
  if [ ! -d "$gr/cwd/.git" ]; then
    bad "scaffold: jj git init did not colocate — the colocated name read is untested"
  elif [ "$(o2_read_name "$gr")" = main ]; then
    ok "finish.md Option 2's name read prints one bare name in a colocated repo"
  else
    bad "finish.md Option 2's name read printed '$(o2_read_name "$gr" | tr '\n' '|')' in a colocated repo, want 'main'"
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

# --- undo.md: the op log is REPO-GLOBAL — one per repo, shared by every
# workspace — so "the newest non-snapshot entry" is whichever workspace acted
# last. Measured 2026-12-15 on 0.48: run from workspace A after B described its
# own change, that rule reverted B's description and left A's regret in place.
# The prose now scopes the pick by `workspace_name`, which only works if the
# Context's "This workspace" line prints the name in the SAME form the op JSON
# carries it: the op TEMPLATE renders `default@` where `json(self)` says
# `default`, a mismatch that would silently match nothing. Both Context lines
# run as written, and b does five things after A's regret, so A's entry also
# has to survive the Context's --limit.
u_ws=$(grep -m1 'This workspace' "$UNDO" | sed -e 's/^[^!]*!`//' -e 's/`[^`]*$//')
if [ -z "$u_ws" ]; then
  bad "undo.md has no 'This workspace' Context line — step 1 cannot tell this workspace's entries from another's"
else
  # A repo with ONE workspace first, the common case. The line's first form,
  # `working_copies` on @, lists nothing until a second workspace exists, so
  # the filter matched no entry at all (caught in review, 2026-12-15).
  u1=$(new_repo)
  R "$u1" jj git init . --no-colocate >/dev/null 2>&1
  R "$u1" jj describe -m "only" >/dev/null 2>&1
  u1_me=$(R "$u1" bash -c "$u_ws" 2>/dev/null)
  u1_ws=$(R "$u1" bash -c "$u_ctx" 2>/dev/null | jq -r 'select(.is_snapshot == false) | .workspace_name' 2>/dev/null | head -1)
  if [ -n "$u1_me" ] && [ "$u1_me" = "$u1_ws" ]; then
    ok "undo.md: with a single workspace, the 'This workspace' line matches the op log's workspace_name ('$u1_me')"
  else
    bad "undo.md: with a single workspace, the 'This workspace' line printed '$u1_me' but the op log says '$u1_ws'"
  fi

  uw=$(new_repo)
  R "$uw" jj git init . --no-colocate >/dev/null 2>&1
  R "$uw" jj workspace add ../b --name b >/dev/null 2>&1
  printf 'a\n' > "$uw/cwd/a.txt"
  R "$uw" jj describe -m "A: right" >/dev/null 2>&1
  R "$uw" jj describe -m "A: oops" >/dev/null 2>&1
  printf 'b\n' > "$uw/b/b.txt"
  RD "$uw" b jj describe -m "B: its work" >/dev/null 2>&1
  RD "$uw" b jj bookmark create b-feat -r @ >/dev/null 2>&1
  RD "$uw" b jj new >/dev/null 2>&1
  printf 'b2\n' > "$uw/b/b2.txt"                  # B's own snapshot entry, newer than A's regret
  RD "$uw" b jj describe -m "B: more" >/dev/null 2>&1
  RD "$uw" b jj bookmark create b-more -r @ >/dev/null 2>&1
  uw_me=$(R "$uw" bash -c "$u_ws" 2>/dev/null)
  R "$uw" bash -c "$u_ctx" > "$uw/ctx.jsonl" 2>/dev/null
  uw_naive=$(jq -r 'select(.is_snapshot == false) | .workspace_name' "$uw/ctx.jsonl" 2>/dev/null | head -1)
  uw_pick=$(jq -r --arg me "$uw_me" 'select(.is_snapshot == false and .workspace_name == $me) | .id' "$uw/ctx.jsonl" 2>/dev/null | head -1)
  if [ "$uw_naive" = b ]; then
    ok "undo.md: the newest non-snapshot entry is another workspace's when it acted last (why step 1 filters)"
  else
    bad "undo.md: the newest non-snapshot entry came from '$uw_naive', not b — the fixture no longer shows the cross-workspace hazard"
  fi
  if [ -z "$uw_pick" ]; then
    bad "undo.md: no Context entry has workspace_name '$uw_me' (the 'This workspace' line) — the names differ in form, or A's entry fell past the --limit"
  else
    R "$uw" jj op revert "$uw_pick" >/dev/null 2>&1
    uw_st="$(R "$uw" jj log --ignore-working-copy -r @ --no-graph -T 'description.first_line()' 2>/dev/null)|$(R "$uw" jj log --ignore-working-copy -r b-feat --no-graph -T 'description.first_line()' 2>/dev/null)|$(R "$uw" jj log --ignore-working-copy -r b-more --no-graph -T 'description.first_line()' 2>/dev/null)|$(R "$uw" jj log --ignore-working-copy -r 'divergent()' --no-graph -T 'change_id.short()' 2>/dev/null)"
    if [ "$uw_st" = "A: right|B: its work|B: more|" ]; then
      ok "undo.md: the newest entry from THIS workspace reverts A's regret and leaves B's later work alone"
    else
      bad "undo.md: reverting this workspace's newest entry left '$uw_st', want 'A: right|B: its work|B: more|'"
    fi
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

# --- finish.md Option 4, run AS WRITTEN (#135, then 2026-12-15). Option 4 used
# to capture an op id BEFORE abandoning and hand back `jj op restore <id>`. The
# op log is repo-global, so that restore rewinds every workspace: measured on
# 0.48, it took a second workspace's later commit and bookmark away with the
# spike it brought back. Option 4 now reverts the one operation that did the
# damage. Each arm runs Option 4's own capture and hand-back lines.
#
#   unpushed  the spike carries an edit jj never snapshotted (the abandon's own
#             snapshot must catch it), workspace b commits afterwards, and A
#             runs one more command before recovering. Want: the spike back
#             with both files, b's commit and bookmark intact, nothing divergent.
#   pushed    abandon, then pushing the deletion destroys the remote copy.
#             The hand-back plus its re-publish line must put the branch back
#             ON THE REMOTE — ground truth is the remote, not jj's belief about
#             it; the old bare restore left jj believing the remote still had it.
o4=$(section "$FIN" '### Option 4' '## Step 5')
o4_cap=$(printf '%s\n' "$o4" | awk '/^[[:space:]]*```/{inb=!inb; next} inb' | sed 's/^[[:space:]]*//' | grep -m1 '^jj op log -n 1')
o4_back=$(printf '%s\n' "$o4" | grep -m1 'If you want it back:' | sed 's/^.*If you want it back:[[:space:]]*//')
o4_pub=$(printf '%s\n' "$o4" | grep -m1 'then re-publish:' | sed 's/^.*then re-publish:[[:space:]]*//')
if [ -z "$o4_cap" ] || [ -z "$o4_back" ] || [ -z "$o4_pub" ]; then
  bad "finish.md Option 4 lacks a fenced 'jj op log -n 1' capture, an 'If you want it back:' line or a 'then re-publish:' line"
else
  f4=$(new_repo)
  R "$f4" jj git init . --no-colocate >/dev/null 2>&1
  printf 'base\n' > "$f4/cwd/README.md"
  R "$f4" jj describe -m "Initial commit" >/dev/null 2>&1
  R "$f4" jj bookmark create main -r @ >/dev/null 2>&1
  R "$f4" jj new main >/dev/null 2>&1
  R "$f4" jj workspace add ../b --name b >/dev/null 2>&1
  printf 'spike\n' > "$f4/cwd/spike.txt"
  R "$f4" jj describe -m "Experimental spike" >/dev/null 2>&1
  R "$f4" jj log -r @ >/dev/null 2>&1             # settle the op log...
  printf 'late\n' > "$f4/cwd/late.txt"            # ...then edit, unsnapshotted
  f4_t=$(R "$f4" jj log --ignore-working-copy -r @ --no-graph -T 'change_id.short()')
  R "$f4" jj abandon "$f4_t" >/dev/null 2>&1
  f4_cap=$(R "$f4" bash -c "$o4_cap" 2>/dev/null)
  case "$f4_cap" in
    *" abandon commit "*) ok "finish.md Option 4's capture, run straight after the abandon, names the abandon itself" ;;
    *) bad "finish.md Option 4's capture printed '$f4_cap' — want '<id> abandon commit …'" ;;
  esac
  printf 'b\n' > "$f4/b/b.txt"
  RD "$f4" b jj describe -m "B: later work" >/dev/null 2>&1
  RD "$f4" b jj bookmark create b-feat -r @ >/dev/null 2>&1
  R "$f4" jj describe -m "A: moved on" >/dev/null 2>&1
  R "$f4" bash -c "$(printf '%s' "$o4_back" | sed "s/<id>/${f4_cap%% *}/")" >/dev/null 2>&1
  f4_st="$(R "$f4" jj log --ignore-working-copy -r "$f4_t" --no-graph -T 'diff.files().map(|f| f.path()).join(",")' 2>/dev/null)|$(R "$f4" jj log --ignore-working-copy -r b-feat --no-graph -T 'description.first_line()' 2>/dev/null)|$(R "$f4" jj log --ignore-working-copy -r 'divergent()' --no-graph -T 'change_id.short()' 2>/dev/null)"
  if [ "$f4_st" = "late.txt,spike.txt|B: later work|" ]; then
    ok "finish.md Option 4's hand-back, run as written, recovers the spike (unsnapshotted edit included) and leaves another workspace's later work alone"
  else
    bad "finish.md Option 4's hand-back '$o4_back' left '$f4_st', want 'late.txt,spike.txt|B: later work|'"
  fi

  # The bare remote MUST live outside the work tree. With origin.git inside it,
  # jj tracks the remote's own files as content and a recovery that rewinds the
  # repo rewinds the remote too — every arm then "succeeds" and the assertion
  # silently inverts.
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
  p_t=$(R "$pr" jj log -r @ --no-graph -T 'change_id.short()')
  R "$pr" jj abandon "$p_t" >/dev/null 2>&1
  p_cap=$(R "$pr" bash -c "$o4_cap" 2>/dev/null)
  R "$pr" jj git push --bookmark pushed-spike >/dev/null 2>&1   # push the deletion: destroy the remote copy
  R "$pr" bash -c "$(printf '%s' "$o4_back" | sed "s/<id>/${p_cap%% *}/")" >/dev/null 2>&1
  R "$pr" bash -c "$(printf '%s' "$o4_pub" | sed 's/<name>/pushed-spike/')" >/dev/null 2>&1
  if ( env -i PATH="$PATH" HOME="$pr/home" TERM=dumb \
       git --git-dir="$pr/origin.git" show-ref --quiet refs/heads/pushed-spike ); then
    ok "finish.md Option 4's hand-back + re-publish puts a deleted pushed bookmark back on the remote"
  else
    bad "finish.md Option 4's hand-back + re-publish left the remote without pushed-spike ('$o4_back' / '$o4_pub')"
  fi
fi

# --- finish.md Option 1, where the repo deletes head branches on merge. The
# fetch itself abandons the change, so the prose keeps a way back in case (b)
# finds the squash-merge lost the work. Two earlier forms were wrong:
#   `jj op restore <id>` rewinds every workspace, and jj's record of the
#     remote, so the re-push answered "Nothing changed." over a remote with no
#     branch.
#   `jj op revert <fetch> --what repo` (caught in review, 2026-12-15): the
#     fetch that dropped the branch also fast-forwarded local trunk to the
#     squash-merge, and reverting it moved trunk BACK, behind trunk@origin. A
#     later fetch does not repair that, and Option 2 then pushed it sideways
#     over the merge.
# The way back is now a bookmark on the commit id captured before the fetch.
# The fixture is realistic on purpose: upstream, from its own clone, moves main
# AND deletes the branch, so the one fetch does both. Three arms: as written;
# the fetch revert, whose damage to trunk is the reason for the change; and the
# name already taken locally (caught in review, 2026-12-15), where
# `jj bookmark create` refuses and its hint, `jj bookmark set`, would move
# someone else's bookmark, so the prose creates `<name>-recovered` instead.
o1=$(section "$FIN" '### Option 1' '### Option 2')
o1_cid=$(printf '%s\n' "$o1" | awk '/^[[:space:]]*```/{inb=!inb; next} inb' | sed 's/^[[:space:]]*//' | grep -m1 "^jj log -r <target> --no-graph -T 'commit_id")
o1_back=$(printf '%s\n' "$o1" | grep -o 'jj bookmark create <name> -r <commit-id>[^`]*' | head -1)
o1_alt=$(printf '%s\n' "$o1" | grep -o 'jj bookmark create <name>-recovered -r <commit-id>' | head -1)
if [ -z "$o1_cid" ] || [ -z "$o1_back" ] || [ -z "$o1_alt" ]; then
  bad "finish.md Option 1 lacks the fenced commit-id capture, a 'jj bookmark create <name> -r <commit-id>' way back, or its '<name>-recovered' fallback"
else
  for mode in as-written revert-fetch name-taken; do
    o1r=$(new_repo)
    R "$o1r" jj git init . --no-colocate >/dev/null 2>&1
    ( cd "$o1r" && env -i PATH="$PATH" HOME="$o1r/home" TERM=dumb git init --bare --quiet origin.git )
    R "$o1r" jj git remote add origin "$o1r/origin.git" >/dev/null 2>&1
    printf 'base\n' > "$o1r/cwd/README.md"
    R "$o1r" jj describe -m "Initial commit" >/dev/null 2>&1
    R "$o1r" jj bookmark create main -r @ >/dev/null 2>&1
    R "$o1r" jj git push --bookmark main >/dev/null 2>&1
    R "$o1r" jj new main >/dev/null 2>&1
    printf 'feature\n' > "$o1r/cwd/feature.txt"
    R "$o1r" jj describe -m "The feature" >/dev/null 2>&1
    R "$o1r" jj bookmark create feat -r @ >/dev/null 2>&1
    R "$o1r" jj git push --bookmark feat >/dev/null 2>&1
    o1_t=$(R "$o1r" jj log -r @ --no-graph -T 'change_id.short()')
    o1_c=$(R "$o1r" bash -c "$(printf '%s' "$o1_cid" | sed "s/<target>/$o1_t/")" 2>/dev/null)
    # upstream, from its own clone: squash-merge WITHOUT the work, delete the branch
    R "$o1r" jj git clone "$o1r/origin.git" ../up >/dev/null 2>&1
    RD "$o1r" up jj bookmark track main@origin feat@origin >/dev/null 2>&1
    RD "$o1r" up jj new main -m "The feature (#1) — the squash lost it" >/dev/null 2>&1
    RD "$o1r" up jj bookmark set main -r @ >/dev/null 2>&1
    RD "$o1r" up jj git push --bookmark main >/dev/null 2>&1
    RD "$o1r" up jj bookmark delete feat >/dev/null 2>&1
    RD "$o1r" up jj git push --deleted >/dev/null 2>&1
    R "$o1r" jj git fetch >/dev/null 2>&1            # step (a): trunk moves, the branch goes
    o1_trunk() {
      if [ "$(R "$o1r" jj log -r main --no-graph -T 'commit_id' 2>/dev/null)" = \
           "$(R "$o1r" jj log -r main@origin --no-graph -T 'commit_id' 2>/dev/null)" ]; then echo current; else echo behind; fi
    }
    if R "$o1r" jj log -r "$o1_t" --no-graph -T 'change_id.short()' >/dev/null 2>&1 \
       || [ "$(R "$o1r" jj log -r main --no-graph -T 'description.first_line()' 2>/dev/null)" != "The feature (#1) — the squash lost it" ]; then
      bad "scaffold ($mode): the fetch should both drop the change and move main to the squash-merge — it did not"
      continue
    fi
    o1_pushname=feat
    if [ "$mode" = as-written ]; then
      R "$o1r" bash -c "$(printf '%s' "$o1_back" | sed -e 's/<name>/feat/' -e "s/<commit-id>/$o1_c/")" >/dev/null 2>&1
    elif [ "$mode" = name-taken ]; then
      R "$o1r" jj bookmark create feat -r main >/dev/null 2>&1     # someone else holds the name now
      if R "$o1r" bash -c "$(printf '%s' "$o1_back" | sed -e 's/<name>/feat/' -e "s/<commit-id>/$o1_c/")" >/dev/null 2>&1; then
        o1_refused=no
      else
        o1_refused=yes
      fi
      R "$o1r" bash -c "$(printf '%s' "$o1_alt" | sed -e 's/<name>/feat/' -e "s/<commit-id>/$o1_c/")" >/dev/null 2>&1
      o1_pushname=feat-recovered
    else
      R "$o1r" jj op revert "$(R "$o1r" jj op log -n 1 --no-graph -T 'id.short()')" --what repo >/dev/null 2>&1
    fi
    o1_files=$(R "$o1r" jj log -r "$o1_t" --no-graph -T 'diff.files().map(|f| f.path()).join(",")' 2>/dev/null)
    o1_tr=$(o1_trunk)
    R "$o1r" jj git push --bookmark "$o1_pushname" >/dev/null 2>&1
    if ( env -i PATH="$PATH" HOME="$o1r/home" TERM=dumb \
         git --git-dir="$o1r/origin.git" show-ref --quiet "refs/heads/$o1_pushname" ); then
      o1_landed=yes
    else
      o1_landed=no
    fi
    if [ "$mode" = as-written ]; then
      if [ "$o1_files|$o1_tr|$o1_landed" = "feature.txt|current|yes" ]; then
        ok "finish.md Option 1's way back ('$o1_back') recovers a change the fetch dropped, leaves trunk current, and re-pushes"
      else
        bad "finish.md Option 1's way back '$o1_back' gave '$o1_files|$o1_tr|$o1_landed', want 'feature.txt|current|yes'"
      fi
    elif [ "$mode" = name-taken ]; then
      o1_feat=$(R "$o1r" jj log -r feat --no-graph -T 'description.first_line()' 2>/dev/null)
      if [ "$o1_refused|$o1_files|$o1_feat|$o1_landed" = "yes|feature.txt|The feature (#1) — the squash lost it|yes" ]; then
        ok "with the name taken, Option 1's create is refused and '$o1_alt' recovers the change, leaves the other bookmark alone, and pushes"
      else
        bad "name taken: refused='$o1_refused' files='$o1_files' feat='$o1_feat' pushed='$o1_landed', want yes / feature.txt / the squash / yes"
      fi
    else
      if [ "$o1_tr" = behind ]; then
        ok "reverting the fetch instead moves local trunk back behind trunk@origin (why finish.md Option 1 doesn't)"
      else
        bad "reverting the fetch now leaves trunk current — finish.md Option 1's reason for avoiding it has gone stale"
      fi
    fi
  done
fi

# --- abandon.md / finish.md Option 4: the capture names the workspace (caught
# in review, 2026-12-15). When another workspace abandons something between
# this workspace's abandon and the capture, the newest entry still reads
# `<id> abandon commit …`, and reverting it brings back the OTHER workspace's
# discard while this one's stays gone. Each capture, run as written, must show
# whose entry it is; and every copy of the template must carry the name.
for cap_src in abandon.md finish.md; do
  if [ "$cap_src" = abandon.md ]; then cap="$ab_cap"; else cap="$o4_cap"; fi
  cw=$(new_repo)
  R "$cw" jj git init . --no-colocate >/dev/null 2>&1
  printf 'base\n' > "$cw/cwd/README.md"
  R "$cw" jj describe -m base >/dev/null 2>&1
  R "$cw" jj new >/dev/null 2>&1
  R "$cw" jj workspace add ../b --name b >/dev/null 2>&1
  printf 'a\n' > "$cw/cwd/a.txt"
  R "$cw" jj describe -m "A spike" >/dev/null 2>&1
  printf 'b\n' > "$cw/b/b.txt"
  RD "$cw" b jj describe -m "B spike" >/dev/null 2>&1
  R "$cw" jj abandon @ >/dev/null 2>&1
  RD "$cw" b jj abandon @ >/dev/null 2>&1
  cw_line=$(R "$cw" bash -c "$cap" 2>/dev/null)
  case "$cw_line" in
    *" b@ "*) ok "$cap_src's capture shows another workspace's abandon as that workspace's (b@), so it cannot pass for this one's" ;;
    *) bad "$cap_src's capture printed '$cw_line' after workspace b abandoned too — it must name the workspace" ;;
  esac
done
cw_bare=$(grep -ho "jj op log -n 1 --no-graph -T '[^']*'" "$CMDS"/*.md | grep -v workspace_name)
if [ -n "$cw_bare" ]; then
  bad "an abandon capture in commands/ omits workspace_name: $cw_bare"
else
  ok "every abandon capture in commands/ prints the operation's workspace"
fi

# --- Pushing a bookmark's deletion names the bookmark (caught in review,
# 2026-12-15). `jj git push --deleted` pushes EVERY deleted bookmark in the
# repo, so it also deletes from the remote a branch that another workspace, or
# an earlier /abandon, discarded locally and kept on the remote on purpose.
# Lint the commands, pin the jj behaviour behind the lint, and run Option 1
# step (e)'s push as written.
pd_hits=$(grep -n 'jj git push --deleted' "$CMDS"/*.md 2>/dev/null)
if [ -n "$pd_hits" ]; then
  bad "a command recommends 'jj git push --deleted', which deletes every deleted bookmark from the remote, not this one: $pd_hits"
else
  ok "no command recommends 'jj git push --deleted'"
fi
pd=$(new_repo)
R "$pd" jj git init . --no-colocate >/dev/null 2>&1
( cd "$pd" && env -i PATH="$PATH" HOME="$pd/home" TERM=dumb git init --bare --quiet origin.git )
R "$pd" jj git remote add origin "$pd/origin.git" >/dev/null 2>&1
printf 'base\n' > "$pd/cwd/README.md"
R "$pd" jj describe -m "Initial commit" >/dev/null 2>&1
R "$pd" jj bookmark create main -r @ >/dev/null 2>&1
R "$pd" jj git push --bookmark main >/dev/null 2>&1
for s in a-spike b-spike; do
  R "$pd" jj new main >/dev/null 2>&1
  printf '%s\n' "$s" > "$pd/cwd/$s.txt"
  R "$pd" jj describe -m "$s" >/dev/null 2>&1
  R "$pd" jj bookmark create "$s" -r @ >/dev/null 2>&1
  R "$pd" jj git push --bookmark "$s" >/dev/null 2>&1
  R "$pd" jj abandon @ >/dev/null 2>&1      # b-spike: discarded here, kept on the remote
done
case "$(R "$pd" jj git push --deleted --dry-run 2>&1)" in
  *b-spike*) ok "'jj git push --deleted' would delete b-spike too (why the commands name the bookmark)" ;;
  *) bad "'jj git push --deleted' no longer pushes every deleted bookmark — the commands' reason for naming it is stale" ;;
esac
o1e=$(printf '%s\n' "$o1" | awk '/^[[:space:]]*```/{inb=!inb; next} inb' | sed 's/^[[:space:]]*//' \
      | grep -A1 '^jj bookmark delete <name>' | sed -n 2p | sed 's/[[:space:]]*#.*$//')
R "$pd" bash -c "$(printf '%s' "$o1e" | sed 's/<name>/a-spike/')" >/dev/null 2>&1
pd_ref() { env -i PATH="$PATH" HOME="$pd/home" TERM=dumb git --git-dir="$pd/origin.git" show-ref --quiet "refs/heads/$1" && echo y || echo n; }
if [ "$(pd_ref a-spike)$(pd_ref b-spike)" = ny ]; then
  ok "finish.md Option 1 step (e)'s push ('$o1e'), run as written, deletes this branch from the remote and no other"
else
  bad "finish.md Option 1 step (e)'s push '$o1e' left a-spike=$(pd_ref a-spike) b-spike=$(pd_ref b-spike) on the remote, want n y"
fi

# --- finish.md reads `jj diff --stat` for "did trunk get it all". On identical
# trees it does not print nothing: it prints `0 files changed, …` (caught in
# review, 2026-12-15). Prose that says "empty output" sends an agent into the
# stop-and-report branch on every clean merge.
ds=$(new_repo)
R "$ds" jj git init . --no-colocate >/dev/null 2>&1
printf 'base\n' > "$ds/cwd/README.md"
R "$ds" jj describe -m base >/dev/null 2>&1
R "$ds" jj new >/dev/null 2>&1
case "$(R "$ds" jj diff --from @- --to @ --stat 2>/dev/null)" in
  *"0 files changed"*) ds_jj=yes ;;
  *) ds_jj=no ;;
esac
if [ "$ds_jj" = yes ] && ! grep -q 'Empty output means trunk' "$FIN" \
   && [ "$(grep -c '`0 files changed`' "$FIN")" -ge 2 ]; then
  ok "finish.md reads a clean '--stat' as '0 files changed', which is what jj prints for identical trees"
else
  bad "jj prints '0 files changed' for identical trees ($ds_jj); finish.md must say so in step 6(b) and Option 1's way back, not 'empty output'"
fi

# --- undo.md: two facts its steps lean on (caught in review, 2026-12-15).
# A new workspace owns NO operation: jj records `add workspace` and the new
# workspace's first commit under the workspace that ran the add, so step 1 must
# know to stop. And reverting a `jj new` after an edit in the new change
# reports success and changes nothing, rather than leaving a divergent change.
uf=$(new_repo)
R "$uf" jj git init . --no-colocate >/dev/null 2>&1
printf 'base\n' > "$uf/cwd/README.md"
R "$uf" jj describe -m base >/dev/null 2>&1
R "$uf" jj workspace add ../b --name b >/dev/null 2>&1
uf_n=$(RD "$uf" b jj op log --ignore-working-copy --limit 50 --no-graph -T 'json(self) ++ "\n"' 2>/dev/null | grep -c '"workspace_name":"b"')
if [ "$uf_n" = 0 ] && grep -q 'this workspace has nothing to undo' "$UNDO"; then
  ok "a new workspace owns no operation, and undo.md says to stop there"
else
  bad "new workspace b owns $uf_n operations (want 0), or undo.md lacks 'this workspace has nothing to undo'"
fi
un=$(new_repo)
R "$un" jj git init . --no-colocate >/dev/null 2>&1
printf 'base\n' > "$un/cwd/README.md"
R "$un" jj describe -m base >/dev/null 2>&1
R "$un" jj new >/dev/null 2>&1
un_op=$(R "$un" jj op log -n 1 --no-graph -T 'id.short()')
un_at=$(R "$un" jj log -r @ --no-graph -T 'change_id.short()')
printf 'e\n' > "$un/cwd/edit.txt"
R "$un" jj status >/dev/null 2>&1
R "$un" jj op revert "$un_op" >/dev/null 2>&1
un_st="$(R "$un" jj log -r @ --no-graph -T 'change_id.short()')|$(R "$un" jj log -r 'divergent()' --no-graph -T 'change_id.short()')|$([ -e "$un/cwd/edit.txt" ] && echo kept)"
if [ "$un_st" = "$un_at||kept" ] && grep -q 'for a `jj new`' "$UNDO"; then
  ok "reverting a 'jj new' after an edit changes nothing, as undo.md step 3 warns"
else
  bad "reverting 'jj new' after an edit gave '$un_st' (want '$un_at||kept'), or undo.md step 3 lacks 'for a \`jj new\`'"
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
