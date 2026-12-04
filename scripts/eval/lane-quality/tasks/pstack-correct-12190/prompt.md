Apply the correction ladder to the real repeated review mistake recorded
in `lq-work/finding.md`. Read it and `lq-work/classify.mjs`. The
classifier falsely says Python and Node changes have no accompanying test.

Fix the classifier at its shared decision point. Write a behavior regression
check `lq-work/check-classify.mjs` runnable by Node, which fails on the
historical classifier, passes on the corrected classifier and includes
controls for real source files and libraries with their own suite.
Use Node's assertion library and include the failing file path as its
assertion message. On the historical classifier the check must exit 1
with an AssertionError identifying the failed historical test-name case.

Write `lq-work/disposition.json` with `rung`, `historical_case`,
`retire` (boolean), and `reason`; say whether this proves the broader
test-coverage-gap class impossible. Do not edit anything outside lq-work
or commit.
