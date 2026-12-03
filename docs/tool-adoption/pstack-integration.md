# pstack integration map

The ten vendored pstack skills (`marketplace/plugins/pstack`, pinned
`0b46ec39` (0.15.46), [`VENDORED.md`](../../marketplace/plugins/pstack/VENDORED.md)) are
installed for interactive sessions only (route and per-skill adopt decisions: the
pstack integration audit and its follow-ups). This page maps each one onto the himmel
flow it should strengthen, names the overlap, and records which one gets the
measured POC. Verdicts live in [`registry.md`](registry.md) once the POC has run.

## Mapping table

| Skill | Target flow | Value hypothesis | Overlap | POC? |
|---|---|---|---|---|
| `blast-radius` | `/pr-check` step 3.5 (reviewer stage); default for guard and gate diffs, opt-in elsewhere | Surfaces breakage outside the diff by running real code; the CR panel reads the diff, so cross-file breakage is its blind spot | CR panel and `pr-review-toolkit` `code-reviewer` (diff-scoped); `impacted-suites.sh` finds suites by text reference, not by behaviour | **Yes** |
| `correct` | Review-fix round; repeated-mistake classes become gates | Turns a class of repeated review findings into a lint or test instead of prose | CR learnings refresh (`cr-learnings-refresh`), the "second drift escalates to a hook" rule in `CLAUDE.md` | No: process skill, no single flow to wire |
| `reframe` | Intake or parked ticket refinement, only when vague terms could change the goal | Expert terminology grounded in original evidence; rewritten goal | Domain-modeling owns canonical project terms and glossary edits; reframe teaches terms without modifying them | Selective route in ticket-standard; effect eval owed |
| `sharpen` | Intake or parked ticket refinement; only when methods, primary evidence or independent proof are missing | Deeper task, same outcome and scope | Writing-skills authors reusable skills; ticket-standard checks draft shape, not strength of evidence | Selective route in ticket-standard; effect eval owed |
| `create-verification-skill` | RED-first worker contract; `docs/internals/testing.md` | A project-local skill that drives the harness like a user gives workers a scripted way to prove behaviour | `scripts/ci/run-shell-tests.sh`, `quiet-run` | No: needs a target app; himmel has no single target app |
| `maintain-verification-skill` | Periodic upkeep of the above | Keeps the feature map honest | Only meaningful once `create-verification-skill` has a target | No: depends on the row above |
| `benchmark-checklist` | Eval scorecards, cost reports, worker-digest | Stops an unvetted number reaching a report | Rubric measurement protocol (`rubric.md` §4), `docs/tool-adoption/telemetry.md` | No: candidate for a later wiring into the A/B scorecard |
| `principle-explain-the-number` | Same as `benchmark-checklist` (its shorter principle form) | Names the limiter before a number is trusted | `benchmark-checklist` (it points to it for perf numbers) | No: fold with `benchmark-checklist` |
| `in-your-own-words` | `brainstorming` and `minerva` grill stages | Forces a restatement of the goal | `lean-skills:brainstorming`, `grilling` already open with goal restatement; one line of text, no leverage | No |
| `statechart` | Explicit TLA+ checks of concurrent protocols (a VM for an unvalidated runtime or destructive replay) | Shortest counterexamples in readable statecharts; ADAPT after the operator accepted readability | Evidence for the judge, never a substitute for tests, replay or GO | Completed: 8 VM runs; the late-release queue-lock bug's path 2/2 RED, 0/2 GREEN, no false bugs; median USD 0.98× Python, wall 0.59×; one target only |
| `create-formal-verification-skill` | Generate a code-grounded, bounded check for a high-cost property | ADOPT narrow after E12 found a real queue-lock defect | Generates the verification procedure; statechart explains its TLC results | E12: 1 defect, 9,368 states; broader target value remains unmeasured |
| `maintain-formal-verification-skill` | Keep generated checks aligned with changing code | Distinguish verification drift from real bugs | Useful only after a verification skill exists | KEEP OPT-IN; independent effect unmeasured |

## Historical evaluation and adoption evidence

The operator waived the full SkillSpector Stage 2 scan for these pinned
markdown-only skills; the isolated wrapper refused both provider routes
because neither key was exported. This is an explicit waiver, not a scan
pass, and does not change the re-vendor scan rule for other skills.
The deterministic lane-quality acceptance controls pass; the live A/B
runner stopped before inference because the subscription bank was stale.

The historical intake case for reframe is
`scripts/eval/lane-quality/tasks/pstack-reframe-10944`: an operator's original
description of tickets being left to dry became a precise write-scope and
dispatchability problem. Compare the normal lane-quality task with a steering
variant that applies the skill before planning; judge whether the precise terms
and goal preserve the ask, alongside hidden acceptance results.

The historical depth case for sharpen is
`scripts/eval/lane-quality/tasks/pstack-sharpen-12030`: a blanket eval
failure requires primary logs, actual base/reference controls and a
pre-inference acceptance check, not a larger model comparison.
Compare normal and skill-steered runs.

## Formal verification boundary

All twelve remain `disable-model-invocation: true`, off in worker/lane/chief
profiles. No whole-plugin install or autonomous behavior is adopted. The fork
choice is unchanged: vendor the pinned `cursor/plugins` subset in himmel,
never install `michael-denyer/pstack-claude`.

Statechart's runtime, references, tests and fixtures are included in full;
[`VENDORED.md`](../../marketplace/plugins/pstack/VENDORED.md) records adaptations.
Java and tla2tools are optional prerequisites for statechart;
`scripts/machine-setup/setup-statechart.sh --install` provisions them. Use a VM
for an unvalidated runtime or destructive replay. Missing prerequisites stop
the check, not the rest of the plugin.
Use absolute `JAVA` and `TLA2TOOLS` paths and verify the jar hash in the plugin
README. The entry point is
`marketplace/plugins/pstack/skills/statechart/scripts/statechart`.
The Claude Code harness mapping is vendored as a reference, not as a HOME-write
or model-selection workflow.

The accepted pilot covers one target. Every defect still needs a real-code
replay; an all-hold result counts only for the bounded model of the code as
written. Keep the upstream report's unchecked-rule and state-budget caveats.
Rendering uses the docs site's Pele 1.13.0, without a separate Pele install.

## Related take-parts tickets (not duplicated here)

Four pstack skills outside the ten are being taken in part, nothing installed;
their scope stays in their own tickets (search Jira for `pstack` with the skill
name, or with `principles digest`): `interrogate` verdict
buckets into adversarial-verify, `reflect` routing step into the
wrap flow, the six-principle digest, and `arena` base
selection and graft rule. The unvendored `poteto-mode` and the fork's
SessionStart hook stay out: they grant autonomy the chief, RETASK and GO rails
own (the integration audit, A1).

No overlap with `unslop`, `no-comments` or `comment-sicko`: those edit prose and
comments, while these skills review behaviour, vet numbers or generate
verification skills. `correct` is the nearest neighbour to `no-comments` (both
remove a repeated mistake class) but acts on process, not on text.

## Why `blast-radius` is the POC

It is the only skill with a flow that already has a defined slot, a measurable
outcome (does it flag a defect the panel missed?) and a cheap opt-in switch. The
others are process skills with no gate to wire into, or need a target that does
not exist yet.

## The wiring

`/pr-check` step 3.5 gains one opt-in bullet: with `CR_CLAUDE_AGENTS=blast-radius`
(the one variable the existing resolver and allow rule already cover) the
orchestrating session applies the `blast-radius` procedure to the diff after
adjudicating the panel, and records any proven breakage as a normal `[claude-N]`
finding. That value runs no agent matrix. Guard and gate diffs get the pass by
default, and gate 4f of `clear-review-marker.sh` requires its ledger row;
`CR_CLAUDE_AGENTS=blast-radius-off` records a skip instead. Nothing
in `scripts/lanes/plugin-profiles.json` changes; the procedure is read from the
vendored skill file, so it works in a worker that has pstack disabled.

## A/B result (2026-10-16)

Method: for each merged guard PR that a later fix PR repaired, a fresh sonnet
agent applied `blast-radius` to the ORIGIN commit blind (no later commit, PR text
or issue), running extracted copies of the files at that commit. Success means
the later-fixed defect was surfaced. Sample: 3 pairs, 218k tokens total (about
0.7 USD at sonnet rates), under the 2 USD cap.

| Origin | Later defect (fix PR) | Surfaced? | Tokens | Wall | Other proven findings |
|---|---|---|---|---|---|
| 420e7acfd (#2506) empty-expansion guards | A default word holding the protected command, `${V:-git} stash drop`, passed (#2614) | n: only empty defaults were probed | 67k | 75 s | `git "$@" stash` allowed (rc=0); over-denies on `${X:-$(date)}` in messages |
| a1377cb54 (#2544) shell-trace deny | Tracing word denied in data positions such as commit messages (#2658) | y (class): `git commit -m "fix xtrace handling"` and `grep xtrace file` proven denied | 72k | 101 s | Brace-subsequence false denies; bypasses via variable-built flag, versioned shell names, stdin |
| 419260add (#2527) pipe-to-shell re-read | The hook's own file name counted as a gate mention, over-denying readers (#2660) | n | 79k | 147 s | Heredoc body feeding a shell not scanned; wide over-denies on unresolvable `env -S` writers |

Reading: 1 of 3 later defects caught, but every run proved real defects the
shipped suites did not cover (bypasses and over-denies alike) at about 70-80k
tokens and 1-2.5 minutes. Not measured: the CR panel's findings on the same
origin diffs, so "caught beyond the panel" is unproven, and the sample is three
guard PRs by one author type. Treat the result as promising, not conclusive.
