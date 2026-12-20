#!/usr/bin/env bash
# boat-run.sh — the station's only entry point for boat.dev sandboxes.
# standalone-cli: operator — T0 live runs and diagnosis
# Usage: boat-run.sh preflight|enroll|enroll-key [--successor]|recover|teardown --run <id>|release --record <file>|reconcile --run <id>|restore|gate-check --run <id> --action model [--hold]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=lib/boat-gates.sh
. "$HERE/lib/boat-gates.sh" || exit 2
# shellcheck source=lib/boat-ledger.sh
. "$HERE/lib/boat-ledger.sh" || exit 2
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
    if [ "$TEST" = 1 ] && [ -n "${HIMMEL_BOAT_CLOCK:-}" ]; then BOAT_NOW="$(cat "$HIMMEL_BOAT_CLOCK")"; else BOAT_NOW="$(date +%s)"; fi
}
now

cfg() { jq -r "$1" "$CONFIG"; }

load_config() {
    jq -e 'type == "object" and (.account_id | test("^[A-Za-z0-9_-]+$")) and (.plan | IN("trial", "paid20")) and (.ticket | type) == "string"
        and (.run_commit | test("^[0-9a-f]{40}$")) and (.poc_suites_sha256 | type) == "string"
        and (.model_case_sha256 | type) == "string" and (.run_budget_usd | type) == "number"
        and (.month_budget_usd | type) == "number"' "$CONFIG" >/dev/null 2>&1 || die 2 "run config missing or malformed"
    [ -n "$EVIDENCE" ] || die 2 "run config names no evidence directory"
    BOAT_ACCOUNT="$(cfg .account_id)"
    PLAN="$(cfg .plan)"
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

scratch() {
    [ -n "${SCRATCH:-}" ] && return 0
    local root
    root="$(himmel_tmp_home_root)/boat" || die 5 "no scratch root"
    mkdir -p "$root" || die 5 "no scratch root"
    SCRATCH="$(mktemp -d "$root/run.XXXXXX")" || die 5 "no scratch directory" # prim-ok: the root comes from himmel-tmp, never /tmp
    trap 'find "$SCRATCH" -depth -delete 2>/dev/null' EXIT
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
                tries=$((tries + 1))
                [ "$tries" -le 3 ] || return 0
                wait_for "${last#* }" ;;
            *) return 0 ;;
        esac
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
        items="$(jq -c --argjson a "$items" '$a + .sandboxes' <<<"$API_BODY")" || return 5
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
    [ -x /usr/bin/curl ] || die 2 "no /usr/bin/curl"
    echo "preflight ok"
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
    case "$plan" in trial|paid20) ;; *) die 2 "the reconcile record names no plan" ;; esac
    missing="$(boat_start_gates_missing "$plan")" && die 2 "gate $missing is not yes"
    boat_restore "r$BOAT_NOW-$$" || die 2 "the journal cannot prove the state; the account stays blocked"
    echo "restored"
}

cmd_gate_check() {
    local run="" action="" hold=0 rec missing
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --run) run="${2:-}"; shift 2 ;;
            --action) action="${2:-}"; shift 2 ;;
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

clean_entry() {
    local i="$1" e id state op rc usage row path inode count
    e="$(jq -c --argjson i "$i" '.entries[$i]' <<<"$RUN")"
    state="$(jq -r .state <<<"$e")"
    id="$(jq -r '.id // empty' <<<"$e")"
    [ -z "$id" ] || [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || { hold_entry "$i" malformed-id; return; }
    case "$state" in
        intent|awaiting)
            if [ "$(jq -r .op <<<"$e")" != create ]; then hold_entry "$i" fork-source-gone
            elif [ $((BOAT_NOW + 60 + $(jq -r .ttl <<<"$e"))) -le "$(jq -r .cap_deadline <<<"$RUN")" ]; then
                [ "$state" = awaiting ] || set_entry "$i" '{"state":"awaiting"}'
            else hold_entry "$i" unresolved-intent; fi ;;
        live|archived|live-after-write-off)
            [ -z "$SUCC" ] || { hold_entry "$i" no-authority; return; }
            [ "$(jq -r '.delete_intent // false' <<<"$e")" = false ] || { hold_entry "$i" lost-operation; return; }
            api GET "/sandboxes/$id?include=environmentId,createdByApiKey" || return
            [ "$API_STATUS" = 200 ] || { hold_entry "$i" unreadable-sandbox; return; }
            jq -e --arg id "$id" --arg k "$(jq -r .key_id <<<"$RUN")" --arg run "$(jq -r .run_id <<<"$RUN")" --arg role "$(jq -r .role <<<"$e")" \
                '.sandbox | .id == $id and .createdByApiKey.id == $k and .labels["himmel-run"] == $run and .labels["himmel-role"] == $role' \
                <<<"$API_BODY" >/dev/null 2>&1 || { hold_entry "$i" identity-conflict; return; }
            now
            boat_cleanup_authority "$AUTH_PLAN" "$(jq -c .grant <<<"$RUN")" || { log "authority withdrawn before DELETE"; return; }
            set_entry "$i" '{"delete_intent":true}'
            api DELETE "/sandboxes/$id" "" "" "$id"
            rc=$?
            op="$(jq -r '.operation | select(.kind == "sandbox") | .id // empty' <<<"$API_BODY" 2>/dev/null)"
            if [ "$rc" != 0 ] || [ "$API_STATUS" != 202 ] || ! [[ "$op" =~ ^[A-Za-z0-9_-]+$ ]]; then hold_entry "$i" lost-operation; return; fi
            set_entry "$i" "$(jq -cn --arg o "$op" '{state: "deleting", operation: $o}')"
            clean_entry "$i" ;;
        deleting)
            op="$(jq -r '.operation // empty' <<<"$e")"
            [[ "$op" =~ ^[A-Za-z0-9_-]+$ ]] || { hold_entry "$i" lost-operation; return; }
            for _ in 1 2 3; do
                api GET "/deletion-operations/$op" || return
                if [ "$API_STATUS" != 200 ] || ! jq -e --arg o "$op" --arg id "$id" '.operation | .id == $o and .kind == "sandbox" and .targetId == $id' \
                    <<<"$API_BODY" >/dev/null 2>&1; then hold_entry "$i" operation-unproven; return; fi
                case "$(jq -r .operation.status <<<"$API_BODY")" in
                    completed) set_entry "$i" "$(jq -cn --argjson t "$BOAT_NOW" '{state: "deleted", deleted_at: $t}')"; clean_entry "$i"; return ;;
                    pending|processing) wait_for 2 ;;
                    *) hold_entry "$i" operation-unproven; return ;;
                esac
            done ;;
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

cmd_cleanup() {
    local target="$1" f run id open work=() remain=0 rc i fd
    load_config
    boat_lock || die 2 "account lock"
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
        flock -n "$fd" || continue # prim-ok: a held lock means a live owner, which with_lock cannot report
        PLAN="$(jq -r .plan <<<"$run")"
        boat_cleanup_authority "$PLAN" "$(jq -c .grant <<<"$run")" && work+=("$id")
    done
    if ! witness; then
        [ "$remain" = 0 ] && die 3 "scan witness failed"
        die 6 "scan witness failed; entries stay held"
    fi
    if [ "${#work[@]}" = 0 ]; then
        [ "$remain" = 0 ] && die 2 "nothing to clean"
        die 6 "entries in scope have no cleanup authority or a live owner"
    fi
    PLAN="$(jq -r .plan "$BOAT_STATE/runs/${work[0]}.json")"
    bind_key "$(jq -r .key_id "$BOAT_STATE/runs/${work[0]}.json")" || die 6 "oc1 names no key digest and id"
    identity
    rc=$?
    [ "$rc" = 0 ] || die 6 "account identity check failed ($rc); entries stay open"
    remain=0
    for id in "${work[@]}"; do
        RUN="$(cat "$BOAT_STATE/runs/$id.json")"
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
            *" $id "*) AUTH_PLAN="$(jq -r .plan <<<"$RUN")"; final_inventory || remain=1; AUTH_PLAN="" ;;
            *) remain=1 ;;
        esac
    done
    [ "$remain" = 0 ] || die 6 "teardown incomplete or held"
    echo "clean"
}

load_run() {
    RUN="$(cat "$BOAT_STATE/runs/$1.json" 2>/dev/null)" || die 2 "no such run"
    local fd
    exec {fd}>"$(dirname "$BOAT_STATE")/boat-run-$1.lock" || die 2 "run lock"
    flock -n "$fd" || die 2 "the run lock is held by a live owner" # prim-ok: the lock spans the command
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
    *) die 2 "usage: boat-run.sh preflight|enroll|enroll-key|recover|teardown|release|reconcile|restore|gate-check" ;;
esac
