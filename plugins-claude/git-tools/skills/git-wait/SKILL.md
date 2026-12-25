---
user-invocable: false
name: git-wait
description: >-
  Detect whether a repo is on GitHub or Gitea, block until a PR merges or a CI
  run finishes (by branch or by merge SHA), and look up the verified gh-vs-gt
  command map.
when_to_use: >-
  Use before waiting on any PR or CI run instead of a hand-rolled poll loop,
  when choosing between gh and gt, or before using a gt/gh flag you have not
  verified. Call gh/gt directly for everything else; for the full
  commit-to-merge flow use ship.
allowed-tools: Bash
---

# git-wait

`git-wait` is **not** a CLI wrapper. It replaced `git-cli`, which was deleted.
For every GitHub/Gitea operation — listing, creating, commenting, merging,
closing, viewing logs, raw API calls — invoke `gh` (GitHub) or `gt` (the
official Gitea CLI) **directly**. `gt` is deliberately close to `gh`: same
`--json`/`--jq`/`--template` output, same `pr`/`issue`/`run` nouns, same `-R`.
`git-wait` exists only for two things neither CLI gives you on its own:

1. **Platform detection** — matching the git remote hostname against the
   instances `gt` is logged in to (`gt auth status`), so a caller knows
   whether to reach for `gh` or `gt`. `gt` only talks to Gitea, so the split
   stays.
2. **Blocking waits** — `pr wait` blocks until a PR reaches a terminal state,
   and `run watch` blocks until CI finishes, both with a progress-aware idle
   timeout. `gh pr checks --watch` / `gt pr checks --watch` wait on checks
   only, and `gh run watch` / `gt run watch` follow one run id; neither waits
   for a merge or covers every run one commit triggered.

**Never hand-roll a polling loop** (`until gh pr view ... | grep MERGED; do
sleep ...; done`) — use `git-wait pr wait` / `git-wait run watch` instead.
They already handle timeouts, idle detection, and terminal-state parsing
correctly on both platforms.

## The three commands

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait platform
```

Echoes `github` or `gitea` for the current repo's `origin` remote. Call this
once per session/task and branch on the result — every subsequent hosted-CLI
call needs to know which tool to use.

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait pr wait --branch NAME \
  [--timeout 14400] [--idle-timeout 300] [--interval 15] [--alert-interval 300]
```

Blocks until the PR for `NAME` merges, closes, or conflicts.
Output: `status: merged|closed|blocked|timeout|error`, plus `pr_number`,
`url`, `duration`, and (when relevant) `reason`. On GitHub a failed required
check ends the wait as `blocked`.

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait run watch (--branch NAME | --sha SHA) \
  [--initial-delay 60] [--timeout 14400] [--idle-timeout 0] [--interval 15] \
  [--alert-interval 300] [--no-run-timeout 600|900] [--settle 0] [--max-poll-failures 10]
```

Blocks until CI finishes.
Output: `status: pass|fail|closed|timeout|no-workflow|error`, plus `url`,
`duration`, and (on failure) `failed_jobs`. Failed job logs are printed to
stderr.

**Pick the right scope — this is a real trap.** `--branch` follows **one** run:
the newest correlated to that branch. That is correct for a PR branch, where a
push means a run. It is wrong on a **default branch**, where two merges landing
close together produce two runs — the newest going green ends the watch while
the other is still executing, and the watcher reports `status: pass`.

`--sha` watches **every** run for one commit: pending while any of them is
pending, failing if any run (or any job inside one) failed. Scheduled and
`workflow_dispatch` runs are ignored: they land on a branch tip without the
commit causing them, so watch a deploy that the merge starts by dispatch
yourself. Use it for anything
post-merge — a release, publish, or deploy run — where you care about the runs
one specific merge caused. Pass one flag or the other, never both.

`--sha` needs a full 40-character SHA. A short one is expanded via git when the
commit is resolvable locally and rejected otherwise, because `gh run list
--commit` matches nothing on a short SHA without erroring — which would
otherwise surface as a misleading `no-workflow`.

**Required checks (GitHub).** With a PR, `--branch` is not `pass` until every
required check of the base branch has reported. If all registered checks are
green and one is still absent after 3600s (or `--no-run-timeout`), the result is `fail`
with `reason: required check never reported: NAME`.

**Patience defaults.** A running CI is never aborted for lack of visible
progress: `run watch --idle-timeout` defaults to `0` (disabled; pass N to opt in to
a no-progress window). `pr wait --idle-timeout` defaults to `300` but only
advances while no check is pending (running CI or armed auto-merge resets it), so
a PR waiting on review gives up while a long CI never does; `0` disables.
`--timeout` is a generous hard ceiling (`14400`s = 4h; `0` disables it). Long jobs (start a VM, run an integration suite, tear down)
can stay quiet for a long time. If `status: timeout` does come back, CI was
still running: **re-run the watch**, do not treat it as a result.

**Heartbeat alerts.** While waiting, a line like `git-wait: still running
after 5m (2 run(s) pending: CI, Release)` goes to **stderr** every
`--alert-interval` seconds (default `300`; `0` disables). stdout `key: value`
output is unchanged. Relay these to the user so a long wait is visibly alive.

**`no-workflow` is patient.** `--no-run-timeout` is how long to wait for the
*first* run to appear (counted from the end of `--initial-delay`): `600`s for
`--sha`, `900`s for `--branch` (PR checks can register late). Post-merge workflows trigger by push/tag/
`workflow_run` and can queue minutes late or start only after another workflow
finishes, so `no-workflow` is reported only after that window, with a stderr
line (`no runs yet for <sha>, still waiting (Ns of 600s)`) on every poll. A
*failed* run-list call (network/auth) is not "no runs": it is noted on stderr,
excluded from that window and retried, but `--max-poll-failures N`
consecutive failures (default `10`; `0` disables) end the watch with
`status: error` and exit `4`. A successful poll resets the count.

**`--settle SECS`** (`--sha` only, a usage error with `--branch`; default `0` = off): once every run
is terminal and passing, keep polling `SECS` more before reporting `pass`, so a
chained `workflow_run` workflow that starts late is still watched. Opt in with
`--settle 30` only when such a chain exists.

The `--timeout` ceiling is enforced on every poll, including while waiting for
the first run, settling, or waiting for checks to register. On the `--branch`
PR path, a failed `gh pr view` counts toward `--max-poll-failures`, and a PR
with no checks registered ends as `no-workflow` after `--no-run-timeout`.

Exit codes: `0` terminal state reached (check `status:` for pass/fail),
`1` usage error, `2` timeout, `3` platform detection failure or no PR/workflow
found, `4` command failed.

## Targeting another repo

Put `-C DIR` before the command to run against a repo other than the current
directory — use it instead of `cd`:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/git-wait -C /path/to/other-repo run watch --branch NAME
```

Only `git-wait` honors `-C`; direct `gh`/`gt` calls against another repo still
need their own `-R OWNER/REPO` flag (`gt` also accepts `--cwd DIR`).

## gh vs. gt command map

Verified against `gh` 2.100.0 and `gt` 2.1.0 (`gt <cmd> --help`). Don't guess
beyond this table — if you need a flag that isn't listed, run `gh <cmd> --help`
or `gt <cmd> --help` yourself and confirm before using it.

| task | gh | gt |
|---|---|---|
| open PR | `gh pr create --title T --head B --base M --body-file -` | `gt pr create --title T --head B --base M --body-file -` — same flags. Without a terminal add `--yes` so an unpushed branch is pushed instead of prompting |
| list PRs | `gh pr list --state open --json number,title,headRefName,url` | `gt pr list --state open --json number,title,head,url` — the head branch field is `head`, not `headRefName` |
| PR states | `open` / `closed` / `merged` / `all` | `open` / `closed` / `merged` / `all`; JSON `state` is `open`/`closed`/`merged` and `merged` is a boolean |
| PR checks | `gh pr checks N --watch` | `gt pr checks N --watch [--required]` — exit `8` while pending, `1` on failure, like gh; `--required` waits only on branch-protection checks |
| merge PR | `gh pr merge N --merge --delete-branch`; `--auto` enables auto-merge | `gt pr merge N --merge --delete-branch`; `--auto` schedules the merge for when required checks succeed (try `--dry-run` first on an instance you have not used it on). Whether one is armed is not readable — `git-wait`'s auto-merge status always reports `false` on Gitea |
| create issue | `gh issue create --title T --body-file - --label L --assignee U` | `gt issue create --title T --body-file - --label L --assignee U` — same flags |
| comment | `gh issue comment N --body-file -` | `gt issue comment N --body-file -`; on a PR `gt pr comment N --body-file -` |
| edit PR body | `gh pr edit N --body-file -` | `gt pr edit N --body-file -` |
| close issue | `gh issue close N` | `gt issue close N [--comment T]` |
| CI runs | `gh run list --branch B --json databaseId,status,conclusion,workflowName --limit N`; `gh run view ID --log-failed` | `gt run list --commit FULLSHA --json id,status,conclusion,workflow,event`; `gt run logs ID --failed`; `gt run view ID --json jobs`. **`--branch` finds nothing for `pull_request` runs** — Gitea leaves their branch empty — so correlate by commit (`gt pr view N --json head_sha`) |
| default branch | `gh repo view --json defaultBranchRef --jq .defaultBranchRef.name` | `gt repo view --json default_branch --jq .default_branch` |
| whoami | `gh api user --jq .login` | `gt api user --jq .login` |
| raw API | `gh api PATH` | `gt api PATH` — both substitute `{owner}`/`{repo}`; `gt api` also takes `--paginate` |

Notes:

- `gt` only talks to Gitea (and `gh` only to GitHub). A `gt` login is per
  instance: `gt auth login --host https://git.example.org`. If the remote uses a
  non-default SSH port, tell `gt` once with
  `gt config set ssh_host HOST:PORT --host https://git.example.org`, or repo
  discovery from the remote fails.
- Suppress color with `GH_NO_COLOR=1` / `NO_COLOR=1` when parsing CLI output
  as text or JSON — ANSI codes otherwise corrupt `jq`/`grep` parsing. `gt` may
  print paging hints (`more results available; use --page 2`) on stderr, so
  never merge stderr into JSON.
- `gt schema` lists the JSON fields of every command; `gt <cmd> --help` lists
  them per command.
- When a task doesn't fit the map above (e.g. reviews, labels, milestones),
  check `gh <cmd> --help` / `gt <cmd> --help` rather than assuming parity
  between the two CLIs — the flags are close but the JSON field names differ
  (see the list-PRs and CI-runs rows above).
