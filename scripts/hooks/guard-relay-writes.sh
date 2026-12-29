#!/usr/bin/env bash
# guard-relay-writes.sh — PreToolUse hook (matchers "Bash" and
# "Edit|Write|MultiEdit|NotebookEdit"): Guard D.
#
# The relay design splits a chief's duties: a Sonnet RELAY carries its tokenless
# traffic, and a JUDGE only advises -- the chief alone sends token-quoting
# messages.
# headed-arm-worker.sh --relay (Task 25, #752) exports HIMMEL_CONSOLE_RELAY=1
# into the relay worker. Guard D denies the relay every write channel into
# chief state — the inbox dir, every worker handover doc, the chief rundir
# under /run/user or $TMPDIR — and denies the Bash shapes that would defeat
# Guard B (env-prefix override of the identity/marker vars this worker's own
# session-name resolution and inbox-send.sh's relay check read) and Guard C
# (inbox-send.sh --token, reserved for the chief).
#
# Platform guard: any POSIX bash 3.2+. The chief relay lane
# (headed-arm-worker.sh --relay, scripts/handover/chief-kit/) is Linux-only,
# same as inbox-send.sh's own platform guard.
#
# TRIP CONDITION: HIMMEL_CONSOLE_RELAY=1 in this process's environment AND
# one of:
#   Write|Edit|MultiEdit|NotebookEdit — the resolved file_path (notebook_path
#     for NotebookEdit) contains an unresolved ".." path segment (denied
#     outright, fail-closed, before any guarded-path match); or
#     <handover_root> fails to resolve, or the path itself fails to resolve
#     (`readlink -f`, every "./" segment and every symlink including the
#     final component included — denied fail-closed rather than silently
#     skipping the guarded-path match; on a BSD readlink, detected by a
#     one-time probe, a missing FINAL component alone is resolved through its
#     parent, fail-closed); or the PHYSICALLY resolved path is under
#     <handover_root>/inbox/, under a .../himmel-chief/... or .../himmel-console/... rundir,
#     under ${TMPDIR:-/tmp}/himmel-chief-* or himmel-console-*, or its basename matches
#     *-legN*-RESUME.md.
#   Bash — the text or its quote-removed words name HIMMEL_CONSOLE_RELAY,
#     HIMMEL_CONSOLE_LEG, SESSION_NAME_CMDLINE_FILE, CLAUDE_PID or
#     CHIEF_SESSION_NAME; or a variable name, command word, sh/bash -c string or env -S body is built
#     at run time (unset, read, printf -v, declare/export/env operands, ${!...}, eval, source, wait -p,
#     coproc, arithmetic), or env -i/-u or exec -c drops the environment; or contains "inbox-send" AND "--token"; or contains a
#     write-shaped verb (">", or the command WORD "tee", "cp", "cpio", "mv",
#     "rm", "rmdir", "rsync", "dd", "ddrescue", "truncate", "sed", "install",
#     "chmod", "chown" —
#     a word is bounded by the string edge or any char outside [[:alnum:]_])
#     AND text naming "/inbox/", "himmel-chief", "himmel-console", or both "-legN" and
#     "-RESUME.md".
#
# DEFAULT ACTION: with the marker unset this hook is a silent no-op — the
# marker check is the FIRST statement, before stdin is even read, so it costs
# nothing on every non-relay session. With the marker set, this is a SECURITY
# FENCE and fails CLOSED: an unparseable payload, missing jq, a field of the
# wrong type, an unresolved ".." path segment, or a handover_root resolution
# failure all DENY (opposite of a workflow-nudge hook's fail-open default —
# see scripts/hooks/CLAUDE.md's fail-open-vs-closed rule).
#
# RESIDUAL (spec R2, deliberately not closed here): the path checks are textual, so a
# wrapper script or a heredoc-assembled command can reach a guarded path unseen, as can a
# write utility outside the fixed verb list (`tar`, `ln`). The run-time name and command
# checks also stay open to: interpreter one-liners (python3 -c, node -e); text fed to a
# shell on stdin (a pipe, `<<<`, a heredoc) or to `trap`; substitutions in an unquoted
# heredoc body; and a run-time command word or env -S body in a command the tokenizer
# cannot read (`;;`, over 8 KiB). An unquoted `$DIR/script` is refused: quote it.
#
# RESIDUAL (guarded-prefix canonicalization, deliberately not closed):
# the DESTINATION path is fully resolved
# (readlink -f, symlinks included), but the guarded PREFIXES it is compared
# against are not independently re-resolved — <handover_root> is, but
# "$root_resolved/inbox" itself and /run are taken as literal strings after
# that (${TMPDIR:-/tmp} is compared as written AND resolved).
# If either of those two is ITSELF a symlink
# (e.g. handover_root/inbox aliased elsewhere, or /run -> /var/run on a
# host where that isn't already canonical), a write through the symlinked
# alias resolves to a physical path outside the literal guarded prefix and
# is not denied. Left open deliberately this round rather than widening the
# hook a further time on the same seam; track.
#
# RESIDUAL (false-deny, fail-safe direction): the write verb is matched as a
# command WORD (an unanchored substring would deny
# `grep -c address <inbox-path>` on "dd" and a read under a random mktemp dir
# whose name spelled a verb). A verb that is a whole word anywhere in the text
# still counts, whether or not it is in command position, so a pure READ that
# names a guarded path and carries the verb as a standalone word is denied:
# `sed -n 1,20p <inbox-path>` (sed IS the verb), or a path with a whole
# component `/rm/` or `/dd/` (e.g. a macOS $TMPDIR `/var/folders/dd/...`).
# Over-denying a read is the safe direction; ask the chief to relay the
# content instead. The opposite direction is unchanged and still open: a verb
# glued into a longer command name (`gsed`, `gdd`, a wrapper `mycp`) is not a
# word here — same fixed-vocabulary residual (R2) as an uncommon utility.
#
# Bash 3.2-compatible. Exit codes: 0 allow (no output); 2 deny (JSON
# hookSpecificOutput with permissionDecision "deny" on stdout,
# permissionDecisionReason starting "relay write-deny: ").
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-relay-writes.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

[ "${HIMMEL_CONSOLE_RELAY:-}" = "1" ] || exit 0

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
if . "$HERE/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
# shellcheck source=../lib/handover-path.sh
. "$HERE/../lib/handover-path.sh"

deny() {
    local rule="$1" frag="$2" reason
    reason=$(printf '%s' "relay write-deny: ${rule} (${frag})" | jq -Rs . 2>/dev/null) \
        || reason='"relay write-deny: denied"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "relay write-deny: ${rule} (${frag})" >&2
    exit 2
}

readlink_resolves_missing_leaf() {
    local d d_resolved got
    # prim-ok: capability probe of readlink -f itself; this fail-closed fence must not depend on sourcing prim.sh
    d="$(mktemp -d "${TMPDIR:-/tmp}/relay-probe.XXXXXX" 2>/dev/null)" || return 1
    [ -n "$d" ] || return 1
    # prim-ok: capability probe of readlink -f itself; this fail-closed fence must not depend on sourcing prim.sh
    d_resolved="$(readlink -f -- "$d" 2>/dev/null)" || d_resolved=""
    # prim-ok: capability probe of readlink -f itself; this fail-closed fence must not depend on sourcing prim.sh
    got="$(readlink -f -- "$d/probe-leaf" 2>/dev/null)" || got=""
    rmdir -- "$d" 2>/dev/null
    [ -n "$d_resolved" ] && [ "$got" = "$d_resolved/probe-leaf" ]
}

resolve_missing_leaf() {
    local p="$1" parent leaf parent_resolved name_max path_max leaf_len out out_len
    case "$p" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$p" in
        */ | *$'\n'*) return 1 ;;
    esac
    leaf="${p##*/}"
    parent="${p%/*}"
    [ -n "$parent" ] || parent="/"
    case "$leaf" in
        "" | . | ..) return 1 ;;
    esac
    { [ -d "$parent" ] && [ -x "$parent" ]; } || return 1
    { [ ! -e "$p" ] && [ ! -L "$p" ]; } || return 1
    # prim-ok: BSD fallback resolver inside this fail-closed fence; canon_path would change its deny decisions
    parent_resolved="$(readlink -f -- "$parent" 2>/dev/null)" || return 1
    { [ -n "$parent_resolved" ] && [ -d "$parent_resolved" ] && [ -x "$parent_resolved" ]; } || return 1
    name_max="$(getconf NAME_MAX "$parent_resolved" 2>/dev/null)" || return 1
    path_max="$(getconf PATH_MAX "$parent_resolved" 2>/dev/null)" || return 1
    leaf_len="$(printf '%s' "$leaf" | LC_ALL=C wc -c 2>/dev/null)" || return 1
    leaf_len="${leaf_len//[[:space:]]/}"
    case "$parent_resolved" in
        /) out="/$leaf" ;;
        *) out="$parent_resolved/$leaf" ;;
    esac
    out_len="$(printf '%s' "$out" | LC_ALL=C wc -c 2>/dev/null)" || return 1
    out_len="${out_len//[[:space:]]/}"
    case "$name_max$path_max$leaf_len$out_len" in
        *[!0-9]*) return 1 ;;
    esac
    { [ -n "$name_max" ] && [ -n "$path_max" ] && [ -n "$leaf_len" ] && [ -n "$out_len" ]; } || return 1
    [ "$leaf_len" -le "$name_max" ] || return 1
    [ "$out_len" -lt "$path_max" ] || return 1
    printf '%s\n' "$out"
}

ARITH_RE='\(\(|\$\[|(^|[^[:alnum:]_./-])let[[:space:]]|\[\[[^]]*[[:space:]]-(eq|ne|lt|le|gt|ge)[[:space:]]|[[:alpha:]_][[:alnum:]_]*\[[^]]*\]\+?=|\$\{[[:alpha:]_][[:alnum:]_]*(\[|:[^-=?+])'
SUBSCRIPT_RE='^[[:alpha:]_][[:alnum:]_]*\[[^]]*\]\+?='
NAME_VERB_RE='(^|[^[:alnum:]_./-])(unset|export|declare|typeset|readonly|local|read|mapfile|readarray|getopts|printf|env|exec|eval|source|let|coproc)([^[:alnum:]_./-]|$)|(^|[;&|(`[:space:]])\.[[:space:]]|(^|[^[:alnum:]_./-])wait[[:space:]]+(-[[:alpha:]]+[[:space:]]+)*-[[:alpha:]]*p'

check_arith_text() {
    case "$1" in
        *"\${!"*) deny "computed-name" "an indirect \${!...} expansion names a variable at run time" ;;
    esac
    [[ $1 =~ $ARITH_RE ]] && deny "computed-name" "arithmetic evaluation reads a variable's value as a name: ${BASH_REMATCH[0]}"
    return 0
}

computed_word() {
    [ "${ST_X[$1]}" = 1 ] || [ "${ST_G[$1]}" = 1 ]
}

computed_name() {
    local w=${ST_W[$1]}
    computed_word "$1" || return 1
    case "${w%%=*}" in
        *[\$\`*?[\{]*) return 0 ;;
    esac
    return 1
}

split_body() {
    case "${ST_W[$1]}" in
        *'$'* | *'`'*) deny "computed-name" "env -S expands its body when it runs: ${ST_W[$1]}" ;;
    esac
}

check_computed_names() {
    local s k p n core w b wrap pv sv wv
    local -a idx
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        idx=()
        read -r -a idx <<<"${GU_SW[s]:-}"
        n=${#idx[@]}
        core=${GU_CORE[s]:-0}
        wrap=''
        sv=0
        p=0
        while [ "$p" -lt "$core" ] && [ "$p" -lt "$n" ]; do
            k=${idx[p]}
            w=${ST_W[k]}
            case "${w##*/}" in
                env | exec | command | builtin | nohup | setsid | nice | ionice | timeout | time | stdbuf | sudo | doas | xargs)
                    wrap=${w##*/}; p=$((p + 1)); continue ;;
                '!' | '{' | if | then | else | elif | while | until | do)
                    wrap=''; p=$((p + 1)); continue ;;
            esac
            case "$wrap" in
                env)
                    if [ "$sv" = 1 ]; then sv=0; split_body "$k"; fi
                    case "$w" in
                        --s*=*) split_body "$k" ;;
                        --s* | -S | -[!-]*S) sv=1 ;;
                        -S?* | -[!-]*S?*) split_body "$k" ;;
                    esac
                    case "$w" in
                        - | --ignore-environment* | --unset*) deny "env-wipe" "env -u/-i is refused in relay sessions: env $w" ;;
                        --*) ;;
                        -*[iu]*) deny "env-wipe" "env -u/-i is refused in relay sessions: env $w" ;;
                    esac
                    computed_name "$k" && deny "computed-name" "env operand built at run time: $w"
                    ;;
                exec)
                    case "$w" in
                        --*) ;;
                        -*c*) deny "env-wipe" "exec $w runs the command with an empty environment" ;;
                    esac
                    ;;
            esac
            p=$((p + 1))
        done
        if [ "$sv" = 1 ] && [ "$core" -lt "$n" ]; then split_body "${idx[core]}"; fi
        if [ "$wrap" = env ] && [ "$core" -lt "$n" ] && computed_word "${idx[core]}"; then
            deny "computed-name" "a word env reads as NAME=VALUE or as the command is built at run time: ${ST_W[idx[core]]}"
        fi
        if [ "$core" -lt "$n" ]; then
            b=${ST_W[idx[core]]##*/}
            case "$b" in
                source | .) deny "computed-name" "a sourced file can set an identity variable unseen: $b" ;;
                let) deny "computed-name" "let evaluates arithmetic" ;;
                coproc) deny "computed-name" "coproc sets NAME_PID for a name it takes unseen" ;;
            esac
            pv=0
            wv=0
            p=$((core + 1))
            while [ "$p" -lt "$n" ]; do
                k=${idx[p]}
                w=${ST_W[k]}
                case "$b" in
                    '[[')
                        case "$w" in
                            -eq | -ne | -lt | -le | -gt | -ge) deny "computed-name" "[[ $w ]] evaluates its operands as arithmetic" ;;
                        esac
                        ;;
                    trap | bind | complete | compgen) check_arith_text "$w" ;;
                    eval)
                        computed_word "$k" && deny "computed-name" "eval of a string built at run time: $w" ;;
                    wait)
                        if [ "$wv" = 1 ]; then
                            computed_word "$k" && deny "computed-name" "wait -p name built at run time: $w"
                            wv=0
                        else
                            case "$w" in
                                -*p) wv=1 ;;
                                -*p?*) computed_word "$k" && deny "computed-name" "wait -p name built at run time: $w" ;;
                            esac
                        fi
                        ;;
                    unset | read | mapfile | readarray | getopts)
                        case "$b" in
                            unset | read | getopts) ;;
                            *) check_arith_text "$w" ;;
                        esac
                        computed_word "$k" && deny "computed-name" "$b operand built at run time: $w" ;;
                    export | declare | typeset | readonly | local)
                        case "$w" in
                            -*=*) ;;
                            -*i*) deny "computed-name" "$b $w makes later assignments evaluate arithmetic" ;;
                        esac
                        case "$b:$w" in
                            declare:-*=* | typeset:-*=* | local:-*=*) ;;
                            declare:-*n* | typeset:-*n* | local:-*n*) deny "computed-name" "$b $w makes a nameref, whose target is set unseen" ;;
                        esac
                        [[ $w =~ $SUBSCRIPT_RE ]] && deny "computed-name" "$b operand subscript evaluates arithmetic: $w"
                        computed_name "$k" && deny "computed-name" "$b operand built at run time: $w"
                        ;;
                    printf)
                        if [ "$pv" = 1 ]; then
                            computed_word "$k" && deny "computed-name" "printf -v name built at run time: $w"
                            pv=0
                        else
                            case "$w" in
                                -v) pv=1 ;;
                                -v?*) computed_word "$k" && deny "computed-name" "printf -v name built at run time: $w" ;;
                            esac
                        fi
                        ;;
                esac
                p=$((p + 1))
            done
        fi
        s=$((s + 1))
    done
}

check_arith_words() {
    local i s w
    i=0
    while [ "$i" -lt "$ST_N" ]; do
        w=${ST_W[i]}
        if [ "${ST_X[i]}" = 1 ]; then
            case "$w" in
                *"\${!"*) deny "computed-name" "an indirect \${!...} expansion names a variable at run time: $w" ;;
                *'$['*) deny "computed-name" "\$[...] evaluates arithmetic: $w" ;;
            esac
        fi
        if [ "${ST_G[i]}" = 1 ] && [[ $w =~ $SUBSCRIPT_RE ]]; then
            deny "computed-name" "an array subscript evaluates arithmetic: $w"
        fi
        i=$((i + 1))
    done
    s=0
    while [ "$((s + 1))" -lt "$ST_NSEG" ]; do
        case "${ST_SEP[s]}" in
            '(' | "\$(")
                if [ "${ST_SEP[s + 1]}" = '(' ] && [ -z "${GU_SW[s + 1]:-}" ]; then
                    deny "computed-name" "a (( )) or \$(( )) arithmetic context reads a variable's value as a name"
                fi
                ;;
        esac
        s=$((s + 1))
    done
}

# shellcheck disable=SC1003,SC2016 # literal \ and ${_S} bytes, expanded by nobody
outline_substitutions() {
    local LC_ALL=C
    local s=$1 n i=0 c d=0 dq=0 par=0 close='' buf='' bodies='' rest body line t h=0
    local -a sb sq sp sc hd
    local re_hd="^<<(-?)[[:space:]]*[\"'\\]?([A-Za-z_][A-Za-z0-9_]*)[\"']?"
    n=${#s}
    [ "$n" -le 65536 ] || return 1
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        case "$c" in
            '\') buf=$buf${s:i:2}; i=$((i + 2)); continue ;;
            "'")
                if [ "$dq" = 0 ]; then
                    if [ "$i" -gt 0 ] && [ "${s:i-1:1}" = '$' ]; then
                        t=$((i + 1))
                        while [ "$t" -lt "$n" ] && [ "${s:t:1}" != "'" ]; do
                            [ "${s:t:1}" != '\' ] || t=$((t + 1))
                            t=$((t + 1))
                        done
                        [ "$t" -lt "$n" ] || return 1
                        body=${s:i:t-i+1}
                    else
                        rest=${s:i+1}
                        case "$rest" in *"'"*) ;; *) return 1 ;; esac
                        body="'${rest%%\'*}'"
                    fi
                    buf=$buf$body; i=$((i + ${#body})); continue
                fi
                ;;
            '"') dq=$((1 - dq)) ;;
            '$' | '`')
                if [ "$c" = '`' ] && [ "$close" = '`' ]; then
                    bodies=$bodies$'\n'$buf
                    d=$((d - 1))
                    buf=${sb[d]}'${_S}'; dq=${sq[d]}; par=${sp[d]}; close=${sc[d]}
                    i=$((i + 1)); continue
                fi
                if [ "$c" = '`' ] || [ "${s:i+1:1}" = '(' ]; then
                    sb[d]=$buf; sq[d]=$dq; sp[d]=$par; sc[d]=$close
                    d=$((d + 1)); buf=''; dq=0; par=0
                    if [ "$c" = '`' ]; then close='`'; i=$((i + 1)); else close=')'; i=$((i + 2)); fi
                    continue
                fi
                ;;
            '(') [ "$dq" = 1 ] || par=$((par + 1)) ;;
            ')')
                if [ "$dq" = 0 ]; then
                    if [ "$par" -gt 0 ]; then
                        par=$((par - 1))
                    elif [ "$close" = ')' ]; then
                        bodies=$bodies$'\n'$buf
                        d=$((d - 1))
                        buf=${sb[d]}'${_S}'; dq=${sq[d]}; par=${sp[d]}; close=${sc[d]}
                        i=$((i + 1)); continue
                    fi
                fi
                ;;
            '#')
                if [ "$dq" = 0 ]; then
                    case "${buf:${#buf}>0?${#buf}-1:0}" in
                        '' | ' ' | $'\t' | $'\n' | ';' | '&' | '|' | '(')
                            rest=${s:i}; body=${rest%%$'\n'*}; i=$((i + ${#body})); continue ;;
                    esac
                fi
                ;;
            '<')
                if [ "$dq" = 0 ] && [ "${s:i:3}" = '<<<' ]; then
                    buf=$buf'<<<'; i=$((i + 3)); continue
                fi
                if [ "$dq" = 0 ] && [[ ${s:i:80} =~ $re_hd ]]; then
                    hd[h]=${BASH_REMATCH[1]}${BASH_REMATCH[2]}; h=$((h + 1))
                    buf=$buf${BASH_REMATCH[0]}; i=$((i + ${#BASH_REMATCH[0]})); continue
                fi
                ;;
            $'\n')
                if [ "$dq" = 0 ] && [ "$h" -gt 0 ]; then
                    buf=$buf$c; i=$((i + 1)); t=0
                    while [ "$t" -lt "$h" ] && [ "$i" -lt "$n" ]; do
                        rest=${s:i}
                        line=${rest%%$'\n'*}
                        i=$((i + ${#line} + 1))
                        case "${hd[t]}" in -*) line=${line#"${line%%[!$'\t']*}"} ;; esac
                        if [ "$line" = "${hd[t]#-}" ]; then buf=$buf$line$'\n'; t=$((t + 1)); fi
                    done
                    h=0; continue
                fi
                ;;
        esac
        buf=$buf$c
        i=$((i + 1))
    done
    [ "$d" = 0 ] && [ "$dq" = 0 ] || return 1
    OUTLINE=$buf$bodies
}

quoted_path() {
    local w=$1 re='/[A-Za-z0-9_.-]*[A-Za-z0-9_-]$' re_var='^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?(/.*)$' v rest
    [[ $w =~ $re ]] || return 1
    case "$OUTLINE" in *"\"$w\""*) return 0 ;; esac
    [[ $w =~ $re_var ]] || return 1
    v=${BASH_REMATCH[1]} rest=${BASH_REMATCH[2]}
    case "$OUTLINE" in
        *"\"\$$v\"$rest"* | *"\"\${$v}\"$rest"*) return 0 ;;
    esac
    return 1
}

check_runtime_words() {
    local s=0 arr=0 p q n core k w b l nval found
    local re_append='^[A-Za-z_][A-Za-z0-9_]*\+=' re_arr='^[A-Za-z_][A-Za-z0-9_]*\+?=$'
    local -a idx
    while [ "$s" -lt "$ST_NSEG" ]; do
        idx=()
        read -r -a idx <<<"${GU_SW[s]:-}"
        n=${#idx[@]}
        core=${GU_CORE[s]:-0}
        if [ "$arr" = 0 ]; then
            while [ "$core" -lt "$n" ] && [[ ${ST_W[idx[core]]} =~ $re_append ]]; do
                core=$((core + 1))
            done
            if [ "$core" -lt "$n" ]; then
                k=${idx[core]}
                w=${ST_W[k]}
                case "$w" in
                    '[' | '[[') ;;
                    *)
                        if computed_word "$k" && ! quoted_path "$w"; then
                            deny "computed-name" "the command word is built at run time: $w"
                        fi
                        ;;
                esac
                if [ "${w##*/}" = eval ]; then
                    l=''
                    q=$((core + 1))
                    while [ "$q" -lt "$n" ]; do l="$l${l:+ }${ST_W[idx[q]]}"; q=$((q + 1)); done
                    [ -z "$l" ] || RB[${#RB[@]}]=$l
                fi
                case "$w" in echo | printf | : | true | false | test | '[') n=0 ;; esac
            fi
            p=0
            while [ "$p" -lt "$n" ]; do
                b=${ST_W[idx[p]]##*/}
                p=$((p + 1))
                case "$GU_SHELLS" in *" $b "*) ;; *) continue ;; esac
                found=0
                q=$p
                while [ "$q" -lt "$n" ]; do
                    w=${ST_W[idx[q]]}
                    case "$w" in
                        --) q=$((q + 1)); break ;;
                        --rcfile | --init-file) q=$((q + 2)) ;;
                        --*) q=$((q + 1)) ;;
                        [-+]?*)
                            l=${w:1}
                            case "$l" in *c*) found=1 ;; esac
                            nval=${l//[!oO]/}
                            q=$((q + 1 + ${#nval}))
                            ;;
                        *) break ;;
                    esac
                done
                if [ "$found" = 1 ] && [ "$q" -lt "$n" ]; then
                    computed_word "${idx[q]}" \
                        && deny "computed-name" "$b -c runs a string built at run time: ${ST_W[idx[q]]}"
                    RB[${#RB[@]}]=${ST_W[idx[q]]}
                fi
            done
        fi
        case "${ST_SEP[s]}" in
            '(') [ "$n" = 0 ] || ! [[ ${ST_W[idx[n - 1]]} =~ $re_arr ]] || arr=1 ;;
            ')') arr=0 ;;
        esac
        s=$((s + 1))
    done
}

# shellcheck disable=SC2034 # the GU_* arrays are read by _gu_core
check_outline() {
    local text=$1 strict=$2 depth=$3 k s
    local -a bodies
    [ "$depth" -le "$GU_MAX_DEPTH" ] || deny "computed-name" "shell bodies nested too deep"
    if ! outline_substitutions "$text"; then
        [ "$strict" = 0 ] || deny "computed-name" "cannot match the quotes and substitutions of this command"
        return 0
    fi
    if ! st_tokenize "$OUTLINE"; then
        _gu_flatten_params "$OUTLINE"
        if ! st_tokenize "$GU_FLAT"; then
            [ "$strict" = 0 ] || deny "computed-name" "cannot read this command with its substitutions set aside"
            return 0
        fi
    fi
    GU_SW=() GU_CORE=() GU_LOOKUP=() GU_XA=() GU_V=() GU_VS=()
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        s=${ST_S[k]}
        [ -n "${ST_RO[k]}" ] || GU_SW[s]="${GU_SW[s]:-} $k"
        k=$((k + 1))
    done
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        : "${GU_SW[s]:=}"
        _gu_core "$s"
        s=$((s + 1))
    done
    RB=()
    check_computed_names
    check_runtime_words
    bodies=("${RB[@]+"${RB[@]}"}")
    for text in "${bodies[@]+"${bodies[@]}"}"; do
        check_outline "$text" 0 $((depth + 1))
    done
}

command -v jq >/dev/null 2>&1 || deny "unparseable-payload" "jq not on PATH"

input=$(cat 2>/dev/null || true)
[ -n "$input" ] || deny "unparseable-payload" "empty stdin"

if ! tool=$(printf '%s' "$input" | jq -r '.tool_name | select(type == "string") // empty' 2>/dev/null); then
    deny "unparseable-payload" "cannot parse JSON stdin"
fi

tool_input_type=$(printf '%s' "$input" | jq -r '.tool_input | type' 2>/dev/null) \
    || deny "unparseable-payload" "cannot read tool_input"

case "$tool" in
    Write | Edit | MultiEdit | NotebookEdit)
        [ "$tool_input_type" = "object" ] || deny "unparseable-payload" "tool_input not an object"

        if [ "$tool" = "NotebookEdit" ]; then
            path_type=$(printf '%s' "$input" | jq -r '(.tool_input.notebook_path // .tool_input.file_path) | type' 2>/dev/null) \
                || deny "unparseable-payload" "cannot read notebook_path type"
            case "$path_type" in
                string | null) ;;
                *) deny "unparseable-payload" "notebook_path/file_path not a string" ;;
            esac
            path=$(printf '%s' "$input" | jq -r '.tool_input.notebook_path // .tool_input.file_path // empty' 2>/dev/null) \
                || deny "unparseable-payload" "cannot read notebook_path"
        else
            path_type=$(printf '%s' "$input" | jq -r '.tool_input.file_path | type' 2>/dev/null) \
                || deny "unparseable-payload" "cannot read file_path type"
            case "$path_type" in
                string | null) ;;
                *) deny "unparseable-payload" "file_path not a string" ;;
            esac
            path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null) \
                || deny "unparseable-payload" "cannot read file_path"
        fi
        [ -n "$path" ] || deny "unparseable-payload" "no file_path resolved for $tool"

        case "$path" in
            */../* | ../* | */.. | ..) deny "unresolved-path" "$path" ;;
        esac

        root="$(handover_root 2>/dev/null)" || deny "handover-root-unresolved" "handover_root failed"
        [ -n "$root" ] || deny "handover-root-unresolved" "handover_root returned empty"
        # prim-ok: this fail-closed fence denies on an unresolvable path, and canon_path would change that decision
        root_resolved="$(readlink -f -- "$root" 2>/dev/null)" || deny "handover-root-unresolved" "handover_root does not resolve: $root"
        [ -n "$root_resolved" ] || deny "handover-root-unresolved" "handover_root does not resolve: $root"

        path_resolved=""
        # prim-ok: this fail-closed fence denies on an unresolvable path, and canon_path would change that decision
        if path_resolved="$(readlink -f -- "$path" 2>/dev/null)" && [ -n "$path_resolved" ]; then
            :
        elif readlink_resolves_missing_leaf; then
            deny "unresolved-path" "$path"
        else
            path_resolved="$(resolve_missing_leaf "$path")" || deny "unresolved-path" "$path"
            [ -n "$path_resolved" ] || deny "unresolved-path" "$path"
        fi
        path_base=$(basename -- "$path_resolved")

        case "$path_resolved" in
            "$root_resolved"/inbox/*) deny "inbox-write" "$path" ;;
        esac

        case "$path_resolved" in
            /run/user/*/himmel-console/* | /run/user/*/himmel-chief/*) deny "chief-rundir-write" "$path" ;;
        esac

        # prim-ok: the same readlink -f as the destination above.
        tmp_resolved="$(readlink -f -- "${TMPDIR:-/tmp}" 2>/dev/null)" || tmp_resolved="" # gnu-ok: the same readlink -f as the destination above; swallow-ok: an unresolvable base leaves the as-written base, which still denies
        for tmp_base in "${TMPDIR:-/tmp}" "$tmp_resolved"; do
            [ -n "$tmp_base" ] || continue
            tmp_base="${tmp_base%/}"
            case "$path_resolved" in
                "$tmp_base/himmel-console-"* | "$tmp_base/himmel-chief-"*) deny "chief-rundir-write" "$path" ;;
            esac
        done

        case "$path_base" in
            *-legN*-RESUME.md) deny "worker-doc-write" "$path" ;;
        esac

        exit 0
        ;;
    Bash)
        [ "$tool_input_type" = "object" ] || deny "unparseable-payload" "tool_input not an object"
        cmd_type=$(printf '%s' "$input" | jq -r '.tool_input.command | type' 2>/dev/null) \
            || deny "unparseable-payload" "cannot read command type"
        case "$cmd_type" in
            string | null) ;;
            *) deny "unparseable-payload" "command not a string" ;;
        esac
        cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null) \
            || deny "unparseable-payload" "cannot read command"
        [ -n "$cmd" ] || exit 0

        # shellcheck source=lib/guard-unwrap.sh
        { [ -r "$HERE/lib/guard-unwrap.sh" ] && . "$HERE/lib/guard-unwrap.sh"; } 2>/dev/null \
            || deny "unparseable-payload" "cannot load lib/guard-unwrap.sh"
        guard_unwrap "${BASH_SOURCE[0]}" "$cmd" \
            || deny "unwrapped-form" "a form of this command the shell would run (quotes removed, wrappers stripped, eval or bash -c bodies read) was refused"

        words="$cmd"
        if [ "$GU_TOKENIZED" = 1 ] && [ "$GU_FLATTENED" = 0 ]; then
            words="$cmd ${ST_W[*]-}"
            check_computed_names
            check_arith_words
            if [ "$ST_HEREDOC" = 1 ] && [ "$ST_SUBST" = 1 ]; then
                check_arith_text "$cmd"
            fi
        else
            check_arith_text "$cmd"
            if [[ $cmd =~ $NAME_VERB_RE ]]; then
                deny "computed-name" "this guard cannot tokenize a command that runs a name-taking builtin: ${BASH_REMATCH[0]}"
            fi
        fi
        if [ "${GUARD_UNWRAP_DEPTH:-0}" = 0 ]; then
            strict=0
            if [ "$GU_TOKENIZED" = 1 ] && [ "$GU_FLATTENED" = 0 ]; then strict=1; fi
            check_outline "$cmd" "$strict" 0
        fi

        for needle in HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_LEG SESSION_NAME_CMDLINE_FILE CLAUDE_PID CHIEF_SESSION_NAME; do
            case "$words" in
                *"$needle"*) deny "env-override" "$needle" ;;
            esac
        done

        case "$words" in
            *inbox-send*)
                case "$words" in
                    *--token*) deny "inbox-send-token" "$cmd" ;;
                esac
                ;;
        esac

        write_verb_re='(^|[^[:alnum:]_])(tee|cp|cpio|mv|rm|rmdir|rsync|dd|ddrescue|truncate|sed|install|chmod|chown)([^[:alnum:]_]|$)'
        write_shaped=0
        case "$cmd" in
            *'>'*) write_shaped=1 ;;
        esac
        if [ "$write_shaped" = "0" ] && [[ "$cmd" =~ $write_verb_re ]]; then
            write_shaped=1
        fi

        if [ "$write_shaped" = "1" ]; then
            case "$cmd" in
                *"/inbox"* | *himmel-console* | *himmel-chief*) deny "redirect-into-chief-state" "$cmd" ;;
            esac
            case "$cmd" in
                *-legN*)
                    case "$cmd" in
                        *-RESUME.md*) deny "redirect-into-chief-state" "$cmd" ;;
                    esac
                    ;;
            esac
        fi

        exit 0
        ;;
    *)
        exit 0
        ;;
esac
