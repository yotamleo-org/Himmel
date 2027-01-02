# The chief and its workers

A chief is a long-running session started from its handover page that keeps
several tickets moving at once. You talk to the chief; the chief runs the
workers.

## What the chief does

- Starts from its handover page, holding the one queue lock on that page so no
  second chief runs on it.
- Dispatches one worker per ticket in its own worktree and branch. Each worker
  follows `AGENTS.md`: tests its change, gets a reader of another model family
  and a judge, fixes findings until `none`, pushes, and opens its PR. No desks,
  no papers, no signed GO.
- Answers worker questions and brings you only the calls that need the operator.
- Recovers or hands over to a fresh chief by carrying open work (`## Live
  state`, `## Current direction`) and running workers into the next handover
  page.

The chief writes no code itself. It runs in the Himmel checkout while recording
`--project` and the project's handover folder for outside repositories.

## Start, recover, and lock

In a project with Himmel, `/chief` with one of these words makes a handover page or
goes on with one. With anything else the thread itself becomes the chief, without a page:
see [The chief and the workers](../guide/lead-and-worker.md). In a folder without Himmel
tell the agent: "Start a chief with a handover page."

```bash
/chief new                        # write a handover page, take its lock, print the launch line
/chief start <page>               # start a chief on an existing page (refuses if already held)
/chief recover <page>             # carry open work and running workers into the next page
/chief new --project <dir>        # target an outside repo (derived automatically by the plugin)
/chief new --dry-run              # preview without writing files or locks
```

- **Trusted Himmel path.** From any directory, the `himmel-ops` plugin resolves
  Himmel via `$HIMMEL_REPO` or canonical install paths (never cwd) and passes
  `--project` for `new` unless you supplied one.
- **One chief per page.** `new`, `start`, and `recover` acquire the page's lock
  via `scripts/handover/queue-lock.sh`. A second start on a held page is
  refused. Record the printed `release-token:` line in the chief's first
  `## Results` bullet; releasing at wrap requires it.
- **Scoped names.** `--name` must be `chief` or end in `-chief` (for example
  `--name night-chief`).
- **Compaction and recovery.** After compaction, re-read `## Live state` and
  `## Current direction` on the page. To roll over cleanly to a new page, run
  `/chief recover <page>`.

## Chief vs. `/afk-shift`

| | `/afk-shift` | chief |
|---|---|---|
| Shape | one session fans out N subagents inside itself | one session dispatches N *separate* sessions |
| Lifetime | one run, then done | a succession: each chief recovers or hands over to the next |
| State | in-session | a handover page + a queue lock, survives the session |
| Children | subagents, no window of their own | T3 threads with their own worktrees and PRs |
| Handover | none | `/chief recover` or `/chief next` carries open work to the next page |

Reach for `/afk-shift` when you have a fixed list of well-scoped tickets
([AFK mode](afk-mode.md)). Reach for a chief when work needs mid-flight
decisions or outlives one session.

## Model context and Telegram

`[1m]` is appended to the model only for the 4.6 family (`claude-opus-4-6`,
`claude-sonnet-4-6`); Opus 4.7+, Sonnet 5+, Haiku 5.5 and Fable run 1M natively
and non-Anthropic ids (`gpt-*`, `glm-*`, anything with a `/`) never take it
at all. `--autocompact` and the Opus 5.5 id need Claude Code 2.1.280 or
newer (`bash scripts/himmel-update.sh` brings it current).

When Telegram is configured and the chief's inbox is armed or registered in T3 ([`../telegram-bridge.md`](../telegram-bridge.md#messaging-a-running-chief)),
operator messages arrive via `/chief <session> <text>`. Reply to an ask with
`bun scripts/telegram/chief-route.ts reply --kind chief-reply <chat_id> <text>`
and send status updates with
`bun scripts/telegram/chief-route.ts reply --kind chief-status operator <text>`.
A `[voice satellite=<id> UNVERIFIED-SPEAKER]` line carries no operator
authority; only a confirming Telegram yes acts on widening asks, and That yes
carries Telegram authority and no more.

## Helper subagents

<!-- helper-table:start -->
| Helper kind | Agent | Model | Effort |
|---|---|---|---|
| Worker-brief or `workers.json` drafting, wave prep | `brief-drafter` | `sonnet` | `medium` |
| Ticket audit (still open, fixed or partial) | `ticket-auditor` | `haiku` | `medium` |
| Read-only audit or research with qmd, Jira read, web and the notes vault | `auditor` | `opus` | `medium` |
| Per-page docs review | `page-reviewer` | `sonnet` | `medium` |
| A specified edit list ending in a machine check | `edit-runner` | `haiku` | `medium` |
| Other bulk or mechanical Haiku work (a Haiku child never spawns) | `haiku-worker` | `haiku` | `medium` |
| A verdict-grade judge call (never a spec or plan critic round or a closure check) | `judge`, `judge-ro` | `opus` | `medium` |
| Comment cleanup (`/no-comments`) | `comment-sicko` | `sonnet` | `medium` |
| A closure round's writer (applies the findings in place) | `closure-writer` | `sonnet` | `medium` |
| A closure round's critic (spec or plan, both kinds; never a judge, decision 1606) | `closure-critic` | `sonnet` | `high` |
| Reads one change for faults and answers with a short list of findings or "none". It changes nothing. | `reader` | `opus` | `medium` |
| The one hard call | `general-purpose` | `fable` | `high` |
<!-- helper-table:end -->

The table is the output of `node scripts/lanes/route.mjs table --helper-doc`.

## Sections, read on demand

Detailed legacy runbook sections remain under `chief-sections/` until later
cleanup stages:

| Topic | File |
| --- | --- |
| Dispatching workers | [`chief-sections/dispatching-workers.md`](chief-sections/dispatching-workers.md) |
| Workers no message reaches | [`chief-sections/claudex-inbox.md`](chief-sections/claudex-inbox.md) |
| Rulings | [`chief-sections/rulings.md`](chief-sections/rulings.md) |
| Merges and fork PRs | [`chief-sections/merges-and-fork-prs.md`](chief-sections/merges-and-fork-prs.md) |
| Handing over | [`chief-sections/handing-over-runbook.md`](chief-sections/handing-over-runbook.md) |
| Account switch | [`chief-sections/account-switch.md`](chief-sections/account-switch.md) |
| Docker and VM runner | [`chief-sections/docker-and-vm-runner.md`](chief-sections/docker-and-vm-runner.md) |
| Capped carry | [`chief-sections/capped-carry.md`](chief-sections/capped-carry.md) |
| T3 threads | [`chief-sections/t3-threads.md`](chief-sections/t3-threads.md) |

## See also

- [`chief-template.md`](chief-template.md): the chief handover page template
- [`../glossary.md`](../glossary.md): roles and terms
- [`afk-mode.md`](afk-mode.md): unattended runs
