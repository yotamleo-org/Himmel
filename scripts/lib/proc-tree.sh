#!/usr/bin/env bash
# scripts/lib/proc-tree.sh -- terminate a background job AND everything it
# spawned.
#

proc_tree_is_windows() {
    case "${BASH_VERSINFO[5]}" in *-msys*|*-cygwin*) return 0 ;; esac
    return 1
}

proc_tree_process_identity() {
    local pid="$1" value=""
    [ -n "$pid" ] || return 1

    value=$(unset COLUMNS; TZ=UTC LC_ALL=C ps -ww -p "$pid" -o lstart= -o command= 2>/dev/null) || value=""
    [ -n "$value" ] || return 1
    printf 'posix:%s\n' "$value"
}

proc_tree_process_alive() {
    local pid="$1" err=""
    [ -n "$pid" ] || return 1
    kill -0 "$pid" 2>/dev/null && return 0
    err=$(LC_ALL=C kill -0 "$pid" 2>&1 >/dev/null)
    case "$err" in
        *"No such process"*) return 1 ;;
        *) return 2 ;;
    esac
}

proc_tree_process_identity_matches() {
    local pid="$1" expected="$2" actual="" alive_rc=0
    [ -n "$expected" ] || return 2
    proc_tree_process_alive "$pid" || alive_rc=$?
    if [ "$alive_rc" -ne 0 ]; then
        [ "$alive_rc" -eq 1 ] && return 1
        return 2
    fi
    actual=$(proc_tree_process_identity "$pid") || return 2
    [ "$actual" = "$expected" ]
}

proc_tree_liveness_matches() {
    local pid="$1" expected="$2"
    if [ -n "$expected" ]; then
        proc_tree_process_identity_matches "$pid" "$expected"
        return
    fi
    proc_tree_process_alive "$pid"
}

_PROC_TREE_PS_MODE=""
proc_tree_group_members() {
    local pgid="$1" table=""
    if [ -z "$_PROC_TREE_PS_MODE" ]; then
        if [ -n "$(ps -e -o pid=,pgid=,stat= 2>/dev/null)" ]; then
            _PROC_TREE_PS_MODE="posix"
        else
            _PROC_TREE_PS_MODE="table"
        fi
    fi
    if [ "$_PROC_TREE_PS_MODE" = "posix" ]; then
        table=$(ps -e -o pid=,pgid=,stat= 2>/dev/null) || return 1
        printf '%s\n' "$table" | awk -v g="$pgid" '$2==g && $3 !~ /^Z/ { print $1 }'
        return 0
    fi
    table=$(ps 2>/dev/null) || return 1
    printf '%s\n' "$table" | awk -v g="$pgid" 'NR>1 && $3==g { print $1 }'
}

proc_tree_group_alive() {
    [ -n "$(proc_tree_group_members "$1")" ]
}

proc_tree_terminate() {
    local pid="$1" grace="${2:-3}" expected_identity="${3:-}" guarded=0
    local member member_identity i leader_identity_rc survivor_verified=0 identity_rc=0
    local -a member_pids=() member_identities=()
    [ -n "$pid" ] || return 0
    [ "$#" -ge 3 ] && guarded=1

    if [ "$guarded" -eq 1 ]; then
        identity_rc=0
        proc_tree_process_identity_matches "$pid" "$expected_identity" || identity_rc=$?
        if [ "$identity_rc" -ne 0 ]; then
            [ "$identity_rc" -eq 1 ] && return 3
            return 2
        fi
        for member in $(proc_tree_group_members "$pid"); do
            member_identity=$(proc_tree_process_identity "$member") || member_identity=''
            [ -n "$member_identity" ] || continue
            member_pids[${#member_pids[@]}]="$member"
            member_identities[${#member_identities[@]}]="$member_identity"
        done
        if ! kill -TERM -"$pid" 2>/dev/null; then
            proc_tree_group_alive "$pid" || return 0
            return 2
        fi
    else
        kill -TERM -"$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
    fi

    sleep "$grace"

    proc_tree_group_alive "$pid" || return 0
    if [ "$guarded" -eq 1 ]; then
        leader_identity_rc=0
        proc_tree_process_identity_matches "$pid" "$expected_identity" || leader_identity_rc=$?
        if [ "$leader_identity_rc" -eq 0 ]; then
            if ! kill -KILL -"$pid" 2>/dev/null; then
                proc_tree_group_alive "$pid" || return 0
                return 2
            fi
        else
            i=0
            while [ "$i" -lt "${#member_pids[@]}" ]; do
                member=${member_pids[$i]}
                member_identity=${member_identities[$i]}
                if proc_tree_process_identity_matches "$member" "$member_identity"; then
                    survivor_verified=1
                    kill -KILL "$member" 2>/dev/null || true
                fi
                i=$((i + 1))
            done
            [ "$survivor_verified" -eq 1 ] || return 2
            sleep 1
            proc_tree_group_alive "$pid" || return 0
            return 1
        fi
    else
        kill -KILL -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
    fi
    sleep 1

    proc_tree_group_alive "$pid" || return 0
    return 1
}

proc_tree_group_terminate() {
    local pid="$1" grace="${2:-3}" member member_identity i identity_unverified=0
    local -a member_pids=() member_identities=()
    [ -n "$pid" ] || return 0
    proc_tree_group_alive "$pid" || return 0

    for member in $(proc_tree_group_members "$pid"); do
        member_identity=$(proc_tree_process_identity "$member") || member_identity=''
        if [ -z "$member_identity" ]; then
            identity_unverified=1
            continue
        fi
        member_pids[${#member_pids[@]}]="$member"
        member_identities[${#member_identities[@]}]="$member_identity"
    done

    i=0
    while [ "$i" -lt "${#member_pids[@]}" ]; do
        member=${member_pids[$i]}
        member_identity=${member_identities[$i]}
        if proc_tree_process_identity_matches "$member" "$member_identity"; then
            kill -TERM "$member" 2>/dev/null || true
        else
            identity_unverified=1
        fi
        i=$((i + 1))
    done
    sleep "$grace"
    if ! proc_tree_group_alive "$pid"; then
        [ "$identity_unverified" -eq 0 ] || return 2
        return 0
    fi

    i=0
    while [ "$i" -lt "${#member_pids[@]}" ]; do
        member=${member_pids[$i]}
        member_identity=${member_identities[$i]}
        if proc_tree_process_identity_matches "$member" "$member_identity"; then
            kill -KILL "$member" 2>/dev/null || true
        else
            identity_unverified=1
        fi
        i=$((i + 1))
    done
    sleep 1
    if ! proc_tree_group_alive "$pid"; then
        [ "$identity_unverified" -eq 0 ] || return 2
        return 0
    fi

    [ "$identity_unverified" -eq 0 ] || return 2
    return 1
}
