#!/usr/bin/env bash
# scripts/lib/proc-tree.sh -- terminate a background job AND everything it
# spawned.
#

proc_tree_is_windows() {
    [ -r "/proc/$$/winpid" ]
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

proc_tree_usage() {
  ps -e -o pid=,ppid=,pgid=,stat=,time=,comm= 2>/dev/null | awk -v root="$1" '
    { pid[NR]=$1; up[NR]=$2; grp[NR]=$3; st[NR]=$4; t[NR]=$5; name[NR]=$6 }
    END {
      in_suite[root]=1
      do {
        more=0
        for (i=1; i<=NR; i++) if (!(pid[i] in in_suite) && (grp[i]==root || (up[i] in in_suite))) { in_suite[pid[i]]=1; more=1 }
      } while (more)
      for (i=1; i<=NR; i++) if (pid[i] in in_suite) {
        d=0; c=t[i]
        if (split(c, a, "-")==2) { d=a[1]; c=a[2] }
        n=split(c, a, ":"); sec=0
        for (k=1; k<=n; k++) sec=sec*60+a[k]
        sum+=sec+d*86400
        if (st[i] !~ /^Z/) printf "    %s %s %s %s\n", pid[i], st[i], t[i], name[i]
      }
      printf "%d\n", sum
    }'
}
proc_tree_log_stat() {
  stat -c '%s %Y' "$1" 2>/dev/null || stat -f '%z %m' "$1" 2>/dev/null
}
proc_tree_watch() {
  local suite=$1 pid=$2 log=$3 rcfile=$4 cap=$5 limit=$6
  local from=$SECONDS at look=$(( cap / 2 )) size cpu=0 was_size=0 was_cpu=0 silent procs seen why end=0 age
  [ "$limit" -ge "$cap" ] || limit=$cap
  [ "$look" -le 30 ] || look=30
  [ "$look" -ge 1 ] || look=1
  sleep $((cap - look))
  while [ ! -s "$rcfile" ]; do
    at=$((SECONDS - from))
    read -r size silent < <(proc_tree_log_stat "$log") || size=$was_size silent=''
    procs=$(proc_tree_usage "$pid")
    cpu=$((${procs##*$'\n'} + 0))
    if [ "$at" -ge "$cap" ]; then
      age=unknown
      if [ -n "$silent" ]; then silent=$(( $(date +%s) - silent )) age="${silent}s ago"; fi
      seen="$suite after ${at}s (cap ${cap}s): log $size bytes ($((size - was_size)) new), processor ${cpu}s ($((cpu - was_cpu)) new), last line $age"
      why=''
      if [ "$size" -eq "$was_size" ] && { [ "$cpu" -eq "$was_cpu" ] || [ "${silent:-$cap}" -ge "$cap" ]; }; then
        why='no sign of progress'
      elif [ "$at" -ge "$limit" ]; then
        why='the run has no time left'
        end=3
      fi
      if [ -n "$why" ]; then
        [ ! -s "$rcfile" ] || return 1
        printf '[LOOK] %s; %s, stopping it. Its processes:\n' "$seen" "$why"
        case "$procs" in *$'\n'*) printf '%s\n' "${procs%$'\n'*}" ;; esac
        return "$end"
      fi
      printf '[LOOK] %s; still working, not stopped\n' "$seen"
      [ $((at + look)) -le "$limit" ] || look=$((limit - at))
    fi
    was_size=$size was_cpu=$cpu
    sleep "$look"
  done
  return 1
}
