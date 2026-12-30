# pstack integration map

Use the pinned `pstack@himmel` skills on demand. The plugin is enabled only in
the interactive `user` profile. Worker, lane and chief profiles keep it disabled;
a flow that needs a skill reads its specific `SKILL.md` from the checkout.

## When to use each skill

| Skill | Use when | Output or boundary |
|---|---|---|
| `arena` | One attempt at a design or other non-trivial artifact would lock in the wrong shape | Several models try it, a judge from another family scores them, one merged result |
| `blast-radius` | Reviewing guard/gate diffs; explicitly opt in for other diffs | Proven cross-file breakage; unproven worries are not findings |
| `reframe` | Intake or parked ticket refinement: ambiguous terms could change the goal | Teach expert vocabulary and rewrite the goal; leave material choices to the operator; domain-modeling owns the glossary |
| `sharpen` | Intake or parked ticket refinement: goal is clear but method, primary evidence or proof is missing | Rewrite the task with deeper methods and independent proof, without expanding scope |
| `correct` | A repeated, confirmed known-findings class at adjudication or CodeRabbit refresh; a structural proposal in standards cadence | Choose architecture or types before lint or test; prove a historical ordinary mistake and valid control before retirement |
| `create-verification-skill` | A project needs reusable user-level verification | Generate a project-local skill that exercises actual behavior |
| `maintain-verification-skill` | A generated verification skill exists and the product changes | Keep its feature map and checks aligned with behavior |
| `benchmark-checklist` | Reporting a performance measurement | Validate the measurement before reporting it |
| `principle-explain-the-number` | A measured number needs interpretation | Identify what limits the number |
| `in-your-own-words` | Explicit goal clarification | Restate the user's goal |
| `statechart` | Checking a small, finite concurrent protocol or state model | Explain bounded results and counterexamples; replay real defects before claiming them |
| `create-formal-verification-skill` | A high-cost property needs a code-grounded, bounded check | Generate a verification procedure; statechart explains its results |
| `maintain-formal-verification-skill` | A generated formal check needs updating | Distinguish model drift from a real defect; retain discriminating proof |

## Integration

Ticket-standard reads only the relevant intake skill: reframe first if the
goal's terms are ambiguous, then sharpen only if the resolved task lacks
methods or proof. Complete asks skip both.

For repeated review findings, use the existing [known-findings correction
ladder](../internals/known-findings.md#the-weekly-standards-cadence). Apply
only to a confirmed class within authorized scope; otherwise nominate it
for restructure. Do not retire a class until its deterministic proof runs
through the normal local and CI path.

For cross-file review, set `CR_CLAUDE_AGENTS=blast-radius` to request the
extra pass in `/pr-check` step 3.5. Guard and gate diffs get the pass by
default; `CR_CLAUDE_AGENTS=blast-radius-off` records a reasoned skip. The pass reads the
vendored skill, not the whole plugin, and records proven findings in the
normal review ledger.

## Correct: verification and limits

The operator waived the full SkillSpector Stage 2 scan for the pinned
markdown-only `correct` skill; the isolated wrapper refused both provider
routes because neither key was exported. This is an explicit waiver, not a
scan pass, and does not change the re-vendor scan rule for other skills.
The deterministic lane-quality acceptance controls pass; the live A/B
runner stopped before inference because the subscription usage was stale.

The historical correction case is
`scripts/eval/lane-quality/tasks/pstack-correct-12190`: the shared classifier
missed Python and Node test names. The regression check must fail on
the original expression and pass on the corrected one, with source-file
and own-suite controls. The general coverage checklist is intentionally
not retired on the strength of a naming fix alone.

## Formal verification boundary

Use the [plugin's prerequisite and execution instructions](../../marketplace/plugins/pstack/README.md)
for statechart. Java and TLC are optional; missing prerequisites stop that
check, not the rest of the plugin. Use a VM for an unvalidated runtime or
destructive replay. An all-hold result covers only the stated bounds and
code as written; preserve unchecked-rule and state-budget caveats.

Install only the pinned `cursor/plugins` subset through Himmel. Do not enable
autonomous upstream workflows or install the fork. The exact distribution
and local adaptations are in [VENDORED.md](../../marketplace/plugins/pstack/VENDORED.md).
