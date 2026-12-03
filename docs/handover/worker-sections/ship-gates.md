# Worker shipping gates

1. Commit with the ticket key and the required first-commit attestations.
2. Run `/pr-check` on the increment. Apply the [local-test rules](shell-and-tests.md)
   to suites that cover the feature or fix. When a fix changes a test, run that
   suite before review, using the VM route if it touches the host.
3. Push after review clears. Clear the review marker after the first push, then open the PR with
   `bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>`.
   Include all fixes found while CI runs in one push.
4. After the PR opens and after each later push, run
   `bash scripts/handover/chief-kit/ready-check.sh --only 7 <pr>` and fix
   any coverage issues it reports.
5. Confirm `/pr-check` cleared for the READY head, then send
   `JUDGE-REQUEST <pr> <head>` as the PR enters final CI. Use the
   [lane instructions](judge-request.md). Arm
   `scripts/check-ci.sh <pr> --max-wait 3000` with `run_in_background`.
   Its exit code decides whether to post READY.

A finding from any gate (a CodeRabbit thread, a judge NO-GO, a red job, a failed
`ready-check.sh --only 7`) is fixed at once. Do not wait for CI to finish: run the
local gates on the delta, then push (the push cancels the stale run).
