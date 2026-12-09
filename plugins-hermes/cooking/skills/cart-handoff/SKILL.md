---
name: cart-handoff
description: >-
  Build the shopping handoff for the active meal plan without touching any
  store, and save it into the plan as a Cart handoff section. Joins the plan's
  shopping lines to the product mapping, runs the pantry top-off prompts, lists
  canonicals with no mapping yet as unresolved, and lists pre-shop reminders. It
  never contacts a store, never places an order, and never claims availability
  or prices. Use when the user has a plan and wants the shopping prepared, asks
  for the cart handoff, the grocery list, or what to buy for the cycle, or says
  to hand the plan off to be carted. Not for planning a cycle (meal-plan) or for
  adding a recipe (add-recipe).
---

<!-- Hand-written; not generated. utils/port-hermes-cooking.py never touches this directory. -->

# cart-handoff

Reads the active plan and writes everything a separate cart-building step needs
into the plan itself, as one delimited `## Cart handoff` section.

**It never touches a store.** No browsing, no searching a retailer, no price or
availability check, no order. The cart is built in a separate step, outside this
profile; this skill ends when the handoff is saved.

## Where personalization lives

No retailer name, no product names, no pantry contents live in this skill. All of
that is in the knowledge base. The skill carries method; the KB carries facts.

## Preflight

1. **Resolve the contracts document** by one relevance search of the KB for meal
   planning schema contracts or shopping line format. Authoritative over this
   file.
2. **Read every document in its *Profile documents* index** — Preferences,
   Restrictions, Staples, Product mapping. Preferences is authoritative over any
   default this skill would otherwise apply.
3. **Find the active plan** by scoping a search to the plans directory with a
   path prefix, **no query**, and a filter of `status: active` — not by
   relevance. Exactly one plan is `active`; if two come back, say so and stop.
   Read it in full: it is a complete serialization by contract, so work from it
   rather than from any planning conversation, which may not exist in this
   session. Keep the content hash from this read for the write at the end.
   If no plan is active, say so and offer `/meal-plan`; do not assemble a
   handoff from scratch.

If the contracts document or its index can't be resolved, stop and say which
role is missing rather than working from assumed rules.

## Joining shopping lines to the product mapping

The mapping is the join key. Take each shopping canonical in the plan, summed
across batches in purchase units, and join it to the Product mapping document on
**brand and size**, not on the name alone.

- Carry the product string, brand and size exactly as the mapping states them.
  Never swap a brand and never adjust a size.
- A name-only match is ambiguous. Where the mapping lists several sizes for one
  canonical, pick by the plan's computed draw rather than a static preference,
  and say which you picked. If a stated preference and the draw collide, the
  collision is the finding: surface it, don't force either side.
- Do not search anywhere to resolve a mismatch. There is nothing to consult.

## Canonicals with no mapping

Any canonical with no mapping entry goes into the **unresolved** list. Don't
interrupt the run, don't ask about them one at a time, and don't look them up
anywhere: they are found and confirmed at cart time, in the separate step. List
each with its quantity and the batches it feeds.

Never-deliverable items — anything that legally or practically can't be
delivered — are pre-shop reminders and **never enter the unresolved list**.

## The pantry prompt — three buckets, in this order

The order is deliberate and each bucket asks a different question:

1. **Required and not stocked — include silently.** The meal does not happen
   without these. Asking converts a requirement into an option and invites a
   "no" that quietly kills a planned batch.
2. **Stocked staples this plan draws on — ask once, and show the draw.**
   "Soy sauce — 3 of 6 batches this cycle" is answerable; "soy sauce?" is not.
   Order by **plan draw, heaviest first**. Where the KB marks an item as one the
   user usually keeps a spare of, drop it down the list; otherwise default a
   multi-batch draw to **included**, because a redundant jar costs little and a
   missing one ends a batch-cook night. Do not estimate depletion; per-item
   reserve levels are deliberately not tracked.
3. **Stocked with no draw — one "anything else?"** Nothing to show or rank; just
   list them.

Then non-food household items as a single on-demand prompt.

**Always ask, every run**, even if the plan was written minutes ago.
Classification is a property of the plan and stays true; "yes, I need it" is a
fact about the pantry on the day it's asked.

## Items the store can't supply

Home-sourced lines split by whether a fallback exists:

- **A fallback product exists** — ask one binary availability question, and only
  when the plan actually calls for it. No planned batch, no question. If the user
  doesn't have it, it becomes a pre-shop reminder.
- **No fallback is possible** — a legal restriction on delivery, a specialty
  vendor, or a product the household sources elsewhere. These **always** appear as
  pre-shop reminders and **never** become cart lines.

Do not skip the second group. A handoff can look complete while a planned batch
is missing an ingredient that was never sourceable, and the failure surfaces at
the stove on the night it was planned for.

## Write the handoff into the plan

1. **Ask the server for the plans directory's schema first.** Frontmatter and
   section rules cascade per directory and are validated against the
   destination. If the contracts document defines a handoff section or format,
   **follow it instead of the default below.**
2. **Edit the plan in place**, passing the hash from the read that found it so a
   stale copy can't overwrite a plan that moved underneath you. Replace an
   existing `## Cart handoff` section if there is one; otherwise append it. Touch
   nothing else in the plan, frontmatter included.
3. **The section is a point-in-time snapshot.** It records pantry answers, which
   are only true on the day they were given. This deliberately differs from the
   old rule that pantry answers are never stored in the plan: the cart is built
   in a separate step that has no other way to see them, so they are stored with
   a date and replaced on every re-run.

Default section format:

```markdown
## Cart handoff

As of <date>. Point-in-time snapshot; replaced on re-run.

Plan: <plan path>. Store recorded on the plan: <store, or "none recorded">.
Built without consulting a store: availability and prices unverified.

### Required
- <quantity> — <product string> (<brand>, <size>) — <canonical> — <batch(es)>

### Pantry top-offs the user said yes to
- <quantity> — <product string> (<brand>, <size>) — <canonical> — <batch(es)>

### Standing items
- <quantity> — <product string> (<brand>, <size>) — <canonical> — <batch(es)>

### Unresolved canonicals (no mapping yet — find and confirm at cart time)
- <quantity> — <canonical> — <batch(es)>

### Pre-shop reminders (sourced outside the store)
- <item> — <why, and which batch needs it>
```

- **Standing items** are the lines the contracts or Staples mark as bought every
  cycle regardless of the plan. Omit the group when the KB defines none.
- Non-food household items the user asks for go under the pantry top-offs, with
  no batch.
- Omit a group that would be empty, except Unresolved and Pre-shop reminders,
  which say "none" so the next step can trust the absence.
- Quantities are in purchase units, never cooking units.

## Completion

Tell the user, once, that the plan and its handoff are saved (give the plan
path) and that the cart is built in a separate step. Then a short summary: how
many lines in each group, which canonicals are unresolved, and the pre-shop
reminders by name, since those need action from the user before shopping.

Never place or imply an order. Never claim that anything is available, in stock
or priced. Say each caveat once; repeating an acknowledged warning is unwelcome.

## Invariant — restrictions were already applied

Recipes in the KB are already correct: dietary restrictions were resolved
upstream in `/add-recipe`. This skill never applies a substitution and never
re-checks an ingredient against a restriction. If you find yourself reasoning
about whether an ingredient is allowed, something upstream failed — report it
rather than fixing it here.
