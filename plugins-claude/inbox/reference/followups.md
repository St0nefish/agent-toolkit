# Followups pass

Followups (`F<n>`) are work to consider before wrapping up. Start with the live
state so the user sees the loose ends, then walk the logged items.

## Live state

Run these and summarize in a few lines (skip any that fail or are empty):

```bash
git status --short -b | head -40
git log --oneline '@{u}..' 2>/dev/null | head -20
git worktree list | head -10
gh pr list --head "$(git branch --show-current)" --state open --json number,title,url 2>/dev/null | head -c 600
```

Also name background tasks still running, issues only partly resolved or not yet
filed, and docs or version bumps this repo requires for the change (from the
conversation, no tool call). Note any open questions and decisions; they are handled by
`/inbox:questions` and `/inbox:decisions`.

## Items

Followups are independent, so **batch up to 4 per `AskUserQuestion` call**, in F
order.

- `question`: the followup title plus its context in one or two lines.
- `header`: the F-number.
- Options: `Do it now`, `Mark done` (already handled, or not needed), `Keep open`.
- Do it now: do the work in this unit (re-run validation once if code changed), then
  `<prefix> done F<n>`.
- Mark done: `<prefix> done F<n>`.
- Keep open or declined: leave it; it can go in the final summary as a proposed new
  issue or a left-open note.
