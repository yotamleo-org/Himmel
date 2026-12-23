# Orchestration patterns

Coordination doctrine for himmel fan-outs, verify loops, and AFK shifts,
so every future dispatch stops re-deriving it. **The binding physical
constraint: the operator's attention is the serial resource ("you are the
GIL")** (`60-Maps/agent-orchestration-MOC.md`, addyosmani). Orchestration design
optimizes the human serial fraction (batched review surfaces, verifier lanes,
closed-loop specialists) instead of raw agent count.

This doc names slot **classes**, never concrete models; model binding is lane
selection ([`internals/lane-calibration.md`](internals/lane-calibration.md)):
*routing = model selection; orchestration = task decomposition*. Each claim below carries its evidence pointer inline (a luna
clip path or a shipped himmel code path); the resolved evidence table is at the
foot of the doc.

Here *orchestrator* and *coordinator* mean the parent session running a fan-out,
not a chief role; chief, worker, judge subagent and relay are defined once in
[`glossary.md`](glossary.md).

## 1. Default shape: map-reduce-and-manage

A reliable default fan-out shape is **map-reduce-and-manage**: the orchestrator
decomposes, workers contribute **intelligence or isolated branch work**, and the
orchestrator owns final synthesis and merge. Unstructured parallel edits to the
same files still collide; use isolated worktrees or clean file partitioning when
running parallel writers (see §8 for native harness orchestration).
_Evidence:_ Cognition / walden_yan
(`Clippings/_done/2026-05/@walden_yan – 2026-05-25T030401+0200.md`).
_Shipped:_ `/afk-shift` (`.claude/commands/afk-shift.md`) is himmel's
live implementation: one worktree-isolated subagent per ticket, a self-heal
pass (`scripts/afk/self-heal.sh`), then a single-threaded synthesis and
morning report (`scripts/afk/morning-report.sh`); per-ticket branches are
independent products, the parent owns merge + synthesis (single-writer).

## 2. The four shapes + use-when / breaks-when

Catalog style after sairahul1's 13-pattern catalog
(`Clippings/_evidence/@sairahul1 – 2026-06-23T001852+0200.md`), each shape with
its failure edge:

| Shape | Use when | Breaks when |
|---|---|---|
| **fan-out-synthesize** | independent subtasks, one artifact to assemble (per-ticket overnight dispatch) | routing is ambiguous — the coordinator can't cleanly partition the work |
| **adversarial-verify** | findings must survive independent refutation (review rounds); verified findings come back sorted into act / consider / noted / dismissed buckets with an agreement map (findings two reviewers raised independently rank first) | the verifier shares context with the producer (rubber-stamps) |
| **loop-until-done** | unknown-size discovery; converge on a target/quiet count | no orchestrator-owned stop-condition — the loop never terminates |
| **peer-negotiation** (deliberation ONLY, never writes) | exploring competing hypotheses, design debate | any peer is allowed to write — it degrades into an unstructured swarm |

Hierarchical decomposition breaks when subgoals are **not** independent; the
coordinator shape breaks on ambiguous routing (sairahul1). map-reduce-and-manage
(§1) is the safe default the other three specialize.

## 3. Slot classes (blast-radius routing)

Route by **blast radius**, expressed as classes; lane selection binds the model:

- **planner / loose-spec implementer = top tier.** Filling the gaps in a loose
  spec takes reasoning more than typing, so it earns the top tier.
- **tight-spec implementer = mid tier, parallel-safe.** Exact-spec execution
  fans out cheaply.
- **reviewer-judge = a DIFFERENT model family than the implementer**, never
  self-grading: a weak or self verifier is the most expensive bug.
- **navigator-search = cheapest.** Locating code is the lowest-blast-radius slot.

_Evidence:_ blast-radius routing, from Av1dlive orchestration.md
(`Clippings/_evidence/@Av1dlive – 2026-06-17T235945+0200.md`); evaluator =
different family, "cost = iterations not tokens", from Cherny
(`Clippings/_done/2026-05/How Boris Cherny Uses Claude Code.md`). Optimize for
mergeable output over per-call price. **Classes only:** lane selection owns which
concrete model/lane fills a slot given class + compliance + cost state.

## 4. Context rule (resolving the sharing contradiction)

The evidence contradicts itself ("share as much context as possible" vs. the
clean-context verifier). It resolves by role:

- **Share context among co-builders of ONE artifact** (Cognition principle 1).
- **Isolate verifiers, critics, and independent parallel work.** The reviewer
  and the coder share ZERO context, so the review is not anchored by the
  author's framing (the clean-context verifier, same source).

_Evidence:_ Cognition / walden_yan
(`Clippings/_done/2026-05/@walden_yan – 2026-05-25T030401+0200.md`).

## 5. Invariants (hold in every shape)

- **A verifier lane in every shape**, the single highest-leverage role
  (0xMorlex, the luna `Clippings/_evidence/` clip of status 2070079645148451263).
- **The orchestrator owns stop-conditions; workers never self-report done**
  (0xMorlex, same clip). himmel enforces this structurally: `/afk-shift`
  reads `scripts/afk/stop-marker.sh`, not a worker's claim of completion.
- **The coordinator passes prior agent outputs into each subsequent agent's
  prompt**, a concrete, testable coordinator obligation (eng-khairallah1,
  `Clippings/_done/2026-05/@eng_khairallah1 – 2026-05-25T023712+0200.md`).
- **Guardrails:** per-agent token-budget auto-pause ~85 %; kill-and-reassign
  after 3 stuck iterations; any run >1 h gets a separate judge (Av1dlive,
  `Clippings/_evidence/@Av1dlive – 2026-06-17T235945+0200.md`).
- **Claim-and-record shared state:** claim before start, record when done
  (0xMorlex), the same doctrine the machine-aware budget ADR's claim-file fallback rides.

_Shipped verifier lanes:_ the heavy automated review panel (`scripts/cr/critic-panel.sh`) and
`/pr-check` steps 4.6 (handover automated review findings capture) and 4.7
(automated review→bug-tracker lifecycle) are himmel's standing verifier topology.

## 6. Durability

Checkpoint each step; persist each decision; resume from the last successful
step (else a restart duplicates subagents). _Evidence:_ Inngest 3-layer durable
orchestration
(`Clippings/_evidence/telegram-1781861527-tweet-from-x-com-i-status-2067677007140278630.md`)
is the external articulation. _Shipped:_ himmel already implements this as the
**where-are-we ledger** (injected by
`scripts/hooks/inject-where-are-we.sh`) plus next-session handover snapshots and
the scheduled-resume chain (`scripts/handover/arm-resume.sh` +
`scripts/lib/scheduler-backend.sh`).

## 7. Concurrency

The **machine-aware concurrency budget** (the ADR migrated out of
himmel `docs/` to the state repo per the "Where artifacts land" rule) gates the
himmel-OWNED dispatch points (`/afk-shift`, subagent fan-out scripts,
arm-resume scheduling). The GA Workflow tool's 16-concurrent / 1000-total caps
are Anthropic-enforced internals: a **fixed ceiling the machine budget lives
UNDER**, never a consumer of it.

## 8. Available native harness orchestration

Models have direct access to each harness's native orchestration capabilities and choose them when they fit the task rather than being gatekept by workflow hooks:

- **Antigravity:** native `/swarm` (coordinator + named workers sharing the current workspace by default with optional `share`/`branch` worktree isolation + verifiers on a shared message board), `run_workflow` (orchestration-as-code Python pipelines), `invoke_subagent`, custom session subagents (`define_subagent` / `manage_subagents`), and `schedule`.
- **Claude Code:** built-in `Agent` subagents, background tasks / `Monitor` / `ScheduleWakeup`, and experimental **Agent Teams** when enabled via `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1` (available for opt-in use and periodic re-inspection; token cost scales linearly with active teammates).
- **Codex:** built-in parallel subagents (`spawn_agent`, `wait_agent`, `interrupt_agent`), custom `.codex/agents/*.toml` roles, and `codex exec` runs.
- **T3 Code:** cross-harness `delegate_task`, worktree threads, `t3_thread_launch` / `create_threads`, fresh-session `schedule_task`, and built-in workflows.

Security, privacy/PHI egress, secret-read, quota-cap, and PR merge-approval fences remain enforced independently of these native tools. Optional workflow guards can be toggled centrally under `.policy.workflowGuards` in `~/.himmel/config.json` (`scripts/lib/workflow-guards.sh`).

---

## Evidence-pointer table

Each doctrine claim → its pointer → resolved (clip/path exists as of 2026-07-05).

| # | Claim | Pointer | Resolved? |
|---|---|---|---|
| §intro | operator attention = serial resource ("you are the GIL") | `60-Maps/agent-orchestration-MOC.md` (addyosmani) | ✔ path exists |
| §1 | map-reduce-and-manage default; writes single-threaded; agents contribute intelligence | luna `Clippings/_done/2026-05/@walden_yan – 2026-05-25T030401+0200.md` | ✔ clip exists |
| §1 | shipped fan-out-and-synthesize | `.claude/commands/afk-shift.md`; `scripts/afk/self-heal.sh`; `scripts/afk/morning-report.sh` | ✔ paths exist |
| §2 | four shapes + use-when/breaks-when | luna `Clippings/_evidence/@sairahul1 – 2026-06-23T001852+0200.md` | ✔ clip exists |
| §3 | blast-radius slot classes | luna `Clippings/_evidence/@Av1dlive – 2026-06-17T235945+0200.md` | ✔ clip exists |
| §3 | reviewer = different family; cost = iterations | luna `Clippings/_done/2026-05/How Boris Cherny Uses Claude Code.md` | ✔ clip exists |
| §4 | share-among-co-builders / isolate-verifiers | luna `Clippings/_done/2026-05/@walden_yan – 2026-05-25T030401+0200.md` | ✔ clip exists |
| §5 | verifier every lane; orchestrator owns stop; claim-and-record | luna `Clippings/_evidence/`, the clip of status 2070079645148451263 (0xMorlex) | ✔ clip exists |
| §5 | coordinator passes prior outputs | luna `Clippings/_done/2026-05/@eng_khairallah1 – 2026-05-25T023712+0200.md` | ✔ clip exists |
| §5 | token-pause ~85%, kill-after-3, >1h judge | luna `Clippings/_evidence/@Av1dlive – 2026-06-17T235945+0200.md` | ✔ clip exists |
| §5 | shipped verifier topology | `scripts/cr/critic-panel.sh`; `scripts/cr/pr-check-ref/45-step4.5-ledger.md` (4.6/4.7) | ✔ paths exist |
| §6 | durability = checkpoint/resume | luna `Clippings/_evidence/telegram-1781861527-tweet-from-x-com-i-status-2067677007140278630.md` (Inngest) | ✔ clip exists |
| §6 | shipped durability | `scripts/hooks/inject-where-are-we.sh`; `scripts/handover/arm-resume.sh`; `scripts/lib/scheduler-backend.sh` | ✔ paths exist |
| §7 | machine-aware budget; Workflow caps = ceiling | machine-aware budget ADR (now in the state repo, not himmel `docs/`) | ✔ ticket record |
