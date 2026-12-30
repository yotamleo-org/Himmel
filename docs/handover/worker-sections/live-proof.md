# Worker preface section — the live proof runs in this session

Read on demand: `worker-preface.md` names this file in "Wrapping up".

After the merge, before `WRAPPED`:

0. Pull what the merge owes into the ledger, so the rows exist before you judge them:
   `python3 <kit>/proof_wake.py pull --bucket <dir of your doc> --key <KEY> --pr <n> --label <N<k>> --spool "$(ts_state_dir)/owe-spool.jsonl" --rebuild-from-body --repo <owner/name>`.
   It prints the ids it added (a row the tick already drained adds nothing), and rebuilds from the PR body any
   proof line the spool never got. The `WRAPPED` append runs the same pull itself.
1. Run `himmel-update` when the ticket's proof needs your change on the station.
2. Run the brief's live-proof rows now, quote their output on the ticket, and close each row with its result:
   `bash <kit>/owe.sh close --bucket <dir> --id <oN> --key <KEY> --proof-result PASS|FAIL --proof-artifact <path|doc:line> --ticket <KEY>`.

Every proof row your merge owns ends in one of three ways, and `WRAPPED` is refused until it does:

- **Ran.** Closed with `--proof-result`, as above. A bare `owe.sh close --key ...` of a proof row is refused.
- **Woken.** The proof waits on a real window (a 5-day count, the next nightly, a ticket that has not merged yet): name it with
  `bash <kit>/owe.sh rewake --bucket <dir> --id <oN> --wake <kind> --reason "<why it cannot run now>" --since-sha <merge sha> --since-ts <merge time>`.
  The kind is one of `date:YYYY-MM-DD`, `merged:<KEY>` (that ticket's commit lands on main), `merges:<n>` (n more PRs merge),
  `run:<workflow file>` (that workflow completes on main) or `load:<n>` (the 1-minute load average reaches n). The wake expires 14 days
  after the first one, the reason is required, and `--since-ts` is the PR's `mergedAt`. When the event happens, the launcher
  (`proof-launch.sh`, started by the chief's waiter) launches a read-only proof worker for the row on its own; the chief does nothing. A wake
  of kind `now` is no pass. A wake is not a place to park a proof that can run now.
- **Staged.** The row's own text names an outside actor's step: a test VM, a Mac run or station, or an operator
  step (`proof_staging.py`). The chief gets a notice for it; nothing else to do.

The `WRAPPED` append (`append-results.sh`) exits 12 with `BLOCKING <id> ...` and the two commands above when a
row is unsettled, and writes nothing; exit 13 means it could not read the merge state: send `BLOCKED` to your
chief. An `owed →` phrase in your bullet must name the row id (`owed → proof o12`). The wrap gate
(`wrap-subtree-check.sh --queue-doc <doc>`) reads the same rule and prints no `CLOSABLE:` line until it holds.

## End-to-end journeys, before the PR

A PR's Proof names its VM journeys, and browser journeys if you like, on their own lines, with ids from `scripts/verify/e2e-proofs.tsv`:

```
E2E: browser <id>[, <id>…]
E2E: vm <id>[, <id>…]
```

A POC is valid only at ticket time: the PR still owes the end-to-end run.

A PR changing a runtime file under `scripts/config-ui/`, once `scripts/verify/e2e-active` turns `browser` on:

1. Every registered browser journey whose coverage matches a changed path is required; the check finds them itself, so naming them is optional. For a path no journey covers, add a new row in the same PR.
2. On a `feat` title, register at least one new journey: a distinct test in the required set.
3. The latest `config-ui e2e` run at the exact head is green, and each required test passed in one attempt.
4. Check 25 takes a driver, or `Evidence: none (class: browser-tui; paths: scripts/config-ui/) — browser proof is the registered journeys`, scoped to config UI only.
5. Every remaining runtime path goes to Check 26.
6. Only a generated dependency-only PR may lack a ticket key.

```text
E2E: browser report-the-morning-report-page-day-selector-five, report-the-five-tiles-share-one-line-at-1280-px
E2E: browser report-the-shift-page-bar-stays-empty-after-the, report-the-four-settings-show-on-configure-save
```
