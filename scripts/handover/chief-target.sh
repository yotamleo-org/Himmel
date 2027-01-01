#!/usr/bin/env bash
# chief-target.sh - the one writer of ~/.himmel/state/cp/chief-target.json, the registry of each
# active chief (a T3 thread id, or a native waiter's inbox) that the chief role proof reads.
#
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
# shellcheck source=../lib/prim.sh
. "$REPO/scripts/lib/prim.sh" || { echo "chief-target: cannot load scripts/lib/prim.sh" >&2; exit 2; }
# shellcheck source=../lib/flock.sh
. "$REPO/scripts/lib/flock.sh" || exit 2
CP_DIR="${CP_STATE_DIR:-$HOME/.himmel/state/cp}"
FILE="$CP_DIR/chief-target.json"
LOCK="$CP_DIR/chief-target.lock"
AUTH_DIR="$CP_DIR/auth"
die() { echo "chief-target: $2" >&2; exit "$1"; }
usage() { die 2 "usage: chief-target.sh register|confirm|retire|pass-on ... (see the header)"; }
command -v jq >/dev/null 2>&1 || die 2 "jq is required"
now() { printf '%s\n' "${CHIEF_TARGET_NOW:-$(date +%s)}"; }
sha256_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1; }
file_hash() { [ -f "$1" ] && [ -r "$1" ] || return 1; sha256_of < "$1"; }
valid_id() { case "$1" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac; [ "${#1}" -le 80 ]; }
valid_nwo() { case "$1" in ''|*[!A-Za-z0-9._/-]*|/*|*/|*//*|*/*/*) return 1 ;; esac; case "$1" in */*) return 0 ;; esac; return 1; }
valid_thread() { case "$1" in ''|*[!A-Za-z0-9:._-]*) return 1 ;; esac; [ "${#1}" -le 120 ]; }
valid_abs() { case "$1" in /*) ;; *) return 1 ;; esac; case "$1" in *[[:cntrl:]]*) return 1 ;; esac; return 0; }

read_file() {
    if [ -f "$FILE" ]; then
        jq -e '.v == 1 and (.chiefs | type) == "object"' "$FILE" >/dev/null 2>&1 || return 1
        cat "$FILE"
    else
        printf '{"v":1,"chiefs":{}}\n'
    fi
}
write_file() { printf '%s\n' "$1" | atomic_write "$FILE"; }

thread_state() {
    local -a reader
    if [ -n "${CHIEF_TARGET_THREAD_LIST:-}" ]; then read -r -a reader <<< "$CHIEF_TARGET_THREAD_LIST"
    else reader=(bash "$REPO/scripts/t3/thread-list.sh"); fi
    "${reader[@]}" --no-procs 2>/dev/null </dev/null |
        jq -r --arg t "$1" 'if (.threads | type) != "array" then "unreadable" else ((.threads | map(select(.threadId == $t)) | .[0].state) // "missing") end' 2>/dev/null || return 2
}

wait_lock_held() {
    local lock="$1.wait.lock" rc
    [ -e "$lock" ] || return 1
    (
        exec 8>>"$lock" || exit 2
        himmel_flock -n 8  # gnu-ok: Linux-only kit (util-linux flock, PLATFORM GUARD)  # prim-ok: a non-blocking probe of the waiter's one-waiter lock; with_lock blocks and scopes to one command
    ) >/dev/null 2>&1
    rc=$?
    case "$rc" in 1) return 0 ;; 0) return 1 ;; *) return 2 ;; esac
}

mint_token() {
    local chief="$1" epoch="$2" path
    mkdir -p "$AUTH_DIR" && chmod 700 "$AUTH_DIR" || return 1
    path="$AUTH_DIR/exec-$chief-$epoch.token"
    ( umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$path" ) || return 1
    grep -Eqx '[0-9a-f]{64}' "$path" || { rm -f "$path"; return 1; }
    printf '%s\n' "$path"
}

fixed_places() {
    local home
    home="$(python3 -I -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)')" && [ -n "$home" ] || die 1 "the home folder of this account cannot be told; nothing written"
    [ "$CP_DIR" -ef "$home/.himmel/state/cp" ] || return 0
    unset CHIEF_TARGET_THREAD_LIST T3_USERDATA T3_SEND_BIN T3_SEND_PROJECT T3_ACP_MCP_NODE T3_ACP_MCP_ENTRYPOINT
    export HOME="$home"
}

put_on_record() {
    local thread="$1" doc="$2"
    [ -n "$doc" ] && [ "$CP_DIR" -ef "$HOME/.himmel/state/cp" ] || return 0
    bash "$HERE/thread-doc.sh" set --thread "$thread" --doc "$doc" >/dev/null || printf 'chief-target: warning: after a compaction thread %s is told its old document or none; run: bash %q set --thread %q --doc %q\n' "$thread" "$HERE/thread-doc.sh" "$thread" "$doc" >&2
}

follow() {
    local chief="$1" thread="$2" name route="$REPO/scripts/telegram/chief-route.ts"
    shift 2
    [ "$CP_DIR" -ef "$HOME/.himmel/state/cp" ] || return 0
    bash "$HERE/row.sh" chief "$thread" >/dev/null || printf 'chief-target: warning: the line still wakes the old thread; run: bash %q chief %q\n' "$HERE/row.sh" "$thread" >&2
    for name in "$chief" "$thread"; do
        case "$name" in *:*) continue ;; esac
        bun "$route" t3-register "$name" "$thread" >/dev/null || printf 'chief-target: warning: Telegram does not know %s; run: bun %q t3-register %q %q\n' "$name" "$route" "$name" "$thread" >&2
    done
    if [ "$#" -ge 2 ]; then
        bun "$REPO/scripts/telegram/live-chief.ts" hand-over "$thread" "$2" || printf 'chief-target: warning: Telegram may still write to the old thread; run: bun %q hand-over %q %q\n' "$REPO/scripts/telegram/live-chief.ts" "$thread" "$2" >&2
    fi
    for name in "$@"; do
        case "$name" in *:*) continue ;; esac
        bun "$route" t3-unregister "$name" >/dev/null || printf 'chief-target: warning: Telegram still knows %s; run: bun %q t3-unregister %q\n' "$name" "$route" "$name" >&2
    done
}

do_register() {
    local chief="" nwo="" mode="" thread="" inbox="" doc="" manifest="" primary=0 succ_doc="" succ_tok=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --chief) chief="${2:-}"; shift 2 || usage ;;
            --nwo) nwo="${2:-}"; shift 2 || usage ;;
            --mode) mode="${2:-}"; shift 2 || usage ;;
            --thread) thread="${2:-}"; shift 2 || usage ;;
            --inbox) inbox="${2:-}"; shift 2 || usage ;;
            --doc) doc="${2:-}"; shift 2 || usage ;;
            --manifest) manifest="${2:-}"; shift 2 || usage ;;
            --primary) primary=1; shift ;;
            --succeed-doc) succ_doc="${2:-}"; shift 2 || usage ;;
            --succeed-token-file) succ_tok="${2:-}"; shift 2 || usage ;;
            *) usage ;;
        esac
    done
    valid_id "$chief" || die 2 "register needs --chief <id> ([A-Za-z0-9._-], at most 80)"
    valid_nwo "$nwo" || die 2 "register needs --nwo <owner/name>"
    nwo="$(printf '%s' "$nwo" | tr '[:upper:]' '[:lower:]')"
    case "$mode" in
        t3) valid_thread "$thread" || die 2 "mode t3 needs --thread <threadId>"; [ -z "$inbox" ] || die 2 "mode t3 takes no --inbox" ;;
        native-waiter) valid_abs "$inbox" || die 2 "mode native-waiter needs an absolute --inbox"; [ -z "$thread" ] || die 2 "mode native-waiter takes no --thread" ;;
        *) die 2 "--mode is t3 or native-waiter" ;;
    esac
    [ -z "$doc" ] || valid_abs "$doc" || die 2 "--doc must be an absolute path"
    [ -z "$manifest" ] || valid_abs "$manifest" || die 2 "--manifest must be an absolute path"
    [ -z "$succ_doc" ] || valid_abs "$succ_doc" || die 2 "--succeed-doc must be an absolute path"
    [ -z "$succ_tok" ] || [ -n "$succ_doc" ] || die 2 "--succeed-token-file needs --succeed-doc"

    local pred_token_rm="" floor json prev prev_epoch=0 prev_mode="" epoch press state op_ok=0 st token_path="" tok_hash="" ts_epoch ts_iso newjson pred_id="" succ_info=null
    [ "${CHIEF_CTL_ROLE_OK:-}" = 1 ] && op_ok=1
    json="$(read_file)" || die 1 "chief-target.json is unreadable or unparsable; nothing written"

    if [ "$mode" = t3 ]; then
        st="$(thread_state "$thread")" || die 1 "thread list unreadable; nothing written"
        case "$st" in missing|settled|unreadable|"") die 1 "thread $thread is $st; nothing written" ;; esac
    fi

    if [ -n "$succ_doc" ]; then
        local pred_hash have pred_inbox
        pred_id="$(printf '%s' "$json" | jq -r --arg d "$succ_doc" '[.chiefs | to_entries[] | select(.value.doc == $d) | .key] | .[0] // empty')"
        [ -n "$pred_id" ] || die 1 "no registered chief has doc $succ_doc; nothing written"
        prev_mode="$(printf '%s' "$json" | jq -r --arg c "$pred_id" '.chiefs[$c].mode')"
        [ "$prev_mode" = native-waiter ] || die 1 "the predecessor entry is mode $prev_mode; only a native-waiter entry is succeeded here"
        if [ "$op_ok" -ne 1 ]; then
            have="${succ_tok:-${HIMMEL_CP_TOKEN_FILE:-}}"
            [ -n "$have" ] || die 1 "no predecessor token file; nothing written"
            pred_hash="$(file_hash "$have")" || die 1 "predecessor token file unreadable; nothing written"
            [ "$pred_hash" = "$(printf '%s' "$json" | jq -r --arg c "$pred_id" '.chiefs[$c].token_sha256 // ""')" ] || die 1 "predecessor token does not match its entry; nothing written"
        fi
        prev_epoch="$(printf '%s' "$json" | jq -r --arg c "$pred_id" '.chiefs[$c].epoch')"
        case "$prev_epoch" in ''|*[!0-9]*|0?*) die 1 "the predecessor epoch is not a number; nothing written" ;; esac
        pred_inbox="$(printf '%s' "$json" | jq -r --arg c "$pred_id" '.chiefs[$c].inbox // ""')"
        if [ "$mode" != t3 ] && [ "$pred_id" != "$chief" ] && [ "$pred_inbox" != "$inbox" ]; then
            succ_info="$(jq -nc --arg id "$pred_id" --argjson e "$prev_epoch" --argjson t "$([ -n "${pred_hash:-}" ] && echo true || echo false)" '{id: $id, epoch: $e, token: $t}')"
        else
            json="$(printf '%s' "$json" | jq -c --arg c "$pred_id" --argjson e "$prev_epoch" 'del(.chiefs[$c]) | .epochs[$c] = ([(.epochs[$c] // 0), $e] | max)')"
            [ -z "${pred_hash:-}" ] || pred_token_rm="$AUTH_DIR/exec-$pred_id-$prev_epoch.token"
        fi
    fi

    prev="$(printf '%s' "$json" | jq -c --arg c "$chief" '.chiefs[$c] // empty')"
    if [ -n "$prev" ]; then
        prev_mode="$(printf '%s' "$prev" | jq -r '.mode')"
        if [ "$mode" = t3 ] && [ "$prev_mode" = t3 ]; then
            st="$(thread_state "$(printf '%s' "$prev" | jq -r '.threadId')")" || die 1 "thread list unreadable; nothing written"
            case "$st" in missing|settled) ;; *) die 1 "chief $chief already has a live entry; nothing written" ;; esac
            prev_epoch="$(printf '%s' "$prev" | jq -r '.epoch')"
        else
            die 1 "chief $chief already has an entry (a new chief never rotates one); nothing written"
        fi
    fi
    printf '%s' "$json" | jq -e --arg t "$thread" --arg i "$inbox" '[.chiefs[] | select((.threadId // "") == $t and $t != "" or (.inbox // "") == $i and $i != "")] | length == 0' >/dev/null || die 1 "that thread or inbox is already registered; nothing written"

    if [ "$primary" -eq 1 ]; then
        local other
        other="$(printf '%s' "$json" | jq -r --arg c "$chief" --arg p "$([ "$succ_info" = null ] || printf '%s' "$pred_id")" --arg n "$nwo" '[.chiefs | to_entries[] | select(.key != $c and .key != $p and (.value.nwo | ascii_downcase) == $n and .value.primary == true and .value.state == "active") | .key] | .[0] // empty')"
        if [ -n "$other" ] && [ "$op_ok" -ne 1 ]; then die 1 "chief $other is the active primary for $nwo; nothing written"; fi
    fi

    floor="$(printf '%s' "$json" | jq -r --arg c "$chief" '(.epochs // {})[$c] // 0')"
    case "$floor" in ''|*[!0-9]*|0?*) die 1 "the stored epoch floor for $chief is not a number; nothing written" ;; esac
    case "$prev_epoch" in ''|*[!0-9]*|0?*) die 1 "the stored epoch for $chief is not a number; nothing written" ;; esac
    [ "$floor" -le "$prev_epoch" ] || prev_epoch="$floor"
    epoch=$((prev_epoch + 1))
    if [ -f "$CP_DIR/merge-runner.enabled" ]; then press=runner; else press=chief; fi
    if [ "$mode" = t3 ]; then
        state=active
    else
        state=pending
        token_path="$(mint_token "$chief" "$epoch")" || die 1 "cannot mint the role token; nothing written"
        tok_hash="$(file_hash "$token_path")" || die 1 "cannot hash the role token; nothing written"
    fi
    ts_epoch="$(now)"
    ts_iso="$(date -u -d "@$ts_epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$ts_epoch" +%Y-%m-%dT%H:%M:%SZ)"  # swallow-ok: the BSD date form is the fallback
    newjson="$(printf '%s' "$json" | jq -c \
        --arg c "$chief" --arg nwo "$nwo" --arg mode "$mode" --arg thread "$thread" --arg inbox "$inbox" \
        --arg doc "$doc" --arg manifest "$manifest" --arg state "$state" --arg press "$press" --arg th "$tok_hash" \
        --arg ts "$ts_iso" --argjson te "$ts_epoch" --argjson epoch "$epoch" --argjson op "$op_ok" --argjson succ "$succ_info" --argjson primary "$([ "$primary" -eq 1 ] && echo true || echo false)" '
        (if $primary and $mode == "t3" then .chiefs |= with_entries(if (.value.nwo | ascii_downcase) == $nwo then .value.primary = false else . end) else . end)
        | .chiefs[$c] = ({nwo: $nwo, mode: $mode, state: $state, doc: (if $doc == "" then null else $doc end),
              manifest: (if $manifest == "" then null else $manifest end), epoch: $epoch, registered_at: $ts,
              registered_epoch: $te, press: $press, primary: ($primary and $mode == "t3")}
            + (if $primary and $mode != "t3" then {primary_wanted: true, primary_displace: ($op == 1)} else {} end)
            + (if $succ != null then {succeeds: $succ} else {} end)
            + (if $mode == "t3" then {threadId: $thread} else {inbox: $inbox, token_sha256: $th} end))')" || die 1 "cannot build the entry; nothing written"
    write_file "$newjson" || die 1 "cannot write chief-target.json"
    [ -z "$pred_token_rm" ] || rm -f "$pred_token_rm"
    printf 'registered %s epoch=%s mode=%s state=%s press=%s\n' "$chief" "$epoch" "$mode" "$state" "$press"
    [ -z "$token_path" ] || printf 'token_file=%s\n' "$token_path"
    [ "$mode" = t3 ] || return 0
    put_on_record "$thread" "$doc"
    [ "$primary" -eq 1 ] || return 0
    local own=""
    # shellcheck source=../lib/go-gate.sh
    . "$REPO/scripts/lib/go-gate.sh" && own="$(go_origin_slug "$REPO")" || own=""  # swallow-ok: an unknown repository moves neither the line nor Telegram
    [ "$(printf '%s' "$own" | tr '[:upper:]' '[:lower:]')" != "$nwo" ] || follow "$chief" "$thread"
}

do_confirm() {
    local inbox=""
    while [ "$#" -gt 0 ]; do
        case "$1" in --inbox) inbox="${2:-}"; shift 2 || usage ;; *) usage ;; esac
    done
    valid_abs "$inbox" || die 2 "confirm needs an absolute --inbox"
    local json id entry have rc=0 pred_rm
    json="$(read_file)" || die 1 "chief-target.json is unreadable or unparsable; nothing written"
    id="$(printf '%s' "$json" | jq -r --arg i "$inbox" '[.chiefs | to_entries[] | select(.value.mode == "native-waiter" and .value.inbox == $i) | .key] | .[0] // empty')"
    [ -n "$id" ] || die 1 "no native-waiter entry for $inbox; nothing written"
    entry="$(printf '%s' "$json" | jq -c --arg c "$id" '.chiefs[$c]')"
    have="${HIMMEL_CP_TOKEN_FILE:-}"
    [ -n "$have" ] || die 1 "no HIMMEL_CP_TOKEN_FILE; nothing written"
    [ "$(file_hash "$have" 2>/dev/null)" = "$(printf '%s' "$entry" | jq -r '.token_sha256')" ] || die 1 "token does not match the entry for $id; nothing written"  # swallow-ok: an unreadable token file fails the comparison below
    wait_lock_held "$inbox" || rc=$?
    [ "$rc" -eq 0 ] || die 1 "the waiter lock for $inbox is not held; nothing written"
    if [ "$(printf '%s' "$entry" | jq -r '.state')" = active ]; then printf 'confirmed %s epoch=%s (already active)\n' "$id" "$(printf '%s' "$entry" | jq -r '.epoch')"; return 0; fi
    write_file "$(printf '%s' "$json" | jq -c --arg c "$id" '
        .chiefs[$c].state = "active"
        | (.chiefs[$c].succeeds // null) as $s
        | (if $s != null and .chiefs[$s.id].epoch == $s.epoch then del(.chiefs[$s.id]) | .epochs[$s.id] = ([(.epochs[$s.id] // 0), $s.epoch] | max) else . end)
        | del(.chiefs[$c].succeeds)
        | if .chiefs[$c].primary_wanted == true then
            (.chiefs[$c].nwo | ascii_downcase) as $n
            | ([.chiefs | to_entries[] | select(.key != $c and (.value.nwo | ascii_downcase) == $n and .value.primary == true and .value.state == "active")] | length > 0) as $held
            | if (.chiefs[$c].primary_displace == true) or ($held | not) then
                (.chiefs |= with_entries(if (.value.nwo | ascii_downcase) == $n then .value.primary = false else . end))
                | .chiefs[$c].primary = true
              else . end
            | del(.chiefs[$c].primary_wanted) | del(.chiefs[$c].primary_displace)
          else . end')" || die 1 "cannot write chief-target.json"
    pred_rm="$(printf '%s' "$entry" | jq -r 'select(.succeeds.token == true) | "exec-\(.succeeds.id)-\(.succeeds.epoch).token"')"
    [ -z "$pred_rm" ] || rm -f "$AUTH_DIR/$pred_rm"
    printf 'confirmed %s epoch=%s\n' "$id" "$(printf '%s' "$entry" | jq -r '.epoch')"
}

do_retire() {
    local chief=""
    while [ "$#" -gt 0 ]; do
        case "$1" in --chief) chief="${2:-}"; shift 2 || usage ;; *) usage ;; esac
    done
    valid_id "$chief" || die 2 "retire needs --chief <id>"
    local json entry mode reason="" st rc=0 inbox stale hb reg newest n
    json="$(read_file)" || die 1 "chief-target.json is unreadable or unparsable; nothing written"
    entry="$(printf '%s' "$json" | jq -c --arg c "$chief" '.chiefs[$c] // empty')"
    [ -n "$entry" ] || die 1 "no entry for $chief; nothing written"
    mode="$(printf '%s' "$entry" | jq -r '.mode')"
    if [ "$mode" = t3 ]; then
        st="$(thread_state "$(printf '%s' "$entry" | jq -r '.threadId')")" || die 1 "thread list unreadable; $chief kept"
        case "$st" in missing) reason=missing ;; settled) reason=settled ;; *) die 1 "$chief is live (thread $st); kept" ;; esac
    else
        inbox="$(printf '%s' "$entry" | jq -r '.inbox')"
        if [ -e "$inbox.wait.lock" ]; then
            { exec 8>>"$inbox.wait.lock"; } 2>/dev/null || die 1 "lock probe failed for $inbox; $chief kept"
            himmel_flock -n 8 || rc=$?  # gnu-ok: Linux-only kit (util-linux flock, PLATFORM GUARD)  # prim-ok: the non-blocking waiter-lock claim is held on fd 8 until the entry is removed
            case "$rc" in
                0) ;;
                1) die 1 "$chief is live (waiter lock held); kept" ;;
                *) die 1 "lock probe failed for $inbox; $chief kept" ;;
            esac
        fi
        stale="${CHIEF_TARGET_RETIRE_STALE_SEC:-1800}"
        case "$stale" in ''|*[!0-9]*) stale=1800 ;; esac
        hb="$(sed -n '1s/^hb=\([0-9][0-9]*\) .*/\1/p' "$inbox.wait" 2>/dev/null)"  # swallow-ok: no heartbeat file reads as never armed
        reg="$(printf '%s' "$entry" | jq -r '.registered_epoch // 0')"
        newest="${reg:-0}"
        case "$hb" in ''|*[!0-9]*) ;; *) [ "$hb" -le "$newest" ] || newest="$hb" ;; esac
        n="$(now)"
        [ $((n - newest)) -ge "$stale" ] || die 1 "$chief's waiter lock is free but its heartbeat or registration is under $stale s old (a live chief releases the lock on every wake); kept"
        reason="lock-free"
    fi
    write_file "$(printf '%s' "$json" | jq -c --arg c "$chief" --argjson e "$(printf '%s' "$entry" | jq -r '.epoch')" 'del(.chiefs[$c]) | .epochs[$c] = ([(.epochs[$c] // 0), $e] | max)')" || die 1 "cannot write chief-target.json"
    printf 'retired %s epoch=%s press=%s reason=%s\n' "$chief" "$(printf '%s' "$entry" | jq -r '.epoch')" "$(printf '%s' "$entry" | jq -r '.press')" "$reason"
}

do_pass-on() {
    local chief="" thread="" doc="" from=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --chief) chief="${2:-}"; shift 2 || usage ;;
            --thread) thread="${2:-}"; shift 2 || usage ;;
            --doc) doc="${2:-}"; shift 2 || usage ;;
            --from) from="${2:-}"; shift 2 || usage ;;
            *) usage ;;
        esac
    done
    valid_id "$chief" || die 2 "pass-on needs --chief <id> ([A-Za-z0-9._-], at most 80)"
    valid_id "$from" || die 2 "pass-on needs --from <your own chief id>"
    valid_thread "$thread" || die 2 "pass-on needs --thread <threadId>"
    valid_abs "$doc" || die 2 "pass-on needs an absolute --doc"
    [ -f "$doc" ] && [ -r "$doc" ] || die 1 "the document $doc cannot be read; nothing written"

    local json nwo="" found old old_thread limit record rc=0 verdict floor old_epoch epoch press ts_epoch newjson
    json="$(read_file)" || die 1 "chief-target.json is unreadable or unparsable; nothing written"
    # shellcheck source=../lib/go-gate.sh
    . "$REPO/scripts/lib/go-gate.sh" || die 1 "cannot load scripts/lib/go-gate.sh; nothing written"
    nwo="$(go_origin_slug "$REPO")" || die 1 "the repository of this checkout cannot be determined; nothing written"
    found="$(printf '%s' "$json" | jq -c --arg n "$nwo" '[.chiefs | to_entries[] | select(.value.mode == "t3" and .value.state == "active" and .value.primary == true and ((.value.nwo // "") | ascii_downcase) == $n)]')" || die 1 "chief-target.json has an entry that cannot be read; nothing written"
    case "$(printf '%s' "$found" | jq 'length')" in
        1) ;;
        0) die 1 "no active primary T3 chief is registered for $nwo; nothing written" ;;
        *) die 1 "more than one active primary T3 chief is registered for $nwo; nothing written" ;;
    esac
    old="$(printf '%s' "$found" | jq -r '.[0].key')"
    [ "$from" = "$old" ] || die 1 "the primary chief is $old, not $from; nothing written"
    printf '%s' "$json" | jq -e --arg n "$nwo" '[.chiefs[] | select(.primary == true and ((.nwo // "") | ascii_downcase) == $n)] | length == 1' >/dev/null || die 1 "another entry for $nwo is marked primary beside $old; nothing written"
    old_thread="$(printf '%s' "$found" | jq -r '.[0].value.threadId // empty')"
    [ -n "$old_thread" ] || die 1 "the entry of $old names no thread; nothing written"
    printf '%s' "$json" | jq -e --arg c "$chief" '.chiefs | has($c) | not' >/dev/null || die 1 "the chief id $chief is already on the list; nothing written"
    [ "$thread" != "$old_thread" ] || die 1 "thread $thread is the primary chief's own; nothing written"
    printf '%s' "$json" | jq -e --arg t "$thread" '[.chiefs[] | select(.state == "active" and .threadId == $t)] | length == 0' >/dev/null || die 1 "thread $thread already has an active entry; nothing written"

    # shellcheck source=../lib/portable-timeout.sh
    . "$REPO/scripts/lib/portable-timeout.sh" || die 1 "cannot load scripts/lib/portable-timeout.sh; nothing written"
    limit="${CHIEF_TARGET_RECORD_TIMEOUT:-90}"
    case "$limit" in ''|*[!0-9]*|0*) limit=90 ;; esac
    local -a reader
    if [ -n "${CHIEF_TARGET_THREAD_LIST:-}" ]; then read -r -a reader <<< "$CHIEF_TARGET_THREAD_LIST"
    else reader=(bash "$REPO/scripts/t3/thread-list.sh"); fi
    record="$(timeout -k 5 "$limit" "${reader[@]}" --record "$thread" </dev/null)" || rc=$?
    case "$rc" in
        0) ;;
        124|137) die 1 "T3 did not answer within $limit s; nothing written" ;;
        *) die 1 "T3's record of thread $thread cannot be read; nothing written" ;;
    esac
    local old_project
    old_project="$(timeout -k 5 "$limit" "${reader[@]}" --record "$old_thread" </dev/null | jq -r --arg o "$old_thread" '[.threads[] | select(.threadId == $o)] | .[0].projectId // empty' 2>/dev/null)" || old_project=""  # swallow-ok: an unknown project refuses the operator-opened thread below
    verdict="$(printf '%s' "$record" | jq -r --arg t "$thread" --arg o "$old_thread" --arg p "$old_project" '
        if (.threads | type) != "array" then "T3 gave no readable record of thread \($t)"
        else ([.threads[] | select(.threadId == $t)] | .[0]) as $r
            | if $r == null then "thread \($t) is unknown to T3"
              elif $r.launchedFrom != $o and ($r.createdBy != "user" or $r.creationSource != "web") then "thread \($t) was not launched by the thread of the primary chief, and T3 does not show that the operator opened it"
              elif $r.launchedFrom != $o and ($p == "" or ($r.projectId // "") != $p) then "thread \($t) is not shown to be in the project of the primary chief"
              elif ($r | has("parentThreadId") and has("delegated") | not) then "T3 does not show whether thread \($t) has a parent"
              elif $r.parentThreadId != null or $r.delegated != false then "thread \($t) is a delegated or forked thread"
              elif $r.settled != false then "thread \($t) is settled, or T3 does not show that it is not"
              elif $r.turnRan != true then
                  (if $r.queued == true then "thread \($t) only waits in the queue, no turn of it ran" else "no turn of thread \($t) was completed or is running: send it a message, then pass on again once that turn runs" end)
              elif $r.state != "running" and $r.state != "waiting" then "the latest turn of thread \($t) failed, is blocked or is in a state this script does not know"
              else "ok" end
        end' 2>/dev/null)" || die 1 "T3's record of thread $thread cannot be read; nothing written"
    [ "$verdict" = ok ] || die 1 "${verdict:-T3 gave no record of thread $thread}; nothing written"

    floor="$(printf '%s' "$json" | jq -r --arg c "$chief" '(.epochs // {})[$c] // 0')"
    case "$floor" in ''|*[!0-9]*|0?*) die 1 "the stored epoch floor for $chief is not a number; nothing written" ;; esac
    old_epoch="$(printf '%s' "$found" | jq -r '.[0].value.epoch')"
    case "$old_epoch" in ''|*[!0-9]*|0?*) die 1 "the stored epoch for $old is not a number; nothing written" ;; esac
    epoch=$((floor + 1))
    if [ -f "$CP_DIR/merge-runner.enabled" ]; then press=runner; else press=chief; fi
    ts_epoch="$(now)"
    newjson="$(printf '%s' "$json" | jq -c \
        --arg c "$chief" --arg old "$old" --arg nwo "$nwo" --arg thread "$thread" --arg doc "$doc" --arg press "$press" \
        --argjson te "$ts_epoch" --argjson epoch "$epoch" --argjson oe "$old_epoch" '
        del(.chiefs[$old])
        | .epochs[$old] = ([(.epochs[$old] // 0), $oe] | max)
        | .chiefs[$c] = {nwo: $nwo, mode: "t3", state: "active", doc: $doc, manifest: null, epoch: $epoch,
            registered_at: ($te | todateiso8601), registered_epoch: $te, press: $press, primary: true, threadId: $thread}')" || die 1 "cannot build the entry; nothing written"
    write_file "$newjson" || die 1 "cannot write chief-target.json"
    printf 'passed on %s -> %s epoch=%s press=%s; no branch report is made here, the last list: python3 %q report --repo %q\n' "$old" "$chief" "$epoch" "$press" "$HERE/branch-owners.py" "$REPO"
    put_on_record "$thread" "$doc"
    follow "$chief" "$thread" "$old" "$old_thread"
}

branch_list() {
    local record="" nwo="" origin=""
    while [ "$#" -gt 0 ]; do
        [ "$1" != --doc ] || record="${2:-}"
        [ "$1" != --nwo ] || nwo="${2:-}"
        shift
    done
    # shellcheck source=../lib/go-gate.sh
    . "$REPO/scripts/lib/go-gate.sh" && origin="$(go_origin_slug "$REPO")" || origin=""  # swallow-ok: no readable origin URL prints the list
    nwo="$(printf '%s' "$nwo" | tr '[:upper:]' '[:lower:]')"
    if [ -n "$origin" ] && [ "$origin" != "$nwo" ]; then
        echo "chief-target: local branches: skipped: --nwo $nwo is not the repository of this checkout ($origin)" >&2
        return 0
    fi
    set -- report --repo "$REPO"
    [ -z "$record" ] || set -- "$@" --names "${record%.md}-BRANCHES.tsv"
    python3 "$HERE/branch-owners.py" "$@" || echo "chief-target: warning: the list of local branches could not be made: python3 $HERE/branch-owners.py $*" >&2
}

verb="${1:-}"
[ "$#" -ge 1 ] || usage
shift
case "$verb" in register|confirm|retire) ;; pass-on) [ ! -e "$LOCK" ] || { [ -f "$LOCK" ] && [ -r "$LOCK" ] && [ -w "$LOCK" ]; } || die 1 "the lock $LOCK cannot be opened; nothing written" ;; *) usage ;; esac
mkdir -p "$CP_DIR" || die 1 "cannot create $CP_DIR"
[ "$verb" != pass-on ] || fixed_places
with_lock "$LOCK" "do_$verb" "$@" || exit $?
[ "$verb" != register ] || branch_list "$@"
