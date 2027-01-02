# The CI and merge flow

How himmel's CI, the merge gate and a red main fit together. A chief, a worker or an
adopter reads this page instead of re-deriving the rules. Mechanism detail lives
elsewhere: the suite runner in [testing.md](testing.md), what to do when a merge is blocked in
[stuck-playbook.md](stuck-playbook.md), the worker-side rules in
`docs/handover/worker-sections/ci-red.md`.

## What the workflows must keep

- The ruleset requires the check named exactly `codeowner-review-gate`, which is the job's `name:`.
- The concurrency group of `codeowner-review-gate.yml` names the event. Only a `pull_request` run satisfies the required check, and GitHub keeps one pending run per group: a review event in the same group would replace the pending `pull_request` run and leave the check without a result.
- The job of `codeowner-review-gate.yml` is skipped only for the owner's own pull requests and in a merge queue, where the pull request already passed it. A skipped job counts as success, so a wider skip would hide a red. It has no checkout step, and it reads its script and `CODEOWNERS` from the base commit, so a pull request edits neither its gate nor its owners.
- A workflow that provides a required check, like `lockfile-release-age.yml`, has no `paths:` filter, because a required check behind a path filter never reports on a pull request that skips it.
- `lockfile-release-age.yml` only reads lockfiles as text and asks the npm registry only for publish times; it never installs the dependencies it checks.
- `before-after.yml` says whether a change of a page or of code has its [before and after](pr-evidence.md) in the text of the pull request. Without one, or with one of an older commit, it is red. The [merge service](merge-service.md) and the check before an agent's merge take no change with a red check, required or not. GitHub itself would: the rule for main does not name this check. Attach the recording, or write the line `Before/after: not needed, because <reason>`; the edit of the text starts the check again. It is red too when the tool cannot be fetched: start the job again. It has no concurrency group, as a cancelled check would count as red too. It runs no code of the pull request: it fetches only the tool, at one fixed commit of `before-after` in the account this repository belongs to. In a fork the job is skipped.
- `socket-scan.yml` has a `paths:` filter and must not be added to branch protection; every scan it starts costs quota.
- `workflow-red.yml` and `main-sweep-red.yml` may write issues. Started by `workflow_run`, they run the default branch's copy and check out the default branch. `main-sweep-red.yml` can also be started by hand, with the code of the branch chosen there, so start it only on main. `workflow-red.yml` reads only the run's API record, never files of the commit that triggered it.
- The concurrency group of `workflow-red.yml` names one workflow and one branch. GitHub keeps one pending run per group and replaces it, so a wider group would drop the report of another workflow or branch.
- `codeowner-review-gate.yml`, `lockfile-release-age.yml` and `pages.yml` never cancel a running job: the first two would leave a cancelled required check on the pull request, the last a half-published site.
- Only `ci.yml` is named `CI`: `main-sweep-red.yml` starts on a workflow of that name, and `rerun-head.sh` refuses a run given to it by number that has another name. In `pages.yml` the `build` job runs the npm code with a read-only token; the `deploy` job holds the write rights and runs no code of the repo.
- `ci-image.yml` never runs on a pull request and pushes only from main, so neither a fork nor a branch moves a tag. The run number and attempt are in the tag, because a rebuild of the same commit has new base layers and must not move a tag a job pins.
- `.pre-commit-config.yaml` leaves the vendored folders out of shellcheck: a repair there would be a local edit that the next update from upstream has to merge.

## Ready for a merge queue, none is switched on

`merge_group` is the event GitHub sends for an entry of a merge queue. Without a queue it never comes, so these parts do nothing today:

- `ci.yml` runs in full for the entry. Its last job `tests` passes on the verdict of `ci-gate`, and the three scans and `lint` report under their own names.
- That run leaves the titles out. `lint` of `pr.yml` checks the title before, by the account that opened the pull request: dependabot needs no ticket, another robot or an outside contributor needs the shape only. A commit's author name plays no part. After a title was changed, start that job again.
- `queue-touched.yml` runs the checks that only some files need, when the entry touches them. `scripts/ci/touched.sh` reads the files of the first three from their own workflows.
- `codeowner-review-gate.yml` and `lockfile-release-age.yml` start with their job skipped, which counts as passed: the pull request already passed both.
- `pr.yml` must not get the event: it compares the two parents of a pull request's merge commit.

A new required check needs the event too. One that never reports fails every merge of the queue.

GitHub lets an entry read only the saved ShellCheck results of main, never those of another entry. `lint-results.yml` renews them after each merge, without a full run.

### Where each check runs in the queue

`test-ci-gate.sh` (C10) compares this table with the workflows.

| Today | In the queue |
|---|---|
| `pr.yml` secret-scan, leak-classes, security-scan | `ci.yml`, jobs of the same names, over the whole tree |
| `pr.yml` lint | `ci.yml` lint over the whole tree. Not again: the lints that compare one change's lines with what was there before, and the title. They depend on the change alone, and it already passed them |
| `pr.yml` pick, part, tests | `ci.yml`, all tests instead of the picked ones. Not there: the long tests of `full-run-leaves-out.txt`, which run once a day |
| `pr.yml` go | `queue-touched.yml` core and controlplane. Not there: staticcheck and a change to the Go linters alone (`scripts/lint/staticcheck/`, `scripts/lint/gohygiene/`). Only a pull request runs these, and main does not repeat them after a merge either |
| `pr.yml` whole-lint | `ci.yml` lint over the whole tree. A pull request runs it only when it raises a lint program or changes its rules |
| `pr.yml` arch-package, program, model-run, models | `queue-touched.yml` arch-package, program, models |
| `pr.yml` started-results | Not run: it writes the results of the checks that the robot started for its own proposal as commit statuses, because the merge rule does not count a run started with `workflow_dispatch` |
| `core.yml` plan, race, test, packages, build | `queue-touched.yml` core |
| `controlplane.yml` controlplane-test | `queue-touched.yml` controlplane |
| `config-ui-e2e.yml` part, e2e | `queue-touched.yml` config-ui-e2e |
| `codeowner-review-gate.yml` gate | Skipped, counts as passed: a review belongs to the pull request |
| `lockfile-release-age.yml` lockfile-release-age | Skipped, counts as passed: it reads only the packages the change itself adds |
| `before-after.yml` before-after | The same workflow: it reads the text of the pull request again |
| `test-proof.yml` test-proof | Not run: it only reports whether the change's own tests show anything |
| `lockfile-release-age.yml` started-results | Not run: see `pr.yml` started-results |
| `socket-scan.yml` scan | Not run: it reads only the packages the change itself adds, and every scan costs quota |
| `test-record.yml` record, missing | Not run: a pull request runs them only to try the nightly recording after an edit to it |
| `main-tree-checks.yml` tree-checks | `ci.yml`: its tests are part of the full run |
| `main-full.yml` count | Not run: it only starts `ci.yml` |
| `lint-results.yml` refill | Not run: it renews what the queue reads, on main |
| `ci-image.yml` build, digest-bump | Not run: they publish the image from main |
| `core-release.yml` build, release | Not run: a tag starts them |
| `release.yml` tarball | Not run: a tag starts it |

## CI on main, and why PRs never update-branch

A PR runs `pr.yml`: the three required scans, `lint` for the changed lines, and `tests`, one job with the tests that
`scripts/ci/pick-tests.sh` names for the changed files. The full run is `ci.yml`, on main only:
`main-full.yml` starts it after every merge, and once a night if main moved. By hand:
`gh workflow run ci.yml --ref main`. The completed run's `headSha` names the exact commit it
covered. One full run goes at a time and only the newest waits behind it, so a break on main can
span the merges that landed during one run; the run prints that range and the main-red issue names it. A
merge that a newer one overtook while it waited has no full run of its own. A red full run does not block a
merge: like any red main it prints `MAIN-RED advisory:`, and other green PRs keep merging.
Every job in `ci.yml` sets `timeout-minutes`, but that clock starts only when the job runs, so
nothing in the workflow bounds how long a job waits for a runner.

Because main is verified separately, a PR does **not** have to contain the current tip of
main before it merges. Strict ("require branches to be up to date") is **off** on both the
branch protection and the `protect-main` ruleset, on purpose. Turning it on would force
every PR to update-branch and re-run a full CI round after each sibling merges, which
serialises merges and kills fleet parallelism. Do not enforce it.

The cost of that choice is a green merge can still turn main red (semantic skew between
two PRs that each passed alone, or a latent race exposed by load). That is expected
occasionally and is handled by the next section, not by tightening the gate.

## Main red after a green merge

Main-red must stay rare and be fixed fast. The merge gate only makes it visible:
`merge-on-green.sh` no longer refuses a PR whose own checks passed because the newest
completed `CI` run on main is red: the merge proceeds and prints one
`MAIN-RED advisory:` line. Its audit line reads `MAIN-RED main-red-advisory ... via=advisory
run=<red run id> class=<class> suites=<failed suites>`; a PR that declares the fix
(`Fixes-main-red:` line; see the [stuck-playbook](stuck-playbook.md)) is
audited `via=<declaration>` and a cap-only red `via=cap-only`, as labels only. A red PR is
still refused by the PR-green gate (exit 14). An unreadable run list, a run being re-run whose
previous attempt cannot be read, or a window with no completed run at its `--limit 50` cap
is advice too (`main-red=unknown`): the merge goes ahead. A run that is being re-run counts by its previous
attempt. The gate reads the failed log and prints
`main-red: <class> (<suites>)`; a red made only of runner cap timeouts with assertions
passing (`cap-only`), in suites the PR does not reach per `scripts/cr/impacted-suites.sh`,
is `cap-only`. Every failed job must be a shell-unit job, and no job may fail in more than one
step. A shard must fail only through the runner: its `Failed suites:` rows, then
`home-canary: FAIL runner exited rc=1`. The rollup job may fail only in its shard-result
step. Every job of the run that did not succeed or skip (`gh run view --json jobs`) must also show in the
failed log, so a shard that stayed queued, was cancelled or timed out is not missed. A
honeytoken leak or read, a timeout, a shard with no rows, a failed lint job, a job that
failed in a second step, a rollup that failed in another step, the runner's
`ERROR: run budget` or `STOPPED:` line, a job missing from the failed log and a job list
that cannot be read are `unclassified`. An
`assertion`, `cap-overlap`, `cap-unverified` or `unclassified` red is an advisory merge,
not a block. A red main never stops all merges: the chief triages it below and the repair
comes as its own pull request.
After an advisory merge, or a merge on the declared-fix path, the script dispatches one `ci.yml` run on
main (`gh workflow run ci.yml --ref main`) and prints `MAIN-RECHECK dispatched run=<id>`,
so that the re-check has a run to name; a failed dispatch is a WARN
and never fails the merge. An ordinary merge onto a green main, and a cap-only pass, dispatch nothing.

First classify the red, then act:

| Class | Example | Action |
|---|---|---|
| **Test only** | a flaky, racy or skewed test case; no product breakage | **Quarantine at once** (next section) with a ticket so the fleet keeps merging, then fix it ASAP, usually the same shift. |
| **Real blocker** | product breakage, a guard or invariant regression, a broken install or ship path | **Dispatch the repair, or the revert, at once.** Other green PRs keep merging. If pulling this main would break the live agents on a station, the pull waits, not the merges. |
| **Complex fix** | the cause or the fix is beyond the worker that found it | **Escalate** to a higher tier, a judge or the operator. Never leave it skipped and forgotten. |

<!-- mem:a79804f5adf1 -->
Before acting on a red, check what it actually is:

- A red **on an open PR** belongs to that PR's own worker; the chief rules only on
  scope questions.
- Read the newest `ci.yml` run on main **and its head sha**. A scheduled run at an older
  head says nothing about the current head. `gh workflow run ci.yml --ref main` only
  queues a run: wait until that run completes, then check its `headSha` and `conclusion`
  before classifying main. The merge gate ignores incomplete runs, so the earlier
  scheduled result is not the answer in the meantime.
- A PR that merged **while its own CI was red** is a different and more serious incident
  (the gate let it through): find out why before anything else.
- A worker that finds a general red it did not cause sends the chief one
  `MAIN-RED <job> <failing case> caused-by: #<pr>` (or `caused-by: unknown`); the chief
  has it fixed once, not once per worker.

## Take back or repair

When a merge breaks main, the chief weighs it and writes one line why. In doubt, take it
back. Repair instead when the fix is smaller than the reversal is safe to reason about,
when a later change builds on the broken one, or when the change touches the safety checks
on commands or the database. Workflow and CI script files can be taken back, the list the
proof reads cannot. The change that was taken back comes in again as a new pull
request with all the normal checks.

The chief's three steps, for the merged PR `<n>`:

1. `bash scripts/handover/take-back.sh open <n>`: GitHub opens the reversal and prints its
   number and head.
2. `go.sh --take-back <n> --why "<one line>" <reversal-pr> <head>`.
3. GitHub merges the reversal once its checks are green.

`take-back.sh prove` works out from Git that the head is the exact reverse of that one merge
on today's main and holds nothing else; step 2 asks it, so no judge, recording or
upload check is needed. It refuses by name: `not-exact`, `conflicts`, `protected`, `plugin`
(the version bump check refuses an exact reversal), `nothing-to-take-back`, `not-merged`,
`not-squash`.
GitHub's required checks still apply and nothing passes branch protection; if no run
starts, the merge does not happen. `break-glass.sh revert-main` stays the operator's own
way for the newest merge.

## Quarantine

Quarantine is how a test-only red stops blocking the fleet without hiding.

- **Mechanism.** `SKIP_LIST` in `scripts/ci/run-shell-tests.sh` lists suites the runner
  does not run. A suite that fails only on a non-Linux host goes in `SKIP_LIST_NON_LINUX`
  instead, so Linux CI still runs it. One line per suite, full repo-relative path.
  A `scripts/testing/` entry is the exception: it is not a quarantine. The ci-quick
  claude-startup group runs it on every PR, and a new `scripts/testing/` entry with no
  recorder step there turns `scripts/ci/test-ci-quick.sh` and the claude-startup sentinel
  red. Quarantine a shard-run `scripts/testing/` suite with a `quarantine` row below, never
  on `SKIP_LIST`.
- **Tier quarantine.** A `quarantine` row in `scripts/ci/suite-tiers.tsv` keeps the suite
  running and reports a failure as `[QUARANTINE]`, never retried, without failing the run,
  in every tier mode; a PR with an impacted selection skips a quarantine suite the
  selection does not reach (`[SKIP] … tier: quarantine`). The shard-manifest
  verifier records its `ran rc!=0` line as a NOTE, never as passed coverage.
- **A ticket is required.** A quarantine entry's trailing comment carries the ticket ID
  and the reason. A quarantine without a ticket is a silent skip, which is not allowed.
  `SKIP_LIST` also holds standing skips that are not quarantines, such as suites that need
  something CI lacks (a real VM, a live `claude`, network access, an
  Arch container) and a monolith its split wrappers already run. Their comment says why
  the suite is skipped, and some also name where it is covered instead (the VM e2e, a
  dedicated `ci.yml` job, the wrappers).
- **Never silently.** A quarantined suite is "uncovered", never "CI verifies": a PR or
  handover that cites CI as evidence for a `SKIP_LIST` suite cites nothing, except a
  `scripts/testing/` entry, which the ci-quick claude-startup group runs in PR CI.
  `bash scripts/handover/suite-coverage.sh <suite>...` answers per suite whether it runs
  in PR CI, only nightly, or not at all. The quarantine PR also tells the chief, so the
  fix is dispatched in the same breath.
- **Who lifts it.** The worker that fixes the ticket removes the `SKIP_LIST` entry, if any,
  and changes the suite's `quarantine` tier in `scripts/ci/suite-tiers.tsv` to a
  non-quarantine tier (or removes the row: a suite with no row reads as tier pr) in the
  fixing PR, so the suite runs again on that PR's own CI. The ticket is not done while the
  entry or the `quarantine` tier is still there. Phased-CI intent applies: keep `SKIP_LIST`
  minimal and justified.
- **What does not qualify.** A real bug stays red and takes the "real blocker" path.
  Quarantine is for a test, not for a product defect the test correctly caught.

## When a branch merges main in

Strict is off, so a green PR merges as it is although main has moved: nobody merges main
in, starts a fresh run or runs a combined test only for that. A branch merges main in only
for a reason. Each reason below is a deliberate merge commit, never a rebase and never a
force-push.

1. **Real conflicts.** Git cannot merge the branch cleanly.
2. **A needed fix on main.** Your PR is red from a break it inherited and main has since
   fixed it. Merge-forward cures **only** an inherited red, never one your own change
   introduced (rule and proof script: `docs/handover/worker-sections/ci-red.md`).
3. **Proofs tied to the final head.** Evidence that must hold at the merged result (a
   gate or e2e proof pinned to a sha) is re-taken after the merge.

A sibling's plugin bump IS a reason for the plugin it bumped. A PR that
changes a plugin bumps that plugin's `plugin.json` version above the base's.
`plugin-version-bump`, the ready-check item 9 and the merge-on-green recheck (which runs
the base-tip checker against the live base) refuse a plugin change whose version is below
the base's or unraised, a version bump with no other change in that plugin, and a release
cut that leaves a plugin it changes at or below the base's version. A version equal to the
base's passes in one case: the PR raised the plugin itself, the base moved it only from
that same old version to that same new one, and no commit since the merge-base touched
`VERSION`, so two PRs that raced from one base both merge. Until a higher version ships,
the base can hold several contents under that version (`himmel-update` reinstalls such a
cache, a marketplace install does not).
A PR open across this change that edits a plugin must bump it; a sibling's bump on an
unrelated plugin is no reason to merge main.

**Interaction with main (shadow).** A PR green alone can break the main it merges into.
`chief-kit/current-base-interaction.sh classify <pr> <head>` reads the PR against the
current base and prints one class: `NONE`, `DISJOINT`, `INTERACTION`, `CONFLICT` or
`UNKNOWN`. An edge is a shared path, a one-hop explicit reference from a code file (an
executable, import, `source` or path-qualified reference; comments and loose stems do not
count), or a tree-invariant row hit that `scripts/ci/interaction-x3-exclusions.txt` does
not exclude. The machine computes a floor of suites from those edges. A judge can add a
suite with an `interaction-add: <suite path>` line and can never remove one.
`prove` (chief-only) runs the floor on a scratch combined tree through the anchor's
`home-canary.sh`, with paired controls at the head and the base, and writes a MAC'd
record. A floor of more than 10 suites, or an estimated 120 seconds from
`scripts/ci/suite-durations.tsv`, is not run: `prove` records `BLOCKED` with kind `budget`
(exit 4), and `status` answers `blocked-budget` with a line of advice: the PR merges as it
is. `replay` measures the classifier on past merges and writes nothing to the anchor.
`scripts/lib/interaction-gate.sh` (`INTERACTION_GATE=shadow`) returns 0 or 30 and sets the
audit, reason and next command; `ready-check.sh` item 19 prints them. In shadow the gate's answer refuses no merge; a caller still
refuses when the base changed or cannot be read, or when the gate library or its phase
cannot be read.

`merge-on-green.sh` makes three checks through `scripts/lib/interaction-call.sh`: an
early gate call after the static re-check, a late tip check plus gate call just before
the merge, and a final tip check that the head still equals the head the last gate answer
covered. A restart retry repeats the late and final checks under a `retry-` prefix. Each
gate call has a deadline, `MERGE_INTERACTION_TIMEOUT` (default and maximum 300 s); each
tip check has a fixed 10 s bound. On a retry both are shortened so a call cannot outlive
the restart wait's own deadline, and when no time is left the run ends as `restart-deadline`.
Each run writes one receipt naming the result (`merged`, `not-merged` or `unconfirmed`)
and the reason, for every exit after the first merge call and every restart termination.
The static re-check's base (`INTERACTION_STATIC_BASE`) is recorded as a column of the gate
log; the gate itself judges the live tip. Under enforce a refused call, an
unanswerable call (gate or library unavailable, timeout, malformed answer) or a tip that
moved after the last gate result exits 30 with nothing merged; under shadow the answer is
audited and the merge goes on. A `--dry-run` marks the call dry and never merges. The
residual window is the gap between the final tip check and the forge accepting the merge:
a push to the PR head, or a retarget, in that gap is caught by the head and base-name
checks after the merge and receipted as `head-mismatch` or `base-mismatch`, not prevented.
A push to the base branch in that gap is not detected: the base tip is read once, as for
the static re-check. `dependabot-go.sh` and `pr-merge.sh` call the gate before their merge,
and the sweep and `pr-merge`'s `--admin` retry refuse, in shadow too, when the base changed
or cannot be read (`pr-merge` exits 10). `go-gate.sh` does not call the gate yet; wiring it,
and flipping the constant to enforce, are later changes.

Each merge-in costs a full round: a fresh CI run (PR median about 22 min, p90 about 36),
a CodeRabbit delta on the new range, a fresh `READY` and a fresh `GO` at the new head.
Measured 10-24: 8 of the last 40 merged PRs merged main in, and open-to-merge had a
median of 2.2 h. So do not merge main in speculatively "to be current".

<!-- mem:a2054d2d92a1 -->
## main-linux and main-macos are separate states

"Main red" means **`ci.yml` on main**, the Linux CI, and nothing else. macOS is
checked on a Mac, as its own state. A macOS red never turns Linux CI red, never holds GOs and never makes "main green" false
for a Linux PR.

Report them side by side, never merged into one word:

```text
main-linux=<run> <sha8> <conclusion>   main-macos=<run> <sha8> <conclusion>
```

A push, scheduled or hand-started `ci.yml` run on main that fails or times out at its first
attempt repeats its failed jobs once by itself (the job `rerun-once` in
`main-sweep-red.yml`), and main counts as red until that second attempt, or a newer run on
main, has ended green.

Verify the newest run and its head sha before relaying "main red" from a handoff: the
red a reader sees may be a macOS run, or a Linux run at an older head.

## The line board

`bash scripts/handover/chief-kit/line-board.sh` prints one row per open PR, and one per branch that has a
verdict of the last three days and no PR: ticket, PR, head, the judge's answer, CI, hold, GO file and the next act.
It is a view and no permission. No gate, hook or script may read it to decide something.

| Act | Meaning |
|---|---|
| `MERGE` | `go.sh` has signed this head, and `ready-check.sh`, the findings and the predecessor ticket pass again now |
| `MERGE?` | a signed judge GO at this head, green CI, no hold; the reason names what `go.sh` still checks |
| `JUDGE` | no signed answer for this PR at this head |
| `NEW-HEAD` | the last answer is for an older head, so this head needs its own |
| `WAIT` | the reason names what it waits for |
| `UNKNOWN` | a source is unreadable, older than 15 minutes or contradicts another one |

With `--tsv` the board prints tab-separated lines with full heads. A source that could not be read is named in a
`# MISSING` line, and the exit code is 3. The board cannot know who builds a head or since when.

A head with a verified GO file needs no judge's answer. A NO-GO names its cause when another judge may lift it.
With `--ready-check`, a signed head on a trust path whose GO names no judge is `WAIT`. A head that `go.sh` signed with
`--pred-override` also shows `WAIT` for as long as the predecessor is open; the reason says so.

A plain run leaves no file behind. With `--ready-check` it also runs, one PR after the other, what `go.sh` runs before it
signs: the ready check, the findings check and the predecessor check. The ready check fetches origin into the primary
checkout.

## Measuring the ship loop

`python3 -I scripts/ci/ship-loop-measure.py --window <from>..<to> --prs <ranges> --tsv <file>`
reads merged PRs through read-only `gh` and reports, per PR, the NO-GO round trips, the
time from a NO-GO to the next green and the CI minutes. Run it before and after a change
to the ship loop to show the gain on real PRs; `--bundle <dir>` replays saved data
without calling `gh`.
