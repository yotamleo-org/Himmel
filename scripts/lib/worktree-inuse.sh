#!/usr/bin/env bash
# worktree-inuse.sh — shared predicate: is a live process holding a directory
# inside this worktree, and did a failed `git worktree remove` leave it whole?
#
# A plain `git worktree remove` is NOT atomic: it deletes the CONTENTS,
# removes the `.git` file, removes the `git worktree list` admin row, and only
# THEN does the final rmdir. So a non-zero rc does NOT mean "refused up front,
# tree unchanged": whatever blocked the rmdir left the tree GUTTED and already
# deregistered.
# An atomic rename probe (`mv <wt> <wt>.probe`, rename straight back) is
# strictly MORE conservative than git's rmdir.
#
# Provides two functions for any caller about to attempt (or that just
# attempted) a `git worktree remove`:
#   worktree_in_use <path>            -- probe BEFORE the remove
#   worktree_intact <primary> <path>  -- verify AFTER a FAILED remove
#
# DO NOT add set -e / set -euo pipefail at file scope — this is a sourced
# library; that would leak into the sourcing shell.

# shellcheck disable=SC2034  # WORKTREE_INUSE_RESULT and WORKTREE_INUSE_DETAIL are output contract globals, read by sourcing scripts

# Is a live process holding a directory inside this worktree?
# A `git worktree remove` is NOT atomic (see above): a blocked FINAL rmdir
# fails only after the contents and the `worktree list` admin entry are
# already gone. This probe runs BEFORE the remove and predicts its outcome: renaming
# the worktree directory needs exactly the same precondition (nothing has it
# open) that the final rmdir needs, the rename is atomic, and it mutates
# nothing when it fails. Deliberately CONSERVATIVE, not a lock system:
# anything that blocks a rename also blocks the rmdir, so this can only
# over-skip, never under-skip, a remove that would otherwise fail partway.
# Best-effort by design: on POSIX a process's cwd blocks neither the rename
# nor the rmdir, so the probe is a no-op there and the ordinary remove path
# decides — which is fine, because on POSIX the remove itself succeeds
# cleanly.
#
# This is still probe-then-act, not a lock: a successful round-trip proves
# only that nothing held the tree AT THAT MOMENT. A process that opens
# a handle in the window between the probe returning and the caller's
# `git worktree remove` reproduces the exact failure this probe exists to
# predict. Closing that window needs a lock held across probe+remove, which
# this deliberately does not do. worktree_intact
# (below) is the backstop for that residual: a tree lost to this race is
# reported as gutted with a recovery recipe, never silently.
# Sets WORKTREE_INUSE_RESULT (a caller-facing outcome tag) and
# WORKTREE_INUSE_DETAIL (one sentence appended to the operator message).
# Returns 0 = in use, do not touch; 1 = free to remove.
WORKTREE_INUSE_RESULT=""
WORKTREE_INUSE_DETAIL=""
WORKTREE_INUSE_DARWIN_WARNED=""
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
    if [ "${WORKTREE_INUSE_READONLY:-0}" = "1" ]; then
        return 1
    fi
    if [ -z "$WORKTREE_INUSE_DARWIN_WARNED" ] && [ "$(uname -s 2>/dev/null)" = "Darwin" ]; then
        WORKTREE_INUSE_DARWIN_WARNED=1
        echo "worktree-inuse: this platform (Darwin) has no /proc to scan for a live holder -- in-use detection here falls back to the rename probe alone, which does NOT detect a holder (POSIX rename ignores open handles/cwd, same as Linux)." >&2
    fi

    if ! mv "$path" "$probe" 2>/dev/null; then
        WORKTREE_INUSE_RESULT="in-use-skipped"
        WORKTREE_INUSE_DETAIL="Renaming the worktree directory was blocked, which means the final removal step git needs would be blocked too -- most likely because a live process still has it open, though that was not directly confirmed."
        return 0
    fi

    if ! mv "$probe" "$path" 2>/dev/null; then
        WORKTREE_INUSE_RESULT="probe-stranded"
        if [ -e "$path" ]; then
            WORKTREE_INUSE_DETAIL="The in-use probe renamed the worktree to '$probe' and then failed to rename it back -- and '$path' is now occupied by something else. Do not run mv or rm -- inspect both '$probe' and '$path' and reconcile them by hand."
        else
            WORKTREE_INUSE_DETAIL="The in-use probe renamed the worktree to '$probe' and then failed to rename it BACK. Recover with: mv '$probe' '$path'"
        fi
        return 0
    fi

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
