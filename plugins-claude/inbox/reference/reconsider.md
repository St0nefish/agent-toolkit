# Reconsider pass

Items go stale while the session moves on: a question gets answered in chat, a
followup gets done as part of the work, a decision gets approved or overtaken. This
pass settles those **before** anything is put in front of the user, so nobody is
asked about something already done. It runs on its own (`/inbox:reconsider`) and
first thing in every interactive pass (see `ask-rules.md`).

It is **not interactive**: never call `AskUserQuestion` here. `<prefix>` is the
tracker command prefix from the SessionStart context.

## Steps

1. Load the open items of each kind in scope: `<prefix> list --kind <kind> --json`
   (all three kinds when run standalone or from triage). If none are open, return
   with no report.

2. Check each item against the conversation so far and the live state. Look it up
   rather than recalling it: `git log`, `git status`, `gh` (or `tea`), or reading the
   file the item names.

3. Act on what you find, by kind:

   | Kind | Settle when | Command |
   |---|---|---|
   | Question `Q<n>` | the user already answered it in chat | `<prefix> answer Q<n> --note '<evidence>'` |
   | Decision `D<n>` | the user already approved it or redirected it in chat, and any redirect is already applied to the work | `<prefix> resolve D<n> --note '<evidence>'` |
   | Followup `F<n>` | its work is verifiably done (a commit, a file state, a merged PR, a filed issue), or the user declined it | `<prefix> done F<n> --note '<evidence>'` |

   - **Question bypassed**: a question was parked because a guess was unsafe, so
     never close one on your own reading that the work it gated was dropped or done
     another way. Leave it open and `<prefix> update Q<n> --context '<what changed>'`
     so the user sees it in the interactive pass.
   - **Decision overtaken**: if the work has moved on to a different choice than the
     one recorded, do not resolve it. Run `<prefix> update D<n> --chosen "<current
     choice>"` (and `--context` if the reason changed) so the user reviews the choice
     actually in effect.
   - **Still open but out of date** (the title, context or options no longer match
     the work): `<prefix> update <id>` with the corrected fields, and leave it open.
   - **Otherwise leave it open.**

## Evidence rule

Settle an item only on concrete evidence you can name in `--note`: a user message
(quote a few words), a commit (short SHA), a file and what it now contains, a PR or
issue number. Your own judgement that the item "is probably fine now" is not
evidence. Time passing is not evidence. A decision is never resolved because the
user did not object. When in doubt, leave it open: the interactive pass that follows
will ask.

Single-quote the `--note` value and paraphrase rather than paste raw text containing
quotes, `$` or backticks. The tracker accepts `--note` but does not store it yet, so
the report below is the only record of why an item was closed: never skip it.

## Report

End with a short report, one line per item you settled or updated, with its
evidence, for example:

```text
Reconsidered: closed F2 (done in a1b2c3d), answered Q1 (you said "use master" in chat), updated D3 (now: jq over sed).
```

Then give how many of each kind remain (`<prefix> count --kind <kind>`). If items
were open but none changed, say so in one line. When this pass runs at the start of an interactive
pass, put the report before the first question.
