# Fleet orchestration: one record holds each worker's current token across succession

Impact
A new chief can prove each worker's current token after a handover. Today it cannot: the chief's Live state showed NONCE-UNKNOWN on 17 of 17 worker spans on 2026-11-26, so a worker can be stranded and re-chained by hand.
What
One record holds each worker's current RETASK token with a generation number, written only when the worker quotes it back. The relay, GO and handover scripts read that record, not the prose Live-state line.
Why
Follow-up of HIMMEL-11258, bottleneck 6 (its measured 17 of 17). HIMMEL-6790 item 1 (relay-batch drops a fresh token the successor mints) is open but is one line of an 11-item docs checklist about the relay's quoting; it adds no durable record, so it does not cover this. HIMMEL-11077 fixed only the automatic GO's token. The DoD differs from both: a record with one writer and the readers moved onto it.
Plan
1. Add an append-only token record (worker, current token, generation) with one writing script that runs only on the worker's quote-back.
2. Point relay-batch.sh, go-batch.sh, auto-go.sh and chief.sh next at the record in place of the Live-state prose.
3. Comment on HIMMEL-6790 item 1 that this ticket supersedes it once merged.
DoD
- After a succession fixture, every worker span reads its token from the record, and none reads NONCE-UNKNOWN.
- A token write without a quote-back is refused, and a second writer of the file is absent (a suite row).
- A relay that mints a fresh token raises the generation, and the next relay quotes the new one.
- I8 (spec section 6 row 8, chief ruling, built as CS1b): a message that carries a worker's current token, sent by a non-chief session, is refused. Test: a row in the suite SP1b names, "a non-chief session's message carrying a worker's current token is refused", RED at the base (no such hook).
- I8 (spec section 6 row 8, chief ruling, built as CS1b): a read guard on the token record lets only the chief's kit scripts read it. Test: a row in the suite SP1b names, "a non-chief session's read of the token record is denied", RED at the base (no such hook). The test-worker-token.sh record rows stay green.
Proof
A suite row replaying the 2026-11-26 document shape (17 unknown spans) that is RED on today's main and green after. A clean succession at a live fleet showing zero unknown.
Agent detail
Files: scripts/handover/console-kit/relay-batch.sh, scripts/handover/chief-kit/go-batch.sh, auto-go.sh, chief.sh, a new record writer. Source: specs/designs/HIMMEL-11258-chief-split.md bottleneck 6 and ticket 2. Related: HIMMEL-7764, HIMMEL-8447 (token not in plain text on disk; keep that property), HIMMEL-8826 (Done). Phase 1. CS1b (the two I8 DoD rows): added at sign of the HIMMEL-11258 chief split, O-v1.1.3-1385 (decision 1674; spec sha256 0c2cf47b09951b92b2bc27c315c59b170730c8d1673a0e91582005e8b9f812df, plan sha256 7d7607fafb75a9c7b8e8cbdb9e3bc6710b9f4a39eca885b29671a64debe74d3d, plan r6 slices CS1 and CS1b). Both are hook-tree work, so they are a second PR under this ticket, not part of CS1's relay fix, and CS1's fix is not held for them. CS1b gets a short core spec first (SP1b: where each check lives, its wiring, its trust paths; design leg, critic rounds, chief signs), then a build leg after SP1b is signed and CS1 merges, on the operator's hook-integrity bypass launch. Its rows live in the suite SP1b names.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/handover/chief-kit/test-relay-batch.sh`

The checks it must pass include:

- `scripts/handover/chief-kit/test-relay-batch.sh`: RB4: an unreadable record is UNRESOLVED, naming the exit code and the reason
- `scripts/handover/chief-kit/test-relay-batch.sh`: RB9: a stderr line after the token never replaces the quoted token
- `scripts/handover/chief-kit/test-relay-batch.sh`: RB9b: a record read whose stderr cannot be captured is unreadable, never a span fallback
- `scripts/handover/chief-kit/test-relay-batch.sh`: RB8: an unreachable worker's hand-relay line quotes the record's current token
- `scripts/handover/chief-kit/test-relay-batch.sh`: RB8: after the hand relay the record's current token equals the token the worker quoted back
- `scripts/handover/chief-kit/test-relay-batch.sh`: RB8: a worker missing from Live state is relayed by hand quoting the record's current token

Run the tests you touch before you finish. Report what you changed and what you checked.
