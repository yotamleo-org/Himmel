#!/usr/bin/env bash
# worktree-inuse.sh — shared predicate: is a live process holding a directory
# inside this worktree, and did a failed `git worktree remove` leave it whole?
#

# shellcheck disable=SC2034  # WORKTREE_INUSE_RESULT and WORKTREE_INUSE_DETAIL are output contract globals, read by sourcing scripts

WORKTREE_INUSE_RESULT=""
WORKTREE_INUSE_DETAIL=""
WORKTREE_INUSE_DARWIN_WARNED=""
_WORKTREE_INUSE_PATH=""
_WORKTREE_INUSE_PROBE=""
_WORKTREE_INUSE_SAVED_TRAPS=""
_WORKTREE_INUSE_LSOF_PIDS=""

_worktree_inuse_restore_dir() {
    if [ -n "$_WORKTREE_INUSE_PROBE" ] && [ -e "$_WORKTREE_INUSE_PROBE" ] && [ ! -e "$_WORKTREE_INUSE_PATH" ]; then
        command mv "$_WORKTREE_INUSE_PROBE" "$_WORKTREE_INUSE_PATH" 2>/dev/null
    fi
}

_worktree_inuse_arm_traps() {
    _WORKTREE_INUSE_SAVED_TRAPS=$(trap -p INT TERM HUP)
    trap '_worktree_inuse_on_signal 1' HUP
    trap '_worktree_inuse_on_signal 2' INT
    trap '_worktree_inuse_on_signal 15' TERM
}

_worktree_inuse_disarm_traps() {
    trap - INT TERM HUP
    if [ -n "$_WORKTREE_INUSE_SAVED_TRAPS" ]; then
        eval "$_WORKTREE_INUSE_SAVED_TRAPS"
    fi
    _WORKTREE_INUSE_SAVED_TRAPS=""
}

_worktree_inuse_on_signal() {
    _worktree_inuse_restore_dir
    _worktree_inuse_disarm_traps
    exit $((128 + $1))
}

_worktree_inuse_lsof_scan() {
    local path="$1" lsof_bin="${WORKTREE_INUSE_LSOF:-lsof}" limit="${WORKTREE_INUSE_LSOF_TIMEOUT:-5}"
    local out lsof_pid ticks=0 max_ticks
    _WORKTREE_INUSE_LSOF_PIDS=""
    case "$limit" in ''|*[!0-9]*) limit=5 ;; esac
    max_ticks=$((limit * 10))
    command -v "$lsof_bin" >/dev/null 2>&1 || return 1
    out=$(mktemp "${TMPDIR:-/tmp}/worktree-inuse-lsof.XXXXXX") || return 1
    "$lsof_bin" -w -Fp +D "$path" >"$out" 2>/dev/null &
    lsof_pid=$!
    while kill -0 "$lsof_pid" 2>/dev/null && [ "$ticks" -lt "$max_ticks" ]; do
        sleep 0.1
        ticks=$((ticks + 1))
    done
    if kill -0 "$lsof_pid" 2>/dev/null; then
        kill "$lsof_pid" 2>/dev/null
        wait "$lsof_pid" 2>/dev/null
        rm -f "$out"
        return 1
    fi
    wait "$lsof_pid" 2>/dev/null
    _WORKTREE_INUSE_LSOF_PIDS=$(sed -n 's/^p\([0-9][0-9]*\)$/\1/p' "$out" | sort -u | tr '\n' ' ')
    rm -f "$out"
    return 0
}

_worktree_inuse_ancestry() {
    local pid="$$" ppid i=0 chain=" $$ "
    while [ "$pid" != "1" ] && [ "$i" -lt 50 ]; do
        i=$((i + 1))
        ppid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
        [ -n "$ppid" ] || break
        case "$chain" in *" $ppid "*) break ;; esac
        chain="$chain$ppid "
        pid="$ppid"
    done
    printf '%s' "$chain"
}

worktree_in_use() {
    local path="$1"
    local probe="${path}.worktree-inuse-probe"
    WORKTREE_INUSE_RESULT=""
    WORKTREE_INUSE_DETAIL=""

    if [ -e "$probe" ]; then
        WORKTREE_INUSE_RESULT="probe-stranded"
        if [ -e "$path" ]; then
            WORKTREE_INUSE_DETAIL="Both '$probe' and '$path' exist: the probe directory is a leftover from an earlier interrupted probe. Do not run mv or rm -- inspect both paths and reconcile them by hand."
        else
            WORKTREE_INUSE_DETAIL="A previous in-use probe never renamed back: '$probe' still exists. Recover with: mv '$probe' '$path'"
        fi
        return 0
    fi

    if [ "$(uname -s 2>/dev/null)" = "Linux" ] && [ -d /proc/self ]; then
        local inuse_path_real
        inuse_path_real=$(cd "$path" 2>/dev/null && pwd -P) || inuse_path_real="$path"

        local inuse_self_pid="${BASHPID:-$$}"
        local inuse_ancestry=" $inuse_self_pid "
        local inuse_walk_pid="$inuse_self_pid" inuse_ppid inuse_walk_i=0
        while [ "$inuse_walk_pid" != "1" ] && [ "$inuse_walk_i" -lt 200 ]; do
            inuse_walk_i=$((inuse_walk_i + 1))
            inuse_ppid=$(awk '/^PPid:/{print $2; exit}' "/proc/$inuse_walk_pid/status" 2>/dev/null)
            [ -n "$inuse_ppid" ] || break
            case "$inuse_ancestry" in
                *" $inuse_ppid "*) break ;;
            esac
            inuse_ancestry="$inuse_ancestry$inuse_ppid "
            inuse_walk_pid="$inuse_ppid"
        done

        local inuse_entry inuse_pid inuse_cwd inuse_comm inuse_found_cwd=0 inuse_proc="${WORKTREE_INUSE_PROC:-/proc}" inuse_row
        while IFS= read -r -d '' inuse_row; do
            case "$inuse_row" in [0-9]*/cwd\|?*) ;; *) continue ;; esac
            inuse_pid="${inuse_row%%/cwd|*}"
            inuse_cwd="${inuse_row#*/cwd|}"
            inuse_entry="$inuse_proc/$inuse_pid"
            inuse_found_cwd=1
            case "$inuse_cwd" in
                "$inuse_path_real"|"$inuse_path_real"/*)
                    case "$inuse_ancestry" in
                        *" $inuse_pid "*)
                            continue
                            ;;
                    esac
                    WORKTREE_INUSE_RESULT="in-use-confirmed"
                    inuse_comm=$(tr '\0' ' ' < "$inuse_entry/cmdline" 2>/dev/null | cut -c1-80)
                    [ -n "$inuse_comm" ] || inuse_comm=$(cat "$inuse_entry/comm" 2>/dev/null)
                    WORKTREE_INUSE_DETAIL="Process $inuse_pid has its working directory at '$inuse_cwd', inside '$path' -- confirmed via /proc, not inferred from a blocked rename. Holder command: (${inuse_comm:-unknown})."
                    return 0
                    ;;
            esac
        done < <({ cd / && find "$inuse_proc" -mindepth 2 -maxdepth 2 -type l -name cwd -printf '%P|%l\0' | LC_ALL=C sort -z; } 2>/dev/null)  # gnu-ok: /proc is Linux-only, where GNU find's -printf is always present
        if [ "$inuse_found_cwd" -eq 0 ]; then
            WORKTREE_INUSE_RESULT="in-use-scan-failed"
            WORKTREE_INUSE_DETAIL="/proc is present but no process cwd could be resolved across ANY pid, which is not how a normal scan looks -- treating this as unable to confirm the tree is free rather than trusting the rename probe, which is a known no-op on this platform. Refusing to remove '$path' out of caution."
            return 0
        fi
    fi
    if [ "$(uname -s 2>/dev/null)" = "Darwin" ]; then
        if _worktree_inuse_lsof_scan "$path"; then
            local inuse_lsof_ancestry inuse_lsof_pid
            inuse_lsof_ancestry=$(_worktree_inuse_ancestry)
            for inuse_lsof_pid in $_WORKTREE_INUSE_LSOF_PIDS; do
                case "$inuse_lsof_ancestry" in *" $inuse_lsof_pid "*) continue ;; esac
                WORKTREE_INUSE_RESULT="in-use-confirmed"
                WORKTREE_INUSE_DETAIL="Process $inuse_lsof_pid holds a file or working directory inside '$path' -- confirmed via lsof, not inferred from a blocked rename. Holder command: ($(ps -o command= -p "$inuse_lsof_pid" 2>/dev/null | cut -c1-80))."
                return 0
            done
        elif [ -z "$WORKTREE_INUSE_DARWIN_WARNED" ]; then
            WORKTREE_INUSE_DARWIN_WARNED=1
            echo "worktree-inuse: this platform (Darwin) has no /proc and lsof gave no usable answer -- in-use detection here falls back to the rename probe alone, which does NOT detect a holder (POSIX rename ignores open handles/cwd, same as Linux)." >&2
        fi
    fi
    if [ "${WORKTREE_INUSE_READONLY:-0}" = "1" ]; then
        return 1
    fi

    _WORKTREE_INUSE_PATH="$path"
    _WORKTREE_INUSE_PROBE="$probe"
    _worktree_inuse_arm_traps
    if ! mv "$path" "$probe" 2>/dev/null; then
        _worktree_inuse_disarm_traps
        WORKTREE_INUSE_RESULT="in-use-skipped"
        WORKTREE_INUSE_DETAIL="Renaming the worktree directory was blocked, which means the final removal step git needs would be blocked too -- most likely because a live process still has it open, though that was not directly confirmed."
        return 0
    fi

    if ! mv "$probe" "$path" 2>/dev/null; then
        _worktree_inuse_disarm_traps
        WORKTREE_INUSE_RESULT="probe-stranded"
        if [ -e "$path" ]; then
            WORKTREE_INUSE_DETAIL="The in-use probe renamed the worktree to '$probe' and then failed to rename it back -- and '$path' is now occupied by something else. Do not run mv or rm -- inspect both '$probe' and '$path' and reconcile them by hand."
        else
            WORKTREE_INUSE_DETAIL="The in-use probe renamed the worktree to '$probe' and then failed to rename it BACK. Recover with: mv '$probe' '$path'"
        fi
        return 0
    fi

    _worktree_inuse_disarm_traps

    if [ ! -e "$path/.git" ]; then
        WORKTREE_INUSE_RESULT="probe-stranded"
        WORKTREE_INUSE_DETAIL="The in-use probe renamed the worktree to '$probe' and the rename back to '$path' reported success, but '$path/.git' is missing -- the worktree may now be nested inside '$path' rather than restored (something likely created a directory at '$path' during the probe). Do not run mv or rm -- inspect '$path' and '$probe' and reconcile them by hand."
        return 0
    fi

    return 1
}

worktree_intact() {
    local primary="$1" path="$2"
    [ -e "$path/.git" ] || return 1

    local path_pwd
    path_pwd=$(cd "$path" 2>/dev/null && pwd -P) || path_pwd="$path"

    local line wt wt_pwd
    while IFS= read -r line; do
        case "$line" in
            "worktree "*)
                wt="${line#worktree }"
                wt_pwd=$(cd "$wt" 2>/dev/null && pwd -P) || wt_pwd="$wt"
                if [ "$wt_pwd" = "$path_pwd" ] || [ "$wt" = "$path" ]; then
                    return 0
                fi
                ;;
        esac
    done < <(git -C "$primary" worktree list --porcelain 2>/dev/null)
    return 1
}
