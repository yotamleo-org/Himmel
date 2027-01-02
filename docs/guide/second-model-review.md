# Review by a second model

Audience: an adopter or contributor who wants to know what reviews a change, what a finding can stop, and how to answer one.

Every change is reviewed twice before its pull request opens. A reader looks
for faults in the change. A judge checks that it does what you asked and that
the proof shows it. Neither of them wrote the change, and both only read.

The review is a real cross-check when the reader and the judge come from another
model family than the one that wrote the change, for example GPT through Codex
on a change that Claude wrote. If you have only one family, it does both jobs,
and the report says `same model family`.
<!-- source: .claude/commands/pr-check.md, .claude/agents/reader.md, .claude/agents/judge.md -->

## What reviews your change

| Who | When | What it looks for |
|---|---|---|
| The reader | before the pull request opens | faults in the change |
| The judge | before the pull request opens | does the change do what was asked, and does the proof show it |
| CodeRabbit, if you add the app to your repo | on the pull request | its own comments, as review threads |

In T3 Code a [lead agent](lead-and-worker.md#cross-family-code-review) starts the
review by itself before it merges a change. To start one yourself in Claude Code,
use `/pr-check`, or in your project `/himmel-ops:pr-check`. Nothing refuses a pull
request that had none.

## What a finding does

**Before the pull request opens:**

- A finding goes back to the one who wrote the change. It is repaired, and in your project the reader looks again until it answers `none`. <!-- source: .claude/commands/pr-check.md -->
- The judge starts after the reader has answered `none`. In Himmel's own repository both start side by side. <!-- source: .claude/commands/pr-check.md, AGENTS.md -->
- In your project, after any edit the reader looks again before the judge does. The review is over when both answer `none` on the same commit. <!-- source: .claude/commands/pr-check.md -->
- In Himmel's own repository only the one who found something looks again, and only at the fix. A fix that adds a file or touches a file its finding did not name goes to both once more. <!-- source: AGENTS.md -->
- A missing answer leaves the review incomplete; it never counts as `none`. <!-- source: .claude/commands/pr-check.md -->

**At the merge, in your project:**

- An open CodeRabbit thread holds a merge that Claude or Codex starts, until it is dealt with. To switch that off, set `review.coderabbit` to `off` ([the choices](../setup/new-machine.md#coderabbit-optional-per-clone)). <!-- source: scripts/hooks/block-unresolved-cr-merge.sh, scripts/lib/review-merge-gate.sh -->
- `/pr-check` ends with a record in your clone: which model was the reader, which was the judge, and the commit for which both answered `none`. The merge gate reads that record. <!-- source: scripts/lib/review-merge-gate.sh, scripts/handover/record-review.sh, .claude/commands/pr-check.md -->
- With no such record for the newest commit, the gate says so and lets the merge go on. It holds the merge only where your own settings ask for a review ([reviewer modes](../configuration.md#reviewer-modes)). Then you run `/pr-check`, or you merge at your Git host yourself. <!-- source: scripts/lib/review-merge-gate.sh, scripts/lib/critics-config.sh -->

In Himmel's own repository there is no such gate: GitHub merges when its
required checks are green and every review thread is resolved.

## Answering a finding

1. **Fix it.** Change the code, commit, and let the one who found it look at the
   fix.
2. **Say why it is wrong.** Give the reason to the one who found it. It is
   settled when that one answers `none`.
3. **Move it to a ticket,** when it is real but not part of this change, and name
   the ticket.

A CodeRabbit thread is answered on the pull request: fix it, or reply with why,
then resolve the thread.

## Settings

Which model reviews a project, when a judge looks too, and whether CodeRabbit
holds a merge: [the four settings of a project](lead-and-worker.md#cross-family-code-review),
set with `git config --local`.

Two more for the merge gate on your machine:

- `critics.local.json`: how strictly the merge gate treats a reviewer on your
  machine. The fields are in [Reviewer modes](../configuration.md#reviewer-modes).
- `"review": "no_code_review"` in the same file: no reviewer gates this repo, and
  CI alone decides.

The settings that begin with `CR_` belong to the older review panel, which
`/pr-check` does not start. They are listed on the
[configuration page](../configuration.md#review-by-a-second-model).

## Where it runs

- **In your own project.** The install copies in the merge gate's reviewer
  check and the reviewer list, and `/himmel-ops:pr-check` from the `himmel-ops`
  plugin reviews the branch you are on.
  <!-- source: scripts/adopt.sh, marketplace/plugins/himmel-ops/skills/pr-check/SKILL.md -->
- **From your himmel checkout.** The `/pr-check` command ships with the himmel
  checkout, not your project. The plugin reads it from the checkout that
  `HIMMEL_REPO` names, and never from the project under review.
  <!-- source: marketplace/plugins/himmel-ops/skills/pr-check/SKILL.md -->
