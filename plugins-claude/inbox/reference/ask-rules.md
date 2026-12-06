# Interactive pass rules

Shared by `/inbox:triage`, `/inbox:questions`, `/inbox:decisions` and
`/inbox:followups`. The session id and the exact tracker command prefix are in the
SessionStart context ("Inbox tracker is active for this session"); `<prefix>` below
means that full prefix, for example `<tracker path> --session <session id>`.

## Reconsider first

Before the first `AskUserQuestion` of any pass, read `reconsider.md` (next to this
file) and run it for the kinds the pass covers (all three for triage). It settles
items the conversation or the work already resolved, so the user is never asked
about something already done. Show its report, then load what is still open. If
nothing is left, say so and stop.

## AskUserQuestion mechanics

- 2 to 4 options per question, and 1 to 4 questions per call. If fewer than 2
  options remain, add a neutral "Skip for now".
- `header` is the item id (`Q2`, `D3`, `F1`), at most 12 characters.
- The recommended option goes first, labelled `(Recommended)`, with a description of
  why. Never list it a second time. At most 3 alternatives follow it; mention any
  extras in the question text.
- The built-in "Other" is the free-text path: a comment, a different answer, or a
  requested change.
- Load items as JSON (`<prefix> list --kind <kind> --json`) after the reconsider
  pass, so nothing is truncated or already settled. If none are open, say so and stop.

## Settling

- Act on the answer first (do the work, or make the requested change), then record
  it immediately: `answer Q<n>`, `resolve D<n>` or `done F<n>`.
- If the user declines, skips or dismisses an item, leave it open. Never record
  something the user did not settle. The one exception is the reconsider pass
  above, which settles items the user already settled earlier in the
  conversation, or work already done, on named evidence.
- Finish with `<prefix> count --kind <kind>` and tell the user how many remain.
