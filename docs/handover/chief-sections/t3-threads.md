# Chief section — Chief threads in T3 Code

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when the chief or a worker runs in a T3 thread. Moved verbatim from the runbook; links rewritten for this directory.

## Chief threads in T3 Code

T3 Code closes a thread's claude process 120 s after its last turn ended,
unless the thread has background work running (a background Bash or Monitor, a
scheduled wakeup, a running subagent). That hold lasts at most 4 hours; a new
turn resets it. **Settling a thread closes its process at once**, and T3 settles
its subagent children too.

- **Never settle or organize a chief-role thread.** A chief-role thread is one
  whose title ends in `-chief` or `-console`, plus the titles in
  `HIMMEL_T3_CHIEF_TITLES` (newline-separated; default `Manage T3 Code Sync`).
  This binds the operator's own T3 UI as well. A released or settled thread is
  not lost: it is woken from outside (below).
- **A relay is launched on demand and runs no keepalive.** When you need one, or the
  last one has gone silent, run `bash scripts/t3/relay-launch.sh`: it refuses a second
  live relay and prints the launch block (provider `claudeAgent_t3-relay`, model, title,
  brief) that you send through the guarded `mcp__t3-code__` launch tool. The relay
  holds no background task, so T3 closes it 120 s after its last turn and you
  launch a fresh one. [`docs/internals/t3-relay.md`](../../internals/t3-relay.md).
- **A chief wakes a released thread** with
  `bash scripts/t3/t3-send.sh <title|threadId> <msg-file>` (`-` reads stdin). It
  starts a turn with full context, queued if the thread is busy, and unsettles
  the thread. A title must match one thread exactly: several matches (rc 3) are
  listed and nothing is sent; none is rc 4. To a thread that is still working,
  send with `t3_thread_send` and `mode: "steer"` instead: it is read at once
  ([rules](../../internals/t3-tool-call-rules.md#messages-to-a-working-thread)).
- **A chief-role thread never opens its own PR.** T3 links any PR a thread
  creates, even a plain `gh pr create`, and settles that thread when the PR
  merges. Hand the PR open to a worker child thread, or unlink it right after
  create. Unlink a PR after it merges too: T3 re-settles a thread that holds a
  merged linked PR every time it goes idle.
- **A check finds settled chief-role threads.**
  `bash scripts/t3/chief-threads-check.sh` prints
  `SETTLED <id> <title> <settledAt>` for each and exits 1 when there is any.
  It skips imported sessions (ids starting `import:`) and threads settled more
  than `T3_CHIEF_CHECK_WINDOW_HOURS` (default 24) ago. With `--wake` it sends a
  wake message through `t3-send.sh` only to threads whose title is in
  `HIMMEL_T3_CHIEF_TITLES`; a thread that matches only the `-chief` or
  `-console` suffix is reported, marked `(report only: not in
  HIMMEL_T3_CHIEF_TITLES)`, and never woken.
  It also prints `LINKED-PR <id> <title> linked=<n> open=<m>` for an unsettled
  chief-role thread holding any linked PR, open or merged (report only, never
  woken).
  Run it by hand or from a chief duty.

### Pick the instance by the work

The `design` and `creative` instances of each harness (`claudeAgent_design`, `codex_design`,
`codex_creative`, `antigravity_design`, `antigravity_creative`) are for UI, visuals and media.
A Minerva spec or plan goes to `claudeAgent_worker-docs`, `antigravity_worker` or plain
`codex`; `claudeAgent_worker-impl` is for builds and lacks the `lean-skills` planning skills
on the native lane. `bash scripts/t3/provider-instances.sh` puts each profile's purpose in the instance's display name, and
[`profiles-catalog.md`](../../profiles-catalog.md) lists them all.

`guard-t3-route.sh` enforces this for Claude launches: `claude_instances` in
`scripts/lanes/routing-table.json` lists the instances each `ROUTE:` kind may run on. A launch of
one of those kinds names its instance; the bare or unnamed `claudeAgent` is refused, and a `REASON:`
line does not lift that. Another named profile off the list passes with a `REASON:` line.

A UI thread is woken for compaction at its harness's ordinary limit: 400000 on Claude
(`claude_standard`), 258400 on Codex and 500000 on Antigravity. There is no separate `design` role.

### A T3 worker's context wake: compact in place, or hand over

Compaction in place is the default (decision 1804) where an enforceable path
exists: today the Codex harness on the OR-A instance. For other drivers, hand
over until the follow-up "T3 conditional send and instructed compaction"
lands; never send `/compact` by hand.

Two wakes reach you. The legacy `WAKE t3-ctx <ticket> <threadId> pth=<id> ...`
line (and the relayed `T3-CTX` row) says a worker is over its context limit.
The advisor line `WAKE t3-ctx <ticket|-> <threadId> pth=<id> k=<n> action=...`
(`scripts/t3/compact-thread.sh`, run by the waiter every tick after the legacy
step) only wakes; it never posts. Each advisor line wakes once per generation,
and both wakes may repeat each other. Handle them in this order:

1. `action=handover reason=third-compaction`: hand over, over or under the
   limit, on the OR-A instance too. Use the hand-over steps below.
2. `action=unmeasured`: the worker has run but no context is recorded. For Grok
   Build, relaunch from the worker doc. For another driver, read the thread and
   hand over if it is long.
3. After OR-A is applied, a legacy `WAKE t3-ctx` line without `action=` whose
   `role=` is `codex_worker`, or a relayed `T3-CTX` row whose fifth field is
   `codex_worker`: take the thread id and pth from the line (fourth token and
   `pth=`) or the row (second and third tab fields), then run

       bash scripts/t3/compact-thread.sh --doc <this chief's doc> [--manifest <the fleet file this chief's waiter reads>] --disposition --thread <id> --pth <pth> --instance <the ruled OR-A instance>

   Take no action only when the output is exactly one line
   `DISPOSITION <id> no-action` and the exit code is 0; the harness compacts at
   its next call. Anything else means hand over: `handover`, any other output,
   a non-zero exit including 10 (the switch is on) and a timeout. A thread on
   plain `codex` under option 1 gets `reason=instance` and is handed over as
   today.
4. A legacy line or relayed row for any other thread: hand over.

To hand over, first check the host. For an Antigravity worker, prepare the
artifact on Linux with Python's `os.memfd_create` and `/proc/self/fd`
available. Then ask the worker to commit its
work, leave the worktree clean, and write `CHECKPOINT <40-hex-HEAD> pushed`
or `CHECKPOINT <40-hex-HEAD> clean` on its own line in the worker handover
doc. Send the request with `scripts/t3/t3-send.sh` or
`mcp__t3-code__t3_thread_send`. That costs one large-context turn. Ask the
worker to append the line for this request and pause work until you have used
the artifact.

Wait one interval of at most 300 seconds. Confirm the worker added a checkpoint
line in response to that request, then run
`bash scripts/t3/prepare-t3-resume.sh --doc <chief-doc> --thread <threadId>`.
For Antigravity, add `--t3-items <json>` with the complete activity view from
`t3_thread_read`. The artifact records the export's SHA-256 and byte count.
Verification refuses publication if those bytes change during preparation.
Add `--upto <row> --chiefs <csv>` when preparing a pack.
Use the artifact path printed on the `RESUME` line after verification.
The script exits 12 if it cannot confirm the recorded Git worktree root, a clean
tree, a checkpoint for the current HEAD, and a stable worker generation.
The shared `<handover-root>/.context-defaults-off` switch mutes both wakes,
makes `compact-thread.sh` exit 10 and makes `prepare-t3-resume.sh` exit 10.

### A worker in a T3 thread reaches the chief: no relay thread

A worker in a T3 thread reaches the chief through the channel every non-native worker
already uses: marker bullets written with `append-results.sh` into a handover doc listed
in the chief's fleet manifest. The waiter wakes the chief on READY, BLOCKED, FINDING and
request bullets (`WAKE worker-ready`, `worker-blocked`, `worker-finding`,
`worker-request`). **No relay thread or relay session is needed**: the hand-briefed
"T3 relay (light)" threads are not part of this path.

- **Turning it on is one field, off by default.** The operator lists base instance ids
  in `~/.himmel/config.json`, beside `.t3.instance_allowlist`:
  `{"t3": {"relay_instances": ["claudeAgent_worker-impl", "antigravity"]}}`. Run
  `himmel-update` (it runs `provider-instances.sh --apply`) and T3 offers a
  "<name> + chief relay" copy of each listed instance
  ([`t3-provider-instances.md`](../../internals/t3-provider-instances.md)). Starting a thread
  on that copy is the one click. With the field absent or `[]` nothing is generated, the
  binder exits before any T3 call, and nothing is bound. Turning the field off stops new
  binds only: a bound thread stays until `relay-bind.sh unbind` or it ages out.
- **Path A, a thread you launch for a ticket: prepare, launch, attach.**
  1. `bash scripts/t3/relay-bind.sh prepare --manifest <chief>.fleet.json --ticket <KEY-n>
     --label N<k> --slug <slug> --writes <file>...` writes the thread's doc beside the
     manifest (`<KEY>-N<k>-t3-<slug>-<date>.md`), adds its `t3` lane row, and prints the
     command block for the brief.
  2. Launch the thread on its `_relay` instance through the guarded `mcp__t3-code__`
     launch tool (the chief session must have it), with the brief and that command
     block as its first message. Never use Bash `t3 thread start`.
  3. `bash scripts/t3/relay-bind.sh attach --manifest <m> --doc <doc> --thread <threadId>`
     records the threadId the launch returned.
  The row then wakes like any worker's: `WAKE worker-ready <label> pr=<n> head=<head>`,
  `worker-blocked`, `worker-finding`, `worker-request`.
- **Path B, a thread the operator opens on a "+ chief relay" instance.** The waiter runs
  `relay-bind.sh scan` once per `CHIEF_WAIT_T3_RELAY_SEC` (default 120) and binds an idle
  thread: it writes a `T3ASK-<id>-<date>.md` doc, adds an `ask` row and sends the thread
  the doc path. A bound thread is for asks; ticket work goes through path A. `BOUND` and
  `UNBOUND` join the housekeeping digest as kind `t3-relay`. These wake once as
  `WAKE t3-relay <kind> <threadId|list|stem>`: `ask-thread-pr` (an ask thread now has a
  linked PR), `bind-gave-up`, `bind-refused`, `owner-taken`, and `list-failed` (three
  `t3 thread list` failures in a row).
- **A READY wake does not depend on the relay.** A T3 worker opens its PR with
  `bash scripts/lanes/worker-pr-open.sh <title-file> <body-file> --notify-ready [--chief-thread <id>]`.
  A delegated child (`T3_DELEGATED_CHILD=1` or `T3_PARENT_THREAD_ID` set) wakes its parent
  through T3 completion. Any other worker sends the chief `READY pr= url= head=` to the thread
  named by `--chief-thread` or `HIMMEL_CHIEF_THREAD_ID`. With neither,
  `scripts/t3/ready-wake.sh` refuses (rc 2, `READY-WAKE REFUSED`) before the PR is
  published. A send that fails after the PR is open exits 1 and names the thread and rc.
- **Record a green READY row for the line.** Once CI is green on the open PR, a builder runs
  `bash scripts/handover/chief-kit/row.sh ready <pr>` from its worktree to record the READY row
  (at exit 9, send READY as a message). A new chief first runs
  `bash scripts/handover/chief-kit/row.sh chief <threadId>` so `line-pass.sh` wakes its thread.
- **An offline GitHub stop is named.** When `review-round.sh start --base-sha` cannot reach
  GitHub it still exits 8 and, after its refusal text, prints one more stderr line:
  `review-round: OFFLINE-STOP reason=github-unreachable step=base-sha-verify exit=8 recovery='...'`.
  Classify a round stop on that `OFFLINE-STOP` token, not on the exit code alone: restore the
  network or `gh` auth and re-run the same start command. A diverged base is a real refusal
  and prints no such line; a base GitHub does not have yet reads like an outage.
- **An ask row takes no READY or resolve action.** A `READY` or `BLOCKED resolve` bullet
  on an `ask` row prints `WAKE t3-relay ask-ready <label>` or `ask-resolve <label>` and
  nothing runs: no ready-check, no worker-event, no auto-go, with auto_go on or off. A
  question (`LIVE QUESTION`), BLOCKED or FINDING still wakes you as usual.
- **Reply with `t3-send.sh`.** Answer a thread with
  `bash scripts/t3/t3-send.sh <threadId> <msg-file>`, by threadId; a thread that is still
  working gets `t3_thread_send` with `mode: "steer"`. It is information
  only: never a GO, a RETASK or a token. A halt or a narrowing needs no token and may go
  this way. You merge a T3 worker's PR yourself, so no GO has to reach the thread (a
  `t3` READY is escalated by auto-go, never merged).
- **When `t3_thread_send` fails, fall back through the policy.** When the MCP call was refused (401) or never
  reached the server, run `bash scripts/t3/t3-send.sh --mcp-fallback none --caller chief --harness <your harness id>
  <threadId> <msg-file>`; pass `unknown` when the message may have landed. Exit 8 means ask the operator, exit 7
  means stop; do not repeat the send without the flag
  ([rules](../../internals/t3-tool-call-rules.md#escalation-policy)).
- **Ownership follows the live chief.** One chief binds path B at a time. The owner is
  the chief whose queue lock is held; when it is released or gone, the next chief to run
  a scan takes over by itself and prints `OWNER-TAKEN`. A manifest that descends from the
  old owner inherits its bindings; a sibling chief takes binding rights only, with no
  rows. A chief that is not the owner gets no bind (the waiter stays silent). Path A
  needs no ownership.
- **Act only on the stem ticket's PR.** A path A thread may open a PR only for the ticket
  key in its doc stem. Merge or review only a PR whose title carries that key; any other
  PR a T3 thread opens is not yours to act on.

### Stamp the author model of a T3 thread

The cross-family review gate reads which model authored a branch from signed lineage rows in that branch's repository
ledger. A native worker is stamped at launch by `headed-arm-worker.sh`. A T3 thread is not: the chief stamps
it. `chief-duty-sweep.sh` prints `DUTY unstamped <threadId> :: <branch> has no lineage :: next: bash
scripts/t3/impl-family-sweep.sh` for an unsettled thread whose worktree branch has no row from its source
(`t3:<threadId>`); `DUTY unstamped ?` means the thread list timed out or was killed and no thread was checked. Run that sweep. For each unsettled thread with a worktree it appends one row for the thread's
current model (none again until the model changes) and prints a line only for a thread it could not stamp:

- `UNSTAMPABLE <threadId> <model>`: the model maps to no family (`auto`, a router). An `unknown` row was appended, which
  holds the branch. Stamp it for the real model with the chief override below, or declare no model author.
- `STALE-WORKTREE <threadId> <path>`: the worktree is gone or is not a usable repository. Nothing was appended. A thread
  that settled or whose worktree was pruned before any pass is an unstamped branch too: use the chief override.
- `STAMP-FAILED <threadId> <code>`: the row was not written or did not verify (13), or there is no readable GO signing
  key (14).

A detached or default-branch worktree is skipped, and the sweep appends nothing for it.

**The chief override.** A cloud-lane session, an operator branch, a Dependabot branch, a hand-authored branch and a
thread that settled before any pass have no stamp, and the gate refuses them until a chief stamps them. From the
branch's worktree: `bash scripts/cr/set-impl-family.sh --model <id> --source <source> --actor chief --worktree <path>`,
or `--author none --source <source> --actor chief --worktree <path>` for a branch no model wrote. For a T3 thread the
source is `t3:<threadId>`; the sweep never overrides a source whose newest row has actor `chief`. The writer appends
nothing when the newest row for the source already holds the same model, whoever wrote it: to take over a sweep row
that names the model you want, retire it first with `--void <source> --model <id> --actor chief --worktree <path>`, then
stamp.

**After a GO-key rotation** every earlier row stops verifying and the branch is held. A re-stamp does not clear that:
each old row stays active and unverified until a signed void retires it. For each open branch, and each source and model
its old rows name, void first, then stamp: `bash scripts/cr/set-impl-family.sh --void <source> --model <id> --actor chief
--worktree <path>`, then the stamp. A void appended after the new stamp retires the new row too. Re-apply a chief
override with its `--actor chief` stamp before the sweep runs on that thread, or the sweep, which no longer sees the old
chief row, replaces it with a sweep row; threads with no override take the sweep. The sweep stamps only a thread's
current model, so for a thread that ran another model earlier, stamp every model its old rows name with `--actor chief`
(void first, as above) before the sweep: a branch's authors are all its verified rows, not only the newest. Such a
thread is chief-owned from then on, so the sweep skips it: stamp each later model change yourself with `--actor chief`.
This is a same-uid
ceiling: the key and the ledger are readable by the account that runs the chief, so the signature stops a stray edit,
not a hostile one.

### Every chief runs operations on a cheap model

This holds for every chief, on any harness and any model: a Claude Code session, a Codex or Gemini thread in
T3 Code, or a chief of one provider's lane. A chief starts workers and helpers, runs the gates and merges
through them. Its job is operations, not judgement, so it runs on a cheap model at the minimum bar for the
chief role (the routing table and main-chief launch profile migrate separately while this operating contract
applies). Critics, signing, judging and hold review go to helper threads, each on the model its role maps
to, with critics and judges from another model family than the author. A chief sends up only what is the
operator's alone, and owns the delegation of its own workers and helpers. To launch a chief as a T3 thread,
use [`t3-lane-chief-brief-template.md`](../t3-lane-chief-brief-template.md), name the `model` explicitly (and
`instanceId` on `t3_thread_launch`), and when agent-launched pick a title not ending in `-chief` or `-console`
(those suffixes are reserved for operator-created threads in the T3 UI). The coordinator below is a different
role: it only routes.

### A T3 coordinator runs as fresh short sessions

A coordinator is a T3 thread that routes events and status for a chief. It keeps its state in a
file and runs as short fresh sessions. A long thread woken on a timer resends its whole context on every wake
and compacts in place. The tool forms are in
[`t3-tool-call-rules.md`](../../internals/t3-tool-call-rules.md#coordinator-schedules-and-wakes).

- **One address, one state file, one writer.** A coordinator has one current T3 address and one short Markdown
  state file in the state bucket. The file holds owners and routing, ticket and child handles, pending actions
  with their action keys, the consumed event ids, the last completed sweep and the current **owner
  generation**. Only the coordinator thread writes it. The one exception is the chief, which assigns the
  generation between owners.
- **Every turn reads, acts once, checkpoints and ends.** A turn reads the file before it acts. A missing or
  unreadable file, or a brief whose generation is retired, stale or missing, sends the supervising chief a
  blocker and ends before acting or writing. A brief whose event id is already among the consumed ids ends
  without acting: it is a duplicate delivery. Otherwise the turn does one bounded unit: one event and at most
  four lookups, with one latest item per lookup and at most 3,000 characters per item. A scheduled run's one
  activity sweep takes one of those four slots. Use metadata projections; larger or unbounded reads go to the
  work's owner. The checkpoint replaces the file atomically:
  write a temp file in the same directory, then rename it over the state file.
- **Pending actions.** Before an external action, checkpoint a pending action key derived from the event and
  the target. Record the resulting handle once the action is confirmed. Where a T3 operation takes a
  `clientRequestId`, derive it from that key; T3 deduplicates only within one caller scope, and a fresh
  session can change the scope. Before retrying an uncertain outcome, reconcile it against the identifiable
  target. An outcome that cannot be resolved keeps its key and goes to the chief as a blocker.
- **Wakes are fresh.** A schedule uses `freshSession: true`; the thread-tools guard refuses a bound interval
  without it (rule `non-fresh-bound-interval`). Prefer an event wherever one exists. Peers and the owners of
  delegated workers relay a terminal result or status change with `t3_thread_send`, `mode: "queue"` and
  `freshContext: true`. The brief starts with a stable event id, then gives the absolute state-file path and
  the current generation. Operator and recovery requests reach the coordinator the same way, through you.
  `queue` is right only here, where each event is meant to start a new turn with a fresh context; any other
  message to a working thread carries `mode: "steer"`.
  The full-context `scripts/t3/t3-send.sh` wake above is for the other chief roles.
- **The chief owns delegation.** The coordinator creates no T3 delegate or PR watch and carries no background
  work across turns. You own any durable T3 delegation and its automatic completion notice. You relay the
  result to the coordinator as a queued fresh send, with the child task id as the event id. Automatic parent
  notifications then land on your address, never the coordinator's.
- **Hand off by context, never compact.** At a work boundary the handoff trigger is 100,000 resident input
  tokens, or the lane's documented pre-compaction threshold if that is lower. Read it with
  `bash scripts/context-fill.sh --warn-at <threshold>`. At the trigger, checkpoint, verify the checkpoint, and
  queue a fresh continuation on the same address carrying the state-file path, the generation and the pending
  handle; then end. A T3 Claude session with no HUD snapshot gets exit 4 and no fresh count: finish at most
  one bounded unit and end. Queue a continuation then only if the unit made progress or has a specific next
  action. After one continuation without progress on a handle, stop and report the blocker. If the
  continuation cannot be queued, send the chief a blocker with the pending handle and checkpoint path through
  the usual chief route, then end.
- **Cutover to a new address.** Pause the legacy schedule in T3 and stop routing to the old address. The
  current parent collects outstanding child returns or hands their delivery to an authorized owner. Queue one
  retirement turn on the old address with the current generation: in that turn the old writer checkpoints its
  work and marks its generation retired. Confirm the turn completed and the marker is written, then publish
  the new generation and address to the authorized senders and the schedule owner. A late turn on the old
  address carries the old generation, which was fixed at enqueue, and exits before acting. Reconcile the old
  address's T3 activity and its routed child results against the consumed ids. Replay only the missing ids at
  the new address. The first fresh run there reads the state back and confirms it owns the write.
- **Replay by id.** The checkpointed consumed-id list is the acknowledgement; queue acceptance alone is not.
  On a coordinator blocker, an ordinary relay or an explicit recovery request, compare the accepted inbound
  events in the coordinator's T3 activity with the consumed ids. Match each brief's event id to its delivery
  run id and status, including direct peer sends and runs that ended successfully without a consumed id. A
  missing id with no queued or running delivery is replayed once, with the same event id and the current
  generation. A second terminal delivery that is still unconsumed is a blocker. The coordinator may drop
  consumed ids only after you have reconciled them and no retry or cutover delivery is pending.

#### Event-only coordinator recovery

A coordinator with a fresh schedule finds a lost event itself. Each scheduled run makes one bounded sweep of its
own inbound activity and sends you the missing event ids (the sweep is in
[`t3-tool-call-rules.md`](../../internals/t3-tool-call-rules.md#coordinator-schedules-and-wakes)). A coordinator
with no fresh schedule (event-only) has no automatic recovery during a quiet period: an inbound event whose
wake ends before its checkpoint stays unconsumed until the next relay or your explicit recovery request runs
the replay comparison above.

#### Waking the launcher of a top-level T3 thread

For a ticket with its own worktree and pull request, use `t3_thread_launch` with `workspaceStrategy` and
`notifyOnCompletion: true`. For a critic, judge or lookup, use `delegate_task`.

The launch notice comes once, after the first run and its delegated work end. Later runs of the same thread
send no notice. A restart can lose the notice, and T3 stops waiting after 24 hours.
These were the results on T3 `0.1.18-nightly.20261223.6701` on 24 December 2026.

| Start | What the starter gets |
|---|---|
| `t3_thread_launch` with `notifyOnCompletion: true` | a notice: ended, with the link |
| `t3_thread_launch` without it | nothing (watched for 11 minutes) |
| `delegate_task` | a notice with the child's last answer |

- Set `notifyOnCompletion: true` on every top-level launch whose result you wait for. A relay needs no notice.
- Always read the report. The notice tells you how the first run ended, even on failure. Only the report
  tells you what the worker finished. End the brief and each later assignment with “Report to the launching
  thread with `t3_thread_send` and `mode: "steer"`. Never end silently.” Send that report even when
  `worker-pr-open.sh --notify-ready` has queued a line.
- On each wake, use `t3_thread_list` once to check the threads you launched that were still running.
  Read a thread only if it ended and you have no report.
- For a later assignment, keep an independent wake in place until the report arrives. If none is due,
  use `t3_thread_wait` for that run before ending your turn. If it ends in silence, read the thread.
  If the wait times out and no other wake is due, report the outstanding thread and run to the main
  chief as blocked so that someone still owns the check.
- Coordinators leave `notifyOnCompletion` off. The notice lacks the event id they need. Send a
  [queued fresh event](../../internals/t3-tool-call-rules.md#coordinator-schedules-and-wakes). The coordinator's capped
  `freshSession: true` sweep stays on for a lost one and takes the state from `t3_thread_list`. A threadless
  tracking row, such as a pending adoption row, counts for neither the empty-work test nor the thread checks.
- A message to a delegated child before its first report replaces that report:
  [`t3-tool-call-rules.md`](../../internals/t3-tool-call-rules.md#messages-to-a-working-thread).

Not shown: a launcher or a launched thread on a provider other than Claude.

#### A fresh start in the same thread

`t3_thread_send` to the own thread with `freshContext: true` ends the session's memory and keeps the thread. T3 waits
for the running turn to end, then a new session reads the message. Seen live on the same T3 version, 2026-12-24, with a
Claude chief that had one running child, in a thread of 11 items and in one of 221:

| Question | Seen |
|---|---|
| Does the new session know the old conversation? | no, only the message |
| Does a message sent behind it arrive? | yes, in the new session |
| Where does the running child's report go? | to the same thread, into the new session |
| Is the thread still the registered chief? | yes. The guard accepts the new session and refuses the old one |
| How long does the change take? | about half a second after the turn's end |

After a handover into a **new** thread the same child's report goes to the old thread, and the new one gets nothing.

- The register entry needs no new registration, and a second one for the same thread is refused. Its generation number
  and its handover file stay those of the first registration.
- This describes what T3 does. How a chief hands over is unchanged: [`handing-over.md`](handing-over.md).
- Not shown: other providers, several children at once, a T3 restart during the change.
