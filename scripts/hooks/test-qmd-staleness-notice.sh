#!/usr/bin/env bash
# Smoke test for scripts/hooks/qmd-staleness-notice.sh.
#
# The hook is a pure ROUTER: it runs scripts/luna/qmd-staleness.sh and decides,
# per exit code, whether the session hears anything. That decision is the whole
# behaviour, and it is the part that failed review — rc 2 was silent for BOTH
# "no qmd here" and "qmd is broken", so a corrupt index warned nobody. So every
# case here drives a FAKE guard that exits with a chosen code, which makes the
# routing table directly assertable without a real qmd, a real index, or a real
# 15s timeout.
#
# The hook resolves the guard as ../luna/qmd-staleness.sh relative to its OWN
# location, so each case copies the hook into a sandbox with a fake guard at
# that relative path. The real guard is never invoked.
#
# Exit codes: 0 all pass; 1 at least one fail.
set -uo pipefail

unset WORKER_SESSION_LANE WORKER_SESSION_CONTEXT WORKER_SESSION_REPO WORKER_SESSION_EFFORT HEADED_ARM_LAUNCHER HEADED_ARM_LAUNCHER_ENV HEADED_ARM_RECORDER IMPL_GUARD_OK INLINE_IMPL_OK HIMMEL_CONSOLE_LEG HIMMEL_LEAN_WORKER_SESSION WORKER_SESSION_PROFILE WORKER_SESSION_PROFILE_SETTINGS WORKER_SESSION_PROFILE_PREFACE WORKER_SESSION_PROFILE_MCP_CONFIG 2>/dev/null || true

HOOK="$(cd "$(dirname "$0")" && pwd)/qmd-staleness-notice.sh"

FAILED=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; FAILED=$((FAILED + 1)); }

has() {
    case "$2" in
        *"$3"*) pass "$1" ;;
        *) fail "$1 (missing '$3')" ;;
    esac
}
hasnt() {
    case "$2" in
        *"$3"*) fail "$1 (unexpected '$3')" ;;
        *) pass "$1" ;;
    esac
}
empty() {
    if [ -z "$2" ]; then pass "$1"; else fail "$1 (got output: $2)"; fi
}
is0() {
    if [ "$2" -eq 0 ]; then pass "$1"; else fail "$1 (rc=$2)"; fi
}

SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/qmd-staleness-notice.XXXXXX")
# shellcheck disable=SC2329,SC2317
cleanup() { rm -rf "$SANDBOX" 2>/dev/null || true; }
trap cleanup EXIT

mkdir -p "$SANDBOX/hooks" "$SANDBOX/luna"
cp "$HOOK" "$SANDBOX/hooks/qmd-staleness-notice.sh"
GUARD="$SANDBOX/luna/qmd-staleness.sh"

cat >"$GUARD" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$FAKE_ARGV_FILE"
[ -n "${FAKE_SAY:-}" ] && printf '%s\n' "$FAKE_SAY" >&2
if [ -n "${FAKE_HANG:-}" ]; then
    # Hang in a CHILD and publish its pid, standing in for the `qmd status`
    # subprocess that actually wedges on a locked index. Killing the guard
    # wrapper alone leaves this one holding the index — which is the whole
    # point of the descendant-cleanup case below.
    sleep "$FAKE_HANG" &
    [ -n "${FAKE_CHILD_PID_FILE:-}" ] && printf '%s\n' "$!" > "$FAKE_CHILD_PID_FILE"
    # A NATIVE Windows grandchild, published by WINPID. `sleep` above is an
    # MSYS program, and MSYS process groups are a construct of msys-2.0.dll —
    # so killing an MSYS descendant proves nothing about a native one, and the
    # real subject IS native: qmd here is a bun-compiled PE. Measured: a native
    # child spawned this way INHERITS the MSYS job pgid and dies with the group
    # signal, in both the parent-alive and the re-parented case. Pinned here so
    # that stays a property of the suite rather than of a probe transcript.
    # Absolute paths, supplied by the caller: this branch runs under a PATH
    # stripped to the fallback's own needs, and padding that stub dir to make
    # these resolve would dilute the very condition the case exists to create.
    if [ -n "${FAKE_NATIVE_WINPID_FILE:-}" ]; then
        "$FAKE_PING_BIN" -n "$FAKE_HANG" 127.0.0.1 >/dev/null 2>&1 &
        _native_pid=$!
        "$FAKE_PS_BIN" -W 2>/dev/null \
            | "$FAKE_AWK_BIN" -v p="$_native_pid" '$1==p{print $4}' \
            > "$FAKE_NATIVE_WINPID_FILE"
    fi
    wait
fi
exit "${FAKE_RC:-0}"
EOF
chmod +x "$GUARD"

ARGV_FILE="$SANDBOX/argv.txt"

run() {
    local rc="$1" say="$2"; shift 2
    env FAKE_RC="$rc" FAKE_SAY="$say" FAKE_ARGV_FILE="$ARGV_FILE" QMD_STALENESS_CACHE_TTL=0 "$@" \
        bash "$SANDBOX/hooks/qmd-staleness-notice.sh" </dev/null 2>/dev/null
}

if [ "${1:-}" = "--selftest-hermetic" ]; then
    run 3 'GUARD-BANNER-SELFTEST'
    exit $?
fi

echo "== suite hermeticity =="
leaked="$(HIMMEL_LEAN_WORKER_SESSION=1 bash "$0" --selftest-hermetic)"; leaked_rc=$?
clean="$(bash "$0" --selftest-hermetic)"; clean_rc=$?
if [ "$leaked_rc" -eq 0 ] && [ "$clean_rc" -eq 0 ] && [ "$leaked" = "$clean" ] && [ -n "$leaked" ]; then
    pass "suite is hermetic to a lean-worker caller"
else
    fail "suite is hermetic to a lean-worker caller (leaked_rc=$leaked_rc clean_rc=$clean_rc leaked='$leaked' clean='$clean')"
fi

echo "== silent paths (only these two) =="
empty "rc 0 (fresh + complete) is silent" "$(run 0 '')"
empty "rc 2 (no qmd on this station) is silent" "$(run 2 'ERR: no usable qmd found')"

echo "== but a declared policy revokes the rc 2 exemption =="
out=$(run 2 'ERR: no usable qmd found' QMD_STALENESS_REQUIRE_COLLECTIONS=himmel,luna)
has "rc 2 + a required set is NOT silent" "$out" "UNVERIFIED this session"
has "it names the policy that revoked the exemption" "$out" "QMD_STALENESS_REQUIRE_COLLECTIONS"
has "it echoes the declared set" "$out" "himmel,luna"
empty "rc 2 stays silent with only a budget set" "$(run 2 'x' QMD_STALENESS_MAX_AGE_HOURS=12)"

echo "== an unreadable report is a TRUST claim, not a verdict =="
out=$(run 6 'ERR qmd-staleness: could not read the Documents block')
has "rc 6 is labelled UNVERIFIED" "$out" "UNVERIFIED this session"
has "rc 6 relays the guard's diagnostic" "$out" "could not read the Documents block"
hasnt "rc 6 does not assert staleness" "$out" "may be STALE"

echo "== a lean worker hears no advisory at all =="
empty "HIMMEL_LEAN_WORKER_SESSION=1 silences a real staleness verdict" "$(run 3 'GUARD-BANNER-LEAN' HIMMEL_LEAN_WORKER_SESSION=1)"
has "HIMMEL_LEAN_WORKER_SESSION=0 keeps today's verdict (fail-open)" "$(run 3 'GUARD-BANNER-LEAN' HIMMEL_LEAN_WORKER_SESSION=0)" "GUARD-BANNER-LEAN"

echo "== verdicts speak up =="
hasnt "rc 9 (a shrunken collection) is a verdict, not an unknown code" "$(run 9 'GUARD-BANNER-9')" "UNVERIFIED this session"
for rc in 3 4 5 8 9; do
    out=$(run "$rc" "GUARD-BANNER-$rc")
    has "rc $rc emits a system-reminder" "$out" "<system-reminder>"
    has "rc $rc relays the guard's own text" "$out" "GUARD-BANNER-$rc"
done
out=$(run 3 'GUARD-BANNER-3')
has "a verdict frames how to READ qmd results" "$out" "evidence of absence when the index is current"
hasnt "a verdict is not labelled UNVERIFIED" "$out" "UNVERIFIED this session"

echo "== could-not-verify is a SIGNAL, not silence =="
out=$(run 7 "ERR: 'qmd status' failed (exit 1)")
has "rc 7 (qmd status failed) is NOT silent" "$out" "<system-reminder>"
has "rc 7 is labelled UNVERIFIED" "$out" "UNVERIFIED this session"
has "rc 7 names the cause" "$out" "'qmd status' failed"
has "rc 7 relays the guard's diagnostic" "$out" "exit 1"
hasnt "rc 7 does not claim the index is stale" "$out" "is STALE"
has "rc 7 still tells the reader misses are unproven" "$out" "MISSES AS UNPROVEN"

for rc in 124 137; do
    out=$(run "$rc" '')
    has "rc $rc (timed out) is NOT silent" "$out" "UNVERIFIED this session"
    has "rc $rc names the timeout" "$out" "timed out"
done

out=$(run 99 '')
has "an unrecognised rc is NOT silent" "$out" "UNVERIFIED this session"
has "an unrecognised rc names itself" "$out" "(99)"

echo "== misconfiguration is loud =="
out=$(run 1 'ERR qmd-staleness: --max-age-hours must be a non-negative integer')
has "rc 1 says MISCONFIGURED" "$out" "MISCONFIGURED"
has "rc 1 relays which setting is wrong" "$out" "--max-age-hours"
has "rc 1 names the budget env var" "$out" "QMD_STALENESS_MAX_AGE_HOURS"
has "rc 1 names the collections env var" "$out" "QMD_STALENESS_REQUIRE_COLLECTIONS"

echo "== config pass-through =="
run 0 '' >/dev/null
has "default budget is passed" "$(cat "$ARGV_FILE")" "--max-age-hours 36"
has "the guard is run quietly" "$(cat "$ARGV_FILE")" "--quiet"
hasnt "no collection set is required by default" "$(cat "$ARGV_FILE")" "--require-collections"
run 0 '' QMD_STALENESS_MAX_AGE_HOURS=12 >/dev/null
has "QMD_STALENESS_MAX_AGE_HOURS overrides the budget" "$(cat "$ARGV_FILE")" "--max-age-hours 12"
run 0 '' QMD_STALENESS_REQUIRE_COLLECTIONS=himmel,luna >/dev/null
has "QMD_STALENESS_REQUIRE_COLLECTIONS is passed through" "$(cat "$ARGV_FILE")" "--require-collections himmel,luna"
run 0 '' QMD_STALENESS_REQUIRE_COLLECTIONS= >/dev/null
hasnt "an empty required set is not forwarded" "$(cat "$ARGV_FILE")" "--require-collections"

echo '== the no-timeout fallback must still REPORT, not just survive =='
NOTIMEOUT_BIN="$SANDBOX/no-timeout-bin"
mkdir -p "$NOTIMEOUT_BIN"
stub_ok=1
for t in dirname mktemp bash sleep cat rm; do
    real=$(command -v "$t" 2>/dev/null) || { stub_ok=0; break; }
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$real" > "$NOTIMEOUT_BIN/$t"
    chmod +x "$NOTIMEOUT_BIN/$t"
done
if [ -e "$NOTIMEOUT_BIN/timeout" ]; then
    stub_ok=0
fi
if [ "$stub_ok" -ne 1 ]; then
    pass "no-timeout fallback SKIPPED (could not build a timeout-free PATH)"
else
    out=$(env FAKE_RC=3 FAKE_SAY='GUARD-BANNER-3' FAKE_ARGV_FILE="$ARGV_FILE" QMD_STALENESS_CACHE_TTL=0 \
        PATH="$NOTIMEOUT_BIN" bash "$SANDBOX/hooks/qmd-staleness-notice.sh" </dev/null 2>/dev/null)
    has "fallback still relays a verdict" "$out" "GUARD-BANNER-3"
    BSDTMP_BIN="$SANDBOX/bsd-mktemp-bin"
    mkdir -p "$BSDTMP_BIN"
    for f in "$NOTIMEOUT_BIN"/*; do cp "$f" "$BSDTMP_BIN/"; done
    real_mktemp=$(command -v mktemp)
    printf '#!/bin/sh\nif [ $# -eq 0 ]; then echo "usage: mktemp template" >&2; exit 1; fi\nexec "%s" "$@"\n' \
        "$real_mktemp" > "$BSDTMP_BIN/mktemp"
    chmod +x "$BSDTMP_BIN/mktemp"
    out=$(env FAKE_RC=3 FAKE_SAY='GUARD-BANNER-3' FAKE_ARGV_FILE="$ARGV_FILE" QMD_STALENESS_CACHE_TTL=0 \
        PATH="$BSDTMP_BIN" bash "$SANDBOX/hooks/qmd-staleness-notice.sh" </dev/null 2>/dev/null)
    has "a BSD mktemp still lets the guard run" "$out" "GUARD-BANNER-3"
    hasnt "and does not degrade to a permanent UNVERIFIED" "$out" "UNVERIFIED this session"

    CHILD_PID_FILE="$SANDBOX/child.pid"
    : > "$CHILD_PID_FILE"
    NATIVE_WINPID_FILE="$SANDBOX/native.winpid"
    : > "$NATIVE_WINPID_FILE"
    ping_bin=$(command -v ping 2>/dev/null || true)
    ps_bin=$(command -v ps 2>/dev/null || true)
    awk_bin=$(command -v awk 2>/dev/null || true)
    native_req=""
    if command -v tasklist >/dev/null 2>&1 && ps -W >/dev/null 2>&1 \
        && [ -n "$ping_bin" ] && [ -n "$ps_bin" ] && [ -n "$awk_bin" ]; then
        native_req="$NATIVE_WINPID_FILE"
    fi
    out=$(env FAKE_RC=0 FAKE_SAY='' FAKE_HANG=25 FAKE_ARGV_FILE="$ARGV_FILE" QMD_STALENESS_CACHE_TTL=0 \
        FAKE_CHILD_PID_FILE="$CHILD_PID_FILE" \
        FAKE_NATIVE_WINPID_FILE="$native_req" FAKE_PING_BIN="$ping_bin" \
        FAKE_PS_BIN="$ps_bin" FAKE_AWK_BIN="$awk_bin" \
        PATH="$NOTIMEOUT_BIN" bash "$SANDBOX/hooks/qmd-staleness-notice.sh" </dev/null 2>/dev/null)
    has "a hung guard is REPORTED, not silently killed" "$out" "UNVERIFIED this session"
    has "and reported as a timeout" "$out" "timed out"
    child_pid=$(cat "$CHILD_PID_FILE" 2>/dev/null || echo "")
    if [ -z "$child_pid" ]; then
        fail "the wedged descendant is killed too" "the fake guard never published a child pid"
    else
        sleep 1
        if kill -0 "$child_pid" 2>/dev/null; then
            kill -KILL "$child_pid" 2>/dev/null
            fail "the wedged descendant is killed too" "pid $child_pid survived the timeout"
        else
            pass "the wedged descendant is killed too"
        fi
    fi
    if [ -z "$native_req" ]; then
        pass "native-descendant case SKIPPED (no tasklist/ps -W on this station)"
    else
        native_winpid=$(cat "$NATIVE_WINPID_FILE" 2>/dev/null || echo "")
        if [ -z "$native_winpid" ]; then
            fail "the wedged NATIVE descendant is killed too" \
                "the fake guard never published a native winpid"
        else
            sleep 1
            if grep -q "$native_winpid" < <(tasklist //FI "PID eq $native_winpid" 2>/dev/null); then
                fail "the wedged NATIVE descendant is killed too" \
                    "winpid $native_winpid survived the timeout"
            else
                pass "the wedged NATIVE descendant is killed too"
            fi
        fi
    fi
fi

echo '== a Windows timeout.exe on PATH must not defeat the check =='
if [ "$stub_ok" -ne 1 ]; then
    pass "non-GNU timeout case SKIPPED (no timeout-free PATH to build on)"
else
    WINTIMEOUT_BIN="$SANDBOX/win-timeout-bin"
    mkdir -p "$WINTIMEOUT_BIN"
    for f in "$NOTIMEOUT_BIN"/*; do cp "$f" "$WINTIMEOUT_BIN/"; done
    printf '#!/bin/sh\necho "Invalid value for timeout (/T)" >&2\nexit 1\n' > "$WINTIMEOUT_BIN/timeout"
    chmod +x "$WINTIMEOUT_BIN/timeout"
    out=$(env FAKE_RC=3 FAKE_SAY='GUARD-BANNER-3' FAKE_ARGV_FILE="$ARGV_FILE" QMD_STALENESS_CACHE_TTL=0 \
        PATH="$WINTIMEOUT_BIN" bash "$SANDBOX/hooks/qmd-staleness-notice.sh" </dev/null 2>/dev/null)
    has "the guard still runs under a non-GNU timeout" "$out" "GUARD-BANNER-3"
    hasnt "and is NOT misreported as operator misconfiguration" "$out" "MISCONFIGURED"
    out=$(env FAKE_RC=0 FAKE_SAY='' FAKE_HANG=25 FAKE_ARGV_FILE="$ARGV_FILE" QMD_STALENESS_CACHE_TTL=0 \
        PATH="$WINTIMEOUT_BIN" bash "$SANDBOX/hooks/qmd-staleness-notice.sh" </dev/null 2>/dev/null)
    has "a hang is still bounded and reported" "$out" "UNVERIFIED this session"
    has "and still named as a timeout" "$out" "timed out"
fi

echo "== never blocks a session =="
for rc in 0 1 2 3 6 7 8 99 124; do
    run "$rc" 'x' >/dev/null 2>&1
    is0 "rc $rc still exits 0" "$?"
done
mkdir -p "$SANDBOX/bare/hooks"
cp "$HOOK" "$SANDBOX/bare/hooks/qmd-staleness-notice.sh"
out=$(QMD_STALENESS_CACHE_TTL=0 bash "$SANDBOX/bare/hooks/qmd-staleness-notice.sh" </dev/null 2>/dev/null)
is0 "a missing guard still exits 0" "$?"
has "a missing guard is REPORTED, not silent" "$out" "UNVERIFIED this session"
has "and named as the wiring fault it is" "$out" "staleness guard is missing"

echo "== TTL cache: the probe runs out of band =="
CACHE_STATE_DIR="$SANDBOX/cache"
CACHE_DIR="$CACHE_STATE_DIR/qmd-staleness"
CACHE="$CACHE_DIR/qmd-staleness-notice.out"
mkdir -p "$SANDBOX/lib"
cp "$(cd "$(dirname "$0")" && pwd)/../lib/detach.sh" "$SANDBOX/lib/detach.sh"

runc() {
    local rc="$1" say="$2"; shift 2
    env FAKE_RC="$rc" FAKE_SAY="$say" FAKE_ARGV_FILE="$ARGV_FILE" \
        QMD_STALENESS_CACHE_DIR="$CACHE_STATE_DIR" "$@" \
        bash "$SANDBOX/hooks/qmd-staleness-notice.sh" </dev/null 2>/dev/null
}
wait_for_cache() {
    local pattern="$1" ceiling="${2:-60}" i=0
    while [ "$i" -lt "$ceiling" ]; do
        if [ -s "$CACHE" ] && grep -q "$pattern" "$CACHE" 2>/dev/null; then return 0; fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

rm -rf "$CACHE_DIR"; mkdir -p "$CACHE_DIR"
printf 'CACHED-NOTICE\n' > "$CACHE"
chmod go-w "$CACHE" 2>/dev/null || true
: > "$ARGV_FILE"
out=$(runc 3 'GUARD-BANNER-3')
has "a fresh cache is served" "$out" "CACHED-NOTICE"
hasnt "and the guard did not speak this session" "$out" "GUARD-BANNER-3"
empty "the guard was never invoked at all" "$(cat "$ARGV_FILE" 2>/dev/null)"

rm -rf "$CACHE_DIR"; mkdir -p "$CACHE_DIR"
out=$(runc 3 'GUARD-BANNER-3')
empty "a cold cache costs one silent session" "$out"
if wait_for_cache 'GUARD-BANNER-3'; then
    has "the deferred verdict reaches the NEXT session start" "$(runc 0 '')" "GUARD-BANNER-3"
else
    fail "the deferred verdict reaches the NEXT session start" "refresh never published"
fi

printf 'OLD-NOTICE\n' > "$CACHE"
chmod go-w "$CACHE" 2>/dev/null || true
sleep 2
out=$(runc 4 'GUARD-BANNER-4' QMD_STALENESS_CACHE_TTL=1)
has "a stale cache still speaks" "$out" "OLD-NOTICE"
hasnt "without waiting for the probe" "$out" "GUARD-BANNER-4"
if wait_for_cache 'GUARD-BANNER-4'; then
    pass "and the refresh replaces it out of band"
else
    fail "and the refresh replaces it out of band" "cache still holds the old notice"
fi

rm -rf "$CACHE_DIR"; mkdir -p "$CACHE_DIR"
inline=$(runc 5 'GUARD-BANNER-5' QMD_STALENESS_CACHE_TTL=0)
runc 5 'GUARD-BANNER-5' >/dev/null 2>&1
if wait_for_cache 'GUARD-BANNER-5' && [ "$inline" = "$(runc 5 'GUARD-BANNER-5')" ]; then
    pass "the cached notice is byte-identical to the inline one"
else
    fail "the cached notice is byte-identical to the inline one" "differs from the inline probe"
fi

rm -rf "$CACHE_DIR"; mkdir -p "$CACHE_DIR"
printf 'HOSTILE-NOTICE\n' > "$SANDBOX/hostile.out"
if ln -s "$SANDBOX/hostile.out" "$CACHE" 2>/dev/null && [ -L "$CACHE" ]; then
    hasnt "a symlinked cache is not served into the session" "$(runc 0 '')" "HOSTILE-NOTICE"
else
    pass "symlinked-cache case SKIPPED (no real symlinks on this platform)"
fi

printf 'not a directory\n' > "$SANDBOX/not-a-dir"
has "an untrusted cache dir falls back to an inline probe" \
    "$(runc 3 'GUARD-BANNER-3' QMD_STALENESS_CACHE_DIR="$SANDBOX/not-a-dir")" \
    "GUARD-BANNER-3"

rm -rf "$CACHE_DIR"; mkdir -p "$CACHE_DIR"
printf 'WRITABLE-NOTICE\n' > "$CACHE"
chmod 666 "$CACHE" 2>/dev/null || true
cache_mode=$(stat -c %a "$CACHE" 2>/dev/null || stat -f %Lp "$CACHE" 2>/dev/null || echo "")
case "$cache_mode" in
    *[2367]) hasnt "a world-writable cache is not served" "$(runc 0 '')" "WRITABLE-NOTICE" ;;
    *)       pass "world-writable-cache case SKIPPED (chmod is a no-op here)" ;;
esac
CACHE_STATE_DIR="$SANDBOX/cache8"
CACHE_DIR="$CACHE_STATE_DIR/qmd-staleness"
CACHE="$CACHE_DIR/qmd-staleness-notice.out"

rm -rf "$CACHE_STATE_DIR"
env FAKE_RC=3 FAKE_SAY='GUARD-BANNER-3' FAKE_ARGV_FILE="$ARGV_FILE" \
    QMD_STALENESS_CACHE_DIR="$CACHE_STATE_DIR" QMD_STALENESS_REFRESH=1 \
    bash "$SANDBOX/hooks/qmd-staleness-notice.sh" </dev/null >/dev/null 2>&1
if [ -s "$CACHE" ] && grep -q 'GUARD-BANNER-3' "$CACHE" 2>/dev/null; then
    pass "a cold host initializes the cache synchronously"
else
    fail "a cold host initializes the cache synchronously" "no cache after a direct refresh-child run"
fi

rm -rf "$CACHE_STATE_DIR"
empty "a host with no state dir is silent for one session" "$(runc 3 'GUARD-BANNER-3')"
if wait_for_cache 'GUARD-BANNER-3'; then
    pass "and initializes the cache from cold"
else
    fail "and initializes the cache from cold" "no cache after the refresh"
fi

if [ "$FAILED" -gt 0 ]; then echo "FAIL: $FAILED case(s)"; exit 1; fi
echo "OK"; exit 0
