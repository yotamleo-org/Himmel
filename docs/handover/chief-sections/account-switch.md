# Chief section — Switching the Claude account

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when the Claude login changes. Moved verbatim from the runbook; links rewritten for this directory.

## Switching the Claude account

An account switch is a machine-level login: one active Claude account per
machine, so it changes the subscription usage budget every worker and chief draws on,
not any routing. Do it in this order.

**1. Before the switch: nothing.** Nobody winds down, parks or hands over. A running
Claude thread is expected to use the new account from one of its next turns. A terminal
session did so in a test; for T3 threads it is not measured yet. The check in step 5 shows
that work goes on, not which account pays. What a switch costs in prompt cache is not measured either
([`../internals/prompt-cache.md`](../../internals/prompt-cache.md), row 11).

A thread that **reached the limit** does not come back by itself. Step 5 finds it.

**2. Decide every scheduled resume.** List the jobs, find the `HIMMEL-Resume-*` ones
(`at -c <job-id>` shows the marker), and keep or cancel each: one scheduled for the
old account's reset fires against the wrong subscription usage budget:

```bash
atq
atrm <job-id>
```

Nothing of ours queues a new resume: at the usage cap `auto-arm-on-cap.sh` stops the session once and
asks for a handover. A job listed here was queued before an update took the scheduling out.

In a T3 Code thread the hook schedules nothing. T3 Code itself continues a thread
whose turn failed on a usage limit, once the limit resets, when **Resume after
usage limits** is on in T3's settings. It is off by default, each thread can
cancel it, and archived, settled and interrupted threads are left alone. A thread
of a replaced chief that stopped on the limit and was never settled would
continue too, so settle it first.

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

**4. Check the weekly budget override.** The operator's standing override holds on the
new login at once, also before the first reading of the new account. A one-window override stays bound to the account that set it,
so it voids. Only the operator can set either (`usage-lift.sh set`). Verify:

```bash
bash scripts/lib/usage-lift.sh show
```

A standing override reads `usage-lift: followed: standing lift set on <4 hex>…, now
on <4 hex>…` and then `usage-lift: VALID`; the doctor reports `lift set and VALID
(standing=true, followed)`. Otherwise `show` and the doctor name the reason, and the
doctor adds its remedy:

- `cache-account`: a one-window override, and the usage cache is still the old login's.
  Refresh it (step 3).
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
path or hook bypass). It applies to every window, on every account the station logs
into. What it changes, and what still holds:

- The launch check (`usage-preflight.sh`), the router and the lane status go on without
  a usable reading: missing, old, damaged or of another account.
- `HIMMEL_FLEET_CAP` stops no start, managed fleet or not, and a fleet's target may be
  set above it. The fleet's own target, a cap of 0, a paused fleet and every lock hold.
- 100 percent of the current account refuses, also in an old reading until its reset
  has passed, and whatever ceiling is set, so no launch starts on extra usage.
- `CADENCE_USAGE_MAX_PCT` set by hand below 100 still stops a launch on `five_hour`.
  `LANE_FUNDED_MAX_PCT` below 100 no longer stops a Claude lane.
- The helper-start hook (`guard-implementor-dispatch.sh`) takes its limits from the
  override, but does not check which account a reading belongs to. Right after a switch
  it can still refuse on the old account's numbers.
- A cooldown in `provider-health.json` holds until its time. It is written by hand when
  a provider fails and names no account, so a switch cannot tell that it is over;
  delete the entry to end it.

Plain `set` replaces it with a one-window weekly budget override;
`clear` disables it. Agents must never run either form of `set`.

**5. Continue what the limit stopped.** After the login the operator sends one
message to the top chief's thread, for example "switched". If the answer is the limit message
again, the thread still uses the old login: send it once more after three minutes, because T3
ends an idle process after two. If that is refused too, use "When the chief cannot do it" below.

The chief does step 3 first, because some launch checks still read the old account's numbers
until then. Then list the stopped
Claude threads and keep this first list for the check. Run it in the primary checkout, the first
line of `git worktree list`; a worktree made earlier may not have the script:

```bash
bash scripts/t3/limit-stopped.sh
```

The list looks back 24 hours. If the limit was reached earlier, add `--hours <n>`, here and in the
message below.

`newest_run` in the last line must not be older than the message that started your present run, since
that run is in the list's data. If it is older, or if `T3_CTX_DB` (without it, `T3CODE_HOME`) names
another T3 home than yours, the list is not yours: do not trust it, and say so.

The first field says what to do. Send with `t3_thread_send`:

| Row | What to do |
|---|---|
| `direct` | Send the message below to this thread. |
| `parent` | Send the message below to its parent, the third field, once for all its helpers. If that is your own thread, write to those helpers yourself. |
| `later` | Nothing now. Its parent is stopped too, is in the list and handles it. Only a `pending` parent gets no message: run the list again at the check below, and if this row is a `parent` or `direct` row by then, do what that row says. |
| `closed` | Do not write to it. T3 closes a stopped helper within seconds, and a person can close one too; the list cannot tell which. Tell its parent, if that is open, has not had the message yet and is not a `later` row (then its own parent writes to it) or a `pending` row (then T3 starts it; decide at the check below); without a parent, read the thread and decide. |
| `check` | Read the thread. Do not send because of this row alone. A helper is `check` too when its parent is: decide about both together. |
| `pending` | Nothing now. T3 starts the message that is queued there. If it is still `pending` at the check below, read the thread and decide. |

> The account was switched. Continue where you stopped. Run
> `bash <primary checkout>/scripts/t3/limit-stopped.sh`.
> The rows whose third field is your thread id are your helpers, and only you write to them.
> Continue a `parent` row that you still need. Continue a `closed` row only if you know that you
> did not close or replace it. Send a helper that has helpers of its own this same message.

Replace `<primary checkout>` with its absolute path before you send. The receiver may work in an
older worktree or in another repository.

After a limit T3 holds back the messages that were waiting in a thread. Such a thread is not
`pending`; your message starts it. Held messages from agents follow after that run has completed.
One that a person wrote stays held until a person sends a message from the T3 window or the app.

**One sender, one message for each failed run.** The top chief writes to `direct` rows and to
parents, a parent writes to its own helpers. Run the list again right before you send, and note the
thread id and the failed run (`r<n>`, the fourth field). Send again only when another run
of that thread (a different `r<n>`) failed after your message.

A continued thread keeps its id, name, brief, settings and history. A message opens a closed
helper again.

**Check.** Note at the start which Claude threads are running. After ten minutes look up each id of
the first list, and each of those running threads, in its own history (`t3_thread_read`). A row
that is gone proves nothing: the thread may have been stopped, failed in another way or grown too
old for the list. Write one of these for each id into your Results: completed or running since the
login, refused again, ended in another way, or not resolved, with the reason. This shows that work
goes on. It does not show which account paid for it. Only counts go on a ticket, never ids or labels.

**When the chief cannot do it.** A chief that is refused twice cannot run anything, and a chief
may not write to every maintainer thread: a hook refuses the send. Do not look for another way
around that refusal; put the thread in your Results as blocked. The operator then runs the list in a
terminal and types the message in the T3 window of each `direct` thread and of each parent. A thread
with background work can keep its old process for up to four hours; if it is refused twice, note it
as blocked and go on with the others.

The list covers the Claude threads of one T3 home. A chief in a terminal is not in it: type
`continue` in its window. Codex and Antigravity have their own accounts, and this switch does
not touch them.
