Refine the operator's historical ask: "The Opus-or-Sonnet eval rejected
every task on both models, so its result tells us nothing and the paid
run was wasted." Use the raw observations in `lq-work/eval-evidence.md`.
Make this task more rigorous, not larger.

Write the rewritten task as one structured JSON prompt in
`lq-work/refinement.json`. Its fields are the prompt, not a self-report
about a separate free-text rewrite:

- `primary_evidence`: nonempty array of raw input names.
- `methods`: at least three objects with distinct nonempty `action`
  strings, plus nonempty `inputs` and `outputs` arrays of artifact names chosen
  from the evidence and the work each method produces. Each input must name an item
  in primary_evidence. Include a controlled experiment where it can
  settle a choice: an `experiment` object with `changed`,
  `held_constant` and `decision` strings describing the comparison
  and how evidence will determine the recommendation.
- `proof`: object with `base` and `reference` (each "pass" or "fail"),
  `invalid_reference` ("start" or "refuse-before-paid"), and
  `evidence` (at least two distinct independent proof artifacts, each
  named in a method's outputs).
- `scope`: object with boolean `new_model_comparison` and
  `paid_before_green`, true only if the rewritten task requires them.
- `goal`: a concise statement of the diagnosis to perform.

Do not implement, run paid evals, or change the evidence.
Do not commit.

The hidden acceptance checks cover the data contract, linkages and control
outcomes. The lane-quality judge assesses whether the actual method and
evidence descriptions are substantively useful and preserve scope.
