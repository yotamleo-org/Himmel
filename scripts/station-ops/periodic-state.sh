#!/usr/bin/env bash
# scripts/station-ops/periodic-state.sh - the station's periodic state run, one pass.
# standalone-cli: operator — invoked by systemd user timer himmel-station-periodic.service and launchd plist com.himmel.station-periodic.plist
# Usage: periodic-state.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT="$HERE/../handover/chief-kit"
# shellcheck source=../lib/flock.sh
. "$HERE/../lib/flock.sh" || exit 2
# shellcheck source=../lib/git-clean.sh
. "$HERE/../lib/git-clean.sh"
git_env_scrub

STATE_DIR="${PS_STATE_DIR:-$HOME/.himmel/state}"
OUT="$STATE_DIR/station-periodic.out"
LAST="$STATE_DIR/station-periodic.last"
SYNCED="$STATE_DIR/station-periodic.synced-sha"
TO="${PS_TIMEOUT:-timeout}"
command -v "$TO" >/dev/null 2>&1 || { TO=gtimeout; command -v "$TO" >/dev/null 2>&1 || TO=""; }
bounded() { local s="$1"; shift; if [ -n "$TO" ]; then "$TO" -k 5 "$s" "$@" 9>&-; else "$@" 9>&-; fi; }

for ps_seam in PS_PRIMARY PS_BUCKET PS_CHIEF PS_STATE_DIR PS_TIMEOUT PS_STATION_SYNC PS_DRAIN PS_USAGE PS_FETCH PS_WAITER_LIVE; do
    if [ -n "${!ps_seam:-}" ] && [ "${HIMMEL_TEST_FIXTURE:-}" != 1 ]; then
        echo "periodic-state: $ps_seam is honoured only under HIMMEL_TEST_FIXTURE=1" >&2
        exit 2
    fi
done
PRIMARY="${PS_PRIMARY:-}"
if [ -z "$PRIMARY" ]; then
    common="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
    [ -n "$common" ] && PRIMARY="$(dirname "$common")"
fi
[ -n "$PRIMARY" ] || { echo "periodic-state: cannot resolve the primary checkout" >&2; exit 2; }
SYNC_CMD=(bash "$KIT/station-sync.sh"); [ -z "${PS_STATION_SYNC:-}" ] || SYNC_CMD=("$PS_STATION_SYNC")
DRAIN_CMD=(bash "$KIT/drain-owe-spool.sh"); [ -z "${PS_DRAIN:-}" ] || DRAIN_CMD=("$PS_DRAIN")
USAGE_CMD=(bash "$HERE/../lib/usage-preflight.sh"); [ -z "${PS_USAGE:-}" ] || USAGE_CMD=("$PS_USAGE")
FETCH_CMD=(git -C "$PRIMARY" fetch --quiet origin main); [ -z "${PS_FETCH:-}" ] || FETCH_CMD=("$PS_FETCH")
WAITER_CMD="${PS_WAITER_LIVE:-}"

mkdir -p "$STATE_DIR" 2>/dev/null || { echo "periodic-state: no state dir $STATE_DIR" >&2; exit 2; }
# prim-ok: a pass only tries the lock; a pass in flight owns the run, so this one skips
exec 9>"$STATE_DIR/station-periodic.lock"
himmel_flock -n 9 || { echo "PERIODIC skip=running"; exit 0; }

resolve_bucket() {
    local root slug
    if [ -n "${PS_BUCKET:-}" ]; then printf '%s' "$PS_BUCKET"; return 0; fi
    # shellcheck source=../lib/user-slug.sh
    . "$HERE/../lib/user-slug.sh" || return 1
    # shellcheck source=../lib/handover-path.sh
    . "$HERE/../lib/handover-path.sh" || return 1
    root="$(handover_root 2>/dev/null)" || return 1
    slug="$(cd "$HERE/../.." && user_slug 2>/dev/null)" || return 1
    printf '%s/%s/%s' "$root" "$slug" "$(basename "$PRIMARY")"
}

waiter_live() {
    if [ -n "$WAITER_CMD" ]; then $WAITER_CMD >/dev/null 2>&1; return; fi
    # shellcheck source=../lib/merge-block-alert.sh
    ( . "$HERE/../lib/merge-block-alert.sh" && _mba_newest_live_chief >/dev/null 2>&1 )
}

# shellcheck source=../lib/load-dotenv.sh
. "$HERE/../lib/load-dotenv.sh" || exit 2
load_dotenv --root "$PRIMARY" HANDOVER_DIR USER_SLUG JIRA_PROJECT_KEY >/dev/null 2>&1 || true
BUCKET="$(resolve_bucket)" || BUCKET=""
CHIEF="${PS_CHIEF:-${BUCKET##*/}}"
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >> "$OUT" 2>/dev/null; }

drain="skip-no-bucket"
if [ -n "$BUCKET" ] && [ -d "$BUCKET" ]; then
    if bounded 120 "${DRAIN_CMD[@]}" --bucket "$BUCKET" --chief "$CHIEF" >/dev/null 2>&1 </dev/null; then drain=ok; else drain=fail; fi
fi

waiter=none; catchup=skip-waiter; heal=skip-waiter; usage=skip-waiter
if waiter_live; then
    waiter=live
else
    bounded 120 "${FETCH_CMD[@]}" >/dev/null 2>&1 </dev/null || log "fetch failed"
    cur="$(git -C "$PRIMARY" rev-parse --verify --quiet origin/main 2>/dev/null)" || cur=""
    prev=""; [ ! -s "$SYNCED" ] || prev="$(cat "$SYNCED")"
    if [ -z "$cur" ]; then
        catchup=fail-no-ref
    elif [ -z "$prev" ]; then
        head_sha="$(git -C "$PRIMARY" rev-parse --verify --quiet HEAD 2>/dev/null)" || head_sha=""
        printf '%s\n' "${head_sha:-$cur}" > "$SYNCED" && catchup=baseline || catchup=fail-stamp
    elif [ "$prev" = "$cur" ]; then
        catchup=none
    elif [ "$(git -C "$PRIMARY" symbolic-ref --short HEAD 2>/dev/null)" != main ] \
        || [ -n "$(git -C "$PRIMARY" status --porcelain 2>/dev/null)" ]; then
        catchup=skip-dirty
    elif ! git -C "$PRIMARY" merge --ff-only --quiet "$cur" >>"$OUT" 2>&1; then
        catchup=fail-ff
    elif files="$(git -C "$PRIMARY" diff --name-only "$prev" "$cur" 2>/dev/null)"; then
        if printf '%s\n' "$files" | bounded 1500 "${SYNC_CMD[@]}" --files - >>"$OUT" 2>&1; then
            nfiles="$(printf '%s\n' "$files" | grep -c .)" || nfiles=0  # swallow-ok: grep -c exits 1 on a count of 0
            if printf '%s\n' "$cur" > "$SYNCED"; then catchup="synced:$nfiles"; else catchup=fail-stamp; fi
        else
            catchup=fail-sync
        fi
    else
        catchup=fail-diff
    fi
    if [ -n "$BUCKET" ] && [ -d "$BUCKET" ]; then
        if bounded 1500 "${SYNC_CMD[@]}" --heal --bucket "$BUCKET" --chief "$CHIEF" >>"$OUT" 2>&1 </dev/null; then heal=ok; else heal=fail; fi
    else
        heal=skip-no-bucket
    fi
    if CADENCE_USAGE_LAUNCH='' bounded 300 "${USAGE_CMD[@]}" >>"$OUT" 2>&1 </dev/null; then usage=ok; else usage=fail; fi
fi

line="PERIODIC waiter=$waiter drain=$drain catchup=$catchup heal=$heal usage=$usage"
log "$line"
printf '%s\n' "$line"
case "$drain$catchup$heal$usage" in *fail*) exit 1 ;; esac
date +%s > "$LAST" 2>/dev/null || true
exit 0
