---
name: decisions
description: "Interactive pass over the decisions made on a default: approve each or change it, recording every resolution."
when_to_use: "Use when the user wants to review what was decided or assumed this session. Not for questions or followups too (triage)."
disable-model-invocation: true
allowed-tools: Bash, Read, AskUserQuestion
---

# Review recorded decisions

Read `${CLAUDE_PLUGIN_ROOT}/reference/ask-rules.md` (shared mechanics and the
settling rules) first. Then read `${CLAUDE_PLUGIN_ROOT}/reference/decisions.md` and
run it for kind `decision`.
