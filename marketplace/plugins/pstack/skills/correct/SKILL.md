---
name: correct
description: "Use for /correct or an adjudicated real mistake class that keeps recurring in review. Do not run for a single incident or a rebuttal."
disable-model-invocation: true
---

<!-- Vendored from cursor/plugins pstack/skills/correct/SKILL.md at 0b46ec399d55f2829e88822998f53b84944837d3 (MIT, (c) 2026 Lauren Tan; ../../LICENSE). Deviations: description narrowed to explicit or adjudicated use; class selection uses known-findings; scope, proof, exceptions and retirement follow Himmel's existing ticket, evidence and approval rules; no direct instruction-table writes. See ../../VENDORED.md. -->

# Correct

The operator keeps correcting agents in this repo for the same mistakes. Change the repo so the next agent can't make them.

Assume every contributor is an agent that sees only the files it opened, copies the nearest example, and takes the shortest path that compiles. Design the repo so a change that looks right from one file is right for the whole repo.

## Find the mistake classes

First, read recent commits, reverts, review comments, agent instruction files, and comments that explain workarounds. Group the mistakes into classes. A class counts once it has happened twice.

In Himmel, start with `scripts/handover/known-findings.json` and its evidence and
promotion loop in `docs/internals/known-findings.md`. A matching class and an
earlier confirmed real case are required for review-driven correction; never
treat a disproved or unverified finding as evidence. Work on the named class
only. For other scope, draft or extend its restructure ticket rather than
changing another ticket's PR.

## Fix each class at the highest level that works

1. **Eliminate it with architecture.** Give each piece of state one owner and each task one supported way. Hide internals so the wrong import fails. Replace hand-synced lists with one source of truth. Delete old ways and dead code an agent would copy.
2. **Enforce it with types so the bad state can't be written.** If bad code still compiles, add a lint or CI check whose error names the file, type, or function to use instead. If the pattern is already common, fail only when a change adds more.
3. **Test the behavior.** Fix or delete any test that still passes when the behavior it checks breaks, or that fails when only the internals change.
4. **Write docs or agent rules last, only for judgment calls.** Nothing fails when an agent skips them.

## Fix and prove

Fix the chosen class in its authorized ticket and worktree. Prove each new check fails on a real past ordinary mistake and passes a valid control. For a security finding, prove the defensive invariant with benign inputs, without recreating an exploit. Run the same check locally and in CI. Exceptions follow Himmel's existing approval and ceilings-ledger rules, never an inline waiver that weakens a guard.

## Keep the rule table

The known-findings JSON is the existing class table. Record the historical case, RED output, valid-control GREEN output and enforcement path in the implementation PR. Retire the entry and update its generated list in the same PR only once the structural check runs on the normal path. Do not retire judgment calls or rebuttals as if they were defects, edit generated agent instructions directly, or bypass chief approval. No proof means the class stays.

**Reply:** each class with its evidence, the level you picked, and why a higher level didn't work.
