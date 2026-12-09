# himmel-bus store

Private, chained local message storage (plan T2). The store currently imports
`../../../../scripts/telegram/bus.ts` and requires Linux `flock` and Node 24+;
standalone marketplace-cache packaging is a separate step (the packaging ticket).

## Delivery and recovery

`append(root, name, record)` stamps the chain. `read(root, name)` returns
`{ records, next, cursors, notice? }` without committing delivery. Emit records
before `commit(root, name, next)`. Commit **empty batches too**: `next` can move
past a completed archive with no new records. A read visits at most one segment;
repeat read/emit/commit while `pending(root, name)` is true. Per-record `cursors`
remain available for partial delivery. Records are at-least-once, not exactly-once.

Delivery commits validate cursor shape and reject stale or halted cursors.
An empty, malformed JSON or invalid-shaped persisted cursor wakes the reader;
`read` persists a fail-closed halt and returns one explicit `notice` explaining
that recovery will replay from the beginning. Subsequent reads return no records
and no repeated notice; `pending` is false. The delivery hook (`lib/deliver.mjs`)
and the MCP server's `read` (`server/index.mjs`) forward `notice` to the reader's
console; the primitive does not print to stdout. A halted log makes `bin/bus wait` time out (exit 3); a log about to halt wakes it (exit 0), and the session's next hook run or `read()` persists the halt and prints the notice.

After investigating/repairing the cause, call `unhalt(root, name)` explicitly.
It clears the halt flag and removes the session's read-by-hand marks
(`seen/<name>`) under the same lock, preserving a valid committed position.
For an unreadable cursor, that position is the beginning, so recovery
can replay already-delivered records: consumers must deduplicate. Unhalt does not
approve corrupted log bytes; the next read verifies the chain and halts again
if the damage remains. Ordinary delivery commits cannot clear a halt.

Native EACCES, EPERM, EIO, EMFILE, ENFILE and access-policy errors propagate
without persisting a tamper halt. Fix the filesystem cause and retry; these
failures do not imply the chain was altered.

## Archive costs and ceilings

`pending` lists segment names and checks metadata, never reading/decompressing
archive contents. `read` loads only the cursor's segment (comparing duplicate
plain/compressed copies left by interrupted rotation). `append` loads at most
the latest archive, and only when it needs a predecessor for an empty live log.
Already-consumed archive contents are not re-audited on every poll.

A segment rotates at 256 KiB; one final record can take it beyond that threshold.
The live file and selected archive are still read whole, so the batch byte budget
is one segment, not a hard per-record/byte limit. Directory enumeration remains
linear in the number of retained segments, and history is not pruned. A retained
segment index/pruning policy belongs with the later consumer lifecycle work;
this change does not claim constant-time polling or a decompression-bomb limit.

Cursor publication is atomic for process crashes, not fsynced for power loss.
No bridge or transport wiring is installed by this package.

## Receive path: `bus wait`

`bus wait [--timeout <seconds>]` (default 300) blocks until the caller's own inbox
has a record the delivery hook has not delivered and no read by hand has marked,
prints `{"event":"bus-wake"}` and exits. It prints no record and commits nothing:
only the delivery hook advances the cursor, and `read n` writes a mark in
`seen/<name>` instead. Exit 0 = woke, **3 = timed out**, any other nonzero =
error (unbound identity, bad `--timeout`). It polls `store.wake` every 500 ms,
scanning once per change of the log, cursor and mark files. Workers on a bus-enabled profile (`worker-bus` among them) get the MCP server through
the registry `mcpCatalog` entry; its `npm run start` installs or reinstalls the locked deps
when the installed runtime deps differ from the lockfile (`ensure-deps.mjs`), then execs `server/index.mjs`.

## Identity and registration CLI

`bin/bus register|bind|rebind|adopt|succeed|status|peers` (spec §8). Identity is
`(name, pid, start time)`, written by the launcher under `peers/<name>.json`;
`lib/identity.mjs` stamps a caller by its **nearest** claude ancestor whose bound
`{pid, start}` matches (comm `claude`, `/proc` root injectable); an Antigravity
chief is stamped by its own `agy` process instead (`agy-chief`, below). A nested or
pid-reused claude is `identity unbound`. Names are single-use once bound (re-registering a never-bound name with the same role, chief, pair and predecessor is adopted, so a re-armed launch is not burned); `bind` is once;
`rebind` only when the bound pid is gone; `adopt <new chief>` (run as the worker)
only when the old chief stamped the new one as its successor (`succeed`, below), is `gone`, or its own record names the new one;
`succeed <new chief>` (run as the outgoing chief, which `chief.sh next --arm` does right after registering the successor; a pasted launch registers only at paste time, so the outgoing chief runs it by hand there) writes `successor` into the caller's peer record, only when the caller has the `chief` role and `<new chief>` is a registered `chief` whose predecessor is the caller; stamped once, the same stamp again is a no-op, a different one is refused. It prints `stamped: <chief> successor <new>`;
`adopt` prints `adopted: <worker> chief <old> -> <new>` (a worker with no bus binding gets `identity unbound`, expected: only headed workers launched with a chief on a bus-enabled profile are registered); `unread <name>` prints `1` when a record is undelivered and not read by hand, or the log is about to halt, else `0`, without consuming it or touching the cursor (a presence flag, not a count; a halted log is `0`; `tip <name>` prints the newest record number, `0` for an empty log, read-only, so the waker can tell a second message from the first while `unread` stays `1`; the idle waker `bus-idle-waker.sh` under `scripts/handover/` uses it and types one fixed, digit-free `You have unread himmel messages: read them now.` line into an idle headed worker's konsole, never message content, only while its screen shows the idle input box and only into a konsole session whose claude was launched as `-n <name>`); `status <name>` prints `live|gone|unbound`; `peers` prints the caller's own edges.
`register <name> --role worker|chief|judge|consult [--chief <c>] [--pair <worker>] [--predecessor <old>]`: `chief` and `console` are one role and read the same, but a chief is still STORED as `console` (a reader that predates `chief` drops a record whose role it does not know, and the long-lived MCP servers read records), so every writer keeps writing `console` until the fleet has turned over. `--role console` is accepted; `--console <c>` is refused (use `--chief <c>`). The chief a session belongs to is stored under the `console` field of its peer record.
`peers` prints a live edge bare and any other suffixed ` (gone)` or ` (unbound)`. `adopt` onto the chief already held is a no-op; a worker that missed a succession adopts the newest chief in one step when every chief on its predecessor chain stamped its successor (live or not), or is gone, or sent the worker a record naming its successor, and no unstamped chief but the target is live. The stamp is per succession, not per worker, so a worker that missed an adopt no longer strands the next one. The send edge rule is unchanged: a stamp lets a worker adopt, it grants no edge by itself (threat model: `docs/internals/retask-channel.md`).
`agy-chief <name> [--predecessor <old>]` registers the Antigravity chief: it runs only from inside the `antigravity_chief` thread (the caller's nearest agent is the outermost agy under T3, started from the chief home with `HIMMEL_CONSOLE=1`, and no agent below it carries `HIMMEL_CONSOLE_LEG`), registers `<name>` with role `chief` and `harness: agy`, and binds the agy pid in one step. `bind` and `rebind` refuse an agy pid from anywhere else. A T3 restart gives the chief a new agy pid, so the new thread runs `agy-chief <new> --predecessor <old>`, which stamps `<old>` as succeeded only when `<old>` was itself registered by `agy-chief`, has no successor and is no longer live. A chief name cannot hold `register` or `bind`.
`lib/edges.mjs` is the single edge table the server and CLI share.

## Tests

`npm test` runs the suites named in `scripts.test` of `package.json`, then the
no-network-code lint `tests/test-lint.sh`. CI runs it as the `himmel-bus` entry
of the `node-suites` matrix in `.github/workflows/ci.yml`.
