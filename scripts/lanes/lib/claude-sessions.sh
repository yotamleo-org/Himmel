#!/usr/bin/env bash
# scripts/lanes/lib/claude-sessions.sh - read every live claude
# session's real argv boundaries instead of the flattened `pgrep -af` line
# tick.sh and ceiling-conformance.sh used to scan. Free-text argv (a
# -p/--append-system-prompt value containing the literal substring "-n X" or
# "--autocompact 200000") could overwrite the real name/model/ceiling because
# the old scan walked whitespace-split tokens over the WHOLE joined line,
# last-match-wins. /proc/<pid>/cmdline is the real NUL-separated argv - a
# free-text value is exactly one element there, so it can never look like a
# "-n"/"--model"/"--autocompact" flag token no matter what it contains.
# Sourced, not run (house shape: see burn-weights.sh).
#
# Where /proc is absent (macOS, git-bash) there is no real-argv source to
# read, so this falls back to `pgrep -x claude` (bare pids, comm-exact -- the
# same flag the primary path above uses) plus `ps -o pid=,args= -p <pids>`
# for each matched pid's full argv, and prints a leading "# lossy" comment
# line so callers can flag the degraded read. #1335: the previous
# fallback (`pgrep -af`) relied on GNU pgrep's `-a`, which prints the full
# argument list -- BSD pgrep (macOS) defines `-a` as "include ancestors"
# instead and never prints args at all, so the old awk filter matched
# nothing and a live fleet silently read as empty. CLAUDE_SESSIONS_PROC
# overrides the procfs root (default: /proc), same seam shape as
# HEADED_ARM_PROC in headed-arm.sh; CLAUDE_SESSIONS_PGREP overrides the
# pgrep binary, for hermetic PATH-stub tests.
#
# claude_sessions - prints one TAB-separated "pid<TAB>name<TAB>model<TAB>
# autocompact" line per live claude session (a field is empty when argv lacks the
# flag; the --registry argument names a T3 chief), pids from `pgrep -x claude` (comm-
# exact, no -a/-f: argv is read separately per pid, so it is never flattened
# in the first place). Returns 0 on a successful, complete scan (0 or more
# sessions); returns 3 if the scan completed but one or more matched pids had
# an unreadable (not missing) /proc/<pid>/cmdline -- a hidepid
# mount or a permission boundary must not read the same as "the process
# already exited," which is the ONLY case that stays silent (no row, rc 0).
# A degraded scan still prints every readable row, plus one `# unreadable
# <pid>` comment line per pid it could not read, so callers keep the rows
# they can trust while knowing the table is incomplete. Returns pgrep's own
# rc verbatim when pgrep's scan itself failed (rc>1) so a caller can tell
# "found nothing" from "the census broke" from "the census is incomplete"
# (mirrors ceiling-conformance.sh's existing pgrep-rc contract). CAVEAT:
# pgrep's own documented fatal-error rc is also 3 (e.g. OOM), forwarded
# verbatim with NO output printed first -- a caller distinguishes that from a
# genuine degraded scan (which always prints at least one row/comment before
# returning 3) by checking whether the captured output is empty, not by rc
# alone (see ceiling-conformance.sh).
#
# Platform guard: Linux-only when /proc exists;
# the lossy fallback (pgrep -x + ps -o pid=,args=) is the cross-platform
# path, verified on both BSD (macOS) and GNU. Bash 3.2-compatible: no
# mapfile, no associative arrays.

_claude_sessions_dir="$(dirname "${BASH_SOURCE[0]}")"
if [ -r "$_claude_sessions_dir/../../lib/session-name.sh" ]; then
    # shellcheck source=../../lib/session-name.sh
    . "$_claude_sessions_dir/../../lib/session-name.sh"
fi

_claude_sessions_from_cmdline() {
    local proc="$1" pid="$2" cmdline
    cmdline="$proc/$pid/cmdline"
    [ -d "$proc/$pid" ] || return 0
    if [ ! -r "$cmdline" ]; then
        printf '# unreadable %s\n' "$pid"
        return 3
    fi
    local name="" model="" autocompact="" expect="" tok got_tok=0 tok_count=0
    local errfile="" read_err=0 mktemp_failed=0
    errfile="$(mktemp "${TMPDIR:-/tmp}/claude-sessions-cmdline-err.XXXXXX" 2>/dev/null)" || errfile=""
    [ -z "$errfile" ] && mktemp_failed=1
    while IFS= read -r -d '' tok; do
        got_tok=1
        tok_count=$((tok_count + 1))
        if [ -n "${CLAUDE_SESSIONS_READ_FAULT_AFTER:-}" ] && [ "$tok_count" -eq "$CLAUDE_SESSIONS_READ_FAULT_AFTER" ] \
            && { [ -z "${CLAUDE_SESSIONS_READ_FAULT_PID:-}" ] || [ "$pid" = "$CLAUDE_SESSIONS_READ_FAULT_PID" ]; }; then
            echo 'read fault (test seam)' >&2
            break
        fi
        if [ -n "$expect" ]; then
            case "$expect" in
                name) name="$tok" ;;
                model) model="$tok" ;;
                autocompact) autocompact="$tok" ;;
            esac
            expect=""
            continue
        fi
        case "$tok" in
            --) break ;;
            -n) expect=name ;;
            --model) expect=model ;;
            --autocompact) expect=autocompact ;;
            --append-system-prompt|--append-system-prompt-file) expect=skip ;;
            --system-prompt|--system-prompt-file) expect=skip ;;
        esac
    done 2>"${errfile:-/dev/null}" < "$cmdline"
    if [ -n "$errfile" ]; then
        [ -s "$errfile" ] && read_err=1
        rm -f "$errfile"
    fi
    if [ "$got_tok" -eq 0 ]; then
        if [ -d "$proc/$pid" ] && { [ "$read_err" -eq 1 ] || [ "$mktemp_failed" -eq 1 ]; }; then
            printf '# unreadable %s\n' "$pid"
            return 3
        fi
        return 0
    fi
    if [ "$read_err" -eq 1 ] || [ "$mktemp_failed" -eq 1 ]; then
        if [ -d "$proc/$pid" ]; then
            printf '# unreadable %s\n' "$pid"
            return 3
        fi
        return 0
    fi
    if [ -z "$name" ] && [ "${3:-}" = --registry ] && declare -F _session_name_registry >/dev/null; then
        name="$(_session_name_registry "$pid" "$proc/$pid/stat")" || name=""
    fi
    printf '%s\t%s\t%s\t%s\n' "$pid" "$(_tsv_field "$name")" "$(_tsv_field "$model")" "$(_tsv_field "$autocompact")"
}

_tsv_field() {
    local v="$1"
    v="${v//$'\t'/ }"
    printf '%s' "${v//$'\n'/ }"
}

_claude_sessions_lossy() {
    local pgrep_bin="$1" pids pg_rc pidlist rows ps_rc
    pids="$("$pgrep_bin" -x claude 2>/dev/null)"
    pg_rc=$?
    [ "$pg_rc" -gt 1 ] && return "$pg_rc"
    echo '# lossy'
    [ -n "$pids" ] || return 0
    pidlist="$(printf '%s\n' "$pids" | tr '\n' ',' | sed 's/,$//')"
    rows="$(ps -ww -o pid=,args= -p "$pidlist" 2>/dev/null)"
    ps_rc=$?
    [ "$ps_rc" -gt 1 ] && return "$ps_rc"
    printf '%s\n' "$rows" | awk '
NF >= 1 {
    pid = $1; name = ""; model = ""; ceiling = ""
    for (i = 2; i <= NF; i++) {
        if ($i == "-n" && (i + 1) <= NF) name = $(i + 1)
        if ($i == "--model" && (i + 1) <= NF) model = $(i + 1)
        if ($i == "--autocompact" && (i + 1) <= NF) ceiling = $(i + 1)
    }
    print pid "\t" name "\t" model "\t" ceiling
}'
    return 0
}

claude_sessions() {
    local registry="${1:-}"
    local proc="${CLAUDE_SESSIONS_PROC:-/proc}"
    local pgrep_bin="${CLAUDE_SESSIONS_PGREP:-pgrep}"

    if [ ! -d "$proc" ]; then
        _claude_sessions_lossy "$pgrep_bin"
        return $?
    fi

    local pids pg_rc pid degraded=0 child_rc
    pids="$("$pgrep_bin" -x claude 2>/dev/null)"
    pg_rc=$?
    [ "$pg_rc" -gt 1 ] && return "$pg_rc"
    for pid in $pids; do
        [ -n "$pid" ] || continue
        _claude_sessions_from_cmdline "$proc" "$pid" "$registry"
        child_rc=$?
        [ "$child_rc" -eq 3 ] && degraded=1
    done
    [ "$degraded" -eq 1 ] && return 3
    return 0
}
