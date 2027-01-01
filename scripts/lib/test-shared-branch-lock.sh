#!/usr/bin/env bash
# Usage: bash scripts/lib/test-shared-branch-lock.sh
# Exit:  0 = all pass, 1 = one or more failures.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$LIB_DIR/shared-branch-lock.sh"

PASSED=0
FAILED=0
pass() { echo "PASS: $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }

TMPDIR_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

REPO="$TMPDIR_ROOT/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q
git -C "$REPO" config user.email "test@example.com"
git -C "$REPO" config user.name "Test User"
: > "$REPO/README.md"
git -C "$REPO" add README.md
git -C "$REPO" commit -q -m "init"

out="$(bash "$LIB" acquire "$REPO" "feat/t1" "lane-a" 2>&1)"
rc=$?
lockdir="$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/himmel-shared-branch/feat-t1.lock"
if [ "$rc" -eq 0 ]; then
    pass "T1: acquire rc=0"
else
    fail "T1: acquire rc=0 (got $rc: $out)"
fi
if [ -f "$lockdir/owner.json" ] \
    && grep -q '"pid"' "$lockdir/owner.json" \
    && grep -q '"lane":"lane-a"' "$lockdir/owner.json" \
    && grep -q '"branch":"feat/t1"' "$lockdir/owner.json"; then
    pass "T1: owner.json has pid+lane+branch"
else
    fail "T1: owner.json missing/incomplete ($(cat "$lockdir/owner.json" 2>/dev/null || echo 'MISSING'))"
fi

err="$(bash "$LIB" acquire "$REPO" "feat/t1" "lane-b" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 11 ]; then
    pass "T2: second acquire rc=11"
else
    fail "T2: second acquire rc=11 (got $rc)"
fi
if grepq "$err" '"lane":"lane-a"' && grepq "$err" -i "recovery"; then
    pass "T2: stderr has holder info + recovery hint"
else
    fail "T2: stderr missing holder info / recovery hint: $err"
fi

bash "$LIB" release "$REPO" "feat/t1" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T3: release rc=0"
else
    fail "T3: release rc=0 (got $rc)"
fi
bash "$LIB" acquire "$REPO" "feat/t1" "lane-c" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T3: re-acquire after release rc=0"
else
    fail "T3: re-acquire after release rc=0 (got $rc)"
fi
bash "$LIB" release "$REPO" "feat/t1" >/dev/null 2>&1

bash "$LIB" release "$REPO" "feat/never-locked" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T4: release of absent lock rc=0 (idempotent)"
else
    fail "T4: release of absent lock rc=0 (got $rc)"
fi

out="$(bash "$LIB" status "$REPO" "feat/t5" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "free" ]; then
    pass "T5: status free rc=0"
else
    fail "T5: status free rc=0 + 'free' (got rc=$rc out=$out)"
fi
bash "$LIB" acquire "$REPO" "feat/t5" "lane-d" >/dev/null 2>&1
out="$(bash "$LIB" status "$REPO" "feat/t5" 2>&1)"
rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" '"lane":"lane-d"'; then
    pass "T5: status held rc=11 + owner contents"
else
    fail "T5: status held rc=11 + owner contents (got rc=$rc out=$out)"
fi
bash "$LIB" release "$REPO" "feat/t5" >/dev/null 2>&1

bash "$LIB" acquire "$REPO" "feat/x.y_z" "lane-e" >/dev/null 2>&1
rc1=$?
bash "$LIB" acquire "$REPO" "feat-x-y-z" "lane-f" >/dev/null 2>&1
rc2=$?
if [ "$rc1" -eq 0 ] && [ "$rc2" -eq 11 ]; then
    pass "T6: slug collision -- second differently-punctuated branch rc=11"
else
    fail "T6: slug collision -- expected rc1=0 rc2=11, got rc1=$rc1 rc2=$rc2"
fi
bash "$LIB" release "$REPO" "feat/x.y_z" >/dev/null 2>&1

WT="$TMPDIR_ROOT/wt"
git -C "$REPO" worktree add -q "$WT" -b "wt-branch" >/dev/null 2>&1
bash "$LIB" acquire "$WT" "feat/t7" "lane-g" >/dev/null 2>&1
rc1=$?
bash "$LIB" acquire "$REPO" "feat/t7" "lane-h" >/dev/null 2>&1
rc2=$?
if [ "$rc1" -eq 0 ] && [ "$rc2" -eq 11 ]; then
    pass "T7: worktree-acquired lock visible from primary checkout (rc=11)"
else
    fail "T7: worktree/primary lock namespace mismatch (rc1=$rc1 rc2=$rc2)"
fi
bash "$LIB" release "$REPO" "feat/t7" >/dev/null 2>&1

bash "$LIB" acquire "$REPO" "feat/t8" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T8: acquire missing <lane> arg rc=2"
else
    fail "T8: acquire missing <lane> arg rc=2 (got $rc)"
fi
bash "$LIB" acquire >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T8: acquire with no args rc=2"
else
    fail "T8: acquire with no args rc=2 (got $rc)"
fi
NON_GIT="$TMPDIR_ROOT/not-a-repo"
mkdir -p "$NON_GIT"
bash "$LIB" acquire "$NON_GIT" "feat/t8" "lane-i" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T8: acquire against non-git dir rc=2"
else
    fail "T8: acquire against non-git dir rc=2 (got $rc)"
fi

T9_COMMON="$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
T9_ROOT="$T9_COMMON/himmel-shared-branch"
rm -rf "$T9_ROOT"
: > "$T9_ROOT"
err="$(bash "$LIB" acquire "$REPO" "feat/t9" "lane-j" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T9: acquire with a file blocking the lock root rc=2 (not 11)"
else
    fail "T9: acquire with a file blocking the lock root rc=2 (got $rc: $err)"
fi
if grepq "$err" -i "cannot create lock dir"; then
    pass "T9: rc-2 refusal names the real mkdir failure"
else
    fail "T9: rc-2 refusal missing the real mkdir error: $err"
fi
rm -f "$T9_ROOT"

bash "$LIB" release "$REPO" "feat/t10-never-locked" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T10: release of absent lock stays rc=0 (rc-3 path is failure-only)"
else
    fail "T10: release of absent lock rc=0 (got $rc)"
fi

lockdir="$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/himmel-shared-branch/feat-t11.lock"
bash "$LIB" acquire "$REPO" "feat/t11" "dead-lane" >/dev/null 2>&1
printf '{"pid":1,"lane":"dead-lane","branch":"feat/t11","acquired_at":"2026-01-01T00:00:00Z","acquired_epoch":%s}\n' \
    "$(( $(date +%s) - 4000 ))" > "$lockdir/owner.json"
out="$(bash "$LIB" acquire-wait "$REPO" "feat/t11" "new-lane" 2 300 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'RECLAIMING a stale lock' &&
   grep -q '"lane":"new-lane"' "$lockdir/owner.json"; then
    pass "T11: acquire-wait reclaims a lock past its TTL and says so"
else
    fail "T11: stale reclaim (rc=$rc, out=$out, owner=$(cat "$lockdir/owner.json" 2>/dev/null))"
fi

# shellcheck source=scripts/lib/shared-branch-lock.sh
# shellcheck disable=SC1090,SC1091
. "$LIB"
lockdir="$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/himmel-shared-branch/feat-t12.lock"
bash "$LIB" acquire "$REPO" "feat/t12" "live-lane" >/dev/null 2>&1
if _sbl_reclaim "$lockdir" '{"pid":999,"lane":"someone-else","acquired_epoch":1}'; then
    fail "T12: reclaim must REFUSE when the holder record is not the one judged stale"
else
    pass "T12: reclaim refuses when the lock changed hands"
fi
if [ -d "$lockdir" ] && grep -q '"lane":"live-lane"' "$lockdir/owner.json" 2>/dev/null; then
    pass "T12: the live holder's lock survives the refused reclaim intact"
else
    fail "T12: a refused reclaim deleted or replaced the live lock ($(cat "$lockdir/owner.json" 2>/dev/null || echo MISSING))"
fi

lockdir="$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/himmel-shared-branch/feat-t13.lock"
bash "$LIB" acquire "$REPO" "feat/t13" "holder-lane" >/dev/null 2>&1
out="$(bash "$LIB" release-if-owner "$REPO" "feat/t13" '{"pid":999,"lane":"someone-else"}' 2>&1)"
rc=$?
if [ "$rc" -eq 3 ] && grepq "$out" -F 'NOT releasing'; then
    pass "T13: release-if-owner refuses (rc=3) when the record is not ours"
else
    fail "T13: release-if-owner should refuse rc=3 (got rc=$rc, out=$out)"
fi
if [ -d "$lockdir" ]; then
    pass "T13: the other holder's lock survives the refused release"
else
    fail "T13: a refused release deleted the lock"
fi
owner="$(cat "$lockdir/owner.json" 2>/dev/null)"
rc=0
bash "$LIB" release-if-owner "$REPO" "feat/t13" "$owner" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$lockdir" ]; then
    pass "T13: release-if-owner releases when the record IS ours"
else
    fail "T13: owner-matched release should free the lock (rc=$rc, dir=$([ -d "$lockdir" ] && echo present || echo gone))"
fi
rc=0
bash "$LIB" release-if-owner "$REPO" "feat/t13" "$owner" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 3 ]; then
    pass "T13: release-if-owner on an absent lock is rc=3, not a false proof of exclusion"
else
    fail "T13: release-if-owner on an absent lock should be rc=3 (got $rc)"
fi

SLOW="$TMPDIR_ROOT/slow-bin"
mkdir "$SLOW"
cat > "$SLOW/mkdir" <<'EOF'
#!/usr/bin/env bash
last="${!#}"
if [ "$last" != "$RACE_TARGET" ] || [ -e "$last" ]; then exec "$REAL_MKDIR" "$@"; fi
: > "$RACE_DIR/looked.$$"
n=0
while [ ! -e "$RACE_DIR/go" ]; do
    n=$((n + 1))
    [ "$n" -lt 3000 ] || exit 99
    sleep 0.02
done
exec "$REAL_MKDIR" -p "$last"
EOF
chmod +x "$SLOW/mkdir"
REAL_MKDIR="$(command -v mkdir)"
export REAL_MKDIR

race_acquire() {
    local branch="$1" path="$2" lane n=0
    lockdir="$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/himmel-shared-branch/$branch.lock"
    RACE_DIR="$TMPDIR_ROOT/$branch"
    mkdir "$RACE_DIR"
    for lane in race-a race-b; do
        (
            PATH="$path" RACE_DIR="$RACE_DIR" RACE_TARGET="$lockdir" bash "$LIB" acquire "$REPO" "$branch" "$lane" >/dev/null 2>&1
            echo "$?" > "$RACE_DIR/rc.$lane"
        ) &
    done
    while [ "$n" -lt 3000 ]; do
        n=$((n + 1))
        set -- "$RACE_DIR"/looked.*
        [ "$#" -lt 2 ] || break
        set -- "$RACE_DIR"/rc.*
        [ ! -e "$1" ] || break
        sleep 0.02
    done
    : > "$RACE_DIR/go"
    wait
    set -- "$RACE_DIR"/looked.*
    LOOKED=0
    [ ! -e "$1" ] || LOOKED=$#
    RACE="$(sort -n "$RACE_DIR/rc.race-a" "$RACE_DIR/rc.race-b" | tr '\n' ' ')"
    WINNER=""
    for lane in race-a race-b; do
        [ "$(cat "$RACE_DIR/rc.$lane")" != 0 ] || WINNER="$WINNER$lane"
    done
}

race_acquire t14-slow "$SLOW:$PATH"
if [ "$LOOKED" -eq 2 ] && [ "$RACE" = "0 11 " ] && grep -q "\"lane\":\"$WINNER\"" "$lockdir/owner.json"; then
    pass "T14: two callers past a slow mkdir -- one wins, the other gets rc=11"
else
    fail "T14: slow mkdir let more than one caller win (looked=$LOOKED, rc=$RACE, winner=$WINNER)"
fi
race_acquire t14-real "$PATH"
if [ "$LOOKED" -eq 0 ] && [ "$RACE" = "0 11 " ] && grep -q "\"lane\":\"$WINNER\"" "$lockdir/owner.json"; then
    pass "T14: control -- the real mkdir has one winner"
else
    fail "T14: control with the real mkdir (looked=$LOOKED, rc=$RACE, winner=$WINNER)"
fi

lockdir="$(dirname "$lockdir")/feat-t15.lock"
mkdir "$lockdir"
bash "$LIB" acquire "$REPO" "feat/t15" "new-lane" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 11 ] && [ -d "$lockdir" ] && [ ! -e "$lockdir/owner.json" ]; then
    pass "T15: a lock dir without an owner file is still held (rc=11)"
else
    fail "T15: a lock dir without an owner file must stay held (got rc=$rc)"
fi

: > "$lockdir/owner.json"
out="$(bash "$LIB" status "$REPO" "feat/t15" 2>/dev/null)"
rc=$?
if [ "$rc" -eq 11 ] && grep -q 'missing or empty' <<<"$out"; then
    pass "T16: a claimed lock whose record is not written yet says so"
else
    fail "T16: a claimed lock without a record (rc=$rc, out=$out)"
fi

echo "---"
echo "PASSED=$PASSED FAILED=$FAILED"
[ "$FAILED" = 0 ]
