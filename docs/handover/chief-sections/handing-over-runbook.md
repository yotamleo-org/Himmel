# Chief section — Handing over

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when you hand over to a successor or start as one. Moved verbatim from the runbook; links rewritten for this directory.

## Handing over

Chiefs hand over at **400 turns or 120 M cumulative cache-read** (`chief-budget.sh`), whichever comes first. Context fill never forces a hand-over: a session compacts at its provider's own summary point.

```bash
/chief next --doc <this chief's own doc> --bucket <its bucket> --prefix <its prefix> --model <its model>
```

**Name your own document, bucket, prefix and model explicitly.** Without
`--doc`, `next` hands over from the highest-lettered doc it can find, which is the
wrong one as soon as another `new` has run or a successor already exists;
without `--bucket` and `--prefix` it re-resolves those from the environment
and writes the successor into the wrong bucket, or under the wrong key;
without `--model` it re-resolves the model from `CHIEF_MODEL` or the
built-in default instead of continuing on the model this chief itself runs
on. The rendered chief doc carries the exact command with all four already
filled in.

`next` writes the successor stub (letter bumped, pointed at this chief and
its HANDOFF) and the predecessor's `-HANDOFF.md` skeleton, and prints the
successor's launch line. The letter rolls past Z in bijective base-26 (Z →
AA → AB → … → ZZ, then refuses) instead of ever refusing at Z; pass `--date
<YYYY-MM-DD>` to pre-mint tomorrow's first chief (`A`) immediately, near
midnight, instead of waiting for the date to roll over. Fill in the HANDOFF
(head, what is in flight worker by worker with nonces and lock tokens, rulings made,
the held queue in launch order, what wrapped), then start the successor's T3
thread and hand your live workers over by name.

**Re-brief your live workers before you release**. Each
worker's brief names *you* as its chief, and a successor is a different session
on a different socket: the successor names itself to you during its ACTION ZERO,
you relay each worker to it from your own session, never by hand: `next` leaves every chief a `WAKE relay-on-live` unless it passed `--no-relay-on-live`; with no such wake, run `chief-kit/relay-batch.sh <this doc>
--successor <it>` once. Either run removes the marker, so the waiter never runs the batch a
second time. That run starts no model call. A session started today has no bus identity, so for a
native worker expect the `SENDMESSAGE` line below. If your own session is older and still has one,
a `BUS-RELAY <label> ok` does not reach a worker started today: write that worker the relay
yourself, in its T3 thread or, without one, with SendMessage. With a bus identity the run sends each native worker one himmel-bus relay record naming
the successor (the bus proves you sent it, so the record carries no token), and each claudex
worker its inbox relay plus the bus record its `bus adopt` needs. A native record that
fails, or a chief with no bus identity, prints a `SENDMESSAGE` line quoting the worker's
token for a worker in Live state: send it from your own session. A failed claudex
notice record prints only `BUS-RELAY-FAIL`: that worker already has its inbox relay. A
worker in the fleet manifest but missing from Live state prints `NOT-IN-LIVE-STATE` when
its record fails, when the chief has no bus identity, when it is a claudex worker, or
when its session does not resolve: relay it by hand if it is live. `SKIPPED`, `UNRESOLVED` and
`UNRESOLVED-LANE` lines sent nothing: each needs a relay by hand. So does a `FAILED-INBOX` line (its claudex inbox send
failed). `BUS-RELAY <label> ok` means the bus stored the record, not that the
worker saw it: delivery needs the worker's `HIMMEL_BUS_NAME` hooks, so the
successor's `WAKE succession partial` is the backstop for one that never quotes back. The worker
session's quote-back is the `SUCCESSION accepted` Results bullet in its own doc (the successor's
waiter tallies it); it sends a `SendMessage` only on a timeout or a decline. That run is the
relay: never re-run it (a retry resends the claudex inbox relays). Unless you pass
`--fresh <label>`, it never carries a fresh token, and a relay with none is
complete (the worker keeps its own): native and claudex workers are not rotated on a
bus succession, and `WAKE relay-on-live` passes no `--fresh`. A successor that wants fresh
tokens before any batch ran has the outgoing chief run `relay-batch.sh <this doc> --successor <it>`
once with one `--fresh <label>` per worker (that run removes the waiter's marker). A fresh token comes
only from `--fresh`, from a chain through `worker-token.sh rotate`, or from `worker-token.sh reissue`
(below); never make one by hand for a worker the record covers.
Each token the run quotes is the record's current one (`worker-token.sh current <doc>`), the
`## Live state` span only when the record has none; `UNRESOLVED <label> (token record
unreadable)` or `(no usable token)` sent nothing. `--fresh` rotates that worker's record at
the send, and a rotation already pending to the successor is offered again without the flag;
`FRESH-REFUSED <label> (<reason>)` relays the worker as with no `--fresh`. After it hands a
fresh token over, the run records the delivery (`worker-token.sh sent <doc> --to <successor>`); if that
record fails it prints `SENT-UNMARKED <label> (<reason>)`, the worker still has the token, and the
rotation stays pending until you run that `sent` line yourself. With a fresh
token, the `SENDMESSAGE` line and the claudex inbox
relay quote the current token and the fresh one, and a native worker owed a fresh token gets
that `SENDMESSAGE` rather than a bus record (a bus record is token-free). A claudex worker's
bus record is sent right after its inbox relay. `FRESH-UNUSED <label>` means no relayed
worker carries that label: relay it by hand. It prints `RELAYED <n> of <m>` last. The count
includes successful bus relays, `SENT-INBOX` deliveries and `SENDMESSAGE` lines. A `SENT-INBOX` worker changes
no chief by it and needs no relay: its document stays its channel, whoever reads it, so it counts as done. It acts
on no token either, so for it a fresh token marked as sent changes nothing. Send the
`SENDMESSAGE` relays first, then that line to the successor,
naming every worker still unrelayed (n alone does not say which). A batch that fails or
times out (`WAKE relay-on-live ... relay-failed rc=<n>`) prints its partial output and no
`RELAYED` line. On `relay-failed`, relay by hand every worker with no `BUS-RELAY <label> ok` or `SENT-INBOX` line,
then send `RELAYED <n> of <m>` yourself, n the delivered lines. When the batch lists idle T3 threads
that no manifest watches, its `RELAYED` line ends ` t3-waiting=<TICKET>@<threadId>[,…]`, a snapshot at the hand-over
(n and m never count threads); copy that suffix onto a hand-sent line. A `T3-WAITING-UNREAD rc=<n>` line is sent with `RELAYED` as it stands:
the successor's own wake covers the threads.
The quote-backs are the successor's to tally; you do not wait for them.

**Before any hand relay, run `worker-token.sh gen <doc>`.** With a rotation pending to the
successor, relay by SendMessage (never by inbox: a file-inbox worker acts on no token) quoting `current` and the pending token
(`worker-token.sh rotate <doc> --to <successor>` prints it again), never by bus record.
Take the current token from `worker-token.sh current <doc>`, never from the span (the
span only when `current` exits 1: no usable record).
Once you have sent that pending token, run `worker-token.sh sent <doc> --to <successor>`: until
you do, the rotation stays pending even after the worker's `SUCCESSION accepted` bullet names the successor.

**After a relay went wrong** (the worker's quote-back shows it holds a token the record does not
list, or a bullet already names the successor and `rotate --to <successor>` refuses), never make a
token by hand. If the worker holds the pending fresh token, run `worker-token.sh sent <doc> --to <successor>`.
Otherwise run `worker-token.sh reissue <doc>`: it records the next generation and prints its token
(run it again and it prints the same one). A worker adopts a fresh token only from a relay that quotes
the token it holds now (S1 in `worker-sections/succession.md`), so send direct messages that each quote
one held token and the reissued token as the fresh one. A relay you sent that the worker never answered
may not have been adopted, so you cannot tell which token it holds: send one message per token it
could hold, each generation `worker-token.sh tokens <doc>` lists and any token you sent it by hand that
the record lacks, as in the probe below (the worker acts only on the one that quotes its own). A worker's answer never carries a token: each message asks for a
`LIVE — PROBE <g> ok` bullet (`PROBE <g>` in the message, `<g>` from `worker-token.sh gen <doc>`, which
reads `pending=<g>:-`). When that bullet appears, run `worker-token.sh set <doc> <g>`;
`worker-token.sh current <doc>` prints the reissued token from then on. A bullet or `sent` never
confirms a reissued generation, because the bullet was already in the doc before the token existed.

**A refused quote.** The chief learns of it from the worker's silence after a quoted
message; for a GO that is `WAKE silent-go` with its `SILENT-WORKER-MERGE`,
`SILENT-WORKER-MERGE-FAILED` or `SILENT-WORKER-MERGE-HELD` line. Run
`worker-token.sh tokens <doc>`, send one direct message per listed generation, each
quoting one token and carrying no revision, asking for a `LIVE — PROBE <g> ok` bullet
(`PROBE <g>` in the message), then run `worker-token.sh set <doc> <g>` for the
generation answered. If that worker has a `FINDING` open, each message also asks
for a fresh `FINDING` bullet after the probe bullet, so the probe does not hide it.

A successor that arrives after you have left can prove itself only with the
two-token chain form (the current token from `worker-token.sh current <doc>`, the fresh
one from `worker-token.sh rotate <doc> --to <itself>`; send the fresh token, then run
`worker-token.sh sent <doc> --to <itself>`). A worker with no record
(`worker-token.sh gen <doc>` reads `state=none`) is outside it: take the current token from
its span or brief and mint the fresh one by hand. `state=keymismatch` (the GO key changed
or is missing: check it first) is chained the same way, but the span or brief can be stale for a rotated worker. A worker
that cannot verify the chain is stranded (it keeps
working and can still be merged, but cannot be re-scoped). The successor's
tick reads `nonces=UNCONFIRMED:<worker>` until each worker's own `SUCCESSION
accepted` bullet names the successor (`RELAYED:<worker>`, a relay that kept the
worker's token, is valid) or the worker has rotated.

Relay cost eval (`scripts/eval/relay-cost/`, a partial proof on synthetic fixtures): a scripted delivery (`relay-batch.sh` for a succession relay, your own verbatim send for a GO or ruling) was no worse than a one-shot Sonnet call at delivering the text and needs no relay model call; it is not shown cheaper end to end, and the real bus send is not yet exercised. A file path costs the receiver an extra Read turn (about 16,700 cost-eq), so it is not the cheaper handoff.

**Release your lock right after you send `RELAYED`.** The waiter's `AFTER RELAYED`
line is the whole tail: send each `SENDMESSAGE` line, then `RELAYED` to the successor
(naming the workers you could not relay, and why: ACTION ZERO step 9), then run
`chief.sh wrap`. The relay wake fires only once the successor's lock is held fresh, so
the launch has fired. You wait for no LIVE and relay nothing by hand after `RELAYED`: the
successor sends a worker you named as not relayed the token-chain form itself. No bus record
reaches a successor started today: send a late message to its T3 thread or, without
one, with SendMessage. A relay delivered is enough: a worker
drains it at its next tool round whether you are live or gone (S1), so you wrap
without waiting for the quote-backs; workers that did not quote back are named
on the successor's informational `WAKE succession partial`.

<!-- mem:8d14bb881ebb -->
A session's "safe to exit" is not evidence either. Before you exit a detached
session, commit and push its work, `TaskStop` any monitor it left running, and
confirm it has no live descendants
(`bash scripts/handover/wrap-subtree-check.sh --queue-doc <doc>` prints
`CLOSABLE:`) and no orphaned shell, which that check cannot see once it is
reparented (`bash scripts/handover/chief-kit/orphan-loops.sh --list` shows no
`owner=orphan` row; it counts only wrappers older than 30 minutes); an exit
with a worker still running orphans its uncommitted work.

**Wrap only with no subagent still running**. An in-process
subagent, a judge subagent above all, dies with its parent session and its verdict
with it. Wrap with `chief.sh wrap <your doc> <release-token> '<line>'`: it
writes `WRAPPED` and releases the lock, and refuses (exit 4, nothing written)
while `chief-kit/live-subagents.sh` finds a running child of this session or
cannot tell. The successor's `close-wrapped-worker.sh --chief` holds the same
line from the outside: exit 7 means the predecessor still has a live subagent;
retry once it finishes. Every judge subagent persists its verdict with
`write-verdict.sh` under `verdicts/<qid>/`, trust path or not, and the HANDOFF
lists the open judge subagents (`next` fills in the children still running), so a
successor reads a verdict instead of re-running the judge. A child that ended
without a stop record clears when the session's turn ends; end the turn, then
re-run the wrap. No hook may block SubagentStop: a blocked stop keeps the child
running after its record says it stopped.

How a live subagent is detected from outside its session: the hook
`scripts/hooks/record-subagent-state.sh` writes the session's own record,
`~/.himmel/state/subagent-state/<session-id>.jsonl`, from Claude Code's
documented hook events.

- A child opens on SubagentStart and on the Agent tool's launch.
- It closes on SubagentStop and on the Agent tool's return or failure.
- Each turn's Stop closes that process's calls. It closes everything of that
  process once its background tasks hold nothing agent-like.
- A process that is gone has its children closed by the next such sweep.

`live-subagents.sh` reads that record and never the transcript, and prints
`live-subagents-source=record`.

While a task that is not a shell or monitor stays listed, the hold lasts until
that task ends, and the refusal names its type.

A session whose record does not start at its own startup, or whose checkout no
longer wires the hook, falls back to the transcript reader. That covers a
session started before the hooks were wired, a session outside a himmel
checkout, and one whose worktree moved to a branch without the hook. The reader
decides from the session's own files, whatever the Claude Code version. Every
helper the session started needs its entry under `subagents/`, and a helper is
finished when its completion is newer than its own last line. A start that ended
in an error needs no entry, nor does one copied from the session this one
continues; a workflow needs its completion notice. A missing entry, an
unreadable file or an unknown form makes the answer unknown, and unknown refuses
the wrap. The operator closes such a session by hand, once `/tasks` in it shows
nothing running.

A record line that cannot be read makes the answer unknown. Move the record
aside, and the session is read as having none.

A failed or late launch line leaves a marker named for the session, in
`/run/user/<uid>/himmel-subagent-poison/` and in
`/tmp/himmel-subagent-poison-<uid>/`. While it exists the answer is unknown.
Remove it from both once `/tasks` in the session shows nothing running. A record
also stops counting when the session's checkout edits the recorder script under
it, or stops wiring it.

The process tree cannot see a subagent: it is not a process.

The HANDOFF is the successor's only required read. Written properly, the succession
does not need the predecessor's transcript at all.

<!-- mem:606678f8c0a1 -->
Its list of running things is a snapshot, though. Before you pass on a "close
these windows" or "still open" line, or any other claim about live sessions or
workers, run `ListAgents` or `pgrep -af 'claude .*-n <prefix>'`; check a
monitor or a suite by its own task id or pid. Name only what is actually live;
by the time a successor reads the doc, the operator has usually closed them.
