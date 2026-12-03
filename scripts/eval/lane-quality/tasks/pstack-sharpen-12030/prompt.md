Refine the operator's historical ask: "The Opus-or-Sonnet eval rejected
every task on both models, so its result tells us nothing and the paid
run was wasted." Use the raw observations in `lq-work/eval-evidence.md`.
Make this task more rigorous, not larger.

Write one JSON object to `lq-work/refinement.json` with:

- `primary_evidence`: nonempty array of raw input names.
- `methods`: array of objects with `kind` (a short method identifier)
  and `detail` (concrete investigation method). Use identifiers
  `replay-hidden-tests`, `capture-test-output`, and
  `compare-temp-roots` where appropriate.
- `proof`: object with `base` and `reference` (each "pass" or "fail"),
  `invalid_reference` ("start" or "refuse-before-paid"), and
  `evidence` (array of independent proof artifacts).
- `scope`: object with boolean `new_model_comparison` and
  `paid_before_green`, true only if the rewritten task requires them.
- `prompt`: the rewritten task.

Do not implement, run paid evals, or change the evidence.
Do not commit.
