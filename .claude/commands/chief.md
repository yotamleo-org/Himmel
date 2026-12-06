---
description: Himmel checkout; start or hand over a chief.
argument-hint: new|next [--bucket <slug>] [--name <slug>] [--arm] [--dry-run] [--doc <path>] [--model <m>] [--project <dir>]
---

Starts or hands over a chief (defined in
[`docs/glossary.md`](../../docs/glossary.md)). Background + the operating
contract:
[`docs/handover/running-a-chief.md`](../../docs/handover/running-a-chief.md).
The himmel-ops plugin ships its own copy of this command that runs from any
repo, resolving the himmel checkout and passing `--project` at that project's
cwd — see `marketplace/plugins/himmel-ops/commands/chief.md`.

Run:

```bash
bash scripts/handover/chief/chief.sh $ARGUMENTS
```

- `/chief new` — write `<handover-root>/<user>/<bucket>/<PREFIX>-nextleg-<date>A-chief.md`
  from `docs/handover/chief-template.md`, acquire the queue lock on it, and
  print the launch line. A second `new` the same day bumps the letter; it never
  overwrites.
- `/chief next` — from a running chief, write the successor stub (letter
  bumped, pointed at this chief and its HANDOFF) plus this chief's
  `-HANDOFF.md` skeleton. Run it at 45 % context fill or after 90 k input
  tokens in one turn.
- `--arm` — also arm the session headed via `scripts/handover/headed-arm.sh`,
  on a signal file plus a deadline; prints the arm log path. Launches with
  1m context with `--autocompact auto` by default.
- `--context 1m|standard` — on `new` or `next`, override the default and
  environment choice. `--context standard` (or `CHIEF_CONTEXT=standard`
  in the launching shell) opts down to `--autocompact 200000`.
  Non-chief arms keep their standard default.
- `--dry-run` — print what it would write, prefixed `would-`, and touch nothing.
- `--project <dir>` — a repo other than this himmel checkout: bucket/prefix
  derive from it instead of himmel's own repo basename/`JIRA_PROJECT_KEY`, and
  it is recorded in the chief doc as data; the chief itself still
  opens in this himmel checkout, also under `--arm`. `--bucket`/`--prefix`
  still override it.

`new` prints the `release-token: ` line (backticked around the token, so
trailing punctuation never trips the secret scanner) and writes the same token
into the doc's first Results bullet itself; the new session's action-zero
`--acquire` adopts the lock with it. Releasing the lock at wrap requires the
token.

`--arm` launches through konsole on Linux and the `konsole-macos.sh` shim on
macOS (an `open -a` terminal, no Konsole needed); the Windows station arms
through its scheduled-task backend. `new --arm` starts
the session at once.
