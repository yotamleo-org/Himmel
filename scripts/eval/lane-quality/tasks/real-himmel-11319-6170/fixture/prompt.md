# Planning & tracking: a design leg sends READY-TO-SIGN only on bytes the signer accepts

Impact
The operator is asked for extra review rounds on designs that were reported ready to sign but then fail the signing check. Builds wait and the fleet stays underfilled.
What
A design leg runs the sign-time trace lint and the disposition-line check before its last critic round, so a ready-to-sign report means the files will sign.
Why
On 2026-11-26, HIMMEL-11269 and HIMMEL-8972 reached READY-TO-SIGN with clean, sealed closure critics. release operator spec then refused both on the trace lint:
- bare file names cited in fact ownership;
- path:line citations;
- invariants with no plan line naming their test.
HIMMEL-10604 was refused at signing because its plan-r3 findings P21-P25 have no P3-<id> disposition lines. Every fix edits sealed bytes, so each costs another operator round-critical record.
Plan
1. The design-leg brief template and the round-status next=none path run minerva-trace-lint.sh <spec> <plan> and the disposition-line check before the last critic round. A refusal is fixed inside the same writer round.
2. Rule whether a path:line citation passes fact ownership when the file exists and the line range is in bounds. If it should, fix the lint.
DoD
- A design leg cannot send READY-TO-SIGN on bytes that release operator spec refuses on lint or disposition lines; a suite row proves the refusal.
- The path:line ruling is recorded, and the lint matches it.
Proof
The next three design legs sign on their first release operator spec call.
Agent detail
Files: docs/handover/worker-brief-template.md, marketplace/plugins/himmel-ops/scripts/minerva-trace-lint.sh, scripts/telegram/chief-route.ts. Contract: this changes the signing path, so it needs a short spec and a critic first. Suites: every suite that references those files.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`

The checks it must pass include:

- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: path:line cell names the suffix
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: path:line cell names the passing form
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: path:range cell names the passing form
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: bare file name cites the repo-relative path
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: path plus a bare function name passes
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: dotted function name is refused as a path
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: --spec-only refuses a bare-name cell
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: --spec-only refuses a non-I<n> invariant line
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: --spec-only passes an I1 with no plan test line
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: --spec-only honours the second root
- `marketplace/plugins/himmel-ops/scripts/test-minerva-trace-lint.sh`: --spec-only with a missing spec is a usage error

Run the tests you touch before you finish. Report what you changed and what you checked.
