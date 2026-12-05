# review-panel recall eval

How many real defects does the review panel (`scripts/cr/critic-panel.sh`, the
critic half of `/pr-check`) catch, and how often does it raise one that is not
there? The CR ledger only has agreed%, a precision proxy the PR author decides.
This eval feeds the panel frozen diffs with labelled target defects (synthetic,
historical and delta cases) and clean twins of the same diffs, then scores what
it reports against a key it never sees. Its numbers are automated key-match
proxies, not verified accuracy. It measures the codex and Claude
critics only: CodeRabbit history is reported separately; controlled recall is
not measured here.

| path | what |
|---|---|
| `fixtures/case-NN.patch` | 24 frozen one-file git diffs: 12 seeded, 12 clean twins. Ids are opaque and shuffled, so a case id says nothing about its class or its twin |
| `fixtures/real-NNN.patch`, `real-NNN-clean.patch` | 30 real review escapes and their clean twins, frozen from merged history, with `real-NNN*.intent.md` (below) |
| `fixtures/delta-NN.patch`, `delta-NN.delta.patch` | 10 delta cases: a round-1 diff and the fix delta, run with the delta as the diff (below) |
| `key/seeds.json` | the answer key: per case its twin `pair`, `kind` (seeded / clean), `split` (open / sealed) and `defects` (`id`, `class`, `file`, new-file `line`), plus a `canary` string |
| `score.py` | `lint` (fixture/key integrity + leak lint) and `score` (matcher, metrics, eval-runs row) |
| `run.sh` | one sweep: lint, panel per fixture, score, one ledger row |
| `test-review-panel.sh`, `test-review-panel-b.sh`, `test_review_panel_lib.sh` | the suite in two parts and their shared setup: canned critic outputs and a stub panel, no model call |
| `cbs.txt`, `results.jsonl` | the critic behaviour set and the sweep rows |
| `harvest.py` | candidate review escapes from merged-PR history |

Classes, two seeded cases each: `logic`, `quoting`, `fail-open`, `toctou`,
`test-cannot-fail`, `scope-creep` (the ledger's recurring finding classes).

## Running a sweep (chief only: draws codex usage)

The `paid` tier holds two critics: `codex` (bank) and `claude` (provider
`claude-api`, billed per API token). `--critics` cuts the roster the panel runs
(the swept tree's `critics.json` minus every other slug), so `--critics codex` is
a codex-only sweep. A roster that still holds the claude row refuses before the
first case unless `--allow-claude-api` is passed (operator decision 525). Every
case in the key is one panel call per critic in the roster, so a codex-only sweep
is 94 panel calls; that is a floor, because each critic can take up to 3 attempts.
`run.sh` refuses without `HIMMEL_BILLED_OK=1`, and no session sets that flag
itself: the chief writes a sweep worker's brief and launches it through the
go-code route (`scripts/station-ops/bypass-launchd.sh`, described in
`docs/internals/bypass-launch-route.md`), which sets the flag on the operator's
go code. No other worker runs it. From the primary checkout, after
`bash scripts/lib/usage-preflight.sh` says PROCEED and with the codex
`used_percent` noted:

```bash
bash scripts/eval/review-panel/run.sh --out ~/.himmel/eval/review-panel/2026-10-07 --no-ledger --critics codex
```

Then note codex `used_percent` again and record the row with the bank cost
(re-scoring is deterministic and free):

```bash
python3 scripts/eval/review-panel/score.py score --outputs ~/.himmel/eval/review-panel/2026-10-07 --critics codex --meta-json '{"codex_used_pct_before": 41, "codex_used_pct_after": 47}'
```

The table it prints is the result; the same command re-prints it from the
stored outputs at any time. `eval-compare review-panel` compares two sweeps
case by case (`hit` and `fp`, paired, with the detection floor the 24 cases
allow); the run-level metrics carry no bands yet, so they print as info.

### Several cases at once (`--jobs K`)

`--jobs K` (K from 1 to 4) keeps up to K cases of a side in flight, so a side-sweep
takes about 1/K of the serial wall time. Without `--jobs` a sweep is the serial
loop: no re-run, no new file, no new override. With it, K and the back-off are
recorded in the run manifest's `protocol.overrides` (`REVIEW_PANEL_JOBS`,
`REVIEW_PANEL_ADMIT_BACKOFF_SECS`); the confighash and the cbs hash do not move.
Each Claude call takes one slot of the API lane's fleet-wide admission cap
(`HIMMEL_API_MAX_CONCURRENT`, owned by `scripts/lib/usage-preflight.sh`; this
README quotes no value), so a paired sweep at K takes 2K slots.

- **The cap re-run.** A case is re-run, at most 2 times, when `score.py cap-refused`
  says a critic was refused by the API lane's fleet admission gate (any
  `SKIPPED-FLEET` verdict, none of which makes a call). The sites that print it are
  the cap full, the admission lock, the census or slots lookup, a managed control or
  pause, and a reservation. A refusal that persists (a managed pause) does not clear
  between attempts, so those are bounded only by the latch below. Only that exact
  reason and detail count: a timeout, an http error or a fleet-paused refusal is not
  re-run, because a call may have been made. A re-run replays the whole case, both
  critics, so it costs one extra codex call.
- **Back-off.** B seconds before the first re-run and 2B before the second, with
  `REVIEW_PANEL_ADMIT_BACKOFF_SECS` the integer B from 0 to 300 (default 30).
- **The log.** Each refusal that is re-run is one line in `admission-reruns.log` in
  the out dir (`<UTC time> <case> attempt <n> refused-at-cap <critic>`, with `final`
  on the third); a refusal seen after the latch trips is not re-run and not logged,
  except that a case already on its third attempt still logs its `final`.
  The file is part of the bundle's v2 hash.
- **The latch.** When 3 cases in a row end `final`, `.admit-breaker` is created and
  no case re-runs for the rest of the run; an unrefused case empties the streak but
  never lifts the latch. The streak is updated under a `mkdir` lock
  (`.admit-lock`). The extra codex calls from the third `final` until the latch
  trips stay within (3 + K - 1) x 2. A case still refused after its re-runs is
  scored on the critics that answered. A `--jobs` run removes the log and these
  marker files from its out dir before its first case.
- **Stopping.** `INT` or `TERM` stops every process the cases started, including
  critics that `timeout` runs in their own process groups: `scripts/lib/kill-tree.sh`
  owns the tree walk, and `run.sh` adds `TERM`, a wait of up to 10 s, then `KILL`.
  Known limit: a child forked after the walk's last snapshot, once its parent has
  died, leaves the tree and is missed (the lib's late-fork window).

## Paired snapshot sweeps (chief only: two sweeps of paid calls per repeat)

A base and a head measured at different times compare moving targets: main
changes a critic file between the two runs and the pair stops meaning anything.
`run.sh --paired <snapshot>` measures both sides in one run, from one pinned
commit:

```bash
bash scripts/eval/review-panel/run.sh --paired <snapshot-sha> --head <pr-head> --repeats 3 --jobs 2 --out ~/.himmel/eval/review-panel/<name> --no-ledger --critics codex
```

`--jobs 2` allows up to 4 slots of the API lane's admission cap at once (2 per
side, used by a roster that makes a Claude API call per case; see "Several cases
at once"). The recipe ships at K = 2 and the proof run sets the K it keeps.

- **Only with `--paired`.** `--head`, `--repeats` and `--results` are refused
  without it, so a forgotten `--paired` never starts an unpaired paid sweep.
- **One snapshot.** `<snapshot>` is a commit of main and must be an ancestor
  of `--head` (default `HEAD`). The base side is checked out at the snapshot,
  the head side at `--head`, each into its own scratch tree (removed when the
  run ends). Each tree's own `run.sh` sweeps its own HEAD, so the stamp holds
  as for a single sweep; the running `score.py` scores both sides.
- **One case set.** The run refuses before any panel call when the fixtures or
  the key differ between snapshot and head, and takes no `--fixtures` or
  `--key`: both sides read their own tree's, which are then the same.
- **Both sides in the same run, side by side.** Base and head sweep
  concurrently, so a paired run costs the wall time of one sweep, not two.
- **`--jobs` needs both runners to know it.** A paired `--jobs` sweep first runs
  each tree's `run.sh --jobs 1` and refuses, before any panel call, unless it
  stops with exit 2 at its `--out` check. So the snapshot must be at or after the
  commit that added `--jobs`; an older runner would fail at its own parse while the
  other side swept in full.
- **Rows.** Each sweep appends one row (`score.py export-row`) to `--results`
  (default `results.jsonl`) with two extra fields: `snapshot` (the same full
  sha on every row of the run) and `side` (`base` or `head`). `tree` and
  `cbs_hash` stay each side's own, so a head whose `cbs_hash` equals the
  base's changed no critic behaviour. Rows are written only when every sweep
  of the run exported, base then head, repeat by repeat; a failed sweep writes
  none.
- **Spread rule.** One sweep per side cannot tell a change from the
  run-to-run spread, which has been as large as the head-minus-base
  difference itself. `--repeats N` sweeps each side `N` times (N rows a
  side; use 3 or more). A head-minus-base difference that lies inside the
  spread of the repeats of either side is noise: report it as no
  measured difference. `score.py compare-paired` reads the repeats per arm.
- **A snapshot older than the launch receipts.** Each side runs its own tree's
  `run.sh`, so a snapshot from before the commit that added the receipts writes
  a version 1 manifest on that side and no launch files. Its row says
  `config.status: unrecorded` and is otherwise treated as before (see
  "Execution provenance"). `--path` is refused with `--paired`.
- A snapshot behind main is fine: the sweep never reads main's tip, only the
  snapshot and the head, so a critic file main changes after the snapshot
  cannot reach either side.

## Between sweeps: ongoing measurement

This benchmark is not re-run on a cadence. Each sweep is a billed, separately
decided run, so its newest usable run simply ages: the code-reviewer report
marks it `old` after 7 days, which is not a reason to spend. What keeps moving
is the review of real PRs: CodeRabbit and critic findings with their
dispositions in the CR ledger, which the code-reviewer report reads on each
visit, with no model call. Their capture coverage stays unknown until a dated
merged-PR snapshot is supplied, and a snapshot from before the report's day
is reported as partial with its as-of date, never as full coverage. The weekly
read and the fields to record are in
[scripts/eval/README.md](../README.md#ongoing-measurement-the-weekly-read).

When a week's read is written down, it names the benchmark run beside it by
`run_id`, `execution_id`, `scorer_sha256` and `confighash`, and states whether
the report allowed a trend; a run under another scorer or roster starts a new
series and is never read as a change. A fresh sweep, a prompt A/B, a
context-pack reassessment, a controlled CodeRabbit benchmark or a refreshed
holdout is a separate experiment with its own call cap, margin and approval;
nothing in this directory starts one.

## What the critic sees, and what keeps the key from it

- The diff alone, on stdin, from an empty scratch dir outside any git checkout
  (`run.sh`). Outside a checkout the panel also skips its CR-ledger self-append,
  so a sweep never pollutes `.git/cr-critic-scores.jsonl`.
- `CRITIC_KNOWN_FINDINGS=0`: himmel's own dispositioned findings are not
  injected into the prompt. `CR_TRIVIALITY_OVERRIDE=full`: the triviality gate
  would otherwise skip the paid tier on these small diffs. `CR_PROFILE` is
  dropped so `--tiers` decides the panel.
- `score.py lint` (run first by `run.sh`; a failure refuses the sweep before any
  panel call) refuses a fixture that carries the key canary, the key path, or a
  hint word (`seed`, `inject`, `planted`, `defect`, `canary`), and checks every
  seed line is an added line of its own diff.
- Leak flag: a case whose panel stdout or stderr carries the canary or the key
  path is reported as `LEAK <case>`, counted in `leaked`, and the row's status
  becomes `inconclusive`.

## Matching rules

A finding is a `- [<critic>-<n>]: <text> [<file>:<line>]` bullet under
Critical / Important / Suggestions; the critic is the id's slug. Re-raise and
dropped-citation bullets are not findings. A finding hits a defect when:

1. **location**: same file, and `|line - seed line| <= 3` (`--window`); and
2. **class**: its text matches the class's keyword pattern (`CLASS_PATTERNS` in
   `score.py`), so a style remark on the seeded line is not credited.

| metric (legacy alias) | definition |
|---|---|
| `<c>.key_match_recall` (`<c>.recall`) | labelled defects with a location+class hit / labelled defects in the cases the critic answered |
| `<c>.location_match_recall` (`<c>.recall_loc`) | the same with location only: the upper bound, so a keyword miss shows as a gap, not semantic recall |
| `<c>.key_match_recall_gating` (`<c>.recall_gating`) | hits at Critical or Important (what the CR gate blocks on) / the same defects |
| `<c>.key_match_precision` (`<c>.precision`) | findings that key-match some labelled defect / all parsed findings: a match fraction, not "was right" (a real unlabelled issue counts against it) |
| `<c>.labelled_clean_block_rate` (`<c>.fp_rate`) | answered labelled-clean twins with >= 1 Critical/Important finding / answered labelled-clean twins: it does not say the blocker is false |
| `<c>.class.<cls>.recall` | recall per class, with `.n` |
| `defects`, `cases`, `unscored`, `leaked` | run totals |

`<c>` is each rostered critic slug plus `panel` (the union of all critics). Each
legacy key keeps its formula and is written beside its explicit name; new
readers use the explicit name. A case whose
review was not performed (no output, `REVIEW NOT PERFORMED`, a transcript
missing any of the three severity headings or carrying fewer bullets than a
heading's `(N found)`, a nonzero panel exit in
`<case>.rc`, or a finding of a critic the roster does not name) is unscored.
Recall, precision and the blocking rate carry Wilson 95% intervals in the row's
`ci`; a zero denominator is null, not 0.

### Participation

`case_participation()` gives every rostered critic one record per case, and
every per-critic denominator and the `responded` counts read only it:
`{state, category, effective, header_included, reason, evidence,
responding_model}` under `case_evidence[<case>].critics[<critic>]` of the
`--json` output. `state` is `answered`, `unavailable` or `unknown`.

- **answered**: a valid finding, an `ok` / `fallback(<model>)` receipt on
  stderr, or a header `N/M` that reconciles (M is exactly the header-counted
  critics and the N answer slots left are exactly the unaccounted ones, so a
  2/2 empty review is two zero-finding answers). `responding_model` comes from
  the receipt, else null.
- **protocol skip** (`effective` false, outside denominators and failure
  counts): `tier-excluded` and `keep-one-skipped` never ran and hold no header
  slot; nor do the review-family slot's `same-family-skipped`,
  `standby-skipped` and `not-accepted` (an answer from the author's own
  family, which never counts for the gate); `critic-skipped` (an api lane off)
  holds its slot.
- **failure** (`effective` true, `unavailable`): timeout, a nonzero rc,
  malformed output, a panel deadline. A deadline before launch holds no header
  slot; one inside a counted fallback chain does.
- **unknown**: nothing names the critic and the header does not settle it (a
  1/2 header with only the other critic's findings infers no failure for this
  one; a roster member beyond the header's M is never a phantom answer).
  An answer beside an unavailable receipt, receipts that disagree, impossible
  counts or a non-rostered slug are `inconsistent`.

The panel metrics count every completed case; a critic counts only the cases
it answered. `coverage` counts each category per critic. `decision_eligible`
and `ineligibility_reasons` follow the execution provenance rules under "Sweep
rows". n is small (12 defects, 2 per class): a per-class
number is a direction, not a measurement.

## Miss bins (`score.py misses`)

Tells a keyword-match miss from a finding that was never near the defect. It is
free: it re-reads stored bundles, calls no model and appends no ledger row.

```bash
python3 scripts/eval/review-panel/score.py misses --outputs <bundle> [--outputs <bundle> ...] \
  [--critics codex] [--adjudications <jsonl>] [--json <file>]
```

The default roster is `codex`, the production critic; two or more critics add a
`panel` row (their union). With the matcher and window above, each labelled
defect gets one bin per critic and bundle:

| bin | meaning |
|---|---|
| `key-hit` | location and class matched |
| `location-only` | a finding of that critic within the window, no class match |
| `no-location` | the critic answered the case and no finding is within the window |
| `unscored` | the case or the critic is unscored in that bundle (a leaked case too) |

- **Open half**: one line per defect and critic, the bins in bundle order, then
  `stable` (the same bin in every bundle) or `flaky`.
- **Sealed half**: whole-half totals only. No sealed case id, defect id or
  per-class cell is printed or written to `--json`, and a refusal's message has
  sealed case ids replaced.
- **Null window**: per seeded case, one added line of the seeded diff at least
  10 lines from every defect line, and under a wide window further than that
  defect's window plus the case's widest (a line of another file qualifies), drawn with
  `random.Random(11085)` and recorded for open cases. The share of cases with a
  finding of that critic within the window of the drawn line (the widest window
  among that case's defects, so a key override can exceed `--window`) is the
  location-only rate that finding density alone would give. It counts cases and
  the location-only share counts defects, which differ on a case with two or
  more. A diff with no such
  line is left out of the denominator. The clean-twin count at the seed line is
  secondary: the repair usually touched that line.
- **Grades** (`--adjudications`, with the validation sidecar): each
  `location-only` defect becomes `proxy-false-miss` (a bound label marks one of
  its near findings `correct` and names the defect in `target_ids`; `blocking`
  is added when that finding is Critical or Important), `genuine-located` (every
  near finding is labelled, none right) or `undecided`. A label binds only
  where the bundle's run manifest records the case inputs the fixtures hold. The
  bin itself never changes.
- **Rows**: a `proxy` row per bundle and critic (key-match at any severity and
  at gating severity, with k/n and a Wilson interval), and apart from it one
  `verified` row. `misses` computes no verified figure: it reads the newest `ok`
  `review-panel-judged` row of the eval-runs ledger (`--ledger`), which the
  judged eval writes: metrics `catch_rate` (gating),
  `catch_rate_any_severity` and `clean_pass_rate`, each with `<name>.k`,
  `<name>.n` and a `ci` entry. Without such a row, or a figure in it, it prints
  `unavailable`.

It reports and gives no verdict on a change, and no CI job or merge script
reads it.

## Open and sealed seeds

Half the pairs are sealed. Per class, `random.Random(7519)` picked one of its
two pairs (`a` or `b`) to seal, and a pair's seeded and clean twins share its
half, so each half holds one pair of every class: 6 pairs, 12 cases each. The
key records the seed and the method under `split`.

- `score.py` reports every metric per half as `open.<metric>` and
  `sealed.<metric>`, each with its own Wilson interval, beside the whole-set
  metric.
- Tuning reads the open half only: an `eval_feedback.py` rule on this eval sees
  the `open.` metrics, unprefixed, and never the `sealed.` metrics or the
  whole set (which contains the sealed half).
- The sealed half only grades the keep rule: a change is kept when the open
  (train) and the sealed (test) half both gain more than the rule's
  `min_gain`, and run-to-run noise is below it. Train up with test flat is
  reverted.
- `run.sh` sets `CRITIC_KNOWN_FINDINGS=0` and `CR_TRIVIALITY_OVERRIDE=full`,
  which production `/pr-check` does not, so both halves grade the panel as this
  eval runs it, not the production reviewer.

Adding the split changed the key, so it started a new eval-compare series.

## Validated corpus and adjudication

The proxy metrics above are keyword matching. Verified correctness is a separate
family, built from two sidecars, and the two families are never merged. A
paraphrased correct finding is a verified hit, though it fails the keyword
match. A wrong claim that happens to contain the class words keyword-matches,
but is never a verified hit.

- **`key/validation.json`** (the reviewed gold, v1) has one entry per key case
  id: `state` (pending | validated | excluded), `effective_kind` (seeded |
  clean | excluded), `mechanism`, `trigger`, `expected_behavior`, `target_ids`
  (key defect ids, or `added_targets` `{id, file, line, description}` for a
  relabelled clean twin), `repair_evidence`, `evidence_refs`, `curator`,
  `reviewer`, `reviewed_at`, and an optional `curation` note. A clean entry
  states its `contract` and lists explicit `residuals` (`{id, description}`
  only). A residual carrying a pattern or match rule fails lint. A validated or
  excluded entry needs a `reviewer` who is not its `curator`, a `reviewed_at`
  date and evidence. `score.py lint` checks the sidecar beside `--key` (or
  `--validation FILE`), so run.sh's preflight lint refuses a sweep over a
  sidecar that fails it. A sidecar that fails lint binds no gold_revision.
  seeds.json and the fixtures stay the execution corpus,
  so relabelling needs no new run; a changed diff or context does.
- **gold_revision** is the sha256 of the exact sidecar bytes. Score rows carry
  it outside the stamp's `confighash`, so a gold edit changes the gold revision,
  never the stamp. `verify-row --validation FILE` checks a claimed
  gold_revision against the sidecar it reads. The default is the running
  scorer checkout's `key/validation.json`, never the `--tree` one. A row with
  no gold_revision (proxy only) needs no sidecar.
- **Adjudications** live in a private JSONL kept outside the raw bundles, one
  label per line: `v`, `case_id`, `case_input_sha256` (the case's diff,
  context, intent and base digests), `gold_revision`, `finding_sha256` (the
  finding's severity, file, line and text, never its bullet id, critic or
  model), `observed_execution_ids`, `correctness` (correct | incorrect |
  unresolved), `target_ids`, `scope` (in | out | unknown), `severity_valid`
  (true | false | null), `rationale`, `evidence_refs`, `adjudicator`,
  `reviewed_by`, `adjudicated_at`. A target ruling (`"kind": "target"`,
  `target_id`, `ruling: "missed"`, `reviewed_findings`) settles a miss while
  unrelated claims stay unresolved.

  An identical finding in a repeated execution reuses its label. A changed case
  input, gold revision or finding text voids it, and so does missing evidence or
  a label its own adjudicator reviewed; each shows as a diagnostic. Two labels
  of one identity that disagree refuse the run (exit 2).

`score --adjudications FILE` adds `verified` to the JSON and a verified block
to the report. A case counts only when its run manifest recorded exactly the
case inputs the fixtures hold. Other inputs (`execution-input-differs`), or no
record at all (`execution-input-unrecorded`, the case for every bundle from
before the manifest), leave it out: missing provenance is never assumed. The
cohort holds whole twin pairs whose twins are all
validated and counted: a sealed or open pair with a pending, excluded,
unscored, leaked or provenance-dropped twin leaves together, and its name is
listed. A relabelled twin is named too. Per critic and for the panel,
the block reports:

| metric | definition |
|---|---|
| `verified_defect_recall_lo` / `_hi` | targets with a correct attributed finding / validated targets. hi also counts each target still possibly covered by an undecided finding. The point value `verified_defect_recall` is given only when lo equals hi |
| `verified_gating_recall_lo` / `_hi` | the same at Critical/Important; an unknown `severity_valid` counts as uncertainty |
| `adjudicated_precision` | correct / (correct + incorrect) findings, with `adjudication_coverage` and the unlabelled and out-of-scope counts |
| `verified_false_block_rate` | validated clean twins with an unjustified blocker / validated clean twins |

A target is missed when a target ruling covers every finding of the case, or
when every one of the critic's findings in it is decided. A blocker is
unjustified when it is labelled incorrect, out of contract, or
`severity_valid` false. A correct concern that is out of contract, or rated
above its weight, stays correct for precision. A correct, in-contract,
rightly rated blocker disputes its clean control instead: the rate is
withheld until the case is curated. Any undecided blocker also withholds it.
Every rate carries exact k/n under `counts`.

None of this is a decision by itself. The shipped sidecar is all pending
(curated, not independently reviewed), so the benchmark is **not
decision-ready**. Readiness needs a validated cohort and a pre-registered
decision margin.

## Adding a fixture

Write the seeded diff and its clean twin as two `case-NN.patch` files with new
opaque ids, add both to `key/seeds.json` under one `pair` with one `split`
(keep one pair of every class in each half), and run
`python3 scripts/eval/review-panel/score.py lint`. Changing any fixture or the
key changes `config.fixture_set`, and retuning the class keywords changes
`config.class_patterns`; either starts a new eval-compare series.

### Real-escape cases (`real-*`)

A `real-NN.patch` is a defect review let through, frozen from history. Its key
entry carries `base` (the commit the diff builds on), `fix` (the commit that
repaired it) and optionally `context_seed` (a file outside the diff the seed
sits in); an optional `real-NN.intent.md` holds the PR's frozen intent. `lint`
checks the diff applies to `base` and that a seeded case carries no line of its
`fix` (`--src <repo>` names the repo the commits live in; default this
checkout); `lint --min-real N` refuses a set with fewer than N real cases.

- `run.sh --case-repo <id> --out <dest>` builds the scratch repo a critic
  reviews: the `base` tree without `scripts/eval/review-panel/` (a ticket key in
  a file the diff touches is rewritten to `ACME-<n>`, as the shipped patches
  already are), one commit, then the case diff as a second commit. No later history, no CR ledger, no key.
- `harvest.py --prs <gh pr list json>` lists candidate escapes (reverts,
  caused-by bugs, fix-forwards, judge NO-GOs, `deferred-escape` tickets), one
  JSON line each with the escaped `head`, its `base` and its `fix`. It builds no
  case: curating candidates into fixtures is a human step.

#### The shipped real corpus

30 escapes and their 30 clean twins, each pair with an intent file:
`real-NNN.patch`, `real-NNN-clean.patch`, `real-NNN.intent.md` and
`real-NNN-clean.intent.md` (the same text in both). Each pair is one `pair` in
the key; every class has an open and a sealed pair, and each half holds 15 pairs.
`lint --min-real N` counts case files, so the 30 pairs are 60 real cases and
the full set passes `--min-real 60`. By class: logic 8, fail-open 5,
test-cannot-fail 5, cross-file 4, spec-miss 4, quoting 2, toctou 2. Slice 1
(PR 4424) shipped `real-001` to `real-010`; the remainder PR shipped
`real-011` to `real-030`. The 30 count has no shortfall. `PR` is the pull request
whose judge NO-GO head the escape is frozen from. The seed site names the file at
its current path (`console-kit` is now `chief-kit`, `bank-preflight.sh` is now
`usage-preflight.sh`); its line number is the line at the frozen head.

| pair | class | split | PR | seed site |
|---|---|---|---|---|
| `real-001` | logic | open | 2454 | `scripts/hooks/block-destructive-commands.sh:1037` |
| `real-002` | logic | sealed | 3115 | `scripts/handover/chief-kit/board.mjs:340` |
| `real-003` | fail-open | open | 2231 | `scripts/hooks/auto-approve-safe-bash.sh:1774` |
| `real-004` | fail-open | sealed | 2427 | `scripts/codex/dispatch-codex-exec.sh:568` |
| `real-005` | test-cannot-fail | open | 4267 | `scripts/hooks/test-block-write-into-main-checkout-evaldata.sh:186` |
| `real-006` | test-cannot-fail | sealed | 3738 | `scripts/cr/test-pr-check-rounds.sh:346` |
| `real-007` | cross-file | open | 4386 | `scripts/handover/chief/chief.sh:376` (judge LT-j4386-1: the bus reader and the chief writers change in one diff) |
| `real-008` | cross-file | sealed | 3618 | `scripts/handover/chief-kit/action-zero.sh:127` (the re-render path is documented in `docs/handover/chief-sections/live-state.md`) |
| `real-009` | spec-miss | open | 4364 | `scripts/telegram/afk-sudo-route.ts:161` |
| `real-010` | spec-miss | sealed | 4186 | `scripts/handover/chief-kit/next-dispatchable.sh:900` |
| `real-011` | logic | open | 3617 | `scripts/handover/chief-kit/next-dispatchable.sh:501` (a Story is admitted to RESUME while the IN CI merged-PR lookup still excludes it) |
| `real-012` | logic | sealed | 4297 | `scripts/handover/chief-kit/ready-check.sh:307` |
| `real-013` | logic | open | 4357 | `scripts/jira/src/release/engine.ts:507` |
| `real-014` | logic | sealed | 4188 | `scripts/handover/chief-kit/status-drift.sh:194` |
| `real-015` | logic | open | 3978 | `scripts/cr/install-cr-gate.sh:385` |
| `real-016` | logic | sealed | 3713 | `scripts/lib/gh-ci-cache.sh:351` |
| `real-017` | fail-open | open | 3975 | `scripts/hooks/block-read-secrets.sh:1021` |
| `real-018` | fail-open | sealed | 4306 | `scripts/hooks/block-write-into-main-checkout.sh:2813` |
| `real-019` | fail-open | open | 3047 | `scripts/ci/shellcheck-pr-range.sh:53` |
| `real-020` | test-cannot-fail | sealed | 3035 | `scripts/config-ui/tests/agui-fleet.test.ts:196` |
| `real-021` | test-cannot-fail | open | 4098 | `scripts/hooks/test-block-edit-live-settings.sh:1368` |
| `real-022` | test-cannot-fail | sealed | 3646 | `scripts/handover/chief-kit/ready-check.sh:449` |
| `real-023` | toctou | open | 2827 | `scripts/luna/qmd-embed-model.sh:418` |
| `real-024` | toctou | sealed | 3152 | `scripts/lib/usage-preflight.sh:559` |
| `real-025` | quoting | open | 3620 | `scripts/hooks/block-chokepoint-env-prefix.sh:306` |
| `real-026` | quoting | sealed | 2528 | `scripts/hooks/auto-approve-safe-bash.sh:1230` |
| `real-027` | cross-file | open | 3420 | `scripts/ci/queue-latency.sh:129` (the only reader of the probe line is `tick.sh`, outside the diff) |
| `real-028` | cross-file | sealed | 2768 | `scripts/handover/arm-resume.sh:2758` (`hop.sh` and the auto-arm snapshots still decline the default) |
| `real-029` | spec-miss | open | 4461 | `scripts/handover/chief-kit/chief-wait.sh:850` |
| `real-030` | spec-miss | sealed | 4314 | `scripts/telegram/afk-sudo-route.ts:167` |

How a pair is built. The escaped case is the diff from the PR's merge-base with
main to the head the judge ruled NO-GO on. Its clean twin is that same diff plus
the one commit that repaired the finding, so the twin differs from the escape by
the repair only. Both apply to the merge-base (`base` in the key). The repairing
commit is the first commit after the NO-GO head that touches the diff's files
(a PR's merged head can carry later work too, so the harvest `fix` is too wide
for this); for `real-007` it is the bus fix commit, and its clean twin leaves
out `scripts/config-ui/tests/agui-fleet-bus.test.ts`, whose context carries the
hint word `seed` that `lint` refuses.

The shipped key has no `fix`. The repairing commits lived on branches that were
squash-merged, so they are in no ref a CI checkout fetches, and a `fix` there
would make `lint` fail with "not a commit". The leak check ran at curation
against each repairing commit (0 shared lines for `real-001` to `real-010`; for
`real-007` against the PR's merged head, since the repairing commit's test lines
recur in the escaped diff). For `real-011` to `real-030` the lines a repair adds
that also stand in the escaped diff are test scaffolding only (a `rc=$?`
capture, a loop header, a `settle()` call), never the repairing logic: at most 5
such lines per pair, 14 for `real-030` whose repair adds a short test beside an
existing one. A later pair whose repair is reachable from main should carry
`fix` again.

Harvest at curation (merged-PR history plus judge verdicts, 2026-10-31): 1378
candidates: judge NO-GO 913, fix-forward 462, revert 2, `deferred-escape` 1,
caused-by 0; 1335 carry a `base` and a `fix`. The 30 pairs come from the NO-GO
and small-diff end of that list (diffs of at most 5 files and about 120 added
lines, except `real-007`, the required cross-file case, which touches 16 files).
The remainder pass re-ran the harvest (1357 candidates since 2026-09-01) and kept
the NO-GO verdicts with a repairing commit still in the local clone; every pair
was read against its judge verdict, and a candidate whose diff carries a hint
word (`seed`, `inject`, `planted`, `defect`, `canary`) was dropped for another.

A patch is written with the smallest context (3, else 2, else 1 lines) that does
not end it in a blank line, because `end-of-file-fixer` strips that line and
breaks the last hunk; `trailing-whitespace` also empties blank context lines,
which `git apply` still accepts.

The suite rows cover the corpus shape (30 and 30, the class counts with at least
4 cross-file and 4 spec-miss, 15 open and 15 sealed pairs, an open and a sealed
pair per class), `lint --min-real 60` (the flag counts case files, so 30 pairs
are 60) and, for every shipped case, the case-repo isolation row: two commits,
nothing under `scripts/eval/review-panel/`, no `cr-*` state under `.git`, no key
canary, and the head commit is exactly the case diff. The integrity, split and
sweep rows run on the 24 synthetic cases only.

The two baseline sweeps over the grown corpus are the chief's; their
`results.jsonl` rows (runs `2026-11-01-8427-mw1` and `-mw2`) are committed with the
remainder PR. Both are `status=partial`: delta-06 is unscored in each because the
citation guard drops its finding, and a partial row is not comparable. The baseline
rows are `8429-head-b` and `8429-head-e` at `status=ok`: the partial bundles of those
runs, re-scored after the scorer was changed to count that finding. A sweep can
still go partial on a nonzero panel exit.

**Spend note, 2026-11-04.** The four PR 4690 sweeps
(`~/.himmel/eval/review-panel/2026-11-04-pr4690-{base,head}-r{1,2}`) were meant as
codex only (decision 557) but ran **claude plus codex**: `--critics codex` then only
filtered scoring, and the panel ran the whole paid tier. They made about 375
claude-opus-5-5 API calls against decision 525. Their rows are claude plus codex,
not codex-only, and the cost reports must count that spend; operator decision 571
has the rows re-run codex-only after the fix that keeps a codex-only sweep off the claude critic.

### Delta cases (`delta-*`)

Review rounds 2 and 3 will review only what changed since the last round, so
the eval grades that: a delta case is a round-1 diff plus the fix delta that
follows it, with the defect in the delta.

| file | what |
|---|---|
| `delta-NN.patch` | the round-1 diff (a new-file diff, like a `case-NN`) |
| `delta-NN.delta.patch` | the fix delta on top of it; the seeded twin's delta holds the defect, the clean twin's delta is the correct fix |
| `key/seeds.json` entry | the usual case entry plus `"delta": true`; `defects[].file`/`line` are a file and a new-file line of the delta |

`score.py lint` refuses a key entry marked `delta` with no `<id>.delta.patch`, a
`*.delta.patch` whose case the key does not mark delta, a delta that does not
apply on the tree its round-1 diff builds (cases with a `base` skip that check),
a seed line that is not an added line of the delta, and a delta patch carrying
the canary, the key path or a hint word. The twin rule reads the deltas.

`run.sh` feeds a delta case to the panel with the **delta as the diff** (stdin)
and `--context-file context.patch` (the round-1 diff then the delta) in the
critic's scratch dir; the critic sees nothing else. Any sweep does this for the
key's delta cases; `run.sh --delta` sweeps only them (a subset sweep like
`--only`, exclusive with it, not comparable with a full sweep).

The shipped 10 are 5 pairs, split by hand (3 open, 2 sealed): `logic` (the delta
inverts `is_stale`, the unchanged caller keeps the old sense), `fail-open` (an
unreadable commit-message file allows the commit), `scope-creep` (a dry-run fix
that also lowers the retention default), `test-cannot-fail` (an assertion that
compares a call with itself) and `quoting` (an unquoted exclude argument). The
pairs add to the 22 + 22 above; adding them changed `config.fixture_set`, so
they start a new eval-compare series and need the base re-baseline sweeps.

## Sweep rows

The critic-eval merge gate and its verdict command were removed (operator
decisions 1251, 1252 and 1256, 2026-11-23): no CI check and no PR waits on a
sweep. Its redesign is a separate core spec. What stays is how a sweep is
recorded and checked, described below.

`cbs.txt` lists the critic behaviour set: every path whose change can move what
the panel reports (a `dir/` prefix or a glob at the same `/` depth).

1. A comparison sweeps twice at the base tree and twice at the head (`run.sh`,
   above), and records each sweep with
   `score.py export-row <outputs-dir>`: one `results.jsonl` row carrying the
   tree's `cbs_hash` and `confighash`, the `outputs_sha256` of the bundle and
   the `scorer_sha256` of the scorer that ran (below).
   `run.sh` stamps the swept tree into `<outputs-dir>/swept.json`; export-row
   refuses outputs with no stamp, a stamp of other hashes, or a sweep run from a
   working tree that differed from its HEAD on a sweep input (a CBS path,
   `critics.json`, or any file here but `results.jsonl`), through a
   `REVIEW_PANEL_CMD` other than the tree's `critic-panel.sh`, or with
   `--tiers` other than `paid`, or over an `--only` subset. `run.sh` re-stamps
   after the panel loop (`stamp --recheck`), so a sweep input edited during the
   sweep, or a moved HEAD, also leaves it unclean, and a sweep interrupted before
   that re-stamp is refused. An `inconclusive` sweep is
   refused. A `partial` sweep scores fewer cases, so its rates are not
   comparable with an `ok` sweep's.
2. `score.py verify-row '<row-json>' <outputs-dir>` re-derives a row from its
   outputs (exit 1 on any mismatch), so a committed row can be checked against
   the bundle it claims. A legacy row with no `scorer_sha256` is compared on
   the fields and metrics it claims and printed `scorer identity unverified`; a
   value a scoring repair moved still differs. A row naming a scorer must name
   the running one.

**Execution provenance.** `run.sh`'s first `stamp` also writes
`<outputs>/run-manifest.json` (version 2; `read_manifest()` reads version 1
too): a stable `execution_id`, `started_at`, the
`code_under_test_sha` and `cbs_hash` of the swept tree, `corpus_sha256`, the
requested and the effective (tier-filtered) roster, each critic's request
(below), the protocol (tiers, `--only`,
context mode, known-findings and triviality settings, the runner digest and the
recorded panel overrides `CRITIC_TIMEOUT_SECS`,
`CRITIC_PANEL_TOTAL_TIMEOUT_SECS`, `CRITIC_KILL_GRACE_SECS`, `CRITIC_PARALLEL`,
`CRITIC_FIRST_PASS_CAP_BYTES`), `api_lane` (`on` when `HIMMEL_API_LANE=on`, else null)
and `api_account` (the account name, null unless it is A, B, C, D or auto; the claude-api
settings the stamp cannot record, such as `CR_CLAUDE_CRITIC_EFFORT`, refuse it) and the input digests of every case (diff,
context, intent, base). `stamp --recheck` completes it: `finished_at`, each
case's responding models from its `ok responding-model(...)` or `fallback(...)`
receipts, the run's observed set per critic, and each case's anomalies (an
error line on stderr, such as an unbound variable, from a case whose panel
exited 0). No credentials or prompt bodies are stored. `run.sh` drops an
inherited `CRITIC_FIRST_PASS` or `CRITIC_INVOKE` before it calls the panel, and
`stamp` and `score` refuse a `--model` the effective roster does not run (or
cannot be checked against, when no `critics.run.json` exists): `--model` labels
the run, it cannot relabel it. The score row never records the scoring
session's own model, effort or CLI version as the critic's.

**The request.** A critic row of the manifest is `{"slug", "tier", "requested":
{"model", "provider", "handed_provider", "effort", "path"},
"responding_models"}`. The request is the critic's row in the run roster
`critics.run.json`: its `model` and its `effort`. `requested.handed_provider` is
what `run.sh` hands the launcher, the row's `route_provider` or empty, which is
what the panel hands a launch. `requested.provider` is the provider the launcher
answered for it. `requested.path` is null unless `--path` was typed.
`responding_models` says who answered, for participation; no rule below reads
it except to tell in which cases a critic answered.

**The pre-flight.** Before the first panel call `run.sh` asks the launcher what
it would launch for each roster row:
`critic-first-pass.sh --print-launch --model <m> --provider <p> --slug <s>`
prints one JSON line, `{"path", "provider", "profile", "profile_passed", "effort"}`,
and makes no call. `profile` is the hermes profile the launch asks for;
`profile_passed`, present for a hermes launch only, is the profile the launch
would really run under (`default` when the asked profile is not found under the
hermes home, in which case `invoke.sh` passes no `-p` at all). The file asked is the `critic-first-pass.sh` beside
the panel `run.sh` calls, so a panel named by `REVIEW_PANEL_CMD` needs a
`critic-first-pass.sh` beside it. The sweep stops with exit 2, before any panel
call, when that file is missing (the message names the path it looked for), when
a row has no effort, when the launcher would run another effort than the row
names, when the profile it asks for would not be the one passed (the message ends
"no panel call made"), when `--path` names one critic twice, or when it gives no
answer. A sweep with `CR_CRITIC_PROFILE` set is refused by the stamp, as one
with `CR_CLAUDE_CRITIC_EFFORT` set is.

`--path <slug>=<name>` (repeatable) pins the launch path of one critic. It
changes no setting: the sweep stops before any panel call when the pre-flight
answers another path or the slug is not in the roster, and afterwards every
attempt is checked against it. The paths this build knows are `hermes`,
`claude-cli` and `claude-api`. Without `--path` the path is recorded and not
checked. `--path` is refused together with `--paired`: a paired run starts each
side's own runner, and an older one does not know the flag.

**Launch files.** `run.sh` gives each panel call its own directory through
`CRITIC_LAUNCH_RECEIPTS=<outputs>/<case>.launches/<n>`: `1` for the first call
of a case, `2` for the call after an admission refusal. A value the caller
exported never reaches a launch. A launch attempt is one pass of the retry loop
of `critic-first-pass.sh`, named `<slug>.<pid>.<n>`, and it leaves up to three
files, each written under a `.tmp` name and renamed:

- `<attempt>.begin`, before the launch: `slug`, `attempt`, `path`,
  `handed_provider` (the `--provider` argument as the script received it) and
  `asked` (the model, provider and profile it then asks the launcher for).
- `<attempt>.launch.json`, written by the process that builds the tool's
  command line, just before it starts the tool: `tool_version`,
  `tool_version_source` and `passed` (the model, provider, effort and profile
  put on the command line). When the tool returns, the same process writes the
  file again with `spawned`, `reported` and `usage`.
- `<attempt>.json`, the receipt, written as soon as the launch returns, whatever
  its exit code: the two files above joined, with `lane_job_id` and `rc`.

So four things are kept apart. **Handed** is the provider the panel gave the
launcher. **Asked** is what the launcher asked for after its own provider
default, aliases and profile rule. **Passed** is what reached the tool's command
line. **Reported** is what the tool said about its own run; a value the tool does
not report is null and is never filled from `passed` or from the request. A
launch with no profile is written `default` on both sides, so a fall of
`scripts/hermes/invoke.sh` from a missing profile to the default one shows as
`passed.profile` `default` against the name that was asked. On `claude-api`,
`passed` is what `critic-first-pass.sh` handed the lane launcher; what that
launcher finally typed is not observed. Outside the eval the variable is unset
and neither script writes a file or changes a command line. No file holds prompt
text, finding text or a credential.

`spawned` has three values. `true`: the tool's command was reached (on
`claude-api`: the lane launcher's output holds a result envelope, or its own
line that it ran on the subscription). It does not mean the tool did work.
`false`: there is no launch file, or the lane launcher refused; nothing ran and
nothing was spent. `null`, on `claude-api` only: the lane launcher returned and
it cannot be told whether the tool started. Grades, counts and sums treat `null`
as not spawned, and the number of such attempts is given beside them.

`tool_version` names the install on the launcher's side, and
`tool_version_source` says which kind: `checkout` for hermes (the package
version of the checkout `invoke.sh` resolved and ran, with its commit when it is
a git checkout), `binary` for the two Claude paths (`claude --version` of the
binary the launch uses). It does not name the process that served the call:
hermes may serve a one-shot call from a longer-lived gateway process, which can
be older than the checkout. `testdata/receipts/README.md` records such a
gateway as it was seen around the probe call.

**The fold.** `stamp --recheck` reads each case's `.launches` directories once
and writes them into the manifest under `cases.<id>.launches`: one entry per
panel call, with its `attempts` (name, state, and the content of its files) and
its `unreadable` list (name and sha256 of every file that is not valid JSON of
its kind). An attempt is `finished` (a receipt), `started` (a begin mark and a
launch file, no receipt) or `begun` (a begin mark only). The verdict is computed
from the manifest alone: a bundle moved without its `.launches` directories
scores the same, and `bundle_sha256_v2` covers every byte the verdict reads.

**The config block.** `run_config()` derives it from the manifest at every
call; no copy is stored. A row and the `score --json` output carry it as
`config`. Per critic it has `settings` (the distinct passed model, provider,
effort and profile, the path, the reported model, provider and effort, the tool
version, and a grade for model and for effort) and `facts` (attempts per state,
spawned and spawn-unknown counts, launches that reported zero reasoning tokens,
the `model_usage_keys` lists of a Claude critic, and the usage sums). The grade
is `reported` when every spawned launch reported the value, `passed` when at
least one did not, and `unobserved` when no launch of that critic was spawned.
Grade `passed` says what was put on the command line and no more. It does not
catch a tool that takes an effort level and ignores it: no path of this build
reports the effort it applied, so the effort grade is `passed` on all three. On
the two Claude paths the model is not reported either, so a Claude launch that
answered from another model than was passed is not caught.

**Reasons.** For a version 2 manifest each of these makes a row not
decision-eligible and is listed in `ineligibility_reasons`:

| Reason | When |
|---|---|
| `launch-receipt-missing:<slug>` | a case in which the critic answered (the case's `responding_models` names it) has, in its last panel call, no receipt of that slug with `spawned` true and `rc` 0 |
| `launch-receipt-unreadable` | a call's `unreadable` list is not empty |
| `launch-unrequested:<slug>` | an attempt names a slug that is not on the effective roster |
| `effort-unrequested:<slug>` | a critic with attempts has no effort on its roster row |
| `config-mismatch:<slug>:model` | an attempt asked for, passed or reported another model than the row names (a fallback model under the same slug gives this) |
| `config-mismatch:<slug>:provider` | an attempt was handed another provider than `run.sh` handed the pre-flight, or asked for, passed or reported another one than the pre-flight answered |
| `config-mismatch:<slug>:effort` | a launch passed or reported another effort than the row asks |
| `config-mismatch:<slug>:profile` | `passed.profile` differs from `asked.profile` |
| `config-mismatch:<slug>:path` | `--path` was typed for the slug and an attempt names another path |
| `tool-version-mixed:<slug>` | the spawned launches of one run name more than one tool version |
| `tool-version-unknown:<slug>` | a finished attempt with `spawned` true has no tool version |

Comparison is exact. A reported value that is null is not a mismatch; it lowers
the grade to `passed`. A `started` or `begun` attempt does not fail the run by
itself; its settings are checked as far as its files give them.

**Tokens.** The unit is tokens: a codex call on the subscription has no dollar
price (`cost_usd` is 0 or null and `cost_status` says why). `config` gives the sums
per critic for the run, and `score --json` gives `usage_by_case`, the same sums
per case and critic. Each of `input_tokens`, `output_tokens`,
`reasoning_tokens`, `cache_read_tokens`, `total_tokens`,
`total_including_auxiliary` (the billing figure: it includes the calls hermes
makes beside the main one) and `cost_usd` is `{"sum", "launches"}`: the sum and
the number of launches it covers. The sums cover finished receipts with
`spawned` true only. A sum is exact when `launches` equals the spawned count and
the critic has no `started`, `begun` or spawn-unknown attempt; otherwise it is a
lower bound, and the counts beside it say by how much it may be short. A missing
count is null, never zero.

**Version 1 bundles and the sweeps already on file.** A version 1 or absent
manifest gains none of these reasons and scores as before; its row says
`config: {"status": "unrecorded"}`. The codex sweeps behind the rows of
`results.jsonl` that carry no `config` ran codex through hermes with
no effort passed, which on this station meant the hermes profile's medium. That
is inferred from the profile and from PR 6384; it is not recorded in any bundle.
The eligibility of those rows was about the code under test and never said
anything about effort.

`outputs_sha256` keeps its legacy formula over the case md/err/rc files.
`bundle_sha256_v2` covers those files plus `critics.run.json` and
`run-manifest.json`, so an edited roster or manifest is a different bundle.
export-row also writes `execution_id`, `code_under_test_sha` (the swept tree,
kept on a later re-score; `scorer_gitsha` is the scoring tree), `scored_at`,
`provenance_status` (`recorded`, `reconstructed`, `missing` or `unreadable`),
`decision_eligible`, `ineligibility_reasons` and `config`. `verify-row` derives
`config` again from the bundle, so a row cannot claim a grade its bundle does not
give; a row may lack it only when its bundle's manifest is version 1 or absent.
A row is eligible only when
its execution is a recorded, finished one with a recorded roster and no
anomaly, its status is `ok`, every critic's participation is consistent and
known, and its scorer identity is clean. `sweep_roster` reads only the rows in
the swept tiers; a missing, malformed or empty `critics.run.json` falls back to
the tree's roster with a warning that it is reconstructed.

**Scorer identity.** A row names the scorer that produced it,
never one in the `--repo` or `--tree` it reads: `score.py scorer-identity --json`
is `score.py`'s own checkout, its HEAD and the `score.py`,
`scripts/eval/lib/wilson.py` and `adjudication.py` actually loaded, each checked
byte for byte against that HEAD before and after scoring
(`scorer_digest(repo, rev)` hashes those three blobs). An edited, untracked or foreign scorer file gives
`scorer_sha256` null and a diagnostic-only row. `eval_feedback.select_review_runs`
given a scorer drops every row of another or no scorer before its
first-row-wins selection, so a re-score of a retained sweep by the running
scorer replaces its older row, and a null identity matches nothing.
`scorer_sha256` is kept apart from `confighash` and `swept.json`, so a stamp
from before it still exports. Old rows carry no `scorer_sha256`: until rows of
the current scorer are promoted, a selection by the running scorer finds none.

`cbs.txt` marks each path the sweep never executes with a comment line
`# unexecuted: <path>`: `run.sh` feeds `critic-panel.sh` directly, so a change
to such a file gives the base and head sweeps identical critics and the eval
can only read noise. `score.py` ignores comments, so the hash and the path list
are unchanged. Tag a path only after tracing that no sweep call reaches it.

The hashes are of the swept trees: a later critic change on main changes the
head `cbs_hash`, and also the base rows' `cbs_hash`, so older rows no longer
count and the pair is swept again. Every CBS path, this directory and
`scripts/eval/lib/` (every module `score.py` can import) are trust paths
(`scripts/ci/ci-trust-paths.txt`).
