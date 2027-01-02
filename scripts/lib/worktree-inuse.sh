#!/usr/bin/env bash
# worktree-inuse.sh — shared predicate: is a live process holding a directory
# inside this worktree, and did a failed `git worktree remove` leave it whole?
#

# shellcheck disable=SC2034  # WORKTREE_INUSE_RESULT, WORKTREE_INUSE_DETAIL and WORKTREE_INUSE_UNSURE are output contract globals, read by sourcing scripts

WORKTREE_INUSE_RESULT=""
WORKTREE_INUSE_DETAIL=""
WORKTREE_INUSE_UNSURE=""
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
    local out lsof_pid lsof_rc=0 ticks=0 max_ticks sure=1
    _WORKTREE_INUSE_LSOF_PIDS=""
    case "$limit" in ''|*[!0-9]*) limit=5 ;; esac
    max_ticks=$((limit * 10))
    command -v "$lsof_bin" >/dev/null 2>&1 || return 1
    out=$(mktemp -t worktree-inuse-lsof.XXXXXX) || return 1
    "$lsof_bin" -Fp -p "$$" +D "$path" >"$out" 2>"$out.err" &
    lsof_pid=$!
    disown "$lsof_pid" 2>/dev/null
    while kill -0 "$lsof_pid" 2>/dev/null && [ "$ticks" -lt "$max_ticks" ]; do
        sleep 0.1
        ticks=$((ticks + 1))
    done
    if kill -0 "$lsof_pid" 2>/dev/null; then
        kill -9 "$lsof_pid" 2>/dev/null
        rm -f "$out" "$out.err"
        return 1
    fi
    wait "$lsof_pid" 2>/dev/null || lsof_rc=$?
    if [ "$lsof_rc" -gt 1 ] || [ -s "$out.err" ]; then sure=0; fi
    _WORKTREE_INUSE_LSOF_PIDS=$(sed -n 's/^p\([0-9][0-9]*\)$/\1/p' "$out" | sort -u | tr '\n' ' ')
    rm -f "$out" "$out.err"
    [ "$sure" -eq 1 ] && [ -n "$_WORKTREE_INUSE_LSOF_PIDS" ]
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

worktree_file_open() {
    local real row seen=0 proc="${WORKTREE_INUSE_PROC:-/proc}"
    [ "$(uname -s)" = Linux ] || return 1
    real=$(cd "$1" && pwd -P | sed 's/[][*?\\]/\\&/g') || return 0
    while IFS= read -r row; do
        [ "$row" != open ] || return 0
        seen=1
    done < <(find "$proc" -mindepth 3 -maxdepth 3 -path '*/fd/*' \( -lname "$real/*" -exec echo open \; -quit -o -path "$proc/$$/fd/*" -exec echo seen \; \) 2>/dev/null)
    [ "$seen" -eq 0 ]
}

worktree_in_use() {
    local path="$1"
    local probe="${path}.worktree-inuse-probe"
    WORKTREE_INUSE_RESULT=""
    WORKTREE_INUSE_DETAIL=""
    WORKTREE_INUSE_UNSURE=""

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
        local inuse_lsof_ancestry inuse_lsof_pid inuse_lsof_unsure=""
        _worktree_inuse_lsof_scan "$path" || inuse_lsof_unsure=1
        inuse_lsof_ancestry=$(_worktree_inuse_ancestry)
        for inuse_lsof_pid in $_WORKTREE_INUSE_LSOF_PIDS; do
            case "$inuse_lsof_ancestry" in *" $inuse_lsof_pid "*)
                [ "$inuse_lsof_pid" = "$$" ] || WORKTREE_INUSE_UNSURE=1
                continue ;;
            esac
            WORKTREE_INUSE_RESULT="in-use-confirmed"
            WORKTREE_INUSE_DETAIL="Process $inuse_lsof_pid holds a file or working directory inside '$path' -- confirmed via lsof, not inferred from a blocked rename. Holder command: ($(ps -o command= -p "$inuse_lsof_pid" 2>/dev/null | cut -c1-80))."
            return 0
        done
        if [ -n "$inuse_lsof_unsure" ]; then
            WORKTREE_INUSE_UNSURE=1
            [ -n "$WORKTREE_INUSE_DARWIN_WARNED" ] ||
                echo "worktree-inuse: this platform (Darwin) has no /proc and lsof gave no usable answer -- in-use detection here falls back to the rename probe alone, which does NOT detect a holder (POSIX rename ignores open handles/cwd, same as Linux)." >&2
            WORKTREE_INUSE_DARWIN_WARNED=1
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

ignorable_artifact() {
    case "$1" in
        .tokensave/*|*/.tokensave/*)           return 0 ;;
        __pycache__/*|*/__pycache__/*)         return 0 ;;
        .vitest/*|*/.vitest/*)                 return 0 ;;
        node_modules/*|*/node_modules/*)       return 3 ;;
        package-lock.json|*/package-lock.json) return 5 ;;
        *.pyc)                                 return 5 ;;
        .claude/logs|.claude/logs/*)           return 6 ;;
        .himmel-scratch/gate-e2e/*)            return 4 ;;
    esac
    return 1
}

empty_marker() {
    case "$2" in
        */*) return 1 ;;
        .done*|.new) [ -f "$1/$2" ] && [ ! -L "$1/$2" ] && [ ! -s "$1/$2" ] ;;
        *) return 1 ;;
    esac
}

seeded_settings_only() {
    local wt="$1" f="$1/.claude/settings.local.json" primary tmp rc=1
    [ -f "$f" ] && [ ! -L "$f" ] && [ ! -L "$wt/.claude" ] || return 1
    primary=$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    local _wi_lib="${BASH_SOURCE[0]%/*}"
    . "$_wi_lib/prim.sh" || return 1
    tmp=$(tmpdir 2>/dev/null) || return 1
    if bash "$_wi_lib/seed-worktree-local.sh" "${primary%/.git}" "$tmp" >/dev/null 2>&1 \
        && cmp -s "$tmp/.claude/settings.local.json" "$f"; then rc=0; fi
    rm -rf "$tmp"
    return "$rc"
}

REVIEW_PACKET_IGNORED=0
is_ignorable_ignored_stray() {
    local rc=0 scratch="${2:-0}"
    [ "$1" != review-packet.md ] || [ "$REVIEW_PACKET_IGNORED" -ne 1 ] || return 0
    ignorable_artifact "$1" || rc=$?
    case "$rc" in
        0|3|5|6) return 0 ;;
        4) [ "$scratch" -eq 1 ] ;;
        *) return 1 ;;
    esac
}

ignored_entries() {
    local wt="$1" out="$2" u e found
    while IFS= read -r u; do
        [ -n "$u" ] || continue
        if [ "$u" = ".claude/" ]; then
            found=0
            for e in "$wt"/.claude/* "$wt"/.claude/.[!.]* "$wt"/.claude/..?*; do
                [ -e "$e" ] || [ -L "$e" ] || continue
                found=1
                [ "${e##*/}" = settings.local.json ] && seeded_settings_only "$wt" && continue
                printf '.claude/%s\n' "${e##*/}"
            done
            [ "$found" -eq 1 ] || printf '%s\n' "$u"
        elif [ "$u" = ".claude/settings.local.json" ] && seeded_settings_only "$wt"; then
            continue
        elif empty_marker "$wt" "$u"; then
            continue
        else
            printf '%s\n' "$u"
        fi
    done <<EOF
$out
EOF
}

WORKTREE_KEEP_REASON=""
WORKTREE_FINISHED=""
WORKTREE_OWNERS=""
WORKTREE_OWNERS_STATE=""

_worktree_path_absent() {
    local p="$1"
    if [ -e "$p" ] || [ -L "$p" ]; then return 1; fi
    p="$(dirname "$p")"
    while [ "$p" != "/" ] && [ "$p" != "." ]; do
        if [ -d "$p" ]; then [ -x "$p" ]; return; fi
        if [ -L "$p" ]; then return 1; fi
        p="$(dirname "$p")"
    done
    return 0
}

t3_tree() {
    case "$1" in */.t3/worktrees/*) return 0 ;; esac
    [ -z "${T3CODE_HOME:-}" ] || case "$1" in "${T3CODE_HOME%/}"/worktrees/*) return 0 ;; esac
    local path real link links
    links=("${HOME:-}/.t3/worktrees"/*)
    [ -z "${T3CODE_HOME:-}" ] || links+=("${T3CODE_HOME%/}/worktrees"/*)
    real="$(cd "$1" 2>/dev/null && pwd -P)" || real="$1"
    for path in "$1" "$real"; do
        while [ "${path%/*}" != "$path" ]; do
            for link in "${links[@]}"; do
                [ -L "$link" ] && [ "$path" -ef "$link" ] && return 0
            done
            path="${path%/*}"
            [ "$path" -ef "${HOME:-}/.t3/worktrees" ] && return 0
            [ -n "${T3CODE_HOME:-}" ] && [ "$path" -ef "${T3CODE_HOME%/}/worktrees" ] && return 0
        done
    done
    return 1
}

_worktree_load_owners() {
    local home="${T3CODE_HOME:-${HOME:-}/.t3}" userdata rows
    [ -z "$WORKTREE_OWNERS_STATE" ] || return 0
    userdata="${T3_USERDATA:-$home/userdata}"
    if _worktree_path_absent "$userdata" && _worktree_path_absent "$home"; then WORKTREE_OWNERS_STATE=absent; return 0; fi
    WORKTREE_OWNERS_STATE=unreadable
    rows=$(python3 -I - "$userdata/statev2.sqlite" 2>/dev/null <<'PY'
import json, os, sqlite3, sys, urllib.parse

def texts(value):
    if isinstance(value, str):
        yield value
    for item in value.values() if isinstance(value, dict) else value if isinstance(value, list) else ():
        yield from texts(item)

con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(sys.argv[1])), uri=True, timeout=5)
rows = con.execute(
    "SELECT thread_id, payload_json, deleted_at IS NULL AND archived_at IS NULL "
    "AND CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.settledOverride') END "
    "IS NOT 'settled', CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.worktreePath') END "
    "FROM orchestration_v2_projection_threads").fetchall()
for tid, payload, is_open, folder in rows:
    if not is_open:
        if isinstance(folder, str) and folder.startswith("/") and "\n" not in folder:
            print("-\t%s" % os.path.realpath(folder))
        continue
    record = json.loads(payload)
    if not isinstance(record, dict) or "worktreePath" not in record:
        sys.exit(1)
    folder = record["worktreePath"]
    if folder not in (None, "") and not (isinstance(folder, str) and folder.startswith("/") and "\n" not in folder):
        sys.exit(1)
    for text in texts(record):
        if text.startswith("/") and "\n" not in text:
            print("%s\t%s" % (tid, os.path.realpath(text)))
PY
    ) && WORKTREE_OWNERS_STATE="read"
    WORKTREE_OWNERS=$(sed "/^-"$'\t'"/d" <<<"$rows")
    WORKTREE_FINISHED=$(sed -n "/^-"$'\t'"/p" <<<"$rows")
    return 0
}

worktree_owners_forget() {
    WORKTREE_OWNERS_STATE=""
    WORKTREE_OWNERS=""
    WORKTREE_FINISHED=""
}

worktree_thread_finished() {
    local real
    _worktree_load_owners
    real=$(cd "$1" 2>/dev/null && pwd -P) || return 1
    grep -qxF -- "-"$'\t'"$real" <<<"$WORKTREE_FINISHED"
}

_worktree_holds() {
    local wt="$1" path="$2"
    case "$path/" in "$wt"/*) return 0 ;; esac
    while [ "${path%/*}" != "$path" ]; do
        [ "$path" -ef "$wt" ] && return 0
        path="${path%/*}"
    done
    return 1
}

worktree_owner_keeps() {
    local real tid path
    WORKTREE_KEEP_REASON=""
    _worktree_load_owners
    if [ "$WORKTREE_OWNERS_STATE" = unreadable ] || { [ "$WORKTREE_OWNERS_STATE" = absent ] && t3_tree "$1"; }; then
        WORKTREE_KEEP_REASON="the T3 threads cannot be read"
        return 0
    fi
    real=$(cd "$1" 2>/dev/null && pwd -P) || real="$1"
    while IFS=$'\t' read -r tid path; do
        [ -n "$path" ] || continue
        if _worktree_holds "$real" "$path"; then WORKTREE_KEEP_REASON="owned by T3 thread $tid"; return 0; fi
    done <<< "$WORKTREE_OWNERS"
    return 1
}

worktree_keep_reason() {
    local out u
    ! worktree_owner_keeps "$1" || return 0
    if ! out=$(git -C "$1" ls-files --others --ignored --exclude-standard --directory 2>/dev/null); then
        WORKTREE_KEEP_REASON="the ignored files cannot be read"
        return 0
    fi
    [ -n "$out" ] || return 1
    while IFS= read -r u; do
        [ -n "$u" ] || continue
        is_ignorable_ignored_stray "$u" && continue
        WORKTREE_KEEP_REASON="ignored files that may be user data, first: $u"
        return 0
    done <<< "$(ignored_entries "$1" "$out")"
    return 1
}
