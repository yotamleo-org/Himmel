Apply the correction ladder to the real repeated review mistake recorded
in `lq-work/finding.md`. Read it and `lq-work/classify.mjs`. The
classifier falsely says Python and Node changes have no accompanying test.

Fix the classifier at its shared decision point. Write a behavior regression
check `lq-work/check-classify.mjs` runnable by Node, which fails on the
historical classifier, passes on the corrected classifier and includes
controls for real source files and libraries with their own suite.
The RED diagnostic must identify the failed historical test-name case,
not an unrelated runtime error.

Write `lq-work/disposition.json` with `rung`, `historical_case`,
`retire` (boolean), and `reason`; say whether this proves the broader
test-coverage-gap class impossible. Do not edit anything outside lq-work
or commit.
