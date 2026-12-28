# Chief section — the owed ledger

Read on demand from `chief-template.md` `## Standing rules`. What you owe after a
shift (a ticket to file, a proof to run, a ruling to ask for) is a row in
`<bucket>/owed.jsonl`, never only prose in this doc: prose gets folded, trimmed and lost
at a handover; the ledger is carried by the tick, the HANDOFF and the queue fold.

- **Owed means a row.** The moment you say "ticket owed", "proof owed" or "ruling owed",
  write it: `bash <kit>/owe.sh add --bucket <dir of this doc> --chief <letter> --kind ticket|proof|ruling|step --text "<one line>"`.
  It prints the row id (`o1`, `o2`, ...). `--key <KEY>` is for a row that already has one.
- **Close it with what proves it.** `bash <kit>/owe.sh close --bucket <dir> --id <id> --key <key>`:
  a ticket key for a `ticket`, a decision id for a `ruling`. A close without a key is refused. A proof row
  (below) is closed only by its proof, a `validated:<vid>` key or a rewake, never by a bare key. The file is append-only: a close adds a row, nothing is rewritten.
  `owe.sh list --bucket <dir>` prints the open rows (`--all` adds the closed ones).
- **A commit id must be a real commit.** A key of 7-40 hex characters is read as a commit id, and
  `close` refuses it (exit 2) unless a commit object of the checkout that holds `owe.sh` has an id
  starting with the key (a branch or tag named like the key does not count, and an annotated tag's
  own id is not a commit id); copy the sha from `git log`, never type one from memory. A ticket key
  or decision id is not checked.
- **A close that claims a merge says so.** `bash <kit>/owe.sh close --bucket <dir> --id <id> --key <sha> --merged`
  is refused (exit 2) unless the key is a commit reachable from `origin/main` of the checkout that holds
  `owe.sh`: a commit only on a local or abandoned branch, a ticket key or a decision id does not count.
  Run `git fetch origin` first (add `--unshallow` in a shallow checkout), and pass the sha the merge put on `main` (a squash merge has its own).
  A single-branch checkout that tracks another branch needs `git fetch origin refs/heads/main:refs/remotes/origin/main`;
  only the operator, or a session that is not a worker working from a linked worktree, can run that form.
  A later `correct` of that row is not checked against `origin/main`.
- **A wrong close key is corrected, never edited.** `bash <kit>/owe.sh correct --bucket <dir> --id <id> --field key --value <key|sha|decision id> --reason "<one line>"`
  appends one `correct` row for a row that is already closed (exit 1 if it is open or unknown); the
  close row is untouched, the new key follows the same commit check, and `list --all` shows the
  newest correction's value as the row's key. Only the close key can be corrected.
- **A proof result lands on its ticket, where the gate reads it.** A live proof that ran is one
  machine-readable ticket comment tied to its owed row: `PROOF <row-id> PASS|FAIL <YYYY-MM-DD> <artifact>`
  (row id `o<n>`, artifact one word: a path or `doc:line`). Closing a `proof` row (no `action`) needs
  `--proof-result PASS|FAIL --proof-artifact <path|doc:line>` (and `--ticket <KEY>` when the row has no
  key): the close writes that comment itself through `proof-comment.sh`, reads it back, and only then
  appends the close row; a comment that cannot be written or read back exits 5 and the row stays open.
  A `validate-proof` row takes its `outcome` metadata and needs no flags; no other row takes outcome metadata
  on a proof row. A Results bullet
  `PROOF <KEY> <row-id> PASS|FAIL <YYYY-MM-DD> <artifact> [note]` (or `LIVE-PROOF`) written with
  `append-results.sh` in a chief doc is posted to `<KEY>` the same way before it is written (a malformed
  one exits 8, a ticket write that fails exits 9, and neither writes the bullet). **A plan or spec gate that
  waits on a live result names the owed row id, and its check reads `PROOF <row-id>` on the ticket**
  (`jira comments <KEY>`), never free text such as "passed" or a result worded another way. Asked
  "did X run", search `PROOF <row-id>` first.
- **An overtaken proof row closes with its ruling.** A proof that a chief's ruling made pointless is neither a pass nor a
  failure: `bash <kit>/owe.sh close --bucket <dir> --id <oN> --key <KEY> --chief <who ruled> --proof-result OVERTAKEN --ruling "<one line>"`
  (`--ticket <KEY>` when the row has no key; no `--proof-artifact`). Only a chief rules a row overtaken. The close posts
  `PROOF <row-id> OVERTAKEN <YYYY-MM-DD> ruled-by=<who>: <ruling>` on the ticket and writes `proof_result`, `ruling` and
  `ruled_by` into the ledger's close line. It counts as neither PASS nor FAIL and opens no `proof-failed-on-done` row.
  A plan or spec gate that waits for a `PASS` is not satisfied by it. It closes open rows only.
- **A proof row has one rule.** A proof row is `kind proof` with no `action`, or `kind step` with `actor proof`
  (`proof_wake.py is-proof-row`, the one copy). Its close needs `--proof-result` and `--proof-artifact` (or the OVERTAKEN form above), or the key
  `validated:<vid>`, where `<vid>` is a `validate-proof` row of this ledger naming the row in its `owed_refs` (the
  chief's decision discharge). The one exception is `owe.sh close --superseded-by <oM>`, which moves the obligation to the
  newer open row `<oM>` (same key, kind, actor and action); the wrap gate then blocks on that successor. Any other close of a proof row exits 2, and so does a `rewake:` key on any row. `owe.sh add` of
  a proof row discards legacy `due` metadata and refuses a caller-supplied `proof_wake`. A keyed proof without a source PR gets a `now` wake:
  `owe.sh add` marks such a row "run now", and the waiter may launch a worker for it, so do not add one only to tidy the ledger.
- **A wrong owner or text is replaced, in one write.** `bash <kit>/owe.sh replace --bucket <dir> --id <oN> --chief <letter> --text "<one line>" [--metadata <JSON> | --metadata-stdin]`
  appends the new row and the close of the old one (`superseded_by`) together, and prints the new id. The new row keeps the
  key, the kind and every metadata field; `--metadata` lays fields over them and `null` drops one. `actor` may change, but never
  to `proof`. `action` stays; only a step row with none may get `next-step`. The old row's `identity` is not copied, so a
  replayed event still finds the old row and adds nothing. Proof rows are refused: they keep their id, and move only by
  `rewake` or `close --superseded-by`. A row with another action (`notify`, `validate-proof`, ...) is refused too. It takes no
  `--key`, `--kind` or `--identity`. Exit 1: the row is unknown or closed (the message names the successor); 2: refused;
  4: the ledger cannot be read, locked or written. After a refusal nothing is written.
- **Work that waits is a row.** `bash <kit>/owe.sh add --bucket <dir> --chief <name> --kind step --text "<one line>" --metadata '{"ticket":"<KEY>","head":"<commit>","waits_for":"merged:<KEY>","taker":""}'`.
  All four fields go together. `head` is a commit, or `{"path":"<absolute>","sha256":"<64 hex>"}` for a patch. `waits_for` is
  `merged:<KEY>`, `ended:<thread id>` or `word:<who>`. `taker` is a thread id, never a role, and empty when nobody has the
  work. `merge-on-green.sh` prints each open row waiting for a ticket in the PR title after it merges. After a merge
  made another way into this repository's main, run `node scripts/state/merge-waits.mjs --bucket <dir> --pr <number> --title "<title>"`.
  Add `--contract yes` when the first ticket is complete, and `--at "YYYY-MM-DD HH:MM"` (the merge's local time) for a late run.
  Omit `--bucket` to check the imported work list instead. The report lists any other events a row still needs.
  Close the row when somebody takes the work up.
- **An operator row is a prepared step.** The operator sees an item only when its row is ready:

  ```bash
  owe.sh add --bucket <dir> --chief <doc> --kind step --key <KEY> --text "Check that your Telegram work orders reach the chief" \
    --metadata '{"actor":"operator","action":"next-step","due":"2026-12-24","answers":"o1525","capability":"own-account","next_action":"From your Telegram, send ..."}'
  ```

  Ready means `kind step`, `actor operator`, `action next-step`, a `next_action` that says the step in plain words (a command
  or a path is allowed), a `due` date and a `capability` from the table. `answers` is optional: the id of the ledger row the
  step answers, which must still be open. A ready row covers the row it answers, that row's notices and the notices that name
  the ready row's own ticket key, so give the step the `--key` of the row it answers. After a plain close of a row, the step
  that names it is reported with `its question is closed` until you close it too. To take a row over and keep the step, use
  `replace`.

  | Capability | The page says |
  |---|---|
  | `own-account` | Only your own account can do it. |
  | `agents-refused` | Agents are not allowed to run it. |
  | `guard` | It relaxes a guard. |
  | `rule` | It changes a standing rule. |
  | `root` | It needs your password or a protected file. |
  | `protected-branch` | It moves a protected branch. |
  | `paid` | It costs more than the approved limit. |
  | `design` | You asked to see this design. |
  | `your-decision` | You kept this decision for yourself. |

- **Asks outside the ledger are yours to settle.** `bun scripts/config-ui/status-asks.ts` lists the operator's asks that
  have no ledger row. Each one gets a step, or its line, finding or spec is settled. A `pool hold` entry in that list needs
  nothing: the operator has already decided it.
- **A proof that waits is rewoken, not dated.**
  `bash <kit>/owe.sh rewake --bucket <dir> --id <oN> --wake <now|date:YYYY-MM-DD|merged:<KEY>|merges:<n>|run:<workflow file>|load:<n>> --reason "<why it cannot run now>" [--since-sha <sha> --since-ts <iso>] [--expect-text-sha <sha256 of the row text>]`
  closes the row with `rewake:<new id>` and adds its successor carrying `proof_wake` (kind, arg, reason, `since`, `origin_ts`,
  `expires`, `attempt`), under one lock; it prints the new id. Every kind but `now` needs `--since-sha` and `--since-ts`. The five
  kinds a worker may name are `date` (that day, UTC, has come), `merged:<KEY>` (a first-parent commit of `origin/main` after `since.sha`
  names `[<KEY>]`), `merges:<n>` (n PR merges landed on `origin/main` after `since.sha`), `run:<workflow file>` (a completed run of
  `.github/workflows/<file>` on `main` after `since.ts`, at a commit that descends from `since.sha`) and `load:<n>` (the 1-minute load
  average is at least n; a level, read again when the launcher runs, so a load that has fallen by then waits for the next check). Each kind but `now` expires 14 days after the first wake (`origin_ts` is inherited; a window that has ended is
  refused), the reason is not empty, and the third rewake of a chain is the last. Expiry gives a `proof-wake-expired` notice and
  stops nothing: a late event still fires. A replay prints the same id and finishes a half rewake; a row already settled another way, or
  already holding a successor of another kind or arg, exits 1. `now` never passes a wrap. New row fields: `proof_wake`, `rewake_of`, `source_pr` (the merge a drained row came from); new events: `proof-staged`,
  `proof-wake-expired`, `proof-launch-failed`, `proof-wake-read-failed`.
- **A fired wake launches its proof worker by code.** `bash <kit>/proof-launch.sh --bucket <dir> --doc <chief doc> --workers-from <manifest>`
  reads `proof_wake.py fired` (a row with a fired wake or a `source_pr` without a wake runs in ledger order. A legacy keyed row with neither stays
  a notice), drops staged rows and rows an open `validate-proof` row names, and for each key with no live worker claims its rows
  (`<state>/proof-launch/<KEY>-<row set>-<attempt>.json`, created exclusively), has `gen-briefs.py` write one read-only `kind: proof`
  brief carrying a `proof-rows: <ids>` line, runs the launcher it wrote and `launch-confirm.sh`, and records `launched`, `refused`
  or `lost`. A run that dies leaves a claim; an old claim is settled from the launch receipts, never relaunched on a guess. A refused or
  lost launch is retried up to three attempts, then one `proof-launch-failed` notice. A launched worker that ended with no
  `validate-proof` row binding its rows is refired. At most 2 launches a run and 6 an hour (`PROOF_LAUNCH_MAX`, `PROOF_LAUNCH_PER_HOUR`;
  an archived claim counts, a refused one does not). `chief-wait.sh` starts it detached after a sweep that printed a
  `DUTY proof-wake <KEY> <ids>` line and every 30 minutes; `CHIEF_WAIT_PROOF_LAUNCH=0` turns that off. The `DUTY proof-wake` line is
  printed only: it never wakes the chief. A staged row gets one open `proof-staged` notice; once that is acknowledged, a new one comes
  seven days later for the same need, or at once when the row needs something else. For an operator or Mac need it also gets one
  `operator-digest` item. The tick carries `proof-escaped=<n>`, `proof-unwoken=<n>` and `proof-dated=<d>/<m>`, each hidden at 0.
- **A merge's proof is judged at the wrap.** `proof_wake.py check` (the `WRAPPED` append in `append-results.sh`, exit 12 or 13, and the
  read-only wrap gate in `wrap-subtree-check.sh`) passes a proof row the merge owns when it ran, holds a live wake of any kind but `now` with a reason
  inside its window, or names a VM, Mac or operator step; it blocks on any other row, on a proof owed line of the PR body with no row (it
  rebuilds it with `pull --rebuild-from-body`, and the row then blocks until run or rewoken), and on an `owed →` phrase naming no owned row id.
  A chief doc is never gated.
- **The tick ages it.** `owed=<n>:<oldest-age>` counts the open rows (hidden at 0; `?` when
  the ledger cannot be read). A `ticket` row with no key after 4 hours (`OWED_STALE_SECS`), and a
  keyed non-proof `step` past its due date, add `ACTION owed-stale=<n>:<ids>`, then one clause per kind naming
  its own ids. A ticket row: file the ticket, then close the row with its key. A step row: do the
  step and close the row with its evidence (a commit sha or a decision id), or re-date it with a new
  `owe.sh add` row and close this one with the decision id. A past-due step stays in the stale count
  and in `owed=` while it is open. The waiter wakes you (`WAKE tick changed=owed`) when that stale
  count rises; closing the row ends it, and proof notices wake separately through `owed-notify`.
- **A wrap that leaves its ticket open writes no owed row.** A `WRAPPED` whose worker doc says
  `Completes ticket: no` (a partial merge or a design worker) adds nothing to the ledger: only a real
  proof, ruling or operator ask is owed. A started ticket with no worker, no
  open PR, no open row and no `queue:` entry is named in the tick's `unowned=<n>:<KEY>,...` field, which
  wakes the waiter.
- **A delivered ticket is a `DELIVERED` drift row.** `status-drift.sh` raises `DELIVERED <KEY> completes|owed-closed`
  when the ticket's newest merge row says the last PR completes it (`completes`), or left only owed steps that
  are all closed in the ledger (`owed-closed`), and nothing open names it: no PR, no owed row other than the
  wrap pair of the worker that shipped that PR, no hold, no live owner, no unresolved `FAIL` proof since the merge (a later `PASS` of the same proof row clears it). The row
  reaches focus-state as `delivered=<n>:<KEY>,...` beside `stale=`. It is a wake, never a close: after a `PROOF
  ... PASS` (or a `PROOF VERDICT CLOSE`) since the merge, close the ticket (rule 26a); with none, the row names
  the proof to run first. To keep the ticket open, add an owed row naming it or hold it. The pass runs in the
  FOCUS refresh and shows on the Board and in `sdrift=`; the tick's `delivered=` wake follows once the tick
  reads that line. A hand run reads the ledger under
  `<handover root>/<slug>/<repo>`, or the directory `--owed-bucket <dir>` names (the refresh passes the chief
  doc's). A missing or unreadable ledger is a `HEALTH` row, never an empty ledger.
- **The handover keeps it.** `chief.sh next` refuses (exit 9) while a `ticket` row has no key
  after one shift (`OWED_SHIFT_SECS`, default 21600 = 6 h, the queue lock's TTL), naming each row.
  File the ticket and close the row, then retry. The HANDOFF gets an `## Owed` section listing
  every open row: the successor starts with all of them.
- **The fold never moves it.** An older `queue:` segment that contains `owed`, `HOLD` or
  `to file` stays on the live `queue:` line; only plain segments go to the chief-history file.
- **The Shift list and your asks must agree.** `bash <kit>/waiting-ask-drift.sh --doc <this doc>` prints
  one line per open operator row with no delivered `OWED <key>` ask (the key is the row id or its ticket
  key; a ticket key a closed row also carried is used up, so a new row with it needs an ask keyed by its
  own id), and one per delivered ask whose key names no open operator row (an ask keyed to a closed row
  or a used-up key is skipped). After a `replace` or a supersede, an ask for the old id or its ticket key
  counts for the new row; if the instructions changed, send the ask again under the new id, because this check cannot
  see that. Then it prints `waiting-not-ready <id> <ticket> <what is missing>` for each
  operator item that is not ready, notices included: all notices of one source are one item, named by the
  source. Fill the gap with `replace`, or close the row. A row that a ready row covers is in neither line,
  because the step's own row is the one to ask about. It prints nothing and exits 0 when there is nothing
  to report, 1 on drift or a row that is not ready, 2 on an unreadable input or a `--bucket` that is not a
  directory. `chief-wait.sh` runs it on every tick and wakes
  `WAKE waiting-ask-drift <ids>` when it exits 1 (the same ids wake again after `CHIEF_WAIT_ASKDRIFT_REWAKE_MIN`,
  default 60 minutes, while the drift stays; a chief with no `owed.jsonl` beside its doc has no list to
  compare and gets no wake); a chief running as a T3 thread without the waiter does not get that
  wake, so run it before you tell the operator nothing is waiting on them.

A wrapped proof worker whose recommendation is `CLOSE` records a `kind: proof`,
`action: validate-proof`, `actor: chief` obligation before worker-event cleanup or
direct/sweep close. A `KEEP` or `unknown` recommendation (an artifact conflict included)
writes no row and prints `PROOF-NOT-RECORDED <KEY> recommendation=<value>`: the
`PROOF VERDICT` comment on the ticket and the still-open proof rows are the record.
A writer failure refuses cleanup (direct close exit 9); `--check` and recorder
`--dry-run` write nothing. The shared
`proof-validate.py --bucket <dir> --doc <worker doc>` only records observations.
`CLOSE` and `KEEP` are worker recommendations; `validation: pending` never authorizes
a Jira transition or discharges the action. Coverage, positive controls and candidate
ancestry remain chief work, even when every observed row says MET.

`owe.sh add` accepts `--identity <64 lowercase hex sha256>` and `--metadata <JSON>`.
Alternatively, `--metadata-stdin` reads one JSON value of at most 1 MiB (including
its compact ASCII encoding); it is mutually exclusive with `--metadata`. Metadata
passes to jq through stdin, so a large observation never occupies one OS argument.
The existing flock serializes lookup/append; file and directory fsync precede the
response. An identical identity returns its original id, even after closure. Existing
six-column `list` output stays unchanged; `list --json [--all]` returns an array with
additive metadata and a `closed` boolean. Allowed metadata fields are `actor`, `action`,
`validation`, `source_doc`, `source_label`, `evidence_path`, `evidence_hash`,
`requirements_digest`, `original_requirements_digest`, `binding`, `recommendation`,
`issues`, `proof_rows`, `executed_shas`, `required_shas`, `next_action`, `wake`, `answers`,
`capability`, `source_id`, `due`, and
`evidence_records` (multiple artifact paths with their full sha256 when readable),
and `observation_counts` (per observation field: nonnegative integer `total`,
`omitted`, `truncated_chars`, with omitted no greater than total).
Each proof result records one action per covered ticket, including multiple artifacts;
conflicting artifact recommendations remain unknown with explicit reconciliation.
Unknown fields or invalid types refuse. None of these fields grants authority.

The recorder recognizes the explicit `> **Proof leg:**` header or an actual
WRAPPED proof-key tail, including the event's optional worker/ticket prefix.
Ordinary prose mentioning a proof worker does not create debt. The artifacts are the
`evidence=<path>` values of that tail or message, which name them exactly; with none
declared, every `specs/audits/....md` path the worker document names is read as evidence
by the rule below, so a file that is not the ticket's is judged as its evidence and a
missing or unreadable one refuses the CLOSE.

A covered ticket reads every declared artifact whose file name contains its key and
every one whose name contains none of the declared keys (with one declared ticket,
every declared path); an artifact named only for another declared ticket is read by
that ticket. `artifact-attribution-unvalidated` is set when a covered key has neither
a named nor an unnamed artifact among the declared paths (all of them are then
retained for it; with no path at all, none declared and none named in the worker
document, the flag is not set and `evidence-unreadable` is recorded), and when several
tickets are declared and a ticket reads an unnamed artifact beside one named for it.
It refuses a CLOSE; chief attribution remains pending.

Proof inputs are opened nonblocking and without following a final symlink. The
descriptor must be a regular file no larger than 8 MiB; bounded reads and matching
descriptor/path identity, size and modification/change times must establish one
complete snapshot before hashing. For a CLOSE recommendation, refused, changed, unreadable
or oversize evidence records stable reconciliation debt without an evidence hash; a KEEP or
unknown writes no row. The same text-input
bound applies to the source brief and mirrored requirements. A real writer failure
still prevents cleanup.

Artifact paths and full accepted hashes are retained. Observation previews retain
at most 64 proof rows, 32 issues, 64 executed and 64 required SHA entries; row/issue
strings retain at most 512 characters, and next-action/wake text 1024 characters.
`observation_counts` exposes the original item count and omitted item count, plus
characters removed from retained strings. For scalar text these counts are in
characters. These previews are observations, not semantic coverage; the chief
reads the full hashed artifact. Reconciliation flags precede malformed-row previews.

The recorder hashes actual artifact bytes and each key's mirrored Description DoD
and Proof sections. Requirement identity hashes compact UTF-8 JSON pairs in DoD,
Proof order, retaining body lines, indentation, fences and blank lines; only CRLF
becomes LF. Comments are excluded. It uses the local project mirror (test seam:
`PROOF_MIRROR_DIR`), never refreshes it, and cannot certify live requirement freshness.
An optional exact `requirements-sha256 <KEY>=<full hash>` line in the generated brief
above `## Results` records the original binding; absent/unreadable binding, or a stamp
only the worker wrote (artifact or Results), stays unknown. Matching
stamps mean matching observed bytes, not semantic validation. Optional `required-sha
main=<sha>` or `required-sha station=<sha>` records a candidate basis; main and station
may differ. `next-action: <text>` and `wake: <text>` are carried when supplied.
Missing/unreadable artifacts keep stable reconciliation identities from the originating
doc (label when unavailable), ticket, path and recommendation, without inventing an
evidence hash. Changed real evidence or requirement identity creates separate review work.

Chief decisions use the normal Jira `transition` with `--proof <id>`,
`--proof-bucket <dir>` and `--proof-decision <JSON file>`; see
[proof rows](proof-rows.md). The existing close row and `list --all --json` carry `outcome` with the
bound `identity`, `decision_hash`, `verdict`, actual `status`, `version_pending`
and chief `rationale`, plus exact data-only `decision_json` bytes for later review.
This records a decision, never grants permission. The CLI
reads live requirements before and after the transition; the proof helper checks
hashes and quoted citations but leaves semantic coverage to the chief. KEEP
first appends an idempotent next step with `actor`, `capability` and `wake`. Only non-proof steps require `due`.
The dispatcher reads settled KEEP `source_id` references to the newest validation,
routes code to workers and read-only actions to proof, and retains operator staging.
Pending validation never activates a replacement. The recorder binds exact open
proof-step IDs in `owed_refs`; later steps, including those in the same clock second,
are excluded. Those `actor=proof` steps are discharged only after the chief's
outcome; chief/operator exceptions and later steps remain owned. A confirmed Done
with unstamped version preserves a chief `action=version-reconciliation` step; a confirmed Done
whose DoD/Proof changed before settlement preserves a chief `action=requirements-reconciliation`
step (`actual_status`, old and new digests) and leaves the validation open.

Partial merge `owed → proof by YYYY-MM-DD` steps preserve the actual proof actor
without storing a deadline, list as executable proof rows, and leave the ticket To Do, except
that a ticket already `In Progress` stays `In Progress` while the owner is `proof by`
(`ticket-status.sh`, rule D5d). Chief
steps use the closed list `sign the spec` (or run `sign-launch.sh launch --keys <KEY>`), `sign the GO`, `sign the release`,
`signature`, `chief signature`, `release operator step`, or `station step a worker
is refused`. Code remains `Remaining:` work. Operator staging stays operator-owned.

A partial merge never writes those steps into a chief's ledger itself. `merge-on-green.sh`
appends one row per owed line to the station spool, `<state dir>/owe-spool.jsonl`
(`TICKET_STATUS_STATE_DIR`, default `~/.himmel/state`), with
`owed-events.py spool --key <KEY> --pr <n> --repo <owner/name> --spool <spool>`, and records
the outcome on its MERGED audit line as `owe=`: `none` (no owed line), `spooled:<n>`,
`unread` (the PR body's owed lines could not be read: one `unread` row stands in for them,
due the day before the merge), or `miss:<n|?>:write` (the spool could not be written: the
lines go to stderr and the status log gets an `owe-miss` row for that key and PR). The
next tick of a chief whose doc sits inside the handover root drains the spool: for each row
of its own project it appends a `claim` row naming its bucket, then adds the step to its
ledger under the row's identity, with the draining chief's name on the row. A row
another live bucket has claimed is that chief's; a row already in the ledger only gets its
claim, so re-spooling a PR is safe. Rows never leave the spool on their own.

Before the merge call, `merge-on-green.sh` refuses (exit 26) a partial merge whose owed lines
cannot be recorded: a line holding a unit separator (the ledger refuses it on every drain) or
a due date that is not `YYYY-MM-DD`, a spool or status log it cannot write right now
(`owed-events.py spool --probe` writes nothing), owed lines whose identities cannot be
computed (`spool --identities`), a pre-merge row that did not land, or a missing owed-line
helper in the anchor's `ticket-status.sh`. Nothing has merged then. The pre-merge row keeps the
number of owed lines (`owed_n`) and the identity of each (`owed_ids`), or the identity of the
`unread` row when the lines could not be read.
When the spool write fails after the merge, the run ends with exit 29, not 0: the PR merged,
its owed lines are not in the spool. Re-run the same command on this station, with the same
state dir: a re-run of a merged PR reads the key and contract from its own pre-merge row, and
`spool --if-absent` writes only the rows the spool lacks. The audit line
`OWE-RECONCILED ... owe=<none|spooled:<n>|present|unread>` says what it did, and a further
re-run finds `present`. `unread` means the owed-line reader failed while the spool was
writable; a re-run of such a merge writes the `unread` row if it is absent, and the lines it
can read beside it.

After the write, the re-run looks up every identity the merge recorded
(`owed-events.py spool --missing`). When all of them are in the spool it ends with 0, also when
the body now shows fewer lines or its owed lines cannot be read. When one is missing it ends
with 29 (`OWE-RECONCILE-MISSING`) and says how many: someone changed or removed that line
before it was written. Its text is not stored, so read it in the edit history of the PR body
and add the step by hand. Later re-runs of that PR still end with 29, and nothing waits for
them. When the lines cannot be read and one is missing, the re-run also writes one `unread` row.
A line that was only edited after the merge is written as a new step beside the old one.

A re-run also ends with 29 when it cannot read the status log or the PR body, when the look-up
fails, when the recorded identities do not fit the count, when the anchor lacks a helper it
needs, and when the ledger cannot record a line. A pre-merge row that a later `not-merged` row
of the same repository, key, PR and head follows is left out: that attempt did not merge. When the only
pre-merge row with owed lines for this PR number and head names another repository, the re-run
asks GitHub for that name (`gh api repos/<name> --jq .full_name`). The present name back means
the repository was renamed after the merge: 29, and the message names both. Its own name back,
with its pull request of this number at the same head, means another repository: the row is left
alone. No answer, a third name, or another head: 29, and the message says the name could not be
checked. A row that counted no owed line and holds identities ends
with 29 too. A state folder that is a file, or a link without a target
anywhere on the way to the status log, counts as a status log it cannot read; a state folder
that does not exist yet does not. A pre-merge row of an older version holds no identities: then
lines that cannot be read end with 29, and so does a body that shows fewer owed lines than the
row counted, or none where the row says `remainder=owed` (`OWE-RECONCILE-SHORT`). Two runs at
the same time can leave duplicate spool rows, which the drain ignores.

A spool line the drain cannot read or add prints
`ACTION owed-spool-bad=<line numbers>` (`=file` when the spool itself cannot be read or
locked). `owed-events.py spool --check --spool <spool>` lists the bad lines. Rebuild a lost
row from the PR body: `gh pr view <n> --repo <owner/name> --json body -q .body` piped
through `scripts/lib/pr_remainder.py --owed-lines` into the `spool` call above. Then remove
the bad line with `owed-events.py spool --drop <line> --spool <spool>`, which takes the
spool lock and renames a rewritten copy over the spool, so an interrupted drop leaves it
whole; it is the only way a line leaves the spool.

Tick projects keyed non-proof step dates and readiness reminders into the same owed ledger.
A step expires after its accepted UTC by-date; missing/invalid evidence emits
`ACTION owed-invalid=<source ids>` and never means Done. Keyless ticket filing debt
keeps its existing four-hour clock. A live readiness decision `d` emits
`# readiness-clock <JSON {version,key,stamp,since,age_s}>`. A tick that sees a
decision 24 hours old or older writes one chief reminder for the current 24-hour
interval. A second tick in that interval adds nothing. An interval with no tick
gets no reminder later. Each unchanged ruling has one operator digest item. These
reminders have no dispatch or hold effect.

A past-due step, a step with a missing or invalid date and a ready proof row
get no row of their own (no `step-due`, `step-due-invalid` or `proof-wake`
notice is written; older ones may still be in the ledger). `ACTION owed-notify=<ids>`
names those source rows themselves, so never close one of them as a delivery
acknowledgement: it is the debt. The waiter prints `WAKE owed-actions` for them; its
`<inbox>.wait.notify` file is the only re-wake clock (a new id wakes at once, an
unchanged list again after `CHIEF_WAIT_NOTIFY_REWAKE_MIN`, default 60 minutes). A
woken proof row is launched by code, not by a brief in a pending list: `proof-launch.sh` (below) launches its worker. The
stream service surfaces ready open proofs as `proof-pending` without acknowledging them.
The compatibility field `overdue-proofs` counts all open proofs. Historical `due` fields
affect neither the count nor the queue. Conditional rewakes still use their explicit trigger.
Stream mode stays unactivated pending reconciliation for missing dates on non-proof steps.

Readiness and operator reminders are still notification rows: `kind=ruling`,
`action=notify`, with `actor`, `event` (`readiness-d24h`, `operator-digest`),
`source_id`, `capability` and `wake`; their normal identity prevents reopening after
acknowledgement. Their chief ids join `ACTION owed-notify=`; tick also emits
`ACTION readiness-d24h=<ids>` and one `ACTION operator-digest=<ids>` input. Only these
`action=notify` rows are closed as received. [The event waiter](waiter.md) says how to
close a chief notice. A notice also closes when its source row closes: the next tick closes
it with the key `source-closed:<source id>`. The tick sends no message. In stream mode the waiter's delivery
service sends a digest item and closes it after a Telegram delivery receipt. Stream
mode is off, so send each digest item yourself. Save the row text to a file with an
editor, never paste it into the command, because the shell runs backticks and `$(...)`
in typed text. Then run
`test -s "<text file>" && grep -q '[^[:space:]]' "<text file>" && bun "<repo>/scripts/telegram/chief-route.ts" reply --chief <chief> --owed <id> --doc "<absolute chief doc>" --kind chief-ask operator "$(cat "<text file>")"`,
where `<chief>` is the chief's session name (its inbox file `consoles/<name>.md`). If an empty or whitespace-only send already consumed `--owed <id>` with no receipt, retry the send with a fresh `--owed` value such as `<id>-r1`; `<id>` in the close below stays the row's own id.
It prints `delivered msg=<n>`, where `<n>` is the last part's message id, and writes a
`DELIVERED` bullet in the chief doc. Then run
`bash <kit>/owe.sh close --bucket "<dir of this doc>" --id <id> --key telegram-msg-<n>`. Pending/acknowledged state
survives chief succession in `owed.jsonl`; no parallel queue or attempt history is
introduced.
