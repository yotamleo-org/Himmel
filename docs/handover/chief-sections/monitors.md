# Chief section — monitors in full

Read on demand from the chief doc's `## On demand` (a monitor other than the waiter). `<kit>` is the kit path in step 7; `<state dir>` is the bucket path and `<inbox>` the Telegram inbox path, both named in the doc. The first section moved here from the chief doc, verbatim.

## The five monitors

Five, and no more — every event wakes a full-context turn.

| Monitor | Cadence | What it is |
|---|---|---|
| tick | 180 s, wakes on change | **Runs inside the step-10 waiter, not here.** `tick.sh` args: `--doc "<this file>" --token <your token> --workers "<state dir>/<leg1>.md <state dir>/<leg2>.md"` (absolute: a bare doc name resolves against the handover ROOT, `NOTFOUND`). One batched line; states and fields: `chief-sections/monitors.md` |
| usage | 300 s | poll `usage-preflight.sh`, emit on a state-word change |
| CI | 600 s | poll `gh run list -R <owner/repo> --limit 20 --json databaseId,status`, emit newly-completed runs |
| notes repo | 300 s | the vault is the tick's `vault=`; only a second state repo needs a loop |
| telegram | 1 s, event-driven | **Runs inside the step-10 waiter.** The waiter drains `<inbox>` with `inbox-follow.sh --once` and wakes you with `WAKE telegram` (step 11) |

`scripts/context-fill.sh --percent` **fails inside a Monitor**: run it in Bash.
A ticket filed on operator request gets label `operator-directed` and the
bullet `OPERATOR: <ask>. Filed HIMMEL-n`.

Decision 850: only `ciguard=OVER:concurrent-jobs` holds a dispatch (`monitors.md`).

## Monitors

**Compact tick line.** `tick.sh` omits empty and unconsumed healthy/default
fields: `hb=ok|skip`, `procs=0`, `models=none`, `ceiling=ok`, `atq=0`,
`suites=0alive/0dead`, `ext-prs=none`, `tick=UNKNOWN`, `burn=none`,
`orphans=none`, `nonces=ok|skip`, `plan-index=ok|skip`, `or=skip` and
`fails=none|skip`. Absence means that field's healthy/not-applicable default;
unknown/error values remain visible. Missing `tick=` still means UNKNOWN,
never proof that a monitor is armed. `--verbose` keeps the explicit labels.

`inbox=<label>:<bytes>/<cursor>` lists only inboxes with unread complete lines;
no `inbox=` means none. It uses the hook's `.cursor/<session>` delivery cursor
when present, otherwise the native follower's `<inbox>.cursor`. A wake cursor
cannot mask rulings still pending hook delivery; empty, consumed and
partial-line-only inboxes are omitted. Reading the snapshot never advances a
cursor.

All fields read by `chief-wait.sh` or `board.mjs` retain their values and
order, even at defaults: `workers`, `livestate`, `prs`, `tails`, `workerset`,
`board`, `tracker`, `vault`, `cloud`, `orphans-wip`, `vmrun`, `denials`, `usage`,
`fleet`, `gql`, `capacity` and `unowned-prs`, plus the existing conditional
`parked`, `closable` and `deadwin` alerts. In particular, `capacity=ok`,
`unowned-prs=none` and non-stale `tracker=` must stay present to clear the
waiter's persisted streaks. From an older tick.sh, `chief-wait.sh` also
reads the old names of `workers`, `workerset` and `usage`, and `board.mjs` the
old names of `workers` and `usage`.

`holds=<label>:<age>m[,...]` is conditional too, and `chief-wait.sh` reads it: a
worker whose newest marker is `BLOCKED` (or a `FINDING` that awaits a ruling) and whose
doc has sat untouched for `TICK_HOLD_MIN` minutes (default 20) is a ruling you may
owe. A repeated `BLOCKED` bullet never moves `tails=`, so this is the one signal for
it. The waiter keys on the names, so each worker entering the set wakes you once
(`WAKE tick changed=holds`); the age growing, a worker leaving and the set emptying wake
nothing. Absent when no worker holds.

`hreg=<a>/<b>/<c>` is the holds register's own state and is conditional: absent at
`0/0/0`, when this repo has no register directory, and from an older tick. `<a>` is live
workers whose doc names Writes files but whose key holds no row (a worker launched while
the barrier was off); `<b>` is stale rows (a brief or pr row whose key the Jira mirror
reads Done, or a pr row whose PR is no longer in `prs=`); `<c>` is pending trust-path
HOLD-ASKs (a deny from the last day on a trust, settings or CI-workflow path that no grant
answers). The tick reads local files only: no `gh` or Jira call. `chief-wait.sh` keys on
the whole value, so a moved count wakes you once (`WAKE tick changed=hreg`); `hreg=?` is a
failed read and keeps the saved value. Act on it: `a` → `holds.py on --workers-from
<fleet.json> --repo <repo>` seeds the rows (`holds.py on` runs the backfill itself); `b` →
`holds.py gc --repo <repo>` drops them; `c` → an ask you can grant has already woken you as
`WAKE hold-ask` (`waiter.md`), and an operator-only ask has already paged the operator.

`vms=<vm>:<who>:<age>m[,...]` and `vmorphan=<vm>:<reason>:<age>m|<vm>:unknown[,...]` are
conditional: they list the running test VMs that have an owner and those with none
(`docs/setup/vms.md` "Leases and orphaned VMs"). Each is absent when empty. The tick reads a
cache that `vm-lease.sh tick` refreshes detached every 120 s. `vmorphan=?` means the cache
is over 10 minutes old, missing or unreadable; a host with no VirtualBox drops the field.
`chief-wait.sh` keys `vmorphan=` on the VM names and reasons, so a VM entering it wakes you
(`WAKE tick changed=vmorphan`), and so does `?` arriving. The age growing and `vms=` never
wake you. A VM leaving the set can also wake you, because the waiter's enter-only filter
covers `holds=` alone. Act on an orphan: find its owner, stop the VM, or hold it with
`vm-lease.sh take <vm> --operator --ttl <min>`.

A pending HOLD-ASK on a `ci-trust-paths.txt` path wakes you once as `WAKE hold-ask <key> wants
<path> (held by <holder>). Grant: <command>` and pages nobody. One on settings or `.github/`
reaches the operator on Telegram, through the same sender as `DENIAL-PAGE`: `HOLD-ASK <key> wants
<path> (held by <holder>). Paste in a real terminal, not a Claude window, and type the path back:
python3 -I <primary>/scripts/handover/chief-kit/holds.py grant --key <key> --repo <primary> <path>`,
and once more as `hold-ask-stuck` if still ungranted after 30 minutes. An ask whose key has no live
worker and no open PR does neither. The records are `<inbox>.wait.holdwoke` for a wake and
`<inbox>.wait.holdasks` for a page (one `<key>\t<path>` line per ask, written before the wake or
send); delete the line to wake or page again.
You can stamp a trust path yourself with the same command plus `--chief-doc <your doc>`.

`workers=<label>:IDLE-HELD` means a held lock with no session transcript activity
for `TICK_IDLE_MIN` minutes (default 45), without an armed task/Monitor or an
unfinished foreground Bash/Agent call. Missing/unreadable activity evidence leaves
`FRESH`/`STALE` unchanged. Unlike the sweep's heartbeat-only `IDLE-HELD?`, a long
foreground suite stays `FRESH`. A pending Bash permission prompt also stays
`FRESH`: the transcript cannot distinguish it from running foreground work.
Check an idle worker for a tool lockout between calls; this is **not** a
free/reclaimable lock. The existing `workers` wake key alerts
once on transition (after its normal debounce), not as the idle age grows.

`focus=<state>` and `sdrift=<n>:<sig8>` are conditional too: both come from the
`focus-state` file `focus-refresh.sh` writes beside your doc, so the tick makes no
gh or Jira call for them. `focus=FAILED:<stage>` or `focus=DIRTY:<age>` means the
FOCUS page is not current (re-run `focus-refresh.sh --doc <this file>`); `sdrift=` is
the drift line of the last good refresh, `<n>` rows of status drift
(`focus-drift.txt` beside your doc lists them). `focus=ok` and `sdrift=0:…` are left
off the compact line, `--verbose` shows both, and both are absent with no state
file or when `--status` reads `focus=skip` (no `focus-version:` and no `release:`
line, or `focus-version: none`). `chief-wait.sh` does not wake on them; it wakes on
a FAILED refresh, or one DIRTY for 10 minutes, by its own `--status` read.

`busedge=MISSING:<label>[,...]` is conditional too: a held worker (lock FRESH or
STALE) whose himmel-bus peer record is missing or names another chief (never
adopted) has no edge to the live chief. It is
absent when every held worker has a record naming this chief or the bus has no peers dir, and
`chief-wait.sh` does not wake on it, so read it at the next tick.

`wakerstate=<label>:rc3|rc4|capped[,...]` is conditional the same way: a held worker whose
`bus-idle-waker` ended on rc 3 (konsole refuses sendText: the window predates
`EnableSecuritySensitiveDBusAPI`, relaunch it) or rc 4 (the session is not the
named claude). Its mail wakes nothing. `capped` is different: the waker is still
running but typed its wake 5 times (`--max-wakes`) for the same unread mail and nobody
read it, so it types no more until a new message arrives. The worker is finished, stuck
or over its context fill line and cannot read: check its newest Results bullet, then send
it what it needs (a new bus message opens a new set of up to 5 wakes), relaunch it from its RESUME doc,
or close it. A `capped` worker whose doc has had no write for `CHIEF_WAIT_WORKER_SILENT_MIN` minutes wakes the chief as `WAKE worker-silent` (`waiter.md`); rc 3 and rc 4 wake nothing, read them at the next tick. Absent when no waker
left a state file.

`chief-kit/denied-launch-alert.sh` sends the operator ONE `DENIED-LAUNCH <worker>` Telegram per classifier-denied `headed-arm-worker.sh` launch (worker, tool and the local log path only; the denied command and reason stay on the host). Run it by hand after a launch that stalls; the waiter does not call it yet. A launch the launcher itself refuses or fails (exit non-zero) needs no monitor: `headed-arm-worker.sh` appends `LAUNCH-REFUSED <session> <reason>` to the launch log and to your console inbox, which wakes the waiter; `chief-kit/launch-confirm.sh` reports a launch that started no session as `LAUNCH-UNCONFIRMED` the same way.

Five, and no more — each filters to actionable changes. Tick and Telegram run
inside the single step-10 waiter. Approved stream mode arms `chief-wait.sh
--stream` under Monitor (`timeout_ms: 1800000`); its bounded supervisor handles
relaunch/replay and requests re-arm before the cap. One-shot mode uses Bash
`run_in_background`. Never add separate tick or Telegram Monitor loops.

| Monitor | Cadence | What it is |
|---|---|---|
| tick | 180 s, wakes on change | **Runs inside the step-10 waiter, not here** — the only unconditional check of the five, so its absence is the one that goes structurally unnoticed; the waiter's heartbeat (`<inbox>.wait`) is how you see it is live. The waiter passes its args to `tick.sh`: `--doc "<this file>" --token <your token> --workers "<bucket dir>/<leg1>.md <bucket dir>/<leg2>.md"` (or comma-separated — `--workers` accepts space- **and** comma-separated docs, both spellings produce identical output; use absolute paths, because a bare worker doc name resolves against the handover ROOT, not your bucket, and reads `NOTFOUND`) — one batched line: heartbeat, worker locks, worker processes, armed jobs, suite locks, open PRs, usage. Per-worker lock status is one of **`FRESH`** (held, heartbeat current), **`STALE`** (held, heartbeat aged), **`WRAPPED`** (lock released and the worker's last status bullet says `WRAPPED` — the normal end of a worker, nothing to reclaim), **`NOLIVE`** (no lock, no marker bullet, and older than `TICK_NOLIVE_MIN` minutes (default 10) — the worker never went LIVE; `ListAgents`, then `SendMessage` it the `queue-lock.sh acquire <its doc>` command, your chief's session name and its token), **`FORKED`** (its session transcript ends in a `continued-in` record — forked or backgrounded, likely without its preface; message it the same way, or relaunch), **`FREE`** (the literal token `tick.sh` emits when the lock is gone while the worker has *not* wrapped — a lost lock, reclaim it; its own comments call this state "MISSING" as a concept, but `FREE` is what actually appears in `workers=`), **`UNVERIFIED`** (a lock *named* for the worker doc exists but records a path that does not resolve here, so `queue-lock.sh` can neither attribute it nor rule it out — **not** free: find its owner before anything else, never reclaim on it), or **`NOTFOUND`** (the worker doc did not resolve — a warning about a typo'd/nonexistent path, *not* a dead lock; never mistake it for a released lock). The line also ends `workerset=<ok\|STALE:unarmed=…;unlisted=…\|unknown\|skip>` — see ACTION ZERO step 10: `STALE` means re-start the waiter, not worker trouble. It then ends `board=<ok\|STALE:<age>\|MISSING\|skip>` — whether `chief-board.html` still matches the state; anything but `ok` means re-run ACTION ZERO step 12. Next comes `tracker=<ok\|STALE:<age>\|MISSING\|skip>` — whether `roadmap-tracker.html` still matches the Jira mirror and the plan files (`skip` with no `tracker:` line or `tracker: none`); `STALE`/`MISSING` means refresh and re-render the tracker (step 12). Then `vault=<ok\|STALL:<age>,<n>\|PUSH-LAG:<age>\|skip\|unknown>` — the notes vault's commit health: `STALL` = the vault's auto-commit is stuck (the waiter wakes you; reproduce with `git -C <vault> hook run pre-commit`, usually a gitleaks false positive in a staged file), `PUSH-LAG` = commits unpushed past `TICK_VAULT_PUSHLAG_MIN`. The line also carries `orphans-wip=<0\|n:KEY,KEY\|n\|?\|skip>` — In Progress / In Review tickets with no worker and no open PR (keys named up to 5, a bare count above that, `?` when the open-PR read failed): a non-zero value wakes the waiter; run `next-dispatchable.sh --workers-from <fleet manifest>` (its RESUME rows come first and pass the file-collision check; the bare `--resume-only` read the tick uses knows no manifest and skips collisions) and dispatch each as a RESUME worker, or park it. A trailing `slotage=<worker>:<range>:<n>suites:<age>m[,…]` (just before `tmp=`, absent unless a live holder kept a shared suite slot past `HIMMEL_SUITE_SLOT_CAP`, default 1200 s) names a starving suite holder; it never wakes the waiter — rule it as you would a worker's own report. A trailing `tmp=<pct>` (just before `spare=`) is how full `/tmp` is, from a read-only `df`; `tmp=<pct>!` at 80 % or more (`TICK_TMP_WARN`). It never wakes the waiter and the tick never reaps: when it shows `!`, run `tmp-reap.sh` or clear stale suite dirs yourself before doctor C48 flags it |
| usage | 300 s | poll `usage-preflight.sh`, emit only when the state word changes (headroom → park → weekly-ceiling) |
| CI | 600 s | poll `gh run list -R <owner/repo> --limit 20 --json databaseId,status`, emit only newly-completed runs; a red main run is triaged by `chief-sections/main-red.md` before any cause is named |
| notes repo | 300 s | the notes vault is already covered by the tick's `vault=` field (no loop to arm); only a *second* repo for handover state needs this: emit only on STALL (dirty files older than the commit cadence) or PUSH-LAG |
| telegram | 1 s poll, event-driven | **Runs inside the step-10 waiter.** Operator messages sent from Telegram as `/chief <your session name> <text>`, the inbox being `<inbox>`. The waiter drains it each second with `inbox-follow.sh --once` and wakes you with `WAKE telegram` plus the line(s). The persisted read cursor (`<inbox>.cursor`, a byte offset) means a line appended while no waiter ran is delivered on the next start, and delivered lines are not replayed (at-least-once: a waiter killed mid-emit can repeat one line). The file must exist before the bridge will write to it (step 11). See step 11 for the authority these lines carry and how to reply. A Stop hook stops the turn once when a Telegram line got no `reply` (`stop-chief-telegram-reply.sh`) |

The three polling monitors are plain Bash loops over already-versioned inputs;
write them in the session scratchpad, not in the repo. The context-fill probe
(`scripts/context-fill.sh --percent`) **fails inside a Monitor** — run it in an
ordinary Bash call.

**Handover budget.** `<kit>/chief-budget.sh --title <your session name>` prints
`budget turns=<n> cache_read=<M>M [fill=<n>%] verdict=OK|HANDOVER` (exit 3 on HANDOVER,
2 when the transcript is unreadable). Hand over at `HANDOVER`: 400 turns or 120M
cumulative cache-read (`CHIEF_TURN_BUDGET`, `CHIEF_CACHE_READ_BUDGET_M`), or a context
fill of 45 % (`CHIEF_FILL_HANDOVER_PCT`; read from `context-fill.sh --percent`, so a
stale, unknown or estimated fill adds no `fill=` and trips nothing; the `~NN% (est)` of
`context-fill.sh` exit 5 is deliberately not counted: it is derived from one transcript turn
over an assumed window, so it can read high after a cache-heavy turn and would fire a handover
wake on a number nobody measured, and an OK without `fill=` leaves the repeat marker alone), the same duty as the
90k input trigger. The waiter reads it first in every tick pass, before any other wake
check (with `--doc`, also with `--workers-from`), and raises `WAKE handover-budget` ahead
of any other wake; the TICK line's `fill=` field shows the budget's measured fill. While the verdict stays `HANDOVER` it
repeats as `WAKE handover-budget repeat ...` every `CHIEF_WAIT_BUDGET_REPEAT_MIN` minutes
(default 30), so a wake absorbed mid-turn is not lost. When the doc's title resolves to no
transcript the waiter says so once on stderr. Run it by hand in an ordinary Bash call.

**Worker cost budget.** `<kit>/worker-budget.sh [--title <worker name>]` prints
`worker-budget calls=<n> cost-eq=<k>k soft=<k>k hard=<k>k verdict=OK|SOFT|HARD` from the
worker's own transcript, with the `cost-eq` of the PR body's `worker-burn:` line (exit 0 OK,
4 SOFT, 3 HARD, 2 unmeasurable, which never prints `verdict=OK`). The defaults are
`WORKER_COST_SOFT_K=2000` and `WORKER_COST_HARD_K=4700` (operator decision 470, "new
price, 2000/4700"): the earlier flat-price 3000 and 7000 scaled by the 0.678 per-model to
flat price ratio of the whole worker ledger. That ratio is an aggregate approximation: one
worker's model mix can still cross a limit it did not before (60M Haiku cache reads cost
6000k at both prices). On that ledger (n=3294, 2026-11-03) today's rows hit 926 soft and 114
hard; these limits hit 957 and 118. They are not percentiles of the new prices. A worker at `SOFT` sends the
chief a `FINDING` quoting the line; at `HARD` it `WRAP`s with a resume brief. On the chief
side, `tick.sh --burn` suffixes a worker's `burn=` token with `!SOFT` or `!HARD`
(`burn=N77:32.3k/100.0k!SOFT`); a plain tick is unchanged. Treat `!HARD` like any wrap
request: ask the worker to hand off.

**Stuck PRs.** The tick's `prs=` field does not say why a PR is stuck. When a worker
waits on CI that never starts (a CONFLICTING PR gets no pull_request CI) or a PR
sits for hours, run `<kit>/pr-stall.sh --manifest <fleet manifest>` by hand: one
`STALL <pr> <class> <worker> <detail>` line per stuck PR (conflict, no-ci, ci-slow,
idle). Add `--notify` to send the owning worker the action once per (pr, class,
head). The tick also carries `stall=<pr>:<class>,...` (absent when nothing is
stuck; the probe result, a failure included, is cached `TICK_STALL_TTL_MIN`
minutes, default 5; a failed probe reads the last cached value, else `stall=?`),
and the waiter wakes once per new `conflict` or `no-ci` token and keeps its saved
set on `?`: run the command above for the detail. `ci-slow` and `idle` show on
the tick line but never wake.

**Stuck tickets.** The tick's `orphans-wip=` field counts In Progress / In Review
tickets nobody holds. To see every stuck In Progress / In Review / IN CI ticket with
its age, run `<kit>/stuck-scan.sh [--version vX]` by hand: `STUCK <key> <status> <age>`
for work no live worker or open PR holds, `BLOCKED-BY <key> <ref>` while the blocker named
by the ticket's latest `DISPOSITION` comment is still open (it prints `STUCK` again once
that PR merges or closes). Give each one a disposition:
`<kit>/stuck-scan.sh dispose <KEY> RESUME <worker> | BLOCKED-BY <ref> | OPERATOR <ask> | PARKED <reason>`.
`next-dispatchable.sh` lists a RESUME row that shares a file with a worker, an open PR or another
listed row and prints `# overlap <key> <file> with <holder>` beside it: a shared file is information, never a hold.
The tick also re-reads the Live-state `pool-disposition:` lines: `pool-stale=<n>:<KEY>,...`
lists the ones whose named blocker is now Done or merged (`?` = an unreadable target, never
stale) and `WAKE pool-stale` fires once per newly stale key; `residual-unversioned=<n>:<KEY>,...`
counts open residuals of an open focus-version ticket that carry no fixVersion and whose
latest `[release-ruling ...]` comment is not a `BACKLOG` ruling (or a `MOVE` to the backlog) of
that same ticket: a To Do ticket of priority below High that the release manager ruled into the
backlog is placed there, not unversioned. A ticket in progress, or of priority High or above, stays
counted whatever its last ruling says, because work or urgency came after it. The comment is only a
mirror copy of the ruling; the release ledger is the record.
`residual-unversioned` hides at `0` or `skip`; `pool-stale` hides only at `skip` (no doc, or a
failed read), so `pool-stale=0` on the tick line is the all-clear that lets the waiter wake again for
a key that goes stale a second time. Both read only the Jira mirror plus one batched `gh pr list`.

**Label what the operator asks for.** A ticket you file because the operator
asked for it gets the Jira label `operator-directed`, and its Results bullet reads
`OPERATOR: <ask>. Filed HIMMEL-n`. The roadmap tracker builds the
operator-directed bundle from that label and that bullet.

**Label your own misses.** A ticket you file about a miss of your own (a missed wake, a
missed relay, a missed GO, work nobody owned) is filed with
`bash scripts/handover/chief-kit/file-chief-miss.sh --kind wake|relay|go|unowned <jira create args>`,
which adds the label `chief-miss` and records the kind on the ticket. From a chief session
(`HIMMEL_CONSOLE=1`) a `jira create --type Bug` without that label is refused unless it
carries `--not-chief-miss`; the operator counts your misses with the label.

**CI guardrail.** To see whether the fleet is at a real GitHub Actions limit, run
`<kit>/ci-guardrail.sh` by hand. Operator decision 850 (11-08): 500 concurrent jobs is
the only real limit, so only one metric can read OVER. It prints `ciguard=ok`,
`ciguard=OVER:<metric>[,<metric>]` or `ciguard=unknown`, then one
`ALERT <metric>=<count>><line> (<where>)` line per new crossing: `concurrent-jobs`
(500 or more jobs running + queued now; the printed line is 499, the highest value still
ok). Then one `INFO <metric>=<count> (<where>)` line per information row: `gh-refusal`
(runs that ended `startup_failure` in the last 2 h), `runs-h` (our old 150 per hour
reference), `runs-day` (1500), `cancels-10m` (30), `reruns-h` (10), and `branch-day` (10 CI
runs on one non-main branch). Those never read OVER, never print an ALERT and never hold
anything: the run counts are our own old lines, and `startup_failure` also covers our own
broken workflow definitions (ten Main Red Fix Dispatch runs on 11-09), so it is not proof
that GitHub refused. A metric alerts once and re-arms on the first read at or below its
line; `unknown` (low REST budget, a failed fetch) changes nothing. `concurrent-jobs` counts
queued jobs by status and is a lower bound: it covers the jobs of runs still open plus any
queued job the report can see. `--runs FILE --jobs FILE --now ISO` replays a saved runs
and jobs list.

The tick runs it once per tick and carries `ciguard=ok|OVER:<metric>[,<metric>]|unknown` on
the TICK line, with one `ACTION ci-guardrail <metric>=<count>><line> (<where>)` line per new
crossing. The next tick of the same crossing prints `ciguard=OVER:…` and no ACTION. Under
decision 850, while `ciguard=OVER:concurrent-jobs` shows (500 or more jobs running + queued,
where GitHub itself queues the rest), hold new dispatches until the count drops below 500
and find the burst; the ACTION line fires once, the status line is what keeps the hold.
It never holds a dispatch or a rerun on a run count,
however large, or on `startup_failure` runs; an old reading that a run count was OVER is
not a reason to wait. The waiter's wake key does not carry `ciguard`.

**Version mismatch.** Each tick runs `<kit>/version-status-audit.sh` once (owners = the tick's
live workers, 30 s bound) and carries `vmismatch=<n|?>` on the TICK line: `n` is the count of RESET rows
(a started ticket in a later version than the active one, a released ticket not Done, a started
ticket with no version, no worker or open PR holding it), `0` is clean, `?` is no count, an
UNKNOWN row (a gh read failed) or a zero count from a scan that skipped files, and the field is absent when this machine has no Jira mirror.
The waiter wakes while `vmismatch` is positive and on any change of the count (not on `0` or `?`).
On a wake, run the audit by hand and reset each RESET row to To Do with a reason comment.

**24-hour trust run samplers.** During the 24-hour trust run the chief runs four read-only samplers
from `<kit>/`; none writes Jira, a status, a version, a launch, a ledger or a doc, each prints JSON
lines on stdout, and a source it cannot read prints `UNKNOWN <what>` and exits 3 (never an empty list):
`trust-owner-sample.sh` prints one row per started ticket with its owner kind (worker, t3, cloud, peer,
chief-go or UNOWNED) and the mirror age; `trust-slot-sample.sh [--since ISO]` prints one row per sample
with cap, live, free, the listed tickets and which of them started, were refused or stayed silent;
`trust-refusal-sample.sh [--since ISO]` prints one row per refusal (launch, merge or command) with its
reason tag and a verdict of real, false or unsorted, a refusal seen in two sources counted once;
`trust-reach-sample.sh [--since ISO]` prints one row per item that reached the operator with its class
(a kind with no class is UNCLASSIFIED) and the operator's own messages by time only.
