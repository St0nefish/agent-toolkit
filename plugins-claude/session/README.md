# Session

Work session management: two lightweight doors into a shared explore → plan spine,
a heavyweight multi-agent orchestrator, and a wrap-up skill that reviews, sweeps issues, and ships.

## Installation

```bash
claude plugin install St0nefish/agent-toolkit/session
```

**Prerequisite:** `session-end` hands off to `git-tools:sf-ship`, so the `git-tools`
plugin from this marketplace must be installed (declared in `plugin.json`
`dependencies`, so it installs automatically).

## How It Works

The two lightweight doors share one **begin-work spine** — *resolve target →
isolate (worktree by default) → explore (parallel research agents, skipped for
trivial changes) → plan (plan mode) → build and ship the approved scope* — and differ only in **how the work
is chosen**:

- **`/session:session-start`** — the *input-driven* door. You describe what to do; it
  grounds in the current branch state (`git status --short -b`), creates or reuses a
  branch, and runs the spine. If your description references issues (`#42`), it
  links them; otherwise it searches open issues for related ones and offers to
  link any it finds.
- **`/session:session-issue`** — the *discovery* door. It ranks **all** open issues
  (issues labeled `deferred` always sort last), then picks by count: 0 → suggests `session-start`; 1 → starts it;
  2-4 → a multi-select picker; 5 or more → the full ranked list in text, and you
  type the number(s). You can also pass numbers up front (`#127 #125`). Several
  issues share one branch/worktree and one plan.

Both doors always use the lightweight flow and decide worktree vs in-place and
dependency symlinks silently. The heavier multi-agent playbook,
**`/session:session-orchestrate`** (spec → plan → refine → divide → execute → review,
with model tiering and an automated review pass), runs only when you invoke it. It
has its own phases and does not follow the spine; `session-summarize` is a read-only
status view and does not either.

Linked issues are validated (open, not a pull request), and their closing lines are
persisted as `git config branch.<branch>.session-issues` (comma-separated, e.g.
`Closes #12,Fixes #13`) for the PR report, `session-end`, and `session-orchestrate`
to read. When you are already on a feature branch with work, the doors continue it
instead of creating a new one; name collisions with an existing branch or worktree
offer resume or a numeric suffix. After isolation the session is renamed to the
work's name (non-fatal if it fails).

The shared spine lives in [`reference/spine.md`](reference/spine.md); `start` and
`issue` read and execute it so there is one source of truth.

### Branch names

When an issue is linked, the branch uses the issue's type and a slug
(`<type>-<slug>`, e.g. `bug-fix-login-crash`); freeform work uses `wip-<slug>`. In a
worktree (the default), `EnterWorktree` adds its prefix, so the actual branch is
`worktree-<type>-<slug>` (e.g. `worktree-bug-fix-login-crash`). Issues are
auto-closed via `Closes #N` / `Fixes #N` lines in the PR body — the linkage lives
there, not in the branch name.

### Working Without Issues

`/session:session-start` accepts freeform descriptions and creates `wip-<slug>`
branches — no issue tracker required. The `/session:session-end` wrap-up works the
same either way.

## Commands

| Command | Description |
|---------|-------------|
| `/session:session-start` | Start from your description — ground, branch, explore, plan |
| `/session:session-issue` | Rank open issues, pick one or more, then explore and plan |
| `/session:session-orchestrate` | Multi-agent feature workflow: spec → plan → refine → divide → execute → review |
| `/session:session-summarize` | Summarize the current repo state (also auto-triggers) |
| `/session:session-end` | Update docs, finish adjacent work, review + fix (hard gate, skipped only if already reviewed this session), sweep issues, reconsider the inbox (settling items already resolved), offer inbox triage for what is still pending, then review followups (only when the `inbox` plugin is active), summarize the work and caveats and wait for your go, then ship the final unit via `/git-tools:sf-ship` (CI, fix, re-merge) and give a final-state summary |

## Skills (Model-Triggered)

| Skill | Triggers on |
|-------|-------------|
| `session-summarize` | "what was I working on?", "session status", "catch me up", or returning to active work |
| `session-start` | Beginning a new feature, fix, or refactor (not questions or trivial one-off edits) |
| `session-end` | The work is complete and ready to land: "wrap up", "close out", "ready for a PR" |

Only the short `description` of `session-start` / `session-end` is always in context; the
full checklist loads when the skill is invoked, whether by you or by the model. The
Copilot variants (`plugins-copilot/session/commands/`) stay user-invoked only.

## Finalizing: `session-end` vs `git-tools:sf-ship`

`session-end` is a thin wrapper around `git-tools:sf-ship`, and it ships the **last** unit of
the scope (earlier units are landed by the begin-work flow via `sf-ship`). Before handing off it updates
docs, finishes adjacent work, runs a code review + fix pass (a hard gate: skipped only if a review already ran this
session on the current state of the work, never offered as a skip), and sweeps open issues so
resolved ones get `Closes #N` / `Fixes #N` in the PR. The review scales with the change, a triage agent
judges whether findings are real before anything is fixed, and it stops after three review/fix passes to ask you
if significant findings remain. It then stops, before anything is committed or pushed, to
summarize the work and any caveats and ask whether to ship via `AskUserQuestion` (so you can answer from `/rc`); earlier units of a multi-PR scope never stop. `sf-ship` does the rest (commit, PR,
CI, merge, worktree teardown — step 9 of `sf-ship`); afterwards it verifies each resolved issue actually closed and closes any still open. Use `/git-tools:sf-ship` directly when you want only the
lifecycle with no pre-flight.

## Status and Orchestrate State

`session-summarize` runs `scripts/sitrep`, which always shows working-tree changes
together with committed context (unpushed commits and branch commits vs the base),
and adds broader repo activity (active branches, open issues) only when everything
else is empty.

`session-orchestrate` persists its spec, plan, and chunk plan under the git dir
(`$(git rev-parse --git-path session-orchestrate)`: `spec.md`, `plan.md`,
`chunks.json`) so a later session can resume from Plan, Divide, or Execute. It is
user-invoked only; `#N` references passed to it run the spine's issue resolution
first.

## Tests

Script tests live in `tests/session/` at the repo root (`test-branch.sh`,
`test-rename-session.sh`, `test-sitrep.sh`, plus the PR/CI wait suites); run them
with `bash test.sh`.

## Typical Workflow

```text
/session:session-start "add CSV export"   # or /session:session-issue to pick one
  → isolates in a worktree (by default), explores, enters plan mode
  ... implement (left uncommitted) ...
/code-review high --fix                     # optional
/session:session-end                        # docs, review + fix, close issues, then STOP:
                                            # summary + caveats, wait for your go; then
                                            # ship, CI, re-merge if needed, final summary
```

## Branch Type Detection

When starting from an issue, the branch type is inferred from issue labels:

| Labels | Branch prefix |
|--------|--------------|
| `bug`, `fix` | `bug-` |
| `enhancement`, `feature`, `improvement` | `enhancement-` |
| `docs`, `chore`, `refactor`, `maintenance` | `chore-` |
| (none of the above) | `feature-` |

## Dependencies

| Tool | Required | Purpose |
|------|----------|---------|
| `git` | Yes | All branch, commit, and diff operations |
| `gh` | Yes* | GitHub API — issues, PRs, CI |
| `gt` | Yes* | Gitea API — issues, PRs, CI (the official Gitea CLI) |
| `jq` | Yes | JSON processing for `gh`/`gt` output and `git-wait` |

*Either `gh` or `gt` is required depending on your git remote host.

Skills call `gh`/`gt` directly for issue and PR CRUD, listing, comments, merging,
and logs. `git-wait` is bundled as a vendored script in `scripts/` for the two
things neither CLI gives you: platform detection (`git-wait platform`) and blocking
waits for a PR to merge (`git-wait pr wait`) or CI to finish (`git-wait run watch`).
You don't need to install it separately, but you do need the underlying CLI tools.
