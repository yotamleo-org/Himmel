# Worker shipping gates

1. Before committing, run `node scripts/new-file-lists.mjs` on your staged files and bring a patch for each protected list it names.
   Commit with the ticket key and the required first-commit attestations.
2. First use the change for real, on a rented or separate test machine, and write the review note
   `~/himmel_tmp/review-packets/<branch>.md` (your branch name with `-` for `/`), outside your worktree,
   because the clean-up keeps a merged worktree that holds a handwritten file. No review round and no judge brief starts without it:

   ```text
   ## test runs
   - <test file> <green|red> <log sum>           (or: none, because <reason>)
   ## real use
   machine: a rented or separate test machine
   command: <what a person or the system starts>
   log: <full path of a log that contains the head>
   effect: <one sentence>
   seen: <10+ characters copied from the log that show the effect>
   (or: real use: none, because <tests-only|text-only, or both> or <after-merge TICKET-KEY>)
   ```

   A help call or a test suite is not a real use: start the feature itself. `none, because` is for a change
   that has nothing to start: `tests-only`, `text-only` (both for a change that holds text and tests), or
   `after-merge` with the ticket key under which the real use is owed, when it can only run once it is on main.
   Then run `/pr-check` on the increment. Apply the [local-test rules](shell-and-tests.md)
   to suites that cover the feature or fix. When a fix changes a test, run that
   suite before review, using the VM route if it touches the host.
3. Push after review clears. Clear the review marker after the first push, then open the PR with
   `bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>`.
   The body's first heading is `## User summary`: plain sentences on who notices the change and what is
   different for them, no file paths. `worker-pr-open.sh` and `ready-check.sh --only 7` refuse a body without it
   and print the template.
   A worker in a T3 thread adds `--notify-ready`. A delegated child needs nothing more: it wakes
   its parent through T3 completion. Any other worker also passes `--chief-thread <id>` (or sets
   `HIMMEL_CHIEF_THREAD_ID`): the command checks that a chief thread ID is configured before it
   publishes (delivery can still fail after the PR opens), refuses with rc 2 when there is none, and sends the chief the READY line after the
   PR opens.
   Include all fixes found while CI runs in one push.
   To explicitly park the worker at PR-open, add `--pr-park`. On GitHub this records
   `LIVE — PR-OPEN-PARKED pr=<number> head=<sha>` only for a verified same-repository GitHub PR, after confirming the open PR's
   head and current base before and after registering all of its non-exempt
   changed files. Parking retains broader holds rather than narrowing them. A PR
   containing only hold-exempt files cannot be parked. If parking is not confirmed,
   keep the worker active; no ordinary narrowing fallback runs. A park attempt
   with a hold doc records `LIVE — PR-OPEN-PARK-PENDING` first to supersede any
   earlier park; if this status cannot be written, the attempt stops before opening
   or updating the PR. Without a hold doc, parking cannot be confirmed.
   The marker does not release the queue lock or authorize a
   merge. When the chief authorizes stopping on the still-open PR, follow the normal
   handoff, queue-lock release and subtree checks; use `WRAPPED — PR-OPEN-PARKED
   pr=<number> head=<sha>` for that confirmed park, not a claim that the PR merged.
4. After the PR opens and after each later push, run
   `bash scripts/handover/chief-kit/ready-check.sh --only 7 <pr>` and fix
   what it reports.
5. Confirm `/pr-check` cleared for this head. As final CI starts, send
   `JUDGE-REQUEST <pr> <head>` per the [lane instructions](judge-request.md)
   if the PR changes a path in the default branch’s `scripts/ci/ci-trust-paths.txt`
   (check both names of a rename) or the lane requires a signed verdict.
   If the diff or trust list cannot be verified, request the judge.
   Run `scripts/check-ci.sh <pr> --max-wait 3000` with `run_in_background`.
   On exit 0 for the same head, with or without a judge, run
   `bash scripts/handover/chief-kit/row.sh ready <pr>` from your worktree: it records READY as a row,
   with the test runs imported for that head, and a judge brief written after that names them. On its
   exit 0 send no READY message; on exit 9, if no judge is required, post READY as a message; on exit 3
   mend or wait for what it names, then run it again. A lane whose READY is a doc bullet writes the
   bullet as well, once no judge is owed.

A finding from any gate (a CodeRabbit thread, a judge NO-GO, a red job, a failed
`ready-check.sh --only 7`) is fixed at once. Do not wait for CI to finish: run the
local gates on the delta, then push (the push cancels the stale run).
`ci-gate` and `pr-policy-gate` are shadow checks beside the required contexts: a red
one at your head is a real finding, fixed the same way, but READY still waits on the
required contexts.
