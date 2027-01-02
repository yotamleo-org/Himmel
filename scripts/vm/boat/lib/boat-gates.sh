#!/usr/bin/env bash
# boat-gates.sh — gate records, authority and input refusals for boat-run.sh (sourced).
# Callers set BOAT_GATES_DIR, BOAT_ACCOUNT and BOAT_NOW (epoch seconds).
# Return codes: 0 yes, 1 no or no record, 2 refused (equal dates, malformed input).

# shellcheck source=../../../lib/lane-grants.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../../lib/lane-grants.sh" || return 1

BOAT_FORBIDDEN_ENV="ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY GITHUB_TOKEN GH_TOKEN JIRA_API_TOKEN TS_AUTHKEY TAILSCALE_AUTHKEY OPENROUTER_TEST_API_KEY BOAT_API_KEY BOAT_API_KEY_SUCCESSOR"
BOAT_KEY_SHAPE_RE='sk-or-|sk-ant-|sk-proj-|ghp_|gho_|ghs_|ghu_|github_pat_|tskey-|AKIA[0-9A-Z]{8}|AIza[0-9A-Za-z_-]{20}|ATATT|xox[abprs]-|BEGIN [A-Z ]*PRIVATE KEY|(boat|box)_[A-Za-z0-9_-]{16,}'

IFS= read -r -d '' BOAT_GATES_JQ <<'JQ' || :
def epoch:
    (capture("\\A(?<t>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?(?<z>Z|[+-][0-9]{2}:[0-5][0-9])\\z") // error("bad date"))
    | .z as $z | (.t + "Z") as $t | ($t | fromdate)
    | if todate != $t then error("no such moment") else . end
    | if $z == "Z" then . else (($z[1:3] | tonumber) * 3600 + ($z[4:6] | tonumber) * 60) as $ahead
        | if $ahead > 50400 then error("bad zone") elif $z[0:1] == "+" then . - $ahead else . + $ahead end end;
def records($gate):
    [$ARGS.named | to_entries[] | select(.key | startswith("file")) | .value
    | if any(explode[]; . == 0) then error("a zero byte") else fromjson end
    | if type != "object" then error("not one object")
      elif .gate != $gate then empty
      elif ($gate | IN("oc1", "oc3", "go-live", "oc4", "oc5", "oc6")) and ((.account_id | type) != "string" or .account_id == "") then error("bad account")
      elif .account_id != $account then empty
      elif ($gate == "release" or ((.plan | IN("trial", "paid20", "paid100", "both")) and ($gate != "oc1" or .plan != "both")
        and ($gate != "oc6" or .plan == "paid100") and ($gate != "oc3" or .plan != "paid100"))) | not then error("bad plan")
      elif (.decision == "yes" or .decision == "no") and (.date | type) == "string"
        and (.recorded_by == "operator" or (.recorded_by == "chief" and ((.quote_ref // "") | tostring) != "")) then .
      else error("bad record") end
    | .epoch = (.date | epoch) | if .epoch > $now then error("a later date") else . end];
def latest($gate; asked):
    (try {all: records($gate)} catch {refused: "malformed"})
    | if .refused then . else .all | map(select(asked)) | (map(.epoch) | max) as $last | map(select(.epoch == $last))
        | if length > 1 then {refused: "equal-dates"} else .[0] end end;
def yes: if . != null and .refused == null and .decision == "yes" then . else null end;
def of_plan($plan): if $plan == "paid100" then .plan == "paid100" or (.plan == "both" and .decision == "no") else .plan == $plan or .plan == "both" end;
def oc1($plan): latest("oc1"; .plan == $plan and .purpose != "inventory") | yes;
def oc3: latest("oc3"; of_plan("paid20")) | yes;
def oc6:
    latest("oc6"; .plan == "paid100") | yes
    | if . != null and (.price_dollars | type == "number" and . > 0) and (.plan_key | type == "string" and test("^[A-Za-z0-9_-]{1,32}$"))
        and (.quote_ref | type == "string" and test("[^[:space:]]")) and (.epoch as $at | try (.asked_at | epoch < $at) catch false)
      then . else null end;
def timely:
    oc1("trial") as $trial | if $trial == null then false else
        ($trial.trial_end | epoch - 172800) as $cut | [records("oc3")[] | select(of_plan("paid20"))]
        | ([.[] | select(.decision == "yes" and .epoch < $cut) | .epoch] | max) as $yes
        | $yes != null and all(.[]; .decision != "no" or .epoch < $yes) end;
def consent_missing($plan): first(("go-live", "oc4", "oc5") | select(latest(.; of_plan($plan)) | yes | not)) // null;
def cleanup_missing($plan):
    consent_missing($plan) // (if oc1($plan) == null then "oc1" elif $plan == "paid20" and (try timely catch false | not) then "oc3" else null end);
def pair_missing($money; $account):
    if $money == null then "oc6"
    elif $account != null and ($account | (.extra_starts == "fail" or .extra_starts == "wallet") and .auto_topup == "off"
        and (.wallet_dollars | type == "number" and . >= 0) and .epoch >= $money.epoch) then null
    else "oc1" end;
def start_missing($plan):
    if $plan == "paid100" then consent_missing($plan) // pair_missing(oc6; oc1($plan)) else cleanup_missing($plan) end;
def asked_oc1: oc1($plan);
def successor: latest("oc1"; .plan == $plan and .purpose == "inventory" and .original_key_id == $key) | yes;
def start: start_missing($plan) // "none";
def cleanup: cleanup_missing($plan) // "none";
def money_pair: oc6 as $money | oc1("paid100") as $account | $money, $account, (pair_missing($money; $account) // "none");
def moment: $at | epoch;
JQ

boat_epoch() { jq -rn --arg at "$1" --arg account "" --arg plan "" --arg key "" --argjson now 0 "$BOAT_GATES_JQ moment" 2>/dev/null; }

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
        paid20) record="$(boat_gate_record oc3)" || record='{}' ;;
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

boat_gates_ask() {
    local f now="$BOAT_NOW"
    local -a files=()
    [ "$now" -le "$now" ] 2>/dev/null || now=-1e99
    for f in "$BOAT_GATES_DIR"/*.json; do
        [ -f "$f" ] || continue
        files+=(--rawfile "file${#files[@]}" "$f")
    done
    jq -cnr ${files[@]+"${files[@]}"} --arg account "$BOAT_ACCOUNT" --argjson now "$now" --arg at "" --arg plan "${2:-}" --arg key "${3:-}" "$BOAT_GATES_JQ $1" 2>/dev/null
}

boat_gate_latest() {
    local rec
    rec="$(boat_gates_ask "latest(\"$1\"; $2)")" && [ -n "$rec" ] || return 2
    [ "$rec" != null ] || return 1
    printf '%s\n' "$rec"
}

boat_gate_record() {
    local rec
    rec="$(boat_gates_ask "$@")" && [ -n "$rec" ] && [ "$rec" != null ] || return 1
    printf '%s\n' "$rec"
}

boat_gates_missing() {
    local missing
    missing="$(boat_gates_ask "$1" "$2")" && [ -n "$missing" ] || missing=go-live
    [ "$missing" != none ] || return 1
    printf '%s' "$missing"
}

boat_oc1() { boat_gate_record asked_oc1 "$1"; }

boat_oc1_successor() { boat_gate_record successor "$1" "$2"; }

boat_oc3_timely() {
    local timely
    timely="$(boat_gates_ask timely)" && [ -n "$timely" ] || return 2
    [ "$timely" = true ]
}

boat_oc6() { boat_gate_record oc6; }

boat_money_pair() { boat_gates_ask money_pair; }

boat_limits_key() {
    case "$1" in
        paid20) boat_gates_ask 'oc3.plan_key // ""' ;;
        paid100) boat_gates_ask 'oc6.plan_key // ""' ;;
    esac
}

boat_cleanup_gates_missing() { boat_gates_missing cleanup "$1"; }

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
    ! boat_closed || { printf 'closed'; return 0; }
    boat_gates_missing start "$1"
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
