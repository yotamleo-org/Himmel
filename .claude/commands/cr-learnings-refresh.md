---
description: Refresh CR findings from CodeRabbit learnings.
disable-model-invocation: true
---

Lean-invoke — run after a CodeRabbit learnings export lands in Downloads, or
when `/pr-check` step 2.8 keeps printing `known-findings: round-1 hits = N` with
N > 0. The export is a manual download, so the refresh itself has no cadence;
the weekly cadence is `bash scripts/handover/standards-cadence.sh --since 7d` (see
`/cr-tune` step 5), whose proposals file you read before this refresh so a lesson
already learned is not paid for again. Approval split: `.coderabbit.yaml` and
`critics.json` changes are operator-approved; catalog, lint and standard-line
changes go through a chief GO with an opus judge.

**Write a decline or defer reply so the tool can learn from it.** That reply answers
the thread; it is not the PR comment that polish does not get. On a CodeRabbit
thread, name the file and function, state the invariant (`X is intentional because Y`)
and cite the ticket. Now and then, read the exported learnings for wrong ones and
for work they say is still owed. If a finding class keeps firing although a rule
for it exists, suspect the rule's path glob before its wording.

1. Refresh evidence (ledger always; the export when you have one):
   ```bash
   bash scripts/handover/known-findings.sh --refresh --learnings "<path-to-export>.csv"
   ```
   (`--refresh` alone re-mines only the ledger.) This rewrites only each class's
   `evidence` block, `refreshed_at`, and (with `--learnings`) the top-level
   `learnings_export` summary; titles, globs, detectors and canonical
   texts are hand-curated and untouched.
2. Build one checklist from the feed lines it printed (field meanings:
   [`docs/internals/known-findings.md`](../../docs/internals/known-findings.md)),
   one item per line, in this order:
   - `STALE` — delete the CodeRabbit learning in the CodeRabbit UI, keep it with
     a recorded reason, or assign a new class id (a new class id leaves the old
     learning in the export, where it keeps counting as `STALE` until deleted in
     the UI; keeping it with a reason does not remove it from the count; step 4).
   - `DUPLICATE` — read the group (it matches on the first 12 words only); if
     the rows state the same rule keep one and delete the rest, else keep all.
   - `DEFERRED` — keep; confirm the row's ticket still matches its text.
   - `PROPOSE-CLASS` / `PROMOTE-HINT` — judgment layer (step 3).
   - `STATUS-UNKNOWN` — re-run once Jira is reachable; never delete on it.
3. Judgment layer (the session): a `PROPOSE-CLASS` draft, a `PROMOTE-HINT` row,
   a "Top unmatched" learning with ≥ 50 uses, or any class the step-2.8 hit
   counter keeps naming, becomes a new entry in `scripts/handover/known-findings.json`
   — pick `kind` (fix / rebuttal / checklist), a deterministic `detector` where
   one exists, and a `learning_match` regex so the next refresh attributes it. A
   learning that merely restates a rule a shell-lint check or `.coderabbit.yaml`
   instruction already enforces is not a new class — note the coverage instead.
   For an existing class raised again by CodeRabbit, verify that this instance
   is a real defect, not a known rebuttal or an unverified learning. Read
   `marketplace/plugins/pstack/skills/correct/SKILL.md` for that class and route
   its structural correction into the existing restructure ticket or cadence
   proposal. Keep the entry until the implementation PR proves the check on
   historical evidence and a correct control.
4. Do not finish while any `STALE` row lacks a recorded decision. Record each
   row's decision (deleted / kept with reason / new class id) in the worker doc,
   not in the CSV or the JSON. Assigning a new class id leaves the old learning
   in the export, so it keeps counting as `STALE` until deleted in the
   CodeRabbit UI; keeping it with a reason does not remove it from the count. Deleting in the
   CodeRabbit UI does not change the CSV you already have: after any UI
   deletions, download a fresh export, re-run step 1 with `--learnings`, and
   check that `stale_rows` has dropped to the rows kept in CodeRabbit.
5. `bash "$HIMMEL_REPO/scripts/cr/test-known-findings.sh"` must stay green (the
   test is not shipped to adopted projects); if ids changed,
   paste the output of `bash scripts/handover/known-findings.sh --list` over the class
   table in [`docs/internals/known-findings.md`](../../docs/internals/known-findings.md)
   (it prints the table; nothing edits the doc for you). Land it as a normal
   branch + PR (the JSON is versioned; it feeds every critic prompt).
