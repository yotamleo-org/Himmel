# scripts/cr

Review-gate scripts (review rounds, verdict ledger, CR marker).

## Two-call code review

`pr-check-collect.sh` and `pr-check-finish.sh` run the plumbing of `/pr-check` in
two anchored calls, with your judgment between them:

```bash
bash "$HIMMEL_REPO/scripts/cr/pr-check-collect.sh"
bash "$HIMMEL_REPO/scripts/cr/pr-check-finish.sh" --head <sha> --verdicts <file> --suites <file>
```

Collect prints one packet: the run context, the critic panel's first pass, the
impacted suites and the thread snapshot. Write your verdicts and suite answers to
files, then finish records them and clears the review marker only when nothing
blocks (`--defer` closes a Suggestions-only round, `--defer-to <TICKET>` defers to a
ticket). Both reject a dirty tree and require a pushed head unless you pass
`--prepublish`. They run their helpers from the
`himmel_dir` the `HIMMEL_REPO` anchor's context script chose, the same rule as the runbook.
The suite list is the exception: it comes from `HIMMEL_REPO` when the branch changes
neither `impacted-suites.sh` nor `review-default-base.sh` and the checkout's two files
equal those at `origin/<base>` as last fetched (`suite-list-dir.sh`). Updating a checkout
that is behind saves a second run.
When finish takes the list from `himmel_dir` instead, the fast tests run once per
copy, so finish the review first and run `check` after it: two runs instead of three.

## Review before pushing

Once the remote default branch contains `pr-check-prepublish.sh`, each full review
needs a certificate for the branch and commit. Commit your changes and save the
proposed title and body outside the worktree. Run the following from the repository root.

```bash
bash "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" check --title-file <title> --body-file <body>
```

For a stacked PR add `--base <branch>`, the branch it will merge into. A core change
with no signed spec fails the `core` step before any suite runs, unless `release
core-check` answers that the ticket carries a bypass.

The gates that read only files on your computer run first and report together,
before any test machine is asked: the core spec, the text and its release note,
the consent for a protected path, the range checks, the review and, with
`--tests github`, the secret scan and the ruled-skip lines. The release note is
read by the rule GitHub's policy gate runs, also for a pull request opened before
that rule. Run them alone before you wait for an upload turn:

```bash
bash "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" check --title-file <title> --body-file <body> --tests github --files-only
```

Give it the same `--tests` as the upload check: without `--tests github` it skips
the gates of that way, and where no test may start on this computer it does not start.
It takes the other options of `check` except `--trial`, still fetches from
origin, writes no certificate and proves nothing to the push hook. When the run needs Boat it
also reads the pool. With Boat as the only place, a plan at its hour stop or a
used-up day with no idle sandbox ends it with exit 75: take no upload turn yet.
A `NOTE conflict` line names the files that no longer join the default branch. A
suite GitHub leaves out that no test machine could answer fails it too.

Fix any failures. If evidence is required, the check runs the driver through
`scripts/evidence/verify.py`. A driver the PR adds or edits carries
`# verify: <class>` and `# mutate: <path>::<text>` (or `<path>:<line>`) header lines, naming a changed
line whose removal breaks the claim; `--mutate` is retired and exits 2. When
review is due, collect the findings on the local commit.

```bash
bash "$HIMMEL_REPO/scripts/cr/pr-check-collect.sh" --prepublish
```

A change to the files `scripts/adopt.sh` installs with also gets a line
`NOTE install-recipe: …`, which says whether a real install was tried with the
install files of this head. It never blocks. Try one on
a Boat sandbox with `bash scripts/vm/try-install.sh --billed`
(`docs/setup/vms.md`). The updater, the uninstaller and the wizard are not covered.

Adjudicate the findings, write the verdict and suite files, and finish the review.

```bash
bash "$HIMMEL_REPO/scripts/cr/pr-check-finish.sh" --prepublish --head <sha> --verdicts <file> --suites <file>
```

Repeat `check` until it passes, then push and open the PR. A later commit needs
a fresh check. The first run covers impacted suites and suites in each touched
directory except the root and `scripts/`. Later runs reuse unaffected passes.
Test-only edits of up to 40 lines can reduce the critic count if no file is
deleted and the total line count does not shrink. They still require
a response and the same checks. The push hook verifies the certificate and
repeats the range and review gates locally.

## Live review-gate e2e

`scripts/cr/live-gate-e2e.sh` drives one canned PR through the gate against a
REAL throwaway private repo, because the shell suites only ever see a stubbed
`gh`. It runs on demand and refuses under `CI` / `GITHUB_ACTIONS`; it is not in
any workflow.

```bash
HIMMEL_REPO=<primary checkout> bash scripts/cr/live-gate-e2e.sh [--repo owner/name]
```

Default repo: `yotamleo/himmel-gate-e2e` (created private when absent, reused
after). It refuses a repo named Himmel, the anchor's own origin, or a public repo.

What it asserts, in order:

1. `ready-check.sh` FAILs on check 4 (no CR ledger row yet).
2. A posted inline review finding plus a ledger row: FAILs on check 3 (open thread).
3. After the thread is resolved and the repo's own status context settles:
   `ready-check.sh` PASSes.
4. `merge-on-green.sh --dry-run` as a chief worker (`HIMMEL_CONSOLE_LEG=1`) refuses
   (rc 17 or 18) and the PR stays OPEN.

Each run closes its canned PR and any leftover `test/e2e-*` PRs. The repo is
kept; delete it with `gh repo delete yotamleo/himmel-gate-e2e --yes`.

Notes:

- **cwd binding.** `merge-on-green.sh` and `ready-check.sh` resolve the repo from
  the current directory (`gh repo view`). The runner clones the throwaway repo to
  `<worktree>/.himmel-scratch/gate-e2e` and runs from there; a clone outside the
  project dir resets the shell cwd, and one on `main` trips the edit-on-main guards.
- **No operator alerts.** `merge-on-green.sh` is only ever run with `--dry-run`,
  no auto-merge or merge-watch is armed, and `MERGE_BLOCK_ALERT_CMD` points at a
  recorder so the MERGE-BLOCKED Telegram DM is intercepted, never sent.
- **Snapshot cache.** `ready-check.sh` reads a head-keyed 60 s PR snapshot; the
  runner gives each call a fresh `GH_PR_SNAPSHOT_CACHE_DIR` so a thread resolve
  is visible on the next read.
- **Known ceiling.** On a free-plan private repo both required-check reads return
  HTTP 403, so `check-ci.sh` fails closed and the merge refuses at exit 18 before
  the GO gate; the merge-with-GO worker is not reachable.

`scripts/cr/test-live-gate-e2e.sh` holds the offline rows (the refusals only).
