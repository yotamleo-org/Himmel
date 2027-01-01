#!/usr/bin/env bash
# doctor-history-checks.sh — sourced by himmel-doctor.sh: C149, the scheduled session-history copy against Claude Code's retention, and C154, the retention itself in every Claude home.

. "$(dirname "${BASH_SOURCE[0]}")/claude-config-dir.sh"

_hist_state_dir() { printf '%s' "${HIMMEL_STATE_DIR:-${HOME:-}/.himmel/state}"; }
_hist_jobs_dir() { printf '%s' "${HIMMEL_JOBS_DIR:-$(_hist_state_dir)/jobs}"; }
_hist_conf() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }

_hist_retention_days() {
    local f
    f="$1/settings.json"
    [ -e "$f" ] || { printf 30; return; }
    _hist_file_days "$f"
}

_hist_file_days() {
    jq -r '.cleanupPeriodDays | if . == null then 30 elif type == "number" and . >= 1 and . == floor then . else "refused" end' "$1" 2>/dev/null || printf refused
}

_hist_num() { local v; v=$(_hist_conf "$1" "$2"); case "$v" in ''|*[!0-9]*) ;; *) printf '%s' "$v" ;; esac; }

_hist_day() { case "$1" in ''|*[!0-9]*) printf 'none' ;; *) jq -rn --argjson t "$1" '$t | strftime("%Y-%m-%d")' ;; esac; }

# The managed number, as "<days> <where>", when the managed source Claude Code uses has one; "helper <where>" when the first source with a policy key has a policyHelper program compute the policy, which the server cannot ask for. It uses one source: server, then MDM, then files, unless the first one with a policy key or managedSourcesBehavior sets that to "merge". The launchers' homes get no server settings: Claude Code does not use them with another ANTHROPIC_BASE_URL.
_hist_managed() {
    local server="$1/remote-settings.json" dir="${HIMMEL_DOCTOR_MANAGED_DIR:-}" mdm="${HIMMEL_DOCTOR_MDM_PLIST:-/Library/Managed Preferences/com.anthropic.claudecode.plist}" f
    case "$1" in "${HOME:-}/.claude-deepseek"|"${HOME:-}/.claude-openrouter") server="" ;; esac
    if [ -z "$dir" ]; then
        if [ "$(uname -s)" = Darwin ]; then dir="/Library/Application Support/ClaudeCode"; else dir=/etc/claude-code; fi
    fi
    {
        [ ! -f "$server" ] || jq -c --arg at "$server" '{at: $at, doc: .}' "$server"
        [ ! -f "$mdm" ] || plutil -convert json -o - "$mdm" | jq -c --arg at "$mdm" '{at: $at, doc: .}'
        for f in "$dir/managed-settings.json" "$dir/managed-settings.d"/*.json; do
            [ ! -f "$f" ] || jq -c . "$f"
        done | jq -cs --arg at "$dir/managed-settings.json or managed-settings.d" '{at: $at, doc: (reduce .[] as $d ({}; . * $d))}'
    } 2>/dev/null | jq -rs '
        map(select(.doc | type == "object") | .doc |= with_entries(select(.value != null)))
        | (map(select(.doc | del(.wslInheritsWindowsSettings) | length > 0)) | .[0].doc.managedSourcesBehavior == "merge") as $merge
        | map(select(.doc | del(.managedSourcesBehavior, .wslInheritsWindowsSettings) | length > 0))
        | (.[0] // empty | (.doc | has("policyHelper")) and (.at | endswith("/remote-settings.json") | not)) as $helper
        | if $merge and ($helper | not) then map(select(.doc | has("cleanupPeriodDays"))) else . end
        | .[0] // empty | select($helper or (.doc | has("cleanupPeriodDays")))
        | (if $helper then "helper" else .doc.cleanupPeriodDays | if type == "number" and . >= 1 and . == floor then tostring else "refused" end end) + " " + .at' 2>/dev/null
}

# The project settings file with the key that counts where the doctor runs: the local one before the shared one.
_hist_project_file() {
    local project f
    project="$(git rev-parse --show-toplevel 2>/dev/null)" || project="$PWD"
    for f in "$project/.claude/settings.local.json" "$project/.claude/settings.json"; do
        if [ "$f" != "$1/settings.json" ] && [ -f "$f" ] && jq -e 'type == "object" and has("cleanupPeriodDays")' "$f" >/dev/null 2>&1; then printf '%s' "$f"; return; fi
    done
}

_hist_low() {
    case "$1" in
        ''|*[!0-9]*) printf 'no usable cleanupPeriodDays' ;;
        *) [ "$1" -ge 180 ] || printf '%s days' "$1" ;;
    esac
}

history_check_retention() {
    command -v jq >/dev/null 2>&1 || { emit INFO C154-history-retention "jq missing — the session history period is not read"; return; }
    local main dir days low="" main_low=0 lane_low=0 managed main_managed="" managed_low="" project project_days="" own=0 helper="" fix=""
    main="$(claude_config_dir)"
    case "$main" in "${HOME:-}/.claude-deepseek"|"${HOME:-}/.claude-openrouter") main="$HOME/.claude" ;; esac
    set -- "$main"
    for dir in "${HOME:-}/.claude-deepseek" "${HOME:-}/.claude-openrouter"; do
        if [ "$dir" != "$main" ] && [ -d "$dir" ]; then set -- "$@" "$dir"; fi
    done
    project="$(_hist_project_file "$main")"
    [ -z "$project" ] || project_days="$(_hist_low "$(_hist_file_days "$project")")"
    for dir in "$@"; do
        managed="$(_hist_managed "$dir")"
        [ "$dir" != "$main" ] || main_managed="$managed"
        case "$managed" in "helper "*) helper="${managed#* }"; continue ;; esac
        if [ -n "$managed" ]; then
            days="$(_hist_low "${managed%% *}")"
            if [ -n "$days" ]; then
                days="${managed#* } ($days)"
                case "$managed_low" in *"$days"*) ;; *) managed_low="$managed_low${managed_low:+, }$days" ;; esac
            fi
            continue
        fi
        own=1
        days="$(_hist_low "$(_hist_retention_days "$dir")")"
        [ -n "$days" ] || continue
        if [ "$dir" = "$main" ]; then
            main_low=1
            [ -z "$project" ] || [ -n "$project_days" ] || days="$days, in sessions started outside this project"
        else
            lane_low=1
        fi
        low="$low${low:+, }$dir ($days)"
    done
    [ "$own" -eq 1 ] || project_days=""
    [ -z "$project_days" ] || low="$low${low:+, }$project ($project_days, it stands over your own number in this project)"
    # A launcher's home takes the number from the main settings file, also when managed settings decide for the main home.
    if [ "$lane_low" -eq 1 ] && [ -n "$(_hist_low "$(_hist_retention_days "$main")")" ]; then main_low=1; fi
    [ "$main_low" -eq 0 ] || fix="set \"cleanupPeriodDays\": 180 in $main/settings.json; the extra homes take it over when they are seeded again"
    [ -z "$project_days" ] || fix="$fix${fix:+; }raise cleanupPeriodDays to 180 in $project, or remove it there"
    [ "$main_low" -eq 1 ] || [ "$lane_low" -eq 0 ] || fix="$fix${fix:+; }seed that home again, it takes the value over from $main: claude-deepseek --reseed or claude-openrouter --reseed"
    if [ -n "$managed_low" ]; then
        emit WARN C154-history-retention "Claude Code deletes session history before 180 days: managed settings decide, $managed_low${low:+; also in: $low}" "ask whoever manages these settings to raise cleanupPeriodDays to 180; your own number does not count against it${fix:+. For the rest: $fix}"
    elif [ -n "$low" ]; then
        emit WARN C154-history-retention "Claude Code deletes session history before 180 days in: $low" "$fix"
    elif [ -n "$helper" ]; then
        emit INFO C154-history-retention "a helper program computes the managed settings when Claude Code starts ($helper), so the session history period in force is not known here"
    elif [ -n "$main_managed" ]; then
        emit OK C154-history-retention "managed settings keep session history for ${main_managed%% *} days (${main_managed#* })"
    else
        emit OK C154-history-retention "every Claude home keeps session history for 180 days or more"
    fi
}

history_check_copy_schedule() {
    command -v jq >/dev/null 2>&1 || { emit INFO C149-history-copy-schedule "jq missing — the copy status file is not read"; return; }
    local f state armed_ts off_ts now ok_ts status rc plan last older src dest conf mine=1 retention gap age days limit fix rearm tool
    tool="bash $(printf '%q' "$REPO_ROOT/scripts/history/transcript-archive-cadence.sh")"
    f="$(_hist_jobs_dir)/history-archive.json"
    state="$(_hist_state_dir)/history-archive"
    now="${HIMMEL_DOCTOR_NOW:-$(date +%s)}"
    armed_ts=$(_hist_num "$state/armed" armed_ts)
    off_ts=$(_hist_num "$state/disarmed" disarmed_ts)
    ok_ts=$(_hist_num "$state/config" ok_ts)
    if [ -e "$state/pending" ]; then
        emit WARN C149-history-copy-schedule "a change to the history copy schedule was not confirmed, so what the crontab runs now is not known" "$tool status   # then: $tool arm --dest <folder> --force, or: $tool disarm"
        return
    fi
    if [ -z "$armed_ts" ] && [ -n "$off_ts" ]; then
        emit INFO C149-history-copy-schedule "the scheduled history copy was switched off on $(_hist_day "$off_ts"), last copy $(_hist_day "$ok_ts")" "$tool arm --dest <folder>   # switches it on again"
        return
    fi
    conf=$(_hist_conf "$state/armed" config_dir)
    [ -n "$conf" ] || conf="$(claude_config_dir)"
    retention=$(_hist_retention_days "$conf")
    case "$retention" in
        ''|*[!0-9]*) emit WARN C149-history-copy-schedule "cleanupPeriodDays in the Claude Code settings is no whole number of 1 or more, so the safe gap between copies is unknown" "correct or remove cleanupPeriodDays in the Claude Code settings yourself"; return ;;
    esac
    if [ ! -f "$f" ] && [ -z "$ok_ts$armed_ts" ]; then
        emit INFO C149-history-copy-schedule "the scheduled history copy has not run (it is opt-in)" "$tool arm --dest <folder>   # see docs/setup/session-history.md"
        return
    fi
    plan=$(_hist_num "$state/armed" older_than)
    last=$(_hist_num "$state/config" older_than)
    src=$(_hist_conf "$state/armed" source)
    if [ -n "$armed_ts" ] && { [ "$src" != "$(_hist_conf "$state/config" source)" ] || [ "$(_hist_conf "$state/armed" dest)" != "$(_hist_conf "$state/config" dest)" ]; }; then
        mine=0; last=""; ok_ts=""
    fi
    plan="${plan:-${last:-20}}"
    older="$plan"
    [ -z "$last" ] || [ "$last" -le "$older" ] || older="$last"
    dest=$(_hist_conf "$state/armed" dest)
    [ -n "$dest" ] || dest=$(_hist_conf "$state/config" dest)
    if [ -n "$dest" ]; then dest=$(printf '%q' "$dest"); else dest="<folder>"; fi
    fix="$tool run --dest $dest --older-than $plan${src:+ --source $(printf '%q' "$src")}   # then: $tool status"
    rearm="$tool"
    [ "$conf" = "$(claude_config_dir)" ] || rearm="CLAUDE_CONFIG_DIR=$(printf '%q' "$conf") $tool"
    gap=$((retention - older))
    if [ "$gap" -le 0 ] && [ "$plan" -lt "$retention" ]; then
        emit WARN C149-history-copy-schedule "the last copy took only sessions older than $older days, not below the retention in force ($retention days); the schedule now uses $plan days but has not copied yet" "$fix"
        return
    fi
    if [ "$gap" -le 0 ]; then
        emit WARN C149-history-copy-schedule "the copy age ($older days) is not below the retention in force ($retention days): a session is deleted before it is old enough to copy" "re-arm with --older-than below $retention: $rearm arm --dest $dest --older-than <days> --force"
        return
    fi
    status=$(jq -r '.status // empty' "$f" 2>/dev/null)
    if { [ ! -f "$f" ] && [ -z "$ok_ts" ]; } || { [ "$mine" -eq 0 ] && [ "$status" = ok ]; }; then
        limit=2
        [ "$gap" -ge "$limit" ] || limit="$gap"
        if [ $((now - armed_ts)) -gt $((limit * 86400)) ]; then
            emit WARN C149-history-copy-schedule "the history copy was scheduled $(((now - armed_ts) / 86400)) days ago and has never run, or not for this store and folder" "$tool status   # then check that cron is running"
        else
            emit INFO C149-history-copy-schedule "the history copy is scheduled; its first run is still to come"
        fi
        return
    fi
    rc=$(jq -r '.exit_code // empty | tostring' "$f" 2>/dev/null)
    case "$ok_ts" in
        ''|*[!0-9]*) emit WARN C149-history-copy-schedule "no successful copy on record (last status ${status:-?}, exit ${rc:-?})" "$fix"; return ;;
    esac
    age=$((now - ok_ts))
    days=$((age / 86400))
    if [ "$age" -gt $((gap * 86400)) ]; then
        emit WARN C149-history-copy-schedule "the last successful copy was $days days ago; the longest safe gap is $gap days (retention $retention minus copy age $older)" "$fix"
    else
        emit OK C149-history-copy-schedule "the last successful copy was $days days ago (longest safe gap $gap days; last run ${status:-?})"
    fi
}
