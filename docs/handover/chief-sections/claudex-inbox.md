# Chief section — Claudex workers

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when a worker runs on a file-inbox lane (openrouter, deepseek). Moved verbatim from the runbook; links rewritten for this directory.

## File-inbox workers: the inbox replaces SendMessage

An openrouter or deepseek worker (`headed-arm-worker.sh --lane`) runs under
`~/.claude-openrouter` or `~/.claude-deepseek`, which keeps it out of the session registry `ListAgents`
reads on both ends, so `SendMessage` reaches it in neither direction, even
though its socket is alive. The file inbox (`inbox-send.sh`) replaces it either
way, and a worker with `HIMMEL_BUS_NAME` set also sends `JUDGE-REQUEST` over
himmel-bus ([`judge-request.md`](../worker-sections/judge-request.md)): chief → worker is `inbox-send.sh <worker-session>
--file <path>`, delivered as `PostToolUse`/`SessionStart` additionalContext on
the worker's next tool call; worker → chief is the same script addressed to the
chief's own session name. `AskUserQuestion` reaches nobody on a file-inbox worker
while the operator is away; every such brief must say so and give the worker
the chief's exact session name.

Inbox delivery is **tool-call-gated**. Before ending a turn at BLOCKED,
READY or FINDING, the worker starts ONE bounded
Monitor on `bash scripts/handover/chief-kit/inbox-follow.sh --wake
<handover-root>/inbox/<session>.md`, with `timeout_ms: 1800000`. Resolve the
root through `handover_root()` and use only the worker's own exact session name.
The supported API has no persistent flag. The worker restarts on expiry until a
resolving ruling arrives; the chief's waiter re-nudges the chief every 30
minutes while the hold stands. Full lifecycle, failure recovery and wrap rules:
[`worker-preface-claudex.md`](../worker-preface-claudex.md).

The fixed wake envelope is data only: the worker makes a benign tool call to
receive the authoritative inbox hook delivery before acting. The follower's
`.md.cursor` never steals the hook's `.cursor/<session>` delivery cursor;
restart drains lines appended during a restart gap without normal replay.
Suppression can lose a wake, so expiry must trigger hook delivery too. The
short idle-wake probe (n=1) is not a four-hour soak or a
cross-lane persistence claim. No registry or hook authority changes here.
