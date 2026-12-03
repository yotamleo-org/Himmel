Refine the operator's historical ask: "The Opus-or-Sonnet eval rejected
every task on both models, so its result tells us nothing and the paid
run was wasted." Use the raw observations in `lq-work/eval-evidence.md`.
Make this task more rigorous, not larger.

Write `lq-work/refinement.json` with `primary_evidence` (the raw inputs
to inspect), `methods` (concrete investigation methods), `proof`
(independent acceptance criteria), `prompt` (the rewritten task), and
`excluded` (what stays out of scope). All fields except prompt are
arrays of strings. Do not implement, run paid evals, or change the evidence.
State the base and reference acceptance outcomes as separate proof items.
Do not commit.
