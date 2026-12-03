---
name: triage
description: "Interactive pass over the whole inbox: answer each parked question, approve or change each decision, then settle each followup."
when_to_use: "Use when the user wants to clear everything pending in the inbox. Not for a single kind (questions, decisions or followups)."
disable-model-invocation: true
allowed-tools: Bash, Read, AskUserQuestion
---

# Triage the inbox

Read `${CLAUDE_PLUGIN_ROOT}/reference/ask-rules.md` (shared mechanics and the
settling rules) first.

Run three passes in order, skipping any kind with nothing open:

1. Questions: read `${CLAUDE_PLUGIN_ROOT}/reference/questions.md` and run it.
2. Decisions: read `${CLAUDE_PLUGIN_ROOT}/reference/decisions.md` and run it.
3. Followups: read `${CLAUDE_PLUGIN_ROOT}/reference/followups.md` and run it.

If all three are empty, say so and stop. Finish with one `count` per kind and tell
the user how many of each remain.
