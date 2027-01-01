# Evals: what the review panel catches, how often it is right, and what caching saves

> Generated page, do not edit. Every figure comes from `docs/evals/evals-data.json`, written by `scripts/handover/evals-page-gen.py`.

## Bottom line

| Question | Answer | Likely range | Sample |
|---|---|---|---|
| Does the review panel catch bugs? | **46.8%**: `claude`, `codex` matched 22 of 47 planted defects on a strict key-match proxy, CodeRabbit is not in this eval; most are real review escapes, bugs earlier reviews already missed, so the set is hard by design | 95% range 33.3 to 60.8 | as of 2026-11-22, n = 47 planted bugs in 94 test changes |
| When the required reviewer flags something, is it right? | **75.2%** of `codex:gpt-6.2-sol` findings ruled right (recorded dispositions) | Wilson 74.0 to 76.3; by PR 73.0 to 77.3 | as of 2026-12-06, n = 5,477 ruled findings over 649 PRs |
| Is work proven before it is built? | **10.8%** of merged PRs were proof-first (self-reported) | 6.4 to 17.7 | as of 2026-10-24, n = 120 merged PRs |
| How far can the lane-quality judge be trusted? (arms `claude-haiku-5-5`, `claude-sonnet-5-5`) | **kappa 0.35**: graders agreed on 11 of 17 runs, model-graded (no human label) by OpenAI and Google, tie-breaker DeepSeek sided with grader 1 in 1 and grader 2 in 5 of 6 disagreements; the stored judge flipped its verdict on 2 of 17 runs judged twice | no interval | as of 2026-10-27, n = 17 runs |
| How far can the lane-quality judge be trusted? (arms `gpt-6.1-sol`) | **kappa 0.00**: graders agreed on 5 of 7 runs, model-graded (no human label) by Anthropic and Google, tie-breaker DeepSeek sided with grader 1 in 0 and grader 2 in 2 of 2 disagreements; the stored judge flipped its verdict on 3 of 7 runs judged twice | no interval | as of 2026-10-27, n = 7 runs |
| What does the prompt cache save? | **97.6%** of input tokens were cache reads, not uncached input or cache writes | no interval | as of 2026-12-06, n = 853,038,481 tokens over 166 sessions (the sessions of this project modified from 2026-12-03 to 2026-12-05) |
| What does one merged pull request cost? | **$35.36** all in ($22.44 without the T3 Code lane), against $18.09 on 6 November 2026, at list price | no interval | as of 2026-11-06, n = 565 merged PRs; as of 2026-11-26, n = 445 merged PRs |

The precision headline is the required reviewer's own, not the all-reviewers pooled figure under History: the pool mixes in models the panel no longer runs. Likely range is the 95 percent interval; every term is defined under How to read these numbers.

Each precision figure counts recorded dispositions only, the PR author's ruling. Left out of every figure: 4,669 ruled findings whose verdict the thread recorder inferred from thread state, and 8 whose verdict source is unknown.

## Current setup

The reviewers `scripts/handover/critics.json` runs on every PR today. To change the set (a cheaper tier, a required non-Claude reviewer, a reviewer added or dropped on one machine), see [Review by a second model](../configuration.md#review-by-a-second-model).

| Reviewer | What it must do | Precision (recorded dispositions) | Wilson range | Range by PR | Sample |
|---|---|---|---|---|---|
| `codex:gpt-6.2-sol` | required: must pass before every merge | **75.2%** | 74.0 to 76.3 | 73.0 to 77.3 | as of 2026-12-06, n = 5,477 ruled findings over 649 PRs |
| `coderabbit` | best effort: holds a merge only on a posted finding | **88.5%** | 83.0 to 92.3 | 82.2 to 93.9 | as of 2026-12-06, n = 182 ruled findings over 81 PRs |
| `coderabbit-outside` | part of `coderabbit`: findings on lines outside the diff | **67.3%** | 61.9 to 72.3 | 61.0 to 72.8 | as of 2026-12-06, n = 312 ruled findings over 171 PRs |

Precision is the share of a reviewer's ruled findings that were right; when the two ranges disagree, trust the wider one. Method: [review panel](review-panel.md).

## History and what we learned

Every reviewer the ledger holds that the panel no longer runs, oldest first. A reviewer is the panel slug plus the model that answered, so a model re-pin is a new reviewer.

| Reviewer | Ran | Precision (recorded dispositions) | Wilson range | Range by PR | Sample |
|---|---|---|---|---|---|
| `codex:gpt-5.6-sol` | 2026-09-04 to 2026-09-05 | **84.1%** | 76.2 to 89.7 | 74.2 to 91.7 | as of 2026-12-06, n = 113 ruled findings over 23 PRs |
| `codex:gpt-6-astra` | 2026-09-05 to 2026-09-23 | **89.3%** | 87.4 to 90.9 | 86.1 to 92.0 | as of 2026-12-06, n = 1,231 ruled findings over 285 PRs |
| `codex` (model not recorded) | 2026-09-08 to 2026-12-02 | **81.5%** | 80.1 to 82.8 | 77.9 to 84.9 | as of 2026-12-06, n = 3,271 ruled findings over 93 PRs |
| `claude` (model not recorded) | 2026-09-17 to 2026-12-02 | **74.8%** | 69.3 to 79.7 | 61.5 to 97.2 | as of 2026-12-06, n = 266 ruled findings over 38 PRs |
| `codex:gpt-6-sol` | 2026-09-23 to 2026-09-29 | **70.7%** | 67.0 to 74.1 | 64.8 to 76.2 | as of 2026-12-06, n = 627 ruled findings over 149 PRs |
| `codex:gpt-6.1-sol` | 2026-09-29 to 2026-11-26 | **80.3%** | 79.5 to 81.2 | 79.0 to 81.6 | as of 2026-12-06, n = 7,972 ruled findings over 2,465 PRs |
| `claude:claude-opus-5-5` | 2026-10-19 to 2026-12-03 | **57.7%** | 52.7 to 62.6 | 47.1 to 67.8 | as of 2026-12-06, n = 376 ruled findings over 60 PRs |
| All reviewers pooled | 2026-09-04 to 2026-12-06 | **78.7%** | 78.1 to 79.2 | 77.6 to 79.8 | as of 2026-12-06, n = 20,017 ruled findings over 3,789 PRs |

A row marked (model not recorded) holds the findings whose ledger record names no answering model for that review; they are kept apart, never folded into a named model, because which model raised them is unknown. 66 reviewers with fewer than 30 ruled findings are left out: too few to rank. What the history taught, with the analysis behind it: [review panel](review-panel.md).

### Findings in, findings out

| Outcome | Findings | Share | Sample |
|---|---|---|---|
| Raised | 34,641 | | as of 2026-12-06, n = 34,641 findings |
| Agreed | 19,815 of 34,641 | 57.2% `███████████░░░░░░░░░` | as of 2026-12-06, n = 34,641 findings |
| Disproved | 4,879 of 34,641 | 14.1% `███░░░░░░░░░░░░░░░░░` | as of 2026-12-06, n = 34,641 findings |
| Deferred | 8,819 of 34,641 | 25.5% `█████░░░░░░░░░░░░░░░` | as of 2026-12-06, n = 34,641 findings |
| No verdict | 1,128 of 34,641 | 3.3% `█░░░░░░░░░░░░░░░░░░░` | as of 2026-12-06, n = 34,641 findings |

Every reviewer, current and past. Only agreed and disproved count toward precision; deferred and no-verdict findings sit outside it. Method: [review panel](review-panel.md).

## Proof-first share and test-first adherence

| Measure | Share | Likely range | Sample |
|---|---|---|---|
| Proof-first share (self-reported): both halves below | **10.8%** | 6.4 to 17.7 | as of 2026-10-24, n = 120 merged PRs |
| The ticket had a DoD and a Proof and was created before the first commit | **19.2%** | 13.1 to 27.1 | as of 2026-10-24, n = 120 merged PRs |
| RED and then GREEN named in the PR body | **57.5%** | 48.6 to 66.0 | as of 2026-10-24, n = 120 merged PRs |
| Test-first adherence: a test failed before the implementation and passed after | **28.0%** | 26.8 to 29.2 | as of 2026-12-06, n = 5,191 sessions scored under trajectory version 2 |

A merged PR is proof-first only when it has both halves; each half is shown on its own. Method: [proof-first share](../../scripts/eval/README.md) and [test-first record](../../scripts/eval/README.md).

## What a merged pull request costs

| Measure | 6 November 2026 | 18 November 2026 to 25 November 2026 re-measure | Sample |
|---|---|---|---|
| Cost per merged PR, all in | $18.09 | $35.36 | as of 2026-11-06, n = 565 merged PRs; as of 2026-11-26, n = 445 merged PRs |
| Cost per merged PR without the T3 Code lane | $18.09 (no such lane) | $22.44 | as of 2026-11-06, n = 565 merged PRs; as of 2026-11-26, n = 445 merged PRs |
| Worker share | 46.7% | 30.2% (47.5% without T3 Code) | as of 2026-11-06, n = 565 merged PRs; as of 2026-11-26, n = 445 merged PRs |
| Chief share | 28.8% | 17.8% (28.0% without T3 Code) | as of 2026-11-06, n = 565 merged PRs; as of 2026-11-26, n = 445 merged PRs |
| Judge share | 13.2% | 6.2% (9.8% without T3 Code) | as of 2026-11-06, n = 565 merged PRs; as of 2026-11-26, n = 445 merged PRs |
| Reconciliation with cost-state | 98.2% over 2,561 sessions | 98.77% over 2,768 sessions | as of 2026-11-06, n = 2,561 sessions; as of 2026-11-26, n = 2,768 sessions |

All money is list price. The first window is 2026-10-29 to 2026-11-05, the re-measure 2026-11-18 to 2026-11-25 (CET days), the same length.

T3 Code sessions and their subagents, a lane that did not exist in the first window, are 36.5% of the re-measured spend, as of 2026-11-26, n = 445 merged PRs. The figure without them still divides by every merged PR, including at least 20 merged from T3 Code branches, so it is a little low.

The re-measure reconciles with cost-state inside the first audit's bound: $15,844.99 computed against $16,042.33, as of 2026-11-26, n = 2,768 sessions.

The per-PR figure divides the window total, $15,735.87. The reconciliation counts those sessions whole, so its totals differ from that window total.

The usage store misses 2026-11-22: it is short $2,028 for that day, so over the whole window it holds 86.8% of the transcript total (99.7% on the other days), as of 2026-11-26, n = 445 merged PRs. The transcript total is the one used.

The full audit reports, dated 6 November 2026 and 26 November 2026, are in the private state repo under `specs/audits/`.

## How to read these numbers

Each number's display name beside its unchanged ledger key: [What each number means](../../scripts/eval/README.md#what-each-number-means).

| Term | Meaning |
|---|---|
| **Precision** | Agreed ÷ (agreed + disproved): of the findings someone ruled true or false, the share ruled true. The PR author rules (in practice the Claude session that wrote the PR), and a finding marked `fixed` counts as agreed. A precision proxy, not precision: the one who rules is also the one who has to fix. Each precision column names the verdict source it counts: recorded dispositions (the author's ruling) only, or all verdict sources pooled, which adds verdicts the thread recorder inferred from thread state and verdicts of unknown source. [review panel](review-panel.md) |
| **Planted-bug catch** | Bugs planted in test changes with a hidden answer key, and the share the reviewer found. It measures what real PRs cannot: the bugs nobody flagged. The set also holds real review escapes, each with a clean twin. [planted-bug eval](../../scripts/eval/review-panel/) |
| **Wilson range** | The 95 percent range the true share most likely sits in, given how many findings were ruled. It treats every finding as independent of the others. |
| **Range by PR** | A bootstrap that resamples whole PRs, not single findings. Findings on one PR share an author, a diff and a review loop, so they are not independent; counting that makes the range wider, most of all for a reviewer whose findings sit on few PRs. |
| **n** | The sample behind a figure: for precision, the ruled findings and the PRs they came from. A small n is noise: one PR more or less can move the figure by many points, which is why a reviewer with fewer than 30 ruled findings is not ranked. |
| **As of** | The day the figures were read off their ledgers; anything recorded later is not in them. |
| **Left out of precision** | Deferred findings (real or plausible, filed as a follow-up instead of fixed in that PR) and findings nobody ruled on. They show only under Findings in, findings out. |
| **Proof-first share (self-reported)** | The share of the last merged PRs whose ticket had a DoD and a Proof and was created before the first commit, and whose PR body names RED and then GREEN. The ticket's created time stands in for when its sections were written, so a section added later still counts. Self-reported: RED and GREEN are words the PR author wrote, not a test run the eval checked. Only the newest measurement counts, because older ones came from an earlier matcher. |
| **Test-first adherence** | The share of agent sessions that wrote code in which a test failed before the first implementation write and passed after it; a session that wrote no code is left out. Only sessions scored under trajectory version 2 count: version 1 scored a session that wrote no code as a miss, so the two are never mixed. It reads not measured yet until 30 such sessions exist. |
| **Model-graded kappa** | Cohen's kappa between two model graders on each run's pass/fail verdict (pass when every correctness claim holds): 1 is full agreement, 0 is what chance alone gives, below 0 is worse than chance. Model-graded, not human-graded: no person labelled these runs. The graders come from different vendors, never a vendor under test, and a third-vendor tie-breaker grades only the runs they disagree on. A flip is the stored judge changing its verdict between two passes on one output. [lane-quality eval](../../scripts/eval/lane-quality/run.sh) |
| **Cache reads** | One probe run's share of input tokens read from the cache. No interval: tokens within one session are not independent. [prompt cache](../internals/prompt-cache.md) |

## Regenerate

A new planted-bug row comes from the [planted-bug eval](../../scripts/eval/review-panel/); a new proof-first row from `python3 scripts/eval/worker-digest/pdd_share.py --limit 120 --record`; a new judge-calibration row from `scripts/eval/lane-quality/run.sh calibration` with a second grader; test-first sessions are written as agent sessions end. Then run steps 2 and 3 with --until and --as-of moved past the new row.

1. `bash scripts/eval/cache-probe.sh first-turn $(find ~/.claude/projects/<project-dir> -maxdepth 1 -name '*.jsonl' -newermt <first-day> ! -newermt <day-after-last-day>) > cache-probe.txt` (the transcripts modified from the sample's first day to its last)
2. `python3 scripts/handover/evals-page-gen.py data --cache-probe cache-probe.txt --cache-scope 'the sessions of this project modified from 2026-12-03 to 2026-12-05' --until 2026-12-06T05:00:00Z --as-of 2026-12-06`
3. `python3 scripts/handover/evals-page-gen.py render`
