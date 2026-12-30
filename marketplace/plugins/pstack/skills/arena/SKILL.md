---
name: arena
description: "Spawn N parallel candidates at the same task, pick a base, graft the strongest parts of the losers into it. Use for /arena, 'arena this', 'throw it in the arena', or when one attempt at a non-trivial artifact would lock in the wrong shape."
disable-model-invocation: true
---

<!-- Vendored from cursor/plugins pstack/skills/arena/SKILL.md at 0b46ec399d55f2829e88822998f53b84944837d3 (MIT, (c) 2026 Lauren Tan; ../../LICENSE). Deviations: runners and judge come from himmel's model registry instead of fixed model names; the judge is from a family without a candidate; references to unshipped skills are replaced by standalone sentences; no /tmp path; the brief's wrapper is fitted to each model instead of one prompt for all. -->

# Arena

Open a todolist with one entry per phase (Frame, Fan out, Cross-judge, Pick, Graft, Verify) before launching anything.

## Phase A: Frame

Task, facts and definition of done are word for word the same for every candidate: they are the contract. Only the wrapper around them (structure, order, how to finish) is fitted to the model. Read `docs/internals/prompting-by-family.md` in the himmel checkout before you write the briefs.

1. State the artifact each candidate is producing.
2. Derive the rubric, 3-6 concrete gradeable criteria for what success looks like on *this* task. It is the picker's tool in Phase D. Candidates only see the task.
3. Pick the runners from the model registry, never from a model name you remember. In the himmel checkout:
   - `node scripts/lanes/route.mjs ask --kind <kind>`, with the kind of the artifact (`design`, `implement`, `docs`), names the first runner: pass its `alias` as the model, with its `effort`. Its `frontier_pick` is the second.
   - For another family, `node scripts/lanes/route.mjs ladder same <first runner's model>` lists each family's current match. Take entries whose `band` is `same`, only where this session can start that model (in T3 Code with `delegate_task`) and the content may leave for its vendor. Leave one such family without a runner, for the judge.
   - No checkout: use the models your subagent tool lists.

   Keep at least two runners. If the subagent tool rejects one, drop the seat and say so. Spawn more for multiple design directions, and repeat one model when the work is generation-bound, not judgment-sensitive.
4. Give each candidate its own output location (a git worktree where possible, otherwise its own scratch folder outside the repository), so no two candidates write to the same place.

## Phase B: Fan out

Spawn all N subagents in one message with `run_in_background: true`, each with the task, the path to the shared grounding, its own output path, and instructions to produce the artifact and a short rationale naming the alternatives it considered and what it rejected.

If a candidate produces no output, proceed with N-1 and note the dropout.

## Phase C: Cross-judge

After all Phase B candidates complete, spawn one readonly judge. Its family is never one that produced a candidate, as long as this session can start another. `node scripts/lanes/route.mjs ask --kind judge` names the judge model and effort, and `ladder same <that model>` its match in every family. Use the first match, `band` `same`, from a family without a candidate that this session can start and that may see the content. If there is none, use the judge model itself and say that it shares a family with a candidate. Its brief follows the same rule as the candidates': the contract word for word, the wrapper fitted to its model. While you read in Phase D, the judge scores each candidate, by path label, on each rubric criterion and recommends a base.

## Phase D: Pick a base

Read every candidate end to end before picking. Score each against the rubric criterion by criterion, not on holistic feel, and compare with the cross-judge when Phase C ran one. Agreement on the base confirms the pick. Disagreement means one of you is biased or the rubric was ambiguous. Read both rationales before deciding.

Pick the base a future maintainer can extend most easily without breaking invariants. When two feel tied, prefer the cleaner boundary or smaller API.

## Phase E: Graft

Walk each losing candidate once more for what is worth porting into the base, usually one or two things per candidate, not most of it. Fold each graft in by hand, as if it had been part of the design from the start, so the result stays coherent under one mental model. Don't paste mechanically.

If the candidates converge on one shape, that is strong agreement. Note it and ship the consensus shape. No graft is needed. If they wildly diverge, Phase A was under-specified. Reframe and re-run rather than averaging the divergence.

## Phase F: Verify

Verify the synthesized artifact like any other output: run the real thing and look at the result. If verification finds a problem the arena missed, either Phase A was wrong (re-frame and re-run) or a candidate caught it and you missed the graft (go back to Phase E). Don't paper over it.

## Outputs

One synthesized artifact, with a short synthesis note alongside naming the base and why, the cross-judge's verdict or that Phase C skipped the judge, each graft with its source candidate, what was rejected and why, any convergence or dropouts, and the verification result.
