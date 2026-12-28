# Contributing to himmel

The workflow is built for one operator first and works with several. The repo
is engineered for one main maintainer and occasional collaborators; the
conventions below keep that working at any team size.

## Branch + PR workflow

1. **Never edit on `main`.** Two enforcement layers work in tandem:
   `scripts/hooks/block-edit-on-main.sh` (PreToolUse) blocks edits at write
   time, and `scripts/hooks/check-worktree-isolation.sh` (pre-commit) catches
   any that reach commit stage.
2. **Create a worktree per ticket / unit of work:**

   ```bash
   bash scripts/worktree.sh new feat/himmel-<N>-<slug>
   # or
   /worktree feat/himmel-<N>-<slug>   # in Claude Code
   ```

   Branch names must be `<type>/<slug>` where
   `type ∈ feat|fix|chore|docs|refactor|test`. `scripts/_new-worktree.sh`
   enforces this.

3. **Commit format:** conventional commits with a required ticket key in this repo.

   ```text
   type(scope): HIMMEL-N message

   Optional longer body...

   Platforms tested: linux
   Co-Authored-By: ...
   ```

   `scripts/hooks/check-commit-msg.sh` validates the format on `commit-msg`;
   CI rechecks every PR commit. A ticket reference is required by default;
   [how to set the pattern or opt out](setup/install.md#adapting-himmel-to-a-repo-that-is-not-himmel).

   The `Co-Authored-By: Claude` trailer is emitted by Claude Code itself, not
   by any himmel script. To turn it off, set the `attribution` key in your
   user-scope `~/.claude/settings.json` (keeps it personal and out of the repo;
   for a project-local override use the gitignored `.claude/settings.local.json`):

   ```json
   {
     "attribution": { "commit": "", "pr": "" }
   }
   ```

   `attribution` (Claude Code 2.0.62+) supersedes the deprecated
   `includeCoAuthoredBy` boolean and takes precedence over it. Either disables
   the trailer; prefer `attribution`. This does not affect the
   `Platforms tested:` / `Security reviewed:` attestation trailers, which the
   pre-push gates require independently.

4. **Push** opens a multi-agent review-owed marker. Run
   `/pr-check` (or `/pr-review-toolkit:review-pr`) in your Claude session
   before opening the PR; the marker blocks `gh pr create` until automated review is clean.

5. **Open the PR**: `gh pr create --body-file <file>` (writing the body to
   a file avoids heredoc / shell-substitution surprises).

6. **Merges are squash-only**, after CI is green and review threads are
   resolved. Repo settings forbid merge-commits. The merge gates are listed in
   [the daily loop](daily-loop.md#8-merge).

## Pre-commit / pre-push gates

All gates are wired in `.pre-commit-config.yaml`, and that file is the source
of truth. Highlights:

- **Format / lint:** trailing-whitespace, EOF, yaml, json, shellcheck, gitleaks.
- **Branch hygiene:** worktree-isolation, merged-branch check, no-push-to-main.
- **Jira plugin enforcement:** committed code referencing Atlassian MCP Jira
  tools that have a `scripts/jira/` plugin equivalent is blocked
  (`mcp-plugin-refs`).
- **CR-before-push:** the multi-agent review-owed marker described above
  (`check-cr-before-push.sh`).
- **Platforms-tested:** shell / script changes must include a
  `Platforms tested: <platforms>` line in the body of a non-merge commit on
  the branch (a PR-description line counts at no gate).
- **Fast-local record:** the pre-push gate reads the record that
  `impacted-suites.sh --fast-local` writes for your head and warns when it is
  missing, stale or failing. A code push of a certified head does not read it
  again; the merge check decides ([testing](internals/testing.md)). Run the steps under
  [Run the impacted tests before you push](#run-the-impacted-tests-before-you-push).
- **PR mergeable + no force-push:** pre-push refuses pushes when the PR is
  CONFLICTING or when a force-push targets `main`.
- **Session-start budgets:** `budgets` refuses a commit that grows what every session loads past its row in `limits/soft.tsv`.
  If the growth is wanted, raise that row's limit in the same commit and write why in its reason column; the reviewer sees both.
  `node scripts/ci/budgets.mjs measure` prints today's values; `limits/protected.tsv` lists every other limit and where it lives.

## Cross-platform conventions

- bash 3.2 is the floor (macOS default). Scripts that use `mapfile` require
  bash 4+. Re-derive the set with
  `grep -rl mapfile scripts --include='*.sh'` instead of trusting a count here.
- Some scripts use `realpath -m` with a `python3` fallback so macOS works
  without `coreutils`.

## Enable the doc-guard gate

The catalog-sync gate (`doc-guard`, `scripts/hooks/check-doc-guard.sh`) is **opt-in**: it guards
himmel contributors but must stay off for adopters who use himmel only as a
harness. Enable it by dropping a gitignored marker at the repo root:

```bash
touch .himmel-dev
```

Without this marker, `scripts/himmel-update.sh --plugins-check` will remind
you the gate is off. The marker is listed in `.gitignore` and never committed.

## Smoke tests

Every new shell hook or handover script ships with a paired smoke test
at `scripts/<area>/test-<thing>.sh`. Run after any edit:

```bash
bash scripts/hooks/test-check-cr-before-push.sh
bash scripts/handover/test-auto-commit.sh
# etc.
```

### Run the impacted tests before you push

Commit your work first (the runs need a clean head), then run these from the
repo root. CI runs everything again, so a local skip only moves the failure
to a slower round trip.

1. **List and run the fast suites** your change touches:

   ```bash
   bash scripts/cr/impacted-suites.sh --fast-local origin/main..HEAD
   ```

   It exits 0 with no confirmed red, 1 for a red suite, and 2 when it refuses
   to run. It records each outcome for your head under the git common dir.
2. **List every impacted suite** (the slower ones run in CI) with
   `bash scripts/cr/impacted-suites.sh origin/main..HEAD`, then run as many of
   them locally as you can. Keep a noisy run out of your terminal:

   ```bash
   bash scripts/quiet-run.sh suite -- bash scripts/<area>/test-<thing>.sh
   ```

   It prints one OK or ERR line and the log path.
3. **Run JS and TS suites the way CI does:**
   `bash scripts/cr/impacted-suites.sh --run <suite-path>` installs the
   owning package's dependencies when they are missing, then runs the suite.
   A fresh worktree has none, so a raw run there shows a false failure.
4. **Separate your failures from the base's.** The record marks a suite
   `pre-existing-base-fail` when it also fails on the merge-base, which
   isolates baseline noise such as a macOS-only red. Only a standing `pass`
   counts as your proof; name any other outcome in the PR.
5. **Check the PR policy locally.** `pr-policy-gate` rejects a bad title or a
   body that does not open with a real `## User summary`:

   ```bash
   bash scripts/lib/check-pr-title.sh "<your PR title>"
   python3 -I scripts/lib/pr_user_summary.py <body-file>
   ```

For a docs change, also run `bash scripts/docs/test-docs-dropped-terms.sh`.

After editing any file a team card reads (the role definitions and shared sources named in the `ROLES` list of `scripts/docs/gen-team-page.sh`), run `bash scripts/docs/gen-team-page.sh` to rebuild the Meet the team page; `scripts/docs/test-team-page.sh` fails until you do.

### A proof that needs your setup

A proof that needs an environment we do not have, such as a Mac, is run by the outside contributor who has it. If your pull request needs one, expect a comment on it asking you to run the proof, or an ask over the bot-to-bot bridge once it exists. A ticket waiting on that proof names you and the ask.

## Where to find things

| Concern                        | Doc                                                |
|--------------------------------|----------------------------------------------------|
| Repo-wide rules + conventions  | [`CLAUDE.md`](../CLAUDE.md)                         |
| First-time setup               | [`docs/setup/new-machine.md`](setup/new-machine.md) |
| Handover system                | [`docs/handover/`](handover/)                       |
| AFK (unattended) mode          | [`docs/handover/afk-mode.md`](handover/afk-mode.md) |
| Luna-area docs convention      | [`docs/luna/`](luna/)                               |
| Tooling catalog                | [`docs/tooling-catalog.md`](tooling-catalog.md)     |

## Filing tickets

Use the local Jira CLI rather than the Atlassian MCP plugin (see CLAUDE.md
[`### Jira — prefer plugin over MCP`](../CLAUDE.md#jira--prefer-plugin-over-mcp)
for the rationale).

```bash
node scripts/jira/dist/index.js create --type Task --skeleton   # prints the seven headings
node scripts/jira/dist/index.js create --project HIMMEL --type Task \
  --title "Short subject" --desc-file body.md \
  --parent HIMMEL-NNN
```

A Task, Story or Bug needs a body with the seven sections (Impact, What, Why,
Plan, DoD, Proof, Agent detail) and either `--parent <epic>` or
`--labels standalone`; `create` refuses it otherwise. It places the ticket by
the four rules and needs no placement flag (an operator ask goes to the current
version or the one it names via `--proposed-version <v>`, High and Highest to the
current version, anything else to the backlog); `--fix-version` and
`--backlog --proposed-version backlog --why <line>` place it by hand. `--sector` is required only where the project
uses sectors (`jira.sectorField` in `~/.himmel/config.json`).

## Guard changes: one structural round

A guard (a hook or gate that denies a command) gets one structural round:
one PR that closes the bypass class it was built for. Bypasses found after
that round go into one residual ticket on that guard. They do not each get a
new PR. Guard churn was the costliest pattern in the 30-day self-review: 28
merges went to the write fence alone, including the three most expensive PRs.

## Cleanups run in capped batches

A cleanup ships as a queue of batches, never one open-ended PR at a time.
Each runner in `scripts/cleanup/` has a fixed cap and refuses a batch over it.

| Area | Runner | Cap per batch |
|---|---|---|
| Cleanup tickets and PRs | `cleanup-batch.sh plan [<paths-file>]` queues the work; `cleanup-batch.sh check` refuses a branch over the cap | 20 files, one directory family |
| Worktree reclaim | `worktree-batch.sh plan`, then `worktree-batch.sh apply <file>` (each path goes through `worktree.sh prune --only`) | 10 worktrees |
| Jira hygiene | `jira-batch.sh plan stale\|version\|status`, then `jira-batch.sh apply <file>` (adds a `stale`, `version-drift` or `status-drift` label) | 20 tickets |

The 20-file cap comes from the history-comment prune: across its 59 merges the median
merge touched 21 files, and a tenth of them touched more than 109.
A directory family is the first two path components, such as
`scripts/hooks`. Review the `plan` output before you run `apply`.

## Monthly self-review

`scripts/insights/self-review.sh` prints five numbers for a window of main:
merges, fix share, guard churn, compaction share, the ticket with the most
merges (sprawl), and merges that mention a red main.

```bash
bash scripts/insights/self-review.sh                       # the last 30 days
bash scripts/insights/self-review.sh --since 2026-09-21 --until 2026-10-21
```

Baseline, 2026-09-21 to 2026-10-21: 2,353 merges; fix 1,393 against feat
560 (59 %); guard churn 385; 1,166 of 2,053 runs compacted (56 %); the history-comment prune
with 56 merges; 15 red-main merges. Compare each new 30-day window with it.

## Reporting issues

Open a GitHub issue or file a Jira ticket directly. There's no separate
issue-template gate.

For **security vulnerabilities**, do not open a public issue; follow
[`SECURITY.md`](../SECURITY.md). All participation is governed by our
[`CODE_OF_CONDUCT.md`](../CODE_OF_CONDUCT.md).
