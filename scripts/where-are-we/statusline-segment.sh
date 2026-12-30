#!/usr/bin/env bash
# scripts/where-are-we/statusline-segment.sh — the where-are-we status-line
# segment. Reads OFFLINE on the render path and emits ONE
# line: the active-handover marker + ticket (+ its 514-ledger status) + the epic
# rollup. Composed onto the base bar by scripts/where-are-we/statusline.sh.
#
#   ⎇ <KEY>[ 📋][ <ledger-status>][ · <EPIC> <done>/<total>]
#
# Sources (all offline; at most ONE node spawn — the ledger slice):
#   - ticket KEY  : bash regex on the branch (no node).
#   - 📋 marker   : presence of <handover_root>/breadcrumbs/<KEY>.json (the
#                   resume breadcrumb; layout-agnostic, no node).
#   - ledger stat : provision.mjs slice (the one node spawn; "—"/empty → omit).
#   - epic rollup : a CACHED read of the rollup file (no network); a stale/cold
#                   cache fires a DETACHED, lock-gated refresh (statusline-rollup.sh).
#
# FAIL-OPEN everywhere: any error omits only its own part; never errors/hangs.
# Gated by HIMMEL_WHERE_ARE_WE (default ON — opt-out on an explicit
# 0|false|off|no) — defense-in-depth (the wrapper also gates) so the segment is
# testable in isolation.
#
# Test seams: --branch / --cwd ; HANDOVER_DIR (breadcrumb root, existing) ;
#   --ledger (provision.mjs ledger path) ; HIMMEL_WHERE_ARE_WE_ROLLUP_DIR
#   (rollup AND ledger-slice cache dir, default /tmp/claude) ; HIMMEL_WHERE_ARE_WE_ROLLUP_CMD
#   (refresh command, default the sibling statusline-rollup.sh) ;
#   HIMMEL_WHERE_ARE_WE_REFRESH_SYNC (run the refresh foreground, deterministic).
set -uo pipefail

branch_override="" cwd_override="" ledger_override=""
while [ $# -gt 0 ]; do
    case "$1" in
        --branch) branch_override="${2:-}"; shift 2 ;;
        --cwd)    cwd_override="${2:-}"; shift 2 ;;
        --ledger) ledger_override="${2:-}"; shift 2 ;;
        *)        shift ;;
    esac
done

input=""
if [ ! -t 0 ]; then input="$(cat 2>/dev/null || true)"; fi

_enabled() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}
_enabled "${HIMMEL_WHERE_ARE_WE:-}" || exit 0

SD="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SD/../.." && pwd)"

cwd=""
if [ -n "$cwd_override" ]; then
    cwd="$cwd_override"
elif [ -n "$input" ]; then
    cwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null || true)"
fi
[ -n "$cwd" ] || cwd="$PWD"

branch="$branch_override"
if [ -z "$branch" ]; then
    branch="$(git -C "$cwd" symbolic-ref --short HEAD 2>/dev/null || true)"
fi
[ -n "$branch" ] || exit 0

key=""
case "$branch" in
    */*)
        rest="${branch#*/}"
        cand="$(printf '%s' "$rest" | sed -n 's/^\([A-Za-z][A-Za-z]*-[0-9][0-9]*\).*/\1/p')"
        [ -n "$cand" ] && key="$(printf '%s' "$cand" | tr '[:lower:]' '[:upper:]')"
        ;;
esac
[ -n "$key" ] || exit 0

now="$(date +%s)"

marker=""
if [ -f "$ROOT/scripts/lib/handover-path.sh" ]; then
    # shellcheck disable=SC1091
    if . "$ROOT/scripts/lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
    # shellcheck source=/dev/null
    . "$ROOT/scripts/lib/handover-path.sh" 2>/dev/null || true
    hroot=""
    if command -v handover_root >/dev/null 2>&1; then
        hroot="$(handover_root 2>/dev/null || true)"
    fi
    if [ -n "$hroot" ] && [ -f "$hroot/breadcrumbs/$key.json" ]; then
        if jq -e . "$hroot/breadcrumbs/$key.json" >/dev/null 2>&1; then
            marker="📋"
        fi
    fi
fi

status=""
node_bin="${HIMMEL_WHERE_ARE_WE_NODE_BIN:-}"
if [ -z "$node_bin" ] && [ -f "$ROOT/scripts/lib/resolve-node.sh" ]; then
    # shellcheck source=/dev/null
    . "$ROOT/scripts/lib/resolve-node.sh" 2>/dev/null || true
    if command -v resolve_node >/dev/null 2>&1; then
        node_bin="$(resolve_node 2>/dev/null || true)"
    fi
fi
[ -n "$node_bin" ] || node_bin="$(command -v node 2>/dev/null || true)"
ledger="$ledger_override"
[ -n "$ledger" ] || ledger="$ROOT/.where-are-we/ledger.jsonl"
seg_to=""
if command -v timeout >/dev/null 2>&1; then seg_to="timeout"
elif command -v gtimeout >/dev/null 2>&1; then seg_to="gtimeout"; fi
node_to="${HIMMEL_WHERE_ARE_WE_NODE_TIMEOUT:-3}"
case "$node_to" in ''|*[!0-9]*) node_to=3 ;; esac
cachedir="${HIMMEL_WHERE_ARE_WE_ROLLUP_DIR:-/tmp/claude}"
slice_stale_max_minutes=60
slice_append_max_bytes=1048576

slice_cache_still_valid() {
    local raw ostamp oino_size oino osize added
    [ -n "$stamp" ] && [ -f "$slice_cache" ] && [ ! -L "$slice_cache" ] && [ -O "$slice_cache" ] || return 1
    raw="$(<"$slice_cache")" 2>/dev/null || raw=""
    ostamp="${raw%%$'\n'*}"
    case "$ostamp" in
        "$ledger|"*) have=1; [ "$raw" != "$ostamp" ] && old="${raw#*$'\n'}" ;;
    esac
    [ "$ostamp" = "$stamp" ] && return 0
    [ "$have" -eq 1 ] || return 1
    oino_size="${ostamp#"$ledger|"}"
    oino="${oino_size%% *}" osize="${oino_size#* }"
    case "$osize" in ''|*[!0-9]*) osize="" ;; esac
    [ -n "$osize" ] && [ "$oino" = "${lst%% *}" ] && [ "$lsize" -gt "$osize" ] \
        && [ "$(( lsize - osize ))" -le "$slice_append_max_bytes" ] || return 1
    added="$(tail -c +"$(( osize + 1 ))" "$ledger" 2>/dev/null | head -c "$(( lsize - osize ))"; printf x)"
    added="${added%x}"
    [ "${#added}" -gt 0 ] && [ "${added: -1}" = $'\n' ] && [[ "$added" != *"\"$key\""* ]] \
        && [[ "$added" != *'\u'* ]] \
        && . "$ROOT/scripts/lib/prim.sh" 2>/dev/null || return 1
    printf '%s\n%s\n' "$stamp" "$old" | atomic_write "$slice_cache" 2>/dev/null || true
}

slice_cache_may_be_served_stale() {
    [ "$have" -eq 1 ] && [ -n "$(find "$slice_cache" -mmin "-$slice_stale_max_minutes" 2>/dev/null)" ]
}

if [ -n "$node_bin" ] && [ -f "$ledger" ] && [ -n "$seg_to" ]; then
    slice_cache="$cachedir/where-are-we-slice-$key.txt"
    stamp="" lsize=""
    lst="$(stat -c '%i %s' "$ledger" 2>/dev/null || stat -f '%i %z' "$ledger" 2>/dev/null || true)"
    if [ -n "$lst" ]; then stamp="$ledger|$lst"; lsize="${lst#* }"; fi
    have=0 slice="" old=""
    if slice_cache_still_valid; then
        slice="$old"
    else
        mkdir -p "$cachedir" 2>/dev/null || true
        slice="$("$seg_to" "$node_to" "$node_bin" "$ROOT/scripts/where-are-we/provision.mjs" slice --ledger "$ledger" --for "$key" --index "$cachedir/where-are-we-slice-index.ndjson" 2>/dev/null)"
        slice_rc=$?
        if [ "$slice_rc" -eq 0 ] && [ -n "$stamp" ] && [ -d "$cachedir" ] \
           && . "$ROOT/scripts/lib/prim.sh" 2>/dev/null; then
            printf '%s\n%s\n' "$stamp" "$slice" | atomic_write "$slice_cache" 2>/dev/null || true
        elif [ "$slice_rc" -ne 0 ] && slice_cache_may_be_served_stale; then
            slice="$old"
        fi
    fi
    if [ -n "$slice" ]; then
        st="$(printf '%s\n' "$slice" | sed -n 's/^- status: //p' | head -n1)"
        case "$st" in ""|"—") st="" ;; esac
        status="$st"
    fi
fi

cache="$cachedir/where-are-we-rollup-$key.json"
epic_part=""
if [ -f "$cache" ]; then
    ej="$(jq -r '.epic // empty' "$cache" 2>/dev/null || true)"
    dj="$(jq -r '.done' "$cache" 2>/dev/null || true)"
    tj="$(jq -r '.total' "$cache" 2>/dev/null || true)"
    if [ -n "$ej" ] && printf '%s' "$dj" | grep -qE '^[0-9]+$' && printf '%s' "$tj" | grep -qE '^[0-9]+$'; then
        epic_part="$ej $dj/$tj"
    fi
fi

need_refresh=0
if [ ! -f "$cache" ]; then
    need_refresh=1
else
    cmt="$(stat -c %Y "$cache" 2>/dev/null || stat -f %m "$cache" 2>/dev/null || echo 0)"
    ttl="${HIMMEL_WHERE_ARE_WE_ROLLUP_TTL:-900}"
    case "$ttl" in ''|*[!0-9]*) ttl=900 ;; esac
    if [ "$(( now - cmt ))" -gt "$ttl" ]; then need_refresh=1; fi
fi
if [ "$need_refresh" -eq 1 ] && [ -n "${HIMMEL_WHERE_ARE_WE_REFRESH_SYNC:-}" ] \
   && [ ! -d "$cache.lock" ]; then
    mkdir -p "$cachedir" 2>/dev/null || true
    rollup_cmd="${HIMMEL_WHERE_ARE_WE_ROLLUP_CMD:-bash $SD/statusline-rollup.sh}"
    # shellcheck disable=SC2086  # rollup_cmd is the intentional "bash <path>" seam word-split
    $rollup_cmd --key "$key" --out "$cache" >/dev/null 2>&1 || true
fi

line="⎇ $key"
[ -n "$marker" ] && line="$line $marker"
[ -n "$status" ] && line="$line $status"
[ -n "$epic_part" ] && line="$line · $epic_part"
printf '%s\n' "$line"
exit 0
