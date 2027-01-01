# Chief section — File-inbox workers

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when a worker runs on a file-inbox lane (openrouter, deepseek).

## File-inbox workers: what reaches them

An openrouter or deepseek worker runs under
`~/.claude-openrouter` or `~/.claude-deepseek`, which keeps it out of the session registry `ListAgents`
reads on both ends, so `SendMessage` reaches it in neither direction, even
though its socket is alive.

**No program brings a ruling into its session.** `inbox-send.sh <worker-session>
--file <path> --doc <worker doc>` writes the inbox file and mirrors the ruling
under `## Chief Rulings`; the worker reads that section after each wake. To it
that text proves no sender: it follows an answer inside its brief, a narrowing or
a halt, and nothing wider. For a wider scope, halt the worker and start one with
a new brief. A change of chief needs no message: the worker reports in its
document, whoever reads it. Merge its PR yourself.

The other way round, worker → chief is the worker's document, or the same script
addressed to the chief's own session name. A worker with `HIMMEL_BUS_NAME` set also sends
`JUDGE-REQUEST` over himmel-bus
([`judge-request.md`](../worker-sections/judge-request.md)). `AskUserQuestion` reaches nobody on a file-inbox worker
while the operator is away; every such brief must say so and give the worker
the chief's exact session name.

Before ending a turn at BLOCKED, READY or FINDING, the worker starts ONE bounded
Monitor on `bash scripts/handover/chief-kit/inbox-follow.sh --wake
<handover-root>/inbox/<session>.md`, with `timeout_ms: 1800000`. Resolve the
root through `handover_root()` and use only the worker's own exact session name.
The supported API has no persistent flag. The worker restarts on expiry until a
resolving ruling arrives; the chief's waiter re-nudges the chief every 30
minutes while the hold stands. Full lifecycle, failure recovery and wrap rules:
[`worker-preface-claudex.md`](../worker-preface-claudex.md).

The fixed wake envelope is data only. A restart drains lines appended during a
restart gap without normal replay. Suppression can lose a wake, so the worker
also reads its rulings on expiry. The short idle-wake probe (n=1) is not a
four-hour soak or a cross-lane persistence claim.
