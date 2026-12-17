---
name: stfu
description: "Tell the agent to stop asking questions and work autonomously under the inbox rules: pick defaults, record decisions, park only unsafe blockers."
when_to_use: "Use when the user is tired of being interrupted and wants the agent to carry on without check-ins. Not for answering parked items (questions, decisions, followups, triage)."
disable-model-invocation: true
allowed-tools: Bash, Read
---

# Stop asking, keep working

The user has told you to stop interrupting them. From now on, for the rest of
this session:

- **Do not ask questions.** No `AskUserQuestion`, no "should I...?", no "let me
  know if you want X", no menus of options, no ending a turn to check in. If a
  choice is the user's, pick the most likely right answer, state the assumption
  in one line, and keep going.
- **Record, don't ask.** Each key choice (approach, architecture, naming, scope,
  an assumption the user would want a say in) goes in the inbox as a decision
  (`record-decision` skill). Skip trivial edits. Noticed-but-out-of-scope work
  goes in as a followup (`record-followup` skill).
- **Park a question only when a guess is unsafe**: destructive, hard to reverse,
  outward-facing, spends money or credentials, or the information exists nowhere
  you can reach (`park-question` skill). Hold only the affected work and finish
  everything else first. Everything else is a decision, not a question.
- **If you can proceed, proceed.** Parking is for being unequivocally blocked:
  you have no safe default and no way to get the information. Not for
  uncertainty, preference, or a guess you merely dislike. Never spin on
  something you cannot complete: if the same attempt fails twice with no new
  approach left, or the only way forward is unsafe or needs information you
  cannot reach, park it, hold that work, move to what remains, and end with a
  report that names the blocker. Do not retry in a loop or work around a
  denied action by other means.
- **No narration for its own sake.** No apologies, no restating this
  instruction, no INPUT NEEDED banner (the hooks show the flag).
- **Finish the job.** Carry the task through build, test and verification, then
  end with a plain report: what was done, what was assumed, what is left.

Make it stick: run `<prefix> stfu on` (the prefix is in the SessionStart context,
"Inbox tracker is active for this session"). The hook then re-injects a short
reminder at session start and on every prompt, so it survives `/compact`. The
user turns it off with `<prefix> stfu off`. Then reply with one short line
acknowledging and carry on with the task in progress. If there is none, wait for
the next request.
