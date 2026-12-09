#!/usr/bin/env bash
# scripts/statusline/hud-custom-lines.sh — the SPAWN-FREE composer for himmel's
# custom statusline lines under claude-hud: plain text (hud strips ANSI), no economics rows, only the where-are-we and doctor lines hud has no native equivalent for. Reads pre-computed caches only; its one child, the where-are-we segment, is synchronous and timeout-bounded (no `& disown`; static-no-spawn gate). Fail-open: an error omits only its own line.
# Env: HIMMEL_WHERE_ARE_WE off (0|false|off|no) suppresses the where-are-we line; HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT bounds the segment call in seconds (default 3).
set -uo pipefail

SD="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SD/.." && pwd)"

input=""
if [ ! -t 0 ]; then input="$(cat 2>/dev/null || true)"; fi

cwd=""
if [ -n "$input" ]; then
    cwd="$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null || true)"
fi
[ -n "$cwd" ] || cwd="$PWD"

lines=""
append() { [ -n "$1" ] && { [ -n "$lines" ] && lines="$lines
$1" || lines="$1"; }; }

producer="${HIMMEL_USAGE_PRODUCER:-$SD/usage-cache-producer.sh}"
usage_cache="${CLAUDE_USAGE_CACHE:-/tmp/claude/statusline-usage-cache.json}"
usage_ttl="${USAGE_CACHE_TTL:-300}"
case "$usage_ttl" in ''|*[!0-9]*) usage_ttl=300 ;; esac
prod_timeout="${HIMMEL_USAGE_PRODUCER_TIMEOUT:-2}"
case "$prod_timeout" in ''|*[!0-9]*) prod_timeout=2 ;; esac
prod_to=""
if command -v timeout >/dev/null 2>&1; then prod_to="timeout $prod_timeout"
elif command -v gtimeout >/dev/null 2>&1; then prod_to="gtimeout $prod_timeout"; fi
if [ -f "$producer" ] && [ -n "$input" ]; then
    prod_stale=1
    if [ -f "$usage_cache" ]; then
        um=$(stat -c %Y "$usage_cache" 2>/dev/null || stat -f %m "$usage_cache" 2>/dev/null || echo 0)
        age=$(( $(date +%s) - um ))
        [ "$age" -ge 0 ] && [ "$age" -lt "$usage_ttl" ] && prod_stale=0
    fi
    if [ "$prod_stale" -eq 1 ]; then
        # shellcheck disable=SC2086  # prod_to is the intentional "timeout N" seam word-split
        printf '%s' "$input" | USAGE_PRODUCER_CALLER=statusline $prod_to bash "$producer" >/dev/null 2>&1 || true
    fi
fi

_waw_enabled() {
    case "$(printf '%s' "${HIMMEL_WHERE_ARE_WE:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}
seg_timeout="${HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT:-3}"
case "$seg_timeout" in ''|*[!0-9]*) seg_timeout=3 ;; esac
seg="$ROOT/where-are-we/statusline-segment.sh"
if _waw_enabled && [ -f "$seg" ]; then
    seg_to=""
    if command -v timeout >/dev/null 2>&1; then seg_to="timeout $seg_timeout"
    elif command -v gtimeout >/dev/null 2>&1; then seg_to="gtimeout $seg_timeout"; fi
    # shellcheck disable=SC2086  # seg_to is the intentional "timeout N" seam word-split
    waw="$(printf '%s' "$input" | $seg_to bash "$seg" --cwd "$cwd" 2>/dev/null || true)"
    append "$waw"
fi

doc_counts="$(cat "${HIMMEL_DOCTOR_STATE_DIR:-${HOME:-}/.himmel/state/doctor-cadence}/counts" 2>/dev/null || true)"
case "$doc_counts" in
    fail=[0-9]*" warn="[0-9]*)
        doc_fail="${doc_counts#fail=}"; doc_fail="${doc_fail%% *}"
        doc_warn="${doc_counts##*warn=}"
        case "$doc_fail$doc_warn" in
            *[!0-9]*) ;;
            *) if [ "$((10#$doc_fail + 10#$doc_warn))" -gt 0 ]; then
                   doc_f="${HIMMEL_DOCTOR_STATE_DIR:-${HOME:-}/.himmel/state/doctor-cadence}/counts"
                   doc_m="$(stat -c %Y "$doc_f" 2>/dev/null || stat -f %m "$doc_f" 2>/dev/null || true)"
                   doc_age=""
                   case "$doc_m" in
                       ''|*[!0-9]*) ;;
                       *) doc_h=$(( ($(date +%s) - doc_m) / 3600 ))
                          if [ "$doc_h" -ge 48 ]; then doc_age=" ($((doc_h / 24))d old)"
                          elif [ "$doc_h" -ge 24 ]; then doc_age=" (${doc_h}h old)"; fi ;;
                   esac
                   append "$(printf 'himmel-doctor  %s FAIL  %s WARN%s' "$doc_fail" "$doc_warn" "$doc_age")"
               fi ;;
        esac ;;
esac

printf '%s\n' "$lines"
exit 0
