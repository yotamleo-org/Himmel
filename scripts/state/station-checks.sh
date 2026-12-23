#!/usr/bin/env bash
# station-checks.sh — red main, stuck pull requests and forgotten machines, reported to the live chief; reads only, Linux only.
# usage: station-checks.sh run [--repo DIR]
# shellcheck disable=SC2016,SC2329
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
STATE_DIR="${STATION_CHECK_STATE_DIR:-${HOME:?}/.himmel/state/station-checks}"
GH="${STATION_CHECK_GH:-$ROOT/scripts/lib/gh-read.sh}"
POSTMORTEM="${STATION_CHECK_POSTMORTEM:-$ROOT/scripts/handover/chief-kit/red-main-postmortem.sh}"
STALL="${STATION_CHECK_STALL:-$ROOT/scripts/handover/chief-kit/pr-stall.sh}"
VMLEASE="${STATION_CHECK_VMLEASE:-$ROOT/scripts/vm/vm-lease.sh}"
ALERT_LIB="${STATION_CHECK_ALERT_LIB:-$ROOT/scripts/lib/merge-block-alert.sh}"
UNREADABLE_AFTER=3
MAX_SENDS=5
GCP_MIN=45
TAB="$(printf '\t')"

limit() { printf '%s' "${STATION_CHECK_LIMIT:-$1}"; }
clean() { printf '%s' "$1" | tr '\t\r\n' '   '; }
key_part() { printf '%s' "$1" | tr -c 'A-Za-z0-9._#=,-' '_'; }

finding() {
    local id sig count=0 sent=0 first sticky="${5:-0}" row
    id="$(key_part "$1")"; sig="$(key_part "$2")"; first="$(date +%s)"
    row="$(awk -F'\t' -v id="$id" -v sig="$sig" '$1 == id && $2 == sig' "$OLD")"
    [ -z "$row" ] || IFS="$TAB" read -r _ _ count sent first _ _ _ <<<"$row"
    count=$((count + 1))
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$sig" "$count" "$sent" "$first" "$sticky" "$3" "$(clean "$4")" >>"$NEW"
}

deliver() {
    local text="$1" key="$2" out
    out="$(timeout -k 5 "$(limit 30)" bash -c '. "$1" >/dev/null 2>&1; declare -F chief_first_alert >/dev/null || exit 127; chief_first_alert "$2" station-check "$3"' _ "$ALERT_LIB" "$key" "$text" </dev/null 9>&-)"
    case "$?:$out" in
        0:chief | 0:operator | 0:repeat) return 0 ;;
        127:*) echo "station-checks: chief_first_alert is not available; kept for the next run: $text" ;;
        *) echo "station-checks: not delivered (${out:-no answer}); kept for the next run: $text" ;;
    esac
    return 1
}

run_check() {
    local name="$1" what="$2" reader="$3" fails=0 sends=0 id sig count sent first sticky need text
    OLD="$STATE_DIR/$name.tsv"; NEW="$STATE_DIR/$name.tsv.new"; WORK="$STATE_DIR/$name.out"
    if ! { [ -f "$OLD" ] || : >"$OLD"; } || ! : >"$NEW"; then RC=1; return 1; fi
    [ ! -f "$STATE_DIR/$name.fails" ] || read -r fails <"$STATE_DIR/$name.fails" || fails=0
    case "$fails" in '' | *[!0-9]*) fails=0 ;; esac
    if "$reader" 9>&-; then
        fails=0
        awk -F'\t' -v name="$name" 'FILENAME == ARGV[1] { now[$1 FS $2] = 1; have[$1] = 1; next } $4 == 0 && $3 >= $7 && !(($1 FS $2) in now) && !($6 == 1 && !($1 in have)) { print "station-checks: found, NOT sent, cause gone " name " " $1 " " $8 }' "$NEW" "$OLD"
        awk -F'\t' 'FILENAME == ARGV[1] { seen[$1] = 1; next } $6 == 1 && $4 == 0 && !($1 in seen)' "$NEW" "$OLD" >"$WORK"
    else
        fails=$((fails + 1))
        echo "station-checks: the $what could not be read ($fails in a row)"
        awk -F'\t' 'FILENAME == ARGV[1] { seen[$1] = 1; next } !($1 in seen) && $1 != "unreadable"' "$NEW" "$OLD" >"$WORK"
        if [ "$fails" -ge "$UNREADABLE_AFTER" ]; then
            finding unreadable unreadable 1 "The $what could not be read $fails times in a row, so nobody knows whether anything is wrong there. Run bash scripts/state/station-checks.sh run and read its output."
        fi
    fi
    cat "$WORK" >>"$NEW" # read-sink-ok: the script's own scratch file, a fixed name in its state directory
    printf '%s\n' "$fails" >"$STATE_DIR/$name.fails" || RC=1
    : >"$WORK"
    while IFS="$TAB" read -r id sig count sent first sticky need text; do
        if [ "$sent" = 0 ] && [ "$count" -ge "$need" ] && [ "$sends" -lt "$MAX_SENDS" ]; then
            sends=$((sends + 1))
            ! deliver "$text" "station-check:$name:$id:$sig:$first" || sent=1
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$sig" "$count" "$sent" "$first" "$sticky" "$need" "$text" >>"$WORK"
    done <"$NEW" # read-sink-ok: the script's own new-state file, a fixed name in its state directory
    atomic_write "$OLD" <"$WORK" || RC=1 # read-sink-ok: the script's own scratch file, a fixed name in its state directory
    rm -f "$NEW" "$WORK"
}

read_red_main() {
    local out="$STATE_DIR/red.read" id sha conc text="" state="red"
    (cd "$REPO" && GH_READ_NO_MAIN_FALLBACK=1 timeout -k 5 "$(limit 60)" "$GH" run list --branch main --workflow ci.yml --status completed --limit 30 \
        --json databaseId,headSha,conclusion,event \
        --jq '.[] | select(.event != "pull_request") | [.databaseId, .headSha, .conclusion] | @tsv') >"$out" </dev/null || return 1
    while IFS="$TAB" read -r id sha conc _; do
        case "$conc" in
            success) break ;;
            failure | timed_out | startup_failure)
                [ -z "$RED_RUN" ] || { state="still red"; break; }
                RED_RUN="$id"
                text="CI run $id failed at commit ${sha:0:9}. Read it with gh run view $id, then have the breaking change fixed or reverted." ;;
        esac
    done <"$out" # read-sink-ok: the gh output this function wrote to a fixed name in its state directory
    [ -z "$RED_RUN" ] || finding "run-$RED_RUN" red 1 "Main is $state: $text"
    return 0
}

read_red_why() {
    local out="$STATE_DIR/why.read" line tried=""
    [ -n "$RED_RUN" ] || return 0
    [ ! -f "$STATE_DIR/why.tried" ] || read -r tried <"$STATE_DIR/why.tried" || tried=""
    [ "$tried" != "$RED_RUN" ] || return 0
    printf '%s\n' "$RED_RUN" >"$STATE_DIR/why.tried" || return 1
    RED_MAIN_STATE="$STATE_DIR/red-main-postmortem.seen" RED_MAIN_MAX_RUNS=1 RED_MAIN_MAX_COMMITS=3 \
        nice -n 19 timeout -k 10 "$(limit 300)" bash "$POSTMORTEM" --repo "$REPO" >"$out" </dev/null &&
        [ -s "$out" ] ||
        finding "why-none-$RED_RUN" why 1 "Why main went red could not be worked out for CI run $RED_RUN. Run bash scripts/handover/chief-kit/red-main-postmortem.sh and read its output." 1
    while IFS= read -r line; do
        case "$line" in "red-main run "*) ;; *) continue ;; esac
        finding "why-${line#red-main run }" why 1 "Why main went red: $line. Check whether that pull request's CI should have run the suite." 1
    done <"$out"
    return 0
}

read_stall() {
    local out="$STATE_DIR/stall.read" slug url tag num classes label detail head what
    url="$(git -C "$REPO" remote get-url origin 2>/dev/null)" || url=""
    slug="$(printf '%s' "$url" | sed -n 's#^.*github\.com[:/]\([^/]*/[^/]*\)$#\1#p')"
    slug="${slug%.git}"
    timeout -k 5 "$(limit 180)" bash "$STALL" ${slug:+--repo "$slug"} >"$out" </dev/null || return 1
    grep -q '^STALL-SUMMARY ' "$out" || return 1
    while read -r tag num classes label detail; do
        [ "$tag" = STALL ] || continue
        case "$detail" in *" also="*) classes="$classes,${detail##* also=}" ;; esac
        head=""; case "$detail" in *head=*) head="${detail#*head=}"; head="${head%% *}" ;; esac
        case "${classes%%,*}" in
            conflict) what="it conflicts with main. Have its worker merge main into the branch" ;;
            no-ci) what="CI never started on its last push. Push again or re-run the workflow" ;;
            ci-slow) what="its checks have been running for a long time. Look at the CI queue" ;;
            idle) what="nothing has happened on it for hours. Ask who owns it, then push it on or close it" ;;
            *) what="${classes%%,*}. Look at the pull request" ;;
        esac
        [ "$label" = - ] && label="" || label=" Worker: $label."
        finding "pr-$num" "$classes:$head" 1 "Pull request $num is stuck: $what.$label"
    done <"$out" # read-sink-ok: the pr-stall output this function wrote to a fixed name in its state directory
    return 0
}

read_vbox() {
    local cache="$HOME/.himmel/vm/leases/.tick.last" t0 at="" list="" seen=0 line entry name kind age
    local -a entries
    t0="$(date +%s)"
    timeout -k 5 "$(limit 90)" bash "$VMLEASE" tick </dev/null || return 1
    [ -r "$cache" ] || return 1
    {
        read -r at
        while IFS= read -r line; do
            case "$line" in vmorphan=*) list="${line#vmorphan=}"; seen=1 ;; esac
        done
    } <"$cache"
    case "$at" in '' | *[!0-9]*) return 1 ;; esac
    [ "$seen" = 1 ] && [ "$at" -ge "$t0" ] || return 1
    IFS=, read -r -a entries <<<"$list"
    for entry in ${entries[@]+"${entries[@]}"}; do
        IFS=: read -r name kind age <<<"$entry"
        [ -n "$name" ] || continue
        if [ "$kind" = unknown ]; then
            finding "$name" unknown "$UNREADABLE_AFTER" "Nobody can tell whether VirtualBox machine $name has an owner. Run bash scripts/vm/vm-lease.sh status and look at it."
        else
            finding "$name" "$kind" 1 "VirtualBox machine $name is running with no owner ($kind, ${age%m} minutes). If nobody uses it, save its state with VBoxManage controlvm $name savestate."
        fi
    done
    return 0
}

read_gcp() {
    [ -n "${GCP_WORKER_PROJECT:-}" ] || { echo "station-checks: GCP_WORKER_PROJECT is not set"; return 1; }
    read_machines "$GCP_WORKER_PROJECT"
}

read_gcp_runners() {
    read_machines "${GCP_RUNNERS_PROJECT:-himmel-ci}" --impersonate-service-account="${GCP_RUNNERS_SA:-himmel-ci-runner@himmel-ci.iam.gserviceaccount.com}"
}

read_machines() {
    local out="$STATE_DIR/gcp.read" rows="$STATE_DIR/gcp.rows" gcloud="${GCLOUD:-}" project="$1" name zone start labels epoch mins age
    shift
    [ -n "$gcloud" ] || gcloud="$(command -v gcloud)" || gcloud="$HOME/google-cloud-sdk/bin/gcloud"
    timeout -k 5 "$(limit 60)" "$gcloud" compute instances list --project="$project" --filter=status=RUNNING --format=json "$@" >"$out" </dev/null || return 1
    jq -r '.[] | [.name, ((.zone // "?") | split("/") | last), (.lastStartTimestamp // .creationTimestamp // "?"), ((.labels // {}) | to_entries | map("\(.key)=\(.value)") | join(",") | if . == "" then "no labels" else . end)] | @tsv' "$out" >"$rows" || return 1
    while IFS="$TAB" read -r name zone start labels; do
        [ -n "$name" ] || continue
        if epoch="$(date -d "$start" +%s 2>/dev/null)"; then  # gnu-ok: Linux only, like the other checks
            mins=$((($(date +%s) - epoch) / 60))
            [ "$mins" -ge "$GCP_MIN" ] || continue
            age="has been running for $mins minutes"
        else
            age="is running, since when cannot be read"
        fi
        finding "$name" "$zone@$start" 1 "Google machine $name ($zone) $age ($labels); this check cannot see whether it is in use. If no job needs it: gcloud compute instances stop $name --zone=$zone --project=$project${1:+ $*}."
    done <"$rows"
    return 0
}

usage() { echo "Usage: station-checks.sh run [--repo DIR]" >&2; exit 1; }
[ "${1:-}" = run ] || usage
shift
REPO="$ROOT"
if [ $# -gt 0 ]; then
    [ "$1" = --repo ] && [ $# -eq 2 ] || usage
    REPO="$2"
fi
mkdir -p "$STATE_DIR" || exit 1
exec 9>"$STATE_DIR/lock" || exit 1
# prim-ok: a non-blocking try-lock held for the whole run; with_lock blocks and wraps one command
flock -n -E 75 9 || {
    [ $? -eq 75 ] || { echo "station-checks: cannot take the lock" >&2; exit 1; }
    echo "station-checks: another run is in progress"; exit 0
}
RC=0
RED_RUN=""
run_check red-main "red main check" read_red_main
run_check stalled-prs "stuck pull request check" read_stall
run_check vbox "VirtualBox machine check" read_vbox
run_check gcp "Google machine check" read_gcp
run_check gcp-runners "Google CI runner check" read_gcp_runners
run_check red-why "red main postmortem" read_red_why
exit "$RC"
