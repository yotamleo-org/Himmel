# Worker preface section — CI red, merge-forward, suite coverage

Read on demand: `worker-preface.md` names this file when a required CI job goes red or a PR claims CI coverage. Moved verbatim from the preface.

## CI red and merge-forward

- **`check-ci.sh` printing `QUOTA-PAUSE` is not a red.** GitHub refused the read and nothing was judged: report `BLOCKED` to the chief and stop; the chief resumes you at quota return.
- **A red CI job on your PR is yours to triage — and you never
  tell the chief about it, unless it is not the PR's fault.** The moment ONE
  required job fails, do not wait for the run to end and do not report the red.
  `scripts/check-ci.sh` prints each failed Actions job's log command; if it did
  not, take the job id from `gh pr checks` and pull the log yourself:
  `gh api --allow-escape-sequences repos/<o>/<r>/actions/jobs/<job-id>/logs > <scratch>`
  (`gh run view --log-failed` refuses until the whole run ends). Then decide
  BEFORE touching code whether the PR caused it, from data that already exists
  (never re-run the failing job or main's): the failed job's log, your own diff
  (does it touch or reference the failing case, or change a dependency
  manifest or lockfile?), main's latest completed run of the same job
  (`gh run list -b main -w <workflow> -L 1`, then that run's job log), and the
  same job in other open PRs' check-runs. If the PR caused it, or you cannot
  show otherwise, fix it at once; escalate only if the fix is outside your brief.
  If the evidence shows a GENERAL red (an advisory, an outage, a runner or
  registry failure, the same case failing on main or on unrelated PRs), do NOT
  fix it in your PR and do not loop on it. Send the chief one
  `MAIN-RED <job> <failing case> caused-by: #<pr>` (or `caused-by: unknown` when
  no PR in the range since the last green main run can be named) with that
  evidence, then carry on with
  whatever does not depend on it; the chief has it fixed once, and after that
  merges you merge forward per the merge-forward rule below (never rebase, never force-push). If you suspect it is general but the data
  does not settle it, report `MAIN-RED? <job> <case> inconclusive` with what you
  saw.
<!-- mem:a7a890f22a5a -->
- **Never download the whole log of a red `knockout` job.** It can be several
  gigabytes. Read the job's summary first: `gh run view --job <id>` lists its
  steps and errors. If that is not enough, take the start of the log:
  `gh run view --job <id> --log-failed | head -c 2000000`. [prose]
- **Merge-forward.** A worker never merges, or merges forward past, a red its own change introduced. Merge-forward cures ONLY a red inherited from a broken base — one already red when you were cut and green on main now. Anything you cannot prove inherited is yours to fix (the "A red CI job on your PR is yours to triage" default above). Prove it with `bash scripts/handover/merge-forward-check.sh`: its header lists every required flag, the job and failing-case files to build from each run's job list and the failed-job logs, the covering-run flags for a merge-base with no completed main run or only a cancelled one (list main's runs with `gh run list -w CI -b main`), and `--base-cases-local` for a cover that already holds the fix. Exit 0 `ALLOW` lets you, once, run the `git merge <tip sha>` its ALLOW line prints (a merge commit; never rebase, never force-push) and cite both main run ids in a Results bullet (plus the local reproduction command and log path when the ALLOW line names `--base-cases-local`; the chief reviews that log before it grants the merge-forward). Exit 1 `REFUSE` = do NOT merge forward; fix it, or report `BLOCKED` / `MAIN-RED` per the rule above. Exit 3 = nothing red. Two accepted ceilings: the script takes "next" and "latest" from you and cannot see another completed run inside the covered range or newer than the latest you pass, and a red cover proves the failure existed somewhere in that range, not at the merge-base itself (green on latest bounds it). Once per PR: a second merge-forward goes to the chief. After it, `/pr-check` and CI run again at the new head.
- **Never write "CI verifies" for a suite you have not looked up.** `bash scripts/handover/suite-coverage.sh <suite>...` reads
  `scripts/ci/run-shell-tests.sh` itself and says per suite: runs in PR CI /
  not in PR CI (tier daily; tier quarantine unless selected) / runs in PR CI (ci-quick claude-startup group) / not run in CI
  (SKIP_LIST) / superseded by its wrappers. A SKIP_LIST suite is **uncovered**,
  except a `scripts/testing/` entry, which the ci-quick claude-startup group runs
  in PR CI: name an uncovered one that way, and say what you ran by hand instead. A
  shard-run `scripts/testing/` suite is quarantined with a `quarantine` row in
  `scripts/ci/suite-tiers.tsv`, never on SKIP_LIST. Run it for every suite your
  PR claims CI covers.
- **A timing-sensitive suite gets a loaded budget, not an idle one.** A suite that times out only under fleet load is a budget
  defect: measure it alone and as concurrent runs, set the budget to the
  loaded figure x2 (the `run-shell-tests.sh` rule), and record the numbers in
  a Results bullet. Never retry it until it passes.
- **After the review-round cap, only a priority finding earns a commit.** A Critical, Important or priority-pool finding is
  fixed and run through the delta round. Anything else is deferred to a ticket
  with no commit and no round. A change that does land after the cap is cleared
  by a signed judge GO at the exact head (`review-round.sh judge-go`):
  ask the chief for it in a `FINDING`, never for a new full round.
