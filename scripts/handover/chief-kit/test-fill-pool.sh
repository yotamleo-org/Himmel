#!/usr/bin/env bash
# shellcheck disable=SC2015
# Promise: the fleet fill's pool reader turns the dispatcher's listing into typed candidates and summary lines, and reads no pool it cannot trust (a pause, a stall, a cut run, an unreadable or absent record, an unknown overlap).
# Fixture only: every run is under `env -i`, so the record is found at the fixture handover root. FILL_POOL_PY overrides the script under test. bash 3.2-safe.
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE FLEET_FILL_POOL_DEADLINE POOL_RC POOL_SLEEP FILL_POOL_CMD
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="${FILL_POOL_PY:-$HERE/fill_pool.py}"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
START_S="$(date +%s)"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac; }
TAB="$(printf '\t')"
T() { local IFS="$TAB"; printf '%s' "$*"; }

# shellcheck source=../../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
TMP_ROOT="$(himmel_tmp_root)" && mkdir -p "$TMP_ROOT" || exit 1
WORK="$(mktemp -d "$TMP_ROOT/fill-pool-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" HANDOVER_DIR="$WORK/ho" USER_SLUG=tester
mkdir -p "$HOME" "$HANDOVER_DIR" "$WORK/b"

E() { env -i HOME="$HOME" PATH="$PATH" HANDOVER_DIR="$HANDOVER_DIR" USER_SLUG=tester TMPDIR="$WORK" "$@"; }

REC="$(E bash "$HERE/priority.sh" path)"
[ "${REC%%tester/*}" = "$HANDOVER_DIR/" ] && pass "fixture: the record path is under the fixture handover root" || { fail "fixture: the record path is outside the fixture handover root: $REC"; exit 1; }
mkdir -p "$(dirname "$REC")"

mkrec() {
    python3 -I - "$HERE" "$1" "$2" <<'PYEOF'
import json, sys
sys.path.insert(0, sys.argv[1])
import fill_order as fo
cand = json.load(open(sys.argv[3], encoding='utf-8'))
rec = {'rev': 1, 'prev': '', 'confirm': fo.confirm_code(0, cand), 'at': '2026-12-10T00:00:00Z', 'by': 'tester', 'decision': 1,
       'words': 'fixture order', 'yes': 'yes', 'plan': cand['plan'], 'overlay': cand['overlay']}
open(sys.argv[2], 'w', encoding='utf-8').write(json.dumps(rec, separators=(',', ':'), ensure_ascii=False) + '\n')
PYEOF
}
OV='{"kind":"emergency","title":"Stop the burn","opened":"2026-12-02","buckets":[{"id":"ov-a","title":"A","waves":[["ACME-101","ACME-102"],["ACME-103"]]},{"id":"ov-b","title":"B","waves":[["ACME-104"]]}]}'
PB='[{"id":"pa","title":"PA","waves":[["ACME-111"],["ACME-112","ACME-113"]]},{"id":"pb","title":"PB","waves":[["ACME-114"]]},{"id":"pc","title":"PC","waves":[["ACME-115"]]}]'
printf '{"plan":{"buckets":%s},"overlay":%s}\n' "$PB" "$OV" > "$WORK/r1.json"
mkrec "$REC" "$WORK/r1.json"
check "fixture: the r2-shaped record is one line" "1" "$(grep -c . "$REC")"
RECS="$WORK/stale-record.jsonl"
{ cat "$REC"; printf 'not json\n'; } > "$RECS"

SRC='# source mirror_age_min=4'
FO="# fill-order r1 $REC overlay=emergency"
LISTING="$WORK/listing"
LOG="$WORK/pool.log"
DOC="$WORK/doc.md"; FLEET="$WORK/b/fleet.json"
printf '# chief\n\n## Live state\n\nworkers: none\n' > "$DOC"
printf '{"schema":1,"workers":[]}\n' > "$FLEET"
lst() { printf '%s\n' "$@" > "$LISTING"; }
STUB="$WORK/pool-stub.sh"
cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
{
    printf 'ARGS'; printf ' %s' "$@"; printf '\n'
    printf 'ENV gh=%s stale=%s deadline=%s\n' "${NEXT_DISPATCH_GH_TIMEOUT-unset}" "${NEXT_DISPATCH_STALE_BUDGET-unset}" "${NEXT_DISPATCH_DEADLINE-unset}"
} > "$POOL_LOG"
[ -z "${POOL_SLEEP:-}" ] || sleep "$POOL_SLEEP"
root="$(cd "$(dirname "$0")" && pwd -P)"
real="$(realpath "$POOL_LISTING")" || exit 1
case "$real" in "$root"/*) cat "$real" ;; *) exit 1 ;; esac
exit "${POOL_RC:-0}"
EOF

RC=0; out=""
rdr() {
    out="$(E FILL_POOL_CMD="$STUB" POOL_LISTING="$LISTING" POOL_LOG="$LOG" POOL_RC="${POOL_RC:-0}" POOL_SLEEP="${POOL_SLEEP:-}" \
        ${FLEET_FILL_POOL_DEADLINE:+FLEET_FILL_POOL_DEADLINE=$FLEET_FILL_POOL_DEADLINE} \
        python3 -I "$PY" --doc "$DOC" --workers-from "$FLEET" --slack "${SLACK:-4}" "$@" 2>"$WORK/err")"
    RC=$?
}
ncand() { printf '%s\n' "$out" | grep -c '^CAND ' || true; }
line_of() { printf '%s\n' "$1" | grep "^$2" | head -n 1; }

lst "$SRC" \
    "$(T LOCAL ACME-101 High v1.0.1 'fresh one' files=scripts/a.sh,scripts/b.sh)" \
    "$(T RESUME ACME-102 Medium v1.0.1 'merged partial' files=scripts/c.sh 'status=To Do' last=- 'partial=PR #55 merged, Remaining: edit c')" \
    "$(T MERGED-NOT-CLOSED ACME-103 Medium v1.0.1 'done work' files=- 'status=In Review' last=2026-12-01)" \
    "$(T DESIGN ACME-104 NO-SPEC High v1.0.1 'needs a spec' files=-)" \
    "$(T SERIES LOCAL ACME-105,ACME-106 High v1.0.1 files=scripts/s.sh)" \
    "# why ACME-101 listed LOCAL tier 1" "# why ACME-102 listed RESUME tier 1" "# why ACME-104 listed DESIGN tier 1" \
    "$FO"
rdr
check "FP-kinds: three candidates" "3" "$(ncand)"
l101="$(line_of "$out" 'CAND ACME-101 ')"
has "FP-kinds: a fresh LOCAL row is a build" "$l101" "CAND ACME-101 build fresh row=LOCAL"
has "FP-kinds: the fresh row carries its files" "$l101" "files=scripts/a.sh,scripts/b.sh"
l102="$(line_of "$out" 'CAND ACME-102 ')"
has "FP-kinds: a To Do RESUME with partial= and no brief= is a build on a new branch" "$l102" "CAND ACME-102 build new-branch row=RESUME"
has "FP-kinds: the partial= text is carried" "$l102" "partial=PR #55 merged, Remaining: edit c"
has "FP-kinds: MERGED-NOT-CLOSED is a CLOSE line with the row's status" "$out" "CLOSE ACME-103 status=In Review"
lacks "FP-kinds: and no candidate" "$out" "CAND ACME-103"
has "FP-kinds: a DESIGN row is a design candidate" "$out" "CAND ACME-104 design design row=DESIGN"
has "FP-kinds: a SERIES row is SKIP series" "$out" "SKIP ACME-105 series"
lacks "FP-kinds: a series gives no candidate" "$out" "CAND ACME-105"
check "FP-kinds: exit 0 for a readable pool" "0" "$RC"

lst "$SRC" "$(T RESUME ACME-110 Medium v1.0.1 'checkpointed' files=- 'status=To Do' last=- 'brief=/b/resume-110.md')" "$FO"
rdr
has "FP-resume-doc: a RESUME row with brief= gives RESUME-DOC with the doc" "$out" "RESUME-DOC ACME-110 /b/resume-110.md"
check "FP-resume-doc: no candidate" "0" "$(ncand)"

lst "$SRC" \
    "$(T RESUME ACME-120 Medium v1.0.1 'in progress' files=- 'status=In Progress' last=2026-12-09)" \
    "$(T RESUME ACME-121 Medium v1.0.1 'in review' files=- 'status=In Review' last=- 'partial=PR #9 merged, Remaining: more')" \
    "$(T RESUME ACME-122 Medium v1.0.1 'in ci' files=- 'status=IN CI' last=-)" \
    "$(T RESUME ACME-123 Medium v1.0.1 'bare todo' files=- 'status=To Do' last=-)" \
    "$FO"
rdr
has "FP-resume-worker: In Progress" "$out" "RESUME-DOC ACME-120 - status=In Progress"
has "FP-resume-worker: In Review with a partial=" "$out" "RESUME-DOC ACME-121 - status=In Review"
has "FP-resume-worker: IN CI" "$out" "RESUME-DOC ACME-122 - status=IN CI"
has "FP-resume-worker: a To Do row with neither brief= nor partial=" "$out" "RESUME-DOC ACME-123 - status=To Do"
check "FP-resume-worker: no candidate" "0" "$(ncand)"

lst "$SRC" \
    "$(T LOCAL ACME-130 High v1.0.1 'proof row' files=- proof)" \
    "$(T LOCAL ACME-131 High v1.0.1 'staged proof' files=- proof-staging=vm)" \
    "$(T RESUME ACME-134 Medium v1.0.1 'resume proof' files=- 'status=In Progress' last=- proof)" \
    "# close-track total=1 merged-proof-owed=1" "$(T '# close-track' MERGED-PROOF-OWED ACME-132 'merged PR #7, proof due 2026-12-12')" \
    "# overdue-proof total=1 listed=1 cut=0" "$(T '# overdue-proof' ACME-133 2026-12-01 'pr:#8' 'run the replay')" \
    "# why ACME-130 listed LOCAL tier 1" "# why ACME-131 listed LOCAL tier 1" "$FO"
rdr
for k in 130 131 132 133 134; do
    check "FP-proof-none: one PROOF line for ACME-$k" "1" "$(printf '%s\n' "$out" | grep -c "^PROOF ACME-$k start a proof worker in T3\$")"
done
check "FP-proof-none: no candidate" "0" "$(ncand)"
check "FP-proof-none: the reader names no owe.sh to start" "0" "$(grep -c 'owe\.sh' "$PY")"

lst "$SRC" \
    "$(T STACKABLE ACME-140 'stack on 141')" "$(T NEXT-TIER ACME-141 Low v1.0.2 'later' files=-)" "$(T BOGUS ACME-142 x)" \
    "$(T '# close-track' LOST-DEFERRAL ACME-143 'ACME-143 -> ACME-144 (Won'"'"'t Do)')" \
    "$(T '# close-track' PROOF-FAILED-ON-DONE ACME-145 'proof failed')" \
    "$(T '# close-track' IN-PROGRESS ACME-146 'partial PR #3: x')" \
    "$(T '# close-track' PARTIAL-TODO ACME-147 'partial PR #4: y')" \
    "$(T '# close-track' MERGED-NOT-CLOSED ACME-148 'merged on main abc1234')" "$FO"
rdr
check "FP-failclosed: no candidate for STACKABLE, NEXT-TIER, an unknown row or a close-track row" "0" "$(ncand)"
has "FP-failclosed: LOST-DEFERRAL is a TRACK line" "$out" "TRACK LOST-DEFERRAL ACME-143"
has "FP-failclosed: PROOF-FAILED-ON-DONE is a TRACK line" "$out" "TRACK PROOF-FAILED-ON-DONE ACME-145"
has "FP-failclosed: IN-PROGRESS is a TRACK line" "$out" "TRACK IN-PROGRESS ACME-146"
has "FP-failclosed: PARTIAL-TODO is a TRACK line" "$out" "TRACK PARTIAL-TODO ACME-147"
has "FP-failclosed: the cross-version MERGED-NOT-CLOSED summary is a TRACK line" "$out" "TRACK MERGED-NOT-CLOSED ACME-148"
lacks "FP-failclosed: a close-track row is never a PROOF line" "$out" "PROOF ACME-143"
check "FP-failclosed: not a stop" "0" "$RC"

lst '# quota-pause QUOTA-PAUSE gh budget low' "$(T LOCAL ACME-150 High v1.0.1 x files=-)" "# why ACME-150 listed LOCAL tier 1"; rdr
has "FP-pause: a line 1 quota pause is STOP pool-unread" "$out" "STOP pool-unread"
check "FP-pause: quota pause gives no candidate" "0" "$(ncand)"
check "FP-pause: a STOP exits 3" "3" "$RC"
lst '# gh-stall GH-STALL read timed out' "$(T LOCAL ACME-150 High v1.0.1 x files=-)"; rdr
has "FP-pause: a line 1 gh stall is STOP pool-unread" "$out" "STOP pool-unread"
lst '# quota-pause QUOTA-PAUSE gh budget low' '# stale-gh rows=3 skipped=open-prs prs=none' "$(T LOCAL ACME-150 High v1.0.1 x files=- stale-gh)"; rdr
has "FP-pause: a stale-gh line at line 2 under a pause is STOP pool-unread" "$out" "STOP pool-unread"
check "FP-pause: and no candidate" "0" "$(ncand)"
lst "$SRC" "$(T LOCAL ACME-151 High v1.0.1 x files=-)" '# stale-gh rows=1 skipped=open-prs prs=none' "# why ACME-151 listed LOCAL tier 1" "$FO"; rdr
has "FP-pause: a stale-gh line anywhere is STOP pool-unread" "$out" "STOP pool-unread"
lst "$SRC" "$(T LOCAL ACME-152 High v1.0.1 x files=-)" "# why ACME-152 listed LOCAL tier 1" "$FO"; rdr
lacks "FP-pause: a listing opening with a source line and no stale-gh line is read" "$out" "STOP"
check "FP-pause: one candidate" "1" "$(ncand)"
lst "$(T LOCAL ACME-153 High v1.0.1 x files=-)" "# why ACME-153 listed LOCAL tier 1" "$FO"; rdr
has "FP-pause: a listing without its source line is not trusted" "$out" "STOP pool-unread"

lst "$SRC" "$FO"
t0="$(date +%s)"
POOL_SLEEP=600 FLEET_FILL_POOL_DEADLINE=1 rdr
t1="$(date +%s)"
has "FP-timeout: a command that outlives pool_s + 5 is STOP pool-unread" "$out" "STOP pool-unread"
check "FP-timeout: the reader waited about 6 s and no more than 12" "yes" "$([ $((t1 - t0)) -ge 5 ] && [ $((t1 - t0)) -le 12 ] && echo yes || echo "no ($((t1 - t0)) s)")"
POOL_RC=3 rdr
has "FP-timeout: a non-zero exit is STOP pool-unread" "$out" "STOP pool-unread"
check "FP-timeout: and no candidate" "0" "$(ncand)"

lst "$SRC" "$FO"
rdr
args="$(sed -n 's/^ARGS //p' "$LOG")"
has "FP-env: the flags" "$args" "--no-classify --priority-pool-only --dispositions --why --top 50 --doc $DOC --workers-from $FLEET"
has "FP-env: the gh timeout" "$(cat "$LOG")" "gh=10"
has "FP-env: the stale budget" "$(cat "$LOG")" "stale=0"
has "FP-env: the deadline defaults to 120" "$(cat "$LOG")" "deadline=120"
SLACK=30 rdr
has "FP-env: --top is twice the slack above 25" "$(sed -n 's/^ARGS //p' "$LOG")" "--top 60 "
FLEET_FILL_POOL_DEADLINE=77 rdr
has "FP-env: the deadline follows FLEET_FILL_POOL_DEADLINE" "$(cat "$LOG")" "deadline=77"
envchk="$(E FILL_POOL_CMD="$STUB" POOL_LISTING="$LISTING" POOL_LOG="$LOG" python3 -I - "$PY" "$DOC" "$FLEET" <<'PYEOF'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location('fill_pool', sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
before = dict(os.environ)
mod.read_pool(sys.argv[2], sys.argv[3], 4)
print('same' if before == dict(os.environ) else 'changed')
PYEOF
)"
check "FP-env: the reader's own env is unchanged after the read" "same" "$envchk"

fo_rows="$(python3 -I - "$HERE" "$REC" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
import fill_order as fo
o = fo.load(sys.argv[2])
for key, (level, bi, wi, pi) in sorted(o.rank.items()):
    tid = o.overlay['buckets'][bi]['id'] if level == 0 else o.plan['buckets'][bi]['id']
    print('%s track=%s wave=%d pos=%d' % (key, tid, wi, pi))
PYEOF
)"
check "FP-tracks: the fixture record ranks nine keys" "9" "$(printf '%s\n' "$fo_rows" | grep -c .)"
rows=""; whys=""
for k in 101 102 103 104 111 112 113 114 115; do
    rows="$rows$(T LOCAL ACME-$k High v1.0.1 "t$k" files=scripts/t$k.sh)"$'\n'
    whys="$whys# why ACME-$k listed LOCAL tier 1"$'\n'
done
printf '%s\n%s%s%s\n' "$SRC" "$rows" "$whys" "$FO" > "$LISTING"
rdr
got="$(printf '%s\n' "$out" | grep '^CAND ' | awk '{ v = ""; for (i = 3; i <= NF; i++) if ($i ~ /^(track|wave|pos)=/) v = v " " $i; print $2 v }' | sort)"
check "FP-tracks: every record key's track, wave and position equal fill_order.load's rank" "$fo_rows" "$got"
has "FP-tracks: an overlay key is read through overlay['buckets']" "$got" "ACME-104 track=ov-b wave=0 pos=0"
has "FP-tracks: a plan key is read through plan['buckets']" "$got" "ACME-113 track=pa wave=1 pos=1"
lst "$SRC" "$(T LOCAL ACME-190 High v1.0.1 outside files=-)" "# why ACME-190 listed LOCAL tier 2" "$FO"; rdr
has "FP-tracks: a key outside the record has no track" "$out" "CAND ACME-190 build fresh row=LOCAL track=- wave=- pos=-"
has "FP-tracks: and its tier from the why line" "$out" "tier=2"

lst "$SRC" "$(T LOCAL ACME-191 High v1.0.1 nowhy files=-)" "$FO"; rdr
has "I3: a listed key with no why line is SKIP tier-unread" "$out" "SKIP ACME-191 tier-unread"
check "I3: and no candidate" "0" "$(ncand)"

HELD='held by fill-order r1: bucket pb (waits on operator)'
lst "$SRC" \
    "$(T LOCAL ACME-112 High v1.0.1 'same track, not held in the listing' files=-)" "# why ACME-112 listed LOCAL tier 1" \
    "# drop ACME-114 $HELD" "# pool-gated ACME-115 $HELD" "# disposition ACME-113 $HELD" "$FO"
rdr
has "FP-held: a drop line is SKIP track-held" "$out" "SKIP ACME-114 track-held pb waits on operator"
has "FP-held: a pool-gated line is SKIP track-held" "$out" "SKIP ACME-115 track-held pb waits on operator"
has "FP-held: a disposition line is SKIP track-held" "$out" "SKIP ACME-113 track-held pb waits on operator"
has "FP-held: held state comes only from the dispatcher: a key the listing does not hold is still a candidate" "$out" "CAND ACME-112 build fresh row=LOCAL track=pa"
lst "$SRC" "# drop ACME-116 held by fill-order rX: nonsense" "$FO"; rdr
has "FP-held: a held reason the reader cannot parse is SKIP track-held-unread" "$out" "SKIP ACME-116 track-held-unread"

lst "$SRC" "$(T LOCAL ACME-160 High v1.0.1 x files=-)" "# why ACME-160 listed LOCAL tier 1"; rdr
has "FP-absent: no fill-order line in a managed bucket is STOP fill-order-absent" "$out" "STOP fill-order-absent"
check "FP-absent: and no candidate" "0" "$(ncand)"
lst "$SRC" "# fill-order absent none"; rdr
has "FP-absent: absent none in a managed bucket" "$out" "STOP fill-order-absent"
lst "$SRC" "# fill-order absent $WORK/none.jsonl"; rdr
has "FP-absent: absent <path> in a managed bucket" "$out" "STOP fill-order-absent"
lst "$SRC" "# fill-order unreadable $WORK/x.jsonl cannot read the record"; rdr
has "FP-absent: unreadable is STOP fill-order-unread" "$out" "STOP fill-order-unread"
lst "$SRC" "$(T LOCAL ACME-111 High v1.0.1 x files=-)" "# why ACME-111 listed LOCAL tier 1" "# fill-order stale r1 $RECS overlay=emergency line 2: not JSON"; rdr
has "FP-absent: stale is WARN" "$out" "WARN fill-order-stale"
lacks "FP-absent: and not a stop" "$out" "STOP"
has "FP-absent: the stale record still ranks (the revision in force)" "$out" "CAND ACME-111 build fresh row=LOCAL track=pa"
lst "$SRC" "# fill-order absent none"; rdr --unmanaged
has "FP-absent: absent in an unmanaged bucket is WARN" "$out" "WARN fill-order-absent"
lacks "FP-absent: and not a stop" "$out" "STOP"
lst "$SRC" "# fill-order r2 $REC overlay=emergency"; rdr
has "I48: a load whose rev differs from the listing's is STOP fill-order-unread" "$out" "STOP fill-order-unread"
lst "$SRC" "# fill-order r1 $WORK/gone.jsonl overlay=none"; rdr
has "I48: a record path that does not load is STOP fill-order-unread" "$out" "STOP fill-order-unread"
lst "$SRC" "$(T LOCAL ACME-111 High v1.0.1 x files=-)" "# why ACME-111 listed LOCAL tier 1" "# drop ACME-116 held by line l-4 (parked word:operator)" "# lines n=3"; rdr
lacks "FP-lines: the lines' header is an order, not a missing fill order" "$out" "STOP"
has "FP-lines: its row is a candidate" "$out" "CAND ACME-111 build fresh row=LOCAL"
has "FP-lines: a held line is SKIP track-held" "$out" "SKIP ACME-116 track-held l-4 parked word:operator"
lst "$SRC" "$(T LOCAL ACME-111 High v1.0.1 x files=-)" "# why ACME-111 listed LOCAL tier 1" "# lines unreadable timed out" "$FO"; rdr
has "FP-lines: unreadable lines are STOP fill-order-unread" "$out" "STOP fill-order-unread"
lacks "FP-lines: unreadable lines offer no candidate" "$out" "CAND ACME-111"

lst "$SRC" "$(T LOCAL ACME-170 High v1.0.1 x files=scripts/x.sh)" "# overlap unknown for open PRs" "# why ACME-170 listed LOCAL tier 1" "$FO"; rdr
has "FP-overlap: an unknown overlap is STOP overlap-unknown with its holder" "$out" "STOP overlap-unknown for open PRs"
check "FP-overlap: and no candidate" "0" "$(ncand)"
lst "$SRC" "$(T LOCAL ACME-171 High v1.0.1 x files=scripts/x.sh)" "# overlap ACME-171 scripts/x.sh with live worker 3" "# why ACME-171 listed LOCAL tier 1" "# disposition ACME-171 listed LOCAL" "$FO"; rdr
check "I5/I8: a known overlap and a disposition do not stop the read" "1" "$(ncand)"
has "I5: the pair is returned for the planner" "$out" "OVERLAP ACME-171 scripts/x.sh with live worker 3"

lst "$SRC" \
    "$(T RESUME ACME-12408 Medium v1.0.1 'check 25' files=scripts/x.sh 'status=To Do' last=- 'partial=PR #6500 merged, Remaining: check 25')" \
    "$(T '# close-track' MERGED-PROOF-OWED ACME-12467 'merged PR #7100, proof due 2026-12-12')" \
    "$(T '# close-track' MERGED-PROOF-OWED ACME-12468 'merged PR #7101, proof due 2026-12-12')" \
    "$(T '# close-track' MERGED-PROOF-OWED ACME-11978 'merged PR #7102, proof due 2026-12-13')" \
    "$(T '# close-track' MERGED-PROOF-OWED ACME-11800 'merged PR #7103, proof due 2026-12-14')" \
    "$(T '# close-track' MERGED-PROOF-OWED ACME-10497 'merged PR #7104, proof due 2026-12-11')" \
    "# why ACME-12408 listed RESUME tier 1" "$FO"
rdr
for k in 12467 12468 11978 11800 10497; do
    has "FP-six: PROOF for ACME-$k" "$out" "PROOF ACME-$k start a proof worker in T3"
done
has "FP-six: ACME-12408 is a build on a new branch" "$out" "CAND ACME-12408 build new-branch row=RESUME"
check "FP-six: and the only candidate" "1" "$(ncand)"
lst "$SRC" "$(T MERGED-NOT-CLOSED ACME-10497 Medium v1.0.1 'docs audit' files=- 'status=In Review' last=-)" "$FO"; rdr
has "FP-six: ACME-10497 as a MERGED-NOT-CLOSED row is CLOSE with its status" "$out" "CLOSE ACME-10497 status=In Review"

KP=HIMMEL
M="$WORK/jira-mirror/HIMMEL"; mkdir -p "$M"
printf 'v1.0.1\tfalse\t\n' > "$WORK/jira-mirror/HIMMEL.versions.tsv"
mk() {
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# %s: %s\n\n## Description\n\n%s\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' \
        "$1" "$2" "$1" "$3" "$4" > "$M/$1.md"
}
mk ${KP}-31 "To Do" "never built" "Edit scripts/lib/s31.sh."
mk ${KP}-33 "To Do" "in a held track" "Edit scripts/lib/s33.sh."
mk ${KP}-40 "To Do" "merged slice, proof owed" "Edit scripts/lib/s40.sh."
mk ${KP}-60 "To Do" "merged code slice, code remains" "Edit scripts/lib/s60.sh."
mk ${KP}-70 "In Progress" "worker-less in progress" "Edit scripts/lib/s70.sh."
GR="$WORK/git-main"; mkdir -p "$GR"
gc() { git -C "$GR" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
git -C "$GR" init -q -b main && gc commit -q --allow-empty -m "init" || { fail "could not build the fixture main"; exit 1; }
printf '%s\n' "feat(x): [${KP}-40] proof slice (#101)

## Ticket coverage

- the slice: done
- the replay: owed → proof by 2020-02-01

Completes ticket: no" > "$WORK/msg1.txt"
gc commit -q --allow-empty -F "$WORK/msg1.txt" || { fail "could not commit the fixture history"; exit 1; }
printf '%s\n' "feat(x): [${KP}-60] code slice (#106)

Remaining: edit scripts/lib/rest60.sh

completes-ticket: no" > "$WORK/msg2.txt"
gc commit -q --allow-empty -F "$WORK/msg2.txt" || { fail "could not commit the fixture history"; exit 1; }
cat > "$WORK/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "pr list") exit 0 ;;
    "pr view") exit 1 ;;
esac
exit 64
EOF
cat > "$WORK/notcore-index.js" <<'EOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
EOF
chmod +x "$WORK/gh"
printf '{"plan":{"buckets":[{"id":"open-track","title":"Open","waves":[["%s-31"]]},{"id":"held-track","title":"Held","hold":"operator","waves":[["%s-33"]]}]},"overlay":null}\n' "$KP" "$KP" > "$WORK/r2.json"
rm -f "$REC"; mkrec "$REC" "$WORK/r2.json"
realrd() {
    E NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_GIT_DIR="$GR" NEXT_DISPATCH_MAIN_REF=main \
        NEXT_DISPATCH_JIRA_CLI="$WORK/notcore-index.js" NEXT_DISPATCH_BODY_CACHE=off HIMMEL_CORE_CHECK_BATCH=off NEXT_DISPATCH_NOW=1796000000 \
        TICKET_STATUS_STATE_DIR="$WORK/ts-none" HIMMEL_ADMISSIONS_LEDGER="$WORK/ledger-none.jsonl" \
        python3 -I "$PY" --doc "$DOC" --workers-from "$FLEET" --slack 4 2>"$WORK/err"
}
real="$(realrd)"
real_rc=$?
check "FP-real: the real dispatcher's listing is read" "0" "$real_rc"
lacks "FP-real: no stop" "$real" "STOP"
has "FP-real: a fresh row is a build candidate (as FP-kinds)" "$real" "CAND ${KP}-31 build fresh row=LOCAL"
has "FP-real: the fresh row's track comes from the fixture record found by default discovery" "$real" "track=open-track wave=0 pos=0"
has "FP-real: the To Do RESUME row with its partial= is a build on a new branch (as FP-kinds)" "$real" "CAND ${KP}-60 build new-branch row=RESUME"
has "FP-real: the merged-slice proof row is a PROOF line" "$real" "PROOF ${KP}-40 start a proof worker in T3"
has "FP-real: a worker-less In Progress row is RESUME-DOC (as FP-resume-worker)" "$real" "RESUME-DOC ${KP}-70 - status=In Progress"
has "FP-real: the held plan track's key is SKIP track-held, parsed from the dispatcher's own line" "$real" "SKIP ${KP}-33 track-held held-track waits on operator"
lacks "FP-real: and is no candidate" "$real" "CAND ${KP}-33"
has "FP-real: the fill-order line is returned" "$real" "FILL-ORDER r1 $REC overlay=none"

wall=$(($(date +%s) - START_S))
printf 'INFO: wall time %d s (cap 600 s)\n' "$wall"
printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
