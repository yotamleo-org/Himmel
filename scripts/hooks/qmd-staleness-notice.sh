#!/usr/bin/env bash
# qmd-staleness-notice.sh — SessionStart hook: warn when this station's qmd
# index cannot be trusted.
#
# WHY A HOOK AND NOT A SLASH COMMAND: the failure this closes is a session
# answering confidently off a stale index, and a session that would remember to
# run a staleness check is not the session that gets burned. The lean-invoke
# default is the right call for most capabilities precisely
# because the operator knows when a rule applies and Claude does not — but here
# nobody knows, which is the entire problem. `qmd status` is a local sqlite
# read, so the always-on cost is one cheap subprocess per session.
#
# SILENT ON THE HEALTHY PATH. A fresh index prints NOTHING — no output, no
# context spent. Every line a SessionStart hook emits is paid for in every
# session forever, and a daily "index is fine" banner is exactly the always-on
# noise that trains a reader to skip the block, taking the real warning with it.
# Output happens only when there is something wrong.
#
# NEVER BLOCKS, NEVER FAILS A SESSION. Always exits 0. A station with no qmd at
# all (rc 2) is silent — adopters who do not use qmd must not be nagged by a
# tool they never installed. That is the ONLY silent non-verdict.
#
# EVERYTHING ELSE THAT IS NOT A VERDICT SPEAKS UP AS "UNVERIFIED". `qmd status`
# failing (rc 7), the probe timing out (124/137), an unreadable report (rc 6),
# an exit code this hook does not recognise — none of those is evidence of
# health, and each was previously silent. That silence recreated the exact hole
# this ticket exists to close, one level up: a corrupt or locked index, a
# crashed qmd, or a wedged process produced NO warning, and the session went on
# to report confident absences off a substrate that had stopped answering.
# "I could not verify" is a signal, not a reason to say nothing — which
# overturns the earlier reading that a slow probe is not a staleness claim. It
# is not a staleness claim; it is a TRUST claim, and that is what the reader
# needs.
#
# The notice deliberately tells a receiving station NOT to reindex: it embeds
# ~50x slower than the host, so the fix is a host-side push
# (scripts/luna/ship-index.sh), never a local rebuild.
set -uo pipefail

if [ "${HIMMEL_LEAN_WORKER_SESSION:-}" = 1 ]; then
    if [ -t 0 ]; then :; else cat >/dev/null 2>&1 || true; fi
    exit 0
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

CACHE_DIR="${QMD_STALENESS_CACHE_DIR:-/tmp/claude}/qmd-staleness"
CACHE="$CACHE_DIR/qmd-staleness-notice.out"
TTL="${QMD_STALENESS_CACHE_TTL:-3600}"
case "$TTL" in ''|*[!0-9]*) TTL=3600 ;; esac

_qmd_age() {
    local mt="" now="" age=""
    now=$(date +%s 2>/dev/null) || return 0
    mt=$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null) || return 0
    [ -n "$mt" ] || return 0
    age=$(( now - mt ))
    if [ "$age" -lt 0 ]; then return 0; fi
    printf '%s' "$age"
}

_qmd_not_shared_writable() {
    local mode grp oth
    mode=$(stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null) || return 1
    [ -n "$mode" ] || return 1
    oth="${mode: -1}"
    grp="${mode%?}"
    grp="${grp: -1}"
    case "$oth" in 2|3|6|7) return 1 ;; esac
    case "$grp" in 2|3|6|7) return 1 ;; esac
    return 0
}

_qmd_cache_ok() {
    [ -f "$CACHE" ] && [ ! -L "$CACHE" ] && [ -O "$CACHE" ] && [ -r "$CACHE" ] || return 1
    _qmd_not_shared_writable "$CACHE"
}

_qmd_parent_ok() {
    local p mode owner
    p="${CACHE_DIR%/*}"
    [ -n "$p" ] || p="/"
    if mkdir "$p" 2>/dev/null; then
        chmod go-w "$p" 2>/dev/null || true
    fi
    [ ! -L "$p" ] || return 1
    [ -d "$p" ] || return 1
    mode=$(stat -c %a "$p" 2>/dev/null || stat -f %Lp "$p" 2>/dev/null) || return 1
    case "$mode" in
        1???)
            owner=$(stat -c %u "$p" 2>/dev/null || stat -f %u "$p" 2>/dev/null) || return 1
            if [ "$owner" = "0" ]; then return 0; fi
            if [ -O "$p" ]; then return 0; fi
            return 1
            ;;
    esac
    [ -O "$p" ] || return 1
    _qmd_not_shared_writable "$p"
}

_qmd_dir_ok() {
    _qmd_parent_ok || return 1
    mkdir -p "$CACHE_DIR" 2>/dev/null || true
    [ -d "$CACHE_DIR" ] && [ ! -L "$CACHE_DIR" ] && [ -O "$CACHE_DIR" ] || return 1
    chmod go-w "$CACHE_DIR" 2>/dev/null || true
    _qmd_not_shared_writable "$CACHE_DIR"
}

# shellcheck disable=SC2317,SC2329  # invoked indirectly, via the EXIT trap.
_qmd_publish() {
    exec >/dev/null 2>&1 || true
    # prim-ok: the capture file is already the same-directory O_EXCL temp the child streamed into; atomic_write would re-copy it
    mv -f "$_cache_tmp" "$CACHE" 2>/dev/null || rm -f "$_cache_tmp" 2>/dev/null || true
    rmdir "$CACHE.lock" 2>/dev/null || true
}

if [ "${QMD_STALENESS_REFRESH:-0}" = "1" ]; then
    _qmd_dir_ok || exit 0
    _lock_age="$(_qmd_age "$CACHE.lock")"
    if [ -n "$_lock_age" ] && [ "$_lock_age" -gt 300 ]; then
        rmdir "$CACHE.lock" 2>/dev/null || true
    fi
    # prim-ok: a non-blocking try-lock (a loser exits at once) with a stale-age reap; with_lock blocks, so the semantics differ
    mkdir "$CACHE.lock" 2>/dev/null || exit 0
    _cache_tmp="$(mktemp "$CACHE.XXXXXX" 2>/dev/null)" || _cache_tmp=""
    if [ -n "$_cache_tmp" ] && exec >"$_cache_tmp" 2>/dev/null; then
        trap '_qmd_publish' EXIT
    else
        if [ -n "$_cache_tmp" ]; then rm -f "$_cache_tmp" 2>/dev/null || true; fi
        rmdir "$CACHE.lock" 2>/dev/null || true
        exit 0
    fi
elif [ "$TTL" -gt 0 ] && _qmd_dir_ok; then
    _cache_age=""
    if _qmd_cache_ok; then _cache_age="$(_qmd_age "$CACHE")"; fi
    if [ -n "$_cache_age" ] && [ "$_cache_age" -lt "$TTL" ]; then
        cat "$CACHE" 2>/dev/null
        exit 0
    fi
    _prev=""
    if _qmd_cache_ok; then _prev="$(cat "$CACHE" 2>/dev/null || true)"; fi
    # shellcheck source=scripts/lib/detach.sh disable=SC1091
    . "$HERE/../lib/detach.sh" 2>/dev/null || true
    if command -v detach_run >/dev/null 2>&1; then
        detach_run env QMD_STALENESS_REFRESH=1 bash "$HERE/qmd-staleness-notice.sh"
        if [ -n "$_prev" ]; then printf '%s\n' "$_prev"; fi
        exit 0
    fi
fi

GUARD="$HERE/../luna/qmd-staleness.sh"
GUARD_MISSING=0
[ -f "$GUARD" ] || GUARD_MISSING=1

budget="${QMD_STALENESS_MAX_AGE_HOURS:-36}"
require="${QMD_STALENESS_REQUIRE_COLLECTIONS:-}"

set -- --quiet --max-age-hours "$budget"
if [ -n "$require" ]; then
    set -- "$@" --require-collections "$require"
fi

out=""
rc=0

unverified() {
    printf '<system-reminder>\n'
    printf 'qmd index freshness is UNVERIFIED this session: %s.\n' "$1"
    if [ -n "$out" ]; then
        printf '\n%s\n' "$out"
    fi
    printf '\nThis is NOT a staleness verdict — the check could not run, so the index\n'
    printf 'may be fine. Treat qmd MISSES AS UNPROVEN either way: a miss is only\n'
    printf 'evidence of absence when the index is verifiably current, and here it\n'
    printf 'could not be verified.\n'
    printf '</system-reminder>\n'
    exit 0
}

if [ "$GUARD_MISSING" -eq 1 ]; then
    unverified "the staleness guard is missing at $GUARD, so this checkout is inconsistent (the hook is wired but the script it calls is absent)"
fi

GUARD_BUDGET_SECS=15
_timeout_ver="$(timeout --version 2>/dev/null || true)"
case "$_timeout_ver" in
    *oreutils*) _have_gnu_timeout=1 ;;
    *)          _have_gnu_timeout=0 ;;
esac
if [ "$_have_gnu_timeout" -eq 1 ]; then
    out=$(timeout -k 3 "$GUARD_BUDGET_SECS" bash "$GUARD" "$@" 2>&1) || rc=$?
else
    guard_out_file=$(mktemp "${TMPDIR:-/tmp}/qmd-staleness.XXXXXX" 2>/dev/null) || guard_out_file=""
    if [ -z "$guard_out_file" ]; then
        unverified "no GNU timeout and no writable temp file, so the guard could not be run under a bound that could be reported"
    else
        set -m
        bash "$GUARD" "$@" >"$guard_out_file" 2>&1 &
        guard_pid=$!
        set +m
        _budget_start=$SECONDS
        while [ $((SECONDS - _budget_start)) -lt "$GUARD_BUDGET_SECS" ] && kill -0 "$guard_pid" 2>/dev/null; do
            sleep 1
        done
        if kill -0 "$guard_pid" 2>/dev/null; then
            kill -TERM -"$guard_pid" 2>/dev/null || kill -TERM "$guard_pid" 2>/dev/null
            _grace_start=$SECONDS
            while [ $((SECONDS - _grace_start)) -lt 3 ] && kill -0 "$guard_pid" 2>/dev/null; do
                sleep 1
            done
            kill -KILL -"$guard_pid" 2>/dev/null || kill -KILL "$guard_pid" 2>/dev/null
            wait "$guard_pid" 2>/dev/null
            rc=124
        else
            wait "$guard_pid"
            rc=$?
        fi
        out=$(cat "$guard_out_file" 2>/dev/null)
        rm -f "$guard_out_file"
    fi
fi

case "$rc" in
    0)   exit 0 ;;
    2)
        if [ -n "$require" ]; then
            unverified "qmd is not usable here, yet QMD_STALENESS_REQUIRE_COLLECTIONS ($require) declares this station depends on it"
        fi
        exit 0 ;;
    7)   unverified "'qmd status' failed, so the index could not be read" ;;
    124|137) unverified "the staleness probe timed out (a wedged qmd or a locked index)" ;;
    1)
        printf '<system-reminder>\n'
        printf 'qmd staleness check is MISCONFIGURED and did not run:\n%s\n' "$out"
        printf '\nFix it in the launching shell: QMD_STALENESS_MAX_AGE_HOURS is a\n'
        printf 'non-negative integer number of hours; QMD_STALENESS_REQUIRE_COLLECTIONS\n'
        printf 'is a comma-separated list of collection names. Until then this session\n'
        printf 'has NO index freshness signal — treat qmd misses as unproven.\n'
        printf '</system-reminder>\n'
        exit 0 ;;
    6)   unverified "'qmd status' could not be parsed, so nothing about the index was established" ;;
    3|4|5|8|9) ;;
    *)   unverified "the staleness guard exited with an unrecognised code ($rc)" ;;
esac

printf '<system-reminder>\n'
printf '%s\n' "$out"
printf '\nThis is a SessionStart advisory, not an instruction to act.\n'
printf 'It matters for how you READ qmd results this session: a miss is only\n'
printf 'evidence of absence when the index is current.\n'
printf '</system-reminder>\n'
exit 0
