# Review by a second model

Audience: an adopter or contributor who wants to know what reviews a change, what a finding can stop, and how to answer one.

> **Where it runs:** the merge gate's reviewer check and CodeRabbit run in your
> own project. The `/pr-check` review runs from your himmel checkout: its
> scripts can review a branch of your project, but the command itself is not
> installed into your project. Details in [Where it runs](#where-it-runs).

Every change is reviewed twice. `/pr-check` reviews the branch before its pull
request opens, and the merge gate checks the reviewers again at the pull
request's head before `gh pr merge` goes through. A second model family (OpenAI GPT through Codex) is what makes the review a
cross-check rather than Claude grading its own work.

## What reviews your change

The reviewers are the rows of `scripts/handover/critics.json`. As shipped:
<!-- source: scripts/handover/critics.json -->

- **codex**: an OpenAI GPT model through the Codex CLI (the row's `model`
  field pins which one). Mode `hard`, `required`. On an ordinary change this is
  the only reviewer from a second model family, except in
  [family mode](#two-reviewers-on-guard-changes): there `gemini-api` steps in
  when Codex wrote the change or is out.
- **coderabbit**: the CodeRabbit GitHub app on your repo. It reviews the pull
  request once it opens and posts threads and a commit status. Mode
  `best-effort`.
- **gemini-api** and **claude-pair**: the reviewers that make two on a guard
  change (see [Two reviewers on guard changes](#two-reviewers-on-guard-changes)).
  The author's own model family is left out. One Gemini call may cost up to
  1 USD; `claude-pair` uses your Claude subscription. The shipped `gemini-api`
  row reviews only the himmel repo.

On ordinary changes the shipped file has no standing Claude critic. The order
there is:

1. codex reviews every change.
2. CodeRabbit reviews as best effort.
3. A Claude critic runs only when no other reviewer can. This is the
   `claude_floor` field of `critics.json`, which is not a panel row. The panel
   runs one Claude critic on your Claude subscription, and sends a loud alert
   to Telegram and to the chief every time, when either:
   - a codex run fails on a usage limit (reason `quota-5h` or `quota-long`), or
   - no non-Claude critic answered and one failed for a lasting reason: auth,
     not installed or another error exit, or the panel has no non-Claude
     member at all.

   A timeout, a rate limit or the total panel deadline never runs it: the next
   round retries.
   It is the same model family as Claude, so it never counts as cross-model
   evidence, and on its own the merge still holds on the `hard` codex row. Only
   the signed context-free floor review can stand in for that row (see
   [Cross-family review](#cross-family-review)).
4. Claude through the API lane runs only in the eval work, never as a default
   reviewer.

You can design your own panel in `critics.local.json`, for example with a full
Claude setup. A row that re-adds `claude` with provider `claude-subscription`
or `claude-api` runs as a panel member, as you configured it, with no per-run
alert, and the floor stays off. A `claude-api` row is left out while the API
lane is off. A `"drop": true` row removes a panel row. `/pr-check`, a hand-run
`critic-first-pass.sh` and the review-panel eval all read the same merged
registry, so a dropped row runs in none of them. The floor is not a row, so a
drop does not touch it: a top-level `"claude_floor"` in `critics.local.json`
replaces it, and `"claude_floor": null` turns it off.
<!-- source: scripts/cr/critic-panel.sh, scripts/cr/critic-first-pass.sh, scripts/lib/critics-config.sh -->

A critic never falls back to your subscription silently. If a Claude API
critic's call would fall back to the subscription, the review is refused and
one loud alert goes to Telegram and to the chief.
<!-- source: scripts/cr/critic-first-pass.sh, scripts/cr/critic-alert.sh -->

The critic tier, `CR_PROFILE`, picks which rows `/pr-check` dispatches:
<!-- source: scripts/cr/critic-panel.sh -->

- `none`: Claude only, no external spend.
- `free` (the default when unset): the free rows. The shipped file has none,
  so the panel falls back to the paid codex critic, which spends on your
  OpenAI account.
- `paid`: the paid rows. As shipped, that is codex.

If every critic fails, `/pr-check` falls back to a Claude-only review.

## What a finding does

A finding has a severity: Critical, Important or Suggestion. Critical and
Important findings block; a Suggestion is a note. A reviewer that cannot run
blocks or is a note depending on its mode.

In Himmel's own repository the reader and then the judge start once the checks
on the pull request are green ([AGENTS.md](../../AGENTS.md)).

**With the critic panel, before the pull request opens:**

- A push leaves a review-owed marker on the branch, and `gh pr create` is refused while it is there. <!-- source: scripts/hooks/check-cr-before-push.sh, scripts/hooks/check-cr-marker-on-pr-create.sh -->
- The marker clears only when a critic actually responded at the branch tip; zero responders is a missing review, not a clean one. <!-- source: scripts/cr/clear-review-marker.sh -->
- A Critical or Important finding blocks the clear until it is ruled `disproved`, or `deferred` with a ticket key and a reason. <!-- source: scripts/cr/clear-review-marker.sh -->
- Every finding, a Suggestion too, needs a ruling before the marker clears. <!-- source: scripts/cr/clear-review-marker.sh -->
- With `CR_REQUIRE_CROSS_MODEL=1`, at least one responder must be a non-Claude critic, unless `CR_FLOOR_FALLBACK=claude-only` is set, every non-Claude lane that ran at the head is verified exhausted, and the Claude floor review has valid provenance. <!-- source: scripts/cr/clear-review-marker.sh -->
- A branch gets three full review rounds, then one delta round over only what changed since the last review. A fourth full round is refused; a few further bounded delta rounds are admitted only for the cases the round gate names (a judge NO-GO, findings all fixed at the delta head, a CI-red reviewed head, a clean merge of the base). <!-- source: scripts/cr/review-round.sh -->

**At the merge** (in your project and in a himmel checkout):

- A `hard` reviewer must pass at the pull request's head. Anything else (in progress, not yet run, rate limited, unavailable, an open finding) holds the merge. <!-- source: scripts/lib/review-merge-gate.sh -->
- A `best-effort` reviewer holds only on an open finding. Otherwise it prints a NOTE and the merge goes on. <!-- source: scripts/lib/review-merge-gate.sh -->
- An `advisory` reviewer's open findings print a NOTE and do not hold the merge, until its precision reaches the floor; then it is held as `hard`. <!-- source: scripts/lib/review-merge-gate.sh -->
- A reviewer set with no `hard` reviewer left is a config error and blocks, unless the repo says `"review": "no_code_review"`; then CI alone decides. <!-- source: scripts/lib/review-merge-gate.sh -->
- Every review thread on the pull request, CodeRabbit's included, must be resolved: `check-ci.sh` does not pass while one is open. <!-- source: scripts/check-ci.sh -->

## Answering a finding

Each finding gets one of three answers:

1. **Fix it.** Change the code and push. The fix is reviewed in the next
   round, at the new head. The finding is ruled `fixed`.
2. **Dispute it.** Rule it `disproved` with a written reason, when the
   finding is wrong.
3. **Defer it.** Rule it `deferred` with a ticket key and a reason, when it is
   real but belongs in a follow-up. A `deferred` ruling with no ticket key
   still blocks, except a polish Suggestion, which is recorded as a polish
   note (on the PR's ticket, or in the PR body) instead of a ticket.

`/pr-check` records each ruling in the review ledger for you. A CodeRabbit
thread is answered on the pull request: fix it, or reply with why, then resolve
the thread.

When a `hard` reviewer is unavailable (out of credit, rate limited), the merge
holds until it can review. Re-run it, or change its mode in your
`critics.local.json` overlay.

## Settings

The settings that change the review are in the
[Review by a second model](../configuration.md#review-by-a-second-model) group
of the configuration page:

- `CR_PROFILE`: the critic tier.
- `CR_REQUIRE_CROSS_MODEL`: require a non-Claude critic.
- `critics.local.json`: add, change or drop a reviewer on your machine. Its
  field rules are in [Reviewer modes](../configuration.md#reviewer-modes).

`bash scripts/cr/critic-panel.sh --check` prints every reviewer with its mode
and state.

### Cross-family review

When a branch records who wrote it, a reviewer of another model family must have
read it, or the review and merge gates hold the head (the merge gate only on a
branch with a signed writer row). Where Claude wrote, alone
or with another model, one Codex review is enough: run `/pr-check`. A branch only
GPT wrote needs a reading by another family, such as a Claude session. A declared single family and a Claude-only
install are excused. So is a branch with a signed Claude floor review while
every other lane is out of quota or rate limited and
`CR_FLOOR_FALLBACK=claude-only` is set: both gates pass it, the merge gate takes
it in place of the `hard` review, and each logs that it was not cross-model.

The operator can set `CR_IMPL_FAMILY_SINCE` to a `YYYY-MM-DD` date in UTC.
With the key unset, the gate runs in legacy mode. With the key set, a branch
with lineage or whose merge-base with the remote default branch is dated on or
after the cutoff enters family mode. An invalid date or a missing merge-base
for an unstamped branch is `uncomputable` and holds review.

In family mode, an `accepted` answer is an OK review at the reviewed head
from a slot member whose `responding_model` comes from a known family
outside the author set. The Claude floor can clear only for an all-Anthropic
author set, with the existing provenance and exhaustion checks.

Each signed lineage row records its source and `actor`. If the gate reports
`no-impl-family`, the chief can stamp the model with `--model` or use
`--author none` for a human or bot branch. To retire a wrong stamp, the chief
uses `--void` for its source and model. The commands belong to
`scripts/handover/set-impl-family.sh` and take `--worktree`.

Families follow the model ID. Claude, Opus, Sonnet, Haiku and Fable map to
Anthropic. GPT, Codex, o1, o3 and o4 map to OpenAI. Gemini and Gemma map to
Google. Grok and Composer map to xAI. In the [model-family table](../../scripts/lib/model-family.cjs), entries from DeepSeek through
Mistral map to DeepSeek, Alibaba, Zhipu, Moonshot, Meta and Mistral,
respectively. To add a model whose ID does not map, update `familyOf` in
`scripts/lib/model-family.cjs` and add a mapping test.

### Two reviewers on guard changes

A change to a guard (a hook, a gate, or another file the gate treats as
high-risk) can need two reviewers from two different model families.

- **When it applies.** Only in family mode, and only when the reviewer list
  sets `pair_scope`. The shipped list sets it to `blast`. Without
  `pair_scope` the rule is off.
- **What blocks.** The review-owed marker does not clear, and the merge holds,
  until both reviewers have passed at the head. If the rule applies and its
  result cannot be read, it also holds. Re-run the panel.
- **When they still count.** The same as for one review. Both keep counting
  after main is merged in without a hand edit, and after a judge's GO on the
  later commits. A pair recorded at the newer head replaces the older one.
- **Withheld suggestions.** Some suggestions are held back while the two
  reviews run. The gate prints them after it clears, as advisory notes.
- **A degraded result.** When no second family can review, the gate records
  `degraded` and its reason. A degrade lets the change continue with one
  review. It gives no extra authority to the Claude floor or to the merge.
  Outside the himmel repo a guard change written by Claude ends this way once
  Codex has reviewed it, until you add a reviewer from another family. If Codex
  has not reviewed it either, the change waits.
- **A short Claude budget.** When himmel's own budget check holds back
  `claude-pair`, the guard change waits. That is not a degraded result.
- **A spent Gemini budget.** When only the reserved Gemini budget is left, a
  guard change waits.
<!-- source: scripts/cr/critic-pair.cjs, scripts/cr/clear-review-marker.sh -->

## Where it runs

- **In your own project.** The install copies in the merge gate's reviewer
  check and the reviewer list, so `gh pr merge` holds there on the same rules.
  CodeRabbit reviews pull requests on your repo once you add the app.
  <!-- source: scripts/adopt.sh -->
- **From your himmel checkout.** The `/pr-check` command ships with the himmel
  checkout, not your project. Its scripts take the repo from the working
  directory and the himmel scripts from the checkout that `HIMMEL_REPO`
  names, so they can review a branch of your project.
  <!-- source: scripts/cr/pr-check-context.sh -->

Your project has no review-owed marker, so nothing there refuses
`gh pr create` before a review.
