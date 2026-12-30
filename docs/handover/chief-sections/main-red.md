# Chief section — triaging a red main run

Read on demand: the CI row of `monitors.md` names this file when a main run
completes red, and a worker's `MAIN-RED` message lands here too. A red main
is the chief's first job, so classify it first, using steps 1-3 below. The merge
script does not refuse a PR whose own CI is green: it merges with a
`MAIN-RED advisory:` line and an audit `via=advisory run=<id>`. A red main never
stops all merges: one agent finds the cause, and the repair, or the revert, comes
as its own pull request while the others go on merging.

## A red run wakes a worker (T3)

A webhook task hands each red run of `main` to a short dispatcher thread, which
runs `scripts/handover/chief-kit/red-main.sh` and carries out what it prints.
The script reads everything from GitHub and keeps the open episode in
`~/.himmel/state/cp/red-main.json`:

- The unit is the **red episode**, from the last green `main` to the next one:
  one new worker and one pull request, however many causes. A later red is
  recorded, and the worker hears of it only when it brings a new failing check.
- The worker belongs to the primary active chief in `chief-target.json`, and
  sends it one line at the start and one at the end. With no active chief
  nothing starts: **after registering as chief, run `red-main.sh next`** and
  carry out its orders.
- **Revert or repair:** in doubt, take it back. When one merge broke `main` and
  a program there proves an exact reversal, the worker proposes it in its first
  line and the chief signs. Several causes, a conflict, the command safety
  checks or the database: repair in the one pull request.
- **An episode closes only with a lesson**, on a green `main`: which merge, was
  the suite in that PR's list, did it run there, why did nobody see it, what
  prevents this kind of failure. `red-episodes.tsv` beside the state holds one
  line per episode: date, merge, suite, cause class, prevention, done or open, and a key that stops a
  retried close from adding it twice.
  A class seen twice puts its prevention at the front of the work. The third
  `stale-run` (the PR's run was older than a suite `main` gained before the
  merge) goes to the operator: may an old green run still merge?
- `red-main.sh hand <episode> <claim> "<line>"` passes an episode to someone
  else; a worker that is gone is replaced by `red-main.sh next`. `hand` and
  `close` take the episode's current claim number (in the worker's brief; 0 once
  no worker has it), so a replaced worker is refused.
- After a red `guard-corpus-full` job (nightly only), `main` counts as green
  only once a later run has run that job and passed it.

The task's settings: a webhook schedule with the signature and the repository,
branch, workflow and conclusion filters; coalesce key `{{body.workflow_run.id}}`;
not bound to a thread. Its whole prompt:

```text
Red run of main: {{body.workflow_run.id}}. You are its short dispatcher: you repair nothing and read no log.
In this repository's checkout run `bash scripts/handover/chief-kit/red-main.sh event <that run id>`
and carry out exactly the orders it prints: ORDER delegate (delegate_task, then `started`),
ORDER send and ORDER chief (t3_thread_send, mode queue: the MESSAGE line, with the REASON line when
one is printed, to the thread named; then run the command printed below it). If delegate_task fails, run
the `failed` command the order names. Carry out what `started` and `failed` print too. Then end.
```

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
under it. The runner prints only the last 100 lines of a failed suite inline,
so a long suite's failing case is often cut off. The full log is in the run's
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
