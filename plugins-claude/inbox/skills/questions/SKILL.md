---
name: questions
description: "Interactive pass over the open parked questions, one AskUserQuestion each, recording every answer."
when_to_use: "Use when the user wants to clear the pending inbox questions. Not for decisions or followups too (triage)."
disable-model-invocation: true
allowed-tools: Bash, Read, AskUserQuestion
---

# Answer parked questions

Read `${CLAUDE_PLUGIN_ROOT}/reference/ask-rules.md` (shared mechanics and the
settling rules) first. Then read `${CLAUDE_PLUGIN_ROOT}/reference/questions.md` and
run it for kind `question`.
