#!/usr/bin/env bash
# scripts/station-ops/periodic-state.sh - the station's periodic state run, one pass.
# standalone-cli: operator — invoked by systemd user timer himmel-station-periodic.service and launchd plist com.himmel.station-periodic.plist
# Usage: periodic-state.sh [run] | arm [--unit merge-runner|chief-news] [--dry-run] | disarm [--unit merge-runner|chief-news] [--dry-run]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT="$HERE/../handover/chief-kit"
# shellcheck source=../lib/flock.sh
. "$HERE/../lib/flock.sh" || exit 2
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 2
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

for ps_seam in PS_PRIMARY PS_BUCKET PS_CHIEF PS_STATE_DIR PS_TIMEOUT PS_STATION_SYNC PS_DRAIN PS_USAGE PS_FETCH PS_WAITER_LIVE PS_UNIT_DIR PS_PLIST_DIR PS_SYSTEMCTL PS_LAUNCHCTL PS_OS PS_PARITY_BETWEEN; do
    if [ -n "${!ps_seam:-}" ] && [ "${HIMMEL_TEST_FIXTURE:-}" != 1 ]; then
        echo "periodic-state: $ps_seam is honoured only under HIMMEL_TEST_FIXTURE=1" >&2
        exit 2
    fi
done
UNIT_BASE="himmel-station-periodic"
PLIST_LABEL="com.himmel.station-periodic"
PATH_RE='^/[A-Za-z0-9._/@+-]+$'
UNITS="$HERE/units"

render_unit() {
    local src="$1" line out="" real units_real
    [ -f "$src" ] && [ ! -L "$src" ] || { echo "periodic-state: no unit template $src" >&2; return 1; }
    real="$(cd "$(dirname "$src")" && pwd -P)/$(basename "$src")" || return 1
    units_real="$(cd "$UNITS" && pwd -P)" || return 1
    case "$real" in "$units_real"/*) ;; *) echo "periodic-state: $src is outside the units directory" >&2; return 1 ;; esac
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line//@HIMMEL_ROOT@/$ROOT_R}"; out+="${line//@HOME@/$HOME_R}"$'\n'
    done < "$real"
    printf '%s' "$out"
}

cmd_arm_disarm() {
    local sub="$1" dry=0 unit="" root os sc lc dir f t
    shift
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) dry=1; shift ;;
            --unit)
                case "${2:-}" in merge-runner|chief-news) ;; *) echo "periodic-state: unknown unit: ${2:-}" >&2; return 1 ;; esac
                unit="$2" UNIT_BASE="himmel-$2"; shift 2 ;;
            *) echo "periodic-state: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    root="$(cd "$HERE/../.." && pwd -P)" || return 2
    [[ "$root" =~ $PATH_RE ]] && [[ "${HOME:-}" =~ $PATH_RE ]] || { echo "periodic-state: the checkout or home path holds a character a unit cannot carry" >&2; return 2; }
    os="${PS_OS:-$(uname -s 2>/dev/null)}"
    sc="${PS_SYSTEMCTL:-systemctl}"; lc="${PS_LAUNCHCTL:-launchctl}"
    case "$os" in
        Linux)
            dir="${PS_UNIT_DIR:-$HOME/.config/systemd/user}"
            if [ "$sub" = disarm ]; then
                if [ ! -f "$dir/$UNIT_BASE.timer" ] && [ ! -f "$dir/$UNIT_BASE.service" ]; then echo "periodic-state: nothing armed, disarm is a no-op"; return 0; fi
                if [ "$dry" -eq 1 ]; then echo "DRY periodic-state: would disable the timer and remove its units from $dir"; return 0; fi
                "$sc" --user disable --now "$UNIT_BASE.timer" >/dev/null 2>&1 || true  # swallow-ok: an already-disabled timer still gets its files removed
                rm -f "$dir/$UNIT_BASE.service" "$dir/$UNIT_BASE.timer" || return 4
                "$sc" --user daemon-reload >/dev/null 2>&1 || true  # t13b-ok: one-shot daemon-reload, no resident process # swallow-ok: no user manager means nothing is loaded
                echo "periodic-state: disarmed"; return 0
            fi
            if [ "$dry" -eq 1 ]; then echo "DRY periodic-state: would install $UNIT_BASE.service and .timer in $dir and enable the timer"; return 0; fi
            ROOT_R="${root//%/%%}"; HOME_R="${HOME//%/%%}"
            mkdir -p "$dir" || return 4
            for f in service timer; do
                t="$(render_unit "$UNITS/$UNIT_BASE.$f")" && [ -n "$t" ] || return 4
                printf '%s' "$t" > "$dir/$UNIT_BASE.$f" || return 4
            done
            "$sc" --user daemon-reload || { echo "periodic-state: systemctl --user daemon-reload failed" >&2; return 4; }  # t13b-ok: one-shot daemon-reload, no resident process
            "$sc" --user enable --now "$UNIT_BASE.timer" || { echo "periodic-state: enabling the timer failed" >&2; return 4; }
            echo "periodic-state ARMED: timer in $dir" ;;
        Darwin)
            [ -z "$unit" ] || { echo "periodic-state: --unit $unit is Linux only" >&2; return 2; }
            dir="${PS_PLIST_DIR:-$HOME/Library/LaunchAgents}"
            if [ "$sub" = disarm ]; then
                if [ ! -f "$dir/$PLIST_LABEL.plist" ]; then echo "periodic-state: nothing armed, disarm is a no-op"; return 0; fi
                if [ "$dry" -eq 1 ]; then echo "DRY periodic-state: would unload and remove $dir/$PLIST_LABEL.plist"; return 0; fi
                "$lc" bootout "gui/$(id -u)/$PLIST_LABEL" >/dev/null 2>&1 || true  # swallow-ok: an unloaded agent still gets its plist removed
                rm -f "$dir/$PLIST_LABEL.plist" || return 4
                echo "periodic-state: disarmed"; return 0
            fi
            if [ "$dry" -eq 1 ]; then echo "DRY periodic-state: would install $PLIST_LABEL.plist in $dir and load it"; return 0; fi
            ROOT_R="$root"; HOME_R="$HOME"
            mkdir -p "$dir" || return 4
            t="$(render_unit "$UNITS/$PLIST_LABEL.plist")" && [ -n "$t" ] || return 4
            printf '%s' "$t" > "$dir/$PLIST_LABEL.plist" || return 4
            "$lc" bootout "gui/$(id -u)/$PLIST_LABEL" >/dev/null 2>&1 || true  # swallow-ok: re-arm replaces a loaded agent, none loaded is fine
            "$lc" bootstrap "gui/$(id -u)" "$dir/$PLIST_LABEL.plist" || { echo "periodic-state: launchctl bootstrap failed" >&2; return 4; }  # t13b-ok: one-shot launchctl bootstrap of the periodic agent
            echo "periodic-state ARMED: launchd agent in $dir" ;;
        *) echo "periodic-state: Linux and macOS only" >&2; return 2 ;;
    esac
}

case "${1:-run}" in
    arm|disarm) cmd_arm_disarm "$@"; exit $? ;;
esac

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
lock_rc=0
himmel_flock -n 9 || lock_rc=$?
[ "$lock_rc" -ne 1 ] || { echo "PERIODIC skip=running"; exit 0; }
[ "$lock_rc" -eq 0 ] || { echo "periodic-state: cannot take $STATE_DIR/station-periodic.lock (lock call exit $lock_rc)" >&2; exit 2; }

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

bounded 60 bash "$HERE/retire-units.sh" >>"$OUT" 2>&1 </dev/null || log "retire-units failed"

drain="skip-no-bucket"
if [ -n "$BUCKET" ] && [ -d "$BUCKET" ]; then
    if bounded 120 "${DRAIN_CMD[@]}" --bucket "$BUCKET" --chief "$CHIEF" >>"$OUT" 2>&1 </dev/null; then drain=ok; else drain=fail; fi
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

parity=fail; t3parity=fail
PARITY="$HERE/policy-parity.sh"
SNAP="$STATE_DIR/station-policy.json"
GEN="$STATE_DIR/peer-generation.json"
GEN_COPY="$GEN.pass.$$"
trap 'rm -f "$GEN_COPY"' EXIT
if snap="$(bounded 30 bash "$PARITY" emit --repo "$PRIMARY" 2>>"$OUT" </dev/null)" && printf '%s\n' "$snap" | atomic_write "$SNAP"; then
    have_copy=0
    if [ -f "$GEN" ] && cp "$GEN" "$GEN_COPY" 2>>"$OUT"; then have_copy=1; fi
    parity=emitted
    if [ "$have_copy" -eq 1 ]; then
        jq -c .peer_policy "$GEN_COPY" 2>>"$OUT" | bash "$PARITY" compare --local "$SNAP" - >>"$OUT" 2>&1
        case "$?" in 0) parity=ok ;; 1) parity=fail-drift ;; *) parity=fail ;; esac
    fi
    [ -z "${PS_PARITY_BETWEEN:-}" ] || $PS_PARITY_BETWEEN >/dev/null 2>&1
    if [ "$(jq -r '.t3.binding // empty' "$SNAP" 2>>"$OUT")" = mismatch ]; then
        t3parity=fail-binding
        node -e 'const s = require(process.argv[1]); console.log(s.BIND_HINT(s.stationId()))' "$HERE/../lib/station-id.cjs" >>"$OUT" 2>&1
    elif paired="$(node -e 'process.stdout.write(require(process.argv[1]).peer() ? "yes" : "no")' "$HERE/../lib/station-id.cjs" 2>>"$OUT")"; then
        if [ "$paired" = no ]; then
            t3parity=skip-unpaired
        elif [ "$have_copy" -eq 0 ] || [ "$(jq -r '.t3 == null' "$SNAP" 2>>"$OUT")" = true ]; then
            t3parity=fail-missing
        else
            bash "$PARITY" t3-compare --local "$SNAP" "$GEN_COPY" >>"$OUT" 2>&1
            case "$?" in 0) t3parity=ok ;; 1) t3parity=fail-drift ;; 3) t3parity=fail-stale ;; *) t3parity=fail ;; esac
        fi
    fi
fi

line="PERIODIC waiter=$waiter drain=$drain catchup=$catchup heal=$heal usage=$usage parity=$parity t3parity=$t3parity"
log "$line"
printf '%s\n' "$line"
case "$drain$catchup$heal$usage$parity$t3parity" in *fail*) exit 1 ;; esac
date +%s > "$LAST" 2>/dev/null || true
exit 0
