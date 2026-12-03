# Interactive pass rules

Shared by `/inbox:triage`, `/inbox:questions`, `/inbox:decisions` and
`/inbox:followups`. The session id and the exact tracker command prefix are in the
SessionStart context ("Inbox tracker is active for this session"); `<prefix>` below
means that full prefix, for example `<tracker path> --session <session id>`.

## AskUserQuestion mechanics

- 2 to 4 options per question, and 1 to 4 questions per call. If fewer than 2
  options remain, add a neutral "Skip for now".
- `header` is the item id (`Q2`, `D3`, `F1`), at most 12 characters.
- The recommended option goes first, labelled `(Recommended)`, with a description of
  why. Never list it a second time. At most 3 alternatives follow it; mention any
  extras in the question text.
- The built-in "Other" is the free-text path: a comment, a different answer, or a
  requested change.
- Load items as JSON (`<prefix> list --kind <kind> --json`) so nothing is truncated.
  If none are open, say so and stop.

## Settling

- Act on the answer first (do the work, or make the requested change), then record
  it immediately: `answer Q<n>`, `resolve D<n>` or `done F<n>`.
- If the user declines, skips or dismisses an item, leave it open. Never record
  something the user did not settle.
- Finish with `<prefix> count --kind <kind>` and tell the user how many remain.
