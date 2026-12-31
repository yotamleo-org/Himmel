# Daily station audits

The daily doctor cron calls `python3 scripts/audits/nightly.py --run` after
its own work. The doctor command and computer startup do no scanning.
Run from the primary checkout. On Linux the existing station checks call
`--watch` every quarter hour to check freshness and retry delivery.
On a Mac the daily pass retries. Status also computes age when you open it.

Each installed worker prints a JSON object with `complete` and `count`.
Exit 0 means clear, 1 means findings and 2 means the check is incomplete.
The daily pass stores the private result and the last complete count under
`~/.himmel/state/station-checks/nightly/`. A missing or failed read and
two days without a complete check raise a warning. Each warning carries its
day, so one that lasts is told again. A check that was never set up shows
"not set up" on Status and warns nobody while the daily job runs. Once it was
set up, a lost settings file leaves it incomplete and it warns. The cadence sender
uses the registered primary T3 chief for this origin. If none is available,
the notice stays pending. After a later daily pass it says how many checks had
a warning nobody received, and the last three such reports are kept beside the
current one as `<name>.missed-<date>.json`. Status shows only counts, health
and the name of the full list, and warns when an installed check's report or
the whole `nightly` folder is gone. No phone fallback.

## Dropped work

Create `~/.himmel/dropped-work.json` with a `status` directory and a
`roles` object. Each key is a stable role name and each value a list of
current T3 holder IDs. An empty list declares a standing role without T3,
for example on a single machine. A bound role needs a live holder.
`stale_hours` defaults to one day. Only the daily pass saves since when a next
step has stood; manual runs read that and do not advance it.

```json
{"status":"~/private/status","roles":{"Review":["example-holder"],"Build":[]}}
```

The status directory holds the work list in `ledger/ledger.jsonl`, and
two tables with headers under `state/`. In `open-prs.tsv` use `pr`, `head`
(at least eight digits of the object ID) and `who` (role). In
`finished-branches.tsv` use `rows`, `head` (full ID), `finished` and `next`.
Keep the headers even with no rows. The live pull requests come from GitHub.
A ledger line has `id`, `state` (`open`, `running`, `waiting`, `done` or
`letgo`), `owner` (role), `where`, `next` and `ts` in Unix seconds. A
finished branch counts when `finished` is `yes`.
A missing table is an incomplete read. For waiting rows the first pass
uses the row timestamp. Later passes track the next step itself by row
or finished head, so a table rewrite does not reset its age.

Run `python3 scripts/audits/dropped-work.py` for the current count. Each
complete run, including a manual one, replaces the private list at
`~/.himmel/state/station-checks/nightly/dropped-work-all.txt`. Incomplete
runs write `dropped-work-partial.txt` beside it and leave that list intact.
Each kind (working copies, missing work, unowned, stalled, unreferenced
commits) shows its total, how many lines were absent from the last complete
list and the first twenty locations, new ones first. Without a previous
list all findings count as new. Status and the chief's notice show the
overall total and new counts by kind.

The Git check retries a failed `fsck` once. It skips unreferenced commits
with the exact subject and timestamp of a `review-round.sh` comparison base. A listed
worktree whose folder is gone is a finding. Check working copies first. The
comparison uses the fetched origin/main, saved local, remote and Mac refs,
stash, detached and abandoned tips. A tip counts as merged when its tree
merges into main unchanged, or when GitHub lists it in a merged pull request
that was not reverted. Identical tips count once. Unavailable PR ancestry can
leave extra candidates. Ignored files, purged commits and changes on
a machine whose refs were never copied cannot be seen. Nothing is pruned.

## Model usage per merged change

The daily pass includes the fleet report when `~/.himmel/fleet-report.json`
lists the project's Claude recording folders. Include worktrees and only
this project's recordings. For example, a private setup could contain
`{"sources":["~/.claude/projects/*example-project*"]}`.

The latest report covers yesterday in UTC. Each day's row stays in
`~/.himmel/state/fleet-report/YYYY-MM-DD.json`. Read `tokens_per_merge` as
a daily average over first-parent changes on the locally fetched
`origin/main`. It is null if there were no merges or the row names missing
inputs. The totals include work that has yet to merge. Tokens measure
the volume of model input and output.

- `calls` counts distinct Claude calls. Tokens include input, cache reads,
  cache writes and output. Other providers contribute input and output
  from completed T3 turns for the primary checkout. T3 input already
  includes cached tokens. Claude turns in T3 never add tokens a second time.
- The first user message's ROUTE or a T3 thread title identifies the role.
  Readers and reviewers count with judges. Unrecognized work stays in
  `other`. The report saves counts, roles, dates, offsets and hashed
  identifiers. It discards message text and titles.
- A one-minute load above three quarters of the logical CPU count defers
  reading until the next pass. It catches up missed days. Recordings must
  be append-only JSONL with lines no larger than 32 MiB.
- The UTC timestamp determines a call's day. For an undated line the
  audit uses the file's last modification date when it first sees the line,
  capped at yesterday. An unfinished line keeps that day and each observed
  day of growth open. Once the newline arrives, the audit revisits those
  days. A malformed line leaves a permanent gap on its assigned day.
  The next read starts after that line.
