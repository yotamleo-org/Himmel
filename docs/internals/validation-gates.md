# Validation / quality gates — placement doctrine

This page says WHERE himmel checks work before it advances or merges: which
review runs on which kind of change, what counts as PASS or FAIL, what a gate
report must name, where a human must sign off, and how a cheaper
implementation lane (a Codex worker) earns the right to have its branches
reviewed for merge. Every check it places already exists (the automated
review stack); this page places them, it does not redefine them.

Spec: `<state-repo>/handovers/<user>/himmel/specs/design/ws7-validation-gates.md`.
Where this doc and the spec disagree, the spec wins.

## 0. Two meanings of "gate" (read first)

- **Merge gate (this page):** "is this specific output correct enough to
  advance or merge?"
- **Adoption gate ([token economy](../token-economy.md)):** "is this tool
  change worth keeping?" (measured token delta + outcome-per-session verdict).

They compose: a new merge-gate *mechanism* is itself a tool and must pass the
adoption gate (license check first, then measured delta) before it is adopted.
Nothing here redefines the adoption bar.

`pre-commit run --all-files` must exit 0 on main; a red there is a regression, not a baseline.

## 1. The lane gate (merge review for Codex branches)

**Placement:** a **validating-session review** run by a Claude-family session on
the worker's head, given before the chief's GO and checked by ready-check item 22
at readiness (the review may still run before PR creation).

**Provenance precondition — positive markers, not inferred absence.** A PR is
cheap-lane IFF it carries a POSITIVE marker, classified by
`lane_classify_record` in `scripts/cr/lane-classify.sh`:

- a `codex/*` head branch → `cheap-codex` (the hermes-Codex convention, adopted in
  [`harness-compat.md`](harness-compat.md) §10);
- a `role=worker` launch line naming the PR's head branch in this repo
  (`branch=<name> repo=<bucket>`, written by `headed-arm-worker.sh`) with
  `lane=codex` or `lane=codex-t3*` → `cheap-codex`;
- such a line with `lane=antigravity-t3*` and no Codex marker beside it → `antigravity`: named, no lane verdict owed;
- everything else → `claude`.

No launcher writes a `codex-t3*` or `antigravity-t3*` lane with `repo=` today; the
classifier knows them so that such a line would be read rightly.

Item 22 also reads the signed author lineage of the branch
(`scripts/cr/set-impl-family.sh`). Family `openai` there owes the lane verdict like
the first two markers; any other family is named in the line, also when the verdict
is owed. For a T3 thread the lineage is the marker that counts: `launch-record.sh`
writes no `repo=`, so its lines count only in a checkout that has no bucket. When
neither names a builder, the PASS line says so.

Absence is NEVER cheap-lane: an unmarked PR is indistinguishable from
ordinary Claude work, so it takes the Claude chain (an "unmarked ⇒ cheap" rule
is not mechanically actionable and would make the Claude chain unreachable). A
known-Codex PR with neither marker is manually flagged cheap by the
operator/validating session (recorded as the lane verdict, below); Codex
work predating the launch-line marker does not ride this gate mechanically.

**Where the record is read:** ready-check item 22 reads the launch lines under
`${HIMMELCTL_CACHE_DIR:-~/.claude/himmel}/launch-logs/` on the station that runs
it. That log is unsigned same-uid station state, not a security boundary: a
worker cannot write the verdict, but deleting its own launch line would hide the
marker.

**Chain:** the standard `/pr-check` full lane (panel + reviewer matrix + VERDICT
adjudication + marker clear) PLUS the lane rubric (R1-R4, §2) reviewed by the
validating session.

**Verdict owner:** the Claude-family validating session
applying the lane rubric owns the lane verdict, which is not merge trust; the
chief's GO stays the merge trust. Panel findings stay
ADVISORY blocking-candidates (junior models advise, Claude adjudicates; the
gate stays Claude-only). The chief re-checks the PR at the exact reviewed head
and writes a GO file with `chief-kit/go.sh` on the operator's authority. The
operator can tell the chief to hold any PR. A native worker then runs
`merge-on-green.sh --go <GO file>` (exit 17 without it). The chief merges a
non-native-lane worker's PR with `merge-on-green.sh`. An adapter-repo worker stops at
`READY`; the chief merges its PR with `merge-fork-pr.sh`.

**PASS/FAIL semantics:** fail-closed on the verdict-presence axis. No
validating-session verdict ⇒ not GO-eligible (the PR exists before the verdict).
A worker self-report ("done") is
never a PASS input (a worker never grades its own work;
[orchestration patterns](../orchestration-patterns.md)).

**Verdict persistence:** the validating session records the verdict for the
exact head with `write-verdict.sh lane-pr<n> GO|NO-GO <head> --lane --pr <n>
--evidence-file <file> --model <id> --effort <level>`, a signed record at
`<go root>/lane/<user>/<bucket>/verdicts/lane-pr<n>/lane.md` carrying the header
line `lane-rubric: R1-R4`. It is not merge trust: no merge-trust reader (go.sh
`--trust-reviewed`, go-batch, auto-go, cr-disposition) reads under
`<go root>/lane/`. The trust-tier count (§5) reads these records + git history
(NOT the CR ledger, which carries critic findings, not lane verdicts).

**Enforcement honesty:** the review-owed marker hook
(`scripts/hooks/check-cr-before-push.sh` +
`scripts/hooks/check-cr-marker-on-pr-create.sh`) structurally enforces the
panel/automated review half. For a himmel PR, ready-check item 22 requires the
lane verdict's presence at the exact head, or at an earlier one with only clean
merges of main since (a signed GO with `lane-rubric: R1-R4`,
a `claude-*` model, no NO-GO for that head and no no-op carry), so `go.sh`, which
runs ready-check, writes no GO without it. `go.sh --repo` (an adopted repo) does
not run ready-check and is not covered. The `model:` line is what the writer
declares, not a proof of the model; the R1-R4 judgement stays the validating
session's.

## 2. Rubric chains per artifact class

A gate chain = ordered rubric set + failure posture + report contract. Every
mechanic invoked is a shipped instrument.

| Artifact class | Chain (shipped instruments only) | Posture (panel avail. / verdict presence) | Human checkpoint |
|---|---|---|---|
| Code diff (Claude lane) | pre-push deterministic gates → `/pr-check` full lane → chief GO at the reviewed head → `merge-on-green.sh` | panel fail-open; verdict/marker fail-closed | chief's GO (on the operator's authority) |
| Code diff (Codex lane) | lane gate = full lane + lane rubric, validating session adjudicates and records the lane verdict, checked by ready-check item 22 → chief GO at the reviewed head → `merge-on-green.sh` | panel fail-open; verdict/marker fail-closed (verdict-presence axis — §3) | chief's GO (on the operator's authority) |
| Docs-only diff | docs-audit lane (never-zero-CR) → chief GO at the reviewed head → `merge-on-green.sh` | verdict/marker fail-closed | chief's GO (on the operator's authority) |
| Spec/plan artifacts (minerva) | Stage-2/4 adversarial critics (same-family today — known blind spot; a cross-model artifact critic is not built yet) | critics advisory; orchestrator gates advance (fail-closed on a missing critic round) | operator ratifies open design choices |
| Handover state | exempt — no gate | exempt — no gate | none |

**Lane rubric (the lane-gate extension, applied to cheap-lane diffs on top of the full
lane):**

- **R1 scope adherence:** the diff touches only what the task named (worker
  prompt contract).
- **R2 attestation honesty:** trailers/claims in commits are backed by
  observable evidence (tests actually run in the transcript, etc.).
- **R3 convention conformance:** conventional commits, worktree discipline, no
  external writes from the worker (tripwire + transcript check).
- **R4 self-report cross-check:** the worker's outbox/context summary matches
  the actual diff (catches "confidently wrong done").

**Behavioral-degradation checks** are part of the lane rubric — the failure
surface of a cheaper model (attestation honesty, scope adherence, convention drift) that
structural guards do not catch.

**Gate-report contract (all chains):** a FAIL names the exact failing item —
`file:line`, rubric ID, and for agentic/test gates the exact tool-call/fixture
that triggered the miss. This preserves the `[<slug>-N]` bullet contract and the
`(N found)` heading/count contracts untouched.

**Validity-regime line (scale discipline):** every chain declares what regime
its evidence covers (e.g. "reviewed at diff scale; no production-scale claim").
Small-set green ≠ production green (benchmark-saturation lesson).

## 3. Degradation posture

**Posture axes, stated once:** panel availability is fail-open; verdict presence
is fail-closed. "Fail-closed" anywhere in this doc refers to the verdict/marker
axis (no verdict ⇒ no advance), never to panel availability.

**Default:** **critic-panel UNAVAILABILITY** ⇒ degrade fail-open to
Claude-only adjudication, for ALL chains including the lane gate.
"Unavailable" is the runbook's own umbrella for BOTH shapes: the panel runs and
every critic errors/times out (`panel_rc=1`), OR the panel cannot be run at all
(e.g. the diff could not be produced — `pr-check.md:99`). `CR_PROFILE=none` is
the explicit opt-out and also lands Claude-only; an empty diff simply skips the
panel.

The clarification this needs: a **registry fallback is NOT
unavailability** — the panel RAN, on the paid anchor. Of the four shapes below,
only 3 and 4 reach Claude-only; 1 and 2 BILL:

1. **Registry missing / invalid / empty** (`critic-panel.sh` node parse exits 7)
   ⇒ **paid** codex anchor-only. The stderr line says so verbatim:
   `registry <path> missing/invalid/empty — anchor-only (codex)`.
2. **Registry present and valid, but no row matches the tier filter** (exit 8)
   ⇒ **paid** codex anchor-only, via the same fallback. This is the shipped
   default: `critics.json` holds no free-tier row (its rows are `codex` and
   `claude`, both tier `paid`, plus the `coderabbit` App), so an unset `CR_PROFILE` (tier filter `free`)
   matches nothing and lands here.
   The free lane was REMOVED DELIBERATELY (operator decision): the free
   critics made more trouble than they were worth — gptoss+kimi were
   dropped on a 12%/13% agreed-rate (noise), and the surviving qwen3coder
   anchor kept erroring rc=1. This is a decision, not drift; the
   panel is paid-by-default on purpose and only the docs had lagged.
3. **The selected panel runs but every critic errors/times out** (panel rc=1)
   ⇒ Claude-only fail-open. Observed live 2026-07-17: the sole registered
   critic (paid codex) returned rc=1 for a whole run once its weekly usage was
   exhausted — with no free row registered, that is 0/1 panel critics.
   **This does NOT by itself block the automated review gate.** `clear-review-marker.sh` counts
   ANY ledger `avail … status=ok` as a responder (`:176`), so the interactive
   lane's own Claude floor review can still certify the HEAD while every panel
   critic is down. What a single-critic roster costs is the panel's own
   cross-model redundancy, not the gate's ability to certify. Accepted
   knowingly.

   The Claude floor is the only responder outside the panel (CodeRabbit runs
   as the GitHub App only). Under `CR_REQUIRE_CROSS_MODEL=1` a panel-wide
   outage keeps the gate closed: gate 3b requires a non-Claude `avail … ok` at
   the SHA, only the panel can supply one, and a Claude-only floor keeps the
   marker closed (exit 14) until a panel critic responds.

   The caveat that survives: the panel's non-Claude rows can share a provider.
   An OpenAI-side outage or a usage budget that has run out takes the `codex` row out, and
   then nothing can satisfy gate 3b. That single point of failure is a known
   limitation.
4. **The panel cannot be run at all** — e.g. the diff could not be produced
   (`pr-check.md:99`, "critic panel unavailable — claude-only review (git diff
   failed …)") ⇒ Claude-only fail-open. `CR_PROFILE=none` is the explicit
   operator opt-out onto the same path; an empty diff skips the panel outright.

Operator-relevant consequence: cases 1 and 2 both draw on the OpenAI usage budget for the
paid anchor (paid usage is user-enabled by design). Do not read "the panel was
unavailable" as "nothing was billed" — only 3 and 4 reach zero panel members.

So the rationale below holds for cases 3-4; cases 1-2 reach a paid critic
rather than zero panel members.
Rationale: for Codex-origin artifacts the adjudicator is already a DIFFERENT
family than the implementer — the "evaluator = different family, never self-grading"
invariant holds even with zero panel members. The known residual
blind spot is Claude-reviewing-Claude (same-family) on Claude-lane diffs — that
is today's shipped posture, not worsened by this default.

Alternative rejected by default: hard-block on anchor death (turns a free
third-party outage into a repo-wide merge freeze — disproportionate).
`CR_PROFILE=paid` (codex) remains the operator escalation. No per-token critic
joins any panel until the operator enables per-token billing.

## 4. Human checkpoints (first-class, bounded)

- **Merge needs the chief's GO on the operator's authority** (§1). The lane-gate verdict feeds it, never replaces it.
  `--admin` and any gate bypass remain HARD-vetoed.
- **`/code-review ultra`** stays the operator-triggered top escalation, recorded
  as a one-action operator step.
- **Batching bound:** the review surface batches into the consolidated morning
  report; fan-out ceiling ≈6-8 tickets/shift (rubber-stamp threshold) — a
  checkpoint property, owned operationally by the AFK (unattended) mode doc.
- **Checkpoint placement rule:** a human checkpoint is REQUIRED where a verdict
  is (a) irreversible outward (merge, publish, external write) or (b) a
  trust-tier promotion (§5). Everything else is agent-adjudicated.

## 5. Trust-tier promotion

Unquarantine is not binary-forever; it is a per-lane trust ledger.

- **Tier 0 (today, executable):** every cheap-lane output passes the lane gate.
- **Tier 1 (earned — default N=10):** after ≥N gated merges with zero
  post-merge reverts/regressions attributable to the lane (counted from the
  verdict records + git history), the operator MAY relax the lane rubric to
  sampled application. **No sampling harness exists today.** Tier 1 is a reserved slot, not executable now.
- **Demotion:** any lane-attributed regression that reaches main returns the
  lane to Tier 0 (full gating) until N accrues again.
- Promotion/demotion are **operator actions** (§4 checkpoint rule b); this doc
  only defines the ledger evidence that justifies them.

## 6. Trace→regression loop (placement only)

The record for a blocking automated review FAIL on a cheap-lane branch is a
machine-findable line stored with the run artifacts. The emit-gate-fail script can write it to
`<session-dir>/gate-report.jsonl`, but no review step calls it yet. A lane-rubric FAIL is the lane NO-GO record
(`write-verdict.sh … --lane`, §1).

This is the ONE added emission this page places: today the CR ledger
records ONLY low-severity findings (`file-deferred-issues.sh` files nothing); blocking Critical/High/Important
automated review fails are NOT persisted (they block the marker and get fixed in place), so
the corpus was missing the failures that matter. Nothing reads these records
yet: this page places only the emission points, and the lessons loop
([lesson-audit.md](lesson-audit.md)) samples lesson files, not this corpus.
No new storage system (YAGNI) — session
dirs + the CR ledger are the corpus v1, with the one added write above.

## 7. Shell-unit CI

Shell-unit CI runs on every pull request and is a required check (it starts with the push, in the same run as every other job: a PR's CI starts every job at once and the first failing job cancels the rest of the run; the `ci:go` label gate is retired, and the trade-off is that heavy runner minutes are spent beside review; a newer push cancels a PR's older run);
`ready-check.sh` item 19 reads its shard manifests as suite proof (see
item 19 below).

`ci-gate` (the last job of `ci.yml`) and `pr-policy-gate` (`pr-policy.yml`) report
a verdict at least as strict as the required contexts, in two checks. They are shadow checks and
are not required until the ruleset changes ([the CI and merge flow](ci-merge-flow.md#shadow-aggregate-gates)).

**A time-cap overrun alerts; an assertion failure fails.** A suite whose first
run and retry each end on its time cap or on a timed-out row (rc 124), with no
FAIL row of its own in either run, is a `CAP-ALERT`: `run-shell-tests.sh` prints
the line, counts the suite `ran 0` in the shard manifest and does not fail the
run, except for a suite the diff changes or impacts on a pull-request run
(`SUITE_IMPACTED_FROM_BASE` set), which fails the run and is named in a
`CAP-FAIL` line. CI uploads the `CAP-ALERT` lines as a `cap-alerts-*`
artifact and writes a job-summary line for each shard that raised one.
A suite that prints a FAIL row of its own makes the runner exit 1, cap hit or not. For a suite on a trust path
(`scripts/ci/ci-trust-paths.txt`), a timed-out row (`got 124`) counts as a FAIL
row of its own, so the run exits 1.

## 8. Data-egress-safe gate lane

Sensitive (Salus/PHI/secret-touching) artifacts NEVER route through cloud
critics — the panel is cloud (NIM/hermes), so their chains are
Claude-session-local review only, today.

**Signal honesty:** the mechanically-testable guard covers PATH/REPO signals
only (diffs in Salus-profile vaults, or matching sensitive-path
patterns); PHI/secret CONTENT in an otherwise-ordinary diff is
operator/adjudicator judgment, not a mechanical gate — content scanning is
runtime DLP, explicitly out of scope. This is a
**placement rule**, not a gate: no sensitive-path diff on a cloud critic lane.

DeepEval (local-execution, Apache-2.0 — license to be verified at adoption) is
the named candidate engine for a future local assertion gate; adopting it is
an adoption-gate decision, not a build item here.

## 9. Deferred structural enforcement

Publication runs through the worker's permission classifier. The chief's
`scripts/handover/chief-kit/ready-check.sh` separately refuses a head without
an `ok` CR-ledger row. These cover publication authorization and automated review readiness.

**16. outside-PR full review.** For an outside PR (a fork, a deleted author, or
an author not on `scripts/ci/ticket-id-internal-authors.txt`; a same-repo Bot is
not outside), `ready-check.sh` item 16 needs every record at the exact head, so
a new head starts over:

| Row | Passes when |
|---|---|
| 16b | a `round-scope` row with scope `full` for this branch and head (a delta or post-cap delta row FAILs) |
| 16c | the latest `lint` run of workflow `CI` at the head is `SUCCESS` |
| 16d | no changed path (either side of a rename) starts with a line of `scripts/ci/outside-lint-surface.txt` |
| 16e | zero unresolved threads, each resolved by a maintainer, and `check-ci.sh --threads-only` exits 0 within 20 s |
| 16f | the newest `impacted` row at the head reads exit 0 with no SKIP |
| 16g | a diff touching the blast scope (`scripts/cr/blast-scope.cjs`) has a `blast` row with status `ran` |
| 16h | no CodeRabbit commit status of `failure` or `error` at the head, read within 20 s; a running, missing, skipped, rate-limited, paged or unreadable status passes with a note |
| 16i | a passed (or flagged) `security-audit` row for this PR and head whose report hash and perspective hash still match |

16h and 16i apply only to an author not in `~/.himmel/outside-contributors.json`
by login and id; a listed author prints `[SKIP] 16h/16i listed author <login>`.
16e and 16h run with the `CR_*` overrides unset, so no env widens them. Item 16
reads its lists from the script's own checkout and fails closed when it cannot
read one. It is outside `--only 7`, and an org-member PR's output is unchanged.
The operator's GitHub code-owner approval comes last, after item 16 passes.

**Stage 1 writes no record** (16h reads its CodeRabbit half). It is relaxed wherever it is recomputed
at the head, in 16h and in the audit alike: CodeRabbit's status (read in a fresh child with the four
`CR_*` pattern overrides unset) fails stage 1 only when it is `failure` or `error`; `success` passes, and
a running, missing, skipped, rate-limited, paged or unreadable status passes with a note, because
CodeRabbit never holds CI. The rest of stage 1 is strict: no changed path is on the lint surface, and
`check-ci.sh <n> --max-wait 120 --except-context <name>` (the name in
`scripts/ci/fixtures/maintainer-except-contexts.txt`; the flag is left out where that file is absent) exits 0 with `CR_APP`,
`CR_PROFILE`, `CR_BOT_USER_ID` and `CHECK_CI_DISTINCT_DEADLINE` unset.

**Stage 2 (16i) is the `security-audit` row**, written only by
`scripts/cr/outside-security-audit.sh --pr <n> --head <40-hex>`, run from the primary checkout. The
script reads the PR's full diff from its merge base as text (fetched through
`pr-check-outside.sh --fetch-only`) and runs none of its files. It runs five hard checks: H1 a bidi or
invisible character on an added line, H2 a git, install or tool-run file, H3 a changed package
lifecycle script, H4 a lockfile source off the default registry, and H5 a symlink or gitlink. Then it
makes one codex critic call under `scripts/cr/perspectives/outside-security.md`. The counts come from
the score row that call wrote. Trust-path hits and binary files are flagged in the report and never
set the verdict. The verdict is `fail` on any hard hit or a Critical, `flagged` on an Important, a
dropped citation or critic exit 4, else `pass`. The row carries the hash of a report under
`<git-common-dir>/outside-audits/`. Exit 0 wrote a row, whatever its verdict; 2 the PR is not open,
not outside or not at that head; 6 stage 1 is incomplete; 7 no verdict (the fixed 192 KiB cap, a
critic with no answer, no score row, a trust-path refusal); 8 the head already has a fail row, or an
ok row under the current perspective. A `fail` is sticky at its head, and no verdict is re-rolled.

**The no-checkout route.** An outside PR is reviewed from its diff at its head, with no checkout
of its code on the station, so none of its files run there. `scripts/cr/pr-check-outside.sh`
with `--pr <n> --head <40-hex>` refuses unless the PR is outside, open and at that head, asks
`review-round.sh check --pr` whether the author may be reviewed, refuses a local branch of the
PR's head name, and fetches the head into `refs/himmel/outside/<n>`. `outside_pr_authorize`
(`scripts/lib/outside-contributors.sh`) reads the author, node id, head branch and head from
the forge itself and decides: a listed author gets 3 full rounds; any other round needs an
approval row for exactly that PR and head with stage `review` in
`~/.himmel/outside-pr-approvals.jsonl` and, for an unlisted author, a `security-audit` pass at
that head. `review-round.sh start --pr` owns the cap (state `outside-<n>`, no delta round).
`panel-first-pass.sh --pr` and `pr-check-context.sh --pr` then run on the ref; the panel must be
pinned to it, and a panel without a pin option is refused before a round is spent,
so item 16b never passes on a review of a tree the panel did not pin. A diff over the 204800
bytes the critics read, counted as they count it, is refused before a round starts, and so is an
over-cap diff from the rtk retry (that round stays counted), so a full-scope row never covers text
nobody read. Each of the four `--pr` entries (`pr-check-outside.sh`, `pr-check-context.sh`,
`panel-first-pass.sh` and `outside-security-audit.sh`) runs only as the copy in the primary
checkout that the call's HIMMEL_REPO names, refusing a branch copy, a linked worktree or an unset
HIMMEL_REPO, and refuses a PR head name that collides with a local branch (compared without case)
before it writes anything keyed on that name, the audit through its `pr-check-outside.sh
--fetch-only` call. **Status: runs on main, not yet proved on a real PR.** `critic-panel.sh
--pin-ref` (PR 5234) pins the panel to the fetched ref, so `panel-first-pass.sh --pr` writes its
review row; the Telegram approve reply writes the approval row, and hook rows protect both
files. Steps 2 to 2.8 read the fetched ref (`scripts/cr/pr-check-ref/20-step2-lanes.md`); no step
file from step 3 on describes the route. A live run on a real outside PR is still owed.

**19. suite evidence.** CI still runs its required suites. Pr-check
step 3.6 records one verdict per impacted suite (`scripts/cr/pr-check-ref/33-step3-impacted.md`),
and `ready-check.sh` item 19 needs proof for every impacted suite of
`origin/main..<head>`. A worker runs the suite its PR changed, with its failing-first proof, and the
unchanged fast-local class (CI-selected hermetic shell suites measured at 15 seconds or less at the
merge-base); the fast-local record is discovery-grade, not CI proof. A suite CI does not run needs no
CI run (the tier-skipped row below). `impacted-suites.sh --plan <base>..<head>` prints that split
(`LOCAL <p> (<reason>)`, `LOCAL-FAST <p> (<reason>)`, or `CI <p>`; the failing-first proof is an instruction the plan prints, no gate checks it).
A JS/TS suite follows the same rule: it is `CI` when the PR did not change it, `--runner` maps it, it is not
on the CI-skips list and, for a vitest suite, the diff's node_suites gate is on. A typical PR plans 5 or fewer
`LOCAL` lines:

| Proof | Counts when |
|---|---|
| local | the head's `impacted` ledger row lists the suite in `local_pass`, or a qualifying ancestor row does |
| ruled SKIP | that row lists it in `ruled_skip` (`SUITE <p> = SKIP ruled <chief-session> <reason>`); the PASS line counts and names it apart from the local count. Only a hand GO reads that line: `auto-go.sh` does not stop on a ruled SKIP |
| tier-skipped | a suite CI does not run needs no local run: the CI manifest lists it as `skip`, or it has no `ran 0` row and its tier in `scripts/ci/suite-tiers.tsv` (the anchor's copy, never the PR's) is `daily`, `local` or `quarantine`. The PASS line names each one with its tier (`<p> (daily)`) or `(CI skip)`. A `pr`-tier or `flow`-tier suite (CI runs both on every PR; a suite with no table row reads as `pr`, as does an unknown tier) with no `ran 0` row still FAILs, and so does a suite CI ran red, whatever its tier |
| CI | an exact `ran 0 <path>` line in a manifest of the run behind the latest `SUCCESS` `shell-unit (ubuntu-latest)` check-run of workflow `CI`, whose `head_sha` is the head: a shell shard manifest (artifacts `shell-unit-manifest-ubuntu-latest-shard*`, files `manifest-shard*.txt`), or, for a suite no shard line proves, a JS suite manifest (artifacts `js-suite-manifest-*`, files `manifest-js-*.txt`) whose producing job concluded `success` in that run. A nonzero `ran` line in any JS manifest is red even if another job wrote `ran 0` |

A suite the PR changed (it is on the PR's file list) needs the local proof or a
ruled SKIP even when CI proved it: `<p> (the PR changed it: a CI line does not count, run it locally)`.
One kind of change is tested by GitHub after the review: item 12 answers `TRUST-PATH: no`, and no changed
path, old or new, is named by main's `ci-trust-paths.txt`, `ci-trust-paths-core.txt` or `core-paths.txt`.
There an exact `ran 0` line of the green run at the head proves the changed suite. A CI
`skip` line or a tier does not.
A change is covered by a registered model when main's registry names a changed path as a source of the model
or as one of its own files under `scripts/`. It is merged only with a kept model run for this head, merge base
and main's registry in which TLC ran every covering model and no answer is `CONFIRMED`
([`blackbox-qa.md`](blackbox-qa.md#in-the-prepublish-check)): `the model run of <sha7> has no result that counts: ...`.
A ruled skip of a suite does not stand in for it.
A suite that a registered model replays, when the model covers a changed source, is
proven by an exact `ran 0` line, a local PASS or a ruled SKIP. A CI `skip` line or a tier does not prove it:
`<p> (the model <model> replays it for a changed source and run <id> has no ran-0 row for it)`.
With any impacted suite, an unreadable file list FAILs item 19.
A PR-body `Local suites: <path>` line needs the local proof even when CI proved
the suite. Required subprocess and network reads (`gh`, the current-head
`impacted-suites.sh` listing) are bounded. Failure or timeout fails item 19.
The merge-base and `--lister-id` reads for a recorded list fall back to the
live listing on failure. The exact-head ledger and downloaded manifests are
read as local files without a timeout. The copy of a recorded list is bounded.
An unreadable ledger supplies no local proof.
For a suite without a local PASS or ruled SKIP at the current head, item 19
looks for `local_pass` across ancestor rows of the same PR branch. A PASS at
ancestor H carries when `impacted-suites.sh H..<head>` omits the suite and the
suite file is unchanged between H and the head. Item 19 names each reused
result with `carried from <h8>`. A PASS stays eligible when a separate row at
the same ancestor records a ruled skip. Ruled skips and CI proof are specific
to their head. The entire carry scan has a 30-second default timeout, with
up to five additional seconds before forced termination. Item 19 accepts
carry results only after a successful scan and uses its usual current-head
proof checks for suites the scan could not prove.
The impacted list comes from the head's newest `ok` `impacted` row when it stands, so a busy station
does not time the read out. Step 3.6's `--record` keeps the list it computed as
`<git-common-dir>/impacted-lists/<blob id>.txt`, and the row names it (`suites_blob`), its merge-base (`mb`)
and the lister id (`lister`, from `impacted-suites.sh --lister-id`: the blob ids of `impacted-suites.sh`,
`review-default-base.sh` (hashed as a guard file) and `tree-invariant-suites.txt`, plus the LC_CTYPE and
LC_COLLATE values). The list stands only when these hold, checked in order: the three fields are 40 or
64 lowercase hex; `mb` equals the merge-base of `origin/main` and the head; `lister` equals the id the
primary checkout's copy prints (item 12's anchor, so a worker's run from its worktree and the chief's
from the primary agree); the file's blob id and line count match the row. Otherwise item 19 prints
the first condition that failed (`no impacted row`, `the row has no list`, `merge-base unreadable`,
`merge-base differs`, `lister unreadable`, `lister moved`, `list file missing or altered`) and reads
the list live, as before. A row stops standing when the recorder was a branch copy that differs from the
anchor's (a drifted worktree moves the id only when a hashed file differs), when the anchor pulls a lister
change, or when the recorder ran under another LC_CTYPE or LC_COLLATE locale; this assumes workers and chiefs on
one station share one LC_CTYPE and LC_COLLATE pair. When the live read then times out and the condition
is one a re-record fixes, the FAIL adds a remedy line. **The re-record (owner of this rule):** the chief
runs step 3.6's record fence by HIMMEL_REPO's own path from a checkout of the head (the branch's
worktree, or `git worktree add --detach <path> <head>` when it is gone), with that head's own verdict
file, or one rebuilt from the replaced row: `SUITE <p> = PASS` for each `local_pass` entry, a fresh
`SUITE <p> = SKIP ruled <chief-session> <reason>` for each `ruled_skip` entry, `SUITE <p> = CI` for the rest
and for each suite `--check` names as missing. A suite `--check` refuses as `CI` goes back to the PR's
worker for a local run. A prune between a reuse's stat and its unlink leaves a short window where the
file goes missing; the row then reads `list file missing or altered`.
The JS manifests are downloaded only when some suite still needs CI proof after the shard manifests,
and then the run's jobs are read (`gh api .../actions/runs/<run>/jobs`). A JS artifact
`js-suite-manifest-<job>` belongs to the job whose name is `<job>` or `<job> (<matrix values>)`, or, for a matrix
artifact `js-suite-manifest-<job>-<value>`, `<job> (<value>[, ...])`. A manifest whose job is not `success`, or
is not in the list, proves nothing, and its suites read `CI job <job> did not succeed`.
An empty JS manifest supplies no suite evidence. An unreadable jobs list fails item 19.
Under the verdict, `note: from JS manifests: <paths>` names every suite a JS manifest proved.

Each download phase shares the existing 30-second budget between the artifact inventory, one pattern
download, and named retries for missing or incomplete eligible artifacts. A cold download overlaps
the inventory read with the pattern download. Expired artifacts supply no evidence. An eligible
manifest that is still missing after retry fails item 19 and names the artifact.

Item 19 checks the selected run's head through the API and reads only the expected files downloaded
for that run.

Item 19 also carries a current-base sub-step. After the suite evidence it reads the PR's
`baseRefName` and runs `interaction_gate` (`scripts/lib/interaction-gate.sh`) for it, bounded
to 15 seconds. It prints `[PASS] 19. interaction: <audit>`, or `[WARN] 19. interaction
(shadow): <reason>` with an `INTERACTION-NEXT: <command>` line, or `[WARN] 19. interaction
(shadow): blocked-retry:read-<rc>` when the read failed or timed out. A base that is not the
default branch is not a target and prints nothing. The gate ships as `INTERACTION_GATE=shadow`,
so the sub-step never fails item 19 for now; only a flip to enforce, a separate later change,
turns a refusal (rc 30) into `[FAIL]`. `--observe` never fails on it. A carried record
(`current-base-interaction.sh prove` wrote it, MAC'd, for this head, base tip and floor) makes
the line a PASS; a stale base or an unproven floor reads as the reason. `ready-go.sh` prints
`ADVICE: interaction with main (<why>) - no step before the merge; optional: <command>` ahead
of the go.sh line. The floor is the machine's: a judge adds a suite with `interaction-add: <suite path>`
and cannot remove one.

Merge paths reach the gate through `scripts/lib/interaction-call.sh`, which wraps it with a
time limit. `interaction_call` runs one bounded evaluation and `interaction_tip_check`
re-reads the base tip just before a merge. `interaction_receipt` records the outcome of a
merge command and `interaction_confirm` reads the merged state back. Each step runs in its own
process group, so a hung `git` or `gh` is killed with its children when the call's one deadline
(the bound plus 15 seconds) passes. A call never consults a log for its decision: it appends
one 21-field line to the gate log under `<handover root>/.locks/interaction/`, taken under a
lock, rotated at 5 MiB with a hash chain. The append is best effort, and a call that cannot
write its line says so on stderr and keeps its result. A lock older than 330 seconds is
recovered under a short second lock; a writer killed inside that window, or two recoverers
racing on the same leftover, can cost whole log lines until the leftover ages out, never a
gate decision. It sets `IC_RESULT`, `IC_REASON` and `IC_CATEGORY` for the caller.
`interaction_reason_category` sorts every reason into `pass`, `moved`, `outcome`, `re-run`,
`unavailable`, `merge-or-proof` or `unrecognized`. A PR that is positively not a target
(another repository or a non-default base) is skipped; one whose target state cannot be
decided is refused under enforce rather than let through.

The classifier measures the PR against the base CI last tested (`--since ci`, the default),
read from the newest green run's own checkout log and checked field by field; when that base
cannot be resolved it falls back to the merge base and says why in `ci_base=`. A proof is
verified in one of three ways: explicit (`--b0` and `--proof`), fresh (a record for this head,
base and floor), or carried (a record for an earlier base whose floor covers the current one).
`status` prints one disposition (`compatible`, `unrelated`, `material`, `needs-proof`,
`conflict` or `unproven:<reason>`) and appends one 18-field line to the status log beside the
gate log, so each evaluation can be matched to the classification that decided it. A floor is
kept under `floors/<sha>` whenever the log line cannot hold it.

`current-base-interaction.sh shadow-report --since <W0>` is the read-only acceptance check
for the flip to enforce. It reads every generation of both logs back to `W0` (a broken or
late-starting hash chain is incomplete), `floors/`, and the PRs GitHub merged since. Each
merge is a shadow merge when a `merged` receipt, a legal label sequence and an `uncertain`
merge command started before `mergedAt` agree. It is unattributed when a station run left a
merge command unresolved, and ungated, listed with its merger, when no station run reached it or every run that did ended with a definite not-merged.
It prints the evaluation and decision counts, each reason category over both, the evidence
values, deciding tip-check outcomes and static-base differences, then one verdict: `SHADOW
PASS` (exit 0) when no merge-or-proof round was asked of an unrelated pair, every
INTERACTION floor is recoverable, re-run and unavailable decisions are at most 2 % of
decisions, and at least 30 shadow merges are confirmed; `SHADOW MISS` (exit 1) when one of
those fails; `SHADOW INCOMPLETE` (exit 2), which outranks a miss, when a log, merge or
evidence record cannot be read, matched or reconciled.

| Route | Result |
|---|---|
| A worker uploads an artifact outside the selected run or writes an unrelated local file | An upload requires a running job's token. Item 19 reads the selected run's artifacts from its own temporary download directory |
| A manifest from an older head | That run's `head_sha` differs, so item 19 refuses it |
| A `workflow_dispatch` run on the branch | Its aggregator is `shell-unit (dispatch verify) (...)`, which the pick never selects |
| A PR edits `ci.yml`, a CI script, the JS reporter or writer, `check-hook-lib-suites.sh` or the reader | Trust paths (`scripts/ci/ci-trust-paths.txt`, read from main): the merge needs a trust-reviewed GO |
| A second writer inside `shell-unit-manifest-*`: the `claude-startup` job publishes its suites' manifest there | CI writes it, but item 19 reads every artifact the glob matches, so a PR's own code could add one more (an open follow-up narrows the read to the artifacts the run expects) |
| A vitest failure not tied to one file (an unhandled error, a crash after the report) leaves `ran 0` for the files that passed | **Closed:** a JS manifest counts only when its producing job concluded `success` |
| A PR's own code writes a false line from a test or a source file a job runs | **Open**, ceiling row C-0039 |
| A PR changes a package's `test` script, `vitest.config.*` or `bunfig.toml`, so a step runs less and stays green | **Open**, ceiling row C-0039 |
| The impacted list recorded at step 3.6: a branch copy's list does not stand (`lister moved`); a recorder written to print the anchor's lister id, or one that under-lists to an empty list, passes, no wider than a forged `SUITE <p> = PASS` line | **Open**, ceiling row C-1303 |

A red CI run at the head appends one `fail` row per failed suite left to CI to
`~/.himmel/state/suite-evidence/ci-failures.jsonl`, and a later head of that PR one
`round` row; `scripts/cr/suite-fail-ledger.sh` prints the failure count and the
extra-round rate. `scripts/check-ci.sh` writes those rows the moment it sees the red
(through `scripts/cr/ci-fail-record.sh`, which reads the run's shard and JS manifests apart), so a red
that goes green on a re-run still leaves its row. Item 19 writes the same rows, keyed alike, for a shell suite
only, if it reads a red later; a JS suite's row comes only from `ci-fail-record.sh`.
The ledger never changes a verdict.
The final check runs the `run` rows of the branch's `scripts/ci/final-check-scans.txt` every time, and a
red scan or one without a pass stops it. With `--tests github` they run on a rented machine, if the change
may go to one that is set (`PREPUBLISH_LEFT_OUT` on `boat`, else `PREPUBLISH_OFFBOX` on `google` or
`boat-google`; `PREPUBLISH_OFFBOX` on `boat` alone sets none for this); otherwise a note says so and they
are left to GitHub.

A red suite outside the impacted set gets an `unselected` row. When the final check did not run a shell
suite that took under 20 seconds and it is no `run` row of `scripts/ci/final-check-scans.txt`,
`ci-fail-record.sh` prints `add to the list: <suite>`; it changes no list.

`check-ci.sh` does not gate on the `macos-cadence` workflow. Every check run named
`macos-cadence / <job>` (the dispatched, scheduled and PR runs alike) is left out of the
verdict, so a red macOS run never holds a merge branch protection allows. They print under a
`not gating` heading before the verdict line. The match is the exact prefix
`macos-cadence / ` (`NGC_WORKFLOW_PREFIX` in `scripts/lib/non-gating-contexts.sh`); a red
required Linux check still fails the gate. A `macos-cadence` check can't be made a required
check: the filter drops its row, so the gate reads it as never reported. The path without the cache (`CHECK_CI_CACHE=0`,
or a cache that cannot start) applies the same filter to what `gh pr checks` reports. There the
watch is restarted once without `--fail-fast` when all of these hold: it exited 1, a non-gating
row is red, no gating check reads as failed, and a gating check is still unsettled or none has
reported (`--except-context` watches without the flag from the start). Other non-gating contexts stay the exact names in
`scripts/lib/non-gating-contexts.txt`. Proof: Check 25 driver `drivers/himmel/11713.sh`.

Lane-rubric verdict persistence is the signed lane record, and `cheap-codex`
provenance is the launch line's `lane=` with its `branch=` and `repo=`; ready-check
item 22 reads both. See §1 enforcement-honesty.

## The gate graph

A PR ships through a graph of gates, not a line. Each gate has inputs, a cost and
a failure chance, and a new head re-runs a gate only when that gate's inputs
changed. The costs and rates were measured over the 663 PRs merged from
2026-11-23 to 2026-11-30; `scripts/ci/ship-loop-measure.py` measures them again.

| Gate | Inputs | Cost | Failure chance | A new head re-runs |
|---|---|---|---|---|
| G0 static checks, local (the hooks) | the commit's diff | seconds | `lint` is 10% of first CI failures | the new commits only |
| G1 `/pr-check` panel, codex included | the increment since the last counted round | 0.27 min median, 0.60 p90 | 63% of rounds record a finding | the increment only ([Review rounds](#review-rounds)) |
| G2 targeted suites, local, sandboxed | the suites the delta reaches, run before the push when a fix changes a test | the suites' own run time; the rest go to CI | 24 of 33 sampled shard failures are suites the final diff names; shards are 62% of first CI failures | only the suites the delta reaches; item 19 carries an unchanged suite's PASS from an ancestor |
| G3 CodeRabbit | the PR head | none of ours; the first thread comes a median 23 min after open | 14% of PRs get a thread | its own incremental review |
| G4 judge on the diff | the whole change at the head (`git diff origin/main...<head>`), prior findings, the coverage section; after an earlier verdict also what is new since it. The GO counts for that head only | 6.5 min median from request to verdict, 27.5 p90 | 42% of first verdicts are NO-GO | nothing on a clean merge of main after a GO (`delta-class.sh` prints `none` and `review-round.sh clean-merge-forward` proves the merge, a carry); else a delta judge: Sonnet on `finding` (a `none` delta after a NO-GO counts as `finding`), Opus on `none`, `trust` or a failed read |
| G5 full CI | the head's tree | 17.9 min median, plus about 2 min queue | about 36% of runs have a failed job | always (the floor) |
| G6 record check, `ready-check.sh --only 7 <pr>` | the PR body, commits and ticket | seconds | 5% of NO-GO bodies name only record items | always |
| G7 GO | G4 (or no judge required), G5 green, ready-check at the exact head | 14 min median from READY to merge | n/a | always: a GO binds one head |

**The start rule.** Before a push: G0, then G1, then G2, and a local failure stops
the push. At the push (the PR opening or a new head), G3, G5 and G6 start. G4
starts when the worker sends `JUDGE-REQUEST` as the PR enters final CI; sending it
at the push is not built yet. G7 runs once every gate has answered
at that head. A finding from any gate is fixed at once, and the fix push cancels
the PR's stale CI run (§7).

## Review rounds

`/pr-check` counts every started round unless a give-back rule applies. The first round reviews the whole PR. Every
later round reviews only the increment since the head the last counted round ran on (`review-round.sh start` prints
it; the whole PR rides along as context). The increment's class decides what the round costs:

- **carried**: a clean merge of the remote default branch into the reviewed head, proved by comparing the head's tree
  with git's own merge of the two. No panel, nothing counted. It is the only head that counts as reviewed without a
  round or a judge GO of its own.
- **free** (`tests`, `comments`, `merge-resolution`, `fix`): the panel runs, nothing is counted. A free increment is
  at most 80 diff lines, a PR gets at most five, and past the cap the round blocks only on Critical or escape-class
  findings. `tests` is test paths only; `comments` is comment or blank lines only (a `#` line inside a heredoc counts
  too, which is why the panel still runs); `merge-resolution` is a merge whose own lines only resolve its conflicts;
  `fix` touches only files that an open critic finding cites, at the reviewed head or at a head a free round followed.
- **work**: anything else. It spends a round. After round 3 it runs only as the one delta round (a finding still open
  at the reviewed head, or a judge NO-GO), as `postcap-fixed` (also reached through free rounds), after a red CI, or
  on a judge or chief grant.

A round whose panel aborted before it ran is given back (`abort`). A round whose panel exited 0 or 1, or 7 on the rtk retry of a branch, is given back by
panel-first-pass (`abort --unanswered`) when the round spent a counter step, a non-Claude critic that this run's panel
reported failed has an `unavailable` row with a provider-failure reason written during the round, and no critic has an
ok or finding row at the head. At most three rounds are given back per outage; the fourth counts. A same-head re-run
that writes no fresh `unavailable` row counts. Panel exits 2, 5 and 6 settle as before.

A round past the cap that was not given back and got no outside answer at its head (for example, only the Claude floor
answered) can be started again at that head, as a free round only. Fix why the outside critic failed first: each try
uses one of the five free rounds. Start again before committing anything else. When the increment is no longer free,
or the five are used, the start is refused. A refusal past the cap (exit 8)
names the rethink first: split the
PR or narrow the change, then ask the chief for a judge NO-GO or a grant. Detail: `scripts/cr/pr-check-ref/30-step3-panel.md`.

## A judge GO over a NO-GO at the same head

A judge NO-GO at a head vetoes every GO at that head and after it, whatever later judges say, with one exception: a
later judge's GO may supersede it by naming that exact record. A judge writing a NO-GO records its cause with
`write-verdict.sh --cause <ci|outside-code|authority|thin-question|defect>`, as the signed header line `nogo-cause:`:
`ci` when the only blocker is CI not finished or not green at that head, `outside-code` when it lies outside the diff (a
ticket record, say), `authority` when the only blocker is a ruling only the operator can give (any class set),
`thin-question` only when the question or the material handed over was too thin to rule and nothing read points to a
defect, `defect` for anything in the diff, a test, proof or coverage it should carry included. Only a `ci`, `outside-code`,
`authority` or `thin-question` NO-GO can be superseded. A `defect` NO-GO, one with no cause line (every NO-GO written
before the option), an unsigned one and an edited one stand until a new head. An `authority` NO-GO is lifted only by a
GO that also carries a signed `ruling: <id>` line (the writer's `--ruling <id>`, the spec's `ruling` key): the id must
be a recorded, non-reserved row of the bucket's `specs/decisions/rulings-in-force.jsonl`, checked by the writer and
again by the merge gate; a GO that cites no ruling, or an id the ledger does not hold, leaves the NO-GO standing.

The re-judge is dispatched through `gen-judge-brief.py --dispatch-json` with the NO-GO's qid in the spec's
`supersedes` key and a fresh qid of its own. The generator lists that qid's NO-GO records at the head, hashes each and
refuses unless every one carries a supersedable cause; it renders each as `--supersedes <qid>/<name>:<sha256>` on the
judge's `write-verdict.sh` line. The writer refuses the GO if a named record's bytes changed since the brief, if its
cause is not supersedable, if the qid holds another NO-GO at the head that the GO does not name, or if the GO's
evidence does not name the qid; otherwise it signs one `supersedes:` header line per record. `go.sh --trust-reviewed`,
the no-op carry (`go_noop_carry`, which auto-go runs too), the plain-GO and merge-time NO-GO read (`go_head_nogo`, after `go_earlier_nogo` for the PR's other heads) and
`cr-disposition.sh` skip a same-head NO-GO only when a newest real signed GO at that head names it, its bytes and
cause still match and it is strictly older than that GO; `go.sh` prints `go: NO-GO of <qid> (<name>) at <head8>
superseded by <qid> (written <t>)`. No GO supersedes a NO-GO it does not name, and a GO written later is not one that
saw the NO-GO. auto-go escalates a named NO-GO at the PR's current head and carries past one at an earlier root of a
no-op chain, as `go.sh` does.

The supersede is safe for a `ci` NO-GO only because merge-on-green's CI gate still blocks a red head, and a red caused
by a defect in the diff stays red at that head. A NO-GO's stamp is unsigned only on an unsigned NO-GO, which is never
supersedable.

## Correcting a finding's line token in the ledger

`ledger-append.sh rekey --head <sha> --id <finding-id> --line <token> [--file <path>] --reason <text>`
fixes a finding row recorded with the wrong line (or file) token. It appends one
correction row (an `amend` whose `set` carries `rekey: true`, the new line
token and, with `--file`, the new file) and leaves the finding row untouched. The
token is a line or a range such as `1331` or `1331-1340`. The disposition reader
(`scripts/lib/review-ledger-evidence.sh`) matches the original token or the token
of the latest rekey row, so a second rekey replaces the first. A rekey that names
a head or finding id with no finding row is refused and writes nothing. It never
moves the finding to another head. A plain `amend` cannot stand in for it: the
reader ignores an amend's `--set head`, `file` or `line`, and `amend --set
rekey=true` is refused. Signing follows the amend rule in
[enforcement](enforcement.md#cr-ledger-amends--only-a-signed-adjudication-lowers-a-finding).

## Defaults you can change

Each default above is one knob; changing it touches only the named sentence.

- **Verdict owner (§1):** the Claude-family validating session owns the
  lane verdict, which is not merge trust (the operator owns the merge action). Changing it edits
  §1's owner sentence; the record format stays.
- **Panel-outage posture (§3):** fail-open to Claude-only adjudication; the
  alternative is a hard block.
- **Tier-1 threshold (§5):** N=10 gated merges (Tier 1 is not executable yet).

## Not built yet

- **Two-context ruleset and auto-merge:** the ruleset requires the legacy contexts.
  Requiring only `ci-gate` and `pr-policy-gate`, a signed stamp of the station
  checks and `gh pr merge --auto` need a signed design and an operator ruleset step.
- **Gate state on the Fleet page:** the himmel UI's Fleet page
  (see [Jarvis](../jarvis-subsystems.md#the-surface-the-himmel-ui-and-other-views)) shows
  each worker's stage, but not gate verdicts or trust-tier state.
- **Cross-model artifact critic:** when it exists, minerva Stage-2/4 chains
  gain a cross-model lane in the §2 spec/plan row.
- **Codex work outside Claude Code:** the lane-gate rubric applies to any
  Codex-driven himmel work whatever the harness (the `AGENTS.md` surface;
  [lane parity](lane-parity.md)).
