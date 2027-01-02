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

## The check before the upload

Commit your change, save the title and the text of the pull request outside the
worktree, and run this from the repository root:

```bash
bash "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" check --title-file <title> --body-file <body>
```

It names everything that is red in one go:

1. the text: the title with its ticket, the user summary, a filled `## Proof` part
   for a change of code, a `## Release note` block when a user can notice the change, and a `Co-Authored-By:` line with the model in a commit or the text;
2. the form of the commit messages;
3. the tests: a new unit test or a weaker test needs its line with the reason in a commit message (`scripts/ci/README.md`);
4. the secret scan and the scan for private text, over the files, the messages, the title
   and the text;
5. a missing before and after, when GitHub's own check will ask for one. Attach it, name the folder of `before-after run`
   with `--recording <folder>`, or write the line `Before/after: not needed, because <reason>`;
6. the light lints of the changed lines (`scripts/ci/lint-changed.sh`), on the change joined with the newest main. A missing tool is red too, and named.

Before the reviews, run `bash scripts/ci/before-reviews.sh --title-file <title> --body-file <body>`. It writes the generated pages again
in a commit of its own and then runs only these six (`pr-check-prepublish.sh small`): no rented machine, and no permission to upload.

These run on your computer and take seconds; when `PREPUBLISH_LINT_AT` names a machine of your own, the light lints run there
(`pr-check-lint-away.sh`), and here when it gives no answer. Only when they are green ShellCheck follows, in the
version GitHub is pinned to, over the changed files and the ones that load them:

- on one rented InstaBox machine that all checks share, when `PREPUBLISH_LEFT_OUT` allows rented machines, `vm.places` names
  InstaBox and the change may go to one: the first check starts it, each use moves its end to twelve minutes later, and eight run there at once.
  A guard or trust file that is not on GitHub yet never goes there;
- else on the first other machine in `~/.himmel/machines.json` that is enabled, has an `sshAlias` and the capability
  `shell`, two at once and only the files the change touches; the files that load them are read on GitHub. `scripts/cr/shellcheck-away.sh` copies the committed shell files to either one and removes them afterwards.
  One ShellCheck reads one file, because one file can need 5 GB. On a Mac with less than 8 GB free only one runs at a time; one that waits says so.
  A file that was clean is not read again while it, every file it loads and the version of ShellCheck are the same; both machines keep that for two weeks;
- when there is neither, on your computer, one ShellCheck at a time;
- when neither gives an answer, on the rented machine, with the tests.

Without an answer of ShellCheck there is no upload, and the check says what it waits for.

Then it asks for a rented machine for the tests of the touched piece.
`scripts/ci/pick-tests.sh` chooses them. Tests that the change touches start first, then the shortest, so the end of the time leaves out as few as possible.
When they do not run there, the reason decides, and the last line names it:

- GitHub runs them, and the upload passes: a suite that takes longer than 60 seconds and is not
  itself changed, a change no rented machine may take, no start or no money left, or no rented
  machine in the settings. With no start or no money left, say so in the pull request in one line,
  and ask reader and judge when the tests on GitHub are green.
- Every machine is busy: the check waits and asks again every minute.
- Everything else is refused with what clears it: changed or loose files in the copy of Himmel in
  use, a copy on an unpublished commit, a run that broke off.

The last line says `GREEN` when every chosen test ran and passed, and `UPLOAD
ALLOWED, TESTS NOT RUN` or `SOME TESTS NOT RUN` when GitHub has to run them.
A rented machine may take a change of guard or trust files only after the push. Then the last line
says `UPLOAD ALLOWED FOR THE BRANCH ALONE`: push the branch, open no pull request (a branch alone
starts no checks), and run the check again. Until then the pull request cannot be opened.

A green check writes a record for this exact commit. The push hook asks for it, and
opening the pull request also needs the same title and text. After a new commit, run the
check again. Reading and judging the change are not part of it.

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

1. `ready-check.sh` notes that no reading is recorded for the head yet (note 4).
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
