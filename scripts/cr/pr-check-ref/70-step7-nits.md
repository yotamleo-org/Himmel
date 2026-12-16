# /pr-check reference: step 7: check text findings are dispositioned

7. **Check that every low-severity text finding is in the ledger with a final verdict.** Runs whenever the review surfaces such findings, independently of steps 5/6. Nothing is filed: no ticket, issue, comment or PR-body list, in any tracker mode (a count line such as `0 crit, 0 imp, 3 sug dropped` in the PR body is fine). To track a nit, file a plain ticket someone will work and link it from the PR ticket with `jira link <PR ticket> <plain ticket>`.
   - Read: lines tagged `NIT`, `LOW`, `SUGGESTION`, `IMPROVEMENT`, or `DEFERRED` (typically in a `## Suggestions (N found)` section per the `/pr-review-toolkit:review-pr` template) — and the critic panel's own shape, `## Suggestions (N found)` + `- [<slug>-N]: text [path:line]` (`scripts/cr/critic-panel.sh`, the DEFAULT path in step 3.0). Critical and Important findings block through steps 5/6, and MEDIUM is surfaced to the operator.
   - The block `Withheld suggestions (advisory, after clear):` that `clear-review-marker.sh` prints after a clear has the panel's `## Suggestions (N found)` shape: import it (step 4.5) and record a verdict per finding before this check.
   - Skip this step if there is no open PR yet. Re-run `/pr-check` after `gh pr create`.
   - **This fence has none of step 3's output in scope** — each `pr-check.md` fence runs independently, and step 3's findings arrived on a script's stdout, not in a variable any later fence can read (see the step-4.6/4.7 note on this same rule). Write EVERYTHING you (Claude) saw printed at step 3.0/2.5 (the critic panel's findings block) and, when it ran, the `/pr-review-toolkit:review-pr` markdown — into ONE temp file, so the script reads it via `--input <path>` (piping multi-line review markdown through `printf` would mangle backticks and special chars). Two fences: write the temp file and print its path, then hand that path to the check.
     ```bash
     pr_num=""
     # --head takes step 0's printed `branch=` LITERAL, SINGLE-QUOTED.
     if pr_status=$(gh pr list --state open --head '<branch>' --json number --jq '.[0].number' 2>&1); then
         pr_num="$pr_status"   # empty when no PR yet
     else
         echo "WARN /pr-check: gh pr list failed: $pr_status" >&2
     fi

     if [ -n "$pr_num" ]; then
         review_tmpfile=$(mktemp -t cr-review.XXXXXX.md)
         echo "$review_tmpfile"
     fi
     ```
     Then, with the Write tool, write what you saw printed at step 3.0/2.5 into the path that fence printed — the critic panel's findings block, verbatim from `panel-first-pass.sh`'s (or `docs-audit-panel.sh`'s) stdout, plus the `/pr-review-toolkit:review-pr` markdown when that opt-in lane also ran this session. No heredoc: `guard-pr-check-literal.sh` denies one, and the script reads the file by path.
     Then check, substituting the PR number and the temp-file path this printed
     as LITERALS (a runtime value in a dash-flag operand is
     refused by the worktree-isolation guard, and no variable survives the
     fence boundary anyway):
     ```bash
     bash "<himmel_dir>/scripts/cr/file-deferred-issues.sh" --pr <pr-num> --input '<review-tmpfile>' --dry-run
     ```
   - **Exit 4 is BLOCKING.** Each unmatched finding is named by `file:line` and import id, never its text. Import it (step 4.5 `--import`) if it has no row, record a verdict (`fixed`, `disproved` or `deferred`) with `ledger-append.sh amend` or `review-round.sh defer`, then rerun `file-deferred-issues.sh` without `--dry-run` (both only read); delete the temp file once it exits 0. `agreed`, `conflict`, `unaddressed` and empty are not final. Exit codes: `scripts/cr/file-deferred-issues.sh` header.

Notes:
- The PreToolUse hook (`scripts/hooks/check-cr-marker-on-pr-create.sh`) blocks `gh pr create` whenever the marker exists, regardless of SHA match — stale or fresh, you have to clear it.
- Bypass for emergencies: `SKIP_CR=1 git push` skips the marker write at push time, and a missing marker means `gh pr create` is allowed. Document any bypass in the PR body.
- **Not a bypass — the Claude-only floor.** When external critics (codex/glm) are genuinely ABSENT, `/pr-check` still REVIEWS the diff itself (step 3.5 backstop) and clears the marker on that evidence — a recorded `avail --model claude --status ok` at this HEAD plus zero blocking findings. This is distinct from `SKIP_CR`: the floor is a review that *happened*; `SKIP_CR` is *no review at all*, so it is documented in the PR body while the floor needs no note. A lane that was CONFIGURED but failed/timed-out/rate-limited is NOT "absent" — it records `avail … unavailable` (never `ok`), and if it is the only evidence at this HEAD the chokepoint refuses (exit 14, fail-closed). Airtight-ness is covered by the Claude-only-floor cases in `scripts/cr/test-clear-cr-marker.sh`.
- COUPLING: this command parses the exact heading 'Critical Issues (N found)' / 'Important Issues (N found)' from TWO producers — `/pr-review-toolkit:review-pr` output (opt-in path) AND `scripts/cr/critic-panel.sh` — and recognises the low severities listed above. If either producer changes the format, update this command, the other producer, and `scripts/cr/file-deferred-issues.sh` in lockstep. Note: `file-deferred-issues.sh` reads the `file:LINE: SEVERITY:` line shape and the panel's `## <section> (N found)` + `- [<slug>-N]: text [path:line]` shape — `Suggestions` findings are checked against the ledger, and `Important Issues` / `Critical Issues` are not read here (they block the PR via steps 5/6).
