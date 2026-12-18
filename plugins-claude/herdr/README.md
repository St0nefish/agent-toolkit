# herdr

Mirrors a Claude Code session's background work into its hc (herdr-core) terminal
label, so a sidebar can show "idle, but waiting on background work" instead of a
plain idle.

## How it works

`scripts/herdr-bg-report.sh` runs asynchronously on three hook events:

| Event | Action |
|-------|--------|
| `Stop`, `SubagentStop` | Read `background_tasks[]` and `session_crons[]` from the hook payload and write label `bg` on `$HC_TERMINAL_ID` |
| `SessionEnd` | Remove the label (`bg=`) |

`UserPromptSubmit` deliberately does not clear the label: wake-ups from background
tasks fire it while tasks remain. If both arrays are empty the label is removed.

The hook does nothing (exit 0, no output) when `HC_TERMINAL_ID` is unset, `hc` or
`jq` is missing, or anything fails. It never affects the session.

Environment: `HERDR_BG_HC` overrides the hc binary (default `hc`, used by tests).

## Label contract

Label key: `bg`. Value: one line of compact JSON, always under about 3500 bytes.
This is a contract with the sidebar mod in `mod/`; change it only with a `v` bump.

```json
{"v":1,"at":1797611383755,"tasks":[{"id":"b1","type":"shell","desc":"watch CI run","since":1797611000000},{"id":"a1","type":"subagent","desc":"explore repo","agent_type":"Explore","since":1797611200000}],"crons":[{"id":"c1","schedule":"*/5 * * * *","recurring":true}]}
```

| Field | Type | Meaning |
|-------|------|---------|
| `v` | number | Schema version, currently `1` |
| `at` | number | Epoch milliseconds when the snapshot was written |
| `tasks[]` | array | In-flight background tasks (may be empty if only crons exist) |
| `tasks[].id` | string | Claude Code task id |
| `tasks[].type` | string | `shell`, `subagent`, `monitor`, `workflow`, `teammate`, `cloud session`, `MCP task` (passed through as reported) |
| `tasks[].desc` | string | `description`, else `command`, else `name`; newlines collapsed, at most 120 chars. Absent when size truncation dropped descriptions |
| `tasks[].agent_type` | string | Subagents only; omitted otherwise |
| `tasks[].since` | number | Epoch ms when this id was first seen; carried over from the previous label while the id stays present |
| `crons[]` | array | Session crons: `id`, `schedule`, `recurring` (boolean) |
| `truncated` | boolean | Present and `true` only if the value was shrunk to fit: first `desc` dropped from all tasks, then oldest tasks (by `since`) dropped |

No label at all means no background work was in flight at the last snapshot. Label
values are strings; parse the value as JSON and ignore unknown fields.

## Limitation: turn-end snapshot

The payload is only available on `Stop`/`SubagentStop`, so the label is a snapshot
from the end of the last turn, not live state. A task that finishes while the
session sits idle is not reflected until the next turn ends (finishing normally
wakes the session, which produces a new `Stop`). Consumers should use `at` to judge
staleness and should not treat a missing refresh as proof the work is still running.
