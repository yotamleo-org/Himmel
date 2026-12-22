# scripts/trust — the R0 shadow ledger

An append-only, hash-chained record of approval-shaped decisions. **Zero
behaviour change**: it emits no permission decision, so adding or removing it
moves nothing about how prompts flow. It only records.

## The number this exists to produce

**Approval-interrupts per week.** Nobody currently knows it, and it is the gate
on whether the rest of the trust programme is worth building. Below roughly ten
per week the small version is not the first increment — it is the end state, and
the graduated ladder should never be built.

```sh
node scripts/trust/shadow-ledger.mjs report
node scripts/trust/shadow-ledger.mjs report --days 7 --json
```

`report` refuses to state a weekly rate from a window shorter than a day. A
twenty-minute sample scaled up yields a confident six-figure number that is pure
artefact, and this is the one figure the programme is gated on.

### It also refuses when it cannot prove it was COLLECTING

The observation window runs from the first record to **now**, deliberately —
measuring the spread between the first and last event is biased short at both
ends and inflates the rate. But that means every integrity signal the ledger
owns stays green while the recorder is simply **not running**: the window keeps
growing, the chain stays intact, no drops are recorded, and the published rate
decays smoothly toward zero. A dead collector does not look like a broken
instrument. It looks like good news — and "below ten per week" is the answer
that ends the programme.

So the collector asserts its own liveness. A seventh hook on `SessionStart`
writes one `heartbeat` row per session, carrying the **hook inventory** it found
wired at that moment. Two separate claims, because they fail separately:

| signal | proves | fails when |
|---|---|---|
| the heartbeat row exists | a recorder ran and could write | the hook is unwired, or node cannot spawn |
| `hook_inventory` is complete | the configuration named every verb | `notify` is removed — the ONLY producer of interrupt rows |

`report` publishes a rate only when at least one heartbeat falls inside the
window, every in-window heartbeat carried the full inventory, and no stretch of
the window — including from its start edge, and from the last heartbeat to now —
exceeds the **effective allowance** (below). Otherwise it prints `COLLECTION
UNPROVEN` and publishes nothing.

Two things it deliberately does **not** do:

- **It does not trim the window to fit.** An unproven window is refused whole.
  Capping at the last heartbeat would reintroduce the short-window bias by a
  different door, and that bias pushes the rate up.
- **It does not infer liveness from events.** A quiet week and a dead hook
  produce the same silence; that is the whole defect. A heartbeat proves
  liveness *without* implying activity, which is why it is a distinct row kind.

`HEARTBEAT_MAX_GAP_DAYS` is **7**, and it is a stated choice rather than a
derived one: the published figure is a rate per *week*, so a per-week rate must
not be computed over a window in which the collector went a full week unproven.
Shorter starts refusing on ordinary operator idleness; longer lets a stopped
recorder hide for more than one unit of the quantity being reported. Revisit it
with evidence about real session cadence.

### The allowance is bounded to the window, not just to seven days

The absolute cap above is not sufficient by itself. Adversarial review found —
and a direct probe confirmed — that it lets **one heartbeat anywhere in the
window** certify the whole window, as long as the window is no longer than the
cap: a collector dead for the entire week, with a single full-inventory
heartbeat in its last minute, satisfied `maxGapDays(7) <= HEARTBEAT_MAX_GAP_DAYS(7)`
and published a confident rate — the exact false-low number this instrument
exists to prevent, and the 1-to-7-day range is exactly where it lives during its
first week of operation.

So the allowance actually applied to a window is
`min(HEARTBEAT_MAX_GAP_DAYS, span_days × 0.5)` — no more than **half** the
window may go unaccounted for. A rule that lets the majority of the window go
unproven cannot tell a collecting window apart from a stopped one. For a 7-day
window that means 3.5 unproven days, not 7; the absolute cap only becomes the
binding constraint once the window is 14 days or wider. `report` prints the
effective figure (`allowed_gap_days` in `--json`), not the flat cap, in its
`⚠ COLLECTION` message — an operator told "allowed 7d" while the real bound was
3.5d cannot act on the message.

**`PROVEN` means "not obviously stopped", not "fully covered".** Even sitting
exactly at the limit, a published rate can still be understated by up to **2×**:
the unproven half of the window could hide events the proven half does not. That
residual is inherent to any gap-based liveness check and is stated here rather
than claimed away — treat a proven rate as a floor with a known, bounded error,
not as an exact count.

## Wiring

```sh
himmelctl trust on       # install the hook entries (seven, incl. the heartbeat)
himmelctl trust status   # report what is wired, change nothing
himmelctl trust off      # remove them
```

`himmelctl trust on` targets the settings file of **the project you are standing
in**, not the himmel checkout, and prints that path before it acts. It is
idempotent, converges a duplicate entry to exactly one, repairs a hand-pasted
entry that lost its `timeout` (a command hook with no `timeout` defaults to
**600 s**, not 10), refuses to wire when the recorder is not at the resolved
path, refuses a hook shape it does not recognise rather than destroying it, and
writes atomically against a stale-snapshot check. See
[`wire-trust-hooks.mjs`](wire-trust-hooks.mjs).

**Coexistence.** `scripts/hooks/wire-hook-bash.mjs`, the
other sanctioned writer of this file, checks only the events and entries it owns
(`OWNED_EVENTS`) and ignores the rest, so a trust-wired settings file does not
make it refuse: its `--check` passes on a file with all seven entries wired.
Both writers take the same settings lock (`scripts/lib/settings-lock.mjs`), and
`himmelctl trust off` still restores the file byte for byte.

### By hand, if you would rather not run the command

The live `.claude/settings.json` of a primary checkout or of `$HOME` is
write-protected for agents (`scripts/hooks/block-edit-live-settings.sh`), so an
agent cannot wire this there itself. Add these **seven** entries by hand — three appended to
existing arrays (`PreToolUse`, `PostToolUse`) or added as `Notification`, the
three outcome/permission keys, and the `SessionStart`
heartbeat. Nothing else changes, and each is a
new array element or a new top-level key rather than an edit to an existing one,
so it merges cleanly against in-flight hook-wiring branches.

`PreToolUse` — append at the end of the array:

```json
{
  "matcher": "Bash|Edit|Write|MultiEdit|NotebookEdit",
  "hooks": [
    { "type": "command", "command": "node \"$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs\" pre", "timeout": 10 }
  ]
}
```

`PostToolUse` — append at the end of the array:

```json
{
  "matcher": "Bash|Edit|Write|MultiEdit|NotebookEdit",
  "hooks": [
    { "type": "command", "command": "node \"$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs\" post", "timeout": 10 }
  ]
}
```

`Notification` — a new top-level hook key (settings.json has none today; the
himmel-ops plugin owns the existing Notification hook and is untouched):

```json
"Notification": [
  {
    "hooks": [
      { "type": "command", "command": "node \"$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs\" notify", "timeout": 10 }
    ]
  }
]
```

`PostToolUseFailure`, `PermissionDenied`, `PermissionRequest` — three more new
top-level keys. Without them a failed call and a denied call both
land in `unresolved`, which corrupts the outcome data by construction:

```json
"PostToolUseFailure": [
  {
    "matcher": "Bash|Edit|Write|MultiEdit|NotebookEdit",
    "hooks": [
      { "type": "command", "command": "node \"$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs\" postfail", "timeout": 10 }
    ]
  }
],
"PermissionDenied": [
  {
    "matcher": "Bash|Edit|Write|MultiEdit|NotebookEdit",
    "hooks": [
      { "type": "command", "command": "node \"$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs\" denied", "timeout": 10 }
    ]
  }
],
"PermissionRequest": [
  {
    "hooks": [
      { "type": "command", "command": "node \"$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs\" permreq", "timeout": 10 }
    ]
  }
]
```

`SessionStart` — the collector heartbeat. **No matcher**, so it
fires on every session source (`startup`, `resume`, `clear`, `compact`); a
matcher that misses one produces a gap the report then refuses a rate over.
Append to the array if the key already exists:

```json
"SessionStart": [
  {
    "hooks": [
      { "type": "command", "command": "node \"$CLAUDE_PROJECT_DIR/scripts/trust/shadow-ledger.mjs\" heartbeat", "timeout": 10 }
    ]
  }
]
```

Skip this one and everything still records — but `report` will publish no
weekly rate at all, on purpose. It is the entry whose absence would otherwise be
silent.

**Matchers: two of the three carry one, `PermissionRequest` deliberately does
not.** Verified against the Claude Code hook reference — `PostToolUseFailure`,
`PermissionRequest` and `PermissionDenied` are all tool events whose matcher
filters on tool name, exactly like `PreToolUse`/`PostToolUse`. So `postfail` and
`denied` carry the same matcher as the `PostToolUse` block above. `permreq` is
left unmatched ON PURPOSE: an approval interrupt counts whatever tool raised it,
and that row carries no request payload to classify. The recorder also filters
internally (`postfail`/`denied` record only `RECORDED_TOOLS`), so the matcher is
belt-and-braces there rather than the only guard.

**`PermissionDenied` does NOT mean "every denial".** The hook reference is
explicit that it fires *when a tool call is denied by the auto mode classifier*.
A manual operator denial, a `deny` permission rule, and a `PreToolUse` block do
**not** raise it. The recorded verdict is therefore named
`denied_auto_classifier`, and `report` labels it *AUTO-MODE CLASSIFIER denials
ONLY* — those other denial sources still land in `unresolved`. Naming it plain
`denied` would have been the same mistake this whole ticket is about: a partial
signal wearing a name that reads as complete coverage.

`PermissionRequest` fires when a tool call **needs a permission decision** — and
that is not the same as a human being interrupted. In an armed or otherwise
unattended session the event still fires with nobody present; this programme
measured that directly (W0 probe P5: a hook returning `ask` hung for 902 s on a
dialog no one could answer). So `report` calls the figure permission-request
**events**, never a direct interrupt count — labelling it otherwise would
inflate the gate number exactly in the unattended runs this harness does most.

It is recorded and reported **alongside** the Notification-derived count, not
swapped in as the gate number: two independent estimators of one quantity are
how you find out which is right, and silently switching would replace a measured
figure with an unvalidated one while destroying the comparison that would have
settled it. Collecting both is what makes that decision evidence-based. `permission_mode` is
persisted on the row as the only interactivity-adjacent signal available — it is
**stored, not interpreted**. `by_mode` counts by the stored value and claims nothing
about whether a person was there.

The commands invoke `node` directly rather than `bash`, so they are not exposed
to the Windows bash-resolution failure (bare `bash`
resolving to the system32 WSL stub or the zero-byte WindowsApps alias).
`$CLAUDE_PROJECT_DIR` is quoted, as every existing hook command in
`.claude/settings.json` quotes it: an unquoted expansion word-splits on a
project path containing a space, and the hook then fails open — losing
observations silently, which is the one failure mode a measurement tool must
not have.

`"timeout": 10` is not decoration. A command hook **defaults to 600 seconds**,
so a stalled home-directory syscall in the `PreToolUse` hook would hold every
matching tool call for ten minutes — which would make this a behaviour change,
and the whole claim of the ticket is that it is not one. Ten seconds is well
above the bounded lock budget and well below anything an operator would sit
through.

**What `unresolved` still means.** With all seven entries wired it is a call with no
terminal outcome observed — stranded or crashed. If the failure/denial keys are
NOT pasted, denials and failures fall back into it. The report cannot tell a
wired-and-quiet harness from an unwired one, so its wording keeps both readings.

**When the recorder loses an event, `report` says so.** A failed append is written to
`drops.jsonl` in the folder of the day its row would have gone to, with the row's own
clock reading and its `session_id`; only if that folder cannot be written does it go to
the root `drops.jsonl`. A busy lock is **not** a drop: the event goes to an overflow file.

A window is incomplete when any UTC day it touches has a drop, a damaged, missing or
unreadable file, or an unreadable `drops.jsonl`. Then no weekly rate is shown, and the
report names the days and the largest clean window (`complete with --days N`). Other
windows are not affected. The report never suggests deleting a file: deleting
`drops.jsonl` does not make the lost event exist.

Old rows are judged the same way. A root `drops.jsonl` row counts for the day of its
`ts`; a row without a usable date counts for the days between the dated rows around it
(back without limit if none comes before it); a root `drops.jsonl` that cannot be read
makes every window incomplete. Damage in an old single file counts for the days around
the bad row. Drops older than the oldest kept row are left out of a window that starts
at the first row.

**The residual blind spot, stated rather than papered over.** The drops files live on
the same volume as the rows, so a volume-wide failure (ENOSPC, inode exhaustion, a
permission change) can lose a row and its drop together. A file that exists but cannot
be READ counts as damage and suppresses the rate: unknown must never present as clean.
Set `HIMMEL_TRUST_LEDGER_DIR` to a volume you monitor if this residual matters.

## Where the ledger lives

`~/.claude/himmel/trust/`, overridable with `HIMMEL_TRUST_LEDGER_DIR`. Outside the repo
on purpose: it is machine-local measurement, not source.

```text
days/2026-12-22/
  s-<session>.jsonl                rows of one session on one UTC day, one hash chain
  s-<session>.<pid>-<random>.jsonl overflow, only when the session's lock is busy
  s-<session>.lock
  index.jsonl                      one line per row file, written before the file
  drops.jsonl                      events lost that day
legacy/2026-12-22.jsonl            the old single file, set aside on that day
ledger.jsonl, drops.jsonl          still written by worktrees with the old recorder
prune.stamp                        time of the last clean-up
trimmed.json                       newest day removed by size, or the day an old file went to archive/
archive/                           read only by `report --file`; never changed
```

The day is the UTC date of the row's own `ts`. The session name is the payload's
`session_id` when it matches `[A-Za-z0-9_-]{1,80}`, else `x` plus 16 hex characters of its
hash; a missing id is `none`. Sessions no longer share a lock; when a session's own lock
stays busy for 200 ms the event goes to an overflow file instead of being dropped.

The first row of a file chains to the hash of `himmel-trust-v2`, the day and the file
name, so a file copied or renamed shows as damaged. An edited row, a moved file, a deleted
file (the index names it) and a deleted or damaged index are all seen. Rows cut off the end
of a file, and a whole day folder deleted by hand, are not. This finds accidents, not an
attacker with write access.

### Limits

14 full days plus today, and 1 GB in total over `days/`, `legacy/` and `ledger.jsonl`.
The session-start hook cleans up after its own row, at most once an hour: it sets the old
single file aside (to `legacy/<today>.jsonl`, or to `archive/` when it is above 900 MB),
deletes day folders and legacy files dated more than 14 days back, and if the total is still
above 1 GB deletes the oldest until it is at or below 900 MB. Today's folder is never
deleted. It touches only `days/YYYY-MM-DD` and `legacy/YYYY-MM-DD.jsonl`, never follows a
symlink and never changes `archive/`. `trimmed.json` is written before anything is removed
for size, so a report that reaches a removed day says `TRIMMED` and shows no rate. If the
folder is above 1 GB because of today alone, the report prints `OVER LIMIT`. No window starts
before 00:00 UTC of the day 14 days back.

### Reading

```sh
node scripts/trust/shadow-ledger.mjs report [--days N] [--json] [--session ID[,ID]]
node scripts/trust/shadow-ledger.mjs report --file PATH [--days N] [--json]   # one old-format file; not with --session
node scripts/trust/shadow-ledger.mjs rows --session ID
```

`report` reads one file at a time in 1 MB pieces, so its memory does not grow with file
size. It keeps every earlier `--json` key and adds `by_mode` (counts per stored
`permission_mode`, then per command class; the stored value says nothing about whether a
person was there), `unreadable_files`, `missing_files`, `counts_are_floor`,
`complete_with_days`, `over_limit_bytes`, `data_starts` and `trimmed`. A file that cannot
be read prints its path and system error code, and counts print as `at least N`, or
`unknown` (`null` in JSON) when none could be read. `--session` counts only the named
sessions and publishes no rate. `--file PATH` reads one old-format file, such as one in
`archive/`.

`rows --session ID` prints that session's rows as JSON lines from old and new files, oldest
first. It exits 1, with the reason on stderr, when it finds no row for the session, when the
rows may have been removed early (`TRIMMED`), when a file of the session is damaged, missing
or unreadable, or when a drop with that id or damage in a shared file on a day the session
covers counts against it. It also exits 1 when it throws.

### Old readers

A worktree that has not merged this change keeps writing `ledger.jsonl` and cannot see
`days/`. `tick.sh` runs the `parked-on-prompt.sh` beside it, so a chief whose checkout has
not merged `main` prints `parked=none` for a worker on the new recorder. After the merge,
each live chief's checkout merges `main` before any new worker starts. The report reads
`days/`, `legacy/` and `ledger.jsonl` together; `parked-on-prompt.sh` reads the last row of a
session's files under `days/`, the tail of `ledger.jsonl` and the tails of the two newest
legacy files, and the newest row wins.

## Record shape

| field | meaning |
|---|---|
| `ts` | ISO timestamp |
| `kind` | `request` (PreToolUse) · `outcome` (PostToolUse, PostToolUseFailure, PermissionDenied) · `notification` (Notification) · `permission_request` (PermissionRequest) · `heartbeat` (SessionStart) |
| `ref` | joins a request to its outcome — the harness's `tool_use_id`, or a `d:`-prefixed derived hash when absent |
| `class` | verb × target-pattern, e.g. `bash:git push`, `write:.sh` |
| `target` / `target_hash` | coarse handle + sha256 of the full request |
| `requester_lane` / `lane_config_hash` | who asked, under which lane registry |
| `shadow_verdict` | the blind verdict — `allow` · `deny` · `abstain` |
| `actual_verdict` | `null` on the `request` row, which is never rewritten; the later `outcome` row (same `ref`) carries `executed`, `executed_failed` or `denied_auto_classifier` |
| `session_id` / `tool` / `permission_mode` / `source` | the session; the tool name (`request`, `permission_request`); the mode the request ran under (`request`, `permission_request`); the start source (`heartbeat`) |
| `notification_type` | recorded verbatim; classified at report time, not here |
| `hook_inventory` | heartbeat only — which ledger verbs were WIRED at session start; `null` when no settings file could be read |
| `prev_hash` / `hash` | the chain |

Commands and file contents are **not** stored — only the coarse class and a
hash. A ledger that holds transcripts becomes an unread lake; this one holds
decisions and outcomes and points at sessions.

The subcommand half of a Bash class is kept only when the token itself is a
**known subcommand of a known family** (`git push`, `npm run`, `docker build`).
Validating the family is not enough: runner commands like `node`, `npx`, `bun`
and `dotnet` take a path or a package as their second token, so
`npx https://alice:TOKEN@github.com/acme/x` would have persisted a whole
credential-bearing URL. Validating the token means an unrecognised word — which
is exactly where secrets live — is always dropped. Runner families are absent
from the table entirely, and leading `VAR=val` assignments are stripped for the
same reason.

`report` also refuses to publish a rate over a **damaged ledger**. It counts
unreadable rows (an unterminated *final* line is a normal in-flight append; any
other is real damage) and verifies every chain link, because silently skipping a
torn row and then printing a confident number yields a plausible, understated
result with nothing to signal it. This is the read path using the chain, not
the standalone verification tooling the ticket defers — it is what makes that
deferral safe.

## Four things not to get wrong

**1. Blind means written before the prompt is routed.** The record is chained
and flushed by the same hook process, before it exits toward the permission
layer. If the operator could see the harness's guess while deciding, any
agreement rate would measure anchoring rather than competence — and the evidence
would be worthless in a way that is invisible when it is worthless. Never move
the write after the decision, and never surface `shadow_verdict` in an
operator-visible string. Note that a hook's `permissionDecisionReason` **is**
rendered verbatim in operator-visible UI; this hook emits no such field.

**2. Never `ask`.** Under `defaultMode: auto` nothing normally prompts, so a
silent hook is harmless — but a hook returning `ask` reintroduces the dialog
auto mode exists to remove, and in an armed session that dialog is unanswerable
and unbounded (measured: 902.5s, still blocked when killed; not an auto-deny).
This hook defers by emitting nothing at all, and a source-text test pins that
`permissionDecision`, `ask` and `hookSpecificOutput` appear nowhere in the file.

**3. Not every notification is an approval interrupt.** Notification also fires
for idle-wait timeouts and elicitation dialogs (see
`scripts/hooks/telegram-notification.sh`, which documents the same surface), so
counting them all would inflate the gate number. The hook records **every**
notification with its type and the classification happens in `report` — because
a hook-side filter fails in the dangerous direction: if the type vocabulary
ever changes, it would silently record nothing and the gate number would read
zero, indistinguishable from a genuinely quiet week. Filtering at report time
means an unrecognised type appears in the `other notifications` breakdown
instead of vanishing, and old rows can be reclassified without re-collecting.

**4. A missing outcome row is not a denial.** A Pre/Post pair alone cannot tell
denied from stranded from crashed, so `report` counts those rows as
`unresolved` and says so, rather than folding them into a denial count. The
`interrupt` rows are what make the gate number directly observable instead of
inferred.

## What the shadow verdict is, and is not

A small deterministic rule engine — **not** a model judgement, because a hook
cannot call a model and must not try. It answers a narrow question: is this
request provably safe, provably refused, or contested? Contested gets `abstain`,
which is the honest answer for exactly the cases a trust ladder would have to
adjudicate.

It deliberately does **not** re-implement `scripts/hooks/auto-approve-safe-bash.sh`.
That hook is the production gate and owns its own edge cases; a second copy here
would drift and the ledger would end up measuring the drift.

So: the **interrupt count is the product**. Agreement rate between shadow and
actual is a secondary output, is dominated by the abstain class, and `report`
prints that caveat next to the number.

## Deliberately deferred

Chain **verification** tooling and keyed signatures. Chained writes are one line
per record and cheap; a verifier is not needed while the threat model is model
drift and confusion rather than an adversary with filesystem access. Signing, if
it ever lands, is done by the launcher/hook process on behalf of the dispatch
identity — never by the agent, whose context is readable and exfiltratable.

Lane attribution is best-effort: no dispatcher exports a lane marker today, so
most rows read `primary`. It improves the day `spawn-*` export `HIMMEL_LANE`;
it is not guessed from cwd, because a worktree does not imply a lane.

## Tests

```sh
node --test "scripts/trust/tests/*.test.mjs"
```
