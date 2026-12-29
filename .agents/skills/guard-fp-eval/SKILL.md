---
name: guard-fp-eval
description: "Run the weekly guard false-positive eval: flag noisy guards, file or update one tuning ticket each."
---

# guard-fp-eval

When the user asks which guards over-refuse, or to run the weekly guard false-positive eval, run first:

    node scripts/eval/guard-fp-eval.mjs --dry-run --repo <primary-checkout>

It prints the last 7 days of per-guard refusals, the share followed by a reshaped or switched-tool call that went through, and the no-write-verb share for write guards. A guard is flagged when `GUARD_FP_VERDICT` in `scripts/eval/worker-digest/tool-health.mjs` says so; that is the one threshold config.

Summarise the table, then each FLAGGED guard with its numbers and the 5 most refused command shapes (first command word only; arguments never leave the station, and never paste a deny line). The dry run files nothing and says whether it would comment on an open ticket or file a new one.

Run without `--dry-run` only when the user asks to file. It then comments on the open ticket whose summary names the guard (or that carries the `guard-fp-tuning` label), else files one Task, under `--epic <KEY>` (or `GUARD_FP_EPIC`) when given, else standalone. A live run needs `JIRA_PROJECT_KEY` set (exit 2 otherwise). Exit 1 is a bad argument, exit 3 means no hook-runs log was readable, and exit 4 means a Jira call failed.

The eval only reads logs and writes tickets. It never edits, relaxes or rewires a guard: a flagged guard is tuned by a separate ticket, with deny controls.

The weekly schedule is `bash scripts/eval/guard-fp-cadence.sh arm [--epic <KEY>]` (Monday 08:00; needs `JIRA_PROJECT_KEY` set; `status`, `disarm`).

For the refusal numbers per guard (refusals, runs, rate per 1,000 runs, the ceiling and owner from `scripts/eval/guard-ceilings.tsv`), run:

```bash
bash scripts/eval/guard-refusals-cadence.sh run
```

It prints a table and a warning for guards over their ceiling, and changes nothing. `arm` schedules it weekly; arm it only when the user asks.
