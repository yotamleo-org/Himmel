#!/usr/bin/env bash
# boat-run.sh — the station's only entry point for boat.dev sandboxes.
# standalone-cli: operator — T0 live runs and diagnosis
# Usage: boat-run.sh run --plan trial|paid20|paid100 --waves <n>[,<n>] --billed [--model-check] [--guard-proof] --log <file>|preflight|rebind-ledger|enroll|enroll-key [--successor]|recover|teardown --run <id>|release --record <file>|reconcile --run <id>|restore|gate-check --run <id> --action model [--hold]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=lib/boat-gates.sh
. "$HERE/lib/boat-gates.sh" || exit 2
# shellcheck source=lib/boat-ledger.sh
. "$HERE/lib/boat-ledger.sh" || exit 2
# shellcheck source=lib/boat-guest.sh
. "$HERE/lib/boat-guest.sh" || exit 2
# shellcheck source=lib/boat-model.sh
. "$HERE/lib/boat-model.sh" || exit 2
# shellcheck source=../../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" || exit 2

log() { printf 'boat: %s\n' "$*" >&2; }
die() { local rc="$1"; shift; log "$*"; exit "$rc"; }

refusal="$(boat_env_refusal)" && die 2 "refused environment variable $refusal"
boat_key_shaped "$@" && die 2 "refused key-shaped argument"

TEST=0
[ "${HIMMEL_BOAT_TEST:-}" = 1 ] && TEST=1
if [ "$TEST" = 1 ]; then
    API_BASE="${HIMMEL_BOAT_API:-}"
    [[ "$API_BASE" =~ ^http://127\.0\.0\.1:[0-9]+/api/v1$ ]] || die 2 "test mode needs a loopback API base"
    BOAT_STATE="${HIMMEL_BOAT_STATE:?}"
    EVIDENCE="${HIMMEL_BOAT_EVIDENCE:?}"
    INPUTS="${HIMMEL_BOAT_INPUTS:?}"
else
    API_BASE=https://boat.dev/api/v1
    BOAT_STATE="${HOME:?}/.himmel/vm/boat"
    EVIDENCE="$(jq -r '.evidence_dir // empty' "$BOAT_STATE/config.json" 2>/dev/null)"
    INPUTS="$HERE"
fi
CONFIG="$BOAT_STATE/config.json"

now() {
    if [ "$TEST" = 1 ] && [ -n "${HIMMEL_BOAT_CLOCK:-}" ]; then BOAT_NOW="$(cat "$HIMMEL_BOAT_CLOCK")"; else BOAT_NOW="$(date +%s)"; fi # read-sink-ok: the clock file is read only in test mode
}
now

cfg() { jq -r "$1" "$CONFIG"; }

load_config() {
    local unknown
    jq -e 'type == "object" and (.account_id | test("^[A-Za-z0-9_-]+$")) and (.plan | type) == "string" and (.ticket | type) == "string"
        and (.run_commit | test("^[0-9a-f]{40}$")) and (.poc_suites_sha256 | type) == "string"
        and (.model_case_sha256 | type) == "string" and (.run_budget_usd | type) == "number"
        and (.month_budget_usd | type) == "number"' "$CONFIG" >/dev/null 2>&1 || die 2 "run config missing or malformed"
    [ -n "$EVIDENCE" ] || die 2 "run config names no evidence directory"
    BOAT_ACCOUNT="$(cfg .account_id)"
    PLAN="$(cfg .plan)"
    unknown="$(boat_plan_known "$PLAN")" || die 2 "$unknown"
    BOAT_GATES_DIR="$EVIDENCE/gates"
    # shellcheck disable=SC2034
    BOAT_ACCOUNTS_DIR="$EVIDENCE/accounts"
}

sha_of() { local d; d="$(sha256sum "$1" 2>/dev/null)" && printf '%s' "${d%% *}"; }

commit_on_main() {
    if [ "$TEST" = 1 ]; then grep -qx "$1" "${HIMMEL_BOAT_FORGE:?}/on-main" 2>/dev/null
    else git -C "$REPO_ROOT" merge-base --is-ancestor "$1" origin/main 2>/dev/null; fi
}

repo_public() {
    local v
    if [ "$TEST" = 1 ]; then v="$(cat "${HIMMEL_BOAT_FORGE:?}/visibility" 2>/dev/null)"
    else v="$(cd "$REPO_ROOT" && gh repo view --json visibility --jq .visibility 2>/dev/null)"; fi
    [ "$v" = PUBLIC ]
}

check_inputs() {
    commit_on_main "$(cfg .run_commit)" || die 2 "run commit is not on origin/main"
    [ "$(sha_of "$INPUTS/poc-suites.txt")" = "$(cfg .poc_suites_sha256)" ] || die 2 "poc-suites.txt digest changed"
    [ "$(sha_of "$INPUTS/model-case.jsonl")" = "$(cfg .model_case_sha256)" ] || die 2 "model-case.jsonl digest changed"
    repo_public || die 2 "repository is not public"
}

OWN_RUN=""
on_exit() {
    local rc=$?
    trap '' INT TERM
    trap - EXIT
    model_kill
    if [ -n "$OWN_RUN" ]; then teardown_own || rc=6; fi
    [ -z "${SCRATCH:-}" ] || find "$SCRATCH" -depth -delete 2>/dev/null
    exit "$rc"
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

scratch() {
    [ -n "${SCRATCH:-}" ] && return 0
    local root
    root="$(himmel_tmp_home_root)/boat" || die 5 "no scratch root"
    mkdir -p "$root" || die 5 "no scratch root"
    SCRATCH="$(mktemp -d "$root/run.XXXXXX")" || die 5 "no scratch directory"
    mkdir -p "$SCRATCH/curlhome" || die 5 "no scratch directory"
}

secrets() {
    local verb="$1"
    shift
    env -u CREDENTIALS_DIRECTORY -u BOAT_API_KEY -u HIMMEL_SECRETS_OP \
        bash "$REPO_ROOT/scripts/lib/himmel-secrets" "$verb" --root "$REPO_ROOT" "$@"
}

api() {
    local method="$1" path="$2" body="${3:-}" idem="${4:-}" confirm="${5:-}" raw rc last tries=0 code
    scratch
    while :; do
        if [ -n "${AUTH_PLAN:-}" ]; then
            now
            boat_cleanup_authority "$AUTH_PLAN" "$(jq -c .grant <<<"$RUN")" || { API_STATUS=0 API_BODY=""; return 6; }
        fi
        raw="$(printf '%s' "$body" | BOAT_KEY_SHA256="$KEY_SHA" BOAT_API_BASE="$API_BASE" BOAT_CURL_HOME="$SCRATCH/curlhome" BOAT_KEY_NAME="$KEY_NAME" \
            secrets exec --no-dotenv --require --keys "$KEY_NAME" -- bash "$HERE/lib/boat-api.sh" "$method" "$path" "$idem" "$confirm")"
        rc=$?
        case "$rc" in
            0) ;;
            1|2) API_STATUS=0 API_BODY=""; return 2 ;;
            *) API_STATUS=0 API_BODY=""; return 5 ;;
        esac
        last="${raw##*$'\n'}"
        API_BODY="${raw%$'\n'*}"
        API_BODY="${API_BODY%$'\n'}"
        API_STATUS="${last%% *}"
        code="$(jq -r '.error.code // empty' <<<"$API_BODY" 2>/dev/null)"
        case "$API_STATUS:$code" in
            409:sandbox_restoring|409:idempotency_in_progress)
                [ -z "${NORETRY:-}" ] || return 0
                tries=$((tries + 1))
                [ "$tries" -le 3 ] || return 0
                wait_for "${last#* }" ;;
            *) return 0 ;;
        esac
    done
}

api_read() {
    local tries=0 max=3 pause=2 rc
    if [ "$TEST" = 1 ]; then
        [[ "${HIMMEL_BOAT_5XX_RETRIES:-}" =~ ^[0-9]$ ]] && max="$HIMMEL_BOAT_5XX_RETRIES"
        [[ "${HIMMEL_BOAT_5XX_BACKOFF:-}" =~ ^[0-9]+$ ]] && pause="$HIMMEL_BOAT_5XX_BACKOFF"
    fi
    while :; do
        api GET "$1"
        rc=$?
        [ "$rc" = 0 ] || return "$rc"
        case "$API_STATUS" in 5[0-9][0-9]) ;; *) return 0 ;; esac
        tries=$((tries + 1))
        [ "$tries" -le "$max" ] || return 0
        log "HTTP $API_STATUS on a teardown read; retry $tries of $max"
        wait_for "$pause"
    done
}

wait_for() {
    local s="${1:-1}"
    [[ "$s" =~ ^[0-9]+$ ]] && [ "$s" -le 60 ] || s=1
    if [ "$TEST" = 1 ] && [ -n "${HIMMEL_BOAT_CLOCK:-}" ]; then
        printf '%s\n' $((BOAT_NOW + s)) >"$HIMMEL_BOAT_CLOCK"
    else
        sleep "$s"
    fi
    now
}

LIST=""
list_all() {
    local query="$1" cursor="" pages=0 items="[]"
    while :; do
        api GET "/sandboxes?$query${cursor:+&cursor=$cursor}" || return $?
        [ "$API_STATUS" = 200 ] || return 5
        jq -e '(.sandboxes | type) == "array" and (.pageInfo.hasMore | type) == "boolean" and all(.sandboxes[]; (.id | type) == "string")' <<<"$API_BODY" >/dev/null 2>&1 || return 5
        items="$(jq -cs '.[0] + .[1].sandboxes' <(printf '%s' "$items") <(printf '%s' "$API_BODY"))" || return 5
        [ "$(jq -r .pageInfo.hasMore <<<"$API_BODY")" = true ] || break
        cursor="$(jq -r '.pageInfo.nextCursor // empty' <<<"$API_BODY")"
        [[ "$cursor" =~ ^[A-Za-z0-9._-]+$ ]] || return 5
        pages=$((pages + 1))
        [ "$pages" -lt 100 ] || return 5
    done
    LIST="$items"
}

identity() {
    api GET /me || return $?
    [ "$API_STATUS" = 200 ] || return 5
    [ "$(jq -r '.user.id // empty' <<<"$API_BODY" 2>/dev/null)" = "$BOAT_ACCOUNT" ] || return 5
    api GET /limits || return $?
    [ "$API_STATUS" = 200 ] || return 5
    jq -e 'type == "object" and (has("teamId") | not)' <<<"$API_BODY" >/dev/null 2>&1 || return 5
    LIMITS="$API_BODY"
}

bind_oc1() {
    OC1="$(boat_oc1 "$PLAN")" || return 1
    KEY_SHA="$(jq -r '.key_sha256 // empty' <<<"$OC1")"
    KEY_ID="$(jq -r '.key_id // empty' <<<"$OC1")"
    [[ "$KEY_SHA" =~ ^[0-9a-f]{64}$ ]] && [[ "$KEY_ID" =~ ^[A-Za-z0-9._-]+$ ]]
}

NO_ENVIRONMENT="oc1 attests no environment id and version"
environment_attested() {
    boat_oc1 "$PLAN" | jq -e '(.environment_id | type) == "string" and .environment_id != "" and (.environment_version | type) == "number"' >/dev/null 2>&1
}

KEY_NAME=BOAT_API_KEY
SUCC=""
bind_key() {
    local run_key="$1" exp s
    KEY_NAME=BOAT_API_KEY SUCC=""
    bind_oc1 || return 1
    exp="$(boat_epoch "$(jq -r '.expires_at // ""' <<<"$OC1")")" || return 0
    [ "$exp" -le "$BOAT_NOW" ] || return 0
    s="$(boat_oc1_successor "$PLAN" "$run_key")" || return 0
    exp="$(boat_epoch "$(jq -r '.expires_at // ""' <<<"$s")")" || return 1
    [ "$exp" -gt "$BOAT_NOW" ] || return 1
    KEY_SHA="$(jq -r '.key_sha256 // empty' <<<"$s")"
    KEY_ID="$(jq -r '.key_id // empty' <<<"$s")"
    [[ "$KEY_SHA" =~ ^[0-9a-f]{64}$ ]] && [[ "$KEY_ID" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
    KEY_NAME=BOAT_API_KEY_SUCCESSOR SUCC="$s"
}

successor_probe() {
    local pick kind id
    jq -e --arg a "$BOAT_ACCOUNT" --arg o "$(jq -r .key_id <<<"$RUN")" --arg s "$KEY_ID" \
        '.visibility_proof | .account_id == $a and .original_key_id == $o and .successor_key_id == $s and ((.ref // "") != "")' <<<"$SUCC" >/dev/null 2>&1 \
        || { log "no visibility proof for the successor key"; return 1; }
    pick="$(jq -r --argjson now "$BOAT_NOW" '
        def gone: .state | IN("deleted", "settling", "settled", "written-off");
        ([.entries[] | select(.id != null and (.state | IN("live", "archived", "live-after-write-off"))) | "live " + .id]
         + [.entries[] | select(.id != null and gone and (.obligation != true) and (.deleted_at == null or $now - .deleted_at <= 2592000)) | "gone " + .id]
         + [.entries[] | select(.operation != null and .state == "deleting") | "op " + .operation]) | first // ""' <<<"$RUN")" || return 1
    [ -n "$pick" ] || return 0
    kind="${pick%% *}" id="${pick#* }"
    [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
    case "$kind" in
        live) api GET "/sandboxes/$id?include=environmentId,createdByApiKey" || return 1; PROBED="$id" ;;
        gone) api GET "/sandboxes/$id/usage" || return 1 ;;
        op) api GET "/deletion-operations/$id" || return 1 ;;
    esac
    if [ "$API_STATUS" != 200 ] || ! jq -e 'type == "object"' <<<"$API_BODY" >/dev/null 2>&1; then
        log "the successor probe failed"
        return 1
    fi
}

witness() { BOAT_SCAN_NEEDLES="" node "$HERE/scan-stream.mjs" witness >/dev/null 2>&1; }

cmd_preflight() {
    load_config
    check_inputs
    local missing
    missing="$(boat_start_gates_missing "$PLAN")" && die 2 "gate $missing is not yes"
    environment_attested || die 2 "$NO_ENVIRONMENT"
    [ -x /usr/bin/curl ] || die 2 "no /usr/bin/curl"
    if [ -e "$(boat_account_record)" ]; then
        boat_ledger_ok "$(jq -r .ledger.path "$(boat_account_record)")" "$(jq -r .ledger.inode "$(boat_account_record)")" ||
            die 4 "ledger-drift: the cost ledger does not match the account record; rebind-ledger repairs a dev:inode binding a reboot moved"
    fi
    echo "preflight ok"
}

cmd_rebind_ledger() {
    local reason
    load_config
    boat_lock || die 2 "account lock"
    [ -f "$(boat_account_record)" ] || die 2 "the account is not enrolled"
    boat_check_state || die 2 "state does not match the journal; run restore"
    reason="$(boat_ledger_rebind)" || die 2 "rebind refused: $reason"
    echo "ledger rebound"
}

cmd_enroll_key() {
    local name=BOAT_API_KEY value="" got d want
    [ "${1:-}" != --successor ] || name=BOAT_API_KEY_SUCCESSOR
    if [ "$name" = BOAT_API_KEY_SUCCESSOR ]; then
        load_config
        jq -e -s 'any(.[]; .gate == "oc1" and .purpose == "inventory" and .decision == "yes" and ((.original_key_id // "") != ""))' \
            "$BOAT_GATES_DIR"/*.json >/dev/null 2>&1 || die 2 "no inventory-purpose oc1 names the original key"
        jq -e -s '[.[] | select(.gate == "oc1" and .purpose != "inventory") | .key_id] as $orig
            | any(.[]; .gate == "oc1" and .purpose == "inventory" and (.original_key_id | IN($orig[])))' \
            "$BOAT_GATES_DIR"/*.json >/dev/null 2>&1 || die 2 "the inventory oc1 names a key no oc1 enrolled"
    fi
    if [ -t 0 ]; then printf 'boat API key: ' >&2; IFS= read -rs value; printf '\n' >&2; else IFS= read -r value; fi
    [[ "$value" =~ ^(boat|box)_[A-Za-z0-9_-]{16,}$ ]] || die 2 "that is not a boat API key"
    printf '%s' "$value" | secrets put --stdin "$name" >/dev/null || die 2 "the keyring store failed"
    want="$(boat_digest "$value")"
    value=""
    got="$(secrets get --no-dotenv "$name" 2>/dev/null)" || die 2 "the stored key does not resolve"
    d="$(boat_digest "${got#"$name"=}")"
    got=""
    [ "$d" = "$want" ] || die 2 "the normal lookup returns a different key"
    printf 'key_sha256 %s\n' "$want"
}

cmd_enroll() {
    local missing ledger rc
    load_config
    [ "$PLAN" = trial ] || die 2 "enrollment uses the trial gates"
    missing="$(boat_start_gates_missing trial)" && die 2 "gate $missing is not yes"
    bind_oc1 || die 2 "oc1 names no key digest and id"
    environment_attested || die 2 "$NO_ENVIRONMENT"
    check_inputs
    boat_lock || die 2 "account lock"
    [ ! -e "$(boat_account_record)" ] || die 2 "the account is already enrolled"
    [ ! -e "$BOAT_STATE/meta.json" ] || die 2 "state already exists"
    witness || die 3 "scan witness failed"
    identity
    rc=$?
    [ "$rc" = 0 ] || die "$rc" "account identity check failed"
    list_all "createdByApiKeyId=$KEY_ID" || die 5 "the sandbox list is unreadable"
    [ "$LIST" = "[]" ] || die 2 "the account already holds sandboxes of this key"
    [ "$(jq -r '.starts.day.used' <<<"$LIMITS")" = 0 ] || die 2 "the account already used starts today"
    ledger="$(bash "$REPO_ROOT/scripts/vm/vm-cost.sh" --path)" || die 2 "no ledger path"
    boat_enroll "$ledger" || die 2 "enrollment refused"
    echo "enrolled"
}

cmd_restore() {
    local rec loss missing plan
    load_config
    boat_lock || die 2 "account lock"
    rec="$(boat_gate_latest reconcile ".scope.account == \"$BOAT_ACCOUNT\"")" || die 2 "no account reconcile record"
    [ "$(jq -r '.refused // .decision' <<<"$rec")" = yes ] || die 2 "the account reconcile record is not yes"
    loss="$(boat_epoch "$(jq -r '.loss_date // empty' <<<"$rec")")" || die 2 "the reconcile record names no loss date"
    [ "$(jq -r .epoch <<<"$rec")" -ge "$loss" ] || die 2 "the reconcile record predates the loss"
    plan="$(jq -r .plan <<<"$rec")"
    boat_plan_known "$plan" >/dev/null || die 2 "the reconcile record names no plan"
    missing="$(boat_cleanup_gates_missing "$plan")" && die 2 "gate $missing is not yes"
    boat_restore "r$BOAT_NOW-$$" || die 2 "the journal cannot prove the state; the account stays blocked"
    echo "restored"
}

cmd_gate_check() {
    local run="" action="" hold=0 rec missing
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --run) run="${2:-}"; shift 2 || die 2 "missing option value" ;;
            --action) action="${2:-}"; shift 2 || die 2 "missing option value" ;;
            --hold) hold=1; shift ;;
            *) die 2 "unknown argument" ;;
        esac
    done
    [[ "$run" =~ ^[A-Za-z0-9-]+$ ]] && [ "$action" = model ] || die 2 "usage: gate-check --run <id> --action model [--hold]"
    load_config
    boat_lock || die 2 "account lock"
    rec="$(cat "$BOAT_STATE/runs/$run.json" 2>/dev/null)" || die 2 "no such run"
    jq -e '.opt_in | IN("flag", "env")' <<<"$rec" >/dev/null 2>&1 || die 2 "the run recorded no billed opt-in"
    PLAN="$(jq -r .plan <<<"$rec")"
    missing="$(boat_start_gates_missing "$PLAN")" && die 2 "gate $missing is not yes"
    echo allow
    [ "$hold" = 0 ] || cat >/dev/null
}

save_run() { boat_append run "$RUN" || die 2 "the journal write failed"; }
set_entry() {
    RUN="$(jq -c --argjson i "$1" --argjson p "$2" '.entries[$i] += $p' <<<"$RUN")" || die 2 "run record"
    save_run
}
hold_entry() { set_entry "$1" "$(jq -cn --arg c "$2" '{state: "held", cause: $c}')"; log "held: $2"; }

usage_of() {
    jq -ce 'select((.dollars | type) == "number" and (.seconds | type) == "number" and (.billingMultiplier | type) == "number" and .billingMultiplier > 0)
        | {usd: .dollars, billableSeconds: .seconds, seconds: (.seconds / .billingMultiplier)}' <<<"$1" 2>/dev/null
}

book_entry() {
    local i="$1" usage="$2" extra="$3" e booking row vm
    e="$(jq -c --argjson i "$i" '.entries[$i]' <<<"$RUN")"
    [ -n "$usage" ] || usage="$(jq -c '{usd: .reservation.usd, billableSeconds: .reservation.weighted, seconds: .reservation.wall, worst: true}' <<<"$e")"
    vm="$(jq -r '.id // ("unlinked-" + .idempotency_key)' <<<"$e")"
    booking="$(jq -cn --argjson u "$usage" '{usd: $u.usd, billableSeconds: $u.billableSeconds, seconds: $u.seconds, source: (if $u.worst then "boat-worst-case" else "boat-usage" end)}')"
    row="$(jq -cn --arg vm "$vm" --arg a "$BOAT_ACCOUNT" --arg run "$(jq -r .run_id <<<"$RUN")" --arg t "$(cfg .ticket)" --argjson b "$booking" --argjson ts "$BOAT_NOW" \
        '{ticket: $t, vm: $vm, account: $a, seconds: $b.seconds, usd: $b.usd, usd_source: $b.source, billable_seconds: $b.billableSeconds, run_id: $run, ts: ($ts | todate)}')"
    set_entry "$i" "$(jq -cn --argjson b "$booking" --arg r "$row" --argjson x "$extra" '{state: "settling", booking: $b, row: $r} + $x')"
}

finish_deleted() {
    if [ "$(jq -r --argjson i "$1" '.entries[$i].written_off // false' <<<"$RUN")" = true ]; then
        set_entry "$1" '{"state":"written-off","obligation":false}'
    else
        book_entry "$1" "$2" '{}'
    fi
}

obligations() { jq -e 'any(.entries[]; .obligation == true)' <<<"$RUN" >/dev/null; }

record_sightings() {
    local f known keep="${RUN:-}" new
    known="$(cat "$BOAT_STATE"/runs/*.json 2>/dev/null | jq -cs '[.[] | (.entries[].id // empty), (.sightings // [])[].id]')" || return 0
    for f in "$BOAT_STATE"/runs/*.json; do
        [ -f "$f" ] || continue
        RUN="$(cat "$f")"
        new="$(jq -c --argjson r "$RUN" --argjson k "$known" --argjson t "$BOAT_NOW" \
            '[.[] | select(.labels["himmel-run"] == $r.run_id and (.id | IN($k[]) | not)) | {id, labels, seen_at: $t, state: "held"}]' <<<"$LIST")"
        [ "$new" != "[]" ] || continue
        RUN="$(jq -c --argjson n "$new" '.sightings = ((.sightings // []) + $n)' <<<"$RUN")"
        save_run
        log "held: unrecorded labelled sandbox"
    done
    RUN="$keep"
}

delete_entry() {
    local i="$1" id op rc
    id="$(jq -r --argjson i "$i" '.entries[$i].id' <<<"$RUN")"
    now
    boat_cleanup_authority "$AUTH_PLAN" "$(jq -c .grant <<<"$RUN")" || { log "authority withdrawn before DELETE"; return; }
    set_entry "$i" '{"delete_intent":true}'
    api DELETE "/sandboxes/$id" "" "" "$id"
    rc=$?
    op="$(jq -r '.operation | select(.kind == "sandbox") | .id // empty' <<<"$API_BODY" 2>/dev/null)"
    if [ "$rc" != 0 ] || [ "$API_STATUS" != 202 ] || ! [[ "$op" =~ ^[A-Za-z0-9_-]+$ ]]; then hold_entry "$i" lost-operation; return; fi
    set_entry "$i" "$(jq -cn --arg o "$op" '{state: "deleting", operation: $o}')"
    clean_entry "$i"
}

clean_entry() {
    local i="$1" e id state op status usage row path inode count
    e="$(jq -c --argjson i "$i" '.entries[$i]' <<<"$RUN")"
    state="$(jq -r .state <<<"$e")"
    id="$(jq -r '.id // empty' <<<"$e")"
    [ -z "$id" ] || [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || { hold_entry "$i" malformed-id; return; }
    if [ "$state" = held ] && [ "$(jq -r .cause <<<"$e")" = operation-unproven ]; then
        set_entry "$i" '{"state":"deleting"}'
        state=deleting
    fi
    case "$state" in
        intent|awaiting)
            if [ "$(jq -r '.attempts | length' <<<"$e")" = 0 ]; then set_entry "$i" '{"state":"void"}'
            elif [ "$(jq -r .op <<<"$e")" != create ]; then hold_entry "$i" fork-source-gone
            elif [ $((BOAT_NOW + 60 + $(jq -r .ttl <<<"$e"))) -le "$(jq -r .cap_deadline <<<"$RUN")" ]; then
                [ "$state" = awaiting ] || set_entry "$i" '{"state":"awaiting"}'
            else hold_entry "$i" unresolved-intent; fi ;;
        live|archived|live-after-write-off)
            [ -z "$SUCC" ] || { hold_entry "$i" no-authority; return; }
            [ "$(jq -r '.delete_intent // false' <<<"$e")" = false ] || { hold_entry "$i" lost-operation; return; }
            api_read "/sandboxes/$id?include=environmentId,createdByApiKey" || return
            [ "$API_STATUS" = 200 ] || { hold_entry "$i" unreadable-sandbox; return; }
            jq -e --arg id "$id" --arg k "$(jq -r .key_id <<<"$RUN")" --arg run "$(jq -r .run_id <<<"$RUN")" --arg role "$(jq -r .role <<<"$e")" \
                '.sandbox | .id == $id and .createdByApiKey.id == $k and .labels["himmel-run"] == $run and .labels["himmel-role"] == $role' \
                <<<"$API_BODY" >/dev/null 2>&1 || { hold_entry "$i" identity-conflict; return; }
            delete_entry "$i" ;;
        deleting)
            op="$(jq -r '.operation // empty' <<<"$e")"
            [[ "$op" =~ ^[A-Za-z0-9_-]+$ ]] || { hold_entry "$i" lost-operation; return; }
            for _ in {1..30}; do
                api_read "/deletion-operations/$op" || return
                if [ "$API_STATUS" != 200 ] || ! jq -e --arg o "$op" --arg id "$id" '.operation | .id == $o and .kind == "sandbox" and .targetId == $id' \
                    <<<"$API_BODY" >/dev/null 2>&1; then hold_entry "$i" operation-unproven; return; fi
                status="$(jq -r .operation.status <<<"$API_BODY")"
                case "$status" in
                    completed) set_entry "$i" "$(jq -cn --argjson t "$BOAT_NOW" '{state: "deleted", deleted_at: $t}')"; clean_entry "$i"; return ;;
                    pending|processing|blocked) wait_for 2 ;;
                    *) hold_entry "$i" operation-unproven; return ;;
                esac
            done
            [ "$status" != blocked ] || hold_entry "$i" operation-unproven ;;
        deleted)
            if [ "$(jq -r '.written_off // false' <<<"$e")" = true ]; then finish_deleted "$i" ""; return; fi
            api GET "/sandboxes/$id/usage" || return
            usage="$(usage_of "$API_BODY")"
            [ "$API_STATUS" = 200 ] || usage=""
            finish_deleted "$i" "$usage"
            clean_entry "$i" ;;
        settling)
            path="$(jq -r .ledger.path "$(boat_account_record)")"
            inode="$(jq -r .ledger.inode "$(boat_account_record)")"
            row="$(jq -r .row <<<"$e")"
            id="$(jq -r .vm <<<"$row")"
            boat_ledger_ok "$path" "$inode" || { hold_entry "$i" ledger-drift; return; }
            count="$(jq -c --arg id "$id" 'select(.vm == $id)' "$path" | grep -c .)"
            case "$count" in
                0) printf '%s\n' "$row" >>"$path" || { hold_entry "$i" ledger-drift; return; } ;;
                1) [ "$(jq -c --arg id "$id" 'select(.vm == $id)' "$path")" = "$row" ] || { hold_entry "$i" ledger-conflict; return; } ;;
                *) hold_entry "$i" ledger-conflict; return ;;
            esac
            set_entry "$i" "$(jq -c '{state: (.intended // "settled")}' <<<"$e")" ;;
    esac
}

open_entries() { jq -r '.entries | to_entries[] | select(.value.state | IN("settled", "void", "written-off") | not) | .key' <<<"$RUN"; }

final_inventory() {
    PROBED=""
    [ -z "$SUCC" ] || successor_probe || return 6
    list_all "createdByApiKeyId=$(jq -r .key_id <<<"$RUN")" || { log "the sandbox list is unreadable"; return 6; }
    if [ -n "$PROBED" ] && ! jq -e --arg id "$PROBED" 'any(.[]; .id == $id)' <<<"$LIST" >/dev/null; then
        log "the successor list omits a sandbox it can read"
        return 6
    fi
    record_sightings
    RUN="$(cat "$BOAT_STATE/runs/$(jq -r .run_id <<<"$RUN").json")"
    ! obligations || { log "a cleanup obligation is unresolved"; return 6; }
    jq -e --argjson r "$RUN" '[$r.entries[].id // empty] as $ids
        | [($r.sightings // [])[] | select(.state == "not-ours") | .id] as $other
        | any(.[]; (.id | IN($ids[])) or (.labels["himmel-run"] == $r.run_id and (.id | IN($other[]) | not))) | not' <<<"$LIST" >/dev/null 2>&1 || { log "sandboxes of the run are still listed"; return 6; }
    RUN="$(jq -c '.inventory = "clear"' <<<"$RUN")"
    save_run
}

run_lock() {
    local rc
    himmel_flock -n "$1"
    rc=$?
    [ "$rc" -le 1 ] || log "the lock call for run $2 failed with exit code $rc; nobody is known to hold the run"
    return "$rc"
}
cleanup_lock() {
    local secs=600
    [ "$TEST" = 0 ] || secs="${HIMMEL_BOAT_LOCK_SECS:-600}"
    if [ "$PLAN" = paid100 ]; then boat_lock_wait "$secs" && now; else boat_lock; fi
}
grant_done() {
    local id
    [ "$PLAN" = paid100 ] || return 0
    id="$(jq -r --argjson i "$1" '.entries[$i] | select(.state | IN("held", "deleting") | not) | .idempotency_key' <<<"$RUN")"
    [ -z "$id" ] || boat_grant_done "$id" || return 0
}

BOUND=""
rebind_run_key() {
    local rk rid
    rk="$(jq -r .key_id <<<"$RUN")" rid="$(jq -r .run_id <<<"$RUN")"
    PLAN="$(jq -r .plan <<<"$RUN")"
    bind_key "$rk" || { log "no key for run $rid"; return 1; }
    [ "$KEY_NAME:$KEY_ID" != "$BOUND" ] || return 0
    identity || { log "run $rid cannot be read with its own key; it stays open"; return 1; }
    BOUND="$KEY_NAME:$KEY_ID"
}

cmd_cleanup() {
    local target="$1" mode="${2:-}" f run id open work=() remain=0 rc i fd run_plan first_bound unreadable="" lock_failed=""
    LOCKED=" "
    load_config
    run_plan="$PLAN"
    cleanup_lock || die 2 "account lock"
    boat_check_state || die 2 "state does not match the journal; run restore"
    for f in "$BOAT_STATE"/runs/*.json; do
        [ -f "$f" ] || continue
        run="$(cat "$f")"
        id="$(jq -r .run_id <<<"$run")"
        [ -z "$target" ] || [ "$id" = "$target" ] || continue
        RUN="$run"
        open="$(open_entries)"
        [ -n "$open" ] || [ "$(jq -r '.inventory // empty' <<<"$run")" != clear ] || obligations || continue
        remain=1
        exec {fd}>"$(dirname "$BOAT_STATE")/boat-run-$id.lock" || die 2 "run lock"
        run_lock "$fd" "$id" || { [ "$?" = 1 ] || lock_failed="$lock_failed $id"; continue; }
        LOCKED+="$id "
        boat_cleanup_authority "$(jq -r .plan <<<"$run")" "$(jq -c .grant <<<"$run")" && work+=("$id")
    done
    if ! witness; then
        [ "$remain" = 0 ] && die 3 "scan witness failed"
        die 6 "scan witness failed; entries stay held"
    fi
    if [ "${#work[@]}" = 0 ] && [ "$mode" != run ]; then
        [ "$remain" = 0 ] && die 2 "nothing to clean"
        [ -z "$lock_failed" ] || die 6 "the lock call failed for run(s)$lock_failed; nothing was cleaned"
        die 6 "entries in scope have no cleanup authority or a live owner"
    fi
    first_bound=""
    if [ "$mode" = run ]; then
        bind_oc1 || die 2 "oc1 names no key digest and id"
        identity
        rc=$?
        if [ "$rc" != 0 ]; then
            [ "$remain" = 0 ] && die "$rc" "account identity check failed"
            die 6 "account identity check failed ($rc); entries stay open"
        fi
        first_bound="$KEY_NAME:$KEY_ID"
    fi
    remain=0
    BOUND="$first_bound"
    for id in "${work[@]}"; do
        RUN="$(cat "$BOAT_STATE/runs/$id.json")"
        rebind_run_key || { remain=1; unreadable="$unreadable $id"; continue; }
        for i in $(open_entries); do
            now
            boat_cleanup_authority "$(jq -r .plan <<<"$RUN")" "$(jq -c .grant <<<"$RUN")" || continue
            AUTH_PLAN="$(jq -r .plan <<<"$RUN")"
            clean_entry "$i"
            AUTH_PLAN=""
        done
    done
    for f in "$BOAT_STATE"/runs/*.json; do
        [ -f "$f" ] || continue
        RUN="$(cat "$f")"
        id="$(jq -r .run_id <<<"$RUN")"
        [ -z "$target" ] || [ "$id" = "$target" ] || continue
        if [ -n "$(open_entries)" ]; then remain=1; continue; fi
        [ "$(jq -r '.inventory // empty' <<<"$RUN")" != clear ] || continue
        case " ${work[*]} " in
            *" $id "*)
                if rebind_run_key; then AUTH_PLAN="$(jq -r .plan <<<"$RUN")"; final_inventory || remain=1; AUTH_PLAN=""; else remain=1; unreadable="$unreadable $id"; fi ;;
            *) remain=1 ;;
        esac
    done
    [ -z "$lock_failed" ] || die 6 "the lock call failed for run(s)$lock_failed; not cleaned, and nothing was started"
    if [ "$mode" = run ]; then
        [ -z "$unreadable" ] || die 6 "no readable key for run(s)$unreadable; nothing was started"
        PLAN="$run_plan"
        bind_oc1 || die 2 "oc1 names no key digest and id"
        [ "$KEY_NAME:$KEY_ID" = "$first_bound" ] || identity || die 6 "account identity check failed after recovery"
        return 0
    fi
    [ "$remain" = 0 ] || die 6 "teardown incomplete or held"
    echo "clean"
}

LOG_FILE=""
log_event() {
    { printf '%s' "$2" | jq -c --arg s "$1" --argjson t "$BOAT_NOW" '{ts: ($t | todate), step: $s} + .' >>"$LOG_FILE"; } 2>/dev/null ||
        die 5 "the run log write failed"
}

reload_run() { RUN="$(cat "$BOAT_STATE/runs/$RUN_ID.json")"; }

teardown_own() {
    local i rc=0
    OWN_RUN=""
    cleanup_lock || return 1
    now
    reload_run
    for i in $(open_entries); do
        boat_cleanup_authority "$PLAN" "$(jq -c .grant <<<"$RUN")" || break
        AUTH_PLAN="$PLAN"
        clean_entry "$i"
        AUTH_PLAN=""
    done
    if [ -n "$(open_entries)" ]; then rc=1; log "teardown incomplete or held"
    elif [ "$(jq -r '.inventory // empty' <<<"$RUN")" != clear ]; then
        AUTH_PLAN="$PLAN"
        final_inventory || rc=1
        AUTH_PLAN=""
    fi
    boat_unlock
    return "$rc"
}

dispatch() {
    local i="$1" e op idem ttl source path try aid read_at reason rc code id end
    for try in 1 2 3; do
        boat_lock || return 5
        now
        e="$(jq -c --argjson i "$i" '.entries[$i]' <<<"$RUN")"
        op="$(jq -r .op <<<"$e")" idem="$(jq -r .idempotency_key <<<"$e")" ttl="$(jq -r .ttl <<<"$e")" source="$(jq -r '.source // ""' <<<"$e")"
        path=/sandboxes
        [ "$op" = create ] || path="/sandboxes/$source/fork"
        if reason="$(boat_start_gates_missing "$PLAN")"; then boat_unlock; log "gate $reason is not yes"; return 2; fi
        [ "$(boat_digest "$(jq -r .body <<<"$e")")" = "$(jq -r .body_sha256 <<<"$e")" ] || { hold_entry "$i" unresolved-intent; boat_unlock; return 5; }
        if [ "$PLAN" = paid100 ]; then end=$((BOAT_NOW + 60 + ttl))
        else end="$(boat_epoch "$(jq -r 'if .sandboxPlanKey == "trial" then .subscriptionTrialEndsAt else .subscriptionCurrentPeriodEnd end // ""' <<<"$LIMITS")")" || end=0; fi
        if [ $((BOAT_NOW + 60 + ttl)) -gt "$(jq -r .cap_deadline <<<"$RUN")" ] || [ $((BOAT_NOW + 60 + ttl)) -gt "$end" ] ||
            [ $((BOAT_NOW + 60)) -gt "$(jq -r --argjson n $((BOAT_NOW + 86400)) '.idem_deadline // $n' <<<"$e")" ]; then
            if [ "$(jq -r '.attempts | length' <<<"$e")" = 0 ]; then set_entry "$i" '{"state":"void"}'; else hold_entry "$i" unresolved-intent; fi
            boat_unlock; log "the TTL no longer fits"; return 4
        fi
        api GET /limits || { boat_unlock; return 5; }
        [ "$API_STATUS" = 200 ] || { boat_unlock; return 5; }
        LIMITS="$API_BODY" read_at="$BOAT_NOW"
        reason="$(boat_admission "$PLAN" "$LIMITS" "$read_at" "$(jq -c .reservation <<<"$e")" "$OVERRIDE" \
            "$(jq -c --arg r "$(jq -r .run_id <<<"$RUN")" '{run_id: $r, run: .run_budget_usd, month: .month_budget_usd}' "$CONFIG")" "$idem")"
        rc=$?
        if [ "$rc" = 0 ] && ! boat_ledger_ok "$(jq -r .ledger.path "$(boat_account_record)")" "$(jq -r .ledger.inode "$(boat_account_record)")"; then
            reason=ledger-drift rc=4
        fi
        if [ "$rc" = 0 ] && [ "$PLAN" = paid100 ]; then
            now
            if reason="$(boat_start_gates_missing "$PLAN")"; then boat_unlock; log "gate $reason is not yes"; return 2; fi
            reason="$(boat_grant start "$LIMITS" $((60 + ttl)) "$idem")"
            rc=$?
            [ "$rc" != 5 ] || { boat_unlock; log "$reason"; return 2; }
        fi
        if [ "$rc" != 0 ]; then
            [ "$(jq -r '.attempts | length' <<<"$e")" != 0 ] || set_entry "$i" '{"state":"void"}'
            boat_unlock
            REFUSAL="$reason"; log "admission refused: $reason"
            log_event refused "$(jq -cn --arg r "$reason" --arg role "$(jq -r .role <<<"$e")" '{reason: $r, role: $role}')"
            return 4
        fi
        aid="$idem#$BOAT_NOW-$try"
        boat_start_record "$aid" 60 || die 5 "the journal write failed"
        set_entry "$i" "$(jq -cn --argjson e "$e" --argjson t "$BOAT_NOW" '{state: "intent", attempts: ($e.attempts + [{send_at: $t}]), idem_deadline: ($e.idem_deadline // ($t + 86400))}')"
        NORETRY=1 api POST "$path" "$(jq -r .body <<<"$e")" "$idem"
        rc=$?
        NORETRY=""
        now
        code="$(jq -r '.error.code // empty' <<<"$API_BODY" 2>/dev/null)"
        id="$(jq -r '.sandbox.id // empty' <<<"$API_BODY" 2>/dev/null)"
        case "$rc:$API_STATUS" in
            0:202)
                if [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]]; then
                    boat_start_result "$aid" ok
                    set_entry "$i" "$(jq -cn --arg x "$id" '{state: "live", id: $x}')"
                    boat_unlock
                    return 0
                fi ;;
            0:409)
                case "$code" in
                    sandbox_restoring|idempotency_in_progress) boat_unlock; wait_for 5; continue ;;
                    *) hold_entry "$i" unresolved-intent; boat_unlock; return 5 ;;
                esac ;;
            0:4[0-9][0-9])
                boat_start_result "$aid" refused
                if [ "$(jq -r --argjson i "$i" '.entries[$i].attempts | length' <<<"$RUN")" -gt 1 ]; then hold_entry "$i" unresolved-intent; boat_unlock; return 5; fi
                set_entry "$i" '{"state":"void"}'
                boat_unlock
                grant_done "$i"
                [[ "$code" =~ ^[a-z][a-z0-9_]{0,63}$ ]] && ! boat_key_shaped "$code" || code="no readable code"
                log "the start was refused: HTTP $API_STATUS ($code)"
                case "$API_STATUS" in 402|429) return 4 ;; *) return 5 ;; esac ;;
        esac
        boat_unlock
        log "no usable reply to a start"
    done
    return 5
}

die_own() {
    local missing
    if missing="$(boat_start_gates_missing "$PLAN")"; then die 2 "gate $missing is not yes"; fi
    die 4 "$1"
}

new_entry() {
    local op="$1" role="$2" job="$3" ttl="$4" source="${5:-}" idem body price
    price="$(boat_price "$PLAN")" || die_own "$price"
    idem="$RUN_ID-$role-${job:-0}"
    body="$(jq -cnS --arg op "$op" --arg idem "$idem" --arg run "$RUN_ID" --arg role "$role" --arg job "$job" --argjson ttl "$ttl" '
        {type: "small", ttlSeconds: $ttl,
         labels: ({"himmel-run": $run, "himmel-role": $role, "himmel-req": $idem} + (if $job == "" then {} else {"himmel-job": $job} end))}
        + {
            noEnv: true
        }
        + (if $op == "create" then {environment: "himmel-poc"} else {} end)')" || die 5 "request body"
    boat_lock || die 5 "account lock"
    NEW="$(jq -r '.entries | length' <<<"$RUN")"
    RUN="$(jq -c --arg op "$op" --arg role "$role" --arg idem "$idem" --arg body "$body" --arg sha "$(boat_digest "$body")" --arg src "$source" \
        --argjson ttl "$ttl" --argjson r "$(boat_reservation "$ttl" "$(boat_size_factor small)" "$price")" \
        '.entries += [{op: $op, role: $role, state: "intent", ttl: $ttl, idempotency_key: $idem, body: $body, body_sha256: $sha, source: $src, attempts: [], reservation: $r}]' <<<"$RUN")"
    save_run
    boat_unlock
}

entry_id() { jq -r --argjson i "$1" '.entries[$i].id' <<<"$RUN"; }

drop_fresh() {
    cleanup_lock || return
    AUTH_PLAN="$PLAN"
    delete_entry "$1"
    AUTH_PLAN=""
    boat_unlock
}

check_sandbox() {
    local i="$1" id deadline state="" bad=""
    id="$(entry_id "$i")"
    now
    deadline=$((BOAT_NOW + 180))
    while :; do
        api GET "/sandboxes/$id?include=environmentId,createdByApiKey" || break
        [ "$API_STATUS" = 200 ] || break
        state="$(jq -r '.sandbox.state // ""' <<<"$API_BODY" 2>/dev/null)"
        ! jq -e '.sandbox.hydrated == false' <<<"$API_BODY" >/dev/null 2>&1 || case "$state" in ready|idle) state=hydrating ;; esac
        case "$state" in
            ready|idle)
                bad="$(jq -r --argjson e "$(jq -c --argjson i "$i" '.entries[$i]' <<<"$RUN")" --argjson o "$OC1" --arg k "$KEY_ID" '
                    .sandbox | [
                        (select(.id != $e.id) | "id"),
                        (select(.holdsCreatorLogins != false) | "holdsCreatorLogins"),
                        (select(.environment != "himmel-poc") | "environment"),
                        (select(.environmentId == null or .environmentId != $o.environment_id) | "environmentId"),
                        (select(.environmentVersion == null or .environmentVersion != $o.environment_version) | "environmentVersion"),
                        (select(.createdByApiKey.id != $k) | "createdByApiKey"),
                        (select(.type != "small") | "type"),
                        (select(.labels != ($e.body | fromjson | .labels)) | "labels"),
                        (select(((.ttlSeconds | type) == "number" and .ttlSeconds > 0 and .ttlSeconds == (.ttlSeconds | floor) and .ttlSeconds <= $e.ttl) | not) | "ttlSeconds")
                    ] | if length == 0 then "none" else join(",") end' <<<"$API_BODY" 2>/dev/null)" || bad=unreadable
                [ "$bad" != none ] || { grant_done "$i"; return 0; }
                break ;;
            init|provisioning|provisioned|cloning|forking|hydrating) ;;
            *) break ;;
        esac
        [ "$BOAT_NOW" -lt "$deadline" ] || break
        wait_for 5
    done
    [[ "$state" =~ ^[a-z_]{1,32}$ ]] && ! boat_key_shaped "$state" || state=unreadable
    log "a sandbox check failed: HTTP $API_STATUS, state $state, mismatched fields: ${bad:-not compared}"
    drop_fresh "$i"
    grant_done "$i"
    return 5
}

NEEDLES=""
may_command() {
    local missing
    boat_lock || return 5
    now
    if missing="$(boat_start_gates_missing "$PLAN")"; then boat_unlock; log "gate $missing is not yes"; return 2; fi
}

send_command() {
    local id="$1" command="$2" timeout="$3" stdin="${4:-}" body try code
    body="$(printf '%s' "$stdin" | jq -Rsc --arg c "$command" --argjson t "$timeout" '{command: $c, timeoutSeconds: $t} + (if . == "" then {} else {stdin: .} end)')" || return 5
    for try in 1 2 3; do
        may_command || return
        BOAT_UNLOCK_FD=9 NORETRY=1 BOAT_API_TIMEOUT=$((timeout + 30)) api POST "/sandboxes/$id/commands" "$body" || { boat_unlock; return 5; }
        boat_unlock
        code="$(jq -r '.error.code // empty' <<<"$API_BODY" 2>/dev/null)"
        case "$API_STATUS:$code" in
            409:sandbox_restoring|409:boat_starting) [ "$try" = 3 ] || wait_for 5 ;;
            *) break ;;
        esac
    done
    [ "$API_STATUS" = 200 ] || return 5
    printf '%s' "$API_BODY" | BOAT_SCAN_NEEDLES="$NEEDLES" node "$HERE/scan-stream.mjs" response
}

guest() {
    local i="$1" name="$2" command="$3" timeout="${4:-60}" out rc
    out="$(send_command "$(entry_id "$i")" "$command" "$timeout")"
    rc=$?
    [ "$rc" = 0 ] || { log "the $name command failed"; return "$rc"; }
    log_event "$name" "$(jq -c --arg id "$(entry_id "$i")" '{id: $id} + .' <<<"$out")"
    GUEST_OUT="$(jq -r .stdout <<<"$out")"
    [ "$(jq -r .exitCode <<<"$out")" = 0 ] || { log "the $name command exited non-zero"; return 5; }
}

inventory_of() {
    guest "$1" inventory "$(boat_guest_command inventory)" || return
    NAMES="$(boat_inventory_names "$GUEST_OUT")" || { log "the sandbox inventory is unsafe"; drop_fresh "$1"; return 5; }
}

golden() {
    local url reason id stop deadline rc
    new_entry create golden "" 3600
    G="$NEW"
    dispatch "$G" || return
    check_sandbox "$G" || return
    inventory_of "$G" || return
    GOLDEN_NAMES="$NAMES"
    if [ "$TEST" = 1 ]; then url=https://example.invalid/himmel.git
    else url="$(cd "$REPO_ROOT" && . scripts/lib/forge.sh && forge_repo_nwo "$REPO_ROOT")" || return 5
        url="https://github.com/$url.git"; fi
    guest "$G" recipe "$(boat_guest_command recipe "$(cfg .run_commit)" "$url" "$HERE/golden-recipe.sh")" 600 || return
    log_event manifest "$(jq -cn --arg s "$(boat_digest "$GUEST_OUT")" '{golden_sha256: $s}')"
    guest "$G" preflight "$(boat_guest_command preflight)" 300 || return
    reason="$(boat_preflight_reason "$GUEST_OUT" "$(cfg .run_commit)" "$(cfg .poc_suites_sha256)" "$(cfg .model_case_sha256)" "$INPUTS/poc-suites.txt")" ||
        { log "golden preflight failed: $reason"; return 5; }
    id="$(entry_id "$G")"
    api GET "/sandboxes/$id/network" || return 5
    log_event network "$(jq -cn --argjson s "$API_STATUS" '{status: $s}')"
    may_command || return
    api POST "/sandboxes/$id/stop"
    rc=$?
    boat_unlock
    [ "$rc" = 0 ] || return 5
    case "$API_STATUS" in 200|202) ;; *) return 5 ;; esac
    stop="$(jq -r '.operation.id // .stop.id // .sandbox.stop.id // empty' <<<"$API_BODY")"
    [[ "$stop" =~ ^[A-Za-z0-9_-]+$ ]] || return 5
    now
    deadline=$((BOAT_NOW + 300))
    while :; do
        api GET "/sandboxes/$id/stops/$stop" || return 5
        [ "$API_STATUS" = 200 ] || return 5
        case "$(jq -r '.stop.status // ""' <<<"$API_BODY")" in
            completed) break ;;
            pending|failing) ;;
            *) log "the golden stop did not complete"; return 5 ;;
        esac
        [ "$BOAT_NOW" -lt "$deadline" ] || { log "the golden stop timed out"; return 5; }
        wait_for 10
    done
    api GET "/sandboxes/$id" || return 5
    jq -e '.sandbox | (.state | IN("archived", "stopped")) and .snapshotAvailable == true' <<<"$API_BODY" >/dev/null 2>&1 || return 5
    boat_lock || return 5
    set_entry "$G" '{"state":"archived"}'
    boat_unlock
}

fork_job() {
    new_entry fork job "$1" 1800 "$(entry_id "$G")"
    dispatch "$NEW" || return
    check_sandbox "$NEW" || return
    inventory_of "$NEW" || return
    [ "$NAMES" = "$GOLDEN_NAMES" ] || { log "the fork's variable names differ from the golden's"; drop_fresh "$NEW"; return 5; }
}

clean_jobs() {
    local i
    cleanup_lock || return 5
    AUTH_PLAN="$PLAN"
    for i in "$@"; do clean_entry "$i"; done
    AUTH_PLAN=""
    boat_unlock
    for i in "$@"; do
        [ "$(jq -r --argjson i "$i" '.entries[$i].state' <<<"$RUN")" = settled ] || return 6
    done
}

shards() {
    local n="$#" k=0 i fd fds=() shards="[]" one rc
    for i in "$@"; do
        k=$((k + 1))
        exec {fd}< <(
            now; start="$BOAT_NOW"
            out="$(send_command "$(entry_id "$i")" "$(boat_guest_command shard "$k" "$n")" 600)" || { [ $? != 2 ] || echo refused; exit; }
            now
            jq -c --argjson s "$start" --argjson e "$BOAT_NOW" '. + {start: $s, end: $e}' <<<"$out"
        )
        fds+=("$fd")
    done
    k=0
    for fd in "${fds[@]}"; do
        k=$((k + 1))
        one="$(cat <&"$fd")"
        exec {fd}<&-
        [ "$one" != refused ] || { rc=2; continue; }
        [ -n "$one" ] || { log "shard $k/$n returned nothing releasable"; rc=3; continue; }
        log_event "shard-$k/$n" "$one"
        shards="$(jq -cs '.[0] + [.[1]]' <(printf '%s' "$shards") <(printf '%s' "$one"))"
    done
    [ -z "${rc:-}" ] || return "$rc"
    boat_wave_ok "$INPUTS/poc-suites.txt" "$shards" || { log "wave of $n failed shard acceptance"; return 5; }
    log_event wave "$(jq -cn --argjson n "$n" '{shards: $n, result: "accepted"}')"
}

addresses_of() {
    local id
    id="$(entry_id "$1")"
    api GET "/sandboxes/$id?include=ipv6" || return 5
    ADDRS="$(jq -r --arg id "$id" '.sandbox | select(.id == $id) | [.ip, .ipv6] | map(strings) | unique[]' <<<"$API_BODY" 2>/dev/null |
        grep -E '^(([0-9]{1,3}\.){3}[0-9]{1,3}|[0-9a-fA-F]*:[0-9a-fA-F:]+)$')" || ADDRS=""
}

probes() {
    local a="$1" b="$2" i own peer ma="$RUN_ID-A" mb="$RUN_ID-B" addr target
    guest "$a" mark-write "$(boat_guest_command mark-write "$ma")" || return
    guest "$b" mark-write "$(boat_guest_command mark-write "$mb")" || return
    for i in "$a:$ma:$mb" "$b:$mb:$ma"; do
        IFS=: read -r i own peer <<<"$i"
        guest "$i" mark-read "$(boat_guest_command mark-read "$own" "$peer")" || return
        [ "$GUEST_OUT" = $'own-present\npeer-absent' ] || { log "disk markers crossed or were lost"; return 5; }
    done
    guest "$a" e1-serve "$(boat_guest_command e1-serve "himmel-e1-$ma")" || return
    guest "$b" e1-serve "$(boat_guest_command e1-serve "himmel-e1-$mb")" || return
    for i in "$a:$b:$ma:$mb" "$b:$a:$mb:$ma"; do
        IFS=: read -r i peer own addr <<<"$i"
        addresses_of "$peer" || return
        [ -n "$ADDRS" ] || log_event e1 '{"result": "inconclusive", "reason": "no-address"}'
        for target in $ADDRS; do
            guest "$i" e1-fetch "$(boat_guest_command e1-fetch "himmel-e1-$own" "himmel-e1-$addr" "$target")" || return
        done
    done
    guest "$a" e2 "$(boat_guest_command e2)" || return
    guest "$a" e3 "$(boat_guest_command e3)" || return
}

wait_minute() {
    local tries=0 pool used
    while :; do
        pool="$(boat_pool_starts)" || { log "cannot read pool starts"; return 4; }
        used="$(jq -s --argjson now "$BOAT_NOW" --argjson pool "$pool" \
            '[.[] | .send_at + .timeout] + $pool | map(select($now - . < 60)) | length' "$BOAT_STATE/starts.jsonl")" || return 4
        [ "$used" -gt "$1" ] || return 0
        tries=$((tries + 1))
        [ "$tries" -le 13 ] || { log "the minute window did not clear"; return 4; }
        wait_for 10
    done
}

guard_proof() {
    local k rc jobs=()
    wait_minute 0 || return
    OVERRIDE="$(jq -c '. + {minute: 2}' <<<"$OVERRIDE")"
    for k in 1 2; do
        fork_job "proof-$k" || return 5
        jobs+=("$NEW")
    done
    new_entry fork job proof-3 1800 "$(entry_id "$G")"
    REFUSAL=""
    dispatch "$NEW"
    rc=$?
    [ "$rc" = 4 ] && [ "$REFUSAL" = local-window-minute ] && [ "$(jq -r --argjson i "$NEW" '.entries[$i].attempts | length' <<<"$RUN")" = 0 ] ||
        { log "the local guard did not refuse the third start"; return 5; }
    log_event guard-proof '{"result": "guard-refused-as-expected"}'
    clean_jobs "${jobs[@]}"
}

resolve_intents() {
    local f id i fd
    for f in "$BOAT_STATE"/runs/*.json; do
        [ -f "$f" ] || continue
        RUN="$(cat "$f")"
        RUN_ID="$(jq -r .run_id <<<"$RUN")"
        for i in $(jq -r '.entries | to_entries[] | select(.value.state == "awaiting" and .value.op == "create") | .key' <<<"$RUN"); do
            if [ "$(jq -r '.plan // empty' <<<"$RUN")" != "$PLAN" ]; then
                log "an awaiting create in run $RUN_ID belongs to plan $(jq -r '.plan // "none"' <<<"$RUN"), not $PLAN; it is not replayed"
                continue
            fi
            exec {fd}>"$(dirname "$BOAT_STATE")/boat-run-$RUN_ID.lock" || die 2 "run lock"
            [[ "$LOCKED" == *" $RUN_ID "* ]] || run_lock "$fd" "$RUN_ID" || {
                [ "$?" = 1 ] || die 6 "the awaiting create of run $RUN_ID is not replayed"
                continue
            }
            dispatch "$i" || die 6 "an awaiting create intent is unresolved"
            cleanup_lock || die 6 "account lock"
            set_entry "$i" '{"resolved_by_replay":true}'
            AUTH_PLAN="$PLAN"
            clean_entry "$i"
            [ -n "$(open_entries)" ] || final_inventory || die 6 "a resolved run is not clear"
            AUTH_PLAN=""
            boat_unlock
            grant_done "$i"
        done
    done
}

blocked_by_earlier_runs() {
    local f
    for f in "$BOAT_STATE"/runs/*.json; do
        [ -f "$f" ] || continue
        jq -e 'any(.entries[]; .state == "held" or .state == "awaiting" or .obligation == true)
            or ((.entries | all(.state | IN("settled", "void", "written-off"))) and .inventory != "clear")' "$f" >/dev/null && return 0
    done
    return 1
}

cmd_run() {
    local plan="" waves="" billed=0 guard=0 model=0 missing cap rc k n opt="" fd first=1 jobs most
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --plan) plan="${2:-}"; shift 2 || die 2 "missing option value" ;;
            --waves) waves="${2:-}"; shift 2 || die 2 "missing option value" ;;
            --log) LOG_FILE="${2:-}"; shift 2 || die 2 "missing option value" ;;
            --billed) billed=1; shift ;;
            --model-check) model=1; shift ;;
            --guard-proof) guard=1; shift ;;
            *) die 2 "unknown argument" ;;
        esac
    done
    [[ "$waves" =~ ^[1-6](,[1-6])*$ ]] && [ -n "$LOG_FILE" ] || die 2 "usage: run --plan trial|paid20|paid100 --waves n[,n] --billed [--model-check] [--guard-proof] --log <file>"
    [ "$guard" = 0 ] || [ "$plan" = paid20 ] || die 2 "--guard-proof requires --plan paid20; nothing was started"
    load_config
    [ "$plan" = "$PLAN" ] || die 2 "the run config names another plan"
    [ -z "$(tr ',' '\n' <<<"$waves" | sort | uniq -d)" ] || die 2 "a wave width may appear once"
    [ "$PLAN" != trial ] || [[ ! "$waves" =~ [3-6] ]] || die 2 "a trial wave is at most 2 wide"
    if [ "$billed" = 1 ]; then opt=flag; elif [ "${HIMMEL_BILLED_OK:-}" = 1 ]; then opt="env"; fi
    [ -n "$opt" ] || die 2 "a run needs --billed or HIMMEL_BILLED_OK=1"
    check_inputs
    if missing="$(boat_start_gates_missing "$PLAN")"; then missing="gate $missing is not yes"
    elif environment_attested; then missing=""
    else missing="$NO_ENVIRONMENT"; fi
    if [ -n "$missing" ]; then
        boat_lock || die 2 "account lock"
        blocked_by_earlier_runs && die 6 "$missing; entries stay held"
        die 2 "$missing"
    fi
    (set -C; : >"$LOG_FILE") 2>/dev/null || die 2 "the run log must be a new file"
    scratch
    cmd_cleanup "" run
    case "$PLAN" in trial) cap=7200 ;; *) cap=10800 ;; esac
    boat_start_predicates "$PLAN" "$LIMITS" "$OC1" "$cap" || die $? "start-only check failed"
    OVERRIDE="$(jq -c '.override // {}' "$CONFIG")"
    boat_unlock
    resolve_intents
    boat_lock || die 2 "account lock"
    now
    blocked_by_earlier_runs && die 6 "an earlier run holds an entry; no new start"
    RUN_ID="r$BOAT_NOW-$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')"
    exec {fd}>"$(dirname "$BOAT_STATE")/boat-run-$RUN_ID.lock" || die 2 "run lock"
    himmel_flock -n "$fd" || die 2 "run lock"
    RUN="$(jq -cn --arg r "$RUN_ID" --arg p "$PLAN" --arg a "$BOAT_ACCOUNT" --arg k "$KEY_ID" --arg s "$KEY_SHA" --arg o "$opt" \
        --argjson d $((BOAT_NOW + cap)) --argjson surv "$(boat_gate_latest oc4 "$(boat_plan_filter "$PLAN")" | jq '.cleanup_survives_withdrawal == true')" \
        '{run_id: $r, plan: $p, account_id: $a, key_id: $k, cap_deadline: $d, opt_in: $o, entries: [],
          grant: {account_id: $a, run_id: $r, plan: $p, key_sha256: $s, cleanup_survives_withdrawal: $surv}}')"
    save_run
    boat_unlock
    OWN_RUN="$RUN_ID"
    log_event start "$(jq -cn --arg r "$RUN_ID" --arg p "$PLAN" '{run_id: $r, plan: $p}')"
    golden || die $? "the golden sandbox failed"
    for n in ${waves//,/ }; do
        [ "$first" = 1 ] || { most="$(boat_plan_limits "$PLAN" "$(boat_limits_key "$PLAN")" 2>/dev/null)" || die_own "$most"; most="$(boat_minute_cap "$PLAN" "$most" "$LIMITS")" || die 4 "the minute limit cannot be read"; wait_minute $((most - n)) || die 4 "no room in the minute window"; }
        jobs=()
        for ((k = 1; k <= n; k++)); do
            fork_job "w$n-$k" || die $? "fork failed"
            jobs+=("$NEW")
        done
        shards "${jobs[@]}" || { rc=$?; die "$rc" "wave of $n failed"; }
        if [ "$first" = 1 ] && [ "$n" = 2 ]; then probes "${jobs[@]}" || die $? "probes failed"; fi
        if [ "$first" = 1 ] && [ "$model" = 1 ]; then
            [ "${#jobs[@]}" = 1 ] || clean_jobs "${jobs[@]:0:${#jobs[@]}-1}" || die 6 "wave cleanup is incomplete"
            model_check "${jobs[-1]}" || die $? "the model check failed"
            clean_jobs "${jobs[-1]}" || die 6 "wave cleanup is incomplete"
        else
            clean_jobs "${jobs[@]}" || die 6 "wave cleanup is incomplete"
        fi
        first=0
    done
    [ "$guard" = 0 ] || guard_proof || die $? "guard proof failed"
    teardown_own || die 6 "teardown incomplete or held"
    log_event "done" "$(jq -cn --arg r "$RUN_ID" '{run_id: $r}')"
    echo "run $RUN_ID complete"
}

load_run() {
    RUN="$(cat "$BOAT_STATE/runs/$1.json" 2>/dev/null)" || die 2 "no such run"
    local fd
    exec {fd}>"$(dirname "$BOAT_STATE")/boat-run-$1.lock" || die 2 "run lock"
    himmel_flock -n "$fd" || die 2 "the run lock is held by a live owner"
}

cmd_release() {
    local file="${1:-}" rec latest run entry sighting cause outcome e id actual src proof_id idem due
    [ -f "$file" ] || die 2 "usage: release --record <file>"
    load_config
    boat_lock || die 2 "account lock"
    boat_check_state || die 2 "state does not match the journal; run restore"
    rec="$(jq -ce 'select(type == "object" and .gate == "release")' "$file" 2>/dev/null)" || die 2 "not a release record"
    run="$(jq -r '.run_id // ""' <<<"$rec")"
    [[ "$run" =~ ^[A-Za-z0-9-]+$ ]] || die 2 "the record names no run"
    entry="$(jq -r '.entry // ""' <<<"$rec")"
    sighting="$(jq -r '.sighting // ""' <<<"$rec")"
    if [ -n "$sighting" ]; then latest="$(boat_gate_latest release ".run_id == \"$run\" and .sighting == $(jq -c .sighting <<<"$rec")")"
    else
        [[ "$entry" =~ ^[0-9]+$ ]] || die 2 "the record names no entry"
        latest="$(boat_gate_latest release ".run_id == \"$run\" and .entry == $entry")"
    fi
    [ -n "$latest" ] && [ "$(jq -cS 'del(.epoch)' <<<"$latest")" = "$(jq -cS . <<<"$rec")" ] || die 2 "not the latest valid record for this entry"
    [ "$(jq -r .decision <<<"$rec")" = yes ] || die 2 "the record is not yes"
    load_run "$run"
    cause="$(jq -r '.cause // ""' <<<"$rec")"
    outcome="$(jq -r '.outcome // ""' <<<"$rec")"
    src="$(jq -r 'if (.proof.ref // "") == "" then "" else (.proof.source // "") end' <<<"$rec")"
    proof_id="$(jq -r '.proof.id // ""' <<<"$rec")"
    if [ -n "$sighting" ]; then
        [ "$cause:$outcome" = unrecorded:not-ours ] || die 2 "that outcome does not fit the cause"
        jq -e --arg s "$sighting" 'any((.sightings // [])[]; .id == $s and .state == "held")' <<<"$RUN" >/dev/null || die 2 "no such held sighting"
        RUN="$(jq -c --arg s "$sighting" '.sightings |= map(if .id == $s then .state = "not-ours" else . end)' <<<"$RUN")"
        save_run
        echo released
        return
    fi
    e="$(jq -ce --argjson i "$entry" '.entries[$i] // empty' <<<"$RUN")" || die 2 "no such entry"
    id="$(jq -r '.id // ""' <<<"$e")"
    idem="$(jq -r '.idempotency_key // ""' <<<"$e")"
    actual="$(jq -r 'if .obligation == true and .state == "written-off" then "obligation"
        elif .state == "held" then .cause
        elif (.state == "live" or .state == "archived") and .delete_intent != true then "no-authority"
        else "" end' <<<"$e")"
    [ -n "$actual" ] && [ "$cause" = "$actual" ] || die 2 "the entry is not held for that cause"
    proof_time() { jq -cn --argjson t "$(boat_epoch "$(jq -r .date <<<"$rec")")" '{deleted_at: $t}'; }
    need() { [ "$src" = "$1" ] && [ -n "$2" ] && [ "$3" = "$2" ] || die 2 "missing or wrong proof"; }
    unlinked_id() {
        [[ "$proof_id" =~ ^[A-Za-z0-9_-]+$ ]] || die 2 "missing or wrong proof"
        ! cat "$BOAT_STATE"/runs/*.json | jq -es --arg x "$proof_id" 'any(.[].entries[]; .id == $x)' >/dev/null || die 2 "another record holds that id"
    }
    case "$cause:$outcome" in
        no-authority:deleted|identity-conflict:deleted|unreadable-sandbox:deleted)
            need dashboard "$id" "$proof_id"; set_entry "$entry" "$(proof_time)"; finish_deleted "$entry" "" ;;
        identity-conflict:delete-recorded|unreadable-sandbox:delete-recorded)
            set_entry "$entry" "$(jq -c '{state: (if .written_off then "live-after-write-off" else "live" end)}' <<<"$e")" ;;
        operation-unproven:deleted|lost-operation:deleted)
            need support "$id" "$proof_id"; set_entry "$entry" "$(proof_time)"; finish_deleted "$entry" "" ;;
        lost-operation:delete-recorded)
            need support "$id" "$proof_id"
            set_entry "$entry" "$(jq -c '{state: (if .written_off then "live-after-write-off" else "live" end), delete_intent: false}' <<<"$e")" ;;
        unresolved-intent:linked|fork-source-gone:linked)
            need support "$idem" "$(jq -r '.proof.idempotency_key // ""' <<<"$rec")"; unlinked_id
            set_entry "$entry" "$(jq -cn --arg x "$proof_id" '{state: "live", id: $x}')" ;;
        unresolved-intent:void|fork-source-gone:void)
            need support "$idem" "$(jq -r '.proof.idempotency_key // ""' <<<"$rec")"
            set_entry "$entry" '{"state":"void"}' ;;
        unresolved-intent:written-off|fork-source-gone:written-off|lost-operation:written-off)
            due="$(jq -r '([.attempts[].send_at] | max) + 86400 + .ttl' <<<"$e" 2>/dev/null)"
            [[ "$due" =~ ^[0-9]+$ ]] && [ "$BOAT_NOW" -ge "$due" ] || die 2 "too early to write off"
            book_entry "$entry" "" '{"intended":"written-off","written_off":true,"obligation":true}' ;;
        ledger-drift:ledger-fixed|ledger-conflict:ledger-fixed)
            jq -e '.row' <<<"$e" >/dev/null || die 2 "the entry holds no booking"
            set_entry "$entry" '{"state":"settling"}' ;;
        obligation:obligation-deleted|obligation:obligation-noncreated)
            if [ "$outcome" = obligation-deleted ] && [ -n "$id" ]; then need support "$id" "$proof_id"
            else need support "$idem" "$(jq -r '.proof.idempotency_key // ""' <<<"$rec")"; fi
            set_entry "$entry" '{"obligation":false}' ;;
        obligation:obligation-linked)
            [ -z "$id" ] || die 2 "the entry already has an id"
            need support "$idem" "$(jq -r '.proof.idempotency_key // ""' <<<"$rec")"; unlinked_id
            set_entry "$entry" "$(jq -cn --arg x "$proof_id" '{state: "live-after-write-off", id: $x}')" ;;
        obligation:obligation-not-accepted)
            need support "$id" "$proof_id"
            set_entry "$entry" '{"state":"live-after-write-off","delete_intent":false}' ;;
        *) die 2 "that outcome does not fit the cause" ;;
    esac
    [ "$(jq -r --argjson i "$entry" '.entries[$i].state' <<<"$RUN")" != settling ] || clean_entry "$entry"
    case "$(jq -r --argjson i "$entry" '.entries[$i].state' <<<"$RUN")" in
        held) die 6 "the entry is still held" ;;
        *) echo released ;;
    esac
}

cmd_reconcile() {
    local id="$1" rec ids x usage failed=0 rc
    load_config
    boat_lock || die 2 "account lock"
    boat_check_state || die 2 "state does not match the journal; run restore"
    load_run "$id"
    [ -z "$(open_entries)" ] || die 2 "the run has entries that are not terminal"
    PLAN="$(jq -r .plan <<<"$RUN")"
    rec="$(boat_gate_latest reconcile ".scope.run == \"$id\"")"
    if [ -n "$rec" ] && [ "$(jq -r '.refused // .decision' <<<"$rec")" = yes ]; then
        RUN="$(jq -c '.terminal_read = "operator"' <<<"$RUN")"
        save_run
        echo reconciled
        return
    fi
    witness || die 3 "scan witness failed"
    bind_key "$(jq -r .key_id <<<"$RUN")" || die 2 "oc1 names no key digest and id"
    boat_cleanup_authority "$PLAN" "$(jq -c .grant <<<"$RUN")" || die 2 "no terminal-read authority"
    identity
    rc=$?
    [ "$rc" = 0 ] || die "$rc" "account identity check failed"
    AUTH_PLAN="$PLAN"
    [ "$(jq -r '.inventory // empty' <<<"$RUN")" = clear ] || final_inventory || failed=1
    ids="$(jq -r '.entries[].id // empty' <<<"$RUN")"
    for x in $ids; do
        [[ "$x" =~ ^[A-Za-z0-9_-]+$ ]] || { failed=1; continue; }
        api GET "/sandboxes/$x/usage" || { failed=1; continue; }
        usage="$(usage_of "$API_BODY")"
        if [ "$API_STATUS" != 200 ] || [ -z "$usage" ]; then failed=1; continue; fi
        mkdir -p "$EVIDENCE/reconcile" || die 5 "no evidence directory"
        jq -c --arg id "$x" --argjson u "$usage" --argjson ts "$BOAT_NOW" \
            '([.entries[] | select(.id == $id) | .booking.usd // 0] | add) as $b | {vm: $id, booked_usd: $b, usage_usd: $u.usd, variance_usd: ($u.usd - $b), ts: ($ts | todate)}' \
            <<<"$RUN" >>"$EVIDENCE/reconcile/$id.jsonl" || die 5 "the variance record failed"
    done
    AUTH_PLAN=""
    [ "$failed" = 0 ] || die 6 "the terminal read is incomplete"
    RUN="$(jq -c '.terminal_read = "api"' <<<"$RUN")"
    save_run
    echo reconciled
}

cd "$REPO_ROOT" || exit 2
verb="${1:-}"
[ "$#" -eq 0 ] || shift
case "$verb" in
    preflight) cmd_preflight ;;
    rebind-ledger) cmd_rebind_ledger ;;
    run) cmd_run "$@" ;;
    enroll) cmd_enroll ;;
    enroll-key) cmd_enroll_key "$@" ;;
    restore) cmd_restore ;;
    gate-check) cmd_gate_check "$@" ;;
    recover) cmd_cleanup "" ;;
    release)
        [ "${1:-}" = --record ] || die 2 "usage: release --record <file>"
        cmd_release "${2:-}" ;;
    reconcile)
        [ "${1:-}" = --run ] && [[ "${2:-}" =~ ^[A-Za-z0-9-]+$ ]] || die 2 "usage: reconcile --run <id>"
        cmd_reconcile "$2" ;;
    teardown)
        [ "${1:-}" = --run ] && [[ "${2:-}" =~ ^[A-Za-z0-9-]+$ ]] || die 2 "usage: teardown --run <id>"
        cmd_cleanup "$2" ;;
    *) die 2 "usage: boat-run.sh run|preflight|rebind-ledger|enroll|enroll-key|recover|teardown|release|reconcile|restore|gate-check" ;;
esac
