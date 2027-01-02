#!/usr/bin/env bash
# snyk-scan-cadence.sh: weekly or nightly station run of snyk-scan.sh (run | arm | disarm | status); OFF until armed, alerts via cadence-alert.sh.
# Usage: snyk-scan-cadence.sh run [--repo <path>] [--nightly 0-6 --ticket <key> [--hand-on <program>]]; arm [--nightly --ticket <key> [--hand-on <program>]] [--day 0-6] [--time HH:MM] [--force] [--dry-run]; list; status; disarm [--dry-run].
# Exit: run 0 clean, 1 High/Critical or failed scan, 64 usage. Platform: cron (Linux).
set -uo pipefail

TASK_NAME="HIMMEL-SnykScan"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ALERT="$SCRIPT_DIR/../luna/cadence-alert.sh"
SCAN="${SNYKCAD_SCAN:-$SCRIPT_DIR/snyk-scan.sh}"
AUDIT="${SNYKCAD_AUDIT:-$SCRIPT_DIR/security-audit-cadence.sh}"
MEDIUM="${SNYKCAD_MEDIUM:-$SCRIPT_DIR/snyk-medium.py}"
JOB_STATUS="$SCRIPT_DIR/../lib/job-status.sh"
STATE_DIR="${SNYK_SCAN_STATE_DIR:-${HOME:-}/.himmel/state/snyk-scan}"
CRONTAB_BIN="${SNYKCAD_CRONTAB:-crontab}"
RUNNER_DIR="${SNYKCAD_RUNNER_DIR:-${HOME:-}/.claude/snyk-scan-cadence}"
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh" || { echo "ERR snyk-scan-cadence: cannot source crontab-locked-rmw.sh" >&2; exit 2; }
# shellcheck source=../lib/load-dotenv.sh
. "$SCRIPT_DIR/../lib/load-dotenv.sh" || { echo "ERR snyk-scan-cadence: cannot source load-dotenv.sh" >&2; exit 2; }
# shellcheck source=../cadence-cron.sh
. "$SCRIPT_DIR/../cadence-cron.sh" || { echo "ERR snyk-scan-cadence: cannot source cadence-cron.sh" >&2; exit 2; }

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

newest_report() (
    dir="${SNYK_SCAN_OUT_DIR:-}"
    if [ -z "$dir" ]; then
        # shellcheck source=../lib/handover-path.sh
        . "$SCRIPT_DIR/../lib/handover-path.sh" || exit 1
        # shellcheck source=../lib/go-gate.sh
        . "$SCRIPT_DIR/../lib/go-gate.sh" || exit 1
        dir="$(handover_root)/$(go_verdict_scope "$1")/specs/security/snyk" || exit 1
    fi
    last=""
    for f in "$dir"/????-??-??.json; do [ ! -f "$f" ] || last="$f"; done
    printf '%s' "$last"
    [ -n "$last" ]
)

cmd_list() {
    local repo report
    if ! repo="$(resolve_primary)" || ! report="$(newest_report "$repo")"; then echo "ERR snyk-scan-cadence: no scan report found" >&2; return 2; fi
    python3 -I "$MEDIUM" list "$repo" "$report"
}

cmd_run() {
    local repo="" nightly="" ticket="" hand_on="" report out rc args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --repo)
                [ $# -ge 2 ] || { echo "ERR snyk-scan-cadence: --repo needs a value" >&2; return 64; }
                repo="$2"; shift 2 ;;
            --nightly)
                [[ "${2:-}" =~ ^[0-6]$ ]] || { echo "ERR snyk-scan-cadence: --nightly needs the weekday of the package part, 0-6" >&2; return 64; }
                nightly="$2"; shift 2 ;;
            --ticket) ticket="${2:-}"; shift 2 ;;
            --hand-on)
                [ -x "${2:-}" ] || { echo "ERR snyk-scan-cadence: --hand-on needs a program" >&2; return 64; }
                hand_on="$2"; shift 2 ;;
            *) echo "ERR snyk-scan-cadence: unknown arg: $1" >&2; return 64 ;;
        esac
    done
    [ -z "$nightly" ] || [[ "$ticket" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || { echo "ERR snyk-scan-cadence: --nightly needs --ticket <key>, for the changes to the list of judged findings" >&2; return 64; }
    [ -n "$repo" ] || repo="$(resolve_primary)" || { echo "ERR snyk-scan-cadence: cannot resolve the repo" >&2; return 64; }
    mkdir -p "$STATE_DIR" || return 2
    out="$STATE_DIR/last-run.log"
    if [ -n "$nightly" ] && [ "$(date +%w)" != "$nightly" ]; then args=(--code-only); fi
    bash "$SCAN" --repo "$repo" ${args[@]+"${args[@]}"} > "$out" 2>&1
    rc=$?
    cat "$out"
    if [ -n "$nightly" ] && [ "$rc" -gt 1 ]; then
        bash "$JOB_STATUS" write snyk-scan "$rc" failed
        bash "$ALERT" fail snyk-night "scan-rc-$rc" "$out" "tonight's code scan did not finish, so new findings are not known" "read the log of the scan"
        return 1
    fi
    if [ -n "$nightly" ]; then
        bash "$ALERT" clear snyk-scan
        report="$(newest_report "$repo")"
        python3 -I "$MEDIUM" night "$repo" "$report" "$STATE_DIR" "$ticket" ${hand_on:+"$hand_on"} > "$STATE_DIR/last-medium.log" 2>&1
        rc=$?
        cat "$STATE_DIR/last-medium.log"
        case "$rc" in
            0) bash "$ALERT" clear snyk-night; bash "$JOB_STATUS" write snyk-scan 0 ok ;;
            1) bash "$JOB_STATUS" write snyk-scan 0 ok ;;
            *) bash "$JOB_STATUS" write snyk-scan "$rc" failed
               [ "$rc" -eq 2 ] || bash "$ALERT" fail snyk-night "medium-rc-$rc" "$STATE_DIR/last-medium.log" "the medium findings were not read tonight" "read the log" ;;
        esac
        bash "$AUDIT" run --repo "$repo" > "$STATE_DIR/last-audit.log" 2>&1 && { cat "$STATE_DIR/last-audit.log"; return 0; }
        cat "$STATE_DIR/last-audit.log"
        bash "$ALERT" fail snyk-scan audit-failed "$STATE_DIR/last-audit.log"
        return 1
    fi
    case "$rc" in
        0) bash "$ALERT" clear snyk-scan; return 0 ;;
        1) bash "$ALERT" fail snyk-scan high-findings "$out" "the scan found high or critical findings" "read the scan log and decide which one to fix"; return 1 ;;
        *) bash "$ALERT" fail snyk-scan "scan-rc-$rc" "$out"; return 1 ;;
    esac
}

cron_read() {
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    CRON_TAB="$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>&1)" && return 0
    crontab_is_empty "$?" "$CRON_TAB" && { CRON_TAB=""; return 0; }
    echo "ERR snyk-scan-cadence: cannot read the crontab: $CRON_TAB" >&2; CRON_TAB=""; return 1
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -F "# $TASK_NAME" || true; }

arm_edit() {
    if [ -n "$(cron_entry)" ] && [ "$force" -eq 0 ]; then
        echo "ERR snyk-scan-cadence: already armed: $TASK_NAME (use --force to replace)" >&2
        return 3
    fi
    { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; } | sed '/^$/d'; printf '%s\n' "$entry"; }
}
disarm_edit() { { printf '%s\n' "$CRON_TAB" | grep -vF "# $TASK_NAME" || true; }; }

cmd_arm() {
    local day=1 time="06:30" force=0 dry=0 nightly=0 ticket="" hand_on="" when="weekly day" root runner bash_bin entry
    while [ $# -gt 0 ]; do
        case "$1" in
            --day|--time)
                [ $# -ge 2 ] || { echo "ERR snyk-scan-cadence: $1 needs a value" >&2; return 1; }
                case "$1" in --day) day="$2" ;; --time) time="$2" ;; esac
                shift 2 ;;
            --nightly) nightly=1; shift ;;
            --ticket) ticket="${2:-}"; shift 2 ;;
            --hand-on)
                [ -x "${2:-}" ] || { echo "ERR snyk-scan-cadence: --hand-on needs a program" >&2; return 1; }
                hand_on="$2"; shift 2 ;;
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            *) echo "ERR snyk-scan-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [ "$nightly" -eq 0 ] || [[ "$ticket" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || { echo "ERR snyk-scan-cadence: --nightly needs --ticket <key>, for the changes to the list of judged findings" >&2; return 1; }
    [[ "$day" =~ ^[0-6]$ ]] || { echo "ERR snyk-scan-cadence: --day must be 0-6, got: $day" >&2; return 1; }
    [[ "$time" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { echo "ERR snyk-scan-cadence: --time must be HH:MM, got: $time" >&2; return 1; }
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR snyk-scan-cadence: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    root="$(resolve_primary)" || { echo "ERR snyk-scan-cadence: cannot resolve the primary checkout" >&2; return 2; }
    bash_bin="$(command -v bash)"
    if [ -z "${HANDOVER_DIR:-}" ]; then load_dotenv --root "$root" HANDOVER_DIR >/dev/null 2>&1 || true; fi
    cron_read || return 4
    if [ -n "$(cron_entry)" ] && [ "$force" -eq 0 ]; then
        echo "ERR snyk-scan-cadence: already armed: $TASK_NAME (use --force to replace)" >&2
        return 3
    fi
    runner="$RUNNER_DIR/snyk-scan-cadence.sh"
    entry="${time#*:} ${time%:*} * * $day \"${runner//%/\\%}\" # $TASK_NAME"
    if [ "$nightly" -eq 1 ]; then entry="${entry/"* * $day "/"* * * "}"; when="nightly, packages on day"; fi
    if [ "$dry" -eq 1 ]; then
        echo "DRY snyk-scan-cadence: would write $runner and install: $entry"
        return 0
    fi
    mkdir -p "$RUNNER_DIR" || return 4
    # shellcheck disable=SC2016  # the runner's own $log must stay literal
    {
        printf '#!/usr/bin/env bash\n# snyk-scan-cadence runner — generated by snyk-scan-cadence.sh arm\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        printf 'cd %q || exit 2\n' "$root"
        if [ -n "${HANDOVER_DIR:-}" ]; then
            printf 'HANDOVER_DIR=%q\nexport HANDOVER_DIR\n' "$HANDOVER_DIR"
        fi
        printf 'log=%q\n' "$RUNNER_DIR/snyk-scan-cadence.log"
        printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
        printf '%q %q run --repo %q' "$bash_bin" "$root/scripts/security/snyk-scan-cadence.sh" "$root"
        [ "$nightly" -eq 0 ] || printf ' --nightly %q --ticket %q' "$day" "$ticket"
        [ -z "$hand_on" ] || printf ' --hand-on %q' "$hand_on"
        printf ' >> "$log" 2>&1\n'
    } > "$runner" || { echo "ERR snyk-scan-cadence: cannot write the runner $runner" >&2; return 4; }
    chmod +x "$runner" || { echo "ERR snyk-scan-cadence: cannot chmod the runner $runner" >&2; return 4; }
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || return $?
    echo "snyk-scan-cadence ARMED: $when $day $time — $runner (status: bash scripts/security/snyk-scan-cadence.sh status)"
}

cmd_status() {
    local entries entry last
    cron_read || return 1
    entries="$(printf '%s\n' "$CRON_TAB" | cadence_live_entries "# $TASK_NAME")"
    entry=${entries%%$'\n'*}
    if [ -n "$entry" ]; then echo "ARMED      $TASK_NAME ($(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}'))"
    else echo "not armed  $TASK_NAME"; fi
    last="$(ls -1t "$STATE_DIR/last-run.log" 2>/dev/null)"
    [ -z "$last" ] || echo "  last run   $(date -r "$last" '+%Y-%m-%d %H:%M' 2>/dev/null)"
    return 0
}

cmd_disarm() {
    local dry=0
    [ "${1:-}" = "--dry-run" ] && dry=1
    cron_read || return 4
    if [ -z "$(cron_entry)" ]; then echo "snyk-scan-cadence: nothing armed — disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY snyk-scan-cadence: would remove the $TASK_NAME crontab entry"; return 0; fi
    crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || return $?
    rm -f "$RUNNER_DIR/snyk-scan-cadence.sh"
    echo "snyk-scan-cadence: disarmed"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    list) cmd_list ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: snyk-scan-cadence.sh <run|arm|list|status|disarm>" >&2; exit 64 ;;
esac
