# Jarvis: running a fleet of Claude sessions

himmel is a control plane for coding agents, on Claude Code today. **Jarvis**
is the optional part that runs several sessions as one team: a coordinating
session, the chief, plans the work, hands each ticket to a worker in
its own worktree, has the result judged, and merges it. You give the chief
the queue and make the calls it escalates; the sessions run the commands. You
watch and steer from **the surface**: the himmel UI and the other views of the
fleet.

This page lists what you can use today, how to start each part, and where its
deep doc lives.

| Part | What it is | Default | Start it with |
|---|---|---|---|
| [The surface](#the-surface-the-himmel-ui-and-other-views) | the himmel UI's Fleet page, the chief's board, Telegram, the statusline, the morning report and the metrics | each piece opt-in | `himmelctl ui`, `board.mjs`, `bun supervisor.ts` |
| [The fleet](#the-fleet-the-engine) | the chief, its workers, the judge and the GO that gates a merge | opt-in | `/chief new` |
| [Unattended runs](#unattended-runs-the-driver) | scheduled launch, relaunch on a usage cap, AFK shifts | off | `/afk-shift` |
| [Quota-gauge](#quota-gauge--cross-lane-quota-observability) | how much quota each lane has left | **on** (passive) | no setup; lanes fill its ledger as they run |
| [Statusline](#statusline) | session context in the terminal | opt-in | `bash scripts/lib/wire-statusline.sh <settings-json-path> <himmel-path>` |

> **Default posture: every optional lane is OFF until you configure it.** A
> lane you have not configured is simply not used. Enable only the parts you
> want.

---

## The surface: the himmel UI and other views

The surface is several views of one fleet. None of them gives orders: you
steer the fleet by messaging the chief.

- **The himmel UI's Fleet page**, the one fleet page. `himmelctl ui` serves
  the himmel UI on `127.0.0.1` and the Fleet page at `/agui/`. It lists every
  live Claude session, with a run view per session. Detail: [ui.md](ui.md).
- **The chief's board.**
  `node scripts/handover/chief-kit/board.mjs --doc <chief doc> --changed`
  renders the fleet size against the cap, each worker's phase, and what waits
  on whom. The Fleet page shows the same board, read-only, at
  `/agui/#t=<token>&console=<chief doc name>`. Detail:
  [ui.md](ui.md#the-chief-board-and-roadmap-tracker).
- **Telegram.** `cd scripts/telegram && bun supervisor.ts` runs the bridge.
  `/chiefs` lists the live chiefs, and `/chief <text>` sends a message to the
  live chief. Detail: [telegram-bridge.md](telegram-bridge.md).
- **The statusline** in each terminal ([below](#statusline)).
- **The morning report.** `/afk-shift` ends with one page that
  summarises the run, and you drill into its PRs from there.
- **Metrics.** The Prometheus and Grafana stack charts session and fleet
  numbers: [architecture.md](architecture.md#5-the-observability-chain).

## The fleet: the engine

- **The chief** is one session that holds the plan. It writes a brief for
  each ticket, launches a worker, rules on the worker's questions, and merges.
  You start one with `/chief new`. Detail:
  [handover/running-a-chief.md](handover/running-a-chief.md).
- **Workers.** Each worker owns one ticket, one worktree and one PR. Its lane
  (native Claude, or a Codex lane) and its model come from
  `scripts/lanes/lanes.json`. Detail:
  [internals/lane-calibration.md](internals/lane-calibration.md).
- **The fleet cap** bounds how many workers run at once (default 4).
  Set it by hand in `~/.himmel/config.json` `.policy.HIMMEL_FLEET_CAP`; the
  himmel UI shows it read-only ([ui.md](ui.md)).
- **The reader and the judge.** Each worker has its own change looked at before
  the pull request opens: a reader looks for faults, a judge checks the ticket
  and the proof. In Himmel's own repository GitHub then merges when its checks
  are green. In your project the merge gate asks a worker that a chief started
  for the chief's go-ahead: [How a change ships](guide/how-a-change-ships.html).
- **The revision channel.** The chief changes a worker's scope only by a direct
  message that quotes the worker's token, and a change never widens the
  worker's permissions: [internals/retask-channel.md](internals/retask-channel.md).
- **himmel-bus** carries messages between sessions. It is early:
  [himmel-bus.md](himmel-bus.md).

## Unattended runs: the driver

- **Usage caps.** himmel stops no session at its usage cap. Where the
  Mac setup script added the cap watchdog, it blocks one
  call and, outside T3 Code, asks for a handover (`scripts/hooks/auto-arm-on-cap.sh`). T3
  Code resumes a stopped thread only if you turn on **Resume after usage
  limits**, which is off by default.
- **Shifts.** `/afk-shift` works through a ticket list while you are away and
  stops when it hits a blocker only you can resolve:
  [handover/afk-mode.md](handover/afk-mode.md).
- **Initiative.** With `HIMMEL_INITIATIVE` set, a session runs the ship steps
  you listed at a completion point without being asked. Setting it to `all`
  means review, PR, ticket and handover; for unattended runs, `HIMMEL_AFK=1`
  switches to the AFK set, where `HIMMEL_INITIATIVE_AFK=all` adds execute and
  merge (a merge still needs the unattended-merge opt-in, `ARMAUTOMERGE=1`). The steps and their rails: `scripts/hooks/initiative-runbook.md`.
- **Lessons.** Review findings become proposed lessons. A lesson is only
  proposed, and it is adopted only after its audit passes:
  [internals/lesson-audit.md](internals/lesson-audit.md).

## Quota-gauge — cross-lane quota observability

**What it is.** A passive observability layer that answers "how much quota is
left per lane?", where a lane is one agent backend such as Claude or Codex
(the full set is in `scripts/telegram/quota-gauge.ts`). It is an append-only JSONL
ledger. It fails open, so a write failure never breaks a session. It **never**
routes, schedules, spawns or blocks.

**Where it lives.** The ledger, the path resolver and the row-builders are in
**`scripts/telegram/quota-gauge.ts`** (the TS twin) and
**`scripts/lib/quota-gauge-ledger.sh`** (the bash twin, which writes the
byte-identical canonical record). The shared path resolver is
**`scripts/lib/quota-gauge-ledger-path.sh`**. Lane writers ride on existing
touchpoints, such as a lane's cap-guard, with no new fetch and no new poll.
There is no separate enable step: the ledger fills as those touchpoints run.

## Statusline

**What it is.** A terminal statusline for Claude Code. It shows the session
context: the usage window, the ledger segment and a configurable bottom-row
period. The default renderer is **claude-hud**
(`marketplace/plugins/claude-hud/dist/index.js`), a forked Node renderer. The
vendored bash bar in **`scripts/statusline/`** is the rollback fallback.

**Use it.** Wire it into `~/.claude/settings.json` with
**`bash scripts/lib/wire-statusline.sh <settings-json-path> <himmel-path>`**.
To roll back, run
**`bash scripts/lib/unwire-statusline.sh <settings-json-path> <himmel-path>`**.
It repoints `.statusLine` to the bash
wrapper `scripts/where-are-we/statusline.sh`, which composes the vendored
`scripts/statusline/` bar with a where-are-we ledger line. See
**[../scripts/statusline/README.md](../scripts/statusline/README.md)** for the
vendored bar's options, and
**[../scripts/statusline/VENDORED.md](../scripts/statusline/VENDORED.md)**
for the fork-sync provenance. If the configured statusline command path is
removed or absent, the statusline silently disappears and reports no error.

## What Jarvis does not do today

- **No commands from the UI.** The himmel UI shows the fleet. You steer it
  by messaging the chief, from a terminal or from Telegram.
- **One harness.** The fleet runs Claude Code sessions plus Codex lanes. A
  bridge that drives other agent harnesses is planned.
- **No single autonomy loop.** Scheduled launch, cap relaunch, shifts, initiative and
  lessons are separate parts that you turn on one by one. A unified loop is
  planned.

Clipping and triage of captured web pages belong to the luna vault, not to
Jarvis: see the `obsidian-triage` plugin.

---

*Deep-dive docs:* [token-economy.md](token-economy.md) ·
[internals/enforcement.md](internals/enforcement.md) (the hooks that gate these
lanes) · [internals/telegram-bridge.md](internals/telegram-bridge.md) ·
[orchestration-patterns.md](orchestration-patterns.md).
