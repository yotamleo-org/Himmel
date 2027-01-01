# Chief section — Dispatching workers

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when you dispatch, re-dispatch or brief a worker. Moved verbatim from the runbook; links rewritten for this directory.

## Dispatching workers

Bigger work goes live in phases. Phase 1 is the smallest useful part, in hours. Before it goes live: tests green, a fault falls back to what worked before, and the way back is one tried step. Then it is repaired live while the next phase is built beside it. No soak time. The fallback goes when the work is declared finished. Guards are never looser than before.

**Pre-dispatch trust-path check:** trace the planned scope and
list the trust paths it will plausibly need (shared libraries, hooks, launchers,
settings, or guardrail inventories). Put the exact paths, permitted operations,
and exclusions in the initial brief, with the operator's up-front scope grant.
If that grant is missing, narrow the task or obtain it before dispatch; a
chief cannot manufacture operator permission. The brief grants task scope,
not a bypass of the worker's tool-permission envelope. In particular, an auto-mode
worker's mid-flight EXPANSION may be refused by the classifier and needs
operator confirmation in-window, even with a valid RETASK token. Do not use
repeated revisions as a workaround; see
[`../internals/retask-channel.md`](../../internals/retask-channel.md).

**Addresses.** Take a thread's address from the current list of threads
(T3's tool `t3_thread_list`), never from an older brief. A message to an
archived or dormant thread, or to one of an earlier epoch, is refused and the
refusal names the thread to write to; add a line `REASON: <why>` only if you
really mean the old one
([rules](../../internals/enforcement.md#guard-t3-thread-toolssh--t3-instances-and-chief-titles-stay-operator-choices)).
A quiet thread is not given up: whoever finds one reads why it stopped, and its
unfinished work is recovered. A short one is woken with a reason; a long one, or
one of another account, is replaced by a fresh thread with a state file.

When drafting the brief's **Ship:** item, spell the attestation trailers'
grammar rather than paraphrasing it: the token is the FIRST word after the
colon: `Platforms tested: <os>`, `Security reviewed: manual — <what you
checked>` (or `claude-code-security-review` / `pr-review-toolkit` / `ad-hoc`
in place of `manual`). A paraphrase the worker copies faithfully is how a
non-conforming trailer reaches the pre-push gate.

**Search before you write the brief's Prior art line.** Workers and
judges inherit that line, and chiefs searched the notes in 19 % of sessions
(the measured baseline). Run `bash <primary checkout>/scripts/lib/qmd-bounded.sh query -c jira-himmel "worker brief Prior art"`
(tickets and PRs) and the same with -c luna (specs, audits, decisions). Those quoted words are an
example: put this ticket's topic there. A bare
`qmd` search is refused. Cite
pointers with their source, never your conclusion; nothing found is
`none found (<the query you ran>)`, and a miss is unproven. `chief-template.md` names the
search under Dispatching a worker. The brief orders no search of its own: a
worker looks things up when it has a question, by the lookup lines of `CLAUDE.md`.
A subagent does not always load that file, so name the one route it needs in its
brief. A salus-marked repo searches
nothing: no route in its brief, and no search on its ticket's words.

The chief writes a brief from
[`worker-brief-template.md`](../worker-brief-template.md) and dispatches it as a T3 Code thread
(`t3_thread_launch`, or `delegate_task` for a child), its first line `ROUTE: <kind>`. There is no terminal launcher.

**The code does not follow the shared-file rule below in two places yet.** Until it
does, each refusal stands:

- `gen-briefs.py` writes nothing when a worker's `Writes:` overlap a live worker's.
  An `overlap_ok` ruling for that live worker lifts it; the holds `OFF` file does not.
- `fill_plan.py` skips the ticket as `collides <holder>`. Nothing lifts it; dispatch
  that ticket by hand.

Two rules govern the fan-out. **A shared file never holds work back:** two
workers in separate worktrees may write the same file; `next-dispatchable.sh`
lists the ticket and prints `# overlap <KEY> <file> with <holder>` under it, and
the later pull request takes main in and names the conflicts it solved. Only a
more important waiting change goes first. One writer per working tree and per
state document. And **every dispatch names an
explicit model**: an unnamed one draws on the scarcer parent quota. Tier and
effort guidance, including the chief's own wake-up budget, is in
[`../internals/lane-calibration.md`](../../internals/lane-calibration.md).

**What is not ready to launch.** When you need to see why open tickets cannot be
launched, run `chief-kit/not-ready.sh --doc <chief doc> --keys <file with one
ticket key per line> --version <version>`. It prints one reason per ticket from
the dispatcher pass your tick keeps and the other launch checks. It is
read-only and runs no dispatcher pass; with no usable pass it prints one banner
line and no per-ticket reason.

**Core tickets.** No tool asks for a signed plan any more: the operator dropped
it on 1 January 2027, and the commands that signed one are gone. A core ticket is
listed, briefed, built and merged like any other.

- **What core means.** The operator's definition: the ship loop, the chain a
  ticket travels from filing to merge. That is the chief, how versions are
  kept, how work is split, and the workers. Core is not "everything
  important". The files are listed in `scripts/ci/core-paths.txt`: the dispatch
  and launch gates (`gen-briefs`, `next-dispatchable`, `brief-lint`), merge and GO (`merge-on-green.sh`, `go`, `auto-go`,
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
- **`core-check`.** `jira release core-check --paths <p,…> --key <K…>
  [--change-class rename|bulk] [--mirror <dir>]` prints one line per key: `CORE`,
  `REVIEW`, `UNKNOWN` (no mirror file for the key) or `NOT-CORE`. It only answers;
  nothing waits for it. A core path makes every key core; the `core` label makes only
  its own key core. `--paths` takes repository-relative files or directories
  and refuses a glob, an absolute path or one outside the repository;
  `--mirror` defaults to the `JIRA_PROJECT_KEY` mirror. core-check stops
  when the list matches more than 2 % of tracked files. If core really has to grow, re-run it with
  `--widen-reason <why>`, and the reason is printed with the answer.
- **Standing rule 18, whole.** Send the operator only a spend grant, a ToS or account
  change, public policy, a reversal of his own ruling, a change to a `CLAUDE.md`
  rule, or relaxing a guard.
- **The minerva design worker.** Its `Writes:` line names only
  the `.md` files of the state repo's `specs/` folder (and, beside an absolute
  spec, that spec's own minerva files, below), each as an absolute path under
  the handover root. `gen-briefs.py` reads such a worker as a design worker.
- **A design worker's `Writes:` line also names its spec's minerva files.**
  `gen-briefs.py` adds them itself for every absolute spec
  under `specs/design`, `specs/designs` or `specs/spec` on a design worker: the
  `<stem>.estimate.json`, the `<stem>.html` page, the plan in `specs/plans/`, and
  the spec and plan critic returns r1 to r6 beside the spec. So a design worker's
  `scope` text need not list them and should not say "spec and plan only": a
  `> **Minerva files:**` line right after the `Writes:` line tells the worker they
  are part of its Writes. `gen-briefs.py` folds those exact names
  out of the docs-only test, so a ticket may name them too and the worker stays a
  design worker; any other `.json` or `.html` still makes it a build worker. Siblings fold
  only beside an absolute spec path under the handover root.
  A spec that keeps its estimate under another name, the `specs/<KEY>/` layout and a
  round past r6 are not added; those still cost one ask to the chief.

The chief's helper-subagent table (agent, model, effort per helper kind) lives in
[`../running-a-chief.md`](../running-a-chief.md#helper-subagents).

Dispatch a helper by its agent name (`subagent_type`) and still pass its
`model`. The dispatch guards read the call's `model`, not the frontmatter, so
`edit-runner` without `model: haiku` loses the Haiku exemption in
`guard-implementor-dispatch.sh`. A named agent's row matches the `model:` and `effort:` lines in its
`.claude/agents/<name>.md` frontmatter.
Only the hard-call row of this table stays on `general-purpose`. A spec or plan critic round is not a judge call: dispatch it as `general-purpose` on `sonnet` at high, its prompt opening `ROUTE: critic-spec` or `ROUTE: critic-plan` (minerva Stage 2 and Stage 4); `guard-agent-model.sh` denies one sent as `judge` or `judge-ro` on any model. A closure check goes to `closure-critic` (minerva, Closure round recipe). The Fable deny in
`guard-agent-model.sh` reads the dispatch's `model`, so a `model: fable` agent
definition would skip the `ESCALATION:` check. Pass `model: fable` and the
`ESCALATION:` line on each such dispatch.

**The reader's family.** Before you write the brief of a thread, helper, critic or judge,
read the guide of the model that will read it: the table in
[`prompting-by-family.md`](../../internals/prompting-by-family.md#writing-a-brief).

**The route line (decision 1618).** An untyped or `general-purpose` helper's prompt
opens, on its first line, `ROUTE: <kind>`, and the call carries that kind's model and
effort (pass the effort on the call where the Agent tool offers it): `research` and
`draft` on `sonnet` at medium, `implement` on `sonnet` at medium, `review` on `sonnet`
at high, `audit` on `opus` at medium, `docs` on `sonnet` at medium, `critic-spec` and
`critic-plan` on `sonnet` at high (while the spec critic's class is open, a `critic-spec`
call on `opus` under the class ruling below also passes). A call at a higher effort than its
row needs one step to the row's next rung, written `ROUTE: <kind> +1 <authority>`;
`guard-subagent-model.sh` denies a call whose model or effort differs from its route. A hard call's first line is `ROUTE: hard-call tier-line:operator-ruling:
<reason>`, with its `ESCALATION:` line below. A named agent needs no ROUTE line. The
`TIER:`, `EFFORT:` and `ESCALATION:` lines described here go below the ROUTE line.
Set `effort` on every Opus call (an unset effort inherits the session's): `medium` is the default, and a
higher effort needs its row's next rung by a step line, not an `EFFORT:` line. A call that names
the effort of its own agent's `effort:` frontmatter, such as `judge` at `medium`, matches that agent's row.

A `general-purpose`, `claude` (the catch-all) or untyped helper defaults to `sonnet` (Sonnet 5.6). Dispatched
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
Standing operator rulings keep four helper classes on their own routes, and
a chief that follows the table over them is wrong (decision 1618 item 3 moved docs work
to Sonnet, and decision 1777 item 2 lowered the Opus defaults to medium): audits (backlog,
version, done, collision or drift audits, decision explainers, spend measurement), docs work,
mockups and HTML renders, and spec critics. Over 2026-11-01 and
2026-11-02 these classes were about 87 % of the chief `general-purpose` Opus
spend (22.98 $-eq a day, measured in
`specs/audits/*-chief-helper-spend-2026-11-05.md` in the state
repo); the rest was one root-cause investigation (a hard call) and a 0.07
triage. A tier move alone therefore cannot bring that spend under 15 a day.
The rules:

1. **Ruled class: `general-purpose`, routed by its first line.** Dispatch it as
   `general-purpose`, not as a named agent. The named agents' rows above stay as
   they are: 9 of 29 Opus helper dispatches from 2026-11-01 to 2026-11-05 were a named agent
   (`ticket-auditor`, `page-reviewer`, `brief-drafter`, `edit-runner`) passed
   `model: opus`, which contradicts its own row. Put `TIER: operator-ruling
   <decision or ruling> (<class>)` in the prompt. The first line is
   `ROUTE: audit` for an audit or decision explainer (Opus at medium; one step reaches
   Opus at high) and `ROUTE: critic-spec` for a spec critic (high, its class pending on
   ticket 11866). Docs work opens `ROUTE: docs` and runs on `sonnet` at medium with one Opus
   review pass (decisions 1618 item 3 and 1777 item 2); an Opus-high docs review needs the invoking
   session's Effort exception line. Mockups and HTML renders are the stated exception: they stay an
   Opus-high exception, with no default, because a rendered page is judged by eye and no router row
   measures it.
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

Three pre-launch checks that each cost a chief a dead worker when skipped:

<!-- mem:c263127c8979 -->
- **An old backlog bug may already be fixed.** Before dispatching a worker on a
  bug filed weeks ago, check that it still reproduces on current main: read
  the code the ticket names and look for a regression test that covers it.
  Many have been fixed in passing. Batch the check in one read-only agent pass
  (still open, fixed, or partial, each with file:line evidence), and verify any
  "fixed" claim yourself before you close the ticket.
- **Design-profile workers need a one-time interactive OAuth login.** The `design`
  profile enables `builder-visual@himmel`, whose `.mcp.json` registers the hosted
  `agent-native-dispatch` MCP server (`https://dispatch.agent-native.com/mcp`,
  OAuth). Until the operator has logged in once (`/mcp`, pick
  `agent-native-dispatch`), the server needs auth and a worker cannot answer the
  prompt, which looks like a hung worker. Tool arguments go to Builder.io servers:
  never use it on salus/PHI work. `block-agent-native-egress.sh`
  refuses the call from a salus session or when the payload names salus. `context7` needs no login. Do not launch a
  design-profile worker unattended (at-jobs, overnight) until a fresh
  session has been checked to keep the token.
<!-- mem:c5cd55be07ae -->
- **No live session may own the target worktree.** Disjoint file sets do not
  prove it is safe: a session still running there may be mid-commit on the
  same fix. Check `ListAgents` and `pgrep -af 'claude .*-n <name>'` against
  the ticket before fanout. A quiet worktree does not prove the session is
  dead: one running tests or awaiting a reply writes nothing. A killed session's uncommitted
  files survive, but only in its own worktree, so re-dispatch into that
  worktree rather than a fresh one.

The standing rules live in
[`worker-preface.md`](../worker-preface.md) (the core, plus one channel block, [`worker-preface-native.md`](../worker-preface-native.md) on the native lane): name
both in the worker thread's first message. Detail:
[`../internals/lane-calibration.md`](../../internals/lane-calibration.md).

**Profile and context defaults.**
- A worker whose Writes are all under `docs/` or `*.md` gets `worker-docs` by
  default: every Writes token must be a docs path, a `*.md` file or a connector
  word, unless the Writes name `scripts/config-ui/` (`worker-e2e`). An unknown
  path such as `src/main.py`, `Makefile` or `LICENSE` keeps
  `worker-impl`. `worker-eval` is only an explicit `"profile"` key in the workers
  JSON.
- No profile, flag or switch sets a compaction size, and nothing of ours stops or
  restarts a worker for its context fill.
  Pick the profile by the work: `design` and `creative` (marked UI-only in
  [`profiles-catalog.md`](../../profiles-catalog.md)) are for UI, visuals and media.
  A Minerva spec or plan runs on `worker-impl` (`worker-docs` has no T3 entry), `antigravity_worker`
  or plain `codex`; a build or a critic runs on a
  worker profile. Neither runs on a UI profile.

`block-worker-askuserquestion.sh` denies `AskUserQuestion` to a session with
`HIMMEL_CONSOLE_LEG=1` and to a T3 child thread, rather than relying on the
brief's prose NEVER.

**Idle capacity is the chief's duty.** `tick.sh` appends `fleet=<live>/<cap>`
(usage-preflight's own census: native + claudex + reserved, `HIMMEL_FLEET_CAP`)
and `capacity=`. On `capacity=UNDERFILLED:<slack>` (live below cap and no worker
launched for `TICK_UNDERFILL_MIN` minutes, default 10), pull dispatchable work
from the Jira backlog, not only the held queue, and launch up to `<slack>` workers.
`bash scripts/handover/chief-kit/fleet-fill.sh --doc <chief doc> --workers-from <manifest> --plan-only`
prints the picks for those slots, inside the worktree ceiling and the build cap.
`chief-wait.sh` wakes on it once per streak (`WAKE underfilled`) and prints
`chief-kit/next-dispatchable.sh --priority-pool-only`'s ranked
list, shared files shown (free slots fill from the priority pool; it ends with `# pool=<rows>/<slack>`, `,LOW`
when short; `POOL-EMPTY` lists the tier-5 `NEXT-TIER` rows and means draft specs for the next priority items, else idle);
`chief-kit/gen-briefs.py` writes the briefs and the manifest lines (nothing starts
by itself). A bare `--bucket himmel` resolves to `<handover-root>/<user>/himmel`;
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
handover-doc paths; the tick compares that list with the `## Live state` worker
line (its field name: [`chief-sections/live-state.md`](live-state.md)).
A relative path drops the bucket prefix out of the lock key and the worker reads
`free` while it is live. The
queue-lock owner pid can read dead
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
from a fleet manifest that `scripts/handover/fleet-manifest.sh add|remove` keeps
(an add needs `--lane <lane>`, the lane the worker runs on),
re-read every sample, so a dispatch or wrap needs no waiter re-start.
Pass `--fleet <manifest>` to `scripts/handover/close-wrapped-worker.sh` and it removes the doc
only on a successful close (including benign prune skips). A failed or refused close leaves the manifest
unchanged. An update failure returns nonzero and reports that the close already happened; it does not undo it. A reader of the family's pause switch
(`scripts/lib/fleet-control.sh`) starts managed work only on `state=ok` with `mode=active`, and
the read itself reserves nothing. Nonces remain chief-only
inputs to `live-state.sh --nonce`, never sourced from the manifest.

A worker's `WRAPPED` (or your own `MERGED`) line is one call, not a turn sequence:
`chief-kit/worker-event.sh --doc <chief doc> --fleet <manifest> <message-file>`
routes it to `chief-kit/wrap-merged.sh` and prints `HANDLED` or `ESCALATE
<reason>`; a judge verdict is one `chief-kit/verdict-go.sh` call. Chiefs that
ran the hand sequences spent most of their input tokens on them
(measured by `scripts/eval/chief-load-inventory.py`).
