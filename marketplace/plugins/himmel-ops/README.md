# himmel-ops

Harness-meta operational skills for himmel — the load-on-trigger guardrail
recovery layer.

## What it does

himmel enforces its workflow structurally (PreToolUse hooks, pre-commit /
pre-push gates, an auto-mode classifier). When you hit one of those guardrails,
the recovery rule has to be available **without** living in the always-on root
`CLAUDE.md` — every line there is paid for in every session. This
plugin holds that operational knowledge as a skill that loads only on the
friction symptom, at zero always-on token cost.

## Skills

### `stuck-playbook`

Triggers on the **denial / friction symptom**, not on a slash command — e.g.
an auto-mode Bash or Jira write was denied, a command fell through to the
classifier, a permission prompt hung then aborted, or a pre-push gate failed on
a missing attestation trailer. It points at the full symptom→action playbook in
the repo (`docs/internals/stuck-playbook.md`) and surfaces the matching
recovery section.

Symptom index:

- **Bash command hangs on a permission prompt then aborts** — the native
  matcher bails on `$var` / `$(…)` / backticks / compound operators. Prefer
  literal single commands.
- **A Jira write fell through to the classifier and was denied** — a command
  *shape* problem, not a permission problem. Prefer the literal
  `node …/jira …` invocation; multi-line bodies via `--comment-file` /
  `--desc-file`.
- **A pre-push gate failed on a missing attestation trailer** — put the trailer
  (`Platforms tested:` / `Security reviewed:`) in the **first** commit; never a
  reactive `git commit --amend` (HARD-blocked in auto-mode). If already pushed,
  add it to the PR body.

**The one rule that overrides every workaround:** never reshape a command to
dodge a guardrail. The guardrails are structural on purpose (the rule is
structural over instructional). If a write is still denied after applying the
matching section, that denial is *correct* — defer to the operator, and prefer
a structural fix (a new `auto-approve-safe-bash` case, a CLI flag) over a
cleverer command.

## Install

Ships as part of himmel's marketplace. With the marketplace registered:

```
/plugin install himmel-ops
```

No always-on cost — the skill loads only when a guardrail symptom appears.

## Why a plugin

Operational escape-hatches are exactly the kind of rule that should **not** be
always-on prose: they are needed rarely, and putting them in `CLAUDE.md` both
bloats every session and invites Claude to rationalise bypasses. Packaging them
as a load-on-trigger skill keeps the root rules lean while making recovery
guidance available the moment it is relevant (memory:
`feedback_no_operational_rules_in_claudemd`).

## Reference

- Full playbook: [`docs/internals/stuck-playbook.md`](../../../docs/internals/stuck-playbook.md)
- Enforcement detail (hooks + gates + classifier): [`docs/internals/enforcement.md`](../../../docs/internals/enforcement.md)

## minerva — grill → brainstorm → critic → spec → critic → plan (`/minerva`)

`/minerva` (skill `himmel-ops:minerva`) runs the recurring idea→plan workflow as
one pipeline with an adversarial critic between each stage, so every artifact is
red-teamed before it advances:

1. **Grill → brainstorm → spec** — Stage 1a interrogates the idea as a design
   tree, asking the whole settled frontier per round (each question with a
   recommended answer) until the frontier is empty; Stage 1b then drives
   `lean-skills:brainstorming`, halted before its auto-handoff to writing-plans.
   In `autonomous` mode the frontier is still written out, self-answered, and
   carried into the spec as an explicit ASSUMPTIONS section for the spec-critic.
2. **Spec critic** — a fresh adversarial subagent red-teams the spec (hidden
   assumptions, scope creep, feasibility, contradictions, missing success
   criteria); loop fix→re-critic, up to a round cap by estimate size (S 3, M 5, L 6, XL 6, else 5), then the operator rules on what is open.
3. **Plan** — drives `lean-skills:writing-plans` on the approved spec.
4. **Plan critic** — adversarial subagent red-teams the plan (unordered deps,
   untestable steps, missing verification, over/under-decomposition, assumptions
   not grounded in the spec); the same size cap. On an active root an empty epoch's first
   round quotes (`READ-SHA256`) the spec and its estimate record. Past the closure check,
   `round-micro` then `closure-pack --writer` allows one 15-line fix, whose critic return copies
   the `MICRO-PACK` line; `round-repin` repairs a pin fault. See the minerva skill.
5. **Terminal** — a critic-hardened plan; offers hand-off to
   `lean-skills:subagent-driven-development` / `executing-plans`. minerva does
   not implement.

**Gates are mode-driven.** `scripts/autonomy-mode.sh` reports `autonomous` when
`HIMMEL_INITIATIVE` or `HIMMEL_INITIATIVE_AFK` is set to a non-falsy value
(non-empty, not `0`/`false`/`off`/`no`; initiative mode) — then the
critics are the only gate and the pipeline auto-advances.
Otherwise it reports `interactive` and minerva pauses for the operator after each
critic-cleaned artifact.

**Distribution:** ships in this plugin (skill + command + helper), so it installs
system-wide and works in any repo, with no `superpowers` fork.

**Skill-tool hook.** A `PreToolUse` hook (`hooks/hooks.json`,
`matcher: "Skill"`) closes the no-`/minerva` bypass: when
`lean-skills:brainstorming` or `lean-skills:writing-plans` is invoked by ANY
path without going through `/minerva`, the hook injects a scoped directive so the
critic loop still fires (spec-critic after brainstorming, plan-critic after
writing-plans). It also routes `lean-skills:grilling` into minerva Stage 1a,
so grill / stress-test / brainstorm all share one front door
without forking the upstream plugin. It is advisory context, not a permission change, and is
**fail-open** — it never blocks a Skill call. Disable it with
`MINERVA_HOOK_DISABLE=1` in the shell that launched Claude Code.

## memory-compound — distil auto-memory into searchable substrate (`/memory-compound`)

`/memory-compound` (skill `himmel-ops:memory-compound`) compacts Claude Code's
per-project **auto-memory** — the always-loaded `MEMORY.md` index plus its
topic files at `~/.claude/projects/<project-slug>/memory/` — when it nears its
load limit — the first 200 lines or 25 KB, whichever comes first (content past
it is silently dropped at load = partial recall). `scripts/memory/audit-memory-capture.sh
--structure` reports where a store stands, and `scripts/memory/memory-snapshot.sh`
(`take|verify|restore --expect`) backs every pass with a conflict-aware
rollback. It encodes the by-hand compaction as one pass:

1. **Mine** (READ-ONLY reader fan-out, single-writer rule) each topic file for
   its durable gotcha / decision vs ephemeral status.
2. **Land** (one writer) each durable learning in the matching luna
   `30-Resources/Tech/` note — or himmel `docs/internals/` if adopter-generic —
   deduping against existing curated content.
3. **qmd gate** — `qmd update` + `qmd embed` + spot-check findability **before**
   any deletion.
4. **Slim** `MEMORY.md` to one-line `→ luna [[note]]` pointers (snapshot the
   store first), then **delete** the compounded topic files only after the gate passes.

Lean-invoke, operator-run on demand — NOT an always-on hook: the
durable-vs-disposable classification, dedupe, and placement need judgement. The
over-budget load warning is the natural cue. Documented pass:
[`docs/luna/compounding.md` §"A second loop: auto-memory → vault"](../../../docs/luna/compounding.md#a-second-loop-auto-memory--vault).

## fanout — route work items by type, not by habit (`/fanout`)

`/fanout` fans N work items out to the lane the CLAUDE.md "Subagent policy"
invariant actually calls for (judgement/destructive → Fable; multi-step
reasoning → Opus; well-specified implementation → Sonnet by default, or an
explicit non-dormant lane; scoped research → Sonnet; bulk mechanical → Haiku,
never spawns further), instead of leaving tier selection to per-dispatch
judgement (the gap `/afk-shift` left: it dispatches with
no model named at all).

The refusal is a real mechanism, not prose: `scripts/lanes/fanout-plan.mjs`
validates every item against the LIVE lane roster
(`scripts/lanes/resolve.mjs --json`) and exits 1 — no plan emitted — on an
unknown type, a lane absent from this machine's roster or marked dormant
(implementation routes to native Claude subagents only), a `bulk` item
asking to spawn further, or (the specific defect that produced the ticket) a
`destructive: true` item routed to anything but `judgement`/Fable. The command
shows the validated plan and confirms before dispatching, one `Agent` call per
item, each brief carrying the context/why/done-looks-like triple, a RETASK
block, the concurrency discipline, and the attestation-trailer requirement.

## ticket-standard — refuse a draft without Plan, DoD and named proof (`himmel-ops:ticket-standard`)

Lean-invoke skill: `scripts/ticket-standard-check.sh --type <T> --draft <file>` refuses a Task, Story or Bug missing Impact, What, Why, Plan, DoD, Proof or Agent detail and parks the draft in an intake queue (never discarded); Epic, Subtask and a missing Sector only warn. It offers optional deterministic dash/quote normalization through `humanizer-facts.py --normalize <original> <candidate>` with advisory banned-word flags, never a model rewrite; `--rewrite <file>` checks literal facts before selecting a candidate. Skipped, unsafe or unavailable candidates keep the original; style never blocks filing. Tests: `bash marketplace/plugins/himmel-ops/scripts/test-ticket-standard-check.sh`.

## add-model — onboard or retire a model (`himmel-ops:add-model`)

Lean-invoke skill: the file-by-file procedure for adding, re-pinning or retiring a model across the model list, price table, lane list, routing table, launchers and prompting guidance, ending in the suites to run. Tests: `bash marketplace/plugins/himmel-ops/scripts/test-add-model-skill.sh`.

## release-manager — every placement into a release is a reasoned ruling (`himmel-ops:release-manager`)

For the release-manager session only, armed from [`docs/handover/rm-brief-template.md`](../../../docs/handover/rm-brief-template.md). Thin procedures over `jira release`: claim the chief's requests, rule each with a sector, a ground and a reason, apply the ruling to Jira with a readback and a receipt comment, and report STATUS, BURN-DOWN and READY. No count gates (decision 104). Tests: `cd scripts/jira && node_modules/.bin/vitest run src/release/ src/commands/release.test.ts`.

## cloud-route — classify tickets for the cloud lane (`/cloud-route`)

`/cloud-route HIMMEL-<n> ...` labels each ticket CLOUD-OK / LOCAL-NATIVE /
HOOK-BYPASS / BLOCKED, writes `cloud-brief-HIMMEL-<n>.md` for each
CLOUD-OK one from [`docs/handover/cloud-brief-template.md`](../../../docs/handover/cloud-brief-template.md),
and prints ONE operator launch line per brief. It never launches: `claude --cloud`
needs a TTY and spends credit. A sibling of `/fanout`, not an extension: that is a
pure type-to-tier router, this reads live Jira and open-PR files and writes into
the chief bucket.

The classifier (`scripts/lanes/cloud-route.mjs`, first match wins): BLOCKED for a
ticket not To Do or a file held by an open PR or the chief's list; HOOK-BYPASS
for `scripts/hooks/`; LOCAL-NATIVE for a trust path (`scripts/ci/ci-trust-paths.txt`),
a Jira/qmd/graphify/luna/handover-state need, more than 3 asks, or no named file.
Every verdict carries a one-line reason, and one record per ticket (ticket, class,
reason, brief path, time) is appended to `cloud-route.jsonl` in the bucket.
Tests: `node --test scripts/lanes/tests/cloud-route.test.mjs` (fixture tickets,
stubbed Jira and `gh`).
