#!/usr/bin/env bash
# scripts/lib/state-health.sh - reads scripts/lib/state-health-registry.tsv and judges each periodic state store.
#   state_health_eval <registry> <health-dir> [<now>]   prints `CRITICAL|WARN <id> <reason>` per problem; rc 2 on an unreadable registry
#   state_health_record <health-dir> <id> <rc> <note> [<now>]   writes <health-dir>/<id>.json atomically
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || return 1

_SH_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
_SH_SKEW=300

_sh_registry_rows() {
    local d p allow=""
    [ ! -L "${1:-}" ] || return 2
    d="$(cd "$(dirname "${1:-}")" 2>/dev/null && pwd -P)" || return 2
    p="$d/$(basename "$1")"
    [ -z "${HIMMEL_STATE_HEALTH_ALLOW_DIR:-}" ] || allow="$(cd "$HIMMEL_STATE_HEALTH_ALLOW_DIR" 2>/dev/null && pwd -P)"
    case "$p" in "$_SH_ROOT"/*) ;; "${allow:-$_SH_ROOT}"/*) ;; *) return 2 ;; esac
    cat "$p"
}

_sh_num() {
    local v
    v="$(sed -nE "s/.*\"$2\":(-?[0-9]{1,15})([^0-9]|\$).*/\\1/p" "$1" 2>/dev/null | head -n 1)"
    [ -n "$v" ] || return 0
    case "$v" in -*) printf '%s\n' "-$((10#${v#-}))" ;; *) printf '%s\n' "$((10#$v))" ;; esac
}

_sh_mtime() {
    stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null # gnu-ok: the BSD stat -f is the fallback
}

state_health_eval() {
    local reg="${1:-}" hdir="${2:-}" now="${3:-}" id class cadence max art hid wcmd heal owner file hj mt rc ok skips ref age rows
    [ -r "$reg" ] || return 2
    rows="$(_sh_registry_rows "$reg")" || return 2
    [ -n "$now" ] || now="$(date +%s)"
    # shellcheck disable=SC2034
    while IFS=$'\t' read -r id class cadence max art hid wcmd heal owner; do
        case "$id" in ''|'#'*) continue ;; esac
        case "$hid" in ''|*[!abcdefghijklmnopqrstuvwxyz0123456789_]*) return 2 ;; esac
    done <<EOF
$rows
EOF
    # shellcheck disable=SC2034
    while IFS=$'\t' read -r id class cadence max art hid wcmd heal owner; do
        case "$id" in ''|'#'*) continue ;; esac
        case "$max" in ''|*[!0-9]*) continue ;; esac
        max=$((10#$max))
        file="${art/#\~/$HOME}"
        hj="$hdir/$hid.json"
        rc=""; ok=""; skips=""
        if [ -r "$hj" ]; then rc="$(_sh_num "$hj" last_rc)"; ok="$(_sh_num "$hj" last_ok_ts)"; skips="$(_sh_num "$hj" consecutive_skips)"; fi
        if [ -r "$hj" ] && grep -Eq '"last_ok_ts":[0-9]{16,}' "$hj"; then echo "CRITICAL $id malformed last_ok_ts"; fi
        mt=""
        if [ -e "$file" ]; then mt="$(_sh_mtime "$file")"; fi
        if [ "${skips:-0}" -ge 2 ]; then echo "WARN $id skipped_x$skips"; fi
        [ -n "$mt" ] || [ "${ok:-0}" -gt 0 ] || { [ -n "$rc" ] && [ "$rc" != 0 ]; } || continue
        if [ -n "$ok" ] && [ "$ok" -gt $((now + _SH_SKEW)) ]; then
            echo "CRITICAL $id future last_ok_ts $((ok - now))s ahead of the clock"
            ok=""
        fi
        ref="${mt:-0}"
        if [ -n "$ok" ] && [ "$ok" -gt "$ref" ]; then ref="$ok"; fi
        if [ -n "$rc" ] && [ "$rc" != 0 ]; then echo "CRITICAL $id last_rc=$rc"; fi
        age=$((now - ref))
        if [ "$age" -gt "$max" ]; then echo "CRITICAL $id stale $((age / 60))m over the limit of $((max / 60))m"; fi
    done <<EOF
$rows
EOF
}

state_health_skip() {
    local hdir="${1:-}" id="${2:-}" now="${3:-}" why="${4:-}"
    case "$id" in ''|*[!A-Za-z0-9_]*) return 2 ;; esac
    [ -n "$now" ] || now="$(date +%s)"
    mkdir -p "$hdir" || return 1
    with_lock "${hdir%/}.lock" _sh_skip_locked "$hdir" "$id" "$now" "$why"
}

_sh_skip_locked() {
    local hdir="$1" id="$2" now="$3" why="$4" f rc="" ok="" skips=""
    f="$hdir/$id.json"
    if [ -r "$f" ]; then rc="$(_sh_num "$f" last_rc)"; ok="$(_sh_num "$f" last_ok_ts)"; skips="$(_sh_num "$f" consecutive_skips)"; fi
    why="$(printf '%s' "$why" | tr -c 'A-Za-z0-9 ,._:=/-' ' ' | tail -c 400)"
    printf '{"id":"%s","last_rc":%s,"last_ts":%s,"last_ok_ts":%s,"consecutive_skips":%s,"note":"skipped%s"}\n' "$id" "${rc:-0}" "$now" "${ok:-0}" "$((${skips:-0} + 1))" "${why:+:$why}" | atomic_write "$f"
}

state_health_record() {
    local hdir="${1:-}" id="${2:-}" rc="${3:-}" note="${4:-}" now="${5:-}"
    case "$id" in ''|*[!A-Za-z0-9_]*) return 2 ;; esac
    case "$rc" in ''|*[!0-9]*) return 2 ;; esac
    [ -n "$now" ] || now="$(date +%s)"
    mkdir -p "$hdir" || return 1
    with_lock "${hdir%/}.lock" _sh_record_locked "$hdir" "$id" "$rc" "$note" "$now"
}

_sh_record_locked() {
    local hdir="$1" id="$2" rc="$3" note="$4" now="$5" ok=""
    if [ "$rc" = 0 ]; then ok="$now"; elif [ -r "$hdir/$id.json" ]; then ok="$(_sh_num "$hdir/$id.json" last_ok_ts)"; fi
    note="$(printf '%s' "$note" | tr -c 'A-Za-z0-9 ._:=/-' ' ' | tail -c 400)"
    printf '{"id":"%s","last_rc":%s,"last_ts":%s,"last_ok_ts":%s,"consecutive_skips":0,"note":"%s"}\n' "$id" "$rc" "$now" "${ok:-0}" "$note" | atomic_write "$hdir/$id.json"
}
