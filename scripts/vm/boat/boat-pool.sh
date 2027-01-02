#!/usr/bin/env bash
# boat-pool.sh — a warm pool of boat.dev sandboxes. Only an awake sandbox costs no start to reuse.
# standalone-cli: operator — suite and proof runs on warm sandboxes by hand
# Usage: boat-pool.sh acquire [--count N] | run --worktree <wt> | --payload <dir> -- <cmd...> | fanout --worktree <wt> --suites-file <file> | status [--json] | reap [--watch] | drain
# shellcheck disable=SC2015,SC2016
set -uo pipefail
export LC_ALL=C
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi

HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
SELF="$HERE/boat-pool.sh"
# shellcheck source=lib/boat-gates.sh
. "$HERE/lib/boat-gates.sh" || exit 2
# shellcheck source=lib/boat-ledger.sh
. "$HERE/lib/boat-ledger.sh" || exit 2
# shellcheck source=lib/boat-fence.sh
. "$HERE/lib/boat-fence.sh" || exit 2
# shellcheck source=../../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || exit 2
# shellcheck source=../../lib/review-default-base.sh
. "$REPO_ROOT/scripts/lib/review-default-base.sh" || exit 2

USAGE="usage: boat-pool.sh acquire [--count N] | run --worktree <wt> | --payload <dir> [--wait-secs S] -- <cmd...> | fanout --worktree <wt> --suites-file <file>
    | lint-machine --worktree <wt> | scan --payload <dir> [--commits <sha>..<sha>] [-- <words...>] | status [--json] | reap [--watch [--interval S]] | drain
  options: --billed --pool <name> --max-sandboxes N --idle-ttl-secs S --max-starts-per-day N|place --timeout S
    --type small|default --environment <name> | --from <snapshot> --no-watch --boat-only (run stays off InstaBox) --no-boat (run stays off Boat)
    --again (run --worktree starts a machine although the same command was green for the same files)
    --mac (run rents a Mac at InstaBox, at most 10 minutes unless a --timeout follows)
    --model-key (run only): InstaBox alone, and the machine gets the placeholder of the OpenRouter test key
  exit: run returns the remote command's exit code (124 on its timeout), or 125 when the pool could not run it;
    a payload run gets the plain files of <dir> as its working folder, and its sandbox is deleted unless the command exits 0;
    lint-machine prints the one InstaBox machine that all ShellChecks share and the commit that may go there, started when there is none and gone after twelve quiet minutes;
      125 when the change in <wt> may not go there or InstaBox gives none;
    scan asks a run's secret scan about <dir>, the words and the commits, sends nothing, and exits 125 on a finding or when it could not look;
    fanout exits 4 when it could lease no sandbox and 125 when a leased one could not run a suite; otherwise 0 ok, 1 a fanout suite failed,
    2 usage, refusal or malformed state, 4 no start admitted or the start failed, 6 cleanup incomplete"

log() { printf 'boat-pool: %s\n' "$*" >&2; }
die() { local rc="$1"; shift; log "$*"; exit "$rc"; }

refusal="$(boat_env_refusal)" && die 2 "refused environment variable $refusal"
[ "$#" -eq 0 ] || ! boat_key_shaped "$@" || die 2 "refused key-shaped argument"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_NO_REPLACE_OBJECTS=1
SEND_HEAD=""

TEST=0
[ "${HIMMEL_BOAT_TEST:-}" = 1 ] && TEST=1
if [ "$TEST" = 1 ]; then
    BOAT_BIN="${HIMMEL_BOAT_BIN:?}"
    BOAT_STATE="${HIMMEL_BOAT_STATE:?}"
    EVIDENCE="${HIMMEL_BOAT_EVIDENCE:?}"
    POOL_ROOT="${HIMMEL_BOAT_POOL_STATE:?}"
else
    BOAT_BIN="$(command -v boat 2>/dev/null)" || BOAT_BIN=""
    BOAT_STATE="${HOME:?}/.himmel/vm/boat"
    EVIDENCE="$(jq -r '.evidence_dir // empty' "$BOAT_STATE/config.json" 2>/dev/null)"
    POOL_ROOT="$HOME/.himmel/vm/boat-pool"
fi

date -d 1970-01-01T00:00:00Z +%s >/dev/null 2>&1 || boat_epoch() { # gnu-ok: a probe; without GNU date the jq form below replaces it
    jq -rne '$ARGS.positional[]
        | capture("^(?<b>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?(?<z>Z|[+-][0-9]{2}:[0-9]{2})$")
        | ((.b + "Z") | fromdate) as $t
        | if .z == "Z" then $t else ((.z[1:3] | tonumber) * 3600 + (.z[4:6] | tonumber) * 60) as $o
            | if .z[0:1] == "+" then $t - $o else $t + $o end end' --args "$@" 2>/dev/null
}

now() {
    if [ "$TEST" = 1 ] && [ -n "${HIMMEL_BOAT_CLOCK:-}" ]; then NOW="$(cat "$HIMMEL_BOAT_CLOCK")"; else NOW="$(date +%s)"; fi # read-sink-ok: the clock file is read only in test mode
    # shellcheck disable=SC2034
    BOAT_NOW="$NOW"
}
pause() {
    if [ "$TEST" = 1 ] && [ -n "${HIMMEL_BOAT_CLOCK:-}" ]; then now; printf '%s\n' $((NOW + $1)) >"$HIMMEL_BOAT_CLOCK"; return; fi
    if [ -n "${POOL:-}" ] && { [ -p "$POOL/tick" ] || mkfifo "$POOL/tick" 2>/dev/null || [ -p "$POOL/tick" ]; } && [ -r "$POOL/tick" ] && [ -w "$POOL/tick" ]; then
        read -r -t "$1" <>"$POOL/tick" || :
    else
        sleep "$1"
    fi
}
pool_text() {
    POOL_TEXT=""
    [ ! -e "$POOL/pool.json" ] || IFS= read -r -d '' POOL_TEXT <"$POOL/pool.json" || :
}
holders_alive() {
    local rest="$1"
    while [[ "$rest" =~ \"pid\":[[:space:]]*([0-9]+) ]]; do
        kill -0 "${BASH_REMATCH[1]}" 2>/dev/null || return 1
        rest="${rest#*"${BASH_REMATCH[0]}"}"
    done
}
leases_live() {
    local rest="$1" at="$2"
    while [[ "$rest" =~ \"until\":[[:space:]]*([0-9]+) ]]; do
        [ "${BASH_REMATCH[1]}" -ge "$at" ] || return 1
        rest="${rest#*"${BASH_REMATCH[0]}"}"
    done
}
same_pool() { [ "$POOL_TEXT" = "$1" ]; }
offers() {
    local rest="$1" one
    OFFERS=" " N_ALL=0 N_KEPT=0
    while [[ "$rest" == *'"slot":"'* ]]; do
        rest="${rest#*\"slot\":\"}"
        one="${rest%%\"slot\":\"*}"
        N_ALL=$((N_ALL + 1))
        [[ "$one" == *'"state":"starting"'* ]] || N_KEPT=$((N_KEPT + 1))
        [[ "$one" == *'"state":"warm"'* && "$one" == *'"busy":null'* && "$one" =~ \"last_used\":([0-9.]+) ]] &&
            OFFERS="$OFFERS${one%%\"*}=${BASH_REMATCH[1]} "
    done
    [ "$N_ALL" -le "$ALL_MOST" ] || ALL_MOST="$N_ALL"
    [ "$N_KEPT" -le "$KEPT_MOST" ] || KEPT_MOST="$N_KEPT"
}
nothing_new() {
    local had after one
    leases_live "$POOL_TEXT" $((${WAIT_NOW:-0} + ${SLEPT:-0})) || return 1
    [[ "$POOL_TEXT" != "$1" || "$SEEN_AFTER" != "$1" || (-n "$SAW_NONE" && "$1" == *'"busy":null'*) ]] || return 0
    offers "$SEEN_AFTER"
    after="$OFFERS"
    offers "$1"
    had="$OFFERS"
    [ -z "$SAW_NONE" ] || had=" "
    offers "$POOL_TEXT"
    for one in $OFFERS; do
        [[ ("$had" == *" $one "* || "${PASSED:- }" == *" $one "*) && "$after" == *" $one "* ]] || return 1
    done
    [ "$N_KEPT" -ge "$KEPT_MOST" ] || [ "$N_ALL" -ge "$ALL_MOST" ]
}
wait_change() {
    local began="$SECONDS"
    SLEPT=0
    while :; do
        pause "$2"
        SLEPT=$((SLEPT + $2))
        [ "$SLEPT" -ge $((SECONDS - began)) ] || SLEPT=$((SECONDS - began))
        [ "$SLEPT" -lt "$3" ] || return 0
        pool_text
        "${4:-same_pool}" "$1" && holders_alive "$POOL_TEXT" || return 0
    done
}

boat_cli() {
    set -- env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-$HOME}" LANG=C BOAT_NO_UPDATE=1 "$BOAT_BIN" "$@"
    local secs=${CLI_SECS:-${CLI_LONG_SECS:-600}} foreground=--foreground
    [ -z "${CLI_SECS:-}" ] || foreground=""
    if command -v timeout >/dev/null 2>&1; then
        timeout ${foreground:+"$foreground"} -k 2 "$secs" "$@"
    else
        python3 -I -c 'import subprocess, sys
try:
    sys.exit(subprocess.run(sys.argv[2:], timeout=int(sys.argv[1])).returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)' "$secs" "$@"
    fi
}
account_limits() { CLI_SECS=20 boat_cli limits --json </dev/null 2>/dev/null 9>&-; }
need_cli() { [ -n "$BOAT_BIN" ] && [ -x "$BOAT_BIN" ] || die 2 "no boat CLI on PATH"; }

MALFORMED="cannot read or update the pool state"
DEST=/home/user/himmel-wt # env-literal-ok: the home of the user inside a boat sandbox, not a station path
PAYLOAD_DEST=/home/user/himmel-payload # env-literal-ok: as above
STATE_OK='type == "object" and .version == 1 and (.sandboxes | type) == "array" and (.starts | type) == "array"
    and all(.starts[]; type == "number")
    and all(.sandboxes[];
        (.slot | type) == "string" and (.slot | test("^[A-Za-z0-9_-]+$")) and (.state | IN("starting", "warm", "reaping", "lost"))
        and (if .id == null then (.state | IN("starting", "lost")) else (.id | type) == "string" and (.id | test("^[A-Za-z0-9_-]+$")) end)
        and (.type | IN("small", "default")) and (.created_at | type) == "number" and (.last_used | type) == "number"
        and (.idle_ttl | type) == "number" and (.worktree | type) == "string" and (.config | type) == "string"
        and (.busy == null or ((.busy.pid | type) == "number" and (.busy.since | type) == "number" and (.busy.until | type) == "number")))
    and ([.sandboxes[].slot] | unique | length) == (.sandboxes | length)
    and ([.sandboxes[].id | strings] | (unique | length) == length)'

state_read() {
    local f="$POOL/pool.json" s
    if [ ! -e "$f" ]; then printf '%s\n' '{"version":1,"sandboxes":[],"starts":[]}'; return 0; fi
    s="$(jq -cse "select(length == 1) | .[0] | select($STATE_OK)" "$f" 2>/dev/null)" && [ -n "$s" ] || {
        case $? in
            4|5) log "the pool state is malformed; nothing is started or dispatched until drain clears it" ;;
        esac
        return 2
    }
    printf '%s\n' "$s"
}
tx_body() {
    local prog="$1" s r next
    shift
    s="$(state_read)" || return 2
    r="$(jq -cn --argjson s "$s" "$@" "\$s | $prog")" || return 2
    next="$(jq -ce ".state | select($STATE_OK)" <<<"$r")" && [ -n "$next" ] || {
        log "update refused; pool state unchanged"
        return 2
    }
    atomic_write "$POOL/pool.json" <<<"$next" || return 2
    jq -c .out <<<"$r"
}
tx() { with_lock "$POOL/lock" tx_body "$@"; }

sweep_leases() {
    local s pid dead=""
    s="$(state_read)" || return 2
    for pid in $(jq -r '[.sandboxes[].busy.pid // empty] | unique[]' <<<"$s"); do
        kill -0 "$pid" 2>/dev/null || dead="$dead $pid"
    done
    now
    tx '([$dead | split(" ")[] | select(. != "") | tonumber]) as $d
        | .sandboxes |= map(if .busy != null and ((.busy.pid | IN($d[])) or .busy.until < $now)
            then (if .id == null then .state = "lost" elif (.config | split("/")[3] == "payload") then .state = "reaping" else . end) | .last_used = ([.last_used, .busy.since] | max) | .busy = null else . end)
        | {state: ., out: null}' --arg dead "$dead" --argjson now "$NOW" >/dev/null
}

load_config() {
    local unknown
    jq -e 'type == "object" and (.account_id | type) == "string" and (.account_id | test("^[A-Za-z0-9_-]+$")) and (.plan | type) == "string"' \
        "$BOAT_STATE/config.json" >/dev/null 2>&1 || die 2 "run config missing or malformed"
    [ -n "$EVIDENCE" ] || die 2 "run config names no evidence directory"
    # shellcheck disable=SC2034
    BOAT_ACCOUNT="$(jq -r .account_id "$BOAT_STATE/config.json")"
    PLAN="$(jq -r .plan "$BOAT_STATE/config.json")"
    unknown="$(boat_plan_known "$PLAN")" || die 2 "$unknown"
    # shellcheck disable=SC2034
    BOAT_GATES_DIR="$EVIDENCE/gates"
}
TEST_IMAGE=himmel-suites-4
IMAGE=""
PLACED=0 PLACES=""
INCLUDED_ONLY=0
included() { [ "$INCLUDED_ONLY" = 0 ] || jq -e '.nextStartDollars == 0' <<<"$1" >/dev/null 2>&1; }
PLACES_READER="$REPO_ROOT/scripts/lib/vm-places.sh"
read_places() {
    local list rc
    list="$(bash "$PLACES_READER" list)"
    rc=$?
    [ "$rc" != 3 ] || return 0
    [ "$rc" = 0 ] || die 2 "vm.places cannot be used; nothing is rented"
    PLACED=1
    PLACES="$(grep -Ex 'boat|instabox' <<<"$list" | tr '\n' ' ')"
    PLACES="${PLACES% }"
    case "$PLACES" in
        boat | instabox | "boat instabox" | "instabox boat") ;;
        *) die 2 "vm.places names no place this pool rents; nothing is started" ;;
    esac
}
boat_listed() { [ "$PLACES" != instabox ] || die 2 "vm.places leaves Boat out; only run can use InstaBox alone"; }
boat_entry_limits() {
    local entry at day
    entry="$(bash "$PLACES_READER" entry boat)" &&
        at="$(jq -r '.atOnce // empty | select(type == "number" and . >= 1) | floor' <<<"$entry")" &&
        day="$(jq -r '.startsPerDay // empty | select(type == "number" and . >= 0) | floor' <<<"$entry")" ||
        die 2 "vm.places: the Boat entry cannot be read"
    [ -z "$at" ] || [ "$MAX" -le "$at" ] || MAX="$at"
    [ -z "$day" ] || [ "$DAY_BUDGET" -le "$day" ] || DAY_BUDGET="$day"
}
may_use() {
    local missing most
    [ "$BILLED" = 1 ] || die 2 "a pool run needs --billed or HIMMEL_BILLED_OK=1"
    need_cli
    load_config
    if [ "$PLAN" = paid100 ]; then
        command -v flock >/dev/null || die 2 "paid100 needs flock, so it works on Linux only"
        [ "$LONGEST" -le 10800 ] || die 2 "the call allows more than 3 hours"
    fi
    now
    missing="$(boat_start_gates_missing "$PLAN")" && die 2 "gate $missing is not yes"
    if [ "$PLAN" = paid100 ]; then
        most="$(boat_plan_limits "$PLAN" "$(boat_limits_key "$PLAN")")" || die 2 "$most"
        most="$(jq '.active | floor' <<<"$most")" || die 2 "own-limits: the machine count cannot be read"
        [ "$MAX" -le "$most" ] || MAX="$most"
    fi
    [ "$PLACED" = 0 ] || boat_entry_limits
    return 0
}

use_image() {
    local mine="" has
    IMAGE="$FROM"
    [ -z "$FROM$ENVIRONMENT" ] || return 0
    if [ "$PLACED" = 1 ]; then
        mine="$(bash "$PLACES_READER" entry boat | jq -r '.snapshot // empty')" || die 2 "vm.places: the Boat entry cannot be read"
    fi
    if [ -n "$mine" ]; then
        IMAGE="$mine"
    else
        has="$(CLI_SECS=60 boat_cli snapshots --limit 1 --json </dev/null 2>/dev/null 9>&- |
            jq -rs --arg n "$TEST_IMAGE" 'select(length == 1 and (.[0].named | type) == "array")
                | any(.[0].named[]; .name == $n and .status == "ready")' 2>/dev/null)"
        now
        if [ "$has" = true ] || { [ -z "$has" ] &&
            state_read | jq -e --argjson now "$NOW" --arg c "$TYPE//$TEST_IMAGE${PAYLOAD:+/payload}" 'any(.sandboxes[];
                .config == $c and .state == "warm" and (.busy != null or ($now - .last_used) < .idle_ttl))' >/dev/null; }; then
            IMAGE="$TEST_IMAGE"
        else
            log "no image $TEST_IMAGE on this Boat account, or its list cannot be read: a new machine starts plain"
        fi
    fi
    CONFIG="$TYPE//$IMAGE${PAYLOAD:+/payload}"
}

admit_start() {
    local limits units reason fits wallet
    limits="$(boat_cli limits --json </dev/null 2>/dev/null)" || { echo limits-unreadable; return 4; }
    ! boat_closed || { echo closed; return 4; }
    units="$(state_read | jq --arg type "$TYPE" --arg wake "${1-}" --argjson small "$(boat_size_factor small)" --argjson default "$(boat_size_factor default)" \
        '[.sandboxes[].type, ($type | select($wake == ""))] | map(if . == "small" then $small else $default end) | add // 0')" && [ -n "$units" ] || { echo state-malformed; return 4; }
    fits="$(boat_plan_fits "$PLAN" "$limits" key)"
    wallet="$(boat_wallet_record "$PLAN")"
    reason="$(jq -rn --argjson l "$limits" --argjson wallet "$wallet" --arg plan "$PLAN" --arg fits "$fits" --argjson units "$units" --argjson span $((TIMEOUT + IDLE_TTL)) "$BOAT_WALLET_JQ"'
        def num: type == "number";
        [   (if $l.canStart == true and ($l | has("teamId") | not) then empty else "account-cannot-start" end),
            (if $fits == "" then empty else $fits end),
            (if $wallet != null then wallet_refusal($l; $wallet; true) else
                (if $l.keepGoing.mode == "fail" then empty else "extra-starts-not-fail" end),
                (if $l.nextStartDollars == 0 then empty else "next-start-paid" end)
             end),
            (if ($l.activeSandboxes | num) and ($l.maxActiveSandboxes | num)
                then (if $l.activeSandboxes < $l.maxActiveSandboxes then empty else "active-cap" end) else "missing-counter" end),
            (("minute", "hour", "day") as $k | $l.starts[$k] as $w
                | start_limit($l; $k; $wallet) as $limit
                | if ($limit | num) and ($w.used | num)
                    then (if $w.used + 1 <= (if ($l.nextStartDollars // 0) > 0 then ($limit * 0.8 | floor) else $limit end) then empty else "remote-window-" + $k end) else "missing-counter" end),
            ((if $plan == "trial"
                then (if ($l.trialComputeUsedSeconds | num) and ($l.trialComputeCapSeconds | num)
                    then ($l.trialComputeCapSeconds - $l.trialComputeUsedSeconds) / 3600 else null end)
                else $l.planIncluded.vmHoursRemaining end) as $left
                | if ($left | num) then (if $units * $span / 3600 <= $left then empty else "included-hours" end) else "missing-counter" end)
        ] | first // ""' 2>/dev/null)" || { echo limits-unreadable; return 4; }
    [ -z "$reason" ] || { echo "$reason"; return 4; }
    included "$limits" || { echo included-starts-used; return 4; }
}

cli_reason() {
    local raw text
    # read-sink-ok: $1 is always this script's own stderr capture ($SCRATCH/new.err or the sync work file $w.err)
    raw="$(head -c 400 "$1" 2>/dev/null)"
    if [[ ! "$raw" =~ [^[:space:]] ]] && [ -n "${2-}" ]; then
        raw="$(jq -rs '[.[] | objects | select(.event == "error" or .event == null)
            | (.error, .error.message?, .message) | strings | select(test("\\S"))] | last // empty' <<<"$2" 2>/dev/null)" || raw=""
    fi
    text="$(printf '%s' "$raw" | head -c 400 | tr -cd 'A-Za-z0-9 _.,:=/-' | cut -c1-160)"
    if boat_key_shaped "$raw" || boat_key_shaped "$text"; then text="no readable reason"
    elif [[ ! "$text" =~ [^[:space:]] ]]; then
        if [ -n "${3-}" ]; then text="exit $3, see https://status.boat.dev"; else text="no readable reason"; fi
    fi
    printf '%s' "$text"
}

pool_label() {
    local f="$POOL/id" id
    if [ ! -e "$f" ]; then
        id="$(od -An -tx1 -N8 /dev/urandom | tr -d ' \n')" && [ "${#id}" = 16 ] || return 1
        (umask 077 && printf '%s-%s\n' "$POOL_NAME" "$id" >"$f.$$") || return 1
        ln "$f.$$" "$f" 2>/dev/null
        rm -f "$f.$$"
    fi
    LABEL="$(cat "$f")" && [[ "$LABEL" =~ ^[a-z0-9-]{1,32}-[0-9a-f]{16}$ ]] || return 1
}
kill_sandbox() {
    boat_cli delete "$1" --yes </dev/null >/dev/null 2>&1 && return 0
    boat_cli stop "$1" --yes </dev/null >/dev/null 2>&1
    return 1
}
labelled() {
    local out
    out="$(listing "$1=$2")" || return 1
    jq -rse --arg k "$1" --arg v "$2" '[.. | objects | select((.id | type) == "string" and (.labels | type) == "object" and .labels[$k] == $v)
            | select(.id | test("^[A-Za-z0-9_-]+$")) | [.id, (.labels["himmel-pool-slot"] // "")] | @tsv] | unique | .[]' <<<"$out" 2>/dev/null
    case "$?" in 0 | 4) return 0 ;; *) return 1 ;; esac
}
listing() {
    local out
    out="$(boat_cli list --json --all --label "$1" </dev/null 2>/dev/null)" || return 1
    jq -se 'length == 1 and (.[0] | type == "array" or (type == "object" and any(.[]; type == "array")))' <<<"$out" >/dev/null 2>&1 || return 1
    printf '%s\n' "$out"
}
gone_remote() {
    local out
    out="$(listing "himmel-pool-slot=$2")" || return 1
    jq -se --arg id "$1" '[.. | objects | select(.id == $id)] | length == 0' <<<"$out" >/dev/null 2>&1
}
end_sandbox() { kill_sandbox "$1" || gone_remote "$1" "$2"; }
forget() {
    local gone
    gone="$(tx '([.sandboxes[] | select(.slot == $slot)] | first) as $e
        | {state: (.sandboxes |= map(select(.slot != $slot))), out: $e}' --arg slot "$1")" || return 2
    now
    jq -ce --argjson now "$NOW" 'select(.id != null) | {id, type, created_at, ended_at: $now, seconds: ($now - .created_at)}' <<<"$gone" >>"$POOL/burn.jsonl"
    return 0
}
reconcile_slot() {
    local rows id _slot rc=0
    rows="$(labelled himmel-pool-slot "$1")" || return 1
    while IFS=$'\t' read -r id _slot; do
        [ -n "$id" ] || continue
        kill_sandbox "$id" || rc=1
    done <<<"$rows"
    return "$rc"
}
reap_unrecorded() {
    local rows id slot rc=0 known=""
    rows="$(labelled himmel-pool "$LABEL")" || { log "cannot list the pool's sandboxes"; return 1; }
    if [ "$1" = recorded ]; then known="$(state_read | jq -r '.sandboxes[].slot')" || return 1; fi
    while IFS=$'\t' read -r id slot; do
        [ -n "$id" ] || continue
        ! grep -Fxq -- "$slot" <<<"$known" || continue
        if kill_sandbox "$id"; then log "deleted unrecorded $id"; else rc=1; log "cannot delete unrecorded $id"; fi
    done <<<"$rows"
    return "$rc"
}

answer_with_yeses() {
    local missing limits
    now
    if missing="$(boat_start_gates_missing "$PLAN")"; then echo "gate $missing is not yes"; return 5; fi
    limits="$(account_limits)" || { echo limits-unreadable; return 4; }
    now
    if missing="$(boat_start_gates_missing "$PLAN")"; then echo "gate $missing is not yes"; return 5; fi
    printf '%s\n' "$limits"
}
admit_swap() {
    local answer rc
    [ "$PLAN" = paid100 ] || { admit_start; return; }
    answer="$(answer_with_yeses)" || { rc=$?; echo "$answer"; return "$rc"; }
    now
    boat_grant look "$answer" "$LONGEST" ""
}
unplace() {
    tx '([.sandboxes[] | select(.slot == $slot) | .created_at] | first) as $at
        | (.starts | index($at)) as $i
        | .sandboxes |= map(select(.slot != $slot))
        | (if $i == null then . else del(.starts[$i]) end)
        | {state: ., out: null}' --arg slot "$1" >/dev/null || die 2 "$MALFORMED"
}
claim() {
    local slot="$1" reason rc=0 since=$SECONDS left=$((WAIT - WAITED))
    [ "$left" -le 600 ] || left=600
    boat_lock_wait "$left" || rc=4
    WAITED=$((WAITED + SECONDS - since))
    if [ "$rc" != 0 ]; then
        log "the account's lock stayed busy for $((SECONDS - since)) seconds"
        log "admission refused: active-cap"
        return "$rc"
    fi
    now
    tx '.sandboxes |= map(if .slot == $slot and .busy.pid == $pid then .busy.until = $until else . end) | {state: ., out: null}' \
        --arg slot "$slot" --argjson pid "$$" --argjson until $((NOW + 900)) >/dev/null || die 2 "$MALFORMED"
    if reason="$(answer_with_yeses)"; then
        now
        if reason="$(boat_grant start "$reason" "$LONGEST" "$slot")"; then boat_unlock; return 0; else rc=$?; fi
    else rc=$?; fi
    boat_unlock
    if [ "$rc" = 5 ]; then log "$reason"; else refused_start "$reason"; fi
    return "$rc"
}
grant_done() { [ "$PLAN" != paid100 ] || boat_grant_done "$1" || return 0; }

refused_start() {
    case "$1" in
        next-start-paid | starts-used-up:* | included-starts-used | included-hours | active-cap | pool-full | local-day-budget | remote-window-* | local-window-*)
            CAPACITY="admission refused: $1${2-}" ;;
    esac
    log "admission refused: $1${2-}"
}

start_one() {
    local hold="$1" reason slot out new rc id
    [ "$PLAN" = paid100 ] || reason="$(admit_start)" || { refused_start "$reason"; return 4; }
    now
    slot="s$NOW-$$-$RANDOM"
    out="$(tx 'if (.sandboxes | length) >= $max then {state: ., out: {refused: "pool-full"}}
        elif ([.starts[] | select($now - . < 86400)] | length) >= $budget then {state: ., out: {refused: "local-day-budget"}}
        else {state: (.starts = ([.starts[] | select($now - . < 86400)] + [$now])
            | .sandboxes += [{id: null, slot: $slot, state: "starting", type: $type, config: $config, created_at: $now, last_used: $now, idle_ttl: $ttl,
                worktree: "", busy: {pid: $pid, since: $now, until: ($now + 900)}}]), out: {}} end' \
        --argjson max "$MAX" --argjson budget "$DAY_BUDGET" --argjson now "$NOW" --argjson ttl "$IDLE_TTL" --argjson pid "$$" \
        --arg slot "$slot" --arg type "$TYPE" --arg config "$CONFIG")" || die 2 "$MALFORMED"
    reason="$(jq -r '.refused // empty' <<<"$out")"
    [ -z "$reason" ] || { refused_start "$reason"; return 4; }
    [ "$PLAN" != paid100 ] || claim "$slot" || { rc=$?; unplace "$slot"; return "$rc"; }
    set -- new --type "$TYPE" --ttl $((IDLE_TTL + 300)) --no-env --label "himmel-pool=$LABEL" --label "himmel-pool-slot=$slot" --json
    [ -z "$ENVIRONMENT" ] || set -- "$@" --environment "$ENVIRONMENT"
    [ -z "$IMAGE" ] || set -- "$@" --from "$IMAGE"
    new="$(boat_cli "$@" </dev/null 2>"$SCRATCH/new.err")"
    rc=$?
    id="$(jq -rs '[.[] | objects] | (map(select(.event == "ready")) + .) | map(.id | strings) | first // empty' <<<"$new" 2>/dev/null)" || id=""
    if [ "$rc" != 0 ] || ! [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]]; then
        log "the start was refused or failed, and it is not retried: $(cli_reason "$SCRATCH/new.err" "$new" "$rc")"
        tx '.sandboxes |= map(if .slot == $slot then .state = "lost" | .busy = null else . end) | {state: ., out: null}' --arg slot "$slot" >/dev/null || die 2 "$MALFORMED"
        if reconcile_slot "$slot"; then forget "$slot"; grant_done "$slot"; else log "slot $slot may hold a sandbox; reap retries its cleanup"; fi
        return 4
    fi
    now
    out="$(tx '{state: (.sandboxes |= map(if .slot == $slot then .id = $id | .state = "warm" | .last_used = $now
            | .busy = (if $hold == "hold" then {pid: $pid, since: $now, until: $until} else null end) else . end)),
        out: any(.sandboxes[]; .slot == $slot)}' \
        --arg slot "$slot" --arg id "$id" --arg hold "$hold" --argjson now "$NOW" --argjson pid "$$" --argjson until $((NOW + TIMEOUT + IDLE_TTL)))" || die 2 "$MALFORMED"
    grant_done "$slot"
    if [ "$out" != true ]; then
        log "slot $slot was dropped while $id started; deleting it"
        kill_sandbox "$id" || log "cannot delete $id; reap deletes it by label"
        return 4
    fi
    log "started $id (slot $slot)"
    NEW_ID="$id"
}

day_budget_left() {
    local used
    now
    used="$(state_read | jq --argjson now "$NOW" '[.starts[] | select($now - . < 86400)] | length')" && [ -n "$used" ] || { echo state-malformed; return 4; }
    [ "$used" -lt "$DAY_BUDGET" ] || { echo local-day-budget; return 4; }
}
reuse_one() {
    local id="$1" slot="$2" rows state reason booked rc
    rows="$(listing "himmel-pool-slot=$slot")" &&
        state="$(jq -er --arg id "$id" '[.. | objects | select(.id == $id)]
            | if length == 0 then "gone" else select(length == 1) | .[0].state | strings | select(length > 0) end' <<<"$rows")" ||
        { log "cannot tell whether $id is awake"; return 4; }
    case "$state" in
        ready|idle|running) log "reused $id (0 starts)"; return 0 ;;
        stopped|archived|asleep|sleeping) ;;
        *) log "$id is no longer usable"; return 3 ;;
    esac
    if [ "$PLAN" = paid100 ]; then
        claim "$slot" || return
    else
        reason="$(admit_start wake)" || { refused_start "$reason"; return 4; }
    fi
    now
    booked="$(tx 'if any(.sandboxes[]; .slot == $slot and .busy.pid == $pid) | not then {state: ., out: "lease-lost"}
        elif ([.starts[] | select($now - . < 86400)] | length) >= $budget then {state: ., out: "local-day-budget"}
        else {state: (.starts = ([.starts[] | select($now - . < 86400)] + [$now])
            | .sandboxes |= map(if .slot == $slot then .busy.until = ($now + 900) else . end)), out: "ok"} end' \
        --arg slot "$slot" --argjson pid "$$" --argjson budget "$DAY_BUDGET" --argjson now "$NOW")" || die 2 "$MALFORMED"
    if [ "$booked" != '"ok"' ]; then
        grant_done "$slot"
        refused_start "$(jq -r . <<<"$booked")"
        return 4
    fi
    CLI_SECS=600 boat_cli resume "$id" --no-env --ttl $((IDLE_TTL + 300)) </dev/null >/dev/null 2>&1
    rc=$?
    grant_done "$slot"
    if [ "$rc" != 0 ]; then
        log "cannot resume $id"
        drop "$id" || log "cannot delete $id; reap retries it"
        return 4
    fi
    log "reused $id (1 start)"
}
awake_of() {
    local rows
    rows="$(listing "himmel-pool=$LABEL")" || return 1
    jq -c --argjson ids "$1" '[.. | objects | select(.id | IN($ids[]))]
        | group_by(.id) | map(select(length == 1) | .[0] | select(.state | IN("ready","idle","running")) | .id)' <<<"$rows"
}
matching_busy() {
    state_read | jq -e --arg c "$CONFIG" 'any(.sandboxes[]; .state == "warm" and .busy != null and .config == $c)' >/dev/null
}
still_allowed() {
    local missing
    [ "$PLAN" != paid100 ] || return 0
    now
    missing="$(boat_start_gates_missing "$PLAN")" && die 2 "gate $missing is not yes"
    return 0
}
lease() {
    local out old_id old_slot reason rc passed ids awake=""
    CAPACITY="" SAW_NONE=""
    [ "${2:-[]}" != "[]" ] || PASSED=" "
    if [ "$verb" != acquire ]; then
        ids="$(idle_ids)" || die 2 "$MALFORMED"
        [ "$(jq length <<<"$ids")" -lt 2 ] || awake="$(awake_of "$ids")" || log "cannot tell which idle sandboxes are awake"
    fi
    now
    out="$(tx '([.sandboxes[] | select(.state == "warm" and .busy == null and ($now - .last_used) < .idle_ttl and .config == $config)
            | select(.id | IN($ready[]) | not)]
            | sort_by([(.id | IN($awake[]) | not), (.worktree != $wt), -.last_used]) | first) as $pick
        | if $pick != null then {state: (.sandboxes |= map(if .slot == $pick.slot then .busy = {pid: $pid, since: $now, until: $until} else . end)),
                out: {action: "reuse", id: $pick.id, slot: $pick.slot, last_used: $pick.last_used, worktree: $pick.worktree}}
          elif $verb == "acquire" then {state: ., out: {action: "acquire"}}
          elif (.sandboxes | length) < $max then {state: ., out: {action: "start", none: all(.sandboxes[]; .state != "warm" or .busy != null),
                passed: ([.sandboxes[] | select(.state == "warm" and .busy == null and (.config != $config or (.id | IN($ready[])))) | "\(.slot)=\(.last_used)"] | join(" "))}}
          else ([.sandboxes[] | select(.state == "warm" and .busy == null and .config != $config)] | sort_by(.last_used) | first) as $old
            | if $old == null then {state: ., out: {action: "full"}}
              else {state: (.sandboxes |= map(if .slot == $old.slot then .state = "reaping" | .busy = {pid: $pid, since: $now, until: ($now + 300)} else . end)),
                out: {action: "evict", id: $old.id, slot: $old.slot, last_used: $old.last_used}} end end' \
        --arg verb "$verb" --argjson ready "${2:-[]}" --argjson awake "${awake:-[]}" --arg wt "$1" --arg config "$CONFIG" --argjson now "$NOW" --argjson pid "$$" --argjson until $((NOW + TIMEOUT + IDLE_TTL)) --argjson max "$MAX")" || die 2 "$MALFORMED"
    case "$(jq -r .action <<<"$out")" in
        reuse)
            LEASE_ID="$(jq -r .id <<<"$out")" LEASE_WT="$(jq -r .worktree <<<"$out")"
            reuse_one "$LEASE_ID" "$(jq -r .slot <<<"$out")" || {
                rc=$?
                if [ "$rc" = 3 ]; then
                    drop "$LEASE_ID" || log "cannot delete $LEASE_ID; reap retries it"
                    lease "$@"
                    return
                fi
                tx '.sandboxes |= map(if .id == $id and .busy.pid == $pid then .busy = null else . end) | {state: ., out: null}' \
                    --arg id "$LEASE_ID" --argjson pid "$$" >/dev/null || die 2 "$MALFORMED"
                if [ "$rc" = 4 ] && [ -n "$CAPACITY" ]; then
                    PASSED="$PASSED$(jq -r '"\(.slot)=\(.last_used)"' <<<"$out") "
                    lease "$1" "$(jq -c --arg id "$LEASE_ID" '. + [$id]' <<<"${2:-[]}")"
                    return
                fi
                return "$rc"
            } ;;
        acquire) start_one free || return; LEASE_ID="$NEW_ID"; return 0 ;;
        start)
            [[ "$out" != *'"none":true'* || "${2:-[]}" != "[]" ]] || SAW_NONE=1
            passed="$(jq -r '.passed // empty' <<<"$out")"
            [ -z "$passed" ] || PASSED="$PASSED$passed "
            start_one hold || {
                rc=$?
                [ "$rc" = 4 ] && [ -n "$CAPACITY" ] && matching_busy || return "$rc"
                return 3
            }
            LEASE_ID="$NEW_ID" LEASE_WT="" ;;
        evict)
            old_id="$(jq -r .id <<<"$out")" old_slot="$(jq -r .slot <<<"$out")"
            reason="$(admit_swap)" && reason="$(day_budget_left)"
            rc=$?
            if [ "$rc" != 0 ]; then
                tx '.sandboxes |= map(if .slot == $slot and .busy.pid == $pid then .state = "warm" | .busy = null else . end) | {state: ., out: null}' \
                    --arg slot "$old_slot" --argjson pid "$$" >/dev/null || die 2 "$MALFORMED"
                [ "$rc" != 5 ] || { log "$reason"; return 5; }
                refused_start "$reason" "; idle $old_id is kept"
                PASSED="$PASSED$(jq -r '"\(.slot)=\(.last_used)"' <<<"$out") "
                [ -n "$CAPACITY" ] && matching_busy || return 4
                return 3
            fi
            if ! end_sandbox "$old_id" "$old_slot"; then log "cannot delete $old_id; reap retries it"; return 3; fi
            forget "$old_slot" || die 2 "$MALFORMED"
            log "deleted idle $old_id of another configuration to make room"
            lease "$@"
            return ;;
        full)
            [ "${2:-[]}" != "[]" ] || SAW_NONE=1
            CAPACITY="every sandbox is busy and the pool is full"
            return 3 ;;
        *) return 3 ;;
    esac
    if [ "$verb" = acquire ]; then
        now
        tx '.sandboxes |= map(if .id == $id and .busy.pid == $pid then .busy = null | .last_used = $now else . end) | {state: ., out: null}' \
            --arg id "$LEASE_ID" --argjson pid "$$" --argjson now "$NOW" >/dev/null || die 2 "$MALFORMED"
    else
        HELD="$HELD$LEASE_ID "
    fi
}
may_extend() {
    local reason open waited=0 asked=0
    while :; do
        now
        open="$(boat_granted "")"
        if reason="$(answer_with_yeses)"; then
            now
            reason="$(boat_grant extend "$reason" "$LONGEST" "" "$open")" && return 0
            [ "$?" != 5 ] || { log "$reason"; return 5; }
        elif [ "$?" = 5 ]; then log "$reason"; return 5; fi
        case "$reason" in
            limits-unreadable)
                [ "$asked" = 0 ] || break
                asked=1 ;;
            included-hours)
                [ "$waited" -lt 60 ] && [ "$open$(boat_granted "")" != "[][]" ] || break
                pause 5
                waited=$((waited + 5)) ;;
            *) break ;;
        esac
    done
    log "admission refused: $reason"
    return 4
}
renew() {
    [ "$PLAN" != paid100 ] || may_extend || return
    now
    [ "$(tx '{state: (.sandboxes |= map(if .id == $id and .busy.pid == $pid then .busy.until = $until else . end)),
        out: any(.sandboxes[]; .id == $id and .busy.pid == $pid)}' \
        --arg id "$1" --argjson pid "$$" --argjson until $((NOW + TIMEOUT + IDLE_TTL)))" = true ] || { log "the lease of $1 was lost"; return 1; }
    boat_cli extend "$1" --ttl $((TIMEOUT + IDLE_TTL)) </dev/null >/dev/null 2>&1 || return 1
}
release() {
    local id="$1" wt="${2-}"
    HELD="${HELD/ $id / }"
    [ "$(state_read | jq --arg id "$id" --argjson pid "$$" 'any(.sandboxes[]; .id == $id and .busy.pid == $pid)')" = true ] || return 0
    boat_cli extend "$id" --ttl "$IDLE_TTL" </dev/null >/dev/null 2>&1 || log "cannot shorten the TTL of $id; its own TTL and the reaper still stop it"
    now
    tx '.sandboxes |= map(if .id == $id and .busy.pid == $pid then .busy = null | .last_used = $now | .idle_ttl = $ttl
            | (if $wt != "" then .worktree = $wt else . end) else . end) | {state: ., out: null}' \
        --arg id "$id" --arg wt "$wt" --argjson pid "$$" --argjson now "$NOW" --argjson ttl "$IDLE_TTL" >/dev/null || log "$MALFORMED"
}
drop() {
    local slot
    slot="$(tx '([.sandboxes[] | select(.id == $id and .busy.pid == $pid) | .slot] | first) as $s
        | {state: (.sandboxes |= map(if .slot == $s then .state = "reaping" | .busy = null else . end)), out: $s}' \
        --arg id "$1" --argjson pid "$$")" || return 2
    HELD="${HELD/ $1 / }"
    [ "$slot" != null ] || return 0
    slot="$(jq -r . <<<"$slot")"
    end_sandbox "$1" "$slot" && forget "$slot"
}

manifest() {
    local wt="$1" out="$2" p
    git -C "$wt" ls-files -co --exclude-standard -z >"$out.z" || return 1
    while IFS= read -r -d '' p; do
        [ -f "$wt/$p" ] || continue
        secret_path "$p" && continue
        printf '%s\0' "$p" || return 1
    done <"$out.z" >"$out"
}

HEAD_ID=none BASE=none
commits() {
    HEAD_ID="$(git -C "$1" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || HEAD_ID=none
    BASE="$(ref="$(cd "$1" && cr_default_base_ref)" && git -C "$1" merge-base HEAD "$ref" 2>/dev/null)" || BASE=none
}
judge() {
    local list="$3" name names="" where=worktree note=""
    session_files "$@" >"$list.sessions" || { log "cannot check the files for recorded sessions; nothing is copied"; return 2; }
    while IFS= read -r -d '' name; do names="$names, $(printf '%q' "$name")"; done <"$list.sessions"
    [ -n "$names" ] || return 0
    if [ -n "$PAYLOAD" ]; then where="payload folder"; elif [ "$BASE" = none ]; then note=" (origin/main is not known here, so committed test data was judged too)"; fi
    log "refused copy: ${names#, }: recorded sessions don't belong in a copy, and a file that cannot be read counts as one; move it out of the $where, then start the copy again$note"
    return 2
}
check_worktree() {
    commits "$WT"
    manifest "$WT" "$SCRATCH/check" || die 2 "cannot read the worktree files"
    judge "$WT" "$BASE" "$SCRATCH/check" || exit 2
}
list_worktree() {
    commits "$1"
    manifest "$1" "$2"
}
keep_list() {
    local id="$1" names="$2" part="$SCRATCH/copy.$1" f
    now
    (umask 077 && printf 'started %s\nhead %s\nbase %s\nsandbox %s\n\n' "$(jq -rn --argjson t "$NOW" '$t | todate')" "$HEAD_ID" "$BASE" "$id" >"$part") &&
        python3 -I -c 'import sys
names = sys.stdin.buffer.read().replace(b"\\", b"\\\\").replace(b"\n", b"\\n")
sys.stdout.buffer.write(names.replace(b"\0", b"\n"))' <"$names" >>"$part" && mv "$part" "$POOL/copy-$NOW-$id-$RANDOM.txt" ||
        { log "cannot write the list of the copied files; nothing is copied"; return 2; }
    for f in "$POOL"/copy-*.txt; do
        if [[ "$f" =~ /copy-([0-9]{1,12})-[A-Za-z0-9_-]+-[0-9]+\.txt$ ]] && [ -f "$f" ] && [ ! -L "$f" ] &&
            [ $((NOW - 10#${BASH_REMATCH[1]})) -gt $((14 * 86400)) ]; then rm -f "$f"; fi
    done
    return 0
}

IFS= read -r -d '' TREE_PY <<'PY' || true
import glob, hashlib, json, os, shutil, stat, sys, tempfile

ME = os.getuid()

def blob(path, size):
    h = hashlib.sha1(b"blob %d\0" % size)
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def text(raw):
    return raw.decode("latin-1")

def record(path, st, exact):
    if stat.S_ISLNK(st.st_mode):
        return ["l", text(os.readlink(path))]
    if stat.S_ISREG(st.st_mode):
        mode = "%o" % stat.S_IMODE(st.st_mode) if exact else "755" if st.st_mode & 0o100 else "644"
        return ["f", mode, blob(path, st.st_size)]
    if stat.S_ISDIR(st.st_mode):
        return ["d", "%o" % stat.S_IMODE(st.st_mode) if exact else "755"]
    return ["?"]

def lines(entries):
    return b"".join(json.dumps([text(k)] + entries[k]).encode() + b"\n" for k in sorted(entries))

def digest(data):
    print("DIGEST " + hashlib.sha256(data).hexdigest())

def expected(root, listing):
    entries = {}
    with open(listing, "rb") as f:
        names = f.read().split(b"\0")
    for name in filter(None, names):
        full = os.path.join(root, name)
        entries[name] = record(full, os.lstat(full), False)
        while b"/" in name:
            name = name.rsplit(b"/", 1)[0]
            entries[name] = ["d", "755"]
    return entries

def walk(root, prefix, entries):
    for name in os.listdir(root):
        full, rel = os.path.join(root, name), prefix + name
        if rel == b".git":
            continue
        st = os.lstat(full)
        entries[rel] = record(full, st, True) if st.st_uid == ME else ["?"]
        if stat.S_ISDIR(st.st_mode):
            walk(full, rel + b"/", entries)
    return entries

def unlock(name, parent=None):
    path_only = getattr(os, "O_PATH", 0)
    if not path_only:
        os.chmod(name, 0o700, dir_fd=parent, follow_symlinks=False)
        return
    fd = os.open(name, path_only | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        os.chmod("/proc/self/fd/%d" % fd, 0o700)
    finally:
        os.close(fd)

def stop(error):
    raise error

def modes(root):
    for _, _, files, parent in os.fwalk(root, onerror=stop):
        if stat.S_IMODE(os.fstat(parent).st_mode) != 0o755:
            os.fchmod(parent, 0o755)
        for name in files:
            st = os.stat(name, dir_fd=parent, follow_symlinks=False)
            if not stat.S_ISREG(st.st_mode):
                continue
            mode = 0o755 if st.st_mode & stat.S_IXUSR else 0o644
            if stat.S_IMODE(st.st_mode) == mode:
                continue
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
            try:
                current = os.fstat(fd)
                if not os.path.samestat(st, current) or current.st_nlink != 1:
                    raise OSError("checkout file changed")
                os.fchmod(fd, mode)
            finally:
                os.close(fd)

def reuse(src, dst, entry):
    st = os.lstat(src)
    if not stat.S_ISREG(st.st_mode):
        return False
    with open(src, "rb") as source, open(dst, "xb") as target:
        shutil.copyfileobj(source, target)
        target.flush()
        os.utime(target.fileno(), ns=(st.st_atime_ns, st.st_mtime_ns))
        os.fchmod(target.fileno(), int(entry[1], 8))
    return blob(dst, os.lstat(dst).st_size) == entry[2]

def extra(top, want):
    unlock(top)
    found = 0
    for here, dirs, files, fd in os.fwalk(top, onerror=stop):
        for name in dirs + files:
            rel = os.path.relpath(os.path.join(here, name), top)
            if stat.S_ISDIR(os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode):
                unlock(name, fd)
            elif rel not in want and rel.split(b"/")[0] != b".git":
                found += 1
    return found

def rebuild(root, want):
    hold = tempfile.mkdtemp(prefix=b".pool-old-", dir=os.path.dirname(root))
    old = os.path.join(hold, b"tree")
    os.rename(root, old)
    os.mkdir(root)
    have, real = set(), {b""}
    for rel in sorted(want):
        entry, src, dst = want[rel], os.path.join(old, rel), os.path.join(root, rel)
        inside = os.path.dirname(rel) in real
        if entry[0] == "d":
            os.mkdir(dst)
            if inside and os.path.isdir(src) and not os.path.islink(src):
                real.add(rel)
        elif entry[0] == "l":
            if inside and os.path.islink(src) and text(os.readlink(src)) == entry[1]:
                os.symlink(os.readlink(src), dst)
                have.add(rel)
        else:
            try:
                good = inside and reuse(src, dst, entry)
            except OSError:
                good = False
            if good:
                have.add(rel)
            elif os.path.lexists(dst):
                os.unlink(dst)
    removed = extra(old, want)
    shutil.rmtree(hold)
    return have, removed

def kept(listing):
    with open(listing, "rb") as f:
        return {row[0].encode("latin-1"): row[1:] for row in map(json.loads, f.read().splitlines())}

verb, args = sys.argv[1], [os.fsencode(a) for a in sys.argv[2:]]
if verb == "expected":
    sys.stdout.buffer.write(lines(expected(args[0], args[1])))
elif verb == "sum":
    with open(args[0], "rb") as f:
        digest(f.read())
elif verb == "modes":
    modes(args[0])
    print("OK")
elif verb == "walk":
    if not stat.S_ISDIR(os.lstat(args[0]).st_mode):
        sys.exit(1)
    digest(lines(walk(args[0], b"", {})))
elif verb == "prune":
    if not stat.S_ISDIR(os.lstat(args[0]).st_mode):
        sys.exit(1)
    want = kept(os.path.join(args[1], b"keep"))
    shutil.rmtree(args[1])
    for left in glob.glob(glob.escape(args[0]) + b"-ctl-*"):
        extra(left, {})
        shutil.rmtree(left)
    have, removed = rebuild(args[0], want)
    need = [k for k in sorted(want) if want[k][0] != "d" and k not in have]
    for k in need:
        print(json.dumps(text(k)))
    print("END %d %d" % (len(need), removed))
elif verb == "need":
    want = kept(args[0])
    with open(args[1], "rb") as f:
        answer = f.read().splitlines()
    end = answer[-1].split()
    if len(end) != 3 or end[0] != b"END" or int(end[1]) != len(answer) - 1:
        sys.exit(1)
    for row in answer[:-1]:
        name = json.loads(row).encode("latin-1")
        if want[name][0] == "d":
            sys.exit(1)
        sys.stdout.buffer.write(b"./" + name + b"\0")
    with open(args[2], "w") as f:
        f.write("%d %d\n" % (len(answer) - 1, int(end[2])))
PY

tree_local() { python3 -I -c "$TREE_PY" "$@"; }
tree_remote() {
    local id="$1" out
    shift
    out="$(boat_cli exec "$id" --json --timeout 300 -- sh -c 'PATH=/usr/bin:/bin
        command -v python3 >/dev/null || { echo no-python3; exit 0; }
        exec python3 -I -c "$0" "$@"' "$TREE_PY" "$@" </dev/null 2>/dev/null)" || return 1
    if jq -e '.exitCode == 0 and .stdoutTruncated == false and .stdout == "no-python3\n"' <<<"$out" >/dev/null 2>&1; then
        log "python3 is missing on $id"
        return 127
    fi
    jq -ej 'select(.exitCode == 0 and .stdoutTruncated == false) | .stdout' <<<"$out" 2>/dev/null
}
as_committed() (
    objects=$(git -C "$1" rev-parse --path-format=absolute --git-path objects) && dir="$2" || return 1
    shift 2
    export GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ATTR_NOSYSTEM=1
    [ -d "$dir" ] || git init -q --bare --template= "$dir" || return 1
    git --git-dir="$dir" -c core.attributesFile=/dev/null "$@"
)
send_files() {
    local id="$1" wt="$2" list="$3" w="$SCRATCH/sync.$1" st
    [ -s "$list" ] || return 0
    mkdir -p "$list.stage" || return 1
    if [ -n "$SEND_HEAD" ]; then
        as_committed "$wt" "$list.git" --work-tree="$list.stage" read-tree "$SEND_HEAD" &&
            as_committed "$wt" "$list.git" --work-tree="$list.stage" checkout-index -f --prefix="$list.stage/" -z --stdin <"$list" ||
            { log "cannot stage the committed files"; return 1; }
    else
        tar -C "$wt" --null -T "$list" -cf - | tar -C "$list.stage" -xf -
        st=("${PIPESTATUS[@]}")
        if [ "${st[0]}" -ne 0 ] || [ "${st[1]}" -ne 0 ]; then log "cannot stage the changed files"; return 1; fi
    fi
    judge "$wt" "$BASE" "$list" "$list.stage" || return 2
    repo="$wt" scan_rest "$list.stage" >/dev/null 2>&1 || { scan_refused; return 1; }
    if [ "$list" = "$w.all" ]; then tree_local modes "$list.stage" >/dev/null || return 1; fi
    may_send || return 1
    boat_cli push "$id" "$list.stage" --to "$DEST" </dev/null >/dev/null 2>"$w.err" || { log "the push to $id did not complete: $(cli_reason "$w.err")"; return 1; }
}
record_checkout() {
    local answer url rc=0
    answer="$(tree_remote "$1" modes "$DEST")" || rc=$?
    if [ "$rc" != 127 ] || [ "$2" != full ]; then
        [ "$rc" = 0 ] && [ "$answer" = OK ] || { log "cannot record the synced checkout on $1: cannot set file modes"; return 1; }
    fi
    url="$(public_url "$3")" || url=""
    boat_cli exec "$1" --cwd "$DEST" --timeout 300 -- sh -c 'rm -rf .git && git init -q . &&
        { [ -z "$1" ] || { git remote add origin "$1" && git remote set-url --push origin no-push; }; } && git add -A && git -c maintenance.auto=false -c user.name=pool -c user.email=pool@localhost commit -q --allow-empty -m sync' sh "$url" \
        </dev/null >/dev/null 2>&1 || { log "cannot record the synced checkout on $1"; return 1; }
}
sync_difference() {
    local id="$1" wt="$2" w="$SCRATCH/sync.$1" ctl="$DEST-ctl-$$-$RANDOM" answer want changed removed
    tree_local expected "$wt" "$w.paths" >"$w.keep" 2>/dev/null || { log "cannot list the worktree files"; return 1; }
    { want=$(jq -r 'select(.[1] == "l") | .[2]' "$w.keep") && scan_words "$want"; } >/dev/null 2>&1 || { scan_refused; return 1; }
    rm -rf "$w.ctl" && mkdir -p "$w.ctl" && cp "$w.keep" "$w.ctl/keep" || return 1
    may_send || return 1
    boat_cli push "$id" "$w.ctl" --to "$ctl" </dev/null >/dev/null 2>"$w.err" || { log "the push to $id did not complete: $(cli_reason "$w.err")"; return 1; }
    tree_remote "$id" prune "$DEST" "$ctl" >"$w.answer" || { log "cannot compare the checkout on $id"; return 1; }
    tree_local need "$w.keep" "$w.answer" "$w.counts" >"$w.need" 2>/dev/null || { log "the compare on $id gave no readable answer"; return 1; }
    send_files "$id" "$wt" "$w.need" || return $?
    record_checkout "$id" warm "$wt" || return 1
    want="$(tree_local sum "$w.keep")" && [ -n "$want" ] || return 1
    answer="$(tree_remote "$id" walk "$DEST")" || { log "cannot compare the checkout on $id"; return 1; }
    [ "$answer" = "$want" ] || { log "the checkout on $id differs from a full copy, or the compare gave no readable answer"; return 1; }
    read -r changed removed <"$w.counts" || return 1
    log "synced $changed changed, $removed removed to $id"
}
sync_whole() {
    local id="$1" wt="$2" w="$SCRATCH/sync.$1" p n=0
    boat_cli exec "$id" --timeout 120 -- sh -c 'rm -rf "$1" "$1"-ctl-* "${1%/*}"/.pool-old-*' sh "$DEST" </dev/null >/dev/null 2>&1 || { log "cannot clear the checkout on $id"; return 1; }
    while IFS= read -r -d '' p; do printf './%s\0' "$p" || return 1; n=$((n + 1)); done <"$w.paths" >"$w.all"
    send_files "$id" "$wt" "$w.all" || return $?
    record_checkout "$id" full "$wt" || return 1
    log "synced $n changed, 0 removed to $id"
}
seed_checkout() {
    local url
    [ "$BASE" != none ] && url="$(public_url "$2")" && may_send || return 1
    CLI_SECS=60 boat_cli exec "$1" --timeout 30 -- sh -c 'bare_git() { env -i PATH="$PATH" HOME=/nonexistent GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 git "$@"; }
        rm -rf "$1" && bare_git init -q --template= "$1" && cd "$1" && bare_git fetch -q --no-tags --depth=1 "$2" "$3" && bare_git checkout -q --detach FETCH_HEAD' sh "$DEST" "$url" "$BASE" \
        </dev/null >/dev/null 2>&1 && log "fetched the base commit on $1"
}
sync_tree() {
    local id="$1" wt="$2" prev="$3" rc
    list_worktree "$wt" "$SCRATCH/sync.$id.paths" || { log "cannot read the worktree files"; return 1; }
    keep_list "$id" "$SCRATCH/sync.$id.paths" || return 2
    if [ -n "$prev" ] || seed_checkout "$id" "$wt"; then
        sync_difference "$id" "$wt"
        rc=$?
        case "$rc" in 0 | 2) return "$rc" ;; esac
        [ ! -e "$SCRATCH/refused" ] || return 1
        log "copying the whole checkout to $id"
    fi
    sync_whole "$id" "$wt"
}
stage_files() (
    shopt -s dotglob nullglob
    stage="$2"
    CDPATH='' cd -P -- "$1" && dir="$(pwd -P)" || { echo "it cannot be entered"; exit 1; }
    set -- *
    [ "$#" -gt 0 ] || { echo "it holds no file"; exit 1; }
    for name in "$@"; do
        ! secret_path "$dir/$name" || { printf 'it holds the fenced name %q' "$name"; exit 1; }
        { [ -f "$name" ] && [ ! -L "$name" ]; } || { printf '%q is not a plain file' "$name"; exit 1; }
    done
    cp -P "${@/#/./}" "$stage/" || { echo "its files cannot be copied"; exit 1; }
    for name in "$@"; do
        { [ -f "$stage/$name" ] && [ ! -L "$stage/$name" ]; } || { printf '%q is not a plain file' "$name"; exit 1; }
    done
    printf '%s\0' "$@" >"$stage.list" || { echo "its file list cannot be written"; exit 1; }
)
send_payload() {
    keep_list "$1" "$SCRATCH/payload.list" || return 2
    may_send || return 1
    boat_cli exec "$1" --timeout 120 -- rm -rf "$DEST" </dev/null >/dev/null 2>&1 || { log "cannot clear the payload on $1"; return 1; }
    boat_cli push "$1" "$SCRATCH/payload" --to "$DEST" </dev/null >/dev/null 2>"$SCRATCH/push.err" ||
        { log "the push to $1 did not complete: $(cli_reason "$SCRATCH/push.err")"; return 1; }
}
prepare() { if [ -n "$PAYLOAD" ]; then send_payload "$1"; else sync_tree "$1" "$WT" "$LEASE_WT"; fi; }
run_end() {
    tail -n 1 "$1" | jq -Rr 'fromjson? | objects | select(.type == "exit" or (has("type") | not) and has("exitCode"))
        | [if .timedOut == true then "timed-out" else .status // "exited" end, .exitCode // ""] | map(tostring) | join(" ")'
}
run_says() { jq -rj --arg k "$2" 'if .type == $k then .data elif has($k) then .[$k] else empty end' "$1" 2>/dev/null; }
remote() {
    local id="$1" frames="$SCRATCH/frames.$BASHPID" pid="" end="" rc left until
    shift
    now
    until=$((NOW + TIMEOUT + 60))
    CLI_LONG_SECS=$((TIMEOUT + 60)) boat_cli exec "$id" --json --cwd "$DEST" --timeout "$TIMEOUT" -- sh -c 'mkdir -p ../scratch && TMPDIR="$(cd ../scratch && pwd)" && export TMPDIR && exec "$@" || exit 125' sh "$@" </dev/null >"$frames"
    rc=$?
    pid="$(head -n 1 "$frames" | jq -Rr 'fromjson? | objects | select(.type == "attached") | .processId | numbers')"
    while end="$(run_end "$frames")" && [ -z "$end" ] && [ -n "$pid" ]; do
        now
        left=$((until - NOW))
        [ "$left" -gt 0 ] || break
        log "the connection to $id broke (exit $rc); reading the same run again"
        pause 5
        CLI_LONG_SECS="$left" boat_cli exec "$id" --json --attach "$pid" </dev/null >"$frames.again"
        rc=$?
        [ "$(head -c 1 "$frames.again")" != "{" ] || mv "$frames.again" "$frames"
    done
    case "$end" in
        '' | lost*)
            log "the run on $id gave no result ($(cli_reason /dev/null "$(tail -n 1 "$frames")" "$rc")); the machine is not used again"
            : >"$SCRATCH/dead.$id"
            [ "$rc" = 124 ] || rc=125 ;;
        timed-out*) rc=124 ;;
        *) if [ "$rc" = 124 ]; then :; elif [[ "${end##* }" =~ ^[0-9]+$ ]]; then rc="${end##* }"; else rc=125; fi ;;
    esac
    if [ -n "$PAYLOAD" ]; then cat "$frames"; else
        if grep -qE '"std(out|err)Truncated":true' "$frames"; then
            : >"$SCRATCH/cut"
            log "the output is not whole: Boat cut it"
        fi
        run_says "$frames" stdout
        run_says "$frames" stderr >&2
    fi
    return "$rc"
}

reap_pass() {
    local mode="$1" ttl=null all=false picked row id slot rc=0
    sweep_leases || return 2
    [ "$IDLE_SET" = 0 ] || ttl="$IDLE_TTL"
    [ "$mode" != drain ] || all=true
    now
    picked="$(tx '.sandboxes |= map(if $all or (.busy == null and (.state != "warm" or ($now - .last_used) >= ($ttl // .idle_ttl)))
            then (if .state == "warm" then .state = "reaping" else . end) | .busy = {pid: $pid, since: $now, until: ($now + 300)} | .mine = true else . end)
        | {state: (.sandboxes |= map(del(.mine))), out: [.sandboxes[] | select(.mine) | {slot, id}]}' \
        --argjson now "$NOW" --argjson ttl "$ttl" --argjson pid "$$" --argjson all "$all")" || return 2
    while IFS= read -r row; do
        [ -n "$row" ] || continue
        id="$(jq -r '.id // empty' <<<"$row")" slot="$(jq -r .slot <<<"$row")"
        if [ -n "$id" ]; then
            if end_sandbox "$id" "$slot"; then forget "$slot"; log "deleted $id"; else rc=6; log "cannot delete $id; it stays recorded"; fi
        elif reconcile_slot "$slot"; then forget "$slot"
        else rc=6; log "slot $slot is unresolved; it stays recorded"; fi
    done < <(jq -c '.[]' <<<"$picked")
    [ "$mode" != quiet ] || return "$rc"
    reap_unrecorded recorded || rc=6
    return "$rc"
}
tidy() {
    reap_pass quiet
    [ "$?" != 2 ] || die 2 "$MALFORMED"
}
launch_watcher() {
    (trap '' HUP; trap - TERM; exec "$@" "$BASH" "$SELF" reap --watch --pool "$POOL_NAME" --interval "$INTERVAL" </dev/null >/dev/null 2>&1) &
}
claim_watcher() {
    local pid
    pid="$(cat "$POOL/watcher.pid" 2>/dev/null)" || pid=""
    case "$pid" in '' | *[!0-9]*) ;; *) ! kill -0 "$pid" 2>/dev/null || return 3 ;; esac
    printf '%s\n' "$$" >"$POOL/watcher.pid"
}
watcher_runs() {
    local pid args
    pid="$(cat "$POOL/watcher.pid" 2>/dev/null)" || return 1
    case "$pid" in '' | *[!0-9]*) return 1 ;; esac
    args="$(ps -ww -p "$pid" -o args= 2>/dev/null)" || return 1
    case "$args " in *" reap --watch --pool $POOL_NAME "*) return 0 ;; esac
    return 1
}
ensure_watcher() {
    local pid claim=0
    [ "$NOWATCH" = 0 ] || return 0
    [ "$TEST" = 0 ] || [ "${HIMMEL_BOAT_POOL_AUTOWATCH:-}" = 1 ] || return 0
    with_lock "$POOL/watcher.lock" claim_watcher || claim=$?
    [ "$claim" != 3 ] || return 0
    [ "$claim" = 0 ] || ! watcher_runs || return 0
    [ "$claim" = 0 ] || log "cannot claim the pool's watcher (status $claim)"
    if [ "$claim" = 0 ] && command -v systemd-run >/dev/null 2>&1; then
        rm -f "$POOL/watcher.up"
        launch_watcher systemd-run --user --scope --quiet --collect --
        pid=$!
        for _ in $(seq 100); do
            kill -0 "$pid" 2>/dev/null && [ "$(cat "$POOL/watcher.up" 2>/dev/null)" != "$pid" ] || break
            sleep 0.1
        done
        if [ "$(cat "$POOL/watcher.up" 2>/dev/null)" = "$pid" ]; then disown "$pid" 2>/dev/null; return 0; fi
        kill "$pid" 2>/dev/null
    fi
    log "the watcher stays in this session's scope; if the session ends, end idle sandboxes with: boat-pool.sh reap --pool $POOL_NAME"
    launch_watcher
    printf '%s\n' "$!" >"$POOL/watcher.pid"
    disown "$!" 2>/dev/null || true
}

HELD=" "
INSTA_ID=""
SEND_TREE=""
SPOILED=0
SCRATCH=""
WATCHABLE=0
settle() {
    if [ "$SPOILED" = 1 ] || [ -e "$SCRATCH/dead.$1" ]; then drop "$1" || log "cannot delete $1; reap retries it"; else release "$@"; fi
}
USED=""
note_use() {
    local service machine ticket branch="" head=$HEAD_ID repo="${WT:-.}"
    [ -n "$USED" ] || return 0
    read -r service machine ticket <<<"$USED"
    USED=""
    [ "$service" = boat ] || { [ -e "$SCRATCH/began" ] && read -r USED_AT <"$SCRATCH/began"; } || return 0
    now
    [ -z "$PAYLOAD" ] || head=$(sed -n 's/^head=//p' "$SCRATCH/payload/meta")
    if git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then branch=$(git -C "$repo" symbolic-ref -q --short HEAD); fi
    [ -n "$ticket" ] || ticket=$({ printf '%s\n' "$branch" && git -C "$repo" log -1 --format=%B "$head" --; } 2>/dev/null |
        grep -ioE '(^|[^[:alnum:]])himmel-[1-9][0-9]*' | sed -n '1s/.*-//p')
    jq -cn --arg service "$service" --arg machine "$machine" --arg pool "$POOL_NAME" --arg ticket "${ticket:+HIMMEL-$ticket}" --arg branch "$branch" \
        --arg commit "$head" --argjson began "$USED_AT" --argjson ended "$NOW" --argjson exit "$1" '
        {service: $service, machine: $machine, pool: $pool, ticket: $ticket, branch: $branch, commit: $commit}
        | map_values(select(. != "" and . != "none") // null)
        | . + {began: ($began | todate), ended: ($ended | todate), minutes: (($ended - $began) / 6 | round / 10), exit: $exit}' \
        2>/dev/null >>"$POOL_ROOT/uses.jsonl" || log "cannot write who used $machine to $POOL_ROOT/uses.jsonl"
}
on_exit() {
    local rc=$? id
    trap '' INT TERM
    trap - EXIT
    INSTA_ID=${INSTA_ID:-${INSTA_PENDING:-}}
    if [ -n "$INSTA_ID" ]; then instabox_stop || [ "$MAC" = 0 ] || USED=""; fi
    # shellcheck disable=SC2046
    kill $(jobs -p) 2>/dev/null
    for id in $HELD; do settle "$id"; done
    note_use "$rc"
    if [ "$WATCHABLE" = 1 ] && state_read | jq -e '.sandboxes | length > 0' >/dev/null; then ensure_watcher; fi
    [ -z "$SCRATCH" ] || rm -rf "$SCRATCH"
    exit "$rc"
}
setup() {
    (umask 077 && mkdir -p "$POOL") || die 2 "no pool state directory"
    SCRATCH="$(mktemp -d "$POOL/scratch.XXXXXX")" || die 2 "no scratch directory" # prim-ok: the scratch stays on the pool state's disk
    pool_label || die 2 "cannot read or create the pool's label"
    trap on_exit EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}
worktree_root() {
    local top
    [ -n "$WT" ] && [ -d "$WT" ] || die 2 "--worktree must name a directory"
    WT="$(CDPATH='' cd -- "$WT" && pwd -P)" || die 2 "cannot enter the worktree"
    top="$(git -C "$WT" rev-parse --show-toplevel 2>/dev/null)" && [ "$(cd "$top" && pwd -P)" = "$WT" ] || die 2 "--worktree must be the root of a git worktree"
}
stage_payload() {
    local reason
    [ -d "$PAYLOAD" ] || die 2 "--payload must name a directory"
    mkdir "$SCRATCH/payload" || die 2 "no scratch directory"
    reason="$(stage_files "$PAYLOAD" "$SCRATCH/payload")" || die 2 "refused payload: ${reason:-the copy did not finish}"
    judge "$SCRATCH/payload" none "$SCRATCH/payload.list" || exit 2
    DEST="$PAYLOAD_DEST"
    SPOILED=1
}
idle_ids() {
    now
    state_read | jq -c --argjson now "$NOW" --arg config "$CONFIG" '[.sandboxes[] | select(.state == "warm" and .busy == null and ($now - .last_used) < .idle_ttl and .config == $config) | .id]'
}

cmd_acquire() {
    local ids awake ready fresh=""
    read_places
    boat_listed
    if [ "$PLACED" = 1 ]; then
        [ "$(bash "$PLACES_READER" entry boat | jq -r '.never // [] | length')" = 0 ] ||
            die 125 "acquire refused: vm.places limits what Boat takes, and acquire cannot see what will be sent"
    fi
    may_use
    setup
    WATCHABLE=1
    tidy
    use_image
    while :; do
        ids="$(idle_ids)" || die 2 "$MALFORMED"
        ready="$ids"
        if jq -e --arg fresh "$fresh" 'any(.[]; . != $fresh)' <<<"$ids" >/dev/null; then
            awake="$(awake_of "$ids")" || die 4 "cannot list the pool's sandboxes"
            ready="$(jq -c --argjson awake "$awake" --arg fresh "$fresh" 'map(select(. == $fresh or IN($awake[])))' <<<"$ids")" || exit 4
        fi
        [ "$(jq length <<<"$ready")" -lt "$COUNT" ] || break
        lease "" "$ready"
        case "$?" in 0) ;; 5) exit 2 ;; *) exit 4 ;; esac
        fresh="$LEASE_ID"
    done
    jq -r '.[]' <<<"$ready"
}

boat_allows() {
    local repo="${WT:-.}" never head base branch texts changes
    never="$(bash "$PLACES_READER" entry boat | jq -r '.never // [] | .[]')" || { log "boat refused: its vm.places entry cannot be read"; return 1; }
    [ -n "$never" ] || return 0
    head="$(git -C "$repo" rev-parse --verify HEAD)" || { log "boat refused: cannot tell what this run sends"; return 1; }
    if grep -qx unpublished <<<"$never"; then
        if [ -n "$WT" ]; then
            changes="$(git -C "$repo" status --porcelain --untracked-files=all)" && [ -z "$changes" ] && nothing_hidden "$repo"
        else
            [ "$(sed -n 's/^head=//p' "$SCRATCH/payload/meta" 2>/dev/null)" = "$head" ] && payload_is_head
        fi && published_head "$repo" "$head" || { log "boat refused: vm.places keeps unpublished commits off Boat"; return 1; }
        [ -z "$SEND_HEAD" ] || [ "$SEND_HEAD" = "$head" ] ||
            { log "boat refused: the head changed while the run was being prepared"; return 1; }
        [ -z "$WT" ] || SEND_HEAD=$head
    fi
    if grep -qx internal <<<"$never"; then
        { [ -n "$WT" ] || { [ "$(sed -n 's/^head=//p' "$SCRATCH/payload/meta" 2>/dev/null)" = "$head" ] && payload_is_head; }; } &&
            branch="$(git -C "$repo" symbolic-ref --short HEAD)" &&
            texts="$(git -C "$repo" log --format=%B "origin/main..$head" -- && git -C "$repo" log -1 --format=%B "$head" --)" &&
            changes="$(git -C "$repo" branch -a --contains "$head" --format='%(refname:short) %(worktreepath)')" &&
            ! internal_marked "$branch $texts $changes" || { log "boat refused: vm.places keeps internal changes off Boat"; return 1; }
    fi
}

may_send() { [ ! -e "$SCRATCH/refused" ] || return 1; [ "$PLACED" = 0 ] || boat_allows || { : >"$SCRATCH/refused"; return 1; }; }

instabox_guarded() {
    local base changed has list
    base=$(git -C "$repo" merge-base "$main" "$head") && changed=$(git -C "$repo" diff --name-only --no-renames "$base" "$head" --) &&
        has=$(git -C "$repo" ls-tree --full-tree --name-only "$main" -- scripts/ci/ci-trust-paths.txt) || return 0
    if [ -n "$has" ]; then
        list=$(git -C "$repo" show "$main:scripts/ci/ci-trust-paths.txt") && list=$(grep -vE '^[[:space:]]*(#|$)' <<<"$list") || return 0
        grep -qE -f <(printf '%s\n' "$list") <<<"$changed"
        [ "$?" = 1 ] || return 0
    fi
    grep -qiE '(gate|guard|fence|block-|hook)[^/]*(/|$)|^\.(claude|codex|agents|githooks)/|^(scripts/(hooks|trust|harnesses)|core)/|^scripts/himmel/(phase|go-phase)|(^|/)\.gitleaks\.toml$|(^|/)\.pre-commit[^/]*$' <<<"$changed"
}

instabox_policy() {
    local dir base changed list
    dir=$(jq -er '.policyDir | strings | select(startswith("/"))' <<<"$config") || { echo setting; return 1; }
    lane_config_trusted "$dir/boat-fallback.sh" && lane_config_trusted "$dir/stay-on-boat" || { echo files; return 1; }
    list=$(tr '\000 ' 'x\n' <"$dir/stay-on-boat") && [[ "$list" =~ ^[0-9]+($'\n'[0-9]+)*$ ]] || { echo list; return 1; }
    base=$(git -C "$repo" merge-base "$main" "$head") &&
        changed=$(git -C "$repo" diff --name-only --no-renames "$base" "$head" --) || { echo diff; return 1; }
    [[ "$changed" != *'"'* ]] || { echo path; return 1; }
    env -i HOME="$HOME" PATH="$PATH" LC_ALL=C GIT_NO_REPLACE_OBJECTS=1 RUN_CHANGED="$changed" RUN_COMMIT="$head" GUARD_CHANGE="${GUARD_CHANGE-}" \
        bash -s -- "$dir" "$repo" "$head" "$texts" <<'POLICY'
set -uo pipefail
. "$1/boat-fallback.sh" >/dev/null && [ "$INSTA_HOME" = "$1" ] || { echo helper; exit 1; }
! insta_may "$2" "$3" "$4" </dev/null >/dev/null || exit 0
case "${INSTA_NO:-}" in
    *"list stay-on-boat"*) echo listed ;;
    "no ticket"*) echo no-ticket ;;
    *"is INTERNAL"*) echo internal ;;
    *"files cannot be read"*) echo unreadable ;;
    *"guard or trust files"* | *"closes a gap"*) echo guard ;;
    *) echo other ;;
esac
exit 1
POLICY
}

SCAN_HEAD=""
scan_refused() { ! (set -C; : >"$SCRATCH/refused") 2>/dev/null || log "start refused: gitleaks hit or scan failed"; }

scan_rules() {
    local has=""
    [ -z "$2" ] || has=$(git -C "$1" ls-tree --full-tree --name-only "$2" -- .gitleaks.toml) || return 1
    if [ -n "$has" ]; then git -C "$1" show "$2:.gitleaks.toml"; else printf '[extend]\nuseDefault = true\n'; fi >"$SCRATCH/rules.toml"
}

scan_run() {
    local out rc=0
    out=$(gitleaks "$1" --no-color "${@:2}" 2>&1) || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 0 ] && ! grep -Eq ' ERR | WRN skipping' <<<"$out"
}

scan_words() { printf '%s\n' "$@" | scan_run stdin --no-banner --redact --config "$SCRATCH/rules.toml" --gitleaks-ignore-path "$SCRATCH"; }

IFS= read -r -d '' REST_PY <<'PY' || true
import hashlib, io, os, sys, tarfile

root, out = map(os.fsencode, sys.argv[1:3])
known = {}
for row in sys.stdin.buffer.read().split(b"\0")[:-1]:
    kind, name = row.split(b"\t", 1)
    known[name] = kind.split()[2]


def refuse(error):
    raise error


def walked():
    for top, dirs, files in os.walk(root, onerror=refuse):
        for name in files + [d for d in dirs if os.path.islink(os.path.join(top, d))]:
            yield os.path.relpath(os.path.join(top, name), root)


def put(folder, name, data):
    to = os.path.join(out, folder, os.path.normpath(b"/" + name).lstrip(b"/"))
    os.makedirs(os.path.dirname(to), exist_ok=True)
    with open(to, "xb") as f:
        f.write(data)


def members(data):
    try:
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:") as t:
            return [(os.fsencode(m.name), t.extractfile(m).read() if m.isfile() else os.fsencode(m.linkname)) for m in t if not m.isdir()]
    except tarfile.TarError:
        return None


if len(sys.argv) > 3:
    with open(sys.argv[3], "rb") as f:
        names = f.read().split(b"\0")[:-1]
else:
    names = walked()
for i, name in enumerate(names, 1):
    full = os.path.join(root, name)
    if os.path.islink(full):
        data = os.readlink(full)
    else:
        with open(full, "rb") as f:
            data = f.read()
    if hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest().encode() == known.get(name):
        continue
    inside = members(data) if name.endswith(b".tar") else None
    if inside is None:
        put(b"0", name, data)
    else:
        for n, d in inside:
            put(b"%d" % i, n, d)
PY

scan_rest() (
    dir=""
    out=$(TMPDIR="$SCRATCH" tmpdir) &&
        { [ -z "$SCAN_HEAD" ] || git -C "$repo" ls-tree -r -z --full-tree "$SCAN_HEAD"; } | python3 -I -c "$REST_PY" "$1" "$out" ${2:+"$2"} || return 1
    for dir in "$out"/*; do
        [ -d "$dir" ] || return 0
        [ ! -f "$dir/.gitleaksignore" ] || mv -f "$dir/.gitleaksignore" "$(mktemp "$dir/ignorelist.XXXXXX")" || return 1
        cd "$dir" && scan_run dir --redact --no-banner --max-archive-depth 2 --config "$SCRATCH/rules.toml" --gitleaks-ignore-path "$SCRATCH" . || return 1
    done
)

boat_scan() {
    local repo="${WT:-.}" head="" from ref="" base tree commit
    SCAN_HEAD=""
    for from in "$repo" "$REPO_ROOT"; do ref=$(cd "$from" && cr_default_base_ref) && break; done
    scan_rules "$from" "$ref" && scan_words "$@" || return 1
    if [ -n "$WT" ]; then
        head=$(git -C "$WT" rev-parse -q --verify 'HEAD^{commit}') || head=""
        [ -z "$head" ] || instabox_scan_tree || return 1
        SCAN_HEAD=$head
        scan_rest "$WT" "$SCRATCH/check"
    else
        if [ -e "$SCRATCH/payload/tree.pack" ]; then
            payload_pack && head=$commit && instabox_scan_tree || return 1
        fi
        scan_rest "$SCRATCH/payload"
    fi
}

instabox_scan_key() {
    local program
    program=$(command -v gitleaks) && [ -r "$program" ] || return 1
    (
        set -o pipefail
        { printf '%s\n' "${@#"$SCRATCH"}" && git hash-object --no-filters "$SCRATCH/rules.toml" "$program" && gitleaks version; } | git hash-object --stdin
    )
}

instabox_scan_tree() {
    local args=(dir --redact --no-banner --max-archive-depth 2 --config "$SCRATCH/rules.toml" --gitleaks-ignore-path "$SCRATCH" .) scans="$POOL_ROOT/scans"
    (umask 077 && mkdir -p "$scans") && with_lock "$scans/$head.lock" instabox_scan_once "$scans" "${args[@]}"
}

instabox_scan_once() (
    local scans="$1" key mark base="" file from=(-a) want list
    shift
    unset GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
    export GIT_NO_REPLACE_OBJECTS=1
    key=$(instabox_scan_key "$@") && [[ "$key" =~ ^[0-9a-f]{40}$ ]] || return 1
    mark="$scans/$head-$key"
    rm -rf "$SCRATCH/tree" "$SCRATCH/scan.git" && mkdir "$SCRATCH/tree" && as_committed "$repo" "$SCRATCH/scan.git" --work-tree="$SCRATCH/tree" read-tree "$head" || return 1
    [ ! -f "$mark" ] || return 0
    for file in "$scans"/*-"$key"; do
        [ ! -f "$file" ] || [ "$base" -nt "$file" ] || base="$file"
    done
    base="${base##*/}" base="${base%-"$key"}"
    if [[ "$base" =~ ^[0-9a-f]{40}$ ]] &&
        git -C "$repo" diff-tree -r --quiet "$base" "$head" -- ':(top,glob)**/.gitleaksignore' ':(top,glob)**/.gitattributes' &&
        list=$(git -C "$repo" ls-tree -r "$head") && ! grep -q '^160000 ' <<<"$list" &&
        git -C "$repo" diff-tree -r -z --name-only --no-renames --diff-filter=d "$base" "$head" >"$SCRATCH/differ"; then
        from=(-z --stdin)
    else
        as_committed "$repo" "$SCRATCH/scan.git" ls-files -z >"$SCRATCH/differ" || return 1
    fi
    as_committed "$repo" "$SCRATCH/scan.git" --work-tree="$SCRATCH/tree" -c core.symlinks=false checkout-index -f "${from[@]}" <"$SCRATCH/differ" || return 1
    want=$(tr -cd '\0' <"$SCRATCH/differ" | wc -c)
    [ "$(find "$SCRATCH/tree" -type f -print0 | tr -cd '\0' | wc -c)" -eq "$want" ] || { [ "${from[0]}" = -a ] && mark=""; } || return 1
    [ ! -f "$SCRATCH/tree/.gitleaksignore" ] || mv "$SCRATCH/tree/.gitleaksignore" "$SCRATCH/tree/$head.ignorelist" || return 1
    cd "$SCRATCH/tree" && scan_run "$@" && [ "$(instabox_scan_key "$@")" = "$key" ] || return 1
    [ -z "$mark" ] || : >"$mark"
)

instabox_fenced_change() {
    local path
    git -C "$repo" diff --name-only --no-renames -z "$1" "$head" >"$SCRATCH/changed" || return 0
    while IFS= read -r -d '' path; do
        if secret_path "$path"; then log "instabox refused: fenced path"; return 0; fi
    done <"$SCRATCH/changed"
    return 1
}

internal_marked() { grep -qE '(^|[^[:alnum:]])INTERNAL([^[:alnum:]]|$)' <<<"$1"; }

nothing_hidden() {
    local list
    list="$(git -C "$1" ls-files -v)" && ! grep -q '^[a-zS] ' <<<"$list"
}

public_url() {
    local from
    from="$(git -C "$1" remote get-url origin)" || return 1
    case "$from" in
        git@github.com:*) from="https://github.com/${from#git@github.com:}" ;;
        ssh://git@github.com/*) from="https://github.com/${from#ssh://git@github.com/}" ;;
    esac
    [[ "$from" =~ ^https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/?$ ]] && printf '%s\n' "$from"
}

public_refs() (
    from="$(public_url "$1")" && cd "$SCRATCH" || return 1
    env -i PATH="$PATH" HOME="$SCRATCH" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 GIT_CEILING_DIRECTORIES="${SCRATCH%/*}" \
        GIT_HTTP_LOW_SPEED_LIMIT=1 GIT_HTTP_LOW_SPEED_TIME=30 git ls-remote "$from" 2>/dev/null
)

published_by() {
    local known left
    known="$(cut -f 1 <<<"$3" | git -C "$1" cat-file --batch-check='%(objectname) %(objecttype)' |
        sed -nE 's/^([0-9a-f]{40}) (commit|tag)$/^\1/p')" && [ -n "$known" ] || return 1
    left="$(printf '%s\n' "$2" "$known" | git -C "$1" rev-list --stdin -n 1)" && [ -z "$left" ]
}

published_head() {
    local refs url heads
    refs="$(public_refs "$1")" || return 1
    ! published_by "$1" "$2" "$refs" || return 0
    url="$(public_url "$1")" &&
        heads="$(awk '$2 ~ /^refs\/heads\// { print $1 }' <<<"$refs" | git -C "$1" cat-file --batch-check | awk '$2 == "missing" { print $1 }')" && [ -n "$heads" ] &&
        GIT_TERMINAL_PROMPT=0 git -C "$1" fetch -q --no-tags --no-write-fetch-head --stdin "$url" <<<"$heads" >/dev/null 2>&1 &&
        published_by "$1" "$2" "$refs"
}

payload_pack() {
    local dir="$SCRATCH/payload" expected objects name end
    [ -f "$dir/meta" ] || return 1
    base=$(sed -n 's/^base=//p' "$dir/meta") && tree=$(sed -n 's/^tree=//p' "$dir/meta") &&
        commit=$(sed -n 's/^commit=//p' "$dir/meta") || return 1
    [[ "$base" =~ ^[0-9a-f]{40}$ && "$tree" =~ ^[0-9a-f]{40}$ && "$commit" =~ ^[0-9a-f]{40}$ ]] || return 1
    expected=$(printf 'tree %s\nparent %s\nauthor offbox <offbox@localhost> 0 +0000\ncommitter offbox <offbox@localhost> 0 +0000\n\noffbox\n' "$tree" "$base" |
        git hash-object -t commit --stdin) && [ "$commit" = "$expected" ] || return 1
    rm -rf "$SCRATCH/pack" && mkdir "$SCRATCH/pack" && objects=$(git rev-parse --path-format=absolute --git-path objects) &&
        end=$(python3 -I -c 'import hashlib, sys
data = open(sys.argv[1], "rb").read()
if hashlib.sha1(data[:-20]).digest() != data[-20:]: sys.exit(1)
print(len(data) - 20)' "$dir/tree.pack") &&
        name=$(GIT_OBJECT_DIRECTORY="$SCRATCH/pack" GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects" git index-pack --stdin --fix-thin <"$dir/tree.pack") &&
        git show-index <"$SCRATCH/pack/pack/pack-${name#*$'\t'}.idx" >"$SCRATCH/pack/index" &&
        { printf 'x x %s\n' "$commit" "$tree" && git ls-tree -r -t "$commit"; } >"$SCRATCH/pack/list" &&
        awk -v end="$end" 'NR == FNR { if ($2 != "commit") own[$3]; next } $1 < end && !($2 in own) { bad = 1 } END { exit bad }' "$SCRATCH/pack/list" "$SCRATCH/pack/index"
}

payload_is_head() {
    local tree commit
    payload_pack && [ "$tree" = "$(git rev-parse "$head^{tree}")" ] && git merge-base --is-ancestor "$base" "$head"
}

scan_commits() {
    local objects
    objects=$(git rev-parse --path-format=absolute --git-path objects) || return 1
    GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects" scan_run git --no-banner --redact --config "$SCRATCH/rules.toml" --gitleaks-ignore-path "$SCRATCH" --log-opts="$1" "$SCRATCH/scan.git"
}

scan_range() {
    local head list texts
    list=$(git rev-list "$1") && texts=$(git log -m --name-only --format='%an <%ae>%n%cn <%ce>%n%B' "$1" --) && scan_words "$texts" || return 1
    for head in $list; do instabox_scan_tree || return 1; done
    scan_commits "$1"
}

instabox_payload() { scan_commits "$base..$head" && scan_rest "$SCRATCH/payload"; }

instabox_eligible() {
    local repo="${WT:-.}" origin texts barred branch changes aliases main rule named names base
    [ -z "$ENVIRONMENT$FROM" ] || { log "instabox refused: Boat image requested"; return 1; }
    [ -n "$WT" ] || [ "$PLACES" = instabox ] || grep -q '^head=' "$SCRATCH/payload/meta" 2>/dev/null || return 1
    head=$(git -C "$repo" rev-parse --verify HEAD) && origin=$(git -C "$repo" remote get-url origin) ||
        { log "instabox refused: cannot read the commit or its origin"; return 1; }
    branch=$(git -C "$repo" symbolic-ref -q --short HEAD) || branch=""
    [ -n "$WT$branch" ] || { log "instabox refused: a payload needs a branch"; return 1; }
    case "$origin" in
        git@github.com:*) origin="https://github.com/${origin#git@github.com:}" ;;
        ssh://git@github.com/*) origin="https://github.com/${origin#ssh://git@github.com/}" ;;
    esac
    [ "${origin%.git}" = "$url" ] || { log "instabox refused: another repository"; return 1; }
    if [ -n "$WT" ]; then
        changes=$(git -C "$repo" status --porcelain --untracked-files=all) && [ -z "$changes" ] ||
            { log "instabox refused: needs a clean worktree"; return 1; }
        [ "$head" = "$HEAD_ID" ] || { log "instabox refused: the head changed since the files were checked"; return 1; }
        nothing_hidden "$repo" || { log "instabox refused: a file is hidden from git"; return 1; }
    else
        [ "$(sed -n 's/^head=//p' "$SCRATCH/payload/meta" 2>/dev/null)" = "$head" ] ||
            { log "instabox refused: payload does not name HEAD"; return 1; }
        [ ! -e "$SCRATCH/payload/models.tar" ] || { log "instabox refused: the payload holds files that stay on Boat"; return 1; }
    fi
    main=$(public_refs "$repo" | awk '$2 == "HEAD" { print $1 }') && [[ "$main" =~ ^[0-9a-f]{40}$ ]] &&
        { git -C "$repo" cat-file -e "$main^{commit}" 2>/dev/null ||
            git -C "$repo" fetch -q --no-tags --no-write-fetch-head "$url" "$main" >/dev/null 2>&1; } ||
        { log "instabox refused: cannot read the public main"; return 1; }
    texts=$(git -C "$repo" log --format=%B "$main..$head" -- && git -C "$repo" log -1 --format=%B "$head" --) &&
        barred=$(bash "$HERE/../google/google-pool.sh" never-boat </dev/null 2>/dev/null) && [ -n "$barred" ] ||
        { log "instabox refused: cannot check barred tickets"; return 1; }
    aliases=$(git -C "$repo" branch -a --contains "$head" --format='%(refname:short) %(worktreepath)') || return 1
    texts="$branch $texts"
    named="$texts"
    if [ -z "$branch" ] && ! git -C "$repo" merge-base --is-ancestor "$head" "$main"; then
        names=$(git -C "$repo" for-each-ref --contains "$head" --format='%(refname:short)' refs/heads refs/remotes) || return 1
        named="$named $names" texts="$texts $names $aliases"
    fi
    ticket=$(grep -ioE '(^|[^[:alnum:]])himmel-[1-9][0-9]*' <<<"$named" | sed -n '1s/.*-//p')
    if ! published_head "$repo" "$head"; then
        jq -e '.never // [] | index("unpublished") | not' <<<"$config" >/dev/null ||
            { log "instabox refused: vm.places keeps unpublished commits off InstaBox"; return 1; }
        ! instabox_guarded ||
            { log "instabox refused: unpublished change to guard or trust files"; return 1; }
        if [ -n "$WT" ]; then
            changes=$(git -C "$repo" merge-base "$main" "$head") && ! instabox_fenced_change "$changes" ||
                { log "instabox refused: the unpublished change cannot be cleared"; return 1; }
            SEND_TREE=$changes
        fi
        texts="$texts $aliases"
    fi
    if [ -z "$ticket" ] || internal_marked "$texts $aliases"; then
        log "instabox refused: unknown ticket or internal change"; return 1
    fi
    printf '%s\n' "$texts" | tr -cs '0-9' '\n' | sed 's/^0*//' >"$SCRATCH/numbers" || return 1
    printf '%s\n' "$barred" | sed 's/^0*//' >"$SCRATCH/barred" || return 1
    grep -Fx -f "$SCRATCH/barred" "$SCRATCH/numbers" >/dev/null
    [ "$?" = 1 ] || { log "instabox refused: barred ticket"; return 1; }
    rule=$(instabox_policy 2>/dev/null) ||
        { log "instabox refused: shared guard policy or barred list denied the change or is unavailable (rule: ${rule:-other})"; return 1; }
    [ -n "$WT" ] || [ ! -e "$SCRATCH/payload/tree.pack" ] || payload_pack 2>/dev/null || { scan_refused; exit 125; }
    [ -n "$WT" ] || { payload_is_head && ! instabox_fenced_change "$base"; } || { log "instabox refused: payload verification failed"; return 1; }
    { scan_rules "$repo" "$main" && scan_words "$@" && instabox_scan_tree && { [ -n "$WT" ] || instabox_payload; }; } >/dev/null 2>&1 ||
        { scan_refused; exit 125; }
    [ -z "$SEND_TREE" ] || instabox_pack || { log "instabox refused: cannot pack the change"; return 1; }
}

instabox_entry() {
    # shellcheck source=lib/provider-instabox.sh
    . "$HERE/lib/provider-instabox.sh" || die 125 "cannot load the second service"
    config=$(bash "$PLACES_READER" entry instabox) && config=$(jq -ce '
        def name: type == "string" and test("^[A-Za-z0-9][A-Za-z0-9_-]*$");
        def positive: type == "number" and . >= 1 and . == floor;
        select((.org | name) and (.snapshot | . == null or name) and (.atOnce | positive) and (.startsPerDay | positive)
            and (.policyDir | type == "string" and startswith("/"))
            and (.repository | type == "string" and test("^https://github.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")))' <<<"$config" 2>/dev/null) ||
        { log "instabox refused: the vm.places entry needs org, repository, policyDir, atOnce and startsPerDay"; return 1; }
    org=$(jq -r .org <<<"$config") snapshot=$(jq -r '.snapshot // empty' <<<"$config") url=$(jq -r .repository <<<"$config")
}

offer_instabox() {
    local config org snapshot ticket rc kind="" home rented
    log "starting instabox"
    instabox_entry && { [ "$MAC" = 0 ] || instabox_mac_set; } && instabox_eligible "$@" || return 1
    if [ "$MAC" = 1 ]; then
        snapshot=$(jq -r .snapshot <<<"$rented")
        kind=_mac
    elif [ -z "$snapshot" ]; then
        snapshot=$TEST_IMAGE
        instabox_has_image "$org" "$snapshot" ||
            { log "instabox refused: no snapshot $snapshot in this workspace; name yours as snapshot on the instabox entry of vm.places"; return 1; }
    fi
    machine=$(od -An -tx1 -N10 /dev/urandom | tr -d ' \n') && [ "${#machine}" = 20 ] || return 1
    machine="pool-$ticket-$machine"
    dest="/data/home/$machine"
    (umask 077 && mkdir -p "$POOL_ROOT") || return 1
    INSTA_PENDING=$machine
    USED="instabox $machine $ticket"
    with_lock "$POOL_ROOT/instabox.lock" instabox_start"$kind" "$machine" "$org" "$snapshot" "$config"
    rc=$?
    case "$rc" in
        0) read -r INSTA_ID <"$SCRATCH/id" || exit 125 ;;
        1) ;;
        *) [ "$rc" = 2 ] || INSTA_PENDING=""; [ "$MAC" = 0 ] || USED=""; die 125 "instabox start unclear for $machine; no retry" ;;
    esac
    INSTA_PENDING=""
    [ "$rc" = 0 ] || { USED=""; return 1; }
    instabox_runs "$machine" || die 125 "instabox start unclear for $machine; no retry"
    log "started instabox-$machine (slot $INSTA_ID)"
    [ "$MAC" = 1 ] || return 0
    home=$(instabox_cli exec "$INSTA_ID" -- pwd </dev/null) && [[ "$home" == /* ]] || die 125 "the rented Mac does not name its home folder"
    dest="$home/$machine"
}

lint_machine() {
    local kept="$POOL_ROOT/lint-machine" id rc
    if id=$(cat "$kept" 2>/dev/null) && INSTA_CLI_SECS=30 instabox_cli delete-after "$id" 12m --yes </dev/null >/dev/null; then
        printf '%s %s\n' "$id" "$HEAD_ID"
        return
    fi
    instabox_start "$1" "$2" "" "$3" --template ci --vcpus 8 --mem-mib 16384 --delete-after 12m
    rc=$?
    [ "$rc" = 0 ] || return "$rc"
    read -r INSTA_ID <"$SCRATCH/id" && instabox_runs "$1" && printf '%s\n' "$INSTA_ID" >"$kept" && printf '%s %s\n' "$INSTA_ID" "$HEAD_ID" || return 3
}

cmd_lint_machine() {
    local config org snapshot ticket rc head="" url="" SEND_TREE=""
    [ "$BILLED" = 1 ] || die 2 "a pool run needs --billed or HIMMEL_BILLED_OK=1"
    worktree_root
    read_places
    [[ "$PLACES" == *instabox* ]] || die 125 "vm.places does not name InstaBox"
    setup
    check_worktree
    instabox_entry && instabox_eligible || exit 125
    INSTA_PENDING="shellcheck-$(od -An -tx1 -N10 /dev/urandom | tr -d ' \n')"
    with_lock "$POOL_ROOT/lint-machine.lock" lint_machine "$INSTA_PENDING" "$org" "$config"
    rc=$?
    [ "$rc" -gt 1 ] || INSTA_PENDING=""
    [ "$rc" = 0 ] || die 125 "no InstaBox machine for ShellCheck"
}

cmd_scan() {
    local repo=.
    [ -n "$PAYLOAD" ] || die 2 "$USAGE"
    setup
    stage_payload
    { boat_scan "$@" && { [ -z "$COMMITS" ] || scan_range "$COMMITS"; }; } >/dev/null 2>&1 ||
        { scan_refused; exit 125; }
}

green_file() {
    local changes tree HEAD_ID BASE
    GREEN=""
    [ -n "$WT" ] && [ -z "$MODEL_KEY" ] && nothing_hidden "$WT" && changes=$(git -C "$WT" status --porcelain --untracked-files=all) && [ -z "$changes" ] &&
        tree=$(git -C "$WT" rev-parse 'HEAD^{tree}') || return 1
    commits "$WT"
    GREEN="$POOL_ROOT/green/$(printf '%s\0' "$tree" "$BASE" "$TYPE/$ENVIRONMENT/$FROM/$MAC" "$@" | sha256sum | cut -c1-64)"
    [[ "$GREEN" =~ /[0-9a-f]{64}$ ]]
}
answer_from_green() {
    local first
    [ ! -d "$POOL_ROOT/green" ] || find "$POOL_ROOT/green" -type f -mtime +6 -delete
    [ "$AGAIN" = 0 ] && green_file "$@" && [ -f "$GREEN" ] && IFS= read -r first <"$GREEN" || return 1
    log "already green: $first; no machine is started (--again runs it)"
    tail -n +2 "$GREEN"
}
keep_green() {
    local code="$1" was="$2" said="$3" place="$4" dir="$POOL_ROOT/green"
    shift 4
    [ -n "$was" ] && [ "$code" != 125 ] || return 0
    rm -f "$was"
    [ "$code" = 0 ] && [ ! -e "$SCRATCH/cut" ] && green_file "$@" && [ "$GREEN" = "$was" ] || return 0
    now
    (umask 077 && mkdir -p "$dir" &&
        { printf 'commit %s on %s, %s, output sha256 %s\n' "$HEAD_ID" "$place" "$(jq -rn --argjson at "$NOW" '$at | todate')" "$(sha256sum <"$said" | cut -c1-64)" &&
            cat "$said"; } >"$GREEN.$$" && mv "$GREEN.$$" "$GREEN") || log "cannot keep the green result in $dir"
}

cmd_run() {
    local green="" rc tries=0 offered=0 head="" machine="" dest="" url="" seen="" left=0
    [ "$#" -ge 1 ] || die 2 "$USAGE"
    [ -n "$PAYLOAD" ] || worktree_root
    read_places
    [ "$BOAT_ONLY" = 0 ] || [ "$PLACED" = 0 ] || { boat_listed; PLACES=boat; }
    [ "$MAC" = 0 ] || [[ "$PLACES" == *instabox* ]] || die 125 "no Mac is rented: vm.places does not name InstaBox"
    [ "$NO_BOAT" = 0 ] || { [[ "$PLACES" == *instabox* ]] || die 2 "--no-boat needs InstaBox in vm.places"; PLACES=instabox; }
    if [ -n "$MODEL_KEY" ]; then
        [[ "$PLACES" == *instabox* ]] || die 125 "a model key run needs InstaBox in vm.places"
        PLACES=instabox
    fi
    if [[ "$PLACES" == instabox* ]]; then
        [ "$BILLED" = 1 ] || die 2 "a pool run needs --billed or HIMMEL_BILLED_OK=1"
    else may_use; fi
    setup
    WATCHABLE=1
    if [ -n "$PAYLOAD" ]; then stage_payload; else check_worktree; fi
    if answer_from_green "$@"; then exit 0; fi
    ! green_file "$@" || green="$GREEN"
    if [ "$PLACED" = 1 ] && [ "$PLACES" != instabox ] && ! boat_allows; then
        [[ "$PLACES" == *instabox* ]] || exit 125
        PLACES=instabox
    fi
    case "$PLACES" in
        instabox) offer_instabox "$@" || exit 125 ;;
        "instabox boat") offer_instabox "$@" || { may_use && tidy; } ;;
        *) tidy ;;
    esac
    [ -n "$INSTA_ID" ] || use_image
    local before=""
    [ -z "$WT" ] || before=$(git -C "$WT" rev-parse HEAD 2>/dev/null)
    [ -n "$INSTA_ID" ] || boat_scan "$@" >/dev/null 2>&1 || { scan_refused; exit 125; }
    while [ -z "$INSTA_ID" ]; do
        pool_text
        seen="$POOL_TEXT"
        now
        USED_AT=$NOW
        lease "$WT"
        rc=$?
        [ "$rc" != 0 ] || USED="boat $LEASE_ID"
        if [ -n "$CAPACITY" ] && [ "$tries" = 0 ] && [ "$offered" = 0 ] && [ "$PLACES" = "boat instabox" ]; then
            offered=1
            if offer_instabox "$@"; then break; fi
            [ "$rc" != 4 ] || log "$CAPACITY"
        fi
        case "$rc" in
            0) ;;
            4) exit 125 ;;
            5) exit 2 ;;
            *)
                [ "$WAITED" -lt "$WAIT" ] || { log "${CAPACITY:-every sandbox is busy and the pool is full}"; exit 125; }
                left=$((WAIT - WAITED))
                pool_text
                SEEN_AFTER="$POOL_TEXT" KEPT_MOST=0 ALL_MOST=0
                now
                WAIT_NOW="$NOW"
                wait_change "$seen" 5 $((left < 60 ? left : 60)) nothing_new
                WAITED=$((WAITED + SLEPT))
                still_allowed
                tidy
                continue ;;
        esac
        renew "$LEASE_ID" && prepare "$LEASE_ID"
        rc=$?
        case "$rc" in 0) break ;; 2) exit 2 ;; esac
        [ ! -e "$SCRATCH/refused" ] || exit 125
        tries=$((tries + 1))
        drop "$LEASE_ID" || log "cannot delete $LEASE_ID; reap retries it"
        note_use 125
        case "$rc" in 4) exit 125 ;; 5) exit 2 ;; esac
        [ "$tries" -lt 2 ] || { log "two sandboxes could not be prepared"; exit 125; }
    done
    if [ -n "$INSTA_ID" ]; then
        rc=125
        if instabox_copy "$dest" "$url" "$head" "$SEND_TREE"; then instabox_run "$dest" "$@"; rc=$?; else log "instabox copy failed"; fi
        log "provider=instabox machine=$machine commit=$head exit=$rc"
        keep_green "$rc" "$green" "$SCRATCH/stdout" "InstaBox machine $machine" "$@"
        exit "$rc"
    fi
    head=""
    if [ "$PLACED" = 1 ]; then
        if [ -n "$WT" ]; then
            local changes
            head=$(git -C "$WT" rev-parse HEAD)
            [ "$head" = "$before" ] && nothing_hidden "$WT" &&
                changes=$(git -C "$WT" status --porcelain --untracked-files=all) && [ -z "$changes" ] || head=unknown
        else
            head=$(sed -n 's/^head=//p' "$SCRATCH/payload/meta" 2>/dev/null)
            payload_is_head 2>/dev/null || head=unknown
        fi
        [[ "$head" =~ ^[0-9a-f]{40}$ ]] || head=unknown
    fi
    remote "$LEASE_ID" "$@" | tee "$SCRATCH/stdout"
    rc=${PIPESTATUS[0]}
    [ -z "$head" ] || log "provider=boat machine=$LEASE_ID commit=$head exit=$rc"
    [ "$rc" != 0 ] || SPOILED=0
    [ "$rc" != 125 ] || SPOILED=1
    keep_green "$rc" "$green" "$SCRATCH/stdout" "Boat machine $LEASE_ID" "$@"
    settle "$LEASE_ID" "$WT"
    exit "$rc"
}

suite_command() {
    case "$1" in
        *.sh) printf 'bash' ;;
        *.mjs | *.js) printf 'node --test' ;;
        *) return 1 ;;
    esac
}
fanout_worker() {
    local k="$1" got="$2" id="$3" prev="$4" i=0 suite runner rc=1 ready=1
    if renew "$id"; then sync_tree "$id" "$WT" "$prev"; rc=$?; fi
    [ "$rc" = 0 ] || ready=0
    [ "$rc" != 2 ] || : >"$SCRATCH/recorded"
    while IFS= read -r suite; do
        if [ $((i % got)) -eq "$k" ]; then
            rc=125
            if [ "$ready" = 1 ] && renew "$id" && [ ! -e "$SCRATCH/refused" ]; then
                runner="$(suite_command "$suite")"
                # shellcheck disable=SC2086
                remote "$id" $runner "$suite" >"$SCRATCH/out.$i" 2>&1
                rc=$?
            fi
            if [ "$rc" = 125 ] || [ -e "$SCRATCH/dead.$id" ]; then
                ready=0
                : >"$SCRATCH/dead.$id"
            fi
            printf '%s\t%s\n' "$rc" "$id" >"$SCRATCH/rc.$i"
        fi
        i=$((i + 1))
    done <"$SCRATCH/suites"
}
cmd_fanout() {
    local suite n=0 want got=0 k=0 i=0 rc id worst=0 ids="" prev seen=""
    [ -f "$SUITES" ] || die 2 "$USAGE"
    read_places
    boat_listed
    worktree_root
    may_use
    setup
    WATCHABLE=1
    [ "$PLACED" = 0 ] || boat_allows || exit 125
    : >"$SCRATCH/suites"
    while IFS= read -r suite || [ -n "$suite" ]; do
        case "$suite" in '' | '#'*) continue ;; esac
        [[ "$suite" =~ ^[A-Za-z0-9_./-]+$ ]] && [[ "$suite" != /* ]] && [[ "/$suite/" != */../* ]] && [ -f "$WT/$suite" ] && suite_command "$suite" >/dev/null ||
            die 2 "not a runnable suite path in the worktree: $suite"
        printf '%s\n' "$suite" >>"$SCRATCH/suites"
        n=$((n + 1))
    done <"$SUITES"
    [ "$n" -gt 0 ] || die 2 "the suites file names no suite"
    check_worktree
    boat_scan "$(cat "$SCRATCH/suites")" >/dev/null 2>&1 || { scan_refused; exit 125; }
    tidy
    use_image
    want="$n"
    [ "$want" -le "$WIDTH" ] || want="$WIDTH"
    [ "$want" -le "$MAX" ] || want="$MAX"
    while [ "$got" -lt "$want" ]; do
        pool_text
        seen="$POOL_TEXT"
        lease "$WT"
        rc=$?
        if [ "$rc" = 3 ] && [ "$got" = 0 ] && [ "$WAITED" -lt "$WAIT" ]; then
            pool_text
            SEEN_AFTER="$POOL_TEXT" KEPT_MOST=0 ALL_MOST=0
            now
            WAIT_NOW="$NOW"
            wait_change "$seen" 5 $((WAIT - WAITED < 60 ? WAIT - WAITED : 60)) nothing_new
            WAITED=$((WAITED + SLEPT))
            still_allowed
            tidy
            continue
        fi
        [ "$rc" = 0 ] || break
        ids="$ids$LEASE_ID "
        printf '%s\n' "$LEASE_WT" >"$SCRATCH/prev.$LEASE_ID"
        got=$((got + 1))
    done
    [ "$got" -gt 0 ] || [ "$rc" != 5 ] || exit 125
    [ "$got" -gt 0 ] || die 4 "no sandbox could be leased; no suite ran"
    log "fanout: $n suites on $got sandboxes"
    for id in $ids; do
        prev="$(cat "$SCRATCH/prev.$id")"
        fanout_worker "$k" "$got" "$id" "$prev" &
        k=$((k + 1))
    done
    wait
    for id in $ids; do settle "$id" "$WT"; done
    while IFS= read -r suite; do
        rc="" id=""
        [ ! -f "$SCRATCH/rc.$i" ] || IFS=$'\t' read -r rc id <"$SCRATCH/rc.$i"
        case "$rc" in
            0) printf '[PASS] %s (rc=0, %s)\n' "$suite" "$id" ;;
            '' | 125)
                printf '[ERROR] %s (the pool could not run it)\n' "$suite"
                worst=125 ;;
            *)
                cat "$SCRATCH/out.$i"
                printf '[FAIL] %s (rc=%s, %s)\n' "$suite" "$rc" "$id"
                [ "$worst" = 125 ] || worst=1 ;;
        esac
        i=$((i + 1))
    done <"$SCRATCH/suites"
    [ ! -e "$SCRATCH/recorded" ] || worst=2
    [ ! -e "$SCRATCH/refused" ] || worst=125
    exit "$worst"
}

cmd_status() {
    local s limits="null" burn="[]" out
    s="$(state_read)" || die 2 "$MALFORMED"
    now
    [ ! -s "$POOL/burn.jsonl" ] || burn="$(jq -cs . "$POOL/burn.jsonl")" || die 2 "the burn log is unreadable"
    if [ -n "$BOAT_BIN" ] && [ -x "$BOAT_BIN" ]; then
        out="$(boat_cli limits --json </dev/null 2>/dev/null)" && limits="$(jq -ce 'select(type == "object")' <<<"$out" 2>/dev/null)" || limits="null"
    fi
    out="$(jq -cn --argjson s "$s" --argjson l "$limits" --argjson now "$NOW" --arg pool "$POOL_NAME" --argjson max "$MAX" --argjson budget "$DAY_BUDGET" \
        --argjson b "$burn" '
        def rate: if . == "default" then 0.036 else 0.018 end;
        {pool: $pool, max: $max,
         sandboxes: [$s.sandboxes[] | {id, state: (if .busy != null and .state == "warm" then "busy" else .state end), type,
            idle_seconds: (if .busy == null then $now - .last_used else 0 end), idle_ttl, age_seconds: ($now - .created_at), worktree}],
         starts_last_day: ([$s.starts[] | select($now - . < 86400)] | length), starts_budget: $budget,
         remote: (if $l == null then null else {starts_day_used: $l.starts.day.used, starts_day_limit: $l.starts.day.limit,
            extra_starts: $l.keepGoing.mode, vm_hours_remaining: $l.planIncluded.vmHoursRemaining} end),
         burn: {live_seconds: ([$s.sandboxes[] | select(.id != null) | $now - .created_at] | add // 0),
            ended_seconds: ([$b[].seconds] | add // 0),
            usd_estimate: ((([$s.sandboxes[] | select(.id != null) | ($now - .created_at) * (.type | rate)] | add // 0)
                + ([$b[] | .seconds * (.type | rate)] | add // 0)) / 3600 * 10000 | round / 10000)}}')" || die 2 "cannot read the pool state"
    if [ "$JSON" = 1 ]; then printf '%s\n' "$out"; return; fi
    jq -r '"pool \(.pool): \(.sandboxes | length) of \(.max) sandboxes, \([.sandboxes[] | select(.state == "warm")] | length) idle, \([.sandboxes[] | select(.state == "busy")] | length) busy",
        (.sandboxes[] | "  \(.id // "-")  \(.state)  idle \(.idle_seconds)s of \(.idle_ttl)s  age \(.age_seconds)s  \(.worktree)"),
        "starts in the last day: \(.starts_last_day) of \(.starts_budget) (local budget)",
        (if .remote == null then "remote limits: not read" else
            "remote: \(.remote.starts_day_used)/\(.remote.starts_day_limit) starts today, extra starts \(.remote.extra_starts), \(.remote.vm_hours_remaining) included VM-hours left" end),
        "burn: \(.burn.live_seconds) VM-seconds live, \(.burn.ended_seconds) ended, about \(.burn.usd_estimate) USD"' <<<"$out"
}

cmd_reap() {
    local rc left next ttl
    need_cli
    setup
    if [ "$WATCH" = 0 ]; then
        reap_pass full
        rc=$?
        [ "$rc" != 2 ] || die 2 "$MALFORMED"
        exit "$rc"
    fi
    printf '%s\n' "$$" >"$POOL/watcher.pid"
    printf '%s\n' "$$" >"$POOL/watcher.up"
    while :; do
        reap_pass quiet
        [ "$?" != 2 ] || die 2 "$MALFORMED"
        now
        pool_text
        ttl=null
        [ "$IDLE_SET" = 0 ] || ttl="$IDLE_TTL"
        next="$(state_read | jq -r --argjson ttl "$ttl" '"\(.sandboxes | length) \([.sandboxes[]
            | if .busy != null then .busy.until + 1 elif .state == "warm" then .last_used + ($ttl // .idle_ttl) else 0 end] | min // 0 | floor)"')" &&
            [ -n "$next" ] || die 2 "$MALFORMED"
        left="${next% *}"
        if [ "$left" = 0 ]; then rm -f "$POOL/watcher.pid"; exit 0; fi
        wait_change "$POOL_TEXT" "$INTERVAL" $((${next#* } - NOW))
    done
}

cmd_drain() {
    local rc=0 bad=0
    need_cli
    setup
    if state_read >/dev/null; then
        reap_pass drain
        rc=$?
    else
        bad=1
        log "the pool state is malformed; draining by label"
        reap_unrecorded all || rc=6
    fi
    [ "$rc" = 0 ] || die 6 "drain is incomplete; a sandbox may still run"
    if [ "$bad" = 1 ]; then
        now
        mv -f "$POOL/pool.json" "$POOL/pool.json.malformed.$NOW" || die 6 "cannot set the malformed state aside"
    fi
    rm -f "$POOL/watcher.pid"
    echo "drained"
}

BILLED=0
[ "${HIMMEL_BILLED_OK:-}" != 1 ] || BILLED=1
POOL_NAME=shared MAX=100 WIDTH=12 IDLE_TTL=1800 IDLE_SET=0 DAY_BUDGET=1000000 TIMEOUT=1800 TYPE=small ENVIRONMENT="" FROM=""
BOAT_ONLY=0 NO_BOAT=0 MAC=0 MODEL_KEY="" AGAIN=0
WT="" PAYLOAD="" COMMITS="" SUITES="" JSON=0 WATCH=0 INTERVAL=30 WAIT=3600 WAITED=0 COUNT=1 NOWATCH=0
int() { [[ "$2" =~ ^(0|[1-9][0-9]{0,6})$ ]] && [ "$2" -ge "$3" ] && [ "$2" -le "$4" ] || die 2 "$1 takes a whole number from $3 to $4"; }
verb="${1:-}"
[ "$#" -eq 0 ] || shift
while [ "$#" -gt 0 ]; do
    case "$1" in
        --) shift; break ;;
        --billed) BILLED=1; shift; continue ;;
        --model-key) MODEL_KEY=OPENROUTER_TEST_API_KEY; shift; continue ;;
        --json) JSON=1; shift; continue ;;
        --watch) WATCH=1; shift; continue ;;
        --no-watch) NOWATCH=1; shift; continue ;;
        --boat-only) BOAT_ONLY=1; shift; continue ;;
        --no-boat) NO_BOAT=1; shift; continue ;;
        --again) AGAIN=1; shift; continue ;;
        --mac) MAC=1 NO_BOAT=1 TIMEOUT=600; shift; continue ;;
    esac
    [ "$#" -ge 2 ] || die 2 "$USAGE"
    case "$1" in
        --pool) [[ "$2" =~ ^[a-z0-9-]{1,32}$ ]] || die 2 "--pool takes a short lower-case name"; POOL_NAME="$2" ;;
        --max-sandboxes) int "$1" "$2" 1 100; MAX="$2" WIDTH="$2" ;;
        --idle-ttl-secs) int "$1" "$2" 1 86400; IDLE_TTL="$2" IDLE_SET=1 ;;
        --max-starts-per-day)
            if [ "$2" = place ]; then
                DAY_BUDGET=1000000
                INCLUDED_ONLY=1
            else int "$1" "$2" 0 1000; DAY_BUDGET="$2" INCLUDED_ONLY=0; fi ;;
        --timeout) int "$1" "$2" 1 7200; TIMEOUT="$2" ;;
        --interval) int "$1" "$2" 1 3600; INTERVAL="$2" ;;
        --wait-secs) int "$1" "$2" 0 3600; WAIT="$2" ;;
        --count) int "$1" "$2" 1 100; COUNT="$2" ;;
        --type) case "$2" in small | default) TYPE="$2" ;; *) die 2 "--type is small or default" ;; esac ;;
        --environment) [[ "$2" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die 2 "--environment takes a plain name"; ENVIRONMENT="$2" ;;
        --from) [[ "$2" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] || die 2 "--from takes a plain name"; FROM="$2" ;;
        --worktree) WT="$2" ;;
        --payload) PAYLOAD="$2" ;;
        --commits) [[ "$2" =~ ^[0-9a-f]{40}\.\.[0-9a-f]{40}$ ]] || die 2 "--commits takes two full commit ids"; COMMITS="$2" ;;
        --suites-file) SUITES="$2" ;;
        *) die 2 "$USAGE" ;;
    esac
    shift 2
done
[ -z "$ENVIRONMENT" ] || [ -z "$FROM" ] || die 2 "--environment and --from exclude each other"
[ -z "$WT" ] || [ -z "$PAYLOAD" ] || die 2 "--worktree and --payload exclude each other"
[ -z "$MODEL_KEY" ] || [ "$verb" = run ] || die 2 "--model-key goes with run"
LONGEST=$((TIMEOUT + 2 * IDLE_TTL))
CONFIG="$TYPE/$ENVIRONMENT/$FROM${PAYLOAD:+/payload}"
POOL="$POOL_ROOT/$POOL_NAME"
[ -z "$COMMITS" ] || [ "$verb" = scan ] || die 2 "$USAGE"
[ "$MAC" = 0 ] || [ "$verb" = run ] || die 2 "$USAGE"
case "$verb" in
    acquire) cmd_acquire ;;
    run) cmd_run "$@" ;;
    scan) cmd_scan "$@" ;;
    lint-machine) cmd_lint_machine ;;
    fanout) cmd_fanout ;;
    status) cmd_status ;;
    reap) cmd_reap ;;
    drain) cmd_drain ;;
    *) die 2 "$USAGE" ;;
esac
