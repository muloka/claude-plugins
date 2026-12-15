#!/usr/bin/env bash
set -euo pipefail

# WorktreeRemove hook: forget and remove a jj workspace the create hook made.
#
# Two calling forms:
#   harness:  JSON on stdin — {"worktree_path": ..., "cwd": ...}
#   /finish:  positional — jj-workspace-remove.sh <worktree_path> <cwd>
# The positional form exists because /finish runs this from the MAIN checkout
# after ExitWorktree (the WorktreeRemove hook no longer fires for a worktree the
# session has already left), and a plain two-argument command fits its
# allowed-tools where a stdin pipe would not.
#
# A path outside /tmp/jj-workspaces/<repo>/ (or containing '..') now exits 2
# and removes nothing; the old hook removed whatever it was given.

# Clear the Git worktree registration a vanished workspace left at one path.
#
# jj 0.46+ backs each new workspace of a colocated repo with a Git worktree,
# and `jj workspace forget` unlinks it, but only while <workspace>/.git still
# exists: jj's unlink_worktree returns early otherwise (lib/src/git.rs,
# v0.48.0). A directory that vanished first (/tmp cleared by a reboot, an rm
# before the forget) leaves <git-dir>/worktrees/<id> behind, exit 0, and the
# next `jj workspace add` at that path fails inside `git worktree add`: "is a
# missing but already registered worktree".
#
# This deletes that one entry, as `git worktree prune` would (prune removes
# <git-dir>/worktrees/<id> whole), and only an entry whose gitdir names THIS
# path, whose target is gone, and which is not locked. git itself writes
# `locked` while a worktree is still being created, so a concurrent add is
# safe (and an add killed mid-way leaves `locked` behind; git's own prune
# honours that too, so the name stays blocked until it is unlocked). It leaves
# an emptied worktrees/ dir in place: removing it races another hook's first
# `git worktree add`, which creates it a step before the entry inside it.
# Not `git worktree prune` itself: that sweeps every missing worktree in
# the repo, and these hooks run no git. A non-colocated repo has no worktrees
# dir and a non-git backend has no git root; both return at once.
#
# Kept identical in jj-workspace-create.sh and jj-workspace-remove.sh (the hook
# suite compares them), so the installer's managed-script list stays at three.
#
# $1 = the repo (any of its workspaces), $2 = <repo>/<name> under jj-workspaces/
clear_stale_git_worktree() {
  local gd admin target
  gd=$(jj -R "$1" --ignore-working-copy git root 2>/dev/null) || return 0
  [ -d "$gd/worktrees" ] || return 0
  for admin in "$gd"/worktrees/*; do
    [ -f "$admin/gitdir" ] || continue
    [ ! -e "$admin/locked" ] || continue
    target=$(cat "$admin/gitdir" 2>/dev/null) || continue
    case "$target" in
      */jj-workspaces/"$2"/.git) ;;
      *) continue ;;
    esac
    # jj writes the gitdir relative to the admin entry; git may write it absolute.
    case "$target" in
      /*) ;;
      *) target="$admin/$target" ;;
    esac
    [ ! -e "$target" ] || continue
    rm -rf "$admin"
  done
}

if [ "$#" -ge 2 ]; then
  workspace_path="$1"
  cwd="$2"
elif [ "$#" -eq 1 ]; then
  echo "usage: jj-workspace-remove.sh <worktree_path> <cwd>   (or JSON on stdin)" >&2
  exit 2
else
  input=$(cat)
  workspace_path=$(echo "$input" | jq -r '.worktree_path')
  cwd=$(echo "$input" | jq -r '.cwd')
fi

if [ -z "$workspace_path" ] || [ "$workspace_path" = "null" ]; then
  echo "jj-workspace-remove: no worktree_path given" >&2
  exit 2
fi

# No harness-produced or `jj workspace root` path ever contains '..', so this
# refusal is deliberately over-broad: it exists only to stop a lexical prefix
# match (below) from being defeated by a crafted '../../..' segment.
case "$workspace_path" in
  *..*) echo "jj-workspace-remove: refusing a path containing '..': $workspace_path" >&2
        exit 2 ;;
esac

while [ "${workspace_path%/}" != "$workspace_path" ]; do workspace_path="${workspace_path%/}"; done

# This script ends in `rm -rf`, and since /finish can now supply the path it
# refuses anything that is not a harness workspace. Both /tmp spellings; the
# path must have a <repo>/<name> tail.
case "$workspace_path" in
  /tmp/jj-workspaces/*/*|/private/tmp/jj-workspaces/*/*) ;;
  *) echo "jj-workspace-remove: refusing a path outside /tmp/jj-workspaces/<repo>/: $workspace_path" >&2
     exit 2 ;;
esac

# Registry name = "workspace-" + the path RELATIVE to /tmp/jj-workspaces/<repo>/.
# Not basename: the create hook registers `workspace-<name>` for the full
# name, and EnterWorktree allows slash-separated names (`feat/auth`), so
# basename would forget `workspace-auth` — a miss, swallowed — and then remove
# the directory anyway, leaving a registration that points at nothing.
rel="${workspace_path#/private}"
rel="${rel#/tmp/jj-workspaces/}"
name="${rel#*/}"                      # drop the <repo> segment

# Forget first (a failure here is not fatal — the workspace may already be
# forgotten), then remove the directory. Forgetting while the directory still
# exists is what lets jj unlink the workspace's Git worktree (jj 0.46+, colocated).
jj -R "$cwd" workspace forget "workspace-$name" 2>/dev/null || true
rm -rf "$workspace_path"

# Forget unlinked nothing if the directory was already gone, or if forget
# failed above. Either way Git's registration for this path would outlive the
# workspace and block the name's next create.
clear_stale_git_worktree "$cwd" "$rel"
