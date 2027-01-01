#!/usr/bin/env bash
# worker-doc-lock.sh - Sourced, never run.
# Platform guard: bash 3.2+; without flock nothing is locked.
# shellcheck source=../../lib/flock.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../lib/flock.sh" || return 1
doc_lock() {
    local _dl_doc _dl_dir _dl_key
    command -v himmel_flock >/dev/null 2>&1 || return 3
    command -v realpath >/dev/null 2>&1 && command -v sha256sum >/dev/null 2>&1 || return 3
    [ -e "$1" ] || { printf '%s: cannot lock %s: no such file\n' "$2" "$1" >&2; return 1; }
    # prim-ok: canon_path resolves directories only; the lock key must follow the doc file's own symlink so every writer shares one lock
    _dl_doc="$(realpath -- "$1")" || return 1
    _dl_dir="${TMPDIR:-/tmp}/himmel-inbox-doc-$UID"
    # shellcheck disable=SC2174 # Only the final, per-user directory is ours.
    if ! mkdir -m 700 -p "$_dl_dir" || [ -L "$_dl_dir" ] || [ ! -O "$_dl_dir" ]; then
        printf '%s: cannot secure doc lock directory\n' "$2" >&2
        return 1
    fi
    chmod 700 "$_dl_dir" || { printf '%s: cannot secure doc lock directory\n' "$2" >&2; return 1; }
    _dl_key="$(printf '%s' "$_dl_doc" | sha256sum)" || return 1
    _dl_key="${_dl_key%% *}"
    # prim-ok: doc_lock/doc_unlock split acquire from release across the caller's code; with_lock wraps one synchronous command and closes fd 9
    if ! { exec 9>"$_dl_dir/$_dl_key.lock"; } || ! himmel_flock -x 9; then
        exec 9>&-
        printf '%s: cannot lock %s\n' "$2" "$1" >&2
        return 1
    fi
    return 0
}

doc_unlock() {
    exec 9>&-
}

worker_doc_add_session_id() {
    local _ls_doc="$1" _ls_sid="$2" _ls_sum _ls_tmp="" _ls_rc=1 _ls_lock=0
    # pipefail-ok: a 36-byte printf is fully written before grep can exit, so no SIGPIPE
    printf '%s' "$_ls_sid" | grep -qE '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || return 1
    doc_lock "$_ls_doc" worker-doc-lock || _ls_lock=$?
    [ "$_ls_lock" -eq 1 ] && return 1
    _ls_sum="$(cksum < "$_ls_doc" 2>/dev/null)"  # read-sink-ok: the handover doc the caller holds the lock on
    if _ls_tmp="$(mktemp "$_ls_doc.sid.XXXXXX")" \
        && cp -p "$_ls_doc" "$_ls_tmp" \
        && awk -v sid="$_ls_sid" '
            NR == 1 { print; fm = 1; next }
            fm && /^session_ids:/ { sub(/[[:space:]]*$/, ""); sub(/^session_ids:[[:space:],]*/, ""); print "session_ids: " ($0 == "" ? sid : $0 "," sid); done = 1; next }
            fm && /^---$/ { if (!done) print "session_ids: " sid; fm = 0 }
            { print }' "$_ls_doc" > "$_ls_tmp" \
        && grep -q "^session_ids:.*$_ls_sid" "$_ls_tmp" &&
        # read-sink-ok: the handover doc the caller holds the lock on
        [ "$(cksum < "$_ls_doc" 2>/dev/null)" = "$_ls_sum" ] \
        && mv -f "$_ls_tmp" "$_ls_doc"; then  # prim-ok: the temp is cp -p'd from the doc to keep its mode and the cksum re-check gates the rename; atomic_write would publish 0600
        _ls_rc=0
    fi
    [ -n "$_ls_tmp" ] && rm -f "$_ls_tmp" 2>/dev/null
    [ "$_ls_lock" -eq 0 ] && doc_unlock
    return "$_ls_rc"
}
