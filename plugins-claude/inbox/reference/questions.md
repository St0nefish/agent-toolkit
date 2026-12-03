# Questions pass

Parked questions (`Q<n>`) block on the user. Walk them in Q order, **one
`AskUserQuestion` call per question**: an answer can change the work or the next
question.

- `question`: the question title, then the context in one or two lines.
- `header`: the Q-number.
- Options: the recommendation (`--recommend`, usually an option letter; it is already
  one of `options`) first as `(Recommended)`, then the remaining alternatives. With no
  recommendation, list the options as given.
- Act on the answer, then `<prefix> answer Q<n>`.
