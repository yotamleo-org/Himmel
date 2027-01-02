#!/usr/bin/env bash
# boat-ledger.sh — account journal, derived state, start history, admission and the cost ledger (sourced).
# The journal beside the account record is authoritative; files under BOAT_STATE are derived from it.
# Callers set BOAT_STATE, BOAT_ACCOUNTS_DIR, BOAT_ACCOUNT and BOAT_NOW.
# shellcheck source=../../../lib/flock.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../lib" && pwd)/flock.sh" || return 2

boat_account_record() { printf '%s/%s.json' "$BOAT_ACCOUNTS_DIR" "$BOAT_ACCOUNT"; }
boat_journal() { printf '%s/%s.journal.jsonl' "$BOAT_ACCOUNTS_DIR" "$BOAT_ACCOUNT"; }

boat_lock() {
    mkdir -p "$(dirname "$BOAT_STATE")" || return 2
    exec 9>"$(dirname "$BOAT_STATE")/boat-account-$BOAT_ACCOUNT.lock" || return 2
    himmel_flock -w 30 9 || return 2 # prim-ok: the lock spans the caller, not one command
}
boat_unlock() { himmel_flock -u 9; } # prim-ok: pairs with boat_lock
boat_lock_wait() {
    local end=$((SECONDS + $1))
    until boat_lock; do
        [ "$SECONDS" -lt "$end" ] || return 2
        sleep 1
    done
}

boat_digest() { local d; d="$(printf '%s' "$1" | sha256sum)" && printf '%s' "${d%% *}"; }

boat_write_atomic() {
    printf '%s\n' "$2" >"$1.tmp" && sync "$1.tmp" && mv -T "$1.tmp" "$1"
}

boat_apply() {
    local dir="$1" line="$2" kind run
    kind="$(jq -r .kind <<<"$line")" || return 2
    case "$kind" in
        enroll) : >>"$dir/starts.jsonl" ;;
        start) jq -c .data <<<"$line" >>"$dir/starts.jsonl" ;;
        start-result)
            jq -c --argjson d "$(jq -c .data <<<"$line")" 'if .id == $d.id then . + $d else . end' "$dir/starts.jsonl" >"$dir/starts.tmp" &&
                mv -T "$dir/starts.tmp" "$dir/starts.jsonl" ;;
        run)
            run="$(jq -r .data.run_id <<<"$line")"
            [[ "$run" =~ ^[A-Za-z0-9-]+$ ]] || return 2
            boat_write_atomic "$dir/runs/$run.json" "$(jq -c .data <<<"$line")" ;;
        *) return 2 ;;
    esac || return 2
    boat_write_atomic "$dir/meta.json" "$(jq -c '{seq, digest}' <<<"$line")"
}

boat_line_ok() {
    local line="$1" seq="$2" prev="$3" body
    body="$(jq -cS 'del(.digest)' <<<"$line" 2>/dev/null)" || return 1
    jq -e --argjson s "$seq" --arg p "$prev" '.seq == $s and .prev == $p' <<<"$line" >/dev/null || return 1
    [ "$(boat_digest "$body")" = "$(jq -r .digest <<<"$line")" ]
}

boat_set_head() {
    local rec
    rec="$(jq -c --argjson s "$1" --arg d "$2" '.head = {seq: $s, digest: $d}' "$(boat_account_record)")" || return 2
    boat_write_atomic "$(boat_account_record)" "$rec"
}

boat_append() {
    local head seq prev body line
    head="$(jq -c .head "$(boat_account_record)")" || return 2
    seq=$(($(jq -r .seq <<<"$head") + 1))
    prev="$(jq -r .digest <<<"$head")"
    body="$(jq -cnS --argjson s "$seq" --arg p "$prev" --arg k "$1" --argjson d "$2" '{seq: $s, prev: $p, kind: $k, data: $d}')" || return 2
    line="$(jq -c --arg g "$(boat_digest "$body")" '. + {digest: $g}' <<<"$body")" || return 2
    printf '%s\n' "$line" >>"$(boat_journal)" || return 2
    sync "$(boat_journal)" || return 2
    boat_set_head "$seq" "$(jq -r .digest <<<"$line")" || return 2
    boat_apply "$BOAT_STATE" "$line"
}

boat_check_state() {
    local head meta seq tail line
    head="$(jq -c .head "$(boat_account_record)" 2>/dev/null)" || return 2
    meta="$(cat "$BOAT_STATE/meta.json" 2>/dev/null)" || return 2
    [ "$(jq -cS . <<<"$meta")" = "$(jq -cS . <<<"$head")" ] || return 2
    jq -s . "$BOAT_STATE/starts.jsonl" >/dev/null 2>&1 || return 2
    for line in "$BOAT_STATE"/runs/*.json; do
        [ -f "$line" ] || continue
        jq -e .run_id "$line" >/dev/null 2>&1 || return 2
    done
    seq="$(jq -r .seq <<<"$head")"
    tail="$(tail -n +"$((seq + 1))" "$(boat_journal)")" || return 2
    [ -n "$tail" ] || return 0
    [ "$(wc -l <<<"$tail")" -eq 1 ] || return 2
    boat_line_ok "$tail" $((seq + 1)) "$(jq -r .digest <<<"$head")" || return 2
    boat_set_head $((seq + 1)) "$(jq -r .digest <<<"$tail")" || return 2
    boat_apply "$BOAT_STATE" "$tail"
}

boat_ledger_identity() {
    local path="$1" dev_ino uuid fsid=""
    dev_ino="$(stat -c '%d:%i' "$path")" || return 2 # gnu-ok: Linux station only
    uuid="$(findmnt -no UUID -T "$path" 2>/dev/null)"
    [[ "$uuid" =~ ^[0-9A-Fa-f-]+$ ]] || uuid=""
    if [ "$(findmnt -no FSTYPE -T "$path" 2>/dev/null)" = btrfs ]; then
        fsid="$(stat -f -c '%i' "$path")" || return 2 # gnu-ok: Linux station only
        [[ "$fsid" =~ ^[0-9a-f]+$ ]] && [[ "$fsid" =~ [1-9a-f] ]] || return 2
    fi
    if [ -z "$uuid$fsid" ]; then printf '%s\n' "$dev_ino"; return 0; fi
    printf 'fs:%s:%s:%s\n' "$uuid" "$fsid" "${dev_ino#*:}"
}

boat_ledger_ok() {
    local path="$1" want="$2" have
    [ -f "$path" ] && [ ! -L "$path" ] || return 2
    case "$want" in
        fs:*) have="$(boat_ledger_identity "$path")" || return 2 ;;
        *) have="$(stat -c '%d:%i' "$path")" || return 2 ;; # gnu-ok: Linux station only
    esac
    [ "$have" = "$want" ] || return 2
    [ -w "$path" ] && ( : >>"$path" ) 2>/dev/null || return 2
    [ -s "$path" ] || return 0
    [ -z "$(tail -c 1 "$path")" ] || return 2 # read-sink-ok: the ledger path bound in the account record, identity checked above
    jq -R 'fromjson' "$path" >/dev/null 2>&1 || return 2
}

boat_ledger_bind() {
    local path="$1" real id
    if [ ! -e "$path" ]; then
        (umask 077 && mkdir -p "$(dirname "$path")") || return 2
        (set -C; : >"$path") 2>/dev/null || return 2
    fi
    real="$(readlink -f "$path")" || return 2 # prim-ok: the ledger records this exact resolved path # gnu-ok: Linux station only
    id="$(boat_ledger_identity "$real")" || return 2
    boat_ledger_ok "$real" "$id" || return 2
    jq -cn --arg p "$real" --arg i "$id" '{path: $p, inode: $i}'
}

boat_ledger_rebind() {
    local rec path want have id owner run rows row new
    rec="$(boat_account_record)"
    path="$(jq -r '.ledger.path // empty' "$rec")" || path=""
    want="$(jq -r '.ledger.inode // empty' "$rec")" || want=""
    [[ "$want" =~ ^[0-9]+:[0-9]+$ ]] || { echo "the record holds no dev:inode binding"; return 2; }
    [ -f "$path" ] && [ ! -L "$path" ] && [ "$(readlink -f "$path")" = "$path" ] || { echo "no regular file at the recorded path"; return 2; } # prim-ok: compared with the resolved path the record holds # gnu-ok: Linux station only
    have="$(stat -c '%d:%i' "$path")" || { echo "the ledger is unreadable"; return 2; } # gnu-ok: Linux station only
    [ "${have#*:}" = "${want#*:}" ] || { echo "another inode is at the recorded path"; return 2; }
    id="$(boat_ledger_identity "$path")" && [[ "$id" == fs:* ]] || { echo "the filesystem offers no reboot-stable identity"; return 2; }
    [ "${id##*:}" = "${want#*:}" ] || { echo "another inode is at the recorded path"; return 2; }
    [ "$have" = "$want" ] || [ "$(findmnt -no FSTYPE -T "$path" 2>/dev/null)" = btrfs ] || { echo "the device changed on a filesystem that is not btrfs"; return 2; }
    owner="$(stat -c '%u:%a' "$path")" || { echo "the ledger is unreadable"; return 2; } # gnu-ok: Linux station only
    [ "${owner%%:*}" = "$(id -u)" ] && [[ "${owner#*:}" =~ ^[0-7]*[0145][0145]$ ]] || { echo "the ledger is not ours alone to write"; return 2; }
    boat_ledger_ok "$path" "$id" || { echo "the ledger is not a writable JSONL file"; return 2; }
    for run in "$BOAT_STATE"/runs/*.json; do
        [ -f "$run" ] || continue
        rows="$(jq -r '.entries[]? | select(.state | IN("settled", "written-off")) | .row // empty' "$run")" || { echo "a run record is unreadable"; return 2; }
        while IFS= read -r row; do
            [ -n "$row" ] || continue
            [ "$(jq -c --arg id "$(jq -r .vm <<<"$row")" 'select(.vm == $id)' "$path")" = "$row" ] || { echo "the ledger lacks a booked row"; return 2; }
        done <<<"$rows"
    done
    new="$(jq -c --arg i "$id" --arg w "$want" --argjson t "$BOAT_NOW" '.ledger.inode = $i | .ledger.rebound = {from: $w, at: $t}' "$rec")" && [ -n "$new" ] || { echo "the account record write failed"; return 2; }
    boat_write_atomic "$rec" "$new" || { echo "the account record write failed"; return 2; }
}

boat_enroll() {
    local ledger="$1" rec
    [ ! -e "$(boat_account_record)" ] || return 2
    [ ! -e "$BOAT_STATE/meta.json" ] && [ ! -e "$BOAT_STATE/starts.jsonl" ] || return 2
    ledger="$(boat_ledger_bind "$ledger")" || return 2
    (umask 077 && mkdir -p "$BOAT_ACCOUNTS_DIR" "$BOAT_STATE/runs") || return 2
    rec="$(jq -cn --arg a "$BOAT_ACCOUNT" --argjson t "$BOAT_NOW" --argjson l "$ledger" --arg s "$BOAT_STATE" \
        '{account_id: $a, enrolled_at: $t, ledger: $l, state_dir: $s, head: {seq: 0, digest: "genesis"}}')" || return 2
    (set -C; printf '%s\n' "$rec" >"$(boat_account_record)") 2>/dev/null || return 2
    (set -C; : >"$(boat_journal)") 2>/dev/null || return 2
    boat_append enroll '{}'
}

boat_restore() {
    local id="$1" staging kept line seq=0 prev=genesis head_seq head_digest marker leftover lid
    [ -f "$(boat_account_record)" ] && [ -f "$(boat_journal)" ] || return 2
    head_seq="$(jq -r .head.seq "$(boat_account_record)")" || return 2
    head_digest="$(jq -r .head.digest "$(boat_account_record)")" || return 2
    for leftover in "$BOAT_STATE".staging-*; do
        [ -d "$leftover" ] || continue
        lid="${leftover##*.staging-}"
        if [ "$(cat "$leftover/restore.marker" 2>/dev/null)" = "$lid" ]; then
            find "$leftover" -depth -delete || return 2
        else
            mv -T "$leftover" "$BOAT_STATE.kept-$lid" || return 2
        fi
    done
    staging="$BOAT_STATE.staging-$id" kept="$BOAT_STATE.kept-$id" marker="$BOAT_STATE.staging-$id/restore.marker"
    mkdir -m 700 "$staging" && printf '%s\n' "$id" >"$marker" && mkdir -m 700 "$staging/runs" || return 2
    [ ! -f "$BOAT_STATE/config.json" ] || cp "$BOAT_STATE/config.json" "$staging/config.json" || return 2
    while IFS= read -r line || [ -n "$line" ]; do
        seq=$((seq + 1))
        boat_line_ok "$line" "$seq" "$prev" || return 2
        prev="$(jq -r .digest <<<"$line")"
        [ "$seq" -ne "$head_seq" ] || [ "$prev" = "$head_digest" ] || return 2
        boat_apply "$staging" "$line" || return 2
    done <"$(boat_journal)"
    [ "$seq" -ge "$head_seq" ] && [ "$seq" -le $((head_seq + 1)) ] || return 2
    [ "$seq" -eq "$head_seq" ] || boat_set_head "$seq" "$prev" || return 2
    find "$marker" -delete || return 2
    if [ -e "$BOAT_STATE" ]; then
        python3 -I - "$staging" "$BOAT_STATE" <<'PY' || return 2
import ctypes
import os
import sys

AT_FDCWD, RENAME_EXCHANGE = -100, 2
libc = ctypes.CDLL(None, use_errno=True)
staging, state = map(os.fsencode, sys.argv[1:])
if libc.renameat2(AT_FDCWD, staging, AT_FDCWD, state, RENAME_EXCHANGE) != 0:
    raise SystemExit("restore: " + os.strerror(ctypes.get_errno()))
PY
        mv -T "$staging" "$kept" || return 2
    else
        mv -T "$staging" "$BOAT_STATE" || return 2
    fi
    sync "$(dirname "$BOAT_STATE")"
}

boat_wallet_record() {
    local balance
    balance="$(boat_oc1 "$1" 2>/dev/null | jq -c 'select(.extra_starts == "wallet" and .auto_topup == "off")
        | .wallet_dollars | select(type == "number" and . >= 0)' 2>/dev/null)"
    printf '%s\n' "${balance:-null}"
}
# shellcheck disable=SC2016
BOAT_WALLET_JQ='
    def starts_used_up($l):
        (($l.startWindowFull | objects) // {}) as $w
        | {day: "24 hours", hour: "hour", minute: "minute"}[($w.window | strings) // ""] as $span
        | "starts-used-up: "
            + (if $span and ($w.limit | type == "number" and . >= 0 and . == floor) then "all \($w.limit) included starts of the last \($span) are used" else "the included starts are used" end)
            + (($w.freesAt | strings | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]+)?Z$")) | ", the next one frees at \(.[0:10]) \(.[11:19]) UTC") // "")
            + ", and the wallet does not cover a paid start";
    def wallet_refusal($l; $wallet; $sends):
        if $l.keepGoing.mode != "wallet" or $l.keepGoing.enabled != false then "extra-starts-not-wallet"
        elif ($l.wallet.balanceDollars | type) != "number" or $l.wallet.balanceDollars < 0 then "missing-counter"
        elif $l.wallet.balanceDollars > $wallet then "wallet-changed"
        elif ($sends | not) then empty
        elif ($l.nextStartDollars | type) != "number" or $l.nextStartDollars < 0 then "next-start-paid"
        elif $l.nextStartDollars > $l.wallet.balanceDollars then starts_used_up($l)
        else empty end;
    def start_limit($l; $k; $wallet):
        if $wallet != null and $l.nextStartDollars > 0
        then $l.startLimitsWithWallet["per" + {minute: "Minute", hour: "Hour", day: "Day"}[$k]]
        else $l.starts[$k].limit end;
'

boat_size_factor() { case "$1" in small) echo 0.5 ;; default) echo 1 ;; *) return 1 ;; esac; }

boat_granted_file() { printf '%s/granted.json' "$(dirname "$BOAT_STATE")"; }
boat_granted() {
    local file
    file="$(boat_granted_file)"
    [ -e "$file" ] || [ -L "$file" ] || { echo '[]'; return 0; }
    jq -ces --arg id "$1" --argjson now "$BOAT_NOW" 'select(length == 1) | .[0]
        | select(type == "array" and all(.[]; (.id | type) == "string" and (.at | type) == "number"))
        | map(select(.id != $id and $now - .at < 900))' "$file" 2>/dev/null
}
boat_grant() {
    local kind="$1" limits="$2" longest="$3" id="$4" seen="${5-[]}" reason money account caps wallet extra open field at end=""
    jq -e 'type == "object"' <<<"$limits" >/dev/null 2>&1 || { echo limits-unreadable; return 4; }
    money="$(boat_oc6)"
    account="$(boat_oc1 paid100)"
    if reason="$(boat_start_gates_missing paid100)"; then echo "gate $reason is not yes"; return 5; fi
    [ "$(boat_oc6)" = "$money" ] || { echo "gate oc6 changed during the grant"; return 5; }
    [ "$(boat_oc1 paid100)" = "$account" ] || { echo "gate oc1 changed during the grant"; return 5; }
    if reason="$(boat_paid100_pair_missing "$money" "$account")"; then echo "gate $reason is not yes"; return 5; fi
    reason="$(boat_plan_fits paid100 "$limits" price "$money")" || { echo "$reason"; return 4; }
    caps="$(boat_plan_limits paid100 "$(jq -r .plan_key <<<"$money")" 2>/dev/null)" || { echo "$caps"; return 4; }
    wallet="$(jq -e .wallet_dollars <<<"$account")" || { echo missing-counter; return 4; }
    extra="$(jq -r .extra_starts <<<"$account")" || { echo missing-counter; return 4; }
    open="$(boat_granted "$id" | jq -ce --argjson seen "$seen" '. + $seen | unique_by(.id)' 2>/dev/null)" || { echo "the record of granted starts is unreadable" >&2; echo missing-counter; return 4; }
    for field in planIncluded.periodEnd subscriptionCurrentPeriodEnd; do
        at="$(boat_epoch "$(jq -r --arg f "$field" 'getpath($f | split(".")) // ""' <<<"$limits" 2>/dev/null)")" || { echo "Boat's limits lack $field" >&2; echo missing-counter; return 4; }
        [ -n "$end" ] && [ "$end" -le "$at" ] || end="$at"
    done
    reason="$(jq -rn --arg kind "$kind" --argjson l "$limits" --argjson c "$caps" --argjson wallet "$wallet" --argjson open "$open" \
        --argjson end "$end" --argjson now "$BOAT_NOW" --argjson longest "$longest" --arg extra "$extra" --arg only "${INCLUDED_ONLY:-0}" "$BOAT_WALLET_JQ"'
        ($open | length) as $granted
        | ([["wallet", "balanceDollars"], ["activeSandboxes"], ["maxActiveSandboxes"], ["planIncluded", "vmHoursRemaining"],
            (("minute", "hour", "day") as $k | ["starts", $k, "limit"], ["starts", $k, "used"])]
            | map(select(. as $p | (try ($l | getpath($p)) catch null) | type != "number") | "lacks " + join("."))) as $missing
        | if $missing != [] then $missing else
          [ (if $l.canStart == true and $l.billingStatus == "active" and ($l | has("teamId") | not) then empty else "account-cannot-start" end),
            (if $extra == "wallet" then wallet_refusal($l; $wallet; $kind != "extend") else
                (if $l.keepGoing.mode == "fail" then empty else "extra-starts-not-fail" end),
                (if $l.startLimitsWithWallet == null then empty else "wallet-ceiling" end),
                (if $kind == "extend" or $l.nextStartDollars == 0 then empty else "next-start-paid" end),
                (if $l.wallet.balanceDollars == $wallet then empty else "wallet-changed" end)
             end),
            (if $now + $longest <= $end then empty else "period-rollover" end),
            (($l.activeSandboxes + $granted + (if $kind == "start" then 1 else 0 end)) as $machines
                | (if $kind == "extend" then empty else
                    (if $machines <= $c.active and $machines <= $l.maxActiveSandboxes then empty else "active-cap" end),
                    (("minute", "hour", "day") as $k | $l.starts[$k] as $w
                        | start_limit($l; $k; if $extra == "wallet" then $wallet else null end) as $limit
                        | if ($limit | type) != "number" then "missing-counter"
                          elif $w.used + $granted + 1 <= ($limit * ($c[$k + "_share"] // $c.share) | floor) then empty else "remote-window-" + $k end) end),
                  (if $l.planIncluded.vmHoursRemaining >= $machines * 3 + 3 then empty else "included-hours" end)),
            (if $only == "1" and $kind != "extend" and $l.nextStartDollars != 0 then "included-starts-used" else empty end)
          ] end | first // ""' 2>/dev/null)" || { echo limits-unreadable; return 4; }
    case "$reason" in "lacks "*) echo "Boat's limits lack ${reason#lacks }" >&2; reason=missing-counter ;; esac
    [ -z "$reason" ] || { echo "$reason"; return 4; }
    [ "$(boat_oc6)" = "$money" ] || { echo "gate oc6 changed during the grant"; return 5; }
    [ "$kind" = start ] || return 0
    boat_write_atomic "$(boat_granted_file)" "$(jq -c --arg id "$id" --argjson now "$BOAT_NOW" '. + [{id: $id, at: $now}]' <<<"$open")" 2>/dev/null ||
        { echo "the record of granted starts cannot be written" >&2; echo missing-counter; return 4; }
}
boat_grant_done() {
    local open rc=1
    boat_lock || return 1
    open="$(boat_granted "$1")" && boat_write_atomic "$(boat_granted_file)" "$open" 2>/dev/null && rc=0
    boat_unlock
    return "$rc"
}

boat_price() {
    local key own
    key="$(boat_limits_key "$1")"
    own="$(boat_plan_limits "$1" "$key" 2>/dev/null)" || { echo "$own"; return 1; }
    jq -e '.usd_hour // empty' <<<"$own" || { echo "own-limits: $(dirname "$BOAT_STATE")/boat-limits.json has no usd_hour for ${key:-$1}"; return 1; }
}

boat_minute_cap() {
    jq -n --arg p "$1" --argjson a "$2" --argjson l "$3" '$l.starts.minute.limit * ([$a.minute_share // $a.share, (if $p == "paid100" then 1 else 0.8 end)] | min) | floor'
}

boat_reservation() {
    jq -cn --argjson w "$1" --argjson m "$2" --argjson p "$3" '{wall: $w, weighted: ($w * $m), hours: ($w * $m / 3600), usd: ($w * $m / 3600 * $p)}'
}

boat_pool_starts() (
    set -o pipefail
    local root file
    root="$(dirname "$BOAT_STATE")/boat-pool"
    [ ! -d "$root" ] || [ -r "$root" ] || return 1
    for file in "$root"/*/pool.json; do
        [ -e "$file" ] || continue
        jq -ce -s 'select(length == 1) | .[0].starts | select(type == "array" and all(.[]; type == "number"))' "$file" || return 1
    done | jq -cs 'add // []'
)

boat_admission() {
    local plan="$1" limits="$2" read_at="$3" reservation="$4" override="$5" budgets="$6" skip="${7:-}" reason allow key wallet
    key="$(boat_limits_key "$plan")"
    allow="$(boat_plan_limits "$plan" "$key" 2>/dev/null)" || { printf '%s\n' "$allow"; return 4; }
    wallet="$(boat_wallet_record "$plan")"
    local pool
    pool="$(boat_pool_starts)" || { echo missing-counter; return 4; }
    reason="$(jq -rn --argjson pool "$pool" --argjson wallet "$wallet" --arg plan "$plan" --arg key "${key:-trial}" --argjson allow "$allow" --argjson l "$limits" --argjson at "$read_at" --argjson r "$reservation" \
        --argjson o "$override" --argjson b "$budgets" --slurpfile s "$BOAT_STATE/starts.jsonl" \
        --slurpfile e0 <(find "$BOAT_STATE/runs" -maxdepth 1 -name '*.json' -exec cat {} + | jq -cs '[.[] | .run_id as $r | (.entries // [])[] | . + {run_id: $r}]') \
        --argjson now "$BOAT_NOW" --arg skip "$skip" "$BOAT_WALLET_JQ"'
        $e0[0] as $e | def windows: {minute: 60, hour: 3600, day: 86400};
        def cap: $allow.active;
        def ungranted(f): if $plan == "paid100" then empty else f end;
        def epoch: sub("\\.[0-9]+"; "") | fromdate;
        def open: [$e[] | select($skip == "" or .idempotency_key != $skip) | select(.state | IN("settled", "void", "written-off") | not)];
        def unbooked: [open[] | select(.written_off != true)];
        def num: type == "number";
        def reasons:
            (if ($allow.usd_hour | num) and $r.hours * $allow.usd_hour <= $r.usd then empty else "price-changed" end),
            (if $at > $now or $now - $at > 30 then "stale-limits" else empty end),
            ungranted(if ($l.canStart == true and ($l.billingStatus == "active" or ($plan == "trial" and $l.billingStatus == "trialing")) and ($l | has("teamId") | not)) then empty else "account-cannot-start" end),
            ungranted(if $wallet != null then wallet_refusal($l; $wallet; true)
                elif $l.nextStartDollars == 0 then empty else "next-start-paid" end),
            ungranted(if $l.sandboxPlanKey == $key then empty else "plan-mismatch" end),
            ungranted(if ($l.activeSandboxes | num) and ($l.maxActiveSandboxes | num) then
                (if $l.activeSandboxes < $l.maxActiveSandboxes and $l.activeSandboxes < cap then empty else "active-cap" end)
             else "missing-counter" end),
            (if $plan == "paid20" and $wallet == null and ($l.startLimitsWithWallet != null) then "wallet-ceiling" else empty end),
            (windows | to_entries[] | .key as $k | .value as $span
                | $l.starts[$k] as $w
                | ([$s[] | select($now - (.send_at + .timeout) < $span)]) as $mine
                | start_limit($l; $k; $wallet) as $limit
                | if ($limit | num) and ($w.used | num) then
                    ($mine | map(select(.result == "unknown" or (.answered_at // 0) >= $at)) | length) as $pending
                    | ungranted(if $w.used + $pending + 1 <= ($limit * 0.8 | floor) then empty else "remote-window-" + $k end),
                      (($limit * ($allow[$k + "_share"] // $allow.share) | floor) as $own
                        | if ($mine | length) + ([$pool[] | select($now - . < $span)] | length) + 1 <= ([$own, ($o[$k] // $own)] | min) then empty else "local-window-" + $k end)
                  else "missing-counter" end),
            (if ([open[] | select(.state | IN("intent", "awaiting", "live", "live-after-write-off"))] | length) + 1 <= cap then empty else "concurrency" end),
            (if $plan == "trial" then
                (if ($l.trialComputeUsedSeconds | num) and ($l.trialComputeCapSeconds | num) then
                    (if $l.trialComputeUsedSeconds + ([open[].reservation.weighted] | add // 0) + $r.weighted <= 0.8 * $l.trialComputeCapSeconds then empty else "trial-compute" end)
                 else "missing-counter" end)
             else
                ungranted(if ($l.planIncluded.vmHoursRemaining | num) then
                    (if ([open[].reservation.hours] | add // 0) + $r.hours <= $l.planIncluded.vmHoursRemaining then empty else "included-hours" end)
                 else "missing-counter" end)
             end),
            (([unbooked[].reservation.usd] | add // 0) as $held
                | ([$e[] | select($skip == "" or .idempotency_key != $skip) | select(.state == "settled" or .state == "written-off" or .written_off == true) | select(((.row // "{}" | fromjson | .ts // "")[0:7]) as $m | $m == "" or $m == ($now | todate)[0:7]) | .booking.usd // 0] | add // 0) as $spent
                | (if $held + $spent + $r.usd <= ($b.month // 0) then empty else "month-budget" end),
                  (([$e[] | select($skip == "" or .idempotency_key != $skip) | select(.run_id == $b.run_id and .state != "void") | (.booking.usd // .reservation.usd)] | add // 0) as $run
                    | if $run + $r.usd <= ($b.run // 0) then empty else "run-budget" end)),
            ungranted((if $plan == "trial" then $l.subscriptionTrialEndsAt else $l.planIncluded.periodEnd end) as $end
                | if ($end | type) != "string" then "missing-counter"
                  elif $now + 60 + $r.wall <= ($end | epoch) then empty else "period-rollover" end);
        [reasons] | first // ""')" || return 2
    [ -z "$reason" ] || { printf '%s\n' "$reason"; return 4; }
}

boat_start_record() {
    boat_append start "$(jq -cn --arg id "$1" --argjson at "$BOAT_NOW" --argjson to "$2" '{id: $id, send_at: $at, timeout: $to, result: "unknown"}')"
}
boat_start_result() {
    boat_append start-result "$(jq -cn --arg id "$1" --arg r "$2" --argjson at "$BOAT_NOW" '{id: $id, result: $r, answered_at: $at}')"
}
