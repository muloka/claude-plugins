### Superpowers overrides

When superpowers skills reference git-based workflows, use these jj-native replacements:

| Superpowers skill | Use instead | Why |
|---|---|---|
| `finishing-a-development-branch` | `/finish` | jj-native: bookmarks, `jj git push`, workspace cleanup |

**`subagent-driven-development` runs as superpowers ships it**, in the default workspace, one task at a time. Three things it needs here.

**Its helper scripts shell out to `git`, which is blocked.** Resolve the jj-native replacements once per run (a local checkout of the plugins repo has them at `plugins/workspace-jj/scripts` instead):

```bash
SDD="$(jq -r '[.plugins | to_entries[] | select(.key | startswith("workspace-jj@")) | .value[0].installPath][0] // empty' ~/.claude/plugins/installed_plugins.json 2>/dev/null)/scripts"   # the ENABLED version, from Claude Code's own registry
[ -d "$SDD" ] || SDD=$(ls -d ~/.claude/plugins/cache/*/workspace-jj/*/scripts 2>/dev/null | sort -V | tail -1)   # fallback when there is no registry entry: highest cached version
```

| Superpowers script | Use instead |
|---|---|
| `scripts/sdd-workspace` | `"$SDD/sdd-artifacts" <plan>` — same argv, same stdout, same `.superpowers/sdd/<plan>/` layout |
| `scripts/review-package` | `"$SDD/sdd-review-package" [--evolution-diff] <plan> <BASE> <HEAD> [outfile]` — same sections, plus the guard below |
| `scripts/task-brief` | works as-is; it only shells out to derive its default path, so pass an explicit outfile: `task-brief <plan> <n> "$("$SDD/sdd-artifacts" <plan>)/task-<n>-brief.md"` |

**Record each task's BASE as a change ID.** This is the change-ID rule above, in the one place it bites hardest. A commit ID captured before a review round is stale after it — and a stale commit ID still *resolves*, merely hidden, so `jj diff` returns a plausible review package built against the code as it was **before** the fix and nothing anywhere errors. A reviewer reads it as current and reports clean. `sdd-review-package` rejects a hidden revision outright — except a fix round's own pre-fix copy, where it hands back a `--evolution-diff` rerun instead. Either way the change ID is what should have been recorded in the first place.

**Implementers share the default workspace.** Serial SDD deliberately uses no isolation, so an implementer subagent running `jj describe` or `jj new` moves `@` for the orchestrator too. Dispatch one implementer at a time: that constraint is what makes the shared working copy safe, not an incidental scheduling choice.
