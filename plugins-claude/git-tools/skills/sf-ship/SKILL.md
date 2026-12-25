---
name: sf-ship
description: >-
  Drive in-flight work through the whole merge lifecycle on GitHub or Gitea:
  stage, commit, branch, push, open the PR, watch every CI job, wait for the
  merge, watch the post-merge release run, return to the default branch, pull,
  and remove a merged worktree, skipping steps already done.
when_to_use: >-
  Use when the user says "ship it", "send it", "merge it", or shorthand like
  "pr/watch/master/pull", or asks to merge and clean up after the built-in
  /ship. Not a replacement for typing /ship; for the docs, review and
  issue-sweep pass first, use session-end.
allowed-tools: Bash
---

# ship — full merge lifecycle orchestrator

**Purpose.** Take whatever in-progress work exists and drive it through the canonical lifecycle: stage → commit → push → PR → watch CI → wait for merge → watch the post-merge release run → return to default branch → pull → clean up the worktree if one was used. Skip any step that's already done.

**The bar for "shipped" is that CI is finished, not that CI is green.** Two
distinct waits are mandatory and are the two most commonly skipped steps:
every job on the PR (step 6), and every job in whatever runs *after* the merge
(step 8). Reporting success while any job is still in flight is a failure of
this skill, even if everything eventually passes.

**Detect the platform once, then call `gh` or `gt` directly.** There is no
wrapper. Step 1 below calls `git-wait platform` a single time; every later
step that needs a hosted-CLI call branches on that result with an explicit
`github:` block (`gh`) and `gitea:` block (`gt`, the official Gitea CLI). See
the sibling `git-wait` skill for the full gh-vs-gt command map — don't invent
flags beyond what's documented there.

## When to use

Trigger on any shorthand that means "finish this PR":

- `branch/commit/pr/watch/master/pull` (and reorderings)
- `pr/watch/master/pull`
- `watch/master/pull`
- `push+pr, then watch and master/pull`
- `branch/pr/merge/master/pull`
- `send it`, `ship it`, `merge it`, `let's merge that`
- terse single words `watch`, `merge`, `pull` when the surrounding context already involves a PR

If the user explicitly invokes `/git-tools:sf-ship`, use this same procedure.

## After the built-in /ship

`/ship` (typed by the user) commits, opens the PR, reviews it and watches CI, but
never merges, and nothing after the merge is part of it. When the user then asks
to finish, merge or clean up, run this procedure from step 0: the skips pick up
where `/ship` stopped. Note:

- First let `/ship`'s review finish: its fixes committed and pushed (clean tree,
  local `HEAD` equal to the PR head). If it is still fixing, wait, or have the
  user stop the watch and finish the fixes yourself. Committing or arming before
  that ships half a fix, or merges without it.
- Then arm (step 5). `/ship`'s watch cannot arm when acting on its own, so a
  check that needs an armed PR has not run yet.
- While that watch is still running, leave CI fixes to it; do not push competing
  commits. Run steps 6-9 as usual: every job terminal, not only the required
  checks.

`/ship` cannot be started by a skill or the model: never try to call it.

## Procedure

Run these steps in order. **Detect and skip** any step that is already complete; do not redo work.

### 0. Read state

```bash
git status --porcelain=v1 -b
git rev-parse --abbrev-ref HEAD
```

Establish: dirty working tree? on default branch or feature branch? upstream set?

Also detect **whether this checkout is a linked git worktree** — this gates the cleanup in step 9:

```bash
git_dir=$(git rev-parse --git-dir)
git_common_dir=$(git rev-parse --git-common-dir)
# Linked worktree iff the two differ. Normalize with realpath first — on macOS
# /tmp is a symlink to /private/tmp, so a raw string compare can falsely differ.
if [ "$(realpath "$git_dir")" != "$(realpath "$git_common_dir")" ]; then
  echo "linked worktree"   # step 9 cleans it up after a confirmed merge
else
  echo "main checkout"     # step 9 keeps its current behavior
fi
```

This read is non-destructive; it only records context for later.

### 1. Detect platform

```bash
platform=$(bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait platform)
```

`platform` is `github` or `gitea`. Every later step that talks to the hosted
CLI branches on this value once — resolved here, not re-detected per step.

Also resolve the default branch now, since both `github:` and `gitea:` need it later:

```bash
github: default=$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name)
gitea:  default=$(gt repo view --json default_branch --jq .default_branch)
```

### 2. Stage and commit

If there are uncommitted changes:

- Show the user what will be staged (`git status --short` + `git diff --stat`).
- Stage **specific files** by name; never `git add -A` or `git add .` (avoids accidentally including secrets or generated files).
- Write a structured commit message: imperative-mood title (e.g. `feat: add tea CLI classifier`), optional body paragraph for larger changes, optional bullet list of specific changes. Match the repo's existing commit-log style — check `git log --oneline -20` first.

Skip this step if the working tree is clean.

### 3. Ensure feature branch

If on the default branch (`master`/`main`), create a feature branch with a conventional prefix (`feat-`, `fix-`, `chore-`, `docs-`, `refactor-`, `test-`) before pushing:

```bash
git checkout -b <prefix>-<short-description>
```

Skip if already on a non-default branch.

### 4. Push

```bash
git push -u origin HEAD
```

`-u` is needed only on first push; if upstream is already tracked, plain `git push` is fine. If the push fails because the remote has new commits, do not force-push — investigate first (someone else may have pushed; `git pull --rebase`, resolve, retry). Never plain `--force`/`-f`/`+refspec`, and never force to a shared or default branch unless the user explicitly names it; `--force-with-lease` on your own PR branch is fine. "Your own PR branch" means a branch you created this session for this PR and that no one else has pushed to.

### 5. Create PR (if not already open)

Check first:

```bash
github: gh pr list --state open --json number,headRefName \
          --jq --arg b "$(git rev-parse --abbrev-ref HEAD)" '.[] | select(.headRefName==$b) | .number'
gitea:  gt pr list --state open --head "$(git rev-parse --abbrev-ref HEAD)" --json number --jq '.[].number'
```

If no PR exists for the current branch:

```bash
github: gh pr create --title "..." --head "$(git rev-parse --abbrev-ref HEAD)" --base "$default" --body-file - <<'EOF'
## Summary
...

## Test plan
...
EOF

gitea:  gt pr create --title "..." --head "$(git rev-parse --abbrev-ref HEAD)" --base "$default" --body-file - --yes <<'EOF'
## Summary
...

## Test plan
...
EOF
```

Pull a concise title from the most recent commit message; pull the body from the commit body plus a short test plan. Append every line of `$ARGUMENTS` matching `^([Cc]loses|[Ff]ixes) #[0-9]+` verbatim to the PR body (after the test plan) so the linked issues auto-close on merge. `gt pr create --yes` pushes an unpushed branch without prompting, which a non-interactive session needs.

**If a PR already exists** (the idempotency check above found one), the
creation-time append never ran, so reconcile the closing lines now. For each
`^([Cc]loses|[Ff]ixes) #[0-9]+` line in `$ARGUMENTS`, check whether the PR body already
contains it; append only the missing ones (never rewrite or drop existing text):

```bash
# github: fetch the body once, append each missing closing line on its own line,
# then a single edit. $CLOSING = the matching lines from $ARGUMENTS, one per line.
body=$(gh pr view N --json body --jq .body)
new=$body
while IFS= read -r line; do
  [ -n "$line" ] || continue
  printf '%s\n' "$new" | grep -qxF -- "$line" && continue
  new+=$'\n'"$line"
done <<<"$CLOSING"
[ "$new" = "$body" ] || printf '%s\n' "$new" | gh pr edit N --body-file -
# gitea: the same loop with gt in place of gh —
#   body=$(gt pr view N --json body --jq .body)   ...   | gt pr edit N --body-file -
```

`gt pr edit --body-file -` replaces the whole body — so always send the full
existing body plus the new lines. If the edit fails, post the missing lines as
a PR comment (`gh pr comment` / `gt pr comment N --body "Closes #N"`) and tell
the user the body could not be updated, since a comment does not auto-close
the issue on merge.

**GitHub: arm the PR now, before watching CI.** Where nothing arms a PR on open,
arming is your job, and on two-tier repos the slow check starts only once the PR
is armed: watched unarmed, CI looks green while a required check never ran.

```bash
repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
auto=$(gh api "repos/$repo" --jq .allow_auto_merge)
# Required checks from rulesets plus classic branch protection.
required=$(( $(gh api "repos/$repo/rules/branches/$default" \
    --jq '[.[] | select(.type == "required_status_checks")] | length') +
  $(gh api "repos/$repo/branches/$default" \
    --jq '.protection.required_status_checks.contexts // [] | length') ))
armed=$(gh pr view N --json autoMergeRequest --jq '.autoMergeRequest != null')
[ "$auto" = true ] && [ "$required" -gt 0 ] && [ "$armed" = false ] &&
  gh pr merge N --auto --merge
```

- With auto-merge off or no required check, do **not** arm: `--auto` would merge
  at once, ahead of CI. Merge in step 7 instead.
- Arming approves the merge. Arm only the PR for the work being shipped, never a
  fork's, a bot's or another author's PR unless the user asks.
- If the user asked you not to merge yet, do not arm. If you stop on a failure
  and the PR should not merge by itself, run `gh pr merge N --disable-auto`.

`gitea`: nothing to arm; see step 7.

### 6. Watch CI — **every job, to completion**

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait run watch --branch "$(git rev-parse --abbrev-ref HEAD)" --interval 30
```

This is platform-agnostic — it works the same on `github` and `gitea`. It polls until CI passes, fails, or no run ever appears. It never aborts a running CI for lack of progress (hard ceiling 4h) and prints heartbeat alerts to stderr every 5 minutes (`still running after 5m (N run(s) pending: ...)`) — relay those to the user. If it returns `status: timeout`, CI was still running: re-run the watch, do not report success. Output includes `status` (`pass|fail|closed|timeout|no-workflow|error`), `url`, `duration`, and on fail `failed_jobs` with logs piped to stderr. `error` means the watch could not talk to the API (exit 4): surface it to the user, do not treat it as no CI.

**`no-workflow` is not automatically "no CI".** The `--branch` watcher already
waits 900s for the first check, but PR checks can still be legitimately late
(saturated runners, a fork approval gate). On `no-workflow`, look for a
PR-triggered workflow:

```bash
grep -lE 'pull_request' .github/workflows/*.y*ml .gitea/workflows/*.y*ml 2>/dev/null
```

If any workflow has a `pull_request` trigger, do **not** treat it as no CI:
re-run the watcher once with a longer window (for example `--no-run-timeout 1800`)
and tell the user it is waiting on late-registering checks. Accept `no-workflow`
only when no PR-triggered workflow exists.

**"CI passed" means every job on the PR reached a terminal state — not just the
required ones, not just the ones that had registered when you first looked.**
This is the step most often called done too early. Before you treat step 6 as
complete:

- **Enumerate the checks and confirm none are still pending.** On GitHub the
  watcher reads the PR's `statusCheckRollup`, which is a snapshot of the checks
  *registered at that moment*. List them explicitly and eyeball the set:

  ```bash
  github: gh pr view "$(git rev-parse --abbrev-ref HEAD)" \
            --json statusCheckRollup \
            --jq '.statusCheckRollup[] | "\(.name // .context): \(.conclusion // .state // "PENDING")"'
  gitea:  gt run list --commit "$(git rev-parse HEAD)" \
            --json workflow,status,conclusion \
            --jq '.[] | "\(.workflow): \(.conclusion // .status)"'
  ```

  The Gitea enumeration filters by commit, not branch: Gitea leaves the branch
  empty on `pull_request` runs, so `gt run list --branch` would list nothing.

  `git-wait` itself exposes only `platform`, `pr wait`, and `run watch` — there
  is no `run show`/`run list` subcommand to call here, which is why this
  enumeration goes through `gh`/`gt` directly.

- **A green rollup that is missing a workflow you expected is not a pass.**
  If a workflow is slow to queue, the rollup can read "all success" while that
  workflow has not been added to it yet — the watcher returns `pass` and the
  orchestrator marches on. Compare the check names against the repo's
  workflows (`ls .github/workflows/`, or `gh workflow list`) and re-run the
  watcher if something that should be there is absent.

- **Fan-in checks do not excuse the rest.** A repo may gate merge on a single
  aggregate check (this repo uses `ci-pass`). That check going green is the
  *merge* gate, not proof that every job finished — report the individual job
  results, not just the fan-in.

**Required checks that report late (GitHub).** A required check can come from a second
workflow that starts only after the first finishes (a `ci-slow` commit status,
dispatched once the PR is armed). The watcher stays pending until every required
check on the base branch has reported. `reason: required check never reported`
means it never did: confirm the PR is armed (step 5), then read the repo's
CI notes for what posts that check. To re-test a failed or stuck check of that
kind, use the repo's documented command (for example
`gh workflow run slow.yml --ref master -f pr=N`); a push re-tests it as well.

**On failure:** if the failure is clearly caused by this change, fix forward within the unit (commit, push, re-watch step 6), at most twice for the same PR. Otherwise (flaky, infra, unrelated, unclear, or still failing after two attempts) stop the orchestrator and surface the failure to the user.

### 7. Wait for merge

**Gitea repo whose workflow merges by itself: do not merge.** Some workflows end
in their own `merge` job. Check, and if this prints a file, skip the merge call
and only run `pr wait` below; a PR that does not merge means that job or a gate
before it failed. Confirm the match is a merge call, not a status read. Such a
job may refuse an unarmed PR: read the workflow for what arms it (for example
the PR's author, or a label such as `automerge` that only the owner adds). Do
not add that label unasked; say what is needed. Where the author alone arms it,
opening the PR means it merges on green. On this path add
`--idle-timeout 1800` to the `pr wait` call: a queued merge job looks idle.

```bash
gitea:  grep -lE '^[^#]*/pulls/.*/merge' .gitea/workflows/*.y*ml .github/workflows/*.y*ml 2>/dev/null
```

**Otherwise this flow never relies on Gitea scheduling a merge** — `git-wait` cannot see
whether `gt pr merge --auto` is armed, so nothing merges until you do. On
`gitea`, once the required checks are green (step 6 complete), merge yourself
first, and only then run the wait below to confirm the merge landed. CI is the
gate:

```bash
gitea:  gt pr merge N --merge
```

On `github`, a PR armed in step 5 (or by the repo's workflows) merges by itself:
just run the wait below. If it is not armed (auto-merge off, or no required
check), merge once CI is green, then wait:

```bash
github: gh pr merge N --merge --delete-branch
```

Then confirm with the blocking waiter (platform-agnostic):

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait pr wait --branch "$(git rev-parse --abbrev-ref HEAD)" --interval 15
```

### 8. Watch the post-merge run (release, publish, deploy)

**The lifecycle is not finished when the PR merges.** Step 6 only ever sees
checks attached to the *PR head*. Any workflow triggered by the merge itself —
`on: push` to the default branch, `on: release`, a tag build, a publish or
deploy job — runs **after** step 7 returns and appears **nowhere** in the PR's
checks. Skipping this step is how a ship reports success while the release job
is still running, or has already failed.

**Check locally first — it only picks the watch window, never whether to watch.**
`run watch --sha` waits out a long no-run window (about 10 minutes) when nothing
was triggered, so look for post-merge triggers to decide how long to wait. The
grep covers block keys (`push:`, `release:`, `workflow_run:`, `tags:`) and the
inline forms (`on: push`, `on: [push, pull_request]`, `on: {push: ...}`):

```bash
grep -lE '^[[:space:]]*(push|release|workflow_run|tag)s?:|^[[:space:]]*on:.*(push|release|workflow_run|tag)' .github/workflows/*.y*ml .gitea/workflows/*.y*ml 2>/dev/null
```

A grep miss must **never** become a silent skip — a trigger form the pattern
does not know would then hide a release job. Always watch; the grep only sizes
the window. Resolve **your merge commit** and watch the runs it caused by SHA:

```bash
github: merge_sha=$(gh pr view N --json mergeCommit --jq '.mergeCommit.oid')
gitea:  merge_sha=$(gt pr view N --json merge_commit_sha --jq .merge_commit_sha)
```

- **Grep found nothing** → short window; `no-workflow` then confirms none:

  ```bash
  bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait run watch --sha "$merge_sha" --no-run-timeout 90 --settle 0
  ```

- **Grep found triggers** → default window (add `--settle 30` only if any match
  is a `workflow_run` trigger, so chained runs get time to appear; settle
  defaults to off):

  ```bash
  bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait run watch --sha "$merge_sha" --interval 30   # + --settle 30 if workflow_run present
  ```

**Dispatched runs are not watched.** `--sha` ignores scheduled and
`workflow_dispatch` runs. If a post-merge workflow dispatches a release or
deploy, find that run (`gh run list`) and watch it too.

**Watch by SHA, not by branch.** `run watch --branch` follows a single run —
the newest correlated to that branch. On a PR branch that is right, because one
push means one run. On a default branch it is not: two merges landing close
together produce two runs, and the newest going green says nothing about the
other. Watching `--branch "$default"` here reported `status: pass` off the
second merge's run while the first merge's run was still executing.

`--sha` is scoped to the commit *your* merge produced, so it neither misses a
run nor blocks on somebody else's push. It stays pending while any run for that
commit is pending, and fails if any run — or any job inside one — failed. Apply
the same completeness rule as step 6: every job, not the first to report.
On `status: timeout` re-run the watch (the run is still going). On `no-workflow`
report "no post-merge workflow on this repo" (the watcher already waited its
no-run window; with the short 90s window that is a confirmed none, and saying so
is a finding — silence is indistinguishable from not having looked).

Note `gh` calls the field `mergeCommit` (an object; take `.oid`) — there is no
`mergeCommitSha`. `--sha` needs a full 40-character SHA; it will expand a short
one only when git can resolve it locally, and errors rather than silently
watching nothing.

If the watched run **fails**, surface it immediately. A merged PR with a failed
release run is a worse state than a blocked PR, because the change is already on
the default branch. Do not attempt a fix or a revert on your own — tell the user.

### 9. Return to default branch (and clean up the worktree if one was used)

`default` was already resolved in step 1.

**Case A — main checkout** (step 0 reported `main checkout`): unchanged behavior.

```bash
git checkout "$default"
git pull
```

**Case B — linked worktree** (step 0 reported `linked worktree`): only proceed **after the branch has actually merged** (step 7 confirmed the merge). Worktree teardown is destructive and hard to reverse — never run this block on an unmerged branch.

1. Capture identifiers **while still inside the linked worktree** (these are per-worktree):

   ```bash
   linked_wt=$(git rev-parse --show-toplevel)
   feature_branch=$(git rev-parse --abbrev-ref HEAD)   # literal "HEAD" if detached
   main_wt=$(git worktree list --porcelain | awk 'NR==1 && /^worktree /{sub(/^worktree /,""); print}')
   ```

2. **Cleanliness gate.** If the worktree has uncommitted or untracked changes, do **not** remove it automatically:

   ```bash
   git -C "$linked_wt" status --porcelain
   ```

   - Empty output → clean; proceed to remove it automatically.
   - Non-empty → stop and ask the user whether to discard those changes (`git worktree remove --force`) before doing anything destructive.

3. Move into the main worktree and refresh — you cannot reliably remove the worktree you are standing in (its working directory becomes invalid):

   ```bash
   cd "$main_wt"
   git checkout "$default"
   git pull
   ```

4. Remove the merged worktree and prune stale metadata:

   ```bash
   git worktree remove "$linked_wt"   # add --force ONLY after explicit user approval when dirty
   git worktree prune
   ```

5. Delete the now-merged local branch (skip when `feature_branch` is `HEAD`, i.e. detached):

   ```bash
   git branch -d "$feature_branch"
   ```

   PRs merge with a merge commit, so once the base branch is pulled (step 3) the branch tip is an ancestor of it and `-d` succeeds. `-d` refuses when git does not see the branch as fully merged. Treat a refusal as a real signal, never as something to force: the PR may not actually be merged, the base may not be pulled yet, or the branch carries commits that never landed. Investigate (`git log "$default".."$feature_branch"`, re-pull, check the PR state) and report to the user. Do not run `git branch -D` to get past it.

Returning to the default branch is the step most often forgotten — always run it after merge (in either case) unless the user explicitly says otherwise.

## Arguments

When invoked as `/git-tools:sf-ship` with arguments, treat `$ARGUMENTS` as additional context for the commit message or PR title:

- `/git-tools:sf-ship merge` — merge-commit intent
- `/git-tools:sf-ship "fix: drop stale lock"` — use as the commit/PR title verbatim

Any line in `$ARGUMENTS` matching `^([Cc]loses|[Ff]ixes) #[0-9]+` is a closing line: do not treat it as title/commit text — append it verbatim to the PR body (step 5).

If `$ARGUMENTS` is empty, infer title and body from the diff and recent commit log.

## Idempotency

Each step probes state first and skips when there's nothing to do. Re-running the orchestrator after a partial run should pick up from wherever it left off — e.g. if the PR is already open, go to step 5 (skip creation, but still reconcile closing lines and arm); if CI is already passing, jump to step 7; if the PR is already merged, jump to step 8 (post-merge run), then step 9.

The step-9 worktree cleanup is gated twice: it runs only when step 0 detected a linked worktree **and** the branch has merged. In the main checkout it is skipped entirely (current behavior preserved), and re-running after the worktree is already removed is a no-op — the worktree detection short-circuits.

## What NOT to do

- Do **not** guess `gh`/`gt` flags — use the map in the sibling `git-wait` skill, or run `--help` to confirm.
- Do **not** use plain `--force`/`-f`/`+refspec`, and do **not** force-push a shared or default branch unless the user explicitly names it; `--force-with-lease` on your own PR branch (one you created this session for this PR that no one else has pushed to) is fine.
- Do **not** merge before the required checks are green or while the PR is blocked — on GitHub an armed PR merges by itself (arm with `--auto`, step 5); run `gh pr merge` without `--auto` only on an unarmed PR (on Gitea `gt pr merge`, unless the workflow has its own merge job).
- Do **not** end the session on a feature branch after a merge — return to the default branch and pull.
- Do **not** report "CI passed" off a partial check set — a rollup that is green only because a workflow has not been queued yet is not a pass. Confirm every expected check is present *and* terminal.
- Do **not** stop watching at the merge. A release/publish/deploy workflow triggered by the merge is invisible to the PR's checks; step 8 exists specifically to catch it, and skipping it is how a failed release gets reported as a successful ship.
- Do **not** treat a single fan-in check (e.g. `ci-pass`) as proof that every job finished — it is the merge gate, not the completion signal.
- Do **not** invent your own polling loop (`until gh pr view ... | grep MERGED; do sleep`) — `git-wait pr wait` and `git-wait run watch` already handle this with proper timeouts and failure detection, on both platforms.
- Do **not** `git worktree remove` the worktree you are standing in — `cd` into the main worktree first, then remove.
- Do **not** `--force`-remove a worktree with uncommitted or untracked changes without explicit user approval.
- Do **not** `git branch -D` (force-delete) to get past a `git branch -d` refusal — it means the branch is genuinely unmerged or the base is not pulled yet. Investigate first; force-delete only if the user explicitly asks.
- Do **not** check out a branch that is already live in another worktree (`git` refuses with `already used by worktree at ...`).

## Reporting back

After the lifecycle completes, give the user a one-line summary: PR number + URL, CI status, final state (merged/blocked), and that the workspace is back on the default branch.

State the two waits separately, and never imply a job finished that you did not
actually see finish:

- **PR CI** — the individual job results, not just the fan-in check.
- **Post-merge run** — its result, or an explicit "no post-merge workflow on
  this repo" when step 8 found none. If you stopped watching early (timeout
  not re-run, the user interrupted, a job was still queued), say exactly that rather than
  rounding it up to a pass.
