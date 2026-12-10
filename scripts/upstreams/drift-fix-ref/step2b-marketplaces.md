## 2B. Confirm the marketplace rows were repaired

**Step 1A already repaired them** — `himmel-update.sh`'s advisory block runs
`scripts/upstreams/update-marketplaces.sh` over exactly these `mkt-manual` rows.
Do NOT run that sweep again here: it is a second round of network updates for
work already done, and its per-row failures were already reported in 1A's
output.

So this step is a READ, not a repair. **Classify on POSITIVE EVIDENCE from 1A's
output — never on a row's absence from it.** Absence has too many causes: a
dirty-tree refusal before the chain even starts, a `--check` run, a `--only`
run, a `cannot run` rc 2 (no `claude` CLI, no `python3`, unreadable registry),
or a missing helper. In every one of those the sweep touched nothing while
mentioning nothing, and "not mentioned" would read as "nothing owed".

First, establish that the sweep RAN TO COMPLETION. Either of these two lines in
1A's output proves it, and nothing else does:

- `update-marketplaces: updated: …` — it swept rows.
- `update-marketplaces: no manual-tier marketplaces installed — nothing to
  update.` — it looked and there were none to sweep. This is a clean rc-0 run,
  not a failure: a `BEHIND mkt:*` row can still exist here, because
  `autoUpdate:true` rows are outside this helper's scope by design.

**If NEITHER line is present, the sweep did not complete: report EVERY
`BEHIND mkt:*` row as UNREPAIRED**, name the cause 1A printed instead (the
`CANNOT RUN` line, the dirty-tree refusal, a skipped step), and stop
classifying. Once one of them IS present:

- the name appears after `updated:` → repaired. Note it and move on.
- the name appears after `update-marketplaces: FAILED:` → a real failure. Name
  it in the run summary with the manual re-run
  (`bash scripts/upstreams/update-marketplaces.sh` from the primary checkout, or
  `claude plugin marketplace update <name>` for the one row) and continue with
  the bump work — a marketplace failure never blocks a pin bump.
- the sweep ran and the name is in neither list → it is `autoUpdate:true`
  (Claude Code refreshes it at session start) or it is `himmel` (chain item 2,
  reported separately in 1A's status table). Nothing is owed here.

Machine-local either way: no repo diff, no PR, and not a reason to open one.

Only run the sweep directly if step 1A was skipped (`--dry-run`, or an abort
before it). **Under `--dry-run` it MUST carry `--check`** —
`bash scripts/upstreams/update-marketplaces.sh --check` — otherwise the bare
form updates real marketplaces during a run that promised to change nothing.
Its rc table is: `0` all selected rows updated or none
needed it; `1` at least one FAILED and the others were still attempted (report
the named rows); `2` cannot run — no `claude` CLI, no `python3`, or an
unreadable/malformed `known_marketplaces.json`, which is **never** clean
("could not look" is not "looked and found nothing"). `--check` lists the rows
and calls the CLI zero times.
