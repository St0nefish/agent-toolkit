# Git Tools

GitHub and Gitea tooling for Claude Code. Platform detection plus blocking
waiters (`git-wait`) for PR merges and CI runs, plus an `sf-ship` orchestrator
that drives the full branch / commit / push / PR / watch / return-to-master
lifecycle in one invocation.

## Installation

```bash
claude plugin install St0nefish/agent-toolkit/git-tools
```

## Components

| Component | Type | Trigger |
|-----------|------|---------|
| `git-tools:git-wait` | Skill (model-triggered) | Any GitHub/Gitea CLI op — background guide pointing the model at `gh`/`gt` directly, plus the platform/wait commands |
| `git-tools:sf-ship` | Skill (model-triggered) | Shorthand workflow prompts like `pr/watch/master/pull`, `branch/commit/pr/watch/master/pull`, `push+pr then watch and master/pull`, or terse `watch` / `merge` |
| `/git-tools:sf-ship` | Slash command (user-invoked) | Explicit invocation of the same orchestrator |

## How it works

**All GitHub/Gitea operations — listing, creating, commenting, merging,
closing, viewing logs, raw API calls — use `gh` or `gt` directly.** There is
no wrapper. GitHub repos use `gh`, Gitea repos use `gt` (the official Gitea CLI);
their flags are close but the JSON field names differ (see the `git-wait` skill
for the verified
command map).

`git-wait` (`scripts/git-wait`) covers only what neither CLI provides on its
own:

- `git-wait platform` — echoes `github` or `gitea` for the current repo's
  origin remote, by matching it against the instances `gt` is logged in to.
- `git-wait pr wait --branch NAME` — blocks until a PR merges, closes, or
  conflicts, or on GitHub a required check fails, with a progress-aware idle
  timeout (idle timeout 5 min, hard ceiling 4h by default; tune with `--idle-timeout`/`--timeout`).
- `git-wait run watch --branch NAME` — blocks until CI finishes, aggregating
  per-job status and dumping failed job logs to stderr (hard ceiling 4h, plus
  a 60s initial delay for CI startup). On GitHub it also waits for every
  required check of the base branch, including ones posted late.

Both waiters are platform-agnostic — the same invocation works whether the
repo detected as `github` or `gitea`.

## What `sf-ship` does

`sf-ship` runs the canonical merge lifecycle, skipping any step that's already complete:

1. Detect the platform once via `git-wait platform`
2. Stage uncommitted changes (asks before staging if there are any)
3. Ensure work is on a feature branch (creates one if you're on master/main)
4. Commit with a structured message
5. Push to origin (sets upstream on first push)
6. Create the PR via `gh pr create` / `gt pr create` (skipped if already exists)
7. On GitHub, arm auto-merge if the base branch has required checks and nothing
   has armed it, so arm-triggered checks start
8. Watch CI via `git-wait run watch` until it passes, fails, or merges
9. Wait for merge via `git-wait pr wait` — an armed GitHub PR merges by itself;
   on Gitea it merges once the required checks are green, unless the workflow
   has its own merge job
10. Watch the post-merge run on the merge commit
11. Return to the default branch, `git pull`, and remove a merged worktree

It also finishes the job after the built-in `/ship`, which never merges: ask it
to merge and clean up.

## Dependencies

| Tool | Required | Purpose |
|------|----------|---------|
| `gh` | Yes* | GitHub CLI |
| `gt` | Yes* | Gitea CLI (the official one, `gitea-cli`) |
| `jq` | Yes | JSON parsing |
| `git` | Yes | Remote URL detection |

*One of `gh` or `gt` is required depending on your remote host.
