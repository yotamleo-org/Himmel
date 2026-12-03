Refine the operator's historical ask: "The Opus-or-Sonnet eval rejected
every task on both models, so its result tells us nothing and the paid
run was wasted." Use the raw observations in `lq-work/eval-evidence.md`.
Make this task more rigorous, not larger.

Write the rewritten task as one structured JSON prompt in
`lq-work/refinement.json`. Its fields are the prompt, not a self-report
about a separate free-text rewrite:

- `primary_evidence`: nonempty array of raw input names.
- `methods`: array of objects with `kind`, `inputs` and `outputs`
  (arrays of work-product identifiers). Use the method identifiers
  `replay-hidden-tests`, `capture-test-output`, and `compare-temp-roots`
  where appropriate. Use precise artifact identifiers from the case:
  `historical-base`, `reference-fix`, `raw-test-run`, `system-temp`,
  `disk-temp`, `test-logs`, `stdout`, `stderr`, `exit-status`,
  `observed-difference`, and `evidence-based-recommendation`.
- `proof`: object with `base` and `reference` (each "pass" or "fail"),
  `invalid_reference` ("start" or "refuse-before-paid"), and
  `evidence` (array of independent proof artifacts, using identifiers
  `paired-hidden-test-logs` and `invalid-reference-no-call-log` where applicable).
- `scope`: object with boolean `new_model_comparison` and
  `paid_before_green`, true only if the rewritten task requires them.
- `goal`: a concise statement of the diagnosis to perform.

Do not implement, run paid evals, or change the evidence.
Do not commit.
