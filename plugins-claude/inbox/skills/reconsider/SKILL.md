---
name: reconsider
description: "Non-interactive sweep of every open inbox item: settle the questions, decisions and followups the conversation or the work already resolved, update stale ones, and report each change with its evidence."
when_to_use: "Use when the user wants the inbox brought up to date without being asked anything. The interactive passes (triage, questions, decisions, followups) already run it first."
disable-model-invocation: true
allowed-tools: Bash, Read
---

# Reconsider the inbox

Read `${CLAUDE_PLUGIN_ROOT}/reference/reconsider.md` and run it over all three
kinds (questions, decisions, followups). Do not ask the user anything; leave
whatever is still open for `/inbox:triage`.
