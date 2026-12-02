#!/usr/bin/env bash
# tick.sh — one wake-up-budgeted chief snapshot.
#
# Default output is exactly one batched line. --verbose renders the same
# snapshot as labelled human-readable lines. Configuration can come from env
# (DOC, TOKEN, WORKERS, HANDOVER_DIR, REPO) or the matching long options below;
# no chief document, token, worker, handover root, or checkout is embedded.
# Relative DOC/WORKERS values resolve under the handover root. When HANDOVER_DIR is
# a global state root, include the bucket prefix (for example <user>/<repo>/...).
#
# PLATFORM GUARD: This chief kit is Linux-only:
# it observes pgrep, atq, /tmp suite locks, and the claudex/konsole lane.
# Bash 3.2-compatible; no associative arrays or mapfile.
set -uo pipefail

# Parameter expansion, not dirname: a PATH-shadowed dirname must not pick
# what is sourced before the seam guard.
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "tick.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/tick.sh || exit 96

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# tick's gh reads (the PR list, the READY file lists) ride the read-only token
# through gh-read.sh; plain gh when the helper is absent.
GH_READ_BIN="$HERE/../../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh

# tick_bound <seconds>: a probe's cap, at most a quarter of what is left of TICK_DEADLINE_SEC (default 90,
# from the tick's start). The waiter kills a tick at 120 s and discards its output, so a slow
# tick must spend its last probes' caps, not lose the worker state. The floor is 1 s because
# `timeout 0` means no timeout.
tick_deadline="${TICK_DEADLINE_SEC:-90}"
case "$tick_deadline" in '' | *[!0-9]*) tick_deadline=90 ;; esac
tick_fast=0
[ "${TICK_FAST:-0}" != 1 ] || tick_fast=1
tick_bound() {
    local left=$((tick_deadline - SECONDS)) quarter
    [ "$left" -ge 1 ] || left=1
    quarter=$((left / 4))
    [ "$quarter" -ge 1 ] || quarter=1
    if [ "$1" -lt "$quarter" ]; then printf '%s\n' "$1"; else printf '%s\n' "$quarter"; fi
}

# tick_detach <cmd...>: start <cmd> with no input or output and print its pid. The tick reaps a
# child that ends while the tick still runs, and a timed tick then counts that child's CPU; the
# job is started by a subshell that exits at once, so init adopts it and the tick never reaps it.
tick_detach() { ( nice -n 10 "$@" </dev/null >/dev/null 2>&1 & printf '%s\n' "$!" ); }

# tick_now_s: the epoch seconds in $tick_now, from the shell's own clock (no fork) when it has one;
# bash 3.2 (macOS /bin/bash) has no printf '%(%s)T', so it falls back to date.
tick_now_s() { printf -v tick_now '%(%s)T' -1 2>/dev/null || tick_now="$(date +%s)"; }  # swallow-ok: a shell without the builtin clock uses date

# tick_section_refresh <base> <min-secs> <script> <args...>: run <script> detached, so the
# waiter's timeout kills the tick's process group and never the refresh, at most once per
# <min-secs> whether it succeeded or not ($base.tried), one at a time per <base> ($base.lock).
# It waits TICK_SECTION_WAIT seconds (default 3) so a fast refresh lands in this tick.
tick_section_refresh() {
    local base="$1" gap="$2" tried wait_s pid end
    shift 2
    mkdir -p "${base%/*}" 2>/dev/null || return 0
    tried="$(stat -c %Y "$base.tried" 2>/dev/null)" || tried=0  # gnu-ok: chief kit is Linux-only; swallow-ok: never tried reads old
    [ $(( $(date +%s) - ${tried:-0} )) -ge "$gap" ] || return 0
    touch "$base.tried"
    pid="$(tick_detach setsid -w flock -n -E 75 "$base.lock" bash -c "$@")"  # prim-ok: nonblocking lock, a per-pid tmp file, only the tick reads the cache; gnu-ok: chief kit is Linux-only
    wait_s="${TICK_SECTION_WAIT:-3}"; case "$wait_s" in '' | *[!0-9]*) wait_s=3 ;; esac
    # The poll forks only its sleep, every 0.25 s: the tick's CPU must not grow with how long a
    # refresh runs, and a loaded runner makes the refresh, and so the poll, run longer.
    tick_now_s
    end=$(( tick_now + wait_s ))
    while kill -0 "$pid" 2>/dev/null && [ "$tick_now" -lt "$end" ]; do sleep 0.25; tick_now_s; done
}

# tick_cache_age <file>: its age in seconds; nothing when it cannot be read.
tick_cache_age() {
    local m
    m="$(stat -c %Y "$1" 2>/dev/null)" || return 0  # gnu-ok: chief kit is Linux-only; swallow-ok: no cache has no age
    printf '%s\n' "$(( $(date +%s) - m ))"
}
tick_wait_gap="${CHIEF_WAIT_INTERVAL:-180}"; case "$tick_wait_gap" in '' | *[!0-9]*) tick_wait_gap=180 ;; esac
tick_wait_gap=$((10#$tick_wait_gap))
# handover_root reads only the live env; feed it the .env HANDOVER_DIR first.
# shellcheck disable=SC1091
if . "$HERE/../../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR USER_SLUG 2>/dev/null || true; fi
# shellcheck source=../../lib/handover-path.sh
. "$HERE/../../lib/handover-path.sh"
# shellcheck source=../../lib/worker-identity.sh
. "$HERE/../../lib/worker-identity.sh"
# the manifest worker array is `workers`; a manifest not yet rewritten holds the pre-rename `legs`, read only while legacy names are on
# shellcheck source=../../lib/legacy-names.sh
. "$HERE/../../lib/legacy-names.sh"
if legacy_names_on; then JQ_W='def W: (.workers // .legs);'; else JQ_W='def W: .workers;'; fi
# shellcheck source=../../lib/jira-project.sh
. "$HERE/../../lib/jira-project.sh"
tick_mirror_default="$(jira_mirror_dir)"
tick_project_key="$(jira_project_key)"

usage() {
    cat <<'USAGE'
usage: tick.sh [--verbose] [--burn] [--emit-fp] [--doc PATH] [--token TOKEN]
               [--workers "DOC ..."] [--workers-from MANIFEST] [--handover-dir DIR]
               [--repo DIR]

env equivalents: DOC TOKEN WORKERS WORKERS_FROM HANDOVER_DIR REPO
Relative DOC/WORKERS resolve under the handover root; include the bucket prefix
when HANDOVER_DIR names a global state root.

--workers-from MANIFEST reads the leg docs from a fleet manifest
(chief-kit/fleet-manifest.sh writes it) on every run, so a dispatch or wrap
edits that file and a waiter forwarding the same argv needs no restart. Its
legs join any --workers ones (a doc on both is judged once). A manifest that is
missing or not valid schema-1 JSON fails the tick (rc 1, no TICK line) -- never
an empty leg set that reads as every leg gone.

--workers accepts space- and/or comma-separated leg docs -- both spellings
produce identical output: --workers "N1.md N2.md" and --workers "N1.md,N2.md" are
the same list. A --workers entry that does not resolve to a readable file prints
a "tick: no such leg doc: <path>" warning on stderr and is reported as
NOTFOUND in workers=, never as MISSING -- MISSING is reserved for a lock that is
actually gone.

fleet=<live>/<cap> and capacity= are always appended, last on the
line. fleet= is usage-preflight.sh's own census (native + claudex + reserved,
HIMMEL_FLEET_CAP) -- never a second count; fleet=? when that census cannot be
read. capacity=UNDERFILLED:<slack> means live < cap AND no leg launched for
TICK_UNDERFILL_MIN minutes (default 10); capacity=ok otherwise, capacity=unknown
when fleet=?. TICK_LAUNCH_DIR overrides the console work dir the launch logs
are read from. supply=SHORT:<free> is its own field, printed only beside
capacity=UNDERFILLED:<slack> when the pool count is numeric and free (the listed
rows minus the pool-parked ones) is below the slack: the shortage is startable
work, not the chief. capacity= itself never changes, chief-wait.sh matches it.
With --workers-from a manifest that names a fleet control, <cap> is the lower of that census cap and
the family target a managed launch is refused at, and a target below the policy cap prints as
fleet=<live>/<target>(policy-cap=<cap>); capacity= is held to the same number. The target comes from the
same cached read as stale-attempts= below, so it follows a control change at once.
stale-attempts=<n> follows capacity= (only with such a manifest): the launched or unknown attempt
records whose session is proven gone, read-only through fleet_runtime.py ack, so the
tick never settles or edits a record; ? when the control cannot be read. The read is kept in
tick-fleet-rt-<manifest path> under TICK_STATE_DIR: it is redone at once when the manifest, the
fleet-control.json beside it, a peer *.fleet.json there or ~/.himmel/launch-refusals.jsonl changes
(size or change time). Hits extend the TICK_FLEET_RT_TTL window (default 300 seconds),
but the answer is re-read after at most 900 seconds so a session that has ended is still
found; a read that failed is never kept. A count above 0 adds one
`ACTION stale-attempts=<n>: ...` line naming fleet-manifest.sh runtime ack. Not in chief-wait's key.

flakes=<rows>/<suites>@<top-suite>*<k> sits between fails= and spare=
and is ABSENT unless this repo's suite-flake ledger (run-shell-tests.sh)
took a row since the console lock's start: <rows> FLAKE rows,
<suites> distinct suites, the suite flaked most and its repeat count (the
per-row suite, case, sha and run: scripts/observability/suite-flake-summary.sh
--format detail). flakes=? when the ledger is unreadable. Advisory: not in
chief-wait's action key, so it wakes nothing. Env seams: SUITE_FLAKE_LEDGER,
SUITE_FLAKE_REPO_ID, SUITE_FLAKE_TAIL_ROWS.

cachettl=<leg>[,<leg>] names live legs idle at least 50 minutes since the last
transcript row with no armed background task or Monitor. Absent when none qualify
or the transcript cannot be read. TICK_PROJECTS_DIR overrides transcript roots;
otherwise both native and claudex roots are read. Advisory: no waiter action change.

parked=<leg>:<age>m[,...] follows vmrun= (and flakes= when present), comes
before spare= when present, and is ABSENT
unless a leg's newest trust-ledger row (scripts/trust/shadow-ledger.mjs) is a
permission prompt older than TICK_PARKED_MIN minutes (default 5): the leg is parked on
the auto-mode confirmation dialog, which its fresh lock heartbeat hides. Names only
wake chief-wait.sh (a leg joining or leaving the set), never the age. Read via
parked-on-prompt.sh; env seams HIMMEL_TRUST_LEDGER_DIR, TICK_PARKED_TAIL_BYTES.

holds=<leg>:<age>m[,...] follows acts= and is ABSENT unless a leg's newest
Results marker is BLOCKED (or a FINDING whose bullet says it awaits the console, needs a
ruling, or what the console owes) and its doc has not been written for TICK_HOLD_MIN minutes (default 20): a
leg parked on a ruling the console may not know it owes, which a repeated BLOCKED bullet never
shows in tails=. chief-wait.sh keys on the names only, so each leg ENTERING the set wakes
the console once; the age growing or a leg leaving never does.

hreg=<n>/<n>/<n> follows holds= and is ABSENT at 0/0/0, with no register directory for this repo
and when holds.py is missing: <live workers with no rows>/<stale rows>/<pending trust-path asks>. A live worker
(lock held or lockless, newest marker not WRAPPED) counts when its doc has a Writes file and its key holds no row;
a row is stale when its brief or pr key is Done in the Jira mirror or its PR is not in prs=; an ask is a trust-path
(settings, CI workflow) deny from the last day that no grant answers. holds.py summary reads local files only: no
gh call, no Jira call. hreg=? when it fails. In chief-wait's action key whole: the value moving wakes once, and
chief-wait pages each new ask once with its paste-ready grant command (monitors.md). Seam: HOLDS_MIRROR.

relaunch=<none|?|<PR>:<resume doc>[,...]> follows ext-prs= and is ABSENT unless the --doc queue: line holds a HELD
entry with a trigger and a resume doc (orphan-pr-check.sh --held, the reader orphan-pr-check.sh itself uses).
Such an entry keeps its PRs out of unowned-prs=; it is listed here once its trigger fired: wake=pr:<n> no longer
in the open-PR list, wake=done:<KEY> Done in the Jira mirror, wake=file:<path> present. A trailing ? item = a failed PR
list or mirror read for some entry, never a fired trigger; the fired entries before it still stand. chief-wait.sh wakes `WAKE relaunch-owed <PR> <resume doc>` on it.

focus=<state> sdrift=<n>:<sig8> stale=<n>:<KEY>,... follow wt-ceiling= and are ABSENT unless a
focus-state file sits beside the console doc and --status does not read skip: focus= is
focus-refresh.sh --status (FAILED:<stage> or DIRTY:<age>), sdrift= the drift line of the
last good refresh, stale= the STALE feed of that refresh: the started tickets the drift check
reads as UNOWNED (every started ticket with no live owner, whatever hold, owed or park date it carries; a
focus-drift.txt newer than the state file is read at tick time through drift-summary.mjs, else the state's
line stands), at most eight keys then ,+<m> (stale=partial:<n>:<KEY>,... when the drift file
was unknown or older than 3 h; stale=unknown when no drift file could be read). focus=ok,
sdrift=0:* and stale=0:* are elided (partial and unknown never are); --verbose prints all three.
Read from the state file, no gh or Jira call. Advisory: not in chief-wait's action key.

unowned=<n>:<KEY>,... follows stale= and IS in chief-wait's action key: the stale= keys that no open owed.jsonl row
of the console doc's directory (its key or its text) and no queue: line of the console doc names, so a started ticket
with no worker, no open PR and no queued next step wakes the chief. A stale list cut at ,+<m> is read in full from
focus-drift.txt. ABSENT when every stale key is queued or there is no stale feed; unowned=? when the feed, the full
key list or the owed ledger cannot be read.

rm-queue=<n>,<oldest age>m[,claimed=<n>][,replay=<n>][,run] follows leaks=. Empty open-and-claimed queues with no ruling
to replay, no declaration, explicit none or unreadable docs elide it; off = unusable wiring or non-OK/read failure; ? = the tick's
deadline cut the state read (unknown, read again next tick). replay=<n> counts the state's unfinished_rulings with status
replay (a ruling interrupted after its Jira write, which no open request shows); a blocked move is the chief's repair and is
not counted. An oldest open
request past TICK_RMRUN_MIN minutes (default 2), or any ruling to replay, with the lease free launches one detached `jira release
rm-run <R>` (at most one per TICK_RMRUN_MIN_SECS, default 600, so an unchanged ruling is retried at that pace, never every tick) and appends `,run`.
A held lease reads as free only when the state says lease.owner_gone is true: the CLI proved the owner pid absent on this host (a
hard-killed rm-run), the same proof rm-run's own reclaim uses; the tick judges no pid itself, and a pid that answers (a live owner, or
a reused pid) keeps the lease held. Output goes to
$TICK_STATE_DIR/tick-rm-run.log. Env seams: TICK_RMQ_PROBE, TICK_RMRUN_PROBE, TICK_RMRUN_LAUNCHER,
TICK_RMQ_TIMEOUT. Not in chief-wait's action key.

rm-refused=<n>:<KEY>@<ruling>,... follows rm-queue= and is ABSENT unless the same OK state read lists refused
asks (a backlog-to-version request ruled away and not yet ended): n counts all, the list names the operator-asked
ones. Each OK read writes rm-refused-<doc stem>.tsv (KEY, ruling, reason, asks_operator 1|0, or ? for a key the
mirror does not hold) and release-state-<doc stem>.json ({ts, status, words_records, asks_operator_keys}) under
$TICK_STATE_DIR; any other read deletes both. An OK read whose mirror input is UNKNOWN prints no field, keeps the
tsv and deletes the json. Not in chief-wait's action key: chief-wait reads the tsv (WAKE rm-refused, rm-refused-digest).

rm-blocked=<n>:<KEY>@<ruling>,... follows rm-refused= and is ABSENT unless the same OK state read lists unfinished_rulings
with status blocked (a move no rm-run repairs; each row's observed and next say what to do: `jira release state <R> --json`).
Sorted, so an unchanged set prints the same text on every tick; rm-blocked=? whenever the tick cannot tell (unknown, never an
empty set): the state read is not OK, the state's mirror input is UNKNOWN (the engine then lists every ruling as replay), or
unfinished_rulings is not a list of rows that each carry a key and a ruling id. It is in chief-wait's action key (wake-rules.tsv):
one wake for a set, another only when the set changes, and a ? keeps the last known set.

prio-review=<n>:<oldest KEY>, chief-placed=<n>:<KEY>,... and ask-apart=<n>:<KEY>,... follow rm-blocked= and read the
same OK state's priority_review, chief_placements and asks_apart: the door's placements the chief has not yet cleared
with `jira release reviewed <R> (--ruling <id> | --through <id>) --reason "<line>"`. Each is absent at zero and when the
state read is not OK. Each OK read writes rm-lists-<doc stem>.tsv under $TICK_STATE_DIR (chief|apart, KEY, ruling,
then the reason, or the version, parent and parent version); any other read deletes it. Not in chief-wait's action key
(chief-wait reads the tsv: WAKE chief-placed, WAKE ask-apart), and never part of the exit code.

unplaced=<new>[,pending=<n>][,legacy=<n>][,stale-label=<n>] and serious-later=<n>:<oldest KEY> follow ask-apart= and read
`intake-backfill.sh --unplaced --list --since-door` over the same OK state read (the tick reads no date of its own; the script
owns the door's date): the open tickets with no version and no backlog label, and the High or Highest tickets in a version later
than the declared current one. Each is ABSENT at zero and when the state read is not OK; the buckets after new print only when
non-zero. Neither is in chief-wait's action key, and neither is part of the exit code.

held=<n>:<sig8> unfiled=<n> repair=off:<why> follow rm-queue= and are ABSENT unless set: held= is
the version repair's held key count and the first 8 hex of its held signature, unfiled= the signed records no
request carries yet, each elided at zero, all read from release/<R>/repair-state.json, the one record the jira CLI
writes (`jira release repair-state <R> --json`; the tick writes no repair file); repair=off:<why> shows while the
repair cannot run (the record's reason when off: `unreviewed` with no review marker, mirror-unknown, error;
`bad-input` with no origin slug; `lost` when its state is lost or a running record's owner is gone). With the
review marker, an OK state, no HIMMEL_CONSOLE_LEG / HIMMEL_RELEASE_MANAGER=1 and no live owner, a run signature that
differs from the record's, or a lost run (launched/lost_count from the record, backoff capped at 6 h), launches one
detached `jira release repair <R> --apply --repo <slug>`, no sooner than TICK_RMRUN_MIN_SECS after repair-run.log was
last written; the run records its own launch and signature. Seams: TICK_REPAIR_PROBE, TICK_REPAIR_STATE_PROBE. Never in
chief-wait's action key; no alert, no wake.

residual-cap=<version>:<n>[,<version>:<n>] follows vmismatch= and is ABSENT unless an unreleased version
holds more than 15 open residual tickets (labelled residual, open by the rule below, by fixVersion; the count
board.mjs shows against its soft cap), read from the Jira mirror. It counts residual tickets only, never a version's
size: open= is the size. residual-cap=? means the tick's deadline cut the read (unknown, not an all-clear).
open=<version>:<n>[,<version>:<n>] follows residual-cap= and, from the same mirror read, names every unreleased
version holding at least one open ticket, labelled residual or not, in version order. ABSENT with no mirror,
on a failed read or when no unreleased version has an open ticket; open=? means the deadline cut the read.
One open rule counts both fields: a ticket is NOT open when its status or statusCategory is Done, Resolved,
Closed, In Public, Wont Do, Won't Do, Wont Fix or Won't Fix (straight or curly apostrophe).
A ticket on several fixVersions counts in each.

slotage=<worker>:<range>:<n>suites:<age>m[,...] sits just before tmp= and is ABSENT unless a
live holder has kept a shared suite slot past HIMMEL_SUITE_SLOT_CAP seconds (default 1200); a part the
holder did not record reads ?. Read-only, advisory, not in chief-wait's action key. Env seams:
HIMMEL_SUITE_SEMAPHORE_DIR, HIMMEL_SUITE_SLOT_CAP.

tmp=<pct>[!] sits just before spare= and is ABSENT when df on
TICK_TMP_DIR (default /tmp) is unreadable. ! marks TICK_TMP_WARN percent
(default 80) or more. Read-only, never reaps, and not in chief-wait's action
key, so it wakes nothing. Env seams: TICK_TMP_DIR, TICK_TMP_WARN, TICK_DF.

spare=<pct>@<h>h is the very last field and is ABSENT unless the
weekly quota the current burn leaves unspent at the reset (usage-monitor.sh
--spare) is >= TICK_SPARE_MIN percent (default 10) and the reset is <=
TICK_SPARE_HOURS hours away (default 24). Advisory: it is not in chief-wait's
action key and wakes nothing.

fails=<n>/<legs>[@<top-class>*<k>][!<recur>][~<skipped>] sits just
before spare=: this shift's worker-failures ledger rows (since the console lock's
start), distinct legs, the class most legs hit, the classes the failure router
acted on this shift, and ~<skipped> the leg docs whose wrap digest was skipped
this shift (worker-digest-step.sh's skips.jsonl; none~<k> with only
skips). fails=none with no rows, fails=? when a ledger or the lock start is
unreadable or the latest wrap digest failed, skip with no --doc. Advisory: not in
chief-wait's action key, so it wakes nothing. Env seams:
HIMMEL_WORKER_SESSION_FAILURES_LEDGER, HIMMEL_EVAL_RUNS_LEDGER, HIMMEL_FAILURE_ROUTES_LOG,
WORKER_SESSION_DIGEST_STATE_DIR.

gql=<remaining>/<reset HH:MM>: the GitHub GraphQL budget of the main token,
rendered from quota.tsv (gh-quota.sh), whose reading is the X-Ratelimit-* headers of one
`gh api -i graphql` probe that ghq_refresh makes at most once per 170 s for the whole box;
the tick makes no budget call of its own. gql=? when quota.tsv has no reading.

quota=<token>.<bucket>:<remaining>@<reset HH:MM>[,...]: a GitHub budget the
tick found out. Token is main or read, bucket graphql or core. Listed when the bucket is
under GHQ_SCAN_FLOOR (default 500) or a read was refused (remaining ? when unknown), and
<token>.<bucket>:stall when a probe or a read timed out. ABSENT when every budget is healthy.
ghq_refresh runs first in the tick; after a timed-out probe or read, and past TICK_DEADLINE_SEC,
the tick exports GH_READ_OFF=1, so every later router read fails fast into its own ? field and
the pr-stall probe is skipped (stall= then reads its cached value, else ?). The open-PR list
read never retries a rate limit on main, so prs=? beside a quota= names which budget refused
it. Advisory: not in chief-wait's action key, so it wakes nothing.

rest-main=<remaining>/<limit>@<reset HH:MM> and rest-read=..., right
after gql: the REST core budget of the main token and of the read-only token
(himmel_github_token_vm2), rendered from the core rows of quota.tsv, no call of the tick's own.
Under 10 % remaining a field ends !LOW. Absent when a budget cannot be read or no
read token is configured; the verbose view prints them as "rest main:" and
"rest read:" lines. Advisory: not in chief-wait's action key.

reads=main:core<n>+gql<n>,read:core<n>+gql<n>, right after rest-read: this tick's own
read attempts through gh-read.sh (its scripts' reads included), per token and bucket; a read
retried on main counts on both. Absent when perl is missing or the count file cannot be made. Advisory: not in
chief-wait's action key. The verbose view prints it as "reads:", then one
"reads retried on main: <why> <what>" line per read the read token refused (why: rl,
auth, notfound or http<code>; what: the masked gh call, no filter, field or query values).

orphans=<owner>:<count>/<oldest>m is the last field: shell-tool
wrappers older than TICK_ORPHAN_MIN minutes (default 30), per owning session
name (`orphan` = no live claude session above it), read-only via
orphan-loops.sh; orphans=none when clean, orphans=? when the process table
cannot be read. A leg whose lock is FREE / tail WRAPPED but which still owns a
wrapper here left a background loop running -- tell the leg to TaskStop it.
orphans= lists only wrappers older than that, so a live leg without one never
shows here: procs=...,unwatched= (below) is what names a live leg the arm omits.

wrapped-open=<label>[,<label>] follows closable= and is ABSENT unless a worker whose lock
is free and whose tail is WRAPPED still has a live session (the workers= CLOSABLE rows, at
once, with no age floor): the window the chief owes a close. Unlike closable=<n> it names
the labels.

deadwin=<label>:closed|held[,...] follows wrapped-open= and is ABSENT
unless a leg konsole (tabtitle HIMMEL-<n>-N<k>-...) has no child process and is
older than TICK_DEADWIN_GRACE seconds (default 30): its session died. :closed =
tick TERMed the window (the leg's lock is FREE/WRAPPED, or a live <tabtitle>-r<n>
window exists); :held = reported only. chief-wait.sh wakes when it appears or
changes. Env seam: TICK_KILL_BIN.

unclosed=<label>[,<label>] follows deadwin= and is ABSENT unless a
worker the tick reads CLOSABLE -- or WRAPPED / NOLIVE with a live window (a worker
konsole, tabtitle HIMMEL-<n>-N<k>-..., with a child process) -- was already open on the
PREVIOUS tick: a worker first seen on this tick is only recorded (one tick of grace), and
one that stops being a candidate loses its record. State file
$TICK_STATE_DIR/tick-unclosed-<chief doc stem> (`<label> <first-seen epoch> <dispositions
at first sight>`). A disposition bullet in the --doc chief doc, newer than first sight,
removes the worker from the field; the exact shape (greppable, one per line):
  - [HH:MM ]DISPOSITION <label> closed
  - [HH:MM ]DISPOSITION <label> parked <named wake, e.g. wake=pr-4999-merge>
  - [HH:MM ]DISPOSITION <label> given-up <reason>
`parked` and `given-up` need the wake or reason after them; a bare word does not clear.
chief-wait.sh wakes `WAKE unclosed <label>` on a worker new to its marker.

holdout=<label>:<pr>[,...] follows unclosed= and is ABSENT unless a worker reads IDLE-HELD
(below) AND its newest marker bullet is `LIVE — HOLD-OUTSIDE pr=<n> owes: <what>`: a window waiting on an
outside event it should have closed. A busy worker, or one whose newest marker moved on, is never flagged.
An `ACTION holdout=...` line names the close-and-watch command (fleet-manifest.sh watch <manifest> add
<pr> ..., then close the window); chief-wait.sh wakes `WAKE pr-watch <pr>` when the watched PR moves.

workers= (legs= in an older tick) reads a worker's lock as FRESH or STALE (held),
IDLE-HELD (held, but its readable session transcript has no activity for TICK_IDLE_MIN
minutes, default 45, and no armed task/Monitor or unfinished foreground Bash/Agent;
missing activity evidence never changes the lock state). This is not a reclaim
signal: ownership checks still treat it as held. The stable workers= label wakes
chief-wait once on transition, not on growing age. The sweep's IDLE-HELD? uses
heartbeat age alone and cannot distinguish a long foreground suite.
Other worker states:
CLOSABLE (lock released, the tail says WRAPPED or is a BLOCKED
hand-off naming its successor, AND the leg's own
session process is still alive in the census -- the window is sitting there
finished but not yet closed; chief-wait.sh wakes on this the same way it
wakes on any other workers= change, since it samples the whole field, so no
change was needed there), WRAPPED (lock released and the tail says WRAPPED or
is a BLOCKED hand-off naming its successor,
but either no live session matched or the census itself could not be read --
the normal end of a leg once its window is gone, and also the fail-closed
reading when CLOSABLE cannot be proven), FREE (lock released while the tail
does not say WRAPPED -- a lost lock),
NOLOCK (a fleet-manifest row marked lockless -- an eval/pilot row
that never takes a queue lock; no lock is read, tails= alone judges it),
UNVERIFIED (a lock named for the doc exists but records a path that does not
resolve here -- neither ruled held nor free: check its owner, never reclaim on
it), CORRUPT, UNKNOWN (queue-lock status unreadable) or NOTFOUND
(no such doc).

workerset=<ok|STALE:unarmed=A+B;unlisted=C|unknown|skip> (legset= in an older tick) compares
this console's `## Live state` legs with the --workers arm. unarmed = listed in
Live state but not in the arm; unlisted = in the arm, not held, and absent from
Live state. STALE means the arm is out of date -- re-arm the tick with the
current leg docs (absolute paths) -- and is never leg trouble. livestate=DRIFT
names only a leg the arm covers (a not-held one Live state still lists, or a
held one it omits); a Live-state leg the arm omits is reported as unarmed
here, not as DRIFT. workerset=unknown when
livestate=unknown, skip when there is no --doc.

workerdoc=MISSING:A,B names each --workers-from manifest row whose worker doc
does not exist (labels as in workers=). Such a row reads NOTFOUND in workers=
and ? in tails=, so nothing that worker writes is seen: fix the row. The field
is absent when every manifest doc exists. It is a field of its own because
workerset=STALE means "re-arm the tick", which cannot repair a row.

procs=<n>,...,unwatched=<A+B> also names a live claude session, in the process
census, whose leg label (N<digits><letters>) the arm does not name -- a leg the
tick is not watching. It reads the whole census, so with several consoles on
one host another console's legs can appear here.

nonces=<ok|RELAYED:<leg,...>|UNCONFIRMED:<leg,...>|unknown|skip>
closes the line. It reads, for each HELD leg in this console doc's `## Live
state`, whether the nonce starts with this console's own letter
(`<LETTER>-<leg>-<hex>`). A leg whose nonce carries a PREVIOUS console's letter
is not rotated, which is a valid state: a relay may keep the leg's token. So the
leg's own handover doc decides: its LATEST `- ... SUCCESSION accepted:` Results
bullet naming this console as the incoming session = RELAYED (the leg took this
console over, informational, nothing to do); no such bullet = UNCONFIRMED (this
console cannot tell whether the leg was re-briefed -- ask the leg for its quote-back, or have the
predecessor relay it, which is the stronger form; a chain, see worker-preface.md
"chief succession", is only for a predecessor that is gone and never replaces
an accepted relay). UNCONFIRMED wins the field when both occur.
unknown = the doc name carries no console letter or has no `legs:` line.

board=<ok|STALE:<age>|MISSING|skip> is the freshness of the
console's progress board, <console doc stem>.board.json next to the console doc, the
file the config UI Fleet page serves. board.mjs writes it; no chief turn does: a tick run
with TICK_BOARD_RENDER=1 (the waiter's sample tick sets it) starts board.mjs in the
background when the board reads MISSING or STALE, at most once per 120 s, one at a time.
ok = the board file's freshness.board_fp
equals the one recomputed here from what a board shows (leg locks,
leg tails, open PRs, the queue:, last GO:, epics: and decisions: lines, and the ranked
queue) -- NOT the doc's mtime,
which every Results bullet bumps. STALE:<age> = the board shows an older state
(age = the file's mtime); MISSING = no board was ever written; skip = no --doc. The
field never wakes a chief.
The ranked queue is not the doc's queue: line: it is the pool snapshot's `# queue-head` and
`# queue` lines (next-dispatchable.sh --queue: one number per open ticket of the earliest
unreleased version, its Jira priority and incoming state), or one
`# queue-head<TAB>unavailable<TAB><reason>` line, reason paused, snapshot-stale, no-snapshot,
no-queue, no-doc or no-mirror. board_fp folds the head and each line's number, key, priority
and state, never its title, so board= turns STALE when a ticket is filed into or closed from
the version, a Jira priority or the priority: line changes, a ticket flips between incoming
and in flight, or the queue turns available or unavailable (a pause starts or ends, the TTL
runs out, the first snapshot after an upgrade).
--emit-fp prints a second line, board-fp=<16 hex>, the fingerprint board.mjs
writes into the board file -- one derivation, so the generator and this field cannot disagree --
then the ranked queue lines (or the unavailable head) as they went into it.

station=BEHIND:<component>,... appears only when the last station-sync.sh
run left a component behind main (state file TICK_STATION_STATE, default
~/.himmel/state/station-sync.state); it clears on the next sync. Follows parked=.

alert-fail=<cadence>:<age> appears only while cadence-alert.sh's send-failed
marker exists (CADENCE_ALERT_SEND_FAILED_MARK, default
~/.himmel/state/cadence-alert-send-failed): the newest cadence whose failure alert could
not reach Telegram, and how long ago. A delivered alert removes the marker. Follows station=.

vault=<ok|STALL:<age>,<n>[,<reason>]|PUSH-LAG:<age>|skip|unknown> is the luna
vault's commit health, from vault-status.sh (git plumbing only, fail-soft): STALL =
<n> staged/modified files, the oldest <age> old (the vault's auto-commit is stuck;
reproduce with the vault's pre-commit hook run, see chief-wait.sh), PUSH-LAG = local commits
unpushed for <age>. skip = no vault configured (TICK_VAULT_DIR, else the handover
root's parent). Thresholds: TICK_VAULT_STALL_MIN (20), TICK_VAULT_PUSHLAG_MIN (60).
Sits between tracker= and denials=; chief-wait.sh wakes on a class change to
STALL/PUSH-LAG only.

cloud=<ok|STALL:<ticket>[,<ticket>...]|skip> is the liveness of the
claude.ai cloud sessions in the bucket's cloud-sessions.tsv (next to --doc), from
cloud-liveness.mjs: STALL = a session with no branch/PR N min after launch, an open
PR with no CLOUD-DONE and no commit for M min, or a CLOUD-DONE no live leg doc names.
skip = no tsv, no --doc, or the forge unreadable. ONE `gh pr list` (inside the gql
budget) and one ls-remote, both timeout-bounded. Thresholds: CLOUD_LIVENESS_BRANCH_MIN
(30), _PR_MIN (60), _DONE_MIN (15), _WINDOW_H (48). Sits after vault=;
chief-wait.sh wakes on a class change to STALL only. board.mjs lists each session.

stall=<pr>:<class>[,<pr>:<class>...] is the open PRs pr-stall.sh calls stuck
(conflict, no-ci, ci-slow, idle), himmel's own repo only. Absent when none is stuck; a failed
probe reads the last cached value, else ?. The value (a failure too) is cached
TICK_STALL_TTL_MIN minutes (default 5, 0 = off) in TICK_STALL_CACHE. chief-wait.sh wakes once
per new conflict or no-ci token and keeps its saved set on ?.

doctor=<id>[,<id>...] is the WARN and FAIL check ids of `himmel-doctor.sh --json`,
sorted. Absent when the doctor is clean, TICK_DOCTOR_TTL_MIN is 0 or the doctor script
(TICK_DOCTOR_CMD, default $REPO/scripts/himmel-doctor.sh) is missing. The doctor is slow, so the
ids are cached TICK_DOCTOR_TTL_MIN minutes (default 30) in TICK_DOCTOR_CACHE, a failed run too: it
reads the last cached ids, else ?. A cold run outlasts the 120 s a tick gets, so it runs detached:
a tick waits up to TICK_DOCTOR_WAIT_SEC (default 3) for it, else answers from the cache and the
next tick folds the finished run in. chief-wait.sh wakes once per id new to its marker and keeps its
saved set on ?.

crfirst=#<pr>:<reason>:<age>[,...] is the non-fork PR heads whose heavy-CI `ci:go`
label the reviewer gate has not released, with the hold reason, plus `#<pr>:manual-release` for
a head labelled by hand. The tick calls scripts/lib/cr-first-release.sh once per unreleased head
from the same `gh pr list` read as prs= (no second list); a head that passes is released right
there. CI_GO_GATE should stay off (ci.yml starts every job with the push): absent when the CI_GO_GATE repository variable is off or unset, or nothing is held; crfirst=?
when the sweep outran its bound (the rest of TICK_DEADLINE_SEC, never under TICK_CRFIRST_FLOOR_SEC,
default 20 s). A hard reviewer outage also prints one `ACTION cr-first ...` line per outage. Himmel's own repo
only. chief-wait.sh does not wake on it.

dispatch=<run>:<leg>:<elapsed>/<timeout>m:<jobs done>/<jobs>@<head7>[:late][:idle][:orphan][:stale-head]
is the in-flight workflow_dispatch runs on a leg's branch (a run a leg started by
hand never shows on the PR page); ABSENT when none, `?` when the runs list is unreadable. One
runs list per tick plus one jobs read per run, at most TICK_DISPATCH_MAX (5). late = past 80
percent of the largest job timeout in the run's workflow file; idle = no job started or finished
for TICK_DISPATCH_IDLE_MIN (30) min; orphan = no held leg on its ticket; stale-head = the open
PR's head moved on (report-only). late, idle and orphan each print one `ACTION dispatch-stall`
line; chief-wait.sh keys on those runs only, so a healthy run's elapsed time never wakes it.

denials=<leg>:<n>[:SHIP-STEP|REPEAT|PAUSE-RISK] is classifier
denials seen by scripts/hooks/log-classifier-denial.sh in a trailing window
(TICK_DENIALS_WINDOW_MIN minutes, default 30), grouped by the hook's own
session_title (a worktree slug; any other cwd reads <dir>#<session_id[0:8]>),
one leg per csv entry, joined ",". SHIP-STEP = a denied
ship-step command; PAUSE-RISK = 3+ in the window or an all-time total
approaching the auto-mode pause threshold; REPEAT = 2+ in the window with
neither. denials=none when the window is empty or the log does not exist yet;
denials=skip when jq is missing or the log is unreadable. A "Classifier
unavailable" denial (the classifier failing under load) never counts toward a
class, in the window or the total.

denial-unavail=<leg>[,<leg>]@<epoch> follows denials= and is ABSENT unless a leg's
every row in the read tail is a "Classifier unavailable" denial; <epoch> is the
ts of the first row the tail read. Labels only, never a reason. chief-wait.sh
acks such a leg's page itself once its worker commits after it, provided the
tail starts 5 min or more before the page's TICK_DENIALS_WINDOW_MIN window (slack
for hook rows appended out of order); it wakes nothing.

ready-mismatch=<flagged>/<ready>,nogo=<k>/<judged>[,ALERT] sits with
flakes= and is ABSENT unless a READY (leg docs under the console doc's directory, touched
within TICK_READY_WINDOW_DAYS, default 1) is flagged: a judge NO-GO'd its exact head, or the
PR's files hit scripts/ci/ci-trust-paths.txt while the READY claimed no trust path or said
nothing. ALERT = any trust-path claim mismatch, a NO-GO-at-head rate over 40 percent (5+
judged) or one model at 2x the fleet rate (10+ judged). Changed-file lists are cached under
$TICK_STATE_DIR/ready-files, at most 20 uncached gh calls per tick (TICK_GH_CMD seam) and
TICK_READY_BUDGET_SEC (default 30) of wall clock; a scan that ran out reads ,partial.
--ready-mismatch [--ready-dir DIR] prints the per-READY TSV rows instead of a tick line.

ciq=<in_progress>/<cap>,mac=<n>/<cap>,q=<queued>,wait=<m>m[,SATURATED]
is the GitHub Actions queue, from one scripts/ci/queue-latency.sh
probe per tick (bounded by TICK_CIQ_TIMEOUT seconds, default 45). SATURATED =
jobs_in_progress at the cap on two consecutive probes: hold dispatches until it
clears. ciq=unknown = the probe failed, timed out or is missing; it neither
sets nor clears the saturation state ($TICK_STATE_DIR/tick-ciq-last, default
~/.himmel/state). Not part of chief-wait's wake key.

ciguard=ok|OVER:<metric>[,<metric>]|unknown is the last ci-guardrail.sh read
(TICK_CIGUARD_PROBE seam), shown always, from a cache a detached refresh fills,
at most once per TICK_CIGUARD_MIN_SECS (default 600), bound
TICK_CIGUARD_TIMEOUT (default 300), so a tick never waits on it past TICK_SECTION_WAIT
(default 3). ciguard-age=<n>s is the read's age; it is absent when no read exists. Each
`ALERT <metric>=<count>><line> (<where>)` line a refresh gets is a NEW crossing and becomes one
`ACTION ci-guardrail <metric>=<count>><line> (<where>): …` line after the TICK line of the next
tick; the script remembers what it alerted ($TICK_STATE_DIR/tick-ciguard-state), so later ticks
of the same crossing print ciguard=OVER:… and no ACTION. unknown = the script is missing, or the
cache is missing, corrupt or past TICK_CIGUARD_TTL (default 1800). A refresh is about 67 REST
calls plus one GraphQL call per 100 open runs, so about 400 REST calls an hour at most. Only
concurrent-jobs (500 or more running + queued) can read OVER; every other row is INFO. Not part
of chief-wait's wake key.

orphans-wip-age=<n>s is the age of the resume scan orphans-wip= read: a detached
refresh fills that cache at most once per TICK_ORPHANS_MIN_SECS (default 300). A missing or
corrupt cache, or one past TICK_ORPHANS_TTL (default 1800), reads orphans-wip=?, never an
all-clear. Not part of chief-wait's wake key, so a new age alone wakes nothing.

deadline-over=<n>s: the tick passed TICK_DEADLINE_SEC (default 90) by <n> s. Every later
probe's cap was cut to what was left, so its unknown, ? or skip may only mean it ran out of
time. Absent on a tick inside the deadline. Not part of chief-wait's wake key.

vmspend=<account>:<usd>usd[?]/<n>runs[,...] is today's (UTC) VM test spend per account, read from the
VM cost ledger by `vm-cost.sh --today` (a local file read, no network). The ? marks a total that leaves
out a row whose cost could not be read. Absent when no ledger row is from today or the ledger cannot be
read. Sits right after usage=; verbose prints it as `vm spend today:`. Not part of chief-wait's wake key.

versionless-done=<n|unknown> counts Done tickets with no fixVersion,
from one bounded versionless-done.sh read; shown only when non-zero (skip = no Jira
mirror on this machine). `versionless-done.sh --backfill` lists the fix; it never auto-writes.
vmismatch=<n|?> is the RESET-row count of one bounded version-status-audit.sh read
(owners = the tick's live legs; TICK_VMISMATCH_PROBE and TICK_VMISMATCH_TIMEOUT seams, default 30 s): started tickets whose fixVersion is
later than the active one, released-but-not-Done tickets, versionless started ones. ? = no count
or an UNKNOWN row (a gh read failed) or a zero count from a scan that skipped files; hidden
when there is no mirror. The waiter wakes on a
positive value only; the console resets each row (version-status-audit.sh prints them).
In compact output, a non-zero count also prints an `ACTION versionless-done=<n>: bash …/versionless-done.sh --backfill`
line after the TICK line; chief-wait reads only the TICK line.
cadence=<name>:<state>:<age>:<run id>[:RED|:SKIP|:MISSED],... is the last SCHEDULED run of every workflow
with a schedule: trigger, from ci-cadence.sh (gh read at most once per CI_CADENCE_INTERVAL_SEC, default 1800, else the
cache beside the other tick state). RED = failure or timed_out, SKIP = concluded skipped, MISSED = no scheduled run inside 1.5
periods; a running run flags nothing. ? = gh unreadable. Always on the line; the waiter wakes once per flagged run id.
review=<date>:<age>:<failures>:<new classes>:<new 5+>:<filed keys joined by +, or ->[:STALE] is the
daily failure review (ci-cadence.sh review: a local read of the newest failure-review-<date>.md and its .json sidecar,
HIMMEL_FAILURE_REVIEW_DIR). STALE = no review for 26 h. Hidden when there is no
review file. The waiter wakes once per review day on a filed key or a new class with 5+ failures, and once per
last-review date on STALE; never on a 1-count class.
dependabot=<n>:<oldest>m:<newest>m:#<pr>[,#<pr>...] follows unowned-prs= and names every open Dependabot PR (an author containing "dependabot",
any case, or a dependabot/ head; not drafts or forks) from the one PR read: the count, the largest and smallest age in whole minutes since the
PR was opened, and the PRs by number. Such a PR is never in unowned-prs= and stays in prs=. Hidden when none is open; ? = the read failed or a
creation time did not parse, never an all-clear. Absent, ? included, on a chief for another checkout.
drift=<n|?> counts the actionable rows of the open nightly drift issue (label fork-drift; none open reads 0), its body re-read at most once an hour (TICK_DRIFT_TTL_MIN): its Needs-update rows plus the
held rows whose 72 h buffer has cleared (drift-brief.py count; TICK_DRIFT_GH is the gh seam; DRIFT_NOW the clock seam). ? = the
read or the count failed and never wakes; absent when the repo has no scripts/upstreams/pin-holds.json. In compact output a
positive count also prints one `WAKE drift-actionable <n>` line after the TICK line per UTC day (claim file
tick-drift-wake-<date> in TICK_STATE_DIR); `drift-brief.py brief` writes the worker brief for those rows.
arrivals=<today>/<mean>[!|?] counts the tickets ruled into the active version today (release events.jsonl, kind ruled, from null) against that
version's own earlier days, at most TICK_ARRIVALS_DAYS (default 7) back. ! = a jump: today at least 3x the mean and above every earlier day, a bar
relative to the version, never a ticket count. <n>/? = under 3 earlier days or none with an arrival (no baseline, no wake). Absent without a release
directory (TICK_ARRIVALS_DIR is the seam, TICK_ARRIVALS_NOW the clock). A jump also prints one `WAKE arrivals-jump <version> <n> vs <mean>/day over <k>d:
<source>=<n> ...` line after the TICK line per UTC day (claim file tick-arrivals-wake-<release>-<date>, one per release directory); the sources (parent, review, audit, operator, other) are read
from the INTAKE request that placed each ticket. Read-only: no filing is refused or slowed. The waiter's relay row in chief-wait.sh is a separate ticket (see the PR).
leaks=<n|?> counts the LEAK lines of one bounded `jira release leaks <active version>`
read (TICK_LEAKS_PROBE gets the version and the mirror directory as its arguments; TICK_LEAKS_TIMEOUT, default 30 s): open tickets
in a frozen version with no frozen-set membership and no admissions-ledger row. Shown only when non-zero
(then an `ACTION leaks=<n>: …` line names `--comment`), or ? when the read failed; hidden when there is no mirror,
or the active version is not frozen. Read-only, and not part of chief-wait's wake key.

pool=<open>/<in-flight>/<dispositioned>/<undispositioned> counts every open ticket
of the current version from a next-dispatchable.sh --dispositions snapshot the tick
refreshes in the background (TICK_POOL_MIN_SECS, TICK_POOL_WAIT, TICK_POOL_TTL). In-flight is
included in dispositioned. A listed row or unexplained drop is not a decision.
Live-state pool-disposition: KEY slice|close|question <named target> lines record
explicit chief decisions. Malformed, duplicate or unknown decisions stay unresolved.
--pool-dispositions reads a dispatcher snapshot on stdin and prints these counts
and unresolved keys by class; it does not take a tick or perform network reads. With --doc it also reads the
doc's stale file (tick-pool-stale-<cksum>.out in TICK_STATE_DIR, the main tick's saved --pool-stale output, else the
newest file of the same mirror): a key whose only reason to count as dispositioned is its line, and whose line still hashes to the
file's line=, is unresolved as class `stale` and names its gone targets. The file has no age bound. A failed or paused read
keeps a stale verdict while the line is unchanged and no target reads open (--prior, the carry-forward, ends ` carried`).
Parked rows stay listed: --pool-dispositions prints `# pool-parked <KEY>` for a listed row whose key has a fresh, valid
line (stale, changed, invalid, unowned and unknown-key lines park nothing), and `# pool-chief-owed <KEY>` when that line
matches proof|signature|critic round|owed|go code. The tick carries pool-parked=<n> and chief-owed=<m> (hidden at 0); the
`# pool-dispatchable <KEY>` lines and chief-wait.sh's dispatchable= are unchanged.
After the `# pool-unresolved` lines --pool-dispositions prints pool-unheld=<n>[+?]:<KEY>,... (sorted): the keys it
classes no-authority or unowned that carry a Live-state line, with +? when any such line reads unchecked; absent when
there is none and nothing is unchecked. The tick carries it after pool-parked= (plain `pool-unheld:` line). It differs
from pool-holds=<unhandled>/<total>, which counts holds rows, invalid and unchecked included. When the holds file it
reads (within its 30 min bound and for the doc's release) carries "mirror_fresh": false, a slice line whose target
names a project key is unchecked (`the Jira mirror is stale or incomplete`); a missing file or key is no verdict.
held-hi=<KEY>,... names the keys the same snapshot holds on a `NEEDS-CHIEF-NOTE` line (no readable scope, or a merged
PR with no remainder) that are High or above or operator-directed, in any version, or carry a fixVersion and were created
TICK_HELD_OLD_DAYS (default 30) or more days ago; each has one `# held-hi <KEY> <class> prio=<p|?> age=<d>d ver=<v|->`
line, sorted by priority then oldest first. A key whose mirror file is unreadable is kept as prio=?. `?` = the snapshot is
stale, quota-paused or gh-stalled, never an all-clear; absent when the set is empty. The waiter wakes `held-priority`.
close-cand=<KEY>,... names To Do blockers of the snapshot's drop reasons whose every ## Ticket coverage item in a commit of
origin/main (last 60 days) is done, one `# close-candidate <KEY> blocks <K,...> done-in <sha7>` line each. At most the
first 20 such blockers are checked. Only the run that rebuilds the snapshot reads git; every tick prints its cache.
With --doc it also reads the per-version readiness record (readiness.sh read, release/<v>/readiness.jsonl, <v> from the snapshot's
`# dropped from <v>:` line) and prints `# readiness <v> blocked=<n> chief-sign=<n>[:<age>] rows-stale=<n>`, `# readiness-stale <KEY> <why>`
per stale row and `# readiness-held c|d <KEY> blocker=<blocker|-> age=<age>[ why=in-progress]` per live c or d row (sorted by key; <age> is
<m>m under an hour, else <h>h). No version line, a missing version directory, a timeout or a failed read prints `# readiness ?` and applies no ruling.
A live c or d row is a ruling: its key leaves `# pool-unresolved` and counts disposed, except an invalid line and a held key, which stay, and a
CLOSE-OR-DISPATCH key whose row names a decision number, which stays stale. blocked= counts live c rows. chief-sign= counts live d rows
whose ticket is not In Progress, with the oldest one's age (a d row on an In Progress ticket is listed why=in-progress and not counted: the ticket is In Progress).
rows-stale= counts stale rows whose stamp changed or whose c blocker closed; a row whose ticket file is gone prints no-ticket and is not counted.
The tick carries blocked=<n> chief-sign=<n>[:<age>] rows-stale=<n> after chief-owed=, printed at 0 whenever the record was read, `?` when it was not.
owed=<n>:<oldest-age> counts the open rows of the owed ledger beside --doc (owed.jsonl, owe.sh; <m>m under an hour, else <h>h),
hidden at 0, `?` when unreadable. A ticket-kind row with no key past OWED_STALE_SECS (default 14400), and a keyed
step past its due date until its step-due wake is delivered (one wake per due date), add `ACTION owed-stale=<n>:<ids>`,
then one clause per kind naming its own ids: a ticket row is filed and closed with its key; a step is done and closed
with its evidence, or re-dated. chief-wait.sh wakes on that stale count (changed=owed).
A --doc inside the handover root first drains its project's rows of the station spool (<state dir>/owe-spool.jsonl,
the owed lines of partial merges) into that ledger; a spool line it cannot read or add, or a spool it cannot read or
lock, adds `ACTION owed-spool-bad=<lines|file>` with the check, rebuild and drop commands.
A key whose line the file reads changed (pool-changed=, same line-hash and sole-reason rules) is unresolved as
class `changed`: `<target> merged <oldest sha since the anchor> since the line was written: re-read and stamp
(<LL> <MM-DD> <HH:MM>Z)`, the bracket printed as written, never filled in.
pool-stale=<n>:<KEY>,... re-checks each pool-disposition: line whose target
names a ticket key of the mirror's project or `PR <n>`: when every named blocker is Done (Jira mirror)
or its PR merged or closed the line is stale, `?` marks an unreadable target (never stale), and
the waiter wakes once per newly stale key. The PR states come from the prs map of the doc's holds file
(pool-holds-<stem>.json, the --pool-holds step below; missing or over 30 min old: every PR target and every
wake= line reads `?`); --pool-stale makes no gh call. A line whose holds row is unchanged is also stale when
its pr: or done: wake fired (`wake=<event>=fired`; a date never fires) or it waits on an outside PR with no watch
row (`outside-PR=unwatched`). A holds file whose mirror_fresh is false makes every key target read `?`.
An issue number or a number GitHub cannot resolve reads `?`. Another KEY-shaped token (a wave label such as ZA-1) is text. Before
the field, --pool-stale prints one `STALE-DISPOSITION <KEY> line=<12 hex> <target>=<state>...` line per
stale key: line= is the sha256 prefix of the line's text after `pool-disposition:`, and every
target is listed, keys then PRs by number, then `@<sha>=<n>-behind`. A line may end `@<sha>`, the head the chief
ruled at: more than TICK_POOL_MAX_MERGES (30) commits behind origin/main (else HEAD) it is stale
whatever its blockers say, and an unknown sha prints `?`. The line is never rewritten.
pool-changed=<n>:<KEY>,... (doc order) names each line that is not stale whose open project-key target
merged since the line's anchor: a first-parent commit of origin/main (else HEAD) whose subject carries
`[<target>]`, committed after the later of the line's @sha commit time and its newest
`(<LL>[-n] <MM-DD>[ <HH:MM>Z]` stamp. A timed stamp is that UTC minute, a date-only stamp local midnight;
its year is the reference date's (the first YYYY-MM-DD of the doc's file name, else the doc's mtime, else
today, as UTC dates), one less when the stamp's month is after the reference month. A line with neither
is not judged; an unknown @sha or a failed merge-history read prints `?`. Before the field, one
`CHANGED-DISPOSITION <KEY> line=<12 hex> <target>=<state>... since <target> <oldest sha> via <target> <newest sha>
<subject, 80 chars>` line per changed key. With --prior, a changed line is carried (` carried`) while its
hash is the same, its via target reads open or ?, and the history read did not finish. Hidden at 0 or skip.
residual-unversioned=
<n>:<KEY>,... lists open residual tickets of an open focus-version ticket with no fixVersion
other than a To Do ticket below High whose latest release-ruling comment is a BACKLOG ruling (or a MOVE to the backlog) of that same ticket.
residual-unversioned hides when 0 or skip. pool-stale hides only on skip (no --doc, or a failed
read): an explicit pool-stale=0 is the all-clear the waiter needs to clear its marker, so it stays
on the compact line. --pool-stale --doc <doc> prints its STALE-DISPOSITION lines, then these two fields.
--pool-holds --doc <doc> [--state-file <f>] [--open-prs <tsv>] [--workers-from <manifest>] [--mirror <dir>] [--repo <dir>]
is the pool_holds step the tick runs, under the pool-stale producer lock, before pool-stale=: it writes
pool-holds-<doc stem>.json in TICK_STATE_DIR and nothing else. It holds the one PR read: one GraphQL query per
100 numbers naming exactly the PRs the lines cite (issueOrPullRequest aliases through gh-read.sh, owner and repo
from gh's {owner}/{repo} placeholders, GH_READ_NO_MAIN_FALLBACK=1; a `gh-read:` warning is copied to stderr), made
only when a line cites a PR. With GitHub out (scripts/lib/gh-quota.sh ghq_scan_gate, main GraphQL, judged only on
a quota.tsv reading under 170 s old) nothing is read and every PR-dependent wake reads unchecked. In a bucket that declares a release,
a give-up line (question, close, hold, park, or a slice naming no key, PR or @sha) on a pool key or an
asks_operator key counts as dispositioned only on `authority=O-<R>-<n>|decision-<n>` that a words
record of release-state-<stem>.json names the key with, or on a live `wake=` that has not fired: pr:<n>
(or pr-<n>-merge) on an open PR, or done:<KEY> with a live owner (an open PR whose head branch names KEY, or
a live worker on it; a fixVersion holds nothing). done: also needs a fresh, complete Jira mirror: .cursor.json
lastSync within TICK_POOL_MIRROR_MAX (default 21600 s) and no "complete": false, else it reads unchecked, as it
does when a worker on KEY reads unknown or the open-PR list or the fleet manifest is unread. date:<YYYY-MM-DD[THH:MMZ]>
and file:<absolute path under the handover root or TICK_STATE_DIR> hold nothing (decisions 1281, 1282): a line held
only by them is no-authority, `wake=date holds nothing: no live holder (decisions 1281, 1282)`; a malformed
date or path stays invalid, and the queue: line's wake=file: (relaunch=) is unchanged. A list fires when any
event fires, and an invalid part wins. Otherwise it is unresolved as no-authority, invalid or unchecked (a failed
PR read; no, an old or a not-OK state file; a doc with no release: line). outside is true for a cross-repository
PR of the open-PR list with no manifest watch row, null with no manifest or no open-PR list. When the step runs
with a release it writes mirror_fresh (true or false, the bound above). A missing holds file, or one over 30 min
old (`the holds file is older than 30 min`), reads every give-up line unchecked. With no declared release the step
prints pool-holds=off:no-ledger, which the tick shows, and the lines keep the rule above.

INTAKE=<n> is the count of next-dispatchable.sh's `# intake` line in that same snapshot:
open versionless tickets the pool cannot list (operator-directed, a High+ Bug, scope- or proposed- the current
version, or worker-held). Shown only when non-zero; hidden at 0 or with no fresh snapshot.
INTAKE-AGE=<h>h follows it: the age of the oldest INTAKE clock the waiter keeps (line 1 of <root>/inbox/*.wait.intake,
the epoch INTAKE was first seen), whole hours. It is a separate field, not INTAKE=<n>/<h>, because chief-wait.sh reads
INTAKE= as a bare count and clears its clock on anything else. Hidden when INTAKE is 0 or no clock file is readable;
the plain `intake:` line reads `<n> (oldest <h>h)`.
chains=STALE:<n>/<m> counts the steps of the focus-chains.json beside --doc that the Jira mirror
reads Done: n of its m steps (focus-refresh.sh regenerates the file from the chain registry, so a stale value
means a hand-kept or unrefreshed file). Hidden when nothing is stale, there is no file, or no mirror.
chains=UNWIRED:<k> counts the Live state `pool-disposition: <KEY> question|slice after <ON>` lines whose
pair the Jira mirror shows no Blocks link for, so a link live-state.sh failed to write shows at the next
tick. A pair with a Done key, a key the mirror cannot read, or one live-state.sh recorded as final counts
nothing. It joins a STALE value after a comma (chains=STALE:<n>/<m>,UNWIRED:<k>); at 0 nothing changes.

pool-closed=<closed>/<total> counts the keys on --doc's Live state
`priority:` line that the Jira mirror reads closed (statusCategory Done); shown only when
non-zero. `priority-prune.sh --doc <doc>` prints the line without them; the console runs
its --apply only with an operator OK and logs a PRIORITY-PRUNE bullet.

prio=<open>/<total> and prio-stale=WARN:<low|KEY@VER>[,...] follow pool-closed=, read by
`priority-prune.sh --doc <doc> --stale` from the same Live state `priority:` line and the Jira mirror. prio= shows
whenever the line exists (open = not Done, a key missing from the mirror is open). prio-stale= is ABSENT unless
the line is dead or off-version: `low` when under 25 % of its keys are open, and each open key whose fixVersion
is set and not the doc's concrete `focus-version: vN` as KEY@<its fixVersion>. `priority-prune.sh --doc <doc>
--from-chains <chain-state.json>` prints a replacement line in dependency order and never writes the doc.
Advisory: not in chief-wait's action key.

wt-orphans=<n|unknown> and wt-ceiling=<live>/<cap> come from one
`scripts/worktree.sh prune --orphans` read, which a detached refresh makes and the tick
never waits on (more than TICK_SECTION_WAIT seconds). The tick serves the last good reading;
one older than TICK_WT_ORPHANS_TTL minutes (30) is refreshed and shows its age as wt-orphans=<n>@<age>
(minutes or hours); a failed or timed-out read is not retried for TICK_WT_ORPHANS_FAIL_TTL
minutes (5) and reads unknown while no reading exists:
worktrees with no open PR and nothing holding them, and the live worktree count once it
reaches HIMMEL_WORKTREE_ALARM (70, the hard ceiling is 100). Shown only when non-zero or
alarming, each with an `ACTION wt-orphans=…` line after the TICK line. TICK_FAST=1 (the board's tick)
skips this read, the hourly prune below, queue latency (ciq=), the rm queue, leaks=,
versionless-done= and vmismatch=, and changes no board-fp input. No probe spends more than a
quarter of what is left of TICK_DEADLINE_SEC; a field past it reads ?/unknown. The tick also
runs `scripts/worktree.sh prune` at most once an hour under a repository-shared lock;
it reuses the existing sweep's dirty/locked/in-use gates without new removal logic.

With --doc, compact output also prints `ACTION handoff-over-budget=<bytes>/<limit>`
when the console's own <doc stem>-HANDOFF.md is over HANDOFF_BUDGET_BYTES (6000), and
`ACTION decisions-over-budget=<bytes>/<limit>` when its decisions: line is over
DECISIONS_BUDGET_BYTES (4000). Each names the bucket's
specs/decisions/chief-decisions-<date>.md the superseded rulings move to verbatim
(chief-sections/live-state.md). `ACTION livestate-over-budget=<bytes>/<limit>` flags
the whole `## Live state` section over LIVESTATE_BUDGET_BYTES (12000): keep only the
open workers and the last GO there, shift history goes to specs/history/.
`ACTION doc-over-read-limit=<bytes>/<limit>` flags the WHOLE doc over DOC_READ_BUDGET_BYTES
(48000, a conservative byte bound for the 25,000-token Read limit).
`ACTION direction-companions-unread=<unread>/<named>` flags the chief transcript (found by its custom
title, the doc stem) with no Read of a companion the `Full original text` line names; silent with no
pointer line or no transcript found.

--burn adds a per-worker context-burn field (first-turn/avg-ctx, via
scripts/lanes/worker-burn.sh) for every doc in --workers. OPT-IN because it scans
the Claude Code transcript root, which a plain tick must never do: a tick runs
on a wake-up budget and this reads every project's transcripts.
USAGE
}

POOL_TARGET_RE='\b[A-Z]+-\d+\b|\bPRs?\s*#?\d+|(?<![\w-])@[0-9a-f]{7,40}\b'

pool_holds_file() {
    local stem="${1##*/}"
    printf '%s/pool-holds-%s.json\n' "${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}" "${stem%.md}"
}

holds_ledger() {
    local rel proj root="${HIMMEL_RELEASE_STATE_DIR:-}" anchor ho decl
    rel="$(sed -n 's/^release:[[:space:]]*//p' "$1" 2>/dev/null | head -n 1 | sed 's/[[:space:]]*$//')"  # swallow-ok: an unreadable doc names no release
    # shellcheck disable=SC2016  # single-quoted sed pattern; no expansion wanted
    proj="$(sed -n 's/.*The project this console is FOR is \*\*`\([^`]*\)`\*\*.*/\1/p' "$1" 2>/dev/null | head -n 1)"  # swallow-ok: an unreadable doc names no project
    if [ "$rel" = none ] || [[ "$proj" == /* ]]; then
        echo off
        return 0
    fi
    if [ -z "$root" ] && [ -n "${USER_SLUG:-}" ]; then
        # shellcheck source=../../lib/git-clean.sh
        anchor="$(cd "$HERE/../../.." && . "$HERE/../../lib/git-clean.sh" && git_env_scrub && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || anchor=""  # swallow-ok: no anchor leaves the default declaration root unavailable
        anchor="${anchor%/.git}"
        if [ -n "$anchor" ]; then
            ho="$(cd "$anchor" && handover_root 2>/dev/null)" || ho=""  # swallow-ok: an unreadable primary root leaves declaration discovery unavailable
            [ -z "$ho" ] || root="$ho/$USER_SLUG/${anchor##*/}/release"
        fi
    fi
    if [ -n "$root" ]; then
        for decl in "$root"/*/release.json; do
            [ ! -f "$decl" ] || { printf 'on:%s\n' "$rel"; return 0; }
        done
    fi
    echo off
}

holds_gh_paused() {
    local line
    [ -f "$HERE/../../lib/gh-quota.sh" ] || return 1
    # shellcheck source=../../lib/gh-quota.sh
    . "$HERE/../../lib/gh-quota.sh"
    ghq_read main graphql && [ $(($(date +%s) - GHQ_OBSERVED)) -lt 170 ] || return 1
    line="$(GHQ_GH_CMD="${TICK_GH_CMD:-${GHQ_GH_CMD:-gh}}" ghq_scan_gate main graphql tick)" && return 1
    printf '%s\n' "$line" >&2
}

pool_stale_file() {
    local doc="$1" mirror="$2"
    printf '%s/tick-pool-stale-%s.out\n' "${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}" \
        "$(printf '%s\n%s' "$(realpath -m "$doc")" "$(realpath -m "$mirror")" | cksum | cut -d' ' -f1)"  # prim-ok: the doc and the mirror need not exist, which canon_path refuses; gnu-ok: chief kit is Linux-only
}

pool_stale_serialized() {
    local doc="$1" repo="$2" file="$3" out="" holds=""
    shift 3
    if mkdir -p "${file%/*}" 2>/dev/null && { exec 7>>"$file.lock"; } 2>/dev/null && flock -w "$(tick_bound 20)" 7; then  # prim-ok: a per-stale-file lock held for one producer run and its save; gnu-ok: chief kit is Linux-only
        [ "$#" -eq 0 ] || holds="$(timeout -k 2 "$(tick_bound 40)" bash "$HERE/tick.sh" "$@" 7>&- 2>/dev/null | sed -n 's/^pool-holds=/&/p')"  # gnu-ok: chief kit is Linux-only; swallow-ok: a failed step leaves no holds file, which pool_dispositions reads as unchecked
        case "$holds" in '' | 'pool-holds=?') [ "$#" -eq 0 ] || rm -f "$(pool_holds_file "$doc")" ;; esac
        out="$(timeout -k 2 "$(tick_bound 40)" bash "$HERE/tick.sh" --pool-stale --doc "$doc" --repo "$repo" --prior "$file" 7>&- 2>/dev/null)" || out=""  # gnu-ok: chief kit is Linux-only; swallow-ok: a failed read reads skip
        if printf '%s\n' "$out" | grep -q '^pool-stale=' && ! printf '%s\n' "$out" | grep -q '^pool-stale=skip$'; then
            { printf '%s\n' "$out" > "$file.$$" && mv -f "$file.$$" "$file"; } || printf 'tick: pool-stale file not saved: %s\n' "$file" >&2
            rm -f "$file.$$"
        fi
    fi
    exec 7>&-
    printf '%s\n' "$out"
    [ -z "$holds" ] || printf '%s\n' "$holds"
}

# One interpretation for both the tick and waiter; stdin is a complete
# next-dispatchable.sh --dispositions snapshot, never a chief's claimed counts.
pool_dispositions() {
    local psf="" psm="" ledger="" holds=""
    if [ -n "$1" ]; then
        psm="${NEXT_DISPATCH_MIRROR:-$tick_mirror_default}"
        psf="$(pool_stale_file "$1" "$psm")"
        psm="$(realpath -m "$psm")"  # prim-ok: the mirror need not exist, which canon_path refuses; gnu-ok: chief kit is Linux-only
        ledger="$(holds_ledger "$1")"
        holds="$(pool_holds_file "$1")"
    fi
    python3 -I - "$1" "$psf" "$psm" "$ledger" "$holds" "$POOL_TARGET_RE" "$HERE/readiness.sh" "$(tick_bound 20)" 3<&0 <<'PY'
import glob, hashlib, json, os, re, subprocess, sys, time
rows = {}
text = open(3).read()
for line in text.splitlines():
    m = re.fullmatch(r"# disposition ([A-Z]+-\d+) (.+)", line)
    if m:
        rows[m[1]] = m[2]
# one line per key-carrying series row, joined to its row by the row's 1-based line number on stdin
for idx, line in enumerate(text.splitlines(), 1):
    f = line.split("\t")
    m = re.fullmatch(r"# disposition ([A-Z]+-\d+) .* held by series [\w.-]+", line)
    s = re.match(r"STACKABLE ([A-Z]+-\d+)(?: |$)", line)
    if f[0] == "SERIES" and len(f) > 2 and re.fullmatch(r"[A-Z]+-\d+(?:,[A-Z]+-\d+)*", f[2]):
        print("# pool-keys %d SERIES %s" % (idx, f[2]))
    elif s:
        print("# pool-keys %d STACKABLE %s" % (idx, s[1]))
    elif m:
        print("# pool-keys %d # %s" % (idx, m[1]))
dispatchable = set()
for line in text.splitlines():
    f = line.split("\t")
    if f[0] == "SERIES" and len(f) > 2 and re.fullmatch(r"[A-Z]+-\d+(?:,[A-Z]+-\d+)*", f[2]):
        dispatchable.update(f[2].split(","))
    elif f[0] in ("LOCAL", "LOCAL?", "CLOUD", "RESUME", "DESIGN") and len(f) > 1 and re.fullmatch(r"[A-Z]+-\d+", f[1]):
        dispatchable.add(f[1])
for key in sorted(dispatchable):
    print("# pool-dispatchable " + key)

projects = {k.split("-")[0] for k in rows}

def has_owner(target, key):
    m = re.match(r"(?:(?:operator|waits on|blocked by|after)\s+)?(?:([A-Z]+-\d+)\b|PRs?\s*#?\d+\b|[Dd]ecisions?\s*#?\d+\b)", target)
    if not m:
        return False
    return m[1] is None or (m[1] != key and m[1].split("-")[0] in projects)

decisions, invalid, unowned, held = {}, {}, {}, {}
closing = set()
holds_on = bool(sys.argv[1]) and sys.argv[4].startswith("on:")
target_re = re.compile(sys.argv[6])
def targets(rest):
    return target_re.findall(re.sub(r"(?<!\S)(?:authority|wake)=\S+", "", rest))
def gives_up(key, verb, rest):
    return verb != "slice" or not any(t for t in targets(rest) if t != key and (not re.fullmatch(r"[A-Z]+-\d+", t) or t.split("-")[0] == key.split("-")[0]))
def names_key(key, rest):
    return any(t != key and re.fullmatch(r"[A-Z]+-\d+", t) and t.split("-")[0] == key.split("-")[0] for t in targets(rest))
hrows, hwhy, mirror_stale = {}, "", False
if holds_on:
    try:
        hage = time.time() - os.path.getmtime(sys.argv[5])
        hd = json.load(open(sys.argv[5]))
        hrows = {r["key"]: r for r in hd.get("rows") or []}
        if hage > 1800:
            hrows, hwhy = {}, "the holds file is older than 30 min"
        elif (hd.get("release") or "") != sys.argv[4][3:]:
            hrows, hwhy = {}, "the holds file was written for release %s" % hd.get("release")
        else:
            mirror_stale = hd.get("mirror_fresh") is False
    except FileNotFoundError:
        hwhy = "no holds file"
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        hrows, hwhy = {}, "the holds file is unreadable"
if sys.argv[1]:
    try:
        doc = open(sys.argv[1]).read().splitlines()
    except OSError:
        print("# readiness ?")
        print("# pool-counts ?")
        sys.exit(0)
    try:
        with open(os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), "focus-drift.txt")) as f:
            closing = set(re.findall(r"^CLOSE-OR-DISPATCH ([A-Z]+-\d+) ", f.read(), re.M))
    except OSError:
        pass
    live = False
    for line in doc:
        if line.startswith("## "):
            live = line == "## Live state"
        if not live or not line.startswith("pool-disposition:"):
            continue
        value = line.split(":", 1)[1].strip()
        m = re.fullmatch(r"([A-Z]+-\d+) (slice|close|question|hold|park) (\S.*)", value)
        key = value.split()[0] if value else "?"
        hr = hrows.get(key)
        if not m or key in decisions or key in invalid or key in unowned or key in held \
                or (key not in rows and not (holds_on and gives_up(key, m[2], m[3]) and hr and hr.get("asks_operator") is True)):
            invalid[key] = "malformed, duplicate or unknown pool-disposition: " + value
        elif holds_on and gives_up(key, m[2], m[3]):
            if hwhy:
                held[key] = ("unchecked", "%s: %s" % (hwhy, value))
            elif not hr or hr.get("line") != hashlib.sha256(value.encode()).hexdigest()[:12]:
                held[key] = ("unchecked", "the line changed since the holds run: " + value)
            elif hr.get("class") in ("authority", "wake"):
                decisions[key] = value
            else:
                held[key] = (str(hr.get("class")), "%s: %s" % (hr.get("reason"), value))
        elif mirror_stale and names_key(key, m[3]):
            held[key] = ("unchecked", "the Jira mirror is stale or incomplete: " + value)
        elif not has_owner(m[3], key):
            unowned[key] = value
        else:
            decisions[key] = value
if not rows and not re.search(r"^# dropped from .+: 0 of 0 To Do", text, re.M):
    if sys.argv[1]:
        print("# readiness ?")
    print("# pool-counts ?")
    sys.exit(0)

ruled, readiness_lines = {}, ["# readiness ?"]
if sys.argv[1]:
    def age_text(seconds):
        return "%dm" % (seconds // 60) if seconds < 3600 else "%dh" % (seconds // 3600)
    ver = re.search(r"^# dropped from (\S+):", text, re.M)
    try:
        if not ver:
            raise ValueError("no version line")
        p = subprocess.run(["timeout", "-k", "2", sys.argv[8], "bash", sys.argv[7], "read", ver[1], "--mirror", sys.argv[3]],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True)
        if p.returncode != 0:
            raise ValueError("read failed")
        recs = sorted((json.loads(l) for l in p.stdout.splitlines() if l.strip()), key=lambda r: r["key"])
        blocked, rows_stale, sign_ages, stale_l, held_l, new_ruled = 0, 0, [], [], [], {}
        for r in recs:
            key, dec, age = r["key"], r["decision"], int(r["age_s"])
            if r["state"] == "stale":
                stale_l.append("# readiness-stale %s %s" % (key, r["why"]))
                rows_stale += r["why"] in ("stamp", "blocker-done")
            elif dec == "c":
                blocked += 1
                new_ruled[key] = r
                held_l.append("# readiness-held c %s blocker=%s age=%s" % (key, r["blocker"], age_text(age)))
            elif dec == "d":
                new_ruled[key] = r
                in_progress = r["cat"] == "In Progress"
                held_l.append("# readiness-held d %s blocker=%s age=%s%s" % (key, r["blocker"] or "-", age_text(age), " why=in-progress" if in_progress else ""))
                # only a d row the chief-sign count includes is an owed chief act, so only it has a reminder clock
                if not in_progress:
                    sign_ages.append(age)
                    held_l.append("# readiness-clock " + json.dumps(dict(version=ver[1], key=key, stamp=r['stamp'], since=r['since'], age_s=age)))
        sign = "%d" % len(sign_ages) + (":" + age_text(max(sign_ages)) if sign_ages else "")
        readiness_lines = ["# readiness %s blocked=%d chief-sign=%s rows-stale=%d" % (ver[1], blocked, sign, rows_stale)] + stale_l + held_l
        ruled = new_ruled
    except (ValueError, KeyError, TypeError, OSError):
        pass

stale_file, stale_mirror = sys.argv[2], sys.argv[3]
maxmerges = int(os.environ.get("TICK_POOL_MAX_MERGES") or 30)
def read_stale(path):
    try:
        return open(path).read().splitlines()
    except OSError:
        return None
stale_lines = read_stale(stale_file) if stale_file else None
if stale_lines is None and stale_file:
    others = sorted(glob.glob(os.path.join(os.path.dirname(stale_file), "tick-pool-stale-*.out")), key=lambda f: (os.path.getmtime(f), f), reverse=True)
    for other in others:
        got = read_stale(other)
        if got is not None and "# mirror=" + stale_mirror in got[:1]:
            stale_lines = got
            break
stale, changed = {}, {}
for line in stale_lines or []:
    m = re.fullmatch(r"STALE-DISPOSITION ([A-Z]+-\d+) line=([0-9a-f]{12}) (.*?)(?: carried)?", line)
    if m:
        targets = []
        for t in m[3].split():
            sm = re.fullmatch(r"(@[0-9a-f]+)=(\d+)-behind", t)
            targets.append("%s=%s" % (sm[1], "expired" if int(sm[2]) > maxmerges else "within") if sm else t)
        stale[m[1]] = (m[2], " ".join(targets))
    # the text names the oldest merge since the anchor, fixed until the chief re-stamps, and the stamp to
    # add as literal text: a filled-in time would change the text, and so wake the waiter, every run
    m = re.match(r"CHANGED-DISPOSITION ([A-Z]+-\d+) line=([0-9a-f]{12}) .*? since ([A-Z]+-\d+) ([0-9a-f]+) via ", line)
    if m:
        changed[m[1]] = (m[2], "%s merged %s since the line was written: re-read and stamp (<LL> <MM-DD> <HH:MM>Z)" % (m[3], m[4]))

inflight = disposed = 0
unresolved = []
for key, reason in rows.items():
    owned = bool(re.match(r"(?:in-flight )?owned by (?!a live worker$).+", reason))
    inflight += int(owned)
    holder = bool(re.search(r" held by (?:(?:live )?worker [\w.-]+|PR #\d+|series [\w.-]+)(?:$|\s)", reason)) or reason.startswith("stackable on ") or reason.startswith("held by fill-order ")
    blocker = bool(re.match(r"blocker-unknown [A-Z]+-\d+", reason)) or (reason.startswith("blocker ") and bool(re.search(r"[A-Z]+-\d+ \((?:(?!Done,|Closed,)[^()]+, live|reopened live)\)", reason)))
    sole = not (owned or holder or blocker) and key in decisions
    lh = hashlib.sha256(decisions[key].encode()).hexdigest()[:12] if sole else ""
    if key in invalid:
        unresolved.append(("invalid", key, invalid[key]))
    elif sole and key in stale and stale[key][0] == lh:
        unresolved.append(("stale", key, "its pool-disposition target is gone: %s; re-decide or rewrite the line" % stale[key][1]))
    elif sole and key in changed and changed[key][0] == lh:
        unresolved.append(("changed", key, changed[key][1]))
    elif sole and key in closing and re.match(r"[A-Z]+-\d+ question [Dd]ecisions?\s*#?\d+\b", decisions[key]):
        unresolved.append(("stale", key, "its question decision names no end: the key carries a CLOSE-OR-DISPATCH drift row; close the ticket or name a worker"))
    elif owned or holder or blocker or key in decisions:
        disposed += 1
    elif key in held:
        unresolved.append((held[key][0], key, held[key][1]))
    elif key in unowned:
        unresolved.append(("unowned", key, "pool-disposition names no owner or observable end: " + unowned[key]))
    else:
        unresolved.append((reason.split()[0], key, reason))
unres_keys = {k for _, k, _ in unresolved}
if ruled:
    kept = []
    for cls, key, reason in unresolved:
        r = ruled.get(key)
        if r is None or cls == "invalid" or key in held:
            kept.append((cls, key, reason))
        elif key in closing and re.fullmatch(r"[0-9]+", r["blocker"] or ""):
            kept.append(("stale", key, "its readiness row names decision %s, which has no observable end: the key carries a CLOSE-OR-DISPATCH drift row; close the ticket or name a worker" % r["blocker"]))
        else:
            disposed += 1
    unresolved = kept
if sys.argv[1]:
    print("\n".join(readiness_lines))
print("# pool-counts %d/%d/%d/%d" % (len(rows), inflight, disposed, len(unresolved)))
for cls, key, reason in sorted(unresolved):
    print("# pool-unresolved %s %s %s" % (cls, key, reason))
for key, reason in sorted(invalid.items()):
    if key not in rows:
        print("# pool-unresolved invalid %s %s" % (key, reason))
for key, (cls, reason) in sorted(held.items()):
    if key not in rows:
        print("# pool-unresolved %s %s %s" % (cls, key, reason))
lined = set(decisions) | set(unowned) | set(held)
listed = unresolved + [(c, k, r) for k, (c, r) in held.items() if k not in rows]
unheld = sorted({k for c, k, _ in listed if c in ("no-authority", "unowned") and k in lined})
unk = any(c == "unchecked" and k in lined for c, k, _ in listed)
if unheld or unk:
    print("pool-unheld=%d%s%s" % (len(unheld), "+?" if unk else "", ":" + ",".join(unheld) if unheld else ""))
for key, reason in sorted(rows.items()):
    if key not in dispatchable:
        print("# pool-left-out %s %s" % (key, reason))
owed = re.compile(r"\b(?:proof|signature|critic round|owed|go code)\b", re.I)
for key in sorted(dispatchable):
    if key in decisions and key not in unres_keys and key not in invalid:
        print("# pool-parked " + key)
        if owed.search(decisions[key]):
            print("# pool-chief-owed " + key)
PY
}

pool_holds() {
    python3 -I - "$@" "$POOL_TARGET_RE" "$HERE/../../lib" <<'PY'
import collections, datetime, fcntl, hashlib, json, os, re, subprocess, sys, tempfile
doc, ledger, state_file, out, open_tsv, manifest, repo, gh, noread, hroot, mirror, seed, target_re, lib = sys.argv[1:15]
target_re = re.compile(target_re)
state_dir = os.path.dirname(out)
now = datetime.datetime.now(datetime.timezone.utc)
if os.environ.get("TICK_NOW"):
    try:
        now = datetime.datetime.fromisoformat(os.environ["TICK_NOW"].replace("Z", "+00:00"))
    except ValueError:
        pass
iso = lambda d: d.strftime("%Y-%m-%dT%H:%M:%SZ")

def gives_up(key, verb, rest):
    rest = re.sub(r"(?<!\S)(?:authority|wake)=\S+", "", rest)
    return verb != "slice" or not any(t for t in target_re.findall(rest) if t != key and (not re.fullmatch(r"[A-Z]+-\d+", t) or t.split("-")[0] == key.split("-")[0]))

def text_prs(rest):
    return {int(n) for g in re.findall(r"\bPRs?\s*#?(\d+(?:\s*(?:,|and|&)\s*#?\d+)*)", rest) for n in re.findall(r"\d+", g)}
def wake_events(rest):
    return [e for w in re.findall(r"(?<!\S)wake=(\S+)", rest) for e in w.split(",") if e]
def wake_pr(e):
    m = re.fullmatch(r"pr:(\d+)|pr-(\d+)-merge", e)
    return int(m[1] or m[2]) if m else None

def parse(text):
    lines, cited, live = {}, set(), False
    for line in text:
        if line.startswith("## "):
            live = line == "## Live state"
        if live and line.startswith("pool-disposition:"):
            value = line.split(":", 1)[1].strip()
            m = re.fullmatch(r"([A-Z]+-\d+) (slice|close|question|hold|park) (\S.*)", value)
            if m:
                cited |= text_prs(m[3]) | {n for n in map(wake_pr, wake_events(m[3])) if n is not None}
            if m and m[1] not in lines and gives_up(m[1], m[2], m[3]):
                lines[m[1]] = (m[2], m[3], value)
    return lines, cited

lines_file = os.path.join(state_dir, "pool-lines.tsv")
def lineage(stem):
    m = re.match(r"HIMMEL-nextleg-\d{4}-\d{2}-\d{2}[A-Z]+-(.+)$", stem)
    return m[1] if m else stem
def stem_of(path):
    b = os.path.basename(path)
    return b[:-3] if b.endswith(".md") else b
def record(adds):
    os.makedirs(state_dir, exist_ok=True)
    with open(lines_file + ".lock", "a") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        try:
            got = [r.split("\t") for r in open(lines_file).read().splitlines()]
        except FileNotFoundError:
            got = []
        rows = [(r[0], r[1], frozenset(x for x in r[2].split(",") if x)) for r in got if len(r) == 3]
        changed = False
        for ts, stem, items in adds:
            last = next(((t, g) for t, s, g in reversed(rows) if s == stem), None)
            if last is None or last[1] != items or last[0] < iso(now - datetime.timedelta(days=7)):
                rows.append((ts, stem, items))
                changed = True
        newest = {}
        for t, s, _ in rows:
            newest[s] = max(newest.get(s, t), t)
        cut = iso(now - datetime.timedelta(days=14))
        kept = [r for r in rows if newest[r[1]] >= cut]
        if changed or len(kept) != len(rows):
            fd, tmp = tempfile.mkstemp(dir=state_dir, prefix=".pool-lines.tsv.")
            with os.fdopen(fd, "w") as f:
                f.write("".join("%s\t%s\t%s\n" % (t, s, ",".join(sorted(g))) for t, s, g in kept))
            os.replace(tmp, lines_file)
        return kept
def age_of(rows, stem, item):
    lin, order, latest, first = lineage(stem), [], {}, {}
    for t, s, g in rows:
        if lineage(s) != lin:
            continue
        if s not in latest:
            order.append(s)
        latest[s] = g
        if item in g and s not in first:
            first[s] = t
    n, since = 0, None
    for s in (order[order.index(stem)::-1] if stem in order else []):
        if item not in latest[s]:
            break
        n, since = n + 1, first.get(s)
    return n, since

if seed:
    adds = []
    try:
        listed = open(seed).read().splitlines()
    except OSError:
        print("pool-lines=?")
        sys.exit(0)
    for path in listed:
        m = re.search(r"(\d{4}-\d{2}-\d{2})", os.path.basename(path))
        try:
            got, _ = parse(open(path).read().splitlines())
        except OSError:
            continue
        if m:
            adds.append((m[1] + "T00:00:00Z", stem_of(path), frozenset("%s %s" % (k, v[0]) for k, v in got.items())))
    try:
        record(adds)
    except OSError:
        print("pool-lines=?")
        sys.exit(0)
    print("pool-lines=seeded:%d" % len(adds))
    sys.exit(0)

try:
    text = open(doc).read().splitlines()
except OSError:
    print("pool-holds=?")
    sys.exit(0)
lines, cited = parse(text)
stem = stem_of(doc)
try:
    aged = record([(iso(now), stem, frozenset("%s %s" % (k, v[0]) for k, v in lines.items()))])
except OSError:
    print("pool-holds=?")
    sys.exit(0)

prstate = None
nums = sorted(cited)
if not nums:
    prstate = {}
elif noread != "1":
    try:
        got = {}
        for i in range(0, len(nums), 100):
            chunk = nums[i:i + 100]
            q = "query($owner:String!,$name:String!){repository(owner:$owner,name:$name){%s}}" % " ".join(
                "p%d:issueOrPullRequest(number:%d){__typename ... on PullRequest{state}}" % (n, n) for n in chunk)
            r = subprocess.run([gh, "api", "graphql", "-F", "owner={owner}", "-F", "name={repo}", "-f", "query=" + q],
                               cwd=repo if os.path.isdir(repo) else None, capture_output=True, text=True, timeout=30,
                               env=dict(os.environ, GH_READ_NO_MAIN_FALLBACK="1"))
            for err in r.stderr.splitlines():
                if err.startswith("gh-read:"):
                    print(err, file=sys.stderr)
            found = json.loads(r.stdout).get("data", {}).get("repository")
            if not isinstance(found, dict):
                raise ValueError("no repository in the answer")
            for n in chunk:
                node = found.get("p%d" % n)
                if isinstance(node, dict) and node.get("__typename") == "PullRequest" and node.get("state"):
                    got[str(n)] = node["state"]
        prstate = got
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, AttributeError):
        prstate = None

open_prs = None
if open_tsv:
    try:
        open_prs = {}
        for row in open(open_tsv).read().splitlines():
            f = row.split("\t")
            if len(f) > 4 and f[0].isdigit():
                open_prs[int(f[0])] = (f[1], f[4] == "true")
    except OSError:
        open_prs = None
watched, worker_docs = None, []
if manifest:
    try:
        mf = json.load(open(manifest))
        watched = {int(w["pr"]) for w in mf.get("watch") or [] if isinstance(w, dict) and str(w.get("pr", "")).isdigit()}
        if any(mf.get(k) is not None and not isinstance(mf.get(k), list) for k in ("workers", "legs")):
            raise TypeError("the roster is not a list")
        legs = mf.get("workers") or mf.get("legs") or []
        worker_docs = [str(w["doc"]) for w in legs if isinstance(w, dict) and w.get("doc")]
    except (OSError, ValueError, TypeError, AttributeError):
        watched, worker_docs = None, []
worker_docs += (os.environ.get("WORKERS") or "").split()
states = None
def worker_state(path):
    global states
    if states is None:
        try:
            sys.path.insert(0, lib)
            from fleet_runtime import WorkerStates
            states = WorkerStates()
        except ImportError:
            states = lambda path: "unknown"
    return states(path)

def mirror_is_fresh():
    try:
        bound = int(os.environ.get("TICK_POOL_MIRROR_MAX") or 21600)
        cur = json.load(open(os.path.join(mirror, ".cursor.json")))
        synced = datetime.datetime.fromisoformat(str(cur["lastSync"]).replace("Z", "+00:00"))
        return cur.get("complete") is not False and (now - synced).total_seconds() <= bound
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return False
mirror_fresh = bool(mirror) and mirror_is_fresh()

def front(key):
    if not mirror:
        return None
    try:
        head = open(os.path.join(mirror, key + ".md")).read().split("\n---", 1)[0]
    except OSError:
        return None
    return {m[1]: m[2].strip() for m in (re.match(r"\s*([A-Za-z_]+):\s*(.*)$", l) for l in head.splitlines()) if m}

def under(path, base):
    base = os.path.normpath(base) if base else ""
    return bool(base) and (path == base or path.startswith(base.rstrip("/") + "/"))

Event = collections.namedtuple("Event", "state reason fired")
def event(e):
    n = wake_pr(e)
    if n is not None:
        if prstate is None:
            return Event("unchecked", "PR %d unread: the PR read failed or was paused" % n, False)
        s = prstate.get(str(n))
        if s is None:
            return Event("invalid", "PR %d not found" % n, False)
        return Event("valid", "", s in ("MERGED", "CLOSED"))
    m = re.fullmatch(r"done:([A-Z]+-\d+)", e)
    if m:
        if not mirror_fresh:
            return Event("unchecked", "done:%s unchecked: the Jira mirror is stale or incomplete" % m[1], False)
        f = front(m[1])
        if f is None:
            return Event("unchecked", "%s is not in the Jira mirror" % m[1], False)
        if f.get("statusCategory", "").strip('"') == "Done":
            return Event("valid", "", True)
        if open_prs is not None and any(re.search(r"(?<![A-Za-z0-9])%s(?![0-9])" % re.escape(m[1]), b, re.I) for b, _ in open_prs.values()):
            return Event("valid", "", False)
        found = [worker_state(d) for d in worker_docs if os.path.basename(d) == m[1] or os.path.basename(d).startswith(m[1] + "-")]
        if any(w not in ("wrapped", "unknown") for w in found):
            return Event("valid", "", False)
        if "unknown" in found:
            return Event("unchecked", "done:%s unchecked: a worker on it reads unknown" % m[1], False)
        if open_prs is None or watched is None:
            return Event("unchecked", "done:%s unchecked: the open-PR list or the fleet manifest is unread" % m[1], False)
        return Event("no-owner", "done:%s has no live owner" % m[1], False)
    m = re.fullmatch(r"date:(\d{4}-\d{2}-\d{2})(?:T(\d{2}):(\d{2})Z)?", e)
    if m:
        try:
            datetime.datetime.fromisoformat("%sT%s:%s:00+00:00" % (m[1], m[2] or "00", m[3] or "00"))
        except ValueError:
            return Event("invalid", "wake=%s is not a date" % e, False)
        return Event("timer-date", "", False)
    m = re.fullmatch(r"file:(.+)", e)
    if m:
        p = m[1]
        if not p.startswith("/") or ".." in p.split("/") or not (under(os.path.normpath(p), hroot) or under(os.path.normpath(p), state_dir)):
            return Event("invalid", "wake=%s is not an absolute path under the handover root or the state dir" % e, False)
        return Event("timer-file", "", False)
    return Event("invalid", "wake=%s is not pr:<n>, done:<KEY>, date:<date> or file:<path>" % e, False)

release = ledger[3:] if ledger.startswith("on:") else None
words = asks = None
why = "" if release else "the doc has no release: line"
if release:
    try:
        st = json.load(open(state_file))
        age = (now - datetime.datetime.fromisoformat(str(st["ts"]).replace("Z", "+00:00"))).total_seconds()
        if st.get("status") != "OK":
            why = "the release state is %s" % st.get("status")
        elif st.get("release", release) != release:
            why = "the release state file is for release %s" % st.get("release")
        elif age > 1800:
            why = "the release state file is %d min old" % (age // 60)
        else:
            words = [r for r in st.get("words_records") or [] if isinstance(r, dict)]
            asks = {str(k) for k in st.get("asks_operator_keys") or []}
    except FileNotFoundError:
        why = "no release state file"
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        why = "the release state file is unreadable"

rows = []
for key, (verb, rest, value) in (lines.items() if ledger.startswith("on:") else []):
    parts, said = [], None
    for ref in re.findall(r"(?<!\S)authority=(\S+)", rest):
        m = re.fullmatch(r"(O-[A-Za-z0-9._-]+-\d+)|decision-(\d+)", ref)
        if not m:
            parts.append(("invalid", "authority=%s is not an O- record id or decision-<n>" % ref))
        elif words is None:
            parts.append(("unchecked", "authority=%s unchecked: %s" % (ref, why)))
        else:
            hit = next((r for r in words if key in (r.get("keys") or []) and (r.get("id") == m[1] if m[1] else str(r.get("decision")) == m[2])), None)
            if hit:
                parts.append(("authority", ""))
                said = hit.get("verbatim")
            else:
                parts.append(("invalid", "authority=%s names no record of the operator's words for %s" % (ref, key)))
    events = wake_events(rest)
    ev = [event(e) for e in events]
    timers = list(dict.fromkeys(x.state[6:] for x in ev if x.state.startswith("timer-")))
    held_by = [x for x in ev if x.state == "valid"]
    fired = any(x.fired for x in held_by)
    parts += [(x.state, x.reason) for x in ev if x.state in ("invalid", "unchecked")]
    kinds = [k for k, _ in parts]
    first = lambda k: next(r for c, r in parts if c == k)
    if "invalid" in kinds:
        cls, reason = "invalid", first("invalid")
    elif "authority" in kinds:
        cls, reason = "authority", "on the operator's words"
    elif held_by and not fired and "unchecked" not in kinds:
        cls, reason = "wake", "on wake=" + ",".join(events)
    elif "unchecked" in kinds:
        cls, reason = "unchecked", first("unchecked")
    elif fired:
        cls, reason = "no-authority", "its wake=%s fired, and no operator words" % ",".join(events)
    elif timers:
        cls, reason = "no-authority", "wake=%s holds nothing: no live holder (decisions 1281, 1282)" % ",".join(timers)
    elif any(x.state == "no-owner" for x in ev):
        cls, reason = "no-authority", next(x.reason for x in ev if x.state == "no-owner")
    else:
        cls, reason = "no-authority", "no operator words and no wake"
    if not release and cls != "invalid":
        cls, reason = "unchecked", why
    waits = text_prs(rest) | {n for n in map(wake_pr, events) if n is not None}
    outside = None
    if watched is not None and open_prs is not None:
        outside = any(n in open_prs and open_prs[n][1] and n not in watched for n in waits)
    age_gen, first_seen = age_of(aged, stem, "%s %s" % (key, verb))
    age_days = None
    if first_seen:
        age_days = int((now - datetime.datetime.fromisoformat(first_seen.replace("Z", "+00:00"))).total_seconds() // 86400)
    rows.append({"key": key, "verb": verb, "class": cls, "reason": reason, "first_seen": first_seen, "age_gen": age_gen,
                 "age_days": age_days, "words": said, "fired": fired, "outside": outside, "wake": ",".join(events) or None,
                 "line": hashlib.sha256(value.encode()).hexdigest()[:12],
                 "asks_operator": None if asks is None else key in asks})

mode = "on" if ledger.startswith("on:") else "off:no-ledger"
body = {"ts": iso(now), "doc": os.path.abspath(doc), "mode": mode, "release": release, "rows": rows,
        "prs": None if prstate is None else dict(sorted(prstate.items(), key=lambda kv: int(kv[0])))}
if mode == "on":
    body["mirror_fresh"] = mirror_fresh
try:
    os.makedirs(os.path.dirname(out), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(out), prefix="." + os.path.basename(out) + ".")
    with os.fdopen(fd, "w") as f:
        f.write(json.dumps(body, indent=1, sort_keys=True) + "\n")
    os.replace(tmp, out)
except OSError:
    print("pool-holds=?")
    sys.exit(0)
for r in rows:
    print("# pool-hold %s %s %s" % (r["class"], r["key"], r["reason"]))
unhandled = sum(r["class"] not in ("authority", "wake") for r in rows)
print("pool-holds=" + (mode if mode != "on" else "%d/%d" % (unhandled, len(rows))))
PY
}

# chains=<ok|STALE:<n>/<m>>: <n> of the <m> steps in a focus-chains.json that the Jira mirror reads
# Done; the file regenerates from the chain registry (focus-refresh.sh), so a Done step
# means the order a HANDOFF quotes is out of date. skip on an unreadable file, or on a step with no
# readable mirror file when no Done step was found (the scan is incomplete); no Jira call.
chains_stale() { # <focus-chains.json> <mirror dir>
    python3 -I - "$1" "$2" <<'PY'
import json, re, sys
try:
    rows = json.load(open(sys.argv[1]))
    keys = [s["key"] for r in rows if isinstance(r, dict) for s in r.get("steps", []) if re.fullmatch(r"[A-Z]+-\d+", str(s.get("key", "")))]
except (OSError, ValueError, TypeError, AttributeError):
    print("skip")
    sys.exit(0)
done = unread = 0
for k in keys:
    try:
        done += bool(re.search(r'^statusCategory: "Done"$', open("%s/%s.md" % (sys.argv[2], k)).read().split("\n---", 1)[0], re.M))
    except OSError:
        unread += 1
print("STALE:%d/%d" % (done, len(keys)) if done else "skip" if unread else "ok")
PY
}

chains_unwired() {
    python3 -I - "$1" "$2" "$3" <<'PY'
import hashlib, os, re, sys
doc, mirror, record = sys.argv[1:4]
record = os.path.join(record, hashlib.sha256((os.path.realpath(doc) + "\n").encode()).hexdigest())
def front(key):
    try:
        return open("%s/%s.md" % (mirror, key)).read().split("\n---", 1)[0]
    except OSError:
        return None
def listed(head, field, key):
    m = re.search(r"^\s+%s:\s*(.*)$" % field, head, re.M)
    return bool(m) and key in re.findall(r"[A-Z][A-Z0-9_]*-\d+", m[1])
try:
    final = set(open(record).read().splitlines())
except OSError:
    final = set()
pairs, live = set(), False
for line in open(doc).read().splitlines():
    if line.startswith("## "):
        live = line == "## Live state"
    m = live and re.match(r"pool-disposition:\s+([A-Z][A-Z0-9_]*-\d+)\s+(?:question|slice)\s+after\s+([A-Z][A-Z0-9_]*-\d+)(?![A-Za-z0-9-])", line)
    if m and m[1] != m[2] and "%s blocks %s" % (m[2], m[1]) not in final:
        pairs.add((m[2], m[1]))
n = 0
for on, key in pairs:
    a, b = front(on), front(key)
    if a is None or b is None or any(re.search(r'^statusCategory: "Done"$', h, re.M) for h in (a, b)):
        continue
    n += not (listed(b, "blocked_by", on) or listed(a, "blocks", key))
print(n)
PY
}

# Two read-only re-checks on the Jira mirror, printed as `pool-stale=` and
# `residual-unversioned=` lines. pool-stale re-reads every Live-state pool-disposition: line
# whose target names a ticket key or `PR <n>`; a line is stale only when every named blocker
# is Done or merged, and an unreadable blocker prints `?`, never stale. residual-unversioned lists
# open residual tickets of an open focus-version ticket that carry no fixVersion, except a To Do ticket
# below High ruled into the backlog by its latest release-ruling comment (a mirror copy of the ruling;
# the release ledger is the record). It never
# rewrites the doc.
pool_stale() {
    python3 -I - "$@" <<'PY'
import datetime, glob, hashlib, json, os, re, subprocess, sys, time
doc, mirror, repo, prior, stale_file, mirror_real, holds, project = sys.argv[1:9]
if stale_file:
    print("# mirror=" + mirror_real)
    print("# stale-file=" + stale_file)

def front(key):
    try:
        text = open(os.path.join(mirror, key + ".md")).read()
    except OSError:
        return None
    head = text.split("\n---", 1)[0]
    out = {}
    for line in head.splitlines():
        m = re.match(r"\s*([A-Za-z_]+):\s*(.*)$", line)
        if m:
            out[m[1]] = m[2].strip()
    return out

if not (doc and os.path.isfile(doc) and os.path.isdir(mirror)):
    print("pool-stale=skip")
    print("pool-changed=skip")
    print("residual-unversioned=skip")
    sys.exit(0)

KEY = r"[A-Z][A-Z0-9_]*-\d+"
key_re = re.compile(r"\b%s-\d+\b" % re.escape(project))
latest = {}
live = False
for line in open(doc).read().splitlines():
    if line.startswith("## "):
        live = line == "## Live state"
    if live and line.startswith("pool-disposition:"):
        value = line.split(":", 1)[1].strip()
        m = re.fullmatch(r"(%s) (?:slice|close|question|hold|park) (\S.*)" % KEY, value)
        if m:
            refs = {k for k in key_re.findall(m[2]) if k != m[1]}
            prs = {n for g in re.findall(r"\bPRs?\s*#?(\d+(?:\s*(?:,|and|&)\s*#?\d+)*)", m[2]) for n in re.findall(r"\d+", g)}
            sha = re.search(r"(?<![\w-])@([0-9a-f]{7,40})\b", m[2])
            latest[m[1]] = (refs, prs, sha[1] if sha else "", hashlib.sha256(value.encode()).hexdigest()[:12], value)
lines = [(k, refs, prs, sha, h) for k, (refs, prs, sha, h, _) in latest.items() if refs or prs or sha]

# `@<sha>` is the head the chief ruled at; a ruling more than TICK_POOL_MAX_MERGES (30) commits behind
# main is stale whatever its blocker says, so a disposition copied forward from a predecessor expires
maxmerges = int(os.environ.get("TICK_POOL_MAX_MERGES") or 30)
def age(sha):
    for ref in ("origin/main", "HEAD"):
        r = subprocess.run(["git", "-C", repo, "rev-list", "--count", sha + ".." + ref], capture_output=True, text=True)
        if r.returncode == 0:
            return int(r.stdout.strip())
    return None

def read_prior(path):
    try:
        return open(path).read().splitlines()
    except OSError:
        return None
prior_lines = read_prior(prior) if prior else None
if prior_lines is None and stale_file:
    for other in sorted(glob.glob(os.path.join(os.path.dirname(stale_file), "tick-pool-stale-*.out")), key=lambda f: (os.path.getmtime(f), f), reverse=True):
        got = read_prior(other)
        if got is not None and got[:1] == ["# mirror=" + mirror_real]:
            prior_lines = got
            break
carry, ccarry = {}, {}
for line in prior_lines or []:
    m = re.fullmatch(r"(STALE-DISPOSITION (%s) line=([0-9a-f]{12}) .*?)(?: carried)?" % KEY, line)
    if m:
        carry[m[2]] = (m[3], m[1])
    m = re.fullmatch(r"(CHANGED-DISPOSITION (%s) line=([0-9a-f]{12}) .*? via (%s) .*?)(?: carried)?" % (KEY, KEY), line)
    if m:
        ccarry[m[2]] = (m[3], m[4], m[1])

prstate, hold, mirror_fresh = None, {}, None
try:
    if time.time() - os.path.getmtime(holds) <= 1800:
        hd = json.load(open(holds))
        prstate = None if hd.get("prs") is None else {str(k): v for k, v in hd["prs"].items()}
        hold = {r["key"]: r for r in hd.get("rows") or [] if r.get("fired") or r.get("outside") is True}
        mirror_fresh = hd.get("mirror_fresh")
except (OSError, ValueError, TypeError, KeyError, AttributeError):
    prstate, hold, mirror_fresh = None, {}, None

def state(kind, ref):
    if kind == "key":
        f = None if mirror_fresh is False else front(ref)
        if f is None:
            return "?"
        return "done" if f.get("statusCategory", "").strip('"') == "Done" else "open"
    s = (prstate or {}).get(ref)
    return "?" if s is None else ("done" if s in ("MERGED", "CLOSED") else "open")

def shown(kind, ref):
    if kind == "key":
        return {"done": "Done", "open": "open"}.get(state("key", ref), "?")
    return (prstate or {}).get(ref) or "?"

def targets(refs, prs, sha, n):
    parts = ["%s=%s" % (k, shown("key", k)) for k in sorted(refs, key=lambda k: int(k.split("-")[1]))]
    parts += ["PR#%s=%s" % (p, shown("pr", p)) for p in sorted(prs, key=int)]
    if sha:
        parts.append("@%s=%s" % (sha, "?" if n is None else "%d-behind" % n))
    return " ".join(parts)

def detail(key, refs, prs, sha, h, n):
    return "STALE-DISPOSITION %s line=%s %s" % (key, h, targets(refs, prs, sha, n))

stale, unreadable, details, ages = [], False, [], {}
for key, refs, prs, sha, h in lines:
    states = [state("key", k) for k in sorted(refs)] + [state("pr", p) for p in sorted(prs)]
    n = ages[key] = age(sha) if sha else None
    if sha and n is not None and n > maxmerges:
        verdict = "stale"
    elif sha and n is None:
        verdict = "unknown"
    elif not states or "open" in states:
        continue
    else:
        verdict = "unknown" if "?" in states else "stale"
    if verdict == "stale":
        if key not in stale:
            stale.append(key)
            details.append(detail(key, refs, prs, sha, h, n))
        continue
    unreadable = True
    if key in carry and carry[key][0] == h and "open" not in states and key not in stale:
        stale.append(key)
        details.append(carry[key][1] + " carried")
for key, (refs, prs, sha, h, value) in latest.items():
    r = hold.get(key)
    if r and r.get("line") == h and key not in stale:
        stale.append(key)
        cause = (["wake=%s=fired" % r.get("wake")] if r.get("fired") else []) + (["outside-PR=unwatched"] if r.get("outside") is True else [])
        details.append(" ".join(x for x in (detail(key, refs, prs, sha, h, ages.get(key)).rstrip(), " ".join(cause)) if x.strip()))
    elif prstate is None and re.search(r"(?<!\S)wake=\S", value):
        unreadable = True

def refdate():
    m = re.search(r"(\d{4})-(\d{2})-(\d{2})", os.path.basename(doc))
    if m:
        try:
            return datetime.date(int(m[1]), int(m[2]), int(m[3]))
        except ValueError:
            pass
    try:
        return datetime.datetime.fromtimestamp(os.path.getmtime(doc), datetime.timezone.utc).date()
    except OSError:
        return datetime.datetime.now(datetime.timezone.utc).date()
ref = refdate()

def stamped(value):
    best = None
    for mo, dd, hh, mi in re.findall(r"\([A-Z]{1,4}(?:-\d+)? (\d{2})-(\d{2})(?: (\d{2}):(\d{2})Z)?", value):
        year = ref.year - (int(mo) > ref.month)
        try:
            t = (datetime.datetime(year, int(mo), int(dd), int(hh), int(mi), tzinfo=datetime.timezone.utc) if hh
                 else datetime.datetime(year, int(mo), int(dd))).timestamp()
        except (ValueError, OverflowError):
            continue
        best = t if best is None else max(best, t)
    return best

def git_out(*args):
    try:
        r = subprocess.run(["git", "-C", repo] + list(args), capture_output=True, text=True, errors="replace", timeout=30)
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout if r.returncode == 0 else None

def committed(sha):
    out = git_out("log", "-1", "--format=%ct", sha, "--")
    return int(out) if out and out.strip().isdigit() else None

def merges(since):
    for ref_name in ("origin/main", "HEAD"):
        out = git_out("log", "--first-parent", "--since=" + datetime.datetime.fromtimestamp(since, datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S +0000"),
                      "--format=%h%x09%cI%x09%s", ref_name, "--")
        if out is not None:
            got = []
            for row in out.splitlines():
                f = row.split("\t", 2)
                try:
                    got.append((datetime.datetime.fromisoformat(f[1]).timestamp(), f[0], f[2]))
                except (IndexError, ValueError):
                    continue
            return got
    return None

judged = []
for key, refs, prs, sha, h in lines:
    if key in stale:
        continue
    open_keys = [k for k in sorted(refs, key=lambda k: int(k.split("-")[1])) if state("key", k) == "open"]
    st, anchor = stamped(latest[key][4]), None
    tried = bool(open_keys) and (bool(sha) or st is not None)
    if tried:
        t = committed(sha) if sha else None
        if not sha or t is not None:
            anchor = max(x for x in (t, st) if x is not None)
    judged.append((key, refs, prs, sha, h, open_keys, tried, anchor))
anchors = [a for *_, a in judged if a is not None]
log = merges(min(anchors)) if anchors else None

changed, cunread, cdetails = [], False, []
for key, refs, prs, sha, h, open_keys, tried, anchor in judged:
    done = anchor is not None and log is not None
    hits = []
    for t, c, subject in (log if done else []):
        k = next((k for k in open_keys if "[%s]" % k in subject), None)
        if t > anchor and k:
            hits.append((c, subject, k))
    if hits:
        changed.append(key)
        cdetails.append("CHANGED-DISPOSITION %s line=%s %s since %s %s via %s %s %s" % (
            key, h, targets(refs, prs, sha, ages[key]), hits[-1][2], hits[-1][0], hits[0][2], hits[0][0], hits[0][1][:80]))
        continue
    if done:
        continue
    cunread = cunread or tried
    if key in ccarry and ccarry[key][0] == h and state("key", ccarry[key][1]) in ("open", "?"):
        changed.append(key)
        cdetails.append(ccarry[key][2] + " carried")
        cunread = True

for line in details + cdetails:
    print(line)
tail = stale + (["?"] if unreadable else [])
print("pool-stale=" + (("%d:%s" % (len(stale), ",".join(tail))) if stale else ("?" if unreadable else "0")))
ctail = changed + (["?"] if cunread else [])
print("pool-changed=" + (("%d:%s" % (len(changed), ",".join(ctail))) if changed else ("?" if cunread else "0")))

focus = ""
for line in open(doc).read().splitlines():
    m = re.match(r"focus-version:\s*(\S+)", line)
    if m:
        focus = m[1]
        break
if not re.match(r"v\d", focus):
    focus = ""
    try:
        for row in open(mirror.rstrip("/") + ".versions.tsv").read().splitlines():
            c = row.split("\t")
            if len(c) > 1 and c[1] == "false":
                focus = c[0]
                break
    except OSError:
        pass
KEY_RE = r"(?<![A-Za-z0-9_])[A-Za-z][A-Za-z0-9_]*-\d+"
found = []
if focus:
    for name in sorted(os.listdir(mirror)):
        if not name.endswith(".md"):
            continue
        f = front(name[:-3])
        if not f or f.get("statusCategory", "").strip('"') == "Done" or f.get("fixVersions", "[]") != "[]":
            continue
        if not any(l == '"residual"' or re.fullmatch(r'"residual-depth-[1-9]\d*"', l) for l in (x.strip() for x in f.get("labels", "").strip("[]").split(","))):
            continue
        # a To Do ticket below High whose last release-ruling comment (after the Comments heading) is its own
        # BACKLOG ruling, or a MOVE to the backlog, is ruled into the backlog, not unversioned. A ticket in
        # progress or of priority High or above stays counted, and so does one whose last ruling line fails
        # to parse.
        rl = [x for x in open(os.path.join(mirror, name)).read().partition("\n## Comments\n")[2].splitlines() if x.startswith("[release-ruling ")]
        rm = re.match(r"\[release-ruling [^\]]*\] RULING \S+ \S+ [A-Z-]+ (\S+) \S+ \S+→(\S+) ([A-Z-]+) \S+ sector=", rl[-1]) if rl else None
        if rm and rm[1] == name[:-3] and (rm[3] == "BACKLOG" or (rm[3] == "MOVE" and rm[2] == "backlog")) \
                and f.get("statusCategory", "").strip('"') == "To Do" and f.get("priority", "").strip('"') not in ("High", "Highest"):
            continue
        for target in re.findall(KEY_RE, f.get("relates", "")) + re.findall(KEY_RE, f.get("parent", "")):
            p = front(target)
            if p and p.get("statusCategory", "").strip('"') != "Done" and ('"%s"' % focus) in p.get("fixVersions", ""):
                found.append(name[:-3])
                break
print("residual-unversioned=" + (("%d:%s" % (len(found), ",".join(found))) if found else "0"))
PY
}

verbose=0
burn=0
pool_mode=0
stale_mode=0
holds_mode=0
ph_state=""
ph_prs=""
ph_mirror=""
ph_seed=""
ps_prior=""
emit_fp=0
ready_mode=0
ready_dir=""
DOC="${DOC:-}"
TOKEN="${TOKEN:-}"
WORKERS="${WORKERS:-}"
WORKERS_FROM="${WORKERS_FROM:-}"
REPO="${REPO:-$(cd "$HERE/../../.." && pwd)}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --verbose) verbose=1; shift ;;
        --burn) burn=1; shift ;;
        --emit-fp) emit_fp=1; shift ;;
        --ready-mismatch) ready_mode=1; shift ;;
        --pool-dispositions) pool_mode=1; shift ;;
        --pool-stale) stale_mode=1; shift ;;
        --pool-holds) holds_mode=1; shift ;;
        --doc|--token|--workers|--workers-from|--handover-dir|--repo|--ready-dir|--prior|--state-file|--open-prs|--mirror|--seed-age)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            case "$1" in
                --seed-age) ph_seed="$2" ;;
                --state-file) ph_state="$2" ;;
                --mirror) ph_mirror="$2" ;;
                --open-prs) ph_prs="$2" ;;
                --prior) ps_prior="$2" ;;
                --doc) DOC="$2" ;;
                --token) TOKEN="$2" ;;
                --workers) WORKERS="$2" ;;
                --workers-from) WORKERS_FROM="$2" ;;
                --handover-dir) HANDOVER_DIR="$2" ;;
                --repo) REPO="$2" ;;
                --ready-dir) ready_dir="$2" ;;
            esac
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

# queue-lock.sh is a child process and must resolve the same external root when
# --handover-dir (rather than an already-exported env var) supplied it.
[ -z "${HANDOVER_DIR:-}" ] || export HANDOVER_DIR

if [ -n "${HANDOVER_DIR:-}" ]; then
    root="$(handover_root 2>/dev/null)" || root=""
else
    root="$(cd "$REPO" 2>/dev/null && handover_root 2>/dev/null)" || root=""
fi

resolve_doc() {
    case "$1" in
        /*) printf '%s\n' "$1" ;;
        *.md) printf '%s/%s\n' "$root" "$1" ;;
        *) printf '%s/%s.md\n' "$root" "$1" ;;
    esac
}

if [ "$pool_mode" -eq 1 ]; then
    [ -z "$DOC" ] || DOC="$(resolve_doc "$DOC")"
    pool_dispositions "$DOC"
    exit $?
fi

if [ "$holds_mode" -eq 1 ]; then
    if [ -n "$ph_seed" ]; then
        pool_holds "" off "" "${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}/pool-holds-.json" "" "" "" "" 1 "" "" "$ph_seed"
        exit 0
    fi
    [ -n "$DOC" ] || { usage >&2; exit 2; }
    DOC="$(resolve_doc "$DOC")"
    ph_stem="${DOC##*/}"
    ph_noread=0
    if holds_gh_paused; then export GH_READ_OFF=1; ph_noread=1; fi
    export WORKERS
    pool_holds "$DOC" "$(holds_ledger "$DOC")" "${ph_state:-${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}/release-state-${ph_stem%.md}.json}" \
        "$(pool_holds_file "$DOC")" "$ph_prs" "$WORKERS_FROM" "$REPO" "${TICK_GH_CMD:-$GH_READ_BIN}" "$ph_noread" "$root" "${ph_mirror:-${NEXT_DISPATCH_MIRROR:-}}" ""
    exit 0
fi

if [ "$stale_mode" -eq 1 ]; then
    [ -z "$DOC" ] || DOC="$(resolve_doc "$DOC")"
    ps_mirror="${NEXT_DISPATCH_MIRROR:-$tick_mirror_default}"
    ps_self=""; ps_mirror_real=""
    if [ -n "$DOC" ]; then
        ps_self="$(pool_stale_file "$DOC" "$ps_mirror")"
        ps_mirror_real="$(realpath -m "$ps_mirror")"  # prim-ok: the mirror need not exist, which canon_path refuses; gnu-ok: chief kit is Linux-only
    fi
    pool_stale "$DOC" "$ps_mirror" "$REPO" "$ps_prior" "$ps_self" "$ps_mirror_real" "${DOC:+$(pool_holds_file "$DOC")}" "$(jira_project_key)"
    exit $?
fi

quota_items=""
quota_floor="${GHQ_SCAN_FLOOR:-500}"
case "$quota_floor" in '' | *[!0-9]*) quota_floor=500 ;; esac
tick_reads_off() { export GH_READ_OFF=1; }
tick_deadline_off() { [ "$SECONDS" -lt "$tick_deadline" ] || tick_reads_off; }
tick_epoch_hm() {
    local hm=""
    [ -z "${1:-}" ] || hm="$(date -d "@$1" +%H:%M 2>/dev/null || date -r "$1" +%H:%M 2>/dev/null)" || hm=""
    printf '%s' "${hm:-?}"
}
quota_add() {
    case ",$quota_items," in *",$1:"*) return 0 ;; esac
    quota_items="${quota_items:+$quota_items,}$1:$2"
}
quota_stall() {
    case ",$quota_items," in
        *",$1:stall,"*) return 0 ;;
        *",$1:"*) quota_items="$(printf '%s' "$quota_items" | tr ',' '\n' | grep -v -F "$1:" | paste -sd, -)" ;;  # swallow-ok: an empty remainder is the empty list
    esac
    quota_items="${quota_items:+$quota_items,}$1:stall"
}
quota_ready=0
if [ -f "$HERE/../../lib/gh-quota.sh" ]; then
    # shellcheck source=../../lib/gh-quota.sh
    . "$HERE/../../lib/gh-quota.sh" && quota_ready=1
fi
if [ "$quota_ready" -eq 1 ]; then
    ghq_refresh 2>/dev/null
    for q_tok in main read; do
        for q_bucket in graphql core; do
            ghq_read "$q_tok" "$q_bucket" || continue
            case "$GHQ_STATE" in
                timed-out) quota_stall "$q_tok.$q_bucket"; tick_reads_off ;;
                refused) quota_add "$q_tok.$q_bucket" "${GHQ_REMAINING:-0}@$(tick_epoch_hm "$GHQ_RESET")" ;;
                ok) if [ -n "$GHQ_REMAINING" ] && [ "$GHQ_REMAINING" -lt "$quota_floor" ]; then quota_add "$q_tok.$q_bucket" "$GHQ_REMAINING@$(tick_epoch_hm "$GHQ_RESET")"; fi ;;
            esac
        done
    done
fi

# the fleet manifest is re-read on every run. An unreadable one is
# a failed tick (before the heartbeat or any other side effect), never an empty
# fleet that reads as every worker gone.
from_docs=""
if [ -n "$WORKERS_FROM" ] && ! from_docs="$(bash "$HERE/fleet-manifest.sh" list "$WORKERS_FROM")"; then
    printf 'tick: cannot read fleet manifest: %s\n' "$WORKERS_FROM" >&2
    exit 1
fi

# uniq_join <sep> <comma list> -- sorted, de-duplicated, re-joined with <sep>.
uniq_join() {
    printf '%s\n' "$2" | tr ',' '\n' | awk 'NF' | sort -u | tr '\n' "$1" | sed 's/.$//'
}

# a worker doc's label (N<k>) and the session names it may run under
# come from ONE derivation, scripts/lib/worker-identity.sh (sourced above). The two
# used to be separate local regexes -- worker_label() here, undated_stem() -- that
# no test ever tried against a name the harness produced, so a doc filed per
# worker-brief-template.md joined to neither a session nor a legs: label.

csv_add() {
    if [ -n "$1" ]; then
        printf '%s,%s' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}

tick_read_text() {
    local __t=""
    case "$2" in "$root/inbox/"*) ;; *) return 1 ;; esac
    case "/${2#"$root/inbox/"}" in */../*|*/..) return 1 ;; esac
    [ -r "$2" ] || return 1
    ! IFS= read -r -d '' __t < "$2" || return 1
    while [ "${__t%$'\n'}" != "$__t" ]; do __t="${__t%$'\n'}"; done
    printf -v "$1" '%s' "$__t"
}

# worker_tail_status is shared with close-wrapped-worker.sh's WRAPPED
# gate, so the two readers can never accept different marker-bullet shapes.
# shellcheck source=../../lib/worker-tail-status.sh
. "$HERE/../../lib/worker-tail-status.sh"
# worker_handoff_tail is shared with close-wrapped-worker.sh, so the tick counts as closable
# exactly the named hand-off the close accepts.
# shellcheck source=../../lib/worker-successor.sh
. "$HERE/../../lib/worker-successor.sh"

# ready_mismatch_scan <bucket-dir> -- READY claims a judge or the diff contradicts
# Prints TSV: one `M1a|M1b|M1c <pr> <head12> <model>` row per flag,
# `COUNT <ready> <flagged> <judged> <nogo> <unchecked>`, one `MODEL <m> <judged> <nogo>`
# row per model, and `ALERT <reason>` rows. rc 1 = nothing to read (no bucket, no list).
#   M1a  the READY head is the head a judge record NO-GO'd: any <bucket>/verdicts/<qid>/*.md
#        carrying a `pr: <n>` line and a `**NO-GO** for head` line at the full head;
#        listed and counted in the nogo rate, not in <flagged>: a NO-GO is the review loop working
# A scan past TICK_READY_BUDGET_SEC (default 30) stops reading gh, counts the rest
# unchecked and prints a `PARTIAL` row.
#   M1b  the READY says it touches no trust path, the PR's files hit ci-trust-paths.txt
#   M1c  the PR's files hit ci-trust-paths.txt, the READY never mentions trust
# M1b/M1c skip a PR that is already merged (one `gh pr view --json state` per candidate, a
# MERGED answer cached as <pr>-<head>.merged); a failed state read leaves the row flagged.
# Changed-file lists come from the ready-files cache under TICK_STATE_DIR (keyed
# <pr>-<head>, so a re-pushed head is a fresh row); a miss costs one `gh pr view`,
# at most 20 per scan, and past that the READY is counted unchecked, never clean.
ready_mismatch_scan() {
    local dir="$1" tp="$REPO/scripts/ci/ci-trust-paths.txt" days="${TICK_READY_WINDOW_DAYS:-1}"
    local cache="${TICK_STATE_DIR:-$HOME/.himmel/state}/ready-files" ghcmd="${TICK_GH_CMD:-$GH_READ_BIN}"
    local budget=20 pats rec vidx cap t0 partial=0 left doc model line pr head claim files hit jv
    [ -d "$dir" ] && [ -r "$tp" ] || return 1
    case "$days" in ''|*[!0-9]*) days=1 ;; esac
    local window_min=$((10#$days * 1440))
    pats="$(mktemp)" && rec="$(mktemp)" && vidx="$(mktemp)" || return 1
    grep -vE '^[[:space:]]*(#|$)' "$tp" > "$pats"
    cap="${TICK_READY_BUDGET_SEC:-30}"
    case "$cap" in ''|*[!0-9]*) cap=30 ;; esac
    cap="$(tick_bound "$cap")"
    t0=$SECONDS
    # verdict index, one `<pr> <head> GO|NO-GO` row per record: judges file by qid
    # (verdicts/<qid>/<name>.md) and name the PR on a `pr:` line inside
    # shellcheck disable=SC2016  # the backticks are literal verdict text
    find "$dir/verdicts" -mindepth 2 -maxdepth 2 -name '*.md' -print0 2>/dev/null | xargs -0 -r awk '
        FNR == 1 { v = ""; h = ""; p = ""; emitted = 0 }
        v == "" && match($0, /^\*\*(NO-GO|GO)\*\* for head `/) {
            h = substr($0, RLENGTH + 1, 40)
            if (h ~ /^[0-9a-f]+$/ && length(h) == 40) v = ($0 ~ /^\*\*NO-GO/) ? "NO-GO" : "GO" }
        p == "" && /^pr: [0-9]+[ \t]*$/ { p = $2 }
        v != "" && p != "" && !emitted { print p, h, v; emitted = 1 }' > "$vidx"  # swallow-ok: no verdict files leaves the judge column at none
    mkdir -p "$cache" 2>/dev/null
    local us=$'\x1f' seen=" " vtext re_ready='^.*READY[^0-9a-f]*([0-9]+)[[:space:]]+([0-9a-f]{40}).*$' re_none
    re_none='no (ci[- ])?trust[- ]paths?|trust[- ]paths?: (none|no)\b|not a trust path|docs[- ]only|touch(es)? no trust|trust[- ]paths?:? (not touched|untouched)|not touch(es)? (a |any )?(ci[- ])?trust'
    vtext="$(<"$vidx")"
    # shellcheck disable=SC2016  # the awk program is single-quoted on purpose
    while IFS="$us" read -r model line; do
        [ -n "$model" ] || model=unknown
        if [[ $line =~ $re_ready ]]; then pr="${BASH_REMATCH[1]}"; head="${BASH_REMATCH[2]}"; else pr=""; head=""; fi
        if [ -z "$pr" ] || [ -z "$head" ]; then
            continue
        fi
        case "$seen" in *" $pr-$head "*) continue ;; esac
        shopt -s nocasematch
        if [[ $line =~ $re_none ]]; then claim=none
        elif [[ $line == *trust* ]]; then claim=named
        else claim=silent; fi
        shopt -u nocasematch
        files=""
        if [ -r "$cache/$pr-$head" ]; then
            files="$(<"$cache/$pr-$head")"
        elif [ -n "$(find "$cache" -maxdepth 1 -name "$pr-$head.fail" -mmin -15 2>/dev/null)" ]; then  # swallow-ok: an unreadable cache means no backoff, the budget still bounds the calls
            :  # a lookup that failed in the last 15 minutes is not retried, so it cannot starve later READYs
        elif [ "$budget" -gt 0 ] && [ $((SECONDS - t0)) -ge "$cap" ]; then
            partial=1  # the wall-clock budget is spent: this READY stays unchecked
        elif [ "$budget" -gt 0 ]; then
            budget=$((budget - 1))
            left=$((cap - (SECONDS - t0)))
            [ "$left" -gt 10 ] && left=10
            [ "$left" -ge 1 ] || left=1
            # the first line is the PR's current head: a list read after a later push is not this READY's diff
            if files="$(cd "$REPO" && timeout -k 2 "$left" "$ghcmd" pr view "$pr" --json headRefOid,files -q '.headRefOid, .files[].path' 2>/dev/null)" && [ "${files%%$'\n'*}" = "$head" ]; then  # swallow-ok: a failed gh read leaves hit="?", counted unchecked, never clean
                files="${files#*$'\n'}"
                printf '%s\n' "$files" > "$cache/$pr-$head" 2>/dev/null
            else
                files=""
                : > "$cache/$pr-$head.fail"
            fi
        fi
        if [ -z "$files" ]; then hit="?"
        elif grep -Eq -f "$pats" <<<"$files"; then hit=1
        else hit=0; fi
        if [ "$hit" = 1 ] && [ "$claim" != named ]; then
            if [ -e "$cache/$pr-$head.merged" ]; then
                hit=0
            elif [ "$budget" -gt 0 ] && [ $((SECONDS - t0)) -lt "$cap" ]; then
                budget=$((budget - 1))
                left=$((cap - (SECONDS - t0)))
                [ "$left" -gt 10 ] && left=10
                if [ "$(cd "$REPO" && timeout -k 2 "$left" "$ghcmd" pr view "$pr" --json state -q .state 2>/dev/null)" = MERGED ]; then  # swallow-ok: a failed state read leaves the READY flagged, never clean
                    : > "$cache/$pr-$head.merged" 2>/dev/null
                    hit=0
                fi
            fi
        fi
        jv=none
        if [[ $'\n'"$vtext"$'\n' == *$'\n'"$pr $head NO-GO"$'\n'* ]]; then jv=NO-GO
        elif [[ $'\n'"$vtext"$'\n' == *$'\n'"$pr $head GO"$'\n'* ]]; then jv=GO; fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$pr" "$head" "$model" "$claim" "$hit" "$jv" >> "$rec"
        seen="$seen$pr-$head "
    done < <(find "$dir" -maxdepth 1 -name '*.md' -mmin "-$window_min" 2>/dev/null | sort | awk -v us="$us" '
        { f = $0; mdl = ""; got = 0; n = 0
          while ((getline l < f) > 0) {
              if (!got && l ~ /^# .*\(claude-[A-Za-z0-9.-]+[,)]/) {
                  got = 1; s = l
                  while (match(s, /\(claude-[A-Za-z0-9.-]+[,)]/)) { mdl = substr(s, RSTART + 1, RLENGTH - 2); s = substr(s, RSTART + 1) } }
              if (l ~ /^- ([0-9][0-9]?:[0-9][0-9][[:space:]]+)?(\*\*)?READY[^A-Za-z0-9_]/) ln[++n] = l
          }
          close(f)
          for (i = 1; i <= n; i++) print mdl us ln[i] }' 2>/dev/null)
    awk -F'\t' '
        { r++; m[$3]++; if ($5 == "?") unc++
          if ($6 != "none") { j++; mj[$3]++ }
          if ($6 == "NO-GO") { n++; mn[$3]++ }
          f = 0
          if ($6 == "NO-GO") printf "M1a\t%s\t%s\t%s\n", $1, substr($2, 1, 12), $3
          if ($5 == "1" && $4 == "none") { f = 1; printf "M1b\t%s\t%s\t%s\n", $1, substr($2, 1, 12), $3; tm++ }
          if ($5 == "1" && $4 == "silent") { f = 1; printf "M1c\t%s\t%s\t%s\n", $1, substr($2, 1, 12), $3; tm++ }
          flagged += f }
        END { printf "COUNT\t%d\t%d\t%d\t%d\t%d\n", r, flagged, j, n, unc
              for (k in m) printf "MODEL\t%s\t%d\t%d\n", k, mj[k], mn[k]
              if (tm > 0) printf "ALERT\ttrust-path claim mismatch x%d\n", tm
              if (j >= 5 && n * 100 > j * 40) printf "ALERT\tNO-GO-at-head rate %d%% over 40%%\n", n * 100 / j
              for (k in m) if (mj[k] >= 10 && n > 0 && mn[k] * j >= 2 * n * mj[k]) printf "ALERT\t%s NO-GO rate at 2x the fleet\n", k }
    ' "$rec"
    [ "$partial" -eq 0 ] || printf 'PARTIAL\t%s\n' "$cap"
    rm -f "$pats" "$rec" "$vidx"
}

clock="$(date +%H:%M 2>/dev/null)" || clock="??:??"

console_doc=""
[ -n "$DOC" ] && console_doc="$(resolve_doc "$DOC")"
if [ "$ready_mode" -eq 1 ]; then
    [ -n "$ready_dir" ] || ready_dir="${console_doc%/*}"
    ready_mismatch_scan "$ready_dir" || { echo "tick: no READY data under '$ready_dir'" >&2; exit 1; }
    exit 0
fi
tick_reads_file=""
command -v perl >/dev/null 2>&1 && { tick_reads_file="$(mktemp "${TICK_TMPDIR:-${TMPDIR:-/tmp}}/tick-reads.XXXXXX" 2>/dev/null)" || tick_reads_file=""; }  # swallow-ok: no file leaves reads= absent
if [ -n "$tick_reads_file" ]; then export GH_READ_USED_FILE="$tick_reads_file"; else unset GH_READ_USED_FILE; fi
hb=skip
if [ -n "$console_doc" ] && [ -n "$TOKEN" ]; then
    if bash "$REPO/scripts/handover/queue-lock.sh" heartbeat "$console_doc" "$TOKEN" >/dev/null 2>&1; then
        hb=ok
    else
        hb=fail
    fi
fi

# --workers accepts space- and/or comma-separated entries. `for worker
# in $WORKERS` word-splits on IFS whitespace only, so a comma-joined value was
# silently one iteration over one nonexistent path. Normalize commas to
# spaces once so both loops below (this one and the --burn loop) split
# identically regardless of which separator was used.
WORKERS_SPLIT="${WORKERS//,/ }"
# --workers-from adds the fleet manifest's docs (read above, before
# any side effect). A doc named on both is judged once (first spelling wins),
# compared by the path it resolves to, so a relative --workers entry matches its
# absolute manifest entry.
if [ -n "$WORKERS_FROM" ]; then
    legs_seen=" "
    legs_union=""
    for leg in $WORKERS_SPLIT $from_docs; do
        leg_key="$(resolve_doc "$leg")"
        case "$legs_seen" in *" $leg_key "*) continue ;; esac
        legs_seen="$legs_seen$leg_key "
        legs_union="$legs_union $leg"
    done
    WORKERS_SPLIT="$legs_union"
fi

# a worker that never went LIVE (a backgrounded or forked launch that
# lost its preface, so it never took its lock or wrote a bullet) holds the same
# FREE a lost lock does, forever, so the waiter's key never moved and nothing
# woke the chief. NOLIVE is FREE plus a clock; FORKED is FREE plus a
# transcript that ended in a continued-in record. Both are workers= labels only --
# lock_status itself (procs=, closable, held_workers) is untouched.
nolive_min="${TICK_NOLIVE_MIN:-10}"
case "$nolive_min" in ''|*[!0-9]*) nolive_min=10 ;; esac
nolive_min=$((10#$nolive_min))
# the worker preface's GO-hold is 30 minutes; a READY older than that
# with no GO file reads READY!stale in tails=.
go_stale_min="${TICK_GO_STALE_MIN:-30}"
case "$go_stale_min" in ''|*[!0-9]*) go_stale_min=30 ;; esac
go_stale_min=$((10#$go_stale_min))
hold_min="${TICK_HOLD_MIN:-20}"
case "$hold_min" in ''|*[!0-9]*) hold_min=20 ;; esac
hold_min=$((10#$hold_min))
idle_min="${TICK_IDLE_MIN:-45}"
case "$idle_min" in ''|*[!0-9]*|??????????*) idle_min=45 ;; esac
idle_min=$((10#$idle_min))

# launch_dir_default: the chief work dir the <name>.launch.log files live in.
launch_dir_default() {
    if [ -n "${TICK_LAUNCH_DIR:-}" ]; then
        printf '%s\n' "$TICK_LAUNCH_DIR"
    elif [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR/himmel-chief" ]; then
        printf '%s\n' "$XDG_RUNTIME_DIR/himmel-chief"
    else
        printf '%s\n' "${TMPDIR:-/tmp}/himmel-chief-$(id -u)"
    fi
}

# leg_start_epoch <worker doc> <candidate names, comma list> -- when the worker was
# dispatched: the fleet manifest's `added` time, else the newest launch-log
# `armed:` line naming the doc or a candidate session, else the doc's mtime.
leg_start_epoch() {
    local doc="$1" cands="$2" t="" ts line armed
    if [ -n "$WORKERS_FROM" ] && [ -r "$WORKERS_FROM" ]; then
        ts="$(jq -r --arg d "$doc" "$JQ_W"'[W[] | select(.doc == $d) | .added][0] // empty' "$WORKERS_FROM" 2>/dev/null)" || ts=""
        [ -z "$ts" ] || t="$(date -d "$ts" +%s 2>/dev/null)" || t=""  # gnu-ok: Linux-only kit
    fi
    if [ -z "$t" ]; then
        armed="$(find "$(launch_dir_default)" -maxdepth 2 -name '*.launch.log' -exec grep -hF ' armed: name=' {} + 2>/dev/null)"  # gnu-ok: Linux-only kit
        line="$(printf '%s\n' "$armed" | awk -v d="doc=$doc" -v c=",$cands," '
            { n = $3; sub(/^name=/, "", n); if (index(c, "," n ",") || index($0, " " d " ")) { if ($1 > last) last = $1 } }
            END { if (last != "") print last }')"
        if [ -n "$line" ]; then
            t="$(date -d "${line/_/ }" +%s 2>/dev/null)" || t=""  # gnu-ok: Linux-only kit
        fi
    fi
    [ -n "$t" ] || t="$(stat -c %Y "$doc" 2>/dev/null)" || t=""  # gnu-ok: Linux-only kit
    printf '%s' "$t"
}

# tick_title_index: the transcripts in the fork window and the customTitle strings each names,
# one `<file>:"customTitle":"<title>"` line apiece, built by ONE find|grep pass per tick and shared
# by leg_forked and leg_cachettl (each used to rerun the pass per candidate name per
# worker, 3 to 4 CPU-s of a tick). Same window and same exact-title test as before, read at the first
# use in the tick; tick_tdirs is the roots it covers (leg_cachettl's list; leg_forked filters to its own).
tick_title_idx_built=0
tick_title_idx=""
tick_tdirs=()
tick_title_index() {
    [ "$tick_title_idx_built" = 0 ] || return 0
    tick_title_idx_built=1
    local dir live=()
    tick_tdirs=("$HOME/.claude/projects" "$HOME/.claude-codex/projects")
    if [ -n "${TICK_PROJECTS_DIR:-}" ]; then
        tick_tdirs=("$TICK_PROJECTS_DIR")
    elif [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ "$CLAUDE_CONFIG_DIR" != "$HOME/.claude" ] && [ "$CLAUDE_CONFIG_DIR" != "$HOME/.claude-codex" ]; then
        tick_tdirs+=("$CLAUDE_CONFIG_DIR/projects")
    fi
    for dir in "${tick_tdirs[@]}"; do
        [ -d "$dir" ] && live+=("$dir")
    done
    [ "${#live[@]}" -gt 0 ] || return 0
    local tcache tlist tf tsz tmt tti tk tline tgrep idx="" newc=""
    local -A tseen=() trawl=() tlines=() tfk=() tfnew=() tdup=()
    local -a tfiles=()
    tcache="${TICK_STATE_DIR:-${HOME:-/nonexistent}/.himmel/state}/tick-title-index-$(printf '%s' "${live[*]} ${TICK_FORK_WINDOW_MIN:-1440}" | cksum | cut -d' ' -f1)"
    if [ -r "$tcache" ]; then
        while IFS=$'\t' read -r tf tsz tmt tti; do
            tk="$tf"$'\t'"$tsz"$'\t'"$tmt"; tseen[$tk]=1
            trawl[$tk]+="$tf"$'\t'"$tsz"$'\t'"$tmt"$'\t'"$tti"$'\n'
            [ -z "$tti" ] || tlines[$tk]+="$tf:$tti"$'\n'
        done < "$tcache"
    fi
    tlist="$(find "${live[@]}" -maxdepth 2 -name '*.jsonl' -mmin "-${TICK_FORK_WINDOW_MIN:-1440}" -printf '%p\t%s\t%T@:%C@\n' 2>/dev/null)" || true  # gnu-ok: Linux-only kit; swallow-ok: an unreadable root leaves the index empty, so no transcript is found
    while IFS=$'\t' read -r tf tsz tmt; do
        [ -n "$tf" ] || continue
        tk="$tf"$'\t'"$tsz"$'\t'"$tmt"
        if [ -n "${tseen[$tk]:-}" ]; then
            idx+="${tlines[$tk]:-}"; newc+="${trawl[$tk]}"
        else
            tfiles+=("$tf"); tfk[$tf]="$tk"
        fi
    done <<<"$tlist"
    if [ "${#tfiles[@]}" -gt 0 ]; then
        tgrep="$(printf '%s\0' "${tfiles[@]}" | xargs -0 grep -aHoE '"customTitle":"([^"\\]|\\.)*"' 2>/dev/null)" || true  # swallow-ok: grep exits 1 on a batch with no title, but the lines it did print are kept
        while IFS= read -r tline; do
            [ -n "$tline" ] || continue
            [ -z "${tdup[$tline]:-}" ] || continue
            tdup[$tline]=1
            tf="${tline%:\"customTitle\":*}"
            tfnew[$tf]+="${tline#"$tf":}"$'\n'
            idx+="$tline"$'\n'
        done <<<"$tgrep"
        for tf in "${tfiles[@]}"; do
            tk="${tfk[$tf]}"
            if [ -z "${tfnew[$tf]:-}" ]; then
                [ ! -r "$tf" ] || newc+="$tk"$'\t\n'
            else
                while IFS= read -r tti; do
                    [ -z "$tti" ] || newc+="$tk"$'\t'"$tti"$'\n'
                done <<<"${tfnew[$tf]}"
            fi
        done
        { mkdir -p "${tcache%/*}" && printf '%s' "$newc" > "$tcache.$$" && mv -f "$tcache.$$" "$tcache"; } 2>/dev/null || true  # swallow-ok: a cache that cannot be written is a miss next tick, never a failed tick
    fi
    tick_title_idx="$(sort -u <<<"${idx%$'\n'}")" || true  # swallow-ok: a failed sort leaves the index empty, so no transcript is found
}

# tick_title_newest <candidate name> [root]: sets tick_title_hit to the newest indexed transcript
# naming exactly that customTitle (under <root> when given); empty when none.
tick_title_hit=""
tick_title_newest() {
    local line f
    tick_title_hit=""
    tick_title_index
    while IFS= read -r line; do
        case "$line" in *':"customTitle":"'"$1"'"') ;; *) continue ;; esac
        f="${line%:\"customTitle\":*}"
        [ -z "${2:-}" ] || case "$f" in "$2"/*) ;; *) continue ;; esac
        if [ -z "$tick_title_hit" ] || [ "$f" -nt "$tick_title_hit" ]; then tick_title_hit="$f"; fi
    done <<<"$tick_title_idx"
}

companion_was_read() {
    awk -v rel="$2\"" '{ s = $0; while (match(s, /"name":"Read","input":\{[^}]*"file_path":"[^"]*"/)) { seg = substr(s, RSTART, RLENGTH); if (substr(seg, length(seg) - length(rel) + 1) == rel) f = 1; s = substr(s, RSTART + RLENGTH) } } END { exit !f }' "$1"
}

# leg_forked <candidate names, comma list> -- succeeds when the newest session
# transcript whose custom-title IS one of the names ends in a continued-in
# record. The title is the only link (the harness writes it from `claude -n`);
# no transcript found = not forked, never a guess.
leg_forked() {
    local dir="${TICK_PROJECTS_DIR:-$HOME/.claude/projects}" cand newest=""
    [ -d "$dir" ] || return 1
    for cand in ${1//,/ }; do
        tick_title_newest "$cand" "$dir"
        [ -n "$tick_title_hit" ] || continue
        if [ -z "$newest" ] || [ "$tick_title_hit" -nt "$newest" ]; then newest="$tick_title_hit"; fi
    done
    [ -n "$newest" ] || return 1
    # the last record that is not a trailing cost-state: a resumed session appends
    # assistant/user records after its continued-in, so only the final one counts.
    grep -av '"type":"cost-state"' "$newest" 2>/dev/null | tail -n 1 | grep -q '"type":"continued-in"'  # pipefail-ok: tail reads its input to EOF and grep -q sees one line, so no SIGPIPE upstream
}

# leg_cachettl <candidate names, comma list> [idle seconds]: only warn on a
# old transcript with no running background wait. Leaves leg_idle_seconds and
# leg_foreground_running for the held-lock warning to exempt foreground work.
# Mirror guard-worker-cache-ttl.sh's task signal; factoring it out would change
# the Stop hook as well as this read-only view.
leg_cachettl() {
    local cand newest="" stamp epoch running
    for cand in ${1//,/ }; do
        tick_title_newest "$cand"
        [ -n "$tick_title_hit" ] || continue
        if [ -z "$newest" ] || [ "$tick_title_hit" -nt "$newest" ]; then newest="$tick_title_hit"; fi
    done
    [ -n "$newest" ] || return 1
    stamp="$(tail -n 1 "$newest" | jq -r '.timestamp // empty' 2>/dev/null)" || return 1  # swallow-ok: unreadable activity cannot establish an idle leg
    if [ -n "$stamp" ]; then
        epoch="$(date -d "$stamp" +%s 2>/dev/null)" || return 1  # gnu-ok: Linux-only kit; swallow-ok: an invalid timestamp cannot establish idleness
    else
        # Title/cost rows have no timestamp; their write time is still activity.
        epoch="$(stat -c %Y "$newest" 2>/dev/null)" || return 1  # gnu-ok: Linux-only kit; swallow-ok: missing write time cannot establish idleness
    fi
    leg_idle_seconds=$(( $(date +%s) - epoch ))
    [ "$leg_idle_seconds" -ge "${2:-3000}" ] || return 1
    running="$(jq -R -r '
        fromjson? // null
        | if type != "object" then "X" else
          ( (select(.type == "assistant") | .message.content? | arrays | .[] | objects
              | select(.type == "tool_use" and (.name == "Bash" or .name == "Agent"))
              | .id | strings | "S foreground:" + .),
            (select(.type == "user") | .message.content? | arrays | .[] | objects
              | select(.type == "tool_result") | .tool_use_id | strings | "E foreground:" + .),
            (.toolUseResult? | objects | (.backgroundTaskId // .taskId) | strings | "S background:" + .),
            (.toolUseResult? | objects | .task_id | strings | "E background:" + .),
            ( ( if .type == "user" then (.message.content | strings)
                elif .type == "queue-operation" then (.content | strings)
                elif .type == "attachment" then (.attachment.prompt? | strings)
                else empty end )
              | split("<task-notification>")[1:][]
              | select(contains("<status>"))
              | capture("<task-id>(?<id>[^<]+)</task-id>").id
              | "E background:" + . ) ) end
    ' "$newest" 2>/dev/null | awk '
        $1 == "X" { bad = 1 }
        $1 == "S" { s[$2] = 1 }
        $1 == "E" { e[$2] = 1 }
        END {
            n = 0; f = 0
            for (k in s) if (!(k in e)) {
                if (k ~ /^foreground:/) f++; else n++
            }
            # Unknown rows suppress idleness, not the existing cache advisory.
            print n " " (bad ? 1 : f)
        }
    ')" || return 1
    leg_foreground_running="${running#* }"
    [ "${running%% *}" = 0 ]
}

# leg_effort_mismatch <doc> <label>: succeeds only when the effort the
# chief asked for (the WORKER_SESSION_EFFORT export in the launch-<label>.sh gen-briefs.py
# writes beside the worker doc) differs from the effort= token on the worker's newest LIVE
# bullet. A missing launcher, export or token leaves nothing to compare, so no flag.
leg_effort_mismatch() {
    local doc="$1" label="$2" launch asked live
    launch="${doc%/*}/launch-$label.sh"
    [ -r "$launch" ] || return 1
    asked="$(sed -nE 's/^export (WORKER_SESSION|LEG)_EFFORT=(low|medium|high|xhigh|max)$/\2/p' "$launch" | tail -n 1)"  # pipefail-ok: tail reads sed to EOF
    live="$(grep -E '^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?LIVE([^A-Za-z0-9_]|$)' "$doc" 2>/dev/null | tail -n 1 \
        | sed -nE 's/^(.*[[:space:]])?effort=(low|medium|high|xhigh|max)([^A-Za-z0-9_].*)?$/\2/p')"  # pipefail-ok: tail reads grep to EOF
    [ -n "$asked" ] && [ -n "$live" ] && [ "$asked" != "$live" ]
}

legs_summary=""
workerdoc_missing=""
descs_summary=""
tails_summary=""
holdout_summary=""
acts_summary=""
holds_summary=""
effort_summary=""
cachettl_summary=""
leg_docmap=""
# label<TAB>lock status<TAB>candidate session names, one line per worker (procs= below).
leg_candmap=""
# the census names the -n session the chief actually passed
# to `claude`, which is the worker doc's stem minus a -RESUME suffix (the same
# string the --burn loop below matches on) -- collect it here so procs=/
# models= can count against what THIS chief dispatched instead of
# guessing from a "-worker" spelling.
leg_names=""
for leg in $WORKERS_SPLIT; do
    leg_doc="$(resolve_doc "$leg")"
    ident="$(worker_identity "$leg")"
    label="${ident%%$'\t'*}"
    leg_cands="${ident#*$'\t'}"
    # a worker relaunched from a -RESUME doc runs under <name>-RESUME, under the
    # full doc stem, or under its original label (N4304 for an N4304b doc) with -RESUME kept:
    # each is this worker's window, never an unwatched one.
    case "$leg" in
        *-RESUME|*-RESUME.md)
            resume_cands=""
            for cand in ${leg_cands//,/ }; do
                resume_cands="$resume_cands,${cand}-RESUME"
                if [[ $label =~ ^(N[0-9]+)[a-z]+$ ]]; then
                    orig_cand="$(printf '%s' "$cand" | sed -E "s/-(leg)?${label}(-|\$)/-\\1${BASH_REMATCH[1]}\\2/")"
                    resume_cands="$resume_cands,${orig_cand}-RESUME"
                fi
            done
            leg_cands="$leg_cands$resume_cands"
            ;;
    esac
    for cand in ${leg_cands//,/ }; do
        leg_names="$(csv_add "$leg_names" "$cand")"
    done
    # NOTFOUND (file does not resolve) is a distinct status from
    # MISSING. MISSING means "the lock is gone" -- exactly the signal a
    # chief reads as "reclaim this worker's lock" -- and must never be used for
    # "I could not find the file", which is a warning, not a lock verdict.
    lock_status=NOTFOUND
    tail_status="?"
    if [ -f "$leg_doc" ]; then
        # a lockless manifest row (an eval/pilot row that never takes a
        # queue lock) reads NOLOCK, not FREE, and is judged by its tail marker alone.
        row_lockless=0
        if [ -n "$WORKERS_FROM" ] && [ -r "$WORKERS_FROM" ] \
            && jq -e --arg d "$leg_doc" "$JQ_W"'any(W[]; .doc == $d and .lockless == true)' "$WORKERS_FROM" >/dev/null 2>&1; then
            row_lockless=1
        fi
        if [ "$row_lockless" -eq 1 ]; then
            lock_status=NOLOCK
        else
            lock_out="$(bash "$REPO/scripts/handover/queue-lock.sh" status "$leg_doc" 2>&1)" || true
            case "$lock_out" in
                *'status: FRESH'*) lock_status=FRESH ;;
                *'status: STALE-DEAD'*) lock_status=STALE-DEAD ;;
                *'status: STALE'*) lock_status=STALE ;;
                *UNVERIFIED*) lock_status=UNVERIFIED ;;
                free*) lock_status=FREE ;;
                *CORRUPT*) lock_status=CORRUPT ;;
                *) lock_status=UNKNOWN ;;
            esac
        fi
        tail_status="$(worker_tail_status "$leg_doc")"
        [ -n "$tail_status" ] || tail_status="?"
        # the newest READY / BLOCKED / FINDING / MERGED bullet + a count: a later LIVE,
        # RESOLVED or SUCCESSION bullet cannot bury it, and a repeat of the same marker moves it
        act_status="$(worker_actionable_status "$leg_doc")"
        [ -z "$act_status" ] || acts_summary="$(csv_add "$acts_summary" "$label:$act_status")"
        # a BLOCKED tail, or a FINDING that awaits a ruling, in a doc nobody has written to
        # for $hold_min minutes is a hold the chief may not know it owes.
        hold_age=""
        case "$tail_status" in
            BLOCKED) hold_age=1 ;;
            FINDING) worker_actionable_bullet "$leg_doc" | grep -qiE 'awaiting (the |a )?(console|chief|ruling)|needs? (a |the )?ruling|(console|chief) owes' && hold_age=1 ;;  # pipefail-ok: one extracted line
        esac
        if [ -n "$hold_age" ]; then
            hold_age=""
            hold_m="$(stat -c %Y "$leg_doc" 2>/dev/null)" || hold_m=""  # gnu-ok: Linux-only kit; swallow-ok: an unreadable mtime leaves no hold, tails= still shows the BLOCKED
            case "$hold_m" in
                ''|*[!0-9]*) ;;
                *) [ $(( $(date +%s) - hold_m )) -lt $(( hold_min * 60 )) ] || hold_age=$(( ( $(date +%s) - hold_m ) / 60 )) ;;
            esac
            [ -z "$hold_age" ] || holds_summary="$(csv_add "$holds_summary" "$label:${hold_age}m")"
        fi
        # a LIVE bullet that says the worker is holding at READY (`holding at READY`, or
        # `READY <pr> <full head>`) is a READY: a claudex worker cannot SendMessage, so
        # this bullet is its only channel. Only LIVE is promoted; any other leading
        # marker keeps its own word.
        if [ "$tail_status" = LIVE ]; then
            newest_bullet="$(sed -nE '/^- /p' "$leg_doc" 2>/dev/null | tail -n 1)" || newest_bullet=""  # pipefail-ok: sed reads the doc to EOF
            if printf '%s\n' "$newest_bullet" | grep -qE '^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?LIVE([^A-Za-z0-9_]|$)' \
                && printf '%s\n' "$newest_bullet" | grep -qE '[Hh]olding at READY|READY[^0-9a-f]*[0-9]+[[:space:]]+[0-9a-f]{40}'; then  # pipefail-ok: one extracted line
                # a negation shortly before READY ("no longer holding at READY", "not currently
                # holding at READY", "no longer READY <pr> <head>") is work again, not a READY
                if ! printf '%s\n' "$newest_bullet" | grep -qiE "((^|[^[:alnum:]_])(no longer|not|never|without|cannot)([^[:alnum:]_]|$)|n't)[^;.]{0,30}READY"; then  # pipefail-ok: one extracted line
                    tail_status=READY
                fi
            fi
        fi
        # a READY whose GO file (<root>/.locks/go/<pr>.<head>) is still
        # absent after $go_stale_min minutes reads READY!stale. tails= is in the
        # chief-wait action key, so the entry moving once wakes the chief.
        if [ "$tail_status" = READY ]; then
            ready_line="$(grep -E '^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?READY[^A-Za-z0-9_]' "$leg_doc" 2>/dev/null | tail -n 1)" || ready_line=""  # pipefail-ok: tail reads its input to EOF
            ready_pr="$(printf '%s\n' "$ready_line" | sed -nE 's/^.*READY[^0-9a-f]*([0-9]+)[[:space:]]+([0-9a-f]{40}).*$/\1/p')"
            ready_head="$(printf '%s\n' "$ready_line" | sed -nE 's/^.*READY[^0-9a-f]*([0-9]+)[[:space:]]+([0-9a-f]{40}).*$/\2/p')"
            ready_m="$(stat -c %Y "$leg_doc" 2>/dev/null)" || ready_m=""  # gnu-ok: Linux-only kit
            if [ -n "$ready_pr" ] && [ -n "$ready_head" ] && [ -n "$root" ] \
                && [ ! -e "$root/.locks/go/$ready_pr.$ready_head" ]; then
                case "$ready_m" in
                    ''|*[!0-9]*) ;;
                    *) if [ $(( $(date +%s) - ready_m )) -ge $(( go_stale_min * 60 )) ]; then tail_status="READY!stale"; fi ;;
                esac
            fi
        fi
        # FREE used to cover both "released cleanly at wrap" and "the
        # lock vanished while the worker worked", and only the second is a reason to
        # act. A released lock whose doc's LAST status bullet is WRAPPED is the
        # clean wrap: it reads WRAPPED (tails= already says so); FREE is left to
        # mean a lock that is gone with no wrap behind it (lost, or never acquired).
        # A named hand-off is a clean wrap too: the lock is free and the worker's newest own
        # marker bullet is the WRAPPED or BLOCKED hand-off naming its successor.
        if [ "$lock_status" = FREE ] && [ "$tail_status" = WRAPPED ]; then
            lock_status=WRAPPED
        elif [ "$lock_status" = FREE ] && [ "$tail_status" = BLOCKED ] && worker_handoff_tail "$leg_doc"; then
            lock_status=WRAPPED
        fi
    else
        printf 'tick: no such leg doc: %s\n' "$leg_doc" >&2
        for from_doc in $from_docs; do
            [ "$(resolve_doc "$from_doc")" = "$leg_doc" ] || continue
            workerdoc_missing="$(csv_add "$workerdoc_missing" "$label")"
            break
        done
    fi
    # FREE with no marker bullet ever (tails ?) is a worker that never
    # went LIVE; that, or a transcript that ended in continued-in, shows in workers=
    # in place of FREE. A wrapped or marker-bearing worker is never relabelled.
    leg_label_state="$lock_status"
    if [ -f "$leg_doc" ] && [ "$lock_status" = FREE ] && [ "$tail_status" = "?" ]; then
        if leg_forked "$leg_cands"; then
            leg_label_state=FORKED
        else
            leg_t="$(leg_start_epoch "$leg_doc" "$leg_cands")"
            if [ -n "$leg_t" ] && [ $(( $(date +%s) - leg_t )) -ge $(( nolive_min * 60 )) ]; then
                leg_label_state=NOLIVE
            fi
        fi
    fi
    case "$lock_status" in
        FRESH|STALE|NOLOCK)
            if [ "$tail_status" != WRAPPED ] && leg_cachettl "$leg_cands" "$(( idle_min < 50 ? idle_min * 60 : 3000 ))"; then
                if [ "$leg_idle_seconds" -ge 3000 ]; then
                    cachettl_summary="$(csv_add "$cachettl_summary" "$label")"
                fi
                # Display only: the lock remains held for all ownership checks.
                # A stable label lets chief-wait wake once, never on a growing age.
                if [ "$lock_status" != NOLOCK ] && [ "$leg_idle_seconds" -ge "$(( idle_min * 60 ))" ] && [ "$leg_foreground_running" = 0 ]; then
                    leg_label_state=IDLE-HELD
                    ho_bullet="$(grep -E '^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?(LIVE|FINDING|RESOLVED|READY|BLOCKED|HALTED|WRAPPED|PARKED-BANK|PARKED-USAGE|RESUMED|MERGED)([^A-Za-z0-9_]|$)' "$leg_doc" 2>/dev/null | tail -n 1)" || ho_bullet=""  # pipefail-ok: tail reads grep to EOF; swallow-ok: an unreadable doc reads as no hold, which flags nothing
                    ho_re='^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?LIVE[^A-Za-z0-9_].*HOLD-OUTSIDE[[:space:]]+pr=#?([0-9]+)'
                    if [[ $ho_bullet =~ $ho_re ]]; then holdout_summary="$(csv_add "$holdout_summary" "$label:${BASH_REMATCH[3]}")"; fi
                fi
            fi ;;
    esac
    legs_summary="$(csv_add "$legs_summary" "$label:$leg_label_state")"
    tails_summary="$(csv_add "$tails_summary" "$label:$tail_status")"
    leg_docmap="$leg_docmap$label=$leg_doc"$'\n'
    leg_candmap="$leg_candmap$label"$'\t'"$lock_status"$'\t'"$leg_cands"$'\n'
    if [ -f "$leg_doc" ] && leg_effort_mismatch "$leg_doc" "$label"; then
        effort_summary="$(csv_add "$effort_summary" "MISMATCH:$label")"
    fi
    # --verbose prints "<label>  <description>" (worker_description: the field,
    # the ticket title, the PR title, the H1, the stem). Skipped unless verbose, so the
    # compact line never pays the tracker/forge lookups.
    if [ "$verbose" -eq 1 ] && [ -f "$leg_doc" ]; then
        leg_desc="$(worker_description "$leg_doc" | tr -s '\t\n' '  ')"
        [ -z "$leg_desc" ] || descs_summary="${descs_summary:+$descs_summary | }$label  $leg_desc"
    fi
done
[ -n "$effort_summary" ] || effort_summary=ok
# #1335: legs_summary's "none" default is resolved further down, once
# the census (below) says whether it can back that up -- see the comment
# there.
[ -n "$tails_summary" ] || tails_summary=none
[ -n "$acts_summary" ] || acts_summary=none

# cross-reference the chief doc's own `## Live state`
# `legs:` line against the ownership status just computed above (leg_candmap),
# the same way ceiling_summary below cross-references argv against a
# separate invariant. "skip" (no --doc given, same as hb=skip above) and
# "unknown" (doc given but no `## Live state`/`legs:` line found -- e.g. a
# an older doc) are both distinct from "ok": neither says the state
# agrees, only that there was nothing to disagree about.
list_has() {  # list_has <needle> <word> [word...]
    local needle="$1" w
    shift
    for w in "$@"; do
        [ "$w" = "$needle" ] && return 0
    done
    return 1
}

# legs_label_shaped <token> -- is this the first field of an attempted entry
# rather than a prose token? A label is what worker-identity.sh derives: the
# canonical N<k>[letters], or the stem of a worker doc (which the derivation
# reduces to its N<k>, so its label differs from the stem). A token that
# derivation leaves alone and that is not N<k> (`legs`, `procs`, `bank`) is prose.
# A file name is a cite, never a label: worker_label strips `.md` from
# a doc path, so `stuck-playbook.md` "reduces" to `stuck-playbook` and a
# `stuck-playbook.md:408` cite read as a label-shaped span with a colon -- a
# MALFORMED worker that never existed. A label worker_label emits never ends in `.md`.
legs_label_shaped() {
    local re_canon='^N[0-9]+[a-z]*$'
    [[ $1 =~ $re_canon ]] && return 0
    case "$1" in *.md) return 1 ;; esac
    [ "$(worker_label "$1")" != "$1" ]
}

# legs_line_spans <entries|malformed> <legs: line> -- classify every backtick
# span on the line. `entries` prints each well-formed
# `<label>:<nonce>:<lock-token>:<pid>` span, one per line, backticks stripped
# (exactly four non-empty fields, first one all WORKER_SESSION_LABEL_CLASS). `malformed`
# prints the LABEL of each label-shaped span that has a colon but is not that
# (a truncated or padded real entry) -- the label only, since the span carries a
# nonce and a lock token. Everything else is prose and is ignored: a span with
# whitespace, a first field outside the label class or not label-shaped, or no
# colon at all (`N191` mentioned in a note).
legs_line_spans() {
    local mode="$1" span f1 colons entry
    # shellcheck disable=SC2016  # backtick span pattern, not a shell expansion
    printf '%s\n' "$2" | grep -oE '`[^`]*`' | tr -d '`' | while IFS= read -r span; do
        case "$span" in
            ''|*[[:space:]]*) continue ;;
        esac
        f1="${span%%:*}"
        [ "$f1" != "$span" ] || continue
        case "$f1" in
            ''|*[!$WORKER_SESSION_LABEL_CLASS]*) continue ;;
        esac
        colons="${span//[!:]/}"
        entry=0
        if [ "${#colons}" -eq 3 ]; then
            case ":$span:" in *::*) ;; *) entry=1 ;; esac
        fi
        if [ "$entry" -eq 1 ]; then
            [ "$mode" = entries ] && printf '%s\n' "$span"
        elif [ "$mode" = malformed ] && legs_label_shaped "$f1"; then
            printf '%s\n' "$f1"
        fi
    done
}

livestate_summary=skip
nonces_summary=skip
legset_summary=skip
if [ -n "$console_doc" ] && [ -f "$console_doc" ]; then
    live_state_body="$(awk '
        $0 == "## Live state" { f = 1; next }
        f && /^## / { exit }
        f { print }
    ' "$console_doc")"
    # The legs: BLOCK, not just the first `legs:` line: every
    # `legs:` line plus the lines wrapped directly under it, up to the first blank
    # line, the next `field:` line (`queue:`, `last GO:`, `acked:`) or a list-marker
    # / `>` / `#` line (a wrapped continuation is never one, and a detail bullet
    # written straight under `legs:` must not have its `x.md:408` cites read as
    # entries). Reading the
    # first line only made every span on a wrapped line invisible -- not MALFORMED,
    # not FREE, just absent -- so a held worker read DRIFT and a stale one read ok.
    # The worker line is `workers:`; the pre-rename `legs:` line is read only while legacy
    # names are on, and `workers:` wins when a doc carries both.
    live_key=workers
    if ! printf '%s\n' "$live_state_body" | awk '/^workers:/ { f = 1 } END { exit !f }' && legacy_names_on; then live_key=legs; fi
    legs_line="$(printf '%s\n' "$live_state_body" | awk -v k="$live_key" '
        index($0, k ":") == 1 { f = 1; print; next }
        f && (/^[[:space:]]*$/ || /^[A-Za-z][A-Za-z ]*:/ || /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]/ || /^[[:space:]]*[>#]/) { f = 0 }
        f { print }
    ')"
    if [ -n "$legs_line" ]; then
        # Each worker is one backtick span `<label>:<nonce>:<lock-token>:<pid>`
        # (Delta 2's format) -- take the label, the text before the first
        # colon inside the span. The label class is worker-identity.sh's own
        # (WORKER_SESSION_LABEL_CLASS, which includes "-" and "."): a narrower class here
        # rejected every hyphenated label, so a span naming a worker by anything
        # but a bare N<k> never parsed and read as absent.
        # Prose on the line is tolerated: a backticked token is
        # an entry only if it is four non-empty fields under a label
        # (legs_line_spans), so `legs:` in a note is not a worker. A span that
        # LOOKS like an entry (label-shaped first field, a colon) but is not
        # four fields is reported MALFORMED by label, never dropped: dropping
        # it would read the worker as absent and DRIFT would then blame the
        # chief for a worker that was written, just wrongly.
        live_spans="$(legs_line_spans entries "$legs_line")"
        live_legs="$(printf '%s\n' "$live_spans" | sed -E 's/:.*$//')"
        malformed_legs="$(legs_line_spans malformed "$legs_line")"
        held_legs="$(printf '%s' "$leg_candmap" | awk -F'\t' '$2 == "FRESH" || $2 == "STALE" { print $1 }')"
        # the worker set this tick watches is the --workers arm, and Live
        # state is the chief's own record; the two are supplied separately and
        # can disagree. A worker Live state names that the arm does not is UNARMED --
        # this tick has no lock for it, so it can say nothing about its health --
        # and is reported under legset= as an input problem, never as DRIFT (which
        # blamed a healthy worker for the chief's stale arm). DRIFT keeps the two
        # cases the tick CAN judge: an armed worker whose lock is not held that Live
        # state still names, and a held worker Live state omits.
        # Why not derive the worker set from Live state alone (the ticket's preferred
        # shape)? A span is `<label>:<nonce>:<lock-token>:<pid>` -- it names no doc,
        # so a label cannot be joined to a lock or a tail without trusting the
        # self-reported token or pid, and a wrong one would read as a lost lock.
        armed_legs="$(printf '%s' "$leg_candmap" | awk -F'\t' 'NF { print $1 }')"
        drift_csv=""
        unarmed_csv=""
        for l in $live_legs; do
            # shellcheck disable=SC2086  # word-split on purpose: list_has takes "$@"
            if list_has "$l" $held_legs; then
                continue
            fi
            # shellcheck disable=SC2086  # word-split on purpose: list_has takes "$@"
            if list_has "$l" $armed_legs; then
                drift_csv="$(csv_add "$drift_csv" "$l")"
            else
                unarmed_csv="$(csv_add "$unarmed_csv" "$l")"
            fi
        done
        # An armed worker that holds no lock and is not in Live state is a wrapped worker
        # the chief already dropped: harmless, but the arm still names it.
        unlisted_csv=""
        for l in $armed_legs; do
            # shellcheck disable=SC2086  # word-split on purpose: list_has takes "$@"
            list_has "$l" $held_legs $live_legs $malformed_legs || unlisted_csv="$(csv_add "$unlisted_csv" "$l")"
        done
        legset_summary=""
        [ -z "$unarmed_csv" ] || legset_summary="unarmed=$(uniq_join + "$unarmed_csv")"
        if [ -n "$unlisted_csv" ]; then
            legset_summary="${legset_summary:+$legset_summary;}unlisted=$(uniq_join + "$unlisted_csv")"
        fi
        if [ -n "$legset_summary" ]; then legset_summary="STALE:$legset_summary"; else legset_summary=ok; fi
        for l in $held_legs; do
            # A malformed span still NAMES its worker (badly): it reads MALFORMED,
            # not also "held but unnamed".
            # shellcheck disable=SC2086  # word-split on purpose: list_has takes "$@"
            list_has "$l" $live_legs $malformed_legs || drift_csv="$(csv_add "$drift_csv" "$l")"
        done
        drift_csv="$(printf '%s\n' "$drift_csv" | tr ',' '\n' | awk 'NF' | sort -u | tr '\n' ',' | sed 's/,$//')"
        malformed_csv="$(printf '%s\n' "$malformed_legs" | awk 'NF' | sort -u | tr '\n' ',' | sed 's/,$//')"
        livestate_summary=""
        [ -z "$malformed_csv" ] || livestate_summary="MALFORMED:${malformed_csv}"
        if [ -n "$drift_csv" ]; then
            livestate_summary="${livestate_summary:+$livestate_summary;}DRIFT:${drift_csv}"
        fi
        [ -n "$livestate_summary" ] || livestate_summary=ok
        # a HELD worker whose Live-state nonce (`<LETTER>-<worker>-<hex>`)
        # still carries a previous chief's letter is NOT necessarily
        # stranded: a relay may keep the worker's token (worker-preface.md "Chief
        # succession"), so an unrotated nonce is the common, valid state. The
        # worker's own handover doc says which it is -- the worker writes
        # `- <time> SUCCESSION accepted: <chief> replaces <old>` under
        # Results when it takes a chief over. That bullet naming THIS
        # chief = RELAYED (informational); none = UNCONFIRMED (this
        # chief cannot tell whether the worker was re-briefed). The letter is
        # this chief doc's own (`<prefix>-nextleg-<date><LETTER>-<name>.md`)
        # and the chief name in the bullet is that doc's stem; a wrapped worker
        # (lock not held) has nothing to rotate.
        console_letter="$(printf '%s\n' "${console_doc##*/}" | sed -n -E 's/.*-nextleg-[0-9]{4}-[0-9]{2}-[0-9]{2}([A-Z]{1,2})-.*/\1/p')"
        console_stem="${console_doc##*/}"; console_stem="${console_stem%.md}"
        if [ -z "$console_letter" ]; then
            nonces_summary=unknown
        else
            unconfirmed_csv=""
            relayed_csv=""
            for span in $live_spans; do
                span_leg="${span%%:*}"
                span_rest="${span#*:}"
                span_nonce="${span_rest%%:*}"
                # shellcheck disable=SC2086  # word-split on purpose: list_has takes "$@"
                list_has "$span_leg" $held_legs || continue
                case "$span_nonce" in
                    "$console_letter"-*) continue ;;
                esac
                # one `label=path` per line, so a path with spaces stays whole
                span_doc="$(printf '%s' "$leg_docmap" | awk -v k="$span_leg" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }')"
                accepted=""
                if [ -n "$span_doc" ] && [ -f "$span_doc" ]; then
                    # The LATEST acceptance bullet's INCOMING session (the first
                    # name after the colon, not the one after `replaces`) must
                    # be exactly this chief. Only the `## Results` section
                    # is read: an acceptance-shaped line quoted
                    # above it, or under a later `## ` heading, confirms
                    # nothing.
                    accepted="$(awk '/^## /{ r = ($0 ~ /^## Results([[:space:]]|$)/) } r' "$span_doc" 2>/dev/null | sed -n -E 's/^- .*SUCCESSION accepted:[^A-Za-z0-9]*([A-Za-z0-9_.-]+).*/\1/p' | tail -n 1)"
                fi
                if [ -n "$accepted" ] && [ "$accepted" = "$console_stem" ]; then
                    relayed_csv="$(csv_add "$relayed_csv" "$span_leg")"
                else
                    unconfirmed_csv="$(csv_add "$unconfirmed_csv" "$span_leg")"
                fi
            done
            if [ -n "$unconfirmed_csv" ]; then
                nonces_summary="UNCONFIRMED:${unconfirmed_csv}"
            elif [ -n "$relayed_csv" ]; then
                nonces_summary="RELAYED:${relayed_csv}"
            else
                nonces_summary=ok
            fi
        fi
    else
        livestate_summary=unknown
        nonces_summary=unknown
        legset_summary=unknown
    fi
fi

# name/model come from claude_sessions() (real
# /proc/<pid>/cmdline argv, NUL-delimited), never a flattened `pgrep -af`
# line -- free-text argv (a -p/--append-system-prompt value containing the
# literal substring "-n X") can no longer spoof procs=/models=.
# #1335: resolved from $HERE (this script's own directory), not
# $REPO -- $REPO names the repo THIS chief manages (a different checkout
# for every chief but himmel's own), while claude-sessions.sh is a himmel
# lane helper that always ships beside tick.sh. $REPO-relative sourcing
# silently failed for any non-himmel $REPO (source: No such file or
# directory), leaving claude_sessions undefined while the tick still printed
# a confident line.
# shellcheck source=../../lanes/lib/claude-sessions.sh
. "$HERE/../../lanes/lib/claude-sessions.sh"
sessions_out="$(claude_sessions)"
sessions_rc=$?
# rc=3 means the census itself succeeded but one or more live
# sessions had an unreadable cmdline -- the readable rows above are still
# trustworthy, so keep them (unlike a real scan failure, rc>1 and not 3,
# where the whole table is suspect and gets discarded below). CAVEAT
# (claude-sessions.sh, same ticket): pgrep's own fatal-error rc is ALSO 3,
# forwarded with no output printed first -- ceiling-conformance.sh already
# tells the two apart by whether sessions_out is empty at rc=3; mirror that
# here so census_failed below is not blind to it.
census_failed=0
if [ "$sessions_rc" -gt 1 ] && { [ "$sessions_rc" -ne 3 ] || [ -z "$sessions_out" ]; }; then
    sessions_out=""
    census_failed=1
fi
# #1335: an empty --workers arm reads workers=none only when the census could
# actually have told us otherwise. A working census (however lossy) that
# simply finds nothing live is a genuine healthy empty fleet -- workers=none
# stays accurate. A census that could not run at all (pgrep/ps themselves
# broken, not merely lossy) leaves this tick with no way to back that claim
# up, so workers=none would be a guess; workers=unsupported says so instead. A
# non-empty --workers arm is unaffected: its legs_summary already comes from
# queue-lock, not the census.
if [ -z "$legs_summary" ]; then
    if [ "$census_failed" -eq 1 ]; then
        legs_summary=unsupported
    else
        legs_summary=none
    fi
fi
sessions_lossy=0
case "$sessions_out" in
    '# lossy'|$'# lossy\n'*) sessions_lossy=1 ;;
esac
unreadable_n=0
if [ "$sessions_rc" -eq 3 ]; then
    unreadable_n="$(printf '%s\n' "$sessions_out" | grep -c '^# unreadable ')"
fi

# count sessions the chief actually dispatched (leg_names,
# built from --workers above) against the census name, not a "-worker" spelling
# guess -- a filter that silently matches nothing must never render as 0.
#
# that guard only asked whether the filter EXISTS. A well-formed
# leg_names that cannot match anything (a doc named one way, a session named
# another) still rendered a confident 0 beside two live, lock-holding workers. The
# test is population-level, over the HELD workers (FRESH/STALE lock): a wrapped or
# missing worker expects no process, so its absence is a real zero, not a suspicion.
#   - no held worker matches any census row -> the derivation itself is suspect:
#     procs=/models= read unknown, exactly like a failed census;
#   - some do -> the derivation demonstrably works, so the rest are genuinely
#     not running: count the live ones and name the rest as unmatched=<a>+<b>
#     instead of blanking the whole field.
# a relaunched worker runs as <name>-r<N>: list the base name too, so it
# joins to its worker for procs=, unwatched= and CLOSABLE.
census_names="$(printf '%s\n' "$sessions_out" | awk -F'\t' '$1 !~ /^#/ && NF >= 4 && $2 != "" { print $2; b = $2; if (sub(/-r[0-9]+$/, "", b)) print b }')"
held_n=0
matched_n=0
unmatched_csv=""
while IFS=$'\t' read -r m_label m_status m_cands; do
    [ -n "$m_label" ] || continue
    case "$m_status" in FRESH|STALE) ;; *) continue ;; esac
    held_n=$((held_n + 1))
    m_hit=0
    for m_cand in ${m_cands//,/ }; do
        if grep -Fxq -- "$m_cand" <<< "$census_names"; then
            m_hit=1
            break
        fi
    done
    if [ "$m_hit" -eq 1 ]; then
        matched_n=$((matched_n + 1))
    elif [ -n "$unmatched_csv" ]; then
        unmatched_csv="$unmatched_csv+$m_label"
    else
        unmatched_csv="$m_label"
    fi
done <<< "$leg_candmap"
closable_n=0
wrapped_open_csv=""
# a WRAPPED worker (lock free, tail says WRAPPED) whose own
# session process is STILL alive in this same census is CLOSABLE -- the
# window sitting there finished but not yet closed is exactly what a chief
# should wake up and act on. Never claimed when the census itself could not
# be trusted (census_failed=1): fail closed to plain WRAPPED, same posture as
# the matched_n/unmatched_csv derivation above.
if [ "$census_failed" -eq 0 ]; then
    while IFS=$'\t' read -r w_label w_status w_cands; do
        [ -n "$w_label" ] || continue
        [ "$w_status" = WRAPPED ] || continue
        for w_cand in ${w_cands//,/ }; do
            if grep -Fxq -- "$w_cand" <<< "$census_names"; then
                legs_summary="${legs_summary//$w_label:WRAPPED/$w_label:CLOSABLE}"
                wrapped_open_csv="$(csv_add "$wrapped_open_csv" "$w_label")"
                # closable=<n>: only a window that has sat finished for
                # TICK_CLOSABLE_MIN minutes (the doc's mtime: a wrapped worker writes
                # nothing more), so the close the chief is doing right now never wakes it.
                w_doc="$(printf '%s' "$leg_docmap" | sed -n "s/^$w_label=//p" | head -n 1)"
                w_mt=""
                [ -z "$w_doc" ] || w_mt="$(stat -c %Y "$w_doc" 2>/dev/null)" || w_mt=""  # gnu-ok: Linux-only kit
                case "${TICK_CLOSABLE_MIN:-5}" in ""|*[!0-9]*) w_min=5 ;; *) w_min=$((10#${TICK_CLOSABLE_MIN:-5})) ;; esac
                if [ -n "$w_mt" ] && [ $(( $(date +%s) - w_mt )) -ge $(( w_min * 60 )) ]; then
                    closable_n=$((closable_n + 1))
                fi
                break
            fi
        done
    done <<< "$leg_candmap"
fi
leg_names_wrapped=",${leg_names},"
# procs= counts only the sessions THIS arm names, so a live worker the
# arm does not name (dispatched after it, or another chief's) was dropped
# without a word -- an unwatched worker is the state this instrument must never hide.
# Every worker-shaped census row (a session whose name derives an N<k> label, which
# excludes chiefs and other non-workers) that is not one of the arm's
# candidate names is named here by label. orphans= cannot cover this: it lists
# shell-tool wrappers older than TICK_ORPHAN_MIN minutes per owning session, so a
# session with no aged wrapper never appears in it at all.
# Another chief's workers are dropped: a worker's process environ carries
# HIMMEL_CONSOLE_NAME (its launching chief), and the chief's name is its doc stem, so with
# --doc a worker whose environ names a different, still-LIVE chief is not this chief's to
# watch. A named chief that is no longer a live session (a succession) leaves the worker
# listed: its owner is gone, so it is inherited.
unwatched_csv=""
re_unwatched_label='^N[0-9]+[a-z]*$'
this_chief=""
[ -z "$console_doc" ] || this_chief="$(basename "$console_doc" .md)"
census_pairs="$(printf '%s\n' "$sessions_out" | awk -F'\t' '$1 !~ /^#/ && NF >= 4 && $2 != "" { print $2 "\t" $1; b = $2; if (sub(/-r[0-9]+$/, "", b)) print b "\t" $1 }')"
while IFS=$'\t' read -r u_name u_pid; do
    [ -n "$u_name" ] || continue
    case "$leg_names_wrapped" in *",$u_name,"*) continue ;; esac
    u_label="$(worker_label "$u_name")"
    [[ $u_label =~ $re_unwatched_label ]] || continue
    if [ -n "$root" ] && [ -n "$u_pid" ]; then
        u_root="$(tr '\0' '\n' < "${CLAUDE_SESSIONS_PROC:-/proc}/$u_pid/environ" 2>/dev/null | sed -n 's/^HANDOVER_DIR=//p' | head -n 1)" || u_root=""  # swallow-ok: an unreadable environ keeps the worker listed
        if [ -n "$u_root" ]; then
            u_real="$(cd "$u_root" 2>/dev/null && pwd -P)" || u_real="$u_root"  # swallow-ok: a root that no longer exists still names another root
            root_real="$(cd "$root" 2>/dev/null && pwd -P)" || root_real="$root"  # swallow-ok: an unreadable own root compares as typed
            [ "$u_real" = "$root_real" ] || continue
        fi
    fi
    if [ -n "$this_chief" ] && [ -n "$u_pid" ]; then
        u_owner="$(tr '\0' '\n' < "${CLAUDE_SESSIONS_PROC:-/proc}/$u_pid/environ" 2>/dev/null | sed -n 's/^HIMMEL_CONSOLE_NAME=//p' | head -n 1)" || u_owner=""  # swallow-ok: an unreadable environ keeps the worker listed
        if [ -n "$u_owner" ] && [ "$u_owner" != "$this_chief" ] && grep -Fxq -- "$u_owner" <<< "$census_names"; then
            continue
        fi
    fi
    unwatched_csv="$(csv_add "$unwatched_csv" "$u_label")"
done <<< "$census_pairs"
unwatched_plus="$(uniq_join + "$unwatched_csv")"
filter_unusable=0
if [ "$census_failed" -eq 1 ] || [ -z "$leg_names" ]; then
    filter_unusable=1
elif [ "$held_n" -gt 0 ] && [ "$matched_n" -eq 0 ]; then
    filter_unusable=1
fi
if [ "$filter_unusable" -eq 1 ]; then
    # A field that cannot be computed must say so (NOTFOUND-vs-
    # MISSING, unreadable=): procs=0 and procs=unknown must be
    # distinguishable, or a real scan failure reads as "no workers running".
    # An empty --workers is the same case: there is no dispatch set to count
    # against, so "0" would be a bare guess (and, worse, a matched-nothing
    # filter would print it as a clean 0 -- ",,".index(",name,") is always
    # 0), not a real count. procs= is only ever a count of the dispatched
    # set; without one, it cannot be computed either.
    procs=unknown
    [ -z "$unwatched_plus" ] || procs="${procs},unwatched=${unwatched_plus}"
else
    procs="$(printf '%s\n' "$sessions_out" | awk -F'\t' -v names="$leg_names_wrapped" '
$1 ~ /^#/ { next }
NF < 4 { next }
{
    name = $2
    if (name == "") next
    if (index(names, "," name ",") == 0) next
    n++
}
END { print n+0 }')"
    # a degraded scan (rc=3) still counted every readable row
    # above -- append how many pids it could NOT read so the chief sees
    # the table is incomplete rather than reading procs= as a clean, complete
    # count.
    [ -z "$unmatched_csv" ] || procs="${procs},unmatched=${unmatched_csv}"
    [ -z "$unwatched_plus" ] || procs="${procs},unwatched=${unwatched_plus}"
    [ "$unreadable_n" -gt 0 ] && procs="${procs},unreadable=${unreadable_n}"
fi

# same session table and worker filter as procs= above, bucketed by
# the tier its real --model argv names (opus/fable cost materially more per
# turn than the sonnet default - CLAUDE.md "raise effort before tier"). Any
# non-Claude id (e.g. a claudex gpt-* model) buckets under "other" rather than
# one unbounded per-model list. A worker matched by the same filter but carrying
# no --model token at all buckets under "unknown"
# rather than falling out of every bucket while still counted in
# procs=.
# same dispatched-name filter as procs= above, same
# unknown-vs-empty distinction on a real census failure or an empty
# dispatch set (no --workers -- see procs= above).
if [ "$filter_unusable" -eq 1 ]; then
    models_summary=unknown
else
    models_summary="$(printf '%s\n' "$sessions_out" | awk -F'\t' -v names="$leg_names_wrapped" '
$1 ~ /^#/ { next }
NF < 4 { next }
{
    name = $2; model = $3
    if (name == "") next
    if (index(names, "," name ",") == 0) next
    if (model == "")             { c_unknown++ }
    else if (model ~ /^claude-opus-/)   c_opus++
    else if (model ~ /^claude-fable-/)  c_fable++
    else if (model ~ /^claude-sonnet-/) c_sonnet++
    else if (model ~ /^claude-haiku-/)  c_haiku++
    else                                c_other++
}
END {
    out = ""
    if (c_sonnet > 0)  out = out (out == "" ? "" : ",") "sonnet:" c_sonnet
    if (c_opus > 0)    out = out (out == "" ? "" : ",") "opus:" c_opus
    if (c_fable > 0)   out = out (out == "" ? "" : ",") "fable:" c_fable
    if (c_haiku > 0)   out = out (out == "" ? "" : ",") "haiku:" c_haiku
    if (c_other > 0)   out = out (out == "" ? "" : ",") "other:" c_other
    if (c_unknown > 0) out = out (out == "" ? "" : ",") "unknown:" c_unknown
    print out
}')"
    [ -n "$models_summary" ] || models_summary=none
    # /proc absent (macOS, git-bash) degrades claude_sessions()
    # to the old flattened-line parse -- flag it inline (no space, so the
    # tick line stays space-delimited) rather than silently reporting a scan
    # that could again be spoofed by free-text argv.
    [ "$sessions_lossy" -eq 0 ] || models_summary="${models_summary}(lossy)"
fi

# the same ps table, scanned for --autocompact drift against the
# worker invariant headed-arm.sh:391 refuses to launch without. The script's own
# last line is already "ceiling=ok" / "ceiling=DRIFT:<name,...>" so it drops
# into the tick line unprefixed.
ceiling_summary="$(bash "$REPO/scripts/lanes/ceiling-conformance.sh" 2>/dev/null | tail -n 1)" || ceiling_summary=""
[ -n "$ceiling_summary" ] || ceiling_summary="ceiling=?"

at_out="$(atq 2>/dev/null)" || at_out=""
at_count="$(printf '%s\n' "$at_out" | awk 'NF { n++ } END { print n+0 }')"

suite_alive=0
suite_dead=0
suite_tmp="${TICK_TMPDIR:-}"
if [ -z "$suite_tmp" ]; then
    # shellcheck source=../../lib/himmel-tmp.sh
    # shellcheck disable=SC1091
    suite_tmp="$(. "$(dirname "${BASH_SOURCE[0]}")/../../lib/himmel-tmp.sh" && himmel_suite_lock_dir x)" && suite_tmp="${suite_tmp%/*}" || suite_tmp=""
fi
for lock_dir in "${suite_tmp:-/nonexistent}"/himmel-shell-suite-*.lock; do
    [ -d "$lock_dir" ] || continue
    owner_pid="$(grep -o 'pid=[0-9][0-9]*' "$lock_dir/owner" 2>/dev/null | head -n 1 | cut -d= -f2)"
    if [ -n "$owner_pid" ] && kill -0 "$owner_pid" 2>/dev/null; then
        suite_alive=$((suite_alive + 1))
    else
        suite_dead=$((suite_dead + 1))
    fi
done
suites="${suite_alive}alive/${suite_dead}dead"
[ -n "$suite_tmp" ] || suites=unknown

# Open PRs are the project's, not himmel's: a chief always runs in himmel, and
# chief.sh records the checkout it is FOR on the doc's project line (`none --
# ...` for himmel itself). board.mjs reads the same line, so board-fp stays in step.
pr_repo="$REPO"
if [ -n "$console_doc" ] && [ -f "$console_doc" ]; then
    # shellcheck disable=SC2016  # single-quoted sed pattern; no expansion wanted
    doc_project="$(sed -n 's/.*The project this console is FOR is \*\*`\([^`]*\)`\*\*.*/\1/p' "$console_doc" | head -n 1)"
    case "$doc_project" in /*) pr_repo="$doc_project" ;; esac
fi
tick_deadline_off
pr_refused="$(mktemp "${TICK_TMPDIR:-${TMPDIR:-/tmp}}/tick-refused.XXXXXX" 2>/dev/null)" || pr_refused=""  # swallow-ok: no file means no named reason, prs=? still prints
pr_out="$(cd "$pr_repo" 2>/dev/null && GH_READ_REFUSED_FILE="$pr_refused" GH_READ_NO_MAIN_FALLBACK=1 timeout -k 2 "$(tick_bound 30)" "$GH_READ_BIN" pr list --limit 200 --json number,headRefName,isDraft,author,isCrossRepository,updatedAt,statusCheckRollup,headRefOid,createdAt,labels --jq '.[] | [.number, .headRefName, .isDraft, .author.login, .isCrossRepository, .updatedAt, ([.statusCheckRollup[]? | select((.conclusion // .state) | IN("FAILURE","ERROR","TIMED_OUT","STARTUP_FAILURE"))] | length), (.headRefOid // ""), .createdAt, ([.labels[]?.name] | join(","))] | @tsv' 2>/dev/null)"
pr_list_rc=$?
[ "$pr_list_rc" -eq 0 ] || { pr_out=""; pr_read_failed=1; }
pr_stall_named=""
if [ -n "$pr_refused" ]; then
    while read -r pr_ref_tok pr_ref_bucket pr_ref_why; do
        case "$pr_ref_why" in
            stall) quota_stall "$pr_ref_tok.$pr_ref_bucket"; tick_reads_off; pr_stall_named=1 ;;
            rate-limit)
                pr_ref_rem="?"; pr_ref_at="?"
                if [ "$quota_ready" -eq 1 ] && ghq_read "$pr_ref_tok" "$pr_ref_bucket"; then
                    [ -z "$GHQ_REMAINING" ] || pr_ref_rem="$GHQ_REMAINING"
                    pr_ref_at="$(tick_epoch_hm "$GHQ_RESET")"
                fi
                quota_add "$pr_ref_tok.$pr_ref_bucket" "$pr_ref_rem@$pr_ref_at" ;;
        esac
    done < "$pr_refused"
    rm -f "$pr_refused"
fi
if [ "$pr_list_rc" -eq 124 ] || [ "$pr_list_rc" -eq 137 ]; then
    if [ -z "$pr_stall_named" ]; then
        pr_stall_tok=main
        if [ "$quota_ready" -eq 1 ] && [ -n "$(_ghb_read_token)" ]; then pr_stall_tok="read"; fi
        quota_stall "$pr_stall_tok.graphql"
    fi
    tick_reads_off
fi

# unowned-prs= / ext-prs=: an open PR whose head branch names a ticket that
# no worker this tick reads holds (a held or lockless lock), and no cloud session
# covers, has no one working it. Fork PRs are listed apart, drafts and PRs younger than
# the grace period never. Built from the one gh read above: no per-PR call.
ticket_key() {
    local ticket_re='[A-Za-z][A-Za-z0-9]*-[0-9]+' ticket_s ticket_p
    [[ $1 =~ $ticket_re ]] || return 1
    ticket_s="${BASH_REMATCH[0]}"
    for ticket_p in aA bB cC dD eE fF gG hH iI jJ kK lL mM nN oO pP qQ rR sS tT uU vV wW xX yY zZ; do
        ticket_s="${ticket_s//${ticket_p:0:1}/${ticket_p:1:1}}"
    done
    printf '%s\n' "$ticket_s"
}
owner_keys=" "
while IFS=$'\t' read -r o_label o_lock _; do
    case "$o_lock" in FRESH|STALE|NOLOCK|UNVERIFIED) ;; *) continue ;; esac
    o_doc="$(printf '%s' "$leg_docmap" | sed -n "s/^$o_label=//p" | head -n 1)"
    o_key="$(ticket_key "${o_doc##*/}")"
    [ -z "$o_key" ] || owner_keys="$owner_keys$o_key "
done <<< "$leg_candmap"
leg_owner_keys="$owner_keys"
cloud_tsv=""
[ -n "$console_doc" ] && cloud_tsv="${console_doc%/*}/cloud-sessions.tsv"
if [ -n "$cloud_tsv" ] && [ -f "$cloud_tsv" ]; then
    while IFS=$'\t' read -r _ c_key _; do
        [[ "$c_key" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] && owner_keys="$owner_keys$c_key "
    done < "$cloud_tsv"
fi
held_tsv=""
held_read_failed=""
if [ -n "$console_doc" ] && [ -f "$console_doc" ]; then
    held_tsv="$(bash "$HERE/orphan-pr-check.sh" --held --doc "$console_doc" 2>/dev/null | awk -F'\t' '$2 != "-" && $3 != "-" && $4 != "-"')" || { held_tsv=""; held_read_failed=1; }  # swallow-ok: a failed read prints relaunch=? below
fi
held_names="$(printf '%s\n' "$held_tsv" | awk -F'\t' 'NF { n = split($4, a, ","); for (i = 1; i <= n; i++) print a[i] }')"
unowned_grace_min="${TICK_UNOWNED_GRACE_MIN:-10}"
prs=""
unowned_prs=""
ext_prs=""
crfirst_rows=""
dep_rows=""
dep_bad=""
while IFS=$'\t' read -r pr pr_branch pr_draft pr_author pr_fork pr_updated pr_red pr_head pr_created pr_labels; do
    case "$pr" in ''|*[!0-9]*) continue ;; esac
    prs="$(csv_add "$prs" "#$pr")"
    [ -n "$pr_branch" ] || continue
    if [ "$pr_fork" = true ]; then ext_prs="$(csv_add "$ext_prs" "#$pr")"; continue; fi
    [ "$pr_draft" = true ] && continue
    [ -z "$pr_head" ] || crfirst_rows="$crfirst_rows$pr	$pr_head	$pr_labels"$'\n'
    if [ "$pr_repo" = "$REPO" ]; then
        case "$pr_author:$pr_branch" in
            *[Dd][Ee][Pp][Ee][Nn][Dd][Aa][Bb][Oo][Tt]*:*|*:dependabot/*)
                if [ -n "$pr_created" ] && pr_born="$(date -d "$pr_created" +%s 2>/dev/null)"; then  # gnu-ok: Linux-only kit
                    dep_age=$(( ($(date +%s) - pr_born) / 60 ))
                    [ "$dep_age" -ge 0 ] || dep_age=0
                    dep_rows="$dep_rows$pr $dep_age"$'\n'
                else
                    dep_bad=1
                fi
                continue ;;
        esac
    fi
    pr_key="$(ticket_key "$pr_branch")"
    if [ -n "$pr_key" ]; then
        case "$owner_keys" in *" $pr_key "*) continue ;; esac
        [[ $'\n'"$held_names"$'\n' != *$'\n'"$pr_key"$'\n'* ]] || continue
    fi
    [[ $'\n'"$held_names"$'\n' != *$'\n'"$pr"$'\n'* ]] || continue
    pr_at="$(date -d "$pr_updated" +%s 2>/dev/null)" || continue  # gnu-ok: Linux-only kit
    pr_age=$(( ($(date +%s) - pr_at) / 60 ))
    [ "$pr_age" -ge "$unowned_grace_min" ] || continue
    # a failed check on an orphan: red CI has no other owner, so the chief owes a resume worker
    pr_owed=""
    case "$pr_red" in ''|*[!0-9]*|0) ;; *) pr_owed=":dispatch-owed" ;; esac
    unowned_prs="$(csv_add "$unowned_prs" "#$pr:${pr_age}m$pr_owed")"
done <<< "$pr_out"
[ -n "$prs" ] || prs=none
[ -n "$unowned_prs" ] || unowned_prs=none
[ -n "$ext_prs" ] || ext_prs=none
dependabot=""
if [ -n "$dep_rows" ]; then
    dependabot="$(printf '%s' "$dep_rows" | sort -n | awk 'NR == 1 { o = $2; w = $2 } { if ($2 + 0 > o + 0) o = $2; if ($2 + 0 < w + 0) w = $2; l = l (l == "" ? "" : ",") "#" $1 } END { printf "%d:%dm:%dm:%s", NR, o, w, l }')"
fi
[ -z "$dep_bad" ] || dependabot='?'
# A failed read is not an all-clear: `?` lets the waiter keep its marker instead of counting it as none.
if [ -n "${pr_read_failed:-}" ]; then
    prs='?'; unowned_prs='?'; ext_prs='?'
    [ "$pr_repo" != "$REPO" ] || dependabot='?'
fi
relaunch=""
[ -z "$held_read_failed" ] || relaunch='?'
if [ -n "$held_tsv" ]; then
    relaunch_unknown=""
    open_nums=" $(printf '%s\n' "$pr_out" | cut -f1 | tr '\n' ' ') "
    while IFS=$'\t' read -r h_subj h_trig h_res _; do
        [ -n "$h_subj" ] || continue
        h_fired=""
        case "$h_trig" in
            pr:*)
                if [ -n "${pr_read_failed:-}" ]; then relaunch_unknown=1
                else case "$open_nums" in *" ${h_trig#pr:} "*) ;; *) h_fired=1 ;; esac
                fi ;;
            done:*)
                h_mirror="$tick_mirror_default/${h_trig#done:}.md"
                if [ ! -r "$h_mirror" ]; then relaunch_unknown=1
                elif grep -qx 'statusCategory: "Done"' <<< "$(awk 'NR == 1 { next } $0 == "---" { exit } { print }' "$h_mirror")"; then h_fired=1
                fi ;;
            file:*) [ ! -e "${h_trig#file:}" ] || h_fired=1 ;;
        esac
        [ -z "$h_fired" ] || relaunch="$(csv_add "$relaunch" "$h_subj:$h_res")"
    done <<< "$held_tsv"
    if [ -n "$relaunch_unknown" ]; then relaunch="$(csv_add "$relaunch" '?')"; elif [ -z "$relaunch" ]; then relaunch=none; fi
fi

# hreg=<live workers with no rows>/<stale rows>/<pending trust-path asks>: the holds register's own
# state, read from local files by holds.py summary (no gh, no Jira call; the open PRs are the prs= read above).
hreg_summary=""
if [ -r "$HERE/holds.py" ] && command -v python3 >/dev/null 2>&1; then
    hreg_docs=""
    while IFS=$'\t' read -r h_label h_lock _; do
        case "$h_lock" in FRESH|STALE|NOLOCK) ;; *) continue ;; esac
        case ",$tails_summary," in *",$h_label:WRAPPED,"*) continue ;; esac
        h_doc="$(printf '%s' "$leg_docmap" | sed -n "s/^$h_label=//p" | head -n 1)"
        [ -z "$h_doc" ] || hreg_docs="$hreg_docs$h_doc"$'\n'
    done <<< "$leg_candmap"
    hreg_summary="$(printf '%s' "$hreg_docs" | timeout -k 2 10 python3 -I "$HERE/holds.py" summary --repo "$REPO" --live-docs - --open-prs "$prs" 2>/dev/null)" || hreg_summary='?'  # gnu-ok: Linux-only kit; swallow-ok: a failed read shows as hreg=?, never as an all-clear
fi

# dispatch=<run>:<worker>:<elapsed>/<timeout>m:<jobs done>/<jobs>@<head7>[:late][:idle][:orphan][:stale-head]:
# an in-flight workflow_dispatch run on a worker's branch (a run a worker started by hand never shows on
# the PR page). One runs list per tick, then one jobs read per run (at most TICK_DISPATCH_MAX,
# default 5). The timeout is the largest job-level timeout-minutes in the run's workflow file
# (360, GitHub's own default, when it has none). late = past 80 % of it; idle = no job started
# or finished for TICK_DISPATCH_IDLE_MIN (30) min; orphan = every worker on its ticket is no longer
# held (WRAPPED or FREE); stale-head = its head is not the open PR's head (report-only). late, idle
# and orphan each raise one ACTION dispatch-stall line, and chief-wait.sh keys on them.
# dispatch=? = the runs list is unreadable; a branch no worker or open PR owns is not listed.
dispatch_summary=none
dispatch_alerts=""
# shellcheck source=../../lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh" 2>/dev/null
tick_deadline_off
dispatch_runs="$(cd "$pr_repo" 2>/dev/null && ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound 20)"} "$GH_READ_BIN" api 'repos/{owner}/{repo}/actions/runs?event=workflow_dispatch&status=in_progress&per_page=100' --jq '.workflow_runs[] | [.id, .path, .head_branch, .head_sha, .run_started_at] | @tsv' 2>/dev/null)" || dispatch_summary='?'  # swallow-ok: an unreadable runs list renders as dispatch=?
if [ "$dispatch_summary" = none ] && [ -n "$dispatch_runs" ]; then
    # oldest first: under the cap the longest-running (likeliest hung) runs are read, not the newest
    dispatch_runs="$(printf '%s\n' "$dispatch_runs" | sort -t $'\t' -k5,5)"
    dispatch_max="${TICK_DISPATCH_MAX:-5}"; case "$dispatch_max" in ''|*[!0-9]*) dispatch_max=5 ;; esac
    dispatch_idle_min="${TICK_DISPATCH_IDLE_MIN:-30}"; case "$dispatch_idle_min" in ''|*[!0-9]*) dispatch_idle_min=30 ;; esac
    dispatch_idle_s=$(( 10#$dispatch_idle_min * 60 ))
    dispatch_n=0
    dispatch_list=""
    while IFS=$'\t' read -r d_run d_path d_branch d_sha d_started; do
        case "$d_run" in ''|*[!0-9]*) continue ;; esac
        [ "$dispatch_n" -lt "$dispatch_max" ] || break
        d_key="$(ticket_key "$d_branch")"
        d_label=""; d_held=0
        if [ -n "$d_key" ]; then
            while IFS='=' read -r dl_label dl_doc; do
                [ -n "$dl_label" ] || continue
                [ "$(ticket_key "${dl_doc##*/}")" = "$d_key" ] || continue
                [ -n "$d_label" ] || d_label="$dl_label"
                dl_lock="$(printf '%s' "$leg_candmap" | awk -F'\t' -v l="$dl_label" '$1 == l { print $2; exit }')"
                case "$dl_lock" in FRESH|STALE|NOLOCK|UNVERIFIED) d_held=1; d_label="$dl_label" ;; esac
            done <<< "$leg_docmap"
        fi
        d_pr_head=""
        while IFS=$'\t' read -r _ dp_branch _ _ _ _ _ dp_head _; do
            [ "$dp_branch" = "$d_branch" ] && { d_pr_head="$dp_head"; break; }
        done <<< "$pr_out"
        [ -n "$d_label" ] || [ -n "$d_pr_head" ] || continue
        dispatch_n=$((dispatch_n + 1))
        d_at="$(date -d "$d_started" +%s 2>/dev/null)" || d_at=""  # gnu-ok: Linux-only kit; swallow-ok: an unparsable start drops the run from the list
        [ -n "$d_at" ] || continue
        d_now="$(date +%s)"
        d_el=$(( (d_now - d_at) / 60 ))
        d_to="$(awk '/^    timeout-minutes:[[:space:]]*[0-9]+/ { n = $2 + 0; if (n > m) m = n } END { print m + 0 }' "$pr_repo/$d_path" 2>/dev/null)"  # swallow-ok: an unreadable workflow file falls back to the GitHub default below
        case "$d_to" in ''|*[!0-9]*|0) d_to=360 ;; esac
        d_jobs_row="$(cd "$pr_repo" 2>/dev/null && ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound 20)"} "$GH_READ_BIN" api "repos/{owner}/{repo}/actions/runs/$d_run/jobs?per_page=100" --jq '[(.jobs | length), ([.jobs[] | select(.status == "completed")] | length), ([.jobs[] | .started_at, .completed_at] | map(select(. != null)) | max // "")] | @tsv' 2>/dev/null)" || d_jobs_row=""  # swallow-ok: an unreadable jobs read leaves the counts ? and skips the idle test
        IFS=$'\t' read -r d_total d_done d_last <<< "$d_jobs_row"
        d_flags=""; d_reasons=""
        if [ $(( d_el * 100 )) -ge $(( d_to * 80 )) ]; then d_flags="$d_flags:late"; d_reasons="$d_reasons late"; fi
        if [ -n "$d_last" ]; then
            d_last_at="$(date -d "$d_last" +%s 2>/dev/null)" || d_last_at=""  # gnu-ok: Linux-only kit; swallow-ok: an unparsable job time skips the idle test
            if [ -n "$d_last_at" ] && [ $(( d_now - d_last_at )) -ge "$dispatch_idle_s" ]; then d_flags="$d_flags:idle"; d_reasons="$d_reasons idle"; fi
        fi
        if [ -n "$d_label" ] && [ "$d_held" -eq 0 ]; then d_flags="$d_flags:orphan"; d_reasons="$d_reasons orphan"; fi
        if [ -n "$d_pr_head" ] && [ "$d_pr_head" != "$d_sha" ]; then d_flags="$d_flags:stale-head"; fi
        dispatch_list="$(csv_add "$dispatch_list" "$d_run:${d_label:-?}:$d_el/${d_to}m:${d_done:-?}/${d_total:-?}@${d_sha:0:7}$d_flags")"
        [ -z "$d_reasons" ] || dispatch_alerts="${dispatch_alerts}ACTION dispatch-stall $d_run ${d_label:-?} (${d_branch}):$d_reasons -- gh run view $d_run; cancel it if hung, or tell the leg (chief-sections/monitors.md)"$'\n'
    done <<< "$dispatch_runs"
    [ -z "$dispatch_list" ] || dispatch_summary="$dispatch_list"
fi

# cadence=: the last scheduled run of every scheduled workflow, one helper call that
# reads gh at most once per CI_CADENCE_INTERVAL_SEC and serves its cache between.
cadence_summary="$(cd "$pr_repo" 2>/dev/null && CI_CADENCE_DIR="$pr_repo" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound 40)"} bash "$HERE/ci-cadence.sh" field 2>/dev/null)" || cadence_summary='?'  # swallow-ok: an unreadable cadence renders as cadence=?
# review=: the daily failure review as one more scheduled row (operator decision 593), a local file read.
review_summary="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound 10)"} bash "$HERE/ci-cadence.sh" review 2>/dev/null)" || review_summary='?'  # swallow-ok: an unreadable review renders as review=?
[ -n "$review_summary" ] || review_summary='?'

# the roadmap tracker's freshness. tracker.py --emit-fp is the one
# derivation (the mirror's newest updated + the plan files), the same value it
# writes to <page>.fp when it renders; a tracker that moved past its render reads
# STALE, aged by the page's mtime; a page newer than its `.published` stamp (touched by the
# chief after each publish) reads REPUBLISH:<age>. skip = no (or `none`) `tracker:` Live state line.
tracker_summary=skip
if [ -n "$console_doc" ] && [ -f "$console_doc" ]; then
    tracker_url="$(sed -n 's/^tracker:[[:space:]]*//p' "$console_doc" 2>/dev/null | head -n 1)"
    case "$tracker_url" in ''|none*) ;; *)
        tracker_dir="${console_doc%/*}"
        tracker_plan="$(sed -n 's/^tracker-plan:[[:space:]]*//p' "$console_doc" 2>/dev/null | head -n 1)"
        [ -n "$tracker_plan" ] || tracker_plan="$tracker_dir/specs/plan/HIMMEL-3882"
        tracker_file="$tracker_dir/roadmap-tracker.html"
        tracker_class=''
        # a focus-owned page (the same rule as wrap-merged.sh focus_owned) is written by focus-refresh.sh, which records
        # its fingerprint as <page>.vfp and sha8 in focus-state and never writes the all-versions .fp: compare those
        # two. No .vfp or no sha8 falls back to the .fp comparison.
        tracker_focus_sha=''
        tracker_fv="$(sed -n 's/^focus-version:[[:space:]]*//p' "$console_doc" | head -n 1)"
        tracker_rel="$(sed -n 's/^release:[[:space:]]*//p' "$console_doc" | head -n 1)"
        case "$tracker_fv" in none*) tracker_fv=skip ;; '') case "$tracker_rel" in ''|none*) tracker_fv=skip ;; esac ;; esac
        if [ "$tracker_fv" != skip ] && [ -f "$tracker_file.vfp" ] && [ -f "$tracker_dir/focus-state" ]; then
            tracker_focus_sha="$(sed -n 's/^sha8=//p' "$tracker_dir/focus-state" | head -n 1)"
            # a pinned focus-version that differs from the version the page was rendered for is stale whatever the
            # fingerprint says; auto and a state without ver= (rendered before it was recorded) have nothing to compare
            tracker_focus_ver="$(sed -n 's/^ver=//p' "$tracker_dir/focus-state" | head -n 1)"
            case "$tracker_fv" in auto*|'') ;; *) [ -z "$tracker_focus_ver" ] || [ "$tracker_focus_ver" = "$tracker_fv" ] || tracker_focus_sha='!' ;; esac
        fi
        tracker_want="$(python3 "$HERE/tracker.py" --emit-fp --plan-dir "$tracker_plan" --out "$tracker_file" --luna-map "$tracker_dir/roadmap-luna-map.json" ${TICK_TRACKER_MIRROR_DIR:+--mirror-dir "$TICK_TRACKER_MIRROR_DIR"} 2>/dev/null)" || tracker_want=""
        if [ ! -f "$tracker_file" ]; then
            tracker_summary=MISSING
        elif [ -z "$tracker_want" ]; then
            tracker_summary=skip  # cannot derive the reference (no python3, bad plan dir): no verdict
        elif { [ -n "$tracker_focus_sha" ] && [ "$(cut -c1-8 "$tracker_file.vfp" | head -n 1)" = "$tracker_focus_sha" ]; } \
            || { [ -z "$tracker_focus_sha" ] && [ "$(cat "$tracker_file.fp" 2>/dev/null)" = "$tracker_want" ]; }; then
            tracker_summary=ok
            # The chief touches <page>.published after each Artifact publish; a page newer than that stamp is
            # rendered but not republished. No stamp file, no verdict.
            if [ -f "$tracker_file.published" ] && [ "$tracker_file" -nt "$tracker_file.published" ]; then tracker_class=REPUBLISH; fi
        else
            tracker_class=STALE
        fi
        if [ -n "$tracker_class" ]; then
            tracker_mtime="$(stat -c %Y "$tracker_file" 2>/dev/null)" || tracker_mtime=""  # gnu-ok: console kit is Linux-only
            tracker_age=0
            case "$tracker_mtime" in ''|*[!0-9]*) ;; *) tracker_age=$(( $(date +%s) - tracker_mtime )) ;; esac
            [ "$tracker_age" -ge 0 ] || tracker_age=0
            if [ "$tracker_age" -ge 172800 ]; then tracker_summary="$tracker_class:$((tracker_age / 86400))d"
            elif [ "$tracker_age" -ge 3600 ]; then tracker_summary="$tracker_class:$((tracker_age / 3600))h"
            else tracker_summary="$tracker_class:$((tracker_age / 60))m"; fi
        fi
        ;;
    esac
fi

# focus=<state>, sdrift=<n>:<sig8> and stale=<n>:<KEY>,... read the focus-state file beside the chief doc
# (focus-refresh.sh writes it, --status reads it with no gh or Jira call). All are absent
# with no state file or when --status reads focus=skip.
focus_summary="" sdrift_summary="" stale_summary="" stale_all=""
drift_stale() {
    timeout -k 2 "$(tick_bound 20)" node "$HERE/drift-summary.mjs" --json --drift "$1" --mirror-dir "${TICK_TRACKER_MIRROR_DIR:-$tick_mirror_default}" 2>/dev/null | python3 -I -c 'import json, re, sys
d = json.load(sys.stdin)
keys = d["unowned"]
assert isinstance(keys, list) and all(isinstance(k, str) and re.fullmatch(r"[A-Z][A-Z0-9]*-[0-9]+", k) for k in keys)
assert isinstance(d["unknown"], bool) and isinstance(d["stale"], bool)
body = ",".join(keys[:8]) + (",+%d" % (len(keys) - 8) if len(keys) > 8 else "")
print(("partial:" if d["unknown"] or d["stale"] else "") + "%d:%s" % (len(keys), body))
print(" ".join(keys))' 2>/dev/null
}
if [ -n "$console_doc" ] && [ -f "${console_doc%/*}/focus-state" ]; then
    focus_summary="$(bash "$HERE/focus-refresh.sh" --doc "$console_doc" --status 2>/dev/null)" || focus_summary=""  # swallow-ok: an unreadable state leaves both advisory fields off the line
    focus_summary="${focus_summary#focus=}"
    if [ "$focus_summary" = skip ]; then
        focus_summary=""
    elif [ -n "$focus_summary" ]; then
        sdrift_summary="$(sed -n 's/^sdrift=//p' "${console_doc%/*}/focus-state" 2>/dev/null | head -n 1)"  # swallow-ok: no drift line leaves sdrift= off the line
        stale_summary="$(sed -n 's/^stale=//p' "${console_doc%/*}/focus-state" 2>/dev/null | head -n 1)"  # swallow-ok: no stale line leaves stale= off the line
        stale_drift="${console_doc%/*}/focus-drift.txt"
        if [ -f "$stale_drift" ] && [ "$stale_drift" -nt "${console_doc%/*}/focus-state" ] && command -v node >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
            stale_live="$(drift_stale "$stale_drift")" || stale_live=""
            if [ -n "$stale_live" ]; then
                stale_summary="${stale_live%%$'\n'*}"
                case "$stale_live" in *$'\n'*) stale_all="${stale_live#*$'\n'}" ;; esac
            fi
        fi
    fi
fi

unowned_summary=""
if [ -n "$console_doc" ] && [ -n "$stale_summary" ]; then
    unowned_keys="$stale_all"
    if [ -z "$unowned_keys" ]; then
        case "$stale_summary" in
            *,+*) un_full="$(drift_stale "${console_doc%/*}/focus-drift.txt")" || un_full=""
                  case "$un_full" in *$'\n'?*) unowned_keys="${un_full#*$'\n'}" ;; esac ;;
            unknown) ;;
            *) unowned_keys="$(printf '%s' "${stale_summary##*:}" | tr ',' ' ')" ;;
        esac
    fi
    un_count="${stale_summary#partial:}"; un_count="${un_count%%:*}"
    un_bad=""
    for un_key in $unowned_keys; do
        [[ $un_key =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || un_bad=1
    done
    case "$stale_summary" in
        0:) ;;
        *)
            if [ -n "$un_bad" ] || [ -z "$unowned_keys" ] || [ "$(wc -w <<< "$unowned_keys")" -ne "$un_count" ]; then
                unowned_summary='?'
            elif ! unowned_queued="$(bash "$HERE/owe.sh" list --bucket "${console_doc%/*}")"; then
                unowned_summary='?'
            else
                unowned_queued="$(printf '%s\n' "$unowned_queued" | cut -f4,6; grep '^queue:' "$console_doc")"
                unowned_list="" unowned_n=0
                for un_key in $unowned_keys; do
                    grep -qE "(^|[^A-Za-z0-9_-])$un_key([^A-Za-z0-9_-]|$)" <<< "$unowned_queued" && continue
                    unowned_n=$((unowned_n + 1))
                    unowned_list="${unowned_list:+$unowned_list,}$un_key"
                done
                [ "$unowned_n" -eq 0 ] || unowned_summary="$unowned_n:$unowned_list"
            fi ;;
    esac
fi

# cloud=<ok|STALL:<ticket>[,...]|skip>. cloud-liveness.mjs owns the derivation
# (cloud-sessions.tsv next to the chief doc against ONE `gh pr list --state all` and one
# `git ls-remote`); a missing node or helper, a missing tsv, or an unreadable forge reads
# skip, never a failed tick. The 60 s bound sits inside the waiter's tick timeout.
cloud_summary=skip
if [ -n "$console_doc" ] && [ -f "$console_doc" ] && [ -f "${console_doc%/*}/cloud-sessions.tsv" ] && command -v node >/dev/null 2>&1; then
    cloud_summary="$(timeout -k 5 "$(tick_bound 60)" node "$HERE/cloud-liveness.mjs" --bucket "${console_doc%/*}" --repo "$pr_repo" 2>/dev/null)" || cloud_summary=skip  # gnu-ok: console kit is Linux-only
    case "$cloud_summary" in ok|skip|STALL:*) ;; *) cloud_summary=skip ;; esac
fi

# orphans-wip=<n[:KEY,...]|?|skip>: In Progress / In Review / IN CI tickets with no
# worker, cloud session or open PR holding them (an IN CI one a merged PR cites counts too). next-dispatchable.sh --resume-only owns the
# derivation from the Jira mirror (one `gh pr list`, no per-PR diff). Keys are named for
# n <= 5. A failed PR read, or a scan the dispatcher paused on GitHub quota (`# quota-pause` or
# `# gh-stall`), is `?` (not an all-clear); no mirror or helper reads skip.
# The scan takes 35 s on a busy fleet, so a detached refresh fills a cache every
# TICK_ORPHANS_MIN_SECS (default 300) and the tick reads it with orphans-wip-age=<n>s. A missing
# or corrupt cache, or one past TICK_ORPHANS_TTL (default 1800), is `?`. A ticket a worker took
# since the scan is dropped at read time, so a fresh dispatch never reads as an orphan.
orphans_wip=skip
orphans_wip_age=""
nd_mirror="${NEXT_DISPATCH_MIRROR:-$tick_mirror_default}"
if [ -d "$nd_mirror" ] && command -v python3 >/dev/null 2>&1; then
    orphans_wip='?'
    ow_base="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}/tick-resume-$(printf '%s\n%s' "$console_doc" "$nd_mirror" | cksum | cut -d' ' -f1)"
    ow_gap="${TICK_ORPHANS_MIN_SECS:-300}"; case "$ow_gap" in '' | *[!0-9]*) ow_gap=300 ;; esac
    ow_ttl="${TICK_ORPHANS_TTL:-1800}"; case "$ow_ttl" in '' | *[!0-9]*) ow_ttl=1800 ;; esac
    # shellcheck disable=SC2016  # the inner script expands its own positional arguments
    # swallow-ok: a failed scan leaves the cache to age, and past its TTL it reads ?
    tick_section_refresh "$ow_base" "$ow_gap" 'out="$(timeout -k 5 300 bash "$2" --resume-only --top 1000 --owners "$3" 2>/dev/null)" || exit 0; { printf "# tick-resume-scan ok\n"; printf "%s\n" "$out"; } >"$1.rows.$$" && mv -f "$1.rows.$$" "$1.rows"; rm -f "$1.rows.$$"' _ "$ow_base" "$HERE/next-dispatchable.sh" "$owner_keys"
    if [ "$(sed -n 1p "$ow_base.rows" 2>/dev/null)" = '# tick-resume-scan ok' ]; then  # swallow-ok: no cache reads ?
        ow_age="$(tick_cache_age "$ow_base.rows")"
        [ -z "$ow_age" ] || orphans_wip_age="${ow_age}s"
        if [ -n "$ow_age" ] && [ "$ow_age" -lt "$ow_ttl" ]; then
            nd_out="$(sed 1d "$ow_base.rows")"
            case "$nd_out" in
                *'open PRs unknown'*|*'live workers unknown'*|*'merged PRs unknown'*|*'# quota-pause '*|*'# gh-stall '*) orphans_wip='?' ;;
                *)
                    nd_rows="$(printf '%s\n' "$nd_out" | awk -F'\t' -v owners="$owner_keys" '($1 == "RESUME" || $1 == "MERGED-NOT-CLOSED") && index(owners, " " $2 " ") == 0')"
                    nd_keys="$(printf '%s\n' "$nd_rows" | awk -F'\t' 'NF { print $2 }' | paste -sd, -)"
                    nd_n="$(printf '%s\n' "$nd_rows" | awk -F'\t' 'NF' | wc -l | tr -d ' ')"
                    if [ "$nd_n" -eq 0 ]; then orphans_wip=0
                    elif [ "$nd_n" -le 5 ]; then orphans_wip="$nd_n:$nd_keys"
                    else orphans_wip="$nd_n"; fi
                    ;;
            esac
        fi
    fi
fi

# versionless-done=<n|unknown|skip>: Done tickets with no fixVersion, from one
# bounded versionless-done.sh read. skip = no Jira mirror on this
# machine, so no Jira is called; unknown = the read failed. Not in chief-wait's wake key.
vdone_summary=skip
vdone_probe="${TICK_VERSIONLESS_DONE_PROBE:-$HERE/versionless-done.sh}"
if [ "$tick_fast" != 1 ] && [ -f "$vdone_probe" ] && [ -d "${NEXT_DISPATCH_MIRROR:-$tick_mirror_default}" ]; then
    vdone_out="$(timeout -k 2 "$(tick_bound 30)" bash "$vdone_probe" 2>/dev/null)" || vdone_out=""  # gnu-ok: console kit is Linux-only; swallow-ok: a failed read falls through to versionless-done=unknown
    case "${vdone_out%+}" in
        ''|*[!0-9]*) vdone_summary=unknown ;;
        *) vdone_summary="$vdone_out" ;;
    esac
fi

# vmismatch=<n|?|skip>: RESET rows of one bounded version-status-audit.sh read on
# the Jira mirror, owners = this tick's live workers. ? = the audit printed no count, an
# UNKNOWN row (a gh read failed) or a zero count from a scan that skipped files; skip = no
# mirror on this machine. In chief-wait's wake key.
vmismatch_summary=skip
vm_probe="${TICK_VMISMATCH_PROBE:-$HERE/version-status-audit.sh}"
if [ "$tick_fast" != 1 ] && [ -f "$vm_probe" ] && [ -d "$nd_mirror" ]; then
    vm_owners="${owner_keys# }"
    [ -n "${vm_owners// }" ] || vm_owners=NONE-0  # the audit reads an empty owner list as ownership unknown
    vm_rc=0
    vm_out="$(timeout -k 2 "$(tick_bound "${TICK_VMISMATCH_TIMEOUT:-30}")" bash "$vm_probe" --mirror "$nd_mirror" --owners "$vm_owners" 2>/dev/null)" || vm_rc=$?  # gnu-ok: console kit is Linux-only; swallow-ok: the exit status is kept in vm_rc and read below
    if printf '%s\n' "$vm_out" | grep -q '^vmismatch=[0-9][0-9]*$' && ! printf '%s\n' "$vm_out" | grep -q "$(printf '\tUNKNOWN$')"; then
        vmismatch_summary="$(printf '%s\n' "$vm_out" | grep -c "$(printf '\tRESET$')")" || true  # swallow-ok: grep -c exits 1 and prints 0 on no match
        # exit 1 = RESET rows; any other non-zero exit is a scan that skipped files, so a zero count is not proof
        [ "$vmismatch_summary" -gt 0 ] || [ "$vm_rc" -eq 0 ] || vmismatch_summary='?'
    else
        vmismatch_summary='?'
    fi
fi

# leaks=<n|?|skip>: LEAK lines of one `jira release leaks <active version>` read on the Jira
# mirror (open tickets in a frozen version with no frozen-set membership and no admissions-ledger
# row). skip = no mirror or versions file, no active version, or the active version is not frozen;
# ? = the read failed or the built Jira CLI is missing. Read-only: the ACTION line names the --comment run, the tick never writes. Not in chief-wait's wake key.
leaks_summary=skip
leaks_version=""
lk_vf="$nd_mirror.versions.tsv"
if [ "$tick_fast" != 1 ] && [ -d "$nd_mirror" ] && [ -f "$lk_vf" ]; then
    leaks_version="$(awk -F'\t' '$2 == "false" && $4 != "true" && $1 !~ /^zz-/ { print $1 }' "$lk_vf" | sort -V | head -n 1)" || leaks_version=""  # gnu-ok: console kit is Linux-only (sort -V); swallow-ok: no readable version reads skip
fi
if [ -n "$leaks_version" ]; then
    # The CLI lives in the himmel primary checkout that holds this script, whatever --repo names.
    # shellcheck source=../../lib/git-clean.sh
    lk_anchor="$(cd "$HERE/../../.." && . "$HERE/../../lib/git-clean.sh" && git_env_scrub && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || lk_anchor=""  # swallow-ok: no anchor reads skip below
    lk_cli="${lk_anchor%/.git}/scripts/jira/dist/index.js"
    lk_rc=0
    if [ -n "${TICK_LEAKS_PROBE:-}" ]; then
        lk_out="$(timeout -k 2 "$(tick_bound "${TICK_LEAKS_TIMEOUT:-30}")" bash "$TICK_LEAKS_PROBE" "$leaks_version" "$nd_mirror" 2>&1)" || lk_rc=$?  # gnu-ok: console kit is Linux-only; swallow-ok: the exit status is kept in lk_rc and read below
    else
        if [ -n "$lk_anchor" ] && [ -f "$lk_cli" ]; then
            lk_out="$(JIRA_PROJECT_KEY="$tick_project_key" timeout -k 2 "$(tick_bound "${TICK_LEAKS_TIMEOUT:-30}")" node "$lk_cli" release leaks "$leaks_version" --mirror-root "$nd_mirror" 2>&1)" || lk_rc=$?  # gnu-ok: console kit is Linux-only; swallow-ok: the exit status is kept in lk_rc and read below
        else
            lk_rc=-1
        fi
    fi
    if [ "$lk_rc" -eq -1 ]; then
        leaks_summary='?'  # lk_rc stays -1 so the count branch below never overwrites it
    elif [ "$lk_rc" -eq 0 ]; then
        leaks_summary="$(printf '%s\n' "$lk_out" | grep -c '^LEAK ')" || true  # swallow-ok: grep -c exits 1 and prints 0 on no match
    elif printf '%s\n' "$lk_out" | grep -q 'is not frozen'; then
        :
    else
        leaks_summary='?'
    fi
fi

cap_summary=""
open_summary=""
if [ -d "$nd_mirror" ] && command -v python3 >/dev/null 2>&1; then
    cap_rc=0
    cap_out="$(CAP_MIRROR="$nd_mirror" timeout -k 2 "$(tick_bound 30)" python3 -I -c '
import json, os, re
d = os.environ["CAP_MIRROR"]
released = set()
try:
    for l in open(d + ".versions.tsv", encoding="utf-8"):
        f = l.rstrip("\n").split("\t")
        if len(f) > 1 and f[1] == "true":
            released.add(f[0])
except OSError:
    raise SystemExit
gone = re.compile(r"^(done|resolved|closed|in public|won[\x27\u2019]?t do|won[\x27\u2019]?t fix)$", re.I)
slots = {}
opened = {}
for name in os.listdir(d):
    if not name.endswith(".md"):
        continue
    try:
        head = open(os.path.join(d, name), encoding="utf-8").read(3000).split("\n---")[0]
    except OSError:
        raise SystemExit
    def val(k):
        m = re.search("^" + k + ": (.*)$", head, re.M)
        if not m:
            return None
        try:
            return json.loads(m.group(1))
        except ValueError:
            return m.group(1)
    if gone.fullmatch(str(val("status") or "").strip()) or gone.fullmatch(str(val("statusCategory") or "").strip()):
        continue
    labels = val("labels") or []
    res = any(re.search(r"(^|-)residual(-|$)", str(x)) for x in labels)
    for v in val("fixVersions") or []:
        opened[v] = opened.get(v, 0) + 1
        if res:
            slots[v] = slots.get(v, 0) + 1
def fmt(rows):
    rows.sort(key=lambda p: [int(t) if t.isdigit() else t for t in re.split(r"(\d+)", p[0])])
    return ",".join(re.sub(r"\s", "_", v) + ":" + str(n) for v, n in rows)
print(fmt([(v, n) for v, n in slots.items() if n > 15 and v not in released]))
print(fmt([(v, n) for v, n in opened.items() if v not in released]))
' 2>/dev/null)" || cap_rc=$?  # gnu-ok: console kit is Linux-only; swallow-ok: the exit status is kept in cap_rc and read below
    case "$cap_rc" in
        0) cap_summary="$(printf '%s\n' "$cap_out" | sed -n 1p)"; open_summary="$(printf '%s\n' "$cap_out" | sed -n 2p)" ;;
        124 | 137) cap_summary='?'; open_summary='?' ;;
    esac
fi

# rm-queue=<n>,<oldest age>m[,run]: open placement requests of the chief doc's `release:` release,
# from one `jira release state <R> --json` read; the age is the oldest open request's. When the oldest is
# TICK_RMRUN_MIN minutes old (default 2), the lease is free and no run was launched inside TICK_RMRUN_MIN_SECS
# (default 600), the tick launches ONE detached `jira release rm-run <R>` (rule-based, no model call, no model option;
# its lines go to $TICK_STATE_DIR/tick-rm-run.log) and appends `,run`. rm-run takes the lease itself,
# so a run in flight blocks a second one. 0 = nothing open, off = unusable wiring/state,
# skip = no declaration or explicit release: none, ? = the tick's deadline cut the state read (exit 124 or
# 137): unknown, not off; the next tick reads it again.
# Not in chief-wait's wake key.
rm_queue=skip
rm_rel=""
# The CLI and default declaration bucket belong to this script's primary checkout, not --repo.
# shellcheck source=../../lib/git-clean.sh
rm_anchor="$(cd "$HERE/../../.." && . "$HERE/../../lib/git-clean.sh" && git_env_scrub && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || rm_anchor=""  # swallow-ok: no anchor leaves the default declaration root unavailable
if [ -n "$console_doc" ] && [ -r "$console_doc" ] && [ -f "$console_doc" ]; then
    rm_rel="$(sed -n 's/^release:[[:space:]]*//p' "$console_doc" 2>/dev/null | head -n 1 | sed 's/[[:space:]]*$//')"  # swallow-ok: an unreadable doc shows no rm-queue field
    case "$rm_rel" in
        none) rm_rel="" ;;
        *)
            rm_root="${HIMMEL_RELEASE_STATE_DIR:-}"
            if [ -z "$rm_root" ] && [ -n "$rm_anchor" ] && [ -n "${USER_SLUG:-}" ]; then
                rm_repo="${rm_anchor%/.git}"
                rm_handover="$(cd "$rm_repo" && handover_root 2>/dev/null)" || rm_handover=""  # swallow-ok: unreadable primary root leaves declaration discovery unavailable
                [ -z "$rm_handover" ] || rm_root="$rm_handover/$USER_SLUG/${rm_repo##*/}/release"
            fi
            if [ -n "$rm_root" ] && [[ "${doc_project:-}" != /* ]]; then
                for rm_decl in "$rm_root"/*/release.json; do
                    [ ! -f "$rm_decl" ] || rm_queue=off
                done
            fi
            ;;
    esac
fi
# rm_launch_run: the one launch gate an aged open request and an interrupted ruling share. With the lease free (or held by an owner the
# state proves gone) and the state OK it
# starts ONE detached rm-run, never inside TICK_RMRUN_MIN_SECS of the last launch (the stamp), so an unchanged request or ruling is
# retried at the pace of the existing backoff and never on every tick. It appends ,run to rm_queue when it starts one.
rm_launch_run() {
    { [ "$rm_lease" = free ] || [ "$rm_lease" = gone ]; } && [ "$rm_status" = OK ] || return 0
    local rm_gap rm_dir rm_stamp rm_stamp_age rm_stamp_m rm_have rm_w
    local -a rm_launcher
    rm_gap="${TICK_RMRUN_MIN_SECS:-600}"
    case "$rm_gap" in '' | *[!0-9]*) rm_gap=600 ;; esac
    rm_dir="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"
    rm_stamp="$rm_dir/tick-rm-run-$(printf '%s' "$rm_rel $REPO" | cksum | cut -d' ' -f1)"
    rm_stamp_age=999999999
    if [ -e "$rm_stamp" ]; then
        rm_stamp_m="$(stat -c %Y "$rm_stamp" 2>/dev/null)" || rm_stamp_m=""  # gnu-ok: console kit is Linux-only; swallow-ok: an unreadable stamp reads old
        case "$rm_stamp_m" in '' | *[!0-9]*) ;; *) rm_stamp_age=$(( $(date +%s) - rm_stamp_m )) ;; esac
    fi
    if [ "$rm_stamp_age" -ge "$rm_gap" ] && mkdir -p "$rm_dir" 2>/dev/null && touch "$rm_stamp" 2>/dev/null; then
        read -r -a rm_launcher <<<"${TICK_RMRUN_LAUNCHER:-setsid nohup}"
        rm_have=1; [ "${#rm_launcher[@]}" -gt 0 ] || rm_have=0
        for rm_w in "${rm_launcher[@]}"; do command -v "$rm_w" >/dev/null 2>&1 || rm_have=0; done  # command -v with several operands passes if ANY exists
        if [ "$rm_have" = 1 ]; then
            if [ -n "${TICK_RMRUN_PROBE:-}" ]; then
                "${rm_launcher[@]}" bash "$TICK_RMRUN_PROBE" release rm-run "$rm_rel" </dev/null >>"$rm_dir/tick-rm-run.log" 2>&1 &
                rm_queue="$rm_queue,run"
            elif [ -n "$rm_anchor" ] && [ -f "$rm_cli" ]; then
                ( export JIRA_PROJECT_KEY="$rm_pk"; "${rm_launcher[@]}" node "$rm_cli" release rm-run "$rm_rel" </dev/null >>"$rm_dir/tick-rm-run.log" 2>&1 & )
                rm_queue="$rm_queue,run"
            fi
        fi
    fi
}
rf_stem="${console_doc##*/}"
rf_stem="${rf_stem%.md}"
rf_dir="$(pool_holds_file '')"
rf_dir="${rf_dir%/*}"
rf_files=0
[ -z "$rf_stem" ] || rf_files=1
if [ "$tick_fast" != 1 ] && [[ "$rm_rel" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    rm_cli="${TICK_RMQ_CLI:-${rm_anchor%/.git}/scripts/jira/dist/index.js}"
    rm_pk="$tick_project_key"
    rm_rc=0 rm_json=""
    if [ -n "${TICK_RMQ_PROBE:-}" ]; then
        rm_json="$(timeout -k 2 "$(tick_bound "${TICK_RMQ_TIMEOUT:-30}")" bash "$TICK_RMQ_PROBE" "$rm_rel" --json 2>/dev/null)" || rm_rc=$?  # gnu-ok: console kit is Linux-only; swallow-ok: the exit status is kept in rm_rc and read below
    elif [ -n "$rm_anchor" ] && [ -f "$rm_cli" ]; then
        rm_cttl="${TICK_RMQ_TTL:-$((tick_wait_gap + 60))}"; case "$rm_cttl" in '' | *[!0-9]*) rm_cttl=$((tick_wait_gap + 60)) ;; esac
        rm_ckey="" rm_cfile="" rm_chit=0
        if [ "$rm_cttl" -gt 0 ] && [ -n "${rm_root:-}" ]; then
            rm_cdir="$rm_root/$rm_rel"
            rm_ckey="$({ stat -L -c '%n %s %z' "$rm_cdir/events.jsonl" "$rm_cdir/operator.jsonl" "$rm_cdir/requests.jsonl" "$rm_cdir/rulings.jsonl" "$rm_cdir/lease.json" "$rm_cdir/release.json" "$rm_cli" "${HIMMEL_RELEASE_KEY_DIR:-${HOME:-/nonexistent}/.config/himmel/release}/$rm_rel.key" 2>&1; printf '%s %s %s %s' "$rm_cli" "$rm_pk" "$rm_rel" "${HIMMEL_RELEASE_STATE_DIR:-}"; } | cksum | tr ' ' -)"  # gnu-ok: Linux-only kit (stat -c)
            rm_cfile="${TICK_STATE_DIR:-${HOME:-/nonexistent}/.himmel/state}/tick-rm-state-$(printf '%s' "$rm_rel $rm_cli" | cksum | cut -d' ' -f1)"
            rm_cage="$(tick_cache_age "$rm_cfile")"
            if [ -n "$rm_cage" ] && [ "$rm_cage" -lt "$rm_cttl" ]; then
                { rm_cbody="$(<"$rm_cfile")"; } 2>/dev/null || rm_cbody=""  # swallow-ok: an unreadable cache file is a miss
                if [ "${rm_cbody%%$'\n'*}" = "$rm_ckey" ]; then
                    rm_cbody="${rm_cbody#*$'\n'}"
                    case "${rm_cbody%%$'\n'*}" in 0) rm_chit=1; rm_json="${rm_cbody#*$'\n'}" ;; esac
                fi
            fi
        fi
        if [ "$rm_chit" != 1 ]; then
            rm_json="$(JIRA_PROJECT_KEY="$rm_pk" timeout -k 2 "$(tick_bound "${TICK_RMQ_TIMEOUT:-30}")" node "$rm_cli" release state "$rm_rel" --json 2>/dev/null)" || rm_rc=$?  # gnu-ok: console kit is Linux-only; swallow-ok: the exit status is kept in rm_rc and read below
            if [ -n "$rm_cfile" ] && [ "$rm_rc" -eq 0 ] && [ -n "$rm_json" ]; then
                { printf '%s\n0\n%s\n' "$rm_ckey" "$rm_json" > "$rm_cfile.$$" && mv -f "$rm_cfile.$$" "$rm_cfile"; } 2>/dev/null || true  # swallow-ok: a cache that cannot be written is a miss next tick, never a failed tick
            fi
        fi
    else
        rm_rc=-1
    fi
    rm_n="" rm_age="" rm_lease="" rm_status="" rm_claimed="" rm_replay=""
    rm_got_blocked="" rm_got_refused="" rm_got_lists="" rm_have_blocked=0 rm_have_refused=0 rm_have_lists=0
    # exit 3 is the CLI's not-OK status and still prints the state
    if [ "$rm_rc" -eq 0 ] || [ "$rm_rc" -eq 3 ]; then
        # shellcheck disable=SC2016  # the python program is single-quoted on purpose
        rm_batch="$(printf '%s' "$rm_json" | python3 -I -c '
import datetime, json, os, re, sys, tempfile
out, stem, files = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
d = json.load(sys.stdin)
def summary():
    r = d["requests"]
    n = len(r["open"])
    age = 0
    if n and r.get("oldest_open"):
        t = datetime.datetime.fromisoformat(r["oldest_open"].replace("Z", "+00:00"))
        age = max(0, int((datetime.datetime.now(datetime.timezone.utc) - t).total_seconds() // 60))
    ls = d.get("lease")
    # an interrupted ruling a normal rm-run finishes (a blocked move is the chief repair, never a launch)
    replay = sum(1 for u in d.get("unfinished_rulings") or [] if isinstance(u, dict) and u.get("status") == "replay")
    # gone: the CLI proved the held lease owner process is absent on this host (owner_gone is literally true); the tick judges no pid itself
    lease = "free" if not ls or ls.get("released") else ("gone" if ls.get("owner_gone") is True else "held")
    return "%s %s %s %s %s %s" % (n, age, lease, d.get("status") or "UNKNOWN", len(r.get("claimed", [])), replay)
def blocked():
    clean = lambda s: re.sub(r"[^A-Za-z0-9._@-]", "_", s)
    u = d.get("unfinished_rulings", [])
    if (d.get("inputs") or {}).get("mirror") == "UNKNOWN" or not isinstance(u, list) or not all(isinstance(r, dict) and isinstance(r.get("key"), str) and r["key"] and isinstance(r.get("ruling"), str) and r["ruling"] for r in u):
        return "?"
    rows = sorted({"%s@%s" % (clean(r["key"]), clean(r["ruling"])) for r in u if r.get("status") == "blocked"})
    return "%d:%s" % (len(rows), ",".join(rows)) if rows else ""
def refused():
    asks = [a for a in d.get("refused_asks") or [] if isinstance(a, dict)]
    # one line per field: tabs, newlines and every other control character flatten to a space
    clean = lambda s: " ".join(re.sub(r"[\x00-\x1f\x7f]", " ", str(s)).split())
    if (d.get("inputs") or {}).get("mirror") == "UNKNOWN":
        try:
            os.remove(os.path.join(out, "release-state-%s.json" % stem))
        except FileNotFoundError:
            pass
        return ""
    os.makedirs(out, exist_ok=True)
    def put(name, text):
        fd, tmp = tempfile.mkstemp(dir=out, prefix="." + name + ".")
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.replace(tmp, os.path.join(out, name))
    flag = lambda a: {True: "1", False: "0"}.get(a.get("asks_operator"), "?")
    # key, ruling, reason, asks_operator, then the ground and the exact remedy (bounded); chief-wait reads these six columns and the four of an older tsv
    put("rm-refused-%s.tsv" % stem, "".join("%s\t%s\t%s\t%s\t%s\t%s\n" % (clean(a.get("key")), clean(a.get("ruling")), clean(a.get("reason"))[:400], flag(a), clean(a.get("ground", ""))[:80], clean(a.get("remedy", ""))[:600]) for a in asks))
    ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    put("release-state-%s.json" % stem, json.dumps({"ts": ts, "status": d.get("status"), "release": d.get("release"), "words_records": d.get("words_records") or [], "asks_operator_keys": d.get("asks_operator_keys") or []}) + "\n")
    if asks:
        return "%d:%s" % (len(asks), ",".join("%s@%s" % (clean(a.get("key")), clean(a.get("ruling"))) for a in asks if a.get("asks_operator") is True))
    return ""
def lists():
    clean = lambda s: re.sub(r"[^A-Za-z0-9._-]", "_", str(s))
    flat = lambda s: " ".join(re.sub(r"[\x00-\x1f\x7f]", " ", str(s)).split())
    def rows(name):
        v = d.get(name)
        return [r for r in v if isinstance(r, dict) and r.get("key")] if isinstance(v, list) else []
    p, c, a = rows("priority_review"), rows("chief_placements"), rows("asks_apart")
    os.makedirs(out, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=out, prefix=".rm-lists-%s.tsv." % stem)
    with os.fdopen(fd, "w") as f:
        f.write("".join("chief\t%s\t%s\t%s\t\t\n" % (clean(r["key"]), clean(r.get("ruling")), flat(r.get("reason", ""))[:300]) for r in c))
        f.write("".join("apart\t%s\t%s\t%s\t%s\t%s\n" % (clean(r["key"]), clean(r.get("ruling")), clean(r.get("version")), clean(r.get("parent")), clean(r.get("parent_version"))) for r in a))
    os.replace(tmp, os.path.join(out, "rm-lists-%s.tsv" % stem))
    return "%s %s %s" % ("%d:%s" % (len(p), clean(p[0]["key"])) if p else "-", "%d:%s" % (len(c), ",".join(clean(r["key"]) for r in c)) if c else "-", "%d:%s" % (len(a), ",".join(clean(r["key"]) for r in a)) if a else "-")
print("S " + summary())
if (d.get("status") or "UNKNOWN") == "OK":
    for tag, fn, needs_files in (("B", blocked, False), ("R", refused, True), ("L", lists, True)):
        if needs_files and not files:
            continue
        try:
            print(tag + " " + fn())
        except Exception:
            pass
' "$rf_dir" "$rf_stem" "$rf_files" 2>/dev/null)" || rm_batch=""  # swallow-ok: an unparseable state leaves the fields empty and the summary reads off
        while IFS= read -r rm_line; do
            case "${rm_line%% *}" in
                S) read -r rm_n rm_age rm_lease rm_status rm_claimed rm_replay <<< "${rm_line#S }" ;;
                B) rm_have_blocked=1; rm_got_blocked="${rm_line#B}"; rm_got_blocked="${rm_got_blocked# }" ;;
                R) rm_have_refused=1; rm_got_refused="${rm_line#R}"; rm_got_refused="${rm_got_refused# }" ;;
                L) rm_have_lists=1; rm_got_lists="${rm_line#L }" ;;
            esac
        done <<< "$rm_batch"
    fi
    [ "$rm_status" = OK ] || rm_n=""
    case "$rm_replay" in '' | *[!0-9]*) rm_replay=0 ;; esac
    case "$rm_n" in
        '' | *[!0-9]*)
            case "$rm_rc" in 124 | 137) rm_queue='?' ;; *) rm_queue=off ;; esac
            ;;
        0)
            rm_queue=0
            if [ "$rm_claimed" -ne 0 ] || [ "$rm_replay" -ne 0 ]; then
                rm_queue="0,0m"
                [ "$rm_claimed" -eq 0 ] || rm_queue="$rm_queue,claimed=$rm_claimed"
                [ "$rm_replay" -eq 0 ] || rm_queue="$rm_queue,replay=$rm_replay"
            fi
            [ "$rm_replay" -eq 0 ] || rm_launch_run
            ;;
        *)
            rm_queue="$rm_n,${rm_age}m"
            [ "$rm_claimed" -eq 0 ] || rm_queue="$rm_queue,claimed=$rm_claimed"
            [ "$rm_replay" -eq 0 ] || rm_queue="$rm_queue,replay=$rm_replay"
            rm_min="${TICK_RMRUN_MIN:-2}"
            case "$rm_min" in '' | *[!0-9]*) rm_min=2 ;; esac
            if [ "$rm_age" -ge "$rm_min" ] || [ "$rm_replay" -gt 0 ]; then rm_launch_run; fi
            ;;
    esac
fi

# rm-blocked=<n>:<KEY>@<ruling>,...: the unfinished rulings with status blocked, a move only a person repairs (no rm-run does). Sorted, so an
# unchanged set prints the same text on every tick; absent when none; ? when the tick cannot tell: the state read is not OK, the mirror input is
# UNKNOWN (the engine then lists every ruling as replay) or unfinished_rulings is not a list of rows with a key and a ruling id. A key row of wake-rules.tsv.
rm_blocked=""
if [ "$tick_fast" != 1 ] && [ -n "$rm_rel" ]; then
    rm_blocked='?'
    if [ "${rm_status:-}" = OK ] && [ "$rm_have_blocked" = 1 ]; then rm_blocked="$rm_got_blocked"; fi
fi

rm_refused=""
if [ "$tick_fast" != 1 ] && [ -n "$rf_stem" ]; then
    if [ "${rm_status:-}" = OK ]; then
        [ "$rm_have_refused" != 1 ] || rm_refused="$rm_got_refused"
    else
        rm -f "$rf_dir/release-state-$rf_stem.json" "$rf_dir/rm-refused-$rf_stem.tsv"
    fi
fi

prio_review="" chief_placed="" ask_apart=""
if [ -n "$rm_rel" ] && [ "${rm_status:-}" = OK ] && [ -n "$rf_stem" ]; then
    [ "$rm_have_lists" != 1 ] || read -r prio_review chief_placed ask_apart <<< "$rm_got_lists"
    [ "$prio_review" != - ] || prio_review=""
    [ "$chief_placed" != - ] || chief_placed=""
    [ "$ask_apart" != - ] || ask_apart=""
elif [ -n "$rf_stem" ]; then
    rm -f "$rf_dir/rm-lists-$rf_stem.tsv"
fi

unplaced_f="" serious_later=""
if [ -n "$rm_rel" ] && [ "${rm_status:-}" = OK ]; then
    up_state="$(mktemp "${TICK_TMPDIR:-${TMPDIR:-/tmp}}/tick-unplaced-state.XXXXXX" 2>/dev/null)" || up_state=""  # swallow-ok: no file leaves both fields off
    if [ -n "$up_state" ]; then
        printf '%s' "$rm_json" > "$up_state"
        up_sut="${TICK_UNPLACED_PROBE:-$HERE/intake-backfill.sh}"
        up_out="$(JIRA_PROJECT_KEY="$tick_project_key" timeout -k 2 "$(tick_bound 30)" bash "$up_sut" --unplaced --list --state "$up_state" --since-door 2>/dev/null)" || up_out=""  # gnu-ok: console kit is Linux-only; swallow-ok: a failed read leaves both fields off
        rm -f "$up_state"
        read -r unplaced_f serious_later < <(printf '%s\n' "$up_out" | python3 -I -c '
import re, sys
lines = sys.stdin.read().splitlines()
rows = [l.split("\t") for l in lines if "\t" in l]
rest = [l for l in lines if "\t" not in l]
m = re.fullmatch(r"pending=(\d+) legacy=(\d+) stale-label=(\d+) serious-later=(\d+)", rest[1]) if len(rest) == 2 else None
if not (m and re.fullmatch(r"\d+", rest[0])):
    print("- -")
    sys.exit(0)
new = int(rest[0])
p, lg, st, sl = (int(x) for x in m.groups())
tot = new + p + lg + st
u = "%d" % new + "".join(",%s=%d" % (k, v) for k, v in (("pending", p), ("legacy", lg), ("stale-label", st)) if v)
oldest = next((r[0] for r in rows if len(r) == 2 and r[1] == "serious-later" and re.fullmatch(r"[A-Z]+-\d+", r[0])), "")
print(u if tot else "-", ("%d:%s" % (sl, oldest) if oldest else "%d" % sl) if sl else "-")
' 2>/dev/null) || true  # swallow-ok: unreadable output leaves both fields off
        [ "$unplaced_f" != - ] || unplaced_f=""
        [ "$serious_later" != - ] || serious_later=""
    fi
fi

# held=<n>:<sig8> unfiled=<n> repair=off:<why>: the version repair's state, READ from release/<R>/repair-state.json, the one
# record `jira release repair --apply` (and `release repair-state`) writes; the tick writes no repair file. held= and
# unfiled= come from its held_keys (the held key count with the first 8 hex of held_signature) and unfiled, each elided
# at zero. repair=off:<why> shows while the repair cannot run: the record's reason when its state is off (unreviewed,
# mirror-unknown, bad-input, error), `lost` when its state is lost or a running record's owner is gone, else bad-input with
# no origin slug. A missing or unreadable record is first asked of the CLI (`release repair-state`, which publishes it).
# With the review marker (the record's reviewed_at), the OK state read above, no fence variable and no live owner, the tick
# launches ONE detached `jira release repair <R> --apply --repo <slug>` (output to repair-run.log) when the run signature
# (sha256 of the sorted leak set and the operator, requests, journal and mirror heads) differs from the record's signature,
# and no sooner than TICK_RMRUN_MIN_SECS after the log was last written. The run records its own launch and signature; the
# CLI clears the signature after an error or a capped run with progress. A run that died (state running, owner gone, or
# state lost) relaunches even on an unchanged signature, on a doubling backoff from max(TICK_RMRUN_MIN_SECS, 60) capped at
# 6 h, from the record's launched epoch and lost_count. Before each detached start the tick asks the CLI to record the attempt
# (`release repair-state <R> --attempt`, the one prepare step; the CLI stamps the record, the tick stamps nothing): the record's
# attempted epoch and attempts count time the next try on the same doubling backoff, so a launcher that never starts the CLI is
# retried at the gap, then at twice the gap, and an old append-only log mtime never re-launches it every tick; the start is skipped
# (repair=off:unavailable) when no attempt can be recorded, and repair=off:unread shows while no record can be read at all. The
# owner of a running record is live only when its pid still shows the recorded process identity (proc_tree_process_identity; a pid
# with no recorded identity, or one ps cannot read, is not live), checked before and apart from the review marker, so a first run
# that died before any review reads off:lost (the record's operator_command names the review-needed first apply; no launch without
# the marker). None of the fields is in chief-wait's key. Seams: TICK_REPAIR_PROBE (a script run in place of the CLI),
# TICK_REPAIR_STATE_PROBE (the read and the attempt), TICK_RMRUN_LAUNCHER.
held_summary="" unfiled_summary="" repair_summary=""
. "$HERE/../../lib/proc-tree.sh"
if [[ "$rm_rel" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] && [ -n "${rm_root:-}" ] && [ -d "$rm_root/$rm_rel" ]; then
    rp_dir="$rm_root/$rm_rel"
    rp_cli="${rm_anchor%/.git}/scripts/jira/dist/index.js"
    rp_read() { # one TAB-separated line: state reason reviewed signature launched lost_count pid held sig8 unfiled attempted attempts identity ('-' for none); nothing when the record is unreadable
        # shellcheck disable=SC2016  # the python program is single-quoted on purpose
        python3 -I -c '
import json, re, sys
try:
    d = json.load(open(sys.argv[1]))
    assert d["state"] in ("off", "idle", "running", "held", "lost")
    keys, hs, un, k = d["held_keys"], d["held_signature"], d["unfiled"], d["lost_count"]
    assert isinstance(keys, list) and type(un) is int and un >= 0 and type(k) is int and k >= 0
    sig = d["signature"]; assert isinstance(sig, str)
    why = re.sub(r"[^a-z-]", "", d["reason"] or "") or "-"
    held_ok = isinstance(hs, str) and re.fullmatch(r"[0-9a-f]{64}", hs) is not None
    num = lambda v: str(v) if type(v) is int and v >= 0 else "-"
    ident = d.get("pid_identity")
    ident = ident if isinstance(ident, str) and ident and not re.search(r"[\t\r\n]", ident) else "-"
    att = d.get("attempts", 0)
    att = att if type(att) is int and 0 <= att <= 64 else 0
    print("\t".join(str(v) for v in (d["state"], why, 1 if d["reviewed_at"] else 0, sig or "-", num(d["launched"]), k, num(d["pid"]),
          len(set(keys)) if held_ok else 0, hs[:8] if held_ok else "-", un if held_ok else 0, num(d.get("attempted")), att, ident)))
except Exception:
    pass
' "$rp_dir/repair-state.json" 2>/dev/null
    }
    rp_line="$(rp_read)" || rp_line=""  # swallow-ok: an unreadable record is asked of the CLI below
    if [ -z "$rp_line" ]; then
        if [ -n "${TICK_REPAIR_STATE_PROBE:-}" ]; then
            JIRA_PROJECT_KEY="$rm_pk" timeout -k 2 "$(tick_bound "${TICK_RMQ_TIMEOUT:-30}")" bash "$TICK_REPAIR_STATE_PROBE" release repair-state "$rm_rel" --json >/dev/null 2>&1 || true  # swallow-ok: no record reads as no field
        elif [ -n "${rm_anchor:-}" ] && [ -f "$rp_cli" ]; then
            JIRA_PROJECT_KEY="$rm_pk" timeout -k 2 "$(tick_bound "${TICK_RMQ_TIMEOUT:-30}")" node "$rp_cli" release repair-state "$rm_rel" --json >/dev/null 2>&1 || true  # swallow-ok: no record reads as no field
        fi
        rp_line="$(rp_read)" || rp_line=""  # swallow-ok: still unreadable shows no repair field
    fi
    rp_state="" rp_reason="" rp_marker=0 rp_rsig="" rp_E="" rp_k=0 rp_pid="" rp_held="" rp_sig8="" rp_unf="" rp_att="" rp_attn=0 rp_ident="" rp_unread=0
    if [ -n "$rp_line" ]; then
        IFS=$'\t' read -r rp_state rp_reason rp_marker rp_rsig rp_E rp_k rp_pid rp_held rp_sig8 rp_unf rp_att rp_attn rp_ident <<<"$rp_line"
        [ "$rp_reason" != - ] || rp_reason=""
        [ "$rp_rsig" != - ] || rp_rsig=""
        [ "$rp_E" != - ] || rp_E=""
        [ "$rp_pid" != - ] || rp_pid=""
        [ "$rp_att" != - ] || rp_att=""
        [ "$rp_ident" != - ] || rp_ident=""
        case "${rp_held:-}" in '' | *[!0-9]* | 0) ;; *) held_summary="$rp_held:$rp_sig8" ;; esac
        case "${rp_unf:-}" in '' | *[!0-9]* | 0) ;; *) unfiled_summary="$rp_unf" ;; esac
    fi
    rp_why=""
    case "$rp_state" in
        off) rp_why="${rp_reason:-error}" ;;
        lost) rp_why=lost ;;
        '') rp_unread=1 ;;
    esac
    [ "$rp_unread" = 0 ] || rp_why=unread
    # The owner and the lost-launch rule are reads of the record and the process table, so a fenced tick shows the field too, and they
    # do not wait for the review marker: a first run that died before any review is a failure to show, not a quiet pre-review state.
    rp_busy=0 rp_lost=0 rp_k2=0 rp_wait=0 rp_now=0 rp_gap=600 rp_att_ok=1
    rp_owner() { # <pid> <recorded identity>: live only when the pid still shows that identity; dead when absent or another process; else unknown
        local pid="$1" ident="$2" arc=0 cur=""
        proc_tree_process_alive "$pid" || arc=$?
        if [ "$arc" = 1 ]; then echo dead; return; fi
        if [ -z "$ident" ]; then echo unknown; return; fi
        cur="$(proc_tree_process_identity "$pid" 2>/dev/null)" || cur=""  # swallow-ok: an unreadable identity is unknown below
        if [ -z "$cur" ]; then echo unknown; return; fi
        if [ "$cur" = "$ident" ]; then echo live; else echo dead; fi
    }
    if [ -n "$rp_state" ]; then
        rp_now="$(date +%s)"
        rp_gap="${TICK_RMRUN_MIN_SECS:-600}"
        case "$rp_gap" in '' | *[!0-9]*) rp_gap=600 ;; esac
        rp_gap=$((10#$rp_gap))
        rp_base=$rp_gap; [ "$rp_base" -ge 60 ] || rp_base=60
        rp_cap=21600; [ "$rp_cap" -ge "$rp_base" ] || rp_cap=$rp_base
        if [ "$rp_state" = running ]; then
            # live(pid): the recorded process identity, and a launch since boot
            rp_live=0
            case "$rp_pid" in
                '' | *[!0-9]*) ;;
                *)
                    if [ "$(rp_owner "$rp_pid" "$rp_ident")" = live ]; then
                        rp_live=1
                        rp_btime="$(awk '$1 == "btime" { print $2 }' /proc/stat 2>/dev/null)" || rp_btime=""  # swallow-ok: an unreadable btime passes the boot half
                        if [[ "$rp_btime" =~ ^[0-9]+$ ]] && [[ "$rp_E" =~ ^[0-9]+$ ]] && [ "$rp_E" -lt "$rp_btime" ]; then rp_live=0; fi
                    fi
                    ;;
            esac
            if [ "$rp_live" = 1 ]; then rp_busy=1; else rp_lost=1; rp_why=lost; fi
        elif [ "$rp_state" = lost ]; then
            rp_lost=1
        fi
        if [ "$rp_lost" = 1 ] && [[ "$rp_E" =~ ^[0-9]+$ ]] && [ "$rp_E" -le "$rp_now" ]; then
            rp_k2=$((rp_k + 1))
            rp_wait=$rp_base rp_i=1
            while [ "$rp_i" -lt "$rp_k2" ] && [ "$rp_wait" -lt "$rp_cap" ]; do rp_wait=$((rp_wait * 2)); rp_i=$((rp_i + 1)); done
            [ "$rp_wait" -le "$rp_cap" ] || rp_wait=$rp_cap
        fi
        # The attempt clock: attempts the CLI recorded since a run began double the wait from the gap, capped as the lost backoff is; an
        # attempt time in the future (a bad clock) never stalls.
        if [ "${rp_attn:-0}" -ge 1 ] && [[ "$rp_att" =~ ^[0-9]+$ ]] && [ "$rp_att" -le "$rp_now" ]; then
            rp_aw=$rp_base rp_i=1
            while [ "$rp_i" -lt "$rp_attn" ] && [ "$rp_aw" -lt "$rp_cap" ]; do rp_aw=$((rp_aw * 2)); rp_i=$((rp_i + 1)); done
            [ "$rp_aw" -le "$rp_cap" ] || rp_aw=$rp_cap
            [ $((rp_now - rp_att)) -ge "$rp_aw" ] || rp_att_ok=0
        fi
    fi
    if [ "$rp_marker" = 1 ] && [ "${rm_status:-}" = OK ]; then
        rp_url="$( . "$HERE/../../lib/git-clean.sh" && git_env_scrub && git -C "$REPO" remote get-url origin 2>/dev/null)" || rp_url=""  # swallow-ok: no origin reads as bad-input below
        rp_slug="$(printf '%s' "$rp_url" | sed -E 's#(\.git)?/?$##; s#^.*[:/]([^:/]+/[^:/]+)$#\1#')"
        [[ "$rp_slug" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || rp_slug=""
        if [ -z "$rp_slug" ]; then
            [ -n "$rp_why" ] || rp_why='bad-input'
        elif [ "${HIMMEL_CONSOLE_LEG:-}" != 1 ] && [ "${HIMMEL_RELEASE_MANAGER:-}" != 1 ]; then
            rp_log_age=999999999
            if [ -e "$rp_dir/repair-run.log" ]; then
                rp_log_m="$(stat -c %Y "$rp_dir/repair-run.log" 2>/dev/null)" || rp_log_m=""  # gnu-ok: console kit is Linux-only; swallow-ok: an unreadable log reads old
                case "$rp_log_m" in '' | *[!0-9]*) ;; *) rp_log_age=$(( $(date +%s) - rp_log_m )) ;; esac
            fi
            # shellcheck disable=SC2016  # the python program is single-quoted on purpose
            rp_sig="$(printf '%s' "$rm_json" | python3 -I -c '
import hashlib, json, sys
d = json.load(sys.stdin)
l, h = d["leaks"], d["heads"]
leaks = sorted(set(l.get("unauthorized", []) + l.get("ruled_in_non_member", [])))
try:
    j = hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest()
except OSError:
    j = ""
rows = ["leak=" + k for k in leaks] + ["operator=" + str(h["operator"]), "requests=" + str(h["requests"]), "journal=" + j, "mirror=" + str(h["mirror"])]
print(hashlib.sha256("\n".join(rows).encode()).hexdigest())
' "${HIMMEL_VERSION_WRITES:-$rm_root/version-writes.jsonl}" 2>/dev/null)" || rp_sig=""  # swallow-ok: an unreadable state computes no signature, so nothing launches
            if [ "$rp_busy" = 0 ] && [ -n "$rp_sig" ] && [ "$rp_log_age" -ge "$rp_gap" ] && [ "$rp_att_ok" = 1 ] \
                && { [ "$rp_sig" != "$rp_rsig" ] || [ "$rp_lost" = 1 ]; } \
                && { [ "$rp_k2" = 0 ] || [ $((rp_now - rp_E)) -ge "$rp_wait" ]; }; then
                read -r -a rp_launcher <<<"${TICK_RMRUN_LAUNCHER:-setsid nohup}"
                rp_have=1; [ "${#rp_launcher[@]}" -gt 0 ] || rp_have=0
                for rp_w in "${rp_launcher[@]}"; do command -v "$rp_w" >/dev/null 2>&1 || rp_have=0; done  # command -v with several operands passes if ANY exists
                rp_prep=0
                if [ "$rp_have" = 1 ] && { [ -n "${TICK_REPAIR_PROBE:-}" ] || { [ -n "$rm_anchor" ] && [ -f "$rp_cli" ]; }; }; then
                    # The CLI records the attempt (time and count) before the detached start, and the run writes its own launch stamp and
                    # signature (repair-state.json); the tick writes no repair file. No recorded attempt, no start.
                    if [ -n "${TICK_REPAIR_STATE_PROBE:-}" ]; then
                        JIRA_PROJECT_KEY="$rm_pk" timeout -k 2 "$(tick_bound "${TICK_RMQ_TIMEOUT:-30}")" bash "$TICK_REPAIR_STATE_PROBE" release repair-state "$rm_rel" --attempt --repo "$rp_slug" --json >/dev/null 2>&1 && rp_prep=1
                    elif [ -n "${TICK_REPAIR_PROBE:-}" ]; then
                        :  # a stand-in repair with no state probe has no CLI to record the attempt: nothing starts
                    elif JIRA_PROJECT_KEY="$rm_pk" timeout -k 2 "$(tick_bound "${TICK_RMQ_TIMEOUT:-30}")" node "$rp_cli" release repair-state "$rm_rel" --attempt --repo "$rp_slug" --json >/dev/null 2>&1; then  # swallow-ok: a refused attempt starts nothing and reads unavailable
                        rp_prep=1
                    fi
                fi
                if [ "$rp_prep" = 1 ]; then
                    if [ -n "${TICK_REPAIR_PROBE:-}" ]; then
                        ( JIRA_PROJECT_KEY="$rm_pk" "${rp_launcher[@]}" bash "$TICK_REPAIR_PROBE" release repair "$rm_rel" --apply --repo "$rp_slug" </dev/null >>"$rp_dir/repair-run.log" 2>&1 & )
                    else
                        ( JIRA_PROJECT_KEY="$rm_pk" "${rp_launcher[@]}" node "$rp_cli" release repair "$rm_rel" --apply --repo "$rp_slug" </dev/null >>"$rp_dir/repair-run.log" 2>&1 & )
                    fi
                elif [ -z "$rp_why" ]; then
                    rp_why=unavailable
                fi
            fi
        fi
    fi
    [ -z "$rp_why" ] || repair_summary="off:$rp_why"
fi

# dbot=<merged>/<skipped>[,err][,run]: with DEPENDABOT_AUTOLAND=on (default off) the
# tick launches ONE detached `dependabot-go.sh --sweep` per TICK_DBOT_MIN_SECS (default 900),
# under flock so sweeps never overlap; the sweep judges each green dependency-only Dependabot
# PR and merges it at the judged head behind its guards. The counts are the previous sweep's,
# read from its log; a sweep that failed after it shows err, its output kept in tick-dbot-*.err.
# Off, the field is absent.
dbot_summary=""
if [ "${DEPENDABOT_AUTOLAND:-off}" = on ] && [ -f "$REPO/scripts/cr/dependabot-go.sh" ]; then
    dbot_dir="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"
    dbot_base="$dbot_dir/tick-dbot-$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)"
    dbot_summary="$(sed -n 's/^dependabot-go sweep: merged=\([0-9]*\) skipped=\([0-9]*\)$/\1\/\2/p' "$dbot_base.log" 2>/dev/null | tail -n 1)"  # swallow-ok: no log yet reads none
    [ -n "$dbot_summary" ] || dbot_summary=none
    [ "$dbot_base.err" -nt "$dbot_base.log" ] && dbot_summary="$dbot_summary,err"
    dbot_gap="${TICK_DBOT_MIN_SECS:-900}"
    case "$dbot_gap" in '' | *[!0-9]*) dbot_gap=900 ;; esac
    dbot_age=999999999
    if [ -e "$dbot_base.stamp" ]; then
        dbot_m="$(stat -c %Y "$dbot_base.stamp" 2>/dev/null)" || dbot_m=""  # gnu-ok: console kit is Linux-only; swallow-ok: an unreadable stamp reads old
        case "$dbot_m" in '' | *[!0-9]*) ;; *) dbot_age=$(( $(date +%s) - dbot_m )) ;; esac
    fi
    if [ "$dbot_age" -ge "$dbot_gap" ] && mkdir -p "$dbot_dir" 2>/dev/null && touch "$dbot_base.stamp" 2>/dev/null; then
        dbot_tmp="$dbot_base.log.$$"
        # a running sweep holds the lock (75), so this launch is a no-op that keeps the last log
        # tick_detach, so the tick is never the sweep's parent and never reaps (or times) it
        # shellcheck disable=SC2016  # $1..$3 expand in the inner shell, not here
        tick_detach bash -c 'cd "$1" || exit 0; setsid nohup flock -n -E 75 "$2.lock" bash "$1/scripts/cr/dependabot-go.sh" --sweep >"$3" 2>&1; case $? in 0) mv -f "$3" "$2.log" ;; 75) rm -f "$3" ;; *) mv -f "$3" "$2.err" ;; esac' _ "$REPO" "$dbot_base" "$dbot_tmp" >/dev/null  # prim-ok: Linux-only nonblocking lock; a per-pid tmp log, and only the tick reads the log
        dbot_summary="$dbot_summary,run"
    fi
fi

# pool-stale=<n>:<KEY>,... and residual-unversioned=<n>:<KEY>,...: the Jira mirror
# plus one batched gh read, only when a disposition names a PR. skip = no doc or mirror.
pool_holds_f=""
pool_stale=skip
pool_changed=skip
residual_unversioned=skip
if [ -n "$console_doc" ] && [ -f "$console_doc" ] && [ -d "$nd_mirror" ]; then
    ph_args=(--pool-holds --doc "$console_doc" --repo "$pr_repo" --mirror "$nd_mirror")
    [ -z "$WORKERS" ] || ph_args+=(--workers "$WORKERS")
    [ -z "$WORKERS_FROM" ] || ph_args+=(--workers-from "$WORKERS_FROM")
    ph_tsv=""
    if [ -z "${pr_read_failed:-}" ]; then
        ph_tsv="$(mktemp "${TICK_TMPDIR:-${TMPDIR:-/tmp}}/tick-holds-prs.XXXXXX" 2>/dev/null)" || ph_tsv=""  # swallow-ok: no file reads the open-PR list as missing, so done: wakes read unchecked
        if [ -n "$ph_tsv" ] && printf '%s\n' "$pr_out" > "$ph_tsv"; then ph_args+=(--open-prs "$ph_tsv"); fi
    fi
    ps_out="$(pool_stale_serialized "$console_doc" "$pr_repo" "$(pool_stale_file "$console_doc" "$nd_mirror")" "${ph_args[@]}")"
    [ -z "$ph_tsv" ] || rm -f "$ph_tsv"
    pool_holds_f="$(printf '%s\n' "$ps_out" | sed -n 's/^pool-holds=//p')"
    case "$pool_holds_f" in off:*) ;; *) pool_holds_f="" ;; esac
    pool_stale="$(printf '%s\n' "$ps_out" | sed -n 's/^pool-stale=//p')"; [ -n "$pool_stale" ] || pool_stale=skip
    pool_changed="$(printf '%s\n' "$ps_out" | sed -n 's/^pool-changed=//p')"; [ -n "$pool_changed" ] || pool_changed=skip
    residual_unversioned="$(printf '%s\n' "$ps_out" | sed -n 's/^residual-unversioned=//p')"; [ -n "$residual_unversioned" ] || residual_unversioned=skip
fi

held_hi_read() {
    python3 -I - "$1" "$2" "${TICK_HELD_OLD_DAYS:-30}" <<'PY'
import datetime, os, re, sys
rows = open(sys.argv[1], errors='replace').read().splitlines()
if any(l.startswith(('# quota-pause ', '# gh-stall ')) for l in rows):
    print('?')
    sys.exit(0)
mirror, old = sys.argv[2], int(sys.argv[3]) if sys.argv[3].isdecimal() else 30
RANK = {'Highest': 0, 'Blocker': 0, 'Critical': 0, 'High': 1, 'Medium': 2, 'Low': 3, 'Lowest': 4}
now = datetime.datetime.now(datetime.timezone.utc)
held = {}
for line in rows:
    m = re.match(r'NEEDS-CHIEF-NOTE ([A-Z][A-Z0-9]*-\d+): (no readable scope|merged PR )', line)
    if not m or m[1] in held:
        continue
    key, cls = m[1], 'no-scope' if m[2] == 'no readable scope' else 'merged-no-remainder'
    try:
        fm = re.match(r'---\n(.*?)\n---\n', open(os.path.join(mirror, key + '.md'), encoding='utf-8').read(), re.S)[1]
    except (OSError, UnicodeError, TypeError):
        fm = None
    prio, age, vers, labels = '?', None, [], []
    if fm is not None:
        def val(name):
            got = re.search(r'^%s: (.*)$' % name, fm, re.M)
            return got[1] if got else ''
        prio = val('priority').strip('"') or '?'
        labels = re.findall(r'"([^"]+)"', val('labels'))
        vers = re.findall(r'"([^"]+)"', val('fixVersions'))
        try:
            age = (now - datetime.datetime.strptime(val('created').strip('"'), '%Y-%m-%dT%H:%M:%S.%f%z')).days
        except ValueError:
            age = None
    rank = RANK.get(prio, 5)
    if fm is None or rank <= 1 or 'operator-directed' in labels or (vers and age is not None and age >= old):
        text = '# held-hi %s %s prio=%s age=%sd ver=%s' % (
            key, cls, prio.replace(' ', '_'), '?' if age is None else age, ','.join(v.replace(' ', '_') for v in vers) or '-')
        held[key] = ((rank, -(age or 0), key), text)
order = sorted(held, key=lambda k: held[k][0])
print(','.join(order))
for key in order:
    print(held[key][1])
PY
}

close_cand_py="$(cat <<'PY'
import re, subprocess, sys
rows, repo, lib = sys.argv[1:4]
sys.path.insert(0, lib)
from pr_remainder import coverage_done
blocks = {}
for line in open(rows, errors='replace'):
    m = re.match(r'# disposition ([A-Z][A-Z0-9]*-\d+) blocker ([^;\n]+)', line)
    if not m:
        continue
    for b, status in re.findall(r'([A-Z][A-Z0-9]*-\d+) \(([^)]*)\)', m[2]):
        if status.split(',')[0] == 'To Do':
            blocks.setdefault(b, []).append(m[1])
for b in list(blocks)[:20]:
    log = subprocess.run(['git', '-C', repo, 'log', 'origin/main', '--since=60.days', '-E', '--grep=%s([^0-9]|$)' % b,
                          '--format=%H%x00%B%x01'], capture_output=True, text=True, errors='replace', timeout=20)
    if log.returncode:
        continue
    for record in log.stdout.split('\x01'):
        sha, _, body = record.strip('\n').partition('\x00')
        if sha and coverage_done(body, b):
            print('# close-candidate %s blocks %s done-in %s' % (b, ','.join(blocks[b]), sha[:7]))
            break
PY
)"

# The pool snapshot classifies every version ticket: 140 s on a 23-worker fleet,
# longer than the waiter's whole tick budget. It runs detached under flock, at most once per
# TICK_POOL_MIN_SECS (default 600), and the tick waits TICK_POOL_WAIT seconds (default 10)
# for it; the counts come from the newest snapshot younger than TICK_POOL_TTL (default 1800),
# else ?. The chief's current pool-disposition lines are read on every tick.
pool_summary=skip
intake_summary=skip
intake_age=""
intake_age_first=0
pool_parked_n=""
pool_owed_n=""
pool_unheld=""
pool_blocked=""
pool_chiefsign=""
pool_rowsstale=""
pool_free=""
held_hi=""
held_hi_lines=""
close_cand=""
close_cand_lines=""
queue_lines=$'# queue-head\tunavailable\tno-doc'
[ -z "$console_doc" ] || [ ! -f "$console_doc" ] || [ -d "$nd_mirror" ] || queue_lines=$'# queue-head\tunavailable\tno-mirror'
if [ -n "$console_doc" ] && [ -f "$console_doc" ] && [ -d "$nd_mirror" ]; then
    pool_summary='?'
    held_hi='?'
    pd_dir="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"
    pd_base="$pd_dir/tick-pool-$(printf '%s\n%s' "$console_doc" "$nd_mirror" | cksum | cut -d' ' -f1)"
    pd_age=999999999
    pd_m="$(stat -c %Y "$pd_base.rows" 2>/dev/null)" || pd_m=""  # gnu-ok: chief kit is Linux-only; swallow-ok: no snapshot reads old
    case "$pd_m" in '' | *[!0-9]*) ;; *) pd_age=$(( $(date +%s) - pd_m )) ;; esac
    pd_gap="${TICK_POOL_MIN_SECS:-600}"; case "$pd_gap" in '' | *[!0-9]*) pd_gap=600 ;; esac
    pd_skip_max="${TICK_POOL_MAX_SKIP_SECS:-1800}"; case "$pd_skip_max" in '' | *[!0-9]*) pd_skip_max=1800 ;; esac
    pd_state="${TICKET_STATUS_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"
    pd_ledger="${HIMMEL_ADMISSIONS_LEDGER:-$(handover_root 2>/dev/null)/admissions-ledger.jsonl}"  # swallow-ok: no handover root reads an absent ledger
    pd_stat="$(stat -c '%n %Y %s' "$console_doc" ${WORKERS_FROM:+"$WORKERS_FROM"} "${nd_mirror%/}.versions.tsv" "$pd_state/status-events.jsonl" "$pd_ledger" "$pd_state"/workers/* 2>/dev/null | cksum | cut -d' ' -f1)"  # gnu-ok: chief kit is Linux-only; swallow-ok: an absent input is simply missing from the sum
    pd_fp="$(sed -n 's/.*"lastSync" *: *"\([^"]*\)".*/\1/p' "$nd_mirror/.cursor.json" 2>/dev/null | head -n 1)|$pd_stat|$(printf '%s' "$owner_keys" | cksum | cut -d' ' -f1)|queue=1"  # swallow-ok: an unreadable cursor reads empty and changes the fingerprint
    pd_fp_m="$(stat -c %Y "$pd_base.fp" 2>/dev/null)" || pd_fp_m=""  # gnu-ok: chief kit is Linux-only; swallow-ok: no fingerprint reads as none
    case "$pd_fp_m" in '' | *[!0-9]*) pd_fp_m=0 ;; esac
    if [ "$pd_age" -ge "$pd_gap" ] && [ -f "$pd_base.rows" ] && [ -f "$pd_base.fp" ] && [ $(( $(date +%s) - pd_fp_m )) -lt "$pd_skip_max" ] \
        && read -r pd_fp_old < "$pd_base.fp" && [ "$pd_fp_old" = "$pd_fp" ] && touch "$pd_base.rows" 2>/dev/null; then
        pd_age=0
    fi
    if [ "$pd_age" -ge "$pd_gap" ] && mkdir -p "$pd_dir" 2>/dev/null; then
        pd_args=(--dispositions --top 1000 --doc "$console_doc" --owners "$leg_owner_keys" --queue)
        [ -z "$WORKERS_FROM" ] || pd_args+=(--workers-from "$WORKERS_FROM")
        # setsid: the waiter's timeout kills the tick's process group, never the snapshot.
        # A running snapshot holds the lock, so this launch exits at once.
        # shellcheck disable=SC2016  # the inner script expands its own positional arguments
        pd_script='cc="${2%.rows}.closecand"; if timeout -k 2 300 bash "$1" "${@:7}" >"$2.$$" 2>/dev/null && rm -f "$cc" && mv -f "$2.$$" "$2"; then printf "%s\n" "$3" >"${2%.rows}.fp"; timeout -k 2 60 python3 -I -c "$4" "$2" "$5" "$6" >"$cc.$$" 2>/dev/null && mv -f "$cc.$$" "$cc"; rm -f "$cc.$$"; fi; rm -f "$2.$$"'
        pd_pid="$(tick_detach setsid -w flock -n -E 75 "$pd_base.lock" bash -c "$pd_script" _ "$HERE/next-dispatchable.sh" "$pd_base.rows" "$pd_fp" "$close_cand_py" "$pr_repo" "$HERE/../../lib" "${pd_args[@]}")"  # prim-ok: nonblocking lock, a per-pid tmp file, only the tick reads the snapshot; gnu-ok: chief kit is Linux-only
        pd_wait="${TICK_POOL_WAIT:-10}"; case "$pd_wait" in '' | *[!0-9]*) pd_wait=10 ;; esac
        pd_wait="$(tick_bound "$pd_wait")"
        tick_now_s  # the poll forks only its sleep
        pd_end=$(( tick_now + pd_wait ))
        while kill -0 "$pd_pid" 2>/dev/null && [ "$tick_now" -lt "$pd_end" ]; do sleep 0.25; tick_now_s; done
        pd_m="$(stat -c %Y "$pd_base.rows" 2>/dev/null)" || pd_m=""  # gnu-ok: chief kit is Linux-only; swallow-ok: no snapshot reads old
        case "$pd_m" in '' | *[!0-9]*) ;; *) pd_age=$(( $(date +%s) - pd_m )) ;; esac
    fi
    pd_ttl="${TICK_POOL_TTL:-1800}"; case "$pd_ttl" in '' | *[!0-9]*) pd_ttl=1800 ;; esac
    if [ ! -f "$pd_base.rows" ]; then
        queue_lines=$'# queue-head\tunavailable\tno-snapshot'
    elif [ "$pd_age" -ge "$pd_ttl" ]; then
        queue_lines=$'# queue-head\tunavailable\tsnapshot-stale'
    elif grep -q -E '^# (quota-pause|gh-stall) ' "$pd_base.rows" 2>/dev/null; then
        queue_lines=$'# queue-head\tunavailable\tpaused'
    else
        queue_lines="$(grep -E $'^# queue(-head)?\t' "$pd_base.rows" 2>/dev/null)" || queue_lines=$'# queue-head\tunavailable\tno-queue'  # swallow-ok: no queue line is the no-queue reason
    fi
    if [ "$pd_age" -lt "$pd_ttl" ]; then
        pd_summary="$(pool_dispositions "$console_doc" < "$pd_base.rows")"
        pool_summary="$(printf '%s\n' "$pd_summary" | sed -n 's/^# pool-counts //p')"
        [ -n "$pool_summary" ] || pool_summary='?'
        pool_blocked='?'; pool_chiefsign='?'; pool_rowsstale='?'
        if hh_out="$(held_hi_read "$pd_base.rows" "$nd_mirror")"; then
            held_hi="${hh_out%%$'\n'*}"
            case "$hh_out" in *$'\n'*) held_hi_lines="${hh_out#*$'\n'}" ;; esac
        fi
        case "$pool_summary" in
            [0-9]*/*)
                pd_rd_line="$(printf '%s\n' "$pd_summary" | sed -n 's/^# readiness [^ ][^ ]* \(blocked=[0-9][0-9]* chief-sign=[0-9][0-9]*\(:[0-9][0-9]*[mh]\)\{0,1\} rows-stale=[0-9][0-9]*\)$/\1/p' | head -n 1)"  # swallow-ok: no readiness line reads ?
                if [ -n "$pd_rd_line" ]; then
                    read -r pool_blocked pool_chiefsign pool_rowsstale <<< "$pd_rd_line"
                    pool_blocked="${pool_blocked#blocked=}"; pool_chiefsign="${pool_chiefsign#chief-sign=}"; pool_rowsstale="${pool_rowsstale#rows-stale=}"
                fi
                pool_parked_n="$(printf '%s\n' "$pd_summary" | grep -c '^# pool-parked ' || true)"  # swallow-ok: grep -c prints 0 and exits 1 on no match
                pool_owed_n="$(printf '%s\n' "$pd_summary" | grep -c '^# pool-chief-owed ' || true)"  # swallow-ok: grep -c prints 0 and exits 1 on no match
                pool_free=$(( $(printf '%s\n' "$pd_summary" | grep -c '^# pool-dispatchable ' || true) - pool_parked_n ))  # swallow-ok: grep -c prints 0 and exits 1 on no match
                [ "$pool_parked_n" -gt 0 ] || { pool_parked_n=""; pool_owed_n=""; }
                [ -z "$pool_owed_n" ] || [ "$pool_owed_n" -gt 0 ] || pool_owed_n=""
                pool_unheld="$(printf '%s\n' "$pd_summary" | sed -n 's/^pool-unheld=//p' | head -n 1)"
                ;;
        esac
        # INTAKE=<n>: versionless operator work the pool cannot list, from the snapshot's `# intake` line
        intake_summary="$(sed -n 's/^# intake \([0-9][0-9]*\)[ :].*/\1/p' "$pd_base.rows" | head -n 1)"  # swallow-ok: no line reads 0
        [ -n "$intake_summary" ] || intake_summary=0
        if [ "$intake_summary" -gt 0 ] && [ -n "$root" ]; then
            ia_now="$(date +%s)"
            for ia_file in "$root"/inbox/*.wait.intake; do
                [ -f "$ia_file" ] && [ -r "$ia_file" ] || continue
                ia_first="$(sed -n 1p "$ia_file")"
                case "$ia_first" in ''|*[!0-9]*) continue ;; esac
                [ "${#ia_first}" -le 18 ] || continue
                [ "$((10#$ia_first))" -le "$ia_now" ] || continue
                [ -n "$intake_age" ] && [ "$((10#$ia_first))" -ge "$intake_age_first" ] && continue
                intake_age_first="$((10#$ia_first))"
                intake_age="$(( (ia_now - intake_age_first) / 3600 ))h"
            done
        fi
    fi
    if [ -r "$pd_base.closecand" ]; then
        close_cand_lines="$(grep '^# close-candidate ' "$pd_base.closecand")"
        close_cand="$(printf '%s\n' "$close_cand_lines" | awk 'NF { print $3 }' | paste -sd, -)"
    fi
fi

# the board fingerprint -- what the board file (<doc stem>.board.json) shows that the
# chief authors or a tick already reads: worker locks, worker tails, open PRs, and
# the queue:, last GO:, epics: and decisions: lines. Not the doc mtime (every
# Results bullet bumps that). board.mjs embeds this exact value via --emit-fp.
board_fp=""
board_summary=skip
if [ -n "$console_doc" ] && [ -f "$console_doc" ]; then
    board_queue="$(grep -m1 '^queue:' "$console_doc" 2>/dev/null)" || board_queue=""
    board_lastgo="$(grep -m1 '^last GO:' "$console_doc" 2>/dev/null)" || board_lastgo=""
    board_epics="$(grep -m1 '^epics:' "$console_doc" 2>/dev/null)" || board_epics=""
    board_decisions="$(grep -m1 '^decisions:' "$console_doc" 2>/dev/null)" || board_decisions=""
    board_ranked="$(printf '%s\n' "$queue_lines" | awk -F '\t' '$1 == "# queue-head" { print; next } { print $2 "\t" $3 "\t" $4 "\t" $5 }')"
    board_fp="$(printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' "$legs_summary" "$tails_summary" "$prs" "$board_queue" "$board_lastgo" "$board_epics" "$board_decisions" "$board_ranked" | sha256sum | cut -c1-16)"
    board_file="${console_doc%.md}.board.json"
    if [ ! -f "$board_file" ]; then
        board_summary=MISSING
    else
        board_have="$(sed -n 's/^ *"board_fp": "\([0-9a-f]*\)".*/\1/p' "$board_file" 2>/dev/null | head -n 1)"
        if [ -n "$board_have" ] && [ "$board_have" = "$board_fp" ]; then
            board_summary=ok
        else
            board_mtime="$(stat -c %Y "$board_file" 2>/dev/null)" || board_mtime=""  # gnu-ok: console kit is Linux-only
            board_age=0
            case "$board_mtime" in ''|*[!0-9]*) ;; *) board_age=$(( $(date +%s) - board_mtime )) ;; esac
            [ "$board_age" -ge 0 ] || board_age=0
            if [ "$board_age" -ge 172800 ]; then board_summary="STALE:$((board_age / 86400))d"
            elif [ "$board_age" -ge 3600 ]; then board_summary="STALE:$((board_age / 3600))h"
            else board_summary="STALE:$((board_age / 60))m"; fi
        fi
    fi
    if [ "${TICK_BOARD_RENDER:-0}" = 1 ] && [ "$board_summary" != ok ] && [ "$emit_fp" = 0 ] && [ "$tick_fast" != 1 ] \
        && command -v node >/dev/null 2>&1 && [ -f "$HERE/board.mjs" ]; then
        board_lock="${console_doc%.md}.board.lock"
        board_ran="$(stat -c %Y "$board_lock" 2>/dev/null)" || board_ran=0  # gnu-ok: chief kit is Linux-only; swallow-ok: never rendered reads old
        case "$board_ran" in '' | *[!0-9]*) board_ran=0 ;; esac
        if [ $(( $(date +%s) - board_ran )) -ge 120 ] && touch "$board_lock" 2>/dev/null; then
            # shellcheck disable=SC2016  # $1..$5 expand in the inner shell, not here
            tick_detach bash -c 'setsid nohup flock -n -E 75 "$1" node "$2" --doc "$3" --repo "$4" ${5:+--workers "$5"} >/dev/null 2>&1' _ "$board_lock" "$HERE/board.mjs" "$console_doc" "$REPO" "$WORKERS" >/dev/null  # prim-ok: Linux-only nonblocking lock; the output is the board json itself
        fi
    fi
fi

# pool-closed=<closed>/<total>: closed keys on --doc's Live state `priority:` line, from
# the Jira mirror on disk (no Jira call). skip = no doc, mirror or line. Not in chief-wait's wake key.
pool_closed=skip
if [ -n "$console_doc" ] && [ -f "$console_doc" ] && [ -d "$nd_mirror" ]; then
    pool_closed="$(timeout -k 2 "$(tick_bound 30)" bash "$HERE/priority-prune.sh" --doc "$console_doc" --mirror "$nd_mirror" --count 2>/dev/null)" || pool_closed=skip  # gnu-ok: console kit is Linux-only; swallow-ok: a failed read reads skip
fi

# prio=<open>/<total> and prio-stale=WARN:<low|KEY@VER>,...: the same line read by priority-prune.sh --stale
# prio is skip without a doc, mirror or line; prio-stale is empty (absent) when the line is healthy.
prio_summary=skip
prio_stale=""
if [ -n "$console_doc" ] && [ -f "$console_doc" ] && [ -d "$nd_mirror" ]; then
    prio_out="$(timeout -k 2 "$(tick_bound 30)" bash "$HERE/priority-prune.sh" --doc "$console_doc" --mirror "$nd_mirror" --stale 2>/dev/null)" || prio_out=""  # gnu-ok: console kit is Linux-only; swallow-ok: a failed read reads skip
    if [ -n "$prio_out" ]; then
        prio_summary="${prio_out%% *}"
        prio_rest=""
        case "$prio_out" in *" "*) prio_rest="${prio_out#* }" ;; esac
        for prio_w in $prio_rest; do prio_stale="${prio_stale:+$prio_stale,}$prio_w"; done
        [ -z "$prio_stale" ] || prio_stale="WARN:$prio_stale"
    fi
fi

# chains=<ok|STALE:<n>/<m>|skip>: Done steps still listed in the focus-chains.json beside the chief doc.
chains_summary=skip
if [ -n "$console_doc" ] && [ -f "${console_doc%/*}/focus-chains.json" ] && [ -d "$nd_mirror" ]; then
    chains_summary="$(chains_stale "${console_doc%/*}/focus-chains.json" "$nd_mirror")" || chains_summary=skip  # swallow-ok: a failed read reads skip
fi
if [ -n "$console_doc" ] && [ -f "$console_doc" ] && [ -d "$nd_mirror" ]; then
    chains_unwired_n="$(chains_unwired "$console_doc" "$nd_mirror" "${TMPDIR:-/tmp}/himmel-chain-links-$UID")" || chains_unwired_n=0  # swallow-ok: a failed read counts nothing
    case "$chains_unwired_n" in
        0 | '' | *[!0-9]*) ;;
        *) case "$chains_summary" in STALE:*) chains_summary="$chains_summary,UNWIRED:$chains_unwired_n" ;; *) chains_summary="UNWIRED:$chains_unwired_n" ;; esac ;;
    esac
fi

# The tick already owns the worktree census: reuse the existing reclaiming
# sweep once an hour, under a lock shared by all checkouts of this repository.
# Stamp attempts before running so a failing sweep cannot storm on every tick.
wto_cache="${TICK_STATE_DIR:-$HOME/.himmel/state}/tick-wt-orphans-$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)"
if [ "$tick_fast" != 1 ] && [ -f "$REPO/scripts/worktree.sh" ]; then
    (
        cd "$REPO" || exit 0
        # shellcheck source=../../lib/git-clean.sh
        . "$HERE/../../lib/git-clean.sh" || exit 0
        git_env_scrub
        wts_common="$(git rev-parse --git-common-dir)" || exit 0
        wts_common="$(cd "$wts_common" && pwd -P)" || exit 0
        wts_dir="${TICK_STATE_DIR:-$HOME/.himmel/state}"
        mkdir -p "$wts_dir" || exit 0
        wts_stamp="$wts_dir/tick-wt-prune-$(printf '%s' "$wts_common" | cksum | cut -d' ' -f1)"
        exec 8>>"$wts_stamp.lock" || exit 0
        flock -n 8 || exit 0  # prim-ok: Linux-only nonblocking sweep; with_lock would block the snapshot
        if [ -e "$wts_stamp" ] && [ -n "$(find "$wts_stamp" -mmin -60)" ]; then exit 0; fi
        touch "$wts_stamp" || exit 0
        if timeout -k 2 "$(tick_bound 60)" bash "$REPO/scripts/worktree.sh" prune >/dev/null 2>&1; then  # gnu-ok: console kit is Linux-only
            rm -f "$wto_cache"
        fi
    ) 2>/dev/null || true  # swallow-ok: an unavailable state directory or lock skips this attempt
fi

# wt-orphans=<n|unknown> and wt-ceiling=<live>/<cap>: leftover worktrees (no
# open PR, nothing holding them) and the live worktree count once it reaches
# HIMMEL_WORKTREE_ALARM, from one `worktree.sh prune --orphans` read. wt-ceiling is in the waiter's wake key.
wto_summary=0
wtc_summary=""
wto_probe="${TICK_WORKTREE_ORPHANS_PROBE:-$REPO/scripts/worktree.sh}"
wto_ttl="${TICK_WT_ORPHANS_TTL:-30}"
case "$wto_ttl" in ''|*[!0-9]*) wto_ttl=30 ;; esac
wto_ttl=$((10#$wto_ttl))
wto_fail_ttl="${TICK_WT_ORPHANS_FAIL_TTL:-5}"
case "$wto_fail_ttl" in ''|*[!0-9]*) wto_fail_ttl=5 ;; esac
wto_fail_ttl=$((10#$wto_fail_ttl))
if [ "$tick_fast" != 1 ] && [ -f "$wto_probe" ]; then
    wto_age="$(tick_cache_age "$wto_cache")"
    case "$wto_age" in ''|*[!0-9]*) wto_age='' ;; esac
    if [ ! -s "$wto_cache" ] || [ -z "$wto_age" ] || [ "$wto_age" -ge $((wto_ttl * 60)) ]; then
        wto_failed="$(tick_cache_age "$wto_cache.fail")"
        case "$wto_failed" in ''|*[!0-9]*) wto_failed=999999999 ;; esac
        if [ "$wto_failed" -ge $((wto_fail_ttl * 60)) ]; then
            # shellcheck disable=SC2016
            tick_section_refresh "$wto_cache.refresh" 0 'out="$(cd "$3" && timeout -k 2 90 bash "$2" prune --orphans 2>/dev/null)"; rc=$?; if [ "$rc" -gt 1 ] || { [ "$rc" -eq 1 ] && ! grep -qE "^(ORPHAN|CEILING|SWEEP-ERROR) " <<<"$out"; } || case "$out" in *SWEEP-ERROR*) true ;; *) false ;; esac; then touch "$1.fail"; exit 0; fi; [ -n "$out" ] || out="# clean"; printf "%s\n" "$out" >"$1.$$" && mv -f "$1.$$" "$1" && rm -f "$1.fail"; rm -f "$1.$$"' _ "$wto_cache" "$wto_probe" "$REPO"  # gnu-ok: console kit is Linux-only; swallow-ok: the sweep's rc is kept in rc and a failure writes the .fail marker
        fi
    fi
    wto_age="$(tick_cache_age "$wto_cache")"
    case "$wto_age" in ''|*[!0-9]*) wto_age='' ;; esac
    wto_failed="$(tick_cache_age "$wto_cache.fail")"
    case "$wto_failed" in ''|*[!0-9]*) wto_failed='' ;; esac
    if [ ! -s "$wto_cache" ]; then
        wto_out="SWEEP-ERROR (tick) no worktree sweep reading yet"
    elif [ -n "$wto_failed" ] && { [ -z "$wto_age" ] || { [ "$wto_age" -ge $((wto_ttl * 60)) ] && [ "$wto_failed" -le "$wto_age" ]; }; }; then
        wto_out="SWEEP-ERROR (tick) the sweep failed since the last reading"
    else
        wto_out="$(cat "$wto_cache" 2>/dev/null)" || wto_out="SWEEP-ERROR (tick) cache unreadable"  # swallow-ok: a failed cache read becomes wt-orphans=unknown
    fi
    case "$wto_out" in
        *SWEEP-ERROR*) wto_summary=unknown ;;
        *)
            wto_summary=$(grep -c '^ORPHAN ' <<<"$wto_out") || true  # swallow-ok: grep -c exits 1 on a count of 0
            case "$wto_summary:$wto_age" in
                *:'' | *[!0-9:]*) ;;
                *)
                    if [ "$wto_age" -ge 60 ] && [ "$wto_age" -gt $((wto_ttl * 60)) ]; then
                        if [ "$wto_age" -ge 3600 ]; then wto_summary="$wto_summary@$((wto_age / 3600))h"; else wto_summary="$wto_summary@$((wto_age / 60))m"; fi
                    fi
                    ;;
            esac
            ;;
    esac
    wtc_summary=$(sed -n 's|^CEILING \([0-9]*/[0-9]*\) .*|\1|p' <<<"$wto_out")
fi

owed_summary=""
owed_stale_n=0
owed_stale_ids=""
owed_stale_ticket_ids=""
owed_stale_step_ids=""
owed_event_actions=""
owed_spool_bad=""
owed_stale_secs="${OWED_STALE_SECS:-14400}"
case "$owed_stale_secs" in ''|*[!0-9]*) owed_stale_secs=14400 ;; esac
owed_stale_secs=$((10#$owed_stale_secs))
owed_state="${TICKET_STATUS_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"
owed_spool="$owed_state/owe-spool.jsonl"

# Both clocks use the existing owed identity/ack contract. A reminder grants no
# hold and is independent of the pool's dispatchability calculation above.
if [ -n "$console_doc" ] && { [ -s "${console_doc%/*}/owed.jsonl" ] || [ -s "$owed_spool" ] || [[ "${pd_summary:-}" == *'# readiness-clock '* ]]; }; then
    tick_now_s
    owed_root=$(handover_root 2>/dev/null) || owed_root=""  # swallow-ok: no handover root means no spool drain, the ledger still projects
    owed_chief=${console_doc##*/}
    owed_chief=${owed_chief%.md}
    if owed_events=$(printf '%s\n' "${pd_summary:-}" | sed -n 's/^# readiness-clock //p' | jq -s . | \
        python3 -I "$HERE/owed-events.py" --bucket "${console_doc%/*}" --now "$tick_now" --stale-seconds "$owed_stale_secs" \
            --spool "$owed_spool" --project "$tick_project_key" --chief "$owed_chief" --handover-root "$owed_root"); then
        owed_spool_bad=$(printf '%s' "$owed_events" | jq -r '.spool_bad | map(tostring) | join(",")')
        owed_summary=$(printf '%s' "$owed_events" | jq -r '.summary')
        owed_stale_n=$(printf '%s' "$owed_events" | jq '.stale_ids | length')
        owed_stale_ids=$(printf '%s' "$owed_events" | jq -r '.stale_ids | join(",")')
        owed_stale_ticket_ids=$(printf '%s' "$owed_events" | jq -r '.stale_ticket_ids | join(",")')
        owed_stale_step_ids=$(printf '%s' "$owed_events" | jq -r '.stale_step_ids | join(",")')
        owed_event_actions=$(printf '%s' "$owed_events" | jq -r '
            (if (.pending | length) > 0 then "ACTION owed-notify=" + (.pending | join(",")) else empty end),
            (if (.invalid_ids | length) > 0 then "ACTION owed-invalid=" + (.invalid_ids | join(",")) else empty end),
            (if (.reminders | length) > 0 then "ACTION readiness-d24h=" + (.reminders | join(",")) else empty end),
            (if (.operator_digest | length) > 0 then "ACTION operator-digest=" + (.operator_digest | join(",")) else empty end)')
    else
        owed_summary='?'
        owed_event_actions='ACTION owed-events=unknown: reconcile unreadable owed/readiness inputs'
    fi
fi

# This chief's own HANDOFF (<doc stem>-HANDOFF.md, written by chief.sh next)
# over HANDOFF_BUDGET_BYTES, and its decisions: line over DECISIONS_BUDGET_BYTES.
# Shown only as ACTION lines after the TICK line; not in chief-wait's wake key.
handoff_bytes=0
decisions_bytes=0
livestate_bytes=0
handoff_budget="${HANDOFF_BUDGET_BYTES:-6000}"
decisions_budget="${DECISIONS_BUDGET_BYTES:-4000}"
livestate_budget="${LIVESTATE_BUDGET_BYTES:-12000}"
case "$handoff_budget" in ''|*[!0-9]*) handoff_budget=6000 ;; esac
case "$decisions_budget" in ''|*[!0-9]*) decisions_budget=4000 ;; esac
case "$livestate_budget" in ''|*[!0-9]*) livestate_budget=12000 ;; esac
# the whole doc against the Read limit (25,000 tokens; a chief.sh next successor of 48,372 bytes
# was read whole in one Read, so 48000 bytes is a conservative bound), not only the Live state
doc_bytes=0
dc_total=0
dc_unread=""
dc_unread_n=0
doc_read_budget="${DOC_READ_BUDGET_BYTES:-48000}"
case "$doc_read_budget" in ''|*[!0-9]*) doc_read_budget=48000 ;; esac
if [ -n "$console_doc" ] && [ -f "$console_doc" ]; then
    doc_bytes="$(wc -c < "$console_doc" | tr -d '[:space:]')"
    handoff_file="${console_doc%.md}-HANDOFF.md"
    [ ! -f "$handoff_file" ] || handoff_bytes="$(wc -c < "$handoff_file" | tr -d '[:space:]')"
    dc_ptr="$(awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f && /^Full original text/ { print; exit }' "$console_doc")"
    if [ -n "$dc_ptr" ]; then
        dc_rels="$(awk '{ while (match($0, /specs\/decisions\/chief-direction-[A-Za-z0-9._-]*\.md/)) { print substr($0, RSTART, RLENGTH); $0 = substr($0, RSTART + RLENGTH) } }' <<< "$dc_ptr")"
        dc_stem="${console_doc##*/}"
        tick_title_newest "${dc_stem%.md}"
        if [ -n "$dc_rels" ] && [ -n "$tick_title_hit" ]; then
            while IFS= read -r dc_rel; do
                dc_total=$((dc_total + 1))
                if ! companion_was_read "$tick_title_hit" "$dc_rel"; then
                    dc_unread="$dc_unread $dc_rel"
                    dc_unread_n=$((dc_unread_n + 1))
                fi
            done <<< "$dc_rels"
        fi
    fi
    decisions_bytes="$(printf '%s\n' "$live_state_body" | grep -m1 '^decisions:' | tr -d '\n' | wc -c | tr -d '[:space:]')"
    # counted from the doc, heading and trailing blank lines included: $live_state_body came through a command substitution, which drops them
    livestate_bytes="$(LC_ALL=C awk '$0 == "## Live state" { f = 1; n = length($0) + 1; next } f && /^## / { exit } f { n += length($0) + 1 } END { print n + 0 }' "$console_doc")"
fi

# the luna vault's commit health. vault-status.sh owns the derivation
# (and is fail-soft); a missing or failing helper reads unknown, never a failed tick.
vault_summary="$(HANDOVER_DIR="${HANDOVER_DIR:-$root}" bash "$HERE/vault-status.sh" 2>/dev/null)" || vault_summary=unknown
[ -n "$vault_summary" ] || vault_summary=unknown

# keep the roadmap-plan qmd index fresh WITHOUT ever waiting
# on it: the tick runs under the waiter's 120 s timeout and a refresh runs qmd embed. Only
# `plan-index.sh --check` (a fingerprint) runs inline; stale + due launches --refresh
# DETACHED (plan-index.sh's own lock keeps it to one). ok = fresh; ok:pending = stale but
# inside the minimum interval since the last success (TICK_PLAN_INDEX_MIN_SECS, default
# 900) so a busy mirror cannot cause back-to-back embeds; REFRESHING = launched or running;
# FAIL:<why> = the last refresh failed (same interval backs off the relaunch); skip = no
# plan dir. The chief doc dir is NOT watched: its bucket changes on every Results bullet.
# The wrapper takes OUT/.launch first, so an overlapping tick's duplicate exits before it can
# clobber the live refresh's .run.log/.last-fail/.last-run.
plan_index_summary=skip
if [ -n "$console_doc" ] && [ -f "$console_doc" ]; then
    pi_dir="${console_doc%/*}"
    pi_plan="$(sed -n 's/^tracker-plan:[[:space:]]*//p' "$console_doc" 2>/dev/null | head -n 1)"
    [ -n "$pi_plan" ] || pi_plan="$pi_dir/specs/plan/HIMMEL-3882"
    if [ -d "$pi_plan" ]; then
        pi_out="${TICK_PLAN_INDEX_OUT:-${HOME:-/tmp}/.himmel/state/roadmap-plan}"
        pi_min="${TICK_PLAN_INDEX_MIN_SECS:-900}"
        case "$pi_min" in ''|*[!0-9]*) pi_min=900 ;; esac
        pi_args=(--plan-dir "$pi_plan" --out "$pi_out" --watch "${TICK_TRACKER_MIRROR_DIR:-$tick_mirror_default}")
        [ -z "$WORKERS_FROM" ] || pi_args+=(--watch "$WORKERS_FROM")
        pi_age() { local m; m="$(stat -c %Y "$1" 2>/dev/null)" || m=""; case "$m" in ''|*[!0-9]*) echo 999999999 ;; *) echo $(( $(date +%s) - m )) ;; esac; }  # gnu-ok: console kit is Linux-only
        if bash "$HERE/../../roadmap/plan-index.sh" --check "${pi_args[@]}" >/dev/null 2>&1; then
            plan_index_summary=ok
        elif [ -d "$pi_out/.lock" ] || [ -d "$pi_out/.launch" ]; then
            pi_lk="$pi_out/.lock"; [ -d "$pi_lk" ] || pi_lk="$pi_out/.launch"
            if [ "$(pi_age "$pi_lk")" -ge 3600 ]; then plan_index_summary=FAIL:lock-stuck; else plan_index_summary=REFRESHING; fi
        elif [ -f "$pi_out/.last-fail" ] && [ "$(pi_age "$pi_out/.last-fail")" -lt "$pi_min" ]; then
            plan_index_summary="FAIL:$(head -c 60 "$pi_out/.last-fail" 2>/dev/null | tr -c '[:alnum:] ._:-' '_')"
        elif [ -f "$pi_out/.fp" ] && [ -d "$pi_out/docs" ] && [ "$(pi_age "$pi_out/.fp")" -lt "$pi_min" ]; then
            plan_index_summary=ok:pending
        elif mkdir -p "$pi_out" 2>/dev/null; then
            rm -f "$pi_out/.last-run"
            read -r -a pi_launcher <<<"${TICK_PLAN_INDEX_LAUNCHER:-setsid nohup}"
            pi_have=1; [ "${#pi_launcher[@]}" -gt 0 ] || pi_have=0
            for pi_w in "${pi_launcher[@]}"; do command -v "$pi_w" >/dev/null 2>&1 || pi_have=0; done  # command -v with several operands passes if ANY exists
            if [ "$pi_have" = 1 ]; then
                tick_detach "${pi_launcher[@]}" bash "$HERE/plan-index-launch.sh" "$pi_out" bash "$HERE/../../roadmap/plan-index.sh" --refresh "${pi_args[@]}" >/dev/null
                plan_index_summary=REFRESHING
            else
                echo "no-launcher: ${pi_launcher[*]} not found" >"$pi_out/.last-fail"
                plan_index_summary="FAIL:no-launcher"
            fi
        else
            plan_index_summary=FAIL:no-out-dir
        fi
    fi
fi

bank_cache="${TICK_BANK_CACHE_FILE:-/tmp/claude/statusline-usage-cache.json}"
fh="$(jq -r '.five_hour.utilization | if type == "number" then floor else empty end' "$bank_cache" 2>/dev/null)" || fh=""
wk="$(jq -r '.seven_day.utilization | if type == "number" then floor else empty end' "$bank_cache" 2>/dev/null)" || wk=""
case "$fh" in ''|*[!0-9]*) fh='?' ;; esac
case "$wk" in ''|*[!0-9]*) wk='?' ;; esac

bank_status="$(bun "$REPO/scripts/lanes/usage-status.ts" 2>/dev/null | grep '^claudex ' | head -n 1)" || bank_status=""
codex_fh="$(printf '%s\n' "$bank_status" | sed -n 's/.*5h used=\([0-9][0-9.]*\)%.*/\1/p')"
codex_wk="$(printf '%s\n' "$bank_status" | sed -n 's/.*weekly used=\([0-9][0-9.]*\)%.*/\1/p')"
if [ -n "$codex_fh" ] || [ -n "$codex_wk" ]; then
    # a weekly-only row means the 5h window is absent, i.e. no limit
    if [ -z "$codex_fh" ] && [ -n "$codex_wk" ]; then codex_fh=none; fi
    [ -n "$codex_fh" ] || codex_fh='?'
    [ -n "$codex_wk" ] || codex_wk='?'
    codex="5h${codex_fh}/wk${codex_wk}"
elif [ -n "$bank_status" ]; then
    case "$bank_status" in
        *flat-rate*) codex=flat ;;
        *unmeasurable*|*' unknown '*) codex='?' ;;
        *) codex='?' ;;
    esac
else
    codex='?'
fi
bank="5h${fh}/wk${wk}/codex=${codex}"

# vmspend=<account>:<usd>usd/<n>runs,... -- today's VM test spend per account, read from
# the ledger through the code vm-cost.sh already sums with. A local file read, no network. Absent when
# no ledger row is from today or the ledger cannot be read.
vmspend="$(bash "$HERE/../../vm/vm-cost.sh" --today 2>/dev/null)" || vmspend=""

# spare=<pct>@<h>h -- weekly quota the current burn leaves unspent
# at the reset (usage-monitor.sh --spare). Shown only when the spare is >=
# TICK_SPARE_MIN percent (default 10) and the reset is <= TICK_SPARE_HOURS hours
# away (default 24); otherwise the field is absent. Advisory only: chief-wait's
# action key is a field whitelist that does not name spare=, so it never wakes.
spare_min="${TICK_SPARE_MIN:-10}"
spare_hours="${TICK_SPARE_HOURS:-24}"
case "$spare_min" in ''|*[!0-9]*) spare_min=10 ;; esac
case "$spare_hours" in ''|*[!0-9]*) spare_hours=24 ;; esac
spare_tail=""
spare_out="$(USAGE_MONITOR_CACHE_FILE="$bank_cache" bash "$REPO/scripts/lib/usage-monitor.sh" --spare 2>/dev/null)" || spare_out=""
spare_in="$(printf '%s\n' "$spare_out" | sed -n 's/.*seven_day_reset_in=\([0-9][0-9.]*\)h.*/\1/p')"
spare_pct="$(printf '%s\n' "$spare_out" | sed -n 's/.*unspent_at_reset=\([0-9][0-9.]*\).*/\1/p')"
if [ -n "$spare_in" ] && [ -n "$spare_pct" ] \
   && awk -v p="$spare_pct" -v h="$spare_in" -v pm="$spare_min" -v hm="$spare_hours" 'BEGIN { exit !(p + 0 >= pm + 0 && h + 0 <= hm + 0) }'; then
    spare_tail=" spare=$(awk -v p="$spare_pct" 'BEGIN { printf "%d", p }')@$(awk -v h="$spare_in" 'BEGIN { printf "%d", h }')h"
fi

drift_tail=""
drift_wake=""
drift_holds="$REPO/scripts/upstreams/pin-holds.json"
if [ -f "$drift_holds" ] && [ -f "$HERE/drift-brief.py" ]; then
    drift_val="?"
    drift_gh="${TICK_DRIFT_GH:-$GH_READ_BIN}"
    drift_slug() { git -C "$HERE" remote get-url origin | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##'; }
    drift_repo="$(. "$HERE/../../lib/env-value.sh" && env_value HIMMEL_REPO drift_slug)" || drift_repo=""  # swallow-ok: an unresolved repo renders as drift=?
    drift_label="${DRIFT_ISSUE_LABEL:-fork-drift}"
    drift_cache="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}/tick-drift-body-$(printf '%s %s' "$drift_repo" "$drift_label" | cksum | cut -d' ' -f1)"
    case "${TICK_DRIFT_TTL_MIN:-60}" in '' | *[!0-9]*) drift_ttl=60 ;; *) drift_ttl=$((10#${TICK_DRIFT_TTL_MIN:-60})) ;; esac
    drift_have=""
    if [ -n "$drift_repo" ] && [ -f "$drift_cache" ] && [ -n "$(find "$drift_cache" -mmin "-$drift_ttl" 2>/dev/null)" ]; then  # gnu-ok: console kit is Linux-only # swallow-ok: an unreadable cache reads as stale
        drift_body="$(cat "$drift_cache" 2>/dev/null)" && drift_have=1  # swallow-ok: an unreadable cache is read again
    fi
    if [ -z "$drift_have" ] && [ -n "$drift_repo" ] && drift_body="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound 20)"} "$drift_gh" issue list --label "$drift_label" --state open --limit 1 -R "$drift_repo" --json body --jq '.[0].body // ""' 2>/dev/null)"; then  # swallow-ok: a failed read renders as drift=?
        drift_have=1
        { mkdir -p "${drift_cache%/*}" && printf '%s' "$drift_body" > "$drift_cache.$$" && mv -f "$drift_cache.$$" "$drift_cache"; } 2>/dev/null || true  # swallow-ok: an unwritable cache only costs the next tick a read
    fi
    if [ -n "$drift_have" ]; then
        drift_n="$(printf '%s\n' "$drift_body" | python3 -I "$HERE/drift-brief.py" count --holds "$drift_holds" 2>/dev/null)" || drift_n=""  # swallow-ok: a failed count renders as drift=?
        case "$drift_n" in '' | *[!0-9]*) ;; *) drift_val="$drift_n" ;; esac
    fi
    drift_tail=" drift=$drift_val"
    case "$drift_val" in '?' | 0) ;; *) drift_wake="$drift_val" ;; esac
fi

arrivals_summary=""
arrivals_wake=""
arr_now="${TICK_ARRIVALS_NOW:-$(date -u +%F)}"
arr_dir="${TICK_ARRIVALS_DIR:-}"
if [ -z "$arr_dir" ] && [ -n "$leaks_version" ]; then
    arr_root="${HIMMEL_RELEASE_STATE_DIR:-}"
    if [ -z "$arr_root" ] && [ -n "${USER_SLUG:-}" ] && [ -n "${lk_anchor:-}" ]; then
        arr_ho="$(cd "${lk_anchor%/.git}" 2>/dev/null && handover_root 2>/dev/null)" || arr_ho=""  # swallow-ok: an unreadable root reads as no release directory
        [ -z "$arr_ho" ] || arr_root="$arr_ho/$USER_SLUG/$(basename "${lk_anchor%/.git}")/release"
    fi
    [ -z "$arr_root" ] || arr_dir="$arr_root/$leaks_version"
fi
if [ -n "$arr_dir" ] && [ -f "$arr_dir/events.jsonl" ] && command -v python3 >/dev/null 2>&1; then
    arr_out="$(ARR_DIR="$arr_dir" ARR_NOW="$arr_now" ARR_DAYS="${TICK_ARRIVALS_DAYS:-7}" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound 20)"} python3 -I -c '
import datetime, json, os
d = os.environ["ARR_DIR"].rstrip("/")
ver = os.path.basename(d)
try:
    now = datetime.date.fromisoformat(os.environ["ARR_NOW"])
    win = max(int(os.environ["ARR_DAYS"]), 1)
except ValueError:
    raise SystemExit
first = {}
try:
    for l in open(d + "/events.jsonl", encoding="utf-8"):
        try:
            r = json.loads(l, strict=False)
        except ValueError:
            continue
        if not isinstance(r, dict) or r.get("kind") != "ruled" or r.get("from") not in (None, "") or r.get("to") != ver:
            continue
        k, ts = r.get("key"), r.get("ts")
        if not isinstance(k, str) or not isinstance(ts, str):
            continue
        try:
            day = datetime.date.fromisoformat(ts[:10])
        except ValueError:
            continue
        if k not in first or day < first[k][0]:
            first[k] = (day, r.get("ruling"))
except OSError:
    raise SystemExit
per = {}
for day, _ in first.values():
    per[day] = per.get(day, 0) + 1
today = per.get(now, 0)
earlier = [x for x in per if x < now]
mean = None
prior = []
if earlier:
    start = max(min(earlier), now - datetime.timedelta(days=win))
    prior = [per.get(start + datetime.timedelta(days=i), 0) for i in range((now - start).days)]
    if len(prior) >= 3 and sum(prior) > 0:
        mean = sum(prior) / len(prior)
if mean is None:
    print("%d/?" % today)
    raise SystemExit
ms = ("%.1f" % mean).rstrip("0").rstrip(".")
jump = today >= 3 * mean and today > max(prior)
print("%d/%s%s" % (today, ms, "!" if jump else ""))
if not jump:
    raise SystemExit
by = {}
try:
    for l in open(d + "/requests.jsonl", encoding="utf-8"):
        try:
            r = json.loads(l, strict=False)
        except ValueError:
            continue
        if isinstance(r, dict) and isinstance(r.get("state"), str) and r["state"].startswith("ruled:"):
            by[r["state"][6:]] = r
except OSError:
    pass
def group(row):
    if row is None:
        return "other"
    ev = row.get("evidence")
    ev = ev if isinstance(ev, dict) else {}
    why = str(row.get("why") or "").lower()
    if "audit" in ev:
        return "audit"
    if "follow_up_of" in ev or why.startswith("follow-up of"):
        return "parent"
    if "operator" in ev or "operator_record" in ev or ev.get("authority") == "operator":
        return "operator"
    if "review" in why:
        return "review"
    if "audit" in why:
        return "audit"
    if "operator" in why:
        return "operator"
    return "other"
g = {}
for day, ruling in first.values():
    if day == now:
        n = group(by.get(ruling))
        g[n] = g.get(n, 0) + 1
print("%s %d vs %s/day over %dd: %s" % (ver, today, ms, len(prior), " ".join("%s=%d" % (a, b) for a, b in sorted(g.items(), key=lambda kv: (-kv[1], kv[0])))))
' 2>/dev/null)" || arr_out="?"  # swallow-ok: a failed read renders as arrivals=?
    arrivals_summary="$(printf '%s\n' "$arr_out" | sed -n '1p')"
    case "$arrivals_summary" in
        *!) arrivals_wake="$(printf '%s\n' "$arr_out" | sed -n '2p')" ;;
    esac
fi

# tmp=<pct>[!] -- how full the tmp filesystem is (read-only df on TICK_TMP_DIR,
# default /tmp), with a trailing ! at TICK_TMP_WARN percent (default 80) or more.
# Absent when df cannot be read. Advisory only: chief-wait's action key is a
# field whitelist that does not name tmp=, so a change never wakes the waiter.
tmp_warn="${TICK_TMP_WARN:-80}"
case "$tmp_warn" in ''|*[!0-9]*) tmp_warn=80 ;; esac
tmp_tail=""
tmp_pct="$("${TICK_DF:-df}" -P "${TICK_TMP_DIR:-/tmp}" 2>/dev/null | awk 'NR == 2 { gsub(/%/, "", $5); if ($5 ~ /^[0-9]+$/) print $5 }')"  # swallow-ok: an unreadable df leaves tmp= absent
if [ -n "$tmp_pct" ]; then
    tmp_tail=" tmp=$tmp_pct"
    [ "$tmp_pct" -lt "$tmp_warn" ] || tmp_tail="$tmp_tail!"
fi

# slotage=<worker>:<range>:<n>suites:<age>m[,...] -- shared suite slots (scripts/lib/suite-semaphore.sh)
# held past HIMMEL_SUITE_SLOT_CAP seconds (default 1200) by a live owner, so a starving holder shows
# without a worker reporting it. Worker, range and suite count come from the detail
# run-shell-tests.sh records in the slot's owner file; a part it did not record reads ?. Absent when
# no slot is past the cap. Advisory: chief-wait's action key does not name it, so it wakes nothing.
slotage_tail=""
slot_cap="${HIMMEL_SUITE_SLOT_CAP:-1200}"
case "$slot_cap" in ''|*[!0-9]*) slot_cap=1200 ;; esac
[ "$((10#$slot_cap))" -gt 0 ] || slot_cap=1200
slot_now="$(date +%s)"
# shellcheck source=../../lib/suite-semaphore.sh
. "$HERE/../../lib/suite-semaphore.sh"
for slot_dir in "$(suite_sem_dir)"/slot-*; do
    # one read of the owner record, so a slot released and retaken mid-parse cannot mix two holders
    slot_rec="$(cat "$slot_dir/owner" 2>/dev/null)" || continue  # swallow-ok: a slot released mid-read has no holder to report
    slot_pid="$(printf '%s\n' "$slot_rec" | sed -n 's/^pid=\([0-9][0-9]*\)$/\1/p' | head -n 1)"
    slot_started="$(printf '%s\n' "$slot_rec" | sed -n 's/^started=\([0-9][0-9]*\)$/\1/p' | head -n 1)"
    [ -n "$slot_pid" ] && [ -n "$slot_started" ] || continue
    slot_id="$(printf '%s\n' "$slot_rec" | sed -n 's/^identity=//p' | head -n 1)"
    # the semaphore's own liveness: rc 1 is a gone pid or one now naming another process (pid reuse)
    if proc_tree_liveness_matches "$slot_pid" "$slot_id"; then :; else [ "$?" -ne 1 ] || continue; fi
    slot_age=$((slot_now - slot_started))
    [ "$slot_age" -gt "$((10#$slot_cap))" ] || continue
    slot_detail="$(printf '%s\n' "$slot_rec" | sed -n 's/^detail=//p' | head -n 1)"
    slot_worker="$(printf '%s\n' "$slot_detail" | sed -n 's/.*worker=\([^ ]*\).*/\1/p')"
    slot_range="$(printf '%s\n' "$slot_detail" | sed -n 's/.*range=\([^ ]*\).*/\1/p')"
    slot_suites="$(printf '%s\n' "$slot_detail" | sed -n 's/.*suites=\([0-9][0-9]*\).*/\1/p')"
    slotage_tail="$slotage_tail${slotage_tail:+,}${slot_worker:-?}:${slot_range:-?}:${slot_suites:-?}suites:$((slot_age / 60))m"
done
[ -z "$slotage_tail" ] || slotage_tail=" slotage=$slotage_tail"

# fails=<n>/<workers>[@<top-class>*<k>][!<recur>][~<skipped>] -- this shift's
# worker-failures ledger rows (ts >= the chief lock's `started`): <n> rows, <workers>
# distinct workers, the class with the most distinct workers (then events, then name),
# and !<recur> = distinct classes the failure router decided on this shift with a
# decision other than skipped:* (its log, spec section 4.3; absent until P5 writes
# one). fails=none with no row; fails=? when the lock start, the ledger or the
# routes log is unreadable, or the latest leg-trajectory eval-runs row this shift
# carries meta.digest_error (a failed read under pipefail reads ? too); skip with
# no --doc. Whitespace in a class prints as _ so the TICK line stays one line. Advisory: chief-wait.sh's
# action key does not name it, so it wakes nothing. Each path honours the env
# seam its writer uses (worker_ledger.py, eval_runs.py).
fails_summary=skip
if [ -n "$console_doc" ] && [ -f "$console_doc" ]; then
    fails_summary='?'
    fails_start="$(bash "$REPO/scripts/handover/queue-lock.sh" status "$console_doc" 2>/dev/null | sed -n 's/.*"started":"\([0-9][0-9TZ:-]*\)".*/\1/p' | head -n 1)"
    fl_ledger="${HIMMEL_WORKER_SESSION_FAILURES_LEDGER:-$HOME/.himmel/leg-failures.jsonl}"
    fl_evals="${HIMMEL_EVAL_RUNS_LEDGER:-$HOME/.himmel/eval-runs.jsonl}"
    fl_routes="${HIMMEL_FAILURE_ROUTES_LOG:-$HOME/.himmel/state/failure-routes.log.jsonl}"
    # Readable-or-absent: an absent file is an empty one, anything else unreadable is ?.
    fl_ok() { [ ! -e "$1" ] || { [ -f "$1" ] && [ -r "$1" ]; }; }
    fl_rows() { [ ! -e "$1" ] || jq -R -c --arg s "$fails_start" 'fromjson? | select(type == "object" and (.ts | type) == "string" and .ts >= $s)' "$1"; }
    if [ -n "$fails_start" ] && command -v jq >/dev/null 2>&1 \
       && fl_ok "$fl_ledger" && fl_ok "$fl_evals" && fl_ok "$fl_routes"; then
        fl_skips_log="${WORKER_SESSION_DIGEST_STATE_DIR:-$HOME/.himmel/state/leg-digest}/skips.jsonl"
        fl_key="$({ stat -L -c '%n %s %z %A' "$fl_ledger" "$fl_evals" "$fl_routes" "$fl_skips_log" 2>&1; printf '%s\n' "$fails_start"; } | cksum | tr ' ' -)"  # gnu-ok: Linux-only kit (stat -c)
        fl_stem="${console_doc##*/}"
        fl_cache="${TICK_STATE_DIR:-$HOME/.himmel/state}/tick-fails-${fl_stem%.md}"
        fl_hit=""
        if [ -r "$fl_cache" ]; then
            read -r fl_ckey fl_hit < "$fl_cache" 2>/dev/null || fl_hit=""  # swallow-ok: an unreadable cache file is a miss
            [ "${fl_ckey:-}" = "$fl_key" ] || fl_hit=""
        fi
        if [ -n "$fl_hit" ]; then
            fails_summary="$fl_hit"
        else
        fl_digest="$(fl_rows "$fl_evals" | jq -s -r 'map(select(.eval == "leg-trajectory")) | if length > 0 and (last.meta.digest_error? // null) != null then "failed" else "ok" end' 2>/dev/null)" || fl_digest=""
        fl_recur="$(fl_rows "$fl_routes" | jq -s -r 'map(select((.class | type) == "string" and (.decision | type) == "string" and (.decision | startswith("skipped") | not))) | map(.class) | unique | length' 2>/dev/null)" || fl_recur=""
        fl_counts="$(fl_rows "$fl_ledger" | jq -s -r '
            map(select((.class | type) == "string"))
            | if length == 0 then "none"
              else
                (map(.leg) | unique | length) as $legs
                | (group_by(.class)
                   | map({c: .[0].class, l: (map(.leg) | unique | length),
                          e: (map(if (.count | type) == "number" then .count else 1 end) | add)})
                   | sort_by(-.l, -.e, .c) | .[0]) as $top
                | "\(length)/\($legs)@\($top.c | gsub("[[:space:][:cntrl:]]"; "_"))*\($top.l)"
              end' 2>/dev/null)" || fl_counts=""
        # ~<k> = distinct docs whose wrap digest was skipped this
        # shift (worker-digest-step.sh's skips.jsonl); unreadable reads ? too.
        fl_skips=""
        fl_ok "$fl_skips_log" && { fl_skips="$(fl_rows "$fl_skips_log" | jq -s -r 'map(.doc) | unique | length' 2>/dev/null)" || fl_skips=""; }
        case "$fl_recur" in ''|*[!0-9]*) fl_counts="" ;; esac
        case "$fl_skips" in ''|*[!0-9]*) fl_counts="" ;; esac
        if [ "$fl_digest" = ok ] && [ -n "$fl_counts" ] || [ "$fl_digest" = failed ]; then
            if [ "$fl_digest" = ok ]; then
                fails_summary="$fl_counts"
                [ "$fl_counts" = none ] || [ "$fl_recur" -eq 0 ] || fails_summary="$fails_summary!$fl_recur"
                [ "$fl_skips" -eq 0 ] || fails_summary="$fails_summary~$fl_skips"
            fi
            { mkdir -p "${fl_cache%/*}" && printf '%s %s\n' "$fl_key" "$fails_summary" > "$fl_cache.$$" && mv -f "$fl_cache.$$" "$fl_cache"; } 2>/dev/null || true  # swallow-ok: a cache that cannot be written is a miss next tick, never a failed tick
        fi
        fi
    fi
fi

# flakes=<rows>/<suites>@<top-suite>*<k> -- this repo's suite-flake
# ledger rows (run-shell-tests.sh) since the chief lock's `started`
# (the same shift boundary as fails=), read by scripts/observability/suite-flake-summary.sh
# (bounded tail, repo-id filtered). ABSENT unless a row is new this shift (or `?`
# when the ledger is unreadable), so a quiet shift changes no line. Advisory:
# chief-wait.sh's action key does not name it, so it wakes nothing. Env seams:
# SUITE_FLAKE_LEDGER, SUITE_FLAKE_REPO_ID, SUITE_FLAKE_TAIL_ROWS (the writer's).
flakes_tail=""
if [ -n "$console_doc" ] && [ -n "${fails_start:-}" ] && command -v jq >/dev/null 2>&1; then
    fk_since="$(printf '%s' "$fails_start" | jq -R -r 'fromdateiso8601? // empty' 2>/dev/null)"
    case "$fk_since" in ''|*[!0-9]*) fk_since="" ;; esac
    if [ -n "$fk_since" ]; then
        fk_out="$(bash "$REPO/scripts/observability/suite-flake-summary.sh" --since "$fk_since" --format tick 2>/dev/null | head -n 1)" || fk_out=""
        # printable-ASCII whitelist: Unicode whitespace in a suite name must not forge a field
        case "$fk_out" in ''|none) ;; *[!A-Za-z0-9._/+@*?-]*) ;; *) flakes_tail=" flakes=$fk_out" ;; esac
    fi
fi

# ready-mismatch=<flagged>/<ready>,nogo=<k>/<judged>[,ALERT]: READY claims a judge or
# the diff contradicts (ready_mismatch_scan above). ABSENT unless something is flagged or
# alerting, so a clean shift changes no line. Advisory: not in chief-wait's action key.
ready_tail=""
if [ -n "$console_doc" ]; then
    rm_out="$(ready_mismatch_scan "${console_doc%/*}" 2>/dev/null)" || rm_out=""  # swallow-ok: no readable data omits the advisory field
    rm_count="$(printf '%s\n' "$rm_out" | awk -F'\t' '$1 == "COUNT" { print $2, $3, $4, $5 }')"
    if [ -n "$rm_count" ]; then
        read -r rm_r rm_f rm_j rm_n <<< "$rm_count"
        rm_alert=""
        printf '%s\n' "$rm_out" | grep -q '^ALERT' && rm_alert=",ALERT"
        printf '%s\n' "$rm_out" | grep -q '^PARTIAL' && rm_alert="$rm_alert,partial"
        if [ "$rm_f" -gt 0 ] || [ -n "$rm_alert" ]; then
            ready_tail=" ready-mismatch=$rm_f/$rm_r,nogo=$rm_n/$rm_j$rm_alert"
        fi
    fi
fi

# parked=<worker>:<age>m,...: a headed worker whose newest trust-ledger row is a
# permission prompt nobody answered for TICK_PARKED_MIN minutes (default 5), i.e. it
# is sitting on the auto-mode confirmation dialog while its lock heartbeat stays
# fresh. ABSENT unless a worker is parked, so a quiet fleet changes no line. Read-only;
# parked-on-prompt.sh holds the rule and the seams (HIMMEL_TRUST_LEDGER_DIR).
parked_tail=""
parked_docs=()
for leg in $WORKERS_SPLIT; do parked_docs+=("$(resolve_doc "$leg")"); done
if [ "${#parked_docs[@]}" -gt 0 ]; then
    parked_out="$(bash "$HERE/parked-on-prompt.sh" "${parked_docs[@]}" 2>/dev/null | head -n 1)" || parked_out=""
    case "$parked_out" in ''|parked=none|'parked=?') ;; *[!A-Za-z0-9._:,=+@-]*) ;; parked=*) parked_tail=" $parked_out" ;; esac
fi

# station=BEHIND:<component>,...: the last station-sync.sh run (after a merge) left a
# component behind main. ABSENT when the station was current or no sync has run; it
# clears on the next sync. A file read only, so a quiet fleet changes no line.
station_tail=""
station_state="${TICK_STATION_STATE:-$HOME/.himmel/state/station-sync.state}"
if [ -r "$station_state" ]; then
    station_val="$(head -n 1 "$station_state" 2>/dev/null)" || station_val=""
    case "$station_val" in BEHIND:*[!A-Za-z0-9._,:-]*) ;; BEHIND:*) station_tail=" station=$station_val" ;; esac
fi
# alert-fail=<cadence>:<age>: cadence-alert.sh could not deliver a failure alert to
# Telegram; the marker line is `<UTC iso-ts> <cadence> <reason>`. ABSENT when no marker
# exists (the next delivered alert removes it). A file read only.
mon_tail=""
mon_state="${TICK_MONITOR_STATE:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/monitor/state}"
if [ -e "$mon_state" ]; then
    mon_line="$(head -n 1 "$mon_state" 2>/dev/null)" || mon_line=""  # swallow-ok: an unreadable monitor state prints mon-down=?, never recovery
    if [[ "$mon_line" =~ ^down[[:space:]]+([0-9]+)([[:space:]]|$) ]]; then
        mon_tail=" mon-down=${BASH_REMATCH[1]}"
    elif [ "$mon_line" != ok ]; then
        mon_tail=' mon-down=?'
    fi
fi
alertfail_tail=""
alertfail_mark="${CADENCE_ALERT_SEND_FAILED_MARK:-${HOME:-}/.himmel/state/cadence-alert-send-failed}"
if [ -s "$alertfail_mark" ]; then
    read -r af_ts af_leg _ < <(tail -n 1 "$alertfail_mark" 2>/dev/null | tr -d '\r') || true  # swallow-ok: an unreadable marker leaves no field
    af_epoch="$(date -u -d "${af_ts:-}" +%s 2>/dev/null)" || af_epoch=""  # gnu-ok: console kit is Linux-only; swallow-ok: an unparsable stamp reads as age ?
    case "${af_leg:-}" in
        ""|*[!A-Za-z0-9._-]*) ;;
        *)
            if [ -n "$af_epoch" ]; then
                af_age=$(( $(date +%s) - af_epoch )); [ "$af_age" -ge 0 ] || af_age=0
                if [ "$af_age" -ge 86400 ]; then af_age="$((af_age / 86400))d"
                elif [ "$af_age" -ge 3600 ]; then af_age="$((af_age / 3600))h"
                else af_age="$((af_age / 60))m"; fi
            else af_age="?"; fi
            alertfail_tail=" alert-fail=$af_leg:$af_age" ;;
    esac
fi
# stall=<pr>:<class>[,...]: open PRs pr-stall.sh calls stuck (conflict, no-ci,
# ci-slow, idle). ABSENT when none is stuck. A failed probe or STALL-UNKNOWN reads as the last
# cached value, else `?` (unknown, never "none"): the waiter keeps its saved set on `?`. The
# folded value, a failure included, is cached for TICK_STALL_TTL_MIN minutes (default 5; 0 = no
# cache) in TICK_STALL_CACHE, so an outage costs one probe run per window, not one per tick.
# Himmel's own repo only: pr-stall.sh reads one.
stall_tail=""
stall_probe="${TICK_STALL_PROBE:-$HERE/pr-stall.sh}"
stall_cache="${TICK_STALL_CACHE:-${HOME:-/tmp}/.himmel/state/tick-stall.cache}"
case "${TICK_STALL_TTL_MIN:-5}" in ""|*[!0-9]*) stall_ttl=5 ;; *) stall_ttl=$((10#${TICK_STALL_TTL_MIN:-5})) ;; esac
if [ "$prs" != none ] && { [ -n "${TICK_STALL_PROBE:-}" ] || [ "$pr_repo" = "$REPO" ]; } && [ -f "$stall_probe" ]; then
    stall_val="?"
    # swallow-ok: an unreadable cache reads as unknown
    [ -f "$stall_cache" ] && stall_val="$(cat "$stall_cache" 2>/dev/null)"
    stall_fresh=""
    # swallow-ok: an unreadable cache reads as stale and the probe runs
    [ "$stall_ttl" -gt 0 ] && [ -f "$stall_cache" ] && [ -n "$(find "$stall_cache" -mmin "-$stall_ttl" 2>/dev/null)" ] && stall_fresh=1
    tick_deadline_off
    if [ -z "$stall_fresh" ] && [ "${GH_READ_OFF:-}" != 1 ]; then
        if stall_rows="$(timeout -k 2 "$(tick_bound 60)" bash "$stall_probe" ${WORKERS_FROM:+--manifest "$WORKERS_FROM"} 2>/dev/null)"; then  # gnu-ok: console kit is Linux-only; swallow-ok: a failed probe keeps the last cached value
            stall_val="$(printf '%s\n' "$stall_rows" | awk '$1 == "STALL" && $2 ~ /^[0-9]+$/ && $3 ~ /^[a-z-]+$/ { printf "%s%s:%s", sep, $2, $3; sep = "," }')"
        fi
        if [ "$stall_ttl" -gt 0 ]; then
            # swallow-ok: a cache that cannot be written only costs the next tick a probe run
            { mkdir -p "${stall_cache%/*}" && printf '%s' "$stall_val" > "$stall_cache.$$" && mv "$stall_cache.$$" "$stall_cache"; } 2>/dev/null || true
        fi
    fi
    case "$stall_val" in ""|*[!0-9a-z:,?-]*) ;; *) stall_tail=" stall=$stall_val" ;; esac
fi
# doctor=<id>[,<id>...]: the WARN and FAIL check ids of himmel-doctor --json, sorted.
# ABSENT when the doctor is clean, TICK_DOCTOR_TTL_MIN is 0, or the doctor script is missing. The run
# is slow (about 10 s warm), so the id list is cached TICK_DOCTOR_TTL_MIN minutes (default 30) in
# TICK_DOCTOR_CACHE, a failure too: a failed run reads the last cached ids, else `?` (unknown,
# never "clean"): the waiter keeps its saved set on `?`.
doctor_tail=""
doctor_cmd="${TICK_DOCTOR_CMD:-$REPO/scripts/himmel-doctor.sh}"
doctor_cache="${TICK_DOCTOR_CACHE:-${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}/tick-doctor.cache}"
case "${TICK_DOCTOR_TTL_MIN:-30}" in ""|*[!0-9]*) doctor_ttl=30 ;; *) doctor_ttl=$((10#${TICK_DOCTOR_TTL_MIN:-30})) ;; esac
if [ "$doctor_ttl" -gt 0 ] && [ -f "$doctor_cmd" ] && command -v jq >/dev/null 2>&1; then
    doctor_val="?"
    # swallow-ok: an unreadable cache reads as unknown
    [ -f "$doctor_cache" ] && doctor_val="$(cat "$doctor_cache" 2>/dev/null)"
    doctor_fresh=""
    # swallow-ok: an unreadable cache reads as stale and the doctor runs
    [ -f "$doctor_cache" ] && [ -n "$(find "$doctor_cache" -mmin "-$doctor_ttl" 2>/dev/null)" ] && doctor_fresh=1
    # The run is detached (a full cold run outlasts the 120 s the waiter gives a tick): it writes
    # $doctor_cache.out, then .rc last. A tick folds a finished run into the cache and, when the cache
    # is stale and no run is live, starts one and waits up to TICK_DOCTOR_WAIT_SEC for it.
    # Two ticks share the cache, so a run is claimed by an atomic mkdir of $doctor_cache.run and a finished
    # run by an atomic rename of its .rc: one tick starts it, one tick folds it in.
    doctor_harvest() {
        local doctor_claim="$doctor_cache.rc.$$"
        mv "$doctor_cache.rc" "$doctor_claim" 2>/dev/null || return 0  # swallow-ok: no finished run, or another tick claimed it
        doctor_rc="$(cat "$doctor_claim" 2>/dev/null)"  # swallow-ok: an unreadable rc reads as a failed run
        rm -f "$doctor_claim"
        # The doctor exits 1 when a FAIL row exists; that run still answered. Any other code, or no rows, did not.
        # --json still prints a banner and a Summary line around the one-object-per-line rows: keep the object lines only.
        doctor_rows="$(sed -n '/^{/p' "$doctor_cache.out" 2>/dev/null)"  # swallow-ok: a missing output reads as no rows
        case "$doctor_rc" in
            0|1) if [ -n "$doctor_rows" ] && doctor_ids="$(printf '%s\n' "$doctor_rows" | jq -r 'select(type == "object" and (.sev == "WARN" or .sev == "FAIL")) | .id' 2>/dev/null)"; then  # swallow-ok: unparsable rows keep the last cached value
                     doctor_val="$(printf '%s\n' "$doctor_ids" | sed '/^$/d' | LC_ALL=C sort -u | paste -sd, -)"
                 fi ;;
        esac
        # swallow-ok: a cache that cannot be written only costs the next tick a doctor run
        { mkdir -p "${doctor_cache%/*}" && printf '%s' "$doctor_val" > "$doctor_cache.$$" && mv "$doctor_cache.$$" "$doctor_cache"; } 2>/dev/null || true
        rm -f "$doctor_cache.out"
        doctor_fresh=1
    }
    if [ -z "$doctor_fresh" ]; then
        doctor_harvest
    fi
    if [ -z "$doctor_fresh" ]; then
        mkdir -p "${doctor_cache%/*}" 2>/dev/null  # swallow-ok: an unwritable state dir leaves the value unknown
        # A run directory older than 15 min is a lost run (the run itself is capped at 10 min): clear it.
        [ -z "$(find "$doctor_cache.run" -maxdepth 0 -mmin +15 2>/dev/null)" ] || rmdir "$doctor_cache.run" 2>/dev/null  # swallow-ok: a run directory that cannot be cleared only keeps the old value
        if mkdir "$doctor_cache.run" 2>/dev/null; then  # swallow-ok: a taken run directory means a run is live
            rm -f "$doctor_cache.rc"
            # gnu-ok: console kit is Linux-only (setsid, timeout -k)
            # shellcheck disable=SC2016  # $1 and $2 expand in the inner shell, not here
            tick_detach setsid bash -c 'timeout -k 5 600 bash "$1" --json --no-color </dev/null >"$2.out" 2>/dev/null; echo $? >"$2.rc"; rmdir "$2.run"' _ "$doctor_cmd" "$doctor_cache" >/dev/null
        fi
        case "${TICK_DOCTOR_WAIT_SEC:-3}" in ""|*[!0-9]*) doctor_wait=3 ;; *) doctor_wait=$((10#${TICK_DOCTOR_WAIT_SEC:-3})) ;; esac
        doctor_polls=0
        while [ ! -f "$doctor_cache.rc" ] && [ -d "$doctor_cache.run" ] && [ "$doctor_polls" -lt $((doctor_wait * 5)) ]; do
            sleep 0.2  # gnu-ok: fractional sleep on the Linux-only console kit
            doctor_polls=$((doctor_polls + 1))
        done
        doctor_harvest
    fi
    case "$doctor_val" in ""|*[!0-9A-Za-z_,?.-]*) ;; *) doctor_tail=" doctor=$doctor_val" ;; esac
fi
# crfirst=#<pr>:<reason>:<age>[,...]: non-fork heads whose `ci:go` the
# reviewer gate has not released yet, with the reason it holds, and `#<pr>:manual-release`
# for a head labelled by hand. This is event point 5 of the CI release: the tick calls
# cr_first_release for every unreleased head from the ONE `gh pr list` above (no second
# list). ABSENT when the CI_GO_GATE variable is off/unset, or every head is released; `?` when the sweep
# outran its bound (TICK_DEADLINE_SEC's rest, never under TICK_CRFIRST_FLOOR_SEC, default 20 s); it
# wakes nothing. Himmel's own repo only. A CR-FIRST ALERT becomes an ACTION line below.
crfirst_tail=""
crfirst_alerts=""
if [ -n "$crfirst_rows" ] && [ -z "${pr_read_failed:-}" ] && [ "$pr_repo" = "$REPO" ] && [ -f "$HERE/../../lib/cr-first-release.sh" ]; then
    cf_floor="${TICK_CRFIRST_FLOOR_SEC:-20}"
    case "$cf_floor" in ''|*[!0-9]*) cf_floor=20 ;; esac
    cf_bound="$(tick_bound 120)"
    [ "$cf_bound" -ge "$cf_floor" ] || cf_bound="$cf_floor"
    cf_rc=0
    # shellcheck disable=SC2016
    cf_out="$(cd "$pr_repo" 2>/dev/null && printf '%s' "$crfirst_rows" | timeout -k 2 "$cf_bound" bash -c '. "$1" || exit 0; HIMMEL_CONSOLE_DOC=$2; export HIMMEL_CONSOLE_DOC; cr_first_sweep "$(_cmg_local_nwo)"' _ "$HERE/../../lib/cr-first-release.sh" "$console_doc" 2>/dev/null)" || cf_rc=$?  # gnu-ok: console kit is Linux-only; swallow-ok: the exit status is kept in cf_rc and read below
    case "$cf_rc" in
        0) ;;
        124 | 137) cf_out="crfirst=?" ;;
        *) cf_out="" ;;
    esac
    cf_val="$(printf '%s\n' "$cf_out" | sed -n 's/^crfirst=//p' | head -n 1)"
    case "$cf_val" in "") ;; '?') crfirst_tail=" crfirst=?" ;; *[!0-9A-Za-z:,._#-]*) ;; *) crfirst_tail=" crfirst=$cf_val" ;; esac
    crfirst_alerts="$(printf '%s\n' "$cf_out" | sed -n 's/^ALERT //p')"
fi
# busedge=MISSING:<label>[,...]: a held worker (lock FRESH or STALE) none of whose
# session names has a himmel-bus peer record naming this chief (the chief doc's stem),
# so it has no bus edge to the live console: never registered, or never adopted it.
# ABSENT when every held worker has a record, or when the bus has no peers dir (bus not in use).
# chief-wait.sh's wake key does not name it, so it wakes nothing. Env seam: TICK_BUS_PEERS_DIR.
busedge_tail=""
bus_peers_dir="${TICK_BUS_PEERS_DIR:-${XDG_STATE_HOME:-${HOME:-/nonexistent}/.local/state}/himmel/bus/peers}"
if [ -d "$bus_peers_dir" ]; then
    busedge_val=""
    be_console=""
    [ -z "$console_doc" ] || be_console="\"console\":\"$(basename "$console_doc" .md)\""
    while IFS=$'\t' read -r be_label be_lock be_cands; do
        [ -n "$be_label" ] || continue
        case "$be_lock" in FRESH|STALE) ;; *) continue ;; esac
        be_found=""
        for be_cand in ${be_cands//,/ }; do
            [ -f "$bus_peers_dir/$be_cand.json" ] || continue
            if [ -z "$be_console" ] || grep -qF -- "$be_console" "$bus_peers_dir/$be_cand.json"; then be_found=1; break; fi
        done
        [ -n "$be_found" ] || busedge_val="$(csv_add "$busedge_val" "$be_label")"
    done <<< "$leg_candmap"
    [ -z "$busedge_val" ] || busedge_tail=" busedge=MISSING:$busedge_val"
fi
# wakerstate=<label>:rc3|rc4|capped[,...]: a held worker whose bus-idle-waker ended on
# rc=3 (konsole refuses sendText) or rc=4 (the session is not the named claude), so
# its mail wakes nothing, or stopped re-waking at its rewake cap (`capped`: the same
# unread mail was typed --max-wakes times and nobody read it).
# bus-idle-waker.sh leaves the state file; ABSENT when none.
# Env seam: TICK_BUS_WAKER_DIR.
wakerstate_tail=""
bus_waker_dir="${TICK_BUS_WAKER_DIR:-${XDG_STATE_HOME:-${HOME:-/nonexistent}/.local/state}/himmel/bus-waker}"
if [ -d "$bus_waker_dir" ]; then
    wakerstate_val=""
    while IFS=$'\t' read -r ws_label ws_lock ws_cands; do
        [ -n "$ws_label" ] || continue
        case "$ws_lock" in FRESH|STALE) ;; *) continue ;; esac
        for ws_cand in ${ws_cands//,/ }; do
            [ -f "$bus_waker_dir/$ws_cand" ] || continue
            ws_state="$(head -n 1 "$bus_waker_dir/$ws_cand" 2>/dev/null)" # swallow-ok: an unreadable state file reads as none
            case "$ws_state" in rc3|rc4|capped) wakerstate_val="$(csv_add "$wakerstate_val" "$ws_label:$ws_state")"; break ;; esac
        done
    done <<< "$leg_candmap"
    [ -z "$wakerstate_val" ] || wakerstate_tail=" wakerstate=$wakerstate_val"
fi
# deadwin=<label>:closed|held[,...]: a worker konsole (tabtitle
# HIMMEL-<n>-N<k>-...) with no child process -- its session was killed (OOM)
# and the window sits on "program crashed". ONE ps read, no per-window probe.
# It is TERMed (:closed) only when the worker's lock is free (FREE/WRAPPED) or a
# newer <tabtitle>-r<n> window with a live child is up; else :held (report only).
# A konsole younger than TICK_DEADWIN_GRACE seconds (default 30) has not spawned
# its child yet. ABSENT when none.
deadwin_tail=""; dw_closed=""
dw_grace="${TICK_DEADWIN_GRACE:-30}"
case "$dw_grace" in ""|*[!0-9]*) dw_grace=30 ;; esac
dw_ps="$(ps -ww -eo pid=,ppid=,etimes=,args= 2>/dev/null || ps -eo pid=,ppid=,etimes=,args= 2>/dev/null)" || dw_ps=""  # swallow-ok: an unreadable table reports no dead window, never a false one
if [ -n "$dw_ps" ]; then
    # one awk pass: per konsole worker window "<pid> <etimes> <tabtitle> <haschild>"
    dw_rows="$(printf '%s\n' "$dw_ps" | awk '
        { ppid_seen[$2] = 1 }
        $4 ~ /(^|\/)konsole$/ {
            tt = ""
            for (i = 5; i <= NF; i++) if ($i ~ /^tabtitle=/) { tt = substr($i, 10); break }
            if (tt ~ /^HIMMEL-[0-9]+-N[0-9]+[a-z]*-/) { pid[++n] = $1; et[n] = $3; ttl[n] = tt }
        }
        END { for (j = 1; j <= n; j++) print pid[j], et[j], ttl[j], (pid[j] in ppid_seen) ? 1 : 0 }')"
    while read -r dw_pid dw_et dw_tt dw_alive; do
        if [ -z "$dw_pid" ] || [ "$dw_alive" != 0 ]; then
            continue
        fi
        case "$dw_et" in ""|*[!0-9]*) continue ;; esac
        [ "$dw_et" -ge "$dw_grace" ] || continue
        dw_label="${dw_tt#HIMMEL-*-}"; dw_label="${dw_label%%-*}"
        dw_free=0
        while IFS=$'\t' read -r dw_l dw_s _; do
            [ "$dw_l" = "$dw_label" ] || continue
            case "$dw_s" in FREE|WRAPPED) dw_free=1 ;; esac
        done <<< "$leg_candmap"
        if [ "$dw_free" -eq 0 ]; then
            # a live relaunch: another worker window titled <tabtitle>-r<n> that has a child
            dw_base="$dw_tt"; dw_n=0
            if [[ "$dw_tt" =~ ^(.*)-r([0-9]+)$ ]]; then dw_base="${BASH_REMATCH[1]}"; dw_n="${BASH_REMATCH[2]}"; fi
            while read -r _ _ dw_rt dw_ra; do
                [ "$dw_ra" = 1 ] || continue
                if [[ "$dw_rt" =~ ^"$dw_base"-r([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" -gt "$dw_n" ]; then dw_free=1; fi
            done <<< "$dw_rows"
        fi
        if [ "$dw_free" -eq 1 ] && "${TICK_KILL_BIN:-kill}" -TERM "$dw_pid" 2>/dev/null; then
            dw_closed="$(csv_add "$dw_closed" "$dw_label")"
        else
            deadwin_tail="$(csv_add "$deadwin_tail" "$dw_label:held")"
        fi
    done <<< "$dw_rows"
fi
# A closed window leaves ps at once, so :closed is kept in a state file and
# re-reported for TICK_DEADWIN_KEEP seconds (default 300): chief-wait needs two
# consecutive samples off its saved key, and a one-tick report would be dropped.
dw_state="${TICK_STATE_DIR:-$HOME/.himmel/state}/tick-deadwin-closed"
dw_keep="${TICK_DEADWIN_KEEP:-300}"
case "$dw_keep" in ""|*[!0-9]*) dw_keep=300 ;; esac
dw_now="$(date +%s)"; dw_new_state=""
for dw_l in ${dw_closed//,/ }; do dw_new_state="$dw_new_state$dw_l $dw_now"$'\n'; done
if [ -r "$dw_state" ]; then
    while read -r dw_l dw_t; do
        case "$dw_t" in ""|*[!0-9]*) continue ;; esac
        [ $((dw_now - dw_t)) -lt "$dw_keep" ] || continue
        case ",$dw_closed," in *",$dw_l,"*) continue ;; esac
        dw_new_state="$dw_new_state$dw_l $dw_t"$'\n'
    done < "$dw_state"
fi
if [ -n "$dw_new_state" ]; then
    mkdir -p "${dw_state%/*}" 2>/dev/null && printf '%s' "$dw_new_state" > "$dw_state" 2>/dev/null  # swallow-ok: a failed state write only drops the closed re-report
    while read -r dw_l _; do [ -n "$dw_l" ] && deadwin_tail="$(csv_add "$deadwin_tail" "$dw_l:closed")"; done <<< "$dw_new_state"
elif [ -e "$dw_state" ]; then
    rm -f "$dw_state" 2>/dev/null  # swallow-ok: a stale state file is re-pruned next tick
fi
[ -z "$deadwin_tail" ] || deadwin_tail=" deadwin=$deadwin_tail"

uc_disp_count() {
    [ -r "$console_doc" ] || { printf '0\n'; return 0; }
    grep -cE "^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?DISPOSITION $1 (closed([^A-Za-z]|\$)|parked [^ ]|given-up [^ ])" "$console_doc"
}
unclosed_tail=""
uc_csv=""
uc_state="${TICK_STATE_DIR:-$HOME/.himmel/state}/tick-unclosed${console_doc:+-$(basename "$console_doc" .md)}"
uc_now="$(date +%s)"
uc_win=","
while read -r _ _ uc_tt uc_child; do
    [ "$uc_child" = 1 ] || continue
    uc_l="${uc_tt#HIMMEL-*-}"; uc_l="${uc_l%%-*}"
    uc_win="$uc_win$uc_l,"
done <<< "${dw_rows:-}"
uc_new_state=""
for uc_e in ${legs_summary//,/ }; do
    uc_l="${uc_e%%:*}"; uc_s="${uc_e#*:}"
    case "$uc_s" in
        CLOSABLE) ;;
        WRAPPED|NOLIVE) case "$uc_win" in *",$uc_l,"*) ;; *) continue ;; esac ;;
        *) continue ;;
    esac
    uc_cnt="$(uc_disp_count "$uc_l")"
    uc_prev=""
    [ ! -r "$uc_state" ] || uc_prev="$(awk -v l="$uc_l" '$1 == l { print $2, $3; exit }' "$uc_state")"
    if [ -z "$uc_prev" ]; then
        uc_new_state="$uc_new_state$uc_l $uc_now $uc_cnt"$'\n'
        continue
    fi
    read -r uc_t uc_base <<< "$uc_prev"
    case "$uc_base" in ""|*[!0-9]*) uc_base=0 ;; esac
    uc_new_state="$uc_new_state$uc_l $uc_t $uc_base"$'\n'
    [ "$uc_cnt" -gt "$uc_base" ] || uc_csv="$(csv_add "$uc_csv" "$uc_l")"
done
if [ -n "$uc_new_state" ]; then
    { mkdir -p "${uc_state%/*}" && printf '%s' "$uc_new_state" > "$uc_state"; } || printf 'tick: cannot write %s\n' "$uc_state" >&2
elif [ -e "$uc_state" ]; then
    rm -f "$uc_state"
fi
[ -z "$uc_csv" ] || unclosed_tail=" unclosed=$uc_csv"

holdout_tail=""
[ -z "$holdout_summary" ] || holdout_tail=" holdout=$holdout_summary"

# closable=<n>: finished windows still open past TICK_CLOSABLE_MIN minutes.
# ABSENT when 0; run `close-wrapped-worker.sh --sweep --fleet <manifest>`.
closable_tail=""
[ "$closable_n" -eq 0 ] || closable_tail=" closable=$closable_n"
wrapped_open_tail=""
[ -z "$wrapped_open_csv" ] || wrapped_open_tail=" wrapped-open=$wrapped_open_csv"

fill="$(bash "$REPO/scripts/context-fill.sh" --percent 2>/dev/null)" || fill=""
case "$fill" in ''|*[!0-9]*) fill='?' ;; esac

inbox_summary=""
if [ -n "$root" ] && [ -d "$root/inbox" ]; then
    while IFS= read -r -d '' inbox_row; do
        inbox_size="${inbox_row%% *}"
        inbox_file="${inbox_row#* }"
        [ -f "$inbox_file" ] && [ -r "$inbox_file" ] || continue
        inbox_name="${inbox_file##*/}"
        inbox_name="${inbox_name%.md}"
        case "$inbox_size" in ''|*[!0-9]*) continue ;; esac
        # Hook delivery and native followers have different cursors. A wake
        # follower must never hide rulings the hook has not delivered yet.
        if [ -f "$root/inbox/.cursor/$inbox_name" ]; then
            tick_read_text cursor "$root/inbox/.cursor/$inbox_name" || cursor=0  # swallow-ok: a missing/unreadable cursor conservatively treats the inbox as unread
            case "$cursor" in ''|*[!0-9]*|????????????????*) cursor=0 ;; esac
        else
            tick_read_text cursor "$inbox_file.cursor" || cursor=0  # swallow-ok: a missing/unreadable cursor conservatively treats the inbox as unread
            case "$cursor" in ''|*[!0-9]*|0?*|????????????????*) cursor=0 ;; esac
            [ "$cursor" -le "$inbox_size" ] || cursor=0
        fi
        [ "$inbox_size" -gt "$((10#$cursor))" ] || continue
        # A partial final line is not deliverable by inbox-follow.sh yet.
        inbox_unread="$(tail -c +$((10#$cursor + 1)) "$inbox_file" 2>/dev/null; printf x)"  # swallow-ok: unreadable inboxes are not proven unread and are omitted
        case "$inbox_unread" in *$'\n'*) ;; *) continue ;; esac
        inbox_label="$(worker_label "$inbox_name")"
        inbox_summary="${inbox_summary:+$inbox_summary,}$inbox_label:$inbox_size/$cursor"
    done < <(stat -L --printf='%s %n\0' -- "$root"/inbox/*.md 2>/dev/null)  # gnu-ok: Linux-only kit; swallow-ok: no inbox file leaves nothing to read
fi
[ -n "$inbox_summary" ] || inbox_summary=none

# fleet=<live>/<cap> + capacity=. The census is usage-preflight.sh's
# own -- it counts native + claudex + reserved against HIMMEL_FLEET_CAP inline,
# in a script that exits, so its `FLEET ... total=<n>/<cap>` line is the seam
# (a second count here would be the drift this field exists to end). Run as a
# plain read: CADENCE_USAGE_LAUNCH stays empty so it can never refuse anything,
# and the ledger goes to /dev/null so a tick writes no cadence-ledger row.
fleet_cttl="${TICK_FLEET_CENSUS_TTL:-$((tick_wait_gap + 60))}"; case "$fleet_cttl" in '' | *[!0-9]*) fleet_cttl=$((tick_wait_gap + 60)) ;; esac
fleet_ckey="" fleet_cfile="" fleet_chit=0 fleet_out=""
[ "${CADENCE_USAGE_LANE:-${WORKER_SESSION_LANE:-native}}" != openrouter ] || fleet_cttl=0
if [ "$fleet_cttl" -gt 0 ]; then
    fleet_ckey="$(stat -L -c '%n %s %z' "$REPO/scripts/lib/usage-preflight.sh" "${HOME:-/nonexistent}/.himmel/config.json" 2>&1 | cksum | tr ' ' -)-$(printf '%s' "$REPO ${CADENCE_USAGE_LANE:-${WORKER_SESSION_LANE:-}} ${CADENCE_USAGE_CACHE:-} ${CLAUDE_USAGE_CACHE:-}" | cksum | tr ' ' -)"  # gnu-ok: Linux-only kit (stat -c)
    fleet_cfile="${TICK_STATE_DIR:-${HOME:-/nonexistent}/.himmel/state}/tick-fleet-census-$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)"
    fleet_cage="$(tick_cache_age "$fleet_cfile")"
    if [ -n "$fleet_cage" ] && [ "$fleet_cage" -lt "$fleet_cttl" ]; then
        { fleet_cbody="$(<"$fleet_cfile")"; } 2>/dev/null || fleet_cbody=""  # swallow-ok: an unreadable cache file is a miss
        if [ "${fleet_cbody%%$'\n'*}" = "$fleet_ckey" ]; then fleet_chit=1; fleet_out="${fleet_cbody#*$'\n'}"; fi
    fi
fi
if [ "$fleet_chit" != 1 ]; then
    fleet_out="$(CADENCE_USAGE_LAUNCH='' CADENCE_USAGE_LEDGER=/dev/null bash "$REPO/scripts/lib/usage-preflight.sh" 2>&1)" || fleet_out=""
    case "$fleet_out" in
        *'bank-preflight: FLEET '*total=*) [ -z "$fleet_cfile" ] || { printf '%s\n%s\n' "$fleet_ckey" "$fleet_out" > "$fleet_cfile.$$" && mv -f "$fleet_cfile.$$" "$fleet_cfile"; } 2>/dev/null || true ;;  # swallow-ok: a cache that cannot be written is a miss next tick, never a failed tick
    esac
fi
# usage= uses the selected lane's own preflight verdict. Keep
# or= below informational; it never stands in for the bank admission gate.
if [ "${CADENCE_USAGE_LANE:-${WORKER_SESSION_LANE:-native}}" = openrouter ]; then
    or_verdict="$(printf '%s\n' "$fleet_out" | grep -E '^(PROCEED|SKIPPED-BANK|BANK-UNKNOWN|SKIPPED-FLEET)$' | tail -n 1)"
    bank="openrouter:${or_verdict:-BANK-UNKNOWN}"
fi
fleet_total="$(printf '%s\n' "$fleet_out" | sed -n 's/^bank-preflight: FLEET .*total=\([0-9][0-9]*\)\/\([0-9][0-9]*\)$/\1 \2/p' | tail -n 1)"
supply=""
underfill_min="${TICK_UNDERFILL_MIN:-10}"
case "$underfill_min" in ''|*[!0-9]*) underfill_min=10 ;; esac
fleet_target=""
stale_attempts=""
stale_attempts_listing=""
if [ -n "$WORKERS_FROM" ] && [ -r "$WORKERS_FROM" ]; then
    fleet_rt_ttl="${TICK_FLEET_RT_TTL:-300}"; case "$fleet_rt_ttl" in ''|*[!0-9]*) fleet_rt_ttl=300 ;; esac
    fleet_rt_dir="${WORKERS_FROM%/*}"; [ "$fleet_rt_dir" != "$WORKERS_FROM" ] || fleet_rt_dir=.
    fleet_rt_key="v2-$({ cksum < "$WORKERS_FROM"; stat -L -c '%n %s %z' "$fleet_rt_dir/fleet-control.json" "$fleet_rt_dir"/*.fleet.json "${HOME:-/nonexistent}/.himmel/launch-refusals.jsonl" 2>&1; } | cksum | tr ' ' -)"  # gnu-ok: Linux-only kit (stat -c)
    fleet_rt_file="${TICK_STATE_DIR:-$HOME/.himmel/state}/tick-fleet-rt-$(printf '%s' "$WORKERS_FROM" | cksum | cut -d' ' -f1)"
    fleet_rt_age="$(tick_cache_age "$fleet_rt_file")"
    tick_now_s
    fleet_rt=""; fleet_rt_hit=0; fleet_rt_born="$tick_now"
    if [ -n "$fleet_rt_age" ] && [ "$fleet_rt_age" -ge 0 ] && [ "$fleet_rt_age" -lt "$fleet_rt_ttl" ] \
        && read -r fleet_rt_ckey fleet_rt_cached_born fleet_rt_cached 2>/dev/null < "$fleet_rt_file" \
        && [ "$fleet_rt_ckey" = "$fleet_rt_key" ] && [[ $fleet_rt_cached_born =~ ^[0-9]{1,12}$ ]] \
        && [ -n "$fleet_rt_cached" ]; then
        fleet_rt_answer_age=$((tick_now - 10#$fleet_rt_cached_born))
        if [ "$fleet_rt_answer_age" -ge 0 ] && [ "$fleet_rt_answer_age" -lt 900 ]; then
            fleet_rt_hit=1
            fleet_rt_born="$fleet_rt_cached_born"
            fleet_rt="$fleet_rt_cached"
        fi
        [ "$fleet_rt" != - ] || fleet_rt=""
    fi
    [ "$fleet_rt_hit" = 1 ] || fleet_rt="$(timeout -k 2 "$(tick_bound 20)" python3 -I -c '
import importlib.util, json, subprocess, sys, time
from pathlib import Path
spec = importlib.util.spec_from_file_location("fleet_runtime", sys.argv[1])
fr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fr)
manifest = Path(sys.argv[2]).absolute()
try:
    if "control" not in json.loads(manifest.read_text()):
        sys.exit(0)
    ack = fr.ack_read_only(manifest)
    deadline = time.monotonic() + 5
    stale = [r for r in ack["unknown"] + ack["launched"] if fr.session_ended(r, deadline)]
    print(ack["target"], len(stale))
except (fr.Refused, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
    print("? ?")
' "$HERE/../../lib/fleet_runtime.py" "$WORKERS_FROM" 2>/dev/null)" || fleet_rt="? ?"  # gnu-ok: Linux-only kit; swallow-ok: an unreadable control reads ?, never a clean 0
    if [ "$fleet_rt_hit" = 1 ]; then
        touch -c -h -m "$fleet_rt_file" 2>/dev/null || true  # swallow-ok: a cache stamp that cannot be renewed ages out on its previous time
    elif [ "$fleet_rt" != "? ?" ]; then
        { printf '%s %s %s\n' "$fleet_rt_key" "$fleet_rt_born" "${fleet_rt:--}" > "$fleet_rt_file.$$" && mv -f "$fleet_rt_file.$$" "$fleet_rt_file"; } 2>/dev/null || true  # swallow-ok: a cache that cannot be written is a miss next tick, never a failed tick
    fi
    if [ -n "$fleet_rt" ]; then
        fleet_target="${fleet_rt% *}"
        stale_attempts="${fleet_rt#* }"
        case "$stale_attempts" in
            ''|*[!0-9]*) stale_attempts='?' ;;
            0) ;;
            *) stale_attempts_listing="$(printf 'ACTION stale-attempts=%s: %s launch record(s) still hold family-target slots with no live session; list them: bash %q runtime ack --read-only --manifest %q (its settle commands are for you to type, the tick settles nothing: settle for an unknown attempt, attempt end for a launched one)' "$stale_attempts" "$stale_attempts" "$HERE/fleet-manifest.sh" "$WORKERS_FROM")" ;;
        esac
        case "$fleet_target" in ''|*[!0-9]*) fleet_target="" ;; esac
    fi
fi
if [ -n "$fleet_total" ]; then
    fleet_live="${fleet_total% *}"
    fleet_cap="${fleet_total#* }"
    fleet="$fleet_live/$fleet_cap"
    if [ -n "$fleet_target" ] && [ $((10#$fleet_target)) -lt $((10#$fleet_cap)) ]; then
        fleet="$fleet_live/$((10#$fleet_target))(policy-cap=$((10#$fleet_cap)))"
        fleet_cap=$((10#$fleet_target))
    fi
    # Last dispatch = newest <name>.launch.log under the chief work dir: the
    # file's final write is the "konsole launched" line, so its mtime is the
    # real window start (the sig- file is touched again at release, and lock
    # dirs are re-stamped by every heartbeat). The dir is fleet-wide, like the
    # census, so any chief's recent launch counts as capacity being filled.
    launch_dir="$(launch_dir_default)"
    recent_launch="$(find "$launch_dir" -maxdepth 2 -name '*.launch.log' -mmin "-$underfill_min" 2>/dev/null | head -n 1)"  # gnu-ok: console kit is Linux/KDE-only (headed-arm.sh); the launch logs it reads exist nowhere else
    if [ $((10#$fleet_live)) -ge $((10#$fleet_cap)) ] || [ -n "$recent_launch" ]; then
        capacity=ok
    else
        capacity="UNDERFILLED:$((10#$fleet_cap - 10#$fleet_live))"
        case "$pool_free" in
            '' | *[!0-9]*) ;;
            *) [ "$pool_free" -ge $((10#$fleet_cap - 10#$fleet_live)) ] || supply="SHORT:$pool_free" ;;
        esac
    fi
else
    fleet='?'
    capacity=unknown
fi

# reuse the fleet census, never read the metered account when
# no OpenRouter worker is live. This informational field is deliberately absent
# from chief-wait.sh's action key, so changing credit never wakes a waiter.
openrouter='?'
or_live="$(printf '%s\n' "$fleet_out" | sed -n 's/^bank-preflight: FLEET .*openrouter=\([0-9][0-9]*\) .*/\1/p' | tail -n 1)"
case "$or_live" in
    ''|*[!0-9]*) : ;;
    *)
        if [ "$or_live" -eq 0 ]; then
            openrouter=skip
        elif [ -r "$REPO/scripts/lanes/openrouter-cost.sh" ]; then
            or_cost="$(bash "$REPO/scripts/lanes/openrouter-cost.sh" 2>/dev/null)" || or_cost=''
            or_balance="${or_cost%% *}"
            case "$or_balance" in
                balance=\?|balance=[0-9]*:credit|balance=[0-9]*:key-limit_remaining) openrouter="${or_balance#balance=}" ;;
            esac
        fi
        ;;
esac

# orphans=: shell-tool wrappers older than TICK_ORPHAN_MIN minutes,
# joined to the owning session name -- a poll loop that outlives its wrapped
# worker (TaskStop on an agent does not reap the shell it spawned) surfaces at the
# next tick. Read-only; orphans=? when the process table cannot be read.
orphans_line="$(REPO="$REPO" bash "$HERE/orphan-loops.sh" 2>/dev/null | tail -n 1)" || orphans_line=""
orphans="${orphans_line#orphans=}"
[ -n "$orphans" ] || orphans='?'

# gql=<remaining>/<reset HH:MM>: the GitHub GraphQL budget, shared by
# every worker on the box, so a chief sees exhaustion coming instead of hitting it.
gql='?'
rest_main_line=''
rest_read_line=''
if [ "$quota_ready" -eq 1 ]; then
    if ghq_read main graphql && [ -n "$GHQ_REMAINING" ]; then
        case "$GHQ_STATE" in ok | refused) gql="$GHQ_REMAINING/$(tick_epoch_hm "$GHQ_RESET")" ;; esac
    fi
    for q_tok in main read; do
        q_line=''
        if ghq_read "$q_tok" core && [ -n "$GHQ_REMAINING" ] && [ -n "$GHQ_LIMIT" ]; then
            case "$GHQ_STATE" in
                ok | refused)
                    q_line="$GHQ_REMAINING/$GHQ_LIMIT reset $(tick_epoch_hm "$GHQ_RESET")"
                    if [ "$GHQ_LIMIT" -gt 0 ] && [ $((10#$GHQ_REMAINING * 100)) -lt $((10#$GHQ_LIMIT * 10)) ]; then q_line="$q_line LOW"; fi ;;
            esac
        fi
        if [ "$q_tok" = main ]; then rest_main_line="$q_line"; else rest_read_line="$q_line"; fi
    done
fi
rest_compact() { # <line> -> 4200/5000@14:05[!LOW]; nothing when the line is not a reading
    case "$1" in [0-9]*) printf '%s' "$1" | sed -e 's/ reset /@/' -e 's/ LOW$/!LOW/' ;; esac
}

# denials=<worker>:<n>[:SHIP-STEP|REPEAT|PAUSE-RISK]: rows
# scripts/hooks/log-classifier-denial.sh appended to the jsonl within the
# trailing window, grouped by the hook's own session_title (the worktree
# slug it captured) -- NOT reconciled against this tick's --workers labels.
# SHIP-STEP fires immediately on a denied ship-step command; PAUSE-RISK on 3+
# in the window or an all-time total approaching the auto-mode pause
# threshold (20); REPEAT on 2+ in the window with neither of the above.
# denials=skip when jq is missing or the log is unreadable; denials=none when
# the window is empty or the log does not exist yet. Grouping: a worktree
# row by its slug, any other row by <dir>#<session_id[0:8]> so a re-dispatched
# slug never inherits an old session's count. HARD RULE: input_head and
# reason_tag classify HERE, on this host, and are never printed into the tick
# line (or any later page) -- test-tick.sh and the hook's test pin it. Stateless like every other field here (no persisted
# cross-tick cursor), so "since the last tick" is approximated by a trailing
# window rather than a real cursor -- chief-wait's own key-diffing is what
# actually triggers a wake on a class change, not this field's count.
denials_window_min="${TICK_DENIALS_WINDOW_MIN:-30}"
case "$denials_window_min" in ''|*[!0-9]*) denials_window_min=30 ;; esac
denials_log="${HIMMEL_CLASSIFIER_DENIALS_LOG:-$HOME/.himmel/state/classifier-denials.jsonl}"
denials_summary=skip
denials_unavail=""
if command -v jq >/dev/null 2>&1 && [ -f "$denials_log" ]; then
    denials_cutoff="$(date -u -d "-${denials_window_min} minutes" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)"  # gnu-ok: Linux-only kit
    if [ -n "$denials_cutoff" ]; then
        # Bound the read (TICK_DENIALS_TAIL_MAX lines) so a tick's cost stays
        # flat regardless of how large the all-time jsonl has grown -- this
        # is a stateless trailing-window field (no persisted cursor), so a
        # tick is already an approximation; the tail cap just keeps that
        # approximation cheap too. The all-time total below counts within
        # this same bounded tail, not the true unbounded all-time count.
        denials_tail_max="${TICK_DENIALS_TAIL_MAX:-2000}"
        case "$denials_tail_max" in ''|*[!0-9]*) denials_tail_max=2000 ;; esac
        # jq -s needs the WHOLE input to parse before it emits anything, so
        # one malformed line anywhere in the tail would hide every valid
        # denial in it. Pre-filter line-by-line in raw-input mode first
        # (fromjson? never aborts the read, it just drops what doesn't
        # parse; select(type == "object") also drops valid scalars/arrays,
        # which would otherwise fail the field access below, and a row whose
        # input_head is not a string would fail test()), then slurp
        # only the lines that survived.
        # The hook rotates the log to <log>.1 past its byte cap, so read the
        # previous generation first: a window straddling a rotation must not
        # under-count and hide a PAUSE-RISK. (A missing .1 must not fail the
        # pipeline under pipefail, hence the -r guard, not a bare cat.)
        denials_summary="$( { [ -r "$denials_log.1" ] && cat "$denials_log.1"; cat "$denials_log"; } 2>/dev/null | tail -n "$denials_tail_max" | jq -R -c 'fromjson? | select(type == "object" and (.input_head | type) == "string")' 2>/dev/null | jq -s -r --arg cutoff "$denials_cutoff" '
            # A worktree row is labelled by its slug (the worker identity). Any
            # other cwd is a bare directory name a re-dispatched worker would
            # share with its predecessor, so it is labelled <name>#<sid8>
            # instead: one session, one count.
            def leg:
                (.session_title // "unknown") as $t
                | ((.session_id // "") | tostring | .[0:8]) as $sid
                | if (((.cwd // "") | tostring | test("/worktrees/")) or $sid == "") then $t
                  else "\($t)#\($sid)" end;
            def unavailable: ((.reason_tag // "") | tostring | startswith("Classifier unavailable"));
            ((.[0].ts // "" | tostring) | try fromdateiso8601 catch null) as $reach
            | (group_by(leg) | map(select(all(.[]; unavailable)) | .[0] | leg) | join(",")) as $legs
            | (if $legs != "" and $reach != null then "\($legs)@\($reach)" else "" end) as $unav
            | map(select(unavailable | not)) as $all
            | ($all | group_by(leg)
               | map({key: (.[0] | leg), value: length})
               | from_entries) as $totals
            | ($all | map(select(.ts >= $cutoff))) as $recent
            | ($recent | group_by(leg)) as $rgroups
            | if ($rgroups | length) == 0 then "none"
              else
                $rgroups
                | map(
                    (.[0] | leg) as $leg
                    | length as $n
                    | (any(.[]; (.input_head // "") | test("merge-on-green|go\\.sh|git push|gh pr (create|merge)|write-verdicts|pr-check"))) as $ship
                    | ($totals[$leg] // $n) as $total
                    | (if $ship then "SHIP-STEP"
                       elif ($total >= 18 or $n >= 3) then "PAUSE-RISK"
                       elif ($n >= 2) then "REPEAT"
                       else null end) as $class
                    | if $class then "\($leg):\($n):\($class)" else "\($leg):\($n)" end
                  )
                | join(",")
              end
            | "\(.)\t\($unav)"
        ' 2>/dev/null)" || denials_summary=""
        denials_unavail="${denials_summary#*$'\t'}"
        [ "$denials_unavail" != "$denials_summary" ] || denials_unavail=""
        denials_summary="${denials_summary%%$'\t'*}"
        [ -n "$denials_summary" ] || denials_summary=skip
    fi
elif command -v jq >/dev/null 2>&1 && [ ! -e "$denials_log" ]; then
    # No log yet = the hook never fired = no denials. "skip" would read as a
    # broken monitor and flap the chief-wait key against "none".
    denials_summary=none
fi

# ciq=<in_progress>/<cap>,mac=<n>/<cap>,q=<queued>,wait=<m>m[,SATURATED]
# one scripts/ci/queue-latency.sh probe per tick. SATURATED = queued jobs or
# oldest wait above zero on two consecutive known probes; the cap is report-only.
# The previous waiting/idle state lives in $TICK_STATE_DIR/tick-ciq-last (default
# ~/.himmel/state). The probe samples at most 32 live runs: sampled=true marks
# lower bounds, on a separate line when waiting is observed. A partial no-wait
# sample stays inline-labelled and reads ciq=unknown during a storm, as do API
# errors, a missing probe, timeout or malformed output; unknown neither sets nor
# clears state. TICK_CIQ_TIMEOUT bounds the probe (default 45 s); the probe also
# bounds API waiting to 30 s and returns unknown without a timeout binary.
# chief-wait.sh's wake key deliberately does not carry ciq: a changing queue
# count must not wake the chief.
ciq_summary=unknown
ciq_probe="$REPO/scripts/ci/queue-latency.sh"
if [ "$tick_fast" != 1 ] && [ -f "$ciq_probe" ]; then
    # shellcheck source=../../lib/timeout-bin.sh
    . "$HERE/../../lib/timeout-bin.sh" 2>/dev/null
    ciq_bound="${TICK_CIQ_TIMEOUT:-45}"
    case "$ciq_bound" in ''|*[!0-9]*) ciq_bound=45 ;; esac
    ciq_out="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound "$ciq_bound")"} bash "$ciq_probe" 2>/dev/null)" || ciq_out=""
    ciq_nums="$(printf '%s\n' "$ciq_out" | sed -n 's#^ci-queue: jobs_in_progress=\([0-9][0-9]*\)/\([0-9][0-9]*\) macos=\([0-9][0-9]*\)/\([0-9][0-9]*\) queued=\([0-9][0-9]*\) oldest_wait=\([0-9][0-9]*\)m$#\1 \2 \3 \4 \5 \6#p' | head -n 1)"
    if [ -n "$ciq_nums" ]; then
        read -r ciq_ip ciq_cap ciq_mac ciq_macmax ciq_q ciq_wait <<< "$ciq_nums"
        ciq_state="${TICK_STATE_DIR:-$HOME/.himmel/state}/tick-ciq-last"
        ciq_prev="$(cat "$ciq_state" 2>/dev/null)" || ciq_prev=""
        ciq_summary="$ciq_ip/$ciq_cap,mac=$ciq_mac/$ciq_macmax,q=$ciq_q,wait=${ciq_wait}m"
        ciq_current=idle
        if [ "$ciq_q" -gt 0 ] || [ "$ciq_wait" -gt 0 ]; then
            ciq_current=waiting
            if [ "$ciq_prev" = waiting ]; then
                ciq_summary="$ciq_summary,SATURATED"
            fi
        fi
        { mkdir -p "$(dirname "$ciq_state")" && printf '%s\n' "$ciq_current" > "$ciq_state"; } 2>/dev/null || true
    fi
fi

# ciguard=ok|OVER:<metric>[,<metric>]|unknown: the last ci-guardrail.sh read, from a cache a
# detached refresh fills every TICK_CIGUARD_MIN_SECS (default 600), with ciguard-age=<n>s. A full
# read takes over 60 s, past any bound a tick can afford, and needs a slice limit wider than the
# guardrail's own 25 s default. The script keeps the once-per-crossing memory
# ($TICK_STATE_DIR/tick-ciguard-state), so each "ALERT ..." line it prints is a NEW crossing: the
# refresh queues it in tick-ciguard-last.alerts and the next tick to print claims the file, so it
# becomes one ACTION line below; ciguard=OVER alone repeats for as long as the metric stays over.
# Only a read that exits 0 with a status line replaces the cache. A missing or corrupt cache, or
# one past TICK_CIGUARD_TTL (default 1800), is unknown. chief-wait.sh's wake key does not carry
# ciguard, and the waiter keeps only the TICK line: ciguard=OVER there is what a wake shows.
ciguard_summary=unknown
ciguard_age=""
ciguard_alerts=""
ciguard_base=""
ciguard_probe="${TICK_CIGUARD_PROBE:-$HERE/ci-guardrail.sh}"
if [ -f "$ciguard_probe" ]; then
    ciguard_base="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}/tick-ciguard-last"
    ciguard_gap="${TICK_CIGUARD_MIN_SECS:-600}"; case "$ciguard_gap" in '' | *[!0-9]*) ciguard_gap=600 ;; esac
    ciguard_ttl="${TICK_CIGUARD_TTL:-1800}"; case "$ciguard_ttl" in '' | *[!0-9]*) ciguard_ttl=1800 ;; esac
    ciguard_bound="${TICK_CIGUARD_TIMEOUT:-300}"; case "$ciguard_bound" in '' | *[!0-9]*) ciguard_bound=300 ;; esac
    # shellcheck disable=SC2016  # the inner script expands its own positional arguments
    # swallow-ok: a failed refresh leaves the cache to age, and past its TTL it reads unknown
    tick_section_refresh "$ciguard_base" "$ciguard_gap" 'out="$(CIGUARD_SLICE_TIMEOUT=120 timeout -k 2 "$2" bash "$3" 2>/dev/null)" || exit 0; status="$(printf "%s\n" "$out" | grep -E "^ciguard=(ok|unknown|OVER:[a-z0-9,-]*)\$" | head -n 1)"; [ -n "$status" ] || exit 0; printf "%s\n" "$out" | grep "^ALERT [a-z0-9-]*=" >>"$1.alerts"; printf "%s\n" "$status" >"$1.$$" && mv -f "$1.$$" "$1"; rm -f "$1.$$"' _ "$ciguard_base" "$ciguard_bound" "$ciguard_probe"
    ciguard_status="$(sed -n '1s#^ciguard=\(ok\|unknown\|OVER:[a-z0-9,-]*\)$#\1#p' "$ciguard_base" 2>/dev/null)"  # swallow-ok: no cache reads unknown
    if [ -n "$ciguard_status" ]; then
        ciguard_read_age="$(tick_cache_age "$ciguard_base")"
        [ -z "$ciguard_read_age" ] || ciguard_age="${ciguard_read_age}s"
        if [ -n "$ciguard_read_age" ] && [ "$ciguard_read_age" -lt "$ciguard_ttl" ]; then
            ciguard_summary="$ciguard_status"
        fi
    fi
fi

# cired=<n>|unknown: the open issues labelled ci-red, one bounded
# `gh issue list` read per tick on the read token, run from the PR repo checkout. A failed
# or timed-out read, or output that is not a count, reads unknown. Bounded by
# TICK_CIRED_TIMEOUT (default 15 s, so the three sequential probes stay inside the
# waiter's 120 s). chief-wait.sh's wake key does not carry cired, so a count change wakes nothing.
cired_summary=unknown
# shellcheck source=../../lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh" 2>/dev/null
cired_bound="${TICK_CIRED_TIMEOUT:-15}"
case "$cired_bound" in [1-9]|1[0-5]) ;; *) cired_bound=15 ;; esac
tick_deadline_off
cired_out="$(cd "$pr_repo" 2>/dev/null && ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound "$cired_bound")"} "$GH_READ_BIN" issue list --label ci-red --state open --limit 1000 --json number -q 'length' 2>/dev/null)" || cired_out=""  # swallow-ok: a failed read leaves cired=unknown
case "$cired_out" in ''|*[!0-9]*) ;; 1000) cired_summary='1000+' ;; *) cired_summary="$cired_out" ;; esac

redmain_lines=""
redmain_probe="${TICK_REDMAIN_PROBE:-$HERE/red-main-postmortem.sh}"
if [ "$tick_fast" != 1 ] && [ -f "$redmain_probe" ]; then
    tick_deadline_off
    redmain_lines="$(RED_MAIN_GH="${TICK_GH_CMD:-$GH_READ_BIN}" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound 20)"} bash "$redmain_probe" --repo "$pr_repo" 2>/dev/null | grep '^red-main run ')" || true  # swallow-ok: a probe killed at its bound keeps the lines it printed
fi

# vmrun=off|ok:<up>/<want>,busy=<n>|DISAGREE:<up>/<want>,online=<n>|DEAD|STUCK|
# FAILING: the himmel-vm self-hosted runner, one bounded `vm-runner.sh status
# --tick` call. DEAD = the repo variable is on but no unit is up; STUCK = a job
# past JOB_MAX+600 s; FAILING = a unit is up but its newest ci-runner journal
# line is an error, its journal is unreadable, or GitHub's runner count is
# unreadable; DISAGREE = more units have had a registered, unfinished runner for
# over CACHE_TTL+60 s than GitHub reports himmel-vm runners online (a fresher
# registration is still connecting and reads ok). Fewer online than units, with
# every runner idle or finished, is normal and reads ok.
# chief-wait.sh wakes only on a move to DEAD or STUCK; FAILING and DISAGREE
# are shown in the tick line but do not wake it. unknown = the probe is missing, failed or timed out.
vmrun_summary=unknown
vmrun_probe="${HIMMEL_VMRUN_PROBE:-$HERE/vm-runner.sh}"
if [ -f "$vmrun_probe" ]; then
    # shellcheck source=../../lib/timeout-bin.sh
    . "$HERE/../../lib/timeout-bin.sh" 2>/dev/null
    vmrun_out="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$(tick_bound 30)"} bash "$vmrun_probe" status --tick 2>/dev/null)" || vmrun_out=""
    case "$vmrun_out" in
        off|DEAD|STUCK|FAILING|DISAGREE:[0-9]*/[0-9]*,online=[0-9]*|ok:[0-9]*/[0-9]*,busy=[0-9]*) vmrun_summary="$vmrun_out" ;;
    esac
fi

vms_summary=""
vmorphan_summary="?"
vmlease_dir="${HOME:-/nonexistent}/.himmel/vm/leases"
if [ "$tick_fast" != 1 ]; then
    # shellcheck disable=SC2016  # the inner script expands its own positional argument
    tick_section_refresh "${TICK_STATE_DIR:-${HOME:-/nonexistent}/.himmel/state}/tick-vmlease-refresh" 120 'timeout 330 bash "$1" tick >/dev/null 2>&1' _ "${HIMMEL_VMLEASE_PROBE:-$HERE/../../vm/vm-lease.sh}"  # gnu-ok: chief kit is Linux-only
fi
vmlease_at="" vmlease_a="" vmlease_b=""
{ IFS= read -r vmlease_at; IFS= read -r vmlease_a; IFS= read -r vmlease_b; } 2>/dev/null <"$vmlease_dir/.tick.last" || :  # swallow-ok: no cache, or a short one, reads vmorphan=?
case "$vmlease_at" in
    '' | *[!0-9]*) ;;
    *)
        tick_now_s
        if [ $((tick_now - vmlease_at)) -le 600 ]; then
            case "$vmlease_a" in
                skipped) vmorphan_summary=skip ;;
                vms=*) case "$vmlease_b" in vmorphan=*) vms_summary="${vmlease_a#vms=}"; vmorphan_summary="${vmlease_b#vmorphan=}" ;; esac ;;
            esac
        fi ;;
esac

# tick=ARMED|MISSING|UNKNOWN: whether the periodic Monitor
# call that is SUPPOSED to invoke this script every 60 min (the chief
# template's `## Monitors` tick row, armed in ACTION ZERO step 10) is
# actually armed. F never armed it and its absence was invisible to F, to
# this script, and to the handover -- the whole point of this field is to
# stop that.
tick_status=UNKNOWN

# --burn: what each worker is actually paying per API call. The
# session name is the worker doc's stem without the -RESUME suffix - the same
# string headed-arm-worker.sh passes to `claude -n`, which is what worker-burn.sh
# matches on. A worker with no transcript yet (armed, not started) reports "?"
# rather than failing the tick.
burn_summary=""
if [ "$burn" -eq 1 ]; then
    for leg in $WORKERS_SPLIT; do
        stem="${leg##*/}"; stem="${stem%.md}"; stem="${stem%-RESUME}"
        burn_label="$(worker_label "$leg")"
        burn_line="$(bash "$REPO/scripts/lanes/worker-burn.sh" "$stem" 2>/dev/null)" || burn_line=""
        if [ -z "$burn_line" ]; then
            # the session name has no -YYYY-MM-DD suffix, and a
            # legacy-spelled doc's session is the derived <TICKET>-N<k> name; try
            # every candidate worker_identity names until one has a transcript.
            burn_ident="$(worker_identity "$leg")"
            burn_cands="${burn_ident#*$'\t'}"
            for burn_cand in ${burn_cands//,/ }; do
                [ "$burn_cand" = "$stem" ] && continue
                burn_line="$(bash "$REPO/scripts/lanes/worker-burn.sh" "$burn_cand" 2>/dev/null)" || burn_line=""
                [ -z "$burn_line" ] || break
            done
        fi
        if [ -n "$burn_line" ]; then
            burn_ft="$(printf '%s\n' "$burn_line" | sed -n 's/.*first-turn=\([^ ]*\).*/\1/p')"
            burn_avg="$(printf '%s\n' "$burn_line" | sed -n 's/.*avg-ctx=\([^ ]*\).*/\1/p')"
            # !SOFT / !HARD when the worker's cost-eq passed its budget (worker-budget.sh);
            # a line it cannot measure (rc 2) stays unmarked
            burn_mark=""
            bash "$HERE/worker-budget.sh" --from-line "$burn_line" >/dev/null 2>&1; burn_rc=$?  # swallow-ok: rc is the verdict; an unmeasurable line stays unmarked
            case "$burn_rc" in 4) burn_mark="!SOFT" ;; 3) burn_mark="!HARD" ;; esac
            burn_summary="$(csv_add "$burn_summary" "$burn_label:${burn_ft:-?}/${burn_avg:-?}$burn_mark")"
        else
            burn_summary="$(csv_add "$burn_summary" "$burn_label:?")"
        fi
    done
    [ -n "$burn_summary" ] || burn_summary=none
fi

# Claimed by rename right before printing, so two ticks can never both print one crossing, and
# under the refresh's lock, so a refresh still appending keeps the queue for the next tick.
if [ -n "$ciguard_base" ] && flock -n "$ciguard_base.lock" mv -f "$ciguard_base.alerts" "$ciguard_base.alerts.$$" 2>/dev/null; then  # prim-ok: nonblocking, a held lock only delays the queue a tick; gnu-ok: chief kit is Linux-only; swallow-ok: nothing queued is the normal quiet tick
    ciguard_alerts="$(grep '^ALERT [a-z0-9-]*=' "$ciguard_base.alerts.$$" || true)"  # swallow-ok: an empty queue prints nothing
    rm -f "$ciguard_base.alerts.$$"
fi

# deadline-over=<n>s: this tick passed TICK_DEADLINE_SEC by <n> s, so a probe that read unknown,
# ? or skip may only have run out of time. Absent on a tick inside the deadline.
deadline_over=""
[ "$SECONDS" -lt "$tick_deadline" ] || deadline_over="$((SECONDS - tick_deadline))s"

reads_summary=""
reads_retried=""
if [ -n "$tick_reads_file" ]; then
    reads_summary="$(awk '{ n[$1 "." $2]++ } END { printf "main:core%d+gql%d,read:core%d+gql%d", n["main.core"], n["main.graphql"], n["read.core"], n["read.graphql"] }' "$tick_reads_file" 2>/dev/null)" || reads_summary=""  # swallow-ok: an unreadable count file leaves reads= absent
    reads_retried="$(awk '$1 == "main" && NF > 2 { $1 = ""; $2 = ""; sub(/^ +/, ""); print }' "$tick_reads_file" 2>/dev/null)" || reads_retried=""  # swallow-ok: an unreadable count file prints no retried line
    rm -f "$tick_reads_file"
fi

if [ "$verbose" -eq 1 ]; then
    printf 'TICK %s\n' "$clock"
    printf 'heartbeat: %s\n' "$hb"
    printf 'worker-session locks: %s\n' "$legs_summary"
    printf 'livestate: %s\n' "$livestate_summary"
    printf 'worker-session processes: %s\n' "$procs"
    printf 'worker-session models: %s\n' "$models_summary"
    printf 'scheduled jobs: %s\n' "$at_count"
    printf 'suite locks: %s\n' "$suites"
    printf 'open PRs: %s\n' "$prs"
    printf 'ci-red issues: %s\n' "$cired_summary"
    printf 'unowned-prs: %s\n' "$unowned_prs"
    case "$dependabot" in
        '') ;;
        '?') printf 'dependabot: ?\n' ;;
        *) printf '%s\n' "$dependabot" | sed 's/^\([^:]*\):\([^:]*\):\([^:]*\):\(.*\)$/dependabot: \1 open, oldest \2, newest \3: \4/' ;;
    esac
    printf 'ext-prs: %s\n' "$ext_prs"
    [ -z "$relaunch" ] || printf 'relaunch: %s\n' "$relaunch"
    [ "$dispatch_summary" = none ] || printf 'dispatch: %s\n' "$dispatch_summary"
    printf 'subscription usage budget: %s\n' "$bank"
    [ -z "$vmspend" ] || printf 'vm spend today: %s\n' "$vmspend"
    printf 'fill: %s\n' "$fill"
    printf 'worker-session tails: %s\n' "$tails_summary"
    [ -z "$descs_summary" ] || printf 'worker-session descriptions: %s\n' "$descs_summary"
    [ -z "$cachettl_summary" ] || printf 'cachettl: %s\n' "$cachettl_summary"
    printf 'worker-session newest actionable bullets: %s\n' "$acts_summary"
    [ -z "$holds_summary" ] || printf 'worker-session holds: %s\n' "$holds_summary"
    case "$hreg_summary" in ''|0/0/0) ;; *) printf 'holds register (live-no-rows/stale/asks): %s\n' "$hreg_summary" ;; esac
    printf 'inbox size/cursor: %s\n' "$inbox_summary"
    printf 'tick monitor: %s\n' "$tick_status"
    # Printed only under --burn, so a plain --verbose tick is unchanged. An if,
    # not a `[ ] &&` one-liner: this is the last statement of the branch, so a
    # false test would become the script's exit status.
    if [ "$burn" -eq 1 ]; then
        printf 'worker-session burn (first-turn/avg-ctx): %s\n' "$burn_summary"
    fi
    printf 'fleet: %s\n' "$fleet"
    printf 'capacity: %s\n' "$capacity"
    [ -z "$stale_attempts" ] || printf 'stale-attempts: %s\n' "$stale_attempts"
    [ -z "$supply" ] || printf 'supply: %s\n' "$supply"
    printf 'gql: %s\n' "$gql"
    [ -z "$quota_items" ] || printf 'quota: %s\n' "$quota_items"
    case "$rest_main_line" in ''|'?'*) ;; *) printf 'rest main: %s\n' "$rest_main_line" ;; esac
    case "$rest_read_line" in ''|'?'*) ;; *) printf 'rest read: %s\n' "$rest_read_line" ;; esac
    [ -z "$reads_summary" ] || printf 'reads: %s\n' "$reads_summary"
    [ -z "$reads_retried" ] || printf '%s\n' "$reads_retried" | sed 's/^/reads retried on main: /'
    printf 'orphans: %s\n' "$orphans"
    printf 'nonces: %s\n' "$nonces_summary"
    printf 'worker-session set: %s\n' "$legset_summary"
    [ -z "$workerdoc_missing" ] || printf 'worker-session docs: MISSING:%s\n' "$workerdoc_missing"
    printf 'board: %s\n' "$board_summary"
    printf 'tracker: %s\n' "$tracker_summary"
    [ -z "$focus_summary" ] || printf 'focus: %s\n' "$focus_summary"
    [ -z "$sdrift_summary" ] || printf 'sdrift: %s\n' "$sdrift_summary"
    [ -z "$stale_summary" ] || printf 'stale: %s\n' "$stale_summary"
    [ -z "$unowned_summary" ] || printf 'unowned: %s\n' "$unowned_summary"
    printf 'denials: %s\n' "$denials_summary"
    printf 'ci cadence: %s\n' "$cadence_summary"
    printf 'failure review: %s\n' "$review_summary"
    printf 'ci queue: %s\n' "$ciq_summary"
    printf 'ci guardrail: %s%s\n' "$ciguard_summary" "${ciguard_age:+ (read $ciguard_age ago)}"
    [ -z "$deadline_over" ] || printf 'deadline over: %s\n' "$deadline_over"
    [ -z "$ciguard_alerts" ] || printf '%s\n' "$ciguard_alerts"
    while IFS= read -r redmain_line; do
        [ -z "$redmain_line" ] || printf 'red-main postmortem: %s\n' "$redmain_line"
    done <<< "$redmain_lines"
    printf 'plan-index: %s\n' "$plan_index_summary"
    printf 'OpenRouter: %s\n' "$openrouter"
    printf 'worker-session failures: %s\n' "$fails_summary"
    printf 'vm runner: %s\n' "$vmrun_summary"
    printf 'test VMs: %s\n' "${vms_summary:-none}"
    printf 'VM orphans: %s\n' "${vmorphan_summary:-none}"
    printf 'versionless-done: %s\n' "$vdone_summary"
    printf 'version mismatch: %s\n' "$vmismatch_summary"
    [ -z "$cap_summary" ] || printf 'residual-cap: %s\n' "$cap_summary"
    [ -z "$open_summary" ] || printf 'open: %s\n' "$open_summary"
    printf 'version leaks: %s\n' "$leaks_summary"
    printf 'rm-queue: %s\n' "$rm_queue"
    [ -z "$rm_refused" ] || printf 'rm-refused: %s\n' "$rm_refused"
    [ -z "$rm_blocked" ] || printf 'rm-blocked: %s\n' "$rm_blocked"
    [ -z "$prio_review" ] || printf 'prio-review: %s\n' "$prio_review"
    [ -z "$chief_placed" ] || printf 'chief-placed: %s\n' "$chief_placed"
    [ -z "$ask_apart" ] || printf 'ask-apart: %s\n' "$ask_apart"
    [ -z "$unplaced_f" ] || printf 'unplaced: %s\n' "$unplaced_f"
    [ -z "$serious_later" ] || printf 'serious-later: %s\n' "$serious_later"
    [ -z "$held_summary" ] || printf 'repair held: %s\n' "$held_summary"
    [ -z "$unfiled_summary" ] || printf 'repair unfiled: %s\n' "$unfiled_summary"
    [ -z "$repair_summary" ] || printf 'repair: %s\n' "$repair_summary"
    [ -z "$dbot_summary" ] || printf 'dependabot autoland: %s\n' "$dbot_summary"
    [ -z "$owed_summary" ] || printf 'owed: %s\n' "$owed_summary"
    printf 'leftover worktrees: %s%s\n' "$wto_summary" "${wtc_summary:+ (ceiling alarm $wtc_summary)}"
    [ -z "$flakes_tail" ] || printf 'suite flakes: %s\n' "${flakes_tail# flakes=}"
    [ "$effort_summary" = ok ] || printf 'effort: %s\n' "$effort_summary"
    [ -z "$ready_tail" ] || printf 'ready-mismatch: %s\n' "${ready_tail# ready-mismatch=}"
    [ -z "$parked_tail" ] || printf 'parked on prompt: %s\n' "${parked_tail# parked=}"
    [ -z "$closable_tail" ] || printf 'closable windows: %s\n' "${closable_tail# closable=}"
    [ -z "$deadwin_tail" ] || printf 'dead windows: %s\n' "${deadwin_tail# deadwin=}"
    [ -z "$unclosed_tail" ] || printf 'unclosed windows: %s\n' "${unclosed_tail# unclosed=}"
    [ -z "$busedge_tail" ] || printf 'bus edges: %s\n' "${busedge_tail# busedge=}"
    [ -z "$wakerstate_tail" ] || printf 'bus wakers: %s\n' "${wakerstate_tail# wakerstate=}"
    printf 'vault: %s\n' "$vault_summary"
    printf 'cloud: %s\n' "$cloud_summary"
    printf 'orphans-wip: %s%s\n' "$orphans_wip" "${orphans_wip_age:+ (read $orphans_wip_age ago)}"
    printf 'pool: %s\n' "$pool_summary"
    [ -z "$pool_unheld" ] || printf 'pool-unheld: %s\n' "$pool_unheld"
    printf 'pool-closed: %s\n' "$pool_closed"
    printf 'prio: %s\n' "$prio_summary"
    [ -z "$prio_stale" ] || printf 'prio-stale: %s\n' "$prio_stale"
    printf 'intake: %s%s\n' "$intake_summary" "${intake_age:+ (oldest $intake_age)}"
    printf 'pool-stale: %s\n' "$pool_stale"
    [ -z "$pool_holds_f" ] || printf 'pool-holds: %s\n' "$pool_holds_f"
    printf 'pool-changed: %s\n' "$pool_changed"
    [ -z "$held_hi" ] || printf 'held-hi: %s\n' "$held_hi"
    [ -z "$close_cand" ] || printf 'close-cand: %s\n' "$close_cand"
    printf 'chains: %s\n' "$chains_summary"
    printf 'residual-unversioned: %s\n' "$residual_unversioned"
    [ -z "$stall_tail" ] || printf 'stall: %s\n' "${stall_tail# stall=}"
    [ -z "$doctor_tail" ] || printf 'doctor: %s\n' "${doctor_tail# doctor=}"
    [ -z "$crfirst_tail" ] || printf 'crfirst: %s\n' "${crfirst_tail# crfirst=}"
    [ -z "$station_tail" ] || printf 'station: %s\n' "${station_tail# station=}"
    [ -z "$mon_tail" ] || printf 'mon-down: %s\n' "${mon_tail# mon-down=}"
    [ -z "$alertfail_tail" ] || printf 'alert-fail: %s\n' "${alertfail_tail# alert-fail=}"
    [ -z "$slotage_tail" ] || printf 'slot age: %s\n' "${slotage_tail# slotage=}"
    [ -z "$tmp_tail" ] || printf 'tmp: %s\n' "${tmp_tail# tmp=}"
    [ -z "$spare_tail" ] || printf 'spare: %s\n' "${spare_tail# spare=}"
    [ -z "$drift_tail" ] || printf 'drift: %s\n' "${drift_tail# drift=}"
else
    # Keep reader inputs even at their defaults: chief-wait.sh rejects
    # missing required fields, and capacity/unowned-prs/tracker clear streaks.
    # Only unconsumed healthy/default values are elided; unknowns stay visible.
    compact_field() {
        case "$1=$2" in
            *=|hb=ok|hb=skip|effort=ok|procs=0|models=none|ceiling=ok|atq=0|suites=0alive/0dead|\
            ext-prs=none|dispatch=none|review=none|acts=none|inbox=none|tick=UNKNOWN|burn=none|orphans=none|nonces=ok|nonces=skip|\
            plan-index=ok|plan-index=skip|or=skip|fails=none|fails=skip|\
            versionless-done=0|versionless-done=skip|vmismatch=skip|leaks=0|leaks=skip|rm-queue=0|rm-queue=skip|wt-orphans=0|pool-closed=skip|pool-closed=0/*|prio=skip|pool-stale=skip|pool-changed=skip|pool-changed=0|pool-unheld=0|pool-unheld=skip|INTAKE=0|INTAKE=skip|chains=ok|chains=skip|residual-unversioned=skip|residual-unversioned=0|\
            focus=ok|sdrift=0:*|stale=0:*|hreg=0/0/0|vmorphan=skip) return ;;
        esac
        printf ' %s=%s' "$1" "$2"
    }
    printf 'TICK %s' "$clock"
    compact_field hb "$hb"
    compact_field workers "$legs_summary"
    compact_field livestate "$livestate_summary"
    compact_field procs "$procs"
    compact_field models "$models_summary"
    compact_field ceiling "${ceiling_summary#ceiling=}"
    compact_field atq "$at_count"
    compact_field suites "$suites"
    compact_field prs "$prs"
    compact_field unowned-prs "$unowned_prs"
    compact_field dependabot "$dependabot"
    compact_field ext-prs "$ext_prs"
    compact_field relaunch "$relaunch"
    compact_field dispatch "$dispatch_summary"
    compact_field cadence "$cadence_summary"
    compact_field review "$review_summary"
    compact_field usage "$bank"
    compact_field vmspend "$vmspend"
    compact_field fill "$fill"
    compact_field tails "$tails_summary"
    compact_field cachettl "$cachettl_summary"
    compact_field acts "$acts_summary"
    compact_field holds "$holds_summary"
    compact_field hreg "$hreg_summary"
    compact_field effort "$effort_summary"
    compact_field inbox "$inbox_summary"
    compact_field tick "$tick_status"
    [ "$burn" -eq 0 ] || compact_field burn "$burn_summary"
    compact_field fleet "$fleet"
    compact_field capacity "$capacity"
    compact_field stale-attempts "$stale_attempts"
    compact_field gql "$gql"
    compact_field rest-main "$(rest_compact "$rest_main_line")"
    compact_field rest-read "$(rest_compact "$rest_read_line")"
    compact_field reads "$reads_summary"
    compact_field quota "$quota_items"
    compact_field orphans "$orphans"
    compact_field nonces "$nonces_summary"
    compact_field workerset "$legset_summary"
    compact_field workerdoc "${workerdoc_missing:+MISSING:$workerdoc_missing}"
    compact_field board "$board_summary"
    compact_field tracker "$tracker_summary"
    compact_field vault "$vault_summary"
    compact_field cloud "$cloud_summary"
    compact_field orphans-wip "$orphans_wip"
    compact_field orphans-wip-age "$orphans_wip_age"
    compact_field pool "$pool_summary"
    compact_field pool-closed "$pool_closed"
    compact_field prio "$prio_summary"
    compact_field prio-stale "$prio_stale"
    compact_field INTAKE "$intake_summary"
    compact_field INTAKE-AGE "$intake_age"
    compact_field pool-stale "$pool_stale"
    compact_field pool-holds "$pool_holds_f"
    compact_field pool-changed "$pool_changed"
    compact_field pool-parked "$pool_parked_n"
    compact_field pool-unheld "$pool_unheld"
    compact_field chief-owed "$pool_owed_n"
    compact_field blocked "$pool_blocked"
    compact_field chief-sign "$pool_chiefsign"
    compact_field rows-stale "$pool_rowsstale"
    compact_field held-hi "$held_hi"
    compact_field close-cand "$close_cand"
    compact_field supply "$supply"
    compact_field owed "$owed_summary"
    compact_field chains "$chains_summary"
    compact_field residual-unversioned "$residual_unversioned"
    compact_field denials "$denials_summary"
    compact_field denial-unavail "$denials_unavail"
    compact_field ciq "$ciq_summary"
    compact_field ciguard "$ciguard_summary"
    compact_field ciguard-age "$ciguard_age"
    compact_field deadline-over "$deadline_over"
    compact_field cired "$cired_summary"
    compact_field plan-index "$plan_index_summary"
    compact_field or "$openrouter"
    compact_field fails "$fails_summary"
    compact_field vmrun "$vmrun_summary"
    compact_field versionless-done "$vdone_summary"
    compact_field vmismatch "$vmismatch_summary"
    compact_field residual-cap "$cap_summary"
    compact_field open "$open_summary"
    compact_field leaks "$leaks_summary"
    compact_field rm-queue "$rm_queue"
    compact_field rm-refused "$rm_refused"
    compact_field rm-blocked "$rm_blocked"
    compact_field prio-review "$prio_review"
    compact_field chief-placed "$chief_placed"
    compact_field ask-apart "$ask_apart"
    compact_field unplaced "$unplaced_f"
    compact_field serious-later "$serious_later"
    compact_field held "$held_summary"
    compact_field unfiled "$unfiled_summary"
    compact_field repair "$repair_summary"
    compact_field dbot "$dbot_summary"
    compact_field wt-orphans "$wto_summary"
    compact_field wt-ceiling "$wtc_summary"
    compact_field focus "$focus_summary"
    compact_field sdrift "$sdrift_summary"
    compact_field stale "$stale_summary"
    compact_field unowned "$unowned_summary"
    compact_field arrivals "$arrivals_summary"
    compact_field vms "$vms_summary"
    compact_field vmorphan "$vmorphan_summary"
    printf '%s\n' "$flakes_tail$ready_tail$parked_tail$closable_tail$wrapped_open_tail$deadwin_tail$unclosed_tail$holdout_tail$busedge_tail$wakerstate_tail$stall_tail$doctor_tail$crfirst_tail$station_tail$mon_tail$alertfail_tail$slotage_tail$tmp_tail$spare_tail$drift_tail"
    if [ -n "$drift_wake" ]; then
        drift_dir="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"
        drift_claim="$drift_dir/tick-drift-wake-$(date -u +%F)"
        if mkdir -p "$drift_dir" 2>/dev/null && (set -C; : > "$drift_claim") 2>/dev/null; then  # swallow-ok: an unclaimable day prints no wake, never a repeated one
            printf 'WAKE drift-actionable %s\n' "$drift_wake"
            find "$drift_dir" -maxdepth 1 -name 'tick-drift-wake-*' -mtime +7 -delete 2>/dev/null  # gnu-ok: console kit is Linux-only # swallow-ok: an unprunable old claim is harmless
        fi
    fi
    if [ -n "$arrivals_wake" ]; then
        arr_sdir="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"
        arr_claim="$arr_sdir/tick-arrivals-wake-$(printf '%s' "$arr_dir" | cksum | cut -d' ' -f1)-$arr_now"
        if mkdir -p "$arr_sdir" 2>/dev/null && (set -C; : > "$arr_claim") 2>/dev/null; then  # swallow-ok: an unclaimable day prints no wake, never a repeated one
            printf 'WAKE arrivals-jump %s\n' "$arrivals_wake"
            find "$arr_sdir" -maxdepth 1 -name 'tick-arrivals-wake-*' -mtime +7 -delete 2>/dev/null  # gnu-ok: console kit is Linux-only # swallow-ok: an unprunable old claim is harmless
        fi
    fi
    [ -z "$stale_attempts_listing" ] || printf '%s\n' "$stale_attempts_listing"
    if [ -n "$holdout_summary" ]; then
        printf 'ACTION holdout=%s: an idle worker holds on an outside event; have it WRAP with what it owes written down, then bash %q watch %q add <pr> --head <sha> --comments <n> --reviews <n> and close-wrapped-worker.sh --fleet %q <doc> (chief-wait wakes you as WAKE pr-watch)\n' \
            "$holdout_summary" "$HERE/fleet-manifest.sh" "${WORKERS_FROM:-<manifest>}" "${WORKERS_FROM:-<manifest>}"
    fi
    while IFS= read -r crfirst_line; do
        [ -n "$crfirst_line" ] || continue
        printf 'ACTION cr-first %s\n' "$crfirst_line"
    done <<< "$crfirst_alerts"
    while IFS= read -r dispatch_line; do
        [ -n "$dispatch_line" ] || continue
        printf '%s\n' "$dispatch_line"
    done <<< "$dispatch_alerts"
    while IFS= read -r ciguard_line; do
        [ -n "$ciguard_line" ] || continue
        printf 'ACTION ci-guardrail %s: 500 or more jobs are running or queued: hold new dispatches until they drop below 500 and find the burst (chief-sections/monitors.md)\n' "${ciguard_line#ALERT }"
    done <<< "$ciguard_alerts"
    while IFS= read -r redmain_line; do
        [ -n "$redmain_line" ] || continue
        printf 'ACTION red-main-postmortem %s\n' "$redmain_line"
    done <<< "$redmain_lines"
    case "$vdone_summary" in
        ''|0|skip|unknown) ;;
        *) printf 'ACTION versionless-done=%s: bash %q --backfill (lists the fix; --apply needs operator approval)\n' "$vdone_summary" "$HERE/versionless-done.sh" ;;
    esac
    case "$leaks_summary" in
        ''|0|skip|'?') ;;
        *) printf 'ACTION leaks=%s: JIRA_PROJECT_KEY=%q node %q release leaks %q --mirror-root %q --comment  # posts one comment per leak (idempotent; without --comment it only lists them), the chief admits or removes each\n' "$leaks_summary" "$tick_project_key" "$lk_cli" "$leaks_version" "$nd_mirror" ;;
    esac
    if [ "$wto_summary" != "0" ] || [ -n "$wtc_summary" ]; then
        printf 'ACTION wt-orphans=%s%s: bash %q prune --orphans lists them; bash %q prune reclaims the merged and detached ones, the rest need a wrap or a salvage\n' \
            "$wto_summary" "${wtc_summary:+ wt-ceiling=$wtc_summary}" "$REPO/scripts/worktree.sh" "$REPO/scripts/worktree.sh"
    fi
    if [ "$owed_stale_n" -gt 0 ]; then
        printf -v owed_stale_line 'ACTION owed-stale=%s:%s: ' "$owed_stale_n" "$owed_stale_ids"
        owed_stale_sep=''
        if [ -n "$owed_stale_ticket_ids" ]; then
            printf -v owed_stale_clause 'a ticket you owe has no key after %sh (%s): file it, then bash %q close --bucket %q --id <id> --key <KEY> (chief-sections/owed.md)' \
                "$((owed_stale_secs / 3600))" "$owed_stale_ticket_ids" "$HERE/owe.sh" "${console_doc%/*}"
            owed_stale_line+="$owed_stale_clause"
            owed_stale_sep='; '
        fi
        if [ -n "$owed_stale_step_ids" ]; then
            printf -v owed_stale_clause 'an owed step is past its due date (%s): do it and close the row with its evidence (bash %q close --bucket %q --id <id> --key <commit sha or decision id>), or re-date it (bash %q add --bucket %q --chief <you> --kind step --key <KEY> --text "<KEY>: <step> by YYYY-MM-DD" --metadata %s, then close this row with the decision id)' \
                "$owed_stale_step_ids" "$HERE/owe.sh" "${console_doc%/*}" "$HERE/owe.sh" "${console_doc%/*}" \
                "'{\"actor\":\"<who>\",\"due\":\"YYYY-MM-DD\",\"action\":\"next-step\"}'"
            owed_stale_line+="$owed_stale_sep$owed_stale_clause"
        fi
        printf '%s\n' "$owed_stale_line"
    fi
    [ -z "$owed_event_actions" ] || printf '%s\n' "$owed_event_actions"
    case "$owed_spool_bad" in
        '') ;;
        file) printf 'ACTION owed-spool-bad=file: the owed spool could not be read or locked: python3 -I %q spool --check --spool %q\n' \
            "$HERE/owed-events.py" "$owed_spool" ;;
        *) printf 'ACTION owed-spool-bad=%s: python3 -I %q spool --check --spool %q lists them; rebuild a lost row with gh pr view <n> --repo <owner/name> --json body -q .body | python3 -I %q --owed-lines | python3 -I %q spool --key <KEY> --pr <n> --repo <owner/name> --spool %q, then drop the bad line with python3 -I %q spool --drop <line> --spool %q (chief-sections/owed.md)\n' \
            "$owed_spool_bad" "$HERE/owed-events.py" "$owed_spool" "${HERE%/scripts/handover/chief-kit}/scripts/lib/pr_remainder.py" \
            "$HERE/owed-events.py" "$owed_spool" "$HERE/owed-events.py" "$owed_spool" ;;
    esac
    decisions_file="${console_doc%/*}/specs/decisions/chief-decisions-$(date +%F).md"
    if [ "$handoff_bytes" -gt "$handoff_budget" ]; then
        printf 'ACTION handoff-over-budget=%s/%s: trim %q: move superseded rulings verbatim to %q, then tighten the Live state (chief-sections/live-state.md)\n' "$handoff_bytes" "$handoff_budget" "$handoff_file" "$decisions_file"
    fi
    if [ "$decisions_bytes" -gt "$decisions_budget" ]; then
        printf 'ACTION decisions-over-budget=%s/%s: move superseded rulings verbatim to %q and keep the active ones plus that path on the line (chief-sections/live-state.md)\n' "$decisions_bytes" "$decisions_budget" "$decisions_file"
    fi
    if [ "$livestate_bytes" -gt "$livestate_budget" ]; then
        printf 'ACTION livestate-over-budget=%s/%s: keep only the open workers and the last GO in the Live state; move shift history verbatim to %q (chief-sections/live-state.md)\n' "$livestate_bytes" "$livestate_budget" "${console_doc%/*}/specs/history/chief-live-state-${console_doc##*/}"
    fi
    if [ -n "$dc_unread" ]; then
        printf 'ACTION direction-companions-unread=%s/%s: Read the direction companion files now, in the bucket of %q:%s (the Current direction is one-line readings; the full text of every ruling is only in them)\n' "$dc_unread_n" "$dc_total" "$console_doc" "$dc_unread"
    fi
    if [ "$doc_bytes" -gt "$doc_read_budget" ]; then
        printf 'ACTION doc-over-read-limit=%s/%s: the whole doc will not read in one Read (25k tokens); move Results and queue and tracker history verbatim to %q (Current direction is shortened only by chief.sh next, never by hand)\n' "$doc_bytes" "$doc_read_budget" "${console_doc%/*}/specs/decisions/chief-history-$(date +%F).md"
    fi
fi
[ -z "$held_hi_lines" ] || printf '%s\n' "$held_hi_lines"
[ -z "$close_cand_lines" ] || printf '%s\n' "$close_cand_lines"
if [ "$emit_fp" -eq 1 ]; then
    printf 'board-fp=%s\n' "$board_fp"
    printf '%s\n' "$queue_lines"
fi
