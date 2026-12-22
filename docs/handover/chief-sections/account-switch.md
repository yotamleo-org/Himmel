# Chief section — Switching the Claude account

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when the Claude login changes. Moved verbatim from the runbook; links rewritten for this directory.

## Switching the Claude account

An account switch is a machine-level login: one active Claude account per
machine, so it changes the subscription usage budget every worker and chief draws on,
not any routing. Do it at a boundary, in this order.

**1. Before the switch, bring the workers to a boundary.** Let each worker reach a
milestone (`READY`, `FINDING`, `RESOLVED`) or `WRAPPED`; do not switch mid-turn on
a deep-context worker. The cost is not yet measured: the prompt-cache audit
([`../internals/prompt-cache.md`](../../internals/prompt-cache.md), row 11) marks
"an account switch rewrites the full prefix of running sessions" **UNVERIFIED**.
Its live run L5 was a weekly usage budget reset on the *same* account, not a switch: 2
sessions kept their prefix, 0 invalidated, 0 compacted (a chief reading about
318k tokens from cache stayed warm). So a real switch is still untested. If it
does invalidate, expect each live session to re-pay its whole prefix, which is
why a worker parked at a boundary is cheaper than one switched mid-turn. Record what
you see (re-run `invalidation --event <switch ISO>` from that doc's "Re-run").

**2. Decide every scheduled resume.** List the jobs, find the `HIMMEL-Resume-*` ones
(`at -c <job-id>` shows the marker), and keep or cancel each: one scheduled for the
old account's reset fires against the wrong subscription usage budget:

```bash
atq
atrm <job-id>
```

`auto-arm-on-cap.sh` reschedules a resume on the next tool call once any window is at
or above `AUTO_ARM_THRESHOLD` (default 90 %) and none exists, so an `atrm` made
early can be undone before you finish. **Cancel last:** after the workers are
parked and as the final action of the session, or from a plain terminal.

**3. After the switch, refresh the usage cache.** The cache is stamped with the
account that wrote it; `usage-preflight.sh` forces a re-derive when the stamp
does not match the logged-in account, and reports `BANK-UNKNOWN` if that fails.
Confirm the new numbers:

```bash
bash scripts/lib/usage-preflight.sh
```

If it stays `BANK-UNKNOWN`, force one re-derive by hand with
`USAGE_FORCE_REFRESH=1 bash scripts/statusline/usage-cache-producer.sh <<< '{}'`
and run the preflight again.

Pass: `usage-preflight` prints the new account's `five_hour` / `seven_day` and
`PROCEED` (or `SKIPPED-BANK` if that account is genuinely high). `BANK-UNKNOWN`
means there is no usable reading for this account (the cache is still the old
account's, or its usage values are malformed); refresh again, or check the login.

**4. Check the weekly budget override.** A standing override follows the new login
with no step: once the cache from step 3 is the new account's, it holds there as it
did on the old one. A one-window override stays bound to the account that set it,
so it voids. Only the operator can set either (`usage-lift.sh set`). Verify:

```bash
bash scripts/lib/usage-lift.sh show
```

A standing override reads `usage-lift: followed: standing lift set on <4 hex>…, now
on <4 hex>…` and then `usage-lift: VALID`; the doctor reports `lift set and VALID
(standing=true, followed)`. Otherwise `show` and the doctor name the reason, and the
doctor adds its remedy:

- `cache-account`: the usage cache is still the old login's. Refresh it (step 3).
- `account`: a one-window override set on the old account, which never follows;
  or the new login cannot be read. The operator re-sets it, or you `clear` it.
- `set_by`: the standing override was set by another user, or written with `USER`
  unset before this rule. The operator runs `set --standing` once.
- `expired`, `window`, `trust`, `parse` (or `missing` when unset): as before.

A stale file is harmless and can be removed with
`bash scripts/lib/usage-lift.sh clear`.

A one-window weekly budget override skips only the weekly ceiling; `five_hour` still binds.
Whole-second reset values tolerate up to one second of fractional API jitter,
not a different weekly window. Only the operator can enable the standing
"spend to 100 %" policy:

```bash
bash scripts/lib/usage-lift.sh set --standing
```

It records `standing:true` in the same operator-only override file (no new state
path or hook bypass). The policy applies to every fresh window, on every account
the station logs into, and defaults `CADENCE_USAGE_MAX_PCT` to 100 for launch checks.
An explicit ceiling still controls `five_hour`; either usage budget at 100 refuses,
so no launch starts on extra usage. Plain `set` replaces it with a one-window weekly budget override;
`clear` disables it. Agents must never run either form of `set`.

The Done-when for this change needs the operator to walk this once at a real
switch and record the result (and the cache-probe verdict from step 1) in the PR.
