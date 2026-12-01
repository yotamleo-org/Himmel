#!/usr/bin/env bash
# test-queue-lock.sh -- regression test for scripts/handover/queue-lock.sh
#
# Usage: bash scripts/handover/test-queue-lock.sh
# Exit:  0 = all pass, 1 = one or more failures.
#
# Hermetic: points HANDOVER_DIR at a fresh mktemp -d for every test (never
# touches the real handover root / HOME). Cleaned up with a trap on EXIT.
# Invokes the script as a SUBPROCESS (bash queue-lock.sh <verb> ...) since
# the contract under test is the CLI exit-code table.

set -uo pipefail
KP=HIMMEL

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline. printf/echo-into-`grep -q` is a trap under this file's
# `set -o pipefail`: grep -q exits the instant it matches, the producer
# then takes SIGPIPE writing the remainder, and pipefail reports the
# PIPELINE as failed — so a SUCCESSFUL match returns non-zero whenever
# the match lands early in a large input. A here-string is not a pipeline,
# so the status is grep's own verdict alone.
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

# _tq_bare_token <release-token-line-value> -- acquire now
# prints the token backticked ("release-token: `<token>`"); this recovers
# the bare token from either that shape or the pre-2910 bare one, the way
# every real consumer (chief.sh, the chief-kit) must.
_tq_bare_token() {
    local t="$1"
    t="${t#\`}"
    t="${t%\`}"
    printf '%s' "$t"
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$SCRIPT_DIR/queue-lock.sh"
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/py-armor.sh"
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/handover-path.sh"

PASSED=0
FAILED=0
pass() { echo "PASS: $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }

# _t_date_at <epoch> <fmt> -- format an epoch as UTC. GNU `date -d "@e"` first, BSD
# `date -r e` fallback (macOS date has no -d).
_t_date_at() { date -u -d "@$1" "$2" 2>/dev/null || date -u -r "$1" "$2"; }  # gnu-ok: GNU -d paired with the BSD -r fallback on this line
# _t_touch_at <epoch> <path> -- backdate an mtime to an absolute epoch. GNU
# `touch -d "@e"` first; BSD touch rejects "@e", so fall back to `touch -t` with the
# stamp rendered AND parsed in UTC (touch -t alone reads local wall-clock).
_t_touch_at() { touch -d "@$1" "$2" 2>/dev/null || TZ=UTC touch -t "$(_t_date_at "$1" +%Y%m%d%H%M.%S)" "$2"; }  # gnu-ok: GNU -d paired with the BSD -t fallback on this line

TMPDIR_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

# queue-lock.sh now loads .env HANDOVER_DIR when the env lacks it.
# Pin an empty .env so the cases that unset HANDOVER_DIR stay hermetic against
# the operator's real one.
mkdir -p "$TMPDIR_ROOT/dotenv-cache"; : > "$TMPDIR_ROOT/dotenv-cache/.env"
export HIMMELCTL_CACHE_DIR="$TMPDIR_ROOT/dotenv-cache"
# himmel.conf (behaviour keys, HANDOVER_DIR included) lives outside .env; an
# empty config dir keeps the unset-HANDOVER_DIR cases off the live vault.
mkdir -p "$TMPDIR_ROOT/himmel-config"
export HIMMEL_CONFIG_DIR="$TMPDIR_ROOT/himmel-config"

HANDOVER_DIR="$TMPDIR_ROOT/handovers"
mkdir -p "$HANDOVER_DIR"
export HANDOVER_DIR

# `acquire` persists the release token under XDG_RUNTIME_DIR,
# so this suite MUST point that at a temp dir too -- otherwise every acquire
# in every test writes into the operator's real /run/user/<uid>/ runtime dir.
# Same hermeticity rule as HANDOVER_DIR above: never the real thing.
XDG_RUNTIME_DIR="$TMPDIR_ROOT/xdg"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
export XDG_RUNTIME_DIR
# the cross-root search and `status --sweep` read the handover
# registry, so the default $HOME registry (the operator's real vault) must
# never be read by this suite either. A nonexistent file = no candidate roots;
# tests that need a registry pass their own HANDOVER_REGISTRY per call.
HANDOVER_REGISTRY="$TMPDIR_ROOT/no-registry.json"
export HANDOVER_REGISTRY
QUEUE_LOCK_SESSION_SCOPE="test-queue-lock-suite"
export QUEUE_LOCK_SESSION_SCOPE
unset QUEUE_LOCK_TAKEOVER QUEUE_LOCK_TTL_SECONDS

HO1="$HANDOVER_DIR/HIMMEL-856-test/next-session-1.md"
mkdir -p "$(dirname "$HO1")"
: > "$HO1"

# Release race rows run in CI with the suite, or alone via --release-races.
# The wrappers only delay real filesystem operations; ownership decisions and
# takeover/acquire/release all run through the unmodified CLI under test.
t_release_wait() {
    local i=0
    while [ ! -e "$1.reached" ] && [ ! -e "$1.rc" ] && [ "$i" -lt 200 ]; do
        sleep 0.05; i=$((i + 1))
    done
    [ -e "$1.reached" ]
}
t_release_races() {
    local bin="$TMPDIR_ROOT/release-bin" doc lk gate pid a_rc b_rc out
    mkdir -p "$bin"
    RACE_REAL_MKDIR="$(command -v mkdir)"
    RACE_REAL_RM="$(command -v rm)"
    export RACE_REAL_MKDIR RACE_REAL_RM
    cat > "$bin/mkdir" <<'SH'
#!/usr/bin/env bash
"$RACE_REAL_MKDIR" "$@" || exit "$?"
for arg in "$@"; do
    if [ "$arg" = "${RACE_READONLY_CLAIM:-}" ]; then chmod 500 "$arg"; fi
    if [ "$arg" = "$RACE_LOCK" ]; then
        : > "$RACE_GATE.reached"
        i=0
        while [ -e "$RACE_GATE" ] && [ "$i" -lt 600 ]; do sleep 0.05; i=$((i + 1)); done
        break
    fi
done
SH
    cat > "$bin/rm" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do
    if [ "$arg" = "$RACE_LOCK" ]; then
        : > "$RACE_GATE.reached"
        i=0
        while [ -e "$RACE_GATE" ] && [ "$i" -lt 600 ]; do sleep 0.05; i=$((i + 1)); done
        break
    fi
 done
exec "$RACE_REAL_RM" "$@"
SH
    chmod +x "$bin/mkdir" "$bin/rm"

    # T8273: a fresh mkdir is not an abandoned husk. Removing the mandatory
    # holder check lets an old token erase it before the acquire brands it.
    doc="$HANDOVER_DIR/release-t8273.md"; : > "$doc"
    lk="$HANDOVER_DIR/.locks/queue/release-t8273.lock"
    gate="$TMPDIR_ROOT/release-t8273-gate"; : > "$gate"
    ( PATH="$bin:$PATH" RACE_LOCK="$lk" RACE_GATE="$gate" \
        bash "$LIB" acquire "$doc" fresh8273 > "$gate.out" 2>&1; echo $? > "$gate.rc" ) &
    pid=$!
    t_release_wait "$gate" || fail "T8273: acquire did not reach its successful mkdir"
    out="$(bash "$LIB" release "$doc" old8273 2>&1)"; a_rc=$?
    rm -f "$gate"; wait "$pid"
    b_rc="$(cat "$gate.rc")"
    if [ "$a_rc" -eq 2 ] && [ "$b_rc" -eq 0 ] \
        && grep -q '"session":"fresh8273"' "$lk/owner.json" 2>/dev/null; then
        pass "T8273: an old token refuses a fresh unbranded lock (rc=2); its acquire completes intact"
    else
        fail "T8273: ownerless release=$a_rc acquire=$b_rc lock=$([ -d "$lk" ] && echo held || echo GONE) release=$out acquire=$(cat "$gate.out")"
    fi
    bash "$LIB" release "$doc" fresh8273 >/dev/null 2>&1

    # T8274: pause INSIDE rm, after the release's last ownership recheck.
    # Without mutual exclusion a takeover wins here and the old rm deletes it.
    doc="$HANDOVER_DIR/release-t8274.md"; : > "$doc"
    lk="$HANDOVER_DIR/.locks/queue/release-t8274.lock"
    bash "$LIB" acquire "$doc" old8274 >/dev/null 2>&1
    gate="$TMPDIR_ROOT/release-t8274-gate"; : > "$gate"
    ( PATH="$bin:$PATH" RACE_LOCK="$lk" RACE_GATE="$gate" \
        bash "$LIB" release "$doc" old8274 > "$gate.out" 2>&1; echo $? > "$gate.rc" ) &
    pid=$!
    t_release_wait "$gate" || fail "T8274: release did not reach its final delete"
    out="$(QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$doc" fresh8274 2>&1)"; b_rc=$?
    rm -f "$gate"; wait "$pid"
    a_rc="$(cat "$gate.rc")"
    if [ "$b_rc" -eq 2 ] && [ "$a_rc" -eq 0 ] && [ ! -d "$lk" ]; then
        pass "T8274: takeover cannot cross a release's final check/delete boundary; holder releases normally"
    elif [ "$b_rc" -eq 0 ] && [ "$a_rc" -eq 2 ] \
        && grep -q '"session":"fresh8274"' "$lk/owner.json" 2>/dev/null; then
        pass "T8274: release refuses and preserves the takeover winner at its final delete boundary"
    else
        fail "T8274: release=$a_rc takeover=$b_rc lock=$([ -d "$lk" ] && echo held || echo GONE) release=$(cat "$gate.out") takeover=$out"
    fi
    bash "$LIB" release "$doc" fresh8274 >/dev/null 2>&1

    # A takeover BEFORE the final boundary still succeeds; a failed release
    # must not hide, restore over, or remove that holder's finished lock.
    doc="$HANDOVER_DIR/release-t8274-fenced.md"; : > "$doc"
    lk="$HANDOVER_DIR/.locks/queue/release-t8274-fenced.lock"
    bash "$LIB" acquire "$doc" old8274f >/dev/null 2>&1
    gate="$TMPDIR_ROOT/release-t8274-fenced-gate"; : > "$gate"
    ( QUEUE_LOCK_TEST_PAUSE_AT=release-verified QUEUE_LOCK_TEST_PAUSE_FILE="$gate" \
        bash "$LIB" release "$doc" old8274f > "$gate.out" 2>&1; echo $? > "$gate.rc" ) &
    pid=$!
    t_release_wait "$gate" || fail "T8274f: release did not reach its verification pause"
    QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$doc" fresh8274f > "$gate.takeover" 2>&1; b_rc=$?
    rm -f "$gate"; wait "$pid"
    a_rc="$(cat "$gate.rc")"
    if [ "$b_rc" -eq 0 ] && [ "$a_rc" -eq 2 ] \
        && grep -q '"session":"fresh8274f"' "$lk/owner.json" 2>/dev/null; then
        pass "T8274f: a failed late release preserves the earlier takeover winner"
    else
        fail "T8274f: release=$a_rc takeover=$b_rc release=$(cat "$gate.out") takeover=$(cat "$gate.takeover")"
    fi
    bash "$LIB" release "$doc" fresh8274f >/dev/null 2>&1

    # A contender paused between claim mkdir and branding still owns the
    # empty directory. A failed release mkdir must leave it untouched.
    doc="$HANDOVER_DIR/release-t8274-claim.md"; : > "$doc"
    lk="$HANDOVER_DIR/.locks/queue/release-t8274-claim.lock"
    bash "$LIB" acquire "$doc" holder8274q >/dev/null 2>&1
    mkdir "$lk.claim"
    out="$(bash "$LIB" release "$doc" holder8274q 2>&1)"; a_rc=$?
    if [ "$a_rc" -eq 2 ] && [ -d "$lk.claim" ] \
        && grep -q '"session":"holder8274q"' "$lk/owner.json" 2>/dev/null; then
        pass "T8274q: failed release claim mkdir preserves the unbranded contender and holder"
    else
        fail "T8274q: release=$a_rc claim=$([ -d "$lk.claim" ] && echo held || echo GONE) out=$out"
    fi
    rmdir "$lk.claim" 2>/dev/null
    bash "$LIB" release "$doc" holder8274q >/dev/null 2>&1

    # Forced cleanup must use the same claim fence, and must not announce
    # a completed release when that fence refuses it.
    doc="$HANDOVER_DIR/release-t8274-force.md"; : > "$doc"
    lk="$HANDOVER_DIR/.locks/queue/release-t8274-force.lock"
    bash "$LIB" acquire "$doc" holder8274force >/dev/null 2>&1
    mkdir "$lk.claim"
    printf '%s' release-pid0-r8274force > "$lk.claim/owner"
    out="$(QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$doc" 2>&1)"; a_rc=$?
    if [ "$a_rc" -eq 2 ] && [ -d "$lk.claim" ] \
        && grep -q '"session":"holder8274force"' "$lk/owner.json" 2>/dev/null \
        && [ "$(cat "$lk.claim/owner")" = release-pid0-r8274force ]; then
        pass "T8274force: forced release refuses a held claim with lock and claim intact"
    else
        fail "T8274force: release=$a_rc lock=$([ -d "$lk" ] && echo held || echo GONE) claim=$([ -d "$lk.claim" ] && echo held || echo GONE) out=$out"
    fi
    if ! grepq "$out" 'WARN queue-lock: FORCED release' \
        && ! grep -q 'FORCED RELEASE.*release-t8274-force.lock' "$(dirname "$lk")/takeovers.log" 2>/dev/null; then
        pass "T8274audit: a refused forced release emits no completed-release audit"
    else
        fail "T8274audit: refused release announced completion: $out"
    fi
    rm -rf "$lk.claim"
    bash "$LIB" release "$doc" holder8274force >/dev/null 2>&1

    # A failed takeover brand must not strand its own empty claim now that
    # missing claim brands fail closed rather than expiring.
    if [ "$(id -u)" -ne 0 ]; then
        doc="$HANDOVER_DIR/release-t8274-brand.md"; : > "$doc"
        lk="$HANDOVER_DIR/.locks/queue/release-t8274-brand.lock"
        bash "$LIB" acquire "$doc" holder8274b >/dev/null 2>&1
        out="$(PATH="$bin:$PATH" RACE_READONLY_CLAIM="$lk.claim" \
            RACE_LOCK=unused RACE_GATE=unused QUEUE_LOCK_TAKEOVER=1 \
            bash "$LIB" acquire "$doc" taker8274b 2>&1)"; b_rc=$?
        if [ "$b_rc" -eq 2 ] && [ ! -d "$lk.claim" ] \
            && grep -q '"session":"holder8274b"' "$lk/owner.json" 2>/dev/null; then
            pass "T8274b: failed takeover brand cleans only its own empty claim and preserves the holder"
        else
            fail "T8274b: takeover=$b_rc claim=$([ -d "$lk.claim" ] && echo held || echo GONE) out=$out"
        fi
        chmod 700 "$lk.claim" 2>/dev/null
        rmdir "$lk.claim" 2>/dev/null
        bash "$LIB" release "$doc" holder8274b >/dev/null 2>&1
    fi

    # T8274c: a release killed while holding its deletion claim must not
    # have that claim TTL-reclaimed underneath its potentially surviving rm.
    doc="$HANDOVER_DIR/release-t8274-crashed.md"; : > "$doc"
    lk="$HANDOVER_DIR/.locks/queue/release-t8274-crashed.lock"
    bash "$LIB" acquire "$doc" holder8274c >/dev/null 2>&1
    mkdir "$lk.claim"
    printf '%s' release-pid0-r8274 > "$lk.claim/owner"
    _t_touch_at "$(( $(date -u +%s) - 300 ))" "$lk.claim"
    out="$(QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$doc" taker8274c 2>&1)"; b_rc=$?
    if [ "$b_rc" -eq 2 ] && [ -d "$lk.claim" ] \
        && grep -q '"session":"holder8274c"' "$lk/owner.json" 2>/dev/null \
        && grepq "$out" 'manual' && grepq "$out" 'rm -rf'; then
        pass "T8274c: an expired crashed-release claim fails closed, preserves the holder, and names manual recovery"
    else
        fail "T8274c: crashed claim takeover=$b_rc claim=$([ -d "$lk.claim" ] && echo held || echo GONE) out=$out"
    fi
    if [ "$(id -u)" -ne 0 ]; then
        chmod 000 "$lk.claim/owner"
        out="$(QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$doc" taker8274u 2>&1)"; b_rc=$?
        chmod 600 "$lk.claim/owner" 2>/dev/null
        if [ "$b_rc" -eq 2 ] && [ -d "$lk.claim" ] \
            && grep -q '"session":"holder8274c"' "$lk/owner.json" 2>/dev/null; then
            pass "T8274u: an unreadable release claim also refuses expiry, preserving the holder"
        else
            fail "T8274u: unreadable release claim takeover=$b_rc out=$out"
        fi
    fi
    : > "$lk.claim/owner"
    _t_touch_at "$(( $(date -u +%s) - 300 ))" "$lk.claim"
    out="$(QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$doc" taker8274empty 2>&1)"; b_rc=$?
    if [ "$b_rc" -eq 2 ] && [ -d "$lk.claim" ] \
        && grep -q '"session":"holder8274c"' "$lk/owner.json" 2>/dev/null; then
        pass "T8274empty: an empty claim brand refuses expiry and preserves the holder"
    else
        fail "T8274empty: takeover=$b_rc claim=$([ -d "$lk.claim" ] && echo held || echo GONE) out=$out"
    fi
    rm -rf "$lk.claim"
    QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$doc" recovered8274c >/dev/null 2>&1; b_rc=$?
    bash "$LIB" release "$doc" recovered8274c >/dev/null 2>&1; a_rc=$?
    if [ "$b_rc" -eq 0 ] && [ "$a_rc" -eq 0 ] && [ ! -d "$lk" ]; then
        pass "T8274c: after explicit claim recovery, takeover and the genuine holder's release still work"
    else
        fail "T8274c: explicit recovery takeover=$b_rc release=$a_rc"
    fi
}
t_release_races
if [ "${1:-}" = --release-races ]; then
    echo "PASSED=$PASSED FAILED=$FAILED"
    [ "$FAILED" -eq 0 ]
    exit "$?"
fi

# --- T1: acquire succeeds, owner.json has all fields ------------------------
out="$(bash "$LIB" acquire "$HO1" "session-a" 2>&1)"
rc=$?
lockdir="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-1.lock"
if [ "$rc" -eq 0 ]; then
    pass "T1: acquire rc=0"
else
    fail "T1: acquire rc=0 (got $rc: $out)"
fi
if [ -f "$lockdir/owner.json" ] \
    && grep -q '"session":"session-a"' "$lockdir/owner.json" \
    && grep -q '"handover":"' "$lockdir/owner.json" \
    && grep -q '"started":"' "$lockdir/owner.json" \
    && grep -q '"heartbeat":"' "$lockdir/owner.json"; then
    pass "T1: owner.json has session+handover+started+heartbeat"
else
    fail "T1: owner.json missing/incomplete ($(cat "$lockdir/owner.json" 2>/dev/null || echo 'MISSING'))"
fi
# shellcheck disable=SC2016  # backticks are a literal part of the expected output, not command substitution
if grepq "$out" '^release-token: `session-a`$'; then
    pass "T1: acquire prints the release-token line, token backticked"
else
    fail "T1: acquire output missing 'release-token: \`session-a\`' (got: $out)"
fi

# --- T1b-T1d: the backticked release-token line is a safe
# copy-paste shape, and every reader tolerates BOTH it and the pre-2910
# bare form.
if [ "$(_tq_bare_token "$(printf '%s\n' "$out" | sed -n 's/^release-token: //p')")" = "session-a" ]; then
    pass "T1b: a reader recovers the bare token from the backticked line"
else
    fail "T1b: bare-token recovery from the backticked line failed (out=$out)"
fi
if [ "$(_tq_bare_token 'release-token-old-style')" = "release-token-old-style" ]; then
    pass "T1c: the reader is a no-op on an already-bare token (old bare line still parses)"
else
    fail "T1c: the reader mangled an already-bare token"
fi
bash "$LIB" release "$HO1" '`session-a`' >/dev/null 2>&1
t1d_rc=$?
if [ "$t1d_rc" -eq 0 ] && [ ! -d "$lockdir" ]; then
    pass "T1d: release accepts the token AS PRINTED -- backticks and all -- not just the stripped bare form"
else
    fail "T1d: release rejected the backticked-argv token (rc=$t1d_rc)"
fi
bash "$LIB" acquire "$HO1" "session-a" >/dev/null 2>&1

# --- T1e: a RECALLED token whose own value
# legitimately starts/ends with a backtick is not mangled by the strip --
# it applies to an ARGV-supplied token only, never to one recovered from the
# per-session persistence file, which is already the exact
# raw value acquire stored in owner.json.
HO1E="$HANDOVER_DIR/HIMMEL-856-test/next-session-1e.md"
mkdir -p "$(dirname "$HO1E")"
: > "$HO1E"
LOCKDIR1E="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-1e.lock"
# shellcheck disable=SC2016  # a literal backtick-quoted session id, not command substitution
bash "$LIB" acquire "$HO1E" '`selfquoted`' >/dev/null 2>&1
bash "$LIB" release "$HO1E" >/dev/null 2>&1
t1e_rc=$?
if [ "$t1e_rc" -eq 0 ] && [ ! -d "$LOCKDIR1E" ]; then
    pass "T1e: a token-less release recalls a self-backticked session id unmangled and releases"
else
    fail "T1e: token-less release of a self-backticked session id failed (rc=$t1e_rc)"
fi

# --- T2: second acquire while FRESH -> rc 2, holder info + override hint ----
err="$(bash "$LIB" acquire "$HO1" "session-b" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T2: second acquire while FRESH rc=2"
else
    fail "T2: second acquire while FRESH rc=2 (got $rc: $err)"
fi
if grepq "$err" 'session=session-a' && grepq "$err" -i 'QUEUE_LOCK_TAKEOVER'; then
    pass "T2: stderr has holder info + takeover override hint"
else
    fail "T2: stderr missing holder info / override hint: $err"
fi

# --- T3: status FRESH -> rc 11 + owner contents ------------------------------
out="$(bash "$LIB" status "$HO1" 2>&1)"
rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" '"session":"session-a"' && grepq "$out" -i 'FRESH'; then
    pass "T3: status held-FRESH rc=11 + owner contents"
else
    fail "T3: status held-FRESH rc=11 + owner contents (got rc=$rc out=$out)"
fi

# --- T4: heartbeat by the wrong session is refused; by the right one succeeds
err="$(bash "$LIB" heartbeat "$HO1" "session-b" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T4: heartbeat by wrong session rc=2"
else
    fail "T4: heartbeat by wrong session rc=2 (got $rc)"
fi
bash "$LIB" heartbeat "$HO1" "session-a" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T4: heartbeat by holder session rc=0"
else
    fail "T4: heartbeat by holder session rc=0 (got $rc)"
fi

# --- T5: release by the wrong session is refused; by the right one succeeds -
err="$(bash "$LIB" release "$HO1" "session-b" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T5: release by wrong session rc=2"
else
    fail "T5: release by wrong session rc=2 (got $rc: $err)"
fi
if [ -d "$lockdir" ]; then
    pass "T5: lock still held after refused release"
else
    fail "T5: lock was released despite session mismatch (C1 violation)"
fi
bash "$LIB" release "$HO1" "session-a" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$lockdir" ]; then
    pass "T5: release by holder session rc=0, lock dir gone"
else
    fail "T5: release by holder session rc=0 + gone (got rc=$rc, dir-exists=$([ -d "$lockdir" ] && echo yes || echo no))"
fi

# --- T6: release of an absent lock (with a token) reports it, rc 3 ---------
# CONTRACT CHANGE: this used to be a silent rc=0 "idempotent"
# release. Idempotency was indistinguishable from the failure it hid -- a
# release that looked in the wrong handover root also found nothing and
# also said 0, so six workers on 2026-09-09 reported a clean wrap over a lock
# that was still HELD. Nothing-released is now its own exit code.
out="$(bash "$LIB" release "$HO1" "any-token" 2>&1)"
rc=$?
if [ "$rc" -eq 3 ]; then
    pass "T6: release of absent lock rc=3 (nothing was released)"
else
    fail "T6: release of absent lock rc=3 (got $rc: $out)"
fi

# --- T7: status free -> rc 0, "free" ----------------------------------------
out="$(bash "$LIB" status "$HO1" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "free" ]; then
    pass "T7: status free rc=0 + 'free'"
else
    fail "T7: status free rc=0 + 'free' (got rc=$rc out=$out)"
fi

# --- T8: re-acquire after release succeeds -----------------------------------
bash "$LIB" acquire "$HO1" "session-c" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T8: re-acquire after release rc=0"
else
    fail "T8: re-acquire after release rc=0 (got $rc)"
fi

# --- T9: stale takeover -- QUEUE_LOCK_TTL_SECONDS=0 makes any lock STALE ----
out="$(QUEUE_LOCK_TTL_SECONDS=0 bash "$LIB" status "$HO1" 2>&1)"
rc=$?
if [ "$rc" -eq 12 ] && grepq "$out" -i 'STALE'; then
    pass "T9: status STALE under TTL=0 rc=12"
else
    fail "T9: status STALE under TTL=0 rc=12 (got rc=$rc out=$out)"
fi
err="$(QUEUE_LOCK_TTL_SECONDS=0 bash "$LIB" acquire "$HO1" "session-d" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T9: acquire over a STALE lock (TTL=0) rc=0 (auto-takeover)"
else
    fail "T9: acquire over a STALE lock rc=0 (got $rc: $err)"
fi
if grep -q 'session-c' "$lockdir/takeovers.log" 2>/dev/null && grep -q 'session-d' "$lockdir/takeovers.log" 2>/dev/null; then
    pass "T9: takeovers.log records previous + new holder"
else
    fail "T9: takeovers.log missing or incomplete ($(cat "$lockdir/takeovers.log" 2>/dev/null || echo MISSING))"
fi
if grep -q '"session":"session-d"' "$lockdir/owner.json" 2>/dev/null; then
    pass "T9: owner.json now shows the new holder"
else
    fail "T9: owner.json not updated after takeover"
fi
bash "$LIB" release "$HO1" "session-d" >/dev/null 2>&1

# --- T10: forced takeover of a still-FRESH lock via QUEUE_LOCK_TAKEOVER=1 ---
bash "$LIB" acquire "$HO1" "session-e" >/dev/null 2>&1
err="$(QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$HO1" "session-f" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T10: forced takeover of a FRESH lock (QUEUE_LOCK_TAKEOVER=1) rc=0"
else
    fail "T10: forced takeover of a FRESH lock rc=0 (got $rc: $err)"
fi
if grepq "$err" -i 'forced'; then
    pass "T10: forced-takeover message names the reason"
else
    fail "T10: forced-takeover message missing 'forced' reason: $err"
fi
bash "$LIB" release "$HO1" "session-f" >/dev/null 2>&1

# --- T11: distinct handover paths get DISTINCT locks (sibling queues) -------
HO2="$HANDOVER_DIR/HIMMEL-856-test/next-session-2.md"
: > "$HO2"
bash "$LIB" acquire "$HO1" "session-g" >/dev/null 2>&1
rc1=$?
bash "$LIB" acquire "$HO2" "session-h" >/dev/null 2>&1
rc2=$?
if [ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ]; then
    pass "T11: sibling handovers (next-session-1 vs -2) get independent locks"
else
    fail "T11: sibling handovers expected both rc=0, got rc1=$rc1 rc2=$rc2"
fi
bash "$LIB" release "$HO1" "session-g" >/dev/null 2>&1
bash "$LIB" release "$HO2" "session-h" >/dev/null 2>&1

# --- T12: usage errors --------------------------------------------------------
bash "$LIB" acquire >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then
    pass "T12: acquire with no args rc=1"
else
    fail "T12: acquire with no args rc=1 (got $rc)"
fi
bash "$LIB" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then
    pass "T12: no verb at all rc=1"
else
    fail "T12: no verb at all rc=1 (got $rc)"
fi
bash "$LIB" bogus-verb "$HO1" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ]; then
    pass "T12: unknown verb rc=1"
else
    fail "T12: unknown verb rc=1 (got $rc)"
fi

# --- T13: concurrent acquire race -- exactly one of two subshells wins ------
HO3="$HANDOVER_DIR/HIMMEL-856-test/next-session-3.md"
: > "$HO3"
OUT_A="$TMPDIR_ROOT/race-a.rc"
OUT_B="$TMPDIR_ROOT/race-b.rc"
( bash "$LIB" acquire "$HO3" "racer-a" >/dev/null 2>&1; echo $? > "$OUT_A" ) &
( bash "$LIB" acquire "$HO3" "racer-b" >/dev/null 2>&1; echo $? > "$OUT_B" ) &
wait
rc_a="$(cat "$OUT_A")"
rc_b="$(cat "$OUT_B")"
# Exactly one rc=0 (winner) and one rc=2 (loser, FRESH refusal) -- order is
# a race, so accept either winner.
if { [ "$rc_a" -eq 0 ] && [ "$rc_b" -eq 2 ]; } || { [ "$rc_a" -eq 2 ] && [ "$rc_b" -eq 0 ]; }; then
    pass "T13: concurrent acquire -- exactly one winner (rc_a=$rc_a rc_b=$rc_b)"
else
    fail "T13: concurrent acquire -- expected one 0 and one 2, got rc_a=$rc_a rc_b=$rc_b"
fi
# The race winner's token is unknown here -- use the emergency override.
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$HO3" >/dev/null 2>&1

# --- T14: concurrent STALE-takeover race -- exactly one taker wins ----------
# (the takeover must be an atomic rename-then-acquire,
# never an in-place owner.json rewrite that lets both takers "win".)
# The stale lock is hand-crafted with an ANCIENT heartbeat under the DEFAULT
# TTL -- deliberately not QUEUE_LOCK_TTL_SECONDS=0, which would make the
# winner's brand-new lock instantly stale too and legitimize a second
# takeover, turning the exactly-one-winner assertion into a coin flip.
HO4="$HANDOVER_DIR/HIMMEL-856-test/next-session-4.md"
: > "$HO4"
LOCKDIR4="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-4.lock"
mkdir -p "$LOCKDIR4"
printf '{"session":"dead-session","host":"old-host","handover":"%s","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    "$HO4" > "$LOCKDIR4/owner.json"
T14_A_RC="$TMPDIR_ROOT/t14-a.rc"; T14_A_ERR="$TMPDIR_ROOT/t14-a.err"
T14_B_RC="$TMPDIR_ROOT/t14-b.rc"; T14_B_ERR="$TMPDIR_ROOT/t14-b.err"
( bash "$LIB" acquire "$HO4" "taker-a" >/dev/null 2>"$T14_A_ERR"; echo $? > "$T14_A_RC" ) &
( bash "$LIB" acquire "$HO4" "taker-b" >/dev/null 2>"$T14_B_ERR"; echo $? > "$T14_B_RC" ) &
wait
rc_a="$(cat "$T14_A_RC")"
rc_b="$(cat "$T14_B_RC")"
if { [ "$rc_a" -eq 0 ] && [ "$rc_b" -eq 2 ]; } || { [ "$rc_a" -eq 2 ] && [ "$rc_b" -eq 0 ]; }; then
    pass "T14: concurrent stale-takeover -- exactly one winner (rc_a=$rc_a rc_b=$rc_b)"
else
    fail "T14: concurrent stale-takeover -- expected one 0 and one 2, got rc_a=$rc_a rc_b=$rc_b"
fi
if [ "$rc_a" -eq 0 ]; then
    winner="taker-a"; loser_err="$T14_B_ERR"
else
    winner="taker-b"; loser_err="$T14_A_ERR"
fi
if grep -q "\"session\":\"$winner\"" "$LOCKDIR4/owner.json" 2>/dev/null; then
    pass "T14: owner.json shows exactly the winning taker ($winner)"
else
    fail "T14: owner.json does not show the winner ($(cat "$LOCKDIR4/owner.json" 2>/dev/null || echo MISSING))"
fi
if grep -q 'dead-session' "$LOCKDIR4/takeovers.log" 2>/dev/null && grep -q "$winner" "$LOCKDIR4/takeovers.log" 2>/dev/null; then
    pass "T14: takeovers.log carries old holder + winner"
elif [ ! -f "$LOCKDIR4/takeovers.log" ] && grep -q "\"session\":\"$winner\"" "$LOCKDIR4/owner.json" 2>/dev/null; then
    # Rare legal interleaving: the rc-0 acquirer's INITIAL mkdir landed in
    # the claim-holder's rm->mkdir gap, so it acquired via the FRESH path
    # (no trail written -- there was no lock dir when it arrived). The
    # exactly-one-winner property (the atomic-takeover contract) still held.
    pass "T14: fresh-path winner in the rm->mkdir gap (no trail required)"
else
    fail "T14: takeovers.log missing/incomplete ($(cat "$LOCKDIR4/takeovers.log" 2>/dev/null || echo MISSING))"
fi
if grep -qi 'held' "$loser_err" 2>/dev/null; then
    pass "T14: loser reports held-by-other"
else
    fail "T14: loser stderr missing held-by-other report ($(cat "$loser_err" 2>/dev/null))"
fi
# No takeover-claim debris left behind (every exit path drops the claim).
T14_DEBRIS=""
for _g in "$HANDOVER_DIR"/.locks/queue/*.claim "$HANDOVER_DIR"/.locks/queue/*.taken.*; do
    [ -e "$_g" ] && T14_DEBRIS="$_g"
done
if [ -n "$T14_DEBRIS" ]; then
    fail "T14: takeover-claim debris leaked ($T14_DEBRIS)"
else
    pass "T14: no takeover-claim debris left in .locks/queue/"
fi
bash "$LIB" release "$HO4" "$winner" >/dev/null 2>&1

# --- T15: mandatory session token on release/heartbeat ---
HO15="$HANDOVER_DIR/HIMMEL-856-test/next-session-15.md"
: > "$HO15"
LOCKDIR15="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-15.lock"
bash "$LIB" acquire "$HO15" "session-t15" >/dev/null 2>&1
# acquire now also PERSISTS the token, and a token-less
# release legitimately recalls it. T15's contract is the one that did not
# change -- with no token available ANYWHERE, release/heartbeat still
# refuse rc=2 -- so drop the persisted copy first and assert exactly that.
# (T56 covers the recall path, T61 the no-file refusal from the other side.)
rm -f "$XDG_RUNTIME_DIR/himmel-queue-lock/"*
err="$(bash "$LIB" release "$HO15" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 2 ] && [ -d "$LOCKDIR15" ]; then
    pass "T15: token-less release refused rc=2, lock still held"
else
    fail "T15: token-less release refused rc=2 + held (got rc=$rc, dir-exists=$([ -d "$LOCKDIR15" ] && echo yes || echo no))"
fi
if grepq "$err" 'session-t15' && grepq "$err" 'QUEUE_LOCK_FORCE_RELEASE'; then
    pass "T15: refusal names the current holder + the emergency override"
else
    fail "T15: refusal missing holder info / override hint: $err"
fi
rm -f "$XDG_RUNTIME_DIR/himmel-queue-lock/"*
bash "$LIB" heartbeat "$HO15" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T15: token-less heartbeat refused rc=2"
else
    fail "T15: token-less heartbeat refused rc=2 (got $rc)"
fi
err="$(QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$HO15" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$LOCKDIR15" ]; then
    pass "T15: QUEUE_LOCK_FORCE_RELEASE=1 releases without a token"
else
    fail "T15: forced release rc=0 + gone (got rc=$rc)"
fi
if grep -q 'FORCED RELEASE' "$HANDOVER_DIR/.locks/queue/takeovers.log" 2>/dev/null \
    && grep -q 'session-t15' "$HANDOVER_DIR/.locks/queue/takeovers.log" 2>/dev/null; then
    pass "T15: forced release logged to the queue-level takeovers.log"
else
    fail "T15: queue-level takeovers.log missing the forced-release record ($(cat "$HANDOVER_DIR/.locks/queue/takeovers.log" 2>/dev/null || echo MISSING))"
fi

# --- T16: failed owner.json write never reports acquired -
# Source the script (the sourcing guard skips main) and override the atomic
# writer to fail; acquire must return non-zero and remove the lock dir.
HO16="$HANDOVER_DIR/HIMMEL-856-test/next-session-16.md"
: > "$HO16"
LOCKDIR16="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-16.lock"
t16_out=$(bash -c '. "$1"; _ql_write_owner() { return 1; }; queue_lock_acquire "$2" "sess-t16"; echo "RC=$?"' _ "$LIB" "$HO16" 2>&1)
if grepq "$t16_out" 'RC=1' && [ ! -d "$LOCKDIR16" ]; then
    pass "T16: failed owner write -> rc=1 and the lock dir is removed"
else
    fail "T16: failed owner write (out=$t16_out, dir-exists=$([ -d "$LOCKDIR16" ] && echo yes || echo no))"
fi
if grepq "$t16_out" 'acquire FAILED' && ! grepq "$t16_out" 'release-token:'; then
    pass "T16: loud failure, no acquired/token line emitted"
else
    fail "T16: failure output wrong (no loud error, or a token line leaked): $t16_out"
fi

# --- T17: status names a CORRUPT lock dir distinctly --
HO17="$HANDOVER_DIR/HIMMEL-856-test/next-session-17.md"
: > "$HO17"
LOCKDIR17="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-17.lock"
mkdir -p "$LOCKDIR17"   # lock dir with NO owner.json = corrupt
out="$(bash "$LIB" status "$HO17" 2>&1)"
rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" 'CORRUPT'; then
    pass "T17: corrupt lock dir -> rc=11 (fail-closed) and says CORRUPT"
else
    fail "T17: corrupt lock dir status (got rc=$rc out=$out)"
fi
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$HO17" >/dev/null 2>&1

# --- T18: status aging warning past half-TTL; WARN on unparsable heartbeat --
HO18="$HANDOVER_DIR/HIMMEL-856-test/next-session-18.md"
: > "$HO18"
LOCKDIR18="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-18.lock"
mkdir -p "$LOCKDIR18"
# Heartbeat 2020-01-01: age ~2.05e8s. TTL=300000000 (3e8): half=1.5e8 < age
# < ttl -> FRESH but AGING.
printf '{"session":"ager","host":"h","handover":"%s","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    "$HO18" > "$LOCKDIR18/owner.json"
err="$(QUEUE_LOCK_TTL_SECONDS=300000000 bash "$LIB" status "$HO18" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 11 ] && grepq "$err" -i 'AGING'; then
    pass "T18: FRESH lock past half-TTL warns AGING (rc stays 11)"
else
    fail "T18: aging warning (got rc=$rc err=$err)"
fi
printf '{"session":"ager","host":"h","handover":"%s","started":"garbage","heartbeat":"garbage"}\n' \
    "$HO18" > "$LOCKDIR18/owner.json"
err="$(bash "$LIB" status "$HO18" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 11 ] && grepq "$err" -i 'could not parse heartbeat'; then
    pass "T18: unparsable heartbeat -> WARN + treated FRESH (rc=11)"
else
    fail "T18: unparsable-heartbeat warn (got rc=$rc err=$err)"
fi
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$HO18" >/dev/null 2>&1

# --- T19: acquire CONSUMES (drops) THIS host's PENDING arms.jsonl ----------
# record(s) for this handover, and
# touches nothing else: a sibling record for the SAME host but a DIFFERENT
# handover, and a record for the SAME handover but a DIFFERENT host, must
# both survive untouched -- this is the lifecycle fix for arm-resume.sh's
# permanent rc=8 (a cross-host re-arm kept matching a stale record whose
# arm had long fired).
HO19="$HANDOVER_DIR/HIMMEL-856-test/next-session-19.md"
: > "$HO19"
HO19_SIBLING="$HANDOVER_DIR/HIMMEL-856-test/next-session-19b.md"
mkdir -p "$HANDOVER_DIR/.locks"
THIS_HOST=$(hostname 2>/dev/null || echo "${COMPUTERNAME:-${HOSTNAME:-unknown-host}}")
ARMS_REGISTRY="$HANDOVER_DIR/.locks/arms.jsonl"
{
    printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t19-mine"}\n' "$THIS_HOST" "$HO19"
    printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t19-sibling"}\n' "$THIS_HOST" "$HO19_SIBLING"
    printf '{"host":"other-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t19-foreign"}\n' "$HO19"
} > "$ARMS_REGISTRY"
err="$(bash "$LIB" acquire "$HO19" "session-t19" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T19: acquire rc=0"
else
    fail "T19: acquire rc=0 (got $rc: $err)"
fi
if ! grep -q '"task-name":"HIMMEL-Resume-t19-mine"' "$ARMS_REGISTRY"; then
    pass "T19: this host's record for this handover was consumed (dropped)"
else
    fail "T19: this host's record was not consumed ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
if grep -q '"task-name":"HIMMEL-Resume-t19-sibling"' "$ARMS_REGISTRY"; then
    pass "T19: sibling handover's record (same host) untouched"
else
    fail "T19: sibling handover's record was WRONGLY dropped ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
if grep -q '"task-name":"HIMMEL-Resume-t19-foreign"' "$ARMS_REGISTRY"; then
    pass "T19: foreign host's record (same handover) untouched"
else
    fail "T19: foreign host's record was WRONGLY dropped ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
if [ "$(wc -l < "$ARMS_REGISTRY")" -eq 2 ]; then
    pass "T19: exactly the 2 bystander lines survive (no corruption/loss)"
else
    fail "T19: unexpected registry line count ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
if grepq "$err" -i 'consumed'; then
    pass "T19: loud trail on the consumed stderr line"
else
    fail "T19: no loud trail for the consume rewrite ($err)"
fi
bash "$LIB" release "$HO19" "session-t19" >/dev/null 2>&1

# --- T20: acquire is a no-op on the arms registry when no record matches --
# (no arms.jsonl at all, and a registry with only non-matching records) --
# never errors, never fabricates a match.
HO20="$HANDOVER_DIR/HIMMEL-856-test/next-session-20.md"
: > "$HO20"
rm -f "$ARMS_REGISTRY"
bash "$LIB" acquire "$HO20" "session-t20" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -f "$ARMS_REGISTRY" ]; then
    pass "T20: acquire with no arms.jsonl at all -- rc=0, no file created"
else
    fail "T20: acquire with no arms.jsonl (got rc=$rc, exists=$([ -f "$ARMS_REGISTRY" ] && echo yes || echo no))"
fi
bash "$LIB" release "$HO20" "session-t20" >/dev/null 2>&1

# --- T21: a registry WITHOUT a trailing newline never loses its final ------
# record on rewrite:
# `read` returns 1 at EOF-without-newline while still filling the variable,
# so without the `|| [ -n "$line" ]` guard the final record was silently
# DELETED. Two shapes: (a) final record is a NON-matching bystander -- must
# survive; (b) final record IS the matching one -- must be SEEN and
# consumed (loud trail), not silently skipped.
HO21="$HANDOVER_DIR/HIMMEL-856-test/next-session-21.md"
: > "$HO21"
{
    printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t21-mine"}\n' "$THIS_HOST" "$HO21"
    printf '{"host":"other-host","handover":"unrelated.md","fire-at":"202601010000","task-name":"HIMMEL-Resume-t21-last"}'
} > "$ARMS_REGISTRY"   # NOTE: final record has NO trailing newline
bash "$LIB" acquire "$HO21" "session-t21" >/dev/null 2>&1
if grep -q '"task-name":"HIMMEL-Resume-t21-last"' "$ARMS_REGISTRY"; then
    pass "T21: final no-newline bystander record survives the rewrite"
else
    fail "T21: final no-newline record was DELETED ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
if ! grep -q '"task-name":"HIMMEL-Resume-t21-mine"' "$ARMS_REGISTRY"; then
    pass "T21: matching record still got consumed"
else
    fail "T21: matching record not consumed ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
bash "$LIB" release "$HO21" "session-t21" >/dev/null 2>&1
printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t21-solo"}' \
    "$THIS_HOST" "$HO21" > "$ARMS_REGISTRY"   # single matching record, NO newline
err="$(bash "$LIB" acquire "$HO21" "session-t21b" 2>&1 1>/dev/null)"
if grepq "$err" -i 'consumed' && ! grep -q 't21-solo' "$ARMS_REGISTRY"; then
    pass "T21: solo no-newline matching record was SEEN and consumed (loud trail)"
else
    fail "T21: solo no-newline record not consumed / no trail (err=$err reg=$(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
bash "$LIB" release "$HO21" "session-t21b" >/dev/null 2>&1

# --- T22: odd line shapes consume cleanly without corrupting bystanders ----
# (consumed lines are
# DROPPED whole, never edited, so trailing whitespace/CR after `}` and a
# missing closing brace cannot produce invalid JSON -- the field match is
# shape-insensitive). The bystander line must survive byte-identical.
HO22="$HANDOVER_DIR/HIMMEL-856-test/next-session-22.md"
: > "$HO22"
BYSTANDER22='{"host":"other-host","handover":"unrelated-22.md","fire-at":"202601010000","task-name":"HIMMEL-Resume-t22-bystander"}'
{
    printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t22-ws"}   \n' "$THIS_HOST" "$HO22"
    printf '{"host":"%s","handover":"%s","task-name":"HIMMEL-Resume-t22-garbage"\n' "$THIS_HOST" "$HO22"
    printf '%s\n' "$BYSTANDER22"
} > "$ARMS_REGISTRY"
bash "$LIB" acquire "$HO22" "session-t22" >/dev/null 2>&1
if ! grep -q 'HIMMEL-Resume-t22-ws' "$ARMS_REGISTRY" && ! grep -q 'HIMMEL-Resume-t22-garbage' "$ARMS_REGISTRY"; then
    pass "T22: trailing-whitespace + no-brace matching lines both consumed"
else
    fail "T22: odd-shaped matching lines not consumed ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
if grep -qF "$BYSTANDER22" "$ARMS_REGISTRY" && [ "$(wc -l < "$ARMS_REGISTRY")" -eq 1 ]; then
    pass "T22: bystander line survives byte-identical"
else
    fail "T22: bystander corrupted/lost ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
bash "$LIB" release "$HO22" "session-t22" >/dev/null 2>&1

# --- T30: direct fired-GC coverage for the consume path ---
# The legacy '"fired":"true"'-marked-line GC inside
# _ql_arms_registry_retire_fired (the unconditional `*'"fired":"true"'*)
# changed=1; continue` case, matched BEFORE the host/handover compare) had
# no direct test here -- only its twin in arm-resume.sh's rewriter got
# end-to-end coverage. Mirrors T22's odd-shape intent: seed a fired-marked
# line for THIS host's own handover plus an untouched (non-fired) bystander
# from another host, drive it through the real queue_lock_acquire path, and
# assert the fired line is gone while the bystander survives byte-identical.
HO30="$HANDOVER_DIR/HIMMEL-856-test/next-session-30.md"
: > "$HO30"
T30_BYSTANDER='{"host":"other-host","handover":"unrelated-30.md","fire-at":"202601010000","task-name":"HIMMEL-Resume-t30-bystander"}'
{
    printf '{"host":"%s","handover":"%s","fired":"true","fire-at":"202601010000","task-name":"HIMMEL-Resume-t30-fired"}\n' \
        "$THIS_HOST" "$HO30"
    printf '%s\n' "$T30_BYSTANDER"
} > "$ARMS_REGISTRY"
bash "$LIB" acquire "$HO30" "session-t30" >/dev/null 2>&1
if ! grep -q 'HIMMEL-Resume-t30-fired' "$ARMS_REGISTRY"; then
    pass "T30: legacy fired-marked line is GC'd on acquire (direct consume-path coverage)"
else
    fail "T30: fired-marked line survived consume ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
if grep -qF "$T30_BYSTANDER" "$ARMS_REGISTRY" && [ "$(wc -l < "$ARMS_REGISTRY")" -eq 1 ]; then
    pass "T30: non-fired bystander line survives byte-identical"
else
    fail "T30: bystander corrupted/lost ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
bash "$LIB" release "$HO30" "session-t30" >/dev/null 2>&1
rm -f "$ARMS_REGISTRY"

# --- T23: escaped-vs-raw compare: the registry stores JSON- ------
# escaped values (backslashes doubled), so a raw Windows backslash handover
# path must still match its own record and be consumed. acquire never stats
# the handover path, so a fake backslash path exercises this on every
# platform.
HO23='C:\fake\HIMMEL-882\next-session-23.md'
HO23_ESC=$(printf '%s' "$HO23" | sed -e 's/\\/\\\\/g')
printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t23-bslash"}\n' \
    "$THIS_HOST" "$HO23_ESC" > "$ARMS_REGISTRY"
bash "$LIB" acquire "$HO23" "session-t23" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ] && ! grep -q 'HIMMEL-Resume-t23-bslash' "$ARMS_REGISTRY"; then
    pass "T23: backslash path matches its escaped record and is consumed"
else
    fail "T23: backslash-path record not consumed (rc=$rc reg=$(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$HO23" >/dev/null 2>&1

# --- T31: new-format canonical key consumes the RIGHT record --
# The record's raw handover spelling deliberately differs from the acquire
# argument. Matching must use handover-key, drop only this host's target row,
# and leave the sibling key untouched. Fired records are retained by deletion
# in the current format, so disappearance is the consume-on-fire proof.
HO31="$HANDOVER_DIR/HIMMEL-856-test/next-session-31.md"
HO31_ALT="$HANDOVER_DIR/HIMMEL-856-test/../HIMMEL-856-test/next-session-31.md"
HO31_SIB="$HANDOVER_DIR/HIMMEL-856-test/next-session-31b.md"
: > "$HO31"
: > "$HO31_SIB"
HO31_KEY=$(_arm_registry_identity_path "$HO31" "$HANDOVER_DIR")
HO31_SIB_KEY=$(_arm_registry_identity_path "$HO31_SIB" "$HANDOVER_DIR")
{
    printf '{"host":"%s","handover":"%s","handover-key":"%s","ticket":"HIMMEL-1344","fire-at":"202601010000","task-name":"HIMMEL-Resume-t31-target"}\n' \
        "$THIS_HOST" "$HO31_ALT" "$HO31_KEY"
    printf '{"host":"%s","handover":"%s","handover-key":"%s","ticket":"HIMMEL-1344","fire-at":"202601010000","task-name":"HIMMEL-Resume-t31-sibling"}\n' \
        "$THIS_HOST" "$HO31_SIB" "$HO31_SIB_KEY"
} > "$ARMS_REGISTRY"
err="$(bash "$LIB" acquire "$HO31" "session-t31" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 0 ] && ! grep -q 'HIMMEL-Resume-t31-target' "$ARMS_REGISTRY"; then
    pass "T31: canonical key consumes alternate-spelling target record"
else
    fail "T31: canonical target was not consumed (rc=$rc err=$err reg=$(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
if grep -q 'HIMMEL-Resume-t31-sibling' "$ARMS_REGISTRY" && [ "$(wc -l < "$ARMS_REGISTRY")" -eq 1 ]; then
    pass "T31: sibling canonical key survives untouched"
else
    fail "T31: wrong record consumed or sibling corrupted ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
bash "$LIB" release "$HO31" "session-t31" >/dev/null 2>&1

# --- T31b: legacy raw-only alternate spelling is still consumed -----------
# Migration coverage for records written before the handover-key identity
# existed, so acquire must canonicalize the stored raw spelling and retire it.
printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t31b-legacy"}\n' \
    "$THIS_HOST" "$HO31_ALT" > "$ARMS_REGISTRY"
err="$(bash "$LIB" acquire "$HO31" "session-t31b" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 0 ] && ! grep -q 'HIMMEL-Resume-t31b-legacy' "$ARMS_REGISTRY"; then
    pass "T31b: legacy raw-only alternate spelling is consumed during migration"
else
    fail "T31b: legacy alternate-spelling record was not consumed (rc=$rc err=$err reg=$(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
bash "$LIB" release "$HO31" "session-t31b" >/dev/null 2>&1

# --- T24: the TAKEOVER acquire path also consumes -------
# T19 covered the fresh-mkdir path only; the stale-takeover branch has its
# own retire call. Stale fixture per T9/T14: hand-crafted owner.json with
# an ancient heartbeat under the DEFAULT TTL.
HO24="$HANDOVER_DIR/HIMMEL-856-test/next-session-24.md"
: > "$HO24"
LOCKDIR24="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-24.lock"
mkdir -p "$LOCKDIR24"
printf '{"session":"dead-session","host":"old-host","handover":"%s","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    "$HO24" > "$LOCKDIR24/owner.json"
printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t24-takeover"}\n' \
    "$THIS_HOST" "$HO24" > "$ARMS_REGISTRY"
err="$(bash "$LIB" acquire "$HO24" "session-t24" 2>&1 1>/dev/null)"
rc=$?
if [ "$rc" -eq 0 ] && grepq "$err" -i 'took over'; then
    pass "T24: acquire went through the stale-takeover path rc=0"
else
    fail "T24: expected a stale takeover (got rc=$rc: $err)"
fi
if ! grep -q 'HIMMEL-Resume-t24-takeover' "$ARMS_REGISTRY"; then
    pass "T24: takeover-path acquire consumed the record"
else
    fail "T24: takeover-path acquire did not consume ($(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
bash "$LIB" release "$HO24" "session-t24" >/dev/null 2>&1

# --- T24b: the TAKEOVER path also prints the backticked line -
# T24 only checked stderr; this checks stdout on the same stale-takeover
# branch (queue_lock_acquire's second release-token print site).
mkdir -p "$LOCKDIR24"
printf '{"session":"dead-session-2","host":"old-host","handover":"%s","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    "$HO24" > "$LOCKDIR24/owner.json"
t24b_out="$(bash "$LIB" acquire "$HO24" "session-t24b" 2>/dev/null)"
# shellcheck disable=SC2016  # backticks are a literal part of the expected output, not command substitution
if [ "$(printf '%s\n' "$t24b_out" | tail -1)" = 'release-token: `session-t24b`' ]; then
    pass "T24b: the takeover-path acquire also prints the backticked release-token line"
else
    fail "T24b: takeover-path release-token line not backticked (got: $t24b_out)"
fi
bash "$LIB" release "$HO24" "session-t24b" >/dev/null 2>&1

# --- T25: concurrent rewriters lose no record ---------------
# Two acquires on DIFFERENT handovers race the SAME arms.jsonl (one
# registry per handover root); pre-mutex, both did read-filter-rewrite-mv
# and the last mv won, losing the other's update. Modest hammer: 20 rounds,
# each with both records pending plus an untouchable bystander; after both
# acquires BOTH matching records must be consumed and the bystander must be
# the only survivor.
T25_BYSTANDER='{"host":"other-host","handover":"t25-bystander.md","fire-at":"202601010000","task-name":"HIMMEL-Resume-t25-bystander"}'
T25_BAD=""
t25_i=0
while [ "$t25_i" -lt 20 ]; do
    HOA="$HANDOVER_DIR/HIMMEL-856-test/race-a-$t25_i.md"
    HOB="$HANDOVER_DIR/HIMMEL-856-test/race-b-$t25_i.md"
    {
        printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t25-a"}\n' "$THIS_HOST" "$HOA"
        printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t25-b"}\n' "$THIS_HOST" "$HOB"
        printf '%s\n' "$T25_BYSTANDER"
    } > "$ARMS_REGISTRY"
    ( bash "$LIB" acquire "$HOA" "t25-a-$t25_i" >/dev/null 2>&1 ) &
    ( bash "$LIB" acquire "$HOB" "t25-b-$t25_i" >/dev/null 2>&1 ) &
    wait
    if [ "$(wc -l < "$ARMS_REGISTRY")" -ne 1 ] \
        || ! grep -qF "$T25_BYSTANDER" "$ARMS_REGISTRY"; then
        T25_BAD="round $t25_i: $(cat "$ARMS_REGISTRY" 2>/dev/null)"
        break
    fi
    t25_i=$((t25_i + 1))
done
if [ -z "$T25_BAD" ]; then
    pass "T25: no lost update across 20 concurrent-acquire rounds (bystander sole survivor)"
else
    fail "T25: concurrent rewrite lost an update ($T25_BAD)"
fi

# --- T26: write-failure fail-open: tmp create fails -> --
# WARN + acquire still succeeds + registry left untouched + mutex released.
# Portable trigger: source the lib in one bash so $$ is knowable, and plant
# a DIRECTORY at the exact "$reg.tmp.$$" path -- the `: >` redirection then
# fails on every platform (no chmod tricks, which don't hold on Windows).
HO26="$HANDOVER_DIR/HIMMEL-856-test/next-session-26.md"
: > "$HO26"
printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t26-failopen"}\n' \
    "$THIS_HOST" "$HO26" > "$ARMS_REGISTRY"
t26_out=$(bash -c '. "$1"; mkdir -p "$2.tmp.$$"; queue_lock_acquire "$3" "sess-t26"; rc=$?; rmdir "$2.tmp.$$" 2>/dev/null; echo "RC=$rc"' _ "$LIB" "$ARMS_REGISTRY" "$HO26" 2>&1)
# shellcheck disable=SC2016  # backticks are a literal part of the expected output, not command substitution
if grepq "$t26_out" 'RC=0' && grepq "$t26_out" 'release-token: `sess-t26`'; then
    pass "T26: acquire still succeeds when the registry rewrite cannot start"
else
    fail "T26: acquire failed on a registry write failure (out=$t26_out)"
fi
if grepq "$t26_out" 'could not rewrite the arms registry'; then
    pass "T26: loud WARN names the skipped consume"
else
    fail "T26: no WARN for the failed registry rewrite (out=$t26_out)"
fi
if grep -q 'HIMMEL-Resume-t26-failopen' "$ARMS_REGISTRY" && [ ! -d "$ARMS_REGISTRY.lock" ]; then
    pass "T26: registry untouched (record stays PENDING) and the arms mutex was released"
else
    fail "T26: registry altered or mutex leaked (reg=$(cat "$ARMS_REGISTRY" 2>/dev/null), lock-exists=$([ -d "$ARMS_REGISTRY.lock" ] && echo yes || echo no))"
fi
bash "$LIB" release "$HO26" "sess-t26" >/dev/null 2>&1
rm -f "$ARMS_REGISTRY"

# --- T27: owner-token mutex theft (live-measured) --------
# a holder whose rewrite outlives the mutex's 60s mtime
# self-expiry gets RECLAIMED by a contending writer; pre-token, the slow
# holder's blind rmdir then released the THIEF's lock (third writer
# interleaves = silent lost update). Two layers:
# (a) the mutex protocol itself: backdate the held lock dir (fixed 2020
#     stamp, always >60s old), a second acquire reclaims it, and the
#     ORIGINAL holder's release must detect the token mismatch -> WARN +
#     leave the thief's lock in place;
# (b) the full rewrite path: with the mutex owner swapped mid-rewrite, the
#     acquire must SKIP its stale mv (registry unchanged), WARN, and still
#     rc=0 (fail-open).
HO27="$HANDOVER_DIR/HIMMEL-856-test/next-session-27.md"
: > "$HO27"
t27_out=$(bash -c '
    . "$1"
    reg="$2"
    _ql_arms_mutex_acquire "$reg" || { echo "NOACQ"; exit 1; }
    orig="$_QL_ARMS_MUTEX_TOKEN"
    touch -t 202001010000 "$reg.lock"   # 70s-backdated (fixed ancient stamp)
    if _ql_arms_mutex_acquire "$reg"; then echo "RECLAIMED"; fi
    thief="$_QL_ARMS_MUTEX_TOKEN"
    _ql_arms_mutex_release "$reg" "$orig"
    echo "REL_RC=$?"
    if [ -d "$reg.lock" ] && [ "$(cat "$reg.lock/owner" 2>/dev/null)" = "$thief" ]; then
        echo "THIEF_INTACT"
    fi
    _ql_arms_mutex_release "$reg" "$thief" >/dev/null 2>&1
' _ "$LIB" "$ARMS_REGISTRY" 2>&1)
if grepq "$t27_out" 'RECLAIMED'; then
    pass "T27: 70s-backdated held mutex is reclaimed by a contender"
else
    fail "T27: backdated mutex was not reclaimed (out=$t27_out)"
fi
if grepq "$t27_out" 'REL_RC=1' \
    && grepq "$t27_out" 'reclaimed by another writer' \
    && grepq "$t27_out" 'THIEF_INTACT'; then
    pass "T27: original holder detects the theft -> WARN + skips rmdir (thief lock intact)"
else
    fail "T27: theft not detected / thief lock clobbered (out=$t27_out)"
fi
printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t27-victim"}\n' \
    "$THIS_HOST" "$HO27" > "$ARMS_REGISTRY"
# (b): stub the mutex acquire to a no-op holding a token that does NOT
# match the owner file (= the lock was reclaimed mid-rewrite) -- the mv
# must be skipped, no corruption, acquire still rc=0.
t27b_out=$(bash -c '
    . "$1"
    _ql_arms_mutex_acquire() { _QL_ARMS_MUTEX_TOKEN="orig-tok"; return 0; }
    mkdir -p "$2.lock"; printf "%s" "thief-tok" > "$2.lock/owner"
    queue_lock_acquire "$3" "sess-t27b"
    echo "RC=$?"
' _ "$LIB" "$ARMS_REGISTRY" "$HO27" 2>&1)
if grepq "$t27b_out" 'RC=0' \
    && grepq "$t27b_out" 'reclaimed by another writer' \
    && grep -q 'HIMMEL-Resume-t27-victim' "$ARMS_REGISTRY" \
    && [ "$(cat "$ARMS_REGISTRY.lock/owner" 2>/dev/null)" = "thief-tok" ]; then
    pass "T27: mid-rewrite theft skips the stale mv (no corruption) + acquire stays rc=0"
else
    fail "T27: stale mv not skipped or corruption (out=$t27b_out reg=$(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
rm -f "$ARMS_REGISTRY.lock/owner"; rmdir "$ARMS_REGISTRY.lock" 2>/dev/null
bash "$LIB" release "$HO27" "sess-t27b" >/dev/null 2>&1
rm -f "$ARMS_REGISTRY"

# --- T31: mutex staleness is RE-PROBED periodically, not just at tries==0 --
# Pre-fix, _ql_arms_mutex_acquire probed
# the held lock's mtime staleness ONLY on the first contended iteration. A
# lock that was already ~56s old when the contender started is not yet
# stale at tries==0, so the pre-fix code never re-checked and burned its
# whole ~40-iteration retry budget without reclaiming a lock that crossed
# the 60s threshold mid-wait (an immediate follow-up call reclaimed it
# instantly). The fix re-probes every 10th iteration. Backdate a HELD
# (never-renewed) lock dir's mtime to a fixed ~58s-old absolute epoch stamp
# -- `touch -d "@<epoch>"`, NOT `touch -t`, which parses local wall-clock
# and would silently apply the host's UTC offset -- and assert the acquire
# reclaims it (rc=0) within its bounded retry budget rather than timing out
# (rc=1). The 58s margin is deliberate: it must stay <60s so the PRE-FIX
# single tries==0 probe misses it (the regression this guards), yet be high
# enough that a periodic re-probe crosses 60s within the loop's ~4s sleep
# floor (40 x 0.1s) on FAST platforms too. At 56s the crossing landed AFTER
# the last re-probe (try 30, ~3s -> 59s) on fast Linux -- only slow Windows
# (~8.7s loop) caught it, so CI flaked; at 58s, try 20/30 (>=2s/3s elapsed)
# reach >=60s on every platform.
HO31="$HANDOVER_DIR/HIMMEL-856-test/next-session-31.md"
: > "$HO31"
mkdir -p "$ARMS_REGISTRY.lock"
printf '%s' "stale-holder-tok" > "$ARMS_REGISTRY.lock/owner"
t31_epoch=$(( $(date -u +%s) - 58 ))
_t_touch_at "$t31_epoch" "$ARMS_REGISTRY.lock"
t31_out=$(bash -c '
    . "$1"
    _ql_arms_mutex_acquire "$2"
    echo "RC=$?"
    echo "TOK=$_QL_ARMS_MUTEX_TOKEN"
' _ "$LIB" "$ARMS_REGISTRY" 2>&1)
if grepq "$t31_out" '^RC=0$' && grepq "$t31_out" '^TOK=pid'; then
    pass "T31: a ~58s-stale mutex is reclaimed via periodic re-probe within the retry budget"
else
    fail "T31: ~58s-stale mutex was not reclaimed within budget (out=$t31_out)"
fi
rm -f "$ARMS_REGISTRY.lock/owner" 2>/dev/null; rmdir "$ARMS_REGISTRY.lock" 2>/dev/null
rm -f "$ARMS_REGISTRY"

# --- T28: rewrite perf smoke: a 300-line registry -------
# rewrite completes in <=5s. The pre-fix grep|head|sed pipelines cost
# ~185-200ms/LINE on Windows/Git-Bash (8+ forks each), so 300 lines
# exceeded the mutex's own 60s expiry; the pure-bash _hp_json_field
# extraction is zero-fork per line. A generous 5s bound still catches any
# O(n)-forks regression.
HO28="$HANDOVER_DIR/HIMMEL-856-test/next-session-28.md"
: > "$HO28"
{
    printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t28-mine"}\n' "$THIS_HOST" "$HO28"
    t28_i=0
    while [ "$t28_i" -lt 299 ]; do
        printf '{"host":"other-host","handover":"bystander-%s.md","fire-at":"202601010000","task-name":"HIMMEL-Resume-t28-b%s"}\n' "$t28_i" "$t28_i"
        t28_i=$((t28_i + 1))
    done
} > "$ARMS_REGISTRY"
t28_start=$(date +%s)
bash "$LIB" acquire "$HO28" "session-t28" >/dev/null 2>&1
t28_elapsed=$(( $(date +%s) - t28_start ))
if [ "$t28_elapsed" -le 5 ]; then
    pass "T28: 300-line registry rewrite completed in ${t28_elapsed}s (<=5s)"
else
    fail "T28: 300-line rewrite took ${t28_elapsed}s (>5s -- O(n)-forks regression?)"
fi
if [ "$(wc -l < "$ARMS_REGISTRY")" -eq 299 ] && ! grep -q 't28-mine' "$ARMS_REGISTRY"; then
    pass "T28: all 299 bystanders survive, the matching record was consumed"
else
    fail "T28: registry wrong after big rewrite ($(wc -l < "$ARMS_REGISTRY") lines)"
fi
bash "$LIB" release "$HO28" "session-t28" >/dev/null 2>&1
rm -f "$ARMS_REGISTRY"

# --- T28b: SAME-HOST legacy rewrite against the real mutex lease -----------
# T28 above measures the fork-FREE path only: its 299 bystanders are
# other-host, and queue-lock.sh calls _hp_arms_record_matches_path exclusively
# for rows whose host matches this one, so those bystanders never reach the
# matcher at all. The expensive path is same-host legacy rows: each one that
# does not match exactly falls through to the canonical-migration fallback,
# which spends a command substitution on _arm_registry_identity_path, and that
# forks realpath plus cygpath/tr on Windows -- per record, INSIDE the arms
# mutex. Blowing the mutex lease is not a slow test, it is a discarded rewrite:
# the arm stays pending-but-unregistered, or a fired record never clears.
#
# So this case is deliberately pinned to the LEASE, not to an ambition. It ALWAYS prints the measurement, WARNs at the
# halfway mark so a slow drift is visible before it bites, and FAILs only when
# the rewrite approaches the lease itself -- the point at which the behaviour
# under test genuinely breaks. That is why a wall-clock bound is legitimate
# here and is not a second T28: crossing it IS the failure
# mode, and the budget is an order of magnitude above the noise.
t28b_lease=$(sed -n 's/^_QL_ARMS_MUTEX_STALE_SECS=\([0-9][0-9]*\).*/\1/p' "$LIB" | head -1)
if [ -z "$t28b_lease" ]; then
    fail "T28b: cannot read _QL_ARMS_MUTEX_STALE_SECS from $LIB -- the lease constant moved or was renamed; re-point this test at it"
else
    HO28B="$HANDOVER_DIR/HIMMEL-856-test/next-session-28b.md"
    : > "$HO28B"
    {
        printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t28b-mine"}\n' "$THIS_HOST" "$HO28B"
        t28b_i=0
        while [ "$t28b_i" -lt 299 ]; do
            # SAME host, legacy shape (no handover-key) -> every one of these
            # reaches the canonicalizing fallback.
            printf '{"host":"%s","handover":"%s/bystander-%s.md","fire-at":"202601010000","task-name":"HIMMEL-Resume-t28b-b%s"}\n' "$THIS_HOST" "$HANDOVER_DIR" "$t28b_i" "$t28b_i"
            t28b_i=$((t28b_i + 1))
        done
    } > "$ARMS_REGISTRY"
    t28b_start=$(date +%s)
    bash "$LIB" acquire "$HO28B" "session-t28b" >/dev/null 2>&1
    t28b_elapsed=$(( $(date +%s) - t28b_start ))
    t28b_warn=$(( t28b_lease / 2 ))
    echo "MEASURE T28b: 300-row SAME-HOST legacy rewrite took ${t28b_elapsed}s (mutex lease ${t28b_lease}s, warn >${t28b_warn}s)"
    if [ "$t28b_elapsed" -ge "$t28b_lease" ]; then
        fail "T28b: same-host legacy rewrite took ${t28b_elapsed}s, at/over the ${t28b_lease}s mutex lease -- the rewrite can be discarded and an arm left pending-but-unregistered"
    else
        if [ "$t28b_elapsed" -gt "$t28b_warn" ]; then
            echo "WARN T28b: ${t28b_elapsed}s is past half the ${t28b_lease}s lease -- per-record forking is trending toward the lease; see the hoist/memoize follow-up"
        fi
        pass "T28b: same-host legacy rewrite stayed under the ${t28b_lease}s mutex lease (${t28b_elapsed}s)"
    fi
    if [ "$(wc -l < "$ARMS_REGISTRY")" -eq 299 ] && ! grep -q 't28b-mine' "$ARMS_REGISTRY"; then
        pass "T28b: all 299 same-host bystanders survive, the matching record was consumed"
    else
        fail "T28b: registry wrong after same-host rewrite ($(wc -l < "$ARMS_REGISTRY") lines)"
    fi
    bash "$LIB" release "$HO28B" "session-t28b" >/dev/null 2>&1
    rm -f "$ARMS_REGISTRY"
fi

# --- T29: escaped-quote + backslash values round-trip (the -------
# parity-aware _hp_json_field replaces the earlier extractor whose values
# mis-truncated at an escaped quote -- macOS/Linux paths may legally
# contain double quotes). Unit round-trip via the shared lib, then the
# real acquire flow consumes a record whose handover value carries \" and
# backslash runs.
t29_out=$(bash -c '
    . "$1"
    raw="we/ird \"quoted\" \\path\\with\\\\runs"
    _hp_json_escape "$raw"; esc="$_HP_ESC"
    line="{\"host\":\"h\",\"handover\":\"$esc\",\"task-name\":\"t\"}"
    _hp_json_field "$line" handover
    [ "$_HP_FIELD" = "$esc" ] && echo "ROUNDTRIP_OK"
    _hp_json_field "$line" task-name
    [ "$_HP_FIELD" = "t" ] && echo "NEXT_FIELD_OK"
' _ "$SCRIPT_DIR/../lib/handover-path.sh" 2>&1)
if grepq "$t29_out" 'ROUNDTRIP_OK' && grepq "$t29_out" 'NEXT_FIELD_OK'; then
    pass "T29: escaped-quote + backslash value round-trips through escape->extract"
else
    fail "T29: escaped-quote round-trip broken (out=$t29_out)"
fi
HO29='dir/we ird "quoted" \name-29.md'
t29_esc=$(bash -c '. "$1"; _hp_json_escape "$2"; printf "%s" "$_HP_ESC"' _ "$SCRIPT_DIR/../lib/handover-path.sh" "$HO29")
printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t29-quoted"}\n' \
    "$THIS_HOST" "$t29_esc" > "$ARMS_REGISTRY"
bash "$LIB" acquire "$HO29" "session-t29" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ] && ! grep -q 'HIMMEL-Resume-t29-quoted' "$ARMS_REGISTRY"; then
    pass "T29: acquire consumes a record whose path value carries quotes + backslashes"
else
    fail "T29: quoted-path record not consumed (rc=$rc reg=$(cat "$ARMS_REGISTRY" 2>/dev/null))"
fi
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$HO29" >/dev/null 2>&1
rm -f "$ARMS_REGISTRY"

# --- T32: takeover-claim mkdir co-winner loses the owner-file arbiter -----
# Simulate uutils returning rc=0 after another taker already created and
# branded the same claim. The loser must not remove the winner's claim or
# advance far enough to destroy the stale lock generation.
HO32="$HANDOVER_DIR/HIMMEL-856-test/next-session-32.md"
: > "$HO32"
LOCKDIR32="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-32.lock"
mkdir -p "$LOCKDIR32"
printf '{"session":"dead-session","host":"old-host","handover":"%s","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    "$HO32" > "$LOCKDIR32/owner.json"
t32_out=$(bash -c '
    . "$1"
    lockdir="$2"
    claim="${lockdir}.claim"
    mkdir() {
        if [ "${1:-}" = "$claim" ]; then
            command mkdir -p "$claim"
            printf "%s" "winner-claim" > "$claim/owner"
            return 0
        fi
        command mkdir "$@"
    }
    queue_lock_acquire "$3" "loser-claim" >/dev/null 2>&1
    echo "RC=$?"
    echo "CLAIM_OWNER=$(cat "$claim/owner" 2>/dev/null)"
    echo "LOCK_OWNER=$(cat "$lockdir/owner.json" 2>/dev/null)"
' _ "$LIB" "$LOCKDIR32" "$HO32" 2>&1)
if grepq "$t32_out" '^RC=2$' \
    && grepq "$t32_out" '^CLAIM_OWNER=winner-claim$' \
    && grepq "$t32_out" 'LOCK_OWNER=.*"session":"dead-session"'; then
    pass "T32: claim-arbiter loser leaves winner claim + stale generation intact"
else
    fail "T32: claim-arbiter loser damaged winner state (out=$t32_out)"
fi
rm -rf "$LOCKDIR32" "${LOCKDIR32}.claim"

# --- T33: post-rm lockdir mkdir co-winner loses owner-file arbiter --------
# The first lockdir mkdir sees the stale fixture. On the post-rm mkdir,
# simulate a concurrent fresh winner plus uutils' false rc=0 for this loser.
# The loser must preserve both the winner's arbiter and owner.json.
HO33="$HANDOVER_DIR/HIMMEL-856-test/next-session-33.md"
: > "$HO33"
LOCKDIR33="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-33.lock"
mkdir -p "$LOCKDIR33"
printf '{"session":"dead-session","host":"old-host","handover":"%s","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    "$HO33" > "$LOCKDIR33/owner.json"
t33_out=$(bash -c '
    . "$1"
    lockdir="$2"
    ho="$3"
    lockdir_mkdir_count=0
    mkdir() {
        if [ "${1:-}" = "$lockdir" ]; then
            lockdir_mkdir_count=$((lockdir_mkdir_count + 1))
            if [ "$lockdir_mkdir_count" -eq 2 ]; then
                command mkdir -p "$lockdir"
                printf "%s" "winner-reacquire" > "$lockdir/owner"
                printf "{\"session\":\"winner-reacquire\",\"host\":\"winner-host\",\"handover\":\"%s\",\"started\":\"2026-01-01T00:00:00Z\",\"heartbeat\":\"2026-01-01T00:00:00Z\"}\n" "$ho" > "$lockdir/owner.json"
                return 0
            fi
        fi
        command mkdir "$@"
    }
    queue_lock_acquire "$ho" "loser-reacquire" >/dev/null 2>&1
    echo "RC=$?"
    echo "ARBITER=$(cat "$lockdir/owner" 2>/dev/null)"
    echo "LOCK_OWNER=$(cat "$lockdir/owner.json" 2>/dev/null)"
    [ -e "${lockdir}.claim" ] && echo "CLAIM_LEFT=yes" || echo "CLAIM_LEFT=no"
' _ "$LIB" "$LOCKDIR33" "$HO33" 2>&1)
if grepq "$t33_out" '^RC=2$' \
    && grepq "$t33_out" '^ARBITER=winner-reacquire$' \
    && grepq "$t33_out" 'LOCK_OWNER=.*"session":"winner-reacquire"' \
    && grepq "$t33_out" '^CLAIM_LEFT=no$'; then
    pass "T33: post-rm arbiter loser leaves winner lock intact + drops own claim"
else
    fail "T33: post-rm arbiter loser damaged winner state (out=$t33_out)"
fi
rm -rf "$LOCKDIR33" "${LOCKDIR33}.claim"

# --- T34: consume path survives a pre-identity handover-path.sh ---------
# queue-lock.sh's fallbacks must let `acquire` survive a partially-deployed
# library that still exports handover_root + JSON helpers but deliberately
# lacks the identity + matcher. The test-owned fixture pins that
# property; deriving it from main would silently stop testing skew after merge.
FAKE_QL="$TMPDIR_ROOT/fake-ql-pre1344"
PRE_1344_LIB="$SCRIPT_DIR/fixtures/handover-path-pre-himmel-1344.sh"
mkdir -p "$FAKE_QL/handover" "$FAKE_QL/lib"
cp "$SCRIPT_DIR/queue-lock.sh" "$FAKE_QL/handover/queue-lock.sh"
cp "$SCRIPT_DIR/../lib/py-armor.sh" "$FAKE_QL/lib/py-armor.sh"
cp "$SCRIPT_DIR/../lib/prim.sh" "$FAKE_QL/lib/prim.sh"
if cp "$PRE_1344_LIB" "$FAKE_QL/lib/handover-path.sh" \
    && ! grep -q '^_arm_registry_identity_path()' "$FAKE_QL/lib/handover-path.sh" \
    && ! grep -q '^_hp_arms_record_matches_path()' "$FAKE_QL/lib/handover-path.sh"; then
    HO34="$HANDOVER_DIR/HIMMEL-856-test/next-session-34.md"
    : > "$HO34"
    printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t34"}\n' \
        "$THIS_HOST" "$HO34" > "$ARMS_REGISTRY"
    err="$(bash "$FAKE_QL/handover/queue-lock.sh" acquire "$HO34" "session-t34" 2>&1 1>/dev/null)"
    rc=$?
    if [ "$rc" -eq 0 ]; then
        pass "T34: acquire against a pre-1344 handover-path.sh does not abort"
    else
        fail "T34: acquire against a pre-1344 handover-path.sh aborted (rc=$rc: $err)"
    fi
    bash "$FAKE_QL/handover/queue-lock.sh" release "$HO34" "session-t34" >/dev/null 2>&1
else
    fail "T34: pre-1344 fixture missing or unexpectedly defines HIMMEL-1344 helpers"
fi
rm -f "$ARMS_REGISTRY"


# --- T35: close-evidence emit fires on a real release, NEVER on a force ----
# `_ql_emit_close_evidence` declares THIS session closable so
# flow-exporter.ts can drop it from session_dead_total. Two invariants, and
# the NEGATIVE one is the load-bearing half: a force-release is a stranger
# cleaning up someone else's stranded lock, so emitting there would key a
# close row to the CLEANER's still-live session and permanently exempt it
# from the gauge -- a false negative in the very alert this reconciler
# fixes. Nothing else guards that, and it is a one-line "helpful" edit away
# from regressing. `bun` is stubbed via a PATH shim script (NOT a shell
# function -- the real call is wrapped in `timeout` when present,
# and `timeout` execs its command directly, so a shell function defined in
# the same process is invisible to it; a PATH-resolvable executable is not)
# so the probe records the call without ever spawning the real writer or
# touching a ledger, whichever branch `_ql_emit_close_evidence` takes.
HO35="$HANDOVER_DIR/HIMMEL-856-test/next-session-35.md"
: > "$HO35"
T35_PROBE="$TMPDIR_ROOT/t35-emit-probe"
T35_BIN="$TMPDIR_ROOT/t35-bin"
mkdir -p "$T35_BIN"
cat > "$T35_BIN/bun" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$T35_PROBE_FILE"
EOF
chmod +x "$T35_BIN/bun"
t35_out=$(bash -c '
    . "$1"
    ho="$2"
    probe="$3"
    bindir="$4"
    export PATH="$bindir:$PATH"
    export T35_PROBE_FILE="$probe"
    queue_lock_acquire "$ho" "session-t35" >/dev/null 2>&1
    queue_lock_release "$ho" "session-t35" >/dev/null 2>&1
    echo "NORMAL_RC=$?"
    echo "NORMAL_EMITS=$( [ -f "$probe" ] && wc -l < "$probe" | tr -d " " || echo 0 )"
    echo "NORMAL_ARGS=$(cat "$probe" 2>/dev/null)"
    rm -f "$probe"
    queue_lock_acquire "$ho" "session-t35b" >/dev/null 2>&1
    QUEUE_LOCK_FORCE_RELEASE=1 queue_lock_release "$ho" >/dev/null 2>&1
    echo "FORCE_RC=$?"
    echo "FORCE_EMITS=$( [ -f "$probe" ] && wc -l < "$probe" | tr -d " " || echo 0 )"
' _ "$LIB" "$HO35" "$T35_PROBE" "$T35_BIN" 2>&1)
if grepq "$t35_out" '^NORMAL_RC=0$' \
    && grepq "$t35_out" '^NORMAL_EMITS=1$' \
    && grepq "$t35_out" '^NORMAL_ARGS=.*session-close --evidence queue_lock_release' \
    && grepq "$t35_out" '^FORCE_RC=0$' \
    && grepq "$t35_out" '^FORCE_EMITS=0$'; then
    pass "T35: close evidence emitted on token release, never on force-release"
else
    fail "T35: close-evidence emit contract broken (out=$t35_out)"
fi
rm -f "$T35_PROBE"
rm -rf "$T35_BIN"

# --- T36: idle-warn "possibly stuck on a prompt" -------------
# A FRESH lock (age < ttl) whose heartbeat exceeds QUEUE_LOCK_IDLE_WARN_SECONDS
# (default 2700s) warns distinctly from the half-TTL AGING warning (T18) --
# the idle-warn threshold is meant to catch a hung interactive-permission
# prompt within minutes, well before the hours-scale TTL/aging thresholds
# would say anything.
HO36="$HANDOVER_DIR/HIMMEL-856-test/next-session-36.md"
: > "$HO36"
LOCKDIR36="$HANDOVER_DIR/.locks/queue/HIMMEL-856-test__next-session-36.lock"
mkdir -p "$LOCKDIR36"
t36_hb=$(_t_date_at "$(( $(date -u +%s) - 3000 ))" +%Y-%m-%dT%H:%M:%SZ)
printf '{"session":"idler","host":"h","handover":"%s","started":"%s","heartbeat":"%s"}\n' \
    "$HO36" "$t36_hb" "$t36_hb" > "$LOCKDIR36/owner.json"
# age ~3000s: past the default 2700s idle-warn but far short of the default
# 21600s TTL (half=10800s), so idle-warn fires and AGING must not.
err=$(bash "$LIB" status "$HO36" 2>&1 1>/dev/null)
rc=$?
if [ "$rc" -eq 11 ] && grepq "$err" -i 'possibly stuck on a prompt' && ! grepq "$err" -i 'AGING'; then
    pass "T36: FRESH lock past idle-warn (default 2700s) warns 'possibly stuck on a prompt', not AGING"
else
    fail "T36: idle-warn warning (got rc=$rc err=$err)"
fi
# QUEUE_LOCK_IDLE_WARN_SECONDS override: raising the threshold above the
# observed age must silence the warning.
err=$(QUEUE_LOCK_IDLE_WARN_SECONDS=9000 bash "$LIB" status "$HO36" 2>&1 1>/dev/null)
rc=$?
if [ "$rc" -eq 11 ] && ! grepq "$err" -i 'possibly stuck on a prompt'; then
    pass "T36: QUEUE_LOCK_IDLE_WARN_SECONDS override raises the threshold (no warning below it)"
else
    fail "T36: idle-warn override (got rc=$rc err=$err)"
fi
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$HO36" >/dev/null 2>&1

# --- T37: sweep with no locks at all -> rc=0, explicit "no held locks" ----
# A fresh handover root under its own mktemp dir, never
# touching the real ~/.himmel / ~/.claude state -- verify the resolved root
# is actually this fixture before asserting on it (this suite has clobbered
# real user state before by leaving an env var empty).
SWEEP_ROOT="$TMPDIR_ROOT/sweep-root"
mkdir -p "$SWEEP_ROOT"
resolved_root=$(HANDOVER_DIR="$SWEEP_ROOT" bash -c '. "$1"; handover_root_ensure' _ "$SCRIPT_DIR/../lib/handover-path.sh")
if [ "$resolved_root" = "$SWEEP_ROOT" ]; then
    pass "T37: fixture root actually resolves as the handover root (not real state)"
else
    fail "T37: handover_root_ensure resolved '$resolved_root', expected '$SWEEP_ROOT' -- refusing to proceed with sweep fixtures"
fi
out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '^sweep: no held locks$'; then
    pass "T37: sweep with no locks at all -> rc=0, explicit no-held-locks line"
else
    fail "T37: sweep with no locks (got rc=$rc out=$out)"
fi

# --- T38: sweep with a FRESH lock -> present, NOT flagged -------------------
SWEEP_QDIR="$SWEEP_ROOT/.locks/queue"
mkdir -p "$SWEEP_QDIR"
FRESH_SLUG="HIMMEL-2369-test__fresh"
FRESH_LOCKDIR="$SWEEP_QDIR/$FRESH_SLUG.lock"
mkdir -p "$FRESH_LOCKDIR"
fresh_hb="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '{"session":"sweep-fresh","host":"h","handover":"fresh.md","started":"%s","heartbeat":"%s"}\n' \
    "$fresh_hb" "$fresh_hb" > "$FRESH_LOCKDIR/owner.json"
out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ -n "$out" ] && grepq "$out" "$FRESH_SLUG"; then
    pass "T38: positive control -- sweep output is non-empty and names the fresh fixture slug"
else
    fail "T38: sweep output missing/empty, or missing the fresh slug (out=$out)"
fi
if [ "$rc" -eq 0 ] && grepq "$out" "slug=$FRESH_SLUG session=sweep-fresh host=h" && ! grepq "$out" "$FRESH_SLUG.*IDLE-HELD"; then
    pass "T38: FRESH lock present in sweep output, NOT flagged, rc=0"
else
    fail "T38: FRESH lock should be present + unflagged, rc=0 (got rc=$rc out=$out)"
fi
rm -rf "$FRESH_LOCKDIR"

# --- T39: sweep with an OLD lock -> flagged IDLE-HELD?, rc=20 --------------
OLD_SLUG="HIMMEL-2369-test__old"
OLD_LOCKDIR="$SWEEP_QDIR/$OLD_SLUG.lock"
mkdir -p "$OLD_LOCKDIR"
# Fixed ancient literal (same convention as T9/T14/T18/T24/T32/T33 -- NOT
# `date -d`, which is GNU-only and breaks on BSD/macOS). The sweep
# has no half-TTL AGING check to disambiguate from (unlike T36), so an
# ancient fixed date is unambiguous: it is well past the idle-warn threshold
# and needs no date arithmetic at all.
printf '{"session":"sweep-old","host":"h","handover":"old.md","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    > "$OLD_LOCKDIR/owner.json"
out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ "$rc" -eq 20 ] && grepq "$out" "slug=$OLD_SLUG session=sweep-old host=h" && grepq "$out" "$OLD_SLUG.*IDLE-HELD"; then
    pass "T39: OLD lock (heartbeat past idle-warn threshold) flagged IDLE-HELD?, rc=20"
else
    fail "T39: OLD lock should be flagged, rc=20 (got rc=$rc out=$out)"
fi

# --- T40: fresh + old together -- BOTH lines appear, flagged one does not --
# suppress the other (the load-bearing property: exactly the check that
# proves a flagged lock does not hide its siblings).
mkdir -p "$FRESH_LOCKDIR"
printf '{"session":"sweep-fresh","host":"h","handover":"fresh.md","started":"%s","heartbeat":"%s"}\n' \
    "$fresh_hb" "$fresh_hb" > "$FRESH_LOCKDIR/owner.json"
out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ "$rc" -eq 20 ]; then
    pass "T40: fresh+old together -> rc=20 (at least one flagged)"
else
    fail "T40: fresh+old together should be rc=20 (got $rc)"
fi
if grepq "$out" "slug=$FRESH_SLUG.*status=OK" && grepq "$out" "slug=$OLD_SLUG.*status=IDLE-HELD"; then
    pass "T40: BOTH lines present -- flagged lock does not suppress the unflagged one"
else
    fail "T40: expected both a status=OK fresh line and an IDLE-HELD old line (out=$out)"
fi

# --- T41: negative control -- a very high QUEUE_LOCK_IDLE_WARN_SECONDS -----
# un-flags the OLD lock and drops the exit code to 0, proving the flag
# tracks the knob rather than being hardcoded (mirrors T36's override check).
# OLD_LOCKDIR's heartbeat is the fixed "2020-01-01T00:00:00Z" literal (its
# age is ~2e8s and growing every year this suite runs), so the override
# must clear that, not just a few thousand seconds -- 999999999s (~31.7yr)
# comfortably outlives it.
out="$(HANDOVER_DIR="$SWEEP_ROOT" QUEUE_LOCK_IDLE_WARN_SECONDS=999999999 bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" 'IDLE-HELD'; then
    pass "T41: negative control -- QUEUE_LOCK_IDLE_WARN_SECONDS raised above every age -> nothing flagged, rc=0"
else
    fail "T41: negative control failed (got rc=$rc out=$out)"
fi
rm -rf "$FRESH_LOCKDIR" "$OLD_LOCKDIR"

# --- T42: corrupt locks (missing owner.json, and garbage content) are ------
# reported on their own line rather than skipped silently, and do not abort
# the sweep -- a fresh sibling lock still appears.
CORRUPT1_SLUG="HIMMEL-2369-test__corrupt-missing"
CORRUPT1_LOCKDIR="$SWEEP_QDIR/$CORRUPT1_SLUG.lock"
mkdir -p "$CORRUPT1_LOCKDIR"   # no owner.json at all
# Backdate past _QL_SWEEP_CORRUPT_GRACE_SECS: a FRESHLY-created missing-owner dir is now INDETERMINATE, not
# CORRUPT (see T44) -- this fixture needs to be a genuinely OLD miss to
# still exercise the CORRUPT path T42 is about.
t42_grace=$(sed -n 's/^_QL_SWEEP_CORRUPT_GRACE_SECS=\([0-9][0-9]*\).*/\1/p' "$LIB" | head -1)
_t_touch_at "$(( $(date -u +%s) - ${t42_grace:-5} - 60 ))" "$CORRUPT1_LOCKDIR"
CORRUPT2_SLUG="HIMMEL-2369-test__corrupt-garbage"
CORRUPT2_LOCKDIR="$SWEEP_QDIR/$CORRUPT2_SLUG.lock"
mkdir -p "$CORRUPT2_LOCKDIR"
printf 'not json at all' > "$CORRUPT2_LOCKDIR/owner.json"
mkdir -p "$FRESH_LOCKDIR"
printf '{"session":"sweep-fresh","host":"h","handover":"fresh.md","started":"%s","heartbeat":"%s"}\n' \
    "$fresh_hb" "$fresh_hb" > "$FRESH_LOCKDIR/owner.json"
out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
rc=$?
if grepq "$out" "slug=$CORRUPT1_SLUG.*CORRUPT" && grepq "$out" "slug=$CORRUPT2_SLUG.*CORRUPT"; then
    pass "T42: both a missing-owner.json lock and a garbage-content lock are reported CORRUPT"
else
    fail "T42: corrupt locks not both reported (out=$out)"
fi
if grepq "$out" "slug=$FRESH_SLUG.*status=OK"; then
    pass "T42: a corrupt lock does not abort the sweep -- the fresh sibling still appears"
else
    fail "T42: fresh sibling missing from sweep output after corrupt locks were present (out=$out)"
fi
if [ "$rc" -eq 20 ]; then
    pass "T42: at least one CORRUPT lock -> rc=20 (corrupt counts as flagged, same fail-closed posture as the single-queue status path)"
else
    fail "T42: expected rc=20 with corrupt locks present (got $rc)"
fi
rm -rf "$CORRUPT1_LOCKDIR" "$CORRUPT2_LOCKDIR" "$FRESH_LOCKDIR"

# --- T43: a partially-parseable owner is NOT healthy just because one -----
# field survived: the CORRUPT check only
# trips when session/host/heartbeat are ALL empty, so an owner.json missing
# just its heartbeat -- or one where the heartbeat is present but garbage --
# used to fall through to status=OK age=unknown, a clean-looking verdict for
# a lock this sweep could not actually assess. Both shapes must now be
# FLAGGED (status=UNKNOWN) and the sweep must exit 20, never 0.
SESSIONONLY_SLUG="HIMMEL-2369-test__session-only"
SESSIONONLY_LOCKDIR="$SWEEP_QDIR/$SESSIONONLY_SLUG.lock"
mkdir -p "$SESSIONONLY_LOCKDIR"
printf '{"session":"sweep-sessiononly"}\n' > "$SESSIONONLY_LOCKDIR/owner.json"
out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ "$rc" -eq 20 ] && grepq "$out" "slug=$SESSIONONLY_SLUG.*status=UNKNOWN"; then
    pass "T43: owner.json retaining ONLY session (no heartbeat at all) is flagged UNKNOWN, rc=20"
else
    fail "T43: session-only owner should be flagged UNKNOWN, rc=20 (got rc=$rc out=$out)"
fi
rm -rf "$SESSIONONLY_LOCKDIR"

BADHB_SLUG="HIMMEL-2369-test__heartbeat-unparsable"
BADHB_LOCKDIR="$SWEEP_QDIR/$BADHB_SLUG.lock"
mkdir -p "$BADHB_LOCKDIR"
printf '{"heartbeat":"not-a-real-timestamp"}\n' > "$BADHB_LOCKDIR/owner.json"
out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ "$rc" -eq 20 ] && grepq "$out" "slug=$BADHB_SLUG.*status=UNKNOWN"; then
    pass "T43: owner.json retaining ONLY an unparsable heartbeat is flagged UNKNOWN, rc=20"
else
    fail "T43: unparsable-heartbeat-only owner should be flagged UNKNOWN, rc=20 (got rc=$rc out=$out)"
fi
rm -rf "$BADHB_LOCKDIR"

# Negative control MUST still pass unchanged: a genuinely healthy old lock
# (parseable heartbeat, just old) stays unflagged under a high threshold --
# proving the fix is "fail-closed on unassessable", not "flag
# everything".
mkdir -p "$OLD_LOCKDIR"
printf '{"session":"sweep-old","host":"h","handover":"old.md","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    > "$OLD_LOCKDIR/owner.json"
out="$(HANDOVER_DIR="$SWEEP_ROOT" QUEUE_LOCK_IDLE_WARN_SECONDS=999999999 bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" 'IDLE-HELD' && ! grepq "$out" 'UNKNOWN' && ! grepq "$out" 'CORRUPT'; then
    pass "T43: negative control still holds -- a genuinely healthy old (but parseable) lock stays unflagged under a raised threshold"
else
    fail "T43: negative control regressed -- a parseable old lock should stay unflagged (got rc=$rc out=$out)"
fi
rm -rf "$OLD_LOCKDIR"

# --- T44: sweep race window -- missing owner.json is NOT always CORRUPT ----
# acquire creates the lock DIR then
# writes owner.json a moment later; a sweep landing in that routine,
# sub-second window must not cry wolf on a healthy in-flight acquire. The
# discriminator is the lock dir's own mtime (py_armor_mtime) -- an empirical
# precheck confirms it actually reports a fresh dir as fresh on THIS box
# first (mirrors last round's live `date -d` check), before trusting the
# sweep's own use of it. A dir younger than _QL_SWEEP_CORRUPT_GRACE_SECS
# reads INDETERMINATE and does not flag; a dir older than it still reads
# CORRUPT and still flags -- fail-closed for genuine corruption is
# unchanged.
T44_GRACE=$(sed -n 's/^_QL_SWEEP_CORRUPT_GRACE_SECS=\([0-9][0-9]*\).*/\1/p' "$LIB" | head -1)
if [ -z "$T44_GRACE" ]; then
    fail "T44: cannot read _QL_SWEEP_CORRUPT_GRACE_SECS from $LIB -- the grace constant moved or was renamed; re-point this test at it"
else
    T44_PROBE_DIR="$TMPDIR_ROOT/t44-mtime-probe"
    mkdir -p "$T44_PROBE_DIR"
    t44_probe_mtime=$(bash -c '. "$1"; py_armor_mtime "$2"' _ "$SCRIPT_DIR/../lib/py-armor.sh" "$T44_PROBE_DIR")
    t44_probe_age=-1
    [ -n "$t44_probe_mtime" ] && t44_probe_age=$(( $(date -u +%s) - t44_probe_mtime ))
    if [ "$t44_probe_age" -ge 0 ] && [ "$t44_probe_age" -lt "$T44_GRACE" ]; then
        pass "T44: py_armor_mtime precheck -- a freshly-created dir reports as fresh on this box (age=${t44_probe_age}s)"
    else
        fail "T44: py_armor_mtime precheck failed (mtime=$t44_probe_mtime age=$t44_probe_age) -- the age mechanism this fix relies on may not behave as expected here"
    fi

    YOUNG_SLUG="HIMMEL-2369-test__missing-owner-young"
    YOUNG_LOCKDIR="$SWEEP_QDIR/$YOUNG_SLUG.lock"
    mkdir -p "$YOUNG_LOCKDIR"   # freshly created, NO owner.json -- simulates acquire mid-flight
    out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
    rc=$?
    if grepq "$out" "slug=$YOUNG_SLUG.*status=INDETERMINATE" && ! grepq "$out" "slug=$YOUNG_SLUG.*CORRUPT"; then
        pass "T44: a YOUNG lock dir with no owner.json yet is INDETERMINATE, not CORRUPT"
    else
        fail "T44: young missing-owner lock should be INDETERMINATE (got rc=$rc out=$out)"
    fi
    if [ "$rc" -eq 0 ]; then
        pass "T44: a lone INDETERMINATE lock does not flag the sweep (rc=0)"
    else
        fail "T44: INDETERMINATE alone should not raise rc (got rc=$rc)"
    fi
    rm -rf "$YOUNG_LOCKDIR"

    OLDMISS_SLUG="HIMMEL-2369-test__missing-owner-old"
    OLDMISS_LOCKDIR="$SWEEP_QDIR/$OLDMISS_SLUG.lock"
    mkdir -p "$OLDMISS_LOCKDIR"
    # touch -d "@<epoch>" (NOT `date -d` arithmetic on a heartbeat string --
    # this is the SAME idiom T31 already uses to backdate
    # a lock dir's mtime, proven to work on this box).
    t44_old_epoch=$(( $(date -u +%s) - T44_GRACE - 60 ))
    _t_touch_at "$t44_old_epoch" "$OLDMISS_LOCKDIR"
    out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
    rc=$?
    if [ "$rc" -eq 20 ] && grepq "$out" "slug=$OLDMISS_SLUG.*status=CORRUPT"; then
        pass "T44: an OLD lock dir with no owner.json (past the grace window) is still CORRUPT, rc=20"
    else
        fail "T44: old missing-owner lock should stay CORRUPT + rc=20 (got rc=$rc out=$out)"
    fi
    rm -rf "$OLDMISS_LOCKDIR"
fi

# --- T45: sweep output escaping ----------
# slug/session/host are filesystem- or owner-controlled; a raw space or a
# literal embedded newline in a value must not forge or split the
# documented one-record-per-line contract. Every line the sweep prints
# starts with "slug=", so if a newline split a record, the total line
# count would exceed the count of "slug="-prefixed lines.
SPACE_SLUG="HIMMEL-2369-test__esc-space"
SPACE_LOCKDIR="$SWEEP_QDIR/$SPACE_SLUG.lock"
mkdir -p "$SPACE_LOCKDIR"
esc_hb="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '{"session":"bad session","host":"h","handover":"x.md","started":"%s","heartbeat":"%s"}\n' \
    "$esc_hb" "$esc_hb" > "$SPACE_LOCKDIR/owner.json"

NL_SLUG="HIMMEL-2369-test__esc-newline"
NL_LOCKDIR="$SWEEP_QDIR/$NL_SLUG.lock"
mkdir -p "$NL_LOCKDIR"
printf '{"session":"bad\nsession","host":"h","handover":"x.md","started":"%s","heartbeat":"%s"}\n' \
    "$esc_hb" "$esc_hb" > "$NL_LOCKDIR/owner.json"

out="$(HANDOVER_DIR="$SWEEP_ROOT" bash "$LIB" status --sweep 2>&1)"
t45_lines=$(printf '%s\n' "$out" | wc -l)
t45_slug_lines=$(printf '%s\n' "$out" | grep -c '^slug=')
if [ "$t45_lines" -eq "$t45_slug_lines" ]; then
    pass "T45: every line of sweep output is a slug= record -- no stray line from an embedded space/newline"
else
    fail "T45: sweep output has a non-slug= line (space/newline forged or split a record): $out"
fi
if grepq "$out" "slug=$SPACE_SLUG session=bad_session " && grepq "$out" "slug=$NL_SLUG session=bad_session "; then
    pass "T45: a raw space and a raw embedded newline in session are both folded, not passed through raw"
else
    fail "T45: escaping did not neutralize the space/newline session values (out=$out)"
fi
rm -rf "$SPACE_LOCKDIR" "$NL_LOCKDIR"

# --- T46-T52: cross-root release/heartbeat --------------------
# Six workers on 2026-09-09 wrapped with `release <doc> <token>` reporting
# nothing held (rc=0) while the lock they had acquired stayed HELD: the
# acquire ran with HANDOVER_DIR exported, the release at wrap was issued
# from the worker's WORKTREE cwd WITHOUT it, handover_root then resolved that
# repo's inline handovers/ instead, and the lookup missed a root it never
# looked in. T46b is that reproduction -- RED against the pre-fix script.
X_STATE="$TMPDIR_ROOT/2861-state"          # the state repo holding the real root
mkdir -p "$X_STATE/handovers/yotamleo/himmel"
X_ROOT="$(cd "$X_STATE/handovers" && pwd)" # the root the acquire runs under
X_DOC="$X_ROOT/yotamleo/himmel/HIMMEL-2861-legN114-RESUME.md"
: > "$X_DOC"
X_LOCKDIR="$X_ROOT/.locks/queue/yotamleo__himmel__HIMMEL-2861-legN114-RESUME.lock"

# The worker's worktree: its OWN inline handovers/ is what handover_root
# resolves to once HANDOVER_DIR is gone.
X_WT="$TMPDIR_ROOT/2861-worktree"
mkdir -p "$X_WT/handovers"
git -C "$X_WT" init -q >/dev/null 2>&1

# Registries: one naming the state repo (so the fallback has a candidate),
# one naming nobody (the negative control). HANDOVER_REGISTRY keeps both
# hermetic -- the real $HOME registry is never read.
X_REG="$TMPDIR_ROOT/2861-registry.json"
printf '{"repos":{"state":{"path":"%s","user":"yotamleo","branch_prefix":"handover/"}}}\n' \
    "$X_STATE" > "$X_REG"
X_REG_EMPTY="$TMPDIR_ROOT/2861-registry-empty.json"
printf '{"repos":{}}\n' > "$X_REG_EMPTY"

# release/heartbeat exactly as a worker issues them at wrap: from the worktree
# cwd, HANDOVER_DIR gone, token in hand.
x_from_worktree() {
    (
        cd "$X_WT" || exit 9
        unset HANDOVER_DIR
        HANDOVER_REGISTRY="$1" bash "$LIB" "$2" "$X_DOC" "$3" 2>&1
    )
}

x_tok="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" acquire "$X_DOC" "legN114" 2>/dev/null \
    | sed -n 's/^release-token: //p')"
x_tok="$(_tq_bare_token "$x_tok")"
if [ "$x_tok" = "legN114" ] && [ -f "$X_LOCKDIR/owner.json" ]; then
    pass "T46: setup -- acquire under the state root holds the lock"
else
    fail "T46: setup -- acquire under the state root did not hold the lock (tok='$x_tok')"
fi

# --- T46a: NEGATIVE CONTROL -- no candidate root names the real root -------
# The cross-root fallback must not conjure a lock out of nowhere: with a
# registry that knows nothing, the same release still finds nothing. This
# is what makes T46b evidence about the registry candidate specifically.
out="$(x_from_worktree "$X_REG_EMPTY" release "$x_tok")"
rc=$?
if [ "$rc" -ne 0 ] && [ -f "$X_LOCKDIR/owner.json" ]; then
    pass "T46a: negative control -- unknown root: release rc=$rc (non-zero) and the lock stays HELD"
else
    fail "T46a: negative control -- expected non-zero + lock intact (rc=$rc, lock=$([ -f "$X_LOCKDIR/owner.json" ] && echo held || echo GONE): $out)"
fi

# --- T46b: the cross-root reproduction -- release from the worktree cwd ---
out="$(x_from_worktree "$X_REG" release "$x_tok")"
rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T46b: release from a worktree cwd without HANDOVER_DIR rc=0"
else
    fail "T46b: release from a worktree cwd without HANDOVER_DIR rc=0 (got $rc: $out)"
fi
if [ ! -d "$X_LOCKDIR" ]; then
    pass "T46b: the lock under the ACQUIRE-time root is actually released"
else
    fail "T46b: the lock under the acquire-time root is STILL HELD -- the release looked in the wrong root ($out)"
fi
# the key is a property of the DOC (the deepest known root that
# contains it), not of the cwd, so this release no longer has a cwd/recorded
# root divergence to warn about. Pinned here: it finds the lock directly (no
# WARN), and says what it released.
if ! grepq "$out" '^WARN queue-lock: cwd resolves root '; then
    pass "T46b: no cwd-vs-recorded-root WARN -- the doc's key does not depend on the cwd"
else
    fail "T46b: a cwd-vs-recorded-root WARN fired although the key is doc-derived: $out"
fi

# --- T47: heartbeat resolves across roots the same way ---------------------
x_tok="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" acquire "$X_DOC" "legN114hb" 2>/dev/null \
    | sed -n 's/^release-token: //p')"
x_tok="$(_tq_bare_token "$x_tok")"
out="$(x_from_worktree "$X_REG" heartbeat "$x_tok")"
rc=$?
if [ "$rc" -eq 0 ] && grepq "$(cat "$X_LOCKDIR/owner.json" 2>/dev/null)" '"session":"legN114hb"'; then
    pass "T47: heartbeat from a worktree cwd refreshes the lock under the acquire-time root"
else
    fail "T47: heartbeat from a worktree cwd rc=0 expected (got $rc: $out)"
fi
HANDOVER_DIR="$X_ROOT" bash "$LIB" release "$X_DOC" "$x_tok" >/dev/null 2>&1

# --- T48: a genuine no-lock release exits NON-ZERO -------------------------
# Pre-2861 this was a silent rc=0, which every worker and the chief read as
# "released cleanly" -- the exact reason six orphaned locks went unnoticed.
out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" release "$X_DOC" "nobody-holds-this" 2>&1)"
rc=$?
if [ "$rc" -ne 0 ]; then
    pass "T48: release with no lock anywhere exits non-zero (rc=$rc)"
else
    fail "T48: release with no lock anywhere still exits 0 -- a lost lock reads as clean"
fi
if grepq "$out" -i 'no lock held'; then
    pass "T48: it says so on stderr"
else
    fail "T48: no 'no lock held' message: $out"
fi

# --- T49: BACKWARD COMPAT -- a lock dir written by the pre-2861 script -----
# (no `root` marker file) must still status/heartbeat/release normally.
x_tok="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" acquire "$X_DOC" "legacy-sess" 2>/dev/null \
    | sed -n 's/^release-token: //p')"
x_tok="$(_tq_bare_token "$x_tok")"
rm -f "$X_LOCKDIR/root"
HANDOVER_DIR="$X_ROOT" bash "$LIB" status "$X_DOC" >/dev/null 2>&1
t49_status_rc=$?
HANDOVER_DIR="$X_ROOT" bash "$LIB" heartbeat "$X_DOC" "$x_tok" >/dev/null 2>&1
t49_hb_rc=$?
out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" release "$X_DOC" "$x_tok" 2>&1)"
t49_rel_rc=$?
if [ "$t49_status_rc" -eq 11 ] && [ "$t49_hb_rc" -eq 0 ] && [ "$t49_rel_rc" -eq 0 ] \
    && [ ! -d "$X_LOCKDIR" ]; then
    pass "T49: an old-format lock dir (no root marker) still status/heartbeat/releases (11/0/0)"
else
    fail "T49: old-format lock dir broke (status=$t49_status_rc heartbeat=$t49_hb_rc release=$t49_rel_rc: $out)"
fi

# --- T50: acquire records the resolved root inside the lock dir ------------
x_tok="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" acquire "$X_DOC" "root-marker" 2>/dev/null \
    | sed -n 's/^release-token: //p')"
x_tok="$(_tq_bare_token "$x_tok")"
if [ -f "$X_LOCKDIR/root" ] && [ "$(cat "$X_LOCKDIR/root" 2>/dev/null)" = "$X_ROOT" ]; then
    pass "T50: acquire records the resolved root in <lockdir>/root"
else
    fail "T50: <lockdir>/root missing or wrong (got '$(cat "$X_LOCKDIR/root" 2>/dev/null)', want '$X_ROOT')"
fi

# --- T51: the stdout contract survives -- release-token is the LAST line ---
# The chief kit greps this line out of the acquire output; a WARN or any
# other addition must never land after it.
HANDOVER_DIR="$X_ROOT" bash "$LIB" release "$X_DOC" "$x_tok" >/dev/null 2>&1
out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" acquire "$X_DOC" "last-line" 2>/dev/null)"
# shellcheck disable=SC2016  # backticks are a literal part of the expected output, not command substitution
if [ "$(printf '%s\n' "$out" | tail -1)" = 'release-token: `last-line`' ]; then
    pass "T51: 'release-token: \`<token>\`' is still the LAST stdout line of acquire"
else
    fail "T51: acquire's last stdout line is not the release-token line (got: $out)"
fi

# --- T52: force-release from another cwd (the doc-keyed lock changes the expectation)
# Was: cwd-root-only, so a force-release from the worktree cwd found nothing
# and left the lock held. The key is now a property of the DOC (the deepest
# known root containing it), so the same force-release resolves to the doc's
# own lock: it releases exactly THAT lock and logs it. Still rc=0 on
# nothing-found, which is what the chief's sweep-and-force loop reads.
out="$(
    cd "$X_WT" || exit 9
    unset HANDOVER_DIR
    QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_REGISTRY="$X_REG" bash "$LIB" release "$X_DOC" 2>&1
)"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$X_LOCKDIR" ] \
    && grepq "$(cat "$X_ROOT/.locks/queue/takeovers.log" 2>/dev/null)" 'FORCED RELEASE of session=last-line'; then
    pass "T52: force-release from a worktree cwd releases the DOC's lock (key is doc-derived) and logs to takeovers.log"
else
    fail "T52: force-release from a worktree cwd did not release the doc's lock (rc=$rc, lock=$([ -d "$X_LOCKDIR" ] && echo held || echo GONE): $out)"
fi
out="$(HANDOVER_DIR="$X_ROOT" QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$X_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$X_LOCKDIR" ]; then
    pass "T52: force-release with nothing left to release is still rc=0"
else
    fail "T52: force-release on nothing-found regressed (rc=$rc: $out)"
fi

# --- T53: a COMPACT single-line registry yields EVERY repo, not just the ---
# last. A line-anchored `sed -n s///p`
# matches at most once per line and its leading `.*` is greedy, so compact
# JSON -- valid, and what any programmatic rewriter emits -- dropped every
# repo but the last out of the candidate list, leaving those roots' locks
# unreleasable from another cwd.
X_REG_COMPACT="$TMPDIR_ROOT/2861-registry-compact.json"
mkdir -p "$TMPDIR_ROOT/2861-decoy/handovers"
printf '{"repos":{"decoy":{"path":"%s"},"state":{"path":"%s"}}}\n' \
    "$TMPDIR_ROOT/2861-decoy" "$X_STATE" > "$X_REG_COMPACT"
x_tok="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" acquire "$X_DOC" "compact-reg" 2>/dev/null \
    | sed -n 's/^release-token: //p')"
x_tok="$(_tq_bare_token "$x_tok")"
out="$(x_from_worktree "$X_REG_COMPACT" release "$x_tok")"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$X_LOCKDIR" ]; then
    pass "T53: a compact one-line registry still yields the state root (every entry parsed, not just the last)"
else
    fail "T53: compact registry dropped the non-final repo entry (rc=$rc: $out)"
fi
# The state repo is deliberately the LAST entry above; put it FIRST to prove
# the parse is not simply picking one fixed position.
printf '{"repos":{"state":{"path":"%s"},"decoy":{"path":"%s"}}}\n' \
    "$X_STATE" "$TMPDIR_ROOT/2861-decoy" > "$X_REG_COMPACT"
x_tok="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" acquire "$X_DOC" "compact-reg-2" 2>/dev/null \
    | sed -n 's/^release-token: //p')"
x_tok="$(_tq_bare_token "$x_tok")"
out="$(x_from_worktree "$X_REG_COMPACT" release "$x_tok")"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$X_LOCKDIR" ]; then
    pass "T53: ...and when the state repo is the FIRST compact entry too"
else
    fail "T53: compact registry dropped the leading repo entry (rc=$rc: $out)"
fi

# --- T53b: registry paths decode JSON escapes ---------------
x_escape_roots() (
    unset HANDOVER_DIR
    export HANDOVER_REGISTRY="$X_REG_COMPACT"
    # shellcheck source=queue-lock.sh
    . "$LIB"
    _ql_candidate_roots
)
for x_escape in slash quote unicode; do
    case "$x_escape" in
        slash) x_repo="$TMPDIR_ROOT/2868-slash"; x_json="${x_repo//\//\\/}" ;;
        quote) x_repo="$TMPDIR_ROOT/2868-repo\"x"; x_json="${x_repo//\"/\\\"}" ;;
        unicode) x_repo="$TMPDIR_ROOT/2868-repoA"; x_json="${x_repo%A}\\u0041" ;;
    esac
    mkdir -p "$x_repo/handovers"
    printf '{"repos":{"escaped":{"path":"%s"}}}\n' "$x_json" > "$X_REG_COMPACT"
    out="$(x_escape_roots)"
    if [ "$out" = "$x_repo/handovers" ]; then
        pass "T53b: $x_escape JSON escape yields the registered handover root"
    else
        fail "T53b: $x_escape JSON escape yields the registered handover root"
    fi
done

# Invalid/unsupported entries must not hide a valid sibling or resolve to
# a different directory after losing an escape (including unrepresentable NUL).
x_good="$TMPDIR_ROOT/2868-good"
mkdir -p "$x_good/handovers"
x_u="\\u"
for x_bad in '\q' "\\" '\u12' '\u00xz' "${x_u}0080" '\uD800' "${x_u}0000"; do
    printf '{"repos":{"bad":{"path":"%s%s"},"good":{"path":"%s"}}}\n' \
        "$x_good" "$x_bad" "$x_good" > "$X_REG_COMPACT"
    out="$(x_escape_roots)"
    if [ "$out" = "$x_good/handovers" ]; then
        pass "T53c: unsupported escape $x_bad drops only its candidate"
    else
        fail "T53c: unsupported escape $x_bad changed the candidate roots"
    fi
done
x_repo="$TMPDIR_ROOT/2868-line"$'\n'"break"
mkdir -p "$x_repo/handovers"
x_json="${x_repo//$'\n'/\\n}"
printf '{"repos":{"bad":{"path":"%s"},"good":{"path":"%s"}}}\n' \
    "$x_json" "$x_good" > "$X_REG_COMPACT"
out="$(x_escape_roots)"
if [ "$out" = "$x_good/handovers" ]; then
    pass "T53c: decoded newline never splits a root into unrelated candidates"
else
    fail "T53c: decoded newline split a root into unrelated candidates"
fi

# --- T54: a STRANGER's lock on the same slug in the cwd root does not -----
# hide our own lock in another root.
# Two roots can carry the same slug; the cross-root search must trigger on
# "the lock here is not ours", not merely on "there is no lock here".
x_tok="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" acquire "$X_DOC" "mine-elsewhere" 2>/dev/null \
    | sed -n 's/^release-token: //p')"
x_tok="$(_tq_bare_token "$x_tok")"
# The stranger's lock is acquired by a REAL acquire from the worktree cwd,
# not hand-placed: the slug is the doc path relativized against ITS OWN root,
# so a hand-built path would land where the cwd root never looks and would
# test nothing. Its lock dir is then the only one under that root.
x_from_worktree "$X_REG_EMPTY" acquire "a-stranger" >/dev/null 2>&1
X_WT_LOCKDIR=""
for x_d in "$X_WT/handovers/.locks/queue/"*.lock; do
    if [ -d "$x_d" ]; then X_WT_LOCKDIR="$x_d"; break; fi
done
if [ -n "$X_WT_LOCKDIR" ] && grepq "$(cat "$X_WT_LOCKDIR/owner.json" 2>/dev/null)" '"session":"a-stranger"'; then
    pass "T54: setup -- a stranger holds this queue's slug under the WORKTREE's own root"
else
    fail "T54: setup -- the stranger's acquire under the worktree root did not take (dir='$X_WT_LOCKDIR')"
fi

out="$(x_from_worktree "$X_REG" heartbeat "$x_tok")"
rc=$?
if [ "$rc" -eq 0 ] && grepq "$(cat "$X_LOCKDIR/owner.json" 2>/dev/null)" '"session":"mine-elsewhere"'; then
    pass "T54: heartbeat looks past a stranger's same-slug lock in the cwd root and refreshes ours"
else
    fail "T54: heartbeat stopped at the stranger's lock (rc=$rc: $out)"
fi
out="$(x_from_worktree "$X_REG" release "$x_tok")"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$X_LOCKDIR" ] && [ -f "$X_WT_LOCKDIR/owner.json" ]; then
    pass "T54: release takes OUR lock in the other root and leaves the stranger's untouched"
else
    fail "T54: release did not resolve past the stranger's lock (rc=$rc, stranger=$([ -f "$X_WT_LOCKDIR/owner.json" ] && echo intact || echo REMOVED): $out)"
fi

# --- T55: NEGATIVE CONTROL for T54 -- a stranger's lock with no lock of ---
# ours anywhere still gets today's rc=2 refusal, never a silent pass and
# never a cross-root steal.
out="$(x_from_worktree "$X_REG" release "not-my-token")"
rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'held by session=a-stranger' && [ -f "$X_WT_LOCKDIR/owner.json" ]; then
    pass "T55: negative control -- a stranger's lock and no lock of ours still refuses rc=2, lock intact"
else
    fail "T55: expected rc=2 'held by session=a-stranger' with the lock intact (rc=$rc: $out)"
fi
rm -f "$X_WT_LOCKDIR/owner.json"
rmdir "$X_WT_LOCKDIR" 2>/dev/null || true

# --- T56-T64: per-session token persistence ------------------
# Two certifier workers lost their release token to a mid-worker autocompact on
# 2026-09-07/08 and had to force-release, putting a routine wrap into
# takeovers.log -- a file that is supposed to be the audit trail for genuine
# takeovers. `acquire` now also writes the token to a per-user file, and a
# token-less release/heartbeat reads it back. Every fixture below points
# XDG_RUNTIME_DIR at a temp dir, so the real one is never touched.
P_ROOT="$TMPDIR_ROOT/2813-root"
mkdir -p "$P_ROOT/yotamleo/himmel"
P_DOC="$P_ROOT/yotamleo/himmel/HIMMEL-2813-RESUME.md"
: > "$P_DOC"
P_LOCKDIR="$P_ROOT/.locks/queue/yotamleo__himmel__HIMMEL-2813-RESUME.lock"
P_XDG="$TMPDIR_ROOT/2813-xdg"
mkdir -p "$P_XDG"
chmod 700 "$P_XDG"
P_TOKDIR="$P_XDG/himmel-queue-lock"

# p_ql <verb> [args...] -- the script with both temp roots in scope.
p_ql() { XDG_RUNTIME_DIR="$P_XDG" HANDOVER_DIR="$P_ROOT" bash "$LIB" "$@"; }
# p_token_file -- the single file under the token dir, or "" when empty.
p_token_file() {
    local f
    for f in "$P_TOKDIR"/*; do
        if [ -f "$f" ]; then printf '%s' "$f"; return 0; fi
    done
    return 1
}

# --- T56: acquire persists the token; a token-less release uses it ---------
out="$(p_ql acquire "$P_DOC" "persist-a" 2>&1)"
# shellcheck disable=SC2016  # backticks are a literal part of the expected output, not command substitution
if grepq "$out" '^release-token: `persist-a`$' && [ -n "$(p_token_file)" ]; then
    pass "T56: acquire persists the token to the per-session file"
else
    fail "T56: no token file after acquire (out=$out)"
fi
p56_file="$(p_token_file)"
if [ "$(cat "$p56_file" 2>/dev/null)" = "persist-a" ]; then
    pass "T56: the persisted file holds the SAME token acquire printed"
else
    fail "T56: persisted token mismatch (got '$(cat "$p56_file" 2>/dev/null)')"
fi
out="$(p_ql release "$P_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$P_LOCKDIR" ]; then
    pass "T56: release with NO token on argv succeeds and releases the lock"
else
    fail "T56: token-less release failed (rc=$rc: $out)"
fi
if grepq "$out" "^queue-lock: token read from $P_TOKDIR/"; then
    pass "T56: it SAYS on stderr which file the token came from"
else
    fail "T56: no 'token read from <path>' line: $out"
fi
if [ -z "$(p_token_file)" ]; then
    pass "T56: the token file is removed on release"
else
    fail "T56: the token file survived the release ($(p_token_file))"
fi

# --- T57: the file is 0600 inside a 0700 dir ------------------------------
# The token is a capability to release someone else's lock, and the /tmp
# fallback below is world-writable, so the modes are load-bearing.
p_ql acquire "$P_DOC" "persist-modes" >/dev/null 2>&1
p57_file="$(p_token_file)"
p57_dmode="$(stat -c '%a' "$P_TOKDIR" 2>/dev/null || stat -f '%Lp' "$P_TOKDIR" 2>/dev/null)"  # gnu-ok: GNU -c paired with BSD -f on this line
p57_fmode="$(stat -c '%a' "$p57_file" 2>/dev/null || stat -f '%Lp' "$p57_file" 2>/dev/null)"  # gnu-ok: GNU -c paired with BSD -f on this line
if [ "$p57_dmode" = "700" ] && [ "$p57_fmode" = "600" ]; then
    pass "T57: token dir is 0700 and the token file is 0600"
else
    fail "T57: wrong modes (dir=$p57_dmode file=$p57_fmode)"
fi

# --- T58: an explicit argv token WINS over the file -----------------------
# The persisted token is valid and sitting right there; a WRONG argv token
# must still be refused rc=2, exactly as before token persistence. This is what
# makes the file a fallback rather than a bypass.
out="$(p_ql release "$P_DOC" "not-the-holder" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'held by session=persist-modes'; then
    pass "T58: a WRONG argv token is still refused rc=2 even with a valid token file present"
else
    fail "T58: expected rc=2 'held by session=persist-modes' (rc=$rc: $out)"
fi
if ! grepq "$out" 'token read from'; then
    pass "T58: ...and the file was not even consulted (argv wins)"
else
    fail "T58: the file was consulted despite an argv token: $out"
fi
if [ -d "$P_LOCKDIR" ]; then
    pass "T58: the lock is intact after the refusal"
else
    fail "T58: the refused release removed the lock"
fi

# --- T59: heartbeat recalls the token the same way ------------------------
out="$(p_ql heartbeat "$P_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" '^queue-lock: token read from '; then
    pass "T59: heartbeat with no argv token recalls the persisted one and says so"
else
    fail "T59: token-less heartbeat failed (rc=$rc: $out)"
fi

# --- T60: the happy path never touches takeovers.log ----------------------
# The whole point of the ticket: a routine wrap must stop landing in the
# file that is supposed to record genuine takeovers.
if [ ! -f "$P_ROOT/.locks/queue/takeovers.log" ]; then
    pass "T60: takeovers.log does not exist after acquire+heartbeat+token-less release"
else
    fail "T60: takeovers.log was written by the happy path: $(cat "$P_ROOT/.locks/queue/takeovers.log")"
fi
p_ql release "$P_DOC" >/dev/null 2>&1

# --- T61: NO token file -> today's token-less refusal, unchanged ----------
p_ql acquire "$P_DOC" "no-file-sess" >/dev/null 2>&1
p61_file="$(p_token_file)"
rm -f "$p61_file"
out="$(p_ql release "$P_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'release requires the session token' \
    && grepq "$out" 'QUEUE_LOCK_FORCE_RELEASE=1'; then
    pass "T61: with no token file, the token-less refusal (rc=2 + override hint) is unchanged"
else
    fail "T61: expected the unchanged rc=2 refusal (rc=$rc: $out)"
fi
if [ -d "$P_LOCKDIR" ]; then
    pass "T61: the lock is intact after that refusal"
else
    fail "T61: the refused release removed the lock"
fi

# --- T62: a STALE token file that does not match the holder --------------
# Recalling it must change nothing about the outcome: the holder check still
# refuses rc=2, it just names the file it tried.
printf '%s\n' 'a-stale-token' > "$P_TOKDIR/$(basename "$p61_file")"
out="$(p_ql release "$P_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'held by session=no-file-sess' && [ -d "$P_LOCKDIR" ]; then
    pass "T62: a stale token file is recalled but still refused rc=2, lock intact"
else
    fail "T62: expected rc=2 'held by session=no-file-sess' with the lock intact (rc=$rc: $out)"
fi

# --- T63: force-release is unchanged and still logs to takeovers.log ------
out="$(XDG_RUNTIME_DIR="$P_XDG" HANDOVER_DIR="$P_ROOT" QUEUE_LOCK_FORCE_RELEASE=1 \
    bash "$LIB" release "$P_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$P_LOCKDIR" ] \
    && grepq "$(cat "$P_ROOT/.locks/queue/takeovers.log" 2>/dev/null)" 'FORCED RELEASE of session=no-file-sess'; then
    pass "T63: force-release still releases and still logs the FORCED entry"
else
    fail "T63: force-release regressed (rc=$rc: $out)"
fi
if ! grepq "$out" 'token read from'; then
    pass "T63: force-release never consults the token file (it needs no token)"
else
    fail "T63: force-release consulted the token file: $out"
fi
rm -f "$P_TOKDIR"/*

# --- T64: a token dir that is NOT ours is refused, not used --------------
# The /tmp fallback is world-writable. A dir another user pre-created there
# would collect every token this host writes, so a dir whose mode is not
# 0700 must be declined -- degrading to the pre-2813 argv-only behaviour
# rather than leaking the token into it.
P_XDG_BAD="$TMPDIR_ROOT/2813-xdg-bad"
mkdir -p "$P_XDG_BAD/himmel-queue-lock"
chmod 777 "$P_XDG_BAD/himmel-queue-lock"
out="$(XDG_RUNTIME_DIR="$P_XDG_BAD" HANDOVER_DIR="$P_ROOT" \
    bash "$LIB" acquire "$P_DOC" "bad-dir-sess" 2>&1)"
rc=$?
p64_written=0
for f in "$P_XDG_BAD/himmel-queue-lock"/*; do
    [ -f "$f" ] && p64_written=1
done
# shellcheck disable=SC2016  # backticks are a literal part of the expected output, not command substitution
if [ "$rc" -eq 0 ] && grepq "$out" '^release-token: `bad-dir-sess`$' && [ "$p64_written" -eq 0 ]; then
    pass "T64: a world-writable token dir is declined -- acquire still succeeds, no token written into it"
else
    fail "T64: token leaked into a 0777 dir, or acquire broke (rc=$rc written=$p64_written: $out)"
fi
out="$(XDG_RUNTIME_DIR="$P_XDG_BAD" HANDOVER_DIR="$P_ROOT" bash "$LIB" release "$P_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'release requires the session token'; then
    pass "T64: ...and a token-less release there falls back to the unchanged rc=2 refusal"
else
    fail "T64: expected the unchanged rc=2 refusal from a declined token dir (rc=$rc: $out)"
fi
XDG_RUNTIME_DIR="$P_XDG_BAD" HANDOVER_DIR="$P_ROOT" QUEUE_LOCK_FORCE_RELEASE=1 \
    bash "$LIB" release "$P_DOC" >/dev/null 2>&1

# --- T65: the token file is scoped to the SESSION, not the user -----------
# A real regression, reproduced before it was
# fixed: keyed on the handover path alone, ANY process running as this user
# could issue a token-less release and be handed the holder's token, which
# is exactly the hole C1 exists to close. himmel runs many concurrent workers
# as one user, so this is the normal case here, not a corner one.
S_ROOT="$TMPDIR_ROOT/2813-scope-root"
mkdir -p "$S_ROOT/yotamleo/himmel"
S_DOC="$S_ROOT/yotamleo/himmel/SCOPE-RESUME.md"
: > "$S_DOC"
S_LOCKDIR="$S_ROOT/.locks/queue/yotamleo__himmel__SCOPE-RESUME.lock"
S_XDG="$TMPDIR_ROOT/2813-scope-xdg"
mkdir -p "$S_XDG"
chmod 700 "$S_XDG"

# s_ql <scope> <verb> [args...] -- the script as a session with that scope.
s_ql() {
    local sc="$1"; shift
    QUEUE_LOCK_SESSION_SCOPE="$sc" XDG_RUNTIME_DIR="$S_XDG" HANDOVER_DIR="$S_ROOT" \
        bash "$LIB" "$@"
}

s_ql worker-A acquire "$S_DOC" "scoped-A" >/dev/null 2>&1
out="$(s_ql worker-B release "$S_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && [ -d "$S_LOCKDIR" ]; then
    pass "T65: a DIFFERENT session cannot recall the holder's token -- refused rc=2, lock intact"
else
    fail "T65: another session released the holder's live lock (rc=$rc, lock=$([ -d "$S_LOCKDIR" ] && echo held || echo GONE): $out)"
fi
if ! grepq "$out" 'token read from'; then
    pass "T65: ...and it was never handed a token file at all"
else
    fail "T65: the other session was handed a token: $out"
fi
out="$(s_ql worker-A release "$S_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$S_LOCKDIR" ] && grepq "$out" '^queue-lock: token read from '; then
    pass "T65: the ACQUIRING session still recalls its own token and releases"
else
    fail "T65: the acquiring session lost its own recall (rc=$rc: $out)"
fi

# --- T66: forget removes only OUR OWN acquisition's file, never another's -
# The forget runs AFTER the lock dir is removed, so a
# fresh acquire can land in between and persist its own token to the same
# path. Per-acquisition files closed the read-then-rm gap this originally guarded by
# giving every acquisition its OWN file ("<h>.<token>") instead of one
# shared "<h>" -- so the old stand-in here (tamper the CONTENT of the one
# shared file to look like a different holder's) no longer models anything
# that can happen: a different token now always means a different FILE, and
# forget identifies its target by name, never by reading content. The
# equivalent stand-in under the new layout is a second real acquisition's
# file; T68 below is the direct end-to-end race this ticket fixes.
T66_XDG="$TMPDIR_ROOT/2870-t66-xdg"
mkdir -p "$T66_XDG"
chmod 700 "$T66_XDG"
t66_call() {
    ( unset HANDOVER_DIR
      # shellcheck disable=SC2030,SC2031  # deliberately subshell-local: isolates this call's scope/XDG root from the rest of the suite
      export QUEUE_LOCK_SESSION_SCOPE="worker-A" XDG_RUNTIME_DIR="$T66_XDG"
      # shellcheck source=queue-lock.sh
      . "$LIB"
      "$@" )
}
t66_call _ql_token_persist "$S_DOC" "forget-mine" >/dev/null 2>&1
t66_call _ql_token_persist "$S_DOC" "forget-mine-newer" >/dev/null 2>&1
t66_newer_file=""
for f in "$T66_XDG/himmel-queue-lock"/*; do
    [ -f "$f" ] && grepq "$(cat "$f" 2>/dev/null)" '^forget-mine-newer$' && t66_newer_file="$f"
done
t66_call _ql_token_forget "$S_DOC" "forget-mine" >/dev/null 2>&1
if [ -n "$t66_newer_file" ] && [ -f "$t66_newer_file" ] \
    && [ "$(cat "$t66_newer_file" 2>/dev/null)" = "forget-mine-newer" ]; then
    pass "T66: forget leaves a different acquisition's token file untouched"
else
    fail "T66: forget deleted a different acquisition's token file"
fi
rm -rf "$T66_XDG"

# --- T68: the residual race, end to end ----------------------
# A acquires (token-A), its lock dir is force-cleared (a lost-lock cleanup,
# never touching the token file -- exactly how a real "A's lock is already
# gone" arises), then the SAME session scope re-acquires as B (token-B),
# landing in the gap. A's own forget -- as it would run at the tail of A's
# own release, had the release not been pre-empted by the force-clear --
# must be structurally unable to address B's file: on the pre-fix single
# shared "<h>" file this is exactly the destroy-the-newer-holder's-recovery-
# file bug; post-fix, forget(token-A) can only ever name "<h>.token-A".
T68_XDG="$TMPDIR_ROOT/2870-race-xdg"
mkdir -p "$T68_XDG"
chmod 700 "$T68_XDG"
T68_ROOT="$TMPDIR_ROOT/2870-race-root"
mkdir -p "$T68_ROOT/yotamleo/himmel"
T68_DOC="$T68_ROOT/yotamleo/himmel/RACE-RESUME.md"
: > "$T68_DOC"
t68_ql() {
    QUEUE_LOCK_SESSION_SCOPE="worker-2870" XDG_RUNTIME_DIR="$T68_XDG" HANDOVER_DIR="$T68_ROOT" \
        bash "$LIB" "$@"
}
t68_call() {
    ( unset HANDOVER_DIR
      # shellcheck disable=SC2030,SC2031  # deliberately subshell-local: isolates this call's scope/XDG root from the rest of the suite
      export QUEUE_LOCK_SESSION_SCOPE="worker-2870" XDG_RUNTIME_DIR="$T68_XDG"
      # shellcheck source=queue-lock.sh
      . "$LIB"
      "$@" )
}
t68_ql acquire "$T68_DOC" "token-A" >/dev/null 2>&1
QUEUE_LOCK_SESSION_SCOPE="worker-2870" XDG_RUNTIME_DIR="$T68_XDG" HANDOVER_DIR="$T68_ROOT" \
    QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$T68_DOC" >/dev/null 2>&1
t68_ql acquire "$T68_DOC" "token-B" >/dev/null 2>&1
t68_call _ql_token_forget "$T68_DOC" "token-A" >/dev/null 2>&1
t68_b_file=""
for f in "$T68_XDG/himmel-queue-lock"/*; do
    [ -f "$f" ] && grepq "$(cat "$f" 2>/dev/null)" '^token-B$' && t68_b_file="$f"
done
if [ -n "$t68_b_file" ] && [ -f "$t68_b_file" ]; then
    pass "T68: A's forget cannot address B's token file -- different acquisition, different name"
else
    fail "T68: B's token file did not survive A's forget"
fi
t68_recalled="$(t68_call _ql_token_recall "$T68_DOC" 2>/dev/null)"
if [ "$t68_recalled" = "token-B" ]; then
    pass "T68: ...and recall still returns B's (the live holder's) token"
else
    fail "T68: recall returned '$t68_recalled', expected token-B"
fi

# --- T69: recall with several files for one queue picks the newest --------
# A stale leftover from a lost race (as T68 above leaves behind, since A's
# own file is never cleaned up once the fix stops forget(token-A) from being
# able to reach it) must never shadow the live holder's own file forever.
t68_call _ql_token_persist "$T68_DOC" "token-stale" >/dev/null 2>&1
t69_stale_file=""
for f in "$T68_XDG/himmel-queue-lock"/*; do
    [ -f "$f" ] && grepq "$(cat "$f" 2>/dev/null)" '^token-stale$' && t69_stale_file="$f"
done
# Backdate the stale file so mtime ordering is deterministic without a real
# sleep (`touch -d "@<epoch>"`, the fixed-epoch form this suite already uses
# elsewhere -- see T31/T44 -- because `touch -t` parses local wall-clock).
[ -n "$t69_stale_file" ] && _t_touch_at "$(( $(date -u +%s) - 60 ))" "$t69_stale_file"
t69_recalled="$(t68_call _ql_token_recall "$T68_DOC" 2>/dev/null)"
if [ "$t69_recalled" = "token-B" ]; then
    pass "T69: recall with several token files picks the newest by mtime"
else
    fail "T69: recall returned '$t69_recalled', expected token-B (the newest file)"
fi
rm -rf "$T68_XDG" "$T68_ROOT"

# --- T67: no resolvable session scope -> the feature turns ITSELF off -----
# The safe degradation is the pre-persistence argv-only behaviour, never a
# user-wide file. Emptying both scope sources is now sufficient: the
# removal of the POSIX-session-id fallback (it is shared across one terminal,
# so it did not actually isolate sessions), which also removed the need for
# a failing `ps` stub here.
out="$(QUEUE_LOCK_SESSION_SCOPE="" CLAUDE_CODE_SESSION_ID="" \
    XDG_RUNTIME_DIR="$S_XDG" HANDOVER_DIR="$S_ROOT" \
    bash "$LIB" acquire "$S_DOC" "no-scope-sess" 2>&1)"
rc=$?
s67_written=0
for f in "$S_XDG/himmel-queue-lock"/*; do
    [ -f "$f" ] && s67_written=1
done
# shellcheck disable=SC2016  # backticks are a literal part of the expected output, not command substitution
if [ "$rc" -eq 0 ] && grepq "$out" '^release-token: `no-scope-sess`$' && [ "$s67_written" -eq 0 ]; then
    pass "T67: with no resolvable scope, acquire still succeeds and persists NOTHING"
else
    fail "T67: expected a clean acquire with no token written (rc=$rc written=$s67_written: $out)"
fi
out="$(QUEUE_LOCK_SESSION_SCOPE="" CLAUDE_CODE_SESSION_ID="" \
    XDG_RUNTIME_DIR="$S_XDG" HANDOVER_DIR="$S_ROOT" \
    bash "$LIB" release "$S_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" 'release requires the session token'; then
    pass "T67: ...and a token-less release degrades to the unchanged rc=2 refusal"
else
    fail "T67: expected the pre-2813 rc=2 refusal (rc=$rc: $out)"
fi
QUEUE_LOCK_SESSION_SCOPE="" CLAUDE_CODE_SESSION_ID="" \
    XDG_RUNTIME_DIR="$S_XDG" HANDOVER_DIR="$S_ROOT" QUEUE_LOCK_FORCE_RELEASE=1 \
    bash "$LIB" release "$S_DOC" >/dev/null 2>&1

# --- T70: `status` / `status --sweep` reject extra operands ---
# An unquoted path containing a space arrives as TWO operands; the old parse
# read only the first, so `status --sweep /tmp/my dir` swept `/tmp/my` and
# printed a confident (wrong-root) result, rc 0. Both halves are asserted:
# the extra operand is refused (rc=1, usage on stderr, NO sweep/status
# output on stdout) AND the zero-arg / one-arg forms are unchanged.
X_ROOT="$TMPDIR_ROOT/2409-sweep-root"
mkdir -p "$X_ROOT/.locks/queue/HIMMEL-2409-test__fresh.lock"
x_hb="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '{"session":"x-fresh","host":"h","handover":"f.md","started":"%s","heartbeat":"%s"}\n' \
    "$x_hb" "$x_hb" > "$X_ROOT/.locks/queue/HIMMEL-2409-test__fresh.lock/owner.json"
# intentional: handover_root_ensure, not handover_root, mirrors T37 and exercises the resolver path the zero-operand status --sweep command itself uses; the root already existing does not make the two interchangeable
x_resolved=$(HANDOVER_DIR="$X_ROOT" bash -c '. "$1"; handover_root_ensure' _ "$SCRIPT_DIR/../lib/handover-path.sh")
if [ "$x_resolved" = "$X_ROOT" ]; then
    pass "T70: fixture root actually resolves as the handover root (not real state)"
else
    fail "T70: handover_root_ensure resolved '$x_resolved', expected '$X_ROOT' -- refusing to proceed"
fi
# The failing state is only meaningful if the one-arg form really does sweep
# this fixture (positive control -- output names the slug, rc 0).
out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" status --sweep "$X_ROOT" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" "slug=HIMMEL-2409-test__fresh session=x-fresh"; then
    pass "T70: one-arg 'status --sweep <root>' unchanged -- sweeps that root, rc=0"
else
    fail "T70: one-arg sweep regressed (rc=$rc out=$out)"
fi
out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" status --sweep 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" "slug=HIMMEL-2409-test__fresh session=x-fresh"; then
    pass "T70: zero-arg 'status --sweep' unchanged -- sweeps HANDOVER_DIR, rc=0"
else
    fail "T70: zero-arg sweep regressed (rc=$rc out=$out)"
fi
# Extra operand: a REAL root as $1 plus a stray word (the unquoted-space
# shape). Old code sweeps $1 and exits 0; it must refuse with rc=1 and print
# NO sweep line on stdout.
x_out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" status --sweep "$X_ROOT" b 2>"$TMPDIR_ROOT/2409-err")"
rc=$?
x_err="$(cat "$TMPDIR_ROOT/2409-err")"
if [ "$rc" -eq 1 ] && [ -z "$x_out" ] && grepq "$x_err" 'Usage:'; then
    pass "T70: 'status --sweep <root> <extra>' -> rc=1, usage on stderr, NO sweep output on stdout"
else
    fail "T70: extra operand must be refused with rc=1 and empty stdout (rc=$rc stdout=$x_out stderr=$x_err)"
fi
# The literal reported shape: an unquoted path with a space (word-split by
# the shell) -- NOT a doctored argv, the actual expansion a caller would get.
x_space="$X_ROOT/with space"
# shellcheck disable=SC2086  # deliberate: the unquoted expansion IS the bug shape under test
x_out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" status --sweep $x_space 2>/dev/null)"
rc=$?
if [ "$rc" -eq 1 ] && [ -z "$x_out" ]; then
    pass "T70: unquoted space-in-path sweep operand (word-split into two) -> rc=1, no sweep output"
else
    fail "T70: word-split sweep operand must be refused (rc=$rc stdout=$x_out)"
fi
# The refusal is distinct from the sweep's own exit table: a FLAGGED root
# still gives 20, so rc=1 can never be confused with 0 (clean) or 20.
mkdir -p "$X_ROOT/.locks/queue/HIMMEL-2409-test__old.lock"
printf '{"session":"x-old","host":"h","handover":"o.md","started":"2020-01-01T00:00:00Z","heartbeat":"2020-01-01T00:00:00Z"}\n' \
    > "$X_ROOT/.locks/queue/HIMMEL-2409-test__old.lock/owner.json"
out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" status --sweep "$X_ROOT" 2>&1)"
rc=$?
if [ "$rc" -eq 20 ] && grepq "$out" "HIMMEL-2409-test__old.*IDLE-HELD"; then
    pass "T70: one-arg sweep of a flagged root still exits 20 (unchanged)"
else
    fail "T70: flagged one-arg sweep should still be rc=20 (rc=$rc out=$out)"
fi
x_out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" status --sweep "$X_ROOT" b 2>/dev/null)"
rc=$?
if [ "$rc" -eq 1 ] && [ -z "$x_out" ]; then
    pass "T70: extra operand on a FLAGGED root -> rc=1 (not 20), still no sweep output"
else
    fail "T70: extra operand on a flagged root must be rc=1 with empty stdout (rc=$rc stdout=$x_out)"
fi
# Plain `status <path> <extra>` had the same hole (the second operand was
# silently dropped): same fix, same commit.
X_DOC="$TMPDIR_ROOT/2409-doc.md"
out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" status "$X_DOC" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "free" ]; then
    pass "T70: one-arg 'status <path>' unchanged -- free, rc=0"
else
    fail "T70: one-arg status regressed (rc=$rc out=$out)"
fi
x_out="$(HANDOVER_DIR="$X_ROOT" bash "$LIB" status "$X_DOC" extra 2>"$TMPDIR_ROOT/2409-err")"
rc=$?
x_err="$(cat "$TMPDIR_ROOT/2409-err")"
if [ "$rc" -eq 1 ] && [ -z "$x_out" ] && grepq "$x_err" 'Usage:'; then
    pass "T70: 'status <path> <extra>' -> rc=1, usage on stderr, no status output"
else
    fail "T70: plain status extra operand must be refused (rc=$rc stdout=$x_out stderr=$x_err)"
fi
rm -rf "$X_ROOT"

# --- T71-T78: one doc path yields ONE lock key; sweep/status cannot miss a --
# --- held lock ---------------------------------------------
# Two live workers held locks under the WRONG key on 2026-09-20 and `status`
# answered `free` for both: N211b ran with HANDOVER_DIR naming the vault's
# PARENT (root recorded = the vault, slug absorbed `handovers__`), N212 passed
# a bare filename from the primary's cwd (right root, unprefixed slug). Both
# are caller spelling the script honoured literally. The fix derives the key
# from the DOC (deepest known handover root containing it, canonical path),
# and makes status/sweep/release find the two legacy key shapes.
#
# Hermetic fixture, never the real vault: a vault repo carrying `.single-writer`
# (the shape of the real one), a registry naming it, a primary repo standing in
# for the cwd N212 ran from. Every assertion below asserts its fixture
# precondition first, so a RED cannot be the fixture failing.
M_BASE="$TMPDIR_ROOT/3290"
M_VAULT="$M_BASE/vault"
M_ROOT="$M_VAULT/handovers"
M_BUCKET="$M_ROOT/yotamleo/himmel"
M_PRIMARY="$M_BASE/primary"
mkdir -p "$M_BUCKET" "$M_ROOT/yotamleo/other" "$M_PRIMARY/handovers"
git -C "$M_VAULT" init -q >/dev/null 2>&1
: > "$M_VAULT/.single-writer"
git -C "$M_PRIMARY" init -q >/dev/null 2>&1
M_VAULT="$(cd "$M_VAULT" && pwd)"; M_ROOT="$(cd "$M_ROOT" && pwd)"
M_BUCKET="$(cd "$M_BUCKET" && pwd)"; M_PRIMARY="$(cd "$M_PRIMARY" && pwd)"
M_REG="$M_BASE/registry.json"
printf '{"repos":{"vault":{"path":"%s","user":"yotamleo","branch_prefix":"handover/"}}}\n' "$M_VAULT" > "$M_REG"
M_DOC_A="$M_BUCKET/HIMMEL-3290-TA-RESUME.md"
M_DOC_B="$M_BUCKET/HIMMEL-3290-TB-RESUME.md"
M_DOC_C="$M_BUCKET/HIMMEL-3290-TC-RESUME.md"
M_DOC_D="$M_BUCKET/HIMMEL-3290-TD-RESUME.md"
: > "$M_DOC_A"; : > "$M_DOC_B"; : > "$M_DOC_C"; : > "$M_DOC_D"
: > "$M_BUCKET/HIMMEL-3290-DUP-RESUME.md"; : > "$M_ROOT/yotamleo/other/HIMMEL-3290-DUP-RESUME.md"
m_key() { printf 'yotamleo__himmel__%s.lock' "$1"; }

if [ -d "$M_VAULT/.git" ] && [ -f "$M_VAULT/.single-writer" ] && [ -d "$M_PRIMARY/.git" ] && [ -f "$M_DOC_A" ] && [ -f "$M_REG" ]; then
    pass "T71: setup -- vault repo + .single-writer + registry + primary cwd + docs exist"
else
    fail "T71: setup -- fixture incomplete (vault/.single-writer/primary/doc/registry)"
fi

# m_run <cwd> <HANDOVER_DIR|-> <args...> -- one queue-lock call as a worker would
# issue it: from <cwd>, HANDOVER_DIR exported (or unset for `-`), stdout+stderr.
m_run() {
    local cwd="$1" hd="$2"
    shift 2
    (
        cd "$cwd" || exit 9
        if [ "$hd" = "-" ]; then unset HANDOVER_DIR; else export HANDOVER_DIR="$hd"; fi
        HANDOVER_REGISTRY="$M_REG" bash "$LIB" "$@" 2>&1
    )
}
# m_legacy_lock <lockdir> <session> <handover-field> <root-marker> -- a lock
# dir exactly as the pre-fix script wrote it (owner, owner.json, root).
m_legacy_lock() {
    local _now
    _now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    mkdir -p "$1"
    printf '%s' "$2" > "$1/owner"
    printf '{"session":"%s","host":"h","handover":"%s","started":"%s","heartbeat":"%s"}\n' \
        "$2" "$3" "$_now" "$_now" > "$1/owner.json"
    printf '%s\n' "$4" > "$1/root"
}

# --- T72: symptom (a) -- HANDOVER_DIR names the vault's PARENT (N211b) ------
# Pre-fix: the lock lands under the vault root with `handovers__` absorbed
# into the slug and the vault recorded as its root. Post-fix: the doc belongs
# to the deepest handover root containing it (the registered vault/handovers),
# the key is the same one every other spelling yields, and stderr says the
# collapse happened.
out="$(m_run "$M_PRIMARY" "$M_VAULT" acquire "$M_DOC_A" tokTA)"
if [ -f "$M_ROOT/.locks/queue/$(m_key HIMMEL-3290-TA-RESUME)/owner.json" ] \
   && [ "$(cat "$M_ROOT/.locks/queue/$(m_key HIMMEL-3290-TA-RESUME)/root" 2>/dev/null)" = "$M_ROOT" ] \
   && [ ! -d "$M_VAULT/.locks/queue" ]; then
    pass "T72: HANDOVER_DIR=<vault parent> keys the lock under the registered root $M_ROOT (root marker recorded there)"
else
    fail "T72: HANDOVER_DIR=<vault parent> mis-keyed: $(find "$M_BASE" -name '*.lock' -path '*TA*' 2>/dev/null | tr '\n' ' ') :: $out"
fi
if grepq "$out" 'ancestor'; then
    pass "T72: the collapse of a too-shallow HANDOVER_DIR is stated on stderr"
else
    fail "T72: no stderr note that HANDOVER_DIR was an ancestor of the keying root: $out"
fi
out="$(m_run "$M_PRIMARY" - release "$M_DOC_A" tokTA)"; rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$M_ROOT/.locks/queue/$(m_key "$KP"-3290-TA-RESUME)" ]; then
    pass "T72: release from a cwd with HANDOVER_DIR unset finds and releases it"
else
    fail "T72: release of the collapsed-root lock failed (rc=$rc): $out"
fi

# --- T73: symptom (b) -- a bare filename from the primary's cwd (N212) ------
# Pre-fix: right root, UNPREFIXED slug. Post-fix: the bare name resolves to the
# one doc under the root and yields the canonical prefixed slug; every spelling
# of that doc is then the SAME queue (status held, second acquire refused).
out="$(m_run "$M_PRIMARY" "$M_ROOT" acquire "$KP-3290-TB-RESUME.md" tokTB)"
if [ -f "$M_ROOT/.locks/queue/$(m_key HIMMEL-3290-TB-RESUME)/owner.json" ] \
   && [ ! -d "$M_ROOT/.locks/queue/HIMMEL-3290-TB-RESUME.lock" ]; then
    pass "T73: a bare filename acquires under the canonical prefixed slug, not an unprefixed one"
else
    fail "T73: bare filename mis-keyed: $(find "$M_ROOT/.locks/queue" -mindepth 1 -maxdepth 1 2>/dev/null | tr '\n' ' ') :: $out"
fi
out="$(m_run "$M_ROOT" - status "yotamleo/himmel/$KP-3290-TB-RESUME.md")"; rc=$?
if [ "$rc" -eq 11 ]; then
    pass "T73: the relative spelling of the same doc sees it HELD (rc=11)"
else
    fail "T73: relative spelling did not see the held lock (rc=$rc): $out"
fi
out="$(m_run "$M_PRIMARY" "$M_ROOT" acquire "$M_DOC_B" tokOTHER)"; rc=$?
if [ "$rc" -eq 2 ]; then
    pass "T73: a second acquire under the absolute spelling is refused (rc=2) -- one doc, one lock"
else
    fail "T73: a second writer acquired the same doc under another spelling (rc=$rc): $out"
fi
out="$(m_run "$M_ROOT" - release "yotamleo/himmel/$KP-3290-TB-RESUME.md" tokTB)"; rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$M_ROOT/.locks/queue/$(m_key "$KP"-3290-TB-RESUME)" ]; then
    pass "T73: release under the relative spelling releases what the bare spelling acquired"
else
    fail "T73: cross-spelling release failed (rc=$rc): $out"
fi

# --- T74: an ambiguous bare name is refused, never guessed ------------------
m_before="$(find "$M_ROOT/.locks/queue" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')"
out="$(m_run "$M_PRIMARY" "$M_ROOT" acquire "$KP-3290-DUP-RESUME.md" tokDUP)"; rc=$?
m_after="$(find "$M_ROOT/.locks/queue" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')"
if [ "$rc" -eq 1 ] && [ "$m_before" = "$m_after" ] && grepq "$out" -i 'ambiguous'; then
    pass "T74: a bare name matching two docs is refused (rc=1), no lock created, ambiguity named"
else
    fail "T74: ambiguous bare name not refused cleanly (rc=$rc before=$m_before after=$m_after): $out"
fi

# --- T75-T78: the two LEGACY key shapes are found, and stay releasable -----
# N211b's exact shape: wrong root (the vault), `handovers__` absorbed, the doc
# recorded absolute. N212's exact shape: right root, unprefixed slug, the doc
# recorded as the bare filename. Both must (1) read HELD from status, (2) show
# in a sweep, (3) refuse a second writer, (4) release for their OWN token
# under the canonical spelling, and (5) never for anyone else.
M_WORKER_C="$M_VAULT/.locks/queue/handovers__yotamleo__himmel__HIMMEL-3290-TC-RESUME.lock"
M_WORKER_D="$M_ROOT/.locks/queue/HIMMEL-3290-TD-RESUME.lock"
m_legacy_lock "$M_WORKER_C" legN211b "$M_DOC_C" "$M_VAULT"
m_legacy_lock "$M_WORKER_D" legN212 "HIMMEL-3290-TD-RESUME.md" "$M_ROOT"
if [ -f "$M_WORKER_C/owner.json" ] && [ -f "$M_WORKER_D/owner.json" ] \
   && [ ! -d "$M_ROOT/.locks/queue/$(m_key "$KP"-3290-TC-RESUME)" ] \
   && [ ! -d "$M_ROOT/.locks/queue/$(m_key "$KP"-3290-TD-RESUME)" ]; then
    pass "T75: setup -- both legacy locks exist and NEITHER sits at its canonical key"
else
    fail "T75: setup -- legacy fixtures wrong"
fi

out="$(m_run "$M_PRIMARY" "$M_ROOT" status "$M_DOC_C")"; rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" 'legN211b'; then
    pass "T75: status <doc> finds the N211b-shape lock (wrong root + absorbed prefix): held, rc=11"
else
    fail "T75: status answered rc=$rc for a doc held under the N211b key shape: $out"
fi
out="$(m_run "$M_PRIMARY" "$M_ROOT" status "$M_DOC_D")"; rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" 'legN212'; then
    pass "T75: status <doc> finds the N212-shape lock (right root + unprefixed slug): held, rc=11"
else
    fail "T75: status answered rc=$rc for a doc held under the N212 key shape: $out"
fi
out="$(m_run "$M_PRIMARY" "$M_ROOT" status --sweep)"
if grepq "$out" 'session=legN211b' && grepq "$out" 'session=legN212'; then
    pass "T76: a sweep with no operand enumerates BOTH mis-keyed live locks"
else
    fail "T76: sweep missed a held lock: $out"
fi
out="$(m_run "$M_PRIMARY" "$M_ROOT" acquire "$M_DOC_D" tokOTHER)"; rc=$?
if [ "$rc" -eq 2 ] && [ ! -d "$M_ROOT/.locks/queue/$(m_key "$KP"-3290-TD-RESUME)" ]; then
    pass "T76: acquire refuses a second writer on a doc held under a legacy key (rc=2)"
else
    fail "T76: a second writer acquired over a legacy-keyed lock (rc=$rc): $out"
fi
m_err="$TMPDIR_ROOT/3290-sweep-err"
m_out="$(HANDOVER_DIR="$M_ROOT" HANDOVER_REGISTRY="$M_REG" bash "$LIB" status --sweep "$M_ROOT" 2>"$m_err")"
if grepq "$(cat "$m_err")" "$M_ROOT"; then
    pass "T76: an explicit-root sweep says which root it read"
else
    fail "T76: explicit-root sweep is silent about the root it read: stderr=$(cat "$m_err") stdout=$m_out"
fi

# T77: ownership -- nothing but the owner's token, for the owner's doc, ever moves a lock.
out="$(m_run "$M_PRIMARY" "$M_ROOT" release "$M_DOC_C" wrongTok)"; rc=$?
if [ "$rc" -ne 0 ] && [ -f "$M_WORKER_C/owner.json" ] && [ -f "$M_WORKER_D/owner.json" ]; then
    pass "T77: a wrong token releases nothing (rc=$rc), both legacy locks intact"
else
    fail "T77: wrong token released or damaged a lock (rc=$rc): $out"
fi
out="$(m_run "$M_PRIMARY" "$M_ROOT" release "$M_DOC_D" legN211b)"; rc=$?
if [ "$rc" -ne 0 ] && [ -f "$M_WORKER_C/owner.json" ] && [ -f "$M_WORKER_D/owner.json" ]; then
    pass "T77: N211b's token on N212's doc releases nothing (rc=$rc) -- token AND doc must both match"
else
    fail "T77: a token released a lock for a DIFFERENT doc (rc=$rc): $out"
fi
out="$(m_run "$M_PRIMARY" - heartbeat "$M_DOC_C" legN211b)"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$M_WORKER_C/owner.json" ]; then
    pass "T77: the owner's heartbeat reaches its legacy-keyed lock (rc=0)"
else
    fail "T77: heartbeat of the legacy-keyed lock failed (rc=$rc): $out"
fi
out="$(m_run "$M_PRIMARY" "$M_ROOT" release "$M_DOC_D" legN212)"; rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$M_WORKER_D" ] && [ -f "$M_WORKER_C/owner.json" ]; then
    pass "T78: N212's token + canonical spelling releases ONLY its unprefixed lock; N211b's survives intact"
else
    fail "T78: release of the N212-shape lock (rc=$rc D=$([ -d "$M_WORKER_D" ] && echo held || echo gone) C=$([ -f "$M_WORKER_C/owner.json" ] && echo held || echo GONE)): $out"
fi
out="$(m_run "$M_PRIMARY" - release "$M_DOC_C" legN211b)"; rc=$?
if [ "$rc" -eq 0 ] && [ ! -d "$M_WORKER_C" ]; then
    pass "T78: N211b's token + canonical spelling releases its wrong-root lock, HANDOVER_DIR unset"
else
    fail "T78: release of the N211b-shape lock failed (rc=$rc): $out"
fi

# --- T79: a stale legacy lock never hides a fresh one -----
# Acquire and status used to look only at the FIRST lock the scan returned, so
# a stale first match (or a stale lock at the canonical key, which skipped the
# scan entirely) let a second writer take a doc another worker still held.
M_DOC_E="$M_BUCKET/HIMMEL-3290-TE-RESUME.md"
M_DOC_F="$M_BUCKET/HIMMEL-3290-TF-RESUME.md"
: > "$M_DOC_E"; : > "$M_DOC_F"
# m_lock_at <lockdir> <session> <handover-field> <root-marker> <heartbeat-iso>
m_lock_at() {
    mkdir -p "$1"
    printf '%s' "$2" > "$1/owner"
    printf '{"session":"%s","host":"h","handover":"%s","started":"%s","heartbeat":"%s"}\n' \
        "$2" "$3" "$5" "$5" > "$1/owner.json"
    printf '%s\n' "$4" > "$1/root"
}
m_now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
M_WORKER_E1="$M_ROOT/.locks/queue/aaa-stale-E.lock"
M_WORKER_E2="$M_ROOT/.locks/queue/zzz-fresh-E.lock"
m_lock_at "$M_WORKER_E1" legOldE "$M_DOC_E" "$M_ROOT" "2020-01-01T00:00:00Z"
m_lock_at "$M_WORKER_E2" legFreshE "$M_DOC_E" "$M_ROOT" "$m_now"
out="$(m_run "$M_PRIMARY" "$M_ROOT" acquire "$M_DOC_E" tokX)"; rc=$?
if [ "$rc" -eq 2 ] && [ ! -d "$M_ROOT/.locks/queue/$(m_key "$KP"-3290-TE-RESUME)" ] \
   && [ -f "$M_WORKER_E2/owner.json" ]; then
    pass "T79: acquire refuses when a STALE legacy lock sorts before a FRESH one (rc=2)"
else
    fail "T79: a stale first legacy lock let a second writer in (rc=$rc): $out"
fi
out="$(m_run "$M_PRIMARY" "$M_ROOT" status "$M_DOC_E")"; rc=$?
if grepq "$out" 'legFreshE' && ! grepq "$out" 'legOldE'; then
    pass "T79: status reports the FRESH legacy holder, not the stale one that sorts first"
else
    fail "T79: status reported the wrong legacy holder (rc=$rc): $out"
fi
M_CANON_F="$M_ROOT/.locks/queue/$(m_key "$KP"-3290-TF-RESUME)"
M_WORKER_F="$M_ROOT/.locks/queue/HIMMEL-3290-TF-RESUME.lock"
m_lock_at "$M_CANON_F" legOldF "$M_DOC_F" "$M_ROOT" "2020-01-01T00:00:00Z"
m_lock_at "$M_WORKER_F" legFreshF "$M_DOC_F" "$M_ROOT" "$m_now"
out="$(m_run "$M_PRIMARY" "$M_ROOT" acquire "$M_DOC_F" tokY)"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$(cat "$M_CANON_F/owner" 2>/dev/null)" 'legOldF' && [ -f "$M_WORKER_F/owner.json" ]; then
    pass "T79: a stale lock at the canonical key is not taken over while a fresh legacy lock holds the doc"
else
    fail "T79: stale-canonical takeover ran over a fresh legacy lock (rc=$rc owner=$(cat "$M_CANON_F/owner" 2>/dev/null)): $out"
fi
out="$(m_run "$M_PRIMARY" "$M_ROOT" status "$M_DOC_F")"; rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" 'legFreshF' && grepq "$out" 'status: FRESH'; then
    pass "T79: status reports the FRESH legacy holder over a STALE canonical lock (rc=11 held, not 12 STALE)"
else
    fail "T79: status answered STALE/wrong holder over a fresh legacy lock (rc=$rc): $out"
fi

# --- T80: status never answers `free` for a lock it cannot rule out ----------
# (a) SYMLINK ALIAS: a lock taken through a symlinked spelling of the vault
# records the alias path, which is not a suffix of the canonical one -- the
# owner.json names the SAME file, so the doc is held. (b) A lock NAMED for this
# doc whose owner.json records a path that resolves to nothing here (another
# host's path, a doc since moved) cannot be attributed either way: it is
# reported held -- UNVERIFIED (rc=11, fail-closed like CORRUPT), never `free`.
# (c) Control: a namesake lock for a DIFFERENT, existing doc (same basename in
# another bucket) leaves this doc `free`.
M_ALIAS="$M_BASE/alias-vault"
ln -s "$M_VAULT" "$M_ALIAS"
M_DOC_G="$M_BUCKET/HIMMEL-3290-TG-RESUME.md"
M_DOC_H="$M_BUCKET/HIMMEL-3290-TH-RESUME.md"
M_DOC_I="$M_BUCKET/HIMMEL-3290-TI-RESUME.md"
mkdir -p "$M_ROOT/yotamleo/salus"
: > "$M_DOC_G"; : > "$M_DOC_H"; : > "$M_DOC_I"; : > "$M_ROOT/yotamleo/salus/HIMMEL-3290-TI-RESUME.md"
m_lock_at "$M_ROOT/.locks/queue/alias-slug__HIMMEL-3290-TG-RESUME.lock" legAliasG \
    "$M_ALIAS/handovers/yotamleo/himmel/HIMMEL-3290-TG-RESUME.md" "$M_ROOT" "$m_now"
out="$(m_run "$M_PRIMARY" "$M_ROOT" status "$M_DOC_G")"; rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" 'legAliasG'; then
    pass "T80: a lock recorded under a symlinked spelling of the doc reads held (rc=11)"
else
    fail "T80: status answered rc=$rc for a doc held under a symlink-alias spelling: $out"
fi
m_lock_at "$M_ROOT/.locks/queue/HIMMEL-3290-TH-RESUME.lock" legElsewhereH \
    "/other-host/handovers/yotamleo/himmel/HIMMEL-3290-TH-RESUME.md" "/other-host/handovers" "$m_now"
out="$(m_run "$M_PRIMARY" "$M_ROOT" status "$M_DOC_H")"; rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" 'UNVERIFIED' && ! grepq "$out" '^free$'; then
    pass "T80: a namesake lock recording an unresolvable path reads held -- UNVERIFIED (rc=11), not free"
else
    fail "T80: status answered rc=$rc for an unattributable namesake lock: $out"
fi
m_lock_at "$M_ROOT/.locks/queue/yotamleo__salus__HIMMEL-3290-TI-RESUME.lock" legSalusI \
    "$M_ROOT/yotamleo/salus/HIMMEL-3290-TI-RESUME.md" "$M_ROOT" "$m_now"
out="$(m_run "$M_PRIMARY" "$M_ROOT" status "$M_DOC_I")"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "free" ]; then
    pass "T80: control -- a namesake lock for a different existing doc leaves this one free (rc=0)"
else
    fail "T80: a different doc's namesake lock changed this doc's status (rc=$rc): $out"
fi

# --- T81-T83: generation fence -----------------------------------
# A caller that verified ownership and then stalled must not act on the lock
# generation a takeover minted in the meantime. Each test freezes one caller
# at its verify->act boundary (the _ql_test_pause seam), lets a second session
# take the lock over, then resumes the first: it must be REFUSED (rc=2, naming
# the takeover) and the new holder's lock must be left exactly as it was.
f_wait_reached() {
    local i=0
    while [ ! -e "$1.reached" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
    [ -e "$1.reached" ]
}
# The suite-wide root; a named copy so shellcheck does not track the subshell
# export of HANDOVER_DIR in the T71-T78 block into this one (SC2031).
F_HO="$TMPDIR_ROOT/handovers"
f_lockdir() { printf '%s/.locks/queue/%s.lock' "$F_HO" "$1"; }

# T81: holder A frozen mid-heartbeat; B force-takes over; A resumes.
F_DOC="$F_HO/fence-t81.md"; : > "$F_DOC"
F_LK="$(f_lockdir fence-t81)"
bash "$LIB" acquire "$F_DOC" fenceA81 >/dev/null 2>&1
F_P="$TMPDIR_ROOT/pause-t81"; : > "$F_P"
( QUEUE_LOCK_TEST_PAUSE_AT=heartbeat-verified QUEUE_LOCK_TEST_PAUSE_FILE="$F_P" \
    bash "$LIB" heartbeat "$F_DOC" fenceA81 > "$F_P.out" 2>&1; echo $? > "$F_P.rc" ) &
f_wait_reached "$F_P" || fail "T81: heartbeat never reached the pause point"
QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$F_DOC" fenceB81 >/dev/null 2>&1; b_rc=$?
rm -f "$F_P"; wait
a_rc="$(cat "$F_P.rc" 2>/dev/null)"
if [ "$b_rc" -eq 0 ] && [ "$a_rc" = 2 ] && grepq "$(cat "$F_P.out")" -i 'taken over' \
    && grep -q '"session":"fenceB81"' "$F_LK/owner.json" 2>/dev/null \
    && [ "$(cat "$F_LK/owner" 2>/dev/null)" = fenceB81 ]; then
    pass "T81: a heartbeat stalled across a takeover is refused (rc=2) and the new holder's owner.json is intact"
else
    fail "T81: stalled heartbeat after takeover: b_rc=$b_rc a_rc=$a_rc out=$(cat "$F_P.out") owner.json=$(cat "$F_LK/owner.json" 2>/dev/null)"
fi
bash "$LIB" release "$F_DOC" fenceB81 >/dev/null 2>&1

# T82: holder A frozen mid-release; B force-takes over; A resumes.
F_DOC="$F_HO/fence-t82.md"; : > "$F_DOC"
F_LK="$(f_lockdir fence-t82)"
bash "$LIB" acquire "$F_DOC" fenceA82 >/dev/null 2>&1
F_P="$TMPDIR_ROOT/pause-t82"; : > "$F_P"
( QUEUE_LOCK_TEST_PAUSE_AT=release-verified QUEUE_LOCK_TEST_PAUSE_FILE="$F_P" \
    bash "$LIB" release "$F_DOC" fenceA82 > "$F_P.out" 2>&1; echo $? > "$F_P.rc" ) &
f_wait_reached "$F_P" || fail "T82: release never reached the pause point"
QUEUE_LOCK_TAKEOVER=1 bash "$LIB" acquire "$F_DOC" fenceB82 >/dev/null 2>&1; b_rc=$?
rm -f "$F_P"; wait
a_rc="$(cat "$F_P.rc" 2>/dev/null)"
if [ "$b_rc" -eq 0 ] && [ "$a_rc" = 2 ] && grepq "$(cat "$F_P.out")" -i 'taken over' \
    && grep -q '"session":"fenceB82"' "$F_LK/owner.json" 2>/dev/null; then
    pass "T82: a release stalled across a takeover is refused (rc=2) and does not delete the new holder's lock"
else
    fail "T82: stalled release after takeover: b_rc=$b_rc a_rc=$a_rc out=$(cat "$F_P.out") owner.json=$(cat "$F_LK/owner.json" 2>/dev/null || echo GONE)"
fi
bash "$LIB" release "$F_DOC" fenceB82 >/dev/null 2>&1

# T83 (the ticket's scenario): taker A verifies a stale lock under its claim,
# stalls past the 120s claim TTL; taker B reclaims the expired claim and takes
# over; A resumes at Step 3. A must not delete B's live generation.
F_DOC="$F_HO/fence-t83.md"; : > "$F_DOC"
F_LK="$(f_lockdir fence-t83)"
bash "$LIB" acquire "$F_DOC" fenceOld83 >/dev/null 2>&1
F_P="$TMPDIR_ROOT/pause-t83"; : > "$F_P"
( QUEUE_LOCK_TTL_SECONDS=0 QUEUE_LOCK_TEST_PAUSE_AT=takeover-verified QUEUE_LOCK_TEST_PAUSE_FILE="$F_P" \
    bash "$LIB" acquire "$F_DOC" fenceA83 > "$F_P.out" 2>&1; echo $? > "$F_P.rc" ) &
f_wait_reached "$F_P" || fail "T83: taker A never reached the pause point"
_t_touch_at "$(( $(date -u +%s) - 300 ))" "$F_LK.claim"
QUEUE_LOCK_TTL_SECONDS=0 bash "$LIB" acquire "$F_DOC" fenceB83 >/dev/null 2>&1; b_rc=$?
rm -f "$F_P"; wait
a_rc="$(cat "$F_P.rc" 2>/dev/null)"
if [ "$b_rc" -eq 0 ] && [ "$a_rc" = 2 ] && grepq "$(cat "$F_P.out")" -i 'taken over' \
    && grep -q '"session":"fenceB83"' "$F_LK/owner.json" 2>/dev/null \
    && [ "$(cat "$F_LK/owner" 2>/dev/null)" = fenceB83 ] && [ ! -e "$F_LK.claim" ]; then
    pass "T83: a taker stalled past its claim TTL is fenced (rc=2) and B's new generation survives"
else
    fail "T83: stalled taker after claim reclaim: b_rc=$b_rc a_rc=$a_rc out=$(cat "$F_P.out") owner.json=$(cat "$F_LK/owner.json" 2>/dev/null || echo GONE) claim=$(ls -d "$F_LK.claim" 2>/dev/null)"
fi
bash "$LIB" release "$F_DOC" fenceB83 >/dev/null 2>&1

# T84: an unreadable gen fails CLOSED. Two failed reads must never compare
# equal, or heartbeat/release would pass the fence without knowing the
# generation. (Skipped as root: chmod 000 does not stop root reading.)
if [ "$(id -u)" -ne 0 ]; then
    F_DOC="$F_HO/fence-t84.md"; : > "$F_DOC"
    F_LK="$(f_lockdir fence-t84)"
    bash "$LIB" acquire "$F_DOC" fenceA84 >/dev/null 2>&1
    chmod 000 "$F_LK/gen"
    hb_out="$(bash "$LIB" heartbeat "$F_DOC" fenceA84 2>&1)"; hb_rc=$?
    rel_out="$(bash "$LIB" release "$F_DOC" fenceA84 2>&1)"; rel_rc=$?
    chmod 644 "$F_LK/gen" 2>/dev/null
    if [ "$hb_rc" = 2 ] && [ "$rel_rc" = 2 ] && [ -d "$F_LK" ] \
        && grep -q '"session":"fenceA84"' "$F_LK/owner.json" 2>/dev/null; then
        pass "T84: an unreadable gen fails closed -- heartbeat and release refuse (rc=2), the lock is untouched"
    else
        fail "T84: unreadable gen: hb_rc=$hb_rc rel_rc=$rel_rc hb=$hb_out rel=$rel_out lock=$(ls -d "$F_LK" 2>/dev/null || echo GONE)"
    fi
    bash "$LIB" release "$F_DOC" fenceA84 >/dev/null 2>&1
fi

# --- T85: a pre-fence takeover mints no gen file. A
# holder whose OWN lock also predates the gen fence (no gen/ at all) reads
# gen "" both before AND after such a takeover -- the gen check alone can't
# tell anything happened. The owner ARBITER file (`owner`, written O_EXCL by
# every acquire, pre-988 copies included) must fence this instead.
F_DOC="$F_HO/fence-t85.md"; : > "$F_DOC"
F_LK="$(f_lockdir fence-t85)"
bash "$LIB" acquire "$F_DOC" fenceOldA85 >/dev/null 2>&1
rm -f "$F_LK/gen"   # simulate a lock minted before the generation field existed: no gen at all
F_P="$TMPDIR_ROOT/pause-t85"; : > "$F_P"
( QUEUE_LOCK_TEST_PAUSE_AT=heartbeat-verified QUEUE_LOCK_TEST_PAUSE_FILE="$F_P" \
    bash "$LIB" heartbeat "$F_DOC" fenceOldA85 > "$F_P.out" 2>&1; echo $? > "$F_P.rc" ) &
f_wait_reached "$F_P" || fail "T85: heartbeat never reached the pause point"
# Simulate a PRE-988 takeover by hand: rm -rf + fresh mkdir + owner/owner.json,
# exactly what a legacy copy of this script leaves behind -- crucially, no
# gen/ file (m_lock_at, defined below, never writes one).
rm -rf "$F_LK"
m_lock_at "$F_LK" fenceNewB85 "$F_DOC" "$F_HO" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
rm -f "$F_P"; wait
a_rc="$(cat "$F_P.rc" 2>/dev/null)"
if [ "$a_rc" = 2 ] && grepq "$(cat "$F_P.out")" -i 'taken over' \
    && grep -q '"session":"fenceNewB85"' "$F_LK/owner.json" 2>/dev/null; then
    pass "T85: a pre-HIMMEL-988 takeover (no gen minted) still fences a stalled heartbeat via the owner arbiter"
else
    fail "T85: pre-988-style takeover not fenced: a_rc=$a_rc out=$(cat "$F_P.out") owner.json=$(cat "$F_LK/owner.json" 2>/dev/null)"
fi

# --- T86: an unreadable gen fails closed (T84, correct) but
# every takeover then refuses SILENTLY -- status and the takeover refusal
# must say WHY (the gen file is unreadable, not a real takeover) and name
# QUEUE_LOCK_FORCE_RELEASE as the recovery.
if [ "$(id -u)" -ne 0 ]; then
    F_DOC="$F_HO/fence-t86.md"; : > "$F_DOC"
    F_LK="$(f_lockdir fence-t86)"
    bash "$LIB" acquire "$F_DOC" fenceA86 >/dev/null 2>&1
    chmod 000 "$F_LK/gen"
    status_out="$(bash "$LIB" status "$F_DOC" 2>&1)"
    takeover_out="$(QUEUE_LOCK_TTL_SECONDS=0 bash "$LIB" acquire "$F_DOC" fenceB86 2>&1)"; takeover_rc=$?
    chmod 644 "$F_LK/gen" 2>/dev/null
    if grepq "$status_out" -i 'unreadable' && grepq "$status_out" -i 'QUEUE_LOCK_FORCE_RELEASE' \
        && [ "$takeover_rc" = 2 ] && grepq "$takeover_out" -i 'unreadable' \
        && grepq "$takeover_out" -i 'QUEUE_LOCK_FORCE_RELEASE' \
        && grep -q '"session":"fenceA86"' "$F_LK/owner.json" 2>/dev/null; then
        pass "T86: an unreadable gen names the cause in status + takeover output and points at QUEUE_LOCK_FORCE_RELEASE"
    else
        fail "T86: unreadable gen silent: status=$status_out takeover_rc=$takeover_rc takeover=$takeover_out owner.json=$(cat "$F_LK/owner.json" 2>/dev/null)"
    fi
    bash "$LIB" release "$F_DOC" fenceA86 >/dev/null 2>&1
fi

# --- T87: same pre-988 takeover as T85,
# but against RELEASE rather than heartbeat -- the release path re-verifies
# gen+arbiter independently (see _ql_read_arbiter's call site above release's
# rm -rf) and must refuse just as heartbeat does.
F_DOC="$F_HO/fence-t87.md"; : > "$F_DOC"
F_LK="$(f_lockdir fence-t87)"
bash "$LIB" acquire "$F_DOC" fenceOldA87 >/dev/null 2>&1
rm -f "$F_LK/gen"   # simulate a lock minted before the generation field existed: no gen at all
F_P="$TMPDIR_ROOT/pause-t87"; : > "$F_P"
( QUEUE_LOCK_TEST_PAUSE_AT=release-verified QUEUE_LOCK_TEST_PAUSE_FILE="$F_P" \
    bash "$LIB" release "$F_DOC" fenceOldA87 > "$F_P.out" 2>&1; echo $? > "$F_P.rc" ) &
f_wait_reached "$F_P" || fail "T87: release never reached the pause point"
rm -rf "$F_LK"
m_lock_at "$F_LK" fenceNewB87 "$F_DOC" "$F_HO" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
rm -f "$F_P"; wait
a_rc="$(cat "$F_P.rc" 2>/dev/null)"
if [ "$a_rc" = 2 ] && grepq "$(cat "$F_P.out")" -i 'taken over' \
    && grep -q '"session":"fenceNewB87"' "$F_LK/owner.json" 2>/dev/null; then
    pass "T87: a pre-HIMMEL-988 takeover (no gen minted) still fences a stalled release via the owner arbiter"
else
    fail "T87: pre-988-style takeover not fenced on release: a_rc=$a_rc out=$(cat "$F_P.out") owner.json=$(cat "$F_LK/owner.json" 2>/dev/null)"
fi

# --- T7036a-c: release over a lock with no readable owner.json. The token
# check used to be skipped for it, so a stranger's release deleted a lock a
# taker had branded (owner arbiter + gen) but not yet finished -- and the
# generation re-check passed because both were branded before release read
# them. The arbiter names the holder; a stranger is refused, the holder's own
# ownerless lock still cleans up, but an unbranded husk must fail closed.
f_wait_reached_or_rc() {
    local i=0
    while [ ! -e "$1.reached" ] && [ ! -e "$1.rc" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
    [ -e "$1.reached" ] || [ -e "$1.rc" ]
}
F_DOC="$F_HO/fence-t7036a.md"; : > "$F_DOC"
F_LK="$(f_lockdir fence-t7036a)"
bash "$LIB" acquire "$F_DOC" tokA7036 >/dev/null 2>&1
rm -f "$F_LK/owner.json"     # B's half-built generation: arbiter + gen, no owner.json yet
printf '%s' tokB7036 > "$F_LK/owner"; printf '%s' genB7036-0001 > "$F_LK/gen"
F_P="$TMPDIR_ROOT/pause-t7036a"; : > "$F_P"
( QUEUE_LOCK_TEST_PAUSE_AT=release-verified QUEUE_LOCK_TEST_PAUSE_FILE="$F_P" \
    bash "$LIB" release "$F_DOC" tokA7036 > "$F_P.out" 2>&1; echo $? > "$F_P.rc" ) &
f_wait_reached_or_rc "$F_P" || fail "T7036a: release neither reached the pause nor finished"
printf '{"session":"tokB7036","host":"h","handover":"%s","started":"2026-10-22T00:00:00Z","heartbeat":"2026-10-22T00:00:00Z"}\n' \
    "$F_DOC" > "$F_LK/owner.json"     # B finishes its acquire
rm -f "$F_P"; wait
a_rc="$(cat "$F_P.rc" 2>/dev/null)"
if [ "$a_rc" = 2 ] && grep -q '"session":"tokB7036"' "$F_LK/owner.json" 2>/dev/null \
    && [ "$(cat "$F_LK/owner" 2>/dev/null)" = tokB7036 ]; then
    pass "T7036a: a release over a half-built lock is refused (rc=2) and the taker's finished lock survives"
else
    fail "T7036a: release over a half-built lock: a_rc=$a_rc out=$(cat "$F_P.out") owner.json=$(cat "$F_LK/owner.json" 2>/dev/null || echo GONE)"
fi
rm -rf "$F_LK"

F_DOC="$F_HO/fence-t7036b.md"; : > "$F_DOC"
F_LK="$(f_lockdir fence-t7036b)"
bash "$LIB" acquire "$F_DOC" tokOwn7036 >/dev/null 2>&1
rm -f "$F_LK/owner.json"     # the holder's own lock lost its owner.json; the arbiter still names it
out="$(bash "$LIB" release "$F_DOC" tokOwn7036 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$F_LK" ]; then
    pass "T7036b: control -- a holder's own lock without owner.json still releases (rc=0)"
else
    fail "T7036b: own ownerless lock: rc=$rc out=$out lock=$(ls -d "$F_LK" 2>/dev/null || echo GONE)"
fi

F_DOC="$F_HO/fence-t7036c.md"; : > "$F_DOC"
F_LK="$(f_lockdir fence-t7036c)"
mkdir -p "$F_LK"     # indistinguishable from a fresh acquire before its owner brand
out="$(bash "$LIB" release "$F_DOC" tokAny7036 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && [ -d "$F_LK" ]; then
    pass "T7036c: an unbranded lock refuses release (rc=2); manual recovery must be explicit"
else
    fail "T7036c: empty husk: rc=$rc out=$out lock=$(ls -d "$F_LK" 2>/dev/null || echo GONE)"
fi
rm -rf "$F_LK"

# --- T88-T95: a live worker must not silently outrun the TTL. The
# AGING warning used to live in `status` alone, which a worker never calls between
# acquire and release; the harness now self-heartbeats the session's own locks
# (PostToolUse hook -> `self-heartbeat`), and a lock whose holder's transcript
# is still being written on this host is LIVE, not stale, whatever its age.
A_HO="$TMPDIR_ROOT/handovers/HIMMEL-2318-test"
mkdir -p "$A_HO"
a_lockdir() { printf '%s/.locks/queue/HIMMEL-2318-test__%s.lock' "$TMPDIR_ROOT/handovers" "$1"; }
# a_backdate <lockdir> <iso> -- rewrite owner.json's heartbeat in place.
a_backdate() { sed -i.bak "s/\"heartbeat\":\"[^\"]*\"/\"heartbeat\":\"$2\"/" "$1/owner.json" && rm -f "$1/owner.json.bak"; }
a_hb() { _hp_json_field "$(cat "$1/owner.json" 2>/dev/null)" heartbeat; printf '%s' "$_HP_FIELD"; }
OLD_HB="2020-01-01T00:00:00Z"

# T88: heartbeat on an AGING lock says so (it was aging until this refresh).
A_DOC="$A_HO/aging-hb.md"; : > "$A_DOC"; A_LK="$(a_lockdir aging-hb)"
bash "$LIB" acquire "$A_DOC" ager88 >/dev/null 2>&1
a_backdate "$A_LK" "$OLD_HB"
err="$(QUEUE_LOCK_TTL_SECONDS=300000000 bash "$LIB" heartbeat "$A_DOC" ager88 2>&1 1>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$err" 'AGING' && [ "$(a_hb "$A_LK")" != "$OLD_HB" ]; then
    pass "T88: heartbeat on a lock past half-TTL warns AGING and still refreshes"
else
    fail "T88: heartbeat aging warning (rc=$rc err=$err hb=$(a_hb "$A_LK"))"
fi

# T89: release of an AGING lock says so -- the worker outran half its TTL unseen.
a_backdate "$A_LK" "$OLD_HB"
err="$(QUEUE_LOCK_TTL_SECONDS=300000000 bash "$LIB" release "$A_DOC" ager88 2>&1 1>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$err" 'AGING' && [ ! -d "$A_LK" ]; then
    pass "T89: release of a lock past half-TTL warns AGING and still releases"
else
    fail "T89: release aging warning (rc=$rc err=$err)"
fi

# T90: self-heartbeat (the hook verb) refreshes THIS session's own lock,
# silently, rc 0 -- and never a lock another session acquired.
A_DOC="$A_HO/self-hb.md"; : > "$A_DOC"; A_LK="$(a_lockdir self-hb)"
A_DOC_B="$A_HO/self-hb-other.md"; : > "$A_DOC_B"; A_LK_B="$(a_lockdir self-hb-other)"
QUEUE_LOCK_SESSION_SCOPE=scope-mine bash "$LIB" acquire "$A_DOC" mine90 >/dev/null 2>&1
QUEUE_LOCK_SESSION_SCOPE=scope-other bash "$LIB" acquire "$A_DOC_B" other90 >/dev/null 2>&1
a_backdate "$A_LK" "$OLD_HB"; a_backdate "$A_LK_B" "$OLD_HB"
out="$(printf '{"session_id":"scope-mine"}' | QUEUE_LOCK_SESSION_SCOPE=scope-mine bash "$LIB" self-heartbeat 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$(a_hb "$A_LK")" != "$OLD_HB" ]; then
    pass "T90: self-heartbeat refreshes the session's own lock, silent, rc 0"
else
    fail "T90: self-heartbeat own lock (rc=$rc out=$out hb=$(a_hb "$A_LK"))"
fi
if [ "$(a_hb "$A_LK_B")" = "$OLD_HB" ]; then
    pass "T90: self-heartbeat never touches another session's lock"
else
    fail "T90: self-heartbeat refreshed a foreign session's lock (hb=$(a_hb "$A_LK_B"))"
fi

# T91: with no scope in the env (a hook process), the scope comes from the
# hook payload's session_id.
a_backdate "$A_LK" "$OLD_HB"
out="$(printf '{"session_id":"scope-mine","hook_event_name":"PostToolUse"}' \
    | env -u QUEUE_LOCK_SESSION_SCOPE -u CLAUDE_CODE_SESSION_ID bash "$LIB" self-heartbeat 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$(a_hb "$A_LK")" != "$OLD_HB" ]; then
    pass "T91: self-heartbeat takes its session scope from the hook payload's session_id"
else
    fail "T91: payload-scoped self-heartbeat (rc=$rc out=$out hb=$(a_hb "$A_LK"))"
fi

# T92: throttled -- a heartbeat younger than QUEUE_LOCK_SELF_HEARTBEAT_SECONDS
# (default 300) is left alone, so a hook firing on every tool call does not
# rewrite owner.json every time.
RECENT_HB="$(_t_date_at "$(( $(date -u +%s) - 60 ))" +%Y-%m-%dT%H:%M:%SZ)"
a_backdate "$A_LK" "$RECENT_HB"
printf '{"session_id":"scope-mine"}' | QUEUE_LOCK_SESSION_SCOPE=scope-mine bash "$LIB" self-heartbeat >/dev/null 2>&1
if [ "$(a_hb "$A_LK")" = "$RECENT_HB" ]; then
    pass "T92: self-heartbeat skips a lock heartbeated within the throttle window"
else
    fail "T92: self-heartbeat rewrote a 60s-old heartbeat (hb=$(a_hb "$A_LK"))"
fi

# T93: self-heartbeat records the hook's transcript_path as the lock's
# liveness marker.
A_TR="$TMPDIR_ROOT/transcript-93.jsonl"; : > "$A_TR"
a_backdate "$A_LK" "$OLD_HB"
printf '{"session_id":"scope-mine","transcript_path":"%s"}' "$A_TR" \
    | QUEUE_LOCK_SESSION_SCOPE=scope-mine bash "$LIB" self-heartbeat >/dev/null 2>&1
if grep -qF "transcript=$A_TR" "$A_LK/liveness" 2>/dev/null && grep -q "^host=" "$A_LK/liveness" 2>/dev/null; then
    pass "T93: self-heartbeat records host + transcript_path in the lock's liveness marker"
else
    fail "T93: liveness marker missing/incomplete ($(cat "$A_LK/liveness" 2>/dev/null || echo MISSING))"
fi

# T94: staleness is a liveness probe -- a heartbeat past the TTL whose holder's
# transcript on THIS host is fresh is LIVE: status FRESH (rc 11), acquire
# refused (rc 2). Once the transcript itself ages past the TTL, or the marker
# names another host, the lock is STALE again.
a_backdate "$A_LK" "$OLD_HB"
touch "$A_TR"
err="$(bash "$LIB" status "$A_DOC" 2>&1 1>/dev/null)"; rc=$?
out="$(bash "$LIB" acquire "$A_DOC" taker94 2>&1)"; a_rc=$?
if [ "$rc" -eq 11 ] && grepq "$err" -i 'transcript' && [ "$a_rc" -eq 2 ] \
    && grep -q '"session":"mine90"' "$A_LK/owner.json"; then
    pass "T94: stale heartbeat + fresh holder transcript on this host -> LIVE (status 11, acquire refused)"
else
    fail "T94: liveness probe (status rc=$rc err=$err acquire rc=$a_rc out=$out)"
fi
_t_touch_at "$(( $(date -u +%s) - 30000 ))" "$A_TR"
bash "$LIB" status "$A_DOC" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 12 ]; then
    pass "T94: a transcript older than the TTL does not keep the lock alive (STALE, rc 12)"
else
    fail "T94: aged transcript still kept the lock alive (rc=$rc)"
fi
touch "$A_TR"
printf 'host=some-other-host\ntranscript=%s\n' "$A_TR" > "$A_LK/liveness"
bash "$LIB" status "$A_DOC" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 12 ]; then
    pass "T94: a liveness marker naming another host is not probed (STALE, rc 12)"
else
    fail "T94: foreign-host liveness marker kept the lock alive (rc=$rc)"
fi
# A marker for this host, fresh transcript, but owner.json records another host:
# the marker does not describe the recorded holder, so it proves nothing.
touch "$A_TR"
printf 'host=%s\ntranscript=%s\n' "$(hostname 2>/dev/null)" "$A_TR" > "$A_LK/liveness"
sed -i.bak 's/"host":"[^"]*"/"host":"other-host"/' "$A_LK/owner.json" && rm -f "$A_LK/owner.json.bak"
bash "$LIB" status "$A_DOC" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 12 ]; then
    pass "T94: a liveness marker not matching owner.json's host is not probed (STALE, rc 12)"
else
    fail "T94: marker/owner host mismatch kept the lock alive (rc=$rc)"
fi

# T95: release drops the lock, and a self-heartbeat with nothing registered, a
# garbage payload, or no scope at all is a silent rc 0 (it runs as a hook).
bash "$LIB" release "$A_DOC" mine90 >/dev/null 2>&1
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$A_DOC_B" >/dev/null 2>&1
out="$(printf 'not json' | QUEUE_LOCK_SESSION_SCOPE=scope-mine bash "$LIB" self-heartbeat 2>&1)"; rc=$?
out2="$(env -u QUEUE_LOCK_SESSION_SCOPE -u CLAUDE_CODE_SESSION_ID bash "$LIB" self-heartbeat </dev/null 2>&1)"; rc2=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$rc2" -eq 0 ] && [ -z "$out2" ] && [ ! -d "$A_LK" ]; then
    pass "T95: self-heartbeat with nothing to do (or a garbage payload / no scope) is a silent rc 0"
else
    fail "T95: idle self-heartbeat (rc=$rc out=$out rc2=$rc2 out2=$out2)"
fi

# T95a-d: a lock acquired ON BEHALF of another session (QUEUE_LOCK_ON_BEHALF=1)
# is never kept live by the invoker's self-heartbeat, so the sweep still sees it
# idle; the real owner binds it with `adopt`, after which the OWNER's hook keeps
# it fresh and the invoker's still cannot.
B_DOC="$A_HO/on-behalf.md"; : > "$B_DOC"; B_LK="$(a_lockdir on-behalf)"
B_TR="$TMPDIR_ROOT/transcript-95a.jsonl"; : > "$B_TR"
b_out="$(QUEUE_LOCK_SESSION_SCOPE=scope-invoker QUEUE_LOCK_ON_BEHALF=1 bash "$LIB" acquire "$B_DOC" behalf95 2>/dev/null)"; b_rc=$?
a_backdate "$B_LK" "$OLD_HB"
printf '{"session_id":"scope-invoker","transcript_path":"%s"}' "$B_TR" \
    | QUEUE_LOCK_SESSION_SCOPE=scope-invoker bash "$LIB" self-heartbeat >/dev/null 2>&1
# shellcheck disable=SC2016  # the backticks are literal in the token line
if [ "$b_rc" -eq 0 ] && grepq "$b_out" 'release-token: `behalf95`' \
    && [ "$(a_hb "$B_LK")" = "$OLD_HB" ] && [ ! -f "$B_LK/liveness" ]; then
    pass "T95a: an on-behalf lock is not refreshed by the invoker's self-heartbeat and carries no liveness marker"
else
    fail "T95a: invoker kept an on-behalf lock alive (rc=$b_rc hb=$(a_hb "$B_LK") liveness=$(cat "$B_LK/liveness" 2>/dev/null || echo none))"
fi
bash "$LIB" status "$B_DOC" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 12 ]; then
    pass "T95b: the on-behalf lock reads STALE (rc 12), so the sweep's idle detection still fires"
else
    fail "T95b: on-behalf lock status rc=$rc (want 12)"
fi
bad_out="$(QUEUE_LOCK_SESSION_SCOPE=scope-owner bash "$LIB" adopt "$B_DOC" wrong-token 2>&1)"; bad_rc=$?
none_out="$(env -u QUEUE_LOCK_SESSION_SCOPE -u CLAUDE_CODE_SESSION_ID bash "$LIB" adopt "$B_DOC" behalf95 2>&1)"; none_rc=$?
# the session's registration dir under the token dir: the scope digest is the
# only thing the hook reads, so "registered nothing" means this dir is absent or empty.
t95_digest() { if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -d' ' -f1; else printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; fi; }
t95_sdir() { printf '%s/xdg/himmel-queue-lock/scope.%s' "$TMPDIR_ROOT" "$(t95_digest "$1")"; }
t95_count() { local n=0 f; for f in "$@"; do [ -f "$f" ] && n=$((n + 1)); done; printf '%s' "$n"; }
t95_registered() { [ -d "$1" ] && [ -n "$(ls -A "$1" 2>/dev/null)" ]; }
printf '{"session_id":"scope-owner","transcript_path":"%s"}' "$B_TR" \
    | QUEUE_LOCK_SESSION_SCOPE=scope-owner bash "$LIB" self-heartbeat >/dev/null 2>&1
if [ "$bad_rc" -eq 2 ] && [ "$none_rc" -eq 2 ] && [ "$(a_hb "$B_LK")" = "$OLD_HB" ] \
    && ! t95_registered "$(t95_sdir scope-owner)" && [ ! -f "$B_LK/liveness" ] \
    && [ "$(t95_count "$TMPDIR_ROOT/xdg/himmel-queue-lock/$(t95_digest "scope-owner|$B_DOC")".*)" = 0 ]; then
    pass "T95c: adopt refuses a wrong token and a missing session scope (rc 2), registering nothing (no sidecar, no token file, no liveness marker, the owner's hook still cannot refresh)"
else
    fail "T95c: adopt refusals (wrong rc=$bad_rc out=$bad_out; no-scope rc=$none_rc out=$none_out; registered=$(ls -A "$(t95_sdir scope-owner)" 2>/dev/null))"
fi

# T95e: adopt must not report success when the registration could not be
# written: here the token dir path is occupied by a regular file.
T95E_XDG="$TMPDIR_ROOT/xdg-blocked-95e"; mkdir -p "$T95E_XDG"; chmod 700 "$T95E_XDG"; : > "$T95E_XDG/himmel-queue-lock"
e_out="$(XDG_RUNTIME_DIR="$T95E_XDG" QUEUE_LOCK_SESSION_SCOPE=scope-owner bash "$LIB" adopt "$B_DOC" behalf95 2>&1)"; e_rc=$?
if [ "$e_rc" -eq 1 ] && ! grepq "$e_out" 'adopted' && grepq "$e_out" 'nothing registered'; then
    pass "T95e: adopt exits 1 and prints no success line when the registration cannot be written"
else
    fail "T95e: adopt reported success without registering (rc=$e_rc out=$e_out)"
fi

# T95f: the 40b092df4 fix. adopt persists the token it VALIDATED, never a
# second read of owner.json: frozen between the check and the write (the
# _ql_test_pause seam), a takeover by another holder must leave NOTHING
# registered for the adopter -- neither the old token nor the new holder's --
# and the new holder's lock must carry no liveness marker from the adopter.
F95_DOC="$A_HO/adopt-race.md"; : > "$F95_DOC"; F95_LK="$(a_lockdir adopt-race)"
QUEUE_LOCK_SESSION_SCOPE=scope-invoker QUEUE_LOCK_ON_BEHALF=1 bash "$LIB" acquire "$F95_DOC" adoptA95 >/dev/null 2>&1
F95_P="$TMPDIR_ROOT/pause-t95f"; : > "$F95_P"
F95_CFG="$TMPDIR_ROOT/cfg-95f"; mkdir -p "$F95_CFG/projects/p"; : > "$F95_CFG/projects/p/racer95.jsonl"
( CLAUDE_CONFIG_DIR="$F95_CFG" CLAUDE_CODE_SESSION_ID=racer95 QUEUE_LOCK_SESSION_SCOPE=scope-racer QUEUE_LOCK_TEST_PAUSE_AT=adopt-verified QUEUE_LOCK_TEST_PAUSE_FILE="$F95_P" \
    bash "$LIB" adopt "$F95_DOC" adoptA95 > "$F95_P.out" 2>&1; echo $? > "$F95_P.rc" ) &
f_wait_reached "$F95_P" || fail "T95f: adopt never reached the pause point"
QUEUE_LOCK_TAKEOVER=1 CLAUDE_CODE_SESSION_ID="" bash "$LIB" acquire "$F95_DOC" adoptB95 >/dev/null 2>&1
rm -f "$F95_P"; wait
f_rc="$(cat "$F95_P.rc" 2>/dev/null)"
if [ "$f_rc" = 2 ] && ! t95_registered "$(t95_sdir scope-racer)" \
    && [ ! -f "$F95_LK/liveness" ] && grep -q '"session":"adoptB95"' "$F95_LK/owner.json" 2>/dev/null; then
    pass "T95f: an adopt frozen across a takeover registers nothing for either holder and leaves the new holder's lock untouched"
else
    fail "T95f: adopt across takeover (rc=$f_rc out=$(cat "$F95_P.out" 2>/dev/null) registered=$(ls -A "$(t95_sdir scope-racer)" 2>/dev/null))"
fi
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$F95_DOC" >/dev/null 2>&1
ad_out="$(QUEUE_LOCK_SESSION_SCOPE=scope-owner bash "$LIB" adopt "$B_DOC" behalf95 2>&1)"; ad_rc=$?
printf '{"session_id":"scope-invoker","transcript_path":"%s"}' "$B_TR" \
    | QUEUE_LOCK_SESSION_SCOPE=scope-invoker bash "$LIB" self-heartbeat >/dev/null 2>&1
inv_hb="$(a_hb "$B_LK")"
printf '{"session_id":"scope-owner","transcript_path":"%s"}' "$B_TR" \
    | QUEUE_LOCK_SESSION_SCOPE=scope-owner bash "$LIB" self-heartbeat >/dev/null 2>&1
if [ "$ad_rc" -eq 0 ] && [ "$inv_hb" = "$OLD_HB" ] && [ "$(a_hb "$B_LK")" != "$OLD_HB" ] \
    && grep -qF "transcript=$B_TR" "$B_LK/liveness" 2>/dev/null; then
    pass "T95d: after adopt the owner's self-heartbeat refreshes the lock and records its transcript; the invoker's still does not"
else
    fail "T95d: adopt binding (rc=$ad_rc out=$ad_out invoker-hb=$inv_hb owner-hb=$(a_hb "$B_LK"))"
fi
bash "$LIB" release "$B_DOC" behalf95 >/dev/null 2>&1

# T95g: the hook's digest spawn count does not depend on how many OTHER
# sessions' sidecars sit in the token dir (a flat layout hashed every foreign
# sidecar on every tool call). A sha256sum
# shim on PATH counts the digests; the same self-heartbeat runs with no foreign
# sidecars and with thousands, flat and in other sessions' scope dirs.
G_DOC="$A_HO/spawn-count.md"; : > "$G_DOC"
QUEUE_LOCK_SESSION_SCOPE=scope-spawn bash "$LIB" acquire "$G_DOC" spawn95 >/dev/null 2>&1
G_SHIM="$TMPDIR_ROOT/shim-95g"; mkdir -p "$G_SHIM"; G_LOG="$TMPDIR_ROOT/shim-95g.log"
G_SHA_NAME=sha256sum; command -v sha256sum >/dev/null 2>&1 || G_SHA_NAME=shasum
G_REAL_SHA="$(command -v "$G_SHA_NAME" 2>/dev/null)"
printf '#!/bin/sh\necho x >> "%s"\nexec "%s" "$@"\n' "$G_LOG" "${G_REAL_SHA:-/nonexistent}" > "$G_SHIM/$G_SHA_NAME"
chmod +x "$G_SHIM/$G_SHA_NAME"
g_count() {
    : > "$G_LOG"
    printf '{"session_id":"scope-spawn"}' \
        | PATH="$G_SHIM:$PATH" QUEUE_LOCK_SESSION_SCOPE=scope-spawn bash "$LIB" self-heartbeat >/dev/null 2>&1
    # read-sink-ok: G_LOG is this test's own scratch log under TMPDIR_ROOT
    wc -l < "$G_LOG" | tr -d ' '
}
G_TOK="$TMPDIR_ROOT/xdg/himmel-queue-lock"
g_before="$(g_count)"
g_i=0
while [ "$g_i" -lt 2000 ]; do
    printf 'x\ny\n' > "$G_TOK/foreign-flat-$g_i.doc"
    g_i=$((g_i + 1))
done
g_d=0
while [ "$g_d" -lt 20 ]; do
    mkdir -p "$G_TOK/scope.foreign-$g_d"
    g_i=0
    while [ "$g_i" -lt 100 ]; do
        printf 'x\ny\n' > "$G_TOK/scope.foreign-$g_d/f$g_i.doc"
        g_i=$((g_i + 1))
    done
    g_d=$((g_d + 1))
done
g_after="$(g_count)"
rm -rf "$G_TOK"/foreign-flat-*.doc "$G_TOK"/scope.foreign-*
if [ -n "$G_REAL_SHA" ] && [ "$g_before" -ge 1 ] && [ "$g_before" = "$g_after" ]; then
    pass "T95g: self-heartbeat runs $g_before digest(s) with 0 foreign sidecars and $g_after with 4000 (constant)"
else
    fail "T95g: digest spawns grew with foreign sidecars (before=$g_before after=$g_after real=$G_REAL_SHA)"
fi
QUEUE_LOCK_SESSION_SCOPE=scope-spawn bash "$LIB" release "$G_DOC" spawn95 >/dev/null 2>&1

# T95h: the hook drops a registration whose lock dir is gone (token file and
# sidecar), keeps one whose lock is still held, and never touches another
# session's registrations.
H_DOC1="$A_HO/prune-1.md"; : > "$H_DOC1"; H_LK1="$(a_lockdir prune-1)"
H_DOC2="$A_HO/prune-2.md"; : > "$H_DOC2"; H_LK2="$(a_lockdir prune-2)"
QUEUE_LOCK_SESSION_SCOPE=scope-prune bash "$LIB" acquire "$H_DOC1" prune95a >/dev/null 2>&1
QUEUE_LOCK_SESSION_SCOPE=scope-prune bash "$LIB" acquire "$H_DOC2" prune95b >/dev/null 2>&1
H_SD="$(t95_sdir scope-prune)"
H_FSD="$(t95_sdir scope-foreign)"; H_FKEEP="$H_FSD/$(t95_digest "scope-foreign|$H_DOC2").foreign95.doc"
mkdir -p "$H_FSD"; printf 'x\n%s\n' "$(dirname "$H_LK2")/foreign-gone.lock" > "$H_FKEEP"
h_regs_before="$(t95_count "$H_SD"/*.doc)"
h_toks_before="$(t95_count "$G_TOK/$(t95_digest "scope-prune|$H_DOC1")".*)"
h_dead_before="$(t95_count "$H_SD/$(t95_digest "scope-prune|$H_DOC1")".*.doc)"
rm -rf "$H_LK1"
printf '{"session_id":"scope-prune"}' | QUEUE_LOCK_SESSION_SCOPE=scope-prune bash "$LIB" self-heartbeat >/dev/null 2>&1
h_regs_after="$(t95_count "$H_SD"/*.doc)"
h_dead_after="$(t95_count "$H_SD/$(t95_digest "scope-prune|$H_DOC1")".*.doc)"
h_held_after="$(t95_count "$H_SD/$(t95_digest "scope-prune|$H_DOC2")".*.doc)"
h_toks="$(t95_count "$G_TOK/$(t95_digest "scope-prune|$H_DOC1")".*)"
if [ "$h_regs_before" = 2 ] && [ "$h_regs_after" = 1 ] && [ "$h_toks_before" = 1 ] && [ "$h_toks" = 0 ] \
    && [ "$h_dead_before" = 1 ] && [ "$h_dead_after" = 0 ] && [ "$h_held_after" = 1 ] \
    && [ -d "$H_LK2" ] && [ -f "$H_FKEEP" ]; then
    pass "T95h: the hook prunes a registration whose lock dir is gone, keeps a held one, and leaves foreign sidecars alone"
else
    fail "T95h: prune (regs $h_regs_before -> $h_regs_after, token files for the dead lock before/after: $h_toks_before/$h_toks, dead sidecar before/after: $h_dead_before/$h_dead_after, held sidecar after: $h_held_after, held lock present: $([ -d "$H_LK2" ] && echo y || echo n), foreign sidecar kept: $([ -f "$H_FKEEP" ] && echo y || echo n))"
fi
rm -rf "$H_FSD"
QUEUE_LOCK_SESSION_SCOPE=scope-prune bash "$LIB" release "$H_DOC2" prune95b >/dev/null 2>&1

# T95i: a registration whose lock's PARENT dir is missing (an unmounted or
# moved handover root) is not "the lock is gone": the hook keeps the sidecar
# and the token file.
I_SD="$(t95_sdir scope-prune)"; mkdir -p "$I_SD"
I_TOK="$G_TOK/orphan-parent-95i"
printf 'tok95i\n' > "$I_TOK"
printf '/some/doc.md\n%s\n' "$TMPDIR_ROOT/no-such-root/.locks/queue/x.lock" > "$I_SD/orphan-parent-95i.doc"
printf '{"session_id":"scope-prune"}' | QUEUE_LOCK_SESSION_SCOPE=scope-prune bash "$LIB" self-heartbeat >/dev/null 2>&1
if [ -f "$I_SD/orphan-parent-95i.doc" ] && [ -f "$I_TOK" ]; then
    pass "T95i: the hook keeps a registration whose lock's parent dir is missing (sidecar and token file)"
else
    fail "T95i: hook pruned a registration under a missing root (sidecar=$([ -f "$I_SD/orphan-parent-95i.doc" ] && echo kept || echo GONE) token=$([ -f "$I_TOK" ] && echo kept || echo GONE))"
fi
rm -f "$I_SD/orphan-parent-95i.doc" "$I_TOK"

# T95j: adopt when the session's registration dir cannot be created (the
# scope.<digest> path is occupied by a regular file): rc 1, no success line,
# and the token file it wrote is taken back.
J_DOC="$A_HO/occupied.md"; : > "$J_DOC"
QUEUE_LOCK_SESSION_SCOPE=scope-invoker QUEUE_LOCK_ON_BEHALF=1 bash "$LIB" acquire "$J_DOC" occupied95 >/dev/null 2>&1; j_arc=$?
: > "$(t95_sdir scope-occupied)"
j_out="$(QUEUE_LOCK_SESSION_SCOPE=scope-occupied bash "$LIB" adopt "$J_DOC" occupied95 2>&1)"; j_rc=$?
if [ "$j_arc" -eq 0 ] && [ "$j_rc" -eq 1 ] && ! grepq "$j_out" 'adopted' && grepq "$j_out" 'nothing registered' \
    && [ "$(t95_count "$G_TOK/$(t95_digest "scope-occupied|$J_DOC")".*)" = 0 ]; then
    pass "T95j: adopt exits 1, prints no success line and leaves no token file when the sidecar cannot be written"
else
    fail "T95j: adopt with an occupied registration dir (acquire rc=$j_arc adopt rc=$j_rc out=$j_out)"
fi
rm -f "$(t95_sdir scope-occupied)"
QUEUE_LOCK_FORCE_RELEASE=1 bash "$LIB" release "$J_DOC" >/dev/null 2>&1

# --- T96-T102: a lock past its TTL whose owner is PROVABLY dead
# reads STALE-DEAD and `status --sweep --reap-dead` releases only such locks.
# Provably dead = owner host is this host, the session token is <host>-pid<N>
# with no live pid N, and no live claude process names the lock's doc.
D_ROOT="$TMPDIR_ROOT/dead-root"
D_QDIR="$D_ROOT/.locks/queue"
mkdir -p "$D_QDIR"
D_HOST="$(hostname 2>/dev/null)"
sleep 0 & D_DEAD_PID=$!
wait "$D_DEAD_PID" 2>/dev/null
D_OLD_HB="2000-01-01T00:00:00Z"
# d_lock <slug> <session> <host> <doc-stem> -- hand-built lock, ancient heartbeat.
d_lock() {
    mkdir -p "$D_QDIR/$1.lock"
    printf '{"session":"%s","host":"%s","handover":"/x/%s.md","started":"%s","heartbeat":"%s"}\n' \
        "$2" "$3" "$4" "$D_OLD_HB" "$D_OLD_HB" > "$D_QDIR/$1.lock/owner.json"
}
d_lock dead-worker "$D_HOST-pid$D_DEAD_PID" "$D_HOST" "HIMMEL-5541-fixture-dead-worker"
d_lock alive-worker "$D_HOST-pid$$" "$D_HOST" "HIMMEL-5541-fixture-alive-worker"
d_lock otherhost-worker "other-host-pid$D_DEAD_PID" "other-host" "HIMMEL-5541-fixture-otherhost-worker"
d_lock opaque-worker "legacy-opaque-token" "$D_HOST" "HIMMEL-5541-fixture-opaque-worker"
d_lock claude-worker "$D_HOST-pid$D_DEAD_PID" "$D_HOST" "HIMMEL-5541-fixture-claude-worker"
# A live claude session whose command line names the doc: the owner pid is gone
# but the session is not, so the lock is not provably dead.
( exec -a claude bash -c 'sleep 60; :' _ HIMMEL-5541-fixture-claude-worker ) &
D_CLAUDE_PID=$!
# Same for a wrapped session that is not named claude (node launcher, wrapper).
d_lock wrapped-worker "$D_HOST-pid$D_DEAD_PID" "$D_HOST" "HIMMEL-5541-fixture-wrapped-worker"
( exec -a node-wrapper bash -c 'sleep 60; :' _ HIMMEL-5541-fixture-wrapped-worker ) &
D_WRAPPED_PID=$!
# And one that carries the doc only in its environment, never on argv. Reading
# another process's environment needs /proc, so macOS has no such lock to test.
D_ENV_PID=""
if [ -r /proc/self/environ ]; then
    d_lock env-worker "$D_HOST-pid$D_DEAD_PID" "$D_HOST" "HIMMEL-5541-fixture-env-worker"
    ( HIMMEL_5541_FIXTURE_DOC=HIMMEL-5541-fixture-env-worker exec sleep 60 ) &
    D_ENV_PID=$!
fi
sleep 0.3
out="$(HANDOVER_DIR="$D_ROOT" bash "$LIB" status --sweep 2>/dev/null)"; rc=$?
if grepq "$out" "slug=dead-worker .*status=STALE-DEAD" && [ "$rc" -eq 20 ]; then
    pass "T96: past-TTL lock with a dead owner pid and no claude session reads STALE-DEAD (rc 20)"
else
    fail "T96: dead-owner lock not STALE-DEAD (rc=$rc out=$out)"
fi
if grepq "$out" "slug=alive-worker .*status=IDLE-HELD?" && ! grepq "$out" "slug=alive-worker .*STALE-DEAD"; then
    pass "T97: past-TTL lock whose owner pid is ALIVE is never STALE-DEAD"
else
    fail "T97: alive-owner lock misread (out=$out)"
fi
if ! grepq "$out" "slug=otherhost-worker .*STALE-DEAD" && ! grepq "$out" "slug=opaque-worker .*STALE-DEAD" \
    && ! grepq "$out" "slug=claude-worker .*STALE-DEAD" && ! grepq "$out" "slug=wrapped-worker .*STALE-DEAD" \
    && ! grepq "$out" "slug=env-worker .*STALE-DEAD"; then
    pass "T98: other-host, opaque-token, live-claude-session and env-only locks are not provably dead"
else
    fail "T98: an unprovable lock read STALE-DEAD (out=$out)"
fi
cout="$(COLUMNS=20 HANDOVER_DIR="$D_ROOT" bash "$LIB" status --sweep 2>/dev/null)"
if grepq "$cout" "slug=claude-worker " && grepq "$cout" "slug=wrapped-worker " \
    && ! grepq "$cout" "slug=claude-worker .*STALE-DEAD" && ! grepq "$cout" "slug=wrapped-worker .*STALE-DEAD"; then
    pass "T98b: a COLUMNS in the environment does not hide a live session's doc name from the dead-owner proof"
else
    fail "T98b: COLUMNS=20 made a live session's lock read STALE-DEAD (out=$cout)"
fi
rout="$(HANDOVER_DIR="$D_ROOT" bash "$LIB" status --sweep --reap-dead 2>&1)"; rrc=$?
if [ ! -d "$D_QDIR/dead-worker.lock" ] && [ -d "$D_QDIR/alive-worker.lock" ] && [ -d "$D_QDIR/otherhost-worker.lock" ] \
    && [ -d "$D_QDIR/opaque-worker.lock" ] && [ -d "$D_QDIR/claude-worker.lock" ] \
    && [ -d "$D_QDIR/wrapped-worker.lock" ] && { [ -z "$D_ENV_PID" ] || [ -d "$D_QDIR/env-worker.lock" ]; }; then
    pass "T99: --reap-dead releases only the provably dead lock (rc=$rrc)"
else
    fail "T99: reap removed/kept the wrong locks (rc=$rrc out=$rout)"
fi
if grepq "$(cat "$D_QDIR/takeovers.log" 2>/dev/null)" "REAPED STALE-DEAD.*dead-worker"; then
    pass "T100: the reap is logged to the queue takeovers.log"
else
    fail "T100: reap not logged (log=$(cat "$D_QDIR/takeovers.log" 2>/dev/null))"
fi
# On a host whose name folds (Ubuntu_VM.local mints ubuntu-vm-local-pid<N>), both
# the folded token and one minted before the fold are provably dead.
F_ROOT="$TMPDIR_ROOT/fold-root"
F_QDIR="$F_ROOT/.locks/queue"
mkdir -p "$F_QDIR" "$TMPDIR_ROOT/fold-bin"
printf '#!/bin/sh\necho Ubuntu_VM.local\n' > "$TMPDIR_ROOT/fold-bin/hostname"
chmod +x "$TMPDIR_ROOT/fold-bin/hostname"
for f in "folded-worker ubuntu-vm-local" "raw-worker Ubuntu_VM.local"; do
    mkdir -p "$F_QDIR/${f%% *}.lock"
    printf '{"session":"%s-pid%s","host":"Ubuntu_VM.local","handover":"/x/HIMMEL-4999-fixture-%s.md","started":"%s","heartbeat":"%s"}\n' \
        "${f#* }" "$D_DEAD_PID" "${f%% *}" "$D_OLD_HB" "$D_OLD_HB" > "$F_QDIR/${f%% *}.lock/owner.json"
done
out="$(HANDOVER_DIR="$F_ROOT" PATH="$TMPDIR_ROOT/fold-bin:$PATH" bash "$LIB" status --sweep 2>/dev/null)"
if grepq "$out" "slug=folded-worker .*status=STALE-DEAD" && grepq "$out" "slug=raw-worker .*status=STALE-DEAD"; then
    pass "T100b: folded and pre-fold release tokens on a folding hostname both read STALE-DEAD"
else
    fail "T100b: a folding-host token is not provably dead (out=$out)"
fi
out="$(HANDOVER_DIR="$D_ROOT" bash "$LIB" status --sweep 2>/dev/null)"
if ! grepq "$out" "STALE-DEAD"; then
    pass "T101: nothing reads STALE-DEAD after the reap"
else
    fail "T101: STALE-DEAD survived the reap (out=$out)"
fi
# T102: single-queue status names it too, still rc 12 so takeover callers are unchanged.
D_HO="$D_ROOT/HIMMEL-5541-test"; mkdir -p "$D_HO"
D_DOC="$D_HO/single-dead.md"; : > "$D_DOC"
HANDOVER_DIR="$D_ROOT" bash "$LIB" acquire "$D_DOC" single102 >/dev/null 2>&1
D_LK="$(find "$D_QDIR" -maxdepth 1 -type d -name "*single-dead.lock" 2>/dev/null | head -n 1)"
if [ -n "$D_LK" ]; then
    sed -i.bak -e "s/\"session\":\"[^\"]*\"/\"session\":\"$D_HOST-pid$D_DEAD_PID\"/" \
        -e "s/\"host\":\"[^\"]*\"/\"host\":\"$D_HOST\"/" \
        -e "s/\"heartbeat\":\"[^\"]*\"/\"heartbeat\":\"$D_OLD_HB\"/" "$D_LK/owner.json" && rm -f "$D_LK/owner.json.bak"
    rm -f "$D_LK/liveness"   # acquire recorded THIS session's fresh transcript
fi
out="$(HANDOVER_DIR="$D_ROOT" bash "$LIB" status "$D_DOC" 2>/dev/null)"; rc=$?
if [ "$rc" -eq 12 ] && grepq "$out" "status: STALE-DEAD"; then
    pass "T102: single-queue status reads STALE-DEAD with rc 12"
else
    fail "T102: single status (rc=$rc out=$out)"
fi
# T103: a takeover claim held on the slug blocks the reap (the lock stays and
# the sweep says so); once the claim is gone the same lock is reaped.
d_lock claimed-worker "$D_HOST-pid$D_DEAD_PID" "$D_HOST" "HIMMEL-5541-fixture-claimed-worker"
mkdir -p "$D_QDIR/claimed-worker.lock.claim"
rout="$(HANDOVER_DIR="$D_ROOT" bash "$LIB" status --sweep --reap-dead 2>&1)"
if [ -d "$D_QDIR/claimed-worker.lock" ] && grepq "$rout" "slug=claimed-worker .*reap=skipped-claimed"; then
    rmdir "$D_QDIR/claimed-worker.lock.claim"
    HANDOVER_DIR="$D_ROOT" bash "$LIB" status --sweep --reap-dead >/dev/null 2>&1
    if [ ! -d "$D_QDIR/claimed-worker.lock" ]; then
        pass "T103: a held takeover claim blocks the reap; without it the lock is reaped"
    else
        fail "T103: lock survived the reap after the claim was released"
    fi
else
    fail "T103: claimed lock was reaped or not reported (out=$rout)"
fi
kill "$D_CLAUDE_PID" "$D_WRAPPED_PID" "$D_ENV_PID" 2>/dev/null; wait "$D_CLAUDE_PID" "$D_WRAPPED_PID" "$D_ENV_PID" 2>/dev/null

# --- T8541a-e: whoever frees a DEAD holder's lock (reap-dead sweep, forced
# release, stale takeover) also appends that worker's HALTED Results bullet, so
# the doc's newest marker stops reading LIVE. A live holder's lock, and a doc
# whose newest marker is already WRAPPED or HALTED, get nothing.
H_ROOT="$TMPDIR_ROOT/halted-root"
H_QDIR="$H_ROOT/.locks/queue"
mkdir -p "$H_ROOT/HIMMEL-8541-test" "$H_QDIR"
H_HOST="$(hostname 2>/dev/null)"
# h_dead_pid -- a pid that really ran and was killed, then reaped.
h_dead_pid() { sleep 30 & local p=$!; kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; printf '%s' "$p"; }
# h_doc <name> <last-marker-bullet> -- a worker doc whose newest bullet is the given one.
h_doc() {
    local d="$H_ROOT/HIMMEL-8541-test/$1.md"
    printf '%s\n' '# worker doc' "> RETASK token \`fixture\`" '' '## Results (newest at the bottom)' "- 10:00 $2" > "$d"
    printf '%s' "$d"
}
# h_hold <doc> <session> <host> -- really acquire, then age the owner and drop the
# fresh liveness record so the holder reads as the given (dead or live) session.
h_hold() {
    HANDOVER_DIR="$H_ROOT" bash "$LIB" acquire "$1" held-by-fixture >/dev/null 2>&1
    local lk="" cand
    for cand in "$H_QDIR"/*"$(basename "$1" .md)".lock; do [ -d "$cand" ] && lk="$cand" && break; done
    [ -n "$lk" ] || return 1
    sed -i.bak -e "s/\"session\":\"[^\"]*\"/\"session\":\"$2\"/" -e "s/\"host\":\"[^\"]*\"/\"host\":\"$3\"/" \
        -e "s/\"heartbeat\":\"[^\"]*\"/\"heartbeat\":\"$D_OLD_HB\"/" "$lk/owner.json" && rm -f "$lk/owner.json.bak"
    rm -f "$lk/liveness"
    printf '%s' "$lk"
}
# h_tail <doc> -- the newest `- ` bullet.
h_tail() { sed -n '/^- /p' "$1" | tail -n 1; }
# h_wait_file <path> -- wait up to 10 s for a file to appear.
h_wait_file() { local i=0; while [ ! -e "$1" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; [ -e "$1" ]; }

H_PID="$(h_dead_pid)"
# a: --reap-dead sweep
H_DOC_A="$(h_doc halted-reap 'LIVE — working')"
H_LK_A="$(h_hold "$H_DOC_A" "$H_HOST-pid$H_PID" "$H_HOST")"
HANDOVER_DIR="$H_ROOT" bash "$LIB" status --sweep --reap-dead >/dev/null 2>&1
if [ -n "$H_LK_A" ] && [ ! -d "$H_LK_A" ] && grepq "$(h_tail "$H_DOC_A")" '^- [0-9:]* HALTED'; then
    pass "T8541a: --reap-dead of a dead holder's lock frees it and appends a HALTED bullet to the worker doc"
else
    fail "T8541a: reap (lock=$H_LK_A) left the doc tail as: $(h_tail "$H_DOC_A")"
fi
# b: forced release (the chief's QUEUE_LOCK_FORCE_RELEASE), holder dead
H_DOC_B="$(h_doc halted-force 'LIVE — working')"
H_LK_B="$(h_hold "$H_DOC_B" "$H_HOST-pid$H_PID" "$H_HOST")"
QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_B" >/dev/null 2>&1; H_RC_B=$?
if [ "$H_RC_B" -eq 0 ] && [ -n "$H_LK_B" ] && [ ! -d "$H_LK_B" ] && grepq "$(h_tail "$H_DOC_B")" '^- [0-9:]* HALTED'; then
    pass "T8541b: a forced release of a dead holder's lock frees it and appends a HALTED bullet"
else
    fail "T8541b: forced release (rc=$H_RC_B lock=$H_LK_B) left the doc tail as: $(h_tail "$H_DOC_B")"
fi
# c: stale takeover by a new session
H_DOC_C="$(h_doc halted-takeover 'LIVE — working')"
H_LK_C="$(h_hold "$H_DOC_C" "$H_HOST-pid$H_PID" "$H_HOST")"
HANDOVER_DIR="$H_ROOT" bash "$LIB" acquire "$H_DOC_C" taker-fixture >/dev/null 2>&1; H_RC_C=$?
if [ "$H_RC_C" -eq 0 ] && [ -n "$H_LK_C" ] && grepq "$(cat "$H_LK_C/owner.json" 2>/dev/null)" '"session":"taker-fixture"' \
    && grepq "$(h_tail "$H_DOC_C")" '^- [0-9:]* HALTED'; then
    pass "T8541c: a stale takeover from a dead holder hands the lock over and appends a HALTED bullet"
else
    fail "T8541c: takeover (rc=$H_RC_C lock=$H_LK_C) left the doc tail as: $(h_tail "$H_DOC_C")"
fi
# d: a LIVE holder (this shell's pid) force-released by a chief is not a dead worker
H_DOC_D="$(h_doc halted-live 'LIVE — working')"
H_LK_D="$(h_hold "$H_DOC_D" "$H_HOST-pid$$" "$H_HOST")"
QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_D" >/dev/null 2>&1; H_RC_D=$?
if [ "$H_RC_D" -eq 0 ] && [ -n "$H_LK_D" ] && [ ! -d "$H_LK_D" ] && [ "$(h_tail "$H_DOC_D")" = "- 10:00 LIVE — working" ]; then
    pass "T8541d: freeing a lock whose holder is alive removes it and writes no HALTED bullet"
else
    fail "T8541d: live holder (rc=$H_RC_D lock=$H_LK_D) tail: $(h_tail "$H_DOC_D")"
fi
# e: a doc already WRAPPED gets no HALTED on top
H_DOC_E="$(h_doc halted-wrapped 'WRAPPED — done')"
H_LK_E="$(h_hold "$H_DOC_E" "$H_HOST-pid$H_PID" "$H_HOST")"
HANDOVER_DIR="$H_ROOT" bash "$LIB" status --sweep --reap-dead >/dev/null 2>&1
if [ -n "$H_LK_E" ] && [ ! -d "$H_LK_E" ] && [ "$(h_tail "$H_DOC_E")" = "- 10:00 WRAPPED — done" ]; then
    pass "T8541e: a reaped lock whose doc newest marker is WRAPPED leaves the doc alone"
else
    fail "T8541e: WRAPPED doc (lock=$H_LK_E) tail: $(h_tail "$H_DOC_E")"
fi
# f: a doc lock held by another writer must not stall the release; the append times out with a WARN
# shellcheck source=../lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/timeout-bin.sh" 2>/dev/null
if [ -n "$_TIMEOUT_BIN" ] && command -v flock >/dev/null 2>&1; then
    H_DOC_F="$(h_doc halted-locked 'LIVE — working')"
    H_LK_F="$(h_hold "$H_DOC_F" "$H_HOST-pid$H_PID" "$H_HOST")"
    # h_hold_doc <doc> <ready-file> [secs] -- a background holder of the doc's write lock for secs (default 60); the ready file appears only once it holds it.
    h_hold_doc() {
        rm -f "$2"
        ( . "$SCRIPT_DIR/chief-kit/worker-doc-lock.sh"; doc_lock "$1" t8541 && { : > "$2"; exec sleep "${3:-60}"; } ) &
        H_HOLD_PID=$!
        local i=0
        while [ ! -e "$2" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
        [ -e "$2" ]
    }
    H_READY_F="$TMPDIR_ROOT/t8541f-ready"
    if h_hold_doc "$H_DOC_F" "$H_READY_F"; then
        H_OUT_F="$(QUEUE_LOCK_HALTED_TIMEOUT_SECS=1 HANDOVER_DIR="$H_ROOT" "$_TIMEOUT_BIN" -k 2 30 bash "$LIB" status --sweep --reap-dead 2>&1)"; H_RC_F=$?
    else
        H_OUT_F="the background holder never took the doc lock"; H_RC_F=-1
    fi
    kill "$H_HOLD_PID" 2>/dev/null; wait "$H_HOLD_PID" 2>/dev/null
    if [ "$H_RC_F" -eq 0 ] && [ -n "$H_LK_F" ] && [ ! -d "$H_LK_F" ] && grepq "$H_OUT_F" "could not append the HALTED bullet"; then
        pass "T8541f: a held doc lock times the HALTED append out with a WARN and the lock is still freed"
    else
        fail "T8541f: held doc lock (rc=$H_RC_F lock=$H_LK_F) out: $H_OUT_F"
    fi
    # i: a zero limit is treated as unset (default 10 s), so the append stays bounded and the lock is still freed
    H_DOC_I="$(h_doc halted-locked-zero 'LIVE — working')"
    H_LK_I="$(h_hold "$H_DOC_I" "$H_HOST-pid$H_PID" "$H_HOST")"
    if h_hold_doc "$H_DOC_I" "$TMPDIR_ROOT/t8541i-ready"; then
        H_OUT_I="$(QUEUE_LOCK_HALTED_TIMEOUT_SECS=0 HANDOVER_DIR="$H_ROOT" "$_TIMEOUT_BIN" -k 2 25 bash "$LIB" status --sweep --reap-dead 2>&1)"; H_RC_I=$?
    else
        H_OUT_I="the background holder never took the doc lock"; H_RC_I=-1
    fi
    kill "$H_HOLD_PID" 2>/dev/null; wait "$H_HOLD_PID" 2>/dev/null
    if [ "$H_RC_I" -eq 0 ] && [ -n "$H_LK_I" ] && [ ! -d "$H_LK_I" ] && grepq "$H_OUT_I" "could not append the HALTED bullet.*timed out after 10s"; then
        pass "T8541i: a zero HALTED timeout falls back to the default 10 s bound and the lock is still freed"
    else
        fail "T8541i: zero limit (rc=$H_RC_I lock=$H_LK_I) out: $H_OUT_I"
    fi
    # m: the claim stays held across the whole HALTED append. A stub timeout parks A inside the append (it writes a started file,
    # then waits for a go file before running the real one); B is run meanwhile and must be refused; then exactly one HALTED
    # is written and both the lock and the claim are gone
    H_DOC_M="$(h_doc halted-concurrent 'LIVE — working')"
    H_LK_M="$(h_hold "$H_DOC_M" "$H_HOST-pid$H_PID" "$H_HOST")"
    H_STUB_M="$TMPDIR_ROOT/t8541m-stub"; mkdir -p "$H_STUB_M"
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/sh' "case \"\$1\" in --version) exec $_TIMEOUT_BIN --version ;; esac" \
        ': > "$T8541M_STARTED"' 'i=0; while [ ! -e "$T8541M_GO" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done' \
        "exec $_TIMEOUT_BIN \"\$@\"" > "$H_STUB_M/timeout"
    chmod +x "$H_STUB_M/timeout"
    rm -f "$TMPDIR_ROOT/t8541m-started" "$TMPDIR_ROOT/t8541m-go"
    H_RC_MA=-1; H_RC_MB=-1; H_OWN_M=""
    PATH="$H_STUB_M:$PATH" T8541M_STARTED="$TMPDIR_ROOT/t8541m-started" T8541M_GO="$TMPDIR_ROOT/t8541m-go" \
        QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_M" >/dev/null 2>&1 &
    H_PID_MA=$!
    if h_wait_file "$TMPDIR_ROOT/t8541m-started"; then
        H_OWN_M="$(cat "$H_LK_M.claim/owner" 2>/dev/null)"
        QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_M" >/dev/null 2>&1; H_RC_MB=$?
    fi
    : > "$TMPDIR_ROOT/t8541m-go"
    wait "$H_PID_MA"; H_RC_MA=$?
    H_N_M="$(grep -c ' HALTED ' "$H_DOC_M" 2>/dev/null)"
    case "$H_OWN_M" in release-*) H_BRAND_M=yes ;; *) H_BRAND_M=no ;; esac
    if [ "$H_RC_MA" -eq 0 ] && [ "$H_RC_MB" -eq 2 ] && [ "$H_BRAND_M" = yes ] && [ "$H_N_M" = 1 ] && [ ! -d "$H_LK_M" ] && [ ! -d "$H_LK_M.claim" ]; then
        pass "T8541m: a second forced release is refused while the first holds the claim through the HALTED append, and exactly one HALTED is written"
    else
        fail "T8541m: concurrent forced releases (a=$H_RC_MA b=$H_RC_MB brand=$H_OWN_M halted=$H_N_M lock=$H_LK_M) tail: $(h_tail "$H_DOC_M")"
    fi
else
    pass "T8541f: skipped, needs GNU timeout and flock"
fi
# g: the append never runs bus adopt, so a sweeper cannot adopt a dead worker's chief edge
H_DOC_G="$(h_doc halted-bus 'LIVE — working')"
printf '%s\n' '- 10:01 SUCCESSION accepted: new-chief replaces old-chief' >> "$H_DOC_G"
printf '#!/bin/sh\ntouch "%s/bus-called"\n' "$TMPDIR_ROOT" > "$TMPDIR_ROOT/bus-stub"; chmod +x "$TMPDIR_ROOT/bus-stub"
h_hold "$H_DOC_G" "$H_HOST-pid$H_PID" "$H_HOST" >/dev/null
HIMMEL_BUS_NAME=fixture-worker APPEND_RESULTS_BUS="$TMPDIR_ROOT/bus-stub" HANDOVER_DIR="$H_ROOT" bash "$LIB" status --sweep --reap-dead >/dev/null 2>&1
if grepq "$(h_tail "$H_DOC_G")" '^- [0-9:]* HALTED' && [ ! -e "$TMPDIR_ROOT/bus-called" ]; then
    pass "T8541g: the HALTED append skips bus adopt"
else
    fail "T8541g: tail=$(h_tail "$H_DOC_G") bus-called=$([ -e "$TMPDIR_ROOT/bus-called" ] && echo yes || echo no)"
fi
# h: a forced takeover (QUEUE_LOCK_TAKEOVER=1) over a LIVE holder is not a dead worker
H_DOC_H="$(h_doc halted-takeover-live 'LIVE — working')"
H_LK_H="$(h_hold "$H_DOC_H" "$H_HOST-pid$$" "$H_HOST")"
H_LIVE_SETUP_H=no; [ -n "$H_LK_H" ] && [ -f "$H_LK_H/owner.json" ] && H_LIVE_SETUP_H=yes
QUEUE_LOCK_TAKEOVER=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" acquire "$H_DOC_H" taker-live-fixture >/dev/null 2>&1; H_RC_H=$?
if [ "$H_LIVE_SETUP_H" = yes ] && [ "$H_RC_H" -eq 0 ] && grepq "$(cat "$H_LK_H/owner.json" 2>/dev/null)" '"session":"taker-live-fixture"' \
    && [ "$(h_tail "$H_DOC_H")" = "- 10:00 LIVE — working" ]; then
    pass "T8541h: a forced takeover over a live holder writes no HALTED bullet"
else
    fail "T8541h: live takeover (setup=$H_LIVE_SETUP_H lock=$H_LK_H rc=$H_RC_H) tail: $(h_tail "$H_DOC_H")"
fi
# j: a forced release takes the release claim before the proof, so a contender holding it stops the release before any HALTED is written
H_DOC_J="$(h_doc halted-claimed 'LIVE — working')"
H_LK_J="$(h_hold "$H_DOC_J" "$H_HOST-pid$H_PID" "$H_HOST")"
mkdir "$H_LK_J.claim" && printf '%s' "release-pid1-r1" > "$H_LK_J.claim/owner"
QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_J" >/dev/null 2>&1; H_RC_J=$?
if [ "$H_RC_J" -eq 2 ] && [ -d "$H_LK_J" ] && [ "$(h_tail "$H_DOC_J")" = "- 10:00 LIVE — working" ]; then
    pass "T8541j: a forced release refused on a held release claim writes no HALTED bullet and frees nothing"
else
    fail "T8541j: claimed forced release (rc=$H_RC_J lock=$H_LK_J) tail: $(h_tail "$H_DOC_J")"
fi
rm -rf "$H_LK_J.claim"
# k: a SIGTERM while a forced release holds its claim (frozen at the forced-proved seam) frees the claim, and a plain forced release then works
H_DOC_K="$(h_doc halted-signal 'LIVE — working')"
H_LK_K="$(h_hold "$H_DOC_K" "$H_HOST-pid$H_PID" "$H_HOST")"
H_GATE_K="$TMPDIR_ROOT/t8541k-gate"; : > "$H_GATE_K"; rm -f "$H_GATE_K.reached"
QUEUE_LOCK_TEST_PAUSE_AT=forced-proved QUEUE_LOCK_TEST_PAUSE_FILE="$H_GATE_K" QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_K" >/dev/null 2>&1 &
H_PID_K=$!
H_RC_KA=-1; H_CLAIM_KA="unset"
if h_wait_file "$H_GATE_K.reached"; then
    H_CLAIM_KA="$([ -d "$H_LK_K.claim" ] && echo held || echo missing)"
    kill -TERM "$H_PID_K" 2>/dev/null
fi
wait "$H_PID_K" 2>/dev/null; H_RC_KA=$?
rm -f "$H_GATE_K"
H_CLAIM_KB="$([ -d "$H_LK_K.claim" ] && echo leaked || echo gone)"
QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_K" >/dev/null 2>&1; H_RC_KB=$?
if [ "$H_CLAIM_KA" = held ] && [ "$H_RC_KA" -eq 143 ] && [ "$H_CLAIM_KB" = gone ] && [ "$H_RC_KB" -eq 0 ] && [ ! -d "$H_LK_K" ]; then
    pass "T8541k: a SIGTERM during a forced release frees its claim and a plain forced release then succeeds"
else
    fail "T8541k: signalled forced release (claim-while-frozen=$H_CLAIM_KA rc=$H_RC_KA claim-after=$H_CLAIM_KB next-rc=$H_RC_KB lock=$H_LK_K)"
fi
# p: a caller that sourced the library and had its own EXIT trap still gets it run when a signal ends the forced release
H_DOC_P="$(h_doc halted-caller-trap 'LIVE — working')"
H_LK_P="$(h_hold "$H_DOC_P" "$H_HOST-pid$H_PID" "$H_HOST")"
H_GATE_P="$TMPDIR_ROOT/t8541p-gate"; H_OUT_P="$TMPDIR_ROOT/t8541p-out"; : > "$H_GATE_P"; rm -f "$H_GATE_P.reached" "$H_OUT_P"
(
    # shellcheck source=queue-lock.sh
    . "$LIB"
    # shellcheck disable=SC2064  # the path is meant to be expanded now
    trap "echo caller-exit >> '$H_OUT_P'" EXIT
    # shellcheck disable=SC2064  # the path is meant to be expanded now
    trap "echo caller-term >> '$H_OUT_P'; exit 7" TERM
    QUEUE_LOCK_TEST_PAUSE_AT=forced-proved QUEUE_LOCK_TEST_PAUSE_FILE="$H_GATE_P" QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" queue_lock_release "$H_DOC_P"
) >/dev/null 2>&1 &
H_PID_P=$!
if h_wait_file "$H_GATE_P.reached"; then kill -TERM "$H_PID_P" 2>/dev/null; fi
wait "$H_PID_P" 2>/dev/null; H_RC_P=$?
rm -f "$H_GATE_P"
H_CLAIM_P="$([ -d "$H_LK_P.claim" ] && echo leaked || echo gone)"
# read-sink-ok: H_OUT_P is this test's own scratch file under TMPDIR_ROOT
if [ "$H_RC_P" -eq 7 ] && [ "$H_CLAIM_P" = gone ] && [ "$(tr '\n' ' ' < "$H_OUT_P" 2>/dev/null)" = "caller-term caller-exit " ]; then
    pass "T8541p: a signal during a forced release in a sourcing caller frees the claim and hands the signal to the caller's own TERM and EXIT traps"
else
    # read-sink-ok: H_OUT_P is this test's own scratch file under TMPDIR_ROOT
    fail "T8541p: sourcing caller (rc=$H_RC_P claim=$H_CLAIM_P trap-out=$(tr '\n' ' ' < "$H_OUT_P" 2>/dev/null))"
fi
# r: a caller whose own TERM handler RETURNS instead of exiting: the release stops at its next checkpoint (rc 143), the lock is left alone and no HALTED is written
H_DOC_R="$(h_doc halted-caller-returns 'LIVE — working')"
H_LK_R="$(h_hold "$H_DOC_R" "$H_HOST-pid$H_PID" "$H_HOST")"
H_GATE_R="$TMPDIR_ROOT/t8541r-gate"; H_RC_FILE_R="$TMPDIR_ROOT/t8541r-rc"; H_OUT_R="$TMPDIR_ROOT/t8541r-out"; : > "$H_GATE_R"; rm -f "$H_GATE_R.reached" "$H_RC_FILE_R" "$H_OUT_R"
(
    # shellcheck source=queue-lock.sh
    . "$LIB"
    # shellcheck disable=SC2064  # the path is meant to be expanded now
    trap "echo caller-term >> '$H_OUT_R'" TERM
    QUEUE_LOCK_TEST_PAUSE_AT=forced-proved QUEUE_LOCK_TEST_PAUSE_FILE="$H_GATE_R" QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" queue_lock_release "$H_DOC_R"
    echo "$?" > "$H_RC_FILE_R"
) >/dev/null 2>&1 &
H_PID_R=$!
if h_wait_file "$H_GATE_R.reached"; then kill -TERM "$H_PID_R" 2>/dev/null; fi
sleep 0.5
rm -f "$H_GATE_R"
wait "$H_PID_R" 2>/dev/null
# read-sink-ok: these are this test's own scratch files under TMPDIR_ROOT
if [ "$(cat "$H_RC_FILE_R" 2>/dev/null)" = 143 ] && [ "$(cat "$H_OUT_R" 2>/dev/null)" = caller-term ] && [ -d "$H_LK_R" ] && [ ! -d "$H_LK_R.claim" ] \
    && [ "$(h_tail "$H_DOC_R")" = "- 10:00 LIVE — working" ]; then
    pass "T8541r: a caller handler that returns after a signal stops the forced release with rc 143 and leaves the lock and the doc alone"
else
    # read-sink-ok: these are this test's own scratch files under TMPDIR_ROOT
    fail "T8541r: returning caller handler (rc=$(cat "$H_RC_FILE_R" 2>/dev/null) out=$(cat "$H_OUT_R" 2>/dev/null) lock=$([ -d "$H_LK_R" ] && echo kept || echo gone) claim=$([ -d "$H_LK_R.claim" ] && echo leaked || echo gone)) tail: $(h_tail "$H_DOC_R")"
fi
H_OUT_S="$TMPDIR_ROOT/t8541s-out"; rm -f "$H_OUT_S"
set -m
bash -c ". '$LIB'; _ql_force_on_signal INT; echo SURVIVED" >"$H_OUT_S" 2>&1 &
H_PID_S=$!
wait "$H_PID_S"; H_RC_S=$?
set +m
# read-sink-ok: H_OUT_S is this test's own scratch file under TMPDIR_ROOT
if [ "$H_RC_S" -eq 130 ] && ! grepq "$(cat "$H_OUT_S" 2>/dev/null)" SURVIVED; then
    pass "T8541s: a caller with no INT trap dies by INT (rc 130) when a signal ends the forced release"
else
    # read-sink-ok: H_OUT_S is this test's own scratch file under TMPDIR_ROOT
    fail "T8541s: INT re-raise at the top level (rc=$H_RC_S out=$(tr '\n' ' ' < "$H_OUT_S" 2>/dev/null))"
fi
H_OUT_T="$TMPDIR_ROOT/t8541t-out"; rm -f "$H_OUT_T"
set -m
bash -c ". '$LIB'; ( _ql_force_on_signal INT; echo SURVIVED ); echo sub-rc=\$?" >"$H_OUT_T" 2>&1 &
H_PID_T=$!
wait "$H_PID_T"; set +m
# read-sink-ok: H_OUT_T is this test's own scratch file under TMPDIR_ROOT
if [ "$(tr '\n' ' ' < "$H_OUT_T" 2>/dev/null)" = "sub-rc=130 " ]; then
    pass "T8541t: the same from a subshell ends that subshell by INT (rc 130)"
else
    # read-sink-ok: H_OUT_T is this test's own scratch file under TMPDIR_ROOT
    fail "T8541t: INT re-raise in a subshell (out=$(tr '\n' ' ' < "$H_OUT_T" 2>/dev/null))"
fi
# q: the forced release's EXIT handler frees its claim and then runs the EXIT action the caller had, with the exit status the caller would have seen (an exit inside the window, not a signal)
H_OUT_Q="$TMPDIR_ROOT/t8541q-out"; H_CLAIM_Q="$TMPDIR_ROOT/t8541q.claim"; rm -f "$H_OUT_Q"; mkdir -p "$H_CLAIM_Q"; printf '%s' "release-pidq" > "$H_CLAIM_Q/owner"
(
    # shellcheck source=queue-lock.sh
    . "$LIB"
    # shellcheck disable=SC2064  # the path is meant to be expanded now
    trap "echo caller-exit rc=\$? > '$H_OUT_Q'" EXIT
    _QL_FORCE_PREV_EXIT=$(trap -p EXIT)
    _QL_FORCE_CLAIM="$H_CLAIM_Q" _QL_FORCE_TOKEN="release-pidq"
    trap '_ql_force_on_exit' EXIT
    exit 5
) >/dev/null 2>&1
if [ ! -d "$H_CLAIM_Q" ] && [ "$(cat "$H_OUT_Q" 2>/dev/null)" = "caller-exit rc=5" ]; then
    pass "T8541q: an exit inside a forced release frees its claim and runs the caller's own EXIT action with the original exit status"
else
    fail "T8541q: exit handler (claim-present=$([ -d "$H_CLAIM_Q" ] && echo yes || echo no) out=$(cat "$H_OUT_Q" 2>/dev/null))"
fi
# l: the claim exists when the dead-holder proof runs (the process census is the proof's last step)
H_REAL_PS="$(command -v ps)"
H_STUB_L="$TMPDIR_ROOT/t8541l-stub"; mkdir -p "$H_STUB_L"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' \
    'case "$*" in *-ww*) if [ -d "$T8541L_CLAIM" ]; then echo yes; else echo no; fi >> "$T8541L_LOG" ;; esac' \
    "exec $H_REAL_PS \"\$@\"" > "$H_STUB_L/ps"
chmod +x "$H_STUB_L/ps"
H_DOC_L="$(h_doc halted-claim-at-proof 'LIVE — working')"
H_LK_L="$(h_hold "$H_DOC_L" "$H_HOST-pid$H_PID" "$H_HOST")"
rm -f "$TMPDIR_ROOT/t8541l-log"
PATH="$H_STUB_L:$PATH" T8541L_CLAIM="$H_LK_L.claim" T8541L_LOG="$TMPDIR_ROOT/t8541l-log" QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_L" >/dev/null 2>&1
H_SEEN_L="$(sort -u "$TMPDIR_ROOT/t8541l-log" 2>/dev/null | tr '\n' ' ')"
if [ "$H_SEEN_L" = "yes " ]; then
    pass "T8541l: the forced release holds its claim when the dead-holder proof reads the process census"
else
    fail "T8541l: claim state at the census (want 'yes ', got '$H_SEEN_L')"
fi
# n: the owner.json re-read after the proof -- a lock that changes hands while the release is frozen gets no HALTED
H_DOC_N="$(h_doc halted-reread 'LIVE — working')"
H_LK_N="$(h_hold "$H_DOC_N" "$H_HOST-pid$H_PID" "$H_HOST")"
H_GATE_N="$TMPDIR_ROOT/t8541n-gate"; : > "$H_GATE_N"; rm -f "$H_GATE_N.reached"
QUEUE_LOCK_TEST_PAUSE_AT=forced-proved QUEUE_LOCK_TEST_PAUSE_FILE="$H_GATE_N" QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_N" >/dev/null 2>&1 &
H_PID_N=$!
if h_wait_file "$H_GATE_N.reached"; then printf ' ' >> "$H_LK_N/owner.json"; fi
rm -f "$H_GATE_N"
wait "$H_PID_N"; H_RC_N=$?
if [ "$H_RC_N" -eq 0 ] && [ ! -d "$H_LK_N" ] && [ "$(h_tail "$H_DOC_N")" = "- 10:00 LIVE — working" ]; then
    pass "T8541n: a forced release whose lock changed after the proof writes no HALTED"
else
    fail "T8541n: changed owner.json (rc=$H_RC_N lock=$H_LK_N) tail: $(h_tail "$H_DOC_N")"
fi
# o: the limit handed to the append -- zero, 00 and non-numbers read as the 10 s default, 08 and 09 pass on as decimal, a plain 7 as 7 (a stub timeout records it)
H_STUB_O="$TMPDIR_ROOT/t8541o-stub"; mkdir -p "$H_STUB_O"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' 'case "$1" in --version) echo "timeout (GNU coreutils) 9.0"; exit 0 ;; esac' 'echo "$*" >> "$T8541O_LOG"' 'exit 0' > "$H_STUB_O/timeout"
chmod +x "$H_STUB_O/timeout"
H_BAD_O=""; H_N_O=0
for H_PAIR_O in 0:10 00:10 08:08 09:09 7:7 x:10 -3:10; do
    H_N_O=$((H_N_O + 1))
    H_DOC_O="$(h_doc "halted-limit-$H_N_O" 'LIVE — working')"
    h_hold "$H_DOC_O" "$H_HOST-pid$H_PID" "$H_HOST" >/dev/null
    rm -f "$TMPDIR_ROOT/t8541o-log"
    PATH="$H_STUB_O:$PATH" T8541O_LOG="$TMPDIR_ROOT/t8541o-log" QUEUE_LOCK_HALTED_TIMEOUT_SECS="${H_PAIR_O%%:*}" QUEUE_LOCK_FORCE_RELEASE=1 HANDOVER_DIR="$H_ROOT" bash "$LIB" release "$H_DOC_O" >/dev/null 2>&1
    case "$(cat "$TMPDIR_ROOT/t8541o-log" 2>/dev/null)" in
        "-k 2 ${H_PAIR_O#*:} bash "*) ;;
        *) H_BAD_O="$H_BAD_O ${H_PAIR_O%%:*}=>$(head -n 1 "$TMPDIR_ROOT/t8541o-log" 2>/dev/null)" ;;
    esac
done
if [ -z "$H_BAD_O" ]; then
    pass "T8541o: the HALTED append limit reads 0, 00, x and -3 as 10 s and passes 08, 09 and 7 on unchanged (08 and 09 are decimal, not a bad octal)"
else
    fail "T8541o: wrong limit handed to the append:$H_BAD_O"
fi

# --- T104: preflight warns when a declared file overlaps another live session's edits
P_ROOT="$TMPDIR_ROOT/pf-handovers"; P_REPO="$TMPDIR_ROOT/pf-repo"
mkdir -p "$P_ROOT/q" "$P_REPO"
git -C "$P_REPO" init -q -b main && git -C "$P_REPO" config user.email t@t && git -C "$P_REPO" config user.name t
echo base > "$P_REPO/shared.sh"; echo base > "$P_REPO/other.sh"
git -C "$P_REPO" add . && git -C "$P_REPO" commit -q -m base
echo edit >> "$P_REPO/shared.sh"   # the OTHER live session is mid-edit on shared.sh
P_OTHER="$P_ROOT/q/other-worker.md"; P_MINE="$P_ROOT/q/my-worker.md"
printf -- '---\nresume_cwd: %s\n---\n# other\n' "$P_REPO" > "$P_OTHER"
printf -- '---\nresume_cwd: %s\n---\n# mine\n' "$TMPDIR_ROOT/no-such-worktree" > "$P_MINE"
HANDOVER_DIR="$P_ROOT" bash "$LIB" acquire "$P_OTHER" pf-other-session >/dev/null 2>&1
out="$(HANDOVER_DIR="$P_ROOT" bash "$LIB" preflight "$P_MINE" shared.sh 2>&1)"; rc=$?
if [ "$rc" -eq 20 ] && grepq "$out" "COLLISION file=shared.sh .*session=pf-other-session"; then
    pass "T104: preflight flags a declared file another live session has edited (rc 20)"
else
    fail "T104: preflight overlap (rc=$rc out=$out)"
fi
out="$(HANDOVER_DIR="$P_ROOT" bash "$LIB" preflight "$P_MINE" unrelated.sh 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" "COLLISION"; then
    pass "T104b: preflight is clean when no declared file overlaps (rc 0)"
else
    fail "T104b: preflight no-overlap (rc=$rc out=$out)"
fi
mkdir -p "$P_REPO/newdir"; echo n > "$P_REPO/newdir/fresh.sh"   # untracked file inside an untracked directory
out="$(HANDOVER_DIR="$P_ROOT" bash "$LIB" preflight "$P_MINE" newdir/fresh.sh 2>&1)"; rc=$?
if [ "$rc" -eq 20 ] && grepq "$out" "COLLISION file=newdir/fresh.sh "; then
    pass "T104d: preflight sees a file inside an untracked directory"
else
    fail "T104d: preflight untracked dir (rc=$rc out=$out)"
fi
P_REPO2="$TMPDIR_ROOT/pf-repo2"; mkdir -p "$P_REPO2"
git -C "$P_REPO2" init -q -b main && git -C "$P_REPO2" config user.email t@t && git -C "$P_REPO2" config user.name t
echo base > "$P_REPO2/shared.sh"; git -C "$P_REPO2" add . && git -C "$P_REPO2" commit -q -m base
P_MINE2="$P_ROOT/q/my-other-repo-worker.md"
printf -- '---\nresume_cwd: %s\n---\n# mine\n' "$P_REPO2" > "$P_MINE2"
out="$(HANDOVER_DIR="$P_ROOT" bash "$LIB" preflight "$P_MINE2" shared.sh 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && ! grepq "$out" "COLLISION"; then
    pass "T104e: preflight ignores a same-named file in a different repository"
else
    fail "T104e: preflight cross-repo (rc=$rc out=$out)"
fi
out="$(HANDOVER_DIR="$P_ROOT" bash "$LIB" preflight "$P_OTHER" shared.sh 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T104c: preflight never collides a session with its own lock"
else
    fail "T104c: preflight self-collision (rc=$rc out=$out)"
fi

# A release or status call whose only operand is a session token
# (the doc operand shifted away) must fail loudly -- rc 1, usage on stderr,
# nothing on stdout -- never `free` and never a success line.
T6_ROOT="$TMPDIR_ROOT/t6038"; mkdir -p "$T6_ROOT/q"
T6_DOC="$T6_ROOT/q/held-worker.md"; : > "$T6_DOC"
T6_TOK="$(_tq_bare_token "$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" acquire "$T6_DOC" 2>/dev/null | sed -n 's/^release-token: //p')")"
for tv in release status; do
    out="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" "$tv" "$T6_TOK" 2>/dev/null)"; rc=$?
    err="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" "$tv" "$T6_TOK" 2>&1 >/dev/null)"
    if [ "$rc" -eq 1 ] && [ -z "$out" ] && grepq "$err" -i "usage"; then
        pass "T6038a: $tv <token-only> exits 1, usage on stderr, stdout empty"
    else
        fail "T6038a: $tv <token-only> (rc=$rc out='$out' err='$err')"
    fi
done
out="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" status "$T6_DOC" 2>&1)"; rc=$?
if [ "$rc" -eq 11 ] && grepq "$out" "FRESH"; then
    pass "T6038b: the token-only release left the lock held; status <doc> still reports it"
else
    fail "T6038b: held doc status (rc=$rc out=$out)"
fi
out="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" status "$T6_ROOT/q/never-locked.md" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "free" ]; then
    pass "T6038c: status <never-locked doc path> still answers free"
else
    fail "T6038c: never-locked status (rc=$rc out=$out)"
fi
# A bare doc name resolves under the known roots and is not a token.
: > "$T6_ROOT/q/worker-6038-bare.md"
out="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" status worker-6038-bare.md 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "free" ]; then
    pass "T6038d: status <bare doc name> still resolves and answers free"
else
    fail "T6038d: bare doc name status (rc=$rc out=$out)"
fi
# Token-looking operand that IS an existing doc name keeps today's behaviour.
: > "$T6_ROOT/q/host-pid4242"
out="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" status "$T6_ROOT/q/host-pid4242" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "free" ]; then
    pass "T6038e: a path operand is never read as a token"
else
    fail "T6038e: path operand (rc=$rc out=$out)"
fi
# The bare spelling of that same doc resolves under the known roots, so it is a doc.
: > "$T6_ROOT/q/host-pid4242.md"
out="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" status host-pid4242 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "free" ]; then
    pass "T6038g: a token-shaped bare name that resolves to a doc is a doc"
else
    fail "T6038g: bare token-shaped doc (rc=$rc out=$out)"
fi
for tv in release status; do
    out="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" "$tv" "\`$T6_TOK\`" 2>/dev/null)"; rc=$?
    if [ "$rc" -eq 1 ] && [ -z "$out" ]; then
        pass "T6038h: $tv <backticked token-only> exits 1, stdout empty"
    else
        fail "T6038h: $tv <backticked token-only> (rc=$rc out='$out')"
    fi
done
out="$(HANDOVER_DIR="$T6_ROOT" bash "$LIB" release "$T6_DOC" "$T6_TOK" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then
    pass "T6038f: release <doc> <token> still releases"
else
    fail "T6038f: normal release (rc=$rc out=$out)"
fi

SL_ROOT="$TMPDIR_ROOT/slugs-root"
mkdir -p "$SL_ROOT/u/himmel" "$SL_ROOT/u/nest ed/deep"
SL_D1="$SL_ROOT/u/himmel/HIMMEL-1-x-2026-01-01.md"
SL_D2="$SL_ROOT/u/nest ed/deep/we ird.name.md"
SL_D3="$SL_ROOT/u/himmel/HIMMEL-1-x-2026-01-01.fleet.json"
: > "$SL_D1"; : > "$SL_D2"; : > "$SL_D3"
SL_OUT="$(HANDOVER_DIR="$SL_ROOT" bash "$LIB" slugs "$SL_ROOT" "$SL_D1" "$SL_D2" "$SL_D3" 2>&1)"; SL_RC=$?
HANDOVER_DIR="$SL_ROOT" bash "$LIB" acquire "$SL_D1" >/dev/null 2>&1
SL_LOCKS_AFTER_ONE=""
for _d in "$SL_ROOT/.locks/queue"/*.lock; do [ -d "$_d" ] && { SL_LOCKS_AFTER_ONE="$(basename "$_d" .lock)"; break; }; done
if [ "$SL_RC" -eq 0 ] && [ "$(printf '%s\n' "$SL_OUT" | sed -n 1p | cut -f1)" = "$SL_LOCKS_AFTER_ONE" ] && [ -n "$SL_LOCKS_AFTER_ONE" ]; then
    pass "S1.1b: slugs prints the slug acquire uses for the same doc"
else
    fail "S1.1b: slugs vs acquire (rc=$SL_RC out='$SL_OUT' lockdir='$SL_LOCKS_AFTER_ONE')"
fi
HANDOVER_DIR="$SL_ROOT" bash "$LIB" acquire "$SL_D2" >/dev/null 2>&1
SL_DIRS=""
for _d in "$SL_ROOT/.locks/queue"/*.lock; do [ -d "$_d" ] && SL_DIRS="$SL_DIRS$(basename "$_d" .lock) "; done
SL_SLUGS="$(printf '%s\n' "$SL_OUT" | sed -n '1,2p' | cut -f1 | sort | tr '\n' ' ')"
if [ -n "$SL_DIRS" ] && [ "$SL_DIRS" = "$SL_SLUGS" ]; then
    pass "S1.1b: slugs of a nested, spaced and dotted path match their lock dirs"
else
    fail "S1.1b: slugs vs lock dirs (dirs='$SL_DIRS' slugs='$SL_SLUGS')"
fi
if [ "$(printf '%s\n' "$SL_OUT" | sed -n 2p | cut -f2)" = "$SL_D2" ] && [ "$(printf '%s\n' "$SL_OUT" | wc -l | tr -d ' ')" = 3 ]; then
    pass "S1.1b: slugs prints <slug><TAB><path>, one line per path"
else
    fail "S1.1b: slugs line shape (out='$SL_OUT')"
fi
SL_EMPTY="$TMPDIR_ROOT/slugs-empty"; mkdir -p "$SL_EMPTY"
HANDOVER_DIR="$SL_EMPTY" bash "$LIB" slugs "$SL_EMPTY" "$SL_EMPTY/a.md" >/dev/null 2>&1; SL_RC3=$?
if [ "$SL_RC3" -eq 0 ] && [ ! -e "$SL_EMPTY/.locks" ]; then
    pass "S1.1b: slugs writes nothing under .locks"
else
    fail "S1.1b: slugs created .locks"
fi
HANDOVER_DIR="$SL_EMPTY" bash "$LIB" slugs >/dev/null 2>&1; SL_RC2=$?
if [ "$SL_RC2" -eq 1 ]; then
    pass "S1.1b: slugs with no root is a usage error (rc 1)"
else
    fail "S1.1b: slugs usage rc (got $SL_RC2)"
fi

echo "---"
echo "PASSED=$PASSED FAILED=$FAILED"
[ "$FAILED" = 0 ]
