#!/usr/bin/env bash
# scripts/lib/proc-descendants.sh - sourced library: the live descendants of a pid.
# Platform guard: Linux bash 3.2+ (reads procfs, same guard as claude-sessions.sh).
#
#   proc_descendants_live <pid>
#       prints "<pid><TAB><comm>" per live descendant (state not Z or X), breadth first,
#       from one pass over <root>/[0-9]*/stat, walking ppid links. The comm is the text
#       between the first "(" and the last ")" of the stat line, so a comm holding spaces
#       or ")" cannot shift the fields. rc 0 on a complete scan; rc 2 when a listed stat
#       entry exists but cannot be read or parsed (it could be a descendant), or when the
#       listing does not hold <pid> itself (an unlistable root reads as empty, never as
#       "no descendants"), with nothing printed. An entry that is gone by the time it is read exited, and is skipped.
#       <root> is ${CLAUDE_SESSIONS_PROC:-/proc}, the seam claude_sessions reads.

proc_descendants_live() {
    local root="${CLAUDE_SESSIONS_PROC:-/proc}" target="${1-}" f pid line rest comm after state ppid table="" listed=0
    case "$target" in ''|*[!0-9]*) return 2 ;; esac
    for f in "$root"/[0-9]*/stat; do
        [ -e "$f" ] || continue
        pid="${f%/stat}"; pid="${pid##*/}"
        case "$pid" in *[!0-9]*) continue ;; esac
        if ! IFS= read -r line 2>/dev/null < "$f"; then # swallow-ok: a failed read is classified just below (entry gone: skipped, still there: rc 2)
            [ -e "$f" ] || continue
            return 2
        fi
        case "$line" in *"("*")"*) ;; *) return 2 ;; esac
        rest="${line#*\(}"
        comm="${rest%\)*}"
        after="${rest##*\) }"
        state="${after%% *}"
        after="${after#* }"
        ppid="${after%% *}"
        case "$ppid" in ''|*[!0-9]*) return 2 ;; esac
        [ -n "$state" ] || return 2
        comm="${comm//$'\t'/ }"
        [ "$pid" = "$target" ] && listed=1
        table="$table$pid"$'\t'"$ppid"$'\t'"$state"$'\t'"$comm"$'\n'
    done
    [ "$listed" -eq 1 ] || return 2
    printf '%s' "$table" | awk -F'\t' -v root="$target" '
        { pid[NR] = $1; st[NR] = $3; cm[NR] = $4; kids[$2] = kids[$2] " " NR }
        END {
            seen[root] = 1; head = 1; tail = 1; q[1] = root
            while (head <= tail) {
                p = q[head++]
                n = split(kids[p], a, " ")
                for (i = 1; i <= n; i++) {
                    idx = a[i]
                    if (seen[pid[idx]]) continue
                    seen[pid[idx]] = 1
                    q[++tail] = pid[idx]
                    if (st[idx] != "Z" && st[idx] != "X") print pid[idx] "\t" cm[idx]
                }
            }
        }'
}
