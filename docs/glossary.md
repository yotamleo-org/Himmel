# Glossary

The one place himmel's fleet vocabulary is defined. Everything else — templates, prefaces, command
files, guard messages, internals docs — links here instead of restating a
definition, because a term defined in two places drifts.

Adding himmel to your own project? A handful of terms cover it: **guard**,
**gate**, **worktree isolation**, **trust path** and **off switch** (listed
as bypass flag), all in the
[harness wiring lexicon](#harness-wiring-lexicon),
plus **chief** and **worker** if you run a fleet. Most of the rest is the
vocabulary of himmel's own development and release process.

It holds two vocabularies: the fleet lexicon (sessions and their roles, below)
and the [harness wiring lexicon](#harness-wiring-lexicon) (the hooks, gates and
scripts that enforce the rules), with an [overlap map](#overlap-map) of where
one invariant is enforced at more than one layer. Per-hook behaviour lives in
[`internals/enforcement.md`](internals/enforcement.md), not here.

## The lexicon

Each headword is the plain name people read in the docs and UI. The repo's own
name, the one that ids, env vars, file names, flags and command names use, is
the alias in brackets. Keep repo identifiers in code spans (`/chief`,
`HIMMEL_CONSOLE_LEG`, `go.sh`). Repo identifiers are being
renamed to the plain names. That migration is a known breaking
change: the old names stop working when their rename PR lands, with no alias
(the four slices that merged before the migration became a breaking change kept aliases, since removed).
They are listed in [Renamed identifiers](migration/renamed-identifiers.md), a
temporary side doc that is removed once the rename is done; the plan is in
[Identifier renames](#identifier-renames).
In prose, say the plain name, and the old name once in brackets the first time.

| Term | Meaning |
|---|---|
| **Agentic OS** | What himmel is: the control plane for AI workflows. It governs, inventories, controls and observes the AI work in your repositories and helps you understand it, across the harnesses and models you already use, to hold cost, safety and quality standards. It adds guarded sessions, handover and memory, a command layer (Jarvis) and its surface (the himmel UI and the other views of the fleet). Every part is modular and can be turned on or off, and it is installed on top of an unopinionated T3 Code, never as a fork of it. It is not itself a harness: that word names Claude Code, Codex and the other agent programs it governs. It is not an agent SDK. |
| **Jarvis** | The agentic OS's command layer: the chief, its workers, the reader and the judge, and the unattended-run parts (arming, shifts). See [jarvis-subsystems.md](jarvis-subsystems.md). In prose say "Jarvis" for the layer and "the chief" for the session that runs it. |
| **himmel UI** [config UI] | The local web app that `himmelctl ui` serves on `127.0.0.1`, where you configure himmel and watch the fleet. Its Fleet page is the one fleet page: every live Claude session, a run view per session, and the chief's board. With the Telegram bridge, the statusline, the morning report and the metrics it is Jarvis's surface. It shows the fleet but gives it no orders; you steer by messaging the chief. See [ui.md](ui.md). |
| **Automated review** [CR, code review] | The review before a pull request opens: a reader, of another model family where there is one, reads the change, a judge checks the request and the proof, and both answer with findings or "none". `/pr-check` starts it. A human read of the PR is "human review". CodeRabbit is a separate reviewer on GitHub and is always spelled out, never abbreviated CR. |
| **Chief** [supervisor session, console] | The operator's chief of staff: a persistent, operator-facing session that owns the shift. It holds the queue lock on its own document. It dispatches workers, watches the fleet, answers their questions and brings you only the calls that need you, and does no implementation itself. `/chief new` starts one. In prose say "the chief"; never "chief session" and never a bare "supervisor": `scripts/telegram/supervisor.ts` is a process keeper. |
| **Judge session** / **judge subagent** [judge, judge call] | A clean, read-only session or sub-agent that says whether a change does what its ticket asks and whether the proof shows it. It answers with a short list of findings or "none". It changes nothing, and it does not merge. A chief can also give a judge a single question to rule on. See [Judge: call and session](#judge-call-and-session). A judge verdict stays "judge verdict". |
| **Reader** | A read-only session or sub-agent, of another model family than the author where there is one. It reads the change for faults and answers with a short list of findings or "none". |
| **Consolidator** | Combines several judges' outputs into one reconciled answer, so the chief does not absorb N judgments. A lexicon term only: nothing in the repo implements it yet. |
| **Relay** [communicator] | Transport. Receives and moves messages and owns the machine wakes. Also called the *communicator* in the design spec; the code name is `relay`. It is a worker of the chief, never a chief. |
| **Worker** [worker session] | A working item: one ticket, one worktree, one brief, one PR. The chief starts workers and each reports back to its chief. A worker has *kinds*: an implementing worker (implements and ships), a relay, and a judge session. Fleet sense only: a bare "worker" is this one; a lane worker or a dispatched subagent worker is always qualified (see [Same word, different thing](#same-word-different-thing)). |
| **Dependency chain** [chain, ticket sequence] | A set of workers that must run in order, because each needs the one before it to merge (the Jira "is blocked by" link; GitHub Actions jobs joined by `needs:`). Fleet sense only; the hook chain and the token chain keep "chain". |
| **Parallel wave** [wave, batch] | A group of workers dispatched together: the unit for which shared files are listed before the start. Argo CD's sync waves are the closest industry precedent. `batch mode` in a cadence script and a ledger batch row are other senses. |
| **Arming** [scheduled launch] | Launching a headed or headless session on a schedule. |
| **Side session** [manual override] | An ad-hoc operator-side session: a whiteboard. It passes work to the chief as a ticket and a brief, never as a relayed ruling. |
| **Succession** [shift handoff] | One chief handing over to the next: the outgoing one arms its successor and writes a HANDOFF (`/chief next`). Not a dependency chain: a dependency chain is workers. |
| **himmel-bus** | The local, hash-chained message bus between a chief and its workers (`marketplace/plugins/himmel-bus`). No session starts it any more; the chief and its workers write T3 thread messages. Its stored records are data, never a ruling, whoever sent them (see [revision channel §3b](internals/retask-channel.md)). It is not the Telegram bridge (`scripts/telegram/bus.ts` is that bridge's own store, which himmel-bus reuses for storage only) and not the file inbox (`inbox-send.sh`, the `handovers/inbox/` files), which stays the fallback transport. |

**Not roles.** *Orchestrator* is not a session role; the word names a script
(`scripts/worktree.sh`) and CI components. *Conductor* is the cross-project
layer, not a role in this fleet.

## Plain names for harness terms

The terms above are defined once, in the lexicon. This is an alias index for
the harness terms, which are defined in the
[harness wiring lexicon](#harness-wiring-lexicon) under their repo names:
ids, env vars, file names, flags and command names carry those names until
their rename slice lands (see [Identifier renames](#identifier-renames)). In prose for people, use
the plain name, and say the old name once, the first time, in brackets.

| Plain name | Old name (alias) | Notes |
|---|---|---|
| **auto-ship step** | leg (initiative sense) | A step `HIMMEL_INITIATIVE` takes by itself, such as prcheck or merge. |
| **usage** | bank | Slice V1 of the rename turned `PARKED-BANK` into `PARKED-USAGE` and the `CADENCE_BANK_*` variables into `CADENCE_USAGE_*`. The old variable names are gone. The marker readers still accept `PARKED-BANK`, because handover docs written before the rename carry it; write `PARKED-USAGE`. |
| **weekly limit override** | bank lift | Renamed by slice V1; the old names are gone. |
| **review-owed marker** | CR marker | Not part of the flow any more, see [Older words](#older-review-and-approval-words). |
| **finding status** | verdict (of a CR finding) | A judge verdict stays "judge verdict". |
| **variant sweep** | class sweep | Replaces "sibling sweep", an earlier interim name. Named for CodeQL's "variant analysis". The `SWEEP` ledger keyword is unchanged. |
| **review round** / **diff-only round** | round / delta round | Docs only. The printed `pr-check:` line is unchanged. |
| **GO file (merge approval)** | GO file | Not part of the flow in Himmel's own repository any more, see [Older words](#older-review-and-approval-words). The other GO is written "judge verdict GO". |
| **off switch** | bypass flag | Never "bypass" alone: `bypassPermissions` is a different thing. |
| **sanctioned script** | chokepoint | Docs only. |
| **warn-only** | advisory | |
| **worker system prompt** | preface | There are six prefaces (worker, worker claudex, worker openrouter, judge, consult, release manager). |
| **usage-cap auto-relaunch** | watchdog | Only where the README, getting-started and why-himmel mean the auto-arm hooks. A wall-clock killer is a "run timeout". |
| **AFK (unattended) mode** | overnight mode | `/overnight-shift` and `overnight-mode.md` were renamed by slice V3 to `/afk-shift` and `afk-mode.md`; the old ones are gone. |
| **soft block (speed bump)** | speed bump | Stops only the accidental form. |
| **revision** | RETASK | The `RETASK` block keyword stays: code parses it. |
| **token** | nonce | "Nonce" stays an alias here; ids keep it. |
| **scheduled launch** | arming | `ARMAUTOMERGE` keeps its name. |
| **shift handoff** | succession | `succession-tracker.sh` and `succession.md` keep their names. |

Not renamed on purpose: handover (the command, the directory and the doc keep
the word; "handoff" already has four senses), trailer (git's own
term), floor, anchor, lane, queue lock. The identifiers that stay are
listed under [Do not rename](#do-not-rename).

## Identifier renames

The first names settled were chief, worker, dependency chain and parallel wave; the rest follow the
rename plan. A row whose slice has not merged is still a plan; until it merges, only the old
name exists. **This migration is a known breaking change**: an old name stops working when its
rename PR merges, so there is no read-both env alias, no wrapper at the old path, no
redirect stub and no alias-pin test. Every old name, its new name and each place the code
uses it are listed in [Renamed identifiers](migration/renamed-identifiers.md), with the order
of the rename PRs and the file names the table below does not name, which are not decided
yet. That side doc is temporary: it is deleted once `git grep` finds no old name outside it,
this glossary (whose family map and do-not-rename list keep the old names on purpose), the
changelog, the frozen fixtures (`*/fixtures/**`) and the handover records (`handovers/`,
which keep the spelling they were written with). The release changelog names the breaking
change.

| Family | Old name | New name | Slice |
|---|---|---|---|
| F1 | `HIMMEL_CONSOLE_LEG`, `_RELAY`, `_JUDGE` | kept (OD-1): historical prefix, set only by launchers | — |
| F1b | `HIMMEL_CONSOLE_{DOC,NAME,WORKDIR,RUNDIR}`, `HIMMEL_CONSOLE_JUDGE_{DOC,QID,EFFORT}` | kept (OD-1) | — |
| F1c | operator-typed `CONSOLE_*` (`CONSOLE_FG_OK`, `CONSOLE_DISPATCH_OK`, `CONSOLE_DISPATCH_DISABLE`, `CONSOLE_CONTEXT`, …) | `CHIEF_*` | V5 |
| F2 | `HIMMEL_LEG_*`, `HIMMEL_LEAN_LEG`, `LEG_*`, `HEADED_ARM_LEG_*` | `HIMMEL_WORKER_SESSION_*`, `HIMMEL_LEAN_WORKER_SESSION`, `WORKER_SESSION_*`, `HEADED_ARM_WORKER_*` (never `HIMMEL_WORKER_*`) | V4a |
| F3 | `CADENCE_BANK_*`, `BANK_LIFT_*`, `CODEX_BANK_*`, `CLAUDEX_BANK_*`, `PARKED-BANK` | `CADENCE_USAGE_*`, `USAGE_LIFT_*`, `CODEX_USAGE_*`, `CLAUDEX_USAGE_*`, `PARKED-USAGE` (usage, not budget) | V1 |
| F4 | `bank-preflight.sh`, `bank-lift.sh` (+ `bank-lift.json`), `bank-monitor.sh`, `bank-attribution.sh`, `bank-status` | `usage-preflight.sh`, `usage-lift.sh` (+ `usage-lift.json`), `usage-monitor.sh`, `usage-attribution.sh`, `usage-status` | V1 |
| F5 | `clear-cr-marker.sh`, `cr-*.sh`, `CR_MARKER*` | `clear-review-marker.sh`, `review-*.sh` (the CodeRabbit scripts to `coderabbit-*`), `REVIEW_MARKER*`; the `<git-dir>/cr-pending/` dir keeps its name (OD-3) | V2 |
| F6 | `headed-arm-leg.sh` | `headed-arm-worker.sh`, since removed | V4b |
| F7 | `leg-*.sh` helpers, `leg-digest*`, `close-wrapped-leg.sh`; profiles `leg-impl`, `leg-bus`, `leg-vm` | `worker-*`, `close-wrapped-worker.sh`; profiles `worker-impl`, `worker-bus`, `worker-vm` | V4b; V4a (profiles) |
| F8 | `scripts/handover/console-kit/`, `leg-preface*.md`, `console-template.md`, `leg-brief-template.md` | the former `chief-kit/` directory, `worker-preface*.md`, `chief-template.md`, `worker-brief-template.md` | T; M (the directory) |
| F9 | `/console`, `console.sh`; skill `himmel-ops:console` | `/chief` only, `chief.sh`, `chief-context.sh`; skill `himmel-ops:chief`; agents `judge`, `judge-ro` (never `chief-judge*`). The Claude command aliases were removed; Telegram bridge aliases are separate. | V5 |
| F10 | `overnight-shift`, `overnight-mode.md`, `OVERNIGHT_*`, `HIMMEL_OVERNIGHT`, `HIMMEL_INITIATIVE_OVERNIGHT` | `afk-shift`, `afk-mode.md`, `AFK_*`, `HIMMEL_AFK`, `HIMMEL_INITIATIVE_AFK` | V3 |
| F11 | `watchdog` (auto-arm hooks only) | `auto-relaunch` in prose; ids keep the old name until a new id name is chosen | — |
| F13 | `class-sweep`, `missing-class-sweep` (the `SWEEP` ledger keyword is unchanged) | `variant-sweep`, `missing-variant-sweep` | V2 |
| F14 | `speed bump` (message text) | `soft block` | D |
| F15 | fleet-sense `chain`, `wave` (and the interim `ticket sequence`, `batch`) | dependency chain, parallel wave: glossary and prose only; no fleet-sense identifier exists. Reserved forms: `DEPENDENCY_CHAIN_*`, `PARALLEL_WAVE_*` | R2, T, D |
| F16 | tick fields `legs=`, `legset=`, `bank=` | `workers=`, `workerset=`, `usage=`; `tails=` and `parked=` keep their names | T |
| F17 | hooks `block-leg-askuserquestion.sh`, `guard-leg-wakeup.sh`, `console-compact-reinject.sh`, `guard-console-foreground.sh` | `block-worker-askuserquestion.sh`, `guard-worker-wakeup.sh`, `chief-*` | V4a; V5 |

F12 (`chokepoint-*`, docs-only) is on hold. Session-name suffixes (`-console`,
`-relay`, `-N<k>-`, `-judge-<qid>`) are data contracts and are not renamed;
`-chief` may only be accepted in addition.

## Do not rename

Names that stay as they are, and why. A rename slice and the old-term lint skip them.

| Name | Why it stays |
|---|---|
| The `HIMMEL_CONSOLE_*` prefix (OD-1) | Identity markers set only by launchers and typed by no operator. Renaming them touches the strip, deny and needle sites and the guards that read them, which is one high-risk slice (V5-ID), held unless the operator overrules. |
| **`HIMMEL_WORKER`** | The dispatched-lane security marker (hook integrity, the worker write fence). A worker does not carry it, so a worker name must never start with `HIMMEL_WORKER_` unless `SESSION_` follows. |
| The `<git-dir>/cr-pending/` dir (OD-3) | An on-disk name nobody types, with readers in three languages; one missed reader fails open on `gh pr create`. |
| The `RETASK` block keyword | Code parses it. Prose says "revision". |
| The `worker-burn:` PR-body line, `SWEEP` ledger rows, tick `tails=` and `parked=` | Data contracts. |
| The Results markers (`LIVE`, `WRAPPED`, …) | Data contract; `PARKED-BANK` was renamed to `PARKED-USAGE` by slice V1; handover docs already written keep the old spelling. |
| `2026-07-28-chain-ledger.md`, frozen fixtures (`*/fixtures/**`) | Recorded data. |
| The session-name suffix `-console` | A data contract (`-chief` is accepted in addition). |
| The initiative chain `workers.sh` / `resolve_workers` | The auto-ship step sense, not the fleet sense. |
| The hook chain (`RUN_HOOK_CHAIN_*`, `--chain`) and `/himmel-ops:himmel-update`'s "dependency chain" | Other senses of chain. |
| Lane-worker files (`stop-worker.sh`, `reconcile-workers.sh`) | Other sense of worker. |
| The `arm-*` ids: `auto-arm-on-cap.sh`, `auto-arm-on-subagent-cap.sh`, `HEADED_ARM_*`, `ARMAUTOMERGE`, and every other `arm-*` script or file and `ARM`-named env id, for example `AUTO_ARM_*`, and `ARM_*` (decision 1969, ARM-PROSE) | The verb is correct English for what the scripts do, and the ids have a large blast radius: `arm-resume` alone touches about 190 files, `HEADED_ARM_*` about 117, with session names, systemd units and live allow rules on top. Only the prose changes: "arming" becomes "scheduled launch" and "auto-arm hooks" becomes "auto-relaunch hooks". Eval arms and `arm64` are other senses. |

## Who holds what

| | Chief | Worker | Reader | Judge |
|---|---|---|---|---|
| Queue lock on the **chief's** document | yes | no | no | no |
| Writes the change | no | yes | no | no |
| Says whether the change is good | no | no | yes: faults | yes: the request and the proof |
| Widens a worker's task | yes | no | no | no |
| Pushes to main | no | no | no | no |

Who merges: in Himmel's own repository GitHub does, once its required checks
are green; the worker only turns automatic merge on. A change from outside or
from a robot account also waits for the operator's approval. In your own
project you decide; see [How a change ships](guide/how-a-change-ships.html).

How a chief changes the task of a running worker, and when it must quote the
token of the brief, is in
[`internals/retask-channel.md`](internals/retask-channel.md).

## Judge: call and session

A judge reads, checks and answers. It does not implement, push or merge.

| Shape | What it is | Brief |
|---|---|---|
| judge **session** | a read-only session of its own, for example a T3 Code thread on another model family | `.claude/agents/judge.md` |
| judge **subagent** [judge call] | an in-process child (`.claude/agents/judge.md`, or `judge-ro.md`) for one question that fits in one dispatch | `.claude/agents/judge.md` |

## Session-name suffix contract

Session names carry the role, and tooling reads it back:

| Name contains | Meaning |
|---|---|
| `-console` | a chief (`<PREFIX>-nextleg-<date><letter>-console`); `-chief` may be accepted in addition |
| `-relay` | a relay |
| `-N<k>-` | a worker (session `<TICKET>-N<k>-<slug>`, doc `<TICKET>-N<k>-<slug>-<date>-RESUME.md`, label `N<k>`, a successor `N<k>b` is a distinct session; the legacy `…-leg[N]<k>-…` doc spelling is still read — `scripts/lib/worker-identity.sh`) |
| `-judge-<qid>` | a judge session (`HIMMEL-<ticket>-judge-<qid>`) |

Tools read a worker from `scripts/lib/worker-identity.sh` (so a worker whose slug
says `console` is still a worker); `verdict-template.md` keys on `-judge-<qid>`.
Renaming a suffix silently breaks that reading.

## Lane

A **lane** is a dispatch backend a worker or subagent runs on (`--lane
native`, the Codex T3 lane, the critic and bulk lanes); `/lanes` prints
the set available on this machine. It is not a role, and not a parallel wave.

## Planning model

How work is grouped, sized and shipped. The layers, widest first:

| Term | Meaning |
|---|---|
| **Sector** | An abstract, cross-version area of the system, wider than any one feature (example: an "identity" sector holds RBAC and users). It is neither a Jira epic nor a Jira Component (a Component is one concrete part, such as the frontend or one module). A sector matures as its epics' features become usable. In Jira (being rolled out): a single-select **Sector** field for the primary sector, and `sector2-<name>` labels for secondary ones. Sectors are optional for adopters; each project may define its own list. |
| **Epic** | One capability inside a sector, built in phases across versions: a deliverable body of work with its own done-condition, never a container for a whole sector. Every epic has one primary sector, plus secondary sectors only when the match is strong. Its tickets form a dependency chain, ordered with `blocks` links. |
| **Ticket** | A Story, Task or Bug: one phase or increment of an epic, or a standalone piece of work that the Sector field alone groups. One ticket = one worker = one worktree = one PR. |
| **Subtask** | A step that shares its ticket's PR. |
| **Version** | One promise with a name. The promise is a short list of plain sentences, each either true or not true, never partly true. The version holds every ticket needed to make those sentences true. Work comes in through one door, made of rules in code: a mild new ticket goes to the backlog unless the promise needs it, an operator ask or a High or Highest ticket goes into the current version, and the chief decides the rest and writes down why. Once in, a ticket is finished in that version; nothing leaves except by the operator's own act, in real urgency to cut. The version is cut when it holds nothing open, each sentence is shown true, and the operator confirms. Finished scope comes before a date, so a version can run long; it is converging when the line of tickets done closes on the line of every ticket that ever came in. The expected end and planned versus delivered are still recorded, for learning only: they never cut or move anything. Its number says what kind of change it is: fixes, or new abilities. Three words stay apart: the version is the name and number of one state of himmel, the release (the cut) makes it available, and the plan behind it is the promise and its tickets. |
| **Intake** | How work enters a version that is already frozen: the [intake gate](#follow-ups-and-intake). A frozen version takes a new ticket with `--gate must:<decision>` or `receipt`, as an operator ask or a High or Highest ticket placed by the four rules, as a `--remainder` follow-up of a ticket it already holds, or on the operator's words; a label, `--gate critical` or `regression`, and an ordinary follow-up only propose it. Each admission is recorded. Before the freeze, work enters through planning. |
| **Door** | The fixed rules in `scripts/jira/src/release/door.ts` that place every INTAKE, REVERSION and DISCHARGE request with no model call (the model release judge is parked; the release manager keeps STATUS, BURN-DOWN and READY). An operator ask goes to the version it names or the current one, a High or Highest ticket to the current version, and a mild ticket to the backlog; a label or gate that asks for a frozen current only proposes it. `jira create` runs the same rules at filing, so a ticket it places never reaches the door. The tick's `unplaced=` counts open tickets the door has not placed and `serious-later=` counts serious tickets in a later version. |
| **Cap gate** (removed) | The check `jira create` once ran against a count of open follow-ups in the current unreleased version. It is gone: no count of what a version holds refuses, labels, redirects or displaces a ticket, so a version keeps every ticket filed into it and a Highest Bug is never sent out of its version for the version's size. Whether a version has grown too large is read from its trend, not from a number. The residual verb (`--residual-of`) files a follow-up of a declared project through the four rules at filing: a Medium one goes to the backlog, a High one to the current version, and a gate or label on it only proposes the current version; only `--gate must:<ref>` or `receipt` files it into the current version. A project no declared release names keeps the class route in `docs/release/follow-up-triage.md`. A Highest Bug with no `--fix-version` goes to the current version by rule H, and a `--gate must:<ref>` or `receipt` Bug takes the earliest unreleased version. `--follow-up-of <key>` stamps the `residual` label and links the parent. Labels `over-cap`, `residual-overflow` and `residual-displaced` are no longer written. |

**Maturity ladder.** A feature, and through its features a sector, climbs:
Idea → POC → Usable → Proven (end-to-end or on a VM) → Hardened (monitored
and wired into the checks that keep it working).

**Ticket lifecycle.** Jira statuses follow the work: started → built and
proven → reader and judge → pull request → CI → merged. Review runs before the
pull request exists. A ticket with an open pull request has the status that pull
request gives it (`In Progress`, `In Review` or `IN CI`), and a wait is a hold
(`ticket-hold.sh`). The
dependency graph is not a status: it is checked before a ticket is pulled or
dispatched, and feeds its priority and availability.

**The sectors.**

| Sector | Covers |
|---|---|
| Fleet orchestration | Chief and workers, lanes and model routing, delegation and briefs, the message bus. |
| Ship loop | From commit to merge: review, CI and merge. |
| Safety & enforcement | Guards, the structural permission layer, hook and settings wiring. |
| Cost & efficiency | Usage banks, token cost, budget planning. |
| Visibility | Observability and failure feedback, the fleet UI, the Telegram side of remote ops. |
| Quality & proof | CI and test infrastructure, station and VM ops, tool evals and dependency bumps. |
| Deployment | Install, setup, update, uninstall, and the himmel UI and CLI. |
| Knowledge & steering | Retrieval (qmd), the luna vault and knowledge capture, steering docs and skills. |
| Planning & tracking | Jira and roadmap tooling, the version model, the ticket standard. |

## Follow-ups and intake

What happens to the work a review finds and leaves for later, and how work gets
into a version that is already frozen. The three classes are defined in
[`release/follow-up-triage.md`](release/follow-up-triage.md), which is where a
reviewer decides the class. Plain word first, the industry name where one
exists, the code word last.

| Term | Meaning |
|---|---|
| **Follow-up** (code word: residual) | Work a review or a PR found and left for later, filed as its own ticket linked to the parent. Example: a review finding deferred at round 3. Used in `jira create --follow-up-of`, the `residual` label and `ledger-append.sh --verdict deferred`. Docs say "follow-up"; labels and flags keep "residual". |
| **Follow-up depth** | 1 for a follow-up of shipped work, 2 for a follow-up of a follow-up, and so on. Depth 2 or more is filed with no version of its own: the backlog for a project no declared release names, and the door rules its INTAKE for a declared one. Label `residual-depth-N`. |
| **Escape** (industry: escaped defect) | A real flow is broken today: a wrong result, lost or corrupted data, a flow that cannot finish, or a guard that refuses (or fails open on) an ordinary command someone typed. Fixed in the version in progress, which is not done while it is open. Example: every bash-AST guard failed closed under jq 1.7. Flag `--fu-class escape`, label `fu-escape`. A follow-up of a declared project is placed by the door from its priority, not by this class. |
| **Hardening** | The maturity-ladder step from Proven to Hardened, never software-security hardening. The feature works, but nothing would tell us if it broke or decayed: no test goes red, the board shows nothing, the chief is not told. The hardening fix adds the alarm. Every hardening follow-up carries one reason code. Example: a checksum row that cannot fail. Flag `--fu-class hardening --fu-why <code> --fu-override <id>`, labels `fu-hardening`, `fu-why-<code>` and `fu-override`. The verb files a hardening follow-up only with `--fu-override`, a judge verdict id (`XX-jNNNN-N`) or a chief decision number (`decision-<n>`), an unverified audit label: only its shape is checked ([`release/follow-up-triage.md`](release/follow-up-triage.md#what-the-verb-files)). |
| **Reason code** | Why a follow-up is hardening, one of five: `unseen-failure`, `no-check`, `vacuous-check`, `no-recovery`, `silent-rot`; each is defined in the table in [`release/follow-up-triage.md`](release/follow-up-triage.md#the-three-classes-as-questions-asked-in-order). Flag `--fu-why`, label `fu-why-<code>`. A hardening filing without a code is a usage error. |
| **Polish** | It works, and an existing check would catch it breaking. It could just be nicer: wording, tidier code, a cleaner screen, an extra figure, or a guard closed against a trick nobody types by accident. Polish is not filed: the verb refuses `--fu-class polish`, and it never holds a version back. How it is noted instead: [`release/follow-up-triage.md`](release/follow-up-triage.md#what-the-verb-files). |
| **Deferred escape** | A follow-up that was deferred and later caused an escape. Counted per version as claim B, "deferral lets bad bugs through". Recorded by `scripts/cr/mark-deferred-escape.sh`, label `deferred-escape`; read by the stability scorecard and `scripts/release/followup-report.sh`. |
| **Frozen scope** (industry: scope freeze; code word: frozen set) | The tickets a version holds on its freeze date (`frozen: <date>` in the version description). After the freeze, new work enters only through the intake gate, an operator ask or a High or Highest ticket (the four rules), or the operator's words; a label, a critical or regression gate and an ordinary follow-up only propose it. |
| **Intake gate** | The check a filing into a frozen version must pass, naming one of four kinds: `critical`, `regression`, `must:<decision>` (industry: release blocker) or `receipt`. Flag `jira create --gate`; the same flag is required to move a ticket into a frozen version. In `jira create`, `must:<decision>` and `receipt` file the ticket into the version, while `critical` and `regression` go to the four rules and only propose a frozen current. |
| **Receipt** | A ticket filed to record work being dispatched now and closed within a day. It enters a frozen version through `--gate receipt`. |
| **Admission** | The ledger record that a ticket entered a frozen version, with its gate and who admitted it (`kind: rm-admit`; a chief override is recorded as such). `kind: filed` is the row `jira create` writes for a placement the four rules made into a declared version, with its `rules:*` ground and, when words placed it, the operator record. |
| **Backlog** / **icebox** | Backlog: no version, waiting for planning. Icebox: parked indefinitely in the ICE project and out of every count (`ice-followups.sh`). |
| **Ad hoc** / **station ad hoc** | Ad hoc: a quick fix for our own setup, filed with no version. Station ad hoc: a reversible change made on the station before its repo fix, recorded under the label `station-adhoc` so the repo fix is never dropped. |
| **Operator-directed** | Filed on the operator's explicit instruction. Label `operator-directed`. |

## Industry terms

Where a himmel word maps onto a term in the
[Dictionary of AI Coding](https://github.com/mattpocock/dictionary-of-ai-coding),
or onto a term another framework or tool coined, this row names it instead of
redefining it.

| Industry term | In himmel |
|---|---|
| Automated check | A gate: a hook, a pre-commit or pre-push check, a CI job. Deterministic, pass or fail. |
| Automated review | The reader and the judge, started by `/pr-check`. An agent reviews another agent's work, so it is not deterministic and it is not a check. |
| Human review | The operator reading a PR. Write it out, never "CR". |
| Handoff, handoff artifact | A handover doc, a RESUME doc or a HANDOFF file. The artifact is a secondary source: verify it against the code. |
| Compaction, autocompact | The summary Claude Code writes when the context fills. `Compact instructions` in `CLAUDE.md` steer it. |
| AFK | A session left unattended. Overnight mode and arming are two ways to start one. |
| Subagent | A judge call or an `Agent` dispatch. In the dictionary a subagent cannot spawn another; himmel allows deeper trees under the spawn-depth cap in the environment. |
| Progressive disclosure | Lean-invoke: a slash command run on demand instead of an always-loaded rule. |
| Smart zone, attention degradation | No reason of ours to stop a session: it compacts at its provider's point (`internals/worker-context-guard.md`). |
| Primary source, secondary source | The code and tests are primary. A handover doc or a memory line is secondary. |
| AX | `internals/context-architecture.md`: what a session sees, what loads always and what loads on demand. |
| Memory system | `MEMORY.md` plus its topic files. The index routes; it does not store. |
| Supervisor (LangGraph) | The chief. LangGraph's `langgraph-supervisor` names the agent that routes work to worker agents; himmel uses `/chief`. |
| Orchestrator-workers (Anthropic, "Building effective agents") | The chief and its workers: one session splits the job, workers do the parts, the chief synthesizes. himmel has no role named "orchestrator". |
| Handoff (OpenAI Agents SDK) | There a handoff passes a conversation to another agent. himmel keeps "handover" for the command, the directory and the doc, because "handoff" already has four senses here (see Same word, different thing). |
| LLM-as-a-judge (Zheng et al., 2023) | A judge session or subagent: a clean model that rules on one question. |
| Sync wave (Argo CD) | A parallel wave: ordered groups whose members run together. |
| Variant analysis (CodeQL) | The variant sweep: find every variant of a fixed bug. |

## Same word, different thing

Some words in this glossary also have a second sense somewhere else in the repo.
The rows below are the ones that still do. Senses that were renamed to avoid a
collision are not listed: they now use the new wording.

| Word | What it means in this glossary | Other things it is used for | How to tell which one |
|---|---|---|---|
| **judge** | A judge session or subagent that rules on one question. A review by the CR critic panel is a "panel review", and an independent check in the token-economy docs is a "validator". | `follow-judge`, the judge pass of the X follow-list scorer. It is being renamed to follow-scorer (ticket to come). | A judge session writes a verdict file for the chief. The follow-list judge pass scores one account and feeds a queue. The charter is `marketplace/plugins/obsidian-triage/tools/follow-judge-charter.md` and the queue is `_judge-queue.jsonl`. |
| **chief** | The session that runs the shift (formerly supervisor session, console). | "Chief judge", a real title for the head judge. | The fleet docs and `/chief` mean the session. A title means the other, which is why the judge agent ids are `judge` and `judge-ro`, never `chief-judge*`. |
| **worker** | A worker: one ticket, one worktree, one PR (formerly worker session). | A lane worker (a process on a dispatch backend: `scripts/lanes/stop-worker.sh`), a dispatched subagent worker (`internals/worker-spawn-matrix.md`), a Codex lane worker, `reconcile-workers.sh` and `max_workers`. Also `HIMMEL_WORKER`, the dispatched-lane marker, which a worker does not carry. | A bare "worker" is the fleet sense; every other sense is qualified (lane, subagent, Codex lane). Worker env names are `HIMMEL_WORKER_SESSION_*`, never `HIMMEL_WORKER_*`. |
| **chain** | A **dependency chain**: workers that must run in order. A bare "chain" is never the fleet sense in new prose. | A serial hook chain and the hook runner's `--chain` flag; the token chain of a succession (`worker-sections/succession.md`); the handover skill's chain files (`next-session-N.md`); `/himmel-ops:himmel-update`'s five-item dependency chain; the dependency supply chain of package security (see the overlap map); the pin chain (`PIN_CHAIN_*`). | "Dependency chain" next to tickets or workers means the fleet sense. The `/himmel-ops:himmel-update` docs and package security use the same two words for the other senses. Hooks, tokens and chain files always carry their qualifier. The hook sense is in `architecture.md` and `harness-compat.md`. |
| **wave** | A **parallel wave**: a group of workers started together. | The idiom "wave … through" ("a guard must not wave it through"); a subagent wave (`FIRST_WAVE` in `lane-readiness.mjs`); Argo CD sync waves. | "Parallel wave", or a wave of workers or tickets, means the fleet sense. The idiom is a verb. A subagent wave is a burst of `Agent` dispatches inside one session. |
| **batch** | Not a fleet term any more: a group of workers started together is a parallel wave ("batch" was an earlier interim name). | `batch mode` in a scheduled script, a ledger batch row, a panel batch spec. | A fleet doc means a parallel wave. A script flag or a ledger means the other. |
| **armed** | Arming (scheduled launch): launching a session on a schedule. | Opt-in auto-merge (`ARMAUTOMERGE`). That use of "armed" is kept on purpose. Starting a Monitor loop is no longer called arming, and the tick now runs in `chief-wait.sh`. | A session or a schedule means arming. A PR merge means the other. |
| **orchestrator** / **coordinator** | Not session roles. | The external pattern catalog's names for the parent session. | A pattern description means the catalog, `orchestration-patterns.md`. |
| **GO** | The chief's GO file that authorises one merge ([older word](#older-review-and-approval-words)). | A judge verdict `GO` or `NO-GO`, written by `write-verdict.sh`. | In prose write "judge verdict GO" for the verdict and "GO file" for the merge authorisation. The verdict format is in `handover/verdict-template.md`. |
| **supervisor** | The industry word for the chief ("supervisor session" is an accepted prose alias; the command is `/chief`). Never a bare "supervisor" in himmel prose. | `scripts/telegram/supervisor.ts`, the process that keeps the Telegram poller alive. Also a generic "external timeout or supervisor" in the shell docs. | A session means the chief. A bun process or a restart loop means the other. |
| **handoff** | A session passing its work to another: a handover doc, a RESUME doc, a HANDOFF file. | A scope handoff, a launch handoff, and the anchor handoff (`anchor-handoff.sh`). | The fleet docs mean the document. A launcher or a gate script means the other. |

## Harness wiring lexicon

The words the enforcement surface uses: deny messages, `scripts/hooks/`
headers and [`internals/enforcement.md`](internals/enforcement.md).
One definition per term; a word under *Avoid* is a synonym to replace with the
canonical term. Script names without a directory live in `scripts/hooks/`.

### Mechanisms

| Term | Meaning | Avoid |
|---|---|---|
| **Hook** | A script an event runs. Six homes: a Claude Code hook (`.claude/settings.json`), a plugin hook (`marketplace/plugins/himmel-ops/hooks/hooks.json`), a Codex hook (`.codex/hooks.json`, through `.codex/run-hook.sh`), a git hook (in Himmel's own repository the pre-commit checks of `.pre-commit-config.yaml`; in your project also the commit-msg and pre-push hooks the install adds), the installed `reference-transaction` shim (`install-main-ref-transaction.sh`), and the installed single-writer `pre-push` shim (`install-single-writer-floor.sh`, which runs `check-single-writer-push-floor.sh`). The `himmel-guard`, `lean-skills`, `obsidian-triage` and `qmd` plugins carry their own `marketplace/plugins/<name>/hooks/hooks.json` too. One home sits outside those files: the `rtk hook claude` PreToolUse rewriter that `rtk init -g` registers in the user's `~/.claude/settings.json`. `SessionEnd` and `Stop` are events inside the homes above, not homes of their own. | trigger |
| **Wirer / inventory** | The two scripts that write hook entries, each from its own hand-kept ordered list (the inventory): `wire-hook-bash.mjs` (`EXPECTED_SCRIPT_ORDER`, into `.claude/settings.json`) and `wire-plugin-hook-bash.mjs` (`EXPECTED_HOOKS`, into the himmel-ops `hooks.json`). A wirer run installs an inventory entry its target lacks. | hook list |
| **Impostor** | A `scripts/hooks/*.sh` call under an event the wirer owns (`PreToolUse`, `PostToolUse`, `SessionStart`) that its inventory does not list; `wire-hook-bash.mjs` refuses it. | — |
| **Hook runner** | `run-hook-with-bash.js`: runs one hook, or a `--chain` of them in one process, under the right bash on every platform. The Codex twin is `.codex/run-hook.sh`. | wrapper |
| **Guard** | A PreToolUse hook that can deny a tool call before it runs (`block-*`, `guard-*`). It judges the call's text, not its effect. A guard works only where a hook list starts it; `scripts/hooks/` also keeps programs that nothing starts ([the list](../scripts/testing/unwired-hooks-allowlist.txt)). A "guard" in a file name does not mean this role: `stop-chief-idle-guard.sh` is a Stop hook. | gate (for a session hook) |
| **Gate** | A check that stops work moving to its next stage: a git hook (commit, push), a CI job, or a condition of the merge (the reviewer gate, the green-CI gate, the trust-path gate). | guard (for a git or CI check) |
| **Fence** | A guard that confines writes or egress to an allowed set and that the session cannot lift (the egress fences). It fails closed. | wall |
| **Speed bump** | A guard documented as stopping only the accidental shape; a determined caller can route around it. Its header says so. | fence |
| **Floor** | The deterministic minimum that still holds when every other layer is absent: the destructive-command floor (`block-destructive-commands.sh`, shared by Claude and Codex) and the single-writer force-push floor (`check-single-writer-push-floor.sh`). | baseline |
| **Gate integrity** | A gate's own collaborators are fixed paths, never environment seams, so a contaminated environment cannot forge the evidence it reads. The merge gate in a project works this way: when one of them is missing or cannot be read, it refuses with `GATE INTEGRITY` in the message. | — |
| **Reviewer mode** | A reviewer's row in `scripts/handover/critics.json` says `hard`, `best-effort` or `advisory`. A hard reviewer that cannot review the head holds the merge; a best-effort one is relaxed (a NOTE) when it cannot review. A finding a hard or best-effort reviewer did post must be resolved either way. An advisory row's open findings print a NOTE until its `precision` reaches `advisory_precision_floor`; then the row is hard. Walkthrough: [daily-loop step 7a](daily-loop.md#7a-review-comments-on-the-pull-request). | soft gate |
| **CI release** | Retired. It was an opt-in (the `CI_GO_GATE` repository variable set to `on`) under which the station added the `ci:go` label once the review gate passed at a head, and that label event started the heavy CI jobs. A pull request's CI now starts every job at once and ignores both. | CR-first trigger |
| **Advisory** | A hook or check that prints and never blocks (exit 0): `scripts/cr/doc-freshness-advisory.sh`, `qmd-staleness-notice.sh`, `jira-nudge-on-end.sh`, the `api` backend tier. | soft gate |
| **Nudge** | A hook that steers a habit rather than protecting a secret or a checkout (`jira-nudge-on-end`, `inject-worktree-nudge`). Advisory-only versus may-deny is a separate axis, so both kinds count: some only print, some deny. A denying nudge fails open on its own errors (missing `jq`, unparsed input). Its opposite is a security fence, which fails closed. | — |
| **Watchdog** | A hook that watches a resource and acts on its own, deliberately fail-open: `auto-arm-on-cap.sh` blocks once as a usage cap nears, to force a handover; it schedules no resume. Only the Mac setup script can add it. | monitor |
| **Chokepoint** | The one sanctioned script for a privileged action, registered with its seam variables in `scripts/chokepoints.json` (for example `stop-worker.sh`, which ends a worker). Agents run it by its literal path. | wrapper, helper |
| **Seam variable** | An environment variable a chokepoint reads as a test seam or opt-in. Set only in the launching shell, never as a per-call `VAR=` prefix. | override |
| **Bypass flag** | An environment variable that switches one guard off for a whole session, set in the launching shell (`EDIT_ON_MAIN_OK=1 claude`); a per-call prefix never reaches a hook process. Registry: `scripts/himmelctl/lib/bypass-flags.json`. | escape hatch |
| **Fail-open / fail-closed** | What a guard does when it cannot evaluate (missing `jq`, unparsable input): allow, or deny. Hygiene guards fail open, fences fail closed. | — |
| **Classifier** | Claude Code's auto-mode permission classifier: model judgement on a call no allow rule matched, denying by named category (`[CI Bypass]`, `[Merge Without Review]`, `[Out-of-Place Publication]`). Not a himmel script. Codex has none. | the guard |
| **Allow rule** | A literal entry the native permission matcher compares against the command *text*. A `VAR=` prefix, a quote, `$(…)` or a compound drops the call to the classifier; `auto-approve-safe-bash.sh` approves the shapes the matcher refuses. | whitelist |
| **Hook integrity** | Every guard script pinned to its committed blob hash at session start (`record-hook-integrity.sh`); a pinned guard edited mid-session locks tool use. | — |
| **Shadow ledger** | `scripts/trust/shadow-ledger.mjs`: a hash-chained record of approval-shaped decisions. Off until you turn it on with `himmelctl trust on`. | audit log |
| **Trust path** | A file that decides whether other changes are safe: your merge gate, your hooks, your CI checks and the list itself. A change to one can switch a safety check off, so in your project a pull request that touches one does not merge from a Claude session; you merge it yourself, at your Git host or in your own terminal. The list lives in `scripts/ci/ci-trust-paths.txt` on your default branch and is never read from the pull request. Add any file that guards your project (deploy scripts, release config). Details, and the signed approval that is the one exception: [install guide](setup/install.md#persist-commit-it-before-you-branch). | protected file |

### Places and identity

| Term | Meaning | Avoid |
|---|---|---|
| **Primary checkout** | The repo's main working tree, the directory holding `.git`. No feature edits land there. | main repo, root checkout |
| **Worktree isolation** | The rule that feature work happens in a worktree (`.claude/worktrees/<slug>`), never on `main` in the primary checkout. | — |
| **Anchor** | The primary checkout's absolute path, from which gate writers run. `scripts/cr/anchor-handoff.sh` hands a relative entry over to the anchor's copy, so bytes a branch controls never run as the gate. | — |
| **Single-writer** | The rule: one writer per working tree and per state document, many readers. | — |
| **`.single-writer`** | A gitignored sentinel file at a repo root that lets that repo commit on `main` by design (vaults, state repos); clones without it stay protected. | — |
| **`.himmel-dev`** | A sentinel file that marks a checkout in which Himmel itself is developed, so checks meant only for that run there. | — |
| **Queue lock** | `scripts/handover/queue-lock.sh`: one writer per handover document; acquiring prints the release token. | mutex |

### Review and merge

| Term | Meaning | Avoid |
|---|---|---|
| **Required check** | A check on GitHub that must be green before a pull request can merge. | — |
| **Ticket ID** | The ticket number a commit subject and a pull request title carry. In your project the commit hook asks for it; you can turn that off. | — |
| **Impacted suites** | The test suites that a change can affect. A pull request on Himmel runs only these; all suites run on main after a number of merges and once a night. | affected tests |

### Older review and approval words

Himmel's own changes do not use these any more. The programs are still in the
repository, old records use the words, and the merge gate in your project still
reads a recorded review where there is one.

| Term | What it meant |
|---|---|
| **CR marker** [review-owed marker] | A file that a push wrote and that kept a pull request from opening until a review had passed. Nothing writes or reads it at a push or a pull request today. |
| **CR ledger** | `cr-critic-scores.jsonl` in the git common dir: one row per reviewer that answered at a commit. `/pr-check` adds its reader and its judge, and the merge gate in your project reads them. |
| **Verdict (CR)** | The answer recorded for one review finding: fixed, disproved or deferred to a ticket. |
| **Variant sweep** [class sweep] | The list of every place with the same fault, recorded with a finding. |
| **Round**, **delta round** | One counted run of the old review panel, and the one shorter run allowed after the third. |
| **Ready-check** | The chief's numbered checks before it signed a GO. |
| **GO / GO file** | The chief's signed approval for one pull request at one commit. Today the merge gate in a project asks for it in two cases: a worker that a chief started wants to merge, or the change touches a [trust path](#mechanisms). |
| **Attestation trailer** | The lines `Platforms tested:` and `Security reviewed:` in a commit. No check asks for them on a pull request today. |
| **Preface** | The rules that older start scripts added to every worker's instructions ([`handover/worker-preface.md`](handover/worker-preface.md)). Today a worker follows `AGENTS.md` and its brief. |

### Fleet plumbing

| Term | Meaning | Avoid |
|---|---|---|
| **Bank** [usage] | The subscription usage budget (5-hour and 7-day). `scripts/lib/usage-preflight.sh` prints one verdict token (`PROCEED`, …) and always exits 0. | quota |
| **Bank lift** [weekly limit override] | `~/.himmel/state/usage-lift.json`, which relaxes the 7-day bank check. Only the operator sets it. | — |
| **Plugin profile** | A plugin set a session launches with (defined in `scripts/lanes/plugin-profiles.json`). | — |
| **Brief** | In this glossary, the per-worker header of a handover document, not a task prompt (`brief.md` and `--brief-file` name whole task prompts). It holds: ticket, worktree, base commit, token and chief. | — |
| **Nonce** [token] | A token a brief can name; a message that widens the task must then quote it ([`internals/retask-channel.md`](internals/retask-channel.md)). | password |
| **Tick** | `scripts/handover/chief-kit/tick.sh`: one batched snapshot line of the fleet, read from each worker's newest status-marker bullet. | poll |
| **Waiter** | `scripts/handover/chief-kit/chief-wait.sh`: the chief's one background command, silent until the first real event, then it exits. | monitor loop |
| **Board** | The chief's board: a generated HTML page of fleet state and worker phases. | dashboard |
| **Tracker** | The ticket backend a run uses, `TRACKER=jira\|github\|local\|none` ([configuration](configuration.md)). | — |
| **Status marker** | The leading word of a worker's Results bullet (`LIVE`, `FINDING`, `RESOLVED`, `READY`, `BLOCKED`, `HALTED`, `WRAPPED`, `PARKED-USAGE`, `RESUMED`), written by `scripts/handover/chief-kit/append-results.sh`. | state |
| **Ponytail comment** | A retired code-comment marker for a deliberate simplification; the ceiling it recorded is now a row in the ceilings ledger ([`internals/code-comments.md`](internals/code-comments.md)). | TODO |
| **Backend tier** | The registry `scripts/backends.json`, which says for each service whether the CLI or the MCP server comes first. Agents follow it as a rule; nothing enforces it. | — |

### Same harness word, different thing

Renamed senses are not listed. A sentinel file is `.single-writer` or
`.himmel-dev`, an identity variable is `HIMMEL_CONSOLE_LEG`, and a ponytail
comment is the retired code-comment marker, now a ceilings-ledger row.

| Word | What it means in this glossary | Other things it is used for | How to tell which one |
|---|---|---|---|
| **marker** | Two things: a status marker and the older CR marker. | Nothing else now. The other former uses are renamed: sentinel file, identity variable and ponytail comment. | A status marker is the leading word of a Results bullet. The CR marker was an untracked file under `.git/cr-pending/`. |
| **verdict** | One disposition per review finding, written by `write-verdicts.sh`. | A judge's verdict file. The one-word answer `usage-preflight.sh` prints. These are three different objects. | A review verdict sits in the CR ledger. A judge verdict is a file written for one question (`handover/verdict-template.md`). The bank token is script output. |
| **ledger** | The CR ledger, one row per critic that responded at a head. | The shadow ledger, the claudex inbox ledger, and the bank-preflight ledger row. | Name which one. The CR ledger is `cr-critic-scores.jsonl` in the git common dir. |
| **board** | The chief's board, a generated HTML page of fleet state. | The Jira board, set by `JIRA_BOARD_ID`. The chief's board does not replace it. | A `JIRA_BOARD_ID` or a Jira URL means the Jira board. |
| **tracker** | The ticket backend a run uses, `TRACKER=jira\|github\|local\|none`. | The roadmap page `tracker.py`, until its rename ticket lands. The version-first roadmap view. Neither is the `TRACKER` backend. | The `TRACKER` variable means the backend. A page or a ticket means one of the others. The page is `scripts/handover/chief-kit/tracker.py`. |
| **profile** | A plugin profile: the plugin set a worker starts with. | An install profile. An MCP profile. `CR_PROFILE`, the critic tier switch (`free,paid`, or `none` to skip the panel). The `himmelctl` install profile (`starter`, `luna`, `operator`, `custom`). | The first argument of `scripts/lanes/profile-settings.sh` is the plugin profile. `CR_PROFILE` is an env var read by `scripts/cr/critic-panel.sh` and set in `.env.example`. The `himmelctl` profile is a wizard answer (`docs/setup/new-machine.md`). The others live in `docs/setup/profiles/` and `.claude/mcp-profiles/profiles.json`. |

## Overlap map

Which layer enforces which invariant is stated by the wiring files themselves:
`.claude/settings.json` (Claude hooks), `marketplace/plugins/himmel-ops/hooks/hooks.json`
(the himmel-ops plugin), `.codex/hooks.json` (Codex), `.pre-commit-config.yaml` (git
stages, with the installed reference-transaction and single-writer shims),
`.github/workflows/` (CI) and the chokepoint and kit scripts. Per-hook behaviour is in
[enforcement.md](internals/enforcement.md). A hand-kept matrix of invariant by layer drifted
from those files, so it is not kept here.

Some rules are checked at more than one point on purpose:

- **Secrets:** before a tool call that would read them, at the commit, and on
  GitHub when a pull request opens. A commit made with `--no-verify` skips the
  git hooks, and GitHub is where that is caught.
- **The main branch:** in your project before an edit, at the commit and at the
  push. In Himmel's own repository GitHub refuses the push.
- **Green CI:** in your project the merge gate reads it when Claude starts a
  merge. In Himmel's own repository GitHub's required checks decide.

