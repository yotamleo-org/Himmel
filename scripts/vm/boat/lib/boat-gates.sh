#!/usr/bin/env bash
# boat-gates.sh — gate records, authority and input refusals for boat-run.sh (sourced).
# Callers set BOAT_GATES_DIR, BOAT_ACCOUNT and BOAT_NOW (epoch seconds).
# Return codes: 0 yes, 1 no or no record, 2 refused (equal dates, malformed input).

# shellcheck source=../../../lib/lane-grants.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../../lib/lane-grants.sh" || return 1

BOAT_FORBIDDEN_ENV="ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY GITHUB_TOKEN GH_TOKEN JIRA_API_TOKEN TS_AUTHKEY TAILSCALE_AUTHKEY OPENROUTER_TEST_API_KEY BOAT_API_KEY BOAT_API_KEY_SUCCESSOR"
BOAT_KEY_SHAPE_RE='sk-or-|sk-ant-|sk-proj-|ghp_|gho_|ghs_|ghu_|github_pat_|tskey-|AKIA[0-9A-Z]{8}|AIza[0-9A-Za-z_-]{20}|ATATT|xox[abprs]-|BEGIN [A-Z ]*PRIVATE KEY|(boat|box)_[A-Za-z0-9_-]{16,}'

boat_epoch() {
    local moment IFS=$'\n'
    for moment in "$@"; do
        [[ "$moment" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$ ]] || return 1
    done
    date -f - +%s <<<"$*" 2>/dev/null # gnu-ok: the boat driver runs on the Linux station only
}

boat_env_refusal() {
    local name
    for name in $BOAT_FORBIDDEN_ENV; do
        [ -z "${!name+x}" ] || { printf '%s' "$name"; return 0; }
    done
    if [ "${HIMMEL_BOAT_TEST:-}" != 1 ]; then
        for name in $(compgen -e); do
            case "$name" in
                HIMMEL_SLIM_*|HIMMEL_VERIFY_DIR|MAX_DAILY_USD|LAUNCH_GUEST_COST_LEDGER|HIMMEL_BOAT_*)
                    printf '%s' "$name"; return 0 ;;
            esac
        done
    fi
    return 1
}

boat_key_shaped() { local a; for a in "$@"; do [[ "$a" =~ $BOAT_KEY_SHAPE_RE ]] && return 0; done; return 1; }

boat_plan_known() {
    local shown
    case "$1" in trial | paid20 | paid100) return 0 ;; esac
    shown="$(printf '%s' "$1" | tr -cd 'A-Za-z0-9_-' | cut -c1-32)"
    ! boat_key_shaped "$shown" || shown=""
    printf 'the run config names an unknown plan: %s\n' "${shown:-unreadable}"
    return 1
}

boat_plan_fits() {
    local plan="$1" limits="$2" ask="${3:-price}" record key
    case "$plan" in
        trial) record='{"plan_key":"trial"}' ;;
        paid20) record="$(boat_oc3)" || record='{}' ;;
        paid100) record="${4:-$(boat_oc6)}" || record='{}' ;;
        *) record='{}' ;;
    esac
    jq -e --arg p "$plan" --arg ask "$ask" --argjson r "${record:-null}" '
        ($r.plan_key | type) == "string" and $r.plan_key != "" and .sandboxPlanKey == $r.plan_key
            and ($p == "trial" or ($r.plan_key != "trial" and (($ask == "key" and $p != "paid100")
                or (($r.price_dollars | type) == "number" and .sandboxPlanDollars == $r.price_dollars))))' \
        <<<"$limits" >/dev/null 2>&1 && return 0
    if [ "$plan" = paid100 ]; then
        key="$(jq -r '.sandboxPlanKey | strings' <<<"$limits" 2>/dev/null)" || key=""
        [[ "$key" =~ ^[A-Za-z0-9_-]{1,32}$ ]] && ! boat_key_shaped "$key" || key=unreadable
        printf 'plan-mismatch %s\n' "$key"
    else
        echo plan-mismatch
    fi
    return 1
}

boat_plan_limits() {
    local key file entry=""
    case "$1:${2:-}" in
        trial:) key="$1" ;;
        paid20:?* | paid100:?*) key="$2" ;;
        *) echo "own-limits: no plan key"; return 1 ;;
    esac
    file="$(dirname "$BOAT_STATE")/boat-limits.json"
    if [ -e "$file" ] || [ -L "$file" ]; then
        lane_config_trusted "$file" || { echo "own-limits: $file or its folder is not yours alone, is a link or cannot be read"; return 1; }
        entry="$(jq -cs --arg k "$key" 'def part: type == "number" and . > 0 and . <= 1;
            if length == 1 and (.[0] | type) == "object" then .[0] else error("not one object") end
            | if has($k) then .[$k]
                | if (.share | part) and (.active | type == "number" and . >= 1 and . == floor)
                      and ((has("usd_hour") | not) or (.usd_hour | type == "number" and . > 0))
                      and all(("minute_share", "hour_share", "day_share") as $f | select(has($f)) | .[$f]; part)
                  then . else error("bad entry") end
              else empty end' "$file" 2>/dev/null)" || { echo "own-limits: $file cannot be used for $key"; return 1; }
    fi
    [ -z "$entry" ] || { printf '%s\n' "$entry"; return 0; }
    [ "$1" = paid100 ] || { echo "own-limits: $file has no entry for $key"; return 1; }
    echo "boat: no own limits for $key in $file; using the careful default" >&2
    echo '{"share":0.5,"active":1}'
}

boat_gate_records() {
    local f rows date row epoch epochs
    local -a files=() dates=() kept=()
    for f in "$BOAT_GATES_DIR"/*.json; do
        [ -f "$f" ] || continue
        files+=(--rawfile "file${#files[@]}" "$f")
    done
    [ "${#files[@]}" -gt 0 ] || return 0
    rows="$(jq -nr "${files[@]}" --arg acct "$BOAT_ACCOUNT" --arg gate "$1" '
        $ARGS.named | to_entries[] | select(.key | startswith("file")) | .value
        | if any(explode[]; . == 0) then error("a zero byte") else fromjson end
        | if type != "object" then error("not one object")
            elif .gate != $gate then empty
            elif ($gate | IN("oc1", "oc3", "go-live", "oc4", "oc5", "oc6")) and ((.account_id | type) != "string" or .account_id == "") then error("bad account")
            elif .account_id != $acct then empty
            elif ($gate == "release" or ((.plan | IN("trial", "paid20", "paid100", "both")) and ($gate != "oc1" or .plan != "both")
                and ($gate != "oc6" or .plan == "paid100") and ($gate != "oc3" or .plan != "paid100"))) | not then error("bad plan")
            elif (.decision == "yes" or .decision == "no") and (.date | type) == "string" and (.date | test("[^0-9T:.Z+-]") | not)
                and (.recorded_by == "operator" or (.recorded_by == "chief" and ((.quote_ref // "") | tostring) != "")) then .date, tojson
            else error("bad record") end' 2>/dev/null)" || return 2
    [ -n "$rows" ] || return 0
    while IFS= read -r date && IFS= read -r row; do
        dates+=("$date") kept+=("$row")
    done <<<"$rows"
    epochs="$(boat_epoch "${dates[@]}")" || return 2
    for row in "${kept[@]}"; do
        IFS= read -r epoch && [ "$epoch" -le "$BOAT_NOW" ] || return 2
        printf '%s,"epoch":%s}\n' "${row%?}" "$epoch"
    done <<<"$epochs"
}

boat_gate_latest() {
    local rows
    rows="$(boat_gate_records "$1")" || { echo '{"refused":"malformed"}'; return 0; }
    jq -cse "map(select($2))"' | if length == 0 then empty else (max_by(.epoch).epoch) as $m
        | map(select(.epoch == $m)) | if length > 1 then {refused: "equal-dates"} else .[0] end end' <<<"$rows" || return "$(($? == 4 ? 1 : 2))"
}

boat_gate_yes() {
    local rec
    rec="$(boat_gate_latest "$1" "$2")" || return 1
    case "$(jq -r '.refused // .decision' <<<"$rec")" in
        yes) return 0 ;;
        no) return 1 ;;
        *) return 2 ;;
    esac
}

boat_plan_filter() {
    if [ "$1" = paid100 ]; then printf '.plan == "paid100" or (.plan == "both" and .decision == "no")'
    else printf '.plan == "%s" or .plan == "both"' "$1"; fi
}

boat_oc1() {
    local rec
    rec="$(boat_gate_latest oc1 ".plan == \"$1\" and .purpose != \"inventory\"")" || return 1
    [ "$(jq -r '.refused // .decision' <<<"$rec")" = yes ] || return 1
    printf '%s\n' "$rec"
}

boat_oc1_successor() {
    local rec
    rec="$(boat_gate_latest oc1 ".plan == \"$1\" and .purpose == \"inventory\" and .original_key_id == \"$2\"")" || return 1
    [ "$(jq -r '.refused // .decision' <<<"$rec")" = yes ] || return 1
    printf '%s\n' "$rec"
}

boat_oc3_timely() {
    local trial end cutoff rows
    trial="$(boat_oc1 trial)" || return 1
    end="$(boat_epoch "$(jq -r .trial_end <<<"$trial")")" || return 2
    cutoff=$((end - 172800))
    rows="$(boat_gate_records oc3)" || return 2
    rows="$(jq -cs "map(select($(boat_plan_filter paid20)))" <<<"$rows")" || return 2
    jq -e --argjson cut "$cutoff" '
        ([.[] | select(.decision == "yes" and .epoch < $cut) | .epoch] | max) as $yes
        | $yes != null and ([.[] | select(.decision == "no" and .epoch >= $yes)] | length) == 0' <<<"$rows" >/dev/null
}

boat_oc6() {
    local rec asked
    rec="$(boat_gate_latest oc6 '.plan == "paid100"')" || return 1
    jq -e '.refused == null and .decision == "yes" and (.price_dollars | type == "number" and . > 0)
        and (.plan_key | type == "string" and test("^[A-Za-z0-9_-]{1,32}$"))
        and (.quote_ref | type) == "string" and (.quote_ref | test("[^[:space:]]"))' <<<"$rec" >/dev/null 2>&1 || return 1
    asked="$(boat_epoch "$(jq -r '.asked_at // ""' <<<"$rec")")" || return 1
    [ "$asked" -lt "$(jq -r .epoch <<<"$rec")" ] || return 1
    printf '%s\n' "$rec"
}

boat_oc3() {
    local rec
    rec="$(boat_gate_latest oc3 "$(boat_plan_filter paid20)")" || return 1
    jq -ce 'select(.refused == null and .decision == "yes")' <<<"$rec"
}

boat_limits_key() {
    case "$1" in
        paid20) boat_oc3 | jq -r '.plan_key // ""' ;;
        paid100) boat_oc6 | jq -r .plan_key ;;
    esac
}

boat_consent_missing() {
    local gate
    for gate in go-live oc4 oc5; do
        boat_gate_yes "$gate" "$(boat_plan_filter "$1")" || { printf '%s' "$gate"; return 0; }
    done
    return 1
}

boat_cleanup_gates_missing() {
    local plan="$1"
    ! boat_consent_missing "$plan" || return 0
    boat_oc1 "$plan" >/dev/null || { printf 'oc1'; return 0; }
    if [ "$plan" = paid20 ]; then boat_oc3_timely || { printf 'oc3'; return 0; }; fi
    return 1
}

boat_closed() {
    local file
    file="$(jq -er 'if has("closed_file") | not then "" else .closed_file
        | if type == "string" and startswith("/") then . else error("closed_file") end end' "${BOAT_STATE:-}/config.json" 2>/dev/null)" || return 0
    [ -n "$file" ] || return 1
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
        [ -d "${file%/*}/" ] && [ -x "${file%/*}/" ] && return 1
        return 0
    fi
    [ -f "$file" ] && [ -n "${BOAT_TRIAL_NAME:-}" ] && [[ "$BOAT_TRIAL_NAME" != *$'\n'* ]] && grep -qxF -- "trial-run: $BOAT_TRIAL_NAME" "$file" 2>/dev/null && return 1
    return 0
}

boat_start_gates_missing() {
    local plan="$1" money
    ! boat_closed || { printf 'closed'; return 0; }
    [ "$plan" = paid100 ] || { boat_cleanup_gates_missing "$plan"; return; }
    ! boat_consent_missing "$plan" || return 0
    money="$(boat_oc6)" || { printf 'oc6'; return 0; }
    boat_paid100_pair_missing "$money" "$(boat_oc1 "$plan")"
}

boat_paid100_pair_missing() {
    local money="$1" account="$2"
    [ -n "$money" ] || { printf 'oc6'; return 0; }
    jq -e --argjson money "$money" '(.extra_starts == "fail" or .extra_starts == "wallet") and .auto_topup == "off"
        and (.wallet_dollars | type) == "number" and .wallet_dollars >= 0 and .epoch >= $money.epoch' <<<"$account" >/dev/null 2>&1 || { printf 'oc1'; return 0; }
    return 1
}

boat_cleanup_authority() {
    local plan="$1" grant="$2"
    boat_oc1 "$plan" >/dev/null || return 1
    boat_cleanup_gates_missing "$plan" >/dev/null || return 0
    [ "$(jq -r '.cleanup_survives_withdrawal == true' <<<"$grant" 2>/dev/null)" = true ]
}

boat_start_predicates() {
    local plan="$1" limits="$2" oc1="$3" cap="$4" trial_end period key_exp reason
    key_exp="$(boat_epoch "$(jq -r '.expires_at // ""' <<<"$oc1")")" || { echo key-expiry-unreadable >&2; return 2; }
    [ "$key_exp" -gt $((BOAT_NOW + cap + 86400)) ] || { echo short-lived-key >&2; return 2; }
    boat_plan_known "$plan" >/dev/null || { echo plan-unknown >&2; return 2; }
    reason="$(boat_plan_fits "$plan" "$limits")" || { echo "$reason" >&2; return 5; }
    case "$plan" in
        trial)
            trial_end="$(jq -r '.subscriptionTrialEndsAt // ""' <<<"$limits")"
            [ "$trial_end" = "$(jq -r '.trial_end // ""' <<<"$oc1")" ] || { echo trial-end-differs >&2; return 5; }
            trial_end="$(boat_epoch "$trial_end")" || { echo trial-end-unresolved >&2; return 5; }
            [ "$trial_end" -gt $((BOAT_NOW + cap + 172800)) ] || { echo trial-ends-too-soon >&2; return 5; } ;;
        paid20)
            period="$(boat_epoch "$(jq -r '.subscriptionCurrentPeriodEnd // ""' <<<"$limits")")" || { echo period-unresolved >&2; return 5; }
            [ "$period" -gt $((BOAT_NOW + cap)) ] || { echo period-ends-too-soon >&2; return 5; } ;;
    esac
}
