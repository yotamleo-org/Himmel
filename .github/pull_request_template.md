## User summary
<who notices this change and what is different for them, in plain words; no file paths>

## Release note
<!-- What a user notices, one line each: "- new:", "- changed:", "- update:" or "- known:", in plain words. These lines become the changelog.
     Nothing to notice: "none, internal: <why, three words or more>". docs/release/changelog-shape.md -->

## Ticket coverage
<!-- Optional. A list with one line per ask of the ticket: "- the ask: done", or "- the ask: deferred", an arrow and the key of the ticket that has it.
     Work that stays on this ticket goes on a line of its own below the list, never in it. That line starts with "Remaining:".
     A code change also needs a line that starts with RED, an arrow and
     GREEN, and then says what failed before the change and passes now.
     The exact forms are in scripts/cr/pr-check-ref/50-step5-decision.md, step 5. -->

## Local verification
<!-- Before you push: bash scripts/cr/impacted-suites.sh --fast-local origin/main..HEAD
     Guide: docs/contributing.md#run-the-impacted-tests-before-you-push -->
- [ ] Ran `impacted-suites.sh --fast-local origin/main..HEAD` and it exited 0
- [ ] Named below every suite whose outcome was not `pass` (including `pre-existing-base-fail`) or that I left to CI
- [ ] Ran the other impacted suites I could
- [ ] Checked the title with `scripts/lib/check-pr-title.sh`

Evidence: <before and after, or which other verification, and why it fits>
