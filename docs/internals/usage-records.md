# Per-ticket usage records

One append-only record per ticket answers "what did it cost and how many review
rounds did it take". It joins two computations that previously lived apart and
is computed once; consumers read the store, never transcript JSONL. A third,
opt-in join (PR and CI facts from `gh`) fails closed by
construction; see "PR/CI join" below.

| Input | Source |
|---|---|
| per-session tokens | `scripts/lib/usage-attribution.sh` output, reused not re-parsed |
| automated review rounds, verdicts, estimated critic tokens | the automated review critic ledger (`scripts/cr/ledger-append.sh`) |
| PR and CI facts (opt-in) | `gh pr list` / `gh run list`, only with `--repo` |

## Commands

```
bash scripts/usage/usage-compute.sh --range PROJ-100..PROJ-120   # append changed records
bash scripts/usage/usage-compute.sh --tickets PROJ-123 --print      # stdout only, no store
bash scripts/usage/usage-read.sh [--ticket KEY] [--all]                # latest per ticket / every version
bash scripts/usage/reread-report.sh --day YYYY-MM-DD [--json]          # cache re-read tokens per session, hour and role
```

See the header of `scripts/usage/reread-report.sh` for its flags; the flags below are `usage-compute.sh`'s.

Flags: `--projects` (default `~/.claude/projects`), `--ledger` (default the
repo's `cr-critic-scores.jsonl`), `--store` (default `~/.himmel/state/usage`,
or `HIMMEL_USAGE_STORE`), `--since`, `--budget-seconds` and `--max-windows` (see "The
build" below), and one selector, `--range` or
`--tickets` (never both). `--range` is `KEY-a..KEY-b` with one key prefix;
`--tickets` is comma-separated `KEY-n` entries and must match at least one
ticket; `--since ""` is rejected. The store is `<store>/records.jsonl`,
outside the tree.

## Join keys

- **Ticket** is the key. A session joins by its custom title starting `KEY-n`;
  an automated review ledger row joins by the `KEY-n` inside its branch name.
- A session whose title contains `console` or `chief` is kind `console`; `judge` is kind
  `judge`; everything else is `leg`.
- A chief spans many tickets, so its title does not name one. Chief
  sessions with no `KEY-n` prefix go to the pseudo-ticket `_chief` as a pool,
  **with no allocation to tickets** (an allocation rule would change every
  ticket's record whenever the range changes). Sessions with no key whose title
  holds neither `console` nor `chief` go to `_unattributed`. A chief titled with a ticket key stays
  under that ticket, in `totals.console`.

## Leg kind

`leg_kind` comes from the session's worker doc, never from words in its title: a session titled `closure` whose doc says `> **Leg kind:** build` is `build`. `usage-compute.sh` looks for `<session name>.md` under `--handover-dir` (default `$HANDOVER_DIR`, searched to six levels, first path in sorted order wins) and reads every kind in one `python3` pass through `gen-briefs.py`'s `writer_keys_of_doc`, which parses the `Leg kind` line. A session with no doc, a doc with no `Leg kind` line, a doc `gen-briefs.py` refuses or no `python3` gets `leg_kind` `null` and counts in `totals.leg` only. A run with no handover dir (no flag, `$HANDOVER_DIR` unset or not a directory) reuses the kinds already stored for each leg name, so it never re-appends a classified record. The field is additive: `schema` stays `1`, and a record's digest changes the first time it is recomputed with the field.

## Record (one JSON object per line, keys sorted)

| Field | Meaning |
|---|---|
| `schema` | `1` |
| `ticket` | `KEY-n`, `_chief` or `_unattributed` |
| `legs[]` | per session: `name`, `kind`, `leg_kind`, `turns`, `input`, `cache_read`, `cache_create`, `output`, `sub_*` (same five for its subagents) |
| `totals.leg`, `totals.console`, `totals.judge` | the same ten counters summed per kind, as separate fields |
| `legs[].leg_kind` | `design`, `build` or `null`. Only a `kind` `leg` session can carry `design` or `build`; every other session is `null`. See [Leg kind](#leg-kind) |
| `totals.design`, `totals.build` | the same ten counters summed over the `leg` sessions whose `leg_kind` is that value. `totals.leg` is unchanged and still holds every `leg` session, so `totals.design` plus `totals.build` is at most `totals.leg` (a `null` leg is in `totals.leg` only) |
| `cr` | `rounds` (distinct reviewed heads), `findings` (count by final verdict after amends; `open` when none), `est_tokens` (the ledger's estimated critic tokens) |
| `digest` | sha256 of the record without this field |

Numbers and ids only: neither `records.jsonl` nor the `phase-cost-state/` directory beside it holds message text or a session title (the state keeps message ids, counters and a class word per transcript). The new schema 2 states, emitted maps and phase-cost rows also hold no title at all; the checkpoint's session names and a ticket record's `legs[].name` are the session titles and stay as they were.

## Phase-cost rows (`kind: "phase-cost"`)

The same run also appends one row per **(day, session, phase, account)** to `records.jsonl`,
the one record a cost view reads. A phase-cost row has **no `ticket`**; readers that
want ticket records skip rows without one (`usage-read.sh` does).

| Field | Meaning |
|---|---|
| `kind` | `phase-cost` |
| `day` | the local day (the station's `TZ`) of the call |
| `session` | the transcript's file name; a subagent's is its `agent-…` id |
| `parent` | the session id a subagent belongs to, else `null` |
| `lane` | `claude` (all models `claude-*`), `codex` (all `gpt-*`), else `other` |
| `class` | `chief`, `worker`, `judge`, `brief-drafter`, `subagent`, `critic`, `release-mgr`, `unknown` |
| `model` | the models of the row's calls, sorted, comma-joined |
| `phase` | see below |
| `account` | the login in use at each call's time: 16 hex, or `unknown` (see "Login on a row") |
| `phase_rule` | `v1`: the rule set of the cost-page audit |
| `role_rule` | `launch-record-v3` on new rows (see "Session roles") |
| `usage_rule` | `final-v2`: each call counts once at its final usage (see "Call state, corrected usage and old states") |
| `calls`, `in`, `out`, `cache_read`, `cc_5m`, `cc_1h` | API calls (a call is one message id, else one request id, else one line, per transcript; a record that was copied from another transcript is no call) and their tokens at each call's final usage |
| `usd` | the calls priced per model from `scripts/lanes/lib/model-prices.tsv`; `null` when no call was priced |
| `mark` | `counted` (the phase is the session's whole class), `derived` (the phase is the last-tool rule), `unpriced` (some call's model has no price row; `usd` covers only the priced calls) |

A model with no price row is never priced as another model: a `gpt-6.1-sol` call is
priced at its own row, an unknown model counts toward `calls` and tokens with no dollars.

**Phase.** A call goes to the phase of the most recent tool call before it (`boot`
before any tool; `compaction` after a compaction boundary until the next tool):
`review`, `ci`, `ticket-filing`, `ticket-read`, `ship`, `tests`, `comms`, `retrieval`,
`vm`, `skill`, `tool-load`, `agent`, else `build`. A `judge`, `critic` or `release-mgr`
session has that one phase; a chief or brief-drafter (and a subagent of a chief) has
`chief-turns`; a subagent of a worker has phase `agent`. All of these are mark `counted`. Classes `graph-eval` and `bots` are not detected yet (class `other`).

**Login on a row.** Each call is stamped with the login whose verdict-ledger interval holds the call's time. The verdict ledger is the preflight's (`--verdict-ledger`, else `$CADENCE_USAGE_LEDGER`, else `~/.himmel/cadence-ledger.jsonl`), read only. Its rows are sorted by time; a run of consecutive rows with one 16-hex `account` is one interval, from its first row to the first row of the next run; the last run is open-ended; a row whose account is `?` ends the run before it and starts no interval. A call before the first interval, inside a `?` run, or with no ledger is `unknown`. A session whose calls span a login switch gets one row per login for the same (day, session, phase). The stamp is fixed when a call is first read; a call counted before this field existed stays `unknown` until its state is rebuilt. The first run after the field lands appends each row once more with `account`. The row's emitted key is `day|session|phase` for `unknown` and `day|session|phase|account` otherwise; readers key on (day, session, phase, account), a row without the field reading as `unknown`.

**Rows are cumulative.** Each run reads every changed transcript from its saved byte offset
(`<store>/phase-cost-state/`, one state file per transcript, named by a checksum of its path, the offset inside it), complete lines only (a last line with no newline waits), and appends a key's row only when
its totals changed; the latest row for a (day, session, phase, account) is the total. What was
emitted is kept per session in `<store>/phase-cost-state/emitted/`, one file per session.
A key that disappears (a class change moved it) is closed with a zero row. A deleted
transcript is no such case: when another transcript of its session changes, the deleted
one's saved state still counts, so a finished day keeps its rows. The whole run
renices itself to 19 and, where `ionice` exists, to the idle io class. `--since` and
the ticket selectors do not apply to phase-cost rows.

**Reading them.** `usage-read.sh --phase-cost` prints the latest row per (day, session,
phase, account), in key order; `--day YYYY-MM-DD` keeps one day, `--all` prints every stored
version in append order. It does not combine with `--ticket`, and without `--phase-cost`
the reader still prints ticket records only. A row the writer closed with zero calls is
still a row; the Cost page (`scripts/config-ui/cost.ts`) drops it. With no
`records.jsonl` at all, the page says the usage store has not been built yet and names
`scripts/usage/usage-compute.sh`, rather than "no data yet".

**Fable by login.** The Cost model's `fable` section (`buildFableByLogin` in `cost.ts`, read from the phase-cost store) has one line per (login, week). The week is the login's own reset: the first `seven_day_reset` in the verdict ledger at or after the row's day that is within 7 days of it. Its dollars are the rows whose every model is Fable; a row mixing Fable with another model is `mixed_*`, never priced as Fable. A run is counted once, as `spare` (its route id names a route-ledger `ask` or `step` row with a `spare` field), `routed` (a ledger row without one) or `unrouted`; `spare_usd` is the Fable dollars of the worker runs on a spare route (a helper's dollars are in `fable_usd` only: no record joins a helper's phase rows to its route row). `used_at_reset` is the last verdict-ledger reading of the login at or before its reset (`fable_used` when the row has it, else `seven_day`). The page reads the same verdict ledger the collector stamped from (`$CADENCE_USAGE_LEDGER`, else the home ledger), so a collector run with a custom `--verdict-ledger` needs that path in `CADENCE_USAGE_LEDGER` for the page too. The section's `reading` is always `null` from the readers (a page read never runs the preflight). The page draws the section.

**What the Cost page's dollars are.** The headline shows recorded usage at list prices, not invoices.
For the selected day (by default the latest day in either source), `daily.usd` adds the Claude
phase total to the T3 Code subtotal. The subtotal skips Claude sessions already priced in the
phase table. The breakdown groups dollars by billing plan, so Gemini on Antigravity appears
under Antigravity. Native Codex and Antigravity usage outside T3 Code is excluded.
The phase table and its shares still use only the collector's Claude transcripts (by default
`$HOME/.claude/projects`).
One more thing is not read, by design: a transcript deeper than
`<slug>/<session>/subagents/` (the workflow agents under `subagents/workflows/`; on the first
station 85 files, 0.06 % of the bytes). And a model with no price row is not priced: an older
model counts toward `calls` and tokens, with `mark` `unpriced` and no dollars; no rate is guessed.
The writer only reads its `--projects` root: every file it writes is under `--store`
(and its scratch directory), so a full-root run can point `--projects` at the live
directory. A call that is repeated with different usage counts once, at its final usage, on
its first day and phase (`usage-read.sh --phase-cost` takes the latest row per key). In every state (data, no data,
no store) the page says so, with `basis` and `coverageNote` in the model, and says
"Collection freshness and completeness unknown": it infers no health from a file's age.
Under the build group, `phase=agent` rows split by class: `build-agent` ("Child sessions")
holds `class=subagent` rows, `build-agent-followup` ("Parent follow-ups after delegation")
holds the others; the group's total and call count are unchanged by the split.

## The build: windows, checkpoint, budget and resume

The first build on a station reads every transcript (43 GB on the first station), so it
runs in windows rather than all at once.

- **A window** is the set of sessions that changed since the last run, grouped by the
  local day of each session's newest file. A session is a top-level transcript plus its
  subagents. The windows run newest day first, so the Cost page has today before history.
  A session that changed is read again in full (`usage-attribution.sh`, unchanged, on a
  scratch root of symlinks to that window's files). Its table rows then replace the
  ones it had, so the ticket totals equal one pass over the whole root.
- **The checkpoint** is `<store>/build-checkpoint.json`. For each session it holds a
  fingerprint of its files (count and total bytes), the per-session table rows, the
  `--since` they were read with, and the last committed window. A different `--since`
  makes every session stale. The rows carry the same session names that the ticket
  records' `legs[]` carry. `pending_legacy` lists the sessions kept pending (below) and
  `pending_legacy_files` counts them.
- **A commit per window.** The window's phase-cost rows, its transcripts' call states
  (`states/`), its sessions' emitted maps (`emitted/`) and the new checkpoint are staged under
  `<store>/.commit.new`, renamed to `.commit`, and then applied in that order: the part of
  the staged rows that `records.jsonl` lacks is appended, then each state file, each
  emitted map and the checkpoint is replaced by copy then rename. An applied commit is
  renamed to `.commit.done` before it is removed, so it is never replayed. A run that finds
  `.commit` applies it first. A kill at any point therefore leaves each row appended once
  or not yet, never twice and never lost, and the resumed store equals an uninterrupted
  run's. A transcript's new state exists only in the commit, so a kill loses at most the
  window in flight, which the next run reads again.
- **The saved state.** A run compares what it computes with what `records.jsonl` already
  holds, and keeps that so it need not read the file again: each ticket's last `digest` in
  the checkpoint (`digests`), each leg name's last stored `leg_kind` there too (`kinds`),
  and the last `route-call` row of each `(session, tool_use_id)`
  in `<store>/route-call-state.json`. The route-call rows have their own file because
  there are many of them and every window rewrites the checkpoint; this file is rewritten
  only when rows are added or it was built again. Both are part of the window commit.
- **When `records.jsonl` is read in full.** `<store>.record-stamp`, beside the store
  folder, holds the size, identity and times of `records.jsonl`, the checkpoint and the
  route state after each commit. A run rebuilds all three maps when the stamp is missing or
  does not match (compaction, an append or a replacement by another writer, a run that
  stopped inside a commit), or when `digests`, `kinds` or `route-call-state.json` is missing
  or not a map of strings. A stamp that cannot be written (the folder above the store is
  read-only) stops no run; a run with no matching stamp then reads the file, and a stamp
  written earlier still counts while the file stays unchanged. A checkpoint that is not
  readable JSON still stops the run. A `--print` run keeps no state, so without a handover
  dir it reads the file for the stored `leg_kind` values.
- **Ticket records** are computed and appended only in the run's last window, once every
  changed session is in. A reader never sees a ticket's partial total. When nothing
  changed, a run still recomputes them, so a new CR ledger row shows up.
- **An unreadable transcript** (a half-written line in the middle of a file, which a
  crashed session leaves for good) does not stop the run. `usage-attribution.sh` still prints
  the table for every readable transcript and exits 2, naming the skipped one. The window
  goes on: the unreadable transcript is left out of its session's ticket totals (a ticket
  whose only transcript is unreadable gets no record, never a guessed one), the phase-cost rows
  are kept (the Node pass skips only the bad line), the run says
  `N session(s) with an unreadable transcript in window <day>`, and the checkpoint lists
  them in `unreadable` with the count in `unreadable_files`. A session whose transcript is
  whole again drops out of the list when it is read next. Any other failure of the
  attribution still stops the run.
- **Budget, resume and one-window mode.** `--budget-seconds`, `--max-windows`, the resume point and the single window of `--print` and `--repo` are in the header of `scripts/usage/usage-compute.sh`; its build loop runs at least one window (a rerun with nothing new reports `0 window(s) to build`) and prints the stop line only when a limit ends the run.

**Stopping a run.** A plain `timeout` (SIGTERM) or Ctrl-C ends the run through its exit
trap, which releases `<store>/.lock`. A cadence caller must use plain `timeout <secs>`,
never `-k` or `-s KILL`. A SIGKILL skips the trap and leaves the lock with the run's pid
in `<store>/.lock/pid`. After 300 s the next run refuses with
`store locked: <path> (owner pid N, not running; remove it with rm -r if no run is active)`.
The lock is never taken over automatically. A lock that `usage-read.sh` holds also
records its pid. A missing or empty pid record appears as `owner unknown`.

**A store written before the windows** has one `phase-cost-state/emitted.json` and no
checkpoint. Its first windowed run reads every session once and appends each phase row
once more with the same values. `usage-read.sh --phase-cost` keeps the latest row per
(day, session, phase) (`scripts/usage/usage-read.sh`, the `reduce` in its jq program),
and the Cost page reads only through it, so the totals do not double. The old
`emitted.json` is left unread.

## Use per ticket (`ticket-use.json`)

`scripts/config-ui/ticket-use.ts` says what the agents of every ticket have used so far. The
hourly station job runs it after its checks, and only when enough of its time is left, so the
checks never wait for it. `--ticket KEY-1` prints one ticket.

- **Source.** The finished turns in T3 Code's store, read by the reader of the Cost page
  (`readT3Turns` in `scripts/config-ui/cost.ts`). So Claude, Codex, Antigravity and every other provider
  are treated the same, and the sum over all tickets plus `no ticket` is the day's total of
  the T3 Code card.
- **Which ticket.** The last ticket the thread named: in a command, a file path, a helper's task
  or a message that names one ticket only. A path such as `<folder>/KEY-1/` counts before a
  ticket in a sentence. Before the first one, the ticket in the thread's title. A turn that
  worked on several tickets is split by the number of its commands for each. What names none
  stays `no ticket`. Only keys of known projects count (the Jira copies on this computer and
  the setting `JIRA_PROJECT_KEY`).
- **Dollars** are list prices, not a bill. A turn whose model has no price counts in
  `unpriced`, one whose provider reports no use in `silent`, never as 0 dollars.
- **Hours with work** are the five-minute blocks in which a command of the ticket started.
- **Store.** Sums only, no text, in `<store>/ticket-use.json`, with the last turn looked at, so the
  next run goes on there. Turns that have not ended, ended in the last quarter of an hour, or
  came when the time was up, are kept by id and looked at again at each run, so none is lost. The
  first run reads 35 days back, in several runs if its time does not suffice (`filling`).
- **Reading.** T3 Code's store is large, so every query goes by key or by index. When T3 Code has
  no index by run that the step knows, it counts nothing and fails with that message.
- **Limits.** A turn counts when it is finished. Sessions that T3 Code did not start are missing.

## Estimates (`ticket-estimates.jsonl`)

`scripts/config-ui/ticket-estimate.ts` runs in the same hourly step, after the use per ticket
is collected. It says what a running ticket will probably use, and how often that was right.

- **Estimate.** One line per ticket, for the moment it had used its first dollar: the middle and a
  range for dollars (list prices, not a bill) and for hours with work. It rests on the last
  30 tickets that were finished before that moment, from the 6th to the 94th of 100; under 20 finished tickets there is none.
  Work on a ticket that was closed before its first dollar gets none either. The program says how
  many running tickets have none. A line is never changed. `at` is the moment it speaks for, `written` the
  moment it was stored; for work from before the first run the two are far apart, but the rule
  and the tickets it may use are the same.
- **Result.** One line at the closing, with the real dollars and hours, or `dropped`. A
  ticket that is opened again gets `reopened`, and its last closing counts.
- **One piece of work.** Tickets that one merge names together count under the first.
- **How often right.** `hitRate` counts the results of the last 30 days: inside the first range, below it and
  above it. Dropped tickets are only a number. Work with a turn that has no price is left
  out of the dollars.
- **Why this rule.** Run backwards over the tickets that one station closed from 3 December 2026 to
  2 January 2027, the dollars of 1,576 of 1,875 were inside the range (84 of 100) and the hours of
  1,492 of 1,883 (79 of 100). The type and the sector of the ticket did not make it better.
  Counting running tickets as "at least so much" made it worse. On a day when many tickets become
  much bigger than the last 30, it is right less often: 67 of 100 for those begun on 30 December.
- **Limits.** The closing comes from the Jira copy on this computer; another tracker gets no estimates yet. The range
  is wide, because tickets differ that much.

## Call state, corrected usage and old states

The phase-cost pass runs in Node: `scripts/usage/phase-call-state.mjs` folds one
transcript's new bytes into that transcript's state. `usage-compute.sh` resolves an
absolute Node (`scripts/lib/resolve-node.sh`: PATH, then the well-known locations, nvm,
fnm) before it takes the lock or writes anything, so a scheduled run with no `PATH` works
and a missing runtime fails closed (exit 1, nothing written), never open.

**State schema 2** (`<store>/phase-cost-state/<key>.json`): `schema`, `off` (the saved
byte offset), `last` (the last-tool cursor), `agg` (`day|phase|account` to `calls, i, o, cr, c5,
c1, nano, unp, models`; `day|phase` in a state written before the account, read as `unknown`), `seen`, `meta`, `role`, `fp`, `refused`, and `copies` once a copied record was left out.
`seen` holds, for each call, its ids, model, normalized counters, the `day|phase|account` of its
first usage (`null` when the call does not count here) and its contribution in integer nanodollars. It holds no message text and no
title. The collector ignores older title classes.

**Final usage.** A call is one message id (else one request id, else one line by byte
offset) per transcript, reduced by `foldUsageCall` in `scripts/lanes/model-price.mjs`. When
a later row repeats the call with other usage, the old contribution is subtracted from
its first `day|phase` key and the new one added there, so a call counts once, on the day
and phase of its first usage, even when the correction arrives after midnight or after
other tools. A decrease wins too; an identical repeat changes nothing. A synthetic model
(`<...>`) with all-zero usage is not a call; a synthetic model with nonzero usage, a
malformed counter or two request ids for one message is refused: the call keeps its first
answer and `refused` counts it. A tool block in a later streaming row still moves the
cursor. Dollars are integer nanodollars from `model-prices.tsv`, never floating sums.

**Copied calls.** When a thread is continued in a new session file, that file starts with the
old records again, and each of them carries a top-level `forkedFrom`. Such a record
is a copy (`scripts/usage/copied-calls.mjs`, the one rule for the
collector, the correction below and `reread-report.sh`):
its call counts in the transcript it was first written to and nowhere else, in the phase-cost
rows, in the ticket totals (main and helper files) and in the `route-call` rows (a copied Agent
or Task call is no new helper call). A copied tool block still moves the last-tool cursor, so
the first new call of the continued file has the right phase. `copies` in the state is the
number of copied records left out; a state without the field has left out none.
Two limits: a call counts nowhere when its original was deleted, or lies outside `--projects`,
before any run read it; and `reread-report.sh` also takes a record with another `sessionId` for a
copy, which the collector and the correction don't.

The first run with that rule writes its day to `<store>/copies-counted-until` (a new store
gets `0000-00-00`). Up to that day the Cost page and the Morning
report warn that a day with Claude work in T3 Code can be too high. The Cost page shows one
day at a time. Its coverage note also applies after that date. Unmarked copies can count twice
until corrected. Calls without IDs and copies in differently named helper files can still
count twice after correction. A call can be missing if the collector never read the original
and all copies moved. Stored helper launches can still include copies in Routing.

After a correction the second line of the marker gives the last day checked.
The Cost page and Morning report omit the warning through that day. A partial
correction leaves the warning on later days. The backup keeps the day comparison
in `comparison.txt` and undo restores the old marker.

**Correcting stored copies.** A store that was filled by a collector without that rule holds
such a call once per file. `scripts/usage/correct-copies.mjs` is run by hand and corrects it:

```bash
node scripts/usage/correct-copies.mjs --store DIR --projects DIR            # print the change per day, write nothing
node scripts/usage/correct-copies.mjs --store DIR --projects DIR --apply    # make the change
node scripts/usage/correct-copies.mjs --store DIR --projects DIR --until 2026-12-23 --apply    # leave later days as they are
node scripts/usage/correct-copies.mjs --store DIR --undo DIR/before-copies-<UTC time>
```

Run `usage-compute.sh` directly before it: a copy may already be stored while the original's
last lines are not yet read, and such a call is decided by name. When the collector reads that
original later, the call counts twice until the correction runs again. So run both once more
afterwards; the correction must then say "nothing to do". When it printed
"calls decided by name: 0", no call that stands in several files is of that kind. It can still miss
one: a copy stored in one file only, whose original the collector hasn't read yet, is not
compared with anything. It counts twice once the original is read, until the correction runs again.
The number speaks of that one run: with `--until` it says nothing about shared copies of later days.

It works from the states, since they outlive their transcripts. A message or request id that
counts in several states keeps one of them: the one whose transcript holds the record without
`forkedFrom`; if several do, a session's own file before a helper's, then the transcript whose
first own call is the earliest, then the older file, then the smaller path; if none does, the state with the smallest name, one without a transcript first.
In the last case the sums are right and the session may be the wrong one; the output counts
these as "decided by name". Such a call takes the largest usage of the states that lose it (the
dearer one when the sums are equal), because the original may have been collected before its last
usage was written. When T3 moves a session file to another folder, the states of its
older places are left out: only the one at the present place counts, or the longest if there is
none yet, and the file is read where it lies now. A state whose rows were closed because its transcript is gone is
left out of all this. A call without any id cannot be matched and stays.
A helper file name that stands under two parents is left out of the correction, and the output
counts those names. When a thread's main file is deleted while one of its helper files stays, the
copies no longer hold its calls.

The corrected totals are appended as new rows (`scripts/usage/phase-emit.jq`, the collector's own
row program) in one staged commit, so a stop leaves the old or the new store, and the next run
of either program finishes a staged commit. Ticket totals follow with the next collector run,
which reads the changed sessions again; a session with no transcript left is not read again. With
`--until`, a session that also holds copied calls of later days, in its own file or a helper's,
keeps its ticket total until a correction with a later `--until` or without one covers those
days, or until the session itself grows. The checkpoint marks it with `ticket_waits` until then, so
that correction finds it even when it takes out no further call. A session that is read again follows the collector's
rule: a copied call whose original no run has read is not in its ticket total, while the day rows
keep the stored one.
`route-call` rows that repeat a helper's tool id in another session are counted in the output and
stay; a copied row whose original was never collected is not among them. `--apply`
first copies the states, the checkpoint and the length of `records.jsonl` to
`<store>/before-copies-<UTC time>/`; `--undo` puts them back as long as the collector has not
written since, also in one staged commit. If it stops before the rows are cut, `usage-compute.sh`
refuses the pending commit until `--undo` runs again. Nothing removes that folder; delete it when
the figures are accepted. Without `--apply` nothing is shown when a collector run wrote meanwhile.

**Old (schema 1) states.** A state with no `schema` field keeps a boolean seen map, which
cannot be reused as contributions; the adapter refuses it with exit 3
(`legacy-state-replay-required`). When a window holds such a unit, `usage-compute.sh`
rebuilds each of its transcripts from byte 0 under schema 2 in that same window, and the
existing cumulative emitter and zero closures turn the difference into rows. A unit that
is not dirty keeps its schema 1 states and rows. This is migration of the units that
change, inside the normal window, `--budget-seconds` and `--max-windows` limits; it is not
a rebuild of the corpus. If a unit's emitted rows name a transcript that is gone (its
parent or a subagent was rotated away), the unit is pending: its states, rows and
checkpoint entry stay as they were, the run goes on with every other unit, and the
checkpoint lists it in `pending_legacy` and counts it in `pending_legacy_files`.

**Session roles.** The collector matches a launch record by session ID and keeps its role.
A helper uses its agent type. The first prompt can still identify a critic or release manager.
A session with no such evidence has an unknown role, even if somebody renames it.
Existing rows keep their old classes until the collector processes those sessions again.
The per-ticket kind and the separate reread report still use titles.

**Reverting this change.** Rows written under it carry `usage_rule` and `role_rule`. The
earlier collector keys `seen` by bare message id and reads `tc`/`ac`, which a schema 2
state does not hold, so after a revert remove `<store>/phase-cost-state/*.json` and
`<store>/build-checkpoint.json` (leave `emitted/` and `records.jsonl`): the earlier
collector then reads every transcript once, as on a first build, and its cumulative rows
replace the latest values.

## PR/CI join (`--repo OWNER/NAME [--gh <executable>]`)

Opt-in: without `--repo` records carry no `pr`/`ci` and nothing calls gh. The
repo is never inferred from the cwd; every call is `gh ... -R OWNER/NAME`. `--gh`
is ONE executable path (default `gh`; a path with a space works, arguments do
not). Real tickets only; `_chief` and `_unattributed` get no `pr`/`ci`.

| Field | Values |
|---|---|
| `pr` | `{state:"none"}` (no PR title names the ticket), or `{state:"found", numbers[], merged, open, closed}` |
| `ci` | `{state:"no-pr"}`, or `{state:"found", runs, completed, secs, basis}` |

A title matches a ticket only on the whole key (`PROJ-90019` is not
`PROJ-9001`). `ci` covers the runs on every matching PR's head branch,
deduped by run id. `secs` sums `updatedAt - startedAt` over **completed** runs,
so queue wait and in-flight runs are excluded; if any completed run lacks
`startedAt`, all use `createdAt` and `basis` says `createdAt` (`none` when no run
completed). "No PR" (`no-pr`) is distinct from a PR with zero runs (`runs:0`).

**Fail closed.** An unknown fact is never stored: gh missing, a non-zero gh
(auth, network, rate limit, a wrong repo), malformed or unexpected JSON, a
100-row truncation, or a negative duration aborts the WHOLE run with exit 1
before anything is appended; the store, and every ticket's previous version,
is untouched and the lock is released. An unknown run status (outside gh's
`queued`, `in_progress`, `completed`, `waiting`, `requested`, `pending`) is
malformed JSON for this purpose. `usage-read.sh` takes the same store lock, so
it never reads a torn last line; on a store the reader cannot write (shared or
read-only) it cannot lock, so it reads lock-free and exits 1 if the file does
not end in a newline.

## Idempotency and append-only

A record has no compute timestamp, so the same inputs give the same bytes. The
compute step appends a ticket's record only when its `digest` differs from that
ticket's latest stored line; older versions stay (`usage-read.sh --all`). A
`--print` rerun is byte-identical. Token counts follow `usage-attribution.sh`
exactly (per-requestId dedup), and a skipped or unreadable transcript makes the
run fail rather than store incomplete totals.

## Per-call export and validator (`scripts/lanes/model-price.mjs`)

One producer, one validator and one loader, so Chief, Review and Build scorers do not each carry their own footer,
price and dedup checks. All of it is read-only: no network, no model call, no store write, no persisted call
warehouse, no title read. Amounts are Claude-transcript list-price equivalents, not invoices.

```bash
node scripts/lanes/model-price.mjs calls --manifest PROJECTION.json      # JSONL: call rows, then ONE footer
node scripts/lanes/model-price.mjs validate-calls --manifest EXPORT_SET.json   # one JSON receipt
```

`calls` takes no other flag (no `--price-as`, no window flag): the window is the manifest's own `since` (inclusive) and
`until` (exclusive), and it filters on each call's `first_timestamp`. It reads exactly the files the projection manifest
declares (`{schema:1, root, timezone:"Europe/Berlin", since, until, files:[{relative_path, bytes, sha256,
provider:"claude", session, parent}]}`; RFC3339 with `Z` or an offset, naming a date that exists). A relative `root` resolves
against the manifest's directory. The caller builds the manifest; nothing is discovered. Refused before any source
is opened: more than 128 files or 512 MiB declared (`manifest-budget`), a malformed manifest, a path that is
absolute, a URI or climbs out (`path-escape`), a duplicate path or `(provider, parent, session)`
(`duplicate-source`, which includes one file declared under two names by a symlink or a hard link), a session name that is not the filename, a child whose directory is not `<parent>/subagents`,
a session id used under two parents (`session-namespace`), a provider other than `claude`.

**Call row** (`kind:"usage-call"`, `schema:1`): `call_id`, `provider`, `session`, `parent`, `first_timestamp`,
`first_model`, `model`, `input`, `output`, `cacheRead`, `cacheWrite5m`, `cacheWrite1h`, `priced`, `usd`, `nano`,
`price_row`, `price_sha256`, `source{manifest_sha256, relative_path, sha256, first_offset, last_offset}`,
`usage_rule:"final-v2"`, `basis:"list-price-equivalent"`.

- Final complete usage wins; `first_timestamp` and `first_model` are the first occurrence's, so a correction that
  arrives after midnight stays on its first day. `--since`/`--until` filter on `first_timestamp`.
- `call_id` is the SHA256 of `["claude", parent, session, key]` where `key` is `m:<message id>`, else `r:<request id>`,
  else `o:<byte offset>`. The file hash is provenance, not identity: appending a later usage row keeps the id. An
  anonymous (`o:`) id holds only while the earlier bytes are unchanged; a changed hash needs a fresh projection.
- `nano` is an integer decimal string, `usd` is `nano / 1e9`. An unknown real model is `priced:false` with `usd`,
  `nano` and `price_row` all `null`; it is never priced at another model's rate. Totals agree with
  `transcripts` to one nanodollar.
- A `<synthetic>`-style pseudo-model with all-zero usage is excluded (`synthetic-zero`); with nonzero usage the export
  is invalid. A newline-terminated, non-blank line that is not JSON is `malformed-line`: the export is invalid and
  prints no rows, because a dropped call must never read as complete (`transcripts` still skips such a line). A last
  line with no newline that is not JSON is the torn line, state `partial`. Every usage record, a later correction
  included, needs an RFC3339 timestamp (`timestamp-invalid` otherwise).
- Rows are sorted by `(first_timestamp, call_id)`.

**Footer** (the last line, exactly one): `state`, `manifest_sha256` (of the manifest's exact bytes), `price_sha256` (of
the price table's rows), `source_scope:"claude-transcripts"`, `excluded_sources`, `timezone`, `since`, `until`,
`selected_files`, `read_files`, `source_bytes`, `selected_calls`, `priced_calls`, `unpriced_calls`, `excluded_calls`,
`usage_rule:"final-v2"` (present even for an empty window), `exclusion_reasons:{"synthetic-zero":N,"outside-window":N}`
(unique keys, so a repeated synthetic row counts once), `errors:[{code, relative_path}]`.

| exit | footer `state` | meaning |
|---|---|---|
| 0 | `complete` | every frozen byte and complete line of every declared file was parsed; unpriced calls may remain |
| 3 | `partial` | a file ends in a torn line (`torn-line`); rows from fully read files are printed |
| 2 | `invalid` | manifest, hash, identity, usage or timestamp refused; no call rows are printed |

The exit code is set only after stdout is fully written, so a cut-short stdout never exits 0.

**Scope-complete is not all-provider coverage.** `complete` says the declared Claude transcripts were read in full. It
says nothing about native Codex or other provider stores (`excluded_sources`), about sessions the caller left out of
the manifest, or about invoices. A consumer states which scope it priced and keeps its own lineage join; a missing
expected child is a manifest-join error, not a silent exclusion. A zero denominator stays INCONCLUSIVE in the scorer.

**Validator.** `validateCallExport(exports, expectedSessions, expectations)` is pure (no I/O, no transcript reread, no
repricing). `validate-calls` reads `EXPORT_SET.json`
(`{schema:1, price_sha256, usage_rule:"final-v2", timezone, exports:[{path, producer_exit_code,
projection_manifest:{path, sha256}}], expected_sessions:[{provider:"claude", parent, session}]}`) through
`loadExportSet(path)`, which alone owns the carrier rules: every declared path must be a regular file whose canonical
path stays inside the EXPORT_SET.json directory (no URI, no escaping symlink, no duplicate canonical path, no
duplicate expected session). A handled failure throws `CallExportLoadError` (`exitCode 2`, `.detail` one of
`missing|unreadable|malformed|escape|duplicate-path|invalid-declaration`, `.validation` the refused receipt with
reason `export-set-load`). Scorers call `loadExportSet` then `validateCallExport`, or run the CLI; none carries its own
footer, price or dedup validator.

Receipt: `{schema:1, kind:"usage-call-validation", ok, state, reasons, price_sha256, usage_rule, timezone,
manifest_sha256[], selected_calls, priced_calls, unpriced_calls, complete_sessions[], call_ids_sha256}`. Exit 0
`complete`, 3 `inconclusive`, 2 `invalid`. A refusal reports counts of what was parsed as diagnostics only, never as a
denominator, and nulls `price_sha256`, `usage_rule`, `timezone` and `call_ids_sha256`.

| state | reasons |
|---|---|
| inconclusive | `footer-missing`, `parse-incomplete` (a torn suffix), `producer-exit` (nonzero, or not matching the footer state), `source-incomplete` (a `partial` or `invalid` footer), `missing-session`, `unpriced` |
| invalid | `footer-shape` (more than one footer, or not last), `duplicate-call`, `duplicate-source`, `manifest-mismatch` (a wrong hash, or a manifest the producer would itself refuse), `source-mismatch`, `price-mismatch`, `usage-rule-mismatch`, `clock-mismatch`, `count-mismatch`, `row-shape`, `export-set-load` |

Two exports with different manifest hashes pass together only when their price hash, usage rule and clock agree and
no call id or source overlaps. A mixed price revision is `price-mismatch`, never a partial sum. A declared source that
was read and holds zero calls is in `complete_sessions`. An EXPORT_SET with `exports: []` has no footer to check, so it is
`inconclusive` with `footer-missing`, never `complete`.

## Route-call rows (`kind: "route-call"`)

The same run appends one row per launched session or helper call to `records.jsonl`, keyed by `session` and `tool_use_id`
(a later row for the same key replaces the earlier one). It sets what was **asked** against what **ran**:

| Field | Meaning |
|---|---|
| `day`, `session`, `tool_use_id` | the day, the session and the helper call's id (empty for the session itself) |
| `call` | `session` or `helper`; `agent_type` names a helper's agent |
| `ask_source` | where the ask came from: `ledger` (the route ledger's ask row), `launch` (the launch line), `call` (the call's own model and effort), `pin` (the agent definition's pin), or `none` |
| `route_id` | the 12-hex route id, or `none` |
| `rule`, `asked_model`, `asked_effort` | the ledger row's rule and the asked model and effort, when known |
| `effective_model`, `effective_effort` | what the transcript shows ran |
| `drift` | `none`, `model`, `effort`, `both`, `unasked` or `unknown`; a call that cannot be joined to its transcript is `unknown`, never no drift |
| `calls`, `calls_over_100k` | read by the cost page when present; the collector does not write them yet |

**The route ledger** is `route-ledger.jsonl` beside `records.jsonl` (override with `HIMMEL_ROUTE_LEDGER`). It is append-only,
one JSON object per line, keyed by `event`: `ask`, `step`, `t3-launch`. Each carries the `route_id` and, where it applies, the
`rule`, `authority`, the asked model, effort and kind, and the `time`. A launch whose `route_id` has no ledger row counts as
no route; launches before the ledger's first row are baseline.

**The launch line** (`launch-record.sh`) carries two route fields, both optional: `route_id=<12 hex>` and
`asked_effort=<effort word>`. The collector joins the launch line to the ledger by `route_id`; the Cost page draws the result
as a table per rule (asked, effective, drift and unknown counts), a steps-by-authority table and the count of launches with no route.

## Consumers

The usage-records epic's readers: the effort model, the tool
re-audit, routing, worker A/B, the
improvement lane, the tracker UI and cost reports. Siblings that
will feed it: PR-body cost aggregation and the automated review loop ledger.

## Limits

`--since` windows session tokens only; automated review stays all-time, so use it
for token questions, not for a stored record you mean to compare across runs.
A whole compute-then-append run holds a `<store>/.lock` directory, so an older
snapshot never publishes after a newer one. A reader waits up to 60 s for it, so a
budget much above that delays the Cost page while a build runs.
`usage-attribution.sh` stops on a transcript it cannot parse, so the window that holds
that transcript is refused, and every later run stops at that window until the file is
readable again. Table parsing assumes session
titles contain no ` | `. Sessions are keyed by title, so distinct sessions
sharing a title merge into one `legs[]` entry. Judge subagents are counted as
`judge`-titled sessions only. An explicit `--projects` or `--ledger` that is
missing or unreadable exits non-zero before anything is written; the default
projects dir and default ledger may be absent (a note on stderr, treated as
empty). `cr.rounds` counts heads with a responding review
(`unavailable` availability rows are not rounds).

## CI minutes (billed beside wall)

`scripts/usage/ci-minutes.sh` is the one writer of `<store>/ci-minutes.jsonl`
(same store as above): one row per Actions run, the run id is the key, so a
second pass over the same window appends nothing for a run it already holds. A
run that was rerun since it was recorded (`gh run rerun`) is listed again with a
higher `run_attempt`; its row is then replaced, never added to, so the run id
stays unique in the file.

```bash
bash scripts/usage/ci-minutes.sh write  --repo OWNER/NAME [--days 7] [--until <iso>] [--store <dir>]
bash scripts/usage/ci-minutes.sh report --repo OWNER/NAME [--days 7] [--until <iso>] [--store <dir>]
```

Row: `{schema, repo, run_id, workflow, created_at, run_attempt, wall_min, billed_min}`.
A row written before `run_attempt` existed counts as attempt 1.
`wall_min` is `run_started_at` to `updated_at` of the run list, which shows the
latest attempt only. `billed_min` is
`GET /repos/{repo}/actions/runs/{id}/timing`, `.billable.<OS>.total_ms` summed
over every OS. A run whose billing answer is absent (HTTP 404/410, or no
`.billable` entry) is stored as the string `"unknown"`, never 0; an answer of 0
ms is a real 0 (this public repo bills 0). Any other gh failure aborts the run
and rows already written stay. `report` prints runs beside the `gh api`
total_count for the window, billed beside wall minutes, and the unknown runs on
their own line (unknowns are left out of the billed sum).

How a rerun is stored: the timing endpoint is cumulative over attempts (checked
on a real `gh run rerun --failed` run: its `jobs` count is the sum of both
attempts' jobs, while `run_duration_ms` is the latest attempt's), so the new
answer already holds the earlier attempt's billed time and is stored whole.
`wall_min` is the latest attempt's wall time, not the sum of attempts.

The runs endpoint returns at most 1,000 rows for a filtered window however large
`total_count` is, and `gh run list --limit` stops there too. The writer pages
each window with `--paginate`, and halves a window whose listing is short of
`total_count` until each half is complete; a single second that holds more than
the API returns fails closed rather than storing a partial window. Cost: one
`timing` call per new run.
