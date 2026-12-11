#!/usr/bin/env bash
# test-tick.sh — Hermetic public-CLI tests for the batched chief
# tick: exact one-line output, verbose human output, stale fill, and a missing
# worker document. No live queue, process, scheduler, GitHub, or bank operations.
#
# the primary-path scenarios below drive claude_sessions() via a
# fake /proc root (CLAUDE_SESSIONS_PROC) with real NUL-separated
# <pid>/cmdline files, not a flattened `pgrep -af` line. The "lossy fallback"
# scenario below is the dedicated regression test for the no-/proc degraded
# path; #1335 reshaped its stubs to the real BSD binaries (`pgrep -x`
# bare pids + `ps -o pid=,args=`), since the old GNU-only `pgrep -af` stub
# masked the macOS bug it was supposed to catch.
#
# PLATFORM GUARD: The chief kit is Linux-only
# (pgrep, atq, /tmp suite locks, and claudex/konsole); this Bash 3.2 suite
# exercises that platform-specific script.
# shellcheck disable=SC2015  # `[ cond ] && pass || fail`: pass() cannot fail, so A && B || C is if-then-else here
# shellcheck disable=SC2153  # REPO is exported by the sourced tick-test-fixture.sh
# shellcheck disable=SC2059
set -uo pipefail
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
kpsub() { sed "s/@@KP@@/$KP/g" "$1" > "$1.kp" && cat "$1.kp" > "$1"; rm -f "$1.kp"; }


HERE="$(cd "$(dirname "$0")" && pwd)"
leak_home="$(mktemp -d "${TMPDIR:-/tmp}/tick-leak-home.XXXXXX")" || exit 1
mkdir -p "$leak_home/.himmel/state/holds"
printf '2026-01-01T00:00:00Z\tdeny\tseed\t'"$KP"'-1\t'"$KP"'-2\n' > "$leak_home/.himmel/state/holds/events.log"
cp "$leak_home/.himmel/state/holds/events.log" "$leak_home/events.before"
export HOME="$leak_home"
if ! { [ -r "$HERE/tick-test-fixture.sh" ] && . "$HERE/tick-test-fixture.sh"; } 2>/dev/null; then
    printf 'FAIL - %s (tick-test-fixture.sh missing, unreadable or failing to load)\n' "$(basename "$0")"
    exit 1
fi
export HIMMEL_SUITE_SEMAPHORE_DIR="$W/suite-semaphore"
mkdir -p "$W/leak-mirror/HIMMEL"
printf '%s\n' '# chief' > "$W/handover/leak-chief.md"
NEXT_DISPATCH_MIRROR="$W/leak-mirror/HIMMEL" TOKEN='' bash "$SUT" --doc "$W/handover/leak-chief.md" > /dev/null 2>&1
if cmp -s "$leak_home/events.before" "$leak_home/.himmel/state/holds/events.log" && [ "$(find "$leak_home/.himmel" -type f | wc -l)" -eq 1 ]; then
    pass '(9565) a tick run over the stub forge leaves the real holds log and register untouched'
else
    fail '(9565) a tick run over the stub forge wrote into the real holds log or register'
fi
rm -rf "$leak_home"
idle_held_cases() (
    local stamp out fresh idle1 idle2 idle3 rc wakes
    export WORKERS=$KP-111-legN61
    export STUB_FLEET_LINE='bank-preflight: FLEET native=1 claudex=0 openrouter=0 reserved=0 total=1/1'
    export HIMMEL_CLASSIFIER_DENIALS_LOG="$W/idle-denials.jsonl"
    mk_pgrep_x "$W/bin" 101
    stamp="$(date -u -d '1 minute ago' +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"type":"custom-title","customTitle":"'"$KP"'-111-legN61"}\n{"type":"user","timestamp":"%s","message":{"content":[]}}\n' "$stamp" > "$TICK_PROJECTS_DIR/p/idle.jsonl"
    fresh="$(bash "$SUT")"
    contains 'recent activity keeps a held lock FRESH' "$fresh" 'workers=N61:FRESH'
    stamp="$(date -u -d '46 minutes ago' +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"type":"user","timestamp":"%s","message":{"content":[]}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    idle1="$(bash "$SUT")"
    contains 'held lock with no activity past 45 minutes reports IDLE-HELD' "$idle1" 'workers=N61:IDLE-HELD'
    # shellcheck disable=SC2016  # backticks delimit literal Live-state entries
    printf '%s\n' '# chief' '## Live state' 'workers: `N61:TEST-N61-ab:lock:101`' > "$W/handover/idle-chief.md"
    out="$(DOC="$W/handover/idle-chief.md" bash "$SUT")"
    contains 'IDLE-HELD still counts as held in the chief live state' "$out" 'livestate=ok'
    contains 'IDLE-HELD still counts its live worker process' "$out" 'procs=1'
    rm -f "$W/handover/idle-chief.md"
    printf 'idle proof: %s\n' "$idle1"
    out="$(TICK_IDLE_MIN=60 bash "$SUT")"
    contains 'idle threshold override preserves a younger worker' "$out" 'workers=N61:FRESH'
    out="$(TICK_IDLE_MIN=invalid bash "$SUT")"
    contains 'invalid idle threshold uses the default' "$out" 'workers=N61:IDLE-HELD'
    printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"tool_use","id":"suite-1","name":"Bash","input":{"command":"bash scripts/quiet-run.sh suite -- bash test-long.sh"}}]}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'a long foreground suite keeps its held lock FRESH' "$out" 'workers=N61:FRESH'
    printf 'foreground proof: %s\n' "$out"
    printf '{"type":"user","timestamp":"%s","message":{"content":[{"type":"tool_result","tool_use_id":"suite-1","content":"exit 0"}]}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    idle2="$(bash "$SUT")"
    contains 'a completed suite no longer hides an idle held worker' "$idle2" 'workers=N61:IDLE-HELD'
    stamp="$(date -u -d '49 minutes ago' +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"type":"user","timestamp":"%s","message":{"content":[]}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    idle3="$(bash "$SUT")"
    contains 'growing inactivity keeps the same IDLE-HELD state' "$idle3" 'workers=N61:IDLE-HELD'
    printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"tool_use","id":"agent-1","name":"Agent","input":{"prompt":"run independent work"}}]}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'an unfinished foreground Agent keeps its held lock FRESH' "$out" 'workers=N61:FRESH'
    printf '{"type":"user","timestamp":"%s","message":{"content":[{"type":"tool_result","tool_use_id":"agent-1","content":"done"}]}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'a completed Agent no longer hides an idle held worker' "$out" 'workers=N61:IDLE-HELD'
    printf '{"type":"user","timestamp":"%s","toolUseResult":{"taskId":"monitor-1"}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'an armed Monitor keeps a held worker FRESH' "$out" 'workers=N61:FRESH'
    printf '{"type":"user","timestamp":"%s","toolUseResult":{"task_id":"monitor-1"}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'a stopped Monitor no longer hides an idle worker' "$out" 'workers=N61:IDLE-HELD'
    stamp="$(date -u -d '55 minutes ago' +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"tool_use","id":"suite-2","name":"Bash","input":{"command":"bash test-long.sh"}}]}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'an old foreground suite preserves the existing cachettl advisory' "$out" ' cachettl=N61'
    contains 'an old foreground suite still keeps its held lock FRESH' "$out" 'workers=N61:FRESH'
    {
        printf '{"type":"user","timestamp":"%s","message":{"content":[{"type":"tool_result","tool_use_id":"suite-2","content":"exit 0"}]}}\n' "$stamp"
        printf '%s\n' '{malformed activity row'
        printf '{"type":"user","timestamp":"%s","message":{"content":[]}}\n' "$stamp"
    } >> "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'malformed middle activity evidence leaves a held lock FRESH' "$out" 'workers=N61:FRESH'
    contains 'malformed middle rows preserve the existing cachettl advisory' "$out" ' cachettl=N61'
    printf '{"type":"custom-title","customTitle":"'"$KP"'-111-legN61"}\n{"type":"assistant","timestamp":"%s","message":{"content":["text",null,7,{"type":"text","text":"done"}]}}\n{"type":"user","timestamp":"%s","message":{"content":["text",null,7]}}\n' "$stamp" "$stamp" > "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'non-object content elements do not hide an idle held worker' "$out" 'workers=N61:IDLE-HELD'
    contains 'non-object content elements preserve the existing cachettl advisory' "$out" ' cachettl=N61'
    rm -f "$TICK_PROJECTS_DIR/p/idle.jsonl"
    out="$(bash "$SUT")"
    contains 'missing session activity evidence leaves a held lock FRESH' "$out" 'workers=N61:FRESH'

    mkdir -p "$W/idle-wake/consoles"
    printf '%s\n' "$fresh" "$idle1" "$idle2" "$idle3" > "$W/idle-wake/samples"
    printf '0\n' > "$W/idle-wake/count"
    cat > "$W/idle-wake/tick.sh" <<'STUB'
#!/usr/bin/env bash
n="$(cat "$IDLE_WAKE/count")"
[ "$n" -lt 4 ] || exit 1
n=$((n + 1))
printf '%s\n' "$n" > "$IDLE_WAKE/count"
sed -n "${n}p" "$IDLE_WAKE/samples"
STUB
    printf '#!/bin/sh\nprintf "PROCEED\\n"\n' > "$W/idle-wake/bank.sh"
    printf '#!/bin/sh\nexit 0\n' > "$W/idle-wake/off.sh"
    export IDLE_WAKE="$W/idle-wake"
    export CHIEF_WAIT_TICK="$IDLE_WAKE/tick.sh" CHIEF_WAIT_USAGE="$IDLE_WAKE/bank.sh"
    export CHIEF_WAIT_INTERVAL=0 CHIEF_WAIT_POLL_SEC=0.1 CHIEF_WAIT_FAIL_WAKE=1000
    export CHIEF_WAIT_DISPATCH="$IDLE_WAKE/missing" CHIEF_WAIT_BUDGET="$IDLE_WAKE/off.sh"
    export WAIT_SWEEP_CMD="$IDLE_WAKE/off.sh" WAIT_FOCUS_CMD="$IDLE_WAKE/off.sh"
    export HOUSEKEEPING_DIGEST_SECS=0
    timeout -k 1 10 bash "$HERE/chief-wait.sh" "$IDLE_WAKE/consoles/chief.md" --workers N61.md > "$IDLE_WAKE/wake" 2> "$IDLE_WAKE/err"
    rc=$?
    [ "$rc" -eq 0 ] && pass 'idle transition wakes the waiter' || fail "idle transition did not wake the waiter (rc $rc)"
    contains 'the wake names the worker state change' "$(cat "$IDLE_WAKE/wake")" 'WAKE tick changed=workers usage=PROCEED'
    timeout -k 1 2 bash "$HERE/chief-wait.sh" "$IDLE_WAKE/consoles/chief.md" --workers N61.md >> "$IDLE_WAKE/wake" 2>> "$IDLE_WAKE/err"
    rc=$?
    [ "$rc" -eq 124 ] && pass 'unchanged idle state keeps the re-armed waiter silent' || fail "idle re-arm unexpectedly exited (rc $rc)"
    wakes="$(grep -c '^WAKE ' "$IDLE_WAKE/wake")"
    [ "$wakes" = 1 ] && [ "$(cat "$IDLE_WAKE/count")" = 4 ] && pass 'one wake over three idle ticks' || fail "expected one wake over three idle ticks, got $wakes wakes"
    rm -f "$TICK_PROJECTS_DIR/p/idle.jsonl"
    mk_pgrep_x "$W/bin" 101 102 103
    [ "$fails" -eq 0 ]
)
if [ "${1:-}" = --idle-held-only ]; then
    if ! idle_held_cases; then fails=$((fails + 1)); fi
    printf '\n%d failure(s)\n' "$fails"
    [ "$fails" -eq 0 ]; exit $?
fi
if [ "${1:-}" != --ciq-sampled ] && [ "${1:-}" != --cachettl-only ]; then
    if ! idle_held_cases; then fails=$((fails + 1)); fi
fi

cachettl_cases() (
    local stamp out verbose_out scans
    stamp="$(date -u -d '55 minutes ago' +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"type":"custom-title","customTitle":"'"$KP"'-111-legN61"}\n{"type":"assistant","timestamp":"%s"}\n' "$stamp" > "$TICK_PROJECTS_DIR/p/cache.jsonl"
    out="$(bash "$SUT")"
    contains 'an idle 55-minute worker is listed in cachettl' "$out" ' cachettl=N61'
    verbose_out="$(bash "$SUT" --verbose)"
    contains 'verbose output names the cachettl worker' "$verbose_out" 'cachettl: N61'
    stamp="$(date -u -d '30 minutes ago' +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"type":"assistant","timestamp":"%s"}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/cache.jsonl"
    out="$(bash "$SUT")"
    not_contains 'an idle 30-minute worker is not listed' "$out" ' cachettl='
    stamp="$(date -u -d '55 minutes ago' +%Y-%m-%dT%H:%M:%SZ)"
    printf '{"type":"user","timestamp":"%s","toolUseResult":{"taskId":"wait-1"}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/cache.jsonl"
    out="$(bash "$SUT")"
    not_contains 'an old worker with an armed Monitor is not listed' "$out" ' cachettl='
    printf '{"type":"user","timestamp":"%s","toolUseResult":{"task_id":"wait-1"}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/cache.jsonl"
    out="$(bash "$SUT")"
    contains 'a stopped Monitor no longer hides an old idle worker' "$out" ' cachettl=N61'
    printf '{"type":"user","timestamp":"%s","toolUseResult":{"backgroundTaskId":"bash-1"}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/cache.jsonl"
    out="$(bash "$SUT")"
    not_contains 'an old worker with background Bash is not listed' "$out" ' cachettl='
    printf '{"type":"queue-operation","timestamp":"%s","content":"<task-notification><task-id>bash-1</task-id><status>completed</status></task-notification>"}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/cache.jsonl"
    out="$(bash "$SUT")"
    contains 'a terminal task notification restores the idle warning' "$out" ' cachettl=N61'
    printf '{"type":"user","timestamp":"%s","toolUseResult":{"taskId":"wait-2"}}\n{"type":"attachment","timestamp":"%s","attachment":{"prompt":"<task-notification><task-id>wait-2</task-id>still running</task-notification>"}}\n' "$stamp" "$stamp" >> "$TICK_PROJECTS_DIR/p/cache.jsonl"
    out="$(bash "$SUT")"
    not_contains 'a nonterminal notification leaves its wait armed' "$out" ' cachettl='
    printf '{"type":"user","timestamp":"%s","message":{"content":"<task-notification><task-id>wait-2</task-id><status>failed</status></task-notification>"}}\n' "$stamp" >> "$TICK_PROJECTS_DIR/p/cache.jsonl"
    printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/${KP}-6532-N1-other.md"
    printf '{"type":"custom-title","customTitle":"'"$KP"'-6532-N1-other"}\n{"type":"assistant","timestamp":"%s"}\n' "$stamp" > "$TICK_PROJECTS_DIR/p/other.jsonl"
    out="$(WORKERS="$KP-111-legN61 $KP-6532-N1-other" bash "$SUT")"
    contains 'multiple idle workers are comma joined after terminal notifications' "$out" ' cachettl=N61,N1'
    mkdir -p "$W/grepshim"
    # shellcheck disable=SC2016  # the shim script expands its own $* and "$@"
    printf '#!/bin/sh\ncase "$*" in *customTitle*) echo x >> "$GREP_COUNT_FILE" ;; esac\nexec "%s" "$@"\n' "$(command -v grep)" > "$W/grepshim/grep"
    chmod +x "$W/grepshim/grep"
    : > "$W/grepshim/count"
    two_workers=''"$KP"'-111-legN61 '"$KP"'-6532-N1-other'
    out="$(WORKERS="$two_workers" PATH="$W/grepshim:$PATH" GREP_COUNT_FILE="$W/grepshim/count" bash "$SUT")"
    contains 'the shared transcript index still lists both idle workers' "$out" ' cachettl=N61,N1'
    scans="$(wc -l < "$W/grepshim/count" | tr -d ' ')"
    [ "$scans" -le 1 ] && pass "two workers cost at most one transcript scan ($scans)" || fail "two workers cost $scans transcript scans, expected at most 1"
    touch -d '25 hours ago' "$TICK_PROJECTS_DIR/p/cache.jsonl"
    out="$(bash "$SUT")"
    not_contains 'a matching transcript older than the search window is ignored' "$out" ' cachettl='
    rm -f "$TICK_PROJECTS_DIR/p/cache.jsonl" "$TICK_PROJECTS_DIR/p/other.jsonl" "$W/handover/${KP}-6532-N1-other.md"
    out="$(bash "$SUT")"
    not_contains 'a missing transcript never invents an idle worker' "$out" ' cachettl='
    [ "$fails" -eq 0 ]
)
if [ "${1:-}" != --ciq-sampled ]; then
    if ! cachettl_cases; then fails=$((fails + 1)); fi
fi
if [ "${1:-}" = --cachettl-only ]; then
    printf '\n%d failure(s)\n' "$fails"
    [ "$fails" -eq 0 ]; exit $?
fi

mkdir -p "$W/repo/scripts/ci"
cat > "$W/repo/scripts/ci/queue-latency.sh" <<'STUB'
#!/bin/sh
printf '%s\n' "$STUB_CIQ_OUT"
STUB
sampled_out='ci-queue: jobs_in_progress=44/60 macos=0/5 queued=29 oldest_wait=10m sampled=true'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
contains 'a below-cap sampled probe stays unknown' "$sampled_tick" 'ciq=unknown'
not_contains 'a below-cap sampled probe is not an exact count' "$sampled_tick" 'ciq=44/60'
not_contains 'a below-cap sampled probe cannot claim saturation' "$sampled_tick" 'SATURATED'
sampled_out=$'ci-queue: jobs_in_progress=64/60 macos=0/5 queued=32 oldest_wait=10m\nci-queue: sampled=true'
rm -rf "$W/state"
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
not_contains 'one proven sampled breach does not raise SATURATED' "$sampled_tick" 'SATURATED'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
contains 'two proven sampled breaches still raise SATURATED' "$sampled_tick" 'ciq=64/60,mac=0/5,q=32,wait=10m,SATURATED'

rm -rf "$W/state"
sampled_out='ci-queue: jobs_in_progress=136/60 macos=0/5 queued=0 oldest_wait=0m'
STUB_CIQ_OUT="$sampled_out" bash "$SUT" >/dev/null 2>&1
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
contains 'running jobs preserve the reported count above the cap' "$sampled_tick" 'ciq=136/60,mac=0/5,q=0,wait=0m'
not_contains 'two above-cap ticks without waiting never saturate' "$sampled_tick" 'SATURATED'

rm -rf "$W/state"
sampled_out=$'ci-queue: jobs_in_progress=13/500 macos=0/5 queued=1 oldest_wait=0m\nci-queue: sampled=true'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
not_contains 'one below-cap waiting tick is not yet saturated' "$sampled_tick" 'SATURATED'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
contains 'two below-cap waiting ticks saturate' "$sampled_tick" 'ciq=13/500,mac=0/5,q=1,wait=0m,SATURATED'

sampled_out='ci-queue: jobs_in_progress=500/500 macos=0/5 queued=1 oldest_wait=0m'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
contains 'waiting at the cap still saturates' "$sampled_tick" 'ciq=500/500,mac=0/5,q=1,wait=0m,SATURATED'

sampled_out='ci-queue: jobs_in_progress=136/500 macos=0/5 queued=0 oldest_wait=0m'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
not_contains 'cleared waiting resets saturation despite running jobs' "$sampled_tick" 'SATURATED'
sampled_out='ci-queue: jobs_in_progress=13/500 macos=0/5 queued=1 oldest_wait=0m'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
not_contains 'waiting after a clear starts a new streak' "$sampled_tick" 'SATURATED'
sampled_out='ci-queue: unknown'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
contains 'unknown retains the waiting streak without certifying counts' "$sampled_tick" 'ciq=unknown'
sampled_out='ci-queue: jobs_in_progress=13/500 macos=0/5 queued=1 oldest_wait=0m'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
contains 'unknown does not clear a below-cap waiting streak' "$sampled_tick" 'ciq=13/500,mac=0/5,q=1,wait=0m,SATURATED'

rm -rf "$W/state"
sampled_out='ci-queue: jobs_in_progress=0/500 macos=0/5 queued=0 oldest_wait=2m'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
not_contains 'one oldest-wait-only tick is not yet saturated' "$sampled_tick" 'SATURATED'
sampled_tick="$(STUB_CIQ_OUT="$sampled_out" bash "$SUT" 2>/dev/null)"
contains 'oldest wait alone establishes persistent waiting' "$sampled_tick" 'ciq=0/500,mac=0/5,q=0,wait=2m,SATURATED'
rm -f "$W/repo/scripts/ci/queue-latency.sh"
rm -rf "$W/state"
if [ "${1:-}" = --ciq-sampled ]; then
    if [ "$fails" -eq 0 ]; then printf 'PASSED\n'; exit 0; else printf 'FAILED=%s\n' "$fails"; exit 1; fi
fi

worktree_prune_cases() (
    local repo="$W/prune-repo" bin="$W/prune-bin" state="$W/prune-state" stamp out
    mkdir -p "$repo/scripts" "$bin" "$state" || exit 1
    git init -q -b main "$repo" || exit 1
    git -C "$repo" config user.email test@example.com
    git -C "$repo" config user.name test
    printf 'base\n' > "$repo/README"
    git -C "$repo" add README
    git -C "$repo" commit -qm base || exit 1
    git init -q --bare "$W/prune-origin.git" || exit 1
    git -C "$repo" remote add origin "$W/prune-origin.git"
    printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$HERE/../../worktree.sh" > "$repo/scripts/worktree.sh"
    cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *'auth status'*) exit 0 ;;
    *'repo view'*) echo owner/repo; exit 0 ;;
    *'api --paginate repos/owner/repo/pulls'*)
        case "$*" in *state=open*) exit 0 ;; esac
        git for-each-ref --format='owner/repo%x09%(refname:short)%x09merged%x09%(objectname)' refs/heads/feat | sed 's/%x09/\t/g'
        exit 0 ;;
esac
printf 'unexpected gh command: %s\n' "$*" >&2
exit 1
STUB
    chmod +x "$bin/gh"
    if "$bin/gh" auth satus >/dev/null 2>&1; then fail 'forge stub accepts an invalid command'; else pass 'forge stub rejects unexpected commands'; fi
    printf 'CEILING 72/100 worktrees (alarm at 70)\n' > "$state/tick-wt-orphans-$(printf '%s' "$repo" | cksum | cut -d' ' -f1)"
    git -C "$repo" worktree add -qb feat/clean "$W/prune-clean" || exit 1
    git -C "$repo" worktree add -qb feat/dirty "$W/prune-dirty" || exit 1
    printf 'user work\n' >> "$W/prune-dirty/README"
    touch -d '2 hours ago' "$repo/.git/worktrees/prune-clean/logs/HEAD" "$repo/.git/worktrees/prune-dirty/logs/HEAD"
    git -C "$repo" remote set-url origin https://github.com/owner/repo.git
    prune_snap="$state/tick-wt-prs-$(printf '%s' "$(cd "$repo/.git" && pwd -P)" | cksum | cut -d' ' -f1)"
    prune_tick() {
        (cd "$repo" && PATH="$bin:$PATH" FORGE=github bash scripts/worktree.sh pr-cache > "$prune_snap.new" && mv "$prune_snap.new" "$prune_snap") || exit 1
        PATH="$bin:$PATH" REPO="$repo" TICK_STATE_DIR="$state" TOKEN='' WORKERS='' DOC='' \
            FORGE=github WORKTREE_ORPHAN_HOURS=0 bash "$SUT" 2>/dev/null
    }
    out="$(prune_tick)"
    [ ! -d "$W/prune-clean" ] && pass 'cadence reclaims an old merged clean worktree without manual clean' || fail 'cadence did not reclaim an old merged clean worktree'
    [ -d "$W/prune-dirty" ] && grep -qx 'user work' "$W/prune-dirty/README" && pass 'cadence preserves a dirty worktree and its edits' || fail 'cadence lost dirty user work'
    contains 'cadence keeps the tick output available' "$out" 'TICK '
    not_contains 'a successful sweep invalidates the stale ceiling census' "$out" ' wt-ceiling=72/100'
    stamp="$state/tick-wt-prune-$(printf '%s' "$repo/.git" | cksum | cut -d' ' -f1)"
    git -C "$repo" worktree add -qb feat/later "$W/prune-later" || exit 1
    out="$(prune_tick)"
    [ -d "$W/prune-later" ] && pass 'a second tick inside the hour does not sweep again' || fail 'cadence swept twice inside an hour'
    touch -d '61 minutes ago' "$stamp"
    exec 7>>"$stamp.lock"
    flock -n 7 || exit 1  # gnu-ok: chief kit is Linux-only
    out="$(prune_tick 7>&-)"
    [ -d "$W/prune-later" ] && pass 'a concurrent sweep lock suppresses a due tick' || fail 'cadence ignored a held sweep lock'
    exec 7>&-
    out="$(prune_tick)"
    [ ! -d "$W/prune-later" ] && pass 'the next due tick reclaims clean worktrees after the hour' || fail 'cadence did not sweep after the hour'
    [ -d "$W/prune-dirty" ] && pass 'later sweeps still preserve the dirty worktree' || fail 'later cadence removed the dirty worktree'
    cat > "$bin/date" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = +%s ] && [ -f "$PRUNE_CLOCK" ]; then cat "$PRUNE_CLOCK"; else /bin/date "$@"; fi
STUB
    cat > "$bin/timeout" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *"$PRUNE_WRAPPER prune --orphans") printf '%s\n' "$3" > "$PRUNE_BUDGET"; exit 0 ;;
    *"$PRUNE_WRAPPER prune "*) printf '%s\n' "$(( $(cat "$PRUNE_CLOCK") + 60 ))" > "$PRUNE_CLOCK"; exit 0 ;;
esac
exec /usr/bin/timeout "$@"
STUB
    chmod +x "$bin/date" "$bin/timeout"
    export PRUNE_CLOCK="$W/prune-clock"
    export PRUNE_BUDGET="$W/prune-budget"
    export PRUNE_WRAPPER="$repo/scripts/worktree.sh"
    /bin/date +%s > "$PRUNE_CLOCK"
    touch -d '61 minutes ago' "$stamp"
    rm -f "$state/tick-wt-orphans-$(printf '%s' "$repo" | cksum | cut -d' ' -f1)"
    out="$(prune_tick)"
    if [ -f "$PRUNE_BUDGET" ] && [ "$(cat "$PRUNE_BUDGET")" -eq 90 ]; then pass 'the census runs detached under its own 90 s cap, outside the tick budget'; else fail 'the census did not run detached under its own 90 s cap'; fi
    [ "$fails" -eq 0 ]
)
if ! worktree_prune_cases; then fails=$((fails + 1)); fi
worktree_bounded_cases() (
    local repo="$W/bound-repo" bin="$W/bound-bin" state="$W/bound-state" snap common sha i
    mkdir -p "$repo/scripts" "$bin" "$state" || exit 1
    git init -q -b main "$repo" || exit 1
    git -C "$repo" config user.email test@example.com
    git -C "$repo" config user.name test
    printf 'base\n' > "$repo/README"
    git -C "$repo" add README
    git -C "$repo" commit -qm base || exit 1
    git -C "$repo" remote add origin https://github.com/owner/repo.git
    printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$HERE/../../worktree.sh" > "$repo/scripts/worktree.sh"
    cat > "$bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *'auth status'*) exit 0 ;;
    *'repo view'*) echo owner/repo; exit 0 ;;
esac
exit 1
STUB
    chmod +x "$bin/gh"
    git -C "$repo" worktree add -qb feat/big "$W/bound-big" || exit 1
    touch -d '2 hours ago' "$repo/.git/worktrees/bound-big/logs/HEAD"
    sha="$(git -C "$repo" rev-parse feat/big)"
    common="$(cd "$repo/.git" && pwd -P)"
    snap="$state/tick-wt-prs-$(printf '%s' "$common" | cksum | cut -d' ' -f1)"
    {
        printf '# nwo=owner/repo\n# scope=all\n'
        for ((i = 0; i < 1000; i++)); do
            printf 'owner/repo\tfiller/branch-%04d-padding-padding-padding-padding\tclosed\t%040x\n' "$i" "$i"
        done
        printf 'owner/repo\tfeat/big\tmerged\t%s\n' "$sha"
        printf '# complete rows=1001\n'
    } > "$snap"
    if [ "$(wc -c < "$snap")" -gt 65536 ]; then pass 'the recorded PR list is over 64 KB'; else fail 'the recorded PR list is under 64 KB'; fi
    bound_tick() {
        PATH="$bin:$PATH" REPO="$repo" TICK_STATE_DIR="$state" TICK_DEADLINE_SEC=240 TICK_WT_PRCACHE_TTL=1800 TOKEN='' WORKERS='' DOC='' \
            FORGE=github WORKTREE_ORPHAN_HOURS=0 bash "$SUT" >/dev/null 2>&1
    }
    bound_tick
    if [ ! -d "$W/bound-big" ]; then pass 'a sweep with a recorded PR list reaches its loop and reclaims a tree inside the bound'; else fail 'the sweep died before its prune loop and reclaimed nothing'; fi
    git -C "$repo" worktree add -qb feat/stale "$W/bound-stale" || exit 1
    touch -d '2 hours ago' "$repo/.git/worktrees/bound-stale/logs/HEAD"
    stamp="$state/tick-wt-prune-$(printf '%s' "$common" | cksum | cut -d' ' -f1)"
    touch -d '2 hours ago' "$stamp" "$snap"
    bound_tick || exit 1
    if [ -d "$W/bound-stale" ] && [ -e "$stamp" ] && [ "$(find "$stamp" -mmin -60 | wc -l)" -eq 0 ]; then pass 'a stale PR list defers the sweep and keeps the hourly stamp for the next tick'; else fail 'a stale PR list still ran a sweep'; fi
    [ "$fails" -eq 0 ]
)
if ! worktree_bounded_cases; then fails=$((fails + 1)); fi
if [ "${1:-}" = --worktree-prune-only ]; then
    printf '\n%d failure(s)\n' "$fails"
    [ "$fails" -eq 0 ]; exit $?
fi

gql_hm="$(date -d @1790000000 +%H:%M 2>/dev/null || date -r 1790000000 +%H:%M)"
out="$(HIMMEL_CLASSIFIER_DENIALS_LOG="$W/denials-default-missing.jsonl" bash "$SUT")"; rc=$?
out="$(printf '%s\n' "$out" | sed 's/ reads=[^ ]*//')"
expected='TICK 12:34 workers=N61:FRESH,N65:FREE livestate=skip procs=1,unwatched=N9 models=sonnet:1 atq=2 suites=1alive/0dead prs=#2247,#2250 unowned-prs=none usage=5h30/wk28/codex=5h12/wk34 fill=28 tails=N61:LIVE,N65:READY acts=N65:READY#1 inbox=N61:10/4 fleet=1/8 capacity=UNDERFILLED:7 gql=4321/'"$gql_hm"' workerset=skip board=skip tracker=skip vault=skip cloud=skip orphans-wip=skip pool=skip denials=none ciq=unknown ciguard=unknown cired=unknown vmrun=off overdue-proofs=0'
lines="$(printf '%s\n' "$out" | wc -l | tr -d '[:space:]')"
if [ "$rc" -eq 0 ] && [ "$lines" = 1 ] && [ "$out" = "$expected" ]; then
    pass 'default run emits exactly the expected one batched line'
else
    fail "default run exact line (rc=$rc lines=$lines out='$out')"
fi

for kv in workers=N61:FRESH,N65:FREE livestate=skip prs=#2247,#2250 tails=N61:LIVE,N65:READY \
    workerset=skip board=skip tracker=skip vault=skip cloud=skip orphans-wip=skip \
    denials=none vmrun=off unowned-prs=none usage=5h30/wk28/codex=5h12/wk34; do
    contains "reader field stays byte-identical: $kv" " $out " " $kv "
done
compact_full="$(STUB_FLEET_LINE='bank-preflight: FLEET native=8 claudex=0 openrouter=0 reserved=0 total=8/8' bash "$SUT")"
contains 'capacity=ok stays present to clear the underfill streak' "$compact_full" ' capacity=ok '
for kv in hb=ok ceiling=ok ext-prs=none tick=UNKNOWN orphans=none nonces=skip plan-index=skip or=skip fails=skip; do
    not_contains "compact line omits unconsumed default $kv" " $out " " $kv "
done

printf '10\n' > "$W/handover/inbox/.cursor/N61"
printf 'partial' > "$W/handover/inbox/N66.md"
: > "$W/handover/inbox/N67.md"
not_contains 'all consumed or partial inboxes omit inbox= entirely' "$(bash "$SUT")" ' inbox='
printf 'new\n' > "$W/handover/inbox/N66.md"
contains 'a new inbox with no cursor surfaces its unread line' "$(bash "$SUT")" ' inbox=N66:4/0 '
printf '4\n' > "$W/handover/inbox/N66.md.cursor"
not_contains 'native follower cursor hides a consumed inbox' "$(bash "$SUT")" ' inbox='
printf 'broken\n' > "$W/handover/inbox/N66.md.cursor"
contains 'a corrupt native cursor means the line is unread' "$(bash "$SUT")" ' inbox=N66:4/0 '
printf '0\n' > "$W/handover/inbox/.cursor/N66"
printf '4\n' > "$W/handover/inbox/N66.md.cursor"
contains 'hook delivery cursor wins over a follower wake cursor' "$(bash "$SUT")" ' inbox=N66:4/0 '
printf '04\n' > "$W/handover/inbox/.cursor/N66"
not_contains 'a leading-zero hook cursor is compared in decimal' "$(bash "$SUT")" ' inbox='
printf '4\n' > "$W/handover/inbox/.cursor/N61"
rm -f "$W/handover/inbox/N66.md" "$W/handover/inbox/N66.md.cursor" "$W/handover/inbox/.cursor/N66" "$W/handover/inbox/N67.md"

weekly_only="$(STUB_USAGE_ROW='claudex funded measured weekly used=6% free=94% resets=2026-10-20T05:00:09.000Z' HIMMEL_CLASSIFIER_DENIALS_LOG="$W/denials-default-missing.jsonl" bash "$SUT")"
case "$weekly_only" in
    *' usage=5h30/wk28/codex=5hnone/wk6 '*) pass 'a weekly-only codex row reads as no 5h limit' ;;
    *) fail "weekly-only codex row (out='$weekly_only')" ;;
esac

verbose="$(bash "$SUT" --verbose)"; rc=$?
verbose_lines="$(printf '%s\n' "$verbose" | wc -l | tr -d '[:space:]')"
if [ "$rc" -eq 0 ] && [ "$verbose_lines" -gt 1 ]; then
    pass '--verbose emits a multi-line human form'
else
    fail "--verbose emits multiple lines (rc=$rc lines=$verbose_lines)"
fi
contains '--verbose labels worker locks' "$verbose" 'worker-session locks: N61:FRESH,N65:FREE'
contains '--verbose prints the description next to the label of a no-PR worker' "$verbose" 'worker-session descriptions: N61  Add a login form'
not_contains 'the compact tick line carries no descriptions' "$(bash "$SUT")" 'Add a login form'
contains '--verbose labels context fill' "$verbose" 'fill: 28'
contains '--verbose labels worker models' "$verbose" 'worker-session models: sonnet:1'

mkdir -p "$W/project"
# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '> the repo you ship from is **`x`**. The project this console is FOR is **`'"$W/project"'`** — you' \
    > "$W/handover/chief-project.md"
proj_out="$(TOKEN='' GH_STUB_CWD="$W/project" bash "$SUT" --doc "$W/handover/chief-project.md")"
contains 'a foreign chief lists its project PRs (gh runs in the project)' "$proj_out" ' prs=#2247,#2250 '
proj_out="$(TOKEN='' bash "$SUT" --doc "$W/handover/chief-project.md")"
contains 'a foreign chief never lists the himmel REPO PRs' "$proj_out" ' prs=? '
# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '> The project this console is FOR is **`none — this console runs in the himmel checkout itself`** — you' \
    > "$W/handover/chief-himmel.md"
proj_out="$(TOKEN='' bash "$SUT" --doc "$W/handover/chief-himmel.md")"
contains 'a himmel chief (project line reads none) lists the REPO PRs' "$proj_out" ' prs=#2247,#2250 '

iso_ago() { date -u -d "-$1 min" +%Y-%m-%dT%H:%M:%SZ; }
rows_5542="$(printf '%s\t%s\t%s\t%s\t%s\t%s\\n' \
    3001 feat/"$kp"-111-owned false me false "$(iso_ago 300)" \
    3002 feat/"$kp"-999-orphan false me false "$(iso_ago 125)" \
    3003 feat/"$kp"-998-draft true me false "$(iso_ago 300)" \
    3004 feat/"$kp"-997-young false me false "$(iso_ago 3)" \
    3005 fix/ext-thing false stranger true "$(iso_ago 300)" \
    3006 feat/"$kp"-222-ready-worker false me false "$(iso_ago 300)")"
own_out="$(STUB_PR_ROWS="$rows_5542" bash "$SUT")"
contains 'an open PR with no lock or worker appears in unowned-prs with its age' "$own_out" 'unowned-prs=#3002:125m'
not_contains 'a PR owned by a held lock is not unowned' "$own_out" '#3001:'
not_contains 'a draft PR is not unowned' "$own_out" '#3003:'
not_contains 'a PR inside the grace period is not unowned' "$own_out" '#3004:'
not_contains 'a fork PR is not unowned' "$own_out" '#3005:'
contains 'a fork PR is listed in ext-prs' "$own_out" 'ext-prs=#3005'
contains 'a worker whose lock is free still owns nothing, so its PR is flagged' "$own_out" '#3006:300m'
contains 'prs= still lists every open PR' "$own_out" 'prs=#3001,#3002,#3003,#3004,#3005,#3006 '
failed_read="$(STUB_PR_FAIL=1 bash "$SUT")"
contains 'a failed gh read is unowned-prs=?, not an all-clear' "$failed_read" ' unowned-prs=? '
contains 'a failed gh read is ext-prs=?, not an all-clear' "$failed_read" ' ext-prs=? '
contains 'a failed gh read is prs=?, not an all-clear' "$(STUB_PR_FAIL=1 bash "$SUT")" ' prs=? '
if [ -n "$_TIMEOUT_BIN" ]; then
    printf '#!/usr/bin/env bash\ntouch "%s"\necho STALL 42 no-ci\n' "$W/pr-hung-stall.ran" > "$W/pr-hung-stall"
    rm -f "$W/pr-hung-stall.ran" "$W/pr-hung-stall.cache"
    pr_hung="$(STUB_PR_SLEEP=5 TICK_DEADLINE_SEC=1 TICK_STALL_PROBE="$W/pr-hung-stall" TICK_STALL_CACHE="$W/pr-hung-stall.cache" bash "$SUT" 2>/dev/null)"
    contains 'a hung gh list reads prs=?, not an all-clear' "$pr_hung" ' prs=? '
    contains 'a hung gh list still yields the worker state' "$pr_hung" ' workers=N61:FRESH'
    contains 'past the deadline the stall probe is skipped and stall= reads ? with no cache' "$pr_hung" ' stall=?'
    [ ! -e "$W/pr-hung-stall.ran" ] && pass 'past the deadline the stall probe never ran' || fail 'the stall probe ran past the deadline'
else
    skip 'hung gh list rows: no timeout binary'
fi
contains '--verbose names unowned PRs' "$(STUB_PR_ROWS="$rows_5542" bash "$SUT" --verbose)" 'unowned-prs: #3002:125m'
rows_6358="$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\\n' \
    3011 feat/"$kp"-991-red-orphan false me false "$(iso_ago 125)" 1 \
    3012 feat/"$kp"-992-pending-orphan false me false "$(iso_ago 125)" 0 \
    3013 feat/"$kp"-111-red-owned false me false "$(iso_ago 125)" 2 \
    3014 feat/"$kp"-993-red-draft true me false "$(iso_ago 125)" 1)"
red_out="$(STUB_PR_ROWS="$rows_6358" bash "$SUT")"
contains 'an orphan PR with a failed check is dispatch-owed' "$red_out" '#3011:125m:dispatch-owed'
contains 'a pending or green orphan stays a plain unowned PR' "$red_out" '#3012:125m '
not_contains 'a pending or green orphan is not dispatch-owed' "$red_out" '#3012:125m:dispatch-owed'
not_contains 'a red PR owned by a held lock is not flagged' "$red_out" '#3013:'
not_contains 'a red draft is not flagged' "$red_out" '#3014:'
contains '--verbose names the dispatch-owed PR' "$(STUB_PR_ROWS="$rows_6358" bash "$SUT" --verbose)" 'unowned-prs: #3011:125m:dispatch-owed'
jq -n --arg old "$(iso_ago 125)" --arg young "$(iso_ago 3)" --arg kp "$kp" '
  def pr($n; $slug; $merge; $when; $fail): {number: $n, headRefName: ("feat/" + $kp + "-" + $slug), isDraft: false, author: {login: "me"}, isCrossRepository: false, updatedAt: $when, statusCheckRollup: (if $fail then [{conclusion: "FAILURE"}] else [{conclusion: "SUCCESS"}] end), headRefOid: ("sha" + ($n | tostring)), createdAt: $when, labels: [], mergeable: $merge};
  [pr(3201; "981-conflict"; "CONFLICTING"; $old; false),
   pr(3202; "982-unknown"; "UNKNOWN"; $old; false),
   pr(3203; "983-clean"; "MERGEABLE"; $old; false),
   pr(3204; "984-young-conflict"; "CONFLICTING"; $young; false),
   pr(3205; "985-conflict-red"; "CONFLICTING"; $old; true)]' > "$W/conflict-prs.json"
conf_out="$(STUB_PR_JSON="$W/conflict-prs.json" bash "$SUT")"
contains '11840 an unowned PR GitHub reports as CONFLICTING is dispatch-owed' "$conf_out" '#3201:125m:dispatch-owed'
contains '11840 a PR whose mergeable is UNKNOWN stays a plain unowned PR' "$conf_out" '#3202:125m,'
not_contains '11840 a PR whose mergeable is UNKNOWN is not dispatch-owed' "$conf_out" '#3202:125m:dispatch-owed'
contains '11840 a PR with neither a conflict nor a failed check stays a plain unowned PR' "$conf_out" '#3203:125m,'
not_contains '11840 a PR with neither a conflict nor a failed check is not dispatch-owed' "$conf_out" '#3203:125m:dispatch-owed'
not_contains '11840 a conflicted PR inside the grace period is not listed' "$conf_out" '#3204:'
contains '11840 a conflicted PR with a failed check is dispatch-owed once' "$conf_out" '#3205:125m:dispatch-owed'
dep_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t0\tsha%s\t%s\t\\n' "$1" "$2" "$3" "$4" "$5" "$6" "$1" "$7"; }
dep_one="$(dep_row 3101 dependabot/pip/x/foo-1.2.3 false app/dependabot false "$(iso_ago 20)" "$(iso_ago 20)")"
dep_out="$(STUB_PR_ROWS="$dep_one" bash "$SUT")"
contains 'D1 an open Dependabot PR is named in dependabot= with its ages' "$dep_out" ' dependabot=1:20m:20m:#3101 '
not_contains 'D2 a Dependabot PR is not unowned' "$(printf '%s\n' "$dep_out" | grep -oE 'unowned-prs=[^ ]*')" '#3101'
contains 'D2 a Dependabot PR stays in prs=' "$dep_out" ' prs=#3101 '
dep_not="$(dep_row 3112 feat/"$kp"-1-dependabot-docs false me false "$(iso_ago 20)" "$(iso_ago 20)")$(dep_row 3113 dependabot/npm/d true app/dependabot false "$(iso_ago 20)" "$(iso_ago 20)")$(dep_row 3114 dependabot/npm/f false app/dependabot true "$(iso_ago 20)" "$(iso_ago 20)")"
not_contains 'D3 a key branch, a draft and a fork PR print no dependabot=' "$(STUB_PR_ROWS="$dep_not" bash "$SUT")" ' dependabot='
dep_two="$(dep_row 3110 dependabot/npm/y false me false "$(iso_ago 20)" "$(iso_ago 20)")$(dep_row 3111 feat/x false app/Dependabot false "$(iso_ago 20)" "$(iso_ago 20)")"
contains 'D3 a dependabot/ head and a mixed-case dependabot author count' "$(STUB_PR_ROWS="$dep_not$dep_two" bash "$SUT")" ' dependabot=2:20m:20m:#3110,#3111 '
contains 'D4 a failed gh read is dependabot=?' "$(STUB_PR_FAIL=1 bash "$SUT")" ' dependabot=? '
dep_pair="$(dep_row 3102 dependabot/npm/b false app/dependabot false "$(iso_ago 3)" "$(iso_ago 3)")$(dep_row 3101 dependabot/npm/a false app/dependabot false "$(iso_ago 300)" "$(iso_ago 300)")"
contains 'D5 the PRs sort by number and the ages go by value' "$(STUB_PR_ROWS="$dep_pair" bash "$SUT")" ' dependabot=2:300m:3m:#3101,#3102 '
contains 'D6 --verbose prints the dependabot line' "$(STUB_PR_ROWS="$dep_pair" bash "$SUT" --verbose)" 'dependabot: 2 open, oldest 300m, newest 3m: #3101,#3102'
jq -n --arg old "$(iso_ago 40)" --arg new "$(iso_ago 20)" '[
  {number: 3101, headRefName: "dependabot/npm/a", isDraft: false, author: {login: "app/dependabot"}, isCrossRepository: false, updatedAt: $new, statusCheckRollup: [], headRefOid: "a1", createdAt: $new, labels: []},
  {number: 3102, headRefName: "dependabot/npm/b", isDraft: false, author: {login: "app/dependabot"}, isCrossRepository: false, updatedAt: $old, statusCheckRollup: [], headRefOid: "b2", createdAt: $old, labels: [{name: "dependencies"}]}
]' > "$W/dep-prs.json"
contains 'D7 the real filter gives each unlabelled and labelled PR its age' "$(STUB_PR_JSON="$W/dep-prs.json" bash "$SUT")" ' dependabot=2:40m:20m:#3101,#3102 '
for dep_bad_at in '' garbled; do
    contains "D8 a createdAt of '$dep_bad_at' is dependabot=?" "$(STUB_PR_ROWS="$(dep_row 3101 dependabot/npm/a false app/dependabot false "$(iso_ago 20)" "$dep_bad_at")" bash "$SUT")" ' dependabot=? '
done
dep_proj="$(STUB_PR_ROWS="$dep_one" TOKEN='' GH_STUB_CWD="$W/project" bash "$SUT" --doc "$W/handover/chief-project.md")"
not_contains 'D9 a project chief gets no dependabot=' "$dep_proj" ' dependabot='
contains 'D9 a project chief still lists the PR as unowned' "$dep_proj" 'unowned-prs=#3101:20m'
dep_proj="$(STUB_PR_FAIL=1 TOKEN='' GH_STUB_CWD="$W/project" bash "$SUT" --doc "$W/handover/chief-project.md")"
not_contains 'D9 a project chief with a failed read gets no dependabot=' "$dep_proj" ' dependabot='

mkdir -p "$W/cloudbucket"
printf '%s\n' '# chief' > "$W/cloudbucket/chief.md"
printf '%s\t%s\t%s\t%s\n' "$(date +%Y-%m-%dT%H:%M:%S)" $KP-999 session_x 'claude --teleport session_x' > "$W/cloudbucket/cloud-sessions.tsv"
cloud_own_out="$(STUB_PR_ROWS="$rows_5542" bash "$SUT" --doc "$W/cloudbucket/chief.md")"
not_contains 'a PR whose ticket has a live cloud session is not unowned' "$cloud_own_out" '#3002:'
printf '%s\t%s\t%s\t%s\n' "$(date -d '60 hours ago' +%Y-%m-%dT%H:%M:%S)" $KP-999 session_x 'claude --teleport session_x' > "$W/cloudbucket/cloud-sessions.tsv"  # gnu-ok: Linux-only kit
out="$(STUB_PR_ROWS="$rows_5542" bash "$SUT" --doc "$W/cloudbucket/chief.md")"
not_contains '10378 T1: a cloud session 60 hours old still owns its PR' "$out" '#3002:'
printf '%s\t%s\t%s\t%s\n' garbage $KP-999 session_x 'claude --teleport session_x' > "$W/cloudbucket/cloud-sessions.tsv"
out="$(STUB_PR_ROWS="$rows_5542" bash "$SUT" --doc "$W/cloudbucket/chief.md")"
not_contains '10378 T2: a cloud row whose time does not parse still owns its PR' "$out" '#3002:'
printf '%s\t%s\t%s\t%s\n' "$(date +%Y-%m-%dT%H:%M:%S)" $KP-999-probe session_x 'claude --teleport session_x' > "$W/cloudbucket/cloud-sessions.tsv"
out="$(STUB_PR_ROWS="$rows_5542" bash "$SUT" --doc "$W/cloudbucket/chief.md")"
contains '10378 T3: control: a row whose key field is not a key owns nothing' "$out" 'unowned-prs=#3002:'

mkdir -p "$W/heldbucket" "$W/held-mirror"
held_doc() {
    printf '# chief\n\n## Live state\n\nqueue: %s\nlast GO: none\n' "$1" > "$W/heldbucket/chief.md"
}
held_tick() { HIMMEL_JIRA_MIRROR="$W/held-mirror" bash "$SUT" --doc "$W/heldbucket/chief.md"; }
held_doc "#3002 HELD waits on 3001"
held_out="$(STUB_PR_ROWS="$rows_5542" held_tick)"
contains '10716 a HELD entry with no trigger reads as unowned in tick.sh' "$held_out" 'unowned-prs=#3002:125m'
not_contains '10716 a HELD entry with no trigger prints no relaunch=' "$held_out" ' relaunch='
held_doc "#3002 HELD wake=pr:3001"
held_out="$(STUB_PR_ROWS="$rows_5542" held_tick)"
contains '10716 a HELD entry with a trigger and no resume doc reads as unowned in tick.sh' "$held_out" 'unowned-prs=#3002:125m'
held_doc "#3001 HELD waits on 3002 wake=pr:3002 resume=/h/r.md"
contains '10716 a blocker PR named in an armed entry prose stays unowned in tick.sh' "$(STUB_PR_ROWS="$rows_5542" held_tick)" 'unowned-prs=#3002:125m'
held_doc "#3002 HELD wake=pr:3001 resume=/h/${KP}-999-N1-RESUME.md"
held_out="$(STUB_PR_ROWS="$rows_5542" held_tick)"
not_contains '10716 a HELD entry with a trigger and a resume doc is not unowned' "$held_out" '#3002:125m'
contains '10716 a trigger PR still open has not fired: relaunch=none' "$held_out" ' relaunch=none '
held_doc "#3002 HELD wake=pr:2999 resume=/h/${KP}-999-N1-RESUME.md"
held_out="$(STUB_PR_ROWS="$rows_5542" held_tick)"
contains '10716 a trigger PR no longer open fires: relaunch names the PR and its resume doc' "$held_out" ' relaunch=#3002:/h/'"$KP"'-999-N1-RESUME.md '
not_contains '10716 a fired entry is still not unowned' "$held_out" '#3002:125m'
contains '10716 a failed PR read is relaunch=?, never a fired trigger' "$(STUB_PR_FAIL=1 held_tick)" ' relaunch=? '
held_doc "#3002 HELD wake=done:${KP}-50 resume=/h/r.md"
printf -- '---\nstatusCategory: "In Progress"\n---\n' > "$W/held-mirror/${KP}-50.md"
contains '10716 a trigger ticket not Done has not fired' "$(STUB_PR_ROWS="$rows_5542" held_tick)" ' relaunch=none '
printf -- '---\nstatusCategory: "Done"\n---\n' > "$W/held-mirror/${KP}-50.md"
contains '10716 a trigger ticket Done in the mirror fires' "$(STUB_PR_ROWS="$rows_5542" held_tick)" ' relaunch=#3002:/h/r.md '
rm -f "$W/held-mirror/${KP}-50.md"
contains '10716 a trigger ticket the mirror cannot read is relaunch=?' "$(STUB_PR_ROWS="$rows_5542" held_tick)" ' relaunch=? '
held_doc "#3002 HELD wake=pr:2999 resume=/h/r.md | #3006 HELD wake=done:${KP}-51 resume=/h/s.md"
contains '10716 an unreadable trigger keeps the fired entries and adds ?' "$(STUB_PR_ROWS="$rows_5542" held_tick)" ' relaunch=#3002:/h/r.md,? '
held_doc "#3002 HELD wake=file:$W/heldbucket/decision.txt resume=/h/r.md"
contains '10716 a decision file not yet present has not fired' "$(STUB_PR_ROWS="$rows_5542" held_tick)" ' relaunch=none '
: > "$W/heldbucket/decision.txt"
contains '10716 a decision file present fires' "$(STUB_PR_ROWS="$rows_5542" held_tick)" ' relaunch=#3002:/h/r.md '
held_doc "#3002 HELD wake=pr:3001 resume=/h/a.md | #3006 HELD waits on 3001"
printf '[{"number":3002,"headRefName":"feat/'"$kp"'-999-orphan"},{"number":3006,"headRefName":"feat/'"$kp"'-222-ready-worker"},{"number":3007,"headRefName":"feat/'"$kp"'-995-x","author":{"login":"app/Dependabot"}},{"number":3008,"headRefName":"dependabot/npm/z","author":{"login":"me"}}]\n' > "$W/held-prs.json"
mkdir -p "$W/held-state"
opc_unowned="$(ORPHAN_PR_CHECK_PRS="$W/held-prs.json" TICKET_STATUS_STATE_DIR="$W/held-state" bash "$HERE/orphan-pr-check.sh" --doc "$W/heldbucket/chief.md" | awk '{ print $2 }' | paste -sd, -)"
rows_agree="$rows_5542$(dep_row 3007 feat/"$kp"-995-x false app/Dependabot false "$(iso_ago 125)" "$(iso_ago 125)")$(dep_row 3008 dependabot/npm/z false me false "$(iso_ago 125)" "$(iso_ago 125)")"
tick_unowned="$(STUB_PR_ROWS="$rows_agree" held_tick | grep -oE 'unowned-prs=[^ ]*' | tr ',' '\n' | grep -oE '#(3002|3006|3007|3008):' | tr -d '#:' | paste -sd, -)"
if [ "$opc_unowned" = 3006 ] && [ "$tick_unowned" = "$opc_unowned" ]; then
    pass '10716 orphan-pr-check.sh and tick.sh read the same HELD entries as unowned'
else
    fail "10716 orphan-pr-check.sh and tick.sh disagree on HELD entries (orphan-pr-check=$opc_unowned tick=$tick_unowned)"
fi

comma_out="$(bash "$SUT" --workers "$KP-111-legN61,$KP-222-legN65")"; comma_rc=$?
space_out="$(bash "$SUT" --workers "$KP-111-legN61 $KP-222-legN65")"; space_rc=$?
if [ "$comma_rc" -eq 0 ] && [ "$space_rc" -eq 0 ] && [ "$comma_out" = "$space_out" ]; then
    pass 'a comma-separated --workers produces byte-identical output to space-separated'
else
    fail "comma vs space --workers mismatch (comma='$comma_out' space='$space_out')"
fi
contains 'the comma-separated form resolves every worker, not just the last' "$comma_out" 'workers=N61:FRESH,N65:FREE'

workers_field="$(printf '%s\n' "$comma_out" | grep -oE 'workers=[^ ]+' | cut -d= -f2)"
workers_count="$(printf '%s\n' "$workers_field" | awk -F',' '{print NF}')"
if [ "$workers_count" = 2 ]; then
    pass 'workers= names exactly as many entries as --workers docs were passed'
else
    fail "workers= entry count mismatch (workers_field='$workers_field' count=$workers_count, expected 2)"
fi

fm="$W/handover/chief.fleet.json"
fm_n61="$W/handover/${KP}-111-legN61.md"
fm_n65="$W/handover/${KP}-222-legN65.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N61"},{"doc":"%s","label":"N65"}]}\n' "$fm_n61" "$fm_n65" > "$fm"
from_out="$(WORKERS='' bash "$SUT" --workers-from "$fm")"; from_rc=$?
argv_out="$(WORKERS='' bash "$SUT" --workers "$fm_n61 $fm_n65")"; argv_rc=$?
if [ "$from_rc" -eq 0 ] && [ "$argv_rc" -eq 0 ] && [ "$from_out" = "$argv_out" ]; then
    pass '--workers-from a manifest produces byte-identical output to the equivalent --workers'
else
    fail "--workers-from vs --workers mismatch (rc=$from_rc/$argv_rc from='$from_out' argv='$argv_out')"
fi
contains '--workers-from resolves every manifest worker' "$from_out" ' workers=N61:FRESH,N65:FREE '
printf '{"schema":1,"workers":[{"doc":"%s","label":"N61"}]}\n' "$fm_n61" > "$fm"
contains 'a manifest edit between two runs changes workers= with the same argv' \
    "$(WORKERS='' bash "$SUT" --workers-from "$fm")" ' workers=N61:FRESH '
contains '--workers and --workers-from union without duplicates' \
    "$(WORKERS='' bash "$SUT" --workers "$fm_n61 $fm_n65" --workers-from "$fm")" ' workers=N61:FRESH,N65:FREE '
contains 'a relative --workers spelling and its absolute manifest entry are judged once' \
    "$(WORKERS='' bash "$SUT" --workers $KP-111-legN61 --workers-from "$fm")" ' workers=N61:FRESH '
printf 'not json\n' > "$fm"
bad_out="$(WORKERS='' bash "$SUT" --workers-from "$fm" 2>/dev/null)"; bad_rc=$?
if [ "$bad_rc" -ne 0 ] && [ -z "$bad_out" ]; then
    pass 'an invalid manifest fails the tick instead of reading as no workers'
else
    fail "invalid manifest (rc=$bad_rc out='$bad_out')"
fi
miss_out="$(WORKERS='' bash "$SUT" --workers-from "$W/handover/no-such.fleet.json" 2>/dev/null)"; miss_rc=$?
if [ "$miss_rc" -ne 0 ] && [ -z "$miss_out" ]; then
    pass 'a missing manifest fails the tick'
else
    fail "missing manifest (rc=$miss_rc out='$miss_out')"
fi
rm -f "$fm"

lk_doc="$W/handover/${KP}-4869-N90-pilot.md"
printf '%s\n' '# pilot row' '- LIVE — working' > "$lk_doc"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N61","lane":"native"},{"doc":"%s","label":"N90","lane":"deepseek","lockless":true}]}\n' "$fm_n61" "$lk_doc" > "$fm"
lk_out="$(WORKERS='' bash "$SUT" --workers-from "$fm")"
contains 'a lockless row reads NOLOCK, never FREE' "$lk_out" ' workers=N61:FRESH,N90:NOLOCK '
contains 'a lockless row is judged by its tail marker' "$lk_out" ' tails=N61:LIVE,N90:LIVE '
printf '%s\n' '- WRAPPED — done, no stamp' >> "$lk_doc"
lk_out2="$(WORKERS='' bash "$SUT" --workers-from "$fm")"
contains 'an unstamped WRAPPED on a lockless row changes tails=' "$lk_out2" ' tails=N61:LIVE,N90:WRAPPED '
contains 'a wrapped lockless row stays NOLOCK, not FREE or WRAPPED-lock' "$lk_out2" ' workers=N61:FRESH,N90:NOLOCK '
printf '{"schema":1,"workers":[{"doc":"%s","label":"N61"},{"doc":"%s","label":"N90","lane":"deepseek"}]}\n' "$fm_n61" "$lk_doc" > "$fm"
contains 'a row without the lockless key is still judged by its lock' "$(WORKERS='' bash "$SUT" --workers-from "$fm")" ' workers=N61:FRESH,N90:WRAPPED '
rm -f "$fm" "$lk_doc"

md_real="$W/handover/${KP}-10257-BL1a-pilot-2026-11-23.md"
md_gone="${md_real%.md}-RESUME.md"
md_lreal="${md_real##*/}"; md_lreal="${md_lreal%.md}"
md_lgone="$md_lreal-RESUME"
md_lclosed="${KP}-10258-BH4a-closed-2026-11-23"
printf '%s\n' '# BL1a' '- READY 5793 GREEN' > "$md_real"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N61"},{"doc":"%s","label":"BL1a"}]}\n' "$fm_n61" "$md_gone" > "$fm"
md_out="$(WORKERS='' bash "$SUT" --workers-from "$fm" 2>/dev/null)"
contains '(10901) a manifest row naming a missing doc is named in workerdoc=' "$md_out" " workerdoc=MISSING:$md_lgone "
contains '(10901) the missing row keeps its tails= token' "$md_out" " tails=N61:LIVE,$md_lgone:? "
contains '(10901) --verbose names the missing worker doc' \
    "$(WORKERS='' bash "$SUT" --workers-from "$fm" --verbose 2>/dev/null)" "worker-session docs: MISSING:$md_lgone"
printf '{"schema":1,"workers":[{"doc":"%s","label":"BL1a"},{"doc":"%s","label":"BH4a"}]}\n' \
    "$md_gone" "$W/handover/$md_lclosed.md" > "$fm"
contains '(10901) every missing row is named' "$(WORKERS='' bash "$SUT" --workers-from "$fm" 2>/dev/null)" " workerdoc=MISSING:$md_lgone,$md_lclosed "
printf '{"schema":1,"workers":[{"doc":"%s","label":"N61"},{"doc":"%s","label":"BL1a"}]}\n' "$fm_n61" "$md_real" > "$fm"
md_ok="$(WORKERS='' bash "$SUT" --workers-from "$fm")"
contains '(10901) control: the row whose doc exists is judged by its tail' "$md_ok" " tails=N61:LIVE,$md_lreal:READY "
not_contains '(10901) control: a manifest whose docs all exist prints no workerdoc=' "$md_ok" ' workerdoc='
md_typo="$(WORKERS='' bash "$SUT" --workers "$md_gone" --workers-from "$fm" 2>/dev/null)"
contains '(10901) control: the tick reads the --workers typo as NOTFOUND' "$md_typo" "$md_lgone:NOTFOUND"
not_contains '(10901) control: a --workers typo is not a manifest row' "$md_typo" ' workerdoc='
rm -f "$fm" "$md_real"

# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N61:nonce-ok:tok-ok:111`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
ok_out="$(bash "$SUT")"; rc=$?
if [ "$rc" -eq 0 ]; then pass 'livestate=ok run exits 0'; else fail "livestate=ok run exits 0 (rc=$rc)"; fi
contains 'Live state agreeing with held locks reports ok' "$ok_out" 'livestate=ok'

# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N65:nonce-stale:tok-stale:222`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
named_not_held_out="$(bash "$SUT")"; rc=$?
if [ "$rc" -eq 0 ]; then pass 'livestate=DRIFT (named, not held) run exits 0'; else fail "livestate=DRIFT (named, not held) run exits 0 (rc=$rc)"; fi
contains 'Live state naming a worker with no held lock is DRIFT' "$named_not_held_out" 'livestate=DRIFT:N61,N65'

printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: none' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
held_not_named_out="$(bash "$SUT")"; rc=$?
if [ "$rc" -eq 0 ]; then pass 'livestate=DRIFT (held, not named) run exits 0'; else fail "livestate=DRIFT (held, not named) run exits 0 (rc=$rc)"; fi
contains 'a held lock absent from Live state is DRIFT' "$held_not_named_out" 'livestate=DRIFT:N61'

printf '%s\n' '# chief' '' 'no Live state section in this doc at all' > "$W/handover/chief.md"
no_section_out="$(bash "$SUT")"; rc=$?
if [ "$rc" -eq 0 ]; then pass 'livestate=unknown run exits 0'; else fail "livestate=unknown run exits 0 (rc=$rc)"; fi
contains 'a doc with no Live state section reports unknown, not ok' "$no_section_out" 'livestate=unknown'

kdoc="$W/handover/HIMMEL-nextleg-2026-09-20K-chief.md"
n61doc="$W/handover/${KP}-111-legN61.md"
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' '# K' '' '## Live state' '' \
    'workers: `N61:J-N61-0a1b2c:tok-61:111`' 'queue: none' 'last GO: none' 'acked: none' > "$kdoc"
unconfirmed_out="$(DOC="$kdoc" bash "$SUT")"; rc=$?
if [ "$rc" -eq 0 ]; then pass 'nonces=UNCONFIRMED run exits 0'; else fail "nonces=UNCONFIRMED run exits 0 (rc=$rc)"; fi
contains 'a held worker on the predecessor J prefix with no acceptance bullet is UNCONFIRMED under chief K' "$unconfirmed_out" 'nonces=UNCONFIRMED:N61'
contains '--verbose labels the nonce census' "$(DOC="$kdoc" bash "$SUT" --verbose)" 'nonces: UNCONFIRMED:N61'
case "$unconfirmed_out" in
    *STRANDED*) fail 'the field never asserts STRANDED: it cannot observe that' ;;
    *) pass 'the field never asserts STRANDED: it cannot observe that' ;;
esac

# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '# worker' '- LIVE — working' '## Results (newest at the bottom)' \
    '- 04:17 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-20K-chief` replaces `HIMMEL-nextleg-2026-09-19J-chief`' > "$n61doc"
relayed_out="$(DOC="$kdoc" bash "$SUT")"
contains 'an unrotated worker that accepted this chief reads nonces=RELAYED (relay without rotation is valid)' "$relayed_out" 'nonces=RELAYED:N61'
case "$relayed_out" in
    *UNCONFIRMED*|*STRANDED*) fail 'an unrotated worker that accepted this chief must not read as an incident' ;;
    *) pass 'an unrotated worker that accepted this chief must not read as an incident' ;;
esac
contains 'the tails census is unchanged by the acceptance bullet' "$relayed_out" 'tails=N61:LIVE'

# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '# worker' '- LIVE — working' '## Results' \
    '- 04:17 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-19J-chief` replaces `HIMMEL-nextleg-2026-09-18I-chief`' > "$n61doc"
contains 'an acceptance bullet naming a different chief does not confirm this one' "$(DOC="$kdoc" bash "$SUT")" 'nonces=UNCONFIRMED:N61'

# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '# worker' '- LIVE — working' '## Results' \
    '- 04:17 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-20L-chief` replaces `HIMMEL-nextleg-2026-09-20K-chief`' > "$n61doc"
contains 'a stem after the word replaces is the OUTGOING chief and confirms nothing' "$(DOC="$kdoc" bash "$SUT")" 'nonces=UNCONFIRMED:N61'

# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '# worker' '- LIVE — working' '## Results' \
    '- 04:17 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-20K-chief` replaces `HIMMEL-nextleg-2026-09-19J-chief`' \
    '- 05:02 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-20L-chief` replaces `HIMMEL-nextleg-2026-09-20K-chief`' > "$n61doc"
contains 'a later acceptance of another chief supersedes an earlier one' "$(DOC="$kdoc" bash "$SUT")" 'nonces=UNCONFIRMED:N61'

# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '# worker' '- LIVE — working' '## Results' \
    '- 04:17 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-20K-chief` replaces `HIMMEL-nextleg-2026-09-19J-chief`' > "$n61doc"
ln -s "$W/handover" "$W/hand over"
contains 'a worker doc path containing a space is read whole (RELAYED, not UNCONFIRMED)' "$(HANDOVER_DIR="$W/hand over" DOC="$kdoc" bash "$SUT")" 'nonces=RELAYED:N61'
rm -f "$W/hand over"

printf '%s\n' '# worker' '- LIVE — working' '## Results' \
    'note: SUCCESSION accepted: HIMMEL-nextleg-2026-09-20K-chief replaces J (prose, not a bullet)' > "$n61doc"
contains 'a non-bullet line mentioning SUCCESSION accepted confirms nothing' "$(DOC="$kdoc" bash "$SUT")" 'nonces=UNCONFIRMED:N61'
# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '# worker' '## Brief' \
    '- 04:17 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-20K-chief` replaces `HIMMEL-nextleg-2026-09-19J-chief`' \
    '## Results (newest at the bottom)' '- LIVE — working' > "$n61doc"
contains 'an acceptance bullet above ## Results confirms nothing' "$(DOC="$kdoc" bash "$SUT")" 'nonces=UNCONFIRMED:N61'
# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '# worker' '## Results' '- LIVE — working' '## Notes' \
    '- 04:17 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-20K-chief` replaces `HIMMEL-nextleg-2026-09-19J-chief`' > "$n61doc"
contains 'an acceptance bullet under a section after ## Results confirms nothing' "$(DOC="$kdoc" bash "$SUT")" 'nonces=UNCONFIRMED:N61'
# shellcheck disable=SC2016  # backtick spans, literal fixture text
printf '%s\n' '# worker' '## ResultsArchive' \
    '- 04:17 SUCCESSION accepted: `HIMMEL-nextleg-2026-09-20K-chief` replaces `HIMMEL-nextleg-2026-09-19J-chief`' > "$n61doc"
contains 'a heading that merely starts with Results is not the Results section' "$(DOC="$kdoc" bash "$SUT")" 'nonces=UNCONFIRMED:N61'
printf '%s\n' '# worker' '- LIVE — working' > "$n61doc"

# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' '# K' '' '## Live state' '' \
    'workers: `N61:K-N61-9f8e7d:tok-61:111`' 'queue: none' 'last GO: none' 'acked: none' > "$kdoc"
rotated_out="$(DOC="$kdoc" bash "$SUT")"
not_contains 'a held worker rotated onto the K prefix omits healthy nonces=' "$rotated_out" 'nonces='
case "$rotated_out" in
    *UNCONFIRMED*|*RELAYED*|*STRANDED*) fail 'a rotated worker reports neither UNCONFIRMED nor RELAYED' ;;
    *) pass 'a rotated worker reports neither UNCONFIRMED nor RELAYED' ;;
esac

# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' '# K' '' '## Live state' '' \
    'workers: `N61:K-N61-9f8e7d:tok-61:111`, `N65:J-N65-aa11bb:tok-65:222`' 'queue: none' 'last GO: none' 'acked: none' > "$kdoc"
not_contains 'a wrapped (FREE-lock) worker on an old prefix is not flagged -- nothing to rotate' "$(DOC="$kdoc" bash "$SUT")" 'nonces='

aadoc="$W/handover/HIMMEL-nextleg-2026-09-20AA-chief.md"
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' '# AA' '' '## Live state' '' \
    'workers: `N61:A-N61-0a1b2c:tok-61:111`' 'queue: none' 'last GO: none' 'acked: none' > "$aadoc"
contains 'letter A is not letter AA (prefix boundary is the dash)' "$(DOC="$aadoc" bash "$SUT")" 'nonces=UNCONFIRMED:N61'

# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N61:J-N61-0a1b2c:tok-61:111`' 'queue: none' 'last GO: none' 'acked: none' > "$W/handover/chief.md"
contains 'a chief doc name with no parseable letter reads nonces=unknown' "$(bash "$SUT")" 'nonces=unknown'

rm -f "$W/handover/chief.md" "$kdoc" "$aadoc"

mkdir -p "$W/bin-lossy"
mk_pgrep_x "$W/bin-lossy" 101 102 103
cat > "$W/bin-lossy/ps" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "-ww -o pid=,args= -p "*)
    printf '%s\n' \
      '101 claude --model claude-sonnet-5 --autocompact 200000 -n @@KP@@-111-legN61 work' \
      '102 claude --model claude-opus-5 --autocompact 200000 -n @@KP@@-222-legN9 work' \
      '103 claude --model claude-sonnet-5 -n HIMMEL-next-chief work'
    ;;
  *) exit 1 ;;
esac
STUB
kpsub "$W/bin-lossy/ps"
chmod +x "$W/bin-lossy/ps"
lossy_out="$(CLAUDE_SESSIONS_PROC="$W/no-such-proc" PATH="$W/bin-lossy:$PATH" bash "$SUT")"
contains 'the /proc-absent fallback still counts the dispatched worker' "$lossy_out" 'procs=1'
contains 'the /proc-absent fallback flags the degraded read' "$lossy_out" 'models=sonnet:1(lossy)'
not_contains 'the /proc-absent fallback omits healthy ceiling=' "$lossy_out" 'ceiling='

mkdir -p "$W/foreign-repo/scripts/handover" "$W/foreign-repo/scripts/lib" "$W/foreign-repo/scripts/lanes"
cp "$W/repo/scripts/handover/queue-lock.sh" "$W/foreign-repo/scripts/handover/queue-lock.sh"
cp "$W/repo/scripts/context-fill.sh" "$W/foreign-repo/scripts/context-fill.sh"
cp "$W/repo/scripts/lanes/worker-burn.sh" "$W/foreign-repo/scripts/lanes/worker-burn.sh"
cp "$W/repo/scripts/lib/usage-preflight.sh" "$W/foreign-repo/scripts/lib/usage-preflight.sh"
cp "$W/repo/scripts/lib/chokepoint-seam-guard.sh" "$W/foreign-repo/scripts/lib/chokepoint-seam-guard.sh"
foreign_out="$(REPO="$W/foreign-repo" PATH="$W/bin:$PATH" bash "$SUT" --workers "$KP-111-legN61")"
contains 'a foreign REPO (no scripts/lanes/lib/) still counts a live worker (#1335)' "$foreign_out" 'procs=1'
contains 'a foreign REPO still buckets its model' "$foreign_out" 'models=sonnet:1'
case "$foreign_out" in
    *procs=unknown*) fail 'a foreign REPO does not fall back to procs=unknown' ;;
    *) pass 'a foreign REPO does not fall back to procs=unknown' ;;
esac

mkdir -p "$W/bin-nopgrep"
cat > "$W/bin-nopgrep/pgrep" <<'STUB'
#!/usr/bin/env bash
exit 2
STUB
chmod +x "$W/bin-nopgrep/pgrep"
unsupported_out="$(CLAUDE_SESSIONS_PROC="$W/no-such-proc" PATH="$W/bin-nopgrep:$PATH" bash "$SUT" --workers '')"
contains 'no working census + no --workers reads workers=unsupported, not workers=none (#1335)' "$unsupported_out" 'workers=unsupported'
case "$unsupported_out" in
    *' workers=none '*) fail 'workers=none is not reused for an unsupported census' ;;
    *) pass 'workers=none is not reused for an unsupported census' ;;
esac

healthy_empty_out="$(bash "$SUT" --workers '')"
contains 'a healthy, census-confirmed empty fleet still reads workers=none' "$healthy_empty_out" 'workers=none'

mkcmdline 104 claude -n $KP-444-legN70 work
mk_pgrep_x "$W/bin-nomodel" 101 104
nomodel_out="$(PATH="$W/bin-nomodel:$PATH" bash "$SUT" --workers "$KP-111-legN61 $KP-444-legN70")"
contains 'a worker with no --model token buckets as unknown, not dropped' "$nomodel_out" 'models=sonnet:1,unknown:1'

mkcmdline 105 claude --settings /run/user/1000/himmel-chief/x/y.leg-settings.json \
    --append-system-prompt-file /run/user/1000/himmel-chief/x/worker-preface.md \
    --model claude-sonnet-5 -n $KP-333-foo-legN7-2026-01-01 work
mk_pgrep_x "$W/bin-profile" 103 105
profile_out="$(PATH="$W/bin-profile:$PATH" bash "$SUT" --workers "$KP-333-foo-legN7-2026-01-01")"
contains 'a --profile worker is counted in procs=' "$profile_out" 'procs=1'
contains 'a --profile worker is bucketed in models=' "$profile_out" 'models=sonnet:1'

mkcmdline 106 claude --model claude-sonnet-5 --autocompact auto -n $KP-111-legN61 work
mk_pgrep_x "$W/bin-drift" 106
drift_out="$(PATH="$W/bin-drift:$PATH" bash "$SUT" --workers "$KP-111-legN61")"
contains 'a drifted worker surfaces in ceiling=' "$drift_out" 'ceiling=DRIFT:'"$KP"'-111-legN61'

mkcmdline 107 claude --model claude-sonnet-5 --autocompact auto \
    -n HIMMEL-nextleg-2026-09-13Z-chief \
    -p "$(printf 'spoof\nclaude -n %s-999-fake-legN1-2026-01-01 more work' "$KP")"
mk_pgrep_x "$W/bin-spoof" 107
spoof_out="$(PATH="$W/bin-spoof:$PATH" bash "$SUT" --workers "$KP-999-fake-legN1-2026-01-01")"
not_contains 'a spoofed -n inside free-text argv is not counted' "$spoof_out" 'procs='
not_contains 'a spoofed -n inside free-text argv does not bucket a model' "$spoof_out" 'models='

mk_pgrep_x "$W/bin-vanished" 101 999
vanished_out="$(PATH="$W/bin-vanished:$PATH" bash "$SUT" --workers "$KP-111-legN61")"
contains 'a vanished pid (no /proc dir) does not affect procs=' "$vanished_out" 'procs=1'
case "$vanished_out" in
    *unreadable*) fail 'a vanished pid does not report unreadable=' ;;
    *) pass 'a vanished pid does not report unreadable=' ;;
esac

if [ "$(id -u)" = "0" ]; then
    printf 'SKIP - unreadable-cmdline case cannot be simulated as root (chmod 000 is still readable to root)\n'
else
    mkcmdline 199 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-888-legN102 work
    chmod 000 "$W/proc/199/cmdline"
    if [ -r "$W/proc/199/cmdline" ]; then
        printf 'SKIP - unreadable-cmdline case: chmod 000 did not remove read access here\n'
        chmod 700 "$W/proc/199/cmdline"
    else
        mk_pgrep_x "$W/bin-unreadable" 101 199
        unreadable_out="$(PATH="$W/bin-unreadable:$PATH" bash "$SUT" --workers "$KP-111-legN61")"
        contains 'an unreadable cmdline is surfaced as unreadable= in procs=' "$unreadable_out" 'procs=1,unreadable=1'
        chmod 700 "$W/proc/199/cmdline"
    fi
fi

rm -f "$W/handover/${KP}-222-legN65.md"
out="$(FILL_STALE=1 bash "$SUT" --workers "$KP-111-legN61 $KP-333-legN66" 2>"$W/notfound-stderr.txt")"; rc=$?
if [ "$rc" -eq 0 ]; then
    pass 'missing worker document is tolerated'
else
    fail "missing worker document is tolerated (rc=$rc)"
fi
contains 'unresolvable worker has NOTFOUND, not MISSING, as its lock status' "$out" 'workers=N61:FRESH,N66:NOTFOUND'
contains 'unresolvable worker has an explicit tail status' "$out" 'tails=N61:LIVE,N66:?'
contains 'an unresolvable worker doc emits a named warning on stderr' "$(cat "$W/notfound-stderr.txt")" 'tick: no such leg doc:'
case "$out" in *MISSING*) fail 'an unresolvable worker doc never prints bare MISSING' ;; *) pass 'an unresolvable worker doc never prints bare MISSING' ;; esac
contains 'context-fill rc=3 becomes unknown' "$out" 'fill=?'
case "$out" in *FILL_RC*) fail 'context-fill failure does not print FILL_RC chatter' ;; *) pass 'context-fill failure does not print FILL_RC chatter' ;; esac
missing_lines="$(printf '%s\n' "$out" | wc -l | tr -d '[:space:]')"
if [ "$missing_lines" = 1 ]; then pass 'degraded run still emits one line'; else fail "degraded run emitted $missing_lines lines"; fi

burn_out="$(bash "$SUT" --burn --workers "$KP-111-legN61 $KP-333-legN66")"; rc=$?
if [ "$rc" -eq 0 ]; then pass '--burn exits 0'; else fail "--burn exits 0 (rc=$rc)"; fi
contains '--burn appends first-turn/avg-ctx per worker' "$burn_out" 'burn=N61:74.3k/128.1k,N66:?'
burn_lines="$(printf '%s\n' "$burn_out" | wc -l | tr -d '[:space:]')"
if [ "$burn_lines" = 1 ]; then pass '--burn still emits one line'; else fail "--burn emitted $burn_lines lines"; fi

case "$burn_out" in *'no transcript found'*) fail '--burn leaks worker-burn stderr into the tick line' ;; *) pass '--burn keeps worker-burn stderr out of the line' ;; esac

noburn_out="$(bash "$SUT" --workers "$KP-111-legN61")"
case "$noburn_out" in *burn=*) fail 'burn= appears without --burn' ;; *) pass 'burn= is absent without --burn' ;; esac

budget_out="$(bash "$SUT" --burn --workers "$KP-111-legN61 $KP-777-legN77 $KP-888-legN88")"
contains '--burn marks a worker past the soft cost budget' "$budget_out" 'N77:32.3k/100.0k!SOFT'
contains '--burn marks a worker past the hard cost budget' "$budget_out" 'N88:32.3k/106.0k!HARD'
contains '--burn leaves a worker with no cost-eq unmarked' "$budget_out" 'N61:74.3k/128.1k,'
case "$noburn_out" in *'!SOFT'*|*'!HARD'*) fail 'a budget mark appears without --burn' ;; *) pass 'no budget mark without --burn' ;; esac
contains '--verbose --burn labels the burn line' "$(bash "$SUT" --verbose --burn --workers "$KP-111-legN61")" 'worker-session burn (first-turn/avg-ctx): N61:74.3k/128.1k'

mkcmdline 110 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3144-N1-chief-idle-guard work
mkcmdline 111 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3143-N2-merge-jira-optin work
mk_pgrep_x "$W/bin-conv" 110 111
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/${KP}-3144-N1-chief-idle-guard.md"
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/${KP}-3143-N2-merge-jira-optin.md"
# shellcheck disable=SC2016  # backtick worker span, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N1:nonce1:tok1:110`, `N2:nonce2:tok2:111`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
conv_out="$(PATH="$W/bin-conv:$PATH" bash "$SUT" --workers "$KP-3144-N1-chief-idle-guard $KP-3143-N2-merge-jira-optin")"
contains 'a current-convention worker label resolves to N<k>' "$conv_out" 'workers=N1:FRESH,N2:FRESH'
contains 'current-convention workers are counted in procs=' "$conv_out" 'procs=2'
contains 'current-convention workers are bucketed in models=' "$conv_out" 'models=sonnet:2'
contains 'current-convention workers compare like-with-like in livestate=' "$conv_out" 'livestate=ok'
case "$conv_out" in
    *DRIFT*) fail 'a current-convention worker must not report livestate=DRIFT' ;;
    *) pass 'a current-convention worker must not report livestate=DRIFT' ;;
esac

legacy_out="$(bash "$SUT" --workers "$KP-3064-legN12-old-chief-format" 2>/dev/null)"
contains 'a legacy -legN<k>- doc still resolves to N<k>' "$legacy_out" 'workers=N12:NOTFOUND'

mkdir -p "$W/bin-census-fail"
cat > "$W/bin-census-fail/pgrep" <<'STUB'
#!/usr/bin/env bash
exit 2
STUB
chmod +x "$W/bin-census-fail/pgrep"
census_fail_out="$(PATH="$W/bin-census-fail:$PATH" bash "$SUT" --workers "$KP-111-legN61")"
contains 'a fatal census scan reports procs=unknown, not a false procs=0' "$census_fail_out" 'procs=unknown'
contains 'a fatal census scan reports models=unknown, not a false models=none' "$census_fail_out" 'models=unknown'
case "$census_fail_out" in
    *'procs=0'*) fail 'a fatal census scan must not render procs=0' ;;
    *) pass 'a fatal census scan must not render procs=0' ;;
esac

no_workers_out="$(WORKERS='' bash "$SUT")"
contains 'no --workers reports procs=unknown, not a false procs=0' "$no_workers_out" 'procs=unknown'
contains 'no --workers reports models=unknown, not a false models=none' "$no_workers_out" 'models=unknown'
case "$no_workers_out" in
    *'procs=0'*) fail 'no --workers must not render procs=0' ;;
    *) pass 'no --workers must not render procs=0' ;;
esac

launch_log="$W/chief-work/chain/${KP}-9-N1-x.launch.log"
: > "$launch_log"; touch -d '2 hours ago' "$launch_log"
old_out="$(bash "$SUT")"
contains 'fleet=<live>/<cap> comes from the bank-preflight census' "$old_out" 'fleet=1/8'
contains 'live < cap and an old last dispatch is UNDERFILLED:<slack>' "$old_out" 'capacity=UNDERFILLED:7'
: > "$launch_log"
fresh_out="$(bash "$SUT")"
contains 'a fresh dispatch reads capacity=ok' "$fresh_out" 'fleet=1/8 capacity=ok'
touch -d '2 hours ago' "$launch_log"
tuned_out="$(TICK_UNDERFILL_MIN=180 bash "$SUT")"
contains 'TICK_UNDERFILL_MIN moves the threshold' "$tuned_out" 'capacity=ok'
bad_min_out="$(TICK_UNDERFILL_MIN=abc bash "$SUT")"
contains 'a non-numeric TICK_UNDERFILL_MIN falls back to 10' "$bad_min_out" 'capacity=UNDERFILLED:7'
full_out="$(STUB_FLEET_LINE='bank-preflight: FLEET native=8 claudex=0 reserved=0 total=8/8' bash "$SUT")"
contains 'live == cap is never underfilled' "$full_out" 'fleet=8/8 capacity=ok'
res_out="$(STUB_FLEET_LINE='bank-preflight: FLEET native=6 claudex=1 reserved=1 total=8/8' bash "$SUT")"
contains 'native+claudex+reserved arrive as bank-preflight total' "$res_out" 'fleet=8/8'
cap4_out="$(STUB_FLEET_LINE='bank-preflight: FLEET native=1 claudex=0 reserved=0 total=1/4' bash "$SUT")"
contains 'the cap is bank-preflight cap, not a tick constant' "$cap4_out" 'fleet=1/4 capacity=UNDERFILLED:3'
fail_out="$(STUB_FLEET_LINE='bank-preflight: FLEET ?/8' bash "$SUT")"
contains 'a failed fleet census reports fleet=?' "$fail_out" 'fleet=? capacity=unknown'
case "$fail_out" in
    *'capacity=ok'*|*UNDERFILLED*) fail 'a failed fleet census must not claim ok/UNDERFILLED' ;;
    *) pass 'a failed fleet census must not claim ok/UNDERFILLED' ;;
esac
mv "$W/repo/scripts/lib/usage-preflight.sh" "$W/usage-preflight.sh.away"
gone_out="$(bash "$SUT")"
contains 'a missing usage-preflight.sh reports fleet=?' "$gone_out" 'fleet=? capacity=unknown'
mv "$W/usage-preflight.sh.away" "$W/repo/scripts/lib/usage-preflight.sh"
STUB_PF_SEEN="$W/pf-seen" bash "$SUT" >/dev/null
contains 'tick asks bank-preflight for no ledger row and no launch refusal' "$(cat "$W/pf-seen" 2>/dev/null)" 'ledger=/dev/null launch=unset'
rm -f "$launch_log"
none_out="$(bash "$SUT")"
contains 'no launch log at all counts as no recent dispatch' "$none_out" 'capacity=UNDERFILLED:7'
mkdir -p "$W/xdg/himmel-chief/chain"
: > "$W/xdg/himmel-chief/chain/${KP}-9-N1-x.launch.log"
xdg_out="$(env -u TICK_LAUNCH_DIR XDG_RUNTIME_DIR="$W/xdg" bash "$SUT")"
contains 'the default launch dir is XDG_RUNTIME_DIR/himmel-chief' "$xdg_out" 'capacity=ok'
verbose_cap="$(bash "$SUT" --verbose)"
contains '--verbose labels fleet' "$verbose_cap" 'fleet: 1/8'
contains '--verbose labels capacity' "$verbose_cap" 'capacity: UNDERFILLED:7'
burn_cap="$(bash "$SUT" --burn --workers "$KP-111-legN61")"
case "$burn_cap" in
    *' burn=N61:'*' fleet=1/8 capacity=UNDERFILLED:7 gql='*) pass 'fleet=/capacity= append after every existing field incl. burn=' ;;
    *) fail "fleet=/capacity= not appended last under --burn (out='$burn_cap')" ;;
esac

mkcmdline 108 claude --settings /run/user/1000/himmel-chief/x/$KP-555-N41-thing.leg-settings.json \
    --model claude-sonnet-5 --autocompact 200000 -n $KP-555-N41-thing work
mk_pgrep_x "$W/bin-dated" 108
dated_out="$(PATH="$W/bin-dated:$PATH" bash "$SUT" --workers "$KP-555-N41-thing-2026-09-18")"
contains 'a date-suffixed worker doc still counts its live session in procs=' "$dated_out" 'procs=1'
contains 'a date-suffixed worker doc still buckets its model' "$dated_out" 'models=sonnet:1'
dated_resume_out="$(PATH="$W/bin-dated:$PATH" bash "$SUT" --workers "$KP-555-N41-thing-2026-09-18-RESUME")"
contains 'a date-suffixed -RESUME doc still counts its live session' "$dated_resume_out" 'procs=1'
dated_burn_out="$(PATH="$W/bin-dated:$PATH" bash "$SUT" --burn --workers "$KP-555-N41-thing-2026-09-18")"
contains 'a date-suffixed worker doc still resolves its --burn transcript' "$dated_burn_out" 'burn=N41:60.0k/90.0k'

qd() { rm -rf "$W/q-$1"; mkdir -p "$W/q-$1"; printf '%s' "$W/q-$1"; }
mkdir -p "$W/noenv"
: > "$W/gh-api.log"
gql_qd="$(qd probe)"
HIMMEL_QUOTA_DIR="$gql_qd" GH_READ_ENV_ROOT="$W/noenv" STUB_GH_API_LOG="$W/gh-api.log" bash "$SUT" >/dev/null
api_calls="$(wc -l < "$W/gh-api.log" | tr -d '[:space:]')"
if [ "$api_calls" = 2 ]; then
    pass 'a tick with no quota.tsv costs one graphql probe and one core probe'
else
    fail "a tick with no quota.tsv must cost two probes (calls=$api_calls)"
fi
contains 'the gql= probe is a real graphql call, not rate_limit' "$(cat "$W/gh-api.log")" 'graphql'
not_contains 'no probe is gh api rate_limit' "$(cat "$W/gh-api.log")" 'rate_limit'
: > "$W/gh-api.log"
HIMMEL_QUOTA_DIR="$gql_qd" GH_READ_ENV_ROOT="$W/noenv" STUB_GH_API_LOG="$W/gh-api.log" bash "$SUT" >/dev/null
api_calls="$(wc -l < "$W/gh-api.log" | tr -d '[:space:]')"
if [ "$api_calls" = 0 ]; then
    pass 'a tick under 170 s after the last reading costs no budget call'
else
    fail "a fresh quota.tsv must cost the tick no budget call (calls=$api_calls)"
fi
gql_ex_out="$(HIMMEL_QUOTA_DIR="$(qd ex)" GH_READ_ENV_ROOT="$W/noenv" STUB_GQL_OUT='HTTP/2.0 403 Forbidden\r\nX-Ratelimit-Remaining: 0\r\nX-Ratelimit-Reset: 1790000000\r\n\r\n' STUB_GQL_RC=1 bash "$SUT")"; gql_ex_rc=$?
if [ "$gql_ex_rc" -eq 0 ]; then
    contains 'an exhausted budget (gh exits 1, headers still printed) reads gql=0/<reset>' "$gql_ex_out" "gql=0/$gql_hm"
else
    fail "an exhausted budget must not fail the tick (rc=$gql_ex_rc)"
fi
gql_bad_out="$(HIMMEL_QUOTA_DIR="$(qd bad)" GH_READ_ENV_ROOT="$W/noenv" STUB_GQL_OUT='gh: connection refused\n' STUB_GQL_RC=1 bash "$SUT")"; gql_bad_rc=$?
if [ "$gql_bad_rc" -eq 0 ]; then
    contains 'unreadable headers read gql=? and never fail the tick' "$gql_bad_out" ' capacity=UNDERFILLED:7 gql=?'
else
    fail "unreadable gql headers must not fail the tick (rc=$gql_bad_rc)"
fi
gql_nores_out="$(HIMMEL_QUOTA_DIR="$(qd nores)" GH_READ_ENV_ROOT="$W/noenv" STUB_GQL_OUT='HTTP/2.0 200 OK\r\nX-Ratelimit-Remaining: 4321\r\n\r\n' bash "$SUT")"
contains 'a missing reset header reads gql=<remaining>/?' "$gql_nores_out" 'gql=4321/?'
gql_verbose="$(bash "$SUT" --verbose)"
contains '--verbose labels the graphql budget' "$gql_verbose" "gql: 4321/$gql_hm"
gql_burn="$(bash "$SUT" --burn --workers "$KP-111-legN61")"
case "$gql_burn" in
    *' burn=N61:'*" capacity=UNDERFILLED:7 gql=4321/$gql_hm "*) pass 'gql= keeps its slot under --burn with healthy orphan fields omitted' ;;
    *) fail "gql=/orphans= order under --burn (out='$gql_burn')" ;;
esac

mkdir -p "$W/readroot"
printf 'himmel_github_token_vm2=ghp_TICKTEST0123456789\n' > "$W/readroot/.env"  # gitleaks:allow fixture token
seed_rest() {
    local d="$1" main_rem="$2" read_rem="$3" now
    now="$(date +%s)"
    mkdir -p "$d"
    printf 'main\tgraphql\t4321\t5000\t1790000000\t%s\tok\nmain\tcore\t%s\t5000\t1790000000\t%s\tok\nread\tgraphql\t4321\t5000\t1790000000\t%s\tok\nread\tcore\t%s\t5000\t1790000000\t%s\tok\n' \
        "$now" "$main_rem" "$now" "$now" "$read_rem" "$now" > "$d/quota.tsv"
}
seed_rest "$W/q-rest" 4200 450
rest_out="$(HIMMEL_QUOTA_DIR="$W/q-rest" GH_READ_ENV_ROOT="$W/readroot" bash "$SUT")"
contains 'the tick shows the main token budget' "$rest_out" " rest-main=4200/5000@$gql_hm"
contains 'a read token at 9 % is flagged LOW' "$rest_out" " rest-read=450/5000@$gql_hm!LOW"
rest_v="$(HIMMEL_QUOTA_DIR="$W/q-rest" GH_READ_ENV_ROOT="$W/readroot" bash "$SUT" --verbose)"
contains '--verbose has one line per token, main' "$rest_v" "rest main: 4200/5000 reset $gql_hm"
contains '--verbose has one line per token, read with LOW' "$rest_v" "rest read: 450/5000 reset $gql_hm LOW"
seed_rest "$W/q-rest-ok" 4200 4000
rest_ok="$(HIMMEL_QUOTA_DIR="$W/q-rest-ok" GH_READ_ENV_ROOT="$W/readroot" bash "$SUT")"
case "$rest_ok" in *LOW*) fail "healthy budgets must not be flagged LOW (out='$rest_ok')" ;; *) pass 'healthy budgets carry no LOW flag' ;; esac

cat > "$W/ps-orphan.txt" <<'FIX'
    1     0 40-00:00:01 /sbin/init
  101     1    05:00:00 claude --model claude-sonnet-5 -n @@KP@@-111-legN61 work
  201   101    02:10:05 /usr/bin/zsh -c source /home/u/.claude/shell-snapshots/snapshot-zsh-1-a.sh 2>/dev/null || true && eval 'until false; do sleep 10; done'
FIX
kpsub "$W/ps-orphan.txt"
orph_out="$(PS_FIXTURE="$W/ps-orphan.txt" bash "$SUT")"; orph_rc=$?
orph_out="$(printf '%s\n' "$orph_out" | sed 's/ reads=[^ ]*//')"
if [ "$orph_rc" -eq 0 ]; then
    contains 'a stale wrapper under a live session surfaces as orphans=<name>:<n>/<m>m, last on the line' "$orph_out" " gql=4321/$gql_hm orphans=${KP}-111-legN61:1/130m"
else
    fail "an orphan inventory must not fail the tick (rc=$orph_rc)"
fi
contains '--verbose labels the orphan inventory' "$(PS_FIXTURE="$W/ps-orphan.txt" bash "$SUT" --verbose)" 'orphans: '"$KP"'-111-legN61:1/130m'
: > "$W/ps-empty.txt"
contains 'an unreadable process table reads orphans=? and never fails the tick' "$(PS_FIXTURE="$W/ps-empty.txt" bash "$SUT")" ' orphans=?'

l191=''"$KP"'-3269-N191-scorecard-discovery-2026-09-20-RESUME'
l192=''"$KP"'-3273-stop-queue-race-leg192-2026-09-20-RESUME'
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/$l191.md"
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/$l192.md"
mkcmdline 120 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3269-N191-scorecard-discovery work
mkcmdline 121 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3273-N192-stop-queue-race work
mk_pgrep_x "$W/bin-3277" 120 121
t3277() { PATH="$W/bin-3277:$PATH" bash "$SUT" --workers "$1"; }

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
o3277="$(t3277 "$l191 $l192")"
contains 'a template-pattern doc and a canonical doc both resolve to N<k>' "$o3277" 'workers=N191:FRESH,N192:FRESH'
contains 'both live workers are counted in procs=' "$o3277" 'procs=2'
contains 'both live workers are bucketed in models=' "$o3277" 'models=sonnet:2'
contains 'a legs: line written per chief-template.md reports no drift' "$o3277" 'livestate=ok'
case "$o3277" in
    *DRIFT*|*'procs=0'*) fail 'the shift-N pair must read neither DRIFT nor procs=0' ;;
    *) pass 'the shift-N pair must read neither DRIFT nor procs=0' ;;
esac
contains 'each doc counts only its own session' "$(t3277 "$l192")" 'procs=1'

printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/${KP}-9-odd-name-2026-09-20-RESUME.md"
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `'"$KP"'-9-odd-name-2026-09-20-RESUME:n:t:1` (odd doc, see `'"$KP"'-9-odd-name`)' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
contains 'a hyphenated label span parses, trailing backticked prose and all' "$(t3277 "$KP-9-odd-name-2026-09-20-RESUME")" 'livestate=ok'

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N199:J-N199-aaaaaa:tok-199:1`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
contains 'a genuinely stale Live state still reports DRIFT' "$(t3277 "$l191 $l192")" 'livestate=DRIFT:N192 '
contains 'a Live-state worker the arm omits reads workerset=unarmed, not DRIFT' "$(t3277 "$l191 $l192")" 'workerset=STALE:unarmed=N199'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `'"$KP"'-9-odd-name-2026-09-20-RESUME:n:t:1`, `'"$KP"'-8-gone-2026-09-20-RESUME:n:t:2`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/${KP}-8-gone-2026-09-20-RESUME.md"
contains 'a stale hyphenated label is still DRIFT, not silently dropped' "$(t3277 "$KP-9-odd-name-2026-09-20-RESUME $KP-8-gone-2026-09-20-RESUME")" "livestate=DRIFT:$KP-8-gone-2026-09-20-RESUME"

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (each entry is `<worker>:<nonce>:<lock-token>:<pid>`; the `legs:` key, see `'"$KP"'-9`, and `see: this` are prose)' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
o3280="$(t3277 "$l191 $l192")"
contains 'a backticked non-entry token on the legs: line is not a phantom worker' "$o3280" 'livestate=ok'
case "$o3280" in
    *DRIFT*|*MALFORMED*) fail "prose tokens on the legs: line must read neither DRIFT nor MALFORMED (${KP}-3280) ($o3280)" ;;
    *) pass 'prose tokens on the legs: line must read neither DRIFT nor MALFORMED' ;;
esac

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (last tick `procs:2`, `bank:5h30`, was `livestate=DRIFT:N192`; `N191` reported LIVE)' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
q3280="$(t3277 "$l191 $l192")"
contains 'quoted tick fields on the legs: line are prose, not entries' "$q3280" 'livestate=ok'
case "$q3280" in
    *DRIFT*|*MALFORMED*) fail "a non-label colon span must read neither DRIFT nor MALFORMED (${KP}-3280) ($q3280)" ;;
    *) pass 'a non-label colon span must read neither DRIFT nor MALFORMED' ;;
esac

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N199:J-N199-aaaaaa:tok-199:1` (the `legs:` key)' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
contains 'a stale Live state with prose on the line is DRIFT naming only real workers' "$(t3277 "$l191 $l192")" 'livestate=DRIFT:N192 '
contains 'the unarmed worker is named, with no phantom worker beside it' "$(t3277 "$l191 $l192")" 'workerset=STALE:unarmed=N199'

# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191`, `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
m3280="$(t3277 "$l191 $l192")"
contains 'a 3-field span reads MALFORMED naming its worker' "$m3280" 'livestate=MALFORMED:N191 '
case "$m3280" in
    *'livestate=ok'*|*DRIFT*) fail "a malformed span must read neither ok nor DRIFT (${KP}-3280) ($m3280)" ;;
    *) pass 'a malformed span must read neither ok nor DRIFT' ;;
esac
case "$m3280" in
    *J-N191-0a1b2c*|*tok-191*) fail 'MALFORMED must not print the span, which carries a nonce and lock token' ;;
    *) pass 'MALFORMED must not print the span, which carries a nonce and lock token' ;;
esac
for bad in 'N191:' 'N191:J-N191-0a1b2c' 'N191:J-N191-0a1b2c:tok-191:120:extra' 'N191::tok-191:120' 'N191:J-N191-0a1b2c::120' 'N191:J-N191-0a1b2c:tok-191:'; do
    printf '%s\n' '# chief' '' '## Live state' '' \
        "workers: \`$bad\`, \`N192:J-N192-3d4e5f:tok-192:121\`" 'queue: none' 'last GO: none' 'acked: none' \
        > "$W/handover/chief.md"
    contains "malformed span '$bad' reads MALFORMED, not ok" "$(t3277 "$l191 $l192")" 'livestate=MALFORMED:N191 '
done
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191`, `N199:J-N199-aaaaaa:tok-199:1`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
contains 'a malformed span and a stale worker both surface' "$(t3277 "$l191 $l192")" 'livestate=MALFORMED:N191;DRIFT:N192 '

wrap_case() {
    local desc="$1" want="$2" out
    shift 2
    printf '%s\n' '# chief' '' '## Live state' '' "$@" > "$W/handover/chief.md"
    out="$(t3277 "$l191 $l192")"
    contains "$desc: both locks are held (precondition)" "$out" 'workers=N191:FRESH,N192:FRESH'
    contains "$desc" "$out" "$want"
}
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a second legs: line is read' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    'workers: `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'an indented continuation line is read' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    '  `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'an unindented continuation line is read' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`,' \
    '`N192:J-N192-3d4e5f:tok-192:121` (wrapped by hand)' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a wrapped block ended by a blank line is read' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    '  `N192:J-N192-3d4e5f:tok-192:121`' '' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a malformed span on a continuation line reads MALFORMED' 'livestate=MALFORMED:N192 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    '  `N192:J-N192-3d4e5f:tok-192`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a worker on a continuation line the arm omits reads workerset=unarmed' 'workerset=STALE:unarmed=N199' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`' \
    '  `N199:J-N199-aaaaaa:tok-199:1`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a span after the blank line is not an entry (detail bullets may quote one)' 'livestate=DRIFT:N192 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' '' \
    '- N192 detail: `N192:J-N192-3d4e5f:tok-192:121`' 'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a span on the next field: line is not an entry' 'livestate=DRIFT:N192 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
    'queue: '"$KP"'-1 (`N192:J-N192-3d4e5f:tok-192:121`)' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'prose bullets directly under legs: (no blank line) are not entries or MALFORMED' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`' \
    '- **N192** BLOCKED — see `stuck-playbook.md:408`, `tick.sh:234`, worktree `.claude/worktrees/fix+'"$kp"'-3273-stop-queue-race`, head `798a4bda26487e04140d0b7aee715be51c7e7247`' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a seeded stub with a decisions: pointer reads no MALFORMED' 'livestate=ok ' \
    '> **Authority-bearing state, not a summary.** One `<worker>:<nonce>:<lock-token>:<pid>` span per worker.' \
    '> Format and optional fields: `chief-sections/live-state.md`.' '' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120` `N192:J-N192-3d4e5f:tok-192:121`' \
    'queue: none' 'last GO: none' 'acked: none' 'board: none yet' 'tracker: none' \
    'decisions: specs/decisions/chief-decisions-2026-10-20.md (latest #91)'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a .md:line cite on the legs: line is prose, not a malformed worker' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (see `stuck-playbook.md:408`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a .sh:line cite on the legs: line is prose' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (see `tick.sh:234`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a worktree path and a bare sha on the legs: line are prose' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (worktree `.claude/worktrees/fix+'"$kp"'-3273-stop-queue-race`, head `798a4bda26487e04140d0b7aee715be51c7e7247`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a worker-doc .md:line cite on the legs: line is prose' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (see `'"$KP"'-3273-N192-stop-queue-race-2026-09-20-RESUME.md:12`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'all four cite shapes together on the legs: line are prose' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (`stuck-playbook.md:408`, `tick.sh:234`, `.claude/worktrees/fix+'"$kp"'-3273-stop-queue-race`, `798a4bda26487e04140d0b7aee715be51c7e7247`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a truncated entry under a real label still reads MALFORMED beside a .md cite' 'livestate=MALFORMED:N199 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`, `N199:O-N199-9a03e6f1:120` (see `stuck-playbook.md:408`)' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a truncated entry under a real label reads MALFORMED with no cite on the line' 'livestate=MALFORMED:N199 ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`, `N199:O-N199-9a03e6f1:120`' \
    'queue: none' 'last GO: none' 'acked: none'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a truncated entry under a lettered successor label still reads MALFORMED' 'livestate=MALFORMED:N38b ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121`, `N38b:O-N38b-9a03e6f1:120` (see `chief-template.md:105`)' \
    'queue: none' 'last GO: none' 'acked: none'
for marker in '- ' '* ' '+ ' '1. ' '  - ' '> ' '# '; do
    # shellcheck disable=SC2016  # backtick worker spans, literal fixture text
    wrap_case "a '$marker' line ends the block" 'livestate=DRIFT:N192 ' \
        'workers: `N191:J-N191-0a1b2c:tok-191:120`' \
        "${marker}N192 detail: \`N192:J-N192-3d4e5f:tok-192:121\`" 'queue: none' 'last GO: none' 'acked: none'
done
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
wrap_case 'a one-line block with prose still reads ok' 'livestate=ok ' \
    'workers: `N191:J-N191-0a1b2c:tok-191:120`, `N192:J-N192-3d4e5f:tok-192:121` (the `legs:` key)' 'queue: none' 'last GO: none' 'acked: none'

mk_pgrep_x "$W/bin-3277-none" 103
g3277="$(PATH="$W/bin-3277-none:$PATH" bash "$SUT" --workers "$l191 $l192")"
contains 'held workers matching no census row read procs=unknown' "$g3277" 'procs=unknown'
contains 'held workers matching no census row read models=unknown' "$g3277" 'models=unknown'
case "$g3277" in
    *'procs=0'*|*'models=none'*) fail 'a matched-nothing filter must not render procs=0 / models=none' ;;
    *) pass 'a matched-nothing filter must not render procs=0 / models=none' ;;
esac
mk_pgrep_x "$W/bin-3277-half" 120
half3277="$(PATH="$W/bin-3277-half:$PATH" bash "$SUT" --workers "$l191 $l192")"
contains 'one live + one dead held worker reads a count plus the named unmatched worker' "$half3277" 'procs=1,unmatched=N192 '
contains 'one live + one dead held worker still buckets the live model' "$half3277" 'models=sonnet:1 '
l194=''"$KP"'-3277-tick-worker-identity-legN194-2026-09-20-RESUME'
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/$l194.md"
mkcmdline 123 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3277-N194-tick-worker-identity work
mk_pgrep_x "$W/bin-3277-194" 123
o194="$(PATH="$W/bin-3277-194:$PATH" bash "$SUT" --workers "$l194")"
contains 'a -legN<k>- doc with -worker- in its slug resolves to N<k> and its session is counted' "$o194" 'workers=N194:FRESH'
contains 'a -legN<k>- doc is counted in procs= against the <TICKET>-N<k>-<slug> session' "$o194" 'procs=1 '
mkcmdline 122 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3269-worker-of-scorecard work
mk_pgrep_x "$W/bin-3277-odd" 122
contains 'a live session under an underivable name reads procs=unknown' "$(PATH="$W/bin-3277-odd:$PATH" bash "$SUT" --workers "$l191")" 'procs=unknown'
not_contains 'a wrapped (FREE) worker with no session omits the zero procs count' "$(PATH="$W/bin-3277-none:$PATH" bash "$SUT" --workers "$KP-7-N77-wrapped-2026-09-20-RESUME" 2>/dev/null)" 'procs='

tpl3287="$HERE/../../../docs/handover/chief-template.md"
awk '/^## Live state$/ { keep = 1 } /^## Compact instructions$/ { keep = 0 } keep' "$tpl3287" > "$W/handover/chief.md"
contains 'the template Live state section was extracted' "$(cat "$W/handover/chief.md")" 'workers: '
o3287="$(bash "$SUT" --workers '')"
contains 'the chief template'"'"'s own legs: placeholder reads livestate=ok on a chief with no workers' "$o3287" 'livestate=ok '
case "$o3287" in
    *MALFORMED*|*DRIFT*) fail "the template placeholder must read neither MALFORMED nor DRIFT (${KP}-3287) ($o3287)" ;;
    *) pass 'the template placeholder must read neither MALFORMED nor DRIFT' ;;
esac
tick3287="$(grep -F '| tick |' "$HERE/../../../docs/handover/chief-sections/monitors.md")"
step3287="$(awk '/^10\. / { keep = 1 } /^11\. / { keep = 0 } keep' "$tpl3287")"
contains 'the tick row runs inside the step-10 waiter' "$tick3287" 'Runs inside the step-10 waiter'
case "$tick3287" in
    *'re-arms on each expiry notice'*) fail 'the tick row no longer arms a Monitor re-arm loop' ;;
    *) pass 'the tick row no longer arms a Monitor re-arm loop' ;;
esac
contains 'ACTION ZERO step 10 starts chief-wait.sh' "$step3287" 'chief-wait.sh'
contains 'ACTION ZERO step 10 retains the default one-shot arm' "$step3287" 'run_in_background: true'
contains 'ACTION ZERO step 10 documents the gated Monitor stream arm' "$step3287" '--stream --since prev-arm'
contains 'ACTION ZERO step 10 says how to verify the waiter is live' "$step3287" '<inbox>.wait'
case "$tick3287$step3287" in
    *'60 min'*) fail 'neither the tick row nor step 10 may still say 60 min' ;;
    *) pass 'neither the tick row nor step 10 may still say 60 min' ;;
esac
contains 'the --workers example uses absolute paths' "$tick3287" '--workers "<state dir>/<leg1>.md <state dir>/<leg2>.md"'
contains 'the row says why bare worker doc names fail' "$tick3287" 'resolves against the handover ROOT'
mkdir -p "$W/handover/bucket3287"
l3287=''"$KP"'-3287-N287-bucketed-2026-09-20-RESUME.md'
printf '%s\n' '# worker' '- LIVE — working' > "$W/handover/bucket3287/$l3287"
contains 'an absolute --workers path to a bucketed worker doc resolves, not NOTFOUND' "$(bash "$SUT" --workers "$W/handover/bucket3287/$l3287")" 'workers=N287:FREE'
contains 'a bare --workers name of a bucketed worker doc reads NOTFOUND' "$(bash "$SUT" --workers "$l3287" 2>/dev/null)" 'workers=N287:NOTFOUND'
next3287="$(grep -F '/chief next --arm' "$tpl3287")"
contains "the /chief next line quotes --model" "$next3287" "--model '{{MODEL}}'"
case "$next3287" in
    *'--model {{MODEL}}'*) fail 'the /chief next line must not carry an unquoted --model {{MODEL}}' ;;
    *) pass 'the /chief next line must not carry an unquoted --model {{MODEL}}' ;;
esac

w3293="${KP}-3300-N300-wrapped-2026-09-20-RESUME"
a3293="${KP}-3301-N301-alpha-2026-09-20-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' '- 12:30 WRAPPED — released' > "$W/handover/$w3293.md"
printf '%s\n' '# worker' '- 12:00 LIVE — working' > "$W/handover/$a3293.md"
mkcmdline 130 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3301-N301-alpha work
mkcmdline 131 claude --model claude-opus-5 --autocompact 200000 -n $KP-3302-N302-beta work
mkcmdline 132 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-3303-N303-gamma work
mkcmdline 133 claude --model claude-opus-5 -n HIMMEL-nextleg-2026-09-20R-chief work
mk_pgrep_x "$W/bin-3293" 130 131 132 133
t3293() { PATH="$W/bin-3293:$PATH" bash "$SUT" --workers "$1"; }
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N301:J-N301-0a1b2c:tok-301:130`, `N302:J-N302-3d4e5f:tok-302:131`, `N303:J-N303-6a7b8c:tok-303:132`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
o3293="$(t3293 "$W/handover/$w3293.md $W/handover/$a3293.md")"
contains 'a worker dispatched after the arm is not livestate=DRIFT' "$o3293" 'livestate=ok '
case "$o3293" in
    *DRIFT*) fail "a stale arm must not read as worker DRIFT (${KP}-3293) ($o3293)" ;;
    *) pass 'a stale arm must not read as worker DRIFT' ;;
esac
contains 'the disagreement is reported as an input problem, both directions' "$o3293" 'workerset=STALE:unarmed=N302+N303;unlisted=N300'
contains 'live workers outside the arm are surfaced in procs=, not dropped' "$o3293" 'procs=1,unwatched=N302+N303 '
contains 'a wrapped worker reads WRAPPED, distinct from a lost lock' "$o3293" 'workers=N300:WRAPPED,N301:FRESH '
p3293="$(printf '%s\n' "$o3293" | sed -E 's/.* procs=([^ ]*) .*/\1/')"
case "$p3293" in
    *N301*|*N300*|*nextleg*|*chief*) fail "the armed worker and the chief must not read unwatched (${KP}-3293) ($p3293)" ;;
    *) pass 'the armed worker and the chief session are not unwatched' ;;
esac
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N300:J-N300-aaaaaa:tok-300:1`, `N302:J-N302-3d4e5f:tok-302:131`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
d3293="$(t3293 "$W/handover/$w3293.md $W/handover/$a3293.md")"
contains 'an armed wrapped worker Live state still names is DRIFT' "$d3293" 'livestate=DRIFT:N300,N301 '
contains 'a Live-state worker outside the arm is unarmed, not drift, beside real drift' "$d3293" 'workerset=STALE:unarmed=N302'
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N301:J-N301-0a1b2c:tok-301:130`, `N302:J-N302-3d4e5f:tok-302:131`, `N303:J-N303-6a7b8c:tok-303:132`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
n3293="$(PATH="$W/bin-3293:$PATH" bash "$SUT" --workers '')"
contains 'no --workers: every Live-state worker is unarmed, none is DRIFT' "$n3293" 'livestate=ok '
contains 'no --workers: legset names all three as unarmed' "$n3293" 'workerset=STALE:unarmed=N301+N302+N303'
contains 'no --workers: procs=unknown still surfaces the live workers' "$n3293" 'procs=unknown,unwatched=N301+N302+N303 '
# shellcheck disable=SC2016  # backtick worker spans, literal fixture text
printf '%s\n' '# chief' '' '## Live state' '' \
    'workers: `N301:J-N301-0a1b2c:tok-301:130`' 'queue: none' 'last GO: none' 'acked: none' \
    > "$W/handover/chief.md"
contains 'an arm that agrees with Live state reads workerset=ok' "$(t3293 "$W/handover/$a3293.md")" 'workerset=ok'
contains 'an agreeing arm still surfaces the live workers outside it' "$(t3293 "$W/handover/$a3293.md")" 'procs=1,unwatched=N302+N303 '
printf '%s\n' '# chief' '' 'no Live state section in this doc at all' > "$W/handover/chief.md"
contains 'a chief doc with no Live state section reads workerset=unknown' "$(t3293 "$W/handover/$a3293.md")" 'workerset=unknown'

r8424="${KP}-8304-N4304b-resumed-2026-10-31-RESUME"
printf '%s\n' '# worker' '- 12:00 LIVE — working' > "$W/handover/$r8424.md"
printf '%s\n' '# chief' '' 'no Live state section in this doc at all' > "$W/handover/chief.md"
mkcmdline 140 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-8304-N4304-resumed-2026-10-31-RESUME work
mk_pgrep_x "$W/bin-8424" 140
o8424="$(PATH="$W/bin-8424:$PATH" bash "$SUT" --workers "$W/handover/$r8424.md")"
contains '8424: a live <orig label>-RESUME session counts as the worker process (procs=1)' "$o8424" ' procs=1 '
contains '8424: the resumed worker reads FRESH' "$o8424" 'workers=N4304b:FRESH '
rm -rf "$W/proc/140"
mkcmdline 141 claude --model claude-sonnet-5 --autocompact 200000 -n "$r8424" work
mk_pgrep_x "$W/bin-8424" 141
o8424="$(PATH="$W/bin-8424:$PATH" bash "$SUT" --workers "$W/handover/$r8424.md")"
contains '8424: a live full-doc-stem session counts as the worker process (procs=1)' "$o8424" ' procs=1 '
rm -rf "$W/proc/141"
mkcmdline 142 claude --model claude-sonnet-5 --autocompact 200000 -n $KP-8304-N4399-other-2026-10-31-RESUME work
mk_pgrep_x "$W/bin-8424" 142
o8424="$(PATH="$W/bin-8424:$PATH" bash "$SUT" --workers "$W/handover/$r8424.md")"
contains '8424: an unrelated -RESUME session stays unwatched' "$o8424" 'unwatched=N4399'
rm -rf "$W/proc/142"

mkcmdline 134 claude --model claude-opus-5 -n other-chief work
mk_pgrep_x "$W/bin-7811" 130 131 132 133 134
printf 'HOME=/x\0HIMMEL_CONSOLE_NAME=other-chief\0' > "$W/proc/131/environ"
printf 'HOME=/x\0HIMMEL_CONSOLE_NAME=chief\0' > "$W/proc/132/environ"
o7811="$(PATH="$W/bin-7811:$PATH" bash "$SUT" --doc "$W/handover/chief.md" --workers "$W/handover/$a3293.md")"
contains "(7811) another live chief's worker is not unwatched, this chief's is" "$o7811" 'procs=1,unwatched=N303 '
mkcmdline 135 claude --model claude-opus-5 -n chief work
mk_pgrep_x "$W/bin-7811b" 130 131 132 133 134 135
o7811="$(PATH="$W/bin-7811b:$PATH" bash "$SUT" --doc "$W/handover/chief.md" --workers "$W/handover/$a3293.md")"
contains "(7811) this chief's own worker stays unwatched while this chief is a live session" "$o7811" 'unwatched=N303 '
rm -f "$W/proc/135/cmdline"
printf 'HOME=/x\0HIMMEL_CONSOLE_NAME=gone-chief\0' > "$W/proc/131/environ"
o7811="$(PATH="$W/bin-7811:$PATH" bash "$SUT" --doc "$W/handover/chief.md" --workers "$W/handover/$a3293.md")"
contains '(7811) a worker whose named chief is gone stays unwatched (inherited)' "$o7811" 'procs=1,unwatched=N302+N303 '
rm -f "$W/proc/131/environ" "$W/proc/132/environ" "$W/proc/134/cmdline"
o7811="$(PATH="$W/bin-3293:$PATH" bash "$SUT" --doc "$W/handover/chief.md" --workers "$W/handover/$a3293.md")"
contains '(7811) a worker with no readable owner stays unwatched (fail open)' "$o7811" 'procs=1,unwatched=N302+N303 '

mkdir -p "$W/other-root"
printf 'HOME=/x\0HANDOVER_DIR=%s\0' "$W/other-root" > "$W/proc/131/environ"
printf 'HOME=/x\0HANDOVER_DIR=%s/\0' "$W/handover" > "$W/proc/132/environ"
o11717="$(PATH="$W/bin-3293:$PATH" bash "$SUT" --workers "$W/handover/$a3293.md")"
contains '(11717) a session under another handover root (a suite stub) is not unwatched' "$o11717" 'procs=1,unwatched=N303 '
contains '(11717) a real unregistered worker under this root still raises unwatched' "$o11717" 'unwatched=N303 '
rm -f "$W/proc/131/environ" "$W/proc/132/environ"
o11717="$(PATH="$W/bin-3293:$PATH" bash "$SUT" --workers "$W/handover/$a3293.md")"
contains '(11717) a worker with no readable HANDOVER_DIR stays unwatched (fail open)' "$o11717" 'procs=1,unwatched=N302+N303 '

d3305="$W/handover/$KP-3305-N305-resolved-2026-09-20-RESUME.md"
tail3305() {
    printf '%s\n' '# worker' '- 19:40 LIVE — working' "$@" > "$d3305"
    bash "$SUT" --workers "$d3305" 2>/dev/null | sed -E 's/.* tails=([^ ]*) .*/\1/'
}
open3305='- 19:51 FINDING premises refuted (the chief has not answered yet)'
res3305='- 19:52 RESOLVED — FINDING accepted by the chief, back to work'
contains 'an open FINDING still reads FINDING' "$(tail3305 "$open3305")" 'N305:FINDING'
contains 'a resolved FINDING reads RESOLVED, not FINDING' "$(tail3305 "$open3305" "$res3305")" 'N305:RESOLVED'
contains 'a LIVE bullet after the resolution reads LIVE' "$(tail3305 "$open3305" "$res3305" '- 20:05 LIVE — PR open, CI running')" 'N305:LIVE'
contains 'a second FINDING after a resolved one reads FINDING' "$(tail3305 "$open3305" "$res3305" '- 20:20 FINDING the base moved under the diff')" 'N305:FINDING'
contains 'RESOLVED before FINDING and LIVE reads RESOLVED' "$(tail3305 '- 20:10 RESOLVED FINDING, back to LIVE')" 'N305:RESOLVED'
contains 'LIVE before FINDING and RESOLVED reads LIVE, the leading marker' "$(tail3305 '- 20:10 LIVE again, FINDING RESOLVED')" 'N305:LIVE'
contains 'READY first reads READY though the text names BLOCKED' "$(tail3305 '- 20:30 READY 999 abc GREEN (was BLOCKED)')" 'N305:READY'
contains 'BLOCKED first reads BLOCKED though the text names READY' "$(tail3305 '- 20:30 BLOCKED cleared, now READY 999 abc GREEN')" 'N305:BLOCKED'
contains 'WRAPPED first reads WRAPPED though the text names READY' "$(tail3305 '- 21:00 WRAPPED — merged after READY and GO')" 'N305:WRAPPED'
contains 'UNRESOLVED is not the RESOLVED marker' "$(tail3305 '- 20:00 LIVE — 2 UNRESOLVED threads')" 'N305:LIVE'
contains 'a coined SHIPPED bullet is invisible to the tick' "$(tail3305 "$open3305" '- 20:05 SHIPPED to PR 999')" 'N305:FINDING'
contains 'a LIVE bullet is how a worker between GREEN and READY reports' "$(tail3305 "$open3305" '- 20:05 LIVE — SHIPPED to PR 999, watching CI')" 'N305:LIVE'
repo3305="$(cd "$HERE/../../.." && pwd)"
for pref3305 in worker-preface.md worker-preface-claudex.md; do
    # shellcheck disable=SC2016  # backtick-quoted marker, literal doc text
    contains "$pref3305 tells a worker to report RESOLVED" "$(cat "$repo3305/docs/handover/$pref3305")" '`RESOLVED`'
done
# shellcheck disable=SC2016  # backtick-quoted markers, literal doc text
contains 'worker-preface.md says SHIPPED and MERGED are not markers' "$(cat "$repo3305/docs/handover/worker-preface.md")" '`SHIPPED` and `MERGED` are deliberately not in the'

d3393="$W/handover/${KP}-3393-N393-leading-token-2026-09-21-RESUME.md"
tail3393() {
    printf '%s\n' '# worker' '- 23:00 LIVE — working' "$@" > "$d3393"
    bash "$SUT" --workers "$d3393" 2>/dev/null | sed -E 's/.* tails=([^ ]*) .*/\1/'
}
contains 'a LIVE bullet saying "not a FINDING" reads LIVE' "$(tail3393 '- 23:47 LIVE — PR 1 open. Judgment call, not a FINDING: the ticket says so')" 'N393:LIVE'
contains 'a LIVE bullet that mentions READY reads LIVE' "$(tail3393 '- 23:47 LIVE — send READY at green')" 'N393:LIVE'
contains 'a LIVE bullet that mentions BLOCKED and WRAPPED reads LIVE' "$(tail3393 '- 23:47 LIVE — was BLOCKED, then WRAPPED nothing')" 'N393:LIVE'
contains 'a leading PARKED-BANK reads PARKED-BANK, not the earlier LIVE' "$(tail3393 '- 23:47 PARKED-BANK — committed, waiting for RESUME')" 'N393:PARKED-BANK'
contains 'a leading PARKED-USAGE reads PARKED-USAGE, not the earlier LIVE' "$(tail3393 '- 23:47 PARKED-USAGE — committed, waiting for RESUME')" 'N393:PARKED-USAGE'
contains 'a leading FINDING still reads FINDING' "$(tail3393 '- 23:47 FINDING — needs a ruling')" 'N393:FINDING'
contains 'a FINDING retired by a leading RESOLVED reads RESOLVED' "$(tail3393 '- 23:47 FINDING — needs a ruling' '- 23:50 RESOLVED — ruled, back to work')" 'N393:RESOLVED'
contains 'a leading RESOLVED that names FINDING and LIVE reads RESOLVED' "$(tail3393 '- 23:50 RESOLVED — FINDING accepted, back to LIVE')" 'N393:RESOLVED'
contains 'a bullet without a time still reads its leading marker' "$(tail3393 '- FINDING — no time stamp')" 'N393:FINDING'
contains 'a bold leading marker reads as that marker' "$(tail3393 '- **WRAPPED.** merged, lock released')" 'N393:WRAPPED'
contains 'a bullet leading with prose is invisible to the tick' "$(tail3393 '- 23:47 FINDING — needs a ruling' '- 23:48 Sent the FINDING to the chief, will report READY once it rules')" 'N393:FINDING'
contains 'a marker glued to a longer word is not a marker' "$(tail3393 '- 23:47 FINDINGS pending, no marker here')" 'N393:LIVE'

sha6154=0123456789abcdef0123456789abcdef01234567
contains 'a LIVE bullet "holding at READY" reads READY' "$(tail3393 '- 23:47 LIVE — holding at READY for GO')" 'N393:READY'
contains 'a LIVE bullet naming READY <pr> <full head> reads READY' "$(tail3393 "- 23:47 LIVE — sent READY 3002 $sha6154 GREEN, waiting")" 'N393:READY'
contains 'a plain LIVE fix-pushed bullet stays LIVE' "$(tail3393 '- 23:47 LIVE — fix pushed')" 'N393:LIVE'
contains 'a WRAPPED bullet naming READY <pr> <head> stays WRAPPED' "$(tail3393 "- 23:47 WRAPPED — merged after READY 3002 $sha6154")" 'N393:WRAPPED'
contains 'a LIVE bullet "no longer holding at READY" stays LIVE' "$(tail3393 '- 23:47 LIVE — no longer holding at READY; fixing review findings')" 'N393:LIVE'
contains 'a LIVE bullet "not currently holding at READY" stays LIVE' "$(tail3393 '- 23:47 LIVE — not currently holding at READY; fixing findings')" 'N393:LIVE'
contains 'a LIVE bullet "no longer READY <pr> <head>" stays LIVE' "$(tail3393 "- 23:47 LIVE — no longer READY 3002 $sha6154; fixing findings")" 'N393:LIVE'
contains 'a LIVE bullet "nothing blocking, holding at READY" reads READY' "$(tail3393 '- 23:47 LIVE — nothing blocking, holding at READY for GO')" 'N393:READY'
contains 'a LIVE bullet "cannot send READY <pr> <head> yet" stays LIVE' "$(tail3393 "- 23:47 LIVE — cannot send READY 3002 $sha6154 yet: CI red")" 'N393:LIVE'
contains 'a LIVE bullet "Holding at READY" (capitalised) reads READY' "$(tail3393 '- 23:47 LIVE — Holding at READY for GO')" 'N393:READY'
contains 'a LIVE bullet "never READY <pr> <head>" stays LIVE' "$(tail3393 "- 23:47 LIVE — never READY 3002 $sha6154 on this head")" 'N393:LIVE'
contains 'a LIVE bullet "without READY" stays LIVE' "$(tail3393 '- 23:47 LIVE — without holding at READY, fixing')" 'N393:LIVE'
contains 'a LIVE bullet "isn'"'"'t holding at READY" stays LIVE' "$(tail3393 "- 23:47 LIVE — isn't holding at READY, fixing")" 'N393:LIVE'
contains 'a newer prose-leading bullet naming holding at READY does not promote the earlier LIVE' "$(tail3393 '- 23:48 Still holding at READY, waiting on the chief')" 'N393:LIVE'
contains 'READY held then a newer plain LIVE bullet reads LIVE' "$(tail3393 '- 23:47 LIVE — holding at READY for GO' '- 23:50 LIVE — fixing a review finding')" 'N393:LIVE'

cat > "$W/redmain-probe" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 'red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes' 'red-main run 900 #101 scripts/test-c.sh suite in its impacted list: no'
STUB
out="$(TICK_REDMAIN_PROBE="$W/redmain-probe" bash "$SUT")"
contains 'a red main run prints its yes postmortem line as an ACTION row' "$out" 'ACTION red-main-postmortem red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'
contains 'a red main run prints its no postmortem line as an ACTION row' "$out" 'ACTION red-main-postmortem red-main run 900 #101 scripts/test-c.sh suite in its impacted list: no'
out="$(TICK_REDMAIN_PROBE="$W/redmain-probe" bash "$SUT" --verbose)"
contains 'verbose shows the postmortem lines' "$out" 'red-main postmortem: red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'
out="$(TICK_REDMAIN_PROBE="$W/no-redmain-probe" bash "$SUT")"
if grep -Fq 'red-main' <<< "$out"; then fail 'a missing probe printed a postmortem row'; else pass 'a missing probe prints no postmortem row'; fi
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/redmain-bad"
out="$(TICK_REDMAIN_PROBE="$W/redmain-bad" bash "$SUT")"
if grep -Fq 'red-main' <<< "$out"; then fail 'a failing probe printed a postmortem row'; else pass 'a failing probe prints no postmortem row'; fi
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes"\nexit 124\n' > "$W/redmain-late"
out="$(TICK_REDMAIN_PROBE="$W/redmain-late" bash "$SUT")"
contains 'a probe killed after it printed keeps its lines' "$out" 'ACTION red-main-postmortem red-main run 900 #102 scripts/test-b.sh suite in its impacted list: yes'

hh="$W/hh10944"; hh_kit="$hh/scripts/handover/chief-kit"
mkdir -p "$hh_kit" "$hh/mirror/HIMMEL"
for hh_f in "$HERE"/*; do ln -s "$hh_f" "$hh_kit/${hh_f##*/}"; done
for hh_f in "$HERE"/../*; do [ "${hh_f##*/}" = chief-kit ] || ln -s "$hh_f" "$hh/scripts/handover/${hh_f##*/}"; done
for hh_f in "$HERE"/../../*; do [ "${hh_f##*/}" = handover ] || ln -s "$hh_f" "$hh/scripts/${hh_f##*/}"; done
rm -f "$hh_kit/next-dispatchable.sh"
# shellcheck disable=SC2016  # the stub expands its own variable
printf '#!/usr/bin/env bash\ncat "$HH_ND_ROWS"\n' > "$hh_kit/next-dispatchable.sh"
cp -r "$W/repo" "$hh/repo"
hh_doc="$W/handover/hh-chief.md"
unset TICK_HELD_OLD_DAYS
printf '%s\n' '# HH — CHIEF' '' '## Results' > "$hh_doc"
hh_same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$3' got '$2')"; fi; }
hh_issue() {
    printf '%s\n' '---' "key: \"$1\"" 'type: "Bug"' 'status: "To Do"' 'statusCategory: "To Do"' "priority: \"$2\"" "labels: [$3]" "fixVersions: [$4]" "created: \"$(date -u -d "-$5 days" +%Y-%m-%dT%H:%M:%S.000+0000)\"" '---' '' "# $1: t" '' '## Description' '' 'x' > "$hh/mirror/HIMMEL/$1.md"
}
hh_scope() { printf 'NEEDS-CHIEF-NOTE %s: merged PR #7 has no Remaining: line and no deferred line under ## Ticket coverage, needs a chief note before it is dispatched\n' "$1"; }
hh_tick() {
    local state="$hh/state-$1" rows="$2"
    shift 2
    env NEXT_DISPATCH_MIRROR="$hh/mirror/HIMMEL" TICK_STATE_DIR="$state" HH_ND_ROWS="$rows" REPO="$hh/repo" TICK_POOL_WAIT=60 TOKEN='' \
        bash "$hh_kit/tick.sh" "$@" --doc "$hh_doc" 2>/dev/null
    for hh_lock in "$state"/tick-pool-*.lock; do
        [ ! -e "$hh_lock" ] || flock -w 60 "$hh_lock" true
    done
}
hh_one() {
    hh_scope "$2" > "$hh/$1.rows"
    hh_tick "$1" "$hh/$1.rows"
}
hh_issue $KP-1 High '' '' 2
out="$(hh_one t1 "$KP-1")"
contains '(10944 T1) a held High merged-no-remainder key is on the tick line' "$out" ' held-hi='"$KP"'-1'
contains '(10944 T1) and has its section line' "$out" '# held-hi '"$KP"'-1 merged-no-remainder prio=High age=2d ver=-'
hh_issue $KP-2 Medium '' '' 10
out="$(hh_one t2 "$KP-2")"
not_contains '(10944 T2) a Medium versionless key 10 days old prints no held-hi' "$out" 'held-hi'
contains '(10944 T2) control: the snapshot was read' "$out" ' pool='
hh_issue $KP-3 Medium '' '"v1"' 40
out="$(hh_one t3 "$KP-3")"
contains '(10944 T3) a Medium key with a fixVersion 40 days old is held' "$out" '# held-hi '"$KP"'-3 merged-no-remainder prio=Medium age=40d ver=v1'
out="$(TICK_HELD_OLD_DAYS=60 hh_one t3b "$KP-3")"
not_contains '(10944 T3) TICK_HELD_OLD_DAYS raises the age bound' "$out" 'held-hi'
hh_issue $KP-4 Low '"operator-directed"' '' 1
out="$(hh_one t4 "$KP-4")"
contains '(10944 T4) an operator-directed versionless key is held' "$out" ' held-hi='"$KP"'-4'
out="$(hh_one t5 "$KP-5")"
contains '(10944 T5) a key whose mirror file is missing is held with prio=?' "$out" '# held-hi '"$KP"'-5 merged-no-remainder prio=? age=?d ver=-'
hh_one t6 $KP-1 > /dev/null
touch -d '2 hours ago' "$hh"/state-t6/tick-pool-*.rows
out="$(TICK_POOL_MIN_SECS=999999 hh_tick t6 "$hh/t6.rows")"
contains '(10944 T6) a stale snapshot prints held-hi=?' "$out" ' held-hi=?'
not_contains '(10944 T6) and no section line' "$out" '# held-hi '
printf '# quota-pause QUOTA-PAUSE x\n' > "$hh/t7.rows"
out="$(hh_tick t7 "$hh/t7.rows")"
contains '(10944 T7) a quota-paused snapshot prints held-hi=?' "$out" ' held-hi=?'
printf '# gh-stall GH-STALL x\n' > "$hh/t7b.rows"
out="$(hh_tick t7b "$hh/t7b.rows")"
contains '(10944 T7) a stalled snapshot prints held-hi=?' "$out" ' held-hi=?'
printf 'NEEDS-CHIEF-NOTE '"$KP"'-1: merged PR #7 has no Remaining: line and no deferred line under ## Ticket coverage, needs a chief note before it is dispatched\n' > "$hh/t9.rows"
out="$(hh_tick t9 "$hh/t9.rows")"
contains '(10944 T9) a merged PR with no remainder is class merged-no-remainder' "$out" '# held-hi '"$KP"'-1 merged-no-remainder prio=High'
hh_issue $KP-6 Highest '' '' 1
hh_issue $KP-7 High '' '' 9
{ hh_scope $KP-1; hh_scope $KP-7; hh_scope $KP-6; } > "$hh/sort.rows"
out="$(hh_tick sort "$hh/sort.rows")"
contains '(10944) the set is sorted by priority, then oldest first' "$out" ' held-hi='"$KP"'-6,'"$KP"'-7,'"$KP"'-1'
hh_prio="$(python3 -I -c 'import ast,re,sys; print("\n".join("%s %d" % kv for kv in ast.literal_eval(re.search(r"^PRIO = (\{.*\})$", open(sys.argv[1]).read(), re.M)[1]).items()))' "$HERE/next-dispatchable.sh")"
: > "$hh/t10.rows"; hh_n=100; hh_want=()
while read -r hh_name hh_rank; do
    hh_n=$((hh_n + 1))
    hh_issue "HIMMEL-$hh_n" "$hh_name" '' '' 3
    hh_scope "HIMMEL-$hh_n" >> "$hh/t10.rows"
    [ "$hh_rank" -gt 1 ] || hh_want+=("HIMMEL-$hh_n")
done <<< "$hh_prio"
out="$(hh_tick t10 "$hh/t10.rows")"
hh_got="$(printf '%s\n' "$out" | tr ' ' '\n' | sed -n 's/^held-hi=//p' | tr ',' '\n' | LC_ALL=C sort | tr '\n' ' ')"
hh_same "(10944 T10) the tick's priority set is the dispatcher's rank 1 or better" "$hh_got" "$(printf '%s\n' "${hh_want[@]}" | LC_ALL=C sort | tr '\n' ' ')"
mkdir -p "$hh/t8-mirror/HIMMEL" "$hh/t8-workers"
cp "$hh/mirror/HIMMEL/${KP}-1.md" "$hh/t8-mirror/HIMMEL/"
printf '\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' >> "$hh/t8-mirror/HIMMEL/${KP}-1.md"
printf '#!/usr/bin/env bash\nexit 0\n' > "$hh/gh-empty"; chmod +x "$hh/gh-empty"
mkdir -p "$hh/t8-git" "$hh/t8-jira"
git -C "$hh/t8-git" init -q -b main
GIT_CONFIG_GLOBAL=/dev/null git -C "$hh/t8-git" -c user.name=t -c user.email=t@e.x commit -q --allow-empty -m init
cat > "$hh/t8-jira/index.js" <<'STUB'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
STUB
NEXT_DISPATCH_JIRA_CLI="$hh/t8-jira/index.js" NEXT_DISPATCH_GIT_DIR="$hh/t8-git" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_BODY_CACHE=off \
    NEXT_DISPATCH_MIRROR="$hh/t8-mirror/HIMMEL" NEXT_DISPATCH_GH_CMD="$hh/gh-empty" bash "$HERE/next-dispatchable.sh" --dispositions --top 1000 --workers-dir "$hh/t8-workers" --no-classify > "$hh/t8.rows" 2>/dev/null
contains '(10944 T8) control: the real dispatcher lists the ticket naming no file with an unknown scope' "$(cat "$hh/t8.rows")" "$KP-1"$'\t'
contains '(10944 T8) and its row ends in files=?' "$(grep -F "$KP-1"$'\t' "$hh/t8.rows")" 'files=?'
not_contains '(10944 T8) the real dispatcher raises no chief note for a ticket naming no file' "$(cat "$hh/t8.rows")" 'NEEDS-CHIEF-NOTE'
out="$(hh_tick t8 "$hh/t8.rows")"
not_contains '(10944 T8) so the tick holds no key and has no no-scope class' "$out" 'held-hi'
printf 'NEEDS-CHIEF-NOTE '"$KP"'-1: no readable scope: its description names no file, needs a chief note before it is dispatched\n' > "$hh/t8-old.rows"
out="$(hh_tick t8old "$hh/t8-old.rows")"
not_contains '(11834 P2) an old no-readable-scope line is no held-hi class' "$out" 'held-hi'
not_contains '(11834 P2) and the tick prints no no-scope word' "$out" 'no-scope'
git init -q -b main "$hh/repo"
printf '# disposition '"$KP"'-101 blocker '"$KP"'-103 (In Progress, live), '"$KP"'-102 (To Do, live)\n# disposition '"$KP"'-104 blocker '"$KP"'-102 (To Do); blocker-unknown '"$KP"'-109\n# disposition '"$KP"'-105 blocker '"$KP"'-10 (To Do)\n' > "$hh/c.rows"
GIT_CONFIG_GLOBAL=/dev/null git -C "$hh/repo" -c user.name=t -c user.email=t@e.x commit -q --allow-empty -m "$(printf 'feat: x\n\n## Ticket coverage\n- %s-102 the thing: done\n- %s-103 the other: done\n- %s-100 not ten: done\n' "$KP" "$KP" "$KP")"
hh_sha="$(git -C "$hh/repo" log -1 --format=%H | cut -c1-7)"
out="$(hh_tick c3 "$hh/c.rows")"
not_contains '(10944 C3) with no origin/main there is no close candidate' "$out" 'close-cand'
contains '(10944 C3) control: the tick ran' "$out" 'TICK '
git -C "$hh/repo" update-ref refs/remotes/origin/main HEAD
mkdir -p "$hh/shim"
printf '#!/usr/bin/env bash\ncase "$*" in *--grep=*) echo x >> "%s" ;; esac\nexec "%s" "$@"\n' "$hh/gitlog" "$(command -v git)" > "$hh/shim/git"
chmod +x "$hh/shim/git"
PATH="$hh/shim:$PATH" hh_tick c1 "$hh/c.rows" > /dev/null
hh_calls="$(grep -c . "$hh/gitlog" 2>/dev/null)"
out="$(PATH="$hh/shim:$PATH" TICK_POOL_MIN_SECS=999999 hh_tick c1 "$hh/c.rows")"
contains '(10944 C1) a done-but-open blocker is listed with its dependants, by a tick that does not rebuild' "$out" "# close-candidate ${KP}-102 blocks ${KP}-101,${KP}-104 done-in $hh_sha"
hh_same '(10944 C1) the tick line lists it; an In Progress blocker and a longer key are not' "$(printf '%s\n' "$out" | tr ' ' '\n' | grep '^close-cand=')" 'close-cand='"$KP"'-102'
hh_same '(10944 C1) exactly one candidate' "$(printf '%s\n' "$out" | grep -c '^# close-candidate ')" '1'
hh_same '(10944 C4) the rebuild ran git log and the second tick ran none' "$([ "${hh_calls:-0}" -gt 0 ] && echo ran):$(grep -c . "$hh/gitlog" 2>/dev/null)" "ran:${hh_calls:-0}"
mkdir -p "$hh/shim-order" "$hh/shim-dead"
printf '#!/usr/bin/env bash\ncase "$*" in *--grep=*) if compgen -G "%s/state-c6/tick-pool-*.rows" > /dev/null; then echo published; else echo held-back; fi >> "%s" ;; esac\nexec "%s" "$@"\n' "$hh" "$hh/order" "$(command -v git)" > "$hh/shim-order/git"
# shellcheck disable=SC2016  # the stub expands its own variable
printf '#!/usr/bin/env bash\ncase "$*" in *--grep=*) echo x >> "%s"; kill -TERM "$PPID"; exit 1 ;; esac\nexec "%s" "$@"\n' "$hh/killed" "$(command -v git)" > "$hh/shim-dead/git"
chmod +x "$hh/shim-order/git" "$hh/shim-dead/git"
PATH="$hh/shim-order:$PATH" hh_tick c6 "$hh/c.rows" > /dev/null
hh_same '(10944 C6) the snapshot rows are published before the git scan starts' "$(LC_ALL=C sort -u "$hh/order" 2>/dev/null)" 'published'
mkdir -p "$hh/shim-old"
printf '#!/usr/bin/env bash\ncase "$*" in *--grep=*) if compgen -G "%s/state-c1/tick-pool-*.closecand" > /dev/null; then echo old-cache; else echo no-cache; fi >> "%s" ;; esac\nexec "%s" "$@"\n' "$hh" "$hh/during" "$(command -v git)" > "$hh/shim-old/git"
chmod +x "$hh/shim-old/git"
PATH="$hh/shim-old:$PATH" TICK_POOL_MIN_SECS=0 TICK_POOL_MAX_SKIP_SECS=0 hh_tick c1 "$hh/c.rows" > /dev/null
hh_same '(10944 C8) no older cache is readable beside new rows while the scan runs' "$(LC_ALL=C sort -u "$hh/during" 2>/dev/null)" 'no-cache'
PATH="$hh/shim-dead:$PATH" TICK_POOL_MIN_SECS=0 TICK_POOL_MAX_SKIP_SECS=0 hh_tick c1 "$hh/c.rows" > /dev/null
out="$(TICK_POOL_MIN_SECS=999999 hh_tick c1 "$hh/c.rows")"
not_contains '(10944 C7) a scan that dies leaves no older candidate beside the new rows' "$out" 'close-cand'
contains '(10944 C7) control: the rows were still published' "$out" ' pool=3/'
hh_same '(10944 C7) control: the killed scan really ran' "$([ -s "$hh/killed" ] && echo ran)" 'ran'
: > "$hh/p250.rows"
for hh_n in $(seq 1 200); do printf 'LOCAL\t%s-%s\tMedium\tv1\trow\tfiles=r%s.sh\n' "$KP" "$((8000 + hh_n))" "$hh_n" >> "$hh/p250.rows"; done
for hh_n in $(seq 201 250); do printf 'LOCAL\t%s-%s\tMedium\tv1\trow\tfiles=?\n' "$KP" "$((8000 + hh_n))" >> "$hh/p250.rows"; done
out="$(TICK_STATE_DIR="$hh/state-p250" bash "$hh_kit/tick.sh" --pool-dispositions < "$hh/p250.rows" 2>/dev/null)"
hh_same '(11834 P2) a snapshot of 250 listed rows, 50 with an unknown scope, is 250 dispatchable keys' "$(printf '%s\n' "$out" | grep -c '^# pool-dispatchable ')" '250'
not_contains '(11834 P2) and none of it is a no-scope key' "$out" 'no-scope'
not_contains '(11834 P2) and none of it is a held-hi key' "$out" 'held-hi'
GIT_CONFIG_GLOBAL=/dev/null git -C "$hh/repo" -c user.name=t -c user.email=t@e.x commit -q --allow-empty -m "$(printf 'feat: y\n\n## Ticket coverage\n- APP2-10 the thing: done\n')"
git -C "$hh/repo" update-ref refs/remotes/origin/main HEAD
printf '# disposition APP2-11 blocker APP2-10 (To Do)\n' > "$hh/c9.rows"
hh_tick c9 "$hh/c9.rows" > /dev/null
out="$(TICK_POOL_MIN_SECS=999999 hh_tick c9 "$hh/c9.rows")"
contains '(10944 C9) a blocker of a project key holding a digit is listed with its dependant' "$out" '# close-candidate APP2-10 blocks APP2-11 done-in '
GIT_CONFIG_GLOBAL=/dev/null git -C "$hh/repo" -c user.name=t -c user.email=t@e.x commit -q --allow-empty -m "$(printf 'feat: z\n\n## Ticket coverage\n- MY_APP-102 the thing: done\n- MY_APP-902 the other: done\n- APP2-902 the third: done\n- APP-902 a different project: done\n')"
git -C "$hh/repo" update-ref refs/remotes/origin/main HEAD
printf '# disposition MY_APP-104 blocker MY_APP-102 (To Do)\n# disposition %s-110 blocker MY_APP-902 (To Do)\n# disposition APP2-12 blocker APP2-902 (To Do)\n' "$KP" > "$hh/c10.rows"
hh_tick c10 "$hh/c10.rows" > /dev/null
out="$(TICK_POOL_MIN_SECS=999999 hh_tick c10 "$hh/c10.rows")"
contains '(10306) an underscore blocker is listed with its underscore dependant' "$out" '# close-candidate MY_APP-102 blocks MY_APP-104 done-in '
contains '(10306) an underscore blocker of another project records its whole key' "$out" "# close-candidate MY_APP-902 blocks $KP-110 done-in "
contains '(10306) a digit blocker is listed beside them' "$out" '# close-candidate APP2-902 blocks APP2-12 done-in '
not_contains '(10306) an underscore blocker is never cut down to its tail' "$out" '# close-candidate APP-902'

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick.sh'
    exit 0
fi
printf 'FAIL - test-tick.sh (%s failure(s))\n' "$fails"
exit 1
