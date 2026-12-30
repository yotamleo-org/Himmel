#!/usr/bin/env bash
# Coverage for scripts/lanes/stop-worker.sh -- the sanctioned STOP
# chokepoint for in-flight lane workers.
#
# The suite is hermetic: it builds its own BRIDGE_ROOT session registry and its
# own git worktrees under a temp dir, so it never touches the operator's real
# lane sessions. The one case that signals a real process spawns its OWN
# `sleep` and kills only that.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STOP="$SCRIPT_DIR/../stop-worker.sh"

PASS=0
FAIL=0
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/himmel-stop-worker.XXXXXX")
cleanup() { [ -n "${TMP_ROOT:-}" ] && [ -d "$TMP_ROOT" ] && rm -rf "$TMP_ROOT" 2>/dev/null; }
trap cleanup EXIT

new_registry() {
    export BRIDGE_ROOT="$TMP_ROOT/bridge-$1"
    export STOP_WORKER_BRIDGE_ROOT_OVERRIDE="$BRIDGE_ROOT"
    mkdir -p "$BRIDGE_ROOT/claudex-sessions" || exit 1
}

mk_repo() {
    local d="$1"
    mkdir -p "$d"
    git init -q "$d" 2>/dev/null || { git init -q "$d"; }
    git -C "$d" config user.email t@test.com
    git -C "$d" config user.name t
    printf 'base\n' > "$d/file.txt"
    git -C "$d" add file.txt
    git -C "$d" commit -q -m base
}

mk_session() {
    local lane="$1" id="$2" status="$3" pid="$4" branch="$5" wt="${6:-}" extra="${7:-}"
    local root=claudex-sessions; [ "$lane" = glm ] && root=glm-sessions
    local dir="$BRIDGE_ROOT/$root/$id"
    mkdir -p "$dir"
    node -e '
const fs=require("fs");
const [,p,lane,status,pid,branch,wt,extra]=process.argv;
const o={status,pid:Number(pid),lane,task_name:"t",branch,worker_worktree:wt};
if(extra) Object.assign(o,JSON.parse(extra));
fs.writeFileSync(p,JSON.stringify(o,null,2));
' "$dir/meta.json" "$lane" "$status" "$pid" "$branch" "$wt" "$extra"
    printf '%s\n' "$dir"
}

run_stop() { bash "$STOP" "$@" 2>&1; }

meta_status() {
    node -e 'try{process.stdout.write(String(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).status))}catch(_){}' "$1"
}

POISON="DISABLED-glm-quarantine"
set_pushurl() {
    git -C "$1" config extensions.worktreeConfig true
    git -C "$1" config --worktree remote.origin.pushurl "$2"
}
pushurl_of() { git -C "$1" config --worktree --get remote.origin.pushurl 2>/dev/null; }

echo "RUN A: registry resolution + refusals"
new_registry A

mk_session openrouter lane-done-1 "done" 0 lane/done >/dev/null
out=$(run_stop nonexistent-session); rc=$?
if [ "$rc" -eq 2 ]; then pass "A1: unknown target -> exit 2 (refused, not found)"; else fail "A1: expected rc=2, got $rc" "$out"; fi

out=$(run_stop lane-done-1); rc=$?
if [ "$rc" -eq 3 ]; then pass "A2: non-running session -> exit 3"; else fail "A2: expected rc=3, got $rc" "$out"; fi

out=$(run_stop 4242); rc=$?
if [ "$rc" -eq 2 ]; then pass "A3: a raw pid is not a valid target (exit 2)"; else fail "A3: expected rc=2 for a raw pid, got $rc" "$out"; fi

mk_session openrouter lane-unprobeable-1 running 0 lane/unprobeable "" '{"pid_probe":"unprobeable"}' >/dev/null
out=$(run_stop lane-unprobeable-1); rc=$?
if [ "$rc" -eq 4 ]; then
    case "$out" in
        *"possibly alive"*) pass "A4: unprobeable liveness marker -> exit 4, treated as possibly alive, nothing signalled" ;;
        *) fail "A4: exit 4 but message did not say possibly-alive" "$out" ;;
    esac
else
    fail "A4: expected rc=4 for an unprobeable marker, got $rc" "$out"
fi

mk_session openrouter lane-nopid-1 running 0 lane/nopid >/dev/null
out=$(run_stop lane-nopid-1); rc=$?
if [ "$rc" -eq 4 ]; then pass "A5: running session with pid 0 -> exit 4, nothing signalled"; else fail "A5: expected rc=4, got $rc" "$out"; fi

mk_session openrouter lane-dup-a running 999001 lane/dup >/dev/null
mk_session openrouter lane-dup-b running 999002 lane/dup >/dev/null
out=$(run_stop lane/dup); rc=$?
if [ "$rc" -eq 1 ]; then pass "A6: ambiguous branch match -> exit 1 (refuses to guess)"; else fail "A6: expected rc=1, got $rc" "$out"; fi

mk_session glm retired-glm running 999004 glm/retired >/dev/null
out=$(run_stop retired-glm); rc=$?
if [ "$rc" -eq 2 ]; then pass "A8: retired GLM session is not a stop target"; else fail "A8: expected rc=2, got $rc" "$out"; fi
out=$(run_stop --list)
if grep -q "retired-glm" <<<"$out"; then fail "A9: --list included retired GLM session" "$out"; else pass "A9: --list ignores retired GLM sessions"; fi
if grep -q "lane-done-1" <<<"$out" && grep -q "lane-nopid-1" <<<"$out"; then
    pass "A7: --list enumerates lane sessions"
else
    fail "A7: --list missed a lane" "$out"
fi

echo "RUN B: checkpoint-before-signal"
new_registry B

WT_B="$TMP_ROOT/wt-dirty"
mk_repo "$WT_B"
printf 'uncommitted work\n' > "$WT_B/file.txt"
printf 'brand new\n' > "$WT_B/newfile.txt"
set_pushurl "$WT_B" "$POISON"
mk_session openrouter lane-dirty-1 running 999003 lane/dirty "$WT_B" >/dev/null
out=$(run_stop --dry-run lane-dirty-1); rc=$?
if [ "$rc" -eq 0 ]; then pass "B1: --dry-run on a dirty worker exits 0"; else fail "B1: expected rc=0, got $rc" "$out"; fi
ckpt=$(git -C "$WT_B" rev-parse --verify --quiet refs/checkpoints/lane-dirty-1-halt)
if [ -n "$ckpt" ]; then
    pass "B2: the worker's dirty worktree was checkpointed BEFORE any signal"
else
    fail "B2: no refs/checkpoints/lane-dirty-1-halt was created" "$out"
fi
if [ "$(git -C "$WT_B" show "refs/checkpoints/lane-dirty-1-halt:newfile.txt" 2>/dev/null)" = "brand new" ]; then
    pass "B3a: the checkpoint captured an UNTRACKED file (git stash create cannot)"
else
    fail "B3a: untracked file missing from the checkpoint" "$out"
fi
if [ "$(git -C "$WT_B" show "refs/checkpoints/lane-dirty-1-halt:file.txt" 2>/dev/null)" = "uncommitted work" ]; then
    pass "B3b: the checkpoint captured the modified tracked file"
else
    fail "B3b: modified tracked file missing from the checkpoint" "$out"
fi
case "$out" in
    *"nothing signalled"*) pass "B4: --dry-run says explicitly that nothing was signalled" ;;
    *) fail "B4: dry-run output did not state that nothing was signalled" "$out" ;;
esac
if [ -n "$(git -C "$WT_B" status --porcelain)" ]; then
    pass "B5: checkpointing left the worker's worktree dirty (did not commit or stash it)"
else
    fail "B5: the worker's worktree was mutated by checkpointing" "$out"
fi
if [ "$(pushurl_of "$WT_B")" = "$POISON" ]; then
    pass "B5b: --dry-run left the push quarantine intact (nothing signalled, worker still live)"
else
    fail "B5b: --dry-run cleared remote.origin.pushurl on a worker it never signalled" "$out"
fi

sleep 300 &
B6_PID=$!
mk_session openrouter lane-badwt-1 running "$B6_PID" lane/badwt "$TMP_ROOT/not-a-repo" >/dev/null
out=$(run_stop lane-badwt-1); rc=$?
kill -0 "$B6_PID" 2>/dev/null; b6_alive=$?
kill "$B6_PID" 2>/dev/null; wait "$B6_PID" 2>/dev/null
if [ "$rc" -eq 5 ]; then
    pass "B6: an uncheckpointable worktree refuses the stop of a live worker (exit 5), rather than killing with unsaved work"
else
    fail "B6: expected rc=5, got $rc" "$out"
fi
if [ "$(meta_status "$BRIDGE_ROOT/claudex-sessions/lane-badwt-1/meta.json")" = "running" ]; then
    pass "B6b: the refused live worker's session stays running"
else
    fail "B6b: a refused live worker was annotated" "$out"
fi
if [ "$b6_alive" -eq 0 ]; then
    pass "B6c: the refused live worker was not signalled (pid still alive)"
else
    fail "B6c: a refused live worker was signalled" "$out"
fi

sleep 300 &
B7_PID=$!
kill "$B7_PID" 2>/dev/null; wait "$B7_PID" 2>/dev/null
mk_session openrouter lane-baddead-1 running "$B7_PID" lane/baddead "$TMP_ROOT/not-a-repo" >/dev/null
out=$(run_stop lane-baddead-1); rc=$?
B7_META="$BRIDGE_ROOT/claudex-sessions/lane-baddead-1/meta.json"
if [ "$rc" -eq 7 ]; then
    pass "B7: dead pid + uncheckpointable worktree exits 7 (distinct from the live refusal)"
else
    fail "B7: expected rc=7, got $rc" "$out"
fi
if [ "$(meta_status "$B7_META")" = "already-exited" ]; then
    pass "B7b: the dead worker's session was annotated already-exited, not left running"
else
    fail "B7b: session status is '$(meta_status "$B7_META")', expected already-exited" "$out"
fi
case "$(node -e 'try{process.stdout.write(String(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).stop_checkpoint))}catch(_){}' "$B7_META")" in
    *"checkpoint-failed: no worker worktree recorded"*) pass "B7c: stop_checkpoint records why the checkpoint failed" ;;
    *) fail "B7c: stop_checkpoint does not record the checkpoint failure" "$out" ;;
esac
mk_session openrouter lane-baddead-2 running "$B7_PID" lane/baddead2 "$TMP_ROOT/not-a-repo" >/dev/null
out=$(run_stop --dry-run lane-baddead-2); rc=$?
if [ "$(meta_status "$BRIDGE_ROOT/claudex-sessions/lane-baddead-2/meta.json")" = "running" ]; then
    pass "B7d: --dry-run on a dead worker with a failing checkpoint does not annotate"
else
    fail "B7d: --dry-run annotated the session" "$out"
fi

echo "RUN C: end-to-end stop of a live process"
new_registry C

WT_C="$TMP_ROOT/wt-live"
mk_repo "$WT_C"
printf 'live work in progress\n' > "$WT_C/file.txt"
set_pushurl "$WT_C" "$POISON"
set -m
sleep 300 &
LIVE_PID=$!
set +m
LIVE_STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
mk_session openrouter lane-live-1 running "$LIVE_PID" lane/live "$WT_C" "$(printf '{"started_at":"%s"}' "$LIVE_STARTED_AT")" >/dev/null

if kill -0 "$LIVE_PID" 2>/dev/null; then
    pass "C0: fixture child $LIVE_PID is alive before the stop"
else
    fail "C0: fixture child never started"
fi

out=$(STOP_WORKER_GRACE_SECS=1 run_stop lane-live-1); rc=$?
if [ "$rc" -eq 0 ]; then pass "C1: stop-worker exits 0 on a live worker"; else fail "C1: expected rc=0, got $rc" "$out"; fi

gone=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
    if ! kill -0 "$LIVE_PID" 2>/dev/null; then gone=1; break; fi
    sleep 1
done
if [ "$gone" -eq 1 ]; then
    pass "C2: the worker process is actually GONE (verified against the OS, not the return code)"
else
    fail "C2: pid $LIVE_PID survived the stop" "$out"
fi
kill -9 "$LIVE_PID" 2>/dev/null
wait "$LIVE_PID" 2>/dev/null

if [ -n "$(git -C "$WT_C" rev-parse --verify --quiet refs/checkpoints/lane-live-1-halt)" ]; then
    pass "C3: the halted worker's uncommitted work was checkpointed"
else
    fail "C3: no checkpoint for the halted worker" "$out"
fi

st=$(node -e 'const fs=require("fs");process.stdout.write(String(JSON.parse(fs.readFileSync(process.argv[1],"utf8")).status))' "$BRIDGE_ROOT/claudex-sessions/lane-live-1/meta.json" 2>/dev/null)
if [ "$st" = "stopped-by-parent" ]; then
    pass "C4: meta.json records status=stopped-by-parent (a later reader cannot read it as running)"
else
    fail "C4: meta status is '$st', expected stopped-by-parent" "$out"
fi

if [ -z "$(pushurl_of "$WT_C")" ]; then
    pass "C5: the stranded push quarantine was cleared from the halted worker's worktree"
else
    fail "C5: remote.origin.pushurl is still '$(pushurl_of "$WT_C")' after the halt" "$out"
fi
case "$out" in
    *"cleared the stranded push quarantine"*) pass "C6: the halt says out loud that it cleared the quarantine" ;;
    *) fail "C6: the halt cleared the quarantine silently" "$out" ;;
esac

echo "RUN C-TZ: end-to-end stop of a live process under a non-UTC TZ (judge J1396B)"
new_registry C-TZ

WT_CTZ="$TMP_ROOT/wt-live-tz"
mk_repo "$WT_CTZ"
set -m
sleep 300 &
LIVE_TZ_PID=$!
set +m
LIVE_TZ_STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
mk_session openrouter lane-live-tz-1 running "$LIVE_TZ_PID" lane/live-tz "$WT_CTZ" "$(printf '{"started_at":"%s"}' "$LIVE_TZ_STARTED_AT")" >/dev/null

out=$(TZ=Europe/Berlin STOP_WORKER_GRACE_SECS=1 run_stop lane-live-tz-1); rc=$?
if [ "$rc" -eq 0 ]; then
    pass "C-TZ1: stop-worker exits 0 on a live worker when run under TZ=Europe/Berlin"
else
    fail "C-TZ1: expected rc=0 under TZ=Europe/Berlin, got $rc" "$out"
fi

gone=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
    if ! kill -0 "$LIVE_TZ_PID" 2>/dev/null; then gone=1; break; fi
    sleep 1
done
if [ "$gone" -eq 1 ]; then
    pass "C-TZ2: the worker process is actually GONE under TZ=Europe/Berlin"
else
    fail "C-TZ2: pid $LIVE_TZ_PID survived the stop under TZ=Europe/Berlin" "$out"
fi
kill -9 "$LIVE_TZ_PID" 2>/dev/null
wait "$LIVE_TZ_PID" 2>/dev/null

echo "RUN D: spawn-time identity correlation (recycled-pid refusal)"
new_registry D

WT_D="$TMP_ROOT/wt-mismatch"
mk_repo "$WT_D"
set -m
sleep 300 &
MISMATCH_PID=$!
set +m
STALE_STARTED_AT="2020-01-01T00:00:00.000Z"
mk_session openrouter lane-mismatch-1 running "$MISMATCH_PID" lane/mismatch "$WT_D" "$(printf '{"started_at":"%s"}' "$STALE_STARTED_AT")" >/dev/null

out=$(run_stop lane-mismatch-1); rc=$?
if [ "$rc" -eq 4 ]; then
    pass "D1: a pid whose own start time does not correlate with the registered started_at is refused (exit 4)"
else
    fail "D1: expected rc=4, got $rc" "$out"
fi
case "$out" in
    *"RECYCLED"*) pass "D2: refusal message calls out the recycled-pid mismatch" ;;
    *) fail "D2: refusal message did not mention a recycled pid" "$out" ;;
esac
if kill -0 "$MISMATCH_PID" 2>/dev/null; then
    pass "D3: the mismatched process was NOT signalled -- still alive"
else
    fail "D3: the mismatched process was killed despite failing spawn-time correlation"
fi
kill -9 "$MISMATCH_PID" 2>/dev/null
wait "$MISMATCH_PID" 2>/dev/null

echo "RUN E: leader confirmed-gone-before-any-signal records a truthful status"

if [ -r "/proc/$$/winpid" ]; then
    new_registry E
    WT_E="$TMP_ROOT/wt-alreadygone"
    mk_repo "$WT_E"
    set -m
    sleep 300 &
    GONE_PID=$!
    set +m
    GONE_STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
    mk_session openrouter lane-alreadygone-1 running "$GONE_PID" lane/alreadygone "$WT_E" "$(printf '{"started_at":"%s"}' "$GONE_STARTED_AT")" >/dev/null

    FAKE_PROC_ROOT="$TMP_ROOT/fake-proc-root"
    mkdir -p "$FAKE_PROC_ROOT"
    out=$(_PROC_TREE_PROC_ROOT="$FAKE_PROC_ROOT" bash "$STOP" lane-alreadygone-1 2>&1); rc=$?
    if [ "$rc" -eq 0 ]; then pass "E1: a leader confirmed-gone-before-signal still exits 0"; else fail "E1: expected rc=0, got $rc" "$out"; fi
    case "$out" in
        *"already exited"*) pass "E2: output reports the worker had already exited" ;;
        *) fail "E2: output did not report an already-exited worker" "$out" ;;
    esac
    if kill -0 "$GONE_PID" 2>/dev/null; then
        pass "E3: the process was NOT actually signalled by the simulated race"
    else
        fail "E3: the process was killed despite the confirmed-gone guard refusing to signal"
    fi
    st=$(node -e 'const fs=require("fs");process.stdout.write(String(JSON.parse(fs.readFileSync(process.argv[1],"utf8")).status))' "$BRIDGE_ROOT/claudex-sessions/lane-alreadygone-1/meta.json" 2>/dev/null)
    if [ "$st" = "already-exited" ]; then
        pass "E4: meta.json records status=already-exited, NOT stopped-by-parent (a later reader must not think this chokepoint acted)"
    else
        fail "E4: meta status is '$st', expected already-exited" "$out"
    fi
    kill -9 "$GONE_PID" 2>/dev/null
    wait "$GONE_PID" 2>/dev/null
else
    echo "  SKIP: RUN E requires the Windows/MSYS _PROC_TREE_PROC_ROOT liveness seam (proc_tree_process_alive uses kill -0 on this platform and ignores it)"
fi

echo "RUN F: pid already gone BEFORE identity sampling records a truthful status"
new_registry F

WT_F="$TMP_ROOT/wt-gonebeforeidentity"
mk_repo "$WT_F"
set_pushurl "$WT_F" "$POISON"
NEVER_EXISTED_PID=987654321
FBI_STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
mk_session openrouter lane-gonebeforeid-1 running "$NEVER_EXISTED_PID" lane/gonebeforeid "$WT_F" "$(printf '{"started_at":"%s"}' "$FBI_STARTED_AT")" >/dev/null

out=$(run_stop lane-gonebeforeid-1); rc=$?
if [ "$rc" -eq 0 ]; then pass "F1: pid already gone before identity sampling still exits 0"; else fail "F1: expected rc=0, got $rc" "$out"; fi
case "$out" in
    *"already gone"*) pass "F2: output reports the pid was already gone" ;;
    *) fail "F2: output did not report the pid as already gone" "$out" ;;
esac
st=$(node -e 'const fs=require("fs");process.stdout.write(String(JSON.parse(fs.readFileSync(process.argv[1],"utf8")).status))' "$BRIDGE_ROOT/claudex-sessions/lane-gonebeforeid-1/meta.json" 2>/dev/null)
if [ "$st" = "already-exited" ]; then
    pass "F3: meta.json records status=already-exited (a later reader must not see this session as still running)"
else
    fail "F3: meta status is '$st', expected already-exited" "$out"
fi
if [ -z "$(pushurl_of "$WT_F")" ]; then
    pass "F4: the already-gone path also cleared the stranded push quarantine"
else
    fail "F4: remote.origin.pushurl is still '$(pushurl_of "$WT_F")' on the already-gone path" "$out"
fi

WT_F2="$TMP_ROOT/wt-realpushurl"
mk_repo "$WT_F2"
REAL_PUSHURL="git@example.invalid:operator/keepme.git"
set_pushurl "$WT_F2" "$REAL_PUSHURL"
F2_STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
mk_session openrouter lane-realpushurl-1 running "$NEVER_EXISTED_PID" lane/realpushurl "$WT_F2" "$(printf '{"started_at":"%s"}' "$F2_STARTED_AT")" >/dev/null
out=$(run_stop lane-realpushurl-1); rc=$?
if [ "$rc" -eq 0 ]; then pass "F5: a halt on a worktree carrying a real pushurl still exits 0"; else fail "F5: expected rc=0, got $rc" "$out"; fi
if [ "$(pushurl_of "$WT_F2")" = "$REAL_PUSHURL" ]; then
    pass "F6: a non-sentinel remote.origin.pushurl is left exactly as it was"
else
    fail "F6: the halt clobbered a real pushurl (now '$(pushurl_of "$WT_F2")')" "$out"
fi

if [ -r "/proc/$$/winpid" ]; then
    WT_F3="$TMP_ROOT/wt-probefailed"
    mk_repo "$WT_F3"
    set_pushurl "$WT_F3" "$POISON"
    F3_STARTED_AT="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
    mk_session openrouter lane-probefailed-1 running "$NEVER_EXISTED_PID" lane/probefailed "$WT_F3" "$(printf '{"started_at":"%s"}' "$F3_STARTED_AT")" >/dev/null
    out=$(_PROC_TREE_PROC_ROOT="$TMP_ROOT/no-such-proc-root" bash "$STOP" lane-probefailed-1 2>&1); rc=$?
    if [ "$rc" -eq 4 ]; then
        pass "F7: an unanswerable liveness probe is refused (exit 4), not read as confirmed absence"
    else
        fail "F7: expected rc=4 for an unanswerable liveness probe, got $rc" "$out"
    fi
    st=$(node -e 'const fs=require("fs");process.stdout.write(String(JSON.parse(fs.readFileSync(process.argv[1],"utf8")).status))' "$BRIDGE_ROOT/claudex-sessions/lane-probefailed-1/meta.json" 2>/dev/null)
    if [ "$st" = "running" ]; then
        pass "F8: meta.json still reads running -- an unconfirmed absence must not be annotated as already-exited"
    else
        fail "F8: meta status is '$st', expected running" "$out"
    fi
    if [ "$(pushurl_of "$WT_F3")" = "$POISON" ]; then
        pass "F9: the push quarantine is left in place for a worker whose absence is unconfirmed"
    else
        fail "F9: the tripwire was stripped from a possibly-live worker" "$out"
    fi
else
    echo "  SKIP: F7-F9 require the Windows/MSYS _PROC_TREE_PROC_ROOT liveness seam (proc_tree_process_alive uses kill -0 on this platform and ignores it)"
fi

echo "RUN G: registry-root override gating (CR, codex-1)"
new_registry G

mk_session openrouter lane-envonly-1 running 999005 lane/envonly >/dev/null
out=$(unset STOP_WORKER_BRIDGE_ROOT_OVERRIDE; bash "$STOP" lane-envonly-1 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then
    pass "G1: plain BRIDGE_ROOT without the test flag is ignored -- canonical root used, fixture session not found (refused)"
else
    fail "G1: expected rc=2 (fixture registry missed via the canonical root), got $rc" "$out"
fi
case "$out" in
    *"WARNING"*"BRIDGE_ROOT"*) pass "G2: a warning is printed when a plain BRIDGE_ROOT is ignored" ;;
    *) fail "G2: no warning printed for an ignored BRIDGE_ROOT" "$out" ;;
esac

mk_session openrouter lane-seamworks-1 "done" 0 lane/seamworks >/dev/null
out=$(run_stop lane-seamworks-1); rc=$?
if [ "$rc" -eq 3 ]; then
    pass "G3: with STOP_WORKER_BRIDGE_ROOT_OVERRIDE set, the fixture registry resolves normally (session found, not running)"
else
    fail "G3: expected rc=3 (session found via the seam), got $rc" "$out"
fi

case "$out" in
    *"TEST OVERRIDE"*"registry root"*) pass "G4: the loud TEST OVERRIDE banner is printed when the seam is active" ;;
    *) fail "G4: no TEST OVERRIDE banner printed" "$out" ;;
esac

echo "RUN H: STOP_WORKER_GRACE_SECS validation (CR round 2)"
new_registry H

mk_session openrouter lane-badgrace-1 "done" 0 lane/badgrace >/dev/null
out=$(STOP_WORKER_GRACE_SECS="notanumber" run_stop lane-badgrace-1); rc=$?
if [ "$rc" -eq 1 ]; then
    pass "H1: non-numeric STOP_WORKER_GRACE_SECS refused (exit 1)"
else
    fail "H1: expected rc=1 for a non-numeric GRACE, got $rc" "$out"
fi
case "$out" in
    *"must be a whole number of seconds"*) pass "H2: refusal message names the bad value" ;;
    *) fail "H2: refusal message did not explain the bad GRACE value" "$out" ;;
esac

out=$(STOP_WORKER_GRACE_SECS="-5" run_stop lane-badgrace-1); rc=$?
if [ "$rc" -eq 1 ]; then
    pass "H3: negative STOP_WORKER_GRACE_SECS refused (exit 1)"
else
    fail "H3: expected rc=1 for a negative GRACE, got $rc" "$out"
fi

out=$(unset STOP_WORKER_GRACE_SECS; run_stop lane-badgrace-1); rc=$?
if [ "$rc" -eq 3 ]; then
    pass "H4: unset STOP_WORKER_GRACE_SECS falls back to the default, run proceeds (rc=3, session not running)"
else
    fail "H4: expected rc=3 (default grace, non-running session), got $rc" "$out"
fi

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
