#!/usr/bin/env bash
# shared-branch-lock.sh -- serialize commits onto one caller-named shared
# branch across parallel offload-lane dispatchers.
#

set -uo pipefail

# shellcheck source=scripts/lib/prim.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || { echo "shared-branch-lock: cannot load prim.sh" >&2; [ "${BASH_SOURCE[0]}" != "$0" ] || exit 2; return 2; }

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
    if _sbl_a_mkerr="$(mkdir "$_sbl_a_lockdir" 2>&1 && claim_file "$_sbl_a_lockdir/owner.json" 2>&1)"; then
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
            >| "$_sbl_a_lockdir/owner.json" 2>/dev/null; then
            echo "shared-branch-lock: owner.json write failed (lock held anyway)" >&2
        fi
        return 0
    elif [ "$?" -eq 2 ]; then
        rmdir "$_sbl_a_lockdir" 2>/dev/null
    fi

    if [ -d "$_sbl_a_lockdir" ]; then
        echo "shared-branch-lock: already held for branch '$_sbl_a_branch':" >&2
        if [ -s "$_sbl_a_lockdir/owner.json" ]; then
            cat "$_sbl_a_lockdir/owner.json" >&2
        else
            echo "(owner.json missing or empty -- lock dir exists but is mid-acquire or corrupt)" >&2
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
        if [ -s "$_sbl_s_lockdir/owner.json" ]; then
            cat "$_sbl_s_lockdir/owner.json"
        else
            echo "(owner.json missing or empty -- lock dir exists but is mid-acquire or corrupt)"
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
