---
name: followups
description: "Interactive pass over the logged followups plus a live sweep of loose ends: do each now, mark it done, or keep it open."
when_to_use: "Use when the user asks what is left, what is still open, or what to check before wrapping up. Not for questions or decisions (triage)."
disable-model-invocation: true
allowed-tools: Bash, Read, AskUserQuestion
---

# Work through followups

Read `${CLAUDE_PLUGIN_ROOT}/reference/ask-rules.md` (shared mechanics and the
settling rules) first. Then read `${CLAUDE_PLUGIN_ROOT}/reference/followups.md` and
run it for kind `followup`.
