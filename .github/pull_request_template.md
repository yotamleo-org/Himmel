## User summary
<who notices this change and what is different for them, in plain words; no file paths>

## Local verification
<!-- Before you push: bash scripts/cr/impacted-suites.sh --fast-local origin/main..HEAD
     Guide: docs/contributing.md#run-the-impacted-tests-before-you-push -->
- [ ] Ran `impacted-suites.sh --fast-local origin/main..HEAD` and it exited 0
- [ ] Named below every suite whose outcome was not `pass` (including `pre-existing-base-fail`) or that I left to CI
- [ ] Ran the other impacted suites I could
- [ ] Checked the title with `scripts/lib/check-pr-title.sh`
