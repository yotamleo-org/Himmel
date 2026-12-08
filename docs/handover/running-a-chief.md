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
- It hands itself over to a fresh chief before its context fills, so a shift
  outlives any one session.
<!-- mem:7a7399f97076 -->
- Tell the chief to end every milestone report with a "Blocked on you" list:
  one clickable PR URL or absolute path per line plus the one action wanted.
  When nothing is blocked on you, the report leaves the list out entirely.
  "Held for your review" with no link is not enough.

The chief writes no code itself. Today the chief always runs from the himmel
clone, whichever repo its workers change.

## What workers do

A worker is one ticket, one worktree and one PR. It makes the change with
tests, reviews it with `/pr-check`, opens the PR, and reports to the chief at
each milestone: live, a question, ready, blocked, wrapped. When the chief gives
it a GO it merges, closes the ticket and ends.

## Parallel waves

The chief starts workers in parallel waves. A file that another worker or an
open PR also changes is shown beside the ticket and does not keep it off the
dispatch list. While workers run, each file still has one writer at a time. The
later PR merges the latest main in, and its description says which conflicts it
resolved. `HIMMEL_FLEET_CAP` caps how many sessions run at once; a worker launch
past it is refused.

## Your approval: the GO

A worker never merges on its own say-so. When it reports ready, the chief
re-checks the PR at that exact commit, and only then writes a GO file for that
one PR at that one commit. A push after the GO needs a new one. The GO is
written on your authority: tell the chief to hold a PR, change a ticket's scope
or stop a worker, and it acts on that. Your rulings reach the chief from you
directly, in its terminal or from Telegram with `/chief <session> <text>`.

## Start one and hand it over

```bash
/chief new           # writes the chief's document, takes its lock, prints the launch line
/chief new --arm     # also arms the launch for you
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
relay, dependency chain, parallel wave, arming and side session *are* is defined once, in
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

## Chief vs. `/afk-shift`

They look adjacent and are not interchangeable.

| | `/afk-shift` | chief |
|---|---|---|
| Shape | one session fans out N subagents inside itself | one session dispatches N *separate* sessions |
| Lifetime | one run, then done | a succession: each chief arms its successor |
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
/chief new --arm                  # also arms it headed, on a signal file + deadline
/chief new --dry-run              # print what it would write, touch nothing
```

`new` resolves your handover root through the shared resolver (`HANDOVER_DIR`,
else `<repo>/handovers`) and your bucket the same way the handover skill does,
then writes `<root>/<user>/<bucket>/<PREFIX>-nextleg-<date>A-chief.md` from
[`chief-template.md`](chief-template.md). A second `new` on the same day
writes `…B-chief.md`; it never overwrites.

<!-- mem:5987b4cf9ea9 -->
**Keep the `-chief` suffix in a scoped name:** `--name roadmap-chief`, not
`--name roadmap`. The suffix is load-bearing. `chief-compact-reinject.sh`
re-injects the live state after a compaction only for a session whose
launch-time `-n` name ends in `-chief` (or the older `-console`), and `/rename`
does not change that name. `new` and `next` refuse (exit 1) a name that is
not `chief` and does not end in `-chief`. A pre-rename `--name roadmap-console`
is mapped to `roadmap-chief`, and `next` on a `…-console.md` predecessor arms a
`…-chief.md` successor.

It then acquires the queue lock on that document and prints the
`release-token:` line. **That token belongs to the chief you are about to
launch**. Record it in the chief's first Results bullet, because releasing
the lock at wrap requires it. The chief *adopts* this lock; it does not
acquire a second one. (`new` takes the lock and then exits, so a chief that
tried to acquire again would be refused by its own startup lock.)

Without `--arm`, paste the printed `launch:` line **verbatim, including its
`env -u …` prefix**. With `--arm`, `headed-arm.sh` launches the chief and the
printed line is informational: pasting it as well starts a second chief on the
same document.
That prefix is load-bearing, not decoration: you are almost always pasting into
a terminal that was itself spawned from a claude session, and it clears the
`CLAUDE_CODE_CHILD_SESSION` / `CLAUDE_PID` / `CLAUDE_CODE_SESSION_ID` variables
that shell inherited, plus the `CLAUDE_CODE_MESSAGING_SOCKET` / `_TOKEN` pair
and `CLAUDE_JOB_DIR` (it also unsets `NO_COLOR`): a session that keeps them
answers to the name of the session that launched it. A chief that keeps the first three writes no transcript and gets
`UNKNOWN` from `scripts/context-fill.sh --percent`, which is the signal its
own handover contract runs on. Trimming the line to just
`claude …` silently recreates that failure.

Finally it prints the launch line. Without `--arm`, run it in a terminal of its
own. The printed line is authoritative; its shape is:

```text
cd <himmel checkout> && { bash <checkout>/scripts/handover/chief/record-launch.sh <session-name> <context> <source> <autocompact>; \
    env -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID \
    -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR \
    CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 \
    claude --settings <console profile file> --model '<model>' [--mcp-config <file> --strict-mcp-config] \
    --append-system-prompt-file <checkout>/docs/handover/chief-adhd-brief.md \
    --autocompact <autocompact> -n <session-name> "load <doc> and continue"; }
```

When the `console` profile opts into the bus, the `claude` call runs through
`chief-bus-exec.sh`, which registers and binds the session on the bus first.

`[1m]` is appended to the model only for the 4.6 family (`claude-opus-4-6`,
`claude-sonnet-4-6`); Opus 4.7+, Sonnet 5+, Haiku 5.5 and Fable run 1M natively
and non-Anthropic ids (`gpt-*`, `glm-*`, anything with a `/`) never take it
at all. `--autocompact` and the Opus 5.5 id need Claude Code 2.1.280 or
newer: an armed launch on an older CLI refuses and names `claude update`
(`bash scripts/himmel-update.sh` brings it current).

Chiefs default to 1m context with `--autocompact auto`
(a chief exemption). Both `chief new` and `next`
accept `--context 1m|standard`, which overrides the environment and default.
Use `--context standard` or `CHIEF_CONTEXT=standard` in the launching shell
to opt down to `--autocompact 200000`. The printed launch line and armed
launch use the same resolved choice. Fable-family models retain their existing
handling: the CLI strips `[1m]`, so the suffix is not applied; autocompact still
is. Workers and non-chief arms keep their standard default.

A chief wants a real TTY. A session launched without one exits at the first
idle cross-session message.

<!-- mem:8d69de351916 -->
A chief armed with `arm-resume.sh` to survive a reboot is itself launched by
`at`: its stdin is the deleted at spool file (`ls -l /proc/<pid>/fd/0` shows
it). Its first job is to hand off to a headed chief via
`scripts/handover/headed-arm.sh`, before it launches any worker; otherwise the
first worker `LIVE` or `READY` message is the idle message that ends it.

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
`chief-kit/chief-wait.sh`, run with Bash `run_in_background` (no `Monitor` re-arm loop, so an idle chief takes no turns; a persisted read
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

The same waiter records a **denial page** when a worker's classifier denials
reach `SHIP-STEP` or `PAUSE-RISK`. The page carries the worker label, count and
class, and nothing else. A "Classifier unavailable" denial is the classifier
failing under load, so it never counts toward a class.

A page still un-acked after 30 minutes, whose worker has made no doc write or
commit since, wakes you with `WAKE denial-stuck <worker> <class> …`. The
operator is paged only if it is still parked 30 minutes after that wake. If the
waiter cannot write the wake record at all, it pages the operator at once instead.

A paged worker is **refused** on re-dispatch (`headed-arm-worker.sh` exits 14)
until someone has looked and run
`bash scripts/handover/chief-kit/ack-denial.sh <worker-label-or-doc>`;
`--ignore-denials` overrides. The one exception is a page whose denials were
all "Classifier unavailable": the waiter acks it itself once the worker commits
after it. It does this only when the denial log it read reaches back 5 minutes or
more past the page's classing window. Detail:
[`../internals/enforcement.md`](../internals/enforcement.md#log-classifier-denialsh--classifier-denial-tap).

## Dispatching workers

**Pre-dispatch trust-path check:** trace the planned scope and
list the trust paths it will plausibly need (shared libraries, hooks, launchers,
settings, or guardrail inventories). Put the exact paths, permitted operations,
and exclusions in the initial brief, with the operator's up-front scope grant.
If that grant is missing, narrow the task or obtain it before dispatch; a
chief cannot manufacture operator permission. The brief grants task scope,
not a bypass of the worker's tool-permission envelope. In particular, an auto-mode
worker's mid-flight inbox EXPANSION may be refused by the classifier and needs
operator confirmation in-window, even with a valid RETASK token. Do not use
repeated inbox revisions as a workaround; see
[`../internals/retask-channel.md`](../internals/retask-channel.md).

When drafting the brief's **Ship:** item, spell the attestation trailers'
grammar rather than paraphrasing it: the token is the FIRST word after the
colon: `Platforms tested: <os>`, `Security reviewed: manual — <what you
checked>` (or `claude-code-security-review` / `pr-review-toolkit` / `ad-hoc`
in place of `manual`). A paraphrase the worker copies faithfully is how a
non-conforming trailer reaches the pre-push gate.

**Search before you write the brief's Prior art line.** Workers and
judges inherit that line, and chiefs searched the notes in 19 % of sessions and
the graph in 7 % (the measured baseline). Run `bash <primary checkout>/scripts/lib/qmd-bounded.sh query -c jira-himmel "worker brief Prior art"`
(tickets and PRs), the same with -c luna (specs, audits, decisions) and
`bash <primary checkout>/scripts/graphify/worker-graph.sh explain "worker-graph.sh"` (structure). Those quoted words are an
example: put this ticket's topic and symbol there. A bare
`qmd` search is refused and a bare `graphify` call fails in a worktree. Cite
pointers with their source, never your conclusion; nothing found is
`none found (<the query you ran>)`, and a miss is unproven. `chief-template.md` names the
search under Dispatching a worker. Name the same route in the brief of any
subagent you send looking for knowledge (for example
bash <primary checkout>/scripts/lib/qmd-bounded.sh query -c luna "worker brief Prior art"): a subagent inherits no
search step and has hit a missing tool error on the connected route. Send each search as its own tool call, with no other call in the same response: a call sent beside one that a hook rewrites is refused unrun. A salus-marked repo searches
nothing: no route in its brief, and no search on its ticket's words.

The chief writes a brief from
[`worker-brief-template.md`](worker-brief-template.md) and launches it headed:

```bash
since=$(date +%s)
setsid nohup bash scripts/handover/chief-kit/headed-arm-worker.sh --profile worker-impl \
  --fleet <chief doc stem>.fleet.json <session-name> <brief> <signal-file> <deadline-epoch> <log> <model> \
  >>"<log>.launcher.out" 2>&1 &
bash scripts/handover/chief-kit/launch-confirm.sh --since "$since" <session-name> <log>
```

Run the `launch-confirm.sh` call with a Bash tool timeout of at least 250000 ms: its window is 240 s, and the tool's
default 120 s would end it first.

The launcher writes the signal file itself once the launch passes its checks; a launch that cannot write it is refused with a `LAUNCH-REFUSED` line.

`--fleet` names the chief's own manifest. Without it, a managed worker is
refused as `managed worker has no manifest reference`, or, when several
chiefs' manifests list the doc, as `worker has multiple manifest references;
explicit locator required`. With `--fleet`, a doc that another chief's
manifest still lists for a worker that has not wrapped is refused as
`unknown legacy family ownership`. Every refused or failed launch leaves one
`LAUNCH-REFUSED <session> <reason>` line in `<log>`. The line also goes to your
chief inbox, which wakes the waiter. The full stderr is in
`<log>.launcher.out`. `--dry-run` runs the same worktree check and, without
writing anything, the same fleet admission a real launch makes before it
claims a slot: the manifest reference, a paused fleet, and a family that
already owns the worker or ticket. A dry run that passes these checks means
the real launch passes them too. The launcher opens each attempt with a `LAUNCH-START` line in `<log>`
and closes an exit-0 attempt with `LAUNCH-OK`. `launch-confirm.sh` reads only
the attempt that started at or after `--since`, the epoch taken just before
the launch, so an earlier attempt or session never decides it. It waits up to
240 s by default (`--secs` sets it; the waiter's relaunch of a silent worker passes 60), since a managed launch
runs two fleet admissions and each can wait its turn for the admission lock, for that attempt to end `LAUNCH-OK` with a claude session named
`<session-name>` running. It prints `LAUNCH-CONFIRMED <session> pid=<pid>`, or exits 1
with a `LAUNCH-UNCONFIRMED` line on stderr, in the log and in your inbox. Never
report a worker as running until it confirms.

A launch whose brief's `Writes:` paths overlap a live hold is refused before
anything is armed: `headed-arm.sh` exits 2, writes the holder line and the grant
text to the worker log, and appends a `BLOCKED launch ... refused, not armed`
bullet to the brief, which `tick.sh` surfaces. The generated launcher keeps
stderr in `<stem>.launch.out`.

Three rules govern the fan-out. **A shared file is shown, not held:**
`next-dispatchable.sh` lists the ticket and prints `# overlap <KEY> <file> with
<holder>` under it; the later PR merges the latest main in, and its description
says which conflicts it resolved. **Single-writer** while workers run: many
readers but exactly one writer per artifact, so a launch whose `Writes:` overlap
a live hold is refused, as above. And **every dispatch names an
explicit model**: an unnamed one draws on the scarcer parent quota. Tier and
effort guidance, including the chief's own wake-up budget, is in
[`../internals/lane-calibration.md`](../internals/lane-calibration.md).

**What is not ready to launch.** When you need to see why open tickets cannot be
launched, run `chief-kit/not-ready.sh --doc <chief doc> --keys <file with one
ticket key per line> --version <version>`. It prints one reason per ticket from
the dispatcher pass your tick keeps and the other launch checks. It is
read-only and runs no dispatcher pass; with no usable pass it prints one banner
line and no per-ticket reason.

**A core ticket builds only after a signed minerva spec.**

- **What core means.** The operator's definition: the ship loop, the chain a
  ticket travels from filing to merge. That is the chief, how versions are
  kept, how work is split, and the workers. Core is not "everything
  important". The files are listed in `scripts/ci/core-paths.txt`: the dispatch
  and launch gates (`gen-briefs`, `next-dispatchable`, `headed-arm-worker`,
  `brief-lint`), merge and GO (`merge-on-green.sh`, `go`, `auto-go`,
  `ready-check`, `verdict-go`, the `pr-check-*` and `review-round` scripts), the
  release engine under `scripts/jira/src/release/` with `core-paths.txt` itself,
  the bus plugin and the handover libraries (`handover-path`, `flags`), the hook
  library and `.claude/settings.json`, `queue-lock.sh`, and minerva (its skill,
  command, spec-gate and trace-lint scripts and critic hook). A ticket is core
  when its brief's Writes match that list, or when it carries the Jira label
  `core`.
- **Renames and bulk changes.** A rename or bulk-mechanical change that
  touches a core path is neither core nor not-core by default. It reads
  `REVIEW`, and you or a judge rule it case by case, per slice.
- **Where a signed spec lives.** The spec lives in the state repo bucket,
  `specs/designs/<KEY>-<slug>-<date>.md`. You, the chief, sign it after the
  critic rounds, unless the operator marked it as his (see "Who signs a spec"
  below): `jira release operator spec <release> --keys <K,…> --spec <file>
  --verdict <file> --verdict <file> --decision <n> --verbatim-file <f>`. The
  operator signs his own with `--signer operator --words "<his exact words>"`
  in place of `--verbatim-file`. The two `--verdict` files are the last-round critic
  returns minerva saved beside the spec, `<spec>.critic-spec-r<n>.md` and
  `<spec>.critic-plan-r<n>.md`. Pass the spec's plan as `--plan <file>` (in
  `specs/designs/` or `specs/plans/`): the trace lint reads each invariant's
  test from it, and the signed row records its path. A spec with I<n> invariant
  lines is refused without `--plan` (or with the spec as the plan). Editing the spec afterwards voids the
  signature until you re-sign with `--supersedes O-<id>`.
- **Frozen nonblocking findings.** Existing `CLEAN` and inline-disposition paths
  stay available. If the residual-disposition check fails, both `release operator
  spec` and `release operator spec-review` automatically try verified capped
  carry. Supply one key, canonical `--spec <file>`, an explicit distinct canonical
  `--plan <file>` and both actual latest paired SPEC/PLAN `--verdict` returns at
  their canonical paths. `spec` keeps its usual approval/decision and verbatim
  evidence; `spec-review` remains a review record, not a signature.
  Each findings-bearing kind must have reached its refused cap; only minor/medium
  residuals with required genuine artifact seals and no blocking/critical tags qualify. Open historical
  operator-critical findings still need their operator ruling. Under-cap findings
  use remaining normal rounds; missing, incompatible or refused verification stays
  refused. Hold partial semantic review coverage for its owner: provenance checks
  do not prove the review was adequate. Keep frozen bytes unchanged, including when
  there are zero inline dispositions; do not reset rounds or fabricate `CLEAN`.
  The existing permission fences, lints and approvals still apply.
  `bun scripts/telegram/chief-route.ts capped-fold --key <KEY> --spec <spec> --plan
  <plan> --spec-return <latest SPEC return> --plan-return <latest PLAN return>` is
  a read-only diagnostic whose JSON grants no authority or coverage repair. The
  recording checkout needs current Bun (`.bun-version`), compatible Jira source
  and built dist, and verifier dependencies. Retain it while signatures depend on
  it: file, ledger, manifest, decision-mtime or decision filename selection drift can
  stale the record. The build brief carries residuals with full provenance; Ticket
  coverage treats `spec:F1` and `plan:F1` separately. A signature of two or more keys, or of a one-key spec the
  shipped verifier refuses, is the separate v2 route: see "Ledger-bound capped carry (proof v2)" below, and do not use
  it for a real signing yet.
- **The two checks.** `jira release spec-check <KEY…>` prints `SPEC ok`,
  `SPEC-STALE` (the file changed since signing), `NO-SPEC`,
  `SPEC-NEEDS-OPERATOR <K> <spec> <row> <record>` or
  `SPEC-SIGNER-UNKNOWN <K> <row> <why>` per key. `jira
  release core-check --paths <p,…> --key <K…> [--change-class rename|bulk]
  [--docs-only] [--mirror <dir>]` prints one line per key: `CORE`, `REVIEW`,
  `BYPASS <K> <kind> <reason>`, `UNKNOWN` (no mirror file for the key) or
  `NOT-CORE`. A core path makes every key core; the `core` label makes only
  its own key core. `--paths` takes repository-relative files or directories
  and refuses a glob, an absolute path or one outside the repository;
  `--mirror` defaults to the `JIRA_PROJECT_KEY` mirror. core-check stops
  when the list matches more than 2 % of tracked files. If core really has to grow, re-run it with
  `--widen-reason <why>`, and the reason is printed with the verdict.
- **Bypasses.** core-check prints `BYPASS` for a design worker (core by label
  only, with `--docs-only`), an emergency (a Bug at Highest or Blocker, or a
  `red-main` or `regression` label), a Bug, a key in an operator
  `core-bypass` record (`jira release operator core-bypass <R> --keys <K,…>
  --decision <n> --verbatim-file <f>`), and a key in the in-flight snapshot
  (`jira release operator core-snapshot <R> --keys-file <f>`, written once,
  when the gate became permanent). Both records are read from every declared
  release. There is no free-text bypass. An operator `core-bypass` does not
  count for a key whose signer was the operator at the time of the bypass record (see
  "Who signs a spec" below), and none counts while the signer records cannot be
  read. The newest bypass that is left counts. The emergency, Bug and snapshot
  bypasses hold whoever signs.
- **Who signs a spec.** `spec-signer` records in every declared release say
  whether the chief's signature counts. A record with keys marks those keys as
  the operator's (`signer: operator`) or lifts the mark (`signer: chief`). A
  record without keys sets the station default from its time on. For a key, its
  own newest record decides. A sub-task with no record of its own takes its
  parent's mark from the Jira mirror. Otherwise the station default in force when
  the row was signed decides, and with none the chief signs. A mark also counts
  for rows signed before it. With no `spec-signer` record, every answer is as
  before.
  - **`SPEC-NEEDS-OPERATOR`.** A fresh `spec` row the operator did not sign
    reads this line when the key's signer is the operator. A row found through
    a sub-task's parent is judged by the parent's signature. The last field is
    the governing record.
  - **The covered-tickets rule.** A row covers its own keys and the tickets
    its spec's header names: the front matter's `tickets:` line, and the
    `- Ticket(s):` and `Key(s):` lines before the first `## ` heading. When a
    covered ticket is marked, the chief's row reads `SPEC-NEEDS-OPERATOR` for
    every key it signs. It still counts if that ticket's own newest fresh row
    is the operator's signature over the same spec bytes.
  - **`SPEC-SIGNER-UNKNOWN`.** A chief row reads this when the records cannot
    be read. That happens when a declared release's key does not load, when its
    `operator.jsonl` does not verify, or when a parent step is needed for a key
    missing from the mirror. A `spec-review` row is never checked for a
    signer.
  - **Recording who signs.** Only the operator's words set a record:
    `jira release operator spec-signer <release> --signer chief|operator
    [--keys <K,…>] --decision <n> --words "<his exact words>" [--mirror-root
    <dir>]`. The words must sit in the decision's verbatim file outside a chief
    gloss and name every key (the full key or its bare number; a PR number, a
    decision number, a version or a path does not count). With `--keys` and
    `--signer operator` it marks the keys; with `--signer chief` it lifts the
    mark. Without `--keys` it sets the station default; a station default of
    `chief` needs words holding both "chief" and "sign". A lift needs a decision
    newer than every record of the key and its parent, and a station `chief`
    record one newer than the newest station record. A mark is never refused
    for its decision. Running the same record again prints the existing row.
    A worker cannot write a record: the operator fence refuses it.
  - **What a mark tells the operator.** Before the row is written the
    operator gets a Telegram line with his words. For a mark it names every
    live, fresh spec row the mark voids, with the keys you signed in each
    (`K mark voids O-<id> for <keys>`, or `K mark voids no signature`), and an
    emergency bypass the key holds (`K bypassed (<kind>): the mark does not
    bind while it is`); the same lines print on stdout. A lift or a station
    `chief` record whose alert fails is not written; a mark, or a station
    `operator` record, is written with a `WARN`.
  - **The refusals when you sign.** `operator spec` refuses your signature
    while a ticket the row covers (its `--keys` and its spec's header tickets)
    is at `operator` and the operator does not sign it in that row. A marked
    key, a header ticket that is marked and the station default each get their
    own message, with the operator's signing command and the lift or station
    command. So a mark binds the whole spec: your signature for slice keys
    alone, on a spec whose header names a marked ticket, is refused. The
    keep-every-key and held-key rules (`scripts/jira/src/release/spec-sign.ts:396-407`)
    run first, then the signer state; an unreadable state refuses every
    signature, yours and his.
  - **The operator's signature.** `operator spec ... --signer operator
    --decision <n> --words "<his words>"` signs as the operator the keys his
    words name (the row's `operator_keys`); any other key in the row is yours.
    For a key at `operator` the decision must be newer than every record of the
    key, its parent and the station default in force. He gets a Telegram line
    naming his keys and the ones you signed; if it fails, no row is written.
  - **The alert seams.** The alert runs `scripts/handover/chief-kit/spec-signer-alert.sh`
    for 30 seconds at most. It is refused, and nothing is written where it
    must succeed, while `MERGE_BLOCK_ALERT_CMD`, `TELEGRAM_ACCESS_PATH` or
    `BRIDGE_ROOT` is set and `HIMMEL_TEST_FIXTURE` is not `1`.
  - **The copy to the operator.** After your signature row is written and the
    lock is released, `operator spec` runs `scripts/handover/chief-kit/spec-cc.sh`
    for 60 seconds at most, and the operator gets a copy of the spec. It sends
    the minerva page (`<spec without .md>.html`) only when the row's SPEC critic
    return seals it with a `CONTENT-SHA256` line and the page on disk still
    hashes to it; the page goes to the spec-copy group beside its text line, or
    to his direct chat when no spec-copy group is set, and the line says which.
    Without a sealed page one text line names the spec path, its hash and why
    no page went. His own signature sends no copy. A failed or hung copy never
    blocks or undoes the signature: the command prints `WARN spec copy not sent`
    with the resend command and exits 0. Run that line to resend.
  - **`signer-check`.** `jira release signer-check <K…> [--spec <file>]
    [--mirror <dir>]` prints, per key, `SIGNER <K> chief|operator <record
    id|default>`, `SIGNER <K> operator <record id> via <V>` (the key's chief
    row covers a marked V, or with `--spec` the spec's header names V at
    `operator`), or `UNKNOWN <K> <why>`. It is read-only and exits 0.
  - **The tracker.** `tracker.py` asks `signer-check --spec <spec>` once for
    each unsigned critic-ready spec that carries no operator-critical marker.
    A key at `operator`, a `via` line included, is listed under Waiting on
    you, not Chief owes; an `UNKNOWN` key stays where it was, its reason in
    the row. For the open keys with a `spec` row it asks `spec-check` once: a
    `SPEC-NEEDS-OPERATOR` line is listed under Waiting on you, naming your
    signature that does not count; a `SPEC-SIGNER-UNKNOWN` line is listed
    under Chief owes with its why. A call that exits other than 0 (or 1 for
    `spec-check`, which exits 1 whenever a key is not `SPEC ok`) or prints no
    line for a key is named `release signer-check unread` or `release spec-check
    unread` in the Waiting on you header, and its rows stay where they were.
  - **What a mark does not stop.** A worker already launched on your
    signature, and that worker's merge. `spec-check` is read at dispatch and
    launch only (`gen-briefs.py`, `brief-lint.sh`, `next-dispatchable.sh`; no
    merge gate reads it), so halt such a worker yourself when the operator
    asks.
  - **Standing rule 18, whole.** The chief signs specs after the critic
    rounds; send the operator only a spend grant, a ToS or account change,
    public policy, a reversal of his own ruling, a change to a `CLAUDE.md`
    rule, relaxing a guard, or a spec he marked as his to sign. The mark is one
    of seven; the other six still go to him.
  - The core paths are the dispatch and launch gates
    (`scripts/ci/core-paths.txt:15`) and the release engine
    (`scripts/ci/core-paths.txt:21`) among the others listed above.
- **The gate is enforced, with no flag.** `gen-briefs.py` refuses a core
  worker with no `SPEC ok`, `next-dispatchable.sh` lists such a ticket as a
  `DESIGN` row, and `brief-lint.sh` (run at every launch, even one that skips
  the prior-art check) refuses any brief whose title names a key that `core-check`
  answers `CORE` for without a `SPEC ok` from `spec-check`. `core-check` classifies
  by the brief's `Writes:` paths (every Writes line is read); a brief with no usable
  path is classified by the file paths its ticket names in the Jira mirror. A
  ticket carrying the core label stays `CORE` unless the brief's own `Writes:` line
  names only docs paths (a design worker, `BYPASS design`); a ticket-derived path never
  makes one. An absolute path under the handover root counts as a docs-or-state
  path, never as a core path. A judge brief launched with `--judge` skips the rule
  (it writes nothing); a judge brief without the flag is gated like any keyed
  brief. A line written into
  the brief itself passes nothing, and a Results bullet alone exempts nothing: an
  in-flight key passes only through the `core-snapshot` record, with one
  exception. A relaunch of a brief that has run (its own Results bullet or, for a
  `-RESUME.md` successor, the one predecessor's) passes a `BYPASS-NEEDS-SPEC` key
  when an open pull request on the repository's GitHub origin names the key in
  its title. `brief-lint.sh` makes one bounded `gh pr list` read for it, prints
  `relaunch-exempt` and logs it to `core-gate.jsonl`; the spec is still owed. A
  fresh brief for the key stays refused. When that read fails the refusal says so;
  `arm-resume.sh --tier worker` skips this gate, so use it only after confirming
  by hand that the doc has run and an open PR names the key, never for a fresh
  brief. A `gen-briefs.py` orphan resume of such a key stays refused, so relaunch
  the worker's own ran doc with `headed-arm-worker.sh` instead. A `BYPASS` key
  is printed as `bypass=<class>` and logged to `core-gate.jsonl` beside the
  brief. Run a minerva worker for each `CORE` key without `SPEC ok`.
- **The minerva design worker launches on a key with no spec.** The
  brief for that minerva worker carries the line `> **Design leg:** minerva`,
  spelled exactly so, and a `Writes:` line that names the `.md` files of the
  state repo's `specs/` folder (and, beside an absolute spec, that spec's own
  minerva files, below). Each file is either relative to the bucket,
  such as `specs/designs/<KEY>-<slug>.md` or `specs/plans/<KEY>-<slug>.md`,
  or an absolute path under the handover root. `brief-lint.sh` then reads the
  brief as a design worker. A key that is core only because of its label gets
  `BYPASS design`, shown and logged like any other bypass, whatever paths the
  ticket names. If any other token is on the `Writes:` line, such as a repo
  file or a word of prose, the marker brief is refused outright. A build brief
  never carries the marker, so it still needs `SPEC ok`. Without the marker, a
  `specs/` token is not a path, and the ticket's own paths decide.
- **A design worker's `Writes:` line also names its spec's minerva files.**
  `gen-briefs.py` adds them itself, after the core gate, for every absolute spec
  under `specs/design`, `specs/designs` or `specs/spec` on a design worker: the
  `<stem>.estimate.json`, the `<stem>.html` page, the plan in `specs/plans/`, and
  the spec and plan critic returns r1 to r6 beside the spec. So a design worker's
  `scope` text need not list them and should not say "spec and plan only": a
  `> **Minerva files:**` line right after the `Writes:` line tells the worker they
  are part of its Writes. `brief-lint.sh` and `gen-briefs.py` fold those exact names
  out of the docs-only test, so a ticket may name them too and the worker stays a
  design worker; any other `.json` or `.html` still makes it a build worker. Siblings fold
  only beside an absolute spec path under the handover root: next to a
  bucket-relative spec, a sibling still refuses the `Design leg: minerva` brief.
  A spec that keeps its estimate under another name, the `specs/<KEY>/` layout and a
  round past r6 are not added; those still cost one ask to the chief.

The chief's own helper subagents (`Agent` dispatches inside the chief session)
follow the same policy: raise *effort* before tier, and name the model per
helper kind.

| Helper kind | Agent | Model | Effort |
|---|---|---|---|
| Worker-brief or `workers.json` drafting, wave prep | `brief-drafter` | `sonnet` | `medium` |
| Ticket audit (still open, fixed or partial) | `ticket-auditor` | `haiku` | `medium` |
| Read-only audit or research with qmd, graphify, Jira read, web and the notes vault | `auditor` | `opus` | `high` |
| Per-page docs review | `page-reviewer` | `sonnet` | `medium` |
| A specified edit list ending in a machine check | `edit-runner` | `haiku` | `medium` |
| Other bulk or mechanical Haiku work (a Haiku child never spawns) | `haiku-worker` | `haiku` | `medium` |
| A verdict-grade judge call (never a spec or plan critic round or a closure check) | `judge`, `judge-ro` | `opus` | `high` |
| Comment cleanup (`/no-comments`) | `comment-sicko` | `sonnet` | `medium` |
| A closure round's writer (applies the findings in place) | `closure-writer` | `sonnet` | `medium` |
| A closure round's critic (spec or plan, both kinds; never a judge, decision 1606) | `closure-critic` | `sonnet` | `high` |
| The one hard call | `general-purpose` | `fable` | `high` |

Dispatch a helper by its agent name (`subagent_type`) and still pass its
`model`. The dispatch guards read the call's `model`, not the frontmatter, so
`edit-runner` without `model: haiku` loses the Haiku exemption in
`guard-implementor-dispatch.sh`. A named agent's row matches the `model:` and `effort:` lines in its
`.claude/agents/<name>.md` frontmatter (`test-guard-agent-model.sh` checks it).
Only the hard-call row of this table stays on `general-purpose`. A spec or plan critic round or a closure check is not a judge call: dispatch it as `general-purpose` on `sonnet` at high, its prompt opening `ROUTE: critic-spec` or `ROUTE: critic-plan` (minerva Stage 2 and Stage 4); `guard-agent-model.sh` denies one sent as `judge` or `judge-ro` on any model. The Fable deny in
`guard-agent-model.sh` reads the dispatch's `model`, so a `model: fable` agent
definition would skip the `ESCALATION:` check. Pass `model: fable` and the
`ESCALATION:` line on each such dispatch.

**The route line (decision 1618).** An untyped or `general-purpose` helper's prompt
opens, on its first line, `ROUTE: <kind>`, and the call carries that kind's model and
effort (pass the effort on the call where the Agent tool offers it): `research` and
`draft` on `sonnet` at medium, `implement` on `sonnet` at medium, `review` on `sonnet`
at high, `audit` on `opus` at high, `docs`, `critic-spec` and `critic-plan` on `sonnet`
at high (while the spec critic's class is open, a `critic-spec` call on `opus` under the
class ruling below also passes). A hard call's first line is `ROUTE: hard-call tier-line:operator-ruling:
<reason>`, with its `ESCALATION:` line below. A named agent needs no ROUTE line. The
`TIER:`, `EFFORT:` and `ESCALATION:` lines described here go below the ROUTE line.
A non-judge dispatch on an Opus model that sets effort to `high`, `xhigh` or `max` with no
`EFFORT: <reason>` (or `ESCALATION: <reason>`) line in its prompt is denied by
`guard-agent-model.sh` (same reason test as `TIER:`); a `TIER:` line alone does not rescue it.
A dispatch on any other model at those efforts with no `EFFORT:` line draws a warning only,
and so does an Opus dispatch with no effort set at all (it inherits the session's effort): set
`effort: medium` on the call. An effort equal to the named agent's own `effort:` frontmatter,
such as `judge` at `high`, draws no warning.

A `general-purpose`, `claude` (the catch-all) or untyped helper defaults to `sonnet` (Sonnet 5.5). Dispatched
on an Opus model with no escalation line (`TIER: <reason>` or `ESCALATION: <reason>`
in its prompt), `guard-agent-model.sh` denies it and names `model: sonnet`; the
reason must pass the same length and placeholder test as `ESCALATION:`. The types
under this default are the `default_sonnet_agent_types` list in
`scripts/guardrails/agent-model-policy.json`; it names the helpers `brief-drafter`,
`ticket-auditor`, `page-reviewer`, `comment-sicko`, `edit-runner` and `haiku-worker`
too, so an Opus dispatch of any of them with no `TIER:` or `ESCALATION:` line is
denied. The operator's audit and docs rulings below keep those classes on Opus
through a usable `TIER:` line, not through a default.

Any other helper type (`Explore`, `Plan` and the like) dispatched on an Opus model with no
`TIER: <reason>` line draws a warning from `guard-agent-model.sh` (warn only, never a deny).
Opus is for the one hard call: put the reason on that line.

**Operator-ruled Opus classes.** The table is not the whole rule.
Standing operator rulings keep four helper classes on Opus at high effort, and
a chief that follows the table over them is wrong (decision 1618 item 3 has since
moved docs work, mockups and HTML renders to Sonnet at high): audits (backlog, version,
done, collision or drift audits, decision explainers, spend measurement),
docs work, mockups and HTML renders, and spec critics. Over 2026-11-01 and
2026-11-02 these classes were about 87 % of the chief `general-purpose` Opus
spend (22.98 $-eq a day, measured in
`specs/audits/*-chief-helper-spend-2026-11-05.md` in the state
repo); the rest was one root-cause investigation (a hard call) and a 0.07
triage. A tier move alone therefore cannot bring that spend under 15 a day.
The rules:

1. **Ruled class: `general-purpose`, Opus, high.** Dispatch it as
   `general-purpose`, not as a named agent. The named agents' rows above stay as
   they are: 9 of 29 Opus helper dispatches from 2026-11-01 to 2026-11-05 were a named agent
   (`ticket-auditor`, `page-reviewer`, `brief-drafter`, `edit-runner`) passed
   `model: opus`, which contradicts its own row. Put `TIER: operator-ruling
   <decision or ruling> (<class>)` and `EFFORT: operator-ruling, <class> runs at
   high` in the prompt so both warnings pass with a real reason. The first line is
   `ROUTE: audit` for an audit or decision explainer and `ROUTE: critic-spec` for a
   spec critic. Docs work, mockups and HTML renders open `ROUTE: docs` and run on
   `sonnet` at high with one Opus review pass (decision 1618 item 3).
2. **One audit per question per window.** Before dispatching an audit, list
   the state repo's `specs/audits/` and query it for the same question and
   window. If another chief already has a report, read it and do not dispatch a
   second. On 2026-11-02 two chiefs each paid for a spend audit of overlapping
   windows (7.14 and 6.73 $-eq).
3. **A research read that is not an audit, docs work, a mockup or a spec
   critic goes to `general-purpose` on `sonnet` at medium and opens
   `ROUTE: research`.** Reading a Slack
   thread and an upstream repo to judge a proposal cost 7.70 $-eq on Opus with
   no `TIER:` line (2026-11-04). Opus stays for the one hard call.

A native worker launched with no model runs `claude-sonnet-5-5`; a named Opus launch needs its Tier line, and a
release manager runs at `medium` (`HIMMEL_RM_EFFORT` overrides) and a `--judge` launch at `medium` unless its brief
carries an Effort exception line (`HIMMEL_CONSOLE_JUDGE_EFFORT` overrides). A judge brief generated before 2026-11-30
has no such line: launch a trust-path or hooks judge from one with `HIMMEL_CONSOLE_JUDGE_EFFORT=high`.

Four pre-launch checks that each cost a chief a dead worker when skipped:

<!-- mem:c263127c8979 -->
- **An old backlog bug may already be fixed.** Before dispatching a worker on a
  bug filed weeks ago, check that it still reproduces on current main: read
  the code the ticket names and look for a regression test that covers it.
  Many have been fixed in passing. Batch the check in one read-only agent pass
  (still open, fixed, or partial, each with file:line evidence), and verify any
  "fixed" claim yourself before you close the ticket.
- **The Tier line needs a literal em-dash.** An Opus or Fable worker launches only
  if its brief carries `> **Tier:** opus — <category>: <reason>`. With an ASCII
  hyphen in place of the em-dash, `headed-arm-worker.sh` refuses: the launch log
  holds only its `LAUNCH-REFUSED` line, and nothing is in `pgrep`. `--dry-run` an Opus or Fable launch first and look for
  `refusing` in its output. Never probe with a real launch under `timeout`
  instead: the launch reserves a fleet slot under the session name for the
  deadline plus 60 s, and a killed probe does not release it, so the real
  launch then refuses with "fleet-size cap reached" in its log (a duplicate
  reservation underneath) even when the fleet is far under cap. If a name is stranded,
  relaunch under a fresh session name.
- **Design-profile workers need a one-time interactive OAuth login.** The `design`
  profile enables `builder-visual@himmel`, whose `.mcp.json` registers the hosted
  `agent-native-dispatch` MCP server (`https://dispatch.agent-native.com/mcp`,
  OAuth). Until the operator has logged in once (`/mcp`, pick
  `agent-native-dispatch`), the server needs auth and a worker cannot answer the
  prompt, which looks like a hung worker. Tool arguments go to Builder.io servers:
  never use it on salus/PHI work. `block-agent-native-egress.sh`
  refuses the call from a salus session or when the payload names salus. `context7` needs no login. Do not arm a
  design-profile worker unattended (`--arm`, at-jobs, overnight) until a fresh
  session has been checked to keep the token.
<!-- mem:c5cd55be07ae -->
- **No live session may own the target worktree.** Disjoint file sets do not
  prove it is safe: a session still running there may be mid-commit on the
  same fix. Check `ListAgents` and `pgrep -af 'claude .*-n <name>'` against
  the ticket before fanout. A quiet worktree does not prove the session is
  dead: one running tests or awaiting a reply writes nothing. A killed session's uncommitted
  files survive, but only in its own worktree, so re-dispatch into that
  worktree rather than a fresh one.

Pass **`--profile worker-impl`** on a native-lane worker: it narrows
the worker's plugin set, appends the standing rules from
[`worker-preface.md`](worker-preface.md) (the core, plus one channel block, [`worker-preface-native.md`](worker-preface-native.md) on this lane) to its system prompt (which is why the v3
brief template no longer repeats them) and exports `HIMMEL_LEAN_WORKER_SESSION=1` to
quiet the warn-only SessionStart hooks. It also now passes
`--mcp-config`/`--strict-mcp-config`, so a worker only ever sees the `qmd` MCP
server, not the USER-level MCP roster (a chief gets the same treatment:
`qmd` and `himmel-bus` only). A worker dispatched WITHOUT the flag is
unchanged in every respect, including its argv, so the worker system prompt rules must then be
pasted into the brief. Detail:
[`../internals/lane-calibration.md`](../internals/lane-calibration.md).

**Profile and context defaults.**
- A worker whose Writes are all under `docs/` or `*.md` gets `worker-docs` by
  default: every Writes token must be a docs path, a `*.md` file or a connector
  word, unless the Writes name `scripts/config-ui/` (`worker-e2e`). An unknown
  path such as `src/main.py`, `Makefile` or `LICENSE` keeps
  `worker-impl`. `worker-eval` is only an explicit `"profile"` key in the workers
  JSON.
- On the native lane, a standard-context launch of a model in the Sonnet 5.0
  to 5.9 range (`headed-arm-worker.sh` matches the id by prefix, so the plain,
  unnumbered id counts too) takes the profile's `sonnetAutocompact` as its ceiling
  (`worker-impl` and `worker-eval`: `850000`) and the profile's
  `sonnetContextGuard` as its default context guard (both: compaction). A
  standard-context launch of an Opus 5.5 model on the
  native lane takes `opusAutocompact` (every `worker-*` profile: `850000`),
  `opusContextGuard` (compaction) and `opusContextShare`
  (`87`, a deny at 740000 tokens), so launch Opus workers **without**
  `WORKER_SESSION_CONTEXT=1m` and without a Context line. An explicit
  `--context-guard` (including `none`) wins over that default. A profile with
  `contextMode` `1m` (`design`) runs at `1m`. `WORKER_SESSION_CONTEXT=1m` alone is
  refused: it needs the brief's reasoned Context line as well, and then resolves
  `auto` with no profile guard, so it drops the Sonnet or Opus ceiling
  ([`lane-calibration.md`](../internals/lane-calibration.md)).
- On a launch that takes a Sonnet ceiling (native lane, a model in the Sonnet
  5.0 to 5.9 range, `worker-impl` or `worker-eval`), `ab_arm` is refused by the
  wrapper and up front by `gen-briefs`, so run the arm on a profile without
  one, for example `worker-docs`. The wrapper also refuses it on a 1m context. On
  an Opus 5.5 launch the arm skips the Opus fields and runs at its own ceiling.

**Repo map (off by default).** Set `WORKER_SESSION_REPO_MAP=1` in the launching shell and
a profiled worker's system prompt starts with a repo map: the files of
the worker's repo ranked by PageRank over its primary checkout's
`graphify-out/graph.json`, each with its most-referenced symbols, capped at
`WORKER_SESSION_REPO_MAP_TOKENS` (default 2000) tokens. It is built by
`scripts/graphify/repo-map.py`; with no graph, or a generator still running after
`WORKER_SESSION_REPO_MAP_TIMEOUT` (default 30) seconds, or on a host with no GNU `timeout` to bound
it, the worker launches without it and the launch log says so. It stays off because the A/B on the K7 questions
showed no gain: 15/15 answers found with and without it, at the
same token cost.

`headed-arm-worker.sh` exports `HIMMEL_CONSOLE_LEG=1`, which
`block-worker-askuserquestion.sh` uses to structurally deny
`AskUserQuestion` on the worker, rather than relying on the brief's prose NEVER.

`headed-arm-worker.sh` also exports `HIMMEL_CONSOLE_NAME` into the
worker, resolved from the first of: a `--chief <name>` flag, this launching
shell's own `HIMMEL_CONSOLE_NAME`, or the chief's own session name if it can
be read reliably. It is never guessed from the process tree, and exported not at
all if no source yields a name. A running chief usually needs no flag: its
own session name resolves automatically. This is what lets a worker's
merge-block alert (`scripts/lib/merge-block-alert.sh`) route to
the chief's own inbox instead of DMing the operator.

**Idle capacity is the chief's duty.** `tick.sh` appends `fleet=<live>/<cap>`
(usage-preflight's own census: native + claudex + reserved, `HIMMEL_FLEET_CAP`)
and `capacity=`. On `capacity=UNDERFILLED:<slack>` (live below cap and no worker
launched for `TICK_UNDERFILL_MIN` minutes, default 10), pull dispatchable work
from the Jira backlog, not only the held queue, and launch up to `<slack>` workers.
`chief-wait.sh` wakes on it once per streak (`WAKE underfilled`) and prints
`chief-kit/next-dispatchable.sh --priority-pool-only`'s ranked, collision-checked
list (free slots fill from the priority pool; it ends with `# pool=<rows>/<slack>`, `,LOW`
when short; `POOL-EMPTY` lists the tier-4 `NEXT-TIER` rows and means unblock
collisions, draft specs for the next priority items, else idle);
`chief-kit/gen-briefs.py` writes the briefs and launchers (nothing launches
itself). A bare `--bucket himmel` resolves to `<handover-root>/<user>/himmel`;
`--no-worktree` refuses a worker whose worktree does not exist and prints the
`worktree.sh new` line to run.
Before dispatching a chain of PRs, `python3 scripts/handover/chief-kit/chain-graph.py --prs <n>,<n>,...`
prints the pairwise hard and soft edges between them (read-only; `--json` for scripts, `--head PR=SHA`
to pin a PR to an older head).
Every `focus-refresh.sh` run regenerates `<doc dir>/focus-chains.json` from the chain registry
(`<handover root>/<user>/himmel/chains.json`; no registry, no stage): never hand-edit that file. The
file ends with the drain row, `<version> drain: open <n> · in-chain <n> · standalone <n> · unchained <k> <keys> ·
dispatchable <d> · dropped {<reason> <n>, ...}`, which the FOCUS page prints under its title (unique keys;
`open = in-chain + standalone + unchained`). A registry, graph or render failure ends the refresh
`focus=WARN:chains <registry|graph|render>` and keeps the last good file byte for byte; `drain-unchained=<k>` in
`focus-state` is a WARN while `k` is above 0, and a set `focus-plan:` prints `WARN priority-source plan-differs`.
`bash scripts/handover/chief-kit/chain-add.sh <KEY1> <KEY2> [--goal "<goal line>"]` joins two linked open keys in that registry: the chain holding either key, or a new chain with the goal line; it checks the result with chain-state.mjs and leaves the registry untouched on any refusal.
`python3 scripts/handover/chief-kit/series-ledger.py` is the one reader/writer of a series ledger under flock; `read|create|set|add-item|pass`.
`capacity=unknown` (`fleet=?`) means the census could not be read, not that
capacity is fine.

**A red orphan is owed a worker.** An `unowned-prs=` entry ending `:dispatch-owed`
(`#<pr>:<age>m:dispatch-owed`) is an open, non-draft PR with no live worker and at least one
failed check. Launch a resume worker for it on the next WAKE; triaging the red is that
resumed worker's job. A pending or green orphan keeps its plain `#<pr>:<age>m` entry.

**Reading worker locks and the tick.** `tick.sh --workers` takes **absolute**
handover-doc paths; the tick compares that arm with the `## Live state` worker
line (its field name: [`chief-sections/live-state.md`](chief-sections/live-state.md)).
A relative path drops the bucket prefix out of the lock key and the worker reads
`free` while it is live. The
queue-lock owner pid is the launcher **wrapper**, so every owner reads dead
while its worker is alive, and the release token a worker pasted into its LIVE
bullet can be wrong; recover the real one from
`${XDG_RUNTIME_DIR}/himmel-queue-lock/` before calling a lock stale.
`IDLE-HELD?` is heartbeat age, not death: a worker inside a long foreground suite
makes no tool calls. Verify with `pgrep` against the worker's session name;
never force-release on the flag alone.
**`NOLIVE` and `FORKED`.** A worker that never took its lock or wrote
a marker bullet reads `FREE` forever, so the waiter's key never moved and the
chief was never woken. `workers=` now shows `<N>:NOLIVE` once a worker with no held
lock and no marker bullet at all is older than `TICK_NOLIVE_MIN` minutes
(default 10), counted from the fleet manifest's `added` time, else the launch
log's `armed:` line, else the doc's mtime; the change from `FREE` wakes the
waiter. `<N>:FORKED` means the worker's session transcript (found only by its
`custom-title`, never guessed) ends in a `continued-in` record: the session was
forked or backgrounded into another one, usually without its worker system prompt. A
`WRAPPED`, `READY`, `LIVE`, `BLOCKED` or held-lock worker is never either. Act on
both the same way: `ListAgents`, then `SendMessage` the worker its lock command
(`queue-lock.sh acquire <its doc>`), your chief name and its RETASK
token; if it is gone, relaunch it.
`tick.sh --workers-from <manifest>` reads the same absolute docs
from a fleet manifest that `chief-kit/fleet-manifest.sh add|remove` keeps
(an add by hand needs `--lane <lane>`, the lane the worker runs on; `headed-arm-worker.sh --fleet` passes its own),
re-read every sample, so a dispatch or wrap needs no waiter re-start.
Pass `--fleet <manifest>` before the positional arguments to
`chief-kit/headed-arm-worker.sh` and `chief-kit/close-wrapped-worker.sh` to keep
that manifest updated automatically: launch adds its doc only after a successful
handoff; close removes its doc only on a successful close (including benign
prune skips). Failed/refused launches and closes leave the manifest unchanged.
Without the flag, both verbs keep their existing behavior. Dry-run launches
never update the manifest. An update failure returns nonzero and reports that
the launch/close already happened; it does not undo it. Nonces remain chief-only
inputs to `live-state.sh --nonce`, never sourced from the manifest.

A worker's `WRAPPED` (or your own claudex `MERGED`) line is one call, not a turn sequence:
`chief-kit/worker-event.sh --doc <chief doc> --fleet <manifest> <message-file>`
routes it to `chief-kit/wrap-merged.sh` and prints `HANDLED` or `ESCALATE
<reason>`; a judge verdict is one `chief-kit/verdict-go.sh` call. Chiefs that
ran the hand sequences spent most of their input tokens on them
(measured by `scripts/eval/chief-load-inventory.py`).

**Lane canary**: `scripts/lanes/lane-canary.sh [--lanes a,b]
[--timeout <sec>] [--out <report.json>] [--dry-run]` launches one no-op worker per
lane through the real launcher and reports PASS, FAIL or SKIP with the time to
the first Results bullet. Run it after a station update or a lane change; the
unit suites check the generated command, this checks that a worker on the lane
actually starts, registers, receives its brief and writes a bullet. Lanes run
one at a time, and a lane whose backend is not configured is SKIP. The report
lands at `<handover root>/.canary/latest.json`, the file the board reads. A lane
whose launcher refuses on its usage (exit 11, for example OpenRouter credit under
`OPENROUTER_MIN_CREDIT_USD`) reports FAIL, not SKIP: read the detail column
before treating it as a lane defect.

**Worker tabs** (on by default): every worker a chief dispatches, judges
and resumes included, opens as a tab in one Konsole host window per chief instead
of a separate window each. To turn tabs off for the whole station, add the line
`worker_tabs=off` to `~/.himmel/himmel.conf.local` (or `~/.himmel/himmel.conf`).
It wins over an exported `HIMMEL_WORKER_SESSION_TABS=1`. To turn them off for one
chief's launches, start that chief with `HIMMEL_WORKER_SESSION_TABS=0` in its
environment; the switch passes to successor chiefs through the environment.

- The first launch opens an empty host window titled `HIMMEL-tabs-<chief name>`.
  Its first tab runs only a short `sleep`, so the window belongs to no worker.
  `headed-arm.sh` records the host's pid in its lock directory as
  `tabs-<chief name>.window`. Every worker, the first one included, opens as a
  new tab in it over Konsole's D-Bus (`qdbus6` `newSession` on the window), titled
  with the worker's session name. Its launch log line reads
  `konsole launched pid=<host> for <name> tab=/Sessions/<n>`.
- A successor chief adopts its predecessor's (or its chain's) live host window.
  A recorded pid is adopted only when it is a live konsole titled
  `HIMMEL-tabs-`, so an older worker's own window is never adopted. The next
  launch opens a host window instead, and its record replaces the old pid.
- Two launches with no host take turns through a claim,
  `tabs-<chief name>.host.lock`, with the same stale rule as a launch's own claim.
  One opens the host; the other waits for it and tabs into it.
- The tab's process is the worker itself, so closing a worker
  (`close-wrapped-worker.sh` stops its claude process) closes only its tab. A
  crashed worker leaves only its own tab dead. The window and the other tabs
  stay up either way. The window closes by itself once its last worker and its
  placeholder `sleep` (60 seconds) have both ended.
- A window is reaped only with `close-wrapped-worker.sh --reap-window <pid>`,
  which refuses while anything still runs in it. A bare `kill` of a window pid
  ends every worker tab in it.
- A worker falls back to a window of its own, never lost and never recorded,
  when the host window does not come up (`WARN: tab host window ... did not come
  up`), when another launch holds the host claim past the wait
  (`WARN: tab host for <chief> busy`), when D-Bus cannot open its tab
  (`WARN: tab launch`), on
  macOS, for chief arms, and when `HIMMEL_CONSOLE_NAME` is unset.
- A bypass-granted launch from the bypass launch service (or its hand-started
  daemon) joins an existing host window as a tab, with the granted
  flags only in that tab's command (`HIMMEL_WORKER_SESSION_TABS=join`). It never
  creates the host window: with none open it opens a window of its own, which
  is never recorded and never adopted by a later launch or chief.
  `himmelctl bypass on` records tabs for the service by default; run it with
  `HIMMEL_WORKER_SESSION_TABS=0` to record none, and the service's launches then
  open windows of their own.
- The host's `HIMMEL-tabs-` title keeps the KWin rule that places new
  `HIMMEL-` windows matching it.
- Limits: the tick's dead-window sweep does not close a host window. A host
  left holding only dead tabs is reaped with `--reap-window`.

## Claudex workers: the inbox is the only channel

A `--lane claudex` worker (`headed-arm-worker.sh`) runs under
`~/.claude-codex`, which keeps it out of the session registry `ListAgents`
reads on both ends, so `SendMessage` reaches it in neither direction, even
though its socket is alive. The only channel either way is the file inbox
(`inbox-send.sh`): chief → worker is `inbox-send.sh <worker-session>
--file <path>`, delivered as `PostToolUse`/`SessionStart` additionalContext on
the worker's next tool call; worker → chief is the same script addressed to the
chief's own session name. `AskUserQuestion` reaches nobody on a claudex worker
while the operator is away; every claudex brief must say so and give the worker
the chief's exact session name.

Inbox delivery is **tool-call-gated**. Before ending a turn at BLOCKED,
READY or FINDING, the worker arms ONE bounded
Monitor on `bash scripts/handover/chief-kit/inbox-follow.sh --wake
<handover-root>/inbox/<session>.md`, with `timeout_ms: 1800000`. Resolve the
root through `handover_root()` and use only the worker's own exact session name.
The supported API has no persistent flag. The worker re-arms on expiry until a
resolving ruling arrives; the chief's waiter re-nudges the chief every 30
minutes while the hold stands. Full lifecycle, failure recovery and wrap rules:
[`worker-preface-claudex.md`](worker-preface-claudex.md).

The fixed wake envelope is data only: the worker makes a benign tool call to
receive the authoritative inbox hook delivery before acting. The follower's
`.md.cursor` never steals the hook's `.cursor/<session>` delivery cursor;
restart drains lines appended during a re-arm gap without normal replay.
Suppression can lose a wake, so expiry must trigger hook delivery too. The
short claudex idle-wake probe (n=1) is not a four-hour soak or a
cross-lane persistence claim. No registry or hook authority changes here.

## Rulings

A worker that hits something it cannot decide reports to the chief, not to the
operator. The chief verifies the finding itself, then answers.

**The chief rules for the proper fix at the smallest size.** A doc page or code
comment that describes today's behaviour is not a constraint, so the fix lands at
the cause and the text changes in the same PR. The fix adds no gate, abstraction
or option the ticket does not need. When the proper fix is outside the worker's
scope, the chief files a ticket for it, never accepts a silent workaround. Each
ruling states its reason. A ruling that would change or set aside a `CLAUDE.md`
rule, relax a guard or move scope goes to the operator, and so does a ruling the
chief is unsure belongs in that set; the chief may ask its judge one question to
test its reasoning, never to clear a ruling that belongs to the operator.

Re-tasking a running worker goes through the **RETASK channel**: each dispatch
carries a fresh nonce, and a genuine revision is a direct message quoting it.
Expanding or redirecting a worker needs the token; narrowing it or halting it does
not. That asymmetry is deliberate, so a halt can never be argued away. Full
threat model and the verbatim block:
[`../internals/retask-channel.md`](../internals/retask-channel.md).

**A ruling that widens what a worker may do is refused by the worker's own auto-mode
classifier**, for example an extra push, or SKIP verdicts in place of a suite
that a guard blocked. The refusal is correct: a chief ruling is not user
consent. Narrow the ask instead (run each suite on its own, with no runner
flags), or do the step from the chief, for example push the worker's verified
head yourself and then tell it to continue.

**Address `inbox-send.sh` by the worker's real session name**, the `-n` it was
launched with (see its launch log). That name may lack the doc's date suffix.
A ruling sent to the wrong name is never delivered and raises no error, so run
`inbox-send.sh --pending` after sending.

**A PR parked at the round-3 review cap gets one more review round from the chief,
never from the worker**. Run
`scripts/handover/chief-kit/grant-round.sh <pr> <new-head> <qid>`. It grants
only on a signed judge record for that exact head, a PR that has reached the
cap, a head that is still the PR's live head, and a qid no earlier grant
consumed; one record buys one round. A worker or a relay is refused (exit 3). A
judge's NO-GO on a head that follows the reviewed one by a test-only or
comment-only commit is written with
`write-verdict.sh ... --bind-reviewed <reviewed-sha>`: the verdict
keeps naming the judged head and carries a signed `reviewed-head:` line, and any
other delta is refused with nothing written.

**An oversized brief or PR is yours to rule; no count refuses work.** `/pr-check` exit 8 is the
round cap, not a size check: take it to a judge, and split the PR only when you or the judge decide to.
`gen-briefs.py` writes every brief. One whose Writes project past the hard file band
(`scripts/ci/pr-size-bands.tsv`), past the soft band on a trust path, that cannot be projected, or that
carries `"bulk": "mechanical"` also writes an `estimate` or `bulk` `SIZE-ESCALATE` row to
`<handover root>/.locks/size-escalate.tsv`. `worker-pr-open.sh` measures the real diff on every run,
puts one `pr-size:` line in the PR body, and past the hard or CodeRabbit band writes a `real` row,
whatever the brief projected. Each new row wakes you as `WAKE size rows=<n>`, once per kind, key, worker,
band and branch. Read each row and rule: **split** the ticket or PR (the default), or **keep it whole**
by signing the reason with `size-override.sh record <KEY> <label> --files <n> --reason "<why a split is
worse>"`; gen-briefs then accepts that worker's brief for that exact file count, however often you re-run
it, and writes no row for it; a change to the Writes list that moves the count needs a new record. Only
the chief signs it: a worker or relay is refused (exit 3), and an unsigned or hand-written row is not
read. Every case is yours, a trust-path brief, one past 300 files and one past 1500 declared lines
(`record --lines`) included; nothing goes to the operator. A PR past 300 files opens and CodeRabbit skips
it, and `gh pr diff` fails on it with HTTP 406, so a judge of one that stays whole reads its files through
the paginated files API.

### Pushback on a scope change

When the operator changes scope, pivots or adds an ask while work is running, answer before you agree. The answer has three parts, in plain words:

- `Cost:` what stops, what slips, what grows.
- `Split:` what to ship as is and what to file as a new ticket ("ship this as is and file the rest" is a valid answer).
- `Disagree:` one line, only when you disagree; write it even when you then go along.

You never refuse a ruling and never stall: after the three parts, do what he rules. A status question or a reply that changes no scope needs none of this. Record each pushback in your doc as `Pushback: <date> <the ask> | <cost> | <split> | <his answer>`, so the rate can be read later. `scripts/lint/check-chief-scope-pushback.sh <ask-file> <reply-file>` flags a reply to a scope change with no `Cost:` or no `Split:` line.

### A denied write: HOLD-ASK and the write barrier

`check-write-hold.sh` denies a worker's write onto a file another live worker or an
open PR holds. A write onto a free file outside the worker's `Writes` passes: it is
claimed, recorded, and named on the PR's `outside-writes:` line for review. In a
repo that carries `scripts/ci/ci-trust-paths.txt`, a free trust path is the
exception: its first write is denied until a grant. The deny prints your grant
command for a trust path, and says only the operator grants a settings file or CI
workflow. The
register is `holds.py`, under `~/.himmel/state/holds`.

**`HOLD-ASK <path> <key>`** is a worker telling you the deny stopped it: `<key>` wants
`<path>`, and the deny named the holder. Rule it. To let the worker through, run the
one grant command, then tell the worker:

```bash
python3 -I <primary>/scripts/handover/chief-kit/holds.py grant --key <key> --repo <primary> <path>
```

A grant lets one key write one file; it widens no scope and no tool permission. A
`RULING <nonce> grant=<Gn>` from a worker's `Grants` block runs with this command.

**The route depends on the path**; `holds.py grant-route --repo <primary> <path>` prints it:

| route | paths | who grants |
|---|---|---|
| `any` | everything else | you, with the command above |
| `chief` | anything `scripts/ci/ci-trust-paths.txt` lists | you, adding `--chief-doc <your doc>` with your own queue lock held here; or the operator in a real terminal, typing the path back |
| `operator` | settings and `.github/` | the operator only, in a real terminal, typing the path back |

A worker sends no `HOLD-ASK` on the last two routes. The deny itself is the ask: it is
logged, shows as the third count of `hreg=` on your tick, and either wakes you once as
`WAKE hold-ask` with the command (route `chief`) or pages the operator with it under the same
`HOLD-ASK` name (route `operator`) (`chief-sections/monitors.md`). Every route has two other exits: wait for the holder's
release, or an operator launch with `WRITE_HOLD_OK=1`. A trust-path PR still needs its
trust judge, whoever granted the write.

**Crossed trust-file holders.** Two workers each hold a trust file the other needs, so
both are denied and neither finishes on its own. Stamp one grant (or ask the operator on
the `operator` route), or stop one worker: its rows die once its lock is free and the
15-minute grace has passed, unless its open PR or an unwrapped RESUME doc of its key under
24 hours old keeps them alive. An operator launch with `WRITE_HOLD_OK=1` is the last exit.

**A crashed holder whose lock stays held blocks its files until the heartbeat passes the
6-hour TTL (21600 s) and the owner is proven dead.** An owner never proven dead reads plain
`STALE` and keeps blocking until someone acts. Freeing the lock is not always enough: an
open PR, or an unwrapped RESUME doc of the key under 24 hours old, keeps the row alive with
no lock. The exits:

- a grant, by the route above;
- once past the TTL, `queue-lock.sh status --sweep --reap-dead [<root>]`, which releases only `STALE-DEAD` locks;
- `QUEUE_LOCK_FORCE_RELEASE=1 bash scripts/handover/queue-lock.sh release <doc>`;
- an operator launch with `WRITE_HOLD_OK=1`.

No hook denies that force release by name. `auto-approve-safe-bash.sh` deliberately
never approves it, and the `queue-lock.sh` allow rule does not match the env prefix, so
it reaches the normal permission decision: a prompt or the classifier. Whether the
classifier allows it from a chief session has not been tested; if it is denied, send
the operator the line.

**`holds.py off --reason <text>`** writes the `OFF` sentinel and folds the barrier for
the live fleet at once; a worker is refused. `holds.py on --workers-from <fleet.json>
--repo <repo>` removes the sentinel and backfills, because workers launched while it was
off hold no rows. `WRITE_HOLD_OK=1` covers new launches only, and a `.single-writer`
marker opts one repo out. That marker alone does not stop a chief starting in the repo. A chief is refused at launch (exit 18) in a repo that carries `.single-writer` and also has a `.vault-template.json`, or an `.obsidian/` directory, or a non-empty `HANDOVER_DIR` that is or sits inside the repo (a `HANDOVER_DIR` that does not resolve refuses too; an empty one skips that test).

**Backfill at cutover.** `holds.py backfill --manifest <fleet.json> --repo <primary>`
seeds every manifest worker that has not `WRAPPED`. A worker it cannot seed holds no
rows until it does, so read each `backfill: <label> <result>` line.

## Merges

`READY <pr> <head> GREEN` → the chief verifies independently (all check-runs
green at that exact head, zero unresolved review threads, attestation trailers
in a non-merge commit) → `GO` → the worker merges and writes `WRAPPED`; the relay wraps it (claudex: the chief merges and sends the worker `MERGED #<n> → <sha>`) and the next wake shows `merged=<n> (#<pr>)`.

<!-- mem:d21a0c8458ad -->
A worker's `READY`, or a predecessor's note that a PR is clean, is not
evidence: the chief is the reviewer of record, so it runs the checks before
every GO. A successor that takes over a PR mid-`READY` re-verifies it instead
of trusting the predecessor's GO.

The Jira close is the worker's call from the brief, not a default:
`merge-on-green.sh` transitions the ticket only on `--jira-transition`,
and the brief's Ship contract carries `completes-ticket: yes|no`:
`yes` → the worker passes the flag, `no` (the ticket spans further
PRs) → it omits it. After the merge (`merged=<n> (#<pr>)` in the wake digest, or the `MERGED #<n>` chief-doc bullet), re-read the ticket: the flag closes only the
first `[KEY]` of the PR title, so a multi-key PR needs its other ticket checked
by hand.

`scripts/handover/chief-kit/ready-check.sh <pr> <full-40-hex-head-sha>`
mechanizes that independent verification: it re-runs checks
1-6 (head match + clean merge state, statusCheckRollup all green, zero
unresolved review threads, an automated review ledger row for that head, attestation
trailers in a non-merge commit, a ticket ID on every commit subject) and
prints `READY-CHECK PASS|FAIL`. It is read-only (no ledger rows, GO files,
or PR comments) and it does **not** read the three-dot diff; that judgement
call stays the chief's own, which the script says on its last line. On a
PR that is already `MERGED`, GitHub reports `mergeStateStatus: UNKNOWN`
permanently, so check 1 always fails there; that is expected, not a bug, and
the script's domain is a PR that has not yet merged.

<!-- mem:220565770e67 -->
GitHub's own `gh pr view <n> --json mergeStateStatus` is the authority on
whether a PR can merge; never infer it from the check runs. The latest run of
each check is right for reporting that check's state, never for deciding
mergeability.

`scripts/handover/chief-kit/ready-go.sh [--to <worker> --token <nonce>] [--ledger <chief doc>] --contract yes|no <pr> <sha>`
is the whole mechanical READY turn in one call: the `ready-check.sh` output, the coverage line, the trust-path result, the ticket state and the exact GO line to send. `--contract` is the brief's `Completes ticket:` answer and goes into the `go.sh` command on the `NEXT:` line. It is read-only (no GO file, no message): `go.sh` and the SendMessage stay yours.

At each `READY`, run `scripts/handover/chief-kit/auto-go.sh --dry-run --doc <chief doc> --fleet <manifest> --worker <label> <pr> <head>` and record its one answer line (`WOULD-GO` or `ESCALATE auto-go <check#> <reason>`) in your own notes beside the GO you send by hand. The dry run acts on nothing: no GO file, no verdict record, no message. It writes one `auto-go.jsonl` row, so the record builds up the evidence of how often a script would have given the same GO.

<!-- mem:7aba121571b0 -->
The automated review ledger is keyed by head sha, so **every push needs its own review
round**, even a one-line fix after a judge's NO-GO. A ruling of "no new
`/pr-check` panel" leaves check 4 with no row to find, and the marker-clear
script refuses when no critic answered at that head. Word the ruling as "one
`/pr-check` round at the new head; only Critical or Important findings block".

A PR on one of the five cost-reduction levers (the chief-arm autocompact
default and the four others) is READY only if its body cites the cost-reduction
program ticket's line `"GATE <previous lever> PASS <date>"` (for the autocompact
lever: `P0 EXIT <date>`; this line carries no separate status word, and its mere
presence, verbatim, is the pass signal for that lever). Open the program
ticket's comments (the one holding the measured baseline and the per-lever
acceptance rules) and find that citation's line verbatim: a missing citation or a line not
found is not READY; for the general `GATE ... <status> <date>` shape (every
lever except the autocompact lever), a found line whose status is not PASS is also not READY.
The chief pulls the primary and the worker wraps (closing its ticket only if the
brief's `completes-ticket: yes` says the PR completes it).
The chief sends the GO file (merge approval) by first running `bash scripts/handover/chief-kit/go.sh
--contract yes|no <pr> <full head sha>`, or `go.sh --contract yes|no --trust-reviewed <qid> <pr> <full head sha>`
on a trust path. `--contract` is the brief's `Completes ticket:` answer. The file IS the GO; the SendMessage is the
notification: a worker launched by `headed-arm-worker.sh` carries
`HIMMEL_CONSOLE_LEG=1`, and `merge-on-green.sh` refuses it (exit 17) without a
GO for the exact head it certifies, so a push after GO needs a fresh one.
`go.sh` runs `ready-check.sh` itself and writes nothing unless
it passes (exit 4); a PR titled with a ticket key and no `--contract` fails its item 17.
A `--trust-reviewed <qid>` GO also needs the
judge's ``**GO** for head `<sha>`.`` verdict under `verdicts/<qid>/` (exit 5).
A worker's `--go` merge that resolves no open PR merged nothing and exits 27.

An opt-in auto-merge stops at "awaiting approval" wherever branch protection requires
a review the automation identity cannot give. On a single-maintainer repo the
only path through is the admin bypass, which the merge script refuses by
design, so the chief hands the merge to the operator and sends `MERGED`
back when it lands.

### Fork PRs (himmel adapters)

A PR on a fork we own merges only when the repo is listed with `merge_allowed`
true in `scripts/guardrails/himmel-adapters.json` (read from the default branch,
so a worktree edit cannot widen it) and the PR targets the adapter's GO base
(`pin_branch` when set, else `himmel_branch`). Run the judge, then, from the primary checkout:

1. `bash scripts/handover/chief-kit/go.sh --repo <owner/repo> --trust-reviewed <judge-qid> <pr> <head>`
   (exit 6 not allowlisted or the harness repo itself, 7 PR not OPEN, CLEAN and on the adapter branch at that head
   or a review thread still open, 5 no signed judge GO).
2. `bash scripts/handover/merge-fork-pr.sh [--jira-transition] <owner/repo> <pr> <head>`
   (chief only; a bare `gh pr merge --repo <fork>` stays refused; pass `--jira-transition` when the brief says `completes-ticket: yes`, and send the worker its `jira-transition=` line).

Both scripts require GitHub's `mergeStateStatus` CLEAN (every check at the head
passed, no conflict, up to date) and zero unresolved review threads, so a PR
with pending or red checks gets no GO and no merge. A push after the GO needs a
fresh GO.

## Handing over

Chiefs hand over at **45 % context fill, 90 k input tokens in one turn, or 400 turns / 120 M cumulative cache-read** (`chief-budget.sh`), whichever comes first.

```bash
/chief next --arm --doc <this chief's own doc> --bucket <its bucket> --prefix <its prefix> --model <its model>
```

**Name your own document, bucket, prefix and model explicitly.** Without
`--doc`, `next` hands over from the highest-lettered doc it can find, which is the
wrong one as soon as another `new` has run or a successor already exists;
without `--bucket` and `--prefix` it re-resolves those from the environment
and writes the successor into the wrong bucket, or under the wrong key;
without `--model` it re-resolves the model from `CHIEF_MODEL` or the
built-in default instead of continuing on the model this chief itself runs
on. The rendered chief doc carries the exact command with all four already
filled in.

`next` writes the successor stub (letter bumped, pointed at this chief and
its HANDOFF) and the predecessor's `-HANDOFF.md` skeleton, and arms the
successor on a signal file. The letter rolls past Z in bijective base-26 (Z →
AA → AB → … → ZZ, then refuses) instead of ever refusing at Z; pass `--date
<YYYY-MM-DD>` to pre-mint tomorrow's first chief (`A`) immediately, near
midnight, instead of waiting for the date to roll over. Fill in the HANDOFF
(head, what is in flight worker by worker with nonces and lock tokens, rulings made,
the held queue in launch order, what wrapped), then `touch` the signal path
that `next --arm` printed and hand your live workers over by name.

**Re-brief your live workers before you release**. Each
worker's brief names *you* as its chief, and a successor is a different session
on a different socket: the successor names itself to you during its ACTION ZERO,
you relay each worker to it from your own session, never by hand: `next` leaves every chief a `WAKE relay-on-live` unless it passed `--no-relay-on-live`; with no such wake, run `chief-kit/relay-batch.sh <this doc>
--successor <it>` once. Either run disarms the marker, so the waiter never runs the batch a
second time. That run starts no model call. It sends each native worker one himmel-bus relay record naming
the successor (the bus proves you sent it, so the record carries no token), and each claudex
worker its inbox relay plus the bus record its `bus adopt` needs. A native record that
fails, or a chief with no bus identity, prints a `SENDMESSAGE` line quoting the worker's
token for a worker in Live state: send it from your own session. A failed claudex
notice record prints only `BUS-RELAY-FAIL`: that worker already has its inbox relay. A
worker in the fleet manifest but missing from Live state prints `NOT-IN-LIVE-STATE` when
its record fails, when the chief has no bus identity, when it is a claudex worker, or
when its session does not resolve: relay it by hand if it is live. `SKIPPED`, `UNRESOLVED` and
`UNRESOLVED-LANE` lines sent nothing: each needs a relay by hand. So does a `FAILED-INBOX` line (its claudex inbox send
failed). `BUS-RELAY <label> ok` means the bus stored the record, not that the
worker saw it: delivery needs the worker's `HIMMEL_BUS_NAME` hooks, so the
successor's `WAKE succession partial` is the backstop for one that never quotes back. The worker
session's quote-back is the `SUCCESSION accepted` Results bullet in its own doc (the successor's
waiter tallies it); it sends a `SendMessage` only on a timeout or a decline. That run is the
relay: never re-run it (a retry resends the claudex inbox relays). Unless you pass
`--fresh <label>`, it never carries a fresh token, and a relay with none is
complete (the worker keeps its own): native and claudex workers are not rotated on a
bus succession, and `WAKE relay-on-live` passes no `--fresh`. A successor that wants fresh
tokens before any batch ran has the outgoing chief run `relay-batch.sh <this doc> --successor <it>`
once with one `--fresh <label>` per worker (that run disarms the waiter). A fresh token comes
only from `--fresh` or from a chain through `worker-token.sh rotate`; never mint one by hand for
a worker the record covers.
Each token the run quotes is the record's current one (`worker-token.sh current <doc>`), the
`## Live state` span only when the record has none; `UNRESOLVED <label> (token record
unreadable)` or `(no usable token)` sent nothing. `--fresh` rotates that worker's record at
the send, and a rotation already pending to the successor is offered again without the flag;
`FRESH-REFUSED <label> (<reason>)` relays the worker as with no `--fresh`. With a fresh
token, the `SENDMESSAGE` line and the claudex inbox
relay quote the current token and the fresh one, and a native worker owed a fresh token gets
that `SENDMESSAGE` rather than a bus record (a bus record is token-free). A claudex worker's
bus record is sent right after its inbox relay. `FRESH-UNUSED <label>` means no relayed
worker carries that label: relay it by hand. It prints `RELAYED <n> of <m>` last, and n
counts its `SENDMESSAGE` lines: send those relays first, then that line to the successor,
naming every worker still unrelayed (n alone does not say which). A batch that fails or
times out (`WAKE relay-on-live ... relay-failed rc=<n>`) prints its partial output and no
`RELAYED` line. On `relay-failed`, relay by hand every worker with no `BUS-RELAY <label> ok` or `SENT-INBOX` line,
then send `RELAYED <n> of <m>` yourself, n the delivered lines. When the batch lists idle T3 threads
that no manifest watches, its `RELAYED` line ends ` t3-waiting=<TICKET>@<threadId>[,…]`, a snapshot at the hand-over
(n and m never count threads); copy that suffix onto a hand-sent line. A `T3-WAITING-UNREAD rc=<n>` line is sent with `RELAYED` as it stands:
the successor's own wake covers the threads.
The quote-backs are the successor's to tally; you do not wait for them.

**Before any hand relay, run `worker-token.sh gen <doc>`.** With a rotation pending to the
successor, relay by SendMessage or inbox quoting `current` and the pending token
(`worker-token.sh rotate <doc> --to <successor>` prints it again), never by bus record.
Take the current token from `worker-token.sh current <doc>`, never from the span (the
span only when `current` exits 1: no usable record).

**A refused quote.** The chief learns of it from the worker's silence after a quoted
message; for a GO that is `WAKE silent-go` with its `SILENT-WORKER-MERGE`,
`SILENT-WORKER-MERGE-FAILED` or `SILENT-WORKER-MERGE-HELD` line. Run
`worker-token.sh tokens <doc>`, send one direct message per listed generation, each
quoting one token and carrying no revision, asking for a `LIVE — PROBE <g> ok` bullet
(`PROBE <g>` in the message), then run `worker-token.sh set <doc> <g>` for the
generation answered. If that worker has a `FINDING` open, each message also asks
for a fresh `FINDING` bullet after the probe bullet, so the probe does not hide it.

A successor that arrives after you have left can prove itself only with the
two-token chain form (the current token from `worker-token.sh current <doc>`, the fresh
one from `worker-token.sh rotate <doc> --to <itself>`). A worker with no record
(`worker-token.sh gen <doc>` reads `state=none`) is outside it: take the current token from
its span or brief and mint the fresh one by hand. `state=keymismatch` (the GO key changed
or is missing: check it first) is chained the same way, but the span or brief can be stale for a rotated worker. A worker
that cannot verify the chain is stranded (it keeps
working and can still be merged, but cannot be re-scoped). The successor's
tick reads `nonces=UNCONFIRMED:<worker>` until each worker's own `SUCCESSION
accepted` bullet names the successor (`RELAYED:<worker>`, a relay that kept the
worker's token, is valid) or the worker has rotated.

Relay cost eval (`scripts/eval/relay-cost/`, a partial proof on synthetic fixtures): a scripted delivery (`relay-batch.sh` for a succession relay, your own verbatim send for a GO or ruling) was no worse than a one-shot Sonnet call at delivering the text and needs no relay model call; it is not shown cheaper end to end, and the real bus send is not yet exercised. A file path costs the receiver an extra Read turn (about 16,700 cost-eq), so it is not the cheaper handoff.

**Release your lock right after you send `RELAYED`.** The waiter's `AFTER RELAYED`
line is the whole tail: send each `SENDMESSAGE` line, then `RELAYED` to the successor
(naming the workers you could not relay, and why: ACTION ZERO step 9), then run
`chief.sh wrap`. The relay wake fires only once the successor's lock is held fresh, so
the arm has fired. You wait for no LIVE and relay nothing by hand after `RELAYED`: the
successor sends a worker you named as not relayed the token-chain form itself, and the
himmel-bus redirect delivers a late record to the live successor. A relay delivered is enough: a worker
drains it at its next tool round whether you are live or gone (S1), so you wrap
without waiting for the quote-backs; workers that did not quote back are named
on the successor's informational `WAKE succession partial`.

<!-- mem:8d14bb881ebb -->
A session's "safe to exit" is not evidence either. Before you exit a detached
session, commit and push its work, `TaskStop` any monitor it left running, and
confirm it has no live descendants
(`bash scripts/handover/wrap-subtree-check.sh --queue-doc <doc>` prints
`CLOSABLE:`) and no orphaned shell, which that check cannot see once it is
reparented (`bash scripts/handover/chief-kit/orphan-loops.sh --list` shows no
`owner=orphan` row; it counts only wrappers older than 30 minutes); an exit
with a worker still running orphans its uncommitted work.

**Wrap only with no subagent still running**. An in-process
subagent, a judge subagent above all, dies with its parent session and its verdict
with it. Wrap with `chief.sh wrap <your doc> <release-token> '<line>'`: it
writes `WRAPPED` and releases the lock, and refuses (exit 4, nothing written)
while `chief-kit/live-subagents.sh` finds a running child of this session or
cannot tell. The successor's `close-wrapped-worker.sh --chief` holds the same
line from the outside: exit 7 means the predecessor still has a live subagent;
retry once it finishes. Every judge subagent persists its verdict with
`write-verdict.sh` under `verdicts/<qid>/`, trust path or not, and the HANDOFF
lists the open judge subagents (`next` fills in the children still running), so a
successor reads a verdict instead of re-running the judge. A child that ended
without a stop record clears when the session's turn ends; end the turn, then
re-run the wrap. No hook may block SubagentStop: a blocked stop keeps the child
running after its record says it stopped.

How a live subagent is detected from outside its session: the hook
`scripts/hooks/record-subagent-state.sh` writes the session's own record,
`~/.himmel/state/subagent-state/<session-id>.jsonl`, from Claude Code's
documented hook events.

- A child opens on SubagentStart and on the Agent tool's launch.
- It closes on SubagentStop and on the Agent tool's return or failure.
- Each turn's Stop closes that process's calls. It closes everything of that
  process once its background tasks hold nothing agent-like.
- A process that is gone has its children closed by the next such sweep.

`live-subagents.sh` reads that record and never the transcript, and prints
`live-subagents-source=record`.

While a task that is not a shell or monitor stays listed, the hold lasts until
that task ends, and the refusal names its type.

A session whose record does not start at its own startup, or whose checkout no
longer wires the hook, falls back to the transcript reader. That covers a
session started before the hooks were wired, a session outside a himmel
checkout, and one whose worktree moved to a branch without the hook. The reader
answers only on the Claude Code versions it was probed on and otherwise says
unknown, and unknown refuses the wrap. Such a session on a newer Claude Code is
closed by hand by the operator, once `/tasks` in it shows nothing running.

A record line that cannot be read makes the answer unknown. Move the record
aside, and the session is read as having none.

A failed or late launch line leaves a marker named for the session, in
`/run/user/<uid>/himmel-subagent-poison/` and in
`/tmp/himmel-subagent-poison-<uid>/`. While it exists the answer is unknown.
Remove it from both once `/tasks` in the session shows nothing running. A record
also stops counting when the session's checkout edits the recorder script under
it, or stops wiring it.

The process tree cannot see a subagent: it is not a process.

The HANDOFF is the successor's only required read. Written properly, the succession
does not need the predecessor's transcript at all.

<!-- mem:606678f8c0a1 -->
Its list of running things is a snapshot, though. Before you pass on a "close
these windows" or "still open" line, or any other claim about live sessions or
workers, run `ListAgents` or `pgrep -af 'claude .*-n <prefix>'`; check a
monitor or a suite by its own task id or pid. Name only what is actually live;
by the time a successor reads the doc, the operator has usually closed them.

## Switching the Claude account

An account switch is a machine-level login: one active Claude account per
machine, so it changes the subscription usage budget every worker and chief draws on,
not any routing. Do it at a boundary, in this order.

**1. Before the switch, bring the workers to a boundary.** Let each worker reach a
milestone (`READY`, `FINDING`, `RESOLVED`) or `WRAPPED`; do not switch mid-turn on
a deep-context worker. The cost is not yet measured: the prompt-cache audit
([`../internals/prompt-cache.md`](../internals/prompt-cache.md), row 11) marks
"an account switch rewrites the full prefix of running sessions" **UNVERIFIED**.
Its live run L5 was a weekly usage budget reset on the *same* account, not a switch: 2
sessions kept their prefix, 0 invalidated, 0 compacted (a chief reading about
318k tokens from cache stayed warm). So a real switch is still untested. If it
does invalidate, expect each live session to re-pay its whole prefix, which is
why a worker parked at a boundary is cheaper than one switched mid-turn. Record what
you see (re-run `invalidation --event <switch ISO>` from that doc's "Re-run").

**2. Decide every armed resume.** List the jobs, find the `HIMMEL-Resume-*` ones
(`at -c <job-id>` shows the marker), and keep or cancel each: one armed for the
old account's reset fires against the wrong subscription usage budget:

```bash
atq
atrm <job-id>
```

`auto-arm-on-cap.sh` re-arms a resume on the next tool call once any window is at
or above `AUTO_ARM_THRESHOLD` (default 90 %) and none exists, so an `atrm` made
early can be undone before you finish. **Cancel last:** after the workers are
parked and as the final action of the session, or from a plain terminal.

**3. After the switch, refresh the usage cache.** The cache is stamped with the
account that wrote it; `usage-preflight.sh` reports `BANK-UNKNOWN` while the
stamp does not match the logged-in account. Force
one re-derive, then confirm the new numbers:

```bash
USAGE_FORCE_REFRESH=1 bash scripts/statusline/usage-cache-producer.sh <<< '{}'
bash scripts/lib/usage-preflight.sh
```

Pass: `usage-preflight` prints the new account's `five_hour` / `seven_day` and
`PROCEED` (or `SKIPPED-BANK` if that account is genuinely high). `BANK-UNKNOWN`
means the cache is still the old account's; refresh again, or check the login.

**4. Check the weekly budget override.** A standing override follows the new login
with no step: once the cache from step 3 is the new account's, it holds there as it
did on the old one. A one-window override stays bound to the account that set it,
so it voids. Only the operator can set either (`usage-lift.sh set`). Verify:

```bash
bash scripts/lib/usage-lift.sh show
```

A standing override reads `usage-lift: followed: standing lift set on <4 hex>…, now
on <4 hex>…` and then `usage-lift: VALID`; the doctor reports `lift set and VALID
(standing=true, followed)`. Otherwise `show` and the doctor name the reason, and the
doctor adds its remedy:

- `cache-account`: the usage cache is still the old login's. Refresh it (step 3).
- `account`: a one-window override set on the old account, which never follows;
  or the new login cannot be read. The operator re-sets it, or you `clear` it.
- `set_by`: the standing override was set by another user, or written with `USER`
  unset before this rule. The operator runs `set --standing` once.
- `expired`, `window`, `trust`, `parse` (or `missing` when unset): as before.

A stale file is harmless and can be removed with
`bash scripts/lib/usage-lift.sh clear`.

A one-window weekly budget override skips only the weekly ceiling; `five_hour` still binds.
Whole-second reset values tolerate up to one second of fractional API jitter,
not a different weekly window. Only the operator can enable the standing
"spend to 100 %" policy:

```bash
bash scripts/lib/usage-lift.sh set --standing
```

It records `standing:true` in the same operator-only override file (no new state
path or hook bypass). The policy applies to every fresh window, on every account
the station logs into, and defaults `CADENCE_USAGE_MAX_PCT` to 100 for launch checks.
An explicit ceiling still controls `five_hour`; either usage budget at 100 refuses,
so no launch starts on extra usage. Plain `set` replaces it with a one-window weekly budget override;
`clear` disables it. Agents must never run either form of `set`.

The Done-when for this change needs the operator to walk this once at a real
switch and record the result (and the cache-probe verdict from step 1) in the PR.

## Docker on the station

Docker is off on the station by default (the operator keeps it out of the boot).
A chief that needs it for a suite files
`afk-sudo op-request --session <S> --ticket <T> docker action=start`, which the
operator approves with a Telegram code, and stops it again with `action=stop`
when the suite is done. The op only starts and stops it for the current boot and
never changes whether it starts at boot (`docs/internals/afk-sudo.md`, the
`docker` op).

## Controlling the VM CI runner

Two VirtualBox VMs (`himmel-ci-1`, `himmel-ci-2`, cloned from the
`ci-runner-v3` snapshot, 4096 MB and 4 CPU each) can run the 8 ubuntu
shell-unit shards. The chief drives them with one script, each form a bare
relative literal pre-approved in `.claude/settings.json`:

```
bash scripts/handover/chief-kit/vm-runner.sh on            # both VMs
bash scripts/handover/chief-kit/vm-runner.sh on --vms 1    # or --vms 2
bash scripts/handover/chief-kit/vm-runner.sh off           # kill switch
bash scripts/handover/chief-kit/vm-runner.sh status
```

- `on` refuses (rc 3) unless the repo's fork-PR approval policy is
  `all_external_contributors`, clones VM 2 when missing, sets the
  `HIMMEL_VM_RUNNER` repo variable to `on`, removes `~/.himmel/ci-runner.stop`
  and starts one `himmel-ci-runner@<n>.service` user unit per VM. A unit that
  will not start switches the runner `off` again.
- `off` sets the variable `off` first (so GitHub stops routing to the VMs),
  writes the stop file and stops the units; a job already running is not
  re-queued but no new runner is minted.
- `status` prints the variable, per-VM up/idle/busy state and the last error.
- `tick.sh` carries `vmrun=<off | ok:<up>/<want>,busy=<n> | DEAD | STUCK | FAILING | DISAGREE:<up>/<want>,online=<n>>`.
  `DEAD` is variable on with no unit up; `STUCK` is a job running past its
  budget plus ten minutes; `FAILING` is a loop whose newest log line is an
  error, or a GitHub runner count that could not be read; `DISAGREE` is more units
  with a registered, unfinished runner than GitHub shows himmel-vm runners
  online (fewer online between jobs is normal and reads `ok`). `chief-wait.sh` wakes only on a move to `DEAD`,
  `STUCK` or `DISAGREE`; answer with `status`, then `off` and a note to the operator.
- With the variable `on`, `ci.yml` runs the `shell-unit-shard` matrix on the VM
  runner for a same-repo `pull_request` whose author and actor are the operator
  accounts; everything else (fork PRs, other authors, push, schedule, dispatch)
  and the variable `off` or unset run on `ubuntu-latest`, with the required
  check names unchanged. `scripts/ci/test-ci-vm-routing.sh` pins that
  expression. The routed shard's apt, sudo and pip steps run on GitHub-hosted
  runners only (`runner.environment == 'github-hosted'`); the guest must carry
  the tools instead (`guest-provision.sh`). **Keep the variable `off`** until the
  guest image has been rebaked with those packages (`ci-runner-v4`) and a
  `vm-runner-probe.yml` dispatch has passed with no operator PR CI running:
  until then every routed shard would fail and fail-fast blocks the PRs.
- A classifier denial of one of these commands means the allow rule is missing
  or mismatched; see the stuck playbook, never reshape the command.

## Ledger-bound capped carry (proof v2)

**Do not use this route for any real signing until the operator has approved live issuance (item 6); until then every
command below is for fixtures only.** It is a way to sign a frozen spec of one or more keys that stopped at its review cap
with only minor or medium findings. It is built and tested only in hermetic fixture roots, and a signature is not Done.

**1. The verifier flags and the signing root.** `bun scripts/telegram/chief-route.ts capped-fold` takes exactly one of
`--key <K>` (the shipped one-key verifier: its arguments, output, exit codes and refusal order are unchanged) or
`--keys <K1,K2,...>` (proof v2, one or more keys), each with `--spec`, `--plan`, `--spec-return` and `--plan-return`,
each flag once. Both together, an empty, repeated or trailing-comma key, or a missing flag exits 1 with a
`capped-fold:` message. It is read-only, prints one JSON line and grants no authority. A signing is
`jira release operator spec <release> --keys <K,...> --spec <file> --plan <file> --verdict <file> --verdict <file>
--decision <n> --verbatim-file <f>` for the chief, or with `--signer operator --words "<his exact words>"` in place of
`--verbatim-file` for a spec the operator marked as his, and `--source-root <path>` names where the spec's citations
are read: the primary or a registered live linked worktree of this repository (default: the primary).

**2. The producer route and its order.** Only `jira release operator spec` takes it, and only after the normal
residual-disposition check has refused. One key runs the shipped `--key` verifier first; only when that verifier exits
non-zero does the engine try `--keys <K>` (v2). Two or more keys go to v2 only. A timeout, a spawn error (no `bun`, output
over the bound), a child killed by a signal, output that is not JSON, and a proof that fails validation, the binding to
the signing inputs or the pin check are final and never retried on v2. When v2 was tried, a refusal reads
`...; capped verifier unavailable/refused: <first reason>; v2: <v2 reason>`, and for a group the first reason is the shipped
one-key guard text labelled `v1 route:`. A guard that refuses before any spawn (no `--plan`, or the spec given as the
plan) refuses once with the shipped words `capped carry requires one key, an explicit distinct plan and paired SPEC/PLAN
returns`, and a final failure of the shipped one-key verifier ends at `capped verifier unavailable/refused: <reason>`, with
no `v2:` part. A one-key signature that the shipped verifier accepts is still stored as a schema-1 record; the v2 route
stores schema 2 (`mode: capped-carry-ledger`).

**3. The keys are the spec's own `tickets:` line.** `--keys` must equal, as a set, the keys on the one `tickets:` line
of the spec's front matter (a flow list or a comma list; each item a key with at most one trailing parenthetical
note of 200 characters or fewer): no missing, extra or repeated key. The anchor is the key in the spec's file name (or its `specs/<KEY>/` folder); it must be
one of the keys, and the spec, the plan and every return carry it in their file names. The anchor owns the ledger and no
flag chooses it. A spec head or plan header that states keys must state exactly these keys. The engine checks the
declaration against the signed spec bytes at signing and on every read.

**4. The two accepted quote shapes.** A critic return's `READ` quote is read in exactly one of two shapes: `READ` or
`READ-SHA256`, a 64-hex sha, one or two spaces, then the path; or (the legacy order) `READ` or `READ-SHA256`, an absolute
path, a space, then the sha. Any other `READ` line refuses (`capped-fold: malformed seal or READ quote`), and the quotes
must equal the ledger's seals. A return's `Keys?:` line and its `Reviewed: spec <sha>` line are each optional on their own:
a `Keys?:` line, when present, must be the only such line and name exactly the declared keys; a `Reviewed: spec <sha>`
line, when present, must be the only such line and carry the current spec hash; a return with either, both or neither is
accepted when each line it has agrees. The verifier checks this, and the engine checks it again at signing and on every read.

**5. What does not change.** Members must hold no ledger state (item 8). The cap rule is unchanged: only a kind that
stopped at its refused review cap carries, only its latest minor or medium findings carry and at least one must; a major,
a reserved tag, a closure major, an open historical operator-critical finding without the operator's ruling, or a kind
whose next round is admitted (a live override included) refuses. Carried findings are stored as `open-carried` entries and
nothing in code closes one: a signature is not Done. `spec-review` is unchanged: it never takes the v2 route, stays a
review record and not a signature, and still needs its `Key:` lines and the spec header. A direct `--key`
verification, every stored schema-1 record and the normal signing path behave as before.

**6. The live issuance gate.** No live schema-2 record is written, and no frozen family is signed through v2, until the
operator decides one of two gates. Gate (A) is normal adoption of this change on the primary (merge and station update),
which removes the pre-capped readers. Gate (B) needs both a separately reviewed exact changed-candidate build with its own
explicit adoption approval and an actual bounded ceilings entry (`scripts/ledger/ceiling-add.sh`) naming the
pre-capped-reader exposure and the containment; neither decision exists today. Relying on gate (B) is a full pause of normal
automatic fleet dispatch and of new normal headed launches that reach the primary `brief-lint.sh`; it is
not a per-family filter, and no code selects the family keys. Eight consumers must be stopped against v2 state while the
primary is pre-capped, and none is accepted as display-only and none is claimed to check a proof. No consumer is stopped by
this plan and no acceptance exists: nothing in code stops any of the eight, and none is stopped today. The eight are
`next-dispatchable.sh`, `gen-briefs.py`, `brief-lint.sh` and `roadmap.ts`, all through the primary dist's `release spec-check`; `tracker.py`
(`operator_owed`) and `board.ts` (`specItems`), which read `release/<version>/operator.jsonl` directly and treat any
`kind: spec` row as signed without checking `capped_carry`; and the manual primary `jira release spec-check` and
`jira roadmap get` of the operator and the chief. Gate (B) cannot open until each one's quiescence or safe routing is
shown in a reviewable operational plan, with the explicit future operator approval and the ceilings entry; no wrapper,
environment bypass or extra source path is added. Before any consumer resumes, gate (A) must hold and every
candidate-issued record must read `SPEC ok` under the merged engine or be normally superseded. No gate may be inferred from
the existing exact-candidate exception (04bc and its 988 words), from the placement of decision 988 or from the single
aggregate PR, and normal dispatch resumed earlier voids the containment.

**7. The signing rules.** `lintSpec` and both minerva scripts load from the primary checkout, found through the git
common directory, even when the engine runs from a candidate worktree: only the citation root is selectable. A gate-(B)
signing therefore (1) passes `--source-root <the exact reviewed candidate worktree>`, which binds that root's identity
and HEAD; (2) before signing, records both primary-loaded lint-script hashes and compares them with the candidate's
copies, and any difference is a STOP, by the command below; after signing, the readback is the record's `source_root`
and `source_head` equal to the candidate's and `jira release spec-check` by the candidate build's own path; (3) takes the
member-absence listing fresh at that signing (the verifier and the engine re-run the one predicate), so no earlier absence
note is an input and none grants authority. The same rule applies to the CORE signature of 10278 itself while its
citations are branch-only. Real issuance is the chief's or the root's.

**How to run the command below (checked on scratch directories).** Run it through bash and never paste it into your own
shell: `CAND=<the candidate worktree's absolute path> bash -c '<the block below, between the single quotes>'`. It is bash
syntax: it is not valid as typed in fish, and its `exit 1` would end your own shell. With `CAND` a non-empty absolute path
that is not the primary, it prints nothing and exits 0 only when both lint scripts exist on both sides and are byte-equal.
Any output at all, or a non-zero exit, is a STOP: a changed copy prints `STOP` and exits 1; a script missing on one side
prints a `sha256sum` error and `STOP` and exits 1; a script missing on both sides exits 0 but prints `sha256sum` errors.
What it does not detect: `CAND` empty, unset or equal to the primary (the primary is then compared with itself, and an
empty `CAND` passes silently in zsh), so check by hand that `CAND` is the candidate before you run it.

<!-- signing-hash-check -->
```bash
h() { (cd "$1" && sha256sum marketplace/plugins/himmel-ops/scripts/minerva-spec-gate.sh marketplace/plugins/himmel-ops/scripts/minerva-trace-lint.sh); }; PRIMARY=$(dirname "$(git -C "$CAND" rev-parse --path-format=absolute --git-common-dir)"); [ "$(h "$PRIMARY")" = "$(h "$CAND")" ] || { echo STOP >&2; exit 1; }
```

**8. The member-key operating rule.** No member key opens its own spec round while the group record is live; an
independent design for a member uses a new follow-up ticket key. Any member ledger file, snapshot folder or manifest entry
under the anchor's specs root makes every key of the record read `SPEC-STALE`, the anchor included, and the same group
cannot be re-signed while it exists: a supersession is itself a fresh group signing, so it must keep every key of the old
record and releases no member. The check covers only the anchor's specs root; a member ledger under another specs root
is not seen. No ledger is deleted to recover signability, and no automatic recovery is described or built.

## Chief threads in T3 Code

T3 Code closes a thread's claude process 120 s after its last turn ended,
unless the thread has background work running (a background Bash or Monitor, a
scheduled wakeup, a running subagent). That hold lasts at most 4 hours; a new
turn resets it. **Settling a thread closes its process at once**, and T3 settles
its subagent children too.

- **Never settle or organize a chief-role thread.** A chief-role thread is one
  whose title ends in `-chief` or `-console`, plus the titles in
  `HIMMEL_T3_CHIEF_TITLES` (newline-separated; default `Manage T3 Code Sync`).
  This binds the operator's own T3 UI as well. A released or settled thread is
  not lost: it is woken from outside (below).
- **A relay is launched on demand and runs no keepalive.** When you need one, or the
  last one has gone silent, run `bash scripts/t3/relay-launch.sh`: it refuses a second
  live relay and prints the launch block (provider `claudeAgent_t3-relay`, model, title,
  brief) that you send through the guarded `mcp__t3-code__` launch tool. The relay
  holds no background task, so T3 closes it 120 s after its last turn and you
  launch a fresh one. [`docs/internals/t3-relay.md`](../internals/t3-relay.md).
  `scripts/t3/keepalive.sh` is no longer part of any relay contract. Run by hand, its
  default `--max-seconds` is 7000, under the 2-hour cap (7,200,000 ms) the harness puts
  on a background Bash command, so it ends with `KEEPALIVE-EXPIRED` before the harness
  kills it.
- **A chief wakes a released thread** with
  `bash scripts/t3/t3-send.sh <title|threadId> <msg-file>` (`-` reads stdin). It
  starts a turn with full context, queued if the thread is busy, and unsettles
  the thread. A title must match one thread exactly: several matches (rc 3) are
  listed and nothing is sent; none is rc 4.
- **A chief-role thread never opens its own PR.** T3 links any PR a thread
  creates, even a plain `gh pr create`, and settles that thread when the PR
  merges. Hand the PR open to a worker child thread, or unlink it right after
  create. Unlink a PR after it merges too: T3 re-settles a thread that holds a
  merged linked PR every time it goes idle.
- **A check finds settled chief-role threads.**
  `bash scripts/t3/chief-threads-check.sh` prints
  `SETTLED <id> <title> <settledAt>` for each and exits 1 when there is any.
  It skips imported sessions (ids starting `import:`) and threads settled more
  than `T3_CHIEF_CHECK_WINDOW_HOURS` (default 24) ago. With `--wake` it sends a
  wake message through `t3-send.sh` only to threads whose title is in
  `HIMMEL_T3_CHIEF_TITLES`; a thread that matches only the `-chief` or
  `-console` suffix is reported, marked `(report only: not in
  HIMMEL_T3_CHIEF_TITLES)`, and never woken.
  It also prints `LINKED-PR <id> <title> linked=<n> open=<m>` for an unsettled
  chief-role thread holding any linked PR, open or merged (report only, never
  woken).
  Run it by hand or from a chief duty; the retired `keepalive.sh` ran it with `--wake`
  every 15 polls (about 5 minutes) while it was armed.

### A T3 worker's context wake: compact in place, or hand over

Compaction in place is the default (decision 1804) where an enforceable path
exists: today the Codex harness on the OR-A instance. For other drivers, hand
over until the follow-up "T3 conditional send and instructed compaction"
lands; never send `/compact` by hand.

Two wakes reach you. The legacy `WAKE t3-ctx <ticket> <threadId> pth=<id> ...`
line (and the relayed `T3-CTX` row) says a worker is over its context limit.
The advisor line `WAKE t3-ctx <ticket|-> <threadId> pth=<id> k=<n> action=...`
(`scripts/t3/compact-thread.sh`, run by the waiter every tick after the legacy
step) only wakes; it never posts. Each advisor line wakes once per generation,
and both wakes may repeat each other. Handle them in this order:

1. `action=handover reason=third-compaction`: hand over, over or under the
   limit, on the OR-A instance too. Use the hand-over steps below.
2. `action=unmeasured`: the worker has run but no context is recorded. For Grok
   Build, relaunch from the worker doc. For another driver, read the thread and
   hand over if it is long.
3. After OR-A is applied, a legacy `WAKE t3-ctx` line without `action=` whose
   `role=` is `codex_worker`, or a relayed `T3-CTX` row whose fifth field is
   `codex_worker`: take the thread id and pth from the line (fourth token and
   `pth=`) or the row (second and third tab fields), then run

       bash scripts/t3/compact-thread.sh --doc <this chief's doc> [--manifest <the fleet file this chief's waiter reads>] --disposition --thread <id> --pth <pth> --instance <the ruled OR-A instance>

   Take no action only when the output is exactly one line
   `DISPOSITION <id> no-action` and the exit code is 0; the harness compacts at
   its next call. Anything else means hand over: `handover`, any other output,
   a non-zero exit including 10 (the switch is on) and a timeout. A thread on
   plain `codex` under option 1 gets `reason=instance` and is handed over as
   today.
4. A legacy line or relayed row for any other thread: hand over.

To hand over, first check the host. For an Antigravity worker, prepare the
artifact on Linux with Python's `os.memfd_create` and `/proc/self/fd`
available. Then ask the worker to commit its
work, leave the worktree clean, and write `CHECKPOINT <40-hex-HEAD> pushed`
or `CHECKPOINT <40-hex-HEAD> clean` on its own line in the worker handover
doc. Send the request with `scripts/t3/t3-send.sh` or
`mcp__t3-code__t3_thread_send`. That costs one large-context turn. Ask the
worker to append the line for this request and pause work until you have used
the artifact.

Wait one interval of at most 300 seconds. Confirm the worker added a checkpoint
line in response to that request, then run
`bash scripts/t3/prepare-t3-resume.sh --doc <chief-doc> --thread <threadId>`.
For Antigravity, add `--t3-items <json>` with the complete activity view from
`t3_thread_read`. The artifact records the export's SHA-256 and byte count.
Verification refuses publication if those bytes change during preparation.
Add `--upto <row> --chiefs <csv>` when preparing a pack.
Use the artifact path printed on the `RESUME` line after verification.
The script exits 12 if it cannot confirm the recorded Git worktree root, a clean
tree, a checkpoint for the current HEAD, and a stable worker generation.
The shared `<handover-root>/.context-defaults-off` switch mutes both wakes,
makes `compact-thread.sh` exit 10 and makes `prepare-t3-resume.sh` exit 10.

### A worker in a T3 thread reaches the chief: no relay thread

A worker in a T3 thread reaches the chief through the channel every non-native worker
already uses: marker bullets written with `append-results.sh` into a handover doc listed
in the chief's fleet manifest. The waiter wakes the chief on READY, BLOCKED, FINDING and
request bullets (`WAKE worker-ready`, `worker-blocked`, `worker-finding`,
`worker-request`). **No relay thread or relay session is needed**: the hand-briefed
"T3 relay (light)" threads are not part of this path.

- **Turning it on is one field, off by default.** The operator lists base instance ids
  in `~/.himmel/config.json`, beside `.t3.instance_allowlist`:
  `{"t3": {"relay_instances": ["claudeAgent_worker-impl", "antigravity"]}}`. Run
  `himmel-update` (it runs `provider-instances.sh --apply`) and T3 offers a
  "<name> + chief relay" copy of each listed instance
  ([`t3-provider-instances.md`](../internals/t3-provider-instances.md)). Starting a thread
  on that copy is the one click. With the field absent or `[]` nothing is generated, the
  binder exits before any T3 call, and nothing is bound. Turning the field off stops new
  binds only: a bound thread stays until `relay-bind.sh unbind` or it ages out.
- **Path A, a thread you launch for a ticket: prepare, launch, attach.**
  1. `bash scripts/t3/relay-bind.sh prepare --manifest <chief>.fleet.json --ticket <KEY-n>
     --label N<k> --slug <slug> --writes <file>...` writes the thread's doc beside the
     manifest (`<KEY>-N<k>-t3-<slug>-<date>.md`), adds its `t3` lane row, and prints the
     command block for the brief.
  2. Launch the thread on its `_relay` instance through the guarded `mcp__t3-code__`
     launch tool (the chief session must have it), with the brief and that command
     block as its first message. Never use Bash `t3 thread start`.
  3. `bash scripts/t3/relay-bind.sh attach --manifest <m> --doc <doc> --thread <threadId>`
     records the threadId the launch returned.
  The row then wakes like any worker's: `WAKE worker-ready <label> pr=<n> head=<head>`,
  `worker-blocked`, `worker-finding`, `worker-request`.
- **Path B, a thread the operator opens on a "+ chief relay" instance.** The waiter runs
  `relay-bind.sh scan` once per `CHIEF_WAIT_T3_RELAY_SEC` (default 120) and binds an idle
  thread: it writes a `T3ASK-<id>-<date>.md` doc, adds an `ask` row and sends the thread
  the doc path. A bound thread is for asks; ticket work goes through path A. `BOUND` and
  `UNBOUND` join the housekeeping digest as kind `t3-relay`. These wake once as
  `WAKE t3-relay <kind> <threadId|list|stem>`: `ask-thread-pr` (an ask thread now has a
  linked PR), `bind-gave-up`, `bind-refused`, `owner-taken`, and `list-failed` (three
  `t3 thread list` failures in a row).
- **An ask row takes no READY or resolve action.** A `READY` or `BLOCKED resolve` bullet
  on an `ask` row prints `WAKE t3-relay ask-ready <label>` or `ask-resolve <label>` and
  nothing runs: no ready-check, no worker-event, no auto-go, with auto_go on or off. A
  question (`LIVE QUESTION`), BLOCKED or FINDING still wakes you as usual.
- **Reply with `t3-send.sh`.** Answer a thread with
  `bash scripts/t3/t3-send.sh <threadId> <msg-file>`, by threadId. It is information
  only: never a GO, a RETASK or a token. A halt or a narrowing needs no token and may go
  this way. You merge a T3 worker's PR yourself, so no GO has to reach the thread (a
  `t3` READY is escalated by auto-go, never merged).
- **Ownership follows the live chief.** One chief binds path B at a time. The owner is
  the chief whose queue lock is held; when it is released or gone, the next chief to run
  a scan takes over by itself and prints `OWNER-TAKEN`. A manifest that descends from the
  old owner inherits its bindings; a sibling chief takes binding rights only, with no
  rows. A chief that is not the owner gets no bind (the waiter stays silent). Path A
  needs no ownership.
- **Act only on the stem ticket's PR.** A path A thread may open a PR only for the ticket
  key in its doc stem. Merge or review only a PR whose title carries that key; any other
  PR a T3 thread opens is not yours to act on.

### Stamp the author model of a T3 thread

The cross-family review gate reads which model authored a branch from signed lineage rows in that branch's repository
ledger. A native or claudex worker is stamped at launch by `headed-arm-worker.sh`. A T3 thread is not: the chief stamps
it. `chief-duty-sweep.sh` prints `DUTY unstamped <threadId> :: <branch> has no lineage :: next: bash
scripts/t3/impl-family-sweep.sh` for an unsettled thread whose worktree branch has no row from its source
(`t3:<threadId>`); `DUTY unstamped ?` means the thread list timed out or was killed and no thread was checked. Run that sweep. For each unsettled thread with a worktree it appends one row for the thread's
current model (none again until the model changes) and prints a line only for a thread it could not stamp:

- `UNSTAMPABLE <threadId> <model>`: the model maps to no family (`auto`, a router). An `unknown` row was appended, which
  holds the branch. Stamp it for the real model with the chief override below, or declare no model author.
- `STALE-WORKTREE <threadId> <path>`: the worktree is gone or is not a usable repository. Nothing was appended. A thread
  that settled or whose worktree was pruned before any pass is an unstamped branch too: use the chief override.
- `STAMP-FAILED <threadId> <code>`: the row was not written or did not verify (13), or there is no readable GO signing
  key (14).

A detached or default-branch worktree is skipped, and the sweep appends nothing for it.

**The chief override.** A cloud-lane session, an operator branch, a Dependabot branch, a hand-authored branch and a
thread that settled before any pass have no stamp, and the gate refuses them until a chief stamps them. From the
branch's worktree: `bash scripts/cr/set-impl-family.sh --model <id> --source <source> --actor chief --worktree <path>`,
or `--author none --source <source> --actor chief --worktree <path>` for a branch no model wrote. For a T3 thread the
source is `t3:<threadId>`; the sweep never overrides a source whose newest row has actor `chief`. The writer appends
nothing when the newest row for the source already holds the same model, whoever wrote it: to take over a sweep row
that names the model you want, retire it first with `--void <source> --model <id> --actor chief --worktree <path>`, then
stamp.

**After a GO-key rotation** every earlier row stops verifying and the branch is held. A re-stamp does not clear that:
each old row stays active and unverified until a signed void retires it. For each open branch, and each source and model
its old rows name, void first, then stamp: `bash scripts/cr/set-impl-family.sh --void <source> --model <id> --actor chief
--worktree <path>`, then the stamp. A void appended after the new stamp retires the new row too. Re-apply a chief
override with its `--actor chief` stamp before the sweep runs on that thread, or the sweep, which no longer sees the old
chief row, replaces it with a sweep row; threads with no override take the sweep. The sweep stamps only a thread's
current model, so for a thread that ran another model earlier, stamp every model its old rows name with `--actor chief`
(void first, as above) before the sweep: a branch's authors are all its verified rows, not only the newest. Such a
thread is chief-owned from then on, so the sweep skips it: stamp each later model change yourself with `--actor chief`.
This is a same-uid
ceiling: the key and the ledger are readable by the account that runs the chief, so the signature stops a stray edit,
not a hostile one.

### Every chief runs operations on a cheap model

This holds for every chief, on any harness and any model: a Claude Code session, a Codex or Gemini thread in
T3 Code, or a chief of one provider's lane. A chief starts workers and helpers, runs the gates and merges
through them. Its job is operations, not judgement, so it runs on a cheap model at the minimum bar for the
chief role (the routing table and main-chief launch profile migrate separately while this operating contract
applies). Critics, signing, judging and hold review go to helper threads, each on the model its role maps
to, with critics and judges from another model family than the author. A chief sends up only what is the
operator's alone, and owns the delegation of its own workers and helpers. To launch a chief as a T3 thread,
use [`t3-lane-chief-brief-template.md`](t3-lane-chief-brief-template.md), name the `model` explicitly (and
`instanceId` on `t3_thread_launch`), and when agent-launched pick a title not ending in `-chief` or `-console`
(those suffixes are reserved for operator-created threads in the T3 UI). The coordinator below is a different
role: it only routes.

### A T3 coordinator runs as fresh short sessions

A coordinator is a T3 thread that routes events and status for a chief. It keeps its state in a
file and runs as short fresh sessions. A long thread woken on a timer resends its whole context on every wake
and compacts in place. The tool forms are in
[`t3-tool-call-rules.md`](../internals/t3-tool-call-rules.md#coordinator-schedules-and-wakes).

- **One address, one state file, one writer.** A coordinator has one current T3 address and one short Markdown
  state file in the state bucket. The file holds owners and routing, ticket and child handles, pending actions
  with their action keys, the consumed event ids, the last completed sweep and the current **owner
  generation**. Only the coordinator thread writes it. The one exception is the chief, which assigns the
  generation between owners.
- **Every turn reads, acts once, checkpoints and ends.** A turn reads the file before it acts. A missing or
  unreadable file, or a brief whose generation is retired, stale or missing, sends the supervising chief a
  blocker and ends before acting or writing. A brief whose event id is already among the consumed ids ends
  without acting: it is a duplicate delivery. Otherwise the turn does one bounded unit: one event and at most
  four lookups, with one latest item per lookup and at most 3,000 characters per item. A scheduled run's one
  activity sweep takes one of those four slots. Use metadata projections; larger or unbounded reads go to the
  work's owner. The checkpoint replaces the file atomically:
  write a temp file in the same directory, then rename it over the state file.
- **Pending actions.** Before an external action, checkpoint a pending action key derived from the event and
  the target. Record the resulting handle once the action is confirmed. Where a T3 operation takes a
  `clientRequestId`, derive it from that key; T3 deduplicates only within one caller scope, and a fresh
  session can change the scope. Before retrying an uncertain outcome, reconcile it against the identifiable
  target. An outcome that cannot be resolved keeps its key and goes to the chief as a blocker.
- **Wakes are fresh.** A schedule uses `freshSession: true`; the thread-tools guard refuses a bound interval
  without it (rule `non-fresh-bound-interval`). Prefer an event wherever one exists. Peers and the owners of
  delegated workers relay a terminal result or status change with `t3_thread_send`, `mode: "queue"` and
  `freshContext: true`. The brief starts with a stable event id, then gives the absolute state-file path and
  the current generation. Operator and recovery requests reach the coordinator the same way, through you.
  The full-context `scripts/t3/t3-send.sh` wake above is for the other chief roles.
- **The chief owns delegation.** The coordinator creates no T3 delegate or PR watch and carries no background
  work across turns. You own any durable T3 delegation and its automatic completion notice. You relay the
  result to the coordinator as a queued fresh send, with the child task id as the event id. Automatic parent
  notifications then land on your address, never the coordinator's.
- **Hand off by context, never compact.** At a work boundary the handoff trigger is 100,000 resident input
  tokens, or the lane's documented pre-compaction threshold if that is lower. Read it with
  `bash scripts/context-fill.sh --warn-at <threshold>`. At the trigger, checkpoint, verify the checkpoint, and
  queue a fresh continuation on the same address carrying the state-file path, the generation and the pending
  handle; then end. A T3 Claude session with no HUD snapshot gets exit 4 and no fresh count: finish at most
  one bounded unit and end. Queue a continuation then only if the unit made progress or has a specific next
  action. After one continuation without progress on a handle, stop and report the blocker. If the
  continuation cannot be queued, send the chief a blocker with the pending handle and checkpoint path through
  the usual chief route, then end.
- **Cutover to a new address.** Pause the legacy schedule in T3 and stop routing to the old address. The
  current parent collects outstanding child returns or hands their delivery to an authorized owner. Queue one
  retirement turn on the old address with the current generation: in that turn the old writer checkpoints its
  work and marks its generation retired. Confirm the turn completed and the marker is written, then publish
  the new generation and address to the authorized senders and the schedule owner. A late turn on the old
  address carries the old generation, which was fixed at enqueue, and exits before acting. Reconcile the old
  address's T3 activity and its routed child results against the consumed ids. Replay only the missing ids at
  the new address. The first fresh run there reads the state back and confirms it owns the write.
- **Replay by id.** The checkpointed consumed-id list is the acknowledgement; queue acceptance alone is not.
  On a coordinator blocker, an ordinary relay or an explicit recovery request, compare the accepted inbound
  events in the coordinator's T3 activity with the consumed ids. Match each brief's event id to its delivery
  run id and status, including direct peer sends and runs that ended successfully without a consumed id. A
  missing id with no queued or running delivery is replayed once, with the same event id and the current
  generation. A second terminal delivery that is still unconsumed is a blocker. The coordinator may drop
  consumed ids only after you have reconciled them and no retry or cutover delivery is pending.

#### Event-only coordinator recovery

A coordinator with a fresh schedule finds a lost event itself. Each scheduled run makes one bounded sweep of its
own inbound activity and sends you the missing event ids (the sweep is in
[`t3-tool-call-rules.md`](../internals/t3-tool-call-rules.md#coordinator-schedules-and-wakes)). A coordinator
with no fresh schedule (event-only) has no automatic recovery during a quiet period: an inbound event whose
wake ends before its checkpoint stays unconsumed until the next relay or your explicit recovery request runs
the replay comparison above.

#### A finished top-level T3 thread does not wake its launcher

A worker that a chief or coordinator opens with a top-level T3 launch can end its turn without waking the
launcher. T3's completion wake goes to the parent of a real `delegate_task` child. A top-level launch is not a
child, so its turn end wakes no one, and the result waits until someone looks. Baseline on T3 server 0.1.13, 2026-11-28, in a
disposable project with no schedule or peers:

| Row | Setup | Seen | Result |
|---|---|---|---|
| `test-launch-turn-end-wake` | An idle launcher opens a top-level worker that answers one marker line and ends without sending | 0 launcher runs in the 120 s after the worker's turn end | RED |
| `test-delegate-completion-control` | A chief-role parent runs `delegate_task` with a child that answers one marker line | 1 parent run, quoting the child's line, within 120 s | pass |

- **Until T3 ships the wake, keep the fallback.** Every brief and relay to a top-level worker ends with "report
  to the launching thread with `t3_thread_send`, never end silently". The coordinator checks each live worker
  thread on every wake, and its capped `freshSession: true` sweep stays on. A threadless tracking row, such as
  a pending adoption row, counts for neither the empty-work test nor the thread checks.
- **T3 owns the fix.** The requirement goes to T3 in
  [discussion #15148](https://github.com/pingdotgg/t3code/discussions/15148): an enrolled launcher gets a
  queued, fresh wake carrying the run's final line on every turn boundary, with replay and a blocker when it is
  not acknowledged. Adopting it on a supported pin, and retiring the fallback for proven routes, waits on that
  pin and its live proof; recording this baseline removes no fallback.

## See also

- [`chief-template.md`](chief-template.md): the chief's operating contract
- [`t3-lane-chief-brief-template.md`](t3-lane-chief-brief-template.md): launching a chief in a T3 thread
- [`chief-handoff-template.md`](chief-handoff-template.md): the handover skeleton
- [`worker-brief-template.md`](worker-brief-template.md): what a dispatched worker gets
- [`afk-mode.md`](afk-mode.md): the unattended-pipeline alternative
- [`../internals/retask-channel.md`](../internals/retask-channel.md): authenticated re-tasking
- [`../internals/lane-calibration.md`](../internals/lane-calibration.md): tiers, effort, wake-up budget
