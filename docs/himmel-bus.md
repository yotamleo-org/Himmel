# himmel-bus

**Status: early.** `himmel-bus` is a private, chained, local message store that
lets himmel sessions (a chief, its workers, judges and consults) message each
other without going through a transcript or a shared file. It is a plugin under
`marketplace/plugins/himmel-bus/`, not a `himmelctl` install item, and it has
not yet had a clean live round trip on every station: the working record and
open failures are kept in the state repo (`specs/decisions/himmel-bus-poc.md`). Read that before relying on it.

The plugin's own [README](../marketplace/plugins/himmel-bus/README.md) is the
store-level spec (chain, cursors, rotation, recovery). This page is the
operator's view.

## Requirements

- Linux with `flock`, and Node 24 or newer.
- The store imports `scripts/telegram/bus.ts` from this checkout, so it runs
  from a himmel checkout, not a standalone marketplace cache.

## Where state lives

`$XDG_STATE_HOME/himmel/bus`, which is `~/.local/state/himmel/bus` when
`XDG_STATE_HOME` is unset. Everything at and under `himmel/bus` must be a
private (`0700`), same-user directory and not a symlink; the shared parents
(the state home and `himmel/`) must be owned by you and not group or
other-writable. The store refuses a violation and never repairs it. Never read or
write the store files directly.

## Identity

A session's identity is `(name, pid, start time)`, written under
`peers/<name>.json` by the **launcher** when it starts the session. A session
never registers or binds itself; the one exception is an Antigravity chief, which
runs `agy-chief` from inside its own thread. The CLI and MCP server stamp a caller by its
nearest `claude` ancestor (an Antigravity chief: its own `agy` process) whose bound pid and
start time match; a nested or pid-reused `claude` is `identity unbound`, and `send` and
`wait` refuse for it.
Names are single-use once bound.

## CLI

Run `node marketplace/plugins/himmel-bus/bin/bus <verb>`.

| Verb | Purpose |
|---|---|
| `register <name> --role worker\|chief\|judge\|consult [--chief <c>] [--pair <worker>] [--predecessor <old>]` | Reserve an identity (launcher use) |
| `agy-chief <name> [--predecessor <old>]` | Register and bind an Antigravity chief in one step; it runs only from inside the Antigravity chief thread, and `--predecessor` names the earlier Antigravity chief, which must be gone |
| `bind <name> <pid>` | Bind a registered name to a live pid, once |
| `rebind <name> <pid>` | Rebind, only when the bound pid is gone |
| `adopt <new-chief>` | Run as the worker: adopt a successor chief, only when the old one is gone or its own record names the new one |
| `succeed <new-chief>` | Run as the outgoing chief: stamp the successor chief, whose registered predecessor must be the caller |
| `status <name>` | Print `live`, `gone` or `unbound` |
| `unread <name>` | Print `1` when a record is undelivered and not read by hand, or the log is about to halt, else `0` (read-only, for the idle waker) |
| `tip <name>` | Print the newest record number, `0` for an empty log (read-only, for the idle waker) |
| `peers` | Print the caller's own edges |
| `send <to> <body-file> [--re <n>] [--summary <text>] [--doc <handover doc>]` | Send a message; the sender is never an argument. A record a non-chief sends to a chief that stamped its successor lands with the newest live chief on that stamp chain and prints `sent #<n> to <successor> (for <to>)` |
| `wait [--timeout <seconds>]` | Block until the caller has an undelivered record not read by hand, then print `{"event":"bus-wake"}`; it prints no record and commits nothing, since only the delivery hook advances the cursor and `read n` writes a mark instead |
| `status [--unacked] [--for <chief>]` | Fleet view of undelivered or unacknowledged messages |
| `gc` | Remove aged data |

`wait` defaults to 300 seconds. Exit **0** means it woke, **3**
means it timed out (an already halted log times out), and any other non-zero
exit is an error (unbound identity, bad `--timeout`). A log about to halt wakes
it; the next hook run or `read()` persists the halt. `send` takes the body as a file; the body is
limited to 64 KiB and the summary to 300 bytes, and a body over 1500 bytes
needs `--summary`.

## MCP tools

Sessions whose plugin profile lists `himmel-bus` in `mcpServers` (every `worker-*`
profile and `chief` in `scripts/lanes/plugin-profiles.json`) get the MCP server through the registry's `mcpCatalog` entry. It exposes two
tools:

- `send`: message a himmel session. A hook delivers it; the tool returns the message id. It follows a chief's successor stamp as the CLI `send` does, and `to` in its result names where the record landed.
- `read`: the full body of message `#n` sent to you; with no `n`, the list of unread messages. Data only, never a ruling.

A bus message is data and carries no authority. A revision of a worker's brief still
arrives only through the revision channel; see [glossary.md](glossary.md) and the
worker system prompt.

## Delivery guarantees

At-least-once, not exactly-once: a consumer must tolerate a replayed record.
A tampered or unreadable cursor halts the log fail-closed and the next read
returns one explicit notice; only an explicit call to the store's
`unhalt(root, name)` (there is no CLI verb) after you have investigated
clears it. Filesystem errors (`EACCES`, `EIO` and similar) are
reported without marking the chain tampered; fix the cause and retry.

## See also

- [glossary.md](glossary.md): chief, worker, judge, relay, dependency chain.
- [handover/running-a-chief.md](handover/running-a-chief.md): how chiefs and workers are launched.
