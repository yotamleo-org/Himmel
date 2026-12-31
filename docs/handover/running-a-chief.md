# The chief and its workers

A chief is one long-running Claude session that keeps several tickets moving
at once. You talk to the chief; the chief runs the workers.

`WAKE mon` means the Telegram monitoring group is down (`mon-down=<since>`
on the tick); inspect the bridge's `monitor/state` and monitoring bot/group
wiring. It wakes once per down streak and clears only after recovery.

## What the chief does

- It picks tickets from the queue and writes a brief for each one it starts.
- It starts one worker per ticket, each in a terminal window, worktree and
  branch of its own.
- It answers the workers' questions, and brings you the ones only you can
  answer.
- It checks every finished PR itself before it lets it merge: CI green at that
  exact commit, no open review threads, the required commit trailers.
- It hands itself over to a fresh chief when its turn or cache budget is spent,
  so a shift outlives any one session.
<!-- mem:7a7399f97076 -->
- Tell the chief to end every milestone report with a "Blocked on you" list:
  one clickable PR URL or absolute path per line plus the one action wanted.
  When nothing is blocked on you, the report leaves the list out entirely.
  "Held for your review" with no link is not enough.

The chief writes no code itself. Today the chief always runs from the himmel
clone, whichever repo its workers change.

## What workers do

A worker is one ticket, one worktree and one PR. It makes the change with
tests, has it read and judged, passes the check before the
upload (`pr-check-prepublish.sh check`; no push or PR without it), then
pushes and opens the PR. It reports to the chief at each milestone: live, a
question, ready, blocked, wrapped. When the chief gives it a GO it merges and
ends. The merge closes the ticket only when the PR's completion contract is yes
(`--contract yes`, which adds `--jira-transition`); a contract-no merge leaves
the ticket open for its remainder or owed proof.

## Parallel waves

The chief starts workers in parallel waves. A file that another worker or an
open PR also changes is shown beside the ticket and does not keep it off the
dispatch list. Each working tree still has one writer. The
later PR merges the latest main in, and its description says which conflicts it
resolved. `HIMMEL_FLEET_CAP` caps how many sessions run at once; a worker launch
past it is refused. A PR that conflicts with main and has no worker is flagged
`:dispatch-owed` in the tick, and the resume worker for it runs
`scripts/handover/merge-forward.sh` first.

## Your approval: the GO

A worker never merges on its own say-so. When it reports ready, the chief
re-checks the PR at that exact commit, and only then writes a GO file for that
one PR at that one commit. With the `auto_go` flag on (the default), the chief's
waiter hands each READY of a manifest worker to `auto-go.sh`, which runs those
checks and signs the GO itself when every one passes; any refusal arrives as
`ESCALATE auto-go <check>`. The chief first clears what the refused check names,
lifting a hold only on its owner's word. `auto-go.sh` stops at the first failed
check, and `go.sh` reads the holds again itself (a held or operator label, a
`merge-hold:` line) and refuses the GO while one stands (not for a `--fix-main-red`, `--take-back` or `--repo` GO, where the chief checks them itself). A brief that keeps the merge for the chief is no hold: the
chief signs and merges that PR itself.
A T3 thread worker's READY is always escalated: the chief merges that PR itself. A push after the GO needs a new one. The GO is
written on your authority: tell the chief to hold a PR, change a ticket's scope
or stop a worker, and it acts on that. Your rulings reach the chief from you
directly, in its terminal or from Telegram with `/chief <session> <text>`.

## Start one and hand it over

```bash
/chief new           # writes the chief's document, takes its lock, prints the launch line
/chief new --arm     # also schedules the launch for you
/chief next          # hands the shift to a fresh chief
```

Without `--arm`, paste the printed launch line, whole, into a terminal of its
own. With `--arm` the line is printed for information only: do not paste it,
or a second chief starts on the same document.

## Where the shift board is

The chief renders its board, one static page, from its own state and
re-renders it locally as it changes: the fleet against its cap, each worker's stage,
and what needs a decision. The same board shows on the Fleet page of
`himmelctl ui` when you start it with `HANDOVER_DIR` set. Both are in
[The local dashboard](../ui.md#the-chief-board-and-roadmap-tracker).

For a fixed list of well-scoped tickets you want done unattended in one
session, an AFK shift is simpler: [AFK (unattended) runs](afk-mode.md).

## For maintainers

The full runbook: starting, dispatching, rulings, merges and handing over, step
by step.

A chief is how a single operator keeps several tickets moving at once across
sessions that each forget everything at the end. What a chief, worker, judge,
relay, dependency chain, parallel wave, scheduled launch and side session *are* is defined once, in
[`../glossary.md`](../glossary.md); read that first if any of those words is
new. This page is how to run one.

`/chief new` starts one. `/chief next` hands it over to its successor.
For the sources, authors and licences behind the team's tools, see
[Credits](../credits.md).

## Who does what

- **You (the operator)** talk to the chief. It dispatches **workers**,
  one ticket per worker, and acts on their questions and on **judge** verdicts;
  it merges only on a GO file (merge approval) that it writes.
- Judges and relays serve the chief; neither holds GO or the nonce mint;
  only the chief does (the authority table is in the glossary).
- **Side session.** If you work in a side session of your own, hand the
  chief a ticket and a brief; never pass it a ruling by way of a relay. A
  ruling reaches the chief from you directly, or not at all.
<!-- mem:ace94451564b -->
- **Planning session.** A session that scopes an epic, writes its plan and runs
  its evals hands the whole epic to the chief and then closes. The chief
  reports in the normal flow: gate results as comments on the epic, operator
  calls in the "Blocked on you" list you tell it to keep, never back to the
  planning session.
  Before closing it, check that the plan is in the epic body, the eval
  artifacts are in the state repo (not a session scratchpad), the release
  versions are set, and the chief has been told it is the single writer.
- **Proofs that need a contributor's setup.** A proof that needs an environment
  we do not have, such as a Mac, is run by the outside contributor who has it.
  The chief asks in a comment on their pull request, or over the bot-to-bot
  bridge once it exists. A ticket waiting on such a proof names the contributor
  and the ask.

## Chief vs. `/afk-shift`

They look adjacent and are not interchangeable.

| | `/afk-shift` | chief |
|---|---|---|
| Shape | one session fans out N subagents inside itself | one session dispatches N *separate* sessions |
| Lifetime | one run, then done | a succession: each chief launches its successor |
| State | in-session | a handover document + a queue lock, survives the session |
| Children | subagents, no window of their own | headed sessions with their own worktrees and PRs |
| Rulings | none; the plan is fixed at fanout | RETASK channel, mid-flight, authenticated |
| Handover | none | `/chief next` writes the successor + a HANDOFF |

Reach for `/afk-shift` when you have a fixed list of well-scoped tickets
and want them done unattended. Reach for a chief when the work will need
decisions you cannot pre-write, or will outlive one context window.

## Starting one

```bash
/chief new                        # writes the doc, takes the lock, prints the launch line
/chief new --name night-chief     # a differently-named succession in the same bucket
/chief new --arm                  # also schedules it headed, on a signal file + deadline
/chief new --dry-run              # print what it would write, touch nothing
```

<!-- mem:5987b4cf9ea9 -->
**Keep the `-chief` suffix in a scoped name:** `--name roadmap-chief`, not
`--name roadmap`. The suffix is load-bearing. `chief-compact-reinject.sh`
re-injects the live state after a compaction only for a session whose
launch-time `-n` name ends in `-chief` (or the older `-console`), and `/rename`
does not change that name. A T3 thread has no `-n` name: there the record described
below decides, and without one a title that ends in `-chief` still counts. `new` and `next` refuse (exit 1) a name that is
not `chief` and does not end in `-chief`. A pre-rename `--name roadmap-console`
is mapped to `roadmap-chief`, and `next` on a `…-console.md` predecessor launches a
`…-chief.md` successor.

**A long live state is read, not printed.** Claude Code cuts the output of a
SessionStart hook over 10 KB to a 2 KB preview. When `## Live state` and
`## Compact instructions` together are over 9,000 bytes, the hook prints neither. It
names their lines in the chief's own doc, and the chief reads them before anything
else. Unlike a worker, the chief is not refused other calls until it has read them:
a check that failed by mistake would stop the whole fleet.

**In T3 Code, put your state file on record.** A T3 thread's title says nothing about
its file, so the thread names the file itself, once at the start and again when the file
moves (after a handover, for example):

```bash
bash scripts/handover/chief-kit/thread-doc.sh set --thread <own thread id> --doc <absolute path>
```

After a compaction, a resume and a fresh start the hook then prints one line with that
path and, when the file has a `## Live state` section, its first line and length. After a
resume or a fresh start a thread without a record hears nothing. After a compaction a chief
thread without a record is told so; a worker thread without one hears nothing. When the hook cannot tell which
thread it runs in, it says after a compaction that no file can be named. After a resume or a
fresh start it stays silent in that case too, so silence there does not prove that there is
no record. Set only your own thread's record: a direct call that names another thread is
refused, and so is one from a helper.

It then acquires the queue lock on that document and prints the
`release-token:` line. **That token belongs to the chief you are about to
launch**. Record it in the chief's first Results bullet, because releasing
the lock at wrap requires it. The chief *adopts* this lock; it does not
acquire a second one. (`new` takes the lock and then exits, so a chief that
tried to acquire again would be refused by its own startup lock.)

Without `--arm`, paste the printed `launch:` line **verbatim, including its `env -u …` prefix**. With `--arm`, `headed-arm.sh` launches the chief and the printed line is informational: pasting it as well starts a second chief on the same document. Why the prefix: the header of `scripts/handover/headed-arm.sh`.

The printed line is built by `launch_cmd` in `scripts/handover/chief/chief.sh` and is authoritative.

When the `console` profile opts into the bus, the `claude` call runs through
`chief-bus-exec.sh`, which registers and binds the session on the bus first.

`[1m]` is appended to the model only for the 4.6 family (`claude-opus-4-6`,
`claude-sonnet-4-6`); Opus 4.7+, Sonnet 5+, Haiku 5.5 and Fable run 1M natively
and non-Anthropic ids (`gpt-*`, `glm-*`, anything with a `/`) never take it
at all. `--autocompact` and the Opus 5.5 id need Claude Code 2.1.280 or
newer: a scheduled launch on an older CLI refuses and names `claude update`
(`bash scripts/himmel-update.sh` brings it current).

A chief wants a real TTY. A session launched without one exits at the first
idle cross-session message.

## ACTION ZERO

The template's first section. The chief runs it before anything else and
writes the result as its first Results bullet: who is alive (`ListAgents`),
what locks are held **at the handover root** (not just its own bucket; a
bucket sweep reports a false "no held locks"), the primary's head and remote,
`usage-preflight.sh`, the live worker processes, host load, and the kit path. Then
it records the lock token `new` printed (confirming with `queue-lock.sh
status` that the lock is held, and acquiring one only if it reports `free`)
and writes its own `LIVE` bullet (the predecessor is sent no LIVE).

It also opens a **Telegram inbox**: it creates
`<bridge root>/consoles/<session>.md` and watches it with its one event waiter,
`chief-kit/chief-wait.sh`, run with Bash `run_in_background` (no `Monitor` restart loop, so an idle chief takes no turns; a persisted read
cursor means a line appended while no waiter ran is delivered on the next
start; at-least-once, so a waiter killed mid-emit can repeat one line), so
the operator's `/chief <session> <text>` from
Telegram reaches the running chief with the operator's authority (rulings,
halts, new work) but never a permission or settings change and never a
skipped GO verification. The chief replies with
`bun scripts/telegram/chief-route.ts reply --kind chief-reply <chat_id> <text>`. A
status summary or a merge report that needs no answer is sent with
`bun scripts/telegram/chief-route.ts reply --kind chief-status operator <text>`, which goes
to the status group when one is set; an ask, a question or anything that needs an
answer keeps `chief-reply`. A `Needs you:` ask in your reply is posted for you by the
Stop hook with kind `chief-ask` (never post it yourself): it goes to the needs-you group when
one is set, else to the group `TELEGRAM_STATUS_CHAT_ID` names, else to the DM, and an answer
typed in either chat binds to it. A line tagged
`[voice satellite=<id> UNVERIFIED-SPEAKER]` carries no operator authority: the
chief acts directly only on status asks and narrowings, and turns anything
wider into a Telegram `voice asked: <X> — reply yes` that acts on a later
`[telegram from=...] yes`. That yes carries Telegram authority and no more, so
it never changes a permission or setting either. Operator-side
usage: [`../telegram-bridge.md`](../telegram-bridge.md#messaging-a-running-chief).

The waiter pages a worker's `SHIP-STEP` or `PAUSE-RISK` classifier denials (the PAGE block in the header of `scripts/handover/chief-kit/chief-wait.sh` has the rules), and a paged worker is **refused** on re-dispatch (`headed-arm-worker.sh` exits 14) until someone has looked and run `bash scripts/handover/chief-kit/ack-denial.sh <worker-label-or-doc>`; `--ignore-denials` overrides. Detail: [`../internals/enforcement.md`](../internals/enforcement.md#log-classifier-denialsh--classifier-denial-tap).

## Sections, read on demand

The rest of the runbook lives in `chief-sections/`. Read a section when its event happens; each file is the
original text moved verbatim, and every standing rule in it still binds (standing rule 18 is in Dispatching workers).

| When this happens | Read |
| --- | --- |
| You dispatch, re-dispatch or brief a worker (includes standing rule 18, the spec-signing rule) | [`chief-sections/dispatching-workers.md`](chief-sections/dispatching-workers.md) |
| A worker runs on a file-inbox lane (openrouter, deepseek) | [`chief-sections/claudex-inbox.md`](chief-sections/claudex-inbox.md) |
| An operator ruling, a scope change or a denied write (HOLD-ASK) arrives | [`chief-sections/rulings.md`](chief-sections/rulings.md) |
| A PR is ready to merge, or is a fork PR | [`chief-sections/merges-and-fork-prs.md`](chief-sections/merges-and-fork-prs.md) |
| You hand over, or start as a successor | [`chief-sections/handing-over-runbook.md`](chief-sections/handing-over-runbook.md) |
| The Claude login changes | [`chief-sections/account-switch.md`](chief-sections/account-switch.md) |
| Docker or the VM CI runner is the question | [`chief-sections/docker-and-vm-runner.md`](chief-sections/docker-and-vm-runner.md) |
| A ledger-bound capped carry or proof v2 comes up | [`chief-sections/capped-carry.md`](chief-sections/capped-carry.md) |
| The chief or a worker runs in a T3 thread (context wake, relay, author stamp, cheap-model ops, coordinator) | [`chief-sections/t3-threads.md`](chief-sections/t3-threads.md) |

## Signing designs in parallel

`bash scripts/handover/chief-kit/sign-launch.sh list` shows the READY-TO-SIGN designs that have no sign record, and
`launch --chief <doc> --manifest <file>` starts up to four signer sessions for them (`--max` goes to 8, `--keys K,K`
picks keys). Each key is checked by code first (sign-check, signer-check, the release from its fixVersion); a refusal prints
`SKIP <KEY> <reason>`, an operator-signed spec prints `OPERATOR <KEY>`, and neither costs a session. A key whose worker
documents hold different bullets prints `CONFLICT` and is never launched until one document is wrapped. While any worker
document cannot be read, `launch` prints `UNREAD <doc>` and `SKIP <KEY> unread` for every candidate and launches nothing,
because the unreadable document's keys, and so any conflict, cannot be known (`list` still judges the other documents). A key whose signer
doc is still live prints `LIVE`; one that ended `BLOCKED` prints `BLOCKED-HELD` with the bullet's text until its files change
or you pass `--retry <KEY>`; one that ended `WRAPPED` without a signature prints `WRAPPED-UNSIGNED` and stays with you.
Each signer's row leaves the fleet manifest once its end state is reported. Run `launch` again on each signer's WRAPPED
wake to fill the freed seat. What the signer fence does not hold is recorded in one ceilings row and its residual ticket.

## Helper subagents

The chief's own helper subagents (`Agent` dispatches inside the chief session)
follow the same policy: raise *effort* before tier, and name the model per
helper kind.

<!-- helper-table:start -->
| Helper kind | Agent | Model | Effort |
|---|---|---|---|
| Worker-brief or `workers.json` drafting, wave prep | `brief-drafter` | `sonnet` | `medium` |
| Ticket audit (still open, fixed or partial) | `ticket-auditor` | `haiku` | `medium` |
| Read-only audit or research with qmd, graphify, Jira read, web and the notes vault | `auditor` | `opus` | `medium` |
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

The table is the output of `node scripts/lanes/route.mjs table --helper-doc`: write it again when an agent file or a
router row changes.

## See also

- [`chief-template.md`](chief-template.md): the chief's operating contract
- [`t3-lane-chief-brief-template.md`](t3-lane-chief-brief-template.md): launching a chief in a T3 thread
- [`chief-handoff-template.md`](chief-handoff-template.md): the handover skeleton
- [`worker-brief-template.md`](worker-brief-template.md): what a dispatched worker gets
- [`afk-mode.md`](afk-mode.md): the unattended-pipeline alternative
- [`../internals/retask-channel.md`](../internals/retask-channel.md): authenticated re-tasking
- [`../internals/lane-calibration.md`](../internals/lane-calibration.md): tiers, effort, wake-up budget
