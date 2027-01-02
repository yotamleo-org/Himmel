# Chief section — the weekly standards duty

Read on demand from `chief-template.md` `## Standing rules`. The review loop
collects findings; this duty is how it learns from them. Owner: the chief
(O4 (a)). A separate dedicated weekly run is still to be built and
does not replace this.

- **When it is due:** the board's CR loop line reads `cadence <N>d (stale)`
  (newest `cr-tune/proposals-*.md` older than 8 days, or `cadence never (stale)`)
  or `restructure seen <N>d (stale)` (newest `restructure-class-*` ticket created
  or updated more than 8 days ago). A stale `cadence` is a skipped duty; a stale
  `restructure seen` beside a fresh `cadence` only means the last detector run had
  nothing to file. A chief on a quiet board still runs the duty once a week.
- **Run the detector first, then the cadence, then the conflicts and dependency
  lines**, from the primary checkout, each as one bare command:
  `bash scripts/cr/class-recurrence.sh --days 14` then
  `bash scripts/handover/standards-cadence.sh --since 7d` then
  `python3 -I scripts/eval/conflicts/conflicts.py week --days 7` then
  `python3 -I scripts/eval/deps/deps.py week --days 7`.
  `class-recurrence.sh` files or folds `restructure-class-*` tickets;
  `standards-cadence.sh` writes `<handover-root>/cr-tune/proposals-YYYY-MM-DD.md`;
  `conflicts.py week` prints two lines (the count line and `harm:`), computed from
  the conflicts ledger, git and gh, never typed by hand. The count line carries
  `later: reverted <n>, in a red sweep <n (#prs)>, later bugs <n> (not conflict-classed)`
  (a field reads `unknown` when its read failed, and the red-sweep field may add
  `, unchecked <k>`).
  `harm:` names a PR only for a revert, or for a bug-origin row classed
  `trigger:conflict` or `trigger:merge-skew`. A PR `in a red sweep` is context, not
  harm: the sweep went red after its merge, and nothing says the conflict did it. A
  `later bugs` row (any other class) is counted, never blamed on the conflict. No
  count in either line holds, refuses or wakes anything.
- **For each PR named `in a red sweep`,** read that sweep's `main-red` issue. When
  the red was real and two changes meeting caused it, and that PR is one of the
  two, file the Bug with
  `bug-origin: #<pr> trigger:merge-skew`, which puts the PR on the `harm:` line
  for as long as its conflicts ledger row is inside the `--days` window; when the
  red had another cause, do nothing.
- **The dependency lines.** `deps.py week` prints the count line (`deps 7d:`: how long
  work waited and on whom, what a GO refused, what was overridden, what merged out of
  order, what was found late, the false blocks) and a `fail:` line. No count in
  either holds, refuses or wakes anything.
- **A `fail:` line other than `none` is one look per item:** a missed dependency
  (`found-late`) gets its link (`jira link <KEY> --blocked-by <B>`); a
  `false-block` gets its link removed or flipped, and the `LIVE` bullet says so,
  since a removed link drops out of the counts; an `out-of-order` merge gets one
  line on how its GO was written (by hand before the predecessor check, by an
  override, or past a check that failed to see it).
- **Record the result** as one `LIVE` bullet: the classes filed or folded, the
  proposals file path, and the two conflicts lines and two dependency lines verbatim. At the second weekly
  conflicts line after S4 (the merge-on-green writer) merged, run the design's
  14-day review (the no-file-holds design's Revisit rule, in the state repo bucket
  under `specs/designs/`).
  A proposal is a request, never a change: a CodeRabbit or
  critic rule goes to the operator, every other target to a chief GO with an
  opus judge.
- **Re-read the board** afterwards: `cadence` must read fresh, since the cadence
  run always writes a proposals file. `restructure seen` only moves when the
  detector filed or commented on a ticket, so it stays stale after a clean run
  that found no recurring class; that is not a failure. A stale `cadence` after a
  clean run is a bug in the run, not a reason to repeat it.

## Daily drift duty

Every tick counts the actionable rows of the open nightly drift issue and prints `drift=<n>` on the TICK line (`tick.sh` header). The first tick of each UTC day that sees a positive count prints one `WAKE drift-actionable <n>`, once per station per UTC day and shared by every chief of the bucket, so a chief handover does not wake it again. While a drift worker of the day is in the fleet manifest or a drift PR of the day is open, the wake is held and `<inbox>.wait.drift.held` says `held-by <label|PR>` (`chief-wait.sh` header).
On that wake, dispatch one small worker for those rows, unless a drift worker is already out, whatever its date: then dispatch nothing; its WRAPPED leaves the rest for the next wake. The rows stand in the open issue
(`gh issue list --label fork-drift --state open --limit 1 --json body --jq '.[0].body'`): its Needs-update table, and the held rows whose 72 h buffer has cleared. A row that an open Dependabot PR already carries is left out.
The worker follows `.claude/commands/drift-fix.md` and brings one PR per row, one after another, so that one bad update holds up no other. Each branch is named `chore/<row>-drift-<today>`, the handover doc `...-drift-<today>.md`: until the PR is open, the doc name holds the wake, then the branch name does.

| Row | How it goes |
|---|---|
| Skill | GitHub opens one PR per skill at night (`update-proposals.yml`); the worker reads what changed, because our agents obey that text, then closes and reopens the PR to start its checks |
| Copied-in part | one part per PR; the worker reads what changed, for the same reason |
| Our fork | one fork per PR; a conflict is rebased there, never deferred; only a fork the operator holds stays behind |
| Pinned tool, CI image | one tool per PR |
| Station tool | proven on a test VM before its pin lands |
| Row that asks the operator (archive, register) | no PR; one line to the operator |

No row, no wake, no worker.

**Dependabot PRs.** Each one lands alone; no worker folds them together. `WAKE dependabot <prs> oldest=<age>` names the
open ones; it needs no worker by itself. The look for a red main sorts them (`main-red.md`):

- **Green:** they come to the chief as one list. The operator approves them; then the builder of the
  updates runs `gh pr merge <n> --squash --auto` for each, because nothing else merges them. A new version waits three days first.
- **Red:** the builder of the updates gets them once and repairs the cause in a PR of its own; then Dependabot's PR goes on. A PR that cannot go is
  closed with `bash scripts/pr-close.sh close <n> --reason <why>` and its ticket, filed at High or above.
- **A security release younger than 3 days** gets a line in `scripts/ci/release-age-allow.txt` that names the advisory,
  until it is 3 days old.
- **A bump of `.github/ci-image/`** is followed by a PR that pins the rebuilt image's digest.
- **A PR that touches a path in `scripts/ci/core-paths.txt`** goes the core-path route: an emergency Bug if it closes an
  advisory, else a ticket that owes a spec.
