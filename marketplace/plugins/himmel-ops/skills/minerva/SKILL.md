---
name: minerva
description: 'Idea to reviewed spec and plan: grill, brainstorm, critic, spec, plan. Use when asked to design, build or stress-test an idea before code.'
---

# minerva — grill → brainstorm → critic → spec → critic → plan

Orchestrate a hardened path from idea to implementation plan. You drive the
superpowers sub-skills and insert an adversarial critic between each stage, so
every artifact is red-teamed before it advances. minerva pairs the Roman
goddess of wisdom + strategic planning with himmel's critic discipline.

**You are the orchestrator.** Do not let the sub-skills auto-chain past their
stage — you decide when each critic runs and when to advance.

**One front door.** grill / stress-test / interrogate / brainstorm
/ "build / design / implement X" / `/minerva` all land here when X is a new
idea or feature that is more than a small change and has no approved plan, a
draft of any size to stress-test, or work that a brief, a repo rule or the user
sends to minerva (a himmel core ticket, bug fixes included, builds only after a
signed spec). With an approved spec and no plan, start at Stage 3. Anything else
(a bug fix, a small change, work with an approved plan) goes straight to
implementation. The grilling
stance is minerva's Stage 1a, not a second skill: when
`lean-skills:grilling` runs, finish its rounds as Stage 1a; Stage 1a says
where the run goes next. A standalone
`lean-skills:brainstorming` that sizes the work "a small change", or runs
outside a himmel-managed repo, finishes on its own without minerva:
it has no estimate record, so the Stage-2 gate would refuse it.

## Mode (gates)

Determine once, up front, whether to pause for the operator between stages.
`CLAUDE_PLUGIN_ROOT` is set under Claude Code but **empty in a Codex skill
shell**, so the himmel checkout comes from `HIMMEL_REPO` and the himmel-ops
scripts dir from `CLAUDE_PLUGIN_ROOT` or that checkout. One block sits at three
sites (here, the critic seal and Terminal; keep the three copies byte-identical):

```bash
# >>> himmel resolver (byte-identical at Mode, the critic seal and Terminal)
R="${HIMMEL_REPO:-}"; R="${R%/}"
[ "${R:0:1}" = / ] || R=""
[ -n "$R" ] && [ -f "$R/scripts/lib/initiative-workers.sh" ] || { echo "minerva: HIMMEL_REPO is unset, empty, not an absolute path or not a himmel clone. Run bash <your himmel clone>/scripts/setup.sh, then start a new Claude Code session; under Codex, export HIMMEL_REPO=<absolute path of your himmel clone> in the shell that starts codex." >&2; exit 1; }
S="${CLAUDE_PLUGIN_ROOT:+$CLAUDE_PLUGIN_ROOT/scripts}"
[ -n "$S" ] && [ -f "$S/autonomy-mode.sh" ] || S="$R/marketplace/plugins/himmel-ops/scripts"
# <<< himmel resolver
bash "$S/autonomy-mode.sh" 2>/dev/null || echo interactive
```

A non-zero exit: stop and report the hint it printed, as the adopter pr-check skill does.

- Output `interactive` → after each critic-cleaned artifact, pause for the
  operator to approve or redirect before advancing.
- Output `autonomous` → do not pause; the critics are the gate; auto-advance
  through to the terminal.

## Stage 1 — grill → brainstorm → spec

### 1a. Grill (the interrogation phase)

Before any design is written, interrogate the idea until it survives. Invoke
`lean-skills:grilling` (unless it is already running) and work its design
tree, rounds and question format, with the himmel rules below taking
precedence over it. When the stop condition below and its confirmation are
met, go on to 1b; never end at a shared understanding.

**Prior art before design.** Before the first grill round, run
`bash <primary checkout>/scripts/lib/qmd-bounded.sh query -c jira-himmel "<topic>"`
(tickets and PRs), `bash <primary checkout>/scripts/lib/qmd-bounded.sh query -c luna "<topic>"`
(specs, audits and decisions) and
`bash <primary checkout>/scripts/graphify/worker-graph.sh explain "<symbol>"`,
and cite what each returned in the spec, or write none found with the query
you ran. Batch independent searches and reads into one response. Run the
wrapper as the whole command: no `cd`, pipe, redirect or chained command.

**Round 1 asks why.** When the request does not state the goal
behind it, round 1 asks why, open-ended, even when you can guess; the answer
feeds `effort-assess --goal`. Never re-ask what the request already settled.
This wins over superpowers 7.1.0's "state your reading of the why" ("I think ..."):
a guess is not the goal, so ask.

**Facts are your job, never the operator's.** Where `lean-skills:grilling`
sends a sub-agent for every fact, look it up inline when a handful of tool
calls settles it; delegate only a genuinely independent, sizeable search
(CLAUDE.md subagent policy). The spec's research and cite checks are such a search:
they go to the cite-table helper of 1b.

**The eight standing questions.** Besides the design tree, every
grill asks these, each with your recommended answer. Facts (open PRs, the
version's headroom) you look up yourself; only the choices go to the operator.

1. **Smallest shippable slice and its size** (XS..XL). Recommend the thinnest
   slice that still ships value; it sets the median.
2. **What pushes it to the high end** (the tail driver). Recommend naming the
   single biggest unknown, not a list.
3. **Does it touch guards, hooks or permissions** (G1)? Recommend `yes` when any
   scope file is under `scripts/hooks/`, a guard, or a permission list; G1 raises sigma.
4. **Can a RED be written now, or is it plan-first?** Recommend a named failing
   test; plan-first only when the interface is not yet known.
5. **Is any unknown wide enough to span two steps?** Recommend splitting before
   committing when the size range is wider than one step.
6. **Which open PRs or single-writer groups does it collide with?** Recommend
   checking `gh pr list` against the scope files and serialising behind any hit.
7. **Which version does it land in, and does that version still pass P90 <= 0.8?**
   Recommend running `effort-assess version` with this ticket added.
8. **Is each follow-up an escape, hardening or polish, and why?** Recommend
   running Q1-Q3 of `docs/release/follow-up-triage.md` in order; for hardening,
   name the reason code (`unseen-failure`, `no-check`, `vacuous-check`,
   `no-recovery` or `silent-rot`).

Feed the answers to `effort-assess` (`ticket --low .. --high .. --g1 .. --deps ..
--scope-file .. --red .. --goal .. --alternative ..`; skill: `himmel-ops:effort-assess`).
Save its JSON next to the spec. A refused estimate (`dod.failed`) means fix the
answers (split, or go plan-first), not quote it.

**Stop condition:** the frontier is empty — every branch visited, nothing
silently assumed. Do not advance to 1b until the operator confirms you have
reached a shared understanding.

`autonomous` mode has no operator to answer: still build the tree and still
write the frontier out, but answer each question yourself with the recommended
answer and carry the whole Q/A list (the eight standing questions included) into
the spec as an explicit ASSUMPTIONS section — the Stage-2 critic red-teams it
(charter dimension 1, hidden assumptions). Write each answer as one ruling line,
in the subagent-driven-development Ruling format:
`<decision> — <why> — <cost if wrong>`.

### 1b. Brainstorm → spec

Invoke `lean-skills:brainstorming` for the design and the written spec, carrying
the Stage-1a outcome in as settled context — do not re-ask what the grill
settled. The written spec must contain: an `Estimate record: <path>` line (the
effort-assess JSON from 1a), an `## Alternatives considered` section and a
`## Definition of done` section. Stage 2 refuses to start without them.
Brainstorming's **Approaches** part is that alternatives section: tell it to
title the part `## Alternatives considered` (the gate also accepts
`## Approaches`), never write both.

**Where the spec goes.** Brainstorming's "Where it goes" default,
`docs/superpowers/specs/`, is gitignored in himmel, and CLAUDE.md keeps internal
specs out of the repo. Tell brainstorming, as your human partner's preference, to
write the spec to the state repo `specs/<type>/` bucket
(`$HANDOVER_DIR/<user>/<repo>/specs/design/` for a design spec), with the
effort-assess JSON beside it.

It also carries, for the terminal lint:
- `## Invariants`: `none`, or one `I<n>` line per "one / never / always /
  every" rule the design states.
- `## Fact ownership`, when the design adds or aggregates a status, report,
  doctor, health, probe, check or inventory surface. It is a table with one row
  per fact:
  - the fact;
  - every existing surface that computes it, as backticked paths found by grep,
    or `none (grep: <pattern>)`. A delegation (A calls B) counts as two
    surfaces;
  - its single owner after this design;
  - how each non-owner is folded, delegated or removed.

  Build it by grepping the repo, never from memory. Self-answer mode does not
  exempt it. The lint treats a spec as a surface when any line outside a code
  fence names one of those words, or when it carries a `## Fact ownership`
  section, wherever that section sits. A spec that only mentions one in passing
  pays a single `none (grep: <pattern>)` row.

**A design with a formal model, in a repo that has `scripts/qa/model-registry.json`.**
When the spec adds or edits a TLA+ model, or changes a file that a registered model
describes (`node scripts/qa/qa-select.mjs --files <path>...` prints a `model:` rule), it names
the model and says what changes in it. The registry entry is part of the design:
the source files the model describes, the real-code suites that replay it, at least
one planted fault that must break it, and whether it `holds` or keeps a known
`witness`. The plan carries one task that writes that entry and runs `sync` (a
`witness` model cannot pass it: write its `synced` values by hand). The
fields and steps are in `docs/internals/blackbox-qa.md`, "Registering a model".
Do not add a model only to satisfy this.

**Research and cite checks go to a Sonnet helper that returns a cite table.**
Every lookup the spec rests on, meaning a cited path, line, symbol, flag, ticket
or decision (does it exist, and does it say what the spec claims), and the grep
behind each `## Fact ownership` row, goes to one read-only helper instead of
growing your own context: Agent tool, `subagent_type: general-purpose`,
`model: sonnet` at medium effort, its prompt opening `ROUTE: research`, with a
prompt line `EFFORT: medium, a lookup returns a table`. Batch every pending lookup into one call. Its prompt lists
the items, one per line, each with the question and where to look. It returns
only a cite table, one row per item: `item | found, differs or missing |
source | one quoted line`. The source is `path:line`, or for a ticket or a
decision its key or number and the field read; a Fact ownership row also names
the grep pattern it ran. A completed search that finds nothing returns
`none (grep: <pattern>)` and the paths searched, which is the Fact ownership
row's own form; a search that failed or did not finish returns `unsearched`
and why, never `none`. No prose and no file dumps, and it writes nothing: you
stay the one writer and copy the rows into the spec. Open a file yourself only
for a `differs` or `missing` row, or where a design choice turns on the text.
A row with none of these sources does not go into the spec, and an
`unsearched` row is looked up again.

**Choose the written-design size yourself.** At its brainstorming step "Size
the Work", pick brainstorming step "A project" (the full written design) and say so;
never let it settle on a small change or take its short design, and never take its
skip-the-questions opt-out. Those end without the full document, and the Stage-2 gate
and the terminal lint both read the written spec.

**Ignore superpowers 7.1.0's brainstorming shortcuts.** Its "design in the first
reply" (the design offered at the end of the first message) and "a change you showed
whole" (no design doc) never apply here: Stage 1a (grill) and the Stage-2 gate need
the full written spec.

**Optional, non-trivial designs only: base and graft.** Use it when the 1a grill
left two or more architectures open, or the design adds a surface or contract
that would be hard to undo; skip it when 1a settled one obvious shape. Inspired
by pstack's `arena` skill; credit in `docs/credits.md`.

- **Rubric, then fan out.** Write 3-6 gradeable criteria for this design (for
  example: smallest surface, each fact owned once, reuses an existing mechanism,
  cheapest to undo) and keep them to yourself. Dispatch N=3 (cap 4) READ-ONLY
  candidates in one round, each given the question, the 1a outcome and a different
  design direction, not the rubric: `himmel-ops:fanout` `research` items, or
  scoped subagents with `model: sonnet` at medium effort. Each returns a sketch plus the
  alternatives it rejected. A candidate that returns nothing is dropped and noted.
- **Pick the base, then graft.** Read every candidate in full and score each
  criterion by criterion, not by feel. The base is the one a maintainer can extend
  most easily without breaking an invariant; a tie goes to the smaller surface.
  From each other candidate, port in by hand only what beats the base on a named
  criterion (usually one or two items), so the result stays one coherent design.
  Candidates that converge: keep the shared shape, graft nothing. Candidates that
  diverge at the root: the question was under-specified, so tighten it and re-run
  once, never average them. If the re-run still diverges at the root, pick the
  base by the rubric score alone (tie: smaller surface), graft nothing, and
  record `divergent after re-run` in the section; `interactive` mode instead asks
  the operator which shape to take.
- **Single writer.** Candidates write nothing; you, the minerva parent, are the
  one writer and draft the spec through `lean-skills:brainstorming`.
- **Record it in `## Alternatives considered`** (no new section, so the Stage-2
  gate and the terminal lint are unchanged): the rubric (one line per criterion)
  and a score table, one row per candidate and one column per criterion, so the
  critic can audit the pick; `Base: <candidate> - <criteria it won on>`; one `Graft: <what> <- <candidate>` line per item taken, naming the `I<n>`
  or Fact-ownership row it landed in; one `Rejected: <what> (<candidate>) - <why>`
  line per notable discard; any dropout or convergence. The Stage-2 critic
  challenges the base pick and each graft like any other alternative.
- **Mode.** `interactive`: ask "design looks non-trivial, fan out N=3?" and let
  the operator decline or change N. `autonomous`: run it only when the 1a answers
  themselves recorded a non-trivial signal, else skip; record `base-and-graft: ran
  N=3` or `base-and-graft: skipped, <reason>` as one ASSUMPTIONS line. It is an
  option, not a grant, and a critic fix never re-opens it.

**Halt it before its auto-handoff to writing-plans.** When brainstorming has
written the spec, run its brainstorming step "Builder check", and the document
is approved, return here
instead of letting it invoke writing-plans — minerva runs the spec-critic
first.

**`autonomous` mode: no human step waits.** Brainstorming asks
its human partner three times: to pick an approach, to answer the builder
check's "theirs" pile, and to approve the document. With no operator, make
each call yourself and record it as one ASSUMPTIONS ruling line,
`<decision> — <why> — <cost if wrong>`; the Stage-2 critic is the approval.

<!-- critic-readiness-recipe-start -->
### Optional critic readiness check (opt-in)

Use this only when the caller opts in; without it Stages 2 and 4 run exactly as written. Before a
Stage 2 (kind `spec`) or Stage 4 (kind `plan`) dispatch, take the round R that this skill's own kind
and counter propose, and write a REQUEST file:
`{"schema":1,"operation_id":"<fresh id>","kind":"<spec|plan>","spec_path":"<absolute spec>","source_repo":"<absolute repo under review>","source_head":"<its HEAD, 40 hex>","artifacts":[{"path":"<absolute spec>","sha256":"<hash>"}],"requested_round":R}`
(for kind `plan`, `artifacts` lists the spec, then the exact plan). Immediately before the dispatch run
`bun <HIMMEL_REPO>/scripts/handover/chief-kit/critic-policy.ts check <REQUEST.json>`. Continue past this
step only on exit 0 with `"action":"eligible"` in its JSON. Any other exit, or a missing or malformed
reply, stops that dispatch: keep the refusal as printed and do not retry or call anything to work
around it. Exit 3 means the existing operator record for that round is missing. Exit 0 describes the
named bytes and the observed count only; the caller's routing, overrides, round cap and its operator
exception, seals and approvals all still apply.

Typed findings (same opt-in, from round 1 of the selected kind; a kind whose earlier returns are plain
prose cannot join it, and nothing is retrofitted). For that opted-in Claude critic only, paste the
charter this stage already uses verbatim, add one newline, append `critic-return-format.md` from this
skill's folder verbatim, add one newline, then exactly these three lines. K is `spec` for Stage 2 or
`plan` for Stage 4 and R is the same requested round as the REQUEST; take both from the controller, never
from the artifact's prose. The label is informational, not an identity.

<!-- critic-context -->
```text
critic_kind: ${K}
requested_round: ${R}
reviewer_id: minerva-${K}-r${R}
```

The advisory panel and any dispatch that did not opt in receive neither the format nor these lines. Save
the return under its usual name, seal it where the existing workflow already seals, then run
`python3 <HIMMEL_REPO>/scripts/handover/chief-kit/critic-findings.py normalize --spec <spec> --kind K --round n --verdict <return file> --out <return file>.finding-index.json`.
A refusal is final for that attempt: do not edit the return, write the index by hand or retry.
<!-- critic-readiness-recipe-end -->

## Stage 2 — spec critic (adversarial)

**Gate first.** Resolve `$S` with the resolver from the Mode
section, then run `bash "$S/minerva-spec-gate.sh" <spec-file>`. A non-zero exit
means the spec lacks the estimate record, alternatives or definition of done:
it names what is missing — fix the spec (back to 1a/1b), re-run the gate, and
only dispatch the critic once it prints `ok`. The gate also runs `sign-shape`: a
`SIGN-SHAPE REFUSED` line names a tickets line or a residual line the signer
cannot read. Re-run the gate before every re-critic, after you write that round's
dispositions. Never skip it, and in `autonomous`
mode the gate still applies (the answers go to ASSUMPTIONS, the record path stays
in the spec). The critic reads the estimate record and may challenge sigma.

**Lint before every dispatch.** Before every spec critic dispatch run `bun
<himmel>/scripts/telegram/chief-route.ts sign-shape <spec> --lint`, and fix what
it refuses in the same writer round. The seal runs the same trace lint: a seal it
refuses writes no row, so fix the bytes and run the critic again for the same
round.

Dispatch a fresh subagent (Agent tool, `subagent_type: general-purpose`, `model: sonnet` at high effort, its prompt opening `ROUTE: critic-spec`, with a prompt line `EFFORT: high, a critic round reads the whole artifact`) against
the written spec file; never as `judge` or `judge-ro` (a critic is not a judge: `guard-agent-model.sh` denies one, on any model, under operator decision 1606), and never let it inherit the parent's tier (CLAUDE.md
subagent policy). Loop
fix → re-critic until it returns clean, **cap 5 rounds per spec**, then at most
one closure check. Rounds 1 to 5 read the whole file.

**Rounds are counted per ticket, in the round ledger.** Each seal through
`critic-seal.sh` records the return in `specs/ledgers/spec-rounds/<KEY>.jsonl`,
and every surface reads the count from there, so a new leg, a renamed spec, a new
file name or a deleted critic file does not lower it. Spec and plan rounds are
counted apart; the writer round is the higher of the two. See where a ticket
stands with `bun <himmel>/scripts/telegram/chief-route.ts round-status <KEY> --specs <bucket>/specs`,
`<bucket>` being the state repo bucket that holds the spec; every verb below takes the same `--specs`.

| Round | Allowed when | What the critic reads |
|---|---|---|
| 1 to 5 | always | the whole file |
| 6 | round 5 of either kind left a blocking finding (major, unrated, `reopens` or `regression`), or a `round-critical` record opens it | the closure pack only |
| 7 and on | a `round-critical` record with `--decision` and `--quote` (under decision 1418 the decision file is the chief's own) | the closure pack only |

- **Round 6 is a closure check.** Build the critic's input with
  `bun <himmel>/scripts/telegram/chief-route.ts closure-pack <KEY> <spec|plan> --specs <bucket>/specs`:
  a `CLOSURE-CHECK` marker line, the open blocking findings, the sha of each file
  round 5 sealed and the diff of each since, then `## findings the round must answer`:
  every finding of the kind's latest return, each with a `NAMED-CHECK <id> <token>` line.
  The critic gets the pack and the
  charter's Closure mode, and searches the sealed spec and plan only for the facts that changed
  and the facts a `NAMED-CHECK` names. Dispatch it as the Closure round recipe below does (`closure-critic`), never a judge agent. The seal refuses a round-6 return
  without the marker line, one that reads a file round 5 did not seal, or one that does not answer
  each `NAMED-CHECK` once with `NAMED-FIXED <id> <token>` or `NAMED-OPEN <id> <token> -> <new id>`.
  This holds for every closure round past the cap, whatever opened it.
- **Closure round recipe.** One closure round (round 6 and on, both kinds when both are
  open) runs from the leg that ran round 5 when it is live, from an operator-launched T3
  design thread that owns the ticket, or else from the signing chief. It runs no fleet
  worker. The running session writes no line of the spec or plan: its own writes are the
  page, the scope record, the seals and the ledger rows. Aim for at most 10 runner calls
  for one kind and at most 15 for both kinds with a page. `<specs>` is `<bucket>/specs`;
  every `chief-route.ts` call below is `bun <himmel>/scripts/telegram/chief-route.ts`
  with `--specs <specs>`.
  1. Refuse the key, before anything is written, when `round-status <KEY>` reports
     `next=signed`, when `node <himmel>/scripts/jira/dist/index.js get <KEY>`
     reads the ticket as Done or Won't Do, or when
     `python3 -I <himmel>/scripts/lib/fleet_runtime.py key-held <KEY> --bucket <bucket>`
     exits 0 for another live worker (it prints every holder; a live round-5 leg proceeds only
     when every printed line is its own doc, any other session stops). Exit 1 means free; any
     other non-zero exit (10 refusal or error, 2 usage error) means stop and do not run the closure.
  2. `closure-pack <KEY> <kind> --writer` once; it records the pre-image and the scope
     record and prints the block for the writer. It covers both kinds that are at the
     same round.
  3. Dispatch `closure-writer` (`subagent_type: closure-writer`, `model: sonnet`, medium
     effort, the same as its frontmatter) with that block verbatim and the line budget
     (`CLOSURE_LINE_BUDGET` in `<himmel>/scripts/telegram/chief-route.ts`; the block does
     not carry it).
     Open its prompt with `ROUTE: closure-round` and `REASON: the helper's model and
     effort are pinned by its agent file (decision 1606)`. When its reply names an
     unchanged line that is now out of step with a changed fact, send that line back to it before
     step 4. When it replies `NEEDS-DESIGN`, build no page and no pack: go to the
     restore in step 5.
  4. `spec-page-gen.py` on each edited spec or plan that has a page, as Stage 2 does.
  5. One call builds both kinds' packs: `closure-pack <KEY> spec` and
     `closure-pack <KEY> plan`, joined with `&&`. When only one kind is open, build
     and dispatch for that kind alone here and in step 6. A refusal (over the budget, or any
     other file of the key changed) or a `NEEDS-DESIGN` return from the writer runs
     `closure-pack <KEY> <kind> --restore`, which puts the sealed bytes back, then the
     critic-only fold route below. After any restore, here or in step 7, run step 4
     again for each page already built, so that no page shows the withdrawn edit.
  6. Dispatch both `closure-critic` helpers in one message (`subagent_type:
     closure-critic`, `model: sonnet`, high effort, the same as its frontmatter), each
     with its pack, the charter's Closure mode (`panel-charter.md` in this skill's
     folder) and its verdict path. Open each prompt with `ROUTE: closure-round` and the
     same `REASON:` line.
  7. `closure-pack <KEY> <kind> --after-check` once, with either kind: the scope record is
     per key, so it checks both kinds and then removes the record. On a refusal,
     `--restore` and stop. From here to the last seal nobody edits a file of the key.
  8. Seal every return in one call: one `critic-seal.sh` line per file that the critic's
     pack names as sealed by the round before, also when the critic only searched it,
     and none for any other file, joined with `&&`, as Stage 2 does. When a seal is refused over the return itself, that
     critic corrects it and you seal again. On any other
     refusal stop and ask the chief: seal nothing more, send no critic out again and put no
     file back.
  9. A live leg or T3 thread writes its `READY-TO-SIGN` line as Stage 2 does. The signing
     chief runs `sign-check` (Stage 2's Sign check) and signs.

  Round 8 and on are the chief's call under standing decision 1656, recorded in a
  decision file that quotes it.

  A round that does not fit the budget never turns into a full round by itself: only
  the operator's `round-reset` rethinks.
- **Critic-only fold route.** After a restore the files are the bytes round r-1 sealed,
  and the sealed return on them still holds the blocking findings. Run `closure-pack
  <KEY> <kind> --writer` with no writer dispatched, `closure-pack` for each kind that
  holds an open finding, `closure-critic` for that kind, `--after-check`, then the seals.
  The pack shows no change, so the critic reopens each open finding, and that sealed
  return is the closure round. `round-override <KEY> --findings <ids> --why <line>
  --chief <session> --decision <d> --quote "<operator words>"` then folds the reopened
  findings into the build brief; it is allowed once per ticket and only from writer round
  6. Once it is spent the only route left is the operator's `round-reset`.
- **Minors and mediums never buy a round.** The ledger keeps every finding, and
  the build brief gets the ones no later round answered, through `fold-list`, as
  `## Folded critic findings`. Coverage is kind-scoped: `spec:F1` and `plan:F1`
  are separate. After a minors-only round 5, use the signing route below: do not
  ask for round 6.
- **Past round 6.** Write the verbatim-decision file and
  run `round-critical <KEY> --decision <d> --quote "<operator words>" --closure --finding <list> [--round <spec|plan>:<n>] --specs <bucket>/specs`
  (`--round` opens a lagging critic's own round). `<list>` names every finding of the opened
  kinds' latest returns, kind-qualified (`spec:F40,plan:P31`); the refusal prints the list to type.
  The same record opens round 6 when a ruling ordered the bytes changed after a minors-only round 5. Under standing decision 1418 the chief asks no one: it
  writes that decision file itself, quoting 1418 and giving its reason.
- **Operator-critical.** A finding tagged `operator-critical: <class>`, with one
  of the four classes (`spend-grant`, `account-or-terms`, `public-policy`,
  `reverses-ruling`), goes to the operator, not to a round. It stays open until the
  chief records the operator's ruling with
  `round-critical <KEY> --finding <id> --decision <d> --quote "<operator words>" --specs <bucket>/specs`.
  Add `--no-round` when the ruling needs no revision (for example "sign it as it
  stands"); without it the record opens one further writer round. While any such
  finding is open the signature is refused, naming it.
  A `reverses-ruling` finding that says it reverses a ruling on record, and whose
  fix restores that ruling, goes instead to a check with
  `round-critical <KEY> --finding <id> --decision <d> --quote "<the ruling's words>" --restores --specs <bucket>/specs`.
  This records an owed check and opens no round: the finding's kind's next round must
  already be open to it (within the cap, or by a record), and the signature is refused while
  the check is owed. Paste the
  `RESTORE-CHECK` block `round-status` prints into that round's critic brief (a
  closure pack carries it already); the critic answers `RESTORE-HOLDS` or
  `RESTORE-BREAKS` with the block's token. `RESTORE-HOLDS` closes the finding;
  `RESTORE-BREAKS`, or a check round that can no longer open, makes it the
  operator's again. Ask each spec critic to write a reverses-ruling finding as
  "reverses decision <n>".
- **A rethink.** Only the operator's ruling to start over lowers the count:
  `round-reset <KEY> --decision <d> --quote "<operator words>" --specs <bucket>/specs`, once per ticket.
- The three record verbs run only from the chief's console, and every record is
  checked again on each read. A hand-written `<spec>.operator-round-r<n>.md` file
  counts for nothing.

**Name what the critic reviews, before each dispatch.** Look over the spec's
`## Fact ownership` first: a fix there later is a spec edit, which costs a round.
The block takes the checkout from HIMMEL_REPO, which names the primary clone (a
worktree has no `scripts/jira/dist/`):

```bash
# >>> himmel resolver (byte-identical at Mode, the critic seal and Terminal)
R="${HIMMEL_REPO:-}"; R="${R%/}"
[ "${R:0:1}" = / ] || R=""
[ -n "$R" ] && [ -f "$R/scripts/lib/initiative-workers.sh" ] || { echo "minerva: HIMMEL_REPO is unset, empty, not an absolute path or not a himmel clone. Run bash <your himmel clone>/scripts/setup.sh, then start a new Claude Code session; under Codex, export HIMMEL_REPO=<absolute path of your himmel clone> in the shell that starts codex." >&2; exit 1; }
S="${CLAUDE_PLUGIN_ROOT:+$CLAUDE_PLUGIN_ROOT/scripts}"
[ -n "$S" ] && [ -f "$S/autonomy-mode.sh" ] || S="$R/marketplace/plugins/himmel-ops/scripts"
# <<< himmel resolver
echo "$R"
```

A non-zero exit: stop and report the hint it printed, as the adopter pr-check skill does.
Otherwise `<himmel>` below is the path it printed. Ask whether the
build is core with this one literal command, the build's paths comma-separated:

```bash
node <himmel>/scripts/jira/dist/index.js release core-check --paths <the build's paths> --key <ticket> --core-paths <himmel>/scripts/ci/core-paths.txt
```

Type it bare, never inside `$(…)` or a pipe: a guard refuses that shape when a
path holds a `handover/` segment. Read its last output line. Write no page only
when that line is exactly `NOT-CORE <ticket>`. Any other line writes the page:
`CORE`, `REVIEW`, `BYPASS`, and `UNKNOWN`, which comes back when the ticket has
no mirror file yet or the CLI finds no project key (it reads `JIRA_PROJECT_KEY`
from the shell, `~/.himmel/himmel.conf` or its own checkout's `.env`). An error,
no output or a refused command writes the page too. When the page is due, or the
brief asks for one, write it beside the spec, with absolute paths:

```bash
python3 -I <himmel>/scripts/telegram/spec-page-gen.py <spec-file> <spec-file minus .md>.html
```

A spec that gets a page carries its diagram itself, as an `svg` fence under
`## Diagrams`: drawing elements only, with no script, event, `style` attribute or
link out of the figure. The generator draws it on the page and refuses a spec
with none, or with one it will not draw. A refusal names a line in the spec to
fix; fix that first. Generate the page again every round and never edit it by
hand: the spec is the one source of the page. The
generator prints two shas: never pass them on or use them.
The page is named on a generated design brief's Writes line beside its spec, with the
spec's estimate record, plan and critic returns; `brief-lint.sh` folds those names out
of its docs-only test. The **files
under review** are the spec and its page, if it has one. Add these words after the
charter, and give the critic no hash yourself:

> Files under review: <absolute paths>. Before you read them, run `sha256sum` on
> each. Just above your verdict line, write one line per file:
> `READ-SHA256 <sha> <absolute path>`. A page is a rendering of the spec: a
> difference in content between them is a finding. What the generator cannot render
> is not: flattened code fences other than an `svg` fence, which it draws, literal `**` or `>` marks, unlinked links and
> italics, and the front matter shown only as tickets, date, base (shortened)
> and author.

Anything else the critic opens as evidence (cited code, the estimate record) is
not under review and is not sealed.

**The critic saves every return as a verdict file.** Name this absolute path in
its prompt: `<spec-file>.critic-spec-r<n>.md` beside the spec (`<n>` = the round,
from 1), and tell it to write its whole return there itself with the Write tool,
in both modes: the findings, the `READ-SHA256` lines and, last, the verdict line.
The critic writes its return to the verdict file itself and hands back only the
verdict file path, its `READ-SHA256` lines and its verdict line, so you never copy
the return into your own context to save it. Read the file only to fix findings
(a `CLEAN` return needs no read). Its last line is the verdict: `SPEC CLEAN`, or
`SPEC FINDINGS <count>`. Check it with `tail -n 1 <verdict-file>`: it must equal
the verdict line the critic handed back. A missing file, or any other last line,
is an unreliable return: ask the same critic to write the file again and check
again; if it cannot, run the round again. Never append to or edit the critic's
text. `jira release operator spec`
signs the spec with the last round's file and hashes it. It refuses a last line
in any other form. The normal `FINDINGS` path requires the spec's
`## Critic rounds` section to give each residual one line that names the round
and the finding id as the critic wrote it:
`- R<round>-<id>: fixed|ASSUMPTION|ceiling|deferred → HIMMEL-<n>`, for example
`- R3-F27: deferred → HIMMEL-<n>`. Use `P` for a plan finding (`- P3-P17: fixed`),
and write one id per line; a line listing several ids is refused. Advisory panel
rows are not critic findings: write them as `- advisory <id>: <disposition>`. If that check fails
on frozen capped artifacts, the frozen nonblocking carry route below may apply.

**Seal each return to the bytes the critic read.** Straight after saving a return,
before any fix and whatever its verdict, run one command per file under review,
typed as one literal line, with the sha from that file's `READ-SHA256` line the critic handed back:

```bash
bash <himmel>/scripts/handover/chief-kit/critic-seal.sh <verdict-file> <file under review> <sha the critic quoted>
```

It adds `CONTENT-SHA256 <sha> <relative path>` above the verdict line, and
send-file re-hashes that file. Never hash a file yourself to fill a gap, and never
write that line by hand. A return with no quote line for a file: ask the same
critic for it if that run still answers, and have it insert its reply verbatim
above the verdict line in its verdict file, and hand the quote back.
If it no longer answers, that file gets no seal and the next round reads it. At
the cap there is no next round: the page stays refused, and a further round
needs a record (At the cap, below).

A refused seal names its cause, and each has one next step:

- `hashes to`: the file moved since the critic read it, or the critic's sha is
  wrong: the next round reads it. Never retry with another sha. No hash shown after
  `hashes to` means `sha256sum` is missing: report it.
- `does not quote`, `not a sha256`, `not found`: a typing slip. Read the return
  again and type it once more.
- `last line`: ask the critic to write its file again, as above, then type every
  seal for that file once more, the earlier ones too.
- `already seals`: that file is done; go on to the next.
- `needs a blocking finding in round 5`: round 5 left no blockers; use the
  frozen nonblocking carry route below if eligible. If a ruling ordered the
  bytes changed after the seal, the carry no longer matches: stop for the chief,
  who opens round 6 with the `round-critical … --closure --finding <list>` line
  the refusal prints.
- `is a closure check`: the return lacks the pack's marker line, or read a file
  round 5 did not seal; dispatch the critic again with `closure-pack`.
- `answers <id> nowhere`, `more than once` or `with token`: the return does not
  answer the pack's `NAMED-CHECK` lines; dispatch the critic again with the pack.
- `needs a round-critical record with the operator's words`: stop; see At the cap.
- anything else: report it; the page stays refused.

Every edit after a seal voids it: a fix, a `## Critic rounds` line, a status line,
a lint fix. Make them before the critic reads. An edit to the spec means another
round of the spec critic and of the plan critic, which sealed it too. Write a
round's dispositions in the fix the next round reads. An agreed panel finding on a
`CLEAN` return is a fix like any other, and the next round reads it.

**Frozen nonblocking carry.** Existing `CLEAN` and inline-disposition signing
continue to work. When the normal residual-disposition check fails, the existing
`jira release operator spec` and `jira release operator spec-review` commands
automatically try the real `capped-fold` verifier. Use one ticket, an explicit
canonical `--spec <spec>` and distinct canonical `--plan <plan>`, and exactly two
`--verdict` inputs: the actual latest paired SPEC and PLAN returns at their
canonical paths. The `spec` command keeps its normal operator approval/decision
and verbatim evidence; `spec-review` remains a review record, not a signature.
Lint requirements remain. No new signing flag is needed, and zero inline
dispositions can qualify without editing the frozen artifacts. Use the existing
recorded approval and its verbatim evidence; the carry route adds neither a new
approval request nor a waiver. For a noncritical spec already approved under an
applicable standing decision, the normal signing call is:

```bash
node <himmel>/scripts/jira/dist/index.js release operator spec <release> --keys <KEY> --spec <canonical-spec> --plan <canonical-plan> --verdict <latest-spec-return> --verdict <latest-plan-return> --decision <approved-decision> --verbatim-file <operator-words-file>
```

The chief signs by default. For a spec the operator marked as his, he signs it
with `--signer operator --words "<his exact words>"` in place of
`--verbatim-file`; `jira release signer-check <KEY…>` says who signs.

Each findings-bearing kind must have reached its refused cap; an under-cap
findings return cannot qualify even if the other kind is capped. The paired
returns must carry the required genuine artifact seals, with only minor/medium
residuals, no blocking or critical tags in those returns, and no unresolved
historical operator-critical finding.
Verification checks provenance, not whether the critic reviewed the subject
adequately: partial semantic coverage is still a reason to hold. A refused,
missing or incompatible verifier remains refused. Keep frozen bytes and history
unchanged; do not add dispositions, reset rounds or invent `CLEAN` to make it pass.
Use remaining normal rounds when available; otherwise hold for the actual owner
or operator's existing authority route, including `round-critical` for criticals.

For read-only diagnosis, run
`bun <himmel>/scripts/telegram/chief-route.ts capped-fold --key <KEY> --spec <canonical spec> --plan <distinct canonical plan> --spec-return <actual latest SPEC return> --plan-return <actual latest PLAN return>`.
Its JSON grants no signing authority and repairs no coverage. The signing
checkout needs current Bun (the repo's `.bun-version`) and compatible Jira
source/built dist plus verifier dependencies. Retain that recording checkout
while signatures depend on it: file bytes, ledger, manifest or decision filename
selection drift can stale them; a changed file time alone does not. Carry each residual into the build
brief and give each kind-scoped id its own Ticket coverage disposition.

**At the cap.** Once a critic has had round 5, whatever its verdict, the files it
read change only to answer an open blocking finding, and only the files round 5
sealed: round 6 checks exactly that diff. When round 5 of either kind left no
blocking finding, they are not edited at all: use the signing route above, and the
minors go to the build. Stages 3 and 4 still run on a frozen spec, because
`send-file --sign` refuses a page with no plan critic file, or one neither `PLAN CLEAN` nor
at its own round 5 in the ledger. The plan alone may still be fixed while its
critic is under the cap. send-file lists the findings in a `FINDINGS` return and
every open operator-critical finding. Whatever else wants an edit it cannot have,
an agreed panel finding or a Terminal lint gap, goes to the operator in a plain
message with the page, and a lint gap also stops the hand-off. If the edit was
made, put the sealed bytes back. `closure-pack <KEY> <kind> --restore` does that only while a
closure round's scope record is live; for an edit made outside one, or after `--after-check`
removed the record, copy the sealed snapshot
`<bucket>/specs/ledgers/spec-rounds/<KEY>/<sha>` over the file, `<sha>` being the file's
sealed sha in `<KEY>.jsonl` beside that folder. Then run `spec-page-gen.py` again on each
page already built from the withdrawn edit. A round past round 6 needs a
`round-critical` record carrying the operator's quoted
words (under decision 1418 the chief's own decision file). A spec edit voids the plan critic's seal too; a blocking finding of
either kind opens round 6 for both, so the plan gets its own closure check.

CHARTER — the single source is **`panel-charter.md`** in this skill dir; paste
its contents into the subagent prompt verbatim. Do not inline a second copy here
— the file is the one source, shared with the panel lane below (two prose-synced
copies is the instructional-not-structural drift root `CLAUDE.md` warns against).

**⚑ fork-1 advisory cross-model panel lane.** After the Claude
critic round, run the free-cloud critic panel over the same spec as an advisory
second opinion — it catches the same-family popularity trap (Claude reviewing
Claude). The Claude critic stays the gate; the panel only feeds its next round.
It does not run at a closure round (round 6 and on): that round reads only the
closure pack. Resolve paths from the himmel checkout (minerva runs inside it):

```bash
REPO="$(git rev-parse --show-toplevel)"; CR="$REPO/scripts/cr"
CHARTER="$REPO/marketplace/plugins/himmel-ops/skills/minerva/panel-charter.md"
# 1. Enumerate the advisory critic rows (free-preferred; if the registry has NO
#    free rows, fall back to the PAID rows rather than an empty panel — an empty
#    advisory panel silently degrades minerva to claude-only).
#    Reads the UNIVERSAL critics.json (adopter-neutral), NOT the operator overlay.
bash "$CR/advisory-rows.sh" "$CR/critics.json"
# 2. Per row, critique the spec artifact (dead row exits non-zero → FAIL OPEN, note + continue):
#    bash "$CR/artifact-critic.sh" --artifact <spec-file> --charter "$CHARTER" --model <model> --slug <slug>
```

Then the Claude critic adjudicates each panel finding, one line per finding:
`VERDICT [<slug>-N] = agreed|disproved|conflict|unaddressed`. Agreed findings
join the fix list for the next round. Append every verdict + one availability
record per row to the correctness ledger, segmented as spec-artifact records:

```bash
bash "$CR/ledger-append.sh" finding --head <spec-id> --model <slug> --id <slug>-N --verdict <verdict> --artifact spec
bash "$CR/ledger-append.sh" avail   --head <spec-id> --model <slug> --status ok|unavailable         --artifact spec
```

`cr-scores.sh --artifact spec` then reports panel accuracy on spec artifacts,
separate from CR-diff records. Panel failure of any row = fail-open (note +
continue); the Claude critic remains the gate.

After the loop: if `interactive`, present the hardened spec for approve/redirect;
if `autonomous`, proceed.

## Stage 3 — plan

Invoke `lean-skills:writing-plans` on the approved spec to produce the
implementation plan. Its "Save plans to" default is gitignored in himmel too:
tell it to save the plan to the state repo `specs/plans/` bucket, beside the
spec's bucket.

**Halt it before its writing-plans step "Execution Handoff".** When the
plan is written and self-reviewed, return here instead of letting it ask for an
execution method or invoke subagent-driven-development or executing-plans: the
plan critic and the terminal lint run first, and the Terminal section makes the
hand-off. If the operator already supplied an execution method, carry it to the
Terminal section.

## Stage 4 — plan critic (adversarial)

Optional readiness check: the marked paragraph before Stage 2 applies here with kind `plan`.

Dispatch a fresh subagent (Agent tool, `subagent_type: general-purpose`, `model: sonnet` at high effort, its prompt opening `ROUTE: critic-plan`, with the same `EFFORT:` line; never `judge` or `judge-ro`) against
the written plan file. Loop
fix → re-critic until clean, **cap 5 rounds**, counted per ticket in the same
round ledger and capped by the same table as Stage 2. A plan round 6 is a closure
check too: build its input with `closure-pack <KEY> plan --specs <bucket>/specs`.

As in Stage 2, the plan critic writes its return itself, to a verdict file beside
the **spec** (not the plan): `<spec-file>.critic-plan-r<n>.md`, ending in
`PLAN CLEAN` or `PLAN FINDINGS <count>`, and hands back only that path, its
`READ-SHA256` lines and its verdict line.

Resolve `$S` with the resolver from the Mode section, then run
`bash "$S/minerva-trace-lint.sh" <spec-file> <plan-file>` once before the first
plan dispatch, so a plan-side fix spends no plan round. The lint needs the plan, so it cannot run earlier, and a
spec-side fix it asks for is a spec edit. Then before every plan critic dispatch
run `bun <himmel>/scripts/telegram/chief-route.ts sign-shape <spec> --plan <plan>
--lint` and fix what it refuses in the same writer round; a seal refused on the
lint is handled as in Stage 2. The files under review here are the plan
and the spec, with no page. Add the Stage 2 words after the charter, without what
they say about a page, and seal each return with `critic-seal.sh` as Stage 2 does,
one command per file.

CHARTER — the single source is **`plan-charter.md`** in this skill dir; paste its
contents into the subagent prompt verbatim (no inline second copy — same
structural-over-instructional rule as Stage 2).

**⚑ fork-1 advisory panel lane** — mirror Stage 2's lane on the PLAN artifact:
same `advisory-rows.sh` enumeration (free-preferred, paid-fallback)
+ fail-open + Claude-adjudicates-and-gates, but with
`--artifact <plan-file> --charter "$REPO/marketplace/plugins/himmel-ops/skills/minerva/plan-charter.md"`
and the ledger records segmented as `--artifact plan`
(`cr-scores.sh --artifact plan` reports them). The Claude plan-critic remains the
gate; the panel is advisory.

After the loop: if `interactive`, present the hardened plan for approve/redirect;
if `autonomous`, proceed.

## Terminal

You now hold a critic-hardened, approved implementation plan. What happens next
depends on the **`execute` step** of the initiative grammar. Read the
active steps (transport wrapper → the shared resolver). Re-resolve the
scripts dir (this runs in a separate shell from the Mode section — the same block,
byte-identical):

```bash
# >>> himmel resolver (byte-identical at Mode, the critic seal and Terminal)
R="${HIMMEL_REPO:-}"; R="${R%/}"
[ "${R:0:1}" = / ] || R=""
[ -n "$R" ] && [ -f "$R/scripts/lib/initiative-workers.sh" ] || { echo "minerva: HIMMEL_REPO is unset, empty, not an absolute path or not a himmel clone. Run bash <your himmel clone>/scripts/setup.sh, then start a new Claude Code session; under Codex, export HIMMEL_REPO=<absolute path of your himmel clone> in the shell that starts codex." >&2; exit 1; }
S="${CLAUDE_PLUGIN_ROOT:+$CLAUDE_PLUGIN_ROOT/scripts}"
[ -n "$S" ] && [ -f "$S/autonomy-mode.sh" ] || S="$R/marketplace/plugins/himmel-ops/scripts"
# <<< himmel resolver
bash "$S/workers.sh" 2>/dev/null || true
```

A non-zero exit: stop and report the hint it printed, as the adopter pr-check skill does.

**Lint first.** Run `bash "$S/minerva-trace-lint.sh" <spec-file> <plan-file>`
from the target repo before any hand-off. A non-zero exit names each gap:
- a missing or ungrepped Fact ownership row → back to the spec (1b);
- an invariant with no named test → back to the plan (Stage 3).

Do not hand off until it prints `ok`, in either mode. After the last
dispositions are written, re-run the gate on the spec too: `bash
"$S/minerva-spec-gate.sh" <spec-file>`, so a residual line the signer cannot
read is fixed before the signing.

**Sign check before READY-TO-SIGN.** A design leg that hands its files to the
chief for signing runs the signer's byte checks after the last round, on the files
it will name (`JIRA_PROJECT_KEY` set; add `--route spec-review` when that verb
records it): `node <himmel>/scripts/jira/dist/index.js release sign-check --keys
<K[,K]> --spec <spec> --plan <plan> --verdict <spec return> --verdict <plan
return>`. It ends with a worker-doc bullet that `append-results.sh` checks the
same way, quoting the two shas `sign-check` printed: `LIVE — READY-TO-SIGN
spec=<abs> plan=<abs> spec-return=<abs> plan-return=<abs> keys=<K[,K]>
spec-sha=<64 hex> plan-sha=<64 hex>` (plus `route=spec-review` for that route).
When `sign-check` refuses, write `BLOCKED` with its text instead, in words that
do not contain the upper-case ready token.

- If mode is `autonomous` (see Mode (gates)) **and** the output contains `execute`: do not
  stop — **invoke `lean-skills:subagent-driven-development`** on the hardened plan
  to implement it task-by-task. This is the execute-seam auto-handoff that makes
  the loop continuous. (You remain the parent: own synthesis across the subagents.)
  When the operator already supplied `lean-skills:executing-plans` as the
  method, invoke that instead.
- Otherwise (interactive mode, or `execute` not active): minerva stops here — it
  does not start implementation. When the operator already supplied an execution
  method, ask only whether the plan captures what they want, then use that
  method. Otherwise offer the hand-off:

  > Plan ready. Execute with `lean-skills:subagent-driven-development`
  > (recommended) or `lean-skills:executing-plans`?

Interactive mode never auto-executes (a human is present to choose).
