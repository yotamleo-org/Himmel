---
description: Himmel checkout; start or recover a chief from its handover page. Use when asked to run, start, or hand over a chief session.
argument-hint: new|start|recover|next [--doc <path>] [--bucket <slug>] [--name <slug>] [--dry-run] [--model <m>] [--project <dir>]
---

Starts or recovers a chief from its handover page. Operating guide:
[`docs/handover/running-a-chief.md`](../../docs/handover/running-a-chief.md).
For any repo outside this checkout, use the `himmel-ops` plugin copy
(`marketplace/plugins/himmel-ops/commands/chief.md`), which resolves Himmel
through the trusted path and passes `--project`.

Run:

```bash
bash scripts/handover/chief/chief.sh $ARGUMENTS
```

- `/chief new` — write a new handover page from
  `docs/handover/chief-template.md`, acquire its queue lock (`queue-lock.sh`,
  one chief per page), and print the launch line.
- `/chief start <page>` (or `--doc <page>`) — start a chief on an existing
  handover page. Refuses if another chief already holds that page's lock.
- `/chief recover <page>` (or `--doc <page>`) — carry open work (`## Live
  state`, `## Current direction`) and running workers into the next handover
  page, acquire its queue lock, and print the launch line.
- `/chief next [--doc <page>]` — successor handover keeping predecessor
  artifacts.
- `--project <dir>` — record an outside project path and derive its handover
  folder while keeping the chief in this Himmel checkout (`--bucket`/`--prefix`
  override).
- `--dry-run` — print what would be written or launched without writing handover
  pages or acquiring queue locks.

Record the printed `release-token:` line in the chief's first `## Results`
bullet; releasing the lock at wrap requires it.
