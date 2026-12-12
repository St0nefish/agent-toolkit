---
disable-model-invocation: true
name: session-issue
description: "Rank the repo's open GitHub or Gitea issues, let the user pick one or more (or take issue numbers as arguments), then branch, explore and plan the work. Use when the user wants to choose what to work on from the issue tracker. Not for starting from their own description (session-start)."
allowed-tools: Bash, AskUserQuestion
---

The **discovery** door: rank the open issues, pick one or several, then explore the
code and propose a plan. To start from your own description instead, use
`/session:start`.

> Drive this to a plan. Do NOT end on "suggested first steps" — explore the code and
> propose a concrete plan for approval before implementing.

### Steps

1. **Detect the platform once**:

   ```bash
   hostof() { sed -E 's|^[a-z+]+://([^@/]*@)?([^:/]+).*|\2|; t; s|^[^@]*@([^:]+):.*|\1|'; }
   host=$(git remote get-url origin | hostof)
   if [ "$host" = github.com ]; then echo github
   elif gt auth status --json host 2>/dev/null | jq -r '.[].host' | hostof | grep -qxF "$host"; then echo gitea
   else echo "unknown host $host: run gt auth login --host https://$host, or gh auth" >&2; fi
   ```

   (Mirrors `git-wait platform`: a host `gt` is logged in to is Gitea, `github.com` is GitHub; this is inline because it needs
   no plugin-root variable.)

   If issue numbers were passed as arguments (`#127 #125`, `127 and 125`, `127,125`),
   skip ranking and go straight to step 3 with those numbers.

2. **Fetch and rank ALL open issues** (do not pre-truncate to a top-N). Save the JSON
   to a scratch file (`tmp=$(mktemp)`) and compute the count in the shell:
   - **github:** `gh issue list --state open --limit 200 --json number,title,body,labels,milestone,comments,createdAt > "$tmp"`
   - **gitea:** `gt issue list --state open --limit 200 --json number,title,body,labels,milestone,comments,created_at > "$tmp"`

   Then `COUNT=$(jq length "$tmp")`. Use this `COUNT` for the selection below —
   never count by eye. Warn on any displayed issue that already appears in
   `git config --get-regexp 'branch\..*\.session-issues'` or has an open PR.

   Rank by priority (GitHub calls the number `number` and age `createdAt`; Gitea
   calls them `number` and `created_at`):
   - Labels indicating urgency: `critical`, `blocker`, `high-priority`, `bug` rank higher
   - Issues with a milestone set rank higher than those without
   - More comments -> higher priority (community signal)
   - Older issues rank higher than newer (age as proxy for neglect)
   - **Deferred issues ALWAYS go last**, as a group after every non-deferred issue,
     regardless of any signal above (a `deferred` label, matched case-insensitively on
     its last path segment); apply the ranking above within each group

   When printing a list, use the compact format — a `*` bullet, the number, the
   title, then the one-sentence summary on an indented second line. No label list:

   ```text
   * #NNN - <title>
     <summary>
   ```

   **Select** based on the total number of open issues:
   - **0** — tell the user there are none and suggest `/session:start`. Stop.
   - **1** — state the single `#N — Title` plus a one-line summary, then go
     straight to the next step (no confirmation prompt).
   - **2–4** — present them via AskUserQuestion (the picker caps at 4 options); several
     may be chosen. Include issue number, title, and labels for each.
   - **5 or more** — too many for the picker. Do NOT use AskUserQuestion. Print the full
     ranked list as plain text in the compact format above — then ask the user to type the number(s) to work on
     (one or several), and wait for their reply.

   Several issues are fine: they share one branch/worktree and one plan.

3. **Fetch and validate every selected issue** in full (github: `gh issue view <N> --json number,title,body,state,labels,comments`; gitea: `gt issue view <N> --json number,title,body,state,labels`).
   If a fetch fails, the state is not open, or the number is a pull request, tell
   the user and drop it or stop (ask when unclear). When numbers came from
   arguments, also warn and ask before proceeding if one already appears in
   `git config --get-regexp 'branch\..*\.session-issues'` or has an open PR. Keep
   each body + labels as context for the whole session.

4. **Determine branch type** from issue labels (with several issues, a `bug` label on
   any of them wins; otherwise use the first issue's labels):
   - `bug`, `fix` -> `bug`
   - `enhancement`, `feature`, `improvement` -> `enhancement`
   - `docs`, `chore`, `refactor`, `maintenance` -> `chore`
   - No matching label -> `feature`

5. **Isolate.** First ground `continuing` with `git status --short -b`: on a
   non-default branch with commits ahead or uncommitted work, `continuing` is
   **true** — keep the branch, skip the rest of this step's creation, and just record
   linkage below. Also skip creation if already inside a linked worktree, and if
   `<type>-<slug>` already exists (check `git worktree list` and `git branch --list`)
   offer to resume it or use a numeric suffix. Otherwise, default to a worktree for substantial work via the
   `git-worktree` Copilot extension — prefer `sf_git_worktree_create`
   (equivalent direct flow: `git worktree add .github/worktrees/<slug> -b <type>-<slug>`)
   — then run subsequent steps from inside it. Create **in place**
   (`git switch -c <type>-<slug>`) for trivial one-file fixes. `<slug>` is a
   kebab-case 3-5 word slug from the (first) issue title, or the common theme when
   several are bundled. Issue numbers live in the PR's closing lines, not the branch name.
   In a fresh worktree, symlink or reinstall dependency directories only
   (`node_modules`, `.venv`, `venv`, `vendor`), never build output.

   **Record issue linkage** once the branch exists (including when `continuing`,
   unioning with any existing value): one closing line per issue, `Fixes #N` for
   `bug` issues, `Closes #N` otherwise, comma-separated:

   ```bash
   git config "branch.$(git branch --show-current).session-issues" "Closes #12,Fixes #13"
   ```

6. **Explore, then plan.** Investigate the relevant code — read the files, trace the
   call/data flow, find existing tests and conventions. Then present a concrete plan
   (files to change and how, testing, risks) and get approval before implementing.
   End the plan with a `Scope:` line listing the PR(s)/unit(s); approval authorizes
   every unit before the last through merge; the last pauses for review first. After each unit print a short progress note (not a
   wait) from real commands (`git status --short`, commits ahead of the default
   branch): outcome, branch, test status, caveats. Then ship it via `/git-tools:sf-ship`
   (commit, push, PR, CI, merge) and start the next unit until the scope is done. List
   one closing line per issue (`Fixes #N` for bugs, `Closes #N` otherwise) for the
   PR body, reading them from the `session-issues` git config if out of context.
   After the last unit run `/session:end`; the one stop is before its ship step:
   it summarizes the work and caveats and waits for the user's go, then ships, fixes
   and re-merges if needed, and ends with a final-state summary. Lightweight is the only
   flow; mention `/session:orchestrate` only if the user asks for a heavier
   multi-agent flow.
