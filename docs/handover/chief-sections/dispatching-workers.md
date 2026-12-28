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
worker's mid-flight inbox EXPANSION may be refused by the classifier and needs
operator confirmation in-window, even with a valid RETASK token. Do not use
repeated inbox revisions as a workaround; see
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
search step and has hit a missing tool error on the connected route. Batch independent searches and reads into one response. A salus-marked repo searches
nothing: no route in its brief, and no search on its ticket's words.

The chief writes a brief from
[`worker-brief-template.md`](../worker-brief-template.md) and launches it headed:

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

**The code does not follow the shared-file rule below in three places yet.** Until it
does, each refusal stands:

- `gen-briefs.py` writes nothing when a worker's `Writes:` overlap a live worker's.
  An `overlap_ok` ruling for that live worker lifts it; the holds `OFF` file does not.
- `fill_plan.py` skips the ticket as `collides <holder>`. Nothing lifts it; dispatch
  that ticket by hand.
- `headed-arm.sh` refuses a launch whose `Writes:` overlap a live hold: it exits 2,
  writes the holder line and the grant text to the worker log, and appends a
  `BLOCKED launch` bullet to the brief. The holds `OFF` file lifts it
  (`holds.py off --reason <text>` writes it).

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
  it: file, ledger, manifest, decision content or decision filename selection drift can
  stale the record; a changed file time alone does not. The build brief carries residuals with full provenance; Ticket
  coverage treats `spec:F1` and `plan:F1` separately. A signature of two or more keys, or of a one-key spec the
  shipped verifier refuses, is the separate v2 route: see [Ledger-bound capped carry (proof v2)](capped-carry.md).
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

The chief's helper-subagent table (agent, model, effort per helper kind) lives in
[`../running-a-chief.md`](../running-a-chief.md#helper-subagents).

Dispatch a helper by its agent name (`subagent_type`) and still pass its
`model`. The dispatch guards read the call's `model`, not the frontmatter, so
`edit-runner` without `model: haiku` loses the Haiku exemption in
`guard-implementor-dispatch.sh`. A named agent's row matches the `model:` and `effort:` lines in its
`.claude/agents/<name>.md` frontmatter (`test-guard-agent-model.sh` checks it).
Only the hard-call row of this table stays on `general-purpose`. A spec or plan critic round or a closure check is not a judge call: dispatch it as `general-purpose` on `sonnet` at high, its prompt opening `ROUTE: critic-spec` or `ROUTE: critic-plan` (minerva Stage 2 and Stage 4); `guard-agent-model.sh` denies one sent as `judge` or `judge-ro` on any model. The Fable deny in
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

A native worker launched with no model runs `claude-sonnet-5-6`; a named Opus launch needs its Tier line, and a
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
  refuses the call from a salus session or when the payload names salus. `context7` needs no login. Do not launch a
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
[`worker-preface.md`](../worker-preface.md) (the core, plus one channel block, [`worker-preface-native.md`](../worker-preface-native.md) on this lane) to its system prompt (which is why the v3
brief template no longer repeats them) and exports `HIMMEL_LEAN_WORKER_SESSION=1` to
quiet the warn-only SessionStart hooks. It also now passes
`--mcp-config`/`--strict-mcp-config`, so a worker never sees the USER-level MCP
roster: the implementation and docs profiles load `qmd` and `himmel-bus`, and
the end-to-end profile also loads Playwright (a chief gets `qmd` and
`himmel-bus` only). A worker dispatched WITHOUT the flag is
unchanged in every respect, including its argv, so the worker system prompt rules must then be
pasted into the brief. Detail:
[`../internals/lane-calibration.md`](../../internals/lane-calibration.md).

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
  (`worker-impl` and `worker-eval`: `400000`) and the profile's
  `sonnetContextGuard` as its default context guard (both: compaction). A
  standard-context launch of an Opus 5.6 model on the
  native lane takes `opusAutocompact` (every `worker-*` profile: `400000`),
  `opusContextGuard` (compaction) and `opusContextShare`
  (`70`, a deny at 280000 tokens). If the handover root cannot resolve or
  `.context-defaults-off` exists there, the fallback is 850000 with share 87.
  Launch Opus workers **without**
  `WORKER_SESSION_CONTEXT=1m` and without a Context line. An explicit
  `--context-guard` (including `none`) wins over that default. A profile with
  `contextMode` `1m` runs at `1m`; no committed profile
  declares it, and `design` is `standard` / `200000` (`400000` on a native Opus 5.6 or Sonnet 5.6).
  Pick the profile by the work: `design` and `creative` (marked UI-only in
  [`profiles-catalog.md`](../../profiles-catalog.md)) are for UI, visuals and media.
  A Minerva spec or plan runs on `worker-docs`, `antigravity_worker` or plain `codex`
  (`worker-impl` lacks the `lean-skills` planning skills on the native lane); a build or a critic runs on a
  worker profile. Neither runs on a UI profile. `WORKER_SESSION_CONTEXT=1m` alone is
  refused: it needs the brief's reasoned Context line as well, and then resolves
  `auto` with no profile guard, so it drops the Sonnet or Opus ceiling
  ([`lane-calibration.md`](../../internals/lane-calibration.md)).
- On a launch that takes a Sonnet ceiling (native lane, a model in the Sonnet
  5.0 to 5.9 range, `worker-impl` or `worker-eval`), `ab_arm` is refused by the
  wrapper and up front by `gen-briefs`, so run the A/B arm on a profile without
  one, for example `worker-docs`. The wrapper also refuses it on a 1m context. On
  an Opus 5.6 launch the A/B arm skips the Opus fields and runs at its own ceiling.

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
`bash scripts/handover/chief-kit/fleet-fill.sh --doc <chief doc> --workers-from <manifest> --plan-only`
prints the picks for those slots, inside the worktree ceiling and the build cap.
`chief-wait.sh` wakes on it once per streak (`WAKE underfilled`) and prints
`chief-kit/next-dispatchable.sh --priority-pool-only`'s ranked
list, shared files shown (free slots fill from the priority pool; it ends with `# pool=<rows>/<slack>`, `,LOW`
when short; `POOL-EMPTY` lists the tier-5 `NEXT-TIER` rows and means draft specs for the next priority items, else idle);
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
handover-doc paths; the tick compares that list with the `## Live state` worker
line (its field name: [`chief-sections/live-state.md`](live-state.md)).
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

A worker's `WRAPPED` (or your own `MERGED`) line is one call, not a turn sequence:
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
  macOS, for chief launches, and when `HIMMEL_CONSOLE_NAME` is unset.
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
