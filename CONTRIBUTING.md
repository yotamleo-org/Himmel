# Contributing

The full guide is [`docs/contributing.md`](docs/contributing.md). Read it before your first pull request.

## Before you push

1. Commit, then run the impacted fast tests:
   `bash scripts/cr/impacted-suites.sh --fast-local origin/main..HEAD`
2. Run any other impacted suite you can, for example
   `bash scripts/quiet-run.sh suite -- bash scripts/<area>/test-<thing>.sh`.
   Run a JS or TS suite with `bash scripts/cr/impacted-suites.sh --run <suite-path>`.
3. Check the title with `bash scripts/lib/check-pr-title.sh "<title>"`.
4. Open the pull request with a body that starts with a `## User summary`
   of plain words for the person affected, then fill in `## Proof`: what the real thing did
   before your change and after it, or one sentence that names the check that fits.

Details, including how a baseline failure is told apart from yours, are in
[Run the impacted tests before you push](docs/contributing.md#run-the-impacted-tests-before-you-push).
