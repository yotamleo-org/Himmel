# Worker context guard

`scripts/hooks/guard-worker-context-handoff.sh` is the restore gate: after a
compaction it holds a chief-spawned worker until the worker has read its brief
and messages back. This page is the one reference for it. The hook header
carries the same facts for whoever edits the code. Hook wiring and the
enforcement matrix are in
[`enforcement.md`](enforcement.md#guard-worker-context-handoffsh--chief-spawned-worker-restore-gate).

## Nothing is refused for size

A session compacts at its provider's own summary point. Nothing of ours compacts,
stops or restarts it for its size before that: no launcher sets a ceiling, no
hook denies a call for context fill and no compaction is refused. A session may
write its state into a summary page at any time; a reminder to do so refuses
nothing.

A launch that still passes `--context-guard` is refused by
`headed-arm-worker.sh` with exit 2.

## Scope, hand-off calls and fail-open

- **Scope.** The hook acts only on a chief-spawned worker: `HIMMEL_CONSOLE_LEG=1`
  plus a non-empty `HIMMEL_CONSOLE_NAME`, launched with
  `HIMMEL_WORKER_RESTORE_GATE=1`. In-process subagents (a non-empty `agent_id`)
  are exempt. PreCompact and PostToolUse events pass untouched.
- **Codex.** A Codex transcript carries no `compact_boundary` row, so the gate
  never closes there.
- **Fail-open.** No `jq`, input that does not parse, or a transcript that cannot
  be read passes with one stderr line. A false block strands a worker that nobody
  watches.

While the gate is shut, these calls still pass:

- A Write, Edit or MultiEdit of a `*-RESUME.md`.
- `SendMessage`, `ListAgents`, `ToolSearch` and `TaskStop`.
- The four mail reads: `mcp__himmel-bus__read` (and its plugin-prefixed form),
  `ReadNotifications` and `FetchInboxMessage`.
- A bare `bash …/append-results.sh`, `queue-lock.sh release`,
  `wrap-subtree-check.sh` or `context-fill.sh`.
- A bare `git [-C <dir>] add|commit|push|status|rev-parse`.
- A bare `cd [<dir>]`.

"Bare" means one command: no newline, no unclosed quote, no `$'…'` quote, no
backtick or `$(`
outside single quotes, and no `&`, `|`, `;`, `<`, `>`, `(` or `)` outside any
quotes.

## The restore after a compaction

**The 10 KB cap.** Claude Code cuts the output of a SessionStart hook that is over
10 KB down to a 2 KB preview and a pointer to a saved file. The old read-back
printed the worker's whole contract (`cat <name>.worker-contract.md`), and most
contracts are over 10 KB. So in 293 of 346 read-backs over 14 days to 2026-11-28
the worker got only the first 2 KB of its brief back, and it was always told its
launch chief, even after a succession.

**The restore.** The launcher's SessionStart `compact` hook now runs
`python3 -I scripts/handover/compact-restore.py --doc <worker doc>` (timeout 60
seconds). It prints a header far under the cap (under 2,000 bytes) and writes
two mode-600 files in `HIMMEL_WORKER_RESTORE_DIR`:

- `contract-<n>.md`: the launch contract, copied only when its sha256 equals
  `HIMMEL_WORKER_CONTRACT_SHA256`, under three banner lines naming the current
  chief, token and generation;
- `pack-<n>.md`: every chief and operator message the session received before
  the compaction, whole and with every token scrubbed.

`n` is the first unused ordinal in the directory, so a second compaction gets
fresh names. Line 1 of the header is `HIMMEL-RESTORE v1 n=<n>`, with
` unresolved` when the worker's own record names a chief that the proven
relays never reached, and ` refused=<contract|pack|cap|deadline>` when the
restore could not be built (it then appends one `BLOCKED` bullet). Where the
header's chief and token come from: [`retask-channel.md`](retask-channel.md).

**Who gets it.** The launcher sets the restore directory
(`$XDG_RUNTIME_DIR/himmel-restore/<name>`, else `/tmp/himmel-restore-<uid>/<name>`,
mode 700) and one `Read(//<that dir>/**)` permission rule.

| Launch | Restore hook | Gate flag |
|---|---|---|
| A brief worker in this himmel checkout with a chief name | yes | yes |
| A brief worker on an adopted repository, or with no chief name | yes | no |
| A judge, consult or release-manager launch | yes | no |
| A `--relay` launch | yes | no |
| A readiness launch | no | no |

**The gate.** With `HIMMEL_WORKER_RESTORE_GATE=1`, the guard runs the gate
after its scope check, the subagent exemption and the PreCompact skip. It finds the newest compaction boundary (a main-chain row of
`type` `system` and `subtype` `compact_boundary`) and reads the rows after it.
It opens when they hold:

- the restore's SessionStart row, not refused;
- for each of the two files the header names, Read results with no error that
  together cover every line from 1 to the file's `totalLines`, all reporting the
  same `totalLines`. A read stopped by the token limit (`truncatedByTokenCap`)
  counts only up to its second-to-last line, since its last line may be cut; the
  header tells the worker to read on with `offset` set to the last line number
  it was given.

Until then only the hand-off calls (the list above, `is_handoff_call`) and a
Read of either file pass. The deny names the two files. With no
restore row after the boundary (the hook did not run or timed out), it prints
the exact `BLOCKED` command to report it; with a refused row it says the restore
was refused. While the header says ` unresolved`, the gate's texts name no chief and point to the header.

**Fail-open.** Only a transcript the gate cannot open, or no `jq`, passes. Each
writes one stderr line and one line in `<HIMMEL_WORKER_RESTORE_DIR>/gate.log`.
The gate reads no context fill.

**Cost.** Each gated call scans the whole transcript once with a fixed-string
`grep` for boundary rows, then parses only the rows after the newest boundary
that name the restore header or a restore file. That took 62 ms on a synthetic
transcript the size of the largest stored worker transcript (59 MB), and 54 to
115 ms on that real transcript, against a budget of 300 ms per call.

**Bypass.** Set `WORKER_RESTORE_GATE_OK=1` in the launching shell. A per-call
prefix does not reach the hook.
