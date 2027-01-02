#!/usr/bin/env bash
# station-checks.sh — red main, stuck pull requests, forgotten machines and failed timer jobs, reported to the live chief, a stuck pull request first to the thread that made it; reads only, Linux only.
# usage: station-checks.sh run [--repo DIR]
# shellcheck disable=SC2016,SC2329
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
# shellcheck source=../lib/flock.sh
. "$ROOT/scripts/lib/flock.sh" || exit 1
STATE_DIR="${STATION_CHECK_STATE_DIR:-${HOME:?}/.himmel/state/station-checks}"
GH="${STATION_CHECK_GH:-$ROOT/scripts/lib/gh-read.sh}"
POSTMORTEM="${STATION_CHECK_POSTMORTEM:-$ROOT/scripts/handover/chief-kit/red-main-postmortem.sh}"
STALL="${STATION_CHECK_STALL:-$ROOT/scripts/handover/chief-kit/pr-stall.sh}"
VMLEASE="${STATION_CHECK_VMLEASE:-$ROOT/scripts/vm/vm-lease.sh}"
SEND="${STATION_CHECK_SEND:-$ROOT/scripts/t3/t3-send.sh}"
CHIEFS="${STATION_CHECK_CHIEFS:-${HOME:?}/.himmel/state/cp/chief-target.json}"
T3_DB="${STATION_CHECK_T3_DB:-${T3CODE_HOME:-${HOME:?}/.t3}/userdata/statev2.sqlite}"
UNREADABLE_AFTER=3
STUCK_FOR=3600
MAX_SENDS=5
GCP_MIN=45
TAB="$(printf '\t')"

limit() { printf '%s' "${STATION_CHECK_LIMIT:-$1}"; }
clean() { printf '%s' "$1" | tr '\t\r\n' '   '; }
key_part() { printf '%s' "$1" | tr -c 'A-Za-z0-9._#=,-' '_'; }
safe() { [ "${#1}" -le 120 ] && [[ "$1" =~ ^[ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/-]+$ ]]; }
shown() { if safe "$1"; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
tag_of() { printf '%s' "$1" | cksum | cut -d' ' -f1; }
whole() { [ ! -s "$1" ] || [ -z "$(tail -c 1 "$1")" ]; } # read-sink-ok: called only with the script's own fixed names in its state directory

finding() {
    local id sig count=0 sent=0 first sticky="${5:-0}" row
    id="$(key_part "$1")"; sig="$(key_part "$2")"; first="$(date +%s)"
    row="$(awk -F'\t' -v id="$id" -v sig="$sig" '$1 == id && $2 == sig' "$OLD")" || { BAD=1; return 1; }
    if [ -n "$row" ]; then
        IFS="$TAB" read -r _ _ count sent first _ _ _ <<<"$row" || { BAD=1; return 1; }
    elif [ -n "$(awk -F'\t' -v id="$id" '$1 == id && $4 > 0' "$OLD")" ]; then
        sent=3
    fi
    count=$((count + 1))
    case "$sent" in 2) sent=1 ;; 5) sent=4 ;; esac
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$sig" "$count" "$sent" "$first" "$sticky" "$3" "$(clean "$4")" >>"$NEW" || { BAD=1; return 1; }
}

unsaved() {
    echo "station-checks: the $1 state could not be written; the old list is kept" >&2
    rm -f "$NEW" "$WORK"
    RC=1
}

origin_slug() {
    local url slug
    url="$(git -C "$REPO" remote get-url origin 2>/dev/null)" || url=""
    url="${url%/}"
    slug="$(printf '%s' "$url" | sed -nE 's#^(https://([^@/]*@)?github\.com(:[0-9]+)?/|ssh://git@github\.com(:[0-9]+)?/|git@github\.com:)([^/]+/[^/]+)$#\5#p')"
    printf '%s' "${slug%.git}"
}

chief_thread() {
    local slug
    slug="$(origin_slug)"
    [ -n "$slug" ] || return 1
    jq -re --arg n "$slug" '[.chiefs[] | select(.mode == "t3" and .state == "active" and .primary == true and (.nwo | ascii_downcase) == ($n | ascii_downcase)) | .threadId] | first // empty' "$CHIEFS" 2>/dev/null
}

builder_thread() {
    local slug
    slug="$(origin_slug)"
    [[ "$slug" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$1" =~ ^[0-9]+$ ]] || return 1
    sqlite3 -readonly -cmd '.timeout 5000' "$T3_DB" "SELECT t.thread_id FROM orchestration_v2_projection_threads t, json_each(t.payload_json, '\$.pullRequests') l
        WHERE t.deleted_at IS NULL AND t.archived_at IS NULL AND t.thread_id <> '$(chief_thread | tr -d "'")'
          AND json_extract(l.value, '\$.number') = $1 AND lower(json_extract(l.value, '\$.repository')) = lower('$slug')
          AND COALESCE(json_extract(t.payload_json, '\$.settledOverride'), CASE WHEN json_extract(t.payload_json, '\$.settledAt') IS NULL THEN 'open' ELSE 'settled' END) <> 'settled'
        ORDER BY json_extract(l.value, '\$.source') = 'created' DESC, json_extract(l.value, '\$.linkedAt') LIMIT 1" 2>/dev/null </dev/null | grep .
}

not_delivered() {
    printf '%s\n' "$1" >"$STATE_DIR/send.why"
    echo "station-checks: not delivered ($1); kept for the next run: $2"
    return 1
}

deliver() {
    local text="$1" key="$2" thread="${3:-}" rc=0
    if [ -z "${STATION_CHECK_SEND:-}" ] && ! bash "$ROOT/scripts/lib/test-run-guard" check --quiet --real station-checks-send >/dev/null 2>&1; then
        not_delivered "the test guard refused a real send" "$text"; return
    fi
    [ -n "$thread" ] || thread="$(chief_thread)" || { not_delivered "no running chief is registered" "$text"; return; }
    printf 'Station check: %s\n' "$text" | timeout -k 5 "$(limit 60)" bash "$SEND" --idempotency-key "$key" --refuse-settled "$thread" - >/dev/null 2>&1 9>&- || rc=$?
    [ "$rc" = 0 ] || not_delivered "t3-send exit $rc" "$text"
}

send_each() {
    local id sig count sent first sticky need text over sends=0
    while IFS="$TAB" read -r id sig count sent first sticky need text; do
        if [ "$sent" = 2 ] && [ "$sends" -lt "$MAX_SENDS" ]; then
            sends=$((sends + 1))
            over="${text%%. *}"
            ! deliver "This is over, the check no longer finds it: ${over%.}." "station-check:$name:$id:$sig:$first:over" || continue
        elif { [ "$sent" = 0 ] || [ "$sent" = 3 ]; } &&[ "$count" -ge "$need" ] && [ "$sends" -lt "$MAX_SENDS" ]; then
            sends=$((sends + 1))
            ! deliver "$text" "station-check:$name:$id:$sig:$first" || sent=1
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$sig" "$count" "$sent" "$first" "$sticky" "$need" "$text" >>"$WORK" || return 1
    done <"$NEW" # read-sink-ok: the script's own new-state file, a fixed name in its state directory
}

send_stalls() {
    local id sig count sent first sticky need text over thread why told all="" keys="" sends=0 now
    now="$(date +%s)"
    : >"$WORK.chief" || return 1
    while IFS="$TAB" read -r id sig count sent first sticky need text; do
        why=""
        over="${text%%. *}"
        case "$sent" in
            2) continue ;;
            5) why="This is over, the check no longer finds it: ${over%.}." ;;
            0 | 3)
                if [ "$id" = unreadable ]; then why="$text"
                elif ! thread="$(builder_thread "${id#pr-}")"; then why="$text No open thread has it."
                elif [ "$sends" -lt "$MAX_SENDS" ]; then
                    sends=$((sends + 1))
                    ! deliver "$text" "station-check:$name:$id:$sig:$first" "$thread" || sent=1
                fi ;;
        esac
        if [ -z "$why" ] && [ "$sent" != 4 ] && [ $((now - first)) -ge "$STUCK_FOR" ]; then why="$text Still stuck on the same version after 60 minutes."; fi
        [ -z "$why" ] || { all="$all"$'\n'"- $why"; keys="$keys $id:$sig:$first:$sent"; }
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$sig" "$count" "$sent" "$first" "$sticky" "$need" "$text" >>"$WORK" || return 1
        [ -z "$why" ] || printf '%s\n' "$id" >>"$WORK.chief" || return 1
    done <"$NEW" # read-sink-ok: the script's own new-state file, a fixed name in its state directory
    told=0
    [ -z "$all" ] || ! deliver "Stuck pull requests:$all" "station-check:$name:chief:$(tag_of "$keys")" || told=1
    awk -F'\t' -v OFS='\t' -v told="$told" 'FILENAME == ARGV[1] { chief[$1] = 1; next } told && ($1 in chief) { if ($4 == 5) next; $4 = 4 } !told && ($1 in chief) && $4 == 1 { $4 = 6 } { print }' "$WORK.chief" "$WORK" >"$NEW" && mv -f "$NEW" "$WORK" && rm -f "$WORK.chief"
}

run_check() {
    local name="$1" what="$2" reader="$3" send="${4:-send_each}" fails=0
    OLD="$STATE_DIR/$name.tsv"; NEW="$STATE_DIR/$name.tsv.new"; WORK="$STATE_DIR/$name.out"
    BAD=0; TRIED=""
    if ! { [ -f "$OLD" ] || : >"$OLD"; } || ! : >"$NEW"; then unsaved "$what"; return 1; fi
    [ ! -f "$STATE_DIR/$name.fails" ] || read -r fails <"$STATE_DIR/$name.fails" || fails=0
    case "$fails" in '' | *[!0-9]*) fails=0 ;; esac
    if "$reader" 9>&-; then
        fails=0
        [ "$BAD" = 0 ] || { unsaved "$what"; return 1; }
        awk -F'\t' -v name="$name" 'FILENAME == ARGV[1] { have[$1] = 1; next } $4 == 0 && $3 >= $7 && $6 != 1 && !($1 in have) { print "station-checks: found, NOT sent, cause gone " name " " $1 " " $8 }' "$NEW" "$OLD" || { unsaved "$what"; return 1; }
        awk -F'\t' -v OFS='\t' 'FILENAME == ARGV[1] { seen[$1] = 1; next } $1 in seen { next } $6 == 1 && $4 == 0 { print; next } $6 != 1 && $4 > 0 { $4 = $4 == 4 || $4 == 5 ? 5 : 2; print }' "$NEW" "$OLD" >"$WORK" || { unsaved "$what"; return 1; }
    else
        fails=$((fails + 1))
        TRIED=""
        echo "station-checks: the $what could not be read ($fails in a row)"
        awk -F'\t' 'FILENAME == ARGV[1] { seen[$1] = 1; next } !($1 in seen) && $1 != "unreadable"' "$NEW" "$OLD" >"$WORK" || { unsaved "$what"; return 1; }
        if [ "$fails" -ge "$UNREADABLE_AFTER" ]; then
            finding unreadable unreadable 1 "The $what could not be read $fails times in a row, so nobody knows whether anything is wrong there. Run bash scripts/state/station-checks.sh run and read its output."
        fi
        [ "$BAD" = 0 ] || { unsaved "$what"; return 1; }
    fi
    cat "$WORK" >>"$NEW" || { unsaved "$what"; return 1; } # read-sink-ok: the script's own scratch file, a fixed name in its state directory
    atomic_write "$OLD" <"$NEW" || { unsaved "$what"; return 1; } # read-sink-ok: the script's own new-state file, a fixed name in its state directory
    printf '%s\n' "$fails" | atomic_write "$STATE_DIR/$name.fails" || RC=1
    if [ -n "$TRIED" ]; then
        { mv -f "$STATE_DIR/red-main-postmortem.seen.new" "$STATE_DIR/red-main-postmortem.seen" &&
            printf '%s\n' "$TRIED" | atomic_write "$STATE_DIR/why.tried"; } || RC=1
    fi
    : >"$WORK" || { unsaved "$what"; return 1; }
    "$send" || { unsaved "$what"; return 1; }
    atomic_write "$OLD" <"$WORK" || RC=1 # read-sink-ok: the script's own scratch file, a fixed name in its state directory
    rm -f "$NEW" "$WORK"
}

read_red_main() {
    local out="$STATE_DIR/red.read" id sha conc text="" state="red"
    (cd "$REPO" && GH_READ_NO_MAIN_FALLBACK=1 timeout -k 5 "$(limit 60)" "$GH" run list --branch main --workflow ci.yml --status completed --limit 30 \
        --json databaseId,headSha,conclusion,event \
        --jq '.[] | select(.event != "pull_request") | [(.databaseId | select((. // "") != "") // "?"), (.headSha | select((. // "") != "") // "?"), (.conclusion | select((. // "") != "") // "?")] | @tsv') >"$out" </dev/null || return 1
    whole "$out" || return 1
    while IFS="$TAB" read -r id sha conc _; do
        case "$conc" in
            success) break ;;
            failure | timed_out | startup_failure)
                [ -z "$RED_RUN" ] || { state="still red"; break; }
                case "$id" in '' | *[!0-9]*) return 1 ;; esac
                [[ "$sha" =~ ^[0-9a-f]+$ ]] || sha=unknown
                RED_RUN="$id"
                text="CI run $id failed at commit ${sha:0:9}. Read it with gh run view $id, then have the breaking change fixed or reverted." ;;
        esac
    done <"$out" # read-sink-ok: the gh output this function wrote to a fixed name in its state directory
    [ -z "$RED_RUN" ] || finding main red 1 "Main is $state: $text"
    return 0
}

read_red_why() {
    local out="$STATE_DIR/why.read" line tried=""
    [ -n "$RED_RUN" ] || return 0
    [ ! -f "$STATE_DIR/why.tried" ] || read -r tried <"$STATE_DIR/why.tried" || tried=""
    [ "$tried" != "$RED_RUN" ] || return 0
    local seen="$STATE_DIR/red-main-postmortem.seen"
    if [ -f "$seen" ]; then cp "$seen" "$seen.new"; else : >"$seen.new"; fi || return 1
    RED_MAIN_STATE="$seen.new" RED_MAIN_MAX_RUNS=1 RED_MAIN_MAX_COMMITS=3 \
        nice -n 19 timeout -k 10 "$(limit 300)" bash "$POSTMORTEM" --repo "$REPO" >"$out" </dev/null &&
        [ -s "$out" ] ||
        finding "why-none-$RED_RUN" why 1 "Why main went red could not be worked out for CI run $RED_RUN. Run bash scripts/handover/chief-kit/red-main-postmortem.sh and read its output." 1
    whole "$out" || return 1
    while IFS= read -r line; do
        case "$line" in "red-main run "*) ;; *) continue ;; esac
        why_line "$line"
    done <"$out"
    TRIED="$RED_RUN"
    return 0
}

why_line() {
    local line="$1" run name pr ans reason
    local listed='^red-main run ([0-9]{1,20}) #([0-9]{1,9}|[?]) (.*) suite in its impacted list: (yes|no)$'
    local plain='^red-main run ([0-9]{1,20}) unknown: (.*)$'
    local unread='^red-main run ([0-9]{1,20}) (.*) unknown: impacted-suites could not read the range$'
    if [[ "$line" =~ $listed ]]; then
        run="${BASH_REMATCH[1]}" pr="${BASH_REMATCH[2]}" ans="${BASH_REMATCH[4]}" name="${BASH_REMATCH[3]}"
        finding "why-$run-$pr-$(tag_of "$name")" why 1 "Why main went red: red-main run $run #$pr $(shown "$name" "a suite with an unusual name") suite in its impacted list: $ans. Check whether that pull request's CI should have run the suite." 1
    elif [[ "$line" =~ $plain ]]; then
        run="${BASH_REMATCH[1]}"
        case "${BASH_REMATCH[2]}" in
            "no failing-suite list"*) reason="there is no list of failing suites" ;;
            "no earlier completed main run"*) reason="there is no earlier completed main run" ;;
            *"is not in this checkout") reason="the merge range is not in this checkout" ;;
            *"holds no commits") reason="the merge range holds no commits" ;;
            "range holds more than"*) reason="the merge range holds too many commits" ;;
            "impacted-suites could not read the range") reason="impacted-suites could not read the range" ;;
            *) reason="for a reason this check does not know" ;;
        esac
        finding "why-$run-unknown" why 1 "Why main went red is unknown for CI run $run: $reason." 1
    elif [[ "$line" =~ $unread ]]; then
        run="${BASH_REMATCH[1]}" name="${BASH_REMATCH[2]}"
        finding "why-$run-$(tag_of "$name")" why 1 "Why main went red is unknown for CI run $run, $(shown "$name" "a suite with an unusual name"): impacted-suites could not read the range." 1
    elif [[ "$line" != "red-main run unknown: "* ]]; then
        finding "why-odd-$RED_RUN" why 1 "Why main went red: the postmortem printed a line this check does not know, for CI run $RED_RUN. Run bash scripts/handover/chief-kit/red-main-postmortem.sh and read its output." 1
    fi
}

read_stall() {
    local out="$STATE_DIR/stall.read" slug tag num classes label detail head what row
    slug="$(origin_slug)"
    timeout -k 5 "$(limit 180)" bash "$STALL" ${slug:+--repo "$slug"} >"$out" </dev/null || return 1
    grep -q '^STALL-SUMMARY ' "$out" || return 1
    while read -r tag num classes label detail; do
        [ "$tag" = STALL ] || continue
        case "$num" in '' | *[!0-9]*) return 1 ;; esac
        case "$detail" in *" also="*) classes="$classes,${detail##* also=}" ;; esac
        case "$classes" in unknown | unknown,*)
            row="$(awk -F'\t' -v id="pr-$num" '$1 == id' "$OLD")" || { BAD=1; continue; }
            if [ -n "$row" ]; then printf '%s\n' "$row" >>"$NEW" || BAD=1; continue; fi ;;
        esac
        classes=",$classes,"; classes="${classes/,unknown,/,}"; classes="${classes#,}"; classes="${classes%,}"
        [ -n "$classes" ] || continue
        [[ "$classes" =~ ^(conflict|failing|no-ci|ci-slow|idle)(,(conflict|failing|no-ci|ci-slow|idle))*$ ]] || classes=other
        head=""; case "$detail" in *head=*) head="${detail#*head=}"; head="${head%% *}" ;; esac
        [[ "$head" =~ ^[0-9a-f]{1,40}$ ]] || head=""
        case "${classes%%,*}" in
            conflict) what="it conflicts with main. Have its worker merge main into the branch" ;;
            failing) what="a check failed on its last push. Read the failed job log, then fix it or re-run the job" ;;
            no-ci) what="CI never started on its last push. Push again or re-run the workflow" ;;
            ci-slow) what="its checks have been running for a long time. Look at the CI queue" ;;
            idle) what="nothing has happened on it for hours. Ask who owns it, then push it on or close it" ;;
            *) what="in a way this check does not know. Look at the pull request" ;;
        esac
        [ "$label" = - ] && label="" || label=" Worker: $(shown "$label" "with an unusual name")."
        finding "pr-$num" "${head:-${classes%%,*}}" 1 "Pull request $num is stuck: $what.$label"
    done <"$out" # read-sink-ok: the pr-stall output this function wrote to a fixed name in its state directory
    return 0
}

read_vbox() {
    local cache="$HOME/.himmel/vm/leases/.tick.last" t0 at="" list="" seen=0 line entry name kind age id stop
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
    IFS=, read -r -a entries <<<"$list" || return 1
    for entry in ${entries[@]+"${entries[@]}"}; do
        IFS=: read -r name kind age <<<"$entry" || return 1
        [ -n "$name" ] || continue
        id="$name"; stop="save its state with VBoxManage controlvm $name savestate"
        safe "$name" || { id="unusual-$(tag_of "$name")"; name="with an unusual name"; stop="look at it in VBoxManage list runningvms"; }
        safe "$kind" || kind=unusual
        age="${age%m}"; case "$age" in '' | *[!0-9]*) age="an unknown number of" ;; esac
        if [ "$kind" = unknown ]; then
            finding "$id" unknown "$UNREADABLE_AFTER" "Nobody can tell whether VirtualBox machine $name has an owner. Run bash scripts/vm/vm-lease.sh status and look at it."
        else
            finding "$id" "$kind" 1 "VirtualBox machine $name is running with no owner ($kind, $age minutes). If nobody uses it, $stop."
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

shown_labels() {
    local label LC_ALL=C
    local -a parts
    [ "$1" != "no labels" ] || { printf '%s' "$1"; return 0; }
    if [ "${#1}" -gt 200 ] || ! IFS=, read -r -a parts <<<"$1"; then printf 'unusual labels'; return 0; fi
    for label in ${parts[@]+"${parts[@]}"}; do
        [[ "$label" =~ ^[A-Za-z0-9._/-]+=[A-Za-z0-9._/-]*$ ]] || { printf 'unusual labels'; return 0; }
    done
    printf '%s' "$1"
}

read_machines() {
    local out="$STATE_DIR/gcp.read" rows="$STATE_DIR/gcp.rows" gcloud="${GCLOUD:-}" project="$1" name zone start labels epoch mins age since id stop
    shift
    [ -n "$gcloud" ] || gcloud="$(command -v gcloud)" || gcloud="$HOME/google-cloud-sdk/bin/gcloud"
    timeout -k 5 "$(limit 60)" "$gcloud" compute instances list --project="$project" --filter=status=RUNNING --format=json "$@" >"$out" </dev/null || return 1
    jq -r '.[] | [(.name | select((. // "") != "") // "?"), ((.zone // "") | split("/") | last | select((. // "") != "") // "?"), ([.lastStartTimestamp, .creationTimestamp] | map(select(type == "string" and length > 0)) | first // "?"), ((.labels // {}) | to_entries | map("\(.key)=\(.value)") | join(",") | select((. // "") != "") // "no labels")] | @tsv' "$out" >"$rows" || return 1
    whole "$rows" || return 1
    while IFS="$TAB" read -r name zone start labels; do
        [ -n "$name" ] || continue
        since=unknown
        if epoch="$(date -d "$start" +%s 2>/dev/null)"; then  # gnu-ok: Linux only, like the other checks
            since="$epoch"
            mins=$((($(date +%s) - epoch) / 60))
            [ "$mins" -ge "$GCP_MIN" ] || continue
            age="has been running for $mins minutes"
        else
            age="is running, since when cannot be read"
        fi
        labels="$(shown_labels "$labels")"
        zone="$(shown "$zone" "an unusual zone")"
        id="$name"; stop="If no job needs it: gcloud compute instances stop $name --zone=$zone --project=$project${1:+ $*}."
        if ! safe "$name" || ! safe "$zone"; then
            safe "$name" || { id="unusual-$(tag_of "$name")"; name="with an unusual name"; }
            stop="Look at it in the Google console, project $project."
        fi
        finding "$id" "$zone@$since" 1 "Google machine $name ($zone) $age ($labels); this check cannot see whether it is in use. $stop"
    done <"$rows"
    return 0
}

read_failed_jobs() {
    local out="$STATE_DIR/jobs.read" run="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" unit active id look row
    [ -n "${STATION_CHECK_SYSTEMCTL:-}" ] || [ -S "$run/systemd/private" ] || return 0
    XDG_RUNTIME_DIR="$run" timeout -k 5 "$(limit 20)" "${STATION_CHECK_SYSTEMCTL:-systemctl}" --user list-units --type=service --state=failed,activating --plain --no-legend --no-pager >"$out" </dev/null || return 1
    whole "$out" || return 1
    while read -r unit _ active _; do
        case "$unit" in *.service) ;; *) continue ;; esac
        id="$unit"; look="Read why with journalctl --user -u $unit -n 50."
        safe "$unit" || { id="unusual-$(tag_of "$unit")"; unit="with an unusual name"; look="Look at it in systemctl --user --failed."; }
        if [ "$active" = failed ]; then
            finding "$id" failed 1 "Job $unit of this computer failed on its last run. $look"
        else
            row="$(awk -F'\t' -v id="$(key_part "$id")" '$1 == id' "$OLD")" || { BAD=1; continue; }
            [ -z "$row" ] || printf '%s\n' "$row" >>"$NEW" || BAD=1
        fi
    done <"$out"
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
himmel_flock -n -E 75 9 || {
    [ $? -eq 75 ] || { echo "station-checks: cannot take the lock" >&2; exit 1; }
    echo "station-checks: another run is in progress"; exit 0
}
RC=0
RED_RUN=""
rm -f "$STATE_DIR/send.why" || RC=1
if [ -f "$STATE_DIR/red-main.tsv" ] && grep -q '^run-[0-9]' "$STATE_DIR/red-main.tsv"; then
    { awk -F'\t' -v OFS='\t' '$1 ~ /^run-[0-9]+$/ && $2 == "red" { $1 = "main" } { print }' "$STATE_DIR/red-main.tsv" >"$STATE_DIR/red-main.tsv.id" &&
        mv -f "$STATE_DIR/red-main.tsv.id" "$STATE_DIR/red-main.tsv"; } || { rm -f "$STATE_DIR/red-main.tsv.id"; RC=1; }
fi
run_check red-main "red main check" read_red_main
run_check stalled-prs "stuck pull request check" read_stall send_stalls
run_check vbox "VirtualBox machine check" read_vbox
run_check gcp "Google machine check" read_gcp
run_check gcp-runners "Google CI runner check" read_gcp_runners
run_check failed-jobs "timer job check" read_failed_jobs
run_check red-why "red main postmortem" read_red_why

owed="$(awk -F'\t' '$4 == 2 || $4 == 5 || $4 == 6 || (($4 == 0 || $4 == 3) && $3 >= $7) { n++ } END { print n + 0 }' "$STATE_DIR"/*.tsv)" || { owed=unknown; RC=1; }
why=""
[ ! -s "$STATE_DIR/send.why" ] || why="$(cat "$STATE_DIR/send.why")"
if [ "$owed" != 0 ]; then
    [ -n "$why" ] || why="more than $MAX_SENDS from one check, the rest go on the next run"
    [ "$owed" != unknown ] || why="a state list could not be read"
    printf '%s station finding(s) not delivered to the chief (%s), seen %s\n' "$owed" "$why" "$(date '+%F %H:%M')" | atomic_write "$STATE_DIR/undelivered" || RC=1
else
    rm -f "$STATE_DIR/undelivered" "$STATE_DIR/send.why" || RC=1
fi
exit "$RC"
