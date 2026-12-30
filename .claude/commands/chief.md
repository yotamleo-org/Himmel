---
description: Himmel checkout; start or hand over a chief. Use when asked to run or hand over a chief session.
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
  `-HANDOFF.md` skeleton. Run it on the turn or cache-read budget
  (`chief-budget.sh`), never for context fill.
- `--arm` — also arm the session headed via `scripts/handover/headed-arm.sh`,
  on a signal file plus a deadline; prints the arm log path. Launches with
  1m context with `--autocompact auto` by default.
- `--context 1m|standard` — on `new` or `next`, override the default and
  environment choice. `--context standard` (or `CHIEF_CONTEXT=standard`
  in the launching shell) opts down to the standard context. Both pass
  `--autocompact auto`. Non-chief arms keep their standard default.
- `--dry-run` — print what it would write, prefixed `would-`, and touch nothing.
- `--project <dir>` — a repo other than this himmel checkout: bucket/prefix
  derive from it instead of himmel's own repo basename/`JIRA_PROJECT_KEY`, and
  it is recorded in the chief doc as data; the chief itself still
  opens in this himmel checkout, also under `--arm`. `--bucket`/`--prefix`
  still override it.

Record the printed `release-token: ` line — now backticked around the token
itself, so trailing punctuation never trips the secret scanner — in the chief's first Results bullet verbatim:
releasing the lock at wrap requires it.

Linux/macOS only — `--arm` launches through konsole on Linux; on macOS it opens
a terminal with `open -a` through the `konsole-macos.sh` shim and needs no Konsole.
