# Chief section — Workers no message reaches

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when a worker runs on openrouter or deepseek.

## Openrouter and deepseek workers: what reaches them

An openrouter or deepseek worker runs under
`~/.claude-openrouter` or `~/.claude-deepseek`, which keeps it out of the session registry `ListAgents`
reads on both ends, so `SendMessage` reaches it in neither direction, even
though its socket is alive.

**No program brings a ruling into its session.** It gets no message after its
start. It reads `## Chief Rulings` in its document before it ends a turn, and to it
that text proves no sender, so only a narrowing or a halt counts. For anything
else, an answer to its question included, stop the worker and start one with a
new brief. A change of chief needs no message: the worker reports in its
document, whoever reads it. Merge its PR yourself.

The other way round, worker → chief is the worker's document only.
`AskUserQuestion` reaches nobody on such a worker while the operator is away;
every such brief must say so.

At BLOCKED, READY or FINDING the worker records its state, releases its queue lock
and ends its turn; nothing wakes it. An openrouter worker waits at READY for
at most two hours first. Rules for the worker:
[`worker-preface-claudex.md`](../worker-preface-claudex.md) and
[`worker-preface-openrouter.md`](../worker-preface-openrouter.md).
