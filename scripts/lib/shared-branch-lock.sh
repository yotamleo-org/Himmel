#!/usr/bin/env bash
# shared-branch-lock.sh -- serialize commits onto one caller-named shared
# branch across parallel offload-lane dispatchers.
#
# WHY: an offload lane may run in an opt-in "shared branch" mode
# where multiple workers commit serially onto ONE existing branch instead of
# each getting its own throwaway branch. That only stays safe if exactly one
# worker writes at a time (the single-writer invariant, CLAUDE.md Subagent
# policy). This file is the FROZEN serialization primitive both lane
# implementations call before touching the shared branch -- it owns nothing
# about git itself (no commit/push), only "am I allowed to write right now".
# The acquire-wait verb and the namespace knob are
# ADDITIVE: the frozen acquire/release/status behaviour the lane
# implementations depend on is unchanged (they pass no namespace, so they keep
# the default lock root, and `acquire` still never steals a lock).
#
# USAGE (invoke as a script, one verb per call):
#   bash shared-branch-lock.sh acquire <worktree-or-repo-dir> <branch> <lane>
#   bash shared-branch-lock.sh acquire-wait <worktree-or-repo-dir> <branch> <lane> <wait-secs> <ttl-secs>
#   bash shared-branch-lock.sh release <worktree-or-repo-dir> <branch>
#   bash shared-branch-lock.sh release-if-owner <worktree-or-repo-dir> <branch> <expected-owner-json>
#   bash shared-branch-lock.sh status  <worktree-or-repo-dir> <branch>
#
# EXIT CODES:
#   acquire:  0  lock acquired, owner.json written
#             11 already held by another lane/process -- holder info + the
#                manual-release recovery hint are printed to stderr
#             2  usage error (missing arg), the dir is not resolvable to a git
#                common dir, OR the lock dir could not be created for a reason
#                other than "already held" (unwritable/absent lock root,
#                permission error) -- the real mkdir error is printed to stderr
#   release:  0  the lock is gone (removed now, or was already absent -- idempotent)
#             3  the lock dir still exists after rm (e.g. an open handle on
#                Windows, or a permission problem) -- the lock is NOT released,
#                a loud error is printed to stderr
#             2  usage error
#   acquire-wait: same codes as acquire, except 11 means "still
#             held after <wait-secs>" -- the holder info and a timeout line are
#             printed to stderr. A lock whose recorded age exceeds <ttl-secs>
#             is RECLAIMED (released, then re-acquired) with a loud stderr
#             trail. <ttl-secs> 0 disables reclamation.
#   status:   0  free -- nothing printed to stdout beyond "free"
#             11 held -- owner.json contents printed to stdout
#             2  usage error
#
# LOCK LOCATION: the lock is a DIRECTORY (mkdir is atomic -- no TOCTOU race
# between "check" and "create") at:
#   <git-common-dir>/<namespace>/<slug>.lock
# where <slug> is the branch name with every character outside
# [a-zA-Z0-9-] replaced by "-". The git COMMON dir (not the per-worktree
# .git file) is shared by every worktree of the same repo, so a worktree
# path and the primary checkout path resolve to the SAME lock -- that is
# what makes the lock effective across `git worktree add` clones.
#
# NAMESPACE: <namespace> is "himmel-shared-branch" unless
# SHARED_BRANCH_LOCK_NS names a different single path segment. A second
# concern that needs branch-scoped mutual exclusion (the CR marker lock, which
# serializes clear-review-marker.sh against the pre-push marker writer) reuses this
# primitive under its OWN namespace instead of duplicating a lock library --
# sharing one namespace would make an offload lane holding the shared-branch
# COMMIT lock block an unrelated marker write for the whole wait.
#
# NOTE (coarse slugging, intentional): distinct branch names that collapse
# to the same slug (e.g. "feat/x.y_z" and "feat-x-y-z") share ONE lock. This
# is accepted coarseness, not a bug -- a false "already held" is safe (it
# just blocks two unrelated branches from running concurrently); a false
# "free" would not be.
#
# NO AUTO-STEAL, NO PID-LIVENESS PROBING: this file deliberately does not
# try to detect a crashed holder itself; that check belongs to the
# cross-namespace reconciler (reconcile-workers.sh). Acquire
# records SHARED_BRANCH_LOCK_HOLDER_PID when its dispatcher supplies one;
# otherwise it preserves the historical diagnostic fallback of this shell's
# pid. Stale locks are cleared by the reconciler or an explicit release.
#
# TTL RECLAMATION (acquire-wait only): reclamation is driven by
# the acquired_epoch owner.json records at acquire time -- a timestamp WE
# wrote -- never by pid liveness, per the note above. An
# unknown age (no owner.json, unparseable epoch, clock moved backwards) is
# never stale: the safe direction is to keep waiting, since a false "stale"
# steals a LIVE holder's lock while a false "fresh" only costs a wait. `acquire`
# itself is unchanged and still never steals.
#
# CONVENTIONS: bash 3.2-safe (no associative arrays, no ${var,,}, no
# mapfile). `set -uo pipefail`, not -e -- callers care about specific exit
# codes, so failures are checked explicitly rather than aborting the script.
# ASCII only in this file (ASCII-only rule, HIMMEL repo convention; a
# non-ASCII char on a line a shellcheck finding lands on crashes shellcheck).

set -uo pipefail

_sbl_common_dir() {
    _sbl_dir="$1"
    _sbl_out="$(git -C "$_sbl_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
    if [ -n "$_sbl_out" ]; then
        printf '%s\n' "$_sbl_out"
        return 0
    fi
    _sbl_out="$(git -C "$_sbl_dir" rev-parse --git-common-dir 2>/dev/null)"
    if [ -z "$_sbl_out" ]; then
        return 1
    fi
    case "$_sbl_out" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*)
            printf '%s\n' "$_sbl_out"
            return 0
            ;;
    esac
    _sbl_resolved="$(cd "$_sbl_dir" 2>/dev/null && cd "$_sbl_out" 2>/dev/null && pwd -P)"
    if [ -z "$_sbl_resolved" ]; then
        return 1
    fi
    printf '%s\n' "$_sbl_resolved"
    return 0
}

_sbl_slug() {
    printf '%s' "$1" | tr -c 'a-zA-Z0-9-' '-'
}

_sbl_json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

_sbl_ns() {
    _sbl_ns_val="${SHARED_BRANCH_LOCK_NS:-himmel-shared-branch}"
    case "$_sbl_ns_val" in
        ''|*/*|*\\*|.|..)
            echo "shared-branch-lock: invalid SHARED_BRANCH_LOCK_NS '$_sbl_ns_val' -- must be a single path segment" >&2
            return 1
            ;;
    esac
    printf '%s' "$_sbl_ns_val"
}

_sbl_lockdir() {
    _sbl_ldir_repo="$1"
    _sbl_ldir_branch="$2"
    _sbl_ldir_common="$(_sbl_common_dir "$_sbl_ldir_repo")" || return 1
    _sbl_ldir_ns="$(_sbl_ns)" || return 1
    _sbl_ldir_slug="$(_sbl_slug "$_sbl_ldir_branch")"
    printf '%s/%s/%s.lock\n' "$_sbl_ldir_common" "$_sbl_ldir_ns" "$_sbl_ldir_slug"
}

_sbl_owner_age() {
    _sbl_age_owner="$1"
    [ -n "$_sbl_age_owner" ] || return 1
    _sbl_age_epoch="$(printf '%s' "$_sbl_age_owner" | sed -n 's/.*"acquired_epoch":\([0-9][0-9]*\).*/\1/p' | head -1)"
    case "$_sbl_age_epoch" in ''|*[!0-9]*) return 1 ;; esac
    _sbl_age_now="$(date +%s 2>/dev/null)"
    case "$_sbl_age_now" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_sbl_age_now" -ge "$_sbl_age_epoch" ] || return 1
    printf '%s' $((_sbl_age_now - _sbl_age_epoch))
}

shared_branch_lock_acquire() {
    _sbl_a_dir="${1:-}"
    _sbl_a_branch="${2:-}"
    _sbl_a_lane="${3:-}"
    if [ -z "$_sbl_a_dir" ] || [ -z "$_sbl_a_branch" ] || [ -z "$_sbl_a_lane" ]; then
        echo "usage: shared-branch-lock.sh acquire <worktree-or-repo-dir> <branch> <lane>" >&2
        return 2
    fi

    _sbl_a_lockdir="$(_sbl_lockdir "$_sbl_a_dir" "$_sbl_a_branch")"
    if [ -z "$_sbl_a_lockdir" ]; then
        echo "shared-branch-lock: could not derive git common dir for '$_sbl_a_dir'" >&2
        return 2
    fi

    _sbl_a_lockroot="$(dirname "$_sbl_a_lockdir")"
    mkdir -p "$_sbl_a_lockroot" 2>/dev/null

    # prim-ok: non-blocking acquire that the lock dir itself holds until a later release call (rc 11 when held, rc 2 on a real mkdir error); with_lock scopes a lock to one command.
    if _sbl_a_mkerr="$(mkdir "$_sbl_a_lockdir" 2>&1)"; then
        _sbl_a_now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        _sbl_a_holder_pid="${SHARED_BRANCH_LOCK_HOLDER_PID:-$$}"
        case "$_sbl_a_holder_pid" in
            ''|*[!0-9]*|0) _sbl_a_holder_pid="$$" ;;
        esac
        _sbl_a_epoch="$(date +%s 2>/dev/null)"
        case "$_sbl_a_epoch" in ''|*[!0-9]*) _sbl_a_epoch="" ;; esac
        if ! printf '{"pid":%s,"lane":"%s","branch":"%s","acquired_at":"%s"%s}\n' \
            "$_sbl_a_holder_pid" \
            "$(_sbl_json_escape "$_sbl_a_lane")" \
            "$(_sbl_json_escape "$_sbl_a_branch")" \
            "$_sbl_a_now" \
            "${_sbl_a_epoch:+,\"acquired_epoch\":$_sbl_a_epoch}" \
            > "$_sbl_a_lockdir/owner.json" 2>/dev/null; then
            echo "shared-branch-lock: owner.json write failed (lock held anyway)" >&2
        fi
        return 0
    fi

    if [ -d "$_sbl_a_lockdir" ]; then
        echo "shared-branch-lock: already held for branch '$_sbl_a_branch':" >&2
        if [ -f "$_sbl_a_lockdir/owner.json" ]; then
            cat "$_sbl_a_lockdir/owner.json" >&2
        else
            echo "(owner.json missing -- lock dir exists but is mid-acquire or corrupt)" >&2
        fi
        echo "recovery: if the holder is a crashed/stale dispatcher, clear it manually with:" >&2
        echo "  bash shared-branch-lock.sh release '$_sbl_a_dir' '$_sbl_a_branch'" >&2
        return 11
    fi
    echo "shared-branch-lock: cannot create lock dir '$_sbl_a_lockdir': ${_sbl_a_mkerr:-mkdir failed}" >&2
    return 2
}

_sbl_reclaim() {
    _sbl_rc_lockdir="$1"
    _sbl_rc_expect="$2"
    _sbl_rc_q="${_sbl_rc_lockdir}.stale.$$"
    rm -rf "$_sbl_rc_q" 2>/dev/null
    if [ -e "$_sbl_rc_q" ]; then
        return 1
    fi
    mv "$_sbl_rc_lockdir" "$_sbl_rc_q" 2>/dev/null || return 1
    _sbl_rc_got="$(cat "$_sbl_rc_q/owner.json" 2>/dev/null)"
    if [ "$_sbl_rc_got" != "$_sbl_rc_expect" ]; then
        mv "$_sbl_rc_q" "$_sbl_rc_lockdir" 2>/dev/null || rm -rf "$_sbl_rc_q" 2>/dev/null
        return 1
    fi
    rm -rf "$_sbl_rc_q" 2>/dev/null
    if [ -d "$_sbl_rc_q" ]; then
        return 1
    fi
    return 0
}

shared_branch_lock_acquire_wait() {
    _sbl_w_dir="${1:-}"
    _sbl_w_branch="${2:-}"
    _sbl_w_lane="${3:-}"
    _sbl_w_wait="${4:-}"
    _sbl_w_ttl="${5:-}"
    case "$_sbl_w_wait" in ''|*[!0-9]*) _sbl_w_wait="" ;; esac
    case "$_sbl_w_ttl" in ''|*[!0-9]*) _sbl_w_ttl="" ;; esac
    if [ -z "$_sbl_w_dir" ] || [ -z "$_sbl_w_branch" ] || [ -z "$_sbl_w_lane" ] ||
       [ -z "$_sbl_w_wait" ] || [ -z "$_sbl_w_ttl" ]; then
        echo "usage: shared-branch-lock.sh acquire-wait <worktree-or-repo-dir> <branch> <lane> <wait-secs> <ttl-secs>" >&2
        return 2
    fi

    _sbl_w_lockdir="$(_sbl_lockdir "$_sbl_w_dir" "$_sbl_w_branch")"
    if [ -z "$_sbl_w_lockdir" ]; then
        echo "shared-branch-lock: could not derive git common dir for '$_sbl_w_dir'" >&2
        return 2
    fi

    _sbl_w_started="$(date +%s 2>/dev/null)"
    case "$_sbl_w_started" in ''|*[!0-9]*) _sbl_w_started="" ;; esac
    while :; do
        _sbl_w_err="$(shared_branch_lock_acquire "$_sbl_w_dir" "$_sbl_w_branch" "$_sbl_w_lane" 2>&1)"
        _sbl_w_rc=$?
        if [ "$_sbl_w_rc" -eq 0 ]; then
            [ -z "$_sbl_w_err" ] || printf '%s\n' "$_sbl_w_err" >&2
            return 0
        fi
        if [ "$_sbl_w_rc" -ne 11 ]; then
            [ -z "$_sbl_w_err" ] || printf '%s\n' "$_sbl_w_err" >&2
            return "$_sbl_w_rc"
        fi

        _sbl_w_owner="$(cat "$_sbl_w_lockdir/owner.json" 2>/dev/null)"
        if [ "$_sbl_w_ttl" -gt 0 ] && _sbl_w_age="$(_sbl_owner_age "$_sbl_w_owner")" &&
           [ "$_sbl_w_age" -gt "$_sbl_w_ttl" ]; then
            echo "shared-branch-lock: RECLAIMING a stale lock for branch '$_sbl_w_branch' (held ${_sbl_w_age}s, ttl ${_sbl_w_ttl}s) -- its holder is gone or wedged:" >&2
            [ -z "$_sbl_w_owner" ] || printf '%s\n' "$_sbl_w_owner" >&2
            if _sbl_reclaim "$_sbl_w_lockdir" "$_sbl_w_owner"; then
                continue
            fi
            echo "shared-branch-lock: the stale lock for branch '$_sbl_w_branch' changed hands while it was being reclaimed -- not stealing it; still waiting." >&2
        fi

        if [ -z "$_sbl_w_started" ]; then
            break
        fi
        _sbl_w_now="$(date +%s 2>/dev/null)"
        case "$_sbl_w_now" in ''|*[!0-9]*) break ;; esac
        [ $((_sbl_w_now - _sbl_w_started)) -lt "$_sbl_w_wait" ] || break
        sleep 1
    done

    [ -z "$_sbl_w_err" ] || printf '%s\n' "$_sbl_w_err" >&2
    echo "shared-branch-lock: timed out after ${_sbl_w_wait}s waiting for the lock on branch '$_sbl_w_branch'" >&2
    return 11
}

shared_branch_lock_release_if_owner() {
    _sbl_ro_dir="${1:-}"
    _sbl_ro_branch="${2:-}"
    _sbl_ro_expect="${3:-}"
    if [ -z "$_sbl_ro_dir" ] || [ -z "$_sbl_ro_branch" ] || [ -z "$_sbl_ro_expect" ]; then
        echo "usage: shared-branch-lock.sh release-if-owner <worktree-or-repo-dir> <branch> <expected-owner-json>" >&2
        return 2
    fi
    _sbl_ro_lockdir="$(_sbl_lockdir "$_sbl_ro_dir" "$_sbl_ro_branch")"
    if [ -z "$_sbl_ro_lockdir" ]; then
        echo "shared-branch-lock: could not derive git common dir for '$_sbl_ro_dir'" >&2
        return 2
    fi
    if [ ! -d "$_sbl_ro_lockdir" ]; then
        echo "shared-branch-lock: the lock for branch '$_sbl_ro_branch' is already GONE -- this run cannot have been holding it, so its critical section was not mutually excluded." >&2
        return 3
    fi
    if _sbl_reclaim "$_sbl_ro_lockdir" "$_sbl_ro_expect"; then
        return 0
    fi
    echo "shared-branch-lock: NOT releasing the lock for branch '$_sbl_ro_branch' -- it is no longer held by the expected owner (it was reclaimed and re-acquired); the current holder keeps it." >&2
    return 3
}

shared_branch_lock_release() {
    _sbl_r_dir="${1:-}"
    _sbl_r_branch="${2:-}"
    if [ -z "$_sbl_r_dir" ] || [ -z "$_sbl_r_branch" ]; then
        echo "usage: shared-branch-lock.sh release <worktree-or-repo-dir> <branch>" >&2
        return 2
    fi

    _sbl_r_lockdir="$(_sbl_lockdir "$_sbl_r_dir" "$_sbl_r_branch")"
    if [ -z "$_sbl_r_lockdir" ]; then
        echo "shared-branch-lock: could not derive git common dir for '$_sbl_r_dir'" >&2
        return 2
    fi

    rm -rf "$_sbl_r_lockdir" 2>/dev/null
    if [ -d "$_sbl_r_lockdir" ]; then
        echo "shared-branch-lock: failed to remove lock dir '$_sbl_r_lockdir' -- it still exists (likely an open handle on Windows, or a permission problem); the lock is NOT released" >&2
        return 3
    fi
    return 0
}

shared_branch_lock_status() {
    _sbl_s_dir="${1:-}"
    _sbl_s_branch="${2:-}"
    if [ -z "$_sbl_s_dir" ] || [ -z "$_sbl_s_branch" ]; then
        echo "usage: shared-branch-lock.sh status <worktree-or-repo-dir> <branch>" >&2
        return 2
    fi

    _sbl_s_lockdir="$(_sbl_lockdir "$_sbl_s_dir" "$_sbl_s_branch")"
    if [ -z "$_sbl_s_lockdir" ]; then
        echo "shared-branch-lock: could not derive git common dir for '$_sbl_s_dir'" >&2
        return 2
    fi

    if [ -d "$_sbl_s_lockdir" ]; then
        if [ -f "$_sbl_s_lockdir/owner.json" ]; then
            cat "$_sbl_s_lockdir/owner.json"
        else
            echo "(owner.json missing -- lock dir exists but is mid-acquire or corrupt)"
        fi
        return 11
    fi

    echo "free"
    return 0
}

_sbl_main() {
    _sbl_verb="${1:-}"
    if [ -n "$_sbl_verb" ]; then
        shift
    fi
    case "$_sbl_verb" in
        acquire)
            shared_branch_lock_acquire "$@"
            ;;
        acquire-wait)
            shared_branch_lock_acquire_wait "$@"
            ;;
        release)
            shared_branch_lock_release "$@"
            ;;
        release-if-owner)
            shared_branch_lock_release_if_owner "$@"
            ;;
        status)
            shared_branch_lock_status "$@"
            ;;
        *)
            echo "usage: shared-branch-lock.sh <acquire|acquire-wait|release|release-if-owner|status> <worktree-or-repo-dir> <branch> [lane|owner-json] [wait-secs] [ttl-secs]" >&2
            return 2
            ;;
    esac
}

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
    _sbl_main "$@"
    exit $?
fi
