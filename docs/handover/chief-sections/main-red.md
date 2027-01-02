# Chief section — triaging a red main run

Read on demand: the CI row of `monitors.md` names this file when a main run
completes red, and a worker's `MAIN-RED` message lands here too. A red main
is the chief's first job, so classify it first, using steps 1-3 below. The merge
script does not refuse a PR whose own CI is green: it merges with a
`MAIN-RED advisory:` line and an audit `via=advisory run=<id>`. A red main never
stops all merges: one agent finds the cause, and the repair, or the revert, comes
as its own pull request while the others go on merging.

## How a red run is noticed (T3)

No agent watches `main`. The five-minute state feed runs
`scripts/handover/chief-kit/red-main.sh look`: eleven GitHub reads per pass, and more only for a red run it has not seen
or for more than 100 open issues and pull requests. The very first look only remembers the runs
that are there. The open episode stays in `~/.himmel/state/cp/red-main.json`:

- The unit is the **red episode**, from the last green `main` to the next one:
  one worker and one pull request, however many causes.
- **A new episode is one message** to the primary active chief in
  `chief-target.json`. The chief starts one worker for it, or names one. A later
  red run is a message only when it brings a new failing check. A message that
  cannot be sent waits for the next pass.
- **Revert or repair:** in doubt, take it back. When one merge broke `main` and
  a program there proves an exact reversal, the worker proposes it in its first
  line and the chief signs. Several causes, a conflict, the command safety
  checks or the database: repair in the one pull request.
- **An episode closes only with a lesson**, on a green `main`: which merge, was
  the suite in that PR's list, did it run there, why did nobody see it, what
  prevents this kind of failure (`red-main-postmortem.sh` helps). The worker runs
  `red-main.sh close <episode> "<merges>" "<suites>" <class> "<prevention>" done|open "<in list, ran there, why unseen>"`
  and sends the chief the line it prints. `red-episodes.tsv` beside the state holds one
  line per episode: date, merge, suite, cause class, prevention, done or open, and a key that stops a
  retried close from adding it twice.
  A class seen twice puts its prevention at the front of the work. The third
  `stale-run` (the PR's run was older than a suite `main` gained before the
  merge) goes to the operator: may an old green run still merge?
- After a red `guard-corpus-full` job (`proofs-nightly.yml`), `main` counts as green
  only once a later run has run that job and passed it.

## How a new issue is noticed

The same look reads the open GitHub issues, without pull requests and without
their text. The very first look only remembers them. After that, each issue that
was not open at the last look is one message to the primary active chief:
`new issue #<number> by <author>: "<title>"`. The title comes along only when the
author is an owner, member or collaborator of the repository, or GitHub's own
Actions account. For everyone else the line ends in `(title not shown, from outside)`.

- It is a notice, not an order. Author and title are cut to letters, digits and
  simple punctuation.
- A change to an open issue gives no message. One that was closed and is opened
  again does.
- With no active chief, or when sending fails, the line waits for the next pass
  and goes to whoever is chief then.

## How a package update is noticed

The same look reads the open pull requests of Dependabot, the runs in which it
looks for updates, and the open security alerts.

- When no Dependabot pull request is being checked any more and one is newly green,
  the chief gets one list: what is green, and what is red with the names of the red
  checks. The approval that is still missing does not count as red. Without a newly
  green one the chief gets nothing. The green ones are one question to the operator.
- A newly red one goes once to the builder of the package updates, and so does a
  Dependabot run that failed in the newest round of its ecosystem, for a folder that
  `.github/dependabot.yml` still names. The builder is the thread whose id stands in
  `~/.himmel/state/cp/updates-thread`; without that file they go to the chief. The
  builder repairs it, or holds it back with a reason in
  `scripts/upstreams/pin-holds.json`.
- Each night GitHub opens one pull request per outdated skill (`update-proposals.yml`,
  `scripts/upstreams/propose-bump.sh`). Somebody reads the new text of the skill, then
  closes and reopens the pull request, which starts its checks. A newer version gets its
  own pull request once the open one is merged or closed. A closed one is not proposed again.
  The builder of the package updates hears once of a proposal that is open for more than
  two days, and when the nightly run has not succeeded for two days.
- A new security alert is one line of its own and does not wait for the list.
  GitHub has no alerts for Bun's lock file. There the nightly `fork-drift` run opens
  one issue per fault (`scripts/ci/bun-audit-issues.sh`), which comes as a new issue.
- The same run asks the makers of everything Himmel carries or pins for the security
  faults they published (`scripts/ci/maker-advisories.py`) and keeps one issue with the
  label `maker-security`. A further fault comes as a new issue that replaces the old one.
  Take the fixed version. A fault repaired in an older version than ours raises nothing.
  If a fault does not reach what we carry, ask the operator. With a yes its number, the
  reason and what we carry of that maker (`--carried <owner/repo>` prints it) go into
  `scripts/upstreams/advisory-reads.json`. When that list changes, the alert comes back.

## Triage

After a first failure or timeout, Main Sweep Red requests one rerun of the
failed jobs. Read the first log while it runs. If the second attempt passes,
record the intermittent failure for follow-up. If no rerun starts, use the
first attempt to classify the failure.

- **Test-only red** (a flake, a cap timeout, a fragile case; the code under
  test is fine): quarantine the case and file its ticket at once. The fleet
  keeps merging. A cap timeout with assertions passing, in suites a PR does
  not reach, prints `main-red: cap-only` and is audited `main-red-cap-only ... via=cap-only`;
  the ticket and the fix are still owed.
- **Real blocker** (main's code is broken): dispatch the repair, or the revert, at
  once; other green PRs keep merging. If pulling this main would break the live
  agents on this computer, the pull waits, not the merges.
  A merge onto the red main, advisory or fix (a cap-only pass queues none), queues the recheck itself:
  `merge-on-green.sh` dispatches one
  `ci.yml` run on main and prints
  `MAIN-RECHECK dispatched run=<id>`. Watch that run: main is repaired when it is
  green at the fix's head.
- **Complex** (no clear class, or more than one cause): escalate to a
  higher tier, a judge or the operator.

The first cause you name has to be the right one.

The full CI and merge flow, with the quarantine and main-red rules, is in [`ci-merge-flow.md`](../../internals/ci-merge-flow.md).

**1. Name the failing case from the CI log, before naming any cause.** Take the
failed job from `gh run view <run> --json jobs`, then its log:
`gh api --allow-escape-sequences repos/<o>/<r>/actions/jobs/<job-id>/logs`
into a scratch file. The `[FAIL]` row names the suite; the case is in the lines
under it. The runner prints the last 100 lines of a failed suite inline, and
above them the failing lines that stand further up. The full log is in the run's
`shell-unit-failed-logs-<os>-shard<n>-attempt<a>` artifact
(`gh run download <run> -n <artifact> -D <scratch>`). Write down the suite, the
case, the pass/fail counts, and whether its own retry passed. Before you call
it the same fault as another red job, run
`bash scripts/handover/chief-kit/red-signature.sh <job-id> --against <job-id>`:
a matching case number does not make it the same.
SAME: read the older fault's cause and check that it fits this one.
DIFFERENT: it is a fault of its own, so do not take over the older cause.
unknown: read the failed-logs artifact.

**2. Reproduce where CI runs, not where you are.** Make a fresh worktree at the
red sha (`git worktree add --detach <scratch>/red <sha>`) and run that one
suite there with `bash scripts/quiet-run.sh suite -- bash <suite>`. Never
reproduce from the primary checkout inside a Claude session. That copy is the
anchor, and on the anchor `chokepoint-seam-guard.sh` compares each
registered non-internal seam a fixture sets with the claude ancestor's launch
environment; if one differs, it refuses with exit 96. An exit 96 with no seam
difference has another cause and needs its own diagnosis. On 10-23, `scripts/api-lane/test-claude-api.sh` run from the
primary checkout failed 57 of 87 cases with BANK-UNKNOWN, while CI had failed
exactly one (the bulk-call `--cancel` race). The 57 came from the chief's own
environment, not from the code.

**3. Your failing set must match CI's before you name a cause.** Same suite,
same case, same count. A local run that fails more cases, other cases, or none
is reproducing something else. Say `inconclusive` and keep looking; never
attribute the CI red to what you see locally.

**4. Then pick the class.** These are ranked by how often each reddened main
in the 30 days to 10-23:

- **Merge skew.** A whole-tree assertion suite (a registry, a tier table, a
  wiring census, a `# selector: tree-scan` suite) goes red with a "not
  registered" or "got N want M" message. Two PRs were each green, but their
  combination is not, and neither PR's impacted shards ran that suite. Find the
  PRs merged since the last green run of that job. The fix is the missing row,
  never a revert.
- **Timing under load.** The case passes on the suite's own retry or on
  rerun, has a fixed `sleep`, a fixed wait-for-N-seconds, or a fixed grace
  before `kill -9`. shell-lint's `[kill-after]` names the last shape. Fix it
  with a bounded poll on the condition itself.
- **Caller environment.** The case reads `HOME`, `HIMMEL_REPO`,
  `JIRA_PROJECT_KEY` or another variable the runner did not pin. The runner
  calls `scrub_session_env` (`scripts/lib/override-env.sh`), which removes only
  its listed Claude, harness and credential namespaces. It keeps
  `JIRA_PROJECT_KEY` and never touches `HOME`, so those still reach a suite
  unless the runner sets them. It is no substitute for pinning in the runner.
  A suite run outside the runner sees every inherited value.

**5. Only then message a worker, or dispatch one,** with the run id, the job, the
case, the class, and the exact reproduction command.
