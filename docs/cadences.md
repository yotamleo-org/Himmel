# Cadences reference

A **cadence** is a recurring job himmel can schedule on your machine: a crontab entry
(Linux, macOS) that fires a runner on a schedule.
Every cadence is **off until you schedule it**: the install wizard only offers the
ones whose precondition holds, and nothing schedules itself.

The wizard menu is not a hand-written list. It reads
`scripts/himmelctl/lib/cadence-registry.json`, one row per cadence, and a
staleness lint asserts each row's script still exists and still exposes
`arm`, `status` and `disarm`. The table below is generated from that file by
`bash scripts/docs/gen-cadence-table.sh`.

The same file holds a second list, `ownJobs`: every other job, timer and service
of himmel that the installer does not offer. Each row in both lists says what starts
the job, how often, what it reads and writes, which other one does nearly the same,
and what takes it out.

## The common interface

Every cadence script takes the same three verbs:

```bash
bash <script> arm [--time HH:MM] [--force] [--dry-run]
bash <script> status
bash <script> disarm [--dry-run]
```

- `arm` installs the schedule. It refuses to schedule a job twice (`already armed`);
  `--force` replaces the existing entry. `--dry-run` prints what it would register and registers nothing.
- `status` reports whether the job is scheduled, its schedule and its last run.
- `disarm` removes exactly what `arm` added.
- `reconcile-cadence.sh` is the exception: its `arm` replaces its own entry
  and takes only `--interval-min`, and its `disarm` takes no flag.
- Some cadences (`doctor`, the reconcile, failure-review and qmd-quality
  scripts) also accept `run`, one pass, the verb the scheduler calls, so you
  can test the job by hand.

Per-script flags beyond that are in the table. Several cadences also register
themselves with the observability registry so `/himmel-doctor` can warn when a
task silently vanishes.

Schedule the daily qmd refresh **on each computer that runs a qmd server**.
Each computer has its own search index and crontab. Run
`bash scripts/luna/qmd-cadence.sh status` there and, if it reports `not armed`,
choose a time that avoids other long jobs and set it with
`bash scripts/luna/qmd-cadence.sh arm --time HH:MM`.
`/himmel-doctor` warns when the local server is running,
the index is over two days old and no refresh is scheduled.
It also warns when a collection lost more than half of its documents. If you
removed them on purpose, run
`bash scripts/luna/qmd-reindex.sh --accept-sizes` and the warning ends.

## When a cadence fails

A failed run goes through `scripts/luna/cadence-alert.sh`. Where the state database is on, it is kept as one row per cause: what,
how often, since when and who has it. The Status page shows the open ones, and a good run closes them. Paths, numbers and
hashes do not make a new cause, and the same cause is told at most once a day.

- **Telegram** gets what only you can solve or what can lose data: the notes vault cannot be committed, a security finding, a sign-in, a changed settings file, a refused account key, a disk or memory that runs full, a failed backup, a state database that is broken.
- **The chief's inbox** gets one line for every other new cause. It is the file or link `~/.himmel/state/chief-inbox.tsv`; without it Telegram gets these too.
  An alert that gives no cause goes there too, whatever it is about.
- Each check of the doctor is one row, with the number of its findings and the first three. It ends when the next run finds nothing for that check. A new failure in a check that is open already is told too.
- A warning of the doctor stands on the page only, and so does a job of the notes search while that is switched off on purpose.
- For the author of a job: `findings <worker> <doctor-output>` hands over all findings of a run at once and ends those that are gone; it exits 3 where no rows are kept, and then nothing was told. `noted <worker> <reason> <log>` keeps the row of an alert the job has told itself. `CADENCE_ALERT_EACH=1` tells every new reason, for a dated report. A job with its own `CADENCE_ALERT_FILE` keeps no rows.
- `node scripts/state/himmel-state.mjs alert close <id> "<why>"` ends the row of a job you have removed.

Without the state database every failure goes to Telegram, once until the next good run. Only one that gives no cause goes to the chief's inbox, where there is one.

The weekly security audit is told each time it finds something new, also while an earlier finding is still open.

## Registry cadences (offered by the install wizard)

<!-- BEGIN GENERATED cadence-table -->
_Generated from `scripts/himmelctl/lib/cadence-registry.json` by `scripts/docs/gen-cadence-table.sh`. Edit the registry and run `bash scripts/docs/gen-cadence-table.sh`._

| Id | Label | Script | Offered when | What it does |
|---|---|---|---|---|
| `pipeline` | luna pipeline | `scripts/luna/pipeline-cadence.sh` | a vault exists | Daily fetch-health/harvest/synthesize + weekly health runs against the vault. Marked recommended in the registry. `arm --vault <path>` |
| `qmd` | qmd reindex | `scripts/luna/qmd-cadence.sh` | a vault exists | Daily qmd update+embed+completeness assert over every configured collection. Keeps the index from going silently stale |
| `drift-fix` | upstream drift-fix | `scripts/upstreams/drift-fix-cadence.sh` | always | Nightly /drift-fix (bump auto-bumpable pins, open an ordinary PR) + /fork-resync (rebase carried forks, audit-only) — stops at the PR/audit, never merges. Extra flag `--resync-time` |
| `upstream-watch` | upstream PR/issue watch | `scripts/upstreams/upstream-watch-cadence.sh` | always | Daily scan of himmel's open upstream PRs/issues for a delta — no claude session, Telegram-notified only when something changed |
| `security-audit` | weekly security findings audit | `scripts/security/security-audit-cadence.sh` | always | Weekly read-only diff of existing GitHub, Snyk, Arnica and CodeRabbit findings; optional sources skip without scanning or paid calls. No LLM call. `arm --day 0-6 --time HH:MM` (default Monday 07:00). See [setup and sources](#weekly-security-findings-audit) |
| `doctor` | himmel-doctor daily check | `scripts/doctor-cadence.sh` | always | Daily himmel-doctor run from the primary checkout; a FAIL or a new WARN goes to Telegram and the statusline shows the counts — report only, fixes nothing. Cron only (Linux/macOS) |
| `rollup` | weekly roll-up | `scripts/eval/rollup-cadence.sh` | always | Weekly (Monday 06:00 local) velocity, cost and health roll-up that the Fleet Trends tab and the Health page read — git and local scripts only, no claude session, no usage. Runs `weekly-rollup.py write --versions 2` from the primary checkout; its first run back-fills 12 weeks. Also accepts `run` and `arm --day 0-6 --time HH:MM`; Configure shows it as a switch, and Trends says whether it is off or on and not run yet |
| `pull-cadence` | Google Health vitals pull | `scripts/luna-vitals/connectors/pull-cadence.sh` | `GOOGLE_HEALTH_REFRESH_TOKEN` is set | Daily Google Health connector pull to a review artifact — no claude session; only offered once GOOGLE_HEALTH_REFRESH_TOKEN is configured (docs/luna/google-health-connector-setup.md). Setup: [luna/google-health-connector-setup.md](luna/google-health-connector-setup.md) |
| `vault-stall` | vault auto-commit stall watch | `scripts/luna/vault-stall-cadence.sh` | a vault exists | Every 15 min: detect a stalled vault auto-commit, remediate only known-benign pre-commit refusals under handovers/ (shellcheck/check-json exclude, closed-shape gitleaks allowlist), alert on everything else without the secret. Marked VM-proof gated in the registry. Triggers when paths are staged and either the newest commit is older than `VAULT_STALL_MIN` minutes (default 25), or a path that a pass first saw staged that long ago has been in no commit since, so another writer's commit does not hide the stall; the check's own repair commit restarts that wait. Tells the live chief what it repaired. Works alongside the vault sweeper (`vault-sweep-cadence.sh`), which is the vault's committer. `arm --vault <path>` |
| `t3-notes` | session notes from T3 Code | `scripts/luna/t3-notes-cadence.sh` | a vault exists | Every 5 min: write a session note into the vault for each T3 Code thread that finished a turn, whichever agent did the work. Marked recommended in the registry. Reads only projects Himmel is set up in that have a vault; no model call. One note per thread, updated after each turn; sub-agent threads, private folders and threads from before the job was switched on get none |
| `state-pulse` | station state pulse | `scripts/observability/station-state-pulse.sh` | always | Every 15 min: move Himmel's folder to the newest main when it is on main and has no changes (`himmelctl config set station.follow off` stops that), sync the station to main, drain the owed spool, refresh usage, chief load, the Jira copy and the board, and once a day report wrong ticket states and pull requests without an owner; silent on success, a CRITICAL alert on any failed step. User timer, else a cron line |
| `himmel-update` | hourly rebuild after updates | `scripts/himmel-update-cadence.sh` | installed from a git checkout | Hourly: rebuild and restart the built parts a moved checkout left behind; it pulls nothing. systemd user timer, LaunchAgent or cron. Runs `himmel-update.sh --rebuild-stale` (config UI, Jira CLI, marketplace), and rotates `hook-runs.jsonl` daily by rename (8 days plain, gzipped after, 90 days kept; normal updates run the rotation too). A failed run raises `cadence-alert.sh`. Uninstall does not remove it; run `disarm` first |
<!-- END GENERATED cadence-table -->

Before its checks, each `doctor` run reads the API credit and sends one
`cadence:api-credit` alert for each expiry date that is 14 days away or less
with more than a tenth of its grant projected to go unused.

The daily `morning-report` job is retired. If `crontab -l` still shows a
`# HIMMEL-MorningReport` line, delete that line with `crontab -e`. That job also
sent the API credit alert. `doctor` sends it now, so without a scheduled `doctor`
there is no alert: run `bash scripts/doctor-cadence.sh arm`. `himmel-update` names
both as drift while the old line is there.

`history-archive` (`scripts/history/transcript-archive-cadence.sh`) is not one
of the jobs the install wizard offers, and nothing
schedules it for you. `arm --dest <folder> [--older-than <days>] [--time HH:MM]`
installs a daily 03:30 local copy of old session transcripts (it only copies;
no Claude session, no network). It also accepts `run`. `himmel-doctor` warns when
the last successful copy is older than the retention minus the copy age. Setup and the arithmetic:
[setup/session-history.md](setup/session-history.md).

`backlog-reconcile` (`scripts/jira/reconcile-backlog-cadence.sh`) is not one of the jobs
the wizard offers either. It reads himmel's own commits and makes proposals only for a project that has a
`targetStatus` in `scripts/jira/reconcile-config.json` (today `HIMMEL`). Switch it on by hand:
`arm --project <KEY> [--day 0-6] [--time HH:MM] [--limit N]` (default Monday 07:00 local,
10,000 tickets; a run that reaches the limit warns). It runs `reconcile-backlog.mjs --dry-run`,
changes no ticket and calls no model, and writes `reconcile-<date>.jsonl` and `latest.jsonl`
under `~/.himmel/state/reconcile-backlog/`. A failed run keeps the last `latest.jsonl`;
`status` shows the exit code of the last run.

`state-feed` (`scripts/state/state-feed-cadence.sh`) is also not offered by the wizard: it
feeds the Linux station's state database. Every 5 minutes it reads the open pull
requests into `observe.sh --ingest-now`, releases expired date holds
(`hold-auto-release.sh`), looks for new red runs of main, new issues and package updates (`red-main.sh look`),
looks whether the built safety program is at work and runs the Codex reset alert, with no Claude session and no chief tick.
That look (`scripts/himmel/phase-watch.sh look`) tells the chief once when for ten minutes the placed program is not the one main
names, or checks are asked and it answers none. Name a second computer in `~/.himmel/state/phase-watch.hosts`, one ssh host a line, and it is asked too. A pull request
merged since the last run is recorded, and the ticket in its title goes to Done with one
line naming it. It stays open when the text has a line `completes-ticket: no` or
`Remaining: <what is left>`, has a heading `Remaining` with text under it, or says `part of <ticket>`, when it has
another open pull request, or when it carries an operator label; what Jira refuses is tried again on the next run. A failed pull request read is tried once more in the same run; the
alert rings only after `STATE_FEED_ALARM_AFTER` runs in a row without an answer
(default 3; `arm` carries the setting into the runner).
`arm --force` keeps the settings of the runner it replaces when the shell does not name them, and says which
ones it kept; name one with an empty value to take it out.
The same run records the pull requests GitHub reports as merged, with one call, from
30 December 2026 22:08 (Europe/Berlin) on. A pull request that already has a record keeps it;
only a record from GitHub gives way to a later one from the status log, and keeps its merge commit.
A record from before that rule counts as not complete and its text begins with `unknown:`.
The same run copies the work lists into the database's rows, which
the Status page shows (`scripts/state/import-work.mjs`). It does so only where the
handover bucket has `specs/status/work-import.json`, which names the files:
`{"ledger": "ledger/ledger.jsonl", "needs": "yotam-todo.md", "order": "what-hurts-most.md"}`.
An `audits` list adds the pieces of an audit, each a tab-separated file whose folder names the audit:
`"audits": ["../audits/<audit folder>/all.tsv"]`. A later audit is one more entry. An optional `version` column assigns a piece without a ticket to a version.
An audit taken out of that list, or a key taken out of an audit, closes its rows with a reason and they leave
the page; the database keeps their history. While any named audit cannot be read, no row of an audit is closed.
A file with no `audits` list closes none either, and the run fails while audit rows are open; `"audits": []` closes them all.
`"ledger": false` says that nobody keeps the list of open work any more: its rows are closed with a reason, and the
page neither shows nor misses it. A missing `ledger` closes nothing.
Remove that file to stop the copying. A list that is missing or cannot be read keeps the
rows it had and fails the run, so the alert names it. It passes no chief document unless you name one
(`arm --doc <abs path>`), so a retired document is never fed as active. A second
entry runs hourly at :17 (`run-hourly`): it builds the PR list that
`worktree.sh prune` needs and prunes merged worktrees, then refreshes the
`roadmap-plan` search index when it reads stale. A third entry runs every 15
minutes (`run-checks`, `scripts/state/station-checks.sh`): red main, stuck pull
requests, VirtualBox machines with no owner, Google machines running 45
minutes or more and systemd user services whose last run failed (the Status page
shows how many). It only reads, and it deletes, stops, merges and closes
nothing. Each finding goes once to the running chief's T3 thread (the active
primary T3 chief in `chief-target.sh`'s registry, sent with `t3-send.sh`), again
only when it changes or comes back, and a second message says when it is over.
What cannot be sent is kept, tried again, and shown by `himmel-doctor`;
a finding that clears before it could be sent is only logged.

A stuck pull request goes first to the T3 thread that made it. The chief hears of it
only when that thread is settled or gone, or when it is still stuck on the same
version after 60 minutes, and then of all of them in one message. Another trouble on
the same version is no new message, and only a chief who had heard of it is told when
it is over.

A check that cannot be read
three times in a row is a finding of its own. The Google check needs
`GCP_WORKER_PROJECT` set in the shell that runs `arm`, and it cannot tell a
machine in use from a forgotten one, so it names every long-running machine with
its age and labels. It also reads the CI runner project (`GCP_RUNNERS_PROJECT`,
default `himmel-ci`, through `GCP_RUNNERS_SA`) as a check of its own. The
red-main postmortem looks at no more than 3 commits of a red range.
`arm` installs all three entries; a station armed before the
third one needs `arm --force`. A job whose crontab line is commented out is
paused: `arm` leaves it alone and `status` says `paused`.
It takes `run`, `run-hourly`, `run-checks`,
`arm [--every-min 1-59] [--doc PATH] [--force] [--dry-run]`, `status` and
`disarm`. It replaced the station's one-day `himmel-state-soak-8523` timer.

## Weekly security findings audit

`security-audit` reads **existing findings**, never starts a scan, calls a model,
upgrades a subscription or spends a Snyk test. It stays off until scheduled:

```bash
bash scripts/security/security-audit-cadence.sh run
bash scripts/security/security-audit-cadence.sh arm --day 1 --time 07:00 --dry-run
bash scripts/security/security-audit-cadence.sh status
bash scripts/security/security-audit-cadence.sh disarm --dry-run
```

The default is Monday 07:00, local cron time (Linux/macOS). Remove `--dry-run`
only when you intend to change the schedule. `arm --force` replaces its own
entry; other cron entries are preserved. `run --repo owner/name` or
`run --repo /checkout/path` overrides the primary checkout's GitHub origin.
The wizard row and script expose the same `arm`/`status`/`disarm` interface.

| Source | Probe / free-plan behavior |
|---|---|
| GitHub code scanning, Dependabot, secret scanning | Read-only, paginated `gh api` GETs using gh's existing authentication. Missing tools, inaccessible endpoints, disabled scanners and quota failures each print one `SKIP` line. Secret values and alert descriptions are never persisted; only secret type and location are read into the normalized inventory. `SECURITY_AUDIT_GITHUB=off` skips these API reads. |
| Snyk | Reads the latest dated JSON produced by `snyk-scan.sh`, by default in the same state-repo bucket's `specs/security/snyk/`. Override with `SECURITY_AUDIT_SNYK_DIR`. **Does not run Snyk**, even when the report is missing or over quota; the separate scanner (weekly or nightly) owns the 400-test Open Source allowance. A report with only the code part keeps the packages as they were. Snyk Code skips retain their own baseline independently. Fork reports are outside this repository audit. |
| Arnica | Reads `arnica.csv` from the export folder. As checked on 2026-10-30, the [documentation index](https://docs.arnica.io/arnica-documentation/llms.txt), [billing page](https://docs.arnica.io/arnica-documentation/platform-operations/billing.md) and [Swagger entry](https://api.app.arnica.io/swagger) did not establish a free-plan findings-read API contract. No speculative API or paid fallback is used. |
| CodeRabbit | Prefers `coderabbit.csv` from the export folder. Otherwise, its [Deep Scan read API](https://docs.coderabbit.ai/api-reference/security-scans-code-list.md) explicitly supports **all plans** with a non-agentic `security:read` key, unlike the general Enterprise API listing. Set `SECURITY_AUDIT_CODERABBIT_REPO_ID` to the exact Git-provider numeric repository ID. The key is resolved internally via `himmel-secrets get --no-dotenv CODERABBIT_API_KEY`; store it through the keyring, not `.env`. The fixed HTTPS endpoint is GET-only, cursor-paginated and does not follow redirects or start scans. No key in argv, logs, reports or generated runners. `SECURITY_AUDIT_CODERABBIT=off` disables API access, not local exports. |

Exports go in `~/.himmel/security-exports/` (override:
`SECURITY_AUDIT_EXPORT_DIR`). Replace each named file atomically with a complete
export of that source's findings, including the repository field; a header-only
export is an authoritative empty inventory. Both observed CSV shapes are
supported: CodeRabbit's `repository,file,start_line,cwe,category,severity,state`
and Arnica's `Severity,Status,Asset,File,Type` (GitHub blob URLs with `#L` lines).
Only open rows for the chosen repository are included. Repository fields accept
`owner/name`, `github://owner/name#branch`, `https://github.com/owner/name`,
and the observed short repository name. An export containing rows but none for
the chosen repository, or any unknown repository shape, skips with a warning and
retains the baseline; it cannot prove closure. These files are untrusted
data: CSV quoting and multiline fields are parsed without executing content;
descriptions, recommendations and secret payloads are ignored. A deleted,
malformed or inaccessible source **retains its last baseline**, never reports all
its rows closed. Skips are visible in both stdout and the dated report.

State and dated reports default to
`~/.himmel/state/security-audit/<owner>/<repo>/` (override:
`SECURITY_AUDIT_STATE_DIR`, which must not be shared by different repositories).
Reports list new, newly closed and severity-escalated rows with file, line,
category, severity and source. Repeating an unchanged export reports zero new
rows. A complete refreshed source is compared with its previous successful
snapshot, not with a forced fresh scan; the cadence cannot detect vendor changes
until that export/report is refreshed. Concurrent runs on the same state skip.
New High/Critical rows, promotions to those severities, and every new Snyk Code
finding of medium level or higher (the scan reads no lower ones) that is not on
the list of judged findings, notify once through the existing cadence alert/keyring-backed sender; a failed send leaves the baseline
unchanged for retry. Local state/report failures remain errors.

Limit: cross-source deduplication requires the same normalized file, line and
category (for example matching CWE or GHSA IDs); unrelated vendor taxonomies
remain separate rather than guessing equivalence. Upgrade path: explicit
reviewed identifier mappings. The highest observed severity and every reporting
source survive an exact match. No absent source is treated as proof of closure.

`arm` captures only the non-secret configuration above and the PATH and
handover directory at scheduling time; it never schedules the separate Snyk scanner. Runs need Python 3.9+
and Bash, with optional `gh` for GitHub reads.

## Cadences scheduled by hand (not in the wizard)

These have no wizard row; schedule them directly with the same three verbs.

| Script | What it does | Notes |
|---|---|---|
| `scripts/luna/vault-sweep-cadence.sh` | The luna vault's committer: every 10 minutes cron runs the template's `vault-autosync.sh`, which commits the vault through its pre-commit hooks and pushes, with Obsidian closed (no github-sync plugin needed). A refused commit past the stall threshold (45 min) is sent as one line naming hook, file and reason to the live chief's inbox, Telegram only when no chief is live. Single writer: `arm` refuses while `github-sync` is enabled in the vault, and the run and `vault-stall-cadence.sh` share `<git-dir>/vault-writer.lock` | `arm [--vault <path>] [--force] [--dry-run]` (needs `flock`), `run`, `status`, `disarm`. One crontab entry tagged `HIMMEL-VaultSweep` |
| `scripts/handover/reconcile-cadence.sh` | Periodic seat-liveness check: runs `reconcile-workers.sh --report` and orphans only seats whose pid is confirmed dead past the grace window | `arm [--interval-min N]` (default 10; `N` must divide 60). One crontab entry tagged `HIMMEL-ReconcileCadence` |
| `scripts/eval/worker-digest/failure-review-cadence.sh` | Daily failure review: runs the failure router over recorded worker failures and shows what failed. No model is run | **Dry-run by default**: a scheduled run files nothing and calls no Jira. `arm --live` opts in to live routing. `arm [--vault PATH] [--live]` |
| `scripts/cleanup/steering-cull-cadence.sh` | Weekly read-only steering-file cull: runs `/writing-for-agents` (headless `claude -p`, plan mode, Read only, behind `usage-preflight.sh`) over himmel `CLAUDE.md` and `AGENTS.md`, `~/.claude/CLAUDE.md`, `RTK.md` and the memory index. Writes a dated proposal doc and sends one line naming it to the running chief's T3 thread (`scripts/t3/chief-thread.sh`), resolved at run time, so a chief handover never strands it. No running chief, or a message that cannot be sent, raises the shared `cadence-alert.sh` alert instead. Never edits a file | `arm --proposal-dir <dir> [--chief <chief>] [--day 0-6] [--time HH:MM] [--backend claude-cli\|claude-api --api-account A\|B\|C\|D]` (default Monday 07:00). `--chief` is an override that pins one registered chief; omit it normally. `--backend claude-api` runs the call through the API lane (API credit, no `usage-preflight`); a failed lane call alerts on Telegram and may re-run once on the subscription behind the lane's own usage preflight, unless `HIMMEL_API_FALLBACK=off` ([API lane](internals/api-lane.md)); the default stays `claude-cli`. Medium cuts and any live-file cut are counted as escalated; low repo cuts are listed in the doc, not auto-opened as a PR |
| `scripts/luna/clip-relevance-cadence.sh` | Weekly clip-relevance pass: `clip-relevance-collect.py` (no model) gathers the week's evidence clips by `triaged_at`, a sum of the failure-review digests and of the review-critic ledger, minus a seen-ledger; one headless `claude -p` run (on the model `route.mjs ask --kind clip-relevance` names when armed, `--permission-mode dontAsk`, behind `usage-preflight.sh`) follows `.claude/commands/clip-relevance-weekly.md`: at most five himmel changes, each searched in the repo and Jira and marked new, already-done, already-tracked or unchecked (a search that could not run; never rated new). Every candidate comes from an unread clip, so a week with none ends at once with "nothing new" and no search. The run always ends with a note. Writes one note to the state repo under `specs/audits/clip-relevance/` and sends one Telegram message. Files no ticket: Jira is read with `list` and `get` only. Writes reach the note folder and the seen-ledger only (`CLIP_RELEVANCE_SEEN`, else `~/.himmel/state/clip-relevance/seen.tsv`; the ledger path is not a command-line flag). A failed run, an invalid note or an unsent message raises the shared `cadence-alert.sh` alert. About $2 to $4 a run | `arm [--day 0-6] [--time HH:MM] [--note-dir DIR] [--force] [--dry-run]` (default Monday 08:15; needs `JIRA_PROJECT_KEY`), `status`, `disarm`. One crontab entry tagged `HIMMEL-ClipRelevance`. `check <note>` lints a note and prints the message it would send, `note-path` takes the day's note name (an empty file, so two same-day runs never share one). `arm` also fails, naming the tool, when a tool the runner calls does not resolve on its shortened PATH |
| `scripts/security/snyk-scan-cadence.sh` | Weekly or nightly station run of `snyk-scan.sh`: Snyk Open Source (`snyk test --all-projects`) over the primary checkout and Snyk Code over a clean copy of its last commit, JSON plus a short summary written to the state repo under `specs/security/snyk/`. A High or Critical finding, or a failed scan (snyk missing, not authenticated, monthly quota reached), raises the shared `cadence-alert.sh` alert; a clean run clears it. With `arm --nightly` the code is scanned every night and the packages only on `--day`; each run then starts the security findings audit above, which rings once for what is new and rated High or Critical. Before that, `snyk-medium.py` has a second model (the newest Sonnet of the model list, without any tool) read each new medium finding of the code: a harmless one joins the list `snyk-code-triage.tsv` with the reason, the model and the date, through one pull request a day that the program proves to do nothing else; one that the model calls a danger rings like a High one. A finding without an answer for three nights, or a night without a finished scan, is told to the chief. `snyk-scan-cadence.sh list` shows the medium findings on the list, the newest first. `--ticket` names the ticket in that pull request and `--hand-on <program>` what merges it; without a program `gh` does so when the checks are green. `snyk-scan.sh --code-only` leaves out the packages. On the station a monthly test-count ledger refuses a run that would pass the cap; the GitHub workflow starts every run with an empty ledger, so it is bounded only by its cadence times its count. `snyk-scan.sh --forks` (on demand, and on the first Monday of the month in the `snyk-weekly` GitHub workflow with `--no-upstream`, and on any dispatch; not in this station cadence) scans the forks himmel pins (qmd, graphify, claude-hud) at their pinned refs, one report section per fork under `specs/security/snyk/<date>.forks.*`. A station run also scans each tracking fork'"'"'s upstream HEAD and marks each finding fixed upstream or not, but skips any third-party tree (a pinned fork or an upstream HEAD) that holds a gradlew, mvnw, build.gradle*, pom.xml, build.sbt, Package.swift or mix.exs (snyk would run that build tool) and reports the skip. The workflow costs about 16 Open Source tests every Monday for the main scan plus at most 48 for the forks on the first Monday, so at most 112 to 128 of the free 400 in a month; Snyk cannot read `uv.lock`, so those are exported with `uv export` and looked up on osv.dev. Never runs per PR | `arm [--nightly --ticket <key> [--hand-on <program>]] [--day 0-6] [--time HH:MM] [--force] [--dry-run]` (default Monday 06:30), `list`, `status`, `disarm`. Cron only (Linux) |
| `scripts/eval/cache-health-cadence.sh` | Hourly scripted prompt-cache health check (no model, no `claude -p`): `cache-health.py` computes per-role hit rate, write share and compactions from session transcripts, writes `~/.himmel/state/cache-health/metrics.json` ([schema](internals/cache-health.md)), and sends ONE Telegram DM plus one line to the live chief's bridge inbox only when a threshold is crossed (role hit rate more than 3 points under its 7-day baseline, a 1M-token session under 90 %, workers averaging over 4 compactions). One alert per crossing, one recovery message, no repeats. The chief is the newest held `*-chief` queue lock (`queue-lock.sh status --sweep`), looked up at run time; a failed run raises the shared `cadence-alert.sh` alert | `arm [--minute 0-59] [--every-hours 1|2|3|4|6|8|12]` (default minute 7, hourly; the interval must divide 24 so cron keeps an even spacing). One crontab entry tagged `HIMMEL-CacheHealth`; `run --dry-run` prints the metrics and the would-send text without sending |
| `scripts/eval/stability-scorecard.sh` | Daily: first updates the record of review findings ([page](internals/read-and-judged.md#what-they-found-and-what-came-of-it)), then writes the stability scorecard row (no model): measures the last 24 h from `ci-metrics.sh` (CI queue wait p50/p90, failed-job rate, cancelled runner-minute share), failed `CI` runs on main, classifier denials, tickets created on the current version (residuals) and `deferred-escape` tickets (labelled by `scripts/cr/mark-deferred-escape.sh`; the note cell splits them per `class-<id>` and priority), and appends one row per UTC day to `specs/research/stability-scorecard.tsv` in the state repo. A date already recorded is skipped, a failed source reads `unknown` and the run exits 1. `stuck_playbook_hits` is `n/a` (no ledger) | `arm [--hour 0-23] [--minute 0-59]` (default 06:20 daily). One crontab entry tagged `HIMMEL-StabilityScorecard`; the runner exports `HANDOVER_DIR` from the shell that scheduled it |
| `scripts/eval/judge-accuracy/judge-accuracy-cadence.sh` | Weekly judge-accuracy run (no model call, no budget draw): reads PR and main-run state with `gh` from the primary checkout, runs `judge_accuracy.py` (one eval-runs row; new adjudication candidates are queued for a judge-ro call to rule), appends the five-question answer row with `decision-158-answers.py`, and renders the reviewer page with `review-page.py` to `~/.himmel/state/review-page/review-page.md` (`REVIEW_PAGE_FILE` overrides), which the config-ui serves at `GET /api/reviewers`. A failed run raises the shared `cadence-alert.sh` alert; a clean run clears it | `arm --verdicts <dir> [--day 0-6] [--time HH:MM] [--force] [--dry-run]` (default Monday 07:30), `status`, `disarm`. One crontab entry tagged `HIMMEL-JudgeAccuracy` |
| `scripts/eval/guard-fp-cadence.sh` | Weekly guard false-positive eval (no model call, no budget draw): `guard-fp-eval.mjs` reads the hook-chain run logs and the Claude Code transcripts for the last 7 days and applies the Tool health verdict (`GUARD_FP_VERDICT`: refusals, joined refusals, reached-anyway share, and for write guards the no-write-verb share). Per flagged guard it comments on the open ticket naming it, else files one tuning Task (under the epic given to `arm --epic`, else standalone) with the numbers and the 5 most refused command shapes (first command word only, no arguments). Reads logs and writes Jira only; it never edits or relaxes a guard. A failed run raises the shared `cadence-alert.sh` alert; a clean run clears it | `arm [--epic KEY] [--day 0-6] [--time HH:MM] [--force] [--dry-run]` (default Monday 08:00; `arm` needs `JIRA_PROJECT_KEY` set and keeps it in the runner, and a live run without it exits 2 before any Jira call), `status`, `disarm`; `run [--dry-run]` is one pass by hand. One crontab entry tagged `HIMMEL-GuardFpEval`. The skill is `guard-fp-eval` |
| `scripts/eval/guard-refusals-cadence.sh` | Weekly refusal numbers per guard (no model call): `guard-replay.mjs weekly` counts the last 7 days of the hook run logs and prints refusals, runs, rate per 1,000 runs, ceiling and owner (`scripts/eval/guard-ceilings.tsv`), with a warning for guards over their ceiling. Report only: it files nothing and blocks nothing | `arm [--day 0-6] [--time HH:MM] [--dry-run]` (default Monday 08:30; the table goes to `~/.claude/guard-refusals.log`), `status`, `disarm [--dry-run]`, `run`. One crontab entry tagged `HIMMEL-GuardRefusals`. Cron only |
| `scripts/eval/qmd-quality/qmd-quality-cadence.sh` | Weekly qmd retrieval-quality eval; appends metrics and alerts when MRR drops | `arm --golden <file> [--index <file>] [--day 0-6]`. The index snapshot is deleted after every run |
| `scripts/luna/post-merge-cadence.sh` | Every minute, once merges have settled for 90 seconds (10 minutes at most), `post-merge-refresh.sh` updates the himmel search index and embeds every pending collection, with no Claude session (the embed uses the configured embed model, at about the cost of the daily reindex). A busy machine defers a run until 30 minutes after the oldest merge it has not covered; a failed run backs off for up to an hour and alerts as `post-merge-keyword`. Every 30 minutes the same run fetches `origin main` (alert `post-merge-fetch` after 3 failures) and raises `post-merge-stale-jira` when the Jira copy was last synced more than 2 hours ago (only while the row `HIMMEL-JiraMirror` is active). A crontab it cannot read fails the run. The runner moves its log aside once it passes 1 MB, writes no flow rows and raises `post-merge-tick` when a run exits non-zero. Every other collection waits for the `qmd` job above | `on` (keeps the schedule of a row that is already there), `off`, `status`. One crontab entry tagged `HIMMEL-PostMergeRefresh`; runner in `~/.claude/qmd-cadence/`, log in its `post-merge/` folder |
| `scripts/handover/librarian-cadence.sh` | Every-15-minutes run of `librarian.sh`, which moves every unpinned top-level handover file group, old session notes and one-shot auto-arm-status notes into `archive/YYYY-MM/` by `git mv` or rename (never deletes). A failed run raises the shared `cadence-alert.sh` alert; a completed one clears it | `arm [--every-days N] [--apply] [--force] [--dry-run]` (default every 15 minutes, `8,23,38,53 * * * *`; `--every-days N` runs daily at 04:23 every N days), `status`, `disarm`. **Dry run unless scheduled with `--apply`**. One crontab entry tagged `HIMMEL-Librarian` |
| `scripts/vm/vm-maintain-cadence.sh` | Weekly VM maintenance pass: keeps every test VM current, then the station. Linux only (VirtualBox and cron) | `arm [--day 0-6] [--time HH:MM] [--force] [--dry-run]` (default Sunday 03:30), `status`, `disarm`; `run [--vms a,b]` is one pass by hand. One crontab entry tagged `HIMMEL-VmMaintain` |
| `scripts/vm/nightly-machine-tests.sh` | The two real-machine install tests (`test-install-symmetry-vm.sh`, `test-luna-upgrade-vm.sh`) every night at that day's `origin/main`, on a rented test machine lent by the program named when `scripts/vm/nightly-machine-tests.sh` is armed (`--pool`, no default; `--billed` is handed on to it): the commit goes there without its recorded-session test data, a fresh test account is made on the machine, both tests run over ssh against it, and the account is removed. Refuses to test on the computer that starts it. One log per run with commit and result in `~/.himmel/state/nightly-machine-tests/logs/`. A red test, a test that did not run (exit 3 or no machine) and a night without a run (the last seven at most) each add a line to a report there and send one `cadence-alert.sh` alert; a green run at `origin/main` closes them. No Claude session. The pool program's settings must be in order, or the night reads as missing. | `arm --pool <program> [--billed] [--time HH:MM] [--force] [--dry-run]` (default 02:10, the missed-run check 7 hours later), `status`, `disarm`; `run --pool <program> [<commit>]` is one pass by hand. Two crontab entries tagged `HIMMEL-NightlyMachineTests` and `HIMMEL-NightlyMachineTests-Check`. Linux only |
| `scripts/handover/chief-kit/ci-cadence.sh` | Daily station run of `scripts/ci/ledger-drift.sh`, reporting a failure through `cadence-alert.sh`. Its other verbs (`last`, `field`, `review`, `cause`) are the chief tick's reads of the scheduled CI workflows | `arm [--time HH:MM] [--force] [--dry-run]` (default 09:20), `status`, `disarm`. One crontab entry tagged `HIMMEL-LedgerDrift`. Linux only |
| `scripts/ci/daily-suites.sh` | Runs the slow suites of `scripts/ci/full-run-leaves-out.txt` on main, once a day, through the off-box runner you name. Keeps the last result per suite in `~/.himmel/state/daily-suites.tsv`, without any green from before a run that gave no result (unless the job's folders cannot be written; then the old lines stay and the failure is reported), and reports a red, a suite without a result and, six hours after the run time, a suite with no result since that time (one hour of slack for a clock change) through `cadence-alert.sh` | `arm --runner <path> --ticket <key> [--time HH:MM]` (default 02:40, the missed-day check six hours later), `disarm`; `run` and `check` are one pass by hand. Two crontab entries tagged `HIMMEL-DailySuites` and `HIMMEL-DailySuitesCheck`. Linux only |

## Choosing

- Start with `doctor` and `upstream-watch`: report-only, no Claude session, no
  writes outside the state directory.
- Add the vault trio (`pipeline`, `qmd`, `vault-stall`) only if you run a
  companion vault.
- `drift-fix` runs Claude sessions and opens PRs; read its header before
  scheduling.

See also: [setup/updating.md](setup/updating.md) (what `ensure` schedules again),
[configuration.md](configuration.md) (off-switches), and `/pipeline-cadence`
in [commands-catalog.md](commands-catalog.md).
