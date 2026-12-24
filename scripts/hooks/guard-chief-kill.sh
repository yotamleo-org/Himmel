#!/usr/bin/env bash
# guard-chief-kill.sh - PreToolUse hook (matcher "Bash"): a chief session may not run a command that can end a live claude session.
# Fails closed in a chief session; bypass CHIEF_KILL_OK=1 in the launching shell. rc 0 allow, rc 2 deny.
# shellcheck disable=SC1090,SC2016
set -uo pipefail

[ -n "${HIMMEL_CONSOLE_DOC:-}" ] || exit 0

case "${CHIEF_KILL_OK:-}" in
    ''|0|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]|[Oo][Ff][Ff]) ;;
    *) exit 0 ;;
esac

HOOK_SELF="${BASH_SOURCE[0]}"
HERE="${HOOK_SELF%/*}"
[ "$HERE" != "$HOOK_SELF" ] || HERE=.

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then
    echo "guard-chief-kill.sh: lib/hook-jq.sh missing; jq loads the user library" >&2
fi

ROUTES="Instead:
  close a worker:  bash scripts/handover/chief-kit/close-wrapped-worker.sh <doc>
  reap a window:   bash scripts/handover/chief-kit/close-wrapped-worker.sh --reap-window <pid>
  stop a worker's runaway processes:  bash scripts/handover/chief-kit/stop-worker-processes.sh <scratchpad dir> --live
A kill word that is only mentioned (a search for it, a message that quotes it) is refused too: search for [k]ill, or pass the text by file.
Bypass for one session: relaunch with CHIEF_KILL_OK=1 in the launching shell (a per-call prefix does not reach this hook)."

json_escape() {
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\t'/\\t}
    s=${s//[[:cntrl:]]/ }
    printf '%s' "$s"
}

emit_deny() {
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$(json_escape "$1")"
    printf '%s\n' "$1" >&2
    exit 2
}

sname=""
if { [ -r "${BASH_SOURCE[0]%/*}/../lib/session-name.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/session-name.sh"; } 2>/dev/null; then
    sname=$(current_session_name 2>/dev/null) || sname="" # swallow-ok: an unresolvable name is held to the chief rule
fi
case "$sname" in
    ''|*-chief|*-console) ;;
    *) exit 0 ;;
esac

command -v jq >/dev/null 2>&1 || emit_deny "guard-chief-kill: DENIED - jq is not installed, so this chief command cannot be read.
$ROUTES"

IFS= read -r -d '' input || true # swallow-ok: read -d "" returns 1 at EOF by design
[ -n "$input" ] || emit_deny "guard-chief-kill: DENIED - the hook payload is empty.
$ROUTES"
if ! result=$(printf '%s' "$input" | jq -r '(.tool_name // ""), (.tool_input.command // "")' 2>/dev/null); then # swallow-ok: a parse failure denies below
    emit_deny "guard-chief-kill: DENIED - the hook payload could not be parsed as JSON.
$ROUTES"
fi
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd=""
case "$result" in *$'\n'*) cmd="${result#*$'\n'}" ;; esac
[ "$tool" = Bash ] || exit 0
[ -n "$cmd" ] || exit 0

{ [ -r "${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh"; } 2>/dev/null || emit_deny "guard-chief-kill: DENIED - cannot load $HERE/lib/guard-unwrap.sh, so this chief command cannot be read.
$ROUTES"
{ [ -r "${BASH_SOURCE[0]%/*}/../lanes/lib/claude-sessions.sh" ] && . "${BASH_SOURCE[0]%/*}/../lanes/lib/claude-sessions.sh"; } 2>/dev/null || emit_deny "guard-chief-kill: DENIED - cannot load $HERE/../lanes/lib/claude-sessions.sh, so this chief command cannot be read.
$ROUTES"
{ [ -r "${BASH_SOURCE[0]%/*}/../lib/proc-descendants.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/proc-descendants.sh"; } 2>/dev/null || emit_deny "guard-chief-kill: DENIED - cannot load $HERE/../lib/proc-descendants.sh, so this chief command cannot be read.
$ROUTES"

if ! guard_unwrap "$HOOK_SELF" "$cmd"; then
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"guard-chief-kill: a form of this command that the shell would run was refused; the reason is on stderr"}}\n'
    exit 2
fi

KILL_RE='(^|[^A-Za-z0-9_.-])(/[^[:space:]]*/)?(kill|pkill|killall|snice|fuser|kill-[A-Za-z-]+|terminate-[A-Za-z-]+)([^A-Za-z0-9_.-]|$)'
kill_words=0
rest=$cmd
while [[ $rest =~ $KILL_RE ]]; do
    kill_words=$((kill_words + 1))
    rest=${rest#*"${BASH_REMATCH[0]}"}
done
[ "$kill_words" -gt 0 ] || exit 0

own_pid_exempt=1
REASONS=""
CLAUDES=""
CLAUDES_STATE=""
PROC_ROOT="${CLAUDE_SESSIONS_PROC:-/proc}"
OWN_TARGETS=0
KILL_CMDS=0
OTHER_CMDS=0

refuse() {
    REASONS="$REASONS- $1
"
}

count_sub() {
    local t=$1 needle=$2
    COUNT=0
    while [[ $t == *"$needle"* ]]; do
        COUNT=$((COUNT + 1))
        t=${t#*"$needle"}
    done
}

load_claudes() {
    [ -z "$CLAUDES_STATE" ] || return 0
    local rc=0
    CLAUDES=$(claude_sessions 2>/dev/null) || rc=$? # swallow-ok: the rc is read next
    if [ "$rc" != 0 ]; then
        CLAUDES_STATE=failed
        refuse "the list of live claude sessions could not be read completely (claude_sessions returned $rc), so no pid can be cleared"
    else
        CLAUDES_STATE=ok
    fi
}

check_pid() {
    local pid=$1 desc rc=0 line cpid name found=""
    load_claudes
    [ "$CLAUDES_STATE" = ok ] || return 0
    if [ ! -d "$PROC_ROOT" ]; then
        refuse "the process table $PROC_ROOT is not readable, so pid $pid cannot be cleared"
        return 0
    fi
    [ -e "$PROC_ROOT/$pid/stat" ] || return 0
    desc=$(proc_descendants_live "$pid") || rc=$?
    if [ "$rc" != 0 ]; then
        refuse "the process table could not be read completely (an unreadable stat entry under $PROC_ROOT), so what lives under pid $pid is unknown"
        return 0
    fi
    while IFS= read -r line; do
        case "$line" in ''|'#'*) continue ;; esac
        cpid=${line%%$'\t'*}
        name=${line#*$'\t'}
        name=${name%%$'\t'*}
        case "
$pid
${desc}
" in
            *$'\n'"$cpid"$'\n'*|*$'\n'"$cpid"$'\t'*)
                entry="claude pid=$cpid session=$name"
                found="$found${found:+; }$entry" ;;
        esac
    done <<EOF
$CLAUDES
EOF
    [ -z "$found" ] || refuse "pid $pid holds a live claude: $found"
}

check_target() {
    local k=$1 w
    w=${ST_W[k]}
    if [ "${ST_X[k]}" = 1 ]; then
        case "$w" in
            '$CLAUDE_PID'|'${CLAUDE_PID}') OWN_TARGETS=$((OWN_TARGETS + 1)); return 0 ;;
        esac
        refuse "the kill target '$w' is built at run time, so what it names cannot be read first"
        return 0
    fi
    case "$w" in
        %*) return 0 ;;
        ''|*[!0-9]*) refuse "the kill target '$w' is not a decimal pid (a negative number names a process group)"; return 0 ;;
    esac
    [ "${#w}" -le 9 ] || { refuse "the kill target '$w' is not a readable pid"; return 0; }
    w=$((10#$w))
    case "$w" in
        0|1) refuse "the kill target $w is the caller's own process group or init"; return 0 ;;
    esac
    if [ "$own_pid_exempt" = 1 ] && [ "$w" = "${CLAUDE_PID:-}" ]; then return 0; fi
    check_pid "$w"
}

check_kill_args() {
    local -a a=("$@")
    local n=$# i=0 k w sig=""
    if [ "$n" = 0 ]; then
        refuse "a kill with no target (its targets come from somewhere this guard does not see)"
        return 0
    fi
    w=${ST_W[a[0]]}
    case "$w" in
        -l|-L) return 0 ;;
        -s|-n)
            if [ "$n" -lt 2 ] || [ "${ST_X[a[0]]}" = 1 ] || [ "${ST_X[a[1]]}" = 1 ]; then
                refuse "the kill signal could not be read"
                return 0
            fi
            sig=${ST_W[a[1]]}
            i=2
            ;;
        --) i=1 ;;
        -[A-Za-z0-9]*)
            if [ "${ST_X[a[0]]}" = 1 ]; then
                refuse "the kill signal '$w' could not be read"
                return 0
            fi
            sig=${w#-}
            i=1
            ;;
    esac
    if [ "$sig" = 0 ]; then
        local j=$i allzero=1 v
        while [ "$j" -lt "$n" ]; do
            w=${ST_W[a[j]]}
            if [ "${ST_X[a[j]]}" = 1 ]; then allzero=0; break; fi
            case "$w" in
                --) break ;;
                -s|-n)
                    if [ $((j + 1)) -ge "$n" ] || [ "${ST_X[a[j + 1]]}" = 1 ]; then allzero=0; break; fi
                    v=${ST_W[a[j + 1]]}
                    [ "$v" = 0 ] || allzero=0
                    j=$((j + 2))
                    ;;
                -[A-Za-z0-9]*)
                    [ "${w#-}" = 0 ] || allzero=0
                    j=$((j + 1))
                    ;;
                -*) allzero=0; break ;;
                *) break ;;
            esac
        done
        if [ "$allzero" = 1 ]; then return 0; fi
    fi
    if [ "$i" -lt "$n" ] && [ "${ST_W[a[i]]}" = -- ] && [ "${ST_X[a[i]]}" = 0 ]; then i=$((i + 1)); fi
    if [ "$i" -ge "$n" ]; then
        refuse "a kill with no target (its targets come from somewhere this guard does not see)"
        return 0
    fi
    while [ "$i" -lt "$n" ]; do
        k=${a[i]}
        check_target "$k"
        i=$((i + 1))
    done
}

if [ "$GU_TOKENIZED" != 1 ] || [ "$GU_FLATTENED" != 0 ]; then
    refuse "the command holds a kill word and this guard could not read it as written (an unterminated quote, ;;, a \${...} expansion, a heredoc or more than 8 KiB)"
else
    depth=0
    ticks=0
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        idx=()
        read -r -a idx <<<"${GU_SW[s]:-}"
        core=${GU_CORE[s]:-0}
        sep=${ST_SEP[s]:-}
        counted=0
        if [ "$depth" = 0 ] && [ "${#idx[@]}" -gt "$core" ]; then
            k=${idx[core]}
            case "${ST_W[k]}" in
                kill|/bin/kill|/usr/bin/kill)
                    if [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] && [ -z "${GU_XA[s]:-}" ] && [ "$sep" != '(' ]; then
                        KILL_CMDS=$((KILL_CMDS + 1))
                        counted=1
                        check_kill_args "${idx[@]:core+1}"
                    fi
                    ;;
            esac
        fi
        if [ "$counted" = 0 ] && [ "${#idx[@]}" -gt "$core" ]; then OTHER_CMDS=$((OTHER_CMDS + 1)); fi
        case "$sep" in
            '$('|'('|'<('|'>(') depth=$((depth + 1)) ;;
            ')') [ "$depth" -le 0 ] || depth=$((depth - 1)) ;;
            '`')
                if [ "$ticks" = 0 ]; then ticks=1; depth=$((depth + 1)); else ticks=0; [ "$depth" -le 0 ] || depth=$((depth - 1)); fi
                ;;
        esac
        s=$((s + 1))
    done
    if [ "$KILL_CMDS" != "$kill_words" ]; then
        refuse "the command holds $kill_words kill word(s), $KILL_CMDS of which are the command word of a plain kill command (pkill, killall, snice, fuser, kill-* and terminate-* verbs, xargs kill, a kill inside a substitution or a subshell, a run-time command word and a kill word that is only mentioned are refused)"
    fi
    if [ "$OWN_TARGETS" -gt 0 ]; then
        assigns=0
        k=0
        while [ "$k" -lt "$ST_N" ]; do
            [ "${ST_A[k]}" != 1 ] || assigns=$((assigns + 1))
            k=$((k + 1))
        done
        if [ "$OTHER_CMDS" -gt 0 ] || [ "$assigns" -gt 0 ]; then
            refuse "the kill target \$CLAUDE_PID is read only when the command is nothing but kill commands: this one also runs $OTHER_CMDS other command(s) and $assigns assignment(s), and either can set CLAUDE_PID under a name built at run time (printf -v \"\$a\$b\", read, declare, arithmetic, eval, source), so what it holds is unknown"
        fi
        count_sub "$cmd" CLAUDE_PID
        raw_count=$COUNT
        count_sub " ${ST_W[*]}" CLAUDE_PID
        if [ "$own_pid_exempt" != 1 ] || [ "$raw_count" != "$OWN_TARGETS" ] || [ "$COUNT" != "$OWN_TARGETS" ]; then
            refuse "the kill target \$CLAUDE_PID is not read: the name CLAUDE_PID appears in the text other than as a kill target (an assignment, a loop variable, an echo), so what it holds is unknown"
        fi
    fi
fi

[ -n "$REASONS" ] || exit 0
emit_deny "guard-chief-kill: DENIED - a chief's command that can end a live claude session is refused.
$REASONS$ROUTES"
