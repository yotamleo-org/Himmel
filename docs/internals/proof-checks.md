# Proof checks

A proof that code can run is a check script merged with the fix:
`scripts/proof/checks/<project>/<number>.sh`, one per ticket: the key's project in lower case,
then its number (key `ABC-12` is `abc/12.sh`). The key is split into two path parts because
`scripts/lint/check-new-ticket-ids.sh` refuses a new file whose name holds a key. A check
left directly under `checks/` is never run. `scripts/proof/run.sh` runs the checks of
the tickets that still owe a proof and records each result. It runs at the end of a
successful `scripts/himmel-update.sh` and once a day in `scripts/doctor-cadence.sh run`. It
starts no Claude session and makes no paid call; a check must not either.

## The check file

```bash
#!/usr/bin/env bash
# expires: 2026-12-20
# needs: station
grep -q 'expected line' "$HOME/.himmel/state/some.log" && { echo "seen"; exit 0; }
echo "not seen yet"
exit 2
```

| Part | Meaning |
|---|---|
| `# expires: YYYY-MM-DD` | the last day (UTC) a check may still say "not yet" |
| `# needs: station\|vm\|mac` | where it can run; the runner runs `station` only and skips the rest |
| exit 0 | PASS |
| exit 1 | FAIL |
| exit 2 | not yet: the event or the count is not there |

Print the evidence: the output is kept and is the artifact of the PROOF line. A check without
both comment lines is skipped. Any other exit code, a timeout included, counts as "not yet".

A check runs from the primary checkout's root with a 60 second limit
(`PROOF_CHECK_TIMEOUT`; one that still works then goes on and is told to end at five times the limit,
and a `[LOOK]` line in the kept output says what was seen before it was stopped), no input, and an environment of `PATH`, `HOME`, `LANG`, `TMPDIR`
(removed after the run) and `PROOF_BUCKET` (the state bucket) only.

## What the runner does

A proof obligation is an open row of `<bucket>/owed.jsonl` with a ticket key: kind `proof`
with no action, or kind `step` with actor `proof`. Rows of a ticket with no check file are
left untouched. Checks run only when the primary checkout's HEAD is on `origin/main`. The
check is read from that commit, never from the worktree, and runs from a temporary copy: call
repo files by their path from the checkout root, never from `$0`.

| Result | Ticket | Owed rows |
|---|---|---|
| PASS | one `PROOF <row> PASS <day> <output file>` line | every proof obligation of the ticket is closed through `owe.sh` |
| FAIL | one `PROOF <row> FAIL <day> <output file>` line | all stay open; one chief step row, already due, so the chief wakes once |
| not yet, up to the expires day | nothing | nothing |
| not yet, after the expires day | nothing | one chief step row: induce the event, re-aim the check or drop it by ruling |

A PASS closes every proof obligation of the ticket, so write a check only when it reads all of
them; for a ticket whose rows it cannot all read, leave the check out.

A ticket with more than one open `proof` row gets one PASS line per such row, because
`owe.sh` asks for one. The FAIL report is made once per ticket, row and check content, and
the expired report once per ticket and check content: change the check and it can report
again. A result that could not be recorded leaves its row open and is tried on the next run.

Output is kept under `~/.himmel/state/proof/runs/` (`HIMMEL_PROOF_STATE_DIR`), readable by
the owner only: `<KEY>-<row>-<day>-<blob>-PASS|FAIL|expired.log` for a reported result, and
`<KEY>-latest.log` for the newest run. The runner's own lines name the ticket and the result, never what a check printed.

## Shipped checks

None. One-shot historical ticket proofs are executed directly into state-repo audit artifacts rather than checked into `scripts/proof/checks/`; that directory is reserved for temporary proofs that wait on a future event (Decision 1939).

## Evidence recordings as proof

A ticket whose PR carries a before/after recording needs no check file for the row "the evidence
driver holds at the merge commit". After the merge, `scripts/evidence/prove.sh --bundle <dir>`
re-records the After side at the merge commit and writes a proof artifact. It writes no ledger
row, and the runner leaves the rows of a ticket with no check file untouched. Close the row only
on an artifact ending in `VERDICT CLOSE`, through `owe.sh close --proof-result PASS
--proof-artifact <path>` or a proof worker's WRAPPED tail. See [PR evidence recordings](pr-evidence.md).
