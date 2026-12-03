# Decisions pass

Decisions (`D<n>`) are choices already made on a default; the work proceeded. The
user approves them or changes them. They are independent, so **batch up to 4 per
`AskUserQuestion` call**, in D order.

- `question`: the decision title, what was chosen, and a one-line context.
- `header`: the D-number.
- Options: `Approve: <chosen>` first as `(Recommended)`, then the considered
  alternatives.
- Approve: `<prefix> resolve D<n>`.
- Alternative or Other: make that change to the work first, tell the user what
  changed, then `resolve D<n>`.
