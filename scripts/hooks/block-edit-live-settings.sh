#!/usr/bin/env bash
# PreToolUse hook: refuses a write to a live settings file, T3's settings, the launch profile record and other fenced folders.
# Hook JSON on stdin; exit 0 allow, 2 block. Operator bypass: EDIT_LIVE_SETTINGS_OK=1. Page: docs/internals/enforcement.md.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/py-armor.sh" ] && . "$SCRIPT_DIR/../lib/py-armor.sh"; } 2>/dev/null; then
    echo "block-edit-live-settings: cannot source py-armor.sh — refusing to evaluate" >&2
    exit 2
fi

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
st_tokenize() {
    local LC_ALL=C
    local s="$1" n i c c2 c3 ctx='' top w='' win=0 wq=0 wx=0 wg=0 wqpos=-1
    local rop='' fd op rest body j bad=0 hd_n=0 hd_i=0 param=0
    local -a hd_d hd_q hd_t
    ST_OK=0 ST_N=0 ST_NSEG=0 ST_SUBST=0 ST_HEREDOC=0 ST_ANSIC=0 ST_COMMENT=0 ST_ZSH=0
    ST_W=() ST_Q=() ST_X=() ST_G=() ST_A=() ST_S=() ST_RO=() ST_SEP=()
    n=${#s}
    [ "$n" -le 8192 ] || return 1
    i=0
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        top=''
        [ -z "$ctx" ] || top=${ctx:${#ctx}-1:1}
        case "$c" in
            '$')
                param=${#w}
                j=$((i + 1))
                while [ "${s:j:2}" = $'\\\n' ]; do j=$((j + 2)); done
                case "${s:j:1}" in
                    '='|'~') ST_ZSH=1 ;;
                    '{')
                        j=$((j + 1))
                        while [ "${s:j:2}" = $'\\\n' ]; do j=$((j + 2)); done
                        case "${s:j:1}" in '='|'~'|'(') ST_ZSH=1 ;; esac ;;
                esac ;;
            '(')
                if [[ $wx = 1 && $w = *'[' && ${w:param} =~ ^\$\{?[a-zA-Z_][a-zA-Z0-9_]*\}?\[$ ]]; then
                    ST_ZSH=1
                fi ;;
        esac
        if [ "$top" = D ]; then
            case "$c" in
                '"') ctx=${ctx%?}; i=$((i + 1)) ;;
                '\')
                    c2=${s:i+1:1}
                    case "$c2" in
                        '$'|'`'|'"'|'\') _st_q; w=$w$c2; i=$((i + 2)) ;;
                        $'\n') i=$((i + 2)) ;;
                        *) _st_q; w=$w'\'; i=$((i + 1)) ;;
                    esac
                    ;;
                '$')
                    if [ "${s:i+1:1}" = '(' ]; then
                        ST_SUBST=1; _st_seg '$('; ctx=${ctx}P; i=$((i + 2))
                    else
                        _st_q; wx=1; w=$w'$'; i=$((i + 1))
                    fi
                    ;;
                '`')
                    case "$ctx" in *B*) return 1 ;; esac
                    ST_SUBST=1; _st_seg '`'; ctx=${ctx}B; i=$((i + 1))
                    ;;
                *) _st_q; w=$w$c; i=$((i + 1)) ;;
            esac
            continue
        fi
        case "$c" in
            ' '|$'\t') _st_word; i=$((i + 1)) ;;
            $'\n')
                _st_seg nl; i=$((i + 1))
                [ "$hd_i" -ge "$hd_n" ] || _st_heredocs
                ;;
            "'")
                rest=${s:i+1}
                case "$rest" in *"'"*) ;; *) return 1 ;; esac
                body=${rest%%"'"*}
                _st_q; w=$w$body; i=$((i + ${#body} + 2))
                ;;
            '"') _st_q; ctx=${ctx}D; i=$((i + 1)) ;;
            '\')
                c2=${s:i+1:1}
                case "$c2" in
                    $'\n') i=$((i + 2)) ;;
                    '') _st_q; w=$w'\'; i=$((i + 1)) ;;
                    *) _st_q; w=$w$c2; i=$((i + 2)) ;;
                esac
                ;;
            '$')
                c2=${s:i+1:1}
                case "$c2" in
                    "'")
                        ST_ANSIC=1; body=''; j=$((i + 2))
                        while [ "$j" -lt "$n" ]; do
                            c3=${s:j:1}
                            if [ "$c3" = '\' ]; then
                                body=$body${s:j:2}; j=$((j + 2))
                            elif [ "$c3" = "'" ]; then
                                break
                            else
                                body=$body$c3; j=$((j + 1))
                            fi
                        done
                        [ "$j" -lt "$n" ] || return 1
                        _st_ansic_e "$body" || return 1; body=$_ST_DEC
                        _st_q; w=$w$body; i=$((j + 1))
                        ;;
                    '"') _st_q; ctx=${ctx}D; i=$((i + 2)) ;;
                    '(') ST_SUBST=1; _st_seg '$('; ctx=${ctx}P; i=$((i + 2)) ;;
                    '{')
                        rest=${s:i+2}
                        body=${rest%%\}*}
                        [ "$body" != "$rest" ] || return 1
                        case "$body" in ''|*[!A-Za-z0-9_#!@*?$-]*) return 1 ;; esac
                        win=1; wx=1; w=$w'${'$body'}'; i=$((i + ${#body} + 3))
                        ;;
                    *) win=1; wx=1; w=$w'$'; i=$((i + 1)) ;;
                esac
                ;;
            '`')
                if [ "$top" = B ]; then
                    _st_seg '`'; ctx=${ctx%?}; _st_resume
                else
                    ST_SUBST=1; _st_seg '`'; ctx=${ctx}B
                fi
                i=$((i + 1))
                ;;
            '#')
                if [ "$win" = 0 ]; then
                    ST_COMMENT=1; rest=${s:i}; body=${rest%%$'\n'*}; i=$((i + ${#body}))
                else
                    w=$w'#'; i=$((i + 1))
                fi
                ;;
            ';')
                [ "${s:i+1:1}" != ';' ] || return 1
                _st_seg ';'; i=$((i + 1))
                ;;
            '&')
                c2=${s:i+1:1}
                case "$c2" in
                    '&') _st_seg '&&'; i=$((i + 2)) ;;
                    '>')
                        _st_word
                        [ -z "$rop" ] || return 1
                        if [ "${s:i+2:1}" = '>' ]; then rop='&>>'; i=$((i + 3)); else rop='&>'; i=$((i + 2)); fi
                        ;;
                    *) _st_seg '&'; i=$((i + 1)) ;;
                esac
                ;;
            '|')
                c2=${s:i+1:1}
                case "$c2" in
                    '|') _st_seg '||'; i=$((i + 2)) ;;
                    '&') _st_seg '|&'; i=$((i + 2)) ;;
                    *) _st_seg '|'; i=$((i + 1)) ;;
                esac
                ;;
            '(')
                if [[ $win = 1 && ${s:i+1:1} != ')' && ! $w =~ ^[A-Za-z_][A-Za-z0-9_]*\+?=$ ]]; then ST_ZSH=1; fi
                _st_seg '('; ctx=${ctx}S; i=$((i + 1)) ;;
            ')')
                case "$top" in
                    P|S) _st_seg ')'; ctx=${ctx%?}; _st_resume; i=$((i + 1)) ;;
                    *) return 1 ;;
                esac
                ;;
            '<'|'>')
                fd=''
                if [ "$win" = 1 ] && [ "$wq" = 0 ] && [ -z "$rop" ]; then
                    case "$w" in *[!0-9]*) ;; *) fd=$w; w=''; win=0; wqpos=-1 ;; esac
                fi
                _st_word
                [ -z "$rop" ] || return 1
                c2=${s:i+1:1}
                c3=${s:i+2:1}
                if [ "$c" = '<' ]; then
                    case "$c2" in
                        '<')
                            if [ "$c3" = '<' ]; then op='<<<'
                            elif [ "$c3" = '-' ]; then op='<<-'; ST_HEREDOC=1
                            else op='<<'; ST_HEREDOC=1
                            fi
                            ;;
                        '&') op='<&' ;;
                        '>') op='<>' ;;
                        '(') op='<(' ;;
                        *) op='<' ;;
                    esac
                else
                    case "$c2" in
                        '>') op='>>' ;;
                        '&') op='>&' ;;
                        '|') op='>|' ;;
                        '(') op='>(' ;;
                        *) op='>' ;;
                    esac
                fi
                case "$op" in
                    '<('|'>(')
                        [ -z "$fd" ] || return 1
                        ST_SUBST=1; _st_seg "$op"; ctx=${ctx}P; i=$((i + 2))
                        ;;
                    *) rop=$fd$op; i=$((i + ${#op})) ;;
                esac
                ;;
            *)
                case "$c" in '*'|'?'|'['|'{') wg=1 ;; esac
                win=1; w=$w$c; i=$((i + 1))
                ;;
        esac
    done
    [ -z "$ctx" ] || return 1
    _st_word
    [ -z "$rop" ] || return 1
    ST_SEP[ST_NSEG]=''
    ST_NSEG=$((ST_NSEG + 1))
    [ "$bad" = 0 ] || return 1
    ST_OK=1
    return 0
}

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
_st_q() {
    [ "$wqpos" -ge 0 ] || wqpos=${#w}
    wq=1; win=1
}

# shellcheck disable=SC1003 # literal \ bytes, not escaped quotes
_st_ansic_e() {
    local r=$1
    case "$r" in
        *'\c\'*)
            while [ -n "$r" ]; do
                case "$r" in
                    '\c\'*) return 1 ;;
                    '\'?*) r=${r:2} ;;
                    *) r=${r:1} ;;
                esac
            done ;;
    esac
    if [ "${BASH_VERSINFO[0]}" -gt 4 ] \
        || { [ "${BASH_VERSINFO[0]}" = 4 ] && [ "${BASH_VERSINFO[1]}" -ge 4 ]; }; then
        eval '_ST_DEC=${1@E}'
    else
        _st_ansic_walk "$1"
    fi
}

_st_emit() {
    local ch
    [ "$1" -gt 0 ] || return 1
    printf -v ch '\\0%03o' "$1"
    printf -v ch '%b' "$ch"
    _ST_DEC=$_ST_DEC$ch
}

# shellcheck disable=SC1003 # literal \ bytes
_st_ansic_walk() {
    local b=$1 n=${#1} i=0 c k v d max
    _ST_DEC=''
    while [ "$i" -lt "$n" ]; do
        c=${b:i:1}
        if [ "$c" != '\' ]; then _ST_DEC=$_ST_DEC$c; i=$((i + 1)); continue; fi
        c=${b:i+1:1}
        k=$((i + 2)); v=''
        case "$c" in
            a) _ST_DEC=$_ST_DEC$'\007' ;;
            b) _ST_DEC=$_ST_DEC$'\010' ;;
            e | E) _ST_DEC=$_ST_DEC$'\033' ;;
            f) _ST_DEC=$_ST_DEC$'\014' ;;
            n) _ST_DEC=$_ST_DEC$'\n' ;;
            r) _ST_DEC=$_ST_DEC$'\r' ;;
            t) _ST_DEC=$_ST_DEC$'\t' ;;
            v) _ST_DEC=$_ST_DEC$'\013' ;;
            '\') _ST_DEC=$_ST_DEC'\' ;;
            "'") _ST_DEC=$_ST_DEC"'" ;;
            '"') _ST_DEC=$_ST_DEC'"' ;;
            '?') _ST_DEC=$_ST_DEC'?' ;;
            [0-7])
                k=$((i + 1))
                while [ "${#v}" -lt 3 ]; do
                    d=${b:k:1}
                    case "$d" in [0-7]) v=$v$d; k=$((k + 1)) ;; *) break ;; esac
                done
                _st_emit $((8#$v & 255)) || return 0
                ;;
            x | u | U)
                case "$c" in x) max=2 ;; u) max=4 ;; *) max=8 ;; esac
                while [ "${#v}" -lt "$max" ]; do
                    d=${b:k:1}
                    case "$d" in [0-9A-Fa-f]) v=$v$d; k=$((k + 1)) ;; *) break ;; esac
                done
                if [ -z "$v" ]; then
                    _ST_DEC=$_ST_DEC'\'$c
                elif [ "$c" = x ]; then
                    _st_emit $((16#$v)) || return 0
                elif [ $((16#$v)) -ge 128 ]; then
                    _ST_DEC=$_ST_DEC'\'$c$v
                else
                    _st_emit $((16#$v)) || return 0
                fi
                ;;
            c)
                d=${b:k:1}
                if [ -z "$d" ]; then
                    _ST_DEC=$_ST_DEC'\c'
                else
                    k=$((k + 1))
                    if [ "$d" = '?' ]; then v=127; else printf -v v %d "'$d"; v=$((v & 31)); fi
                    _st_emit "$v" || return 0
                fi
                ;;
            '') _ST_DEC=$_ST_DEC'\'; k=$((i + 1)) ;;
            *) _ST_DEC=$_ST_DEC'\'$c ;;
        esac
        i=$k
    done
}

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
_st_word() {
    local k e re='^[A-Za-z_][A-Za-z0-9_]*='
    if [ "$win" = 1 ]; then
        k=$ST_N
        ST_W[k]=$w; ST_Q[k]=$wq; ST_X[k]=$wx; ST_G[k]=$wg
        ST_S[k]=$ST_NSEG; ST_RO[k]=$rop; ST_A[k]=0
        if [ -z "$rop" ] && [[ $w =~ $re ]]; then
            e=${w%%=*}
            if [ "$wqpos" -lt 0 ] || [ "$wqpos" -gt "${#e}" ]; then ST_A[k]=1; fi
        fi
        case "$rop" in
            '<<'|'<<-'|[0-9]'<<'|[0-9]'<<-')
                hd_d[hd_n]=$w; hd_q[hd_n]=$wq
                case "$rop" in *-) hd_t[hd_n]=1 ;; *) hd_t[hd_n]=0 ;; esac
                hd_n=$((hd_n + 1))
                ;;
        esac
        ST_N=$((k + 1)); rop=''
    fi
    w=''; win=0; wq=0; wx=0; wg=0; wqpos=-1
}

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
_st_seg() {
    _st_word
    [ -z "$rop" ] || bad=1
    ST_SEP[ST_NSEG]=$1
    ST_NSEG=$((ST_NSEG + 1))
}

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
_st_resume() {
    case "$ctx" in *D) win=1; wq=1; [ "$wqpos" -ge 0 ] || wqpos=0 ;; esac
}

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
_st_heredocs() {
    local d line t
    while [ "$hd_i" -lt "$hd_n" ]; do
        d=${hd_d[hd_i]}
        while [ "$i" -lt "$n" ]; do
            rest=${s:i}
            line=${rest%%$'\n'*}
            i=$((i + ${#line} + 1))
            if [ "${hd_t[hd_i]}" = 1 ]; then
                while [ "${line:0:1}" = $'\t' ]; do line=${line:1}; done
            fi
            [ "$line" != "$d" ] || break
            if [ "${hd_q[hd_i]}" = 0 ]; then
                t=${line//\\\\/}
                t=${t//\\\$/}
                case "$t" in *'$'*|*'`'*) ST_SUBST=1 ;; esac
            fi
        done
        hd_i=$((hd_i + 1))
    done
}

# shellcheck disable=SC2034,SC2317,SC2329 # ST_LOWER is read by the caller; only block-edit calls it, the guard inlines the whole lib
st_lower() {
    local s="$1" u=ABCDEFGHIJKLMNOPQRSTUVWXYZ l=abcdefghijklmnopqrstuvwxyz i=0
    while [ "$i" -lt 26 ]; do
        s=${s//${u:i:1}/${l:i:1}}
        i=$((i + 1))
    done
    ST_LOWER=$s
}

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
st_sed_inert() {
    local LC_ALL=C s="$1" d n i c part=0 re='^([0-9]+(,([0-9]+|\$))?|\$)'
    case "$s" in *$'\n'*) return 1 ;; esac
    if [[ $s =~ $re ]]; then s=${s:${#BASH_REMATCH[0]}}; fi
    case "$s" in p|d) return 0 ;; s?*) ;; *) return 1 ;; esac
    d=${s:1:1}
    case "$d" in '\'|' ') return 1 ;; esac
    n=${#s}
    i=2
    while [ "$i" -lt "$n" ] && [ "$part" -lt 2 ]; do
        c=${s:i:1}
        if [ "$c" = '\' ]; then i=$((i + 2)); continue; fi
        [ "$c" != "$d" ] || part=$((part + 1))
        i=$((i + 1))
    done
    [ "$part" = 2 ] || return 1
    case "${s:i}" in *[!gpiImM0-9]*) return 1 ;; esac
    return 0
}

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
st_sed_args() {
    local k=$1 inpl=$2 j sg a have=0 eo=0 scripts=''
    sg=${ST_S[k]}
    j=$((k + 1))
    while [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ]; do
        if [ -n "${ST_RO[j]}" ]; then j=$((j + 1)); continue; fi
        a=${ST_W[j]}
        if [ "$eo" = 0 ]; then
            case "$a" in
                -e|--expression)
                    j=$((j + 1))
                    [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ] || return 1
                    _st_sed_script "$j" "${ST_W[j]}" || return 1
                    ;;
                --expression=*) _st_sed_script "$j" "${a#--expression=}" || return 1 ;;
                -e?*) _st_sed_script "$j" "${a#-e}" || return 1 ;;
                -f*|--file|--file=*) return 1 ;;
                -i*|--in-place|--in-place=*) [ "$inpl" = 1 ] || return 1 ;;
                -l|--line-length) j=$((j + 1)) ;;
                --line-length=*|-l[0-9]*) ;;
                --) eo=1 ;;
                --posix|--debug|--sandbox|--quiet|--silent|--regexp-extended|--separate|--unbuffered|--null-data|--zero-terminated|--follow-symlinks) ;;
                -*[!nErsuz]*) return 1 ;;
                -?*) ;;
                *)
                    if [ "$have" = 0 ]; then
                        _st_sed_script "$j" "$a" || return 1
                    fi
                    ;;
            esac
        elif [ "$have" = 0 ]; then
            _st_sed_script "$j" "$a" || return 1
        fi
        j=$((j + 1))
    done
    [ "$have" = 1 ] || return 1
    ST_SED_SCRIPTS=$scripts
    return 0
}

# shellcheck disable=SC1003,SC2016,SC2034 # literal \ ` $ bytes; ST_* are read by the caller
_st_sed_script() {
    [ "${ST_X[$1]}" = 0 ] && [ "${ST_G[$1]}" = 0 ] || return 1
    st_sed_inert "$2" || return 1
    have=1
    scripts="$scripts $1"
}

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-edit-live-settings.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    echo "block-edit-live-settings: jq not on PATH — refusing to evaluate; install jq or comment the hook in .claude/settings.json" >&2
    exit 2
fi
if ! command -v git >/dev/null 2>&1; then
    echo "block-edit-live-settings: git not on PATH — refusing to evaluate; install git or comment the hook in .claude/settings.json" >&2
    exit 2
fi

CANON_MODE=""
if [ -n "${CANON_FORCE:-}" ]; then
    CANON_MODE="$CANON_FORCE"
else
    # prim-ok: capability probe of the tool itself, and this fail-closed guard must not depend on sourcing prim.sh (canon_path semantics differ on a missing path)
    probe=$(realpath -m /nonexistent-canon-probe 2>/dev/null || true)
    if [ "$probe" = "/nonexistent-canon-probe" ]; then
        CANON_MODE="realpath-m"
    elif command -v python3 >/dev/null 2>&1; then
        CANON_MODE="python3"
    elif command -v python >/dev/null 2>&1; then
        CANON_MODE="python"
    else
        echo "block-edit-live-settings: needs GNU realpath -m or python (3.x) — refusing to evaluate; install GNU coreutils (macOS: brew install coreutils && add gnubin to PATH) or comment the hook" >&2
        exit 2
    fi
fi

normalize_drive_form() {
    local p="${1//\\//}"
    case "$p" in
        /[A-Za-z]/*)
            local letter="${p:1:1}"
            letter=$(printf '%s' "$letter" | tr '[:lower:]' '[:upper:]')
            p="${letter}:${p:2}"
            ;;
        [a-z]:/*)
            local letter="${p:0:1}"
            letter=$(printf '%s' "$letter" | tr '[:lower:]' '[:upper:]')
            p="${letter}${p:1}"
            ;;
    esac
    printf '%s\n' "$p"
}

canon() {
    local p; p=$(normalize_drive_form "$1")
    case "$CANON_MODE" in
        realpath-m)
            # prim-ok: the probed realpath -m arm of this guard's own mode dispatch; canon_path would change its allow/deny decisions
            realpath -m "$p" 2>/dev/null
            ;;
        python3)
            py_armor_capture -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False).as_posix())' "$p" 2>/dev/null || return 1
            printf '%s\n' "$PY_ARMOR_OUT"
            ;;
        python)
            PY_ARMOR_BIN=python py_armor_capture -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False).as_posix())' "$p" 2>/dev/null || return 1
            printf '%s\n' "$PY_ARMOR_OUT"
            ;;
        *)
            return 1
            ;;
    esac
}

FENCE_DONE=0 T3_FILES="" T3_DIRS="" REG_DIRS="" AGY_DIRS="" HRN_DIRS="" PROF_T3="" PROF_D=""
_hrn_live_dir() {
    local root="$SCRIPT_DIR/../.." line=""
    _HRN="$root/scripts/harnesses"
    [ -f "$root/.git" ] || return 0
    IFS= read -r line <"$root/.git" || [ -n "$line" ] || return 0
    line=${line#gitdir: }
    line=${line%$'\r'}
    case "$line" in /* | [A-Za-z]:*) ;; *) line="$root/$line" ;; esac
    case "$line" in */.git/worktrees/*) _HRN="${line%/.git/worktrees/*}/scripts/harnesses" ;; esac
}

fence_paths() {
    [ "$FENCE_DONE" = 1 ] && return 0
    FENCE_DONE=1
    local h i=0 n out line
    local -a fp_want=() fp_kind=() fp_got=()
    for h in "${HOME:+$HOME/.t3}" "${T3CODE_HOME:-}"; do
        [ -n "$h" ] || continue
        fp_want[${#fp_want[@]}]="$h/userdata/settings.json" fp_kind[${#fp_kind[@]}]=f
        fp_want[${#fp_want[@]}]="$h/userdata" fp_kind[${#fp_kind[@]}]=d
        fp_want[${#fp_want[@]}]="$h" fp_kind[${#fp_kind[@]}]=d
        fp_want[${#fp_want[@]}]="$h/userdata/providers/antigravity" fp_kind[${#fp_kind[@]}]=a
    done
    for h in "${HOME:+$HOME/.claude}" "${CLAUDE_CONFIG_DIR:-}"; do
        [ -n "$h" ] || continue
        fp_want[${#fp_want[@]}]="$h/sessions" fp_kind[${#fp_kind[@]}]=r
    done
    if [ -n "${HOME:-}" ]; then
        fp_want[${#fp_want[@]}]="$HOME/.gemini/config" fp_kind[${#fp_kind[@]}]=a
    fi
    _hrn_live_dir
    fp_want[${#fp_want[@]}]="$_HRN" fp_kind[${#fp_kind[@]}]=h
    for h in "${HOME:+$HOME/.himmel/launch-profiles}" "${HIMMEL_PROFILE_SETTINGS_DIR:-}"; do
        h=${h%/}
        [ -n "$h" ] || continue
        fp_want[${#fp_want[@]}]="$h/t3" fp_kind[${#fp_kind[@]}]=p
        fp_want[${#fp_want[@]}]="$h" fp_kind[${#fp_kind[@]}]=q
    done
    n=${#fp_want[@]}
    [ "$n" -gt 0 ] || return 0
    if [ "$CANON_MODE" = realpath-m ]; then
        # prim-ok: the probed realpath -m arm of this guard's own canon(), batched
        out=$(realpath -m -- "${fp_want[@]}" 2>/dev/null) || out=""  # swallow-ok: a short or empty answer falls back to canon() per path below
        while IFS= read -r line; do fp_got[${#fp_got[@]}]=$line; done <<<"$out"
    fi
    if [ "${#fp_got[@]}" != "$n" ]; then
        fp_got=()
        while [ "$i" -lt "$n" ]; do
            fp_got[i]=$(canon "${fp_want[i]}") || fp_got[i]=""
            i=$((i + 1))
        done
        i=0
    fi
    local g w ok nc
    while [ "$i" -lt "$n" ]; do
        g=${fp_got[i]%/} w=${fp_want[i]%/} ok=0
        if [ -n "$g" ]; then
            if [ -L "$w" ]; then
                ok=1
            else
                nc=0
                shopt -q nocasematch && nc=1
                shopt -s nocasematch
                [[ ${g##*/} == "${w##*/}" ]] && ok=1
                [ "$nc" = 1 ] || shopt -u nocasematch
            fi
        fi
        if [ "$ok" = 1 ]; then
            case "${fp_kind[i]}" in
                f) T3_FILES="$T3_FILES$g"$'\n' ;;
                d) T3_DIRS="$T3_DIRS$g"$'\n' ;;
                r) REG_DIRS="$REG_DIRS$g"$'\n' ;;
                a) AGY_DIRS="$AGY_DIRS$g"$'\n' ;;
                h) HRN_DIRS="$HRN_DIRS$g"$'\n' ;;
                p) PROF_T3="$PROF_T3$g"$'\n'"$w"$'\n' ;;
                q) PROF_D="$PROF_D$g"$'\n'"$w"$'\n' ;;
            esac
        fi
        i=$((i + 1))
    done
    return 0
}

_fence_match() {
    local line nc=0 hit=1
    shopt -q nocasematch && nc=1
    shopt -s nocasematch
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if [[ $2 == "$line" ]] || { [ "${3:-}" = under ] && [[ $2 == "$line"/* ]]; }; then
            hit=0
            break
        fi
    done <<<"$1"
    [ "$nc" = 1 ] || shopt -u nocasematch
    return "$hit"
}

_is_agy_artifact_path() {
    local lc
    lc=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$lc" in
        */userdata/providers/antigravity/*/antigravity-acp/brain|*/userdata/providers/antigravity/*/antigravity-acp/brain/*) return 0 ;;
        *) return 1 ;;
    esac
}

AGY_OWN_WT="" AGY_OWN_WT_DONE=0
_agy_own_worktrees() {
    [ "$AGY_OWN_WT_DONE" = 1 ] && return 0
    AGY_OWN_WT_DONE=1
    local art=${HIMMEL_ANTIGRAVITY_ARTIFACT_DIR:-} real conv acp hexdir hex prov
    art=${art%/}
    case "$art" in /*) ;; *) return 0 ;; esac
    real=$(canon "$art") || return 0
    [ "$real" = "$art" ] || return 0
    case "$real" in */userdata/providers/antigravity/*/antigravity-acp/brain/?*) ;; *) return 0 ;; esac
    conv=${real##*/brain/}
    case "$conv" in */*) return 0 ;; esac
    acp=${real%/brain/*}
    [ "${acp##*/}" = antigravity-acp ] || return 0
    hexdir=${acp%/*}
    hex=${hexdir##*/}
    prov=${hexdir%/*}
    case "$hex" in *[!0-9a-f]*) return 0 ;; esac
    [ "${#hex}" -eq 64 ] || return 0
    fence_paths
    _fence_match "$AGY_DIRS" "$prov" || return 0
    AGY_OWN_WT="$acp/worktrees"
}

_agy_wt_cid() {
    local re='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    [[ $1 =~ $re ]]
}

_is_agy_own_worktree() {
    local lc own cid
    _agy_own_worktrees
    [ -n "$AGY_OWN_WT" ] || return 1
    case "$2/" in */../*) return 1 ;; esac
    lc=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    own=$(printf '%s' "$AGY_OWN_WT" | tr '[:upper:]' '[:lower:]')
    case "$lc" in "$own"/*) ;; *) return 1 ;; esac
    cid=${lc#"$own"/}
    cid=${cid%%/*}
    _agy_wt_cid "$cid"
}

_AGY_STRIPPED=""
_agy_strip_own_worktrees() {
    local rest=$1 out="" pfx cid nxt tok
    _AGY_STRIPPED=$rest
    _agy_own_worktrees
    [ -n "$AGY_OWN_WT" ] || return 0
    pfx="$(printf '%s' "$AGY_OWN_WT" | tr '[:upper:]' '[:lower:]')/"
    while :; do
        case "$rest" in *"$pfx"*) ;; *) break ;; esac
        out="$out${rest%%"$pfx"*}"
        rest=${rest#*"$pfx"}
        cid=${rest:0:36}
        nxt=${rest:36:1}
        if _agy_wt_cid "$cid"; then
            tok=${rest:36}
            tok=${tok%%[[:space:];|&<>()]*}
            case "$tok/" in
                */../*) ;;
                *)
                    case "$nxt" in
                        ''|/|' '|$'\t'|';'|'|'|'&'|'<'|'>'|'('|')')
                            out="${out}__own_worktree__"
                            rest=${rest:36}
                            continue
                            ;;
                    esac
                    ;;
            esac
        fi
        out="$out$pfx"
    done
    _AGY_STRIPPED="$out$rest"
}

_prof_component_matches() {
    local name=$1 pattern=$2 s
    if shopt -q nocasematch || [[ "$name$pattern" == *\\* || "$pattern" == *\[* ]]; then return 0; fi
    s="/$name/"
    [ -n "$name" ] && [ -z "${s/\/$pattern\//}" ]
}

_prof_path() {
    local p=$1 part d r pre='' comp='' rest=''
    local -a parts
    case "$p" in
        *'*'* | *'?'* | *'['* | *'{'*)
            IFS=/ read -r -a parts <<< "$p"
            for part in ${parts[@]+"${parts[@]}"}; do
                [ -n "$part" ] || continue
                if [ -n "$comp" ]; then
                    rest="$rest/$part"
                else
                    case "$part" in *'*'* | *'?'* | *'['* | *'{'*) comp=$part ;; *) pre="$pre/$part" ;; esac
                fi
            done
            r=$(canon "${pre:-/}") || return 0
            if _fence_match "$PROF_T3" "$r" under; then _PH_T=1; return 0; fi
            if _fence_match "$PROF_D" "$r"; then
                if [[ "$comp" == *'{'* ]] || _prof_component_matches t3 "$comp"; then _PH_T=1; fi
                return 0
            fi
            while IFS= read -r d; do
                [ -n "$d" ] && [ "${d%/*}" = "$r" ] || continue
                [[ "$comp" == *'{'* ]] || _prof_component_matches "${d##*/}" "$comp" || continue
                case "$rest" in '') _PH_D=1 ;; /t3 | /t3/*) _PH_T=1 ;; esac
            done <<< "$PROF_D"
            ;;
        *)
            r=$(canon "$p") || return 0
            if _fence_match "$PROF_T3" "$r" under; then _PH_T=1
            elif _fence_match "$PROF_D" "$r"; then _PH_D=1
            fi
            ;;
    esac
    return 0
}

_prof_word() {
    local w=$1 b
    case "$w" in
        --*=* | -*=* | [A-Za-z_]*=*) w=${w#*=} ;;
        -t?*) w=${w#-t} ;;
        -*) return 0 ;;
    esac
    case "$w" in *$'\n'*) return 0 ;; esac
    [ "${#w}" -le 1024 ] || return 0
    case "$w" in *'$'*/t3 | *'$'*/t3/*) _PH_VAR=1 ;; t3 | t3/* | ./t3 | ./t3/*) _PH_REL=1 ;; esac
    w=${w//\$\{HIMMEL_PROFILE_SETTINGS_DIR\}/$_PROF_DIR}
    w=${w//\$HIMMEL_PROFILE_SETTINGS_DIR/$_PROF_DIR}
    _exp_home "$w"
    w=$_EH
    [ -n "$w" ] || return 0
    case "$w" in
        /* | [A-Za-z]:/*) _prof_path "$w"; return 0 ;;
        */* | . | .. | t3 | *'*'* | *'?'* | *'['* | *'{'*) ;;
        *) [ "$_PH_NEAR" = 1 ] || return 0 ;;
    esac
    _prof_path "$cwd/$w"
    for b in ${CD_B[@]+"${CD_B[@]}"}; do _prof_path "$b/$w"; done
}

_prof_parent() {
    local w=$1 b d r
    w=${w//\$\{HIMMEL_PROFILE_SETTINGS_DIR\}/$_PROF_DIR}
    w=${w//\$HIMMEL_PROFILE_SETTINGS_DIR/$_PROF_DIR}
    _exp_home "$w"
    w=$_EH
    [ -n "$w" ] || return 1
    for b in "$cwd" ${CD_B[@]+"${CD_B[@]}"}; do
        case "$w" in
            /* | [A-Za-z]:/*) r=$(canon "$w") || return 1 ;;
            *) r=$(canon "$b/$w") || continue ;;
        esac
        while IFS= read -r d; do
            [ -n "$d" ] && [ "${d%/*}" = "${r%/}" ] && return 0
        done <<< "$PROF_D"
    done
    return 1
}

_prof_verb() {
    case "$1" in
        mv | rm | ln | cp | rsync | rmdir | remove-item | move-item | copy-item | rename-item) return 0 ;;
    esac
    return 1
}

_prof_text() {
    local t=$1 line
    local home_re="(~[a-z0-9._-]*|\\\$home|\\\$\{home\}|[)\`])/\.himmel/launch-profiles"
    local var_re='\$\{?himmel_profile_settings_dir\}?'
    local t3_re='/t3([^a-z0-9_.-]|$)'
    local self_re='(/\.?)*([^a-z0-9_./-]|$)'
    local hit=0 self=0
    shopt -s nocasematch
    [[ $t =~ $home_re$t3_re ]] && _PH_T=1
    [[ $t =~ $var_re$t3_re ]] && _PH_T=1
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if [[ $t == *"$line" ]] || [[ $t == *"$line"[!a-z0-9_.-]* ]]; then _PH_T=1; fi
    done <<< "$PROF_T3"
    [[ $t =~ $home_re ]] && hit=1
    [[ $t =~ $var_re ]] && hit=1
    [[ $t =~ $home_re$self_re ]] && self=1
    [[ $t =~ $var_re$self_re ]] && self=1
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        [[ $t == *"$line"* ]] || continue
        hit=1
        if [[ $t == *"$line" ]] || [[ $t == *"$line"[!a-z0-9_./-]* ]] || [[ $t == *"$line"/ ]] || [[ $t == *"$line"/[!a-z0-9_.-]* ]]; then self=1; fi
    done <<< "$PROF_D"
    shopt -u nocasematch
    _PH_NAMED=$hit
    if [ "$self" = 1 ] && interp_write_api "$(printf '%s' "$t" | tr '[:upper:]' '[:lower:]')"; then _PH_DIR=1; fi
}

profiles_scan() {
    local hit=0 b i s w lw txt any=0 nog=0 nc=0
    local -a words=() segs=() verb=() found=() copy=() named=() into=()
    _PH_T=0 _PH_DIR=0 _PH_NEAR=0 _PH_NAMED=0 _PH_VAR=0 _PH_REL=0 _PH_D=0
    _PROF_DIR=${HIMMEL_PROFILE_SETTINGS_DIR:-${HOME:-}/.himmel/launch-profiles}
    _PROF_DIR=${_PROF_DIR%/}
    shopt -q nocasematch && nc=1
    shopt -s nocasematch
    case "$cmd_n" in *launch-* | *.himmel* | *himmel_profile_settings_dir*) hit=1 ;; esac
    [ -z "${HIMMEL_PROFILE_SETTINGS_DIR:-}" ] || case "$cmd_n" in *"${_PROF_DIR##*/}"*) hit=1 ;; esac
    for b in "$cwd" ${CD_B[@]+"${CD_B[@]}"}; do
        case "$b" in */.himmel | */.himmel/*) _PH_NEAR=1 ;; esac
        ! _fence_match "$PROF_D" "${b%/}" under || _PH_NEAR=1
    done
    [ "$nc" = 1 ] || shopt -u nocasematch
    [ "$hit" = 1 ] || [ "$_PH_NEAR" = 1 ] || return 0
    _prof_text "$cmd_n"
    [ "$nc" = 0 ] || shopt -s nocasematch

    if [ "$TOK" = 1 ]; then
        i=0
        while [ "$i" -lt "$ST_N" ]; do
            words[i]=${ST_W[i]} segs[i]=${ST_S[i]}
            i=$((i + 1))
        done
    else
        case $- in *f*) nog=1 ;; esac
        set -f
        s=0
        txt=${cmd_n//[<>()]/ }
        txt=${txt//[;&|$'\n']/ ; }
        for w in $txt; do
            if [ "$w" = ';' ]; then s=$((s + 1)); continue; fi
            i=${#words[@]}
            words[i]=$w segs[i]=$s
        done
        [ "$nog" = 1 ] || set +f
    fi

    i=0
    shopt -s nocasematch
    while [ "$i" -lt "${#words[@]}" ]; do
        s=${segs[i]}
        lw=${words[i]##*/}
        if _prof_verb "$lw"; then verb[s]=1; fi
        case "$lw" in
            find) found[s]=1 ;;
            -delete | -exec | -execdir | -ok | -okdir) [ "${found[s]:-0}" != 1 ] || verb[s]=1 ;;
            xargs) any=1 ;;
        esac
        i=$((i + 1))
    done
    [ "$nc" = 1 ] || shopt -u nocasematch
    [ "$any" = 0 ] || { any=0; [ "${#verb[@]}" = 0 ] || any=1; }

    i=0
    while [ "$i" -lt "${#words[@]}" ]; do
        _PH_D=0
        _prof_word "${words[i]}"
        if [ "$_PH_D" = 1 ] && { [ "${verb[segs[i]]:-0}" = 1 ] || [ "$any" = 1 ]; }; then _PH_DIR=1; fi
        i=$((i + 1))
    done
    i=0
    while [ "$i" -lt "${#words[@]}" ]; do
        s=${segs[i]} w=${words[i]}
        case "${w##*/}" in cp | rsync) copy[s]=1 ;; esac
        if [ "${copy[s]:-0}" = 1 ]; then
            case "$w" in
                -t | -[a-zA-Z]*t | --target-directory) ! _prof_parent "${words[i + 1]:-}" || into[s]=1 ;;
                --target-directory=*) ! _prof_parent "${w#*=}" || into[s]=1 ;;
                -*) ;;
                *)
                    if [ "${named[s]:-0}" = 1 ] && _prof_parent "$w"; then into[s]=1; fi
                    ! _prof_component_matches "${_PROF_DIR##*/}" "${w##*/}" || named[s]=1
                    ;;
            esac
            if [ "${into[s]:-0}" = 1 ] && [ "${named[s]:-0}" = 1 ]; then _PH_DIR=1; fi
        fi
        i=$((i + 1))
    done
    if [ "$_PH_NAMED" = 1 ] && { [ "$_PH_VAR" = 1 ] || { [ "$CD_UNK" = 1 ] && [ "$_PH_REL" = 1 ]; }; }; then _PH_T=1; fi
    [ "$_PH_T" = 0 ] || prof_t3=1
    [ "$_PH_DIR" = 0 ] || prof_dir=1
}

profiles_deny_message() {
    cat >&2 <<EOF
⛔ block-edit-live-settings: refusing $1 on \`$2\` — it can write the record of
approved T3 launch settings (\${HIMMEL_PROFILE_SETTINGS_DIR:-\$HOME/.himmel/launch-profiles}/t3/)
or move, remove, replace or link the folder that holds it.

An agent's T3 launch is checked against that record, so only one command writes it
and the settings files beside it:

    bash scripts/himmel-update.sh --only t3_providers

Reading them with cat, jq, ls, grep or the Read tool stays allowed, and so does
writing beside t3/.

Bypass (single-run, set in the LAUNCHING shell — a per-call prefix cannot
reach the hook process):

    EDIT_LIVE_SETTINGS_OK=1 claude
EOF
}

_foreign_repo() {
    local common="$1" mine=""
    [ "${HIMMEL_ANTIGRAVITY_FOREIGN:-}" = 1 ] || return 1
    mine=$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1 # swallow-ok: an unread repo is not foreign, so the deny stays
    mine=$(canon "$mine") || return 1
    [ -n "$mine" ] && [ "$common" != "$mine" ]
}

check_target() {
    local raw="$1" t real base parent parent_base is_agents_live=0
    t="$raw"
    case "$t" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) : ;;
        *) t="$cwd/$t" ;;
    esac

    real=""; real=$(canon "$t") || real=""
    if [ -z "$real" ]; then
        echo "unknown"
        return
    fi

    fence_paths
    if _fence_match "$REG_DIRS" "$real" under; then
        echo "deny registry Claude Code session registry: $real"
        return
    fi
    if _fence_match "$AGY_DIRS" "$real" under && ! _is_agy_artifact_path "$real" && ! _is_agy_own_worktree "$real" "$t"; then
        echo "deny agy Antigravity/Gemini live config: $real"
        return
    fi
    if _fence_match "$HRN_DIRS" "$real" under; then
        echo "deny harness live harness registry: $real"
        return
    fi

    if _fence_match "$PROF_T3" "$real" under \
        || { [ "$tool_name" != Bash ] && _fence_match "$PROF_D" "$real"; }; then
        echo "deny profiles T3 launch profile record: $real"
        return
    fi

    base=$(basename "$real")
    base_lc=$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')
    case "$base_lc" in
        settings.json|settings.local.json) : ;;
        hooks.json|skills.json) is_agents_live=1 ;;
        *) echo "allow"; return ;;
    esac

    if [ "$is_agents_live" = 0 ] && _fence_match "$T3_FILES" "$real"; then
        echo "deny t3 T3 Code settings file: $real"
        return
    fi

    parent=$(dirname "$real")
    parent_base=$(basename "$parent")
    parent_base_lc=$(printf '%s' "$parent_base" | tr '[:upper:]' '[:lower:]')
    if [ "$is_agents_live" = 1 ]; then
        if [ "$parent_base_lc" != ".agents" ]; then
            echo "allow"; return
        fi
    elif [ "$parent_base_lc" != ".claude" ]; then
        echo "allow"; return
    fi

    if [ -n "${HOME:-}" ]; then
        local home_real=""
        home_real=$(canon "$HOME") || home_real=""
        if [ -n "$home_real" ]; then
            home_real="${home_real%/}"
            local parent_lc home_real_lc
            parent_lc=$(printf '%s' "$parent" | tr '[:upper:]' '[:lower:]')
            home_real_lc=$(printf '%s' "$home_real" | tr '[:upper:]' '[:lower:]')
            if [ "$parent_lc" = "$home_real_lc/.claude" ]; then
                echo "deny user-scope live config (\$HOME/.claude): $real"
                return
            fi
        fi
    fi

    local _d="$parent" _prev="" repo_anchor=""
    while [ "$_d" != "$_prev" ]; do
        if [ -e "$_d/.git" ]; then repo_anchor="$_d"; break; fi
        _prev="$_d"
        _d=$(dirname "$_d") || _d="$_prev"
    done

    if [ -n "$repo_anchor" ]; then
        local raw_git_dir="" raw_git_common=""
        raw_git_dir=$(git -C "$repo_anchor" rev-parse --git-dir 2>/dev/null) || raw_git_dir=""
        raw_git_common=$(git -C "$repo_anchor" rev-parse --git-common-dir 2>/dev/null) || raw_git_common=""
        if [ -n "$raw_git_dir" ] && [ -n "$raw_git_common" ]; then
            local abs_git_dir abs_git_common git_dir_real="" git_common_real=""
            case "$raw_git_dir" in
                /*|[A-Za-z]:/*|[A-Za-z]:\\*) abs_git_dir="$raw_git_dir" ;;
                *) abs_git_dir="$repo_anchor/$raw_git_dir" ;;
            esac
            case "$raw_git_common" in
                /*|[A-Za-z]:/*|[A-Za-z]:\\*) abs_git_common="$raw_git_common" ;;
                *) abs_git_common="$repo_anchor/$raw_git_common" ;;
            esac
            git_dir_real=$(canon "$abs_git_dir") || git_dir_real=""
            git_common_real=$(canon "$abs_git_common") || git_common_real=""
            if [ -n "$git_dir_real" ] && [ -n "$git_common_real" ] && [ "$git_dir_real" = "$git_common_real" ] \
                && ! _foreign_repo "$git_common_real"; then
                echo "deny primary checkout (git-dir == git-common-dir): $real"
                return
            fi
        fi
    fi

    echo "allow"
}

_drop_plain_t3_worktree_paths() {
    local rest=$1 m tail out=""
    local wt_re='\.t3/worktrees/([^[:space:];&|<>()]*)'
    _T3WT_TEXT=$1
    has_traversal_dots "$1" && return 0
    while [[ $rest =~ $wt_re ]]; do
        m=${BASH_REMATCH[0]} tail=${BASH_REMATCH[1]}
        out=$out${rest%%"$m"*}
        rest=${rest#*"$m"}
        case "$tail" in
            ''|[!a-z0-9_]*|*[\$\`*?[\{]*) out=$out$m ;;
            *) out=${out}t3-worktree/$tail ;;
        esac
    done
    _T3WT_TEXT=$out$rest
}

_text_names_t3_data_dir() {
    local t3home=""
    local dir_re='(^|[^a-z0-9_.-])\.t3([^a-z0-9_.-]|$)'
    [[ $1 =~ $dir_re ]] && return 0
    case "$1" in *t3code_home*|*userdata/settings*) return 0 ;; esac
    [ -n "${T3CODE_HOME:-}" ] || return 1
    t3home=$(canon "$T3CODE_HOME" | tr '[:upper:]' '[:lower:]') || t3home=""
    t3home=${t3home%/}
    [ -n "$t3home" ] || return 1
    case "$1" in *"$t3home/userdata"*) return 0 ;; esac
    return 1
}

mentions_t3_settings() {
    local c="$1"
    local settings_leaf_glob_re='userdata/[^/[:space:];&|<>()]*[*?[{$]'
    c=${c//\\//}
    c=${c//[\"\']/}
    if [ "$mentions_settings" != 1 ] && ! [[ $c =~ $settings_leaf_glob_re ]]; then
        return 1
    fi
    _drop_plain_t3_worktree_paths "$c"
    _text_names_t3_data_dir "$_T3WT_TEXT"
}

t3_deny_message() {
    cat >&2 <<EOF
⛔ block-edit-live-settings: refusing $1 on \`$2\` — it can write T3 Code's
settings file, \${T3CODE_HOME:-\$HOME/.t3}/userdata/settings.json.

That file holds T3's provider instances and the environment variables each
instance starts its agent with, so a write there can create an instance that
carries a himmel bypass flag. The operator changes it in T3's settings UI.

Reading it with cat, jq, grep and the other read-only commands stays allowed.

Bypass (single-run, set in the LAUNCHING shell — a per-call prefix cannot
reach the hook process):

    EDIT_LIVE_SETTINGS_OK=1 claude
EOF
}

_text_names() {
    local line s nc=0 hit=1
    shopt -q nocasematch && nc=1
    shopt -s nocasematch
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        for s in '' / /.; do
            case "$2" in
                *"$line$s" | *"$line$s"[[:space:]\;\&\|\)\<\>]*) hit=0; break 2 ;;
            esac
        done
        if [ "$3" = 1 ]; then
            case "$2" in *"$line"/*) hit=0; break ;; esac
        fi
    done <<<"$1"
    [ "$nc" = 1 ] || shopt -u nocasematch
    return "$hit"
}

mentions_t3_dir_dest() {
    local c="$1"
    # shellcheck disable=SC2016 # literal $home / ${home} text, not expansion
    local home_re='(~|\$home|\$\{home\})/\.t3(/userdata)?(/\.?)?([[:space:];&|)<>]|$)'
    # shellcheck disable=SC2016 # literal $t3code_home text, not expansion
    local var_re='\$\{?t3code_home\}?(/userdata)?(/\.?)?([[:space:];&|)<>]|$)'
    c=${c//\\//}
    c=${c//[\"\']/}
    case "$c" in *t3*) ;; *) return 1 ;; esac
    [[ $c =~ $home_re ]] && return 0
    [[ $c =~ $var_re ]] && return 0
    fence_paths
    _text_names "$T3_DIRS" "$c" 0
}

_hf_is() {
    case " $2 " in *" $1 "*) return 0 ;; esac
    return 1
}

_host_script_vouched() {
    local p=$1 root rel a b
    case "$p" in ./[!/]*) p=${p#./} ;; esac
    case "$p" in /*) ;; *) p=$cwd/$p ;; esac
    case "$p" in */../* | */..) return 1 ;; esac
    root=${p%%/scripts/*}
    [ "$root" != "$p" ] && [ -f "$p" ] && [ "$(canon "$p")" = "$p" ] || return 1
    rel=${p#"$root"/}
    case "$rel" in
        scripts/handover/chief-kit/*.sh)
            git --literal-pathspecs -C "$root" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1 || return 1
            git --literal-pathspecs -C "$root" diff --quiet HEAD -- "$rel" 2>/dev/null || return 1
            ;;
        scripts/jira/dist/index.js) ;;
        *) return 1 ;;
    esac
    [ "$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" = "$root" ] || return 1 # swallow-ok: no answer means the script is not vouched
    a=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1 # swallow-ok: no answer means the script is not vouched
    b=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1 # swallow-ok: no answer means the script is not vouched
    [ -n "$a" ] && [ "$a" = "$b" ]
}

_hf_mark() {
    if [ -z "$hf_vouch" ]; then
        if _host_script_vouched "${ST_W[pw[aw - 1]]}"; then hf_vouch=1; else hf_vouch=0; fi
    fi
    [ "$hf_vouch" = 1 ] || return 0
    mask[$1]=1 tmask[$1]=1 nm=$((nm + 1)) nt=$((nt + 1))
}

_host_flag_mask() {
    local flags=$1 from=$2 j cur prv pp
    j=$from
    while [ "$j" -lt "$np" ]; do
        cur=${ST_W[pw[j]]} prv=${ST_W[pw[j - 1]]} pp=''
        if [ "$j" -gt 1 ]; then pp=${ST_W[pw[j - 2]]}; fi
        case "$cur" in
            --) break ;;
            --*=*)
                case "$prv" in
                    --*=*) ;;
                    -*) cur='' ;;
                esac
                if [ -n "$cur" ] && _hf_is "${cur%%=*}" "$flags"; then _hf_mark "${pw[j]}"; fi
                ;;
            -*) ;;
            *)
                case "$pp" in
                    --*=*) ;;
                    -*) cur='' ;;
                esac
                if [ -n "$cur" ] && _hf_is "$prv" "$flags"; then _hf_mark "${pw[j]}"; fi
                ;;
        esac
        j=$((j + 1))
    done
}

_host_text_masked() {
    local k j script aw np nm=0 nt=0 out='' tout='' cur prv pp
    local hasasg=0 jpk=0 hf_vouch=''
    local -a pw=() mask=() tmask=()
    [ "${TOK:-0}" = 1 ] && [ "$ST_SUBST" = 0 ] && [ "$ST_NSEG" = 1 ] && [ -z "${ST_SEP[0]}" ] || return 1
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        [ "${ST_X[k]}" = 0 ] || return 1
        if [ -z "${ST_RO[k]}" ]; then
            if [ "${ST_A[k]}" = 1 ]; then
                if [ "${#pw[@]}" -eq 0 ] && [[ ${ST_W[k]} =~ ^JIRA_PROJECT_KEY=[A-Za-z0-9_]+$ ]]; then
                    jpk=1
                    k=$((k + 1))
                    continue
                fi
                [ "${#pw[@]}" -gt 0 ] || return 1
                hasasg=1
            fi
            pw[${#pw[@]}]=$k
        fi
        k=$((k + 1))
    done
    np=${#pw[@]}
    [ "$np" -gt 0 ] || return 1
    HOST_GH=0 HOST_TXT=0 HOST_TLC=''
    script=${ST_LW[pw[0]]} aw=1
    case "$script" in bash | sh | node) if [ "$np" -gt 1 ]; then
        case "${ST_LW[pw[1]]}" in -*) script='' ;; *) script=${ST_LW[pw[1]]} aw=2 ;; esac
    fi ;; esac
    if [ "$jpk" = 1 ]; then
        case "$script" in scripts/jira/dist/index.js | */scripts/jira/dist/index.js) ;; *) return 1 ;; esac
    fi
    case "$script" in
        scripts/vm/guest-exec.sh | */scripts/vm/guest-exec.sh)
            j=$aw
            while [ "$j" -lt "$np" ]; do
                if [ "${ST_LW[pw[j]]}" = -- ]; then
                    j=$((j + 1))
                    while [ "$j" -lt "$np" ]; do mask[pw[j]]=1 nm=$((nm + 1)); j=$((j + 1)); done
                    break
                fi
                j=$((j + 1))
            done
            ;;
        scripts/handover/chief-kit/append-results.sh | */scripts/handover/chief-kit/append-results.sh)
            if [ "$np" -gt $((aw + 1)) ]; then mask[pw[aw + 1]]=1 nm=$((nm + 1)); fi
            ;;
        scripts/jira/dist/index.js | */scripts/jira/dist/index.js)
            if [ "$np" -gt $((aw + 2)) ] && [ "${ST_LW[pw[aw]]}" = comment ]; then
                j=$((aw + 2))
                if [ "${ST_LW[pw[j]]}" = --edit ]; then j=$((j + 2)); fi
                if [ "$j" -lt "$np" ]; then
                    case "${ST_LW[pw[j]]}" in -*) ;; *) mask[pw[j]]=1 nm=$((nm + 1)) ;; esac
                fi
            fi
            j=$aw
            while [ "$j" -lt "$np" ]; do
                if [ "${ST_W[pw[j]]}" = -- ]; then break; fi
                case "${ST_LW[pw[j - 1]]}" in
                    --comment | --desc | --description | --summary | --title) mask[pw[j]]=1 nm=$((nm + 1)) ;;
                esac
                j=$((j + 1))
            done
            _host_flag_mask '--line --words --title --desc --description --why --comment --summary' $aw
            ;;
        scripts/handover/chief-kit/*.sh | */scripts/handover/chief-kit/*.sh)
            _host_flag_mask '--line --words --title --desc --description --comment' $aw
            ;;
        gh)
            [ "$aw" = 1 ] && [ "${ST_W[pw[0]]}" = gh ] && [ "$np" -gt 2 ] || return 1
            case "${ST_LW[pw[1]]} ${ST_LW[pw[2]]}" in
                "api "* | "pr comment" | "pr review" | "pr create" | "pr edit" | "issue comment") ;;
                *) return 1 ;;
            esac
            j=0
            while [ "$j" -lt "$np" ]; do
                [ "${ST_G[pw[j]]}" != 1 ] || return 1
                j=$((j + 1))
            done
            j=2
            while [ "$j" -lt "$np" ]; do
                cur=${ST_W[pw[j]]} prv=${ST_W[pw[j - 1]]} pp=${ST_W[pw[j - 2]]}
                if [ "$cur" = -- ]; then break; fi
                case "$prv" in
                    -*) ;;
                    *)
                        case "$cur" in
                            --body=* | --title=* | --message=*) mask[pw[j]]=1 nm=$((nm + 1)) ;;
                            --raw-field=*) if [ "${ST_LW[pw[1]]}" = api ]; then mask[pw[j]]=1 nm=$((nm + 1)); fi ;;
                        esac
                        ;;
                esac
                case "$cur" in
                    -*) ;;
                    *)
                        case "$pp" in
                            -*) ;;
                            *)
                                case "$prv" in
                                    -b | --body | -t | --title | --message) mask[pw[j]]=1 nm=$((nm + 1)) ;;
                                    -f | --raw-field) if [ "${ST_LW[pw[1]]}" = api ]; then mask[pw[j]]=1 nm=$((nm + 1)); fi ;;
                                esac
                                ;;
                        esac
                        ;;
                esac
                j=$((j + 1))
            done
            if [ "$nm" -gt 0 ]; then HOST_GH=1; fi
            ;;
    esac
    [ "$nm" -gt 0 ] || return 1
    if [ "$hasasg" = 1 ] && [ "$HOST_GH" != 1 ]; then return 1; fi
    k=0
    HOST_TXT=$((nt > 0))
    while [ "$k" -lt "$ST_N" ]; do
        [ "${ST_G[k]}" = 0 ] || HOST_TXT=0
        if [ -z "${mask[k]-}" ]; then
            [ -z "${ST_RO[k]}" ] || out="$out${ST_RO[k]} "
            out="$out${ST_LW[k]} "
        elif [ "${ST_G[k]}" = 1 ]; then
            return 1
        fi
        if [ -z "${tmask[k]-}" ]; then
            [ -z "${ST_RO[k]}" ] || tout="$tout${ST_RO[k]} "
            tout="$tout${ST_LW[k]} "
        fi
        k=$((k + 1))
    done
    HOST_LC=$out HOST_TLC=$tout
    return 0
}

mentions_claude_registry() {
    local c="$1"
    # shellcheck disable=SC2016 # literal $home, ${home} and backtick text, not expansion
    local home_re='(~[a-z0-9._-]*|\$home|\$\{home\}|[)`])/\.claude/sessions([^a-z0-9_.-]|$)'
    # shellcheck disable=SC2016 # literal $claude_config_dir text, not expansion
    local var_re='\$\{?claude_config_dir\}?/sessions([^a-z0-9_.-]|$)'
    c=${c//\\//}
    c=${c//[\"\']/}
    case "$c" in *sessions*) ;; *) return 1 ;; esac
    [[ $c =~ $home_re ]] && return 0
    [[ $c =~ $var_re ]] && return 0
    fence_paths
    _text_names "$REG_DIRS" "$c" 1
}

mentions_harness_registry() {
    local c="$1"
    c=${c//\\//}
    c=${c//[\"\']/}
    case "$c" in *harnesses*) ;; *) return 1 ;; esac
    fence_paths
    _text_names "$HRN_DIRS" "$c" 1
}

cwd_in_harness_registry() {
    local here
    case "$cwd" in *harnesses*) ;; *) return 1 ;; esac
    here=$(canon "$cwd") || return 0
    fence_paths
    _fence_match "$HRN_DIRS" "$here" under
}

harness_deny_message() {
    cat >&2 <<EOF
⛔ block-edit-live-settings: refusing $1 on \`$2\` — it can write the live
harness registry, the primary checkout's scripts/harnesses/.

guard-t3-thread-tools.sh and block-read-secrets.sh read those descriptors on
every call: what an agent may launch and which login-token files are fenced.
Edit your worktree's own copy and land it through a PR.

Bypass (single-run, set in the LAUNCHING shell — a per-call prefix cannot
reach the hook process):

    EDIT_LIVE_SETTINGS_OK=1 claude
EOF
}

mentions_agy_live_config() {
    local c="$1"
    # shellcheck disable=SC2016
    local gem_re='(~[a-z0-9._-]*|\$home|\$\{home\}|[)`])/\.gemini/config([^a-z0-9_.-]|$)'
    # shellcheck disable=SC2016
    local t3_agy_re='(\.t3|\$\{?t3code_home\}?)/userdata/providers/antigravity([^a-z0-9_.-]|$)'
    c=${c//\\//}
    c=${c//[\"\']/}
    case "$c" in
        *antigravity-acp/worktrees/*)
            _agy_strip_own_worktrees "$c"
            c=$_AGY_STRIPPED
            ;;
    esac
    case "$c" in
        *antigravity-acp/brain/*)
            case "$c" in
                *.gemini/config*|*antigravity-oauth-token*) ;;
                *) return 1 ;;
            esac
            ;;
    esac
    case "$c" in *.gemini/config*|*providers/antigravity*|*antigravity-oauth-token*) ;; *) return 1 ;; esac
    case "$c" in *antigravity-oauth-token*) return 0 ;; esac
    [[ $c =~ $gem_re ]] && return 0
    [[ $c =~ $t3_agy_re ]] && return 0
    fence_paths
    _text_names "$AGY_DIRS" "$c" 1
}

_agy_verb_ro() {
    case "$1" in list|validate|help|-h|--help) return 0 ;; esac
    return 1
}

_agy_seg_writes() {
    if _agy_seg_scan 0 "$@" || _agy_seg_scan 1 "$@"; then return 0; fi
    case "${1%$'\001'}" in
        '!'|then|else|do|nocorrect|noglob|-|if|elif|while|until|time|coproc|repeat|function|=?*|*'{'*|[a-z_]*=*) ;;
        *) [ "${_AGY_QH:--1}" != -1 ] || return 1 ;;
    esac
    _agy_head_words "$@" || return 0
    [ "${#_AGY_HW[@]}" -gt 0 ] || return 1
    _agy_seg_scan 0 "${_AGY_HW[@]}" || _agy_seg_scan 1 "${_AGY_HW[@]}"
}

_agy_head_words() {
    local n=$# i=0 j ch=0 w
    local -a in=("$@")
    _AGY_HW=()
    while [ "$i" -lt "$n" ]; do
        case "${in[i]%$'\001'}" in
            '!'|'{'|then|else|do|nocorrect|noglob|-) ;;
            if|elif|while|until)
                if [ "${in[i + 1]-}" = $'[[\001' ]; then
                    while [ $((i + 1)) -lt "$n" ] && [ "${in[i + 1]}" != ']]' ]; do i=$((i + 1)); done
                    i=$((i + 1))
                fi
                ;;
            time)
                if [ "${in[i + 1]-}" = -p ]; then i=$((i + 1)); fi
                if [ "${in[i + 1]-}" = -- ]; then i=$((i + 1)); fi
                ;;
            coproc) if [ "${in[i + 2]-}" = $'{\001' ]; then i=$((i + 1)); fi ;;
            repeat) i=$((i + 1)) ;;
            function)
                while [ $((i + 1)) -lt "$n" ] && [ "${in[i + 1]}" != $'{\001' ]; do i=$((i + 1)); done
                ;;
            *) break ;;
        esac
        i=$((i + 1)) ch=1
    done
    j=$i
    while [ "$j" -lt "$n" ] && [ "$j" != "${_AGY_QH:--1}" ]; do
        case "${in[j]}" in [a-z_]*=*) j=$((j + 1)) ;; *) break ;; esac
    done
    [ "$j" -lt "$n" ] || return 0
    w=${in[j]}
    if [ "$j" = "${_AGY_QH:--1}" ]; then
        w=./$w ch=1
    else
        case "$w" in =?*) w=${w#=} ch=1 ;; esac
        case "$w" in
            *'{'*$'\001')
                _agy_brace_expand "${w%$'\001'}" || return 1
                if [ "$_AGY_BC" = 1 ]; then
                    [ "$j" -le "$i" ] || _AGY_HW=("${in[@]:i:j-i}")
                    [ "${#_AGY_BX[@]}" -eq 0 ] || _AGY_HW+=("${_AGY_BX[@]}")
                    [ $((j + 1)) -ge "$n" ] || _AGY_HW+=("${in[@]:j+1}")
                    return 0
                fi
                ;;
        esac
    fi
    [ "$ch" = 1 ] || return 0
    [ "$j" -le "$i" ] || _AGY_HW=("${in[@]:i:j-i}")
    _AGY_HW+=("$w")
    [ $((j + 1)) -ge "$n" ] || _AGY_HW+=("${in[@]:j+1}")
    return 0
}

_agy_brace_expand() {
    local -a stk=("$1") out=()
    local sn=1 w x n k c d s e o bytes=${#1} body alt
    local -a os oc om
    local seq_re='^(-?[0-9]+\.\.-?[0-9]+|[A-Za-z]\.\.[A-Za-z])(\.\.-?[0-9]+)?$'
    _AGY_BX=() _AGY_BC=0
    while [ "$sn" -gt 0 ]; do
        sn=$((sn - 1)) w=${stk[sn]}
        n=${#w} s=-1 os=() oc=() om=() d=0
        for ((k = 0; k < n; k++)); do
            c=${w:k:1}
            case "$c" in
                '{')
                    os[d]=$k oc[d]=0 om[d]=0
                    [ "$k" -eq 0 ] || [ "${w:k-1:1}" != '$' ] || om[d]=1
                    d=$((d + 1))
                    ;;
                ',') [ "$d" -eq 0 ] || oc[d - 1]=1 ;;
                '}')
                    [ "$d" -gt 0 ] || continue
                    d=$((d - 1)) o=${os[d]}
                    [ "${om[d]}" = 0 ] || continue
                    if [ "${oc[d]}" = 1 ]; then
                        if [ "$s" -lt 0 ] || [ "$o" -lt "$s" ]; then s=$o e=$k; fi
                    else
                        body=${w:o+1:k-o-1}
                        [[ ! $body =~ $seq_re ]] || return 1
                    fi
                    ;;
            esac
        done
        if [ "$s" -lt 0 ]; then
            out[${#out[@]}]=$w
            continue
        fi
        [ "$_AGY_BC" = 1 ] || [ "${#1}" -le 256 ] || return 1
        _AGY_BC=1
        bytes=$((bytes - n))
        body=${w:s+1:e-s-1}
        local -a alts=()
        alt='' d=0
        for ((k = 0; k < ${#body}; k++)); do
            c=${body:k:1}
            case "$c" in
                '{') d=$((d + 1)) ;;
                '}') d=$((d - 1)) ;;
                ',') if [ "$d" -eq 0 ]; then alts[${#alts[@]}]=$alt alt=''; continue; fi ;;
            esac
            alt=$alt$c
        done
        alts[${#alts[@]}]=$alt
        for ((k = ${#alts[@]} - 1; k >= 0; k--)); do
            x=${w:0:s}${alts[k]}${w:e+1}
            stk[sn]=$x sn=$((sn + 1)) bytes=$((bytes + ${#x}))
        done
        [ $((sn + ${#out[@]})) -le 64 ] && [ "$bytes" -le 4096 ] || return 1
    done
    for w in ${out[@]+"${out[@]}"}; do
        [ -n "$w" ] || continue
        case "$w" in *[\$\*\?\[\{]*) w=$w$'\001' ;; esac
        _AGY_BX[${#_AGY_BX[@]}]=$w
    done
    return 0
}

_agy_seg_scan() {
    local mk=$1 st=0 first=1 app=0 w b cw='' asg_re='^[a-z_][a-z0-9_]*\+?='
    shift
    for w in "$@"; do
        [ -n "$w" ] || continue
        b=${w%$'\001'}
        b=${b##*/}
        if [ "$first" = 1 ]; then
            case "$w" in [a-z_]*=*) [[ $w =~ $asg_re ]] || st=$mk; continue ;; esac
            first=0
            cw=$b
            case "$cw" in *'$'*) st=1; continue ;; esac
            if [ "$mk" = 1 ]; then
                case "$cw" in
                    '{'|'['|'[[') ;;
                    *'{'*|*'*'*|*'?'*|*'['*) st=1; continue ;;
                esac
            fi
            case "$w" in *\$\{*) case "$cw" in *\}*) st=1; continue ;; esac ;; esac
        fi
        case "$b" in xargs|parallel|entr) app=1 ;; esac
        case "$st" in
            0) [ "$b" != agy ] || st=1 ;;
            1) case "$w" in plugin|plugins|mcp|*$'\001') st=2 ;; esac ;;
            2) _agy_verb_ro "$w" || return 0; st=0 ;;
        esac
    done
    [ "$st" = 2 ] && [ "$app" = 1 ] && return 0
    return 1
}

_agy_mask_quoted_redirects() {
    printf '%s' "$1" | LC_ALL=C awk 'BEGIN { RS = "\001"; ORS = "" }
        { n = length($0); q = ""
          for (i = 1; i <= n; i++) {
              c = substr($0, i, 1)
              if (q != "") { if (c == q) q = ""; else if (c == "<") c = "\002"; else if (c == ">") c = "\003" }
              else if (c == "\"" || c == "\047") q = c
              printf "%s", c
          } }'
}

_agy_text_groups() {
    printf '%s' "$1" | LC_ALL=C awk 'BEGIN { RS = "\001"; ORS = "" }
        { n = length($0); sp = 0; split("", rep); split("", ge)
          for (i = 1; i <= n; i++) {
              c = substr($0, i, 1)
              if (index(" \t\n;&<>", c)) { sp = 0; continue }
              if (c == "(") {
                  p = (i > 1) ? substr($0, i - 1, 1) : " "
                  g = (index(" \t\n;&|<>()$=", p) == 0) || (p == ")" && ((i - 1) in ge))
                  st[++sp] = g ? i : -i
              } else if (c == ")" && sp > 0) {
                  o = st[sp--]
                  if (o > 0 && i > o + 1) { rep[o] = i; ge[i] = 1 }
              }
          }
          for (i = 1; i <= n; i++) {
              if (i in rep) { printf "*"; i = rep[i]; continue }
              printf "%s", substr($0, i, 1)
          } }'
}

_agy_text_writes() {
    local LC_ALL=C s g='' _AGY_QH=-1
    local rre='&?[0-9]*[<>]+[&|]?[[:space:]]*[^[:space:]<>;&|()`]*'
    local gre='[^[:space:];&|<>()$=][(]'
    s=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]') || return 0
    s=${s//\\$'\n'/}
    case "$s" in *[\"\']*) case "$s" in *[\<\>]*) s=$(_agy_mask_quoted_redirects "$s") ;; esac ;; esac
    s=$(printf '%s' "$s" | tr -d "\"'") || return 0
    while [[ $s =~ $rre ]]; do s=${s/"${BASH_REMATCH[0]}"/ }; done
    if [[ $s =~ $gre ]]; then g=$(_agy_text_groups "$s"); fi
    _agy_text_segs "$s" && return 0
    [ -n "$g" ] && [ "$g" != "$s" ] && _agy_text_segs "$g"
}

_agy_text_segs() {
    local s=$1 seg k rc=1
    local -a ws
    s=$(printf '%s' "$s" | LC_ALL=C tr '()`;&|' '\040\040\040\012\012\012') || return 0
    while IFS= read -r seg || [ -n "$seg" ]; do
        ws=()
        read -ra ws <<< "$seg"
        [ "${#ws[@]}" -gt 0 ] || continue
        for k in "${!ws[@]}"; do
            case "${ws[k]}" in *'$'*|*'*'*|*'?'*|*'['*|*'{'*) ws[k]=${ws[k]}$'\001' ;; esac
        done
        if _agy_seg_writes "${ws[@]}"; then rc=0; break; fi
    done <<< "$s"
    return "$rc"
}

_agy_subscript_asg() {
    local x=$1 n i d=1
    [[ $x =~ ^[A-Za-z_][A-Za-z0-9_]*\[ ]] || return 1
    i=${#BASH_REMATCH[0]} n=${#x}
    while [ "$i" -lt "$n" ]; do
        case "${x:i:1}" in
            '[') d=$((d + 1)) ;;
            ']')
                d=$((d - 1))
                if [ "$d" = 0 ]; then
                    case "${x:i+1}" in =*|+=*) return 0 ;; esac
                    return 1
                fi
                ;;
        esac
        i=$((i + 1))
    done
    return 1
}

_agy_may_be_agy() {
    local b=${1##*/}
    case "$b" in *'$'*) return 0 ;; esac
    while [[ $b =~ \{[^{}]*\} ]]; do b=${b/"${BASH_REMATCH[0]}"/*}; done
    # shellcheck disable=SC2053 # $b is a glob pattern on purpose
    [[ agy == $b ]]
}

_agy_group_step() {
    local n=${#sw[@]} k h
    local -a lw
    case "$gst" in
        1)
            gn=$((gn + n))
            case "$sep" in '(') gk=$((gk + 1)) ;; ')') gk=$((gk - 1)) ;; esac
            if [ "$gk" = 0 ]; then
                if [ "$gn" = 0 ]; then gst=0; else gst=2; fi
            fi
            return 1
            ;;
        2)
            if [ "$sep" = '(' ] && [ "$n" -le 1 ]; then
                gl=$gl'*'${sw[0]-}
                gl=${gl%$'\001'} gst=1 gk=1 gn=0
                return 1
            fi
            gst=0
            lw=(${gpre[@]+"${gpre[@]}"})
            k=${#lw[@]}
            if [ "$n" -gt 0 ]; then
                h=$gl'*'${sw[0]%$'\001'}
                if [ "$ghead" = 0 ] || _agy_may_be_agy "$h"; then
                    lw[k]=$h$'\001'
                    [ "$n" -le 1 ] || lw+=("${sw[@]:1}")
                    _agy_seg_writes "${lw[@]}" && return 0
                fi
            fi
            if [ "$ghead" = 0 ] || _agy_may_be_agy "$gl*"; then
                lw=(${gpre[@]+"${gpre[@]}"} "$gl"$'*\001' ${sw[@]+"${sw[@]}"})
                _agy_seg_writes "${lw[@]}" && return 0
            fi
            ;;
    esac
    [ "$sep" = '(' ] && [ "$n" -gt 0 ] && [ "$cs" = 1 ] || return 1
    gl=${sw[n - 1]%$'\001'}
    case "$gl" in *=) return 1 ;; esac
    k=0
    while [ "$k" -lt $((n - 1)) ]; do
        case "${sw[k]%$'\001'}" in
            '!'|'{'|if|then|else|elif|while|until|do|coproc|nocorrect|noglob|-|time) k=$((k + 1)) ;;
            *) break ;;
        esac
    done
    h=${sw[k]%$'\001'}
    case "$h" in '!'|'{'|if|then|else|elif|while|until|do|coproc|nocorrect|noglob|-|time|'[['|'(('|for|foreach|select|case|function) return 1 ;; esac
    while [ "$k" -lt $((n - 1)) ]; do
        case "${sw[k]}" in [a-z_]*=*) k=$((k + 1)) ;; *) break ;; esac
    done
    ghead=0
    [ "$k" -lt $((n - 1)) ] || ghead=1
    gpre=()
    [ "$n" -le 1 ] || gpre=("${sw[@]:0:n-1}")
    gst=1 gk=1 gn=0
    return 1
}

agy_cli_writes() {
    local i=0 s=0 d=0 bt=0 sep first=1 la=0 fo=0 nested=0 shellc=0 w prevw='' opener closer
    local d7=0 sub=0 _AGY_QH=-1 gst=0 gk=0 gn=0 gl='' ghead=0 cs=1
    local -a sw=() stw=() stf=() gpre=()
    if [ "$TOK" != 1 ]; then
        _agy_text_writes "$cmd"
        return
    fi
    while [ "$s" -lt "$ST_NSEG" ]; do
        while [ "$i" -lt "$ST_N" ] && [ "${ST_S[i]}" = "$s" ]; do
            if [ -n "${ST_RO[i]}" ]; then i=$((i + 1)); continue; fi
            if [ "$first" = 1 ] && [ "${ST_A[i]}" = 1 ]; then la=1; i=$((i + 1)); continue; fi
            if [ "$first" = 1 ] && [ "${ST_G[i]}" = 1 ] && [ "$sub" = 0 ] && [ "${ST_Q[i]}" = 0 ] && _agy_subscript_asg "${ST_W[i]}"; then
                la=0 d7=1 i=$((i + 1))
                continue
            fi
            la=0
            w=${ST_LW[i]}
            if [ "$first" = 1 ]; then
                first=0
                if [ "${ST_Q[i]}" = 1 ] && [[ ${ST_W[i]} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then _AGY_QH=${#sw[@]}; fi
                case "${w##*/}" in
                    bash|sh|zsh|dash|ksh) shellc=1 ;;
                    eval|xargs|ssh|sudo|env|timeout|nohup|nice|watch|time|command|exec|setsid|stdbuf|flock) nested=1 ;;
                esac
            elif [ "$shellc" = 1 ]; then
                case "$w" in
                    -[!-]*c*) nested=1 ;;
                    -*) ;;
                    *) case "$prevw" in -o|+o|-O|+O|--rcfile|--init-file) ;; *) [ "$nested" = 1 ] || shellc=0 ;; esac ;;
                esac
            fi
            prevw=$w
            if [ "$nested" = 1 ] && _agy_text_writes "$w"; then return 0; fi
            if [ "${ST_X[i]}" = 1 ] || [ "${ST_G[i]}" = 1 ]; then w=$w$'\001'; fi
            sw[${#sw[@]}]=$w
            i=$((i + 1))
        done
        sep=${ST_SEP[s]-}
        opener=0 closer=0
        case "$sep" in
            \$\(|\<\(|\>\() opener=1 ;;
            '`') if [ "$bt" = 1 ]; then closer=1; else opener=1; fi ;;
            ')') [ "$d" -gt 0 ] && closer=1 ;;
        esac
        if [ "$opener" = 1 ]; then
            [ "$sep" != '`' ] || bt=1
            fo=0 gst=0
            if [ "$first" = 1 ] && [ "$la" = 1 ] && [ "$d7" = 0 ]; then
                fo=1
            else
                sw[${#sw[@]}]=$'$()\001'
            fi
            stw[d]=$(IFS=$'\002'; printf '%s' "${sw[*]}")
            stf[d]="$fo"$'\002'"$nested"$'\002'"$shellc"$'\002'"$d7"$'\002'"$_AGY_QH"$'\002'"$cs"$'\002'"$prevw"
            d=$((d + 1))
            sw=() first=1 la=0 nested=0 shellc=0 prevw='' d7=0 sub=0 _AGY_QH=-1 cs=1
        else
            if [ "${#sw[@]}" -gt 0 ] && _agy_seg_writes "${sw[@]}"; then return 0; fi
            if [ "$closer" = 1 ]; then
                gst=0
            elif [ "$d" = 0 ] && { [ "$gst" != 0 ] || [ "$sep" = '(' ]; } && _agy_group_step; then
                return 0
            fi
            sw=() first=1 la=0 nested=0 shellc=0 prevw='' d7=0 sub=0 _AGY_QH=-1
            case "$sep" in
                '(') if [ "$gst" = 0 ]; then cs=1; else cs=0; fi ;;
                ')') cs=0 ;;
                *) cs=1 ;;
            esac
            if [ "$closer" = 1 ]; then
                d=$((d - 1))
                [ "$sep" != '`' ] || bt=0
                IFS=$'\002' read -r -a sw <<< "${stw[d]}"
                IFS=$'\002' read -r first nested shellc d7 _AGY_QH cs prevw <<< "${stf[d]}"
                sub=1
            fi
        fi
        s=$((s + 1))
    done
    if [ "${#sw[@]}" -gt 0 ] && _agy_seg_writes "${sw[@]}"; then return 0; fi
    _AGY_QH=-1
    while [ "$d" -gt 0 ]; do
        d=$((d - 1))
        sw=()
        IFS=$'\002' read -r -a sw <<< "${stw[d]}"
        if [ "${#sw[@]}" -gt 0 ] && _agy_seg_writes "${sw[@]}"; then return 0; fi
    done
    return 1
}

agy_deny_message() {
    cat >&2 <<EOF
⛔ block-edit-live-settings: refusing $1 on \`$2\` — it can write Antigravity/Gemini
live user configuration (~/.gemini/config/ or \${T3CODE_HOME:-\$HOME/.t3}/userdata/providers/antigravity/),
or it runs an agy plugin/mcp subcommand that does (agy ignores GEMINI_HOME there; only
list, validate and help are read-only).

Reading it with cat, jq, ls, grep or the Read tool stays allowed (except OAuth tokens).

Bypass (single-run, set in the LAUNCHING shell):

    EDIT_LIVE_SETTINGS_OK=1 claude
EOF
}

registry_deny_message() {
    cat >&2 <<EOF
⛔ block-edit-live-settings: refusing $1 on \`$2\` — it can write Claude Code's
session registry, \${CLAUDE_CONFIG_DIR:-\$HOME/.claude}/sessions/.

That directory is Claude Code's own session registry, one file per running
claude process. The chief guards trust the session name written there
(scripts/lib/session-name.sh), and nothing but Claude Code writes it.

Reading it with cat, jq, ls, grep or the Read tool stays allowed.

Bypass (single-run, set in the LAUNCHING shell — a per-call prefix cannot
reach the hook process):

    EDIT_LIVE_SETTINGS_OK=1 claude
EOF
}

check_claude_dir_target() {
    local raw="$1" t real
    case "$raw" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) t="$raw" ;;
        *) t="$cwd/$raw" ;;
    esac
    real=""; real=$(canon "$t") || real=""
    if [ -z "$real" ]; then
        echo "unknown"
        return
    fi
    fence_paths
    if _fence_match "$T3_DIRS" "$real"; then
        echo "deny t3 T3 Code data directory: $real"
        return
    fi
    case "${real##*/}" in
        [.][cC][lL][aA][uU][dD][eE])
            check_target "$real/settings.json"
            return
            ;;
    esac
    check_target "$raw"
}

deny_message() {
    cat >&2 <<EOF
⛔ block-edit-live-settings: refusing $1 on \`$2\` — $3.

This is a LIVE settings file: user-scope (\$HOME/.claude/) or the PRIMARY
checkout's .claude/ — a change there takes effect immediately, unreviewed.

Edit the copy inside a worktree instead and let it ride that worker's PR
through review and merge (it only takes effect after the operator's next
launch):

    cd .claude/worktrees/<your-worker>
    # edit .claude/settings.json there

If this is a heredoc that only MENTIONS a settings path in its body (the
write target is some other file) and its consumer is not a bare \`cat\` or \`tee\`, the
guard cannot tell it from a write: write that file with the
Write tool instead and retry.
$([ "${SHFMT_NOTE:-0}" = 1 ] && echo "shfmt is not on PATH, so the heredoc could not be read as data; install shfmt (a station install goes to a test VM first).")

Bypass (single-run, set in the LAUNCHING shell — a per-call prefix cannot
reach the hook process):

    EDIT_LIVE_SETTINGS_OK=1 claude

Or temporarily comment out the hook stanza in .claude/settings.json.
EOF
}

_foreign_cwd() {
    local here="" dc="" home="" common="" mine=""
    [ "${HIMMEL_ANTIGRAVITY_FOREIGN:-}" = 1 ] && [ -n "${HOME:-}" ] || return 0
    here=$(canon "$cwd") && home=$(canon "$HOME") && [ -n "$here" ] && [ -n "$home" ] || return 0
    case "$home/" in "${here%/}"/*) return 0 ;; esac
    case "$here/" in "$home"/.claude/* | "$home"/.t3/* | "$home"/.gemini/* | "$home"/.agents/*) return 0 ;; esac
    if [ -e "$cwd/.claude" ] || [ -L "$cwd/.claude" ]; then
        dc=$(canon "$cwd/.claude") || return 0
        [ "$dc" = "$here/.claude" ] || return 0
    fi
    common=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0 # swallow-ok: an unread checkout keeps the strict reading
    common=$(canon "$common") || return 0
    _foreign_repo "$common" || return 0
    mine=$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0 # swallow-ok: an unread repo keeps the strict reading
    mine=$(canon "$mine") || return 0
    is_primary_cwd=0
    primary_root_lc=$(dirname "$mine" | tr '[:upper:]' '[:lower:]' | tr -d "\"'")
    own_root_lc=$(printf '%s' "$here" | tr '[:upper:]' '[:lower:]' | tr -d "\"'")
}

resolve_repo_context() {
    is_primary_cwd=0
    primary_root_lc=""
    own_root_lc=""
    home_root_lc=""
    local _d _prev repo_anchor="" raw_git_dir raw_git_common
    local abs_git_dir abs_git_common git_dir_real git_common_real primary_root home_real
    _d="$cwd"; _prev=""
    while [ "$_d" != "$_prev" ]; do
        if [ -e "$_d/.git" ]; then repo_anchor="$_d"; break; fi
        _prev="$_d"
        _d=$(dirname "$_d") || _d="$_prev"
    done
    if [ -n "$repo_anchor" ]; then
        raw_git_dir=$(git -C "$repo_anchor" rev-parse --git-dir 2>/dev/null) || raw_git_dir=""
        raw_git_common=$(git -C "$repo_anchor" rev-parse --git-common-dir 2>/dev/null) || raw_git_common=""
        if [ -n "$raw_git_dir" ] && [ -n "$raw_git_common" ]; then
            case "$raw_git_dir" in
                /*|[A-Za-z]:/*|[A-Za-z]:\\*) abs_git_dir="$raw_git_dir" ;;
                *) abs_git_dir="$repo_anchor/$raw_git_dir" ;;
            esac
            case "$raw_git_common" in
                /*|[A-Za-z]:/*|[A-Za-z]:\\*) abs_git_common="$raw_git_common" ;;
                *) abs_git_common="$repo_anchor/$raw_git_common" ;;
            esac
            git_dir_real=$(canon "$abs_git_dir") || git_dir_real=""
            git_common_real=$(canon "$abs_git_common") || git_common_real=""
            if [ -n "$git_dir_real" ] && [ -n "$git_common_real" ]; then
                [ "$git_dir_real" = "$git_common_real" ] && is_primary_cwd=1
                primary_root=$(dirname "$git_common_real")
                primary_root_lc=$(printf '%s' "$primary_root" | tr '[:upper:]' '[:lower:]' | tr -d "\"'")
                own_root_lc=$(canon "$repo_anchor" | tr '[:upper:]' '[:lower:]' | tr -d "\"'") || own_root_lc=""
            fi
        fi
    fi
    if [ -n "${HOME:-}" ]; then
        home_real=$(canon "$HOME") || home_real=""
        if [ -n "$home_real" ]; then
            home_real="${home_real%/}"
            home_root_lc=$(printf '%s' "$home_real" | tr '[:upper:]' '[:lower:]' | tr -d "\"'")
        fi
    fi
    _foreign_cwd
}

has_traversal_dots() {
    [[ "$1" =~ (^|[^a-z0-9_])\.\.|\.\.([^a-z0-9_]|$) ]]
}

mentions_primary_or_home() {
    local c="$1" c_noquotes
    c_noquotes=$(printf '%s' "$c" | tr -d "\"'")
    if [ "$is_primary_cwd" = "0" ] && [ -n "$own_root_lc" ]; then
        if ! has_traversal_dots "$c_noquotes"; then
            local own_root_pat="$own_root_lc/"
            c_noquotes=${c_noquotes//"$own_root_pat"/}
        fi
    fi
    if [ -n "$primary_root_lc" ]; then
        case "$c_noquotes" in *"$primary_root_lc/.claude"*) return 0 ;; esac
    fi
    if [ -n "$home_root_lc" ]; then
        case "$c_noquotes" in *"$home_root_lc/.claude"*) return 0 ;; esac
    fi
    local out
    # shellcheck disable=SC2016 # literal unexpanded $home/${home} text, not expansion
    out=$(printf '%s' "$c_noquotes" | grep -E '(~[a-z0-9._-]*|\$home|\$\{home([^a-z0-9_}][^}]*)?\}|[)`])/\.claude([^a-z0-9_.-]|$)') || true
    [ -n "$out" ] && return 0
    case "$c_noquotes" in *'../.claude/'*) return 0 ;; esac
    return 1
}

interp_write_api() {
    local LC_ALL=C
    local rw='write_text|write_bytes|\.[[:space:]]*write(r|v|lines)?([[:space:]]*\(|[[:space:]])|writefile|appendfile|createwritestream|copyfile|cpsync|renamesync|symlink|hardlink|syswrite|json[[:space:]]*\.[[:space:]]*dump[[:space:]]*\(|shutil[[:space:]]*\.|fileutils[[:space:]]*\.|io[[:space:]]*\.[[:space:]]*write|os[[:space:]]*\.[[:space:]]*(replace|rename|link)|\.[[:space:]]*rename([[:space:]]*\(|[[:space:]])|\.[[:space:]]*touch[[:space:]]*\(|o_(wronly|rdwr|creat|trunc|append)|(open|fileio|fdopen|new|zipfile)(sync)?[[:space:]]*\((.*,)?[[:space:]]*(mode[[:space:]]*=[[:space:]]*)?['\''"][rbt]*[wax+][rbt+]*['\''"]|open[[:space:]]*\(?[^;]*['\''"](\+?>|\+<)|os[[:space:]]*\.[[:space:]]*(f?truncate|remove|unlink|rmdir|[lf]?chmod|l?chown|mkdir|makedirs|mknod|mkfifo)|\.[[:space:]]*(unlink|rmdir|[lf]?chmod|l?chown|mkdir|makedirs|f?truncate|rm|cp|link|mknod)(sync)?[[:space:]]*\(|\.[[:space:]]*replace[[:space:]]*\(([^,()]|\(([^()]|\(([^()]|\([^()]*\))*\))*\))*\)|(file|dir|pathname)[[:space:]]*\.[[:space:]]*(delete|unlink|truncate|l?chmod|l?chown|rename|mkfifo|mkdir|rmdir)|(f?truncate|unlink|rm|rmdir|link|[lf]?chmod|l?chown|mkdir|cp|write|writev)sync|(^|[^a-z0-9_.])(unlink|f?truncate|rename|chmod|chown|rmdir|mkdir|rm|cp|link|symlink|copy|move|rmtree|remove_tree|make_path|mkpath)[[:space:]]*\(|(^|[^a-z0-9_.])(unlink|f?truncate|rename)[[:space:]]+[$'\''"]|(^|[^a-z0-9_.])chmod[[:space:]]+[0-7]+[[:space:]]*,|file[[:space:]]*\.[[:space:]]*(open|new)[[:space:]]+[^;]*,[[:space:]]*['\''"][rbt]*[wax+]|inplace[[:space:]]*=[[:space:]]*(true|1)|\$\^i[[:space:]]*=|copy_stream|binwrite|::(wronly|rdwr|creat|trunc|append)|deno[[:space:]]*\.[[:space:]]*(write[a-z]*|remove|f?truncate|rename|copyfile|create|symlink|link|chmod|chown|mkdir)'
    [[ $1 =~ $rw ]]
}

interp_home_write() {
    local LC_ALL=C
    # shellcheck disable=SC2016 # literal `$` text in the home-API pattern
    local ri='(^|[^a-z0-9_.-])(python[0-9.]*|pypy[0-9.]*|node|nodejs|bun|deno|perl[0-9.]*|ruby[0-9.]*)([^a-z0-9_.-]|$)' \
        rh='expanduser[[:space:]]*\(|expandvars[[:space:]]*\(|expand_path[[:space:]]*\(|homedir[[:space:]]*\(|(path|dir)[[:space:]]*\.[[:space:]]*home([^a-z0-9_]|$)|env[[:space:]]*\.[[:space:]]*home([^a-z0-9_]|$)|(environ|env|getenv)([[:space:]]*\.[[:space:]]*(get|fetch))?[[:space:]]*[[({][[:space:]]*['\''"]?home['\''"]?[[:space:]]*[])},]'
    local t bc=$'\\\r\n' bn=$'\\\n'
    t=${1//"$bc"/}
    t=${t//"$bn"/}
    [[ $t =~ $ri ]] || return 1
    [[ $t =~ $rh ]] || return 1
    interp_write_api "$t" || return 1
    interp_literal_blank "$t" || return 0
    [[ $_ILB_T =~ $rh ]]
}

interp_dyn_api() {
    local LC_ALL=C
    local dyn='eval|exec|compile|getattr|setattr|__import__|importlib|__builtins__|function[[:space:]]*\(|require[[:space:]]*\(|import[[:space:]]*\(|subprocess|system|popen|spawn|child_process|fork|runpy|pickle|marshal|ctypes|runin'
    [[ $1 =~ $dyn ]]
}

interp_literal_blank() {
    local LC_ALL=C k=0 w b out=''
    local rint='^(python[0-9.]*|pypy[0-9.]*|node|nodejs|bun|deno|perl[0-9.]*|ruby[0-9.]*)$'
    [ "$TOK" = 1 ] || return 1
    interp_dyn_api "$1" && return 1
    while [ "$k" -lt "$ST_N" ]; do
        w=${ST_LW[k]}
        if [[ ${w##*/} =~ $rint ]]; then
            case "${w##*/}" in perl* | ruby*) return 1 ;; esac
            b=$((k + 2))
            [ "$b" -lt "$ST_N" ] && [ "${ST_S[b]}" = "${ST_S[k]}" ] || return 1
            case "${ST_LW[k + 1]}" in -c | -e | -p | --eval | --print) ;; *) return 1 ;; esac
            [ "${ST_X[b]}" = 0 ] && [ "${ST_G[b]}" = 0 ] && [ -z "${ST_RO[b]}${ST_RO[k + 1]}" ] || return 1
            _ilb_body "${ST_LW[b]}" || return 1
            out="$out $w ${ST_LW[k + 1]} $_ILB_B"
            k=$((b + 1))
            continue
        fi
        out="$out $w"
        k=$((k + 1))
    done
    _ILB_T=$out
}

_ilb_body() {
    local s=$1 i=0 n=${#1} c q='' lit='' o='' pv='' cl=0
    case "$s" in *"'''"* | *'"""'* | *'`'* | *\\*) return 1 ;; esac
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        i=$((i + 1))
        if [ -n "$q" ]; then
            if [ "$c" != "$q" ]; then
                case "$c" in $'\n' | $'\r') return 1 ;; esac
                lit=$lit$c
                continue
            fi
            case "$lit" in home | *[\$@\{]*) o=$o$q$lit$q ;; *) o=$o$q${lit//?/ }$q ;; esac
            q='' cl=1 pv=$c
            continue
        fi
        case "$c" in
            ' ' | $'\t' | $'\n' | $'\r') o=$o$c; continue ;;
            '#' | '/' | '%' | '?') return 1 ;;
        esac
        if [ "$cl" = 1 ]; then
            case "$c" in ')' | ']' | '}' | ',' | ';' | ':' | '+' | '.') ;; *) return 1 ;; esac
            cl=0
        fi
        case "$c" in
            "'" | '"')
                case "$pv" in '' | '(' | '[' | '{' | ',' | '=' | ':' | '+' | ';') ;; *) return 1 ;; esac
                q=$c lit=''
                ;;
            *) o=$o$c pv=$c ;;
        esac
    done
    [ -z "$q" ] || return 1
    _ILB_B=$o
}

python_heredoc_readonly() {
    _py_heredoc_body "$1" && _py_body_readonly "$_PYH_BODY" 0
}

_plain_dir_no_symlink() {
    local p=$1 pre="" part
    [ -d "$p" ] || return 1
    p=${p#/}
    while [ -n "$p" ]; do
        part=${p%%/*}
        pre="$pre/$part"
        [ -L "$pre" ] && return 1
        case "$p" in */*) p=${p#*/} ;; *) p="" ;; esac
    done
    return 0
}

python_heredoc_scratch_write() {
    local c=$1 rcd rc2=0
    local h
    _PYH_CD_SCRATCH=0
    rcd="^cd[[:space:]]+([^[:space:]]+)[[:space:]]*&&[[:space:]]*(python.*)\$"
    if [[ $c =~ $rcd ]]; then
        local cdp=${BASH_REMATCH[1]}
        local rest=${BASH_REMATCH[2]}
        case "$cdp" in \~/*) cdp="${HOME:-}/${cdp#\~/}" ;; esac
        case "$cdp" in *..* | *[!A-Za-z0-9_./-]* | */./* | *//*) ;; *)
            h="${HOME:-}"
            if [ -n "$h" ]; then
                case "$cdp" in
                    "$h"/himmel_tmp/[A-Za-z0-9_]*)
                        _plain_dir_no_symlink "$cdp" && { _PYH_CD_SCRATCH=1; _PYH_CD_DIR=$cdp; c=$rest; }
                        ;;
                esac
            fi
            ;;
        esac
    fi
    _py_heredoc_body "$c" && _py_body_readonly "$_PYH_BODY" 1 || rc2=1
    _PYH_CD_SCRATCH=0
    return "$rc2"
}

_ansi_words_inert() {
    local LC_ALL=C had_noglob=0 w lw rest ok=1 seen=0
    rest=${1//\\t/}
    rest=${rest//\\n/}
    rest=${rest//\\r/}
    case "$rest" in *\\*) return 1 ;; esac
    case $- in *f*) had_noglob=1 ;; esac
    set -f
    for w in $1; do
        case "$w" in *"\$'"*) seen=1 ;; *) continue ;; esac
        lw=$(printf '%s' "$w" | tr -d "\"'\$" | tr '[:upper:]' '[:lower:]')
        case "$lw" in *settings* | *claude*) ok=0; break ;; esac
    done
    if [ "$had_noglob" = 1 ]; then set -f; else set +f; fi
    [ "$ok" = 1 ] && [ "$seen" = 1 ]
}

_ansi_only_pattern_ends() (
    local LC_ALL=C m=$'\002' q="'" a b t r w rest n have=0 k=0 s=0 sg=-1 st='' next='' pat=0 piped=0 hit
    a="\$$q" b="$m$q"
    case "$1" in *"$m"*) return 1 ;; esac
    r=${1//"$a"/}
    n=$(( (${#1} - ${#r}) / 2 ))
    t=${1//"$a"/$b}
    st_tokenize "$t" && [ "$ST_ANSIC$ST_HEREDOC$ST_SUBST" = 000 ] || return 1
    while [ "$s" -lt "$ST_NSEG" ]; do
        case "${ST_SEP[s]}" in ';' | '&&' | '||' | '|' | nl | '') ;; *) return 1 ;; esac
        s=$((s + 1))
    done
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_S[k]}" != "$sg" ]; then
            piped=0 s=$sg
            while [ "$s" -lt "${ST_S[k]}" ]; do
                [ "$s" -lt 0 ] || [ "${ST_SEP[s]}" != '|' ] || piped=1
                s=$((s + 1))
            done
            sg=${ST_S[k]} st=start next='' pat=0
        fi
        w=${ST_W[k]} hit=0
        if [ -n "${ST_RO[k]}" ]; then
            case "${ST_RO[k]}:$w" in
                '<:'* | [0-9]'<:'* | '<<<:'* | *:/dev/null | *'>&:'[12]) ;;
                *) return 1 ;;
            esac
        else
            case "$st" in
                start)
                    case "$piped:$w" in
                        *:grep | *:egrep | *:fgrep | *:rg) st=args ;;
                        *:nice) st='nice' ;;
                        0:git) st=git ;;
                        0:* | 1:head | 1:tail | 1:wc | 1:cat) st=no ;;
                        *) return 1 ;;
                    esac ;;
                nice) if [ "$w" = -n ]; then st=niceval; elif [ "$piped" = 0 ]; then st=no; else return 1; fi ;;
                niceval) st=start ;;
                git) if [ "$w" = grep ]; then st=args; else st=no; fi ;;
                args)
                    case "$next:$w" in
                        pat:*) hit=1 next='' ;;
                        val:*) next='' ;;
                        :--pre* | :--hostname-bin* | :--op* | :-O* | :-[!-]*O*) return 1 ;;
                        :-e | :--regexp | :-[!-]*e) next=pat pat=1 ;;
                        :--regexp=*) hit=1 pat=1 ;;
                        :-f) next='val' pat=1 ;;
                        :-m | :-A | :-B | :-C | :-g | :-t | :--glob | :--iglob | :--type) next='val' ;;
                        :-*) ;;
                        *) if [ "$pat" = 0 ]; then hit=1 pat=1; fi ;;
                    esac ;;
            esac
        fi
        if [ -z "${ST_RO[k]}" ] && [ "$hit" = 1 ] && [ "${ST_X[k]}" = 0 ]; then
            rest=${w%"$m"}
            case "$rest" in
                "$w" | *"$m"*) ;;
                *) have=$((have + 1)) ;;
            esac
        fi
        k=$((k + 1))
    done
    [ "$n" -gt 0 ] && [ "$have" = "$n" ]
)

_py_heredoc_body() {
    local LC_ALL=C nl=$'\n' c=$1 first rest last body delim
    local rfirst='^(python[0-9.]*)([[:space:]]+-[IBuEsSOq]+)*([[:space:]]+-)?[[:space:]]*<<[[:space:]]*(\x27([A-Za-z_][A-Za-z0-9_]*)\x27|"([A-Za-z_][A-Za-z0-9_]*)")[[:space:]]*$'
    rfirst=${rfirst//\\x27/\'}
    [ "$tool_name" = Bash ] || return 1
    while [ "${c: -1}" = "$nl" ]; do c=${c%"$nl"}; done
    case "$c" in *"$nl"*) ;; *) return 1 ;; esac
    first=${c%%"$nl"*}
    rest=${c#*"$nl"}
    [[ $first =~ $rfirst ]] || return 1
    delim=${BASH_REMATCH[5]}${BASH_REMATCH[6]}
    last=${rest##*"$nl"}
    [ "$last" = "$delim" ] || return 1
    case "$rest" in *"$nl"*) body=${rest%"$nl$last"} ;; *) body='' ;; esac
    [ "${#body}" -le 20000 ] || return 1
    case "$nl$body$nl" in *"$nl$delim$nl"*) return 1 ;; esac
    _PYH_BODY=$body
}

_py_body_readonly() {
    local LC_ALL=C nl=$'\n' body=$1 mode=$2 ob bl b b2 lit words w ralias wp wm
    local rextra='filehandler|zipfile|tarfile|sqlite3|shelve|dbm|fileinput|mmap|logging|tempfile|builtins|operator|functools|contextlib|globals|locals|vars|__dict__|__class__|__subclasses__|__getattribute__|__getitem__|modules|methodcaller|attrgetter|redirect_|shutil|fileio|gzip|bz2|lzma|urlretrieve|dump[[:space:]]*\(|stream[[:space:]]*=|std(out|err)[[:space:]]*=([^=]|$)' \
        rfrom='(^|[;[:space:]])from[[:space:]]+[a-z0-9_.]+[[:space:]]+import' \
        rbareopen='(^|[^a-z0-9_])open($|[^a-z0-9_])' \
        rdotopen='\.[[:space:]]*open' \
        ropen='open[[:space:]]*\([^(),*]*(\([^()]*\)[^(),]*)*(,[[:space:]]*[\x27"][rbt]+[\x27"][[:space:]]*)?(,[[:space:]]*encoding[[:space:]]*=[[:space:]]*[\x27"][a-z0-9_-]+[\x27"][[:space:]]*)?\)' \
        rwopen='open[[:space:]]*\([[:space:]]*[\x27"]([^\x27"]*)[\x27"][[:space:]]*,[[:space:]]*[\x27"][wa][bt]?[\x27"][[:space:]]*\)'
    ropen=${ropen//\\x27/\'}
    rwopen=${rwopen//\\x27/\'}
    ralias="(^|[;[:space:]])import[[:space:]][^;$nl]*[[:space:]]as[[:space:]]"
    local rnonascii=$'[^\t\n -~]'
    [[ $body =~ $rnonascii ]] && return 1
    ob=$body
    if [ "$mode" = 1 ]; then
        if [ "${_PYH_CD_SCRATCH:-0}" = 1 ]; then
            local rvopen='open[[:space:]]*\([[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*,[[:space:]]*[\x27"][wa][bt]?[\x27"][[:space:]]*\)' vn vm vc ra va
            local -a vnames=() vassigns=()
            local vi chk rvread rvword
            rvopen=${rvopen//\\x27/\'}
            while [[ $ob =~ $rvopen ]]; do
                vm=${BASH_REMATCH[0]}
                vn=${BASH_REMATCH[1]}
                ra="(^|$nl|;)[[:space:]]*${vn}[[:space:]]*=[[:space:]]*[\x27\"]([A-Za-z0-9_][A-Za-z0-9_.-]*)[\x27\"][[:space:]]*($nl|;|\$)"
                ra=${ra//\\x27/\'}
                [[ $ob =~ $ra ]] || return 1
                va=${BASH_REMATCH[0]}
                vc=${BASH_REMATCH[2]}
                vnames+=("$vn")
                vassigns+=("$va")
                ob=${ob/"$vm"/"open('$vc','w')"}
            done
            vi=0
            while [ "$vi" -lt "${#vnames[@]}" ]; do
                vn=${vnames[$vi]}
                chk=${ob/"${vassigns[$vi]}"/ }
                rvread="open[[:space:]]*\([[:space:]]*${vn}[[:space:]]*(,[^()]*)?\)"
                while [[ $chk =~ $rvread ]]; do chk=${chk/"${BASH_REMATCH[0]}"/ x }; done
                chk=$(printf '%s' "$chk" | sed -E "s/'[^']*'|\"[^\"]*\"/S/g") || return 1
                rvword="(^|[^A-Za-z0-9_])${vn}([^A-Za-z0-9_]|\$)"
                [[ $chk =~ $rvword ]] && return 1
                vi=$((vi + 1))
            done
        fi
        while [[ $ob =~ $rwopen ]]; do
            wm=${BASH_REMATCH[0]}
            wp=${BASH_REMATCH[1]}
            if [ "${_PYH_CD_SCRATCH:-0}" = 1 ]; then
                case "$wp" in
                    [A-Za-z0-9_]*)
                        case "$wp" in */* | *..* | *.[Cc][Ll][Aa][Uu][Dd][Ee]* | *[!A-Za-z0-9_.-]*) return 1 ;; esac
                        [ -L "${_PYH_CD_DIR:-/nonexistent}/$wp" ] && return 1
                        ob=${ob/"$wm"/ x }
                        continue
                        ;;
                esac
            fi
            case "$wp" in /tmp/* | /var/tmp/*) ;; *) return 1 ;; esac
            case "$wp" in *..* | *.[Cc][Ll][Aa][Uu][Dd][Ee]* | *'$'* | *'%'* | *'{'* | *\\*) return 1 ;; esac
            wp=$(canon "$wp") || return 1
            case "$wp" in /tmp/* | /var/tmp/* | /private/tmp/* | /private/var/tmp/*) ;; *) return 1 ;; esac
            case "$wp" in *.[Cc][Ll][Aa][Uu][Dd][Ee]*) return 1 ;; esac
            fence_paths
            _fence_match "$PROF_T3" "$wp" under && return 1
            _fence_match "$T3_FILES" "$wp" && return 1
            _fence_match "$T3_DIRS" "$wp" && return 1
            _fence_match "$REG_DIRS" "$wp" under && return 1
            _fence_match "$AGY_DIRS" "$wp" under && return 1
            _fence_match "$HRN_DIRS" "$wp" under && return 1
            ob=${ob/"$wm"/ x }
        done
        ob=$(printf '%s' "$ob" | sed -E 's/\.[[:space:]]*write(lines)?[[:space:]]*\(/.append(/g')
    fi
    bl=$(printf '%s' "$ob" | tr '[:upper:]' '[:lower:]')
    interp_write_api "$bl" && return 1
    interp_dyn_api "$bl" && return 1
    [[ $bl =~ $rextra ]] && return 1
    [[ $bl =~ $ralias ]] && return 1
    [[ $bl =~ $rdotopen ]] && return 1
    b=$(printf '%s\n' "$bl" | sed -E \
        -e '/^[[:space:]]*import[[:space:]]+(json|os|sys|re|pathlib|collections|itertools|datetime)([[:space:]]*,[[:space:]]*(json|os|sys|re|pathlib|collections|itertools|datetime))*[[:space:]]*$/d' \
        -e 's/(^|;)[[:space:]]*import[[:space:]]+(json|os|sys|re|pathlib|collections|itertools|datetime)([[:space:]]*,[[:space:]]*(json|os|sys|re|pathlib|collections|itertools|datetime))*[[:space:]]*(;|$)/\1 \5/g' \
        -e 's/(^|[;[:space:]])from[[:space:]]+(pathlib|json|collections|itertools|datetime|re|sys|os\.path)[[:space:]]+import[[:space:]]+[a-z0-9_, ]+/ /g' \
        -e 's/(^|[^a-z0-9_.])os\.(path|environ|getenv|getcwd|listdir|stat|sep|walk|scandir|fspath)([^a-z0-9_]|$)/\1 \3/g' \
        -e 's/(^|[^a-z0-9_.])os\.(path|environ|getenv|getcwd|listdir|stat|sep|walk|scandir|fspath)([^a-z0-9_]|$)/\1 \3/g')
    [[ $b =~ $rfrom ]] && return 1
    case "$b" in *\\* | *'#'* | *"'''"* | *'"""'* | *'`'*) return 1 ;; esac
    lit=$(printf '%s\n' "$b" | sed -E -e "s/'[^']*'|\"[^\"]*\"/0/g") || return 1
    case "$lit" in *\'* | *\"*) return 1 ;; esac
    wp=${b//replace/}
    wm=${lit//replace/}
    [ $((${#b} - ${#wp})) -eq $((${#lit} - ${#wm})) ] || return 1
    b=$(printf '%s\n' "$b" | sed -E "s/\.[[:space:]]*replace[[:space:]]*\([[:space:]]*('[^']*'|\"[^\"]*\")[[:space:]]*,[[:space:]]*('[^']*'|\"[^\"]*\")[[:space:]]*\)/.x/g") || return 1
    b2=$b
    while [[ $b2 =~ $ropen ]]; do b2=${b2/"${BASH_REMATCH[0]}"/ }; done
    [[ $b2 =~ open[[:space:]]*\( ]] && return 1
    [[ $b2 =~ $rbareopen ]] && return 1
    lit=$(printf '%s\n' "$b" | sed -E -e "s/'[^']*'|\"[^\"]*\"/0/g")
    case "$lit" in *\'* | *\"*) return 1 ;; esac
    words=$(printf '%s' "$lit" | tr -c 'a-z0-9_' '\n')
    while IFS= read -r w; do
        case "$w" in '' | [0-9]*) continue ;; esac
        case "$w" in
            import | as | with | for | in | if | else | elif | not | and | or | is | none | true | false | try | except | finally | pass) ;;
            print | len | sorted | sum | min | max | any | all | list | dict | set | tuple | str | int | float | bool | range | enumerate | zip | reversed | isinstance | open) ;;
            json | pathlib | collections | itertools | datetime | path | load | loads | dumps | get | keys | values | items | read | read_text | readlines | splitlines) ;;
            strip | rstrip | lstrip | find | split | join | startswith | endswith | lower | upper | expanduser | home | joinpath | exists | isfile | isdir | basename | dirname | format | append | sort | index | count) ;;
            d | data | f | k | v | x | i | j | n | e | s | t | p | h | cfg | conf | config | settings | hooks | line | lines | text | name | names | key | val | value | result | item) ;;
            w | watch | hits | hit | sys | stdin | argv | out | rows | row | res | ok | pr | prs) ;;
            *) return 1 ;;
        esac
    done <<< "$words"
    return 0
}

is_readonly_allowlisted() {
    local c="$1" first second
    # shellcheck disable=SC2016 # literal metacharacter text, not expansion
    case "$c" in
        *';'*|*'&'*|*'|'*|*'`'*|*'$('*|*'<('*|*'>'*) return 1 ;;
    esac
    if [ "$tool_name" = Bash ]; then
        [[ $c =~ (^|[^a-z0-9_.-])tee($|[^a-z0-9_./-]) ]] && return 1
    else
        [[ $c =~ (^|[^a-z0-9_])tee($|[^a-z0-9_]) ]] && return 1
    fi
    first=$(printf '%s' "$c" | awk '{print $1}')
    case "$first" in
        rg)
            local _rg=${c//[\'\"\\]/}
            case "$c" in *'$'*|*'*'*|*'?'*|*'['*|*'{'*) return 1 ;; esac
            [[ $_rg =~ [[:space:]]--pre(-glob)?($|[[:space:]=]) ]] && return 1
            return 0
            ;;
        cat|head|tail|grep|diff|wc) return 0 ;;
        ls) [ "$_RO_LS" = 1 ] && return 0; return 1 ;;
        less)
            case "$c" in *' -o'*|*'--log-file'*) return 1 ;; esac
            return 0
            ;;
        jq)
            case "$c" in *' -i'*|*'--in-place'*) return 1 ;; esac
            return 0
            ;;
        git)
            second=$(printf '%s' "$c" | awk '{print $2}')
            case "$second" in diff|show|log|status|blame) ;; *) return 1 ;; esac
            case "$c" in *'--output'*) return 1 ;; esac
            return 0
            ;;
        *) return 1 ;;
    esac
}

TOK=0
TOK_ANSIC=0
_RO_LS=0

_tok_verb_write() {
    local kind=$1 re=$2 s k j sg arg matched=0 gre='(^|[^a-z0-9_])git([^a-z0-9_]|$)'
    local -a segtxt segm found
    [ "$TOK" = 1 ] || return 0
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        sg=${ST_S[k]}
        segtxt[sg]="${segtxt[sg]:-} ${ST_LW[k]}"
        k=$((k + 1))
    done
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        segm[s]=0
        if [[ ${segtxt[s]:-} =~ $re ]]; then
            matched=1
            segm[s]=1
            if [ "$kind" = checkout ] && [[ ${segtxt[s]:-} =~ $gre ]] \
                && ! _tok_ro_git_seg "$s"; then return 0; fi
        fi
        s=$((s + 1))
    done
    [ "$matched" = 1 ] || return 0
    [ "$kind" != checkout ] || return 1
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        sg=${ST_S[k]}
        if [ "${segm[sg]}" = 1 ] && [ -z "${ST_RO[k]}" ]; then
            case "$kind:${ST_LW[k]##*/}" in
                tar:tar|tar:gtar|tar:bsdtar|unzip:unzip)
                    found[sg]=1
                    arg='' j=$((k + 1))
                    while [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ]; do
                        if [ -z "${ST_RO[j]}" ]; then arg=x${ST_W[j]}; break; fi
                        j=$((j + 1))
                    done
                    [ -n "$arg" ] || return 0
                    case "$kind:${arg#x}" in
                        tar:-c*|tar:-t*|tar:--create|tar:--list|tar:[ct]*) ;;
                        unzip:-l*|unzip:-t*|unzip:-v*) ;;
                        *) return 0 ;;
                    esac
                    ;;
            esac
        fi
        k=$((k + 1))
    done
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        if [ "${segm[s]}" = 1 ] && [ "${found[s]:-0}" != 1 ]; then return 0; fi
        s=$((s + 1))
    done
    return 1
}

_tok_ro_git_seg() {
    local sg=$1 k=0 seen=0 st=0 lw
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_S[k]}" = "$sg" ] && [ -z "${ST_RO[k]}" ]; then
            lw=${ST_LW[k]}
            [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] || return 1
            case "$lw" in --output*) return 1 ;; esac
            [ "${lw##*/}" != git ] || seen=$((seen + 1))
            case "$st" in
                0) [ "$lw" = git ] || return 1; st=1 ;;
                1) case "${ST_W[k]}" in -C) st=2 ;; diff|show|log|status|blame|grep) st=3 ;; *) return 1 ;; esac ;;
                2) st=1 ;;
            esac
        fi
        k=$((k + 1))
    done
    [ "$st" = 3 ] && [ "$seen" = 1 ]
}

_tok_ln_write() {
    local re=$1 k w hit=0
    [ "$TOK" = 1 ] || return 0
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        w=${ST_LW[k]}
        if [[ $w =~ $re ]]; then
            hit=1
            [[ $w =~ ^-[a-z0-9]+$ ]] || return 0
            [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] && [ -z "${ST_RO[k]}" ] || return 0
        fi
        k=$((k + 1))
    done
    [ "$hit" = 1 ] || return 0
    return 1
}

_tok_part_write() {
    local re=$1 k w comp hit=0
    local -a parts
    [ "$TOK" = 1 ] || return 0
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        w=${ST_LW[k]}
        if [[ $w =~ $re ]]; then
            hit=1
            [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] && [ -z "${ST_RO[k]}" ] || return 0
            case "$w" in *=*) return 0 ;; esac
            IFS=/ read -r -a parts <<< "$w"
            for comp in "${parts[@]}"; do
                case "$comp" in cp|mv|install|rsync|dd|tee|truncate) return 0 ;; esac
            done
        fi
        k=$((k + 1))
    done
    [ "$hit" = 1 ] || return 0
    return 1
}

_unjudged_cmd_word() {
    case "$1" in '['|'[['|test) return 1 ;; esac
    [ "$2" = 0 ] && [ "$3" = 0 ] || return 0
    case "$1" in
        -*) return 0 ;;
        */*)
            case "${1%/*}" in
                /bin|/usr/bin|/usr/local/bin|/opt/homebrew/bin)
                    case "${1##*/}" in
                        cat|head|tail|grep|rg|diff|wc|ls|less|jq|git) return 1 ;;
                    esac
                    ;;
            esac
            return 0
            ;;
    esac
    return 1
}

_wrapper_opt_arg() {
    local o=$2 i=1 ch
    case "$o" in
        --*|-?) ;;
        -*)
            while [ "$i" -lt "${#o}" ]; do
                ch=${o:i:1}
                i=$((i + 1))
                if _wrapper_opt_arg "$1" "-$ch"; then
                    [ "$i" = "${#o}" ] && return 0
                    return 1
                fi
            done
            return 1
            ;;
    esac
    case "$1:$2" in
        env:--*=*) return 1 ;;
        env:--?*)
            local p=${2#--} L cnt=0 full=''
            for L in ignore-environment null unset chdir split-string argv0 debug \
                default-signal ignore-signal block-signal list-signal-handling help version; do
                if [ "$L" = "$p" ]; then cnt=1 full=$L; break; fi
                case "$L" in "$p"*) cnt=$((cnt + 1)) full=$L ;; esac
            done
            [ "$cnt" = 1 ] || return 1
            case "$full" in unset | chdir | split-string | argv0) return 0 ;; esac
            return 1
            ;;
    esac
    case "$1:$2" in
        sudo:-u|sudo:-g|sudo:-h|sudo:-p|sudo:-c|sudo:-d|sudo:-r|sudo:-t|sudo:-a \
        |sudo:--user|sudo:--group|sudo:--host|sudo:--prompt|sudo:--close-from \
        |sudo:--chdir|sudo:--role|sudo:--type|sudo:--other-user \
        |sudo:--command-timeout|sudo:--chroot|sudo:--auth-type|sudo:--login-class \
        |doas:-u|doas:-c \
        |env:-u|env:-c|env:-s|env:-a \
        |timeout:-s|timeout:-k|timeout:--signal|timeout:--kill-after \
        |nice:-n|nice:--adjustment \
        |ionice:-c|ionice:-n|ionice:-p|ionice:-u|ionice:--class|ionice:--classdata \
        |stdbuf:-i|stdbuf:-o|stdbuf:-e \
        |xargs:-i|xargs:-l|xargs:-n|xargs:-p|xargs:-s|xargs:-d|xargs:-e|xargs:-a \
        |xargs:--arg-file|xargs:--delimiter|xargs:--max-args|xargs:--max-procs \
        |xargs:--max-chars|xargs:--max-lines|xargs:--process-slot-var \
        |exec:-a|time:-f|time:-o|time:--format|time:--output|taskset:-c|chrt:-p)
            return 0 ;;
    esac
    return 1
}

_wrapper_npos() {
    case "$wname" in timeout|taskset) wpos=1 ;; *) wpos=0 ;; esac
}

_wrapper_pos() {
    [ "$oparg" = 1 ] && return 0
    case "$1" in
        -*) ;;
        *) [ "$wpos" -gt 0 ] && wpos=$((wpos - 1)) oparg=1 ;;
    esac
    case "$1" in [0-9]*) oparg=1 ;; esac
    return 0
}

_wrapper_pos_opt() {
    [ "$wname" = taskset ] || return 0
    case "$1" in
        --cpu-list*|-c*|-[!-]*c*) wpos=0 ;;
    esac
    return 0
}

_uj_dir_itself() {
    local r
    mentions_dot_claude_dir_dest "$1" || return 1
    has_traversal_dots "$1" && return 0
    r=${1##*.claude}
    case "$r" in
        *[!/.]*) ;;
        *) return 0 ;;
    esac
    case "$r" in
        /*) ;;
        *) return 0 ;;
    esac
    case "$r" in
        *[*?[\{\$\`\(]*) return 0 ;;
    esac
    return 1
}

_uj_dest() {
    UJ_DEST[${#UJ_DEST[@]}]=$1
    _uj_dir_itself "$2"
}

_uj_tok_dests() {
    local k=$1 sc=$2 sg=${ST_S[$1]} w=$1 hit=1 lw rem
    [ "$sc" != 1 ] || [ "${UJ_SC_DONE:-0}" != 1 ] || return 1
    while [ "$w" -gt 0 ] && [ "${ST_S[w-1]}" = "$sg" ]; do w=$((w - 1)); done
    while [ "$w" -lt "$ST_N" ]; do
        [ "$sc" = 1 ] || [ "${ST_S[w]}" -le "$sg" ] || break
        if [ "${ST_S[w]}" = "$sg" ] || { [ "$sc" = 1 ] && [ "${ST_S[w]}" -gt "$sg" ]; }; then
            lw=${ST_LW[w]}
            if [ -n "${ST_RO[w]}" ]; then
                case "${ST_RO[w]}" in *'>'*) _uj_dest "${ST_W[w]}" "$lw" && hit=0 ;; esac
            elif [ "$w" -le "$k" ]; then
                :
            elif [ "$sc" = 1 ]; then
                _uj_dest "${ST_W[w]}" "$lw" && hit=0
            else
                case "$lw" in
                    -*=*) _uj_dest "${ST_W[w]#*=}" "${lw#*=}" && hit=0 ;;
                    --*) ;;
                    -*t?*)
                        rem=${lw#-*t}
                        _uj_dest "${ST_W[w]#-*t}" "$rem" && hit=0
                        ;;
                    -*) ;;
                    *) _uj_dest "${ST_W[w]}" "$lw" && hit=0 ;;
                esac
            fi
        fi
        w=$((w + 1))
    done
    [ "$sc" != 1 ] || UJ_SC_DONE=1
    return "$hit"
}

_uj_text_dests() {
    local skip=$1 all=$2 i=0 n tnext=0 hit=1 lw rem nog=0
    local -a lws nws
    case $- in *f*) nog=1 ;; esac
    set -f
    # shellcheck disable=SC2206 # split into words, globbing off
    lws=($3)
    # shellcheck disable=SC2206
    nws=($4)
    [ "$nog" = 1 ] || set +f
    n=${#lws[@]}
    [ "${#nws[@]}" = "$n" ] || nws=(${lws[@]+"${lws[@]}"})
    while [ "$i" -lt "$n" ]; do
        lw=${lws[i]}
        if [ "$tnext" = 1 ]; then
            tnext=0
            _uj_dest "${nws[i]}" "$lw" && hit=0
            if [ "$all" = 1 ]; then
                case "$lw" in
                    *'>'*)
                        rem=${lw##*>}
                        if [ -z "$rem" ]; then tnext=1
                        else _uj_dest "${nws[i]##*>}" "$rem" && hit=0
                        fi
                        ;;
                esac
            fi
        else
            case "$lw" in
                *'>'*)
                    rem=${lw##*>}
                    if [ -z "$rem" ]; then tnext=1
                    else _uj_dest "${nws[i]##*>}" "$rem" && hit=0
                    fi
                    ;;
                *)
                    if [ "$i" -lt "$skip" ]; then
                        :
                    elif [ "$all" = 1 ]; then
                        _uj_dest "${nws[i]}" "$lw" && hit=0
                    else
                        case "$lw" in
                            -*=*) _uj_dest "${nws[i]#*=}" "${lw#*=}" && hit=0 ;;
                            --*) ;;
                            -*t?*)
                                rem=${lw#-*t}
                                _uj_dest "${nws[i]#-*t}" "$rem" && hit=0
                                ;;
                            -*) ;;
                            *) _uj_dest "${nws[i]}" "$lw" && hit=0 ;;
                        esac
                    fi
                    ;;
            esac
        fi
        i=$((i + 1))
    done
    return "$hit"
}

_tok_unjudged_verb() {
    local k sg cur=-1 done_seg=0 wrapped=0 wname='' oparg=0 wpos=0 txt ntxt w g sc=0 nog=0 i n skip all
    local -a pieces
    UJ_DEST=() UJ_SC_DONE=0
    if [ "$TOK" = 1 ]; then
        k=0
        while [ "$k" -lt "$ST_N" ]; do
            sg=${ST_S[k]}
            if [ "$sg" != "$cur" ]; then cur=$sg done_seg=0 wrapped=0 oparg=0 wpos=0; fi
            g=${ST_G[k]}
            if [ "$done_seg" = 0 ] && [ -z "${ST_RO[k]}" ] && [ "${ST_A[k]}" = 0 ]; then
                if [ "$wrapped" != 0 ]; then
                    _wrapper_pos "${ST_LW[k]}"
                fi
                if [ "$oparg" = 1 ]; then
                    oparg=0
                    if ! _unjudged_cmd_word "${ST_W[k]}" "${ST_X[k]}" "$g"; then
                        k=$((k + 1))
                        continue
                    fi
                fi
                case "${ST_LW[k]}:${ST_Q[k]}:$wrapped" in
                    if:0:0|then:0:0|else:0:0|elif:0:0|do:0:0|while:0:0|until:0:0|'!:0:0'|'{:0:0') ;;
                    --:?:1) wrapped=2 ;;
                    -*:?:1)
                        _wrapper_pos_opt "${ST_LW[k]}"
                        ! _wrapper_opt_arg "$wname" "${ST_LW[k]}" || oparg=1
                        ;;
                    [a-z_]*=*:?:[12]) ;;
                    *)
                        done_seg=1 sc=0
                        [ "${ST_SEP[sg]}" != '(' ] || g=1 sc=1
                        if ! _unjudged_cmd_word "${ST_W[k]}" "${ST_X[k]}" "$g"; then
                            case "${ST_LW[k]}" in
                                env|sudo|doas|xargs|command|builtin|exec|nohup|nice|ionice|timeout|stdbuf|setsid|taskset|chrt|unbuffer|time|noglob|nocorrect)
                                    wrapped=1 wname=${ST_LW[k]} done_seg=0
                                    _wrapper_npos ;;
                            esac
                        else
                            _uj_tok_dests "$k" "$sc" && return 0
                        fi
                        ;;
                esac
            fi
            k=$((k + 1))
        done
        return 1
    fi
    local cw nw nok=1 ua=0
    local -a npieces
    n=0
    while IFS= read -r txt; do
        pieces[n]=$txt
        n=$((n + 1))
    done <<EOF
$(printf '%s\n' "$1" | tr ';&|' '\n')
EOF
    nw=0
    while IFS= read -r txt; do
        npieces[nw]=$txt
        nw=$((nw + 1))
    done <<EOF
$(printf '%s\n' "${2:-$1}" | tr ';&|' '\n')
EOF
    [ "$nw" = "$n" ] || nok=0
    case $- in *f*) nog=1 ;; esac
    i=0
    while [ "$i" -lt "$n" ]; do
        set -f
        # shellcheck disable=SC2086 # split the piece into words, globbing off
        set -- ${pieces[i]}
        [ "$nog" = 1 ] || set +f
        nw=$#
        wrapped=0 oparg=0 wpos=0
        while [ $# -gt 0 ]; do
            w=0; case "$1" in *'$'*) w=1 ;; esac
            g=0; case "$1" in *[*?[\{\(]*) g=1 ;; esac
            [ "$wrapped" = 0 ] || _wrapper_pos "$1"
            if [ "$oparg" = 1 ]; then
                oparg=0
                if ! _unjudged_cmd_word "$1" "$w" "$g"; then shift; continue; fi
            fi
            case "$1:$wrapped" in
                if:?|then:?|else:?|elif:?|do:?|while:?|until:?|'!:'?|'{:'?|'(:'?) shift ;;
                [a-z_]*=*:?) shift ;;
                --:1) shift; wrapped=2 ;;
                -*:1)
                    w=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
                    _wrapper_pos_opt "$w"
                    ! _wrapper_opt_arg "$wname" "$w" || oparg=1
                    shift ;;
                env:?|sudo:?|doas:?|xargs:?|command:?|builtin:?|exec:?|nohup:?|nice:?|ionice:?|timeout:?|stdbuf:?|setsid:?|taskset:?|chrt:?|unbuffer:?|time:?|noglob:?|nocorrect:?)
                    wname=$1; shift; wrapped=1; _wrapper_npos ;;
                *) break ;;
            esac
        done
        cw=${1:--} skip=$((nw - $# + 1))
        if [ "$nok" = 1 ] && [ $# -gt 0 ]; then
            k=$((nw - $#))
            set -f
            # shellcheck disable=SC2086 # the same piece, original case
            set -- ${npieces[i]}
            [ "$nog" = 1 ] || set +f
            if [ $# = "$nw" ]; then shift "$k"; cw=$1; fi
        fi
        case "$cw" in
            -|--|'*'|+) ;;
            *)
                w=0; case "$cw" in *'$'*) w=1 ;; esac
                g=0; case "$cw" in *[*?[\{\(]*) g=1 ;; esac
                [ "${DC_ZFLIP:-0}" = 0 ] || g=1
                if _unjudged_cmd_word "$cw" "$w" "$g"; then
                    txt=${pieces[i]} ntxt=${npieces[i]-} all=0 k=$((i + 1))
                    case "${DC_ZFLIP:-0}:$cw" in
                        1:*|*'('*) all=1 ;;
                        *) k=$n ;;
                    esac
                    if [ "$all" = 1 ]; then
                        [ "$ua" = 0 ] || { i=$((i + 1)); continue; }
                        ua=1
                    fi
                    while [ "$k" -lt "$n" ]; do
                        txt+=" ${pieces[k]}" ntxt+=" ${npieces[k]-}"
                        k=$((k + 1))
                    done
                    [ "$nok" = 1 ] || ntxt=$txt
                    _uj_text_dests "$skip" "$all" "$txt" "$ntxt" && return 0
                fi
                ;;
        esac
        i=$((i + 1))
    done
    return 1
}

_tok_sensitive_name() {
    case "$1" in
        PATH|IFS|HOME|SHELL|ENV|CDPATH|TMPDIR|TZ|LANG|LANGUAGE|POSIXLY_CORRECT) return 0 ;;
        EDITOR|VISUAL|PAGER|GCONV_PATH|LOCPATH|NLSPATH|GLIBC_TUNABLES|SHELLOPTS) return 0 ;;
        GLOBIGNORE|EXECIGNORE|FIGNORE|FUNCNEST|OPTIND|OPTERR|TIMEFORMAT|INPUTRC) return 0 ;;
        TERM|TERMINFO|TERMCAP|COLUMNS|LINES|MAIL|MAILPATH|HOSTFILE|auto_resume|histchars) return 0 ;;
        BASH*|LD_*|DYLD_*|MALLOC*|LESS*|*PAGER*|GIT_*|SSH*|GREP*|RIPGREP*|JQ_*) return 0 ;;
        TAR_*|UNZIP*|ZIPINFO*) return 0 ;;
        LC_*|XDG_*|_POSIX*|HIST*|COMP*|PS[0-9]|PROMPT*) return 0 ;;
    esac
    return 1
}

_tok_readonly_ok() {
    local s k sg first fk name w lw sub re='^[A-Za-z_][A-Za-z0-9_]*$'
    [ "$ST_SUBST" = 0 ] || return 1
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        case "${ST_SEP[s]}" in ';'|'&&'|'||'|'|'|nl|'') ;; *) return 1 ;; esac
        s=$((s + 1))
    done
    s=-1 first='' fk=-1 sub=''
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        sg=${ST_S[k]}
        if [ "$sg" != "$s" ]; then
            [ "$s" -lt 0 ] || _tok_ro_segment || return 1
            s=$sg first='' fk=-1 sub='' _GGV=0 _GGD=0 _UQ=0 _UQV=0 _UQD=0 _AW=0 _CPN=0 _CPL='' _CPD=0 _PYS=0
            _CPA=()
        fi
        w=${ST_W[k]}
        lw=${ST_LW[k]}
        case "$lw" in tee|*/tee) return 1 ;; esac
        if [ -n "${ST_RO[k]}" ]; then
            case "${ST_RO[k]}" in
                *'<>'*) return 1 ;;
                *'>&') case "$w" in [0-9]|-) [ "${ST_X[k]}" = 0 ] || return 1 ;; *) return 1 ;; esac ;;
                *'>'*) [ "$w" = /dev/null ] || return 1 ;;
            esac
        elif [ "$fk" -lt 0 ] && [ "${ST_A[k]}" = 1 ]; then
            name=${w%%=*}
            [[ $name =~ $re ]] || return 1
            if _tok_sensitive_name "$name"; then return 1; fi
            if _tok_exported "$name"; then return 1; fi
            first=assign
        elif [ "$fk" -lt 0 ]; then
            [ "$first" != assign ] || return 1
            [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] || return 1
            first=$lw fk=$k
        else
            case "$first" in
                rg)
                    if [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 1 ]; then
                        case "$w" in /* | \~/*) ;; *) return 1 ;; esac
                    else
                        [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] || return 1
                    fi
                    ;;
                less|git|sed|eval|sort|printf|uniq) [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] || return 1 ;;
            esac
            case "$first" in
                uniq) _tok_uniq_word "$w" ;;
                awk) _tok_awk_word "$k" || return 1 ;;
                cp) _tok_cp_word "$k" || return 1 ;;
                python | python[0-9]*) _tok_py_word "$k" || return 1 ;;
            esac
            if [ -z "$sub" ] && [ "$first:$w" = git:-C ]; then
                sub=C
            elif [ "$sub" = C ]; then
                sub=''
            else
                [ -n "$sub" ] || sub=x$lw
            fi
            if [ "$first:$sub" = git:xgrep ]; then
                _tok_gg_word "$w" || return 1
            fi
            case "$first:$lw" in
                less:-o*|less:-[!-]*o*|less:--log-file*|less:+*) return 1 ;;
                jq:-i*|jq:--in-place*) return 1 ;;
                sort:-o*|sort:-[!-]*o*|sort:--o*|sort:--co*|printf:-v*) return 1 ;;
                git:--output*) return 1 ;;
                rg:--pre*) return 1 ;;
                printf:*) ! _tok_printf_n "$lw" || return 1 ;;
            esac
        fi
        k=$((k + 1))
    done
    [ "$s" -lt 0 ] || _tok_ro_segment || return 1
    return 0
}

_tok_printf_n() {
    local re="%[-+ #0-9.*'hlLjzqt]*n"
    [[ $1 =~ $re ]]
}

_tok_ro_segment() {
    [ "$fk" -ge 0 ] || return 0
    case "$first" in
        cat|head|tail|grep|diff|wc|jq|rg|less|sed|cut|sort|tr|echo|printf) ;;
        ls) [ "$_RO_LS" = 1 ] || return 1 ;;
        eval) ;;
        git)
            case "$sub" in xdiff|xshow|xlog|xstatus|xblame|xgrep) ;; *) return 1 ;; esac
            ;;
        tar|unzip) _tok_archive_list || return 1 ;;
        uniq) [ "$_UQ" -le 1 ] || return 1 ;;
        awk) [ "$_AW" = 2 ] || return 1 ;;
        cp) _tok_cp_end || return 1 ;;
        python | python[0-9]*) [ "$_PYS" = 2 ] || return 1 ;;
        *) return 1 ;;
    esac
    if [ "$first" = sed ]; then st_sed_args "$fk" 0 || return 1; fi
    return 0
}

_tok_uniq_word() {
    if [ "$_UQV" = 1 ]; then
        _UQV=0
    elif [ "$_UQD" = 1 ]; then
        _UQ=$((_UQ + 1))
    else
        case "$1" in
            --) _UQD=1 ;;
            -f | -s | -w | --skip-fields | --skip-chars | --check-chars) _UQV=1 ;;
            -?*) ;;
            *) _UQ=$((_UQ + 1)) ;;
        esac
    fi
    return 0
}

_tok_awk_word() {
    local k=$1 w=${ST_W[$1]} lw=${ST_LW[$1]}
    if [ "$_AW" = 2 ]; then
        case "$w" in -?*) return 1 ;; esac
        [ "${ST_X[k]}" = 0 ] || return 1
        if [ "${ST_G[k]}" = 1 ]; then
            case "$w" in /* | \~/*) ;; *) return 1 ;; esac
        fi
        return 0
    fi
    [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] || return 1
    if [ "$_AW" = 1 ]; then _AW=0; return 0; fi
    case "$w" in
        -F | -v) _AW=1; return 0 ;;
        -F?* | -v?*) return 0 ;;
        -*) return 1 ;;
    esac
    case "$lw" in *'>'* | *'|'* | *'@'* | *system* | *getline*) return 1 ;; esac
    _AW=2
}

_tok_cp_word() {
    local k=$1 w=${ST_W[$1]}
    [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] || return 1
    if [ "$_CPD" = 0 ]; then
        case "$w" in
            --) _CPD=1; return 0 ;;
            -?*) case "${w#-}" in *[!fpaRrvnu]*) return 1 ;; esac; return 0 ;;
        esac
    fi
    _CPA[_CPN]=$w
    _CPN=$((_CPN + 1))
    _CPL=$w
}

_DSR_LIT=''
_DSR_PHYS=''
_dsr_load() {
    [ -n "$_DSR_PHYS" ] && return 0
    local h
    h=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6) || h='' # swallow-ok: no passwd entry falls back to dscl, then refuses
    if [ -z "$h" ] && command -v dscl > /dev/null; then
        h=$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory | awk '{ print $2 }')
    fi
    case "$h" in /*) ;; *) return 1 ;; esac
    _DSR_LIT="${h%/}/himmel_tmp"
    _DSR_PHYS=$(canon "$_DSR_LIT") || { _DSR_LIT=''; _DSR_PHYS=''; return 1; }
    [ -n "$_DSR_PHYS" ] || { _DSR_LIT=''; return 1; }
}
_dsr_lit_ok() {
    _dsr_load || return 1
    case "$1" in "$_DSR_LIT"/run.[!/]* | "$_DSR_LIT"/session.[!/]*) return 0 ;; esac
    return 1
}
_dsr_phys_ok() {
    _dsr_load || return 1
    case "$1" in "$_DSR_PHYS"/run.[!/]* | "$_DSR_PHYS"/session.[!/]*) return 0 ;; esac
    return 1
}

_tok_cp_end() {
    local r rl fr
    [ "$_CPN" -ge 2 ] || return 1
    [ "$variant_dest" = 0 ] || return 1
    case "$_CPL" in /tmp/* | /var/tmp/*) ;; *) _dsr_lit_ok "$_CPL" || return 1 ;; esac
    case "$_CPL" in *..* | *.[Cc][Ll][Aa][Uu][Dd][Ee]*) return 1 ;; esac
    r=$(canon "$_CPL") || return 1
    case "$r" in /tmp/* | /var/tmp/* | /private/tmp/* | /private/var/tmp/*) ;; *) _dsr_phys_ok "$r" || return 1 ;; esac
    rl=$(printf '%s' "${r%/}" | tr '[:upper:]' '[:lower:]')
    case "$rl" in *.claude*) return 1 ;; esac
    [ "$rl" != "$primary_root_lc" ] && [ "$rl" != "$own_root_lc" ] && [ "$rl" != "$home_root_lc" ] || return 1
    fence_paths
    _fence_match "$T3_FILES" "$r" && return 1
    _fence_match "$T3_DIRS" "$r" && return 1
    _fence_match "$REG_DIRS" "$r" under && return 1
    _fence_match "$AGY_DIRS" "$r" under && return 1
    _fence_match "$HRN_DIRS" "$r" under && return 1
    _fence_match "$PROF_T3" "$r" under && return 1
    _fence_match "$PROF_D" "$r" && return 1
    if [ -d "$r" ]; then
        local i=0 s f
        while [ "$i" -lt $((_CPN - 1)) ]; do
            s=${_CPA[i]%/}
            s=${s##*/}
            case "$s" in '' | . | ..) return 1 ;; esac
            fr=$(canon "$r/$s") || return 1
            f=$(printf '%s' "$fr" | tr '[:upper:]' '[:lower:]')
            case "$f" in /tmp/* | /var/tmp/* | /private/tmp/* | /private/var/tmp/*) ;; *) _dsr_phys_ok "$fr" || return 1 ;; esac
            case "$f" in *.claude*) return 1 ;; esac
            _fence_match "$T3_FILES" "$f" && return 1
            _fence_match "$T3_DIRS" "$f" && return 1
            _fence_match "$REG_DIRS" "$f" under && return 1
            _fence_match "$AGY_DIRS" "$f" under && return 1
            _fence_match "$HRN_DIRS" "$f" under && return 1
            _fence_match "$PROF_T3" "$f" under && return 1
            i=$((i + 1))
        done
    fi
    return 0
}

_tok_py_word() {
    local k=$1 w=${ST_W[$1]}
    case "$_PYS" in
        0)
            case "$w" in
                -c) _PYS=1 ;;
                -?*) case "${w#-}" in *[!IBuEsSOq]*) return 1 ;; esac ;;
                *) return 1 ;;
            esac
            ;;
        1)
            [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] || return 1
            _py_body_readonly "$w" 0 || return 1
            _PYS=2
            ;;
        *) return 1 ;;
    esac
    return 0
}

_tok_gg_word() {
    local r
    if [ "$_GGV" = 1 ]; then _GGV=0; return 0; fi
    [ "$_GGD" = 0 ] || return 0
    case "$1" in
        --) _GGD=1 ;;
        -e|-f|--regexp|--file) _GGV=1 ;;
        --op*) return 1 ;;
        --*) ;;
        -?*)
            r=${1#-}
            while [ -n "$r" ]; do
                case "$r" in
                    O*) return 1 ;;
                    [ef]) _GGV=1; return 0 ;;
                    [ef]*) return 0 ;;
                esac
                r=${r#?}
            done
            ;;
    esac
    return 0
}

_tok_archive_list() {
    local j=$((fk + 1)) sg=${ST_S[fk]} n=0 a
    while [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ]; do
        if [ -n "${ST_RO[j]}" ]; then j=$((j + 1)); continue; fi
        a=${ST_W[j]}
        if [ "$n" = 0 ]; then
            case "$first:$a" in
                unzip:-l) ;;
                tar:*)
                    case "${a#-}" in '' | *[!tvzjJf]* | *f?* | *[!f]) return 1 ;; esac
                    case "$a" in *t*) ;; *) return 1 ;; esac
                    ;;
                *) return 1 ;;
            esac
        else
            [ "${ST_G[j]}" = 0 ] || return 1
            case "$a" in -?*) return 1 ;; esac
            if [ "$first:$n" = tar:1 ]; then case "$a" in *:*) return 1 ;; esac; fi
            if [ "${ST_X[j]}" = 1 ]; then _tok_lit_refs "$a" "$j" || return 1; fi
        fi
        n=$((n + 1))
        j=$((j + 1))
    done
    [ "$n" -ge 2 ]
}

_tok_lit_refs() {
    local r=$1 lit='' nm re='^[A-Za-z_][A-Za-z0-9_]*'
    while :; do
        lit=$lit${r%%\$*}
        [ "${r#*\$}" != "$r" ] || break
        r=${r#*\$}
        case "$r" in
            '{'*)
                nm=${r#\{}
                nm=${nm%%\}*}
                [ "${r#\{"$nm"\}}" != "$r" ] || return 1
                r=${r#\{"$nm"\}}
                [[ $nm =~ ${re}$ ]] || return 1
                ;;
            *)
                [[ $r =~ $re ]] || return 1
                nm=${BASH_REMATCH[0]}
                r=${r#"$nm"}
                ;;
        esac
        _tok_lit_name "$nm" "$2" || return 1
    done
    case "$lit" in -?*) return 1 ;; esac
    return 0
}

_tok_lit_name() {
    local i=0 j t g sure=0 v
    if _tok_exported "$1"; then return 1; fi
    while [ "$i" -lt "$ST_N" ]; do
        if [ "${ST_A[i]}" = 1 ] && [ "${ST_W[i]%%=*}" = "$1" ]; then
            [ "$i" -lt "$2" ] && [ "${ST_X[i]}" = 0 ] && [ "${ST_G[i]}" = 0 ] || return 1
            v=${ST_W[i]#*=}
            case "$v" in -* | *[[:space:]]* | *[*?:[]*) return 1 ;; esac
            g=${ST_S[i]} t=1 j=0
            case "${ST_SEP[g]}" in '|'|'|&'|'&') t=0 ;; esac
            while [ "$j" -lt "$g" ]; do
                case "${ST_SEP[j]}" in ';'|nl) ;; *) t=0 ;; esac
                j=$((j + 1))
            done
            j=0
            while [ "$j" -lt "$ST_N" ]; do
                if [ "${ST_S[j]}" = "$g" ] && [ -z "${ST_RO[j]}" ] && [ "${ST_A[j]}" != 1 ]; then t=0; fi
                j=$((j + 1))
            done
            [ "$t" = 0 ] || sure=1
        fi
        i=$((i + 1))
    done
    [ "$sure" = 1 ]
}

_tok_no_shell_ok() {
    local k=0 s sg fk=-1 first='' sub='' w lw name pa=0 rk=0 re='^[A-Za-z_][A-Za-z0-9_]*$'
    [ "$ST_SUBST" = 0 ] || return 1
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        case "${ST_SEP[s]}" in ';'|'&&'|'||'|'|'|nl|'') ;; *) return 1 ;; esac
        s=$((s + 1))
    done
    s=-1
    while [ "$k" -lt "$ST_N" ]; do
        sg=${ST_S[k]}
        if [ "$sg" != "$s" ]; then
            [ "$s" -lt 0 ] || _tok_ns_segment || return 1
            s=$sg fk=-1 first='' sub='' _GGV=0 _GGD=0 pa=0 rk=0
        fi
        w=${ST_W[k]}
        lw=${ST_LW[k]}
        if [ -n "${ST_RO[k]}" ]; then
            :
        elif [ "$fk" -lt 0 ] && [ "${ST_A[k]}" = 1 ]; then
            name=${w%%=*}
            [[ $name =~ $re ]] || return 1
            if _tok_sensitive_name "$name"; then return 1; fi
            if _tok_exported "$name"; then return 1; fi
            pa=1
        elif [ "$fk" -lt 0 ]; then
            [ "$pa" = 0 ] && [ "${ST_X[k]}" = 0 ] && [ "${ST_G[k]}" = 0 ] || return 1
            first=$lw fk=$k
        else
            if [ "$first" = rtk ] && [ "$rk" = 0 ]; then
                case "$lw" in
                    proxy)
                        rk=1 first='' fk=-1
                        k=$((k + 1))
                        continue
                        ;;
                    -v | -vv | -vvv | --skip-env) ;;
                    *) rk=2 ;;
                esac
            fi
            case "$first:$lw" in
                sort:--co*|printf:-v*) return 1 ;;
                printf:*) ! _tok_printf_n "$lw" || return 1 ;;
            esac
            if [ "$first" = git ]; then
                if [ -z "$sub" ] && [ "$w" = -C ]; then
                    sub=C
                elif [ "$sub" = C ]; then
                    sub=''
                else
                    [ -n "$sub" ] || sub=x$lw
                fi
                if [ "$sub" = xgrep ]; then _tok_gg_word "$w" || return 1; fi
            elif [ "$first" = gh ]; then
                [ -n "$sub" ] || sub=g$lw
            fi
        fi
        k=$((k + 1))
    done
    [ "$s" -lt 0 ] || _tok_ns_segment || return 1
    return 0
}

_tok_ns_segment() {
    [ "$fk" -ge 0 ] || return 0
    case "$first" in
        cat|head|tail|grep|egrep|fgrep|cut|wc|tr|uniq|sort|echo|printf|ls|true|false|jq) ;;
        diff|cmp|comm|basename|dirname|realpath|readlink|pwd|stat|cd|pushd|popd|mkdir) ;;
        sed) st_sed_args "$fk" 1 || return 1 ;;
        git)
            case "$sub" in
                xdiff|xshow|xlog|xstatus|xblame|xgrep|xrev-parse|xls-files|xcommit|xadd) ;;
                xbranch|xmerge-base|xcat-file|xls-tree|xdescribe|xshortlog) ;;
                *) return 1 ;;
            esac
            ;;
        gh)
            case "$sub" in
                gapi|gpr|gissue|grun|grelease|gsearch) ;;
                *) return 1 ;;
            esac
            ;;
        *) return 1 ;;
    esac
    return 0
}

_ansi_in_param_brace() {
    local t=$1 i=0 n=${#1} depth=0 sdb=0 c
    while [ "$i" -lt "$n" ]; do
        c=${t:i:1}
        case "$c" in
            '$')
                case "${t:i+1:1}" in
                    '{') sdb=1 ;;
                    "'") if [ "$depth" -gt 0 ] && [ "$sdb" = 1 ]; then return 0; fi ;;
                esac
                ;;
            '{') depth=$((depth + 1)) ;;
            '}') if [ "$depth" -gt 0 ]; then depth=$((depth - 1)); fi ;;
            \\|'"'|"'"|'`') if [ "$depth" -gt 0 ] && [ "$sdb" = 1 ]; then return 0; fi ;;
        esac
        i=$((i + 1))
    done
    return 1
}

_TOK_ENV=''
_tok_exported() {
    [ -n "$_TOK_ENV" ] || _TOK_ENV=$'\n'$(compgen -e)$'\n'
    case "$_TOK_ENV" in *$'\n'"$1"$'\n'*) return 0 ;; esac
    return 1
}

mentions_dot_claude_dir_dest() {
    local c
    if has_traversal_dots "$1"; then
        c="$1"
    else
        c=${1//.claude\/worktrees/CLAUDE_WORKTREES_PATH}
    fi
    local LC_ALL=C
    [[ $c =~ \.claude([^a-z0-9_.-]|$) ]]
}

_dc_can_be_claude() {
    local c=$1 i=0 j n=${#1} ch pat='' depth=0 pd=0 r eg=0 nc=0 gs xo=${_DC_XONLY:-0}
    local p0 la=''
    local -a gsa=() cma=() psa=()
    case "$xo:$c" in
        1:*'$'*|0:*'*'*|0:*'?'*|0:*'['*|0:*'{'*|0:*'$'*) ;;
        0:*'('*|0:*'#'*|0:*'^'*|0:*'~'*|0:*'`'*) ;;
        *) return 1 ;;
    esac
    while [ "$i" -lt "$n" ]; do
        ch=${c:i:1}
        i=$((i + 1))
        p0=${#pat}
        if [ "$xo" = 1 ]; then
            case "$ch" in
                '{'|'}'|','|'*'|'?'|'['|']'|'('|')'|'|'|'#'|'^'|'~') pat="$pat\\$ch"; continue ;;
            esac
        fi
        case "$ch" in
            '{')
                gsa[depth]=${#pat} cma[depth]=0
                depth=$((depth + 1))
                pat="$pat@("
                ;;
            '}')
                if [ "$depth" -gt 0 ]; then
                    depth=$((depth - 1))
                    gs=${gsa[depth]}
                    if [ "${cma[depth]}" = 1 ]; then
                        pat="$pat)"
                    else
                        case "${pat:gs+2}" in
                            *..*) pat="${pat:0:gs}*" ;;
                            *) pat="${pat:0:gs}{${pat:gs+2}}" ;;
                        esac
                    fi
                    p0=$gs
                else
                    pat="$pat}"
                fi
                ;;
            '[')
                j=$i
                case "${c:j:1}" in '!'|'^') j=$((j + 1)) ;; esac
                [ "${c:j:1}" = ']' ] && j=$((j + 1))
                while [ "$j" -lt "$n" ] && [ "${c:j:1}" != ']' ]; do
                    case "${c:j:2}" in
                        '[:'|'[.'|'[=')
                            ch=${c:j+1:1}
                            j=$((j + 2))
                            while [ "$j" -lt "$n" ] && [ "${c:j:2}" != "$ch]" ]; do j=$((j + 1)); done
                            j=$((j + 1))
                            ;;
                    esac
                    j=$((j + 1))
                done
                if [ "$j" -ge "$n" ]; then
                    pat="$pat\\["
                else
                    case "${c:i:j-i}" in
                        *'$'*) pat="$pat?" ;;
                        *) pat="${pat}[${c:i:j-i+1}" ;;
                    esac
                    i=$((j + 1))
                fi
                ;;
            '(')
                [ "${c:i:1}" = '#' ] && return 0
                psa[pd]=$p0
                pd=$((pd + 1))
                case "${_DC_EXTG:-0}:${c:i-2:1}" in
                    1:[@*?+!]) [ "$i" -ge 2 ] && pat="$pat(" || pat="$pat@(" ;;
                    *) pat="$pat@(" ;;
                esac
                ;;
            ')')
                if [ "$pd" -gt 0 ]; then
                    pd=$((pd - 1)) pat="$pat)"
                    p0=${psa[pd]}
                else
                    pat="$pat\\)"
                fi
                ;;
            '|')
                if [ "$pd" -gt 0 ]; then
                    pat="$pat|"
                else
                    pat="$pat\\|"
                fi
                ;;
            '#')
                case "$la:${c:i-2:1}" in
                    :*|*:'(') pat="$pat*" ;;
                    *) pat="${pat:0:la}*" ;;
                esac
                p0=$la
                ;;
            '^'|'~')
                if [ "$pd" -gt 0 ]; then
                    pd=$((pd - 1)) j=0
                    pat="${pat:0:psa[pd]}*"
                    p0=${psa[pd]}
                    while [ "$i" -lt "$n" ]; do
                        case "${c:i:1}" in
                            '(') j=$((j + 1)) ;;
                            ')') [ "$j" = 0 ] && break; j=$((j - 1)) ;;
                        esac
                        i=$((i + 1))
                    done
                    i=$((i + 1))
                else
                    pat="$pat*"
                    [ "$depth" = 0 ] && break
                fi
                ;;
            '`')
                while [ "$i" -lt "$n" ] && [ "${c:i:1}" != '`' ]; do i=$((i + 1)); done
                i=$((i + 1))
                pat="$pat*"
                ;;
            ',')
                if [ "$depth" -gt 0 ]; then
                    pat="$pat|" cma[depth - 1]=1
                else
                    pat="$pat,"
                fi
                ;;
            '$')
                case "${c:i:1}" in
                    '{')
                        j=0
                        while [ "$i" -lt "$n" ]; do
                            case "${c:i:1}" in
                                '{') j=$((j + 1)) ;;
                                '}') j=$((j - 1)); [ "$j" = 0 ] && break ;;
                            esac
                            i=$((i + 1))
                        done
                        i=$((i + 1))
                        ;;
                    '(')
                        j=0
                        while [ "$i" -lt "$n" ]; do
                            case "${c:i:1}" in
                                '(') j=$((j + 1)) ;;
                                ')') j=$((j - 1)); [ "$j" = 0 ] && break ;;
                            esac
                            i=$((i + 1))
                        done
                        i=$((i + 1))
                        ;;
                    [A-Za-z_])
                        while [ "$i" -lt "$n" ]; do
                            case "${c:i:1}" in [A-Za-z0-9_]) i=$((i + 1)) ;; *) break ;; esac
                        done
                        ;;
                    '') pat="$pat\$"; continue ;;
                    *) i=$((i + 1)) ;;
                esac
                pat="$pat*"
                ;;
            *) pat="$pat$ch" ;;
        esac
        la=$p0
    done
    if [ "$depth" -gt 0 ]; then
        gs=${gsa[0]}
        r=${pat:gs}
        r=${r//'@('/'{'}
        pat="${pat:0:gs}${r//'|'/,}"
    fi
    while [ "$pd" -gt 0 ]; do pd=$((pd - 1)) pat="$pat)"; done
    shopt -q extglob && eg=1
    shopt -q nocasematch && nc=1
    shopt -s extglob nocasematch
    r=1
    # shellcheck disable=SC2053 # $pat is the pattern, on purpose
    [[ .claude == $pat ]] && r=0
    [ "$eg" = 1 ] || shopt -u extglob
    [ "$nc" = 1 ] || shopt -u nocasematch
    if [ "$r" = 1 ] && [ "${_DC_EXTG:-0}" = 0 ] && [ "$xo" = 0 ]; then
        case "$c" in
            *[@*?+!]'('*) _DC_EXTG=1 _dc_can_be_claude "$c" && r=0 ;;
        esac
    fi
    if [ "$r" = 1 ] && [ "$xo" = 0 ]; then
        case "$c" in
            ?*'('*')')
                p0=${c%'('*}
                case "$p0" in
                    .[Cc][Ll][Aa][Uu][Dd][Ee]) r=0 ;;
                    *) _dc_can_be_claude "$p0" && r=0 ;;
                esac
                ;;
        esac
    fi
    return "$r"
}

_dc_split_words() {
    local s=$'\037'
    IFS=$s read -r -d '' -a f < <(printf '%s\n' "$1" | LC_ALL=C tr ' ' '\037') || true
}

_dc_name_fold() {
    if [ "${#1}" -le 2048 ]; then
        _dc_fold_one "$1"
        return 0
    fi
    local s=$'\037' i n w acc='' alen=0 res='' kp='' d=0 b=0 fb=-1 lb=-1
    local -a f
    case "$1" in *"$s"*) _dc_fold_one "$1"; return 0 ;; esac
    _dc_split_words "$1"
    n=${#f[@]}
    f[n - 1]=${f[n - 1]%$'\n'}
    for ((i = 0; i < n; i++)); do
        case "${f[i]}" in
            *'`'*) [ "$fb" -ge 0 ] || fb=$i; lb=$i ;;
        esac
    done
    [ "$fb" -ge 0 ] || fb=$n
    for ((i = 0; i < n; i++)); do
        w=${f[i]}
        acc+=$w
        alen=$((alen + ${#w}))
        case "$w" in *[\(\)\{\}]*) _dc_depth "$w" ;; esac
        [ "$i" -lt $((n - 1)) ] || break
        if [ "$alen" -ge 1024 ] && [ "$d" = 0 ] && [ "$b" = 0 ] \
            && { [ "$i" -lt "$fb" ] || [ "$i" -ge "$lb" ]; }; then
            _dc_fold_one "$acc "
            res+=$_DCO kp+=$_DCK acc='' alen=0
        else
            acc+=" " alen=$((alen + 1))
        fi
    done
    _dc_fold_one "$acc"
    _DCF=$res$_DCO$kp$_DCK
}

_dc_depth() {
    local w=${1//[!()]/} r
    while [[ $w == *'()'* ]]; do w=${w//'()'/}; done
    r=${w//[!)]/}
    d=$((d - ${#r}))
    [ "$d" -ge 0 ] || d=0
    r=${w//[!(]/}
    d=$((d + ${#r}))
    w=${1//[!\{\}]/}
    while [[ $w == *'{}'* ]]; do w=${w//'{}'/}; done
    r=${w//[!\}]/}
    b=$((b - ${#r}))
    [ "$b" -ge 0 ] || b=0
    r=${w//[!\{]/}
    b=$((b + ${#r}))
}

_dc_fold_one() {
    local t=$1 out='' m c pw pf r keep='' x ow
    # shellcheck disable=SC2016 # literal backtick in a regex bracket, not expansion
    local re='(^-[A-Za-z0-9]*|[[:space:]]-[A-Za-z0-9]*|^|[/[:space:]=:<>|;&(`])(([.{*?]|\[[^]/[:space:]]*\]|[@+!]?\(([^/[:space:];&<>()`]|\([^/[:space:];&<>()`]*\))*\)|\$\(([^()]|\([^()]*\))*\)|\$\{[^}/]*\}|`[^`]*`)([^/[:space:];&|<>()`]|\[[^]/[:space:]]*\]|\$\(([^()]|\([^()]*\))*\)|`[^`]*`|\(([^/[:space:];&<>()`]|\([^/[:space:];&<>()`]*\))*\))*)'
    # shellcheck disable=SC2016 # a literal `$(` in a regex bracket, not expansion
    local pre='[.{][^/[:space:]]*[][*?{}$(#^~`]|[*?[`]|\$[({]|/[@+!]?\('
    if [ "${_DC_MAIN:-0}" = 1 ]; then
        # shellcheck disable=SC2016 # literal backtick in a regex bracket, not expansion
        re='(^-[A-Za-z0-9]*|[[:space:]]-[A-Za-z0-9]*|^|[/[:space:]=:<>|;&(`])([.{]([^/[:space:];&|<>()`]|\[[^]/[:space:]]*\]|\(([^/[:space:];&<>()`]|\([^/[:space:];&<>()`]*\))*\))*)'
        # shellcheck disable=SC2016 # a literal `$(` in a regex bracket, not expansion
        pre='[.{][^/[:space:]]*[][*?{}$(#^~]'
    fi
    _DCF=$1 _DCO=$1 _DCK=''
    [[ $t =~ $pre ]] || return 0
    ow=''
    while [[ $t =~ $re ]]; do
        m=${BASH_REMATCH[0]}
        c=${BASH_REMATCH[2]} pf=${BASH_REMATCH[1]}
        x=${t%%"$m"*}
        t=${t:${#x}+${#m}}
        _dc_ow "$x$pf"
        out=$out$x$pf
        # shellcheck disable=SC2016 # literal backtick and `$(` pattern bytes, not expansion
        case "$c" in
            .claude'`'*|.claude'$('*) t=${c#.claude}$t c=.claude ;;
        esac
        pw=x
        if [ "$pf" = / ]; then
            pw=$ow
            case "$pw" in [/~\$.*]*|*../*) pw=x ;; esac
        fi
        r=$c
        if [ "${_DC_QU:-0}" = 0 ]; then
            case "$r" in
                [*?[]*)
                    while [[ $r =~ \$\{[^}]*\}|\$[A-Za-z_0-9]+|\[[^]]*\] ]]; do
                        r=${r/"${BASH_REMATCH[0]}"/}
                    done
                    ;;
            esac
        fi
        case "$r" in
            *[!*?]*) ;;
            *) [ "${DC_DOTS:-0}" = 1 ] || pw= ;;
        esac
        # shellcheck disable=SC1083,SC2016 # literal `$(`/`${`/`{` pattern bytes, not expansion
        case "$c" in
            '$('*|'${'*|'`'*)
                case "${c##*[\`)\}]}" in [A-Za-z0-9._*?[{-]*) ;; *) pw= ;; esac ;;
        esac
        case "$c" in
            [*?[]*/*) [ "${DC_DOTS:-0}" = 1 ] || pw= ;;
        esac
        case "$pf:$c" in
            /:*) ;;
            *:'('*|*:[@+!]'('*) pw= ;;
        esac
        case "$pf:$c" in
            *-:[*?[]*) pw= ;;
        esac
        if [ "$pw" = x ] && _dc_can_be_claude "$c"; then
            case "$c" in
                */*)
                    _dc_name_fold "${c#?}"
                    keep=$keep$'\n'$_DCF
                    ;;
            esac
            c=.claude
        else
            # shellcheck disable=SC2016 # literal `$(`/`${` pattern bytes, not expansion
            case "$c" in
                '('*|[@+!]'('*)
                    pw=${c%%'('*}'('
                    t=${c#"$pw"}$t c=$pw
                    ;;
                *'$('*|*'${'*|*'`'*)
                    pw=${c%%[\$\`]*}
                    case "${c#"$pw"}" in '`'*) pw=$pw'`' ;; *) pw=$pw${c:${#pw}:2} ;; esac
                    t=${c#"$pw"}$t c=$pw
                    ;;
            esac
        fi
        _dc_ow "$c"
        out=$out$c
        [ -n "$m" ] || break
    done
    _DCO=$out$t _DCK=$keep
    _DCF=$_DCO$_DCK
}

_dc_ow() {
    local p=${1%[[:space:]=:<>|;&(\`]*}
    if [ "$p" = "$1" ]; then
        ow=$ow$1
    else
        ow=${1:${#p}+1}
    fi
}

_dc_receiver() {
    local -a ws
    local i=0
    read -r -a ws <<< "$1"
    rcv=''
    while [ "$i" -lt "${#ws[@]}" ]; do
        case "${ws[i]}" in [a-z_]*=*) i=$((i + 1)) ;; *) break ;; esac
    done
    [ "$i" -lt "${#ws[@]}" ] || return 1
    rcv=${ws[i]}
    case "$rcv" in /bin/*|/usr/bin/*) rcv=${rcv#/usr} rcv=${rcv#/bin/} ;; esac
    case "$rcv" in
        cat|tee) return 0 ;;
        git) [ "${ws[i + 1]-}" = commit ] ;;
        gh) case "${ws[i + 1]-}" in pr|issue|release|api) return 0 ;; esac
            return 1 ;;
        *) return 1 ;;
    esac
}

_dc_data_bodies() {
    local d=' ' s=$2 line l2 end='' dash='' w seg pre rcv out='' bd='' hre
    local bb='' bo='' bs='' u ure ore lre fdre tg='' t
    local -a tw
    fdre='>&[[:space:]]*([^12[:space:]-]|[12][^[:space:];&|)<>])'
    hre='<<-?[[:space:]]*['"'"'"\\]([A-Za-z0-9_]+)'
    while [[ $s =~ $hre ]]; do
        d="$d${BASH_REMATCH[1]} "
        s=${s#*"${BASH_REMATCH[0]}"}
    done
    [ "$d" != ' ' ] || return 1
    u=' '
    ure='<<-?[[:space:]]*([A-Za-z0-9_]+)'
    ore='(^|[^<])<<-?[[:space:]]*([A-Za-z0-9_]+)([[:space:];&|)>][^<]*)?$'
    lre='<<(-?)[[:space:]]*([a-z0-9_]+)([[:space:];&|)>][^<]*)?$'
    while IFS= read -r line || [ -n "$line" ]; do
        if [ -n "$end" ]; then
            l2=${line#"${line%%[!$'\t']*}"}
            [ "$l2" != "$end" ] || { [ -z "$bs" ] || return 1; end=''; }
            bs=''
            case "$line" in *\\) bs=1 ;; esac
            continue
        fi
        s=$line
        while [[ $s =~ $ure ]]; do
            u="$u${BASH_REMATCH[1]} "
            s=${s#*"${BASH_REMATCH[0]}"}
        done
        l2=${line//[\'\"\\]/} bs=''
        [[ ! $l2 =~ $ore ]] || end=${BASH_REMATCH[2]}
    done <<< "$2"
    end=''
    d=$(printf '%s' "$d" | tr '[:upper:]' '[:lower:]')
    u=$(printf '%s' "$u" | tr '[:upper:]' '[:lower:]')
    _DCNB=''
    while IFS= read -r line || [ -n "$line" ]; do
        if [ -n "$end" ]; then
            l2=$line
            [ -z "$dash" ] || l2=${l2#"${l2%%[!$'\t']*}"}
            if [ "$l2" = "$end" ]; then
                [ -z "$bb" ] || { out=$out$bo bd=$bd$bb _DCNB=x; }
                bo='' bb='' end='' out+=$line$'\n' bd+=$'\n'
            else
                bo=$bo$'\n' bb=$bb$line$'\n'
            fi
            continue
        fi
        out+=$line$'\n' bd+=$'\n'
        [[ $line =~ $lre ]] || continue
        dash=${BASH_REMATCH[1]} w=${BASH_REMATCH[2]}
        case "$d" in *" $w "*) ;; *) continue ;; esac
        case "$u" in *" $w "*) continue ;; esac
        case "${line##*<<}" in *'|'*) continue ;; esac
        case "$line" in *'>('*|*/dev/fd/*|*/proc/*/fd*) continue ;; esac
        [[ ! $line =~ $fdre ]] || continue
        case "${line%<<*}" in *'<<'*) continue ;; esac
        seg=${line%<<*}
        pre=${seg%"${seg##*[;\&|(]}"}
        seg=${seg#"$pre"}
        _dc_receiver "$seg" || continue
        if [ "${pre%\$\(}" != "$pre" ]; then
            pre=${pre%\$\(}
            pre=${pre##*[;\&|(]}
            _dc_receiver "$pre" || continue
            [ "$rcv" != cat ] || continue
        else
            case "$pre" in *'(') continue ;; esac
        fi
        end=$w
        s=$line
        while [[ $s =~ \>[\>\|]?[[:space:]]*([^[:space:]\;\&\|\<\>\(\)]+) ]]; do
            tg="$tg ${BASH_REMATCH[1]##*/}"
            s=${s#*"${BASH_REMATCH[0]}"}
        done
        if [ "$rcv" = tee ]; then
            read -r -a tw <<< "${seg#*tee}"
            for s in ${tw[@]+"${tw[@]}"}; do
                case "$s" in -*) ;; *) tg="$tg ${s##*/}" ;; esac
            done
        fi
    done <<< "$1"
    [ -z "$bb" ] || { out=$out$bo bd=$bd$bb _DCNB=x; }
    [ -n "$_DCNB" ] || return 1
    [[ ! $out =~ (^|[;\&[:space:]])(\}|\)|done|fi|esac)[[:space:]]*([0-9]*[\<\>]|\|) ]] || return 1
    [[ ! $out =~ (^|[^a-z0-9_])(alias|hash|enable|function|exec|coproc)([^a-z0-9_]|$) ]] || return 1
    case "$out" in *'>('*|*/dev/fd/*|*/proc/*/fd*) return 1 ;; esac
    u='(^|[^-a-z0-9_./{$])(path|source|eval)([^-a-z0-9_./]|$)'
    [[ ! $out =~ $u ]] || return 1
    u='(^|[;&|({[:space:]])\.[[:space:]]+[^=!<>|&[:space:]]'
    [[ ! $out =~ $u ]] || return 1
    [[ ! $out =~ (^|[^a-z0-9_])(cat|tee|git|gh)[[:space:]]*\([[:space:]]*\) ]] || return 1
    u=${out//\$(cat <</}
    u=${u//\$(\/bin\/cat <</}
    u=${u//\$(\/usr\/bin\/cat <</}
    case "$u" in *'$'*|*'`'*) return 1 ;; esac
    u='(^|[^-a-z0-9_.])(bash|sh|zsh|dash|ksh|mksh|ash|fish|python[0-9.]*|node|nodejs|perl|ruby|php|deno|bun|lua|tclsh|osascript)([^-a-z0-9_]|$)'
    [[ ! $out =~ $u ]] || return 1
    u="  ${out//[^a-z0-9_.+-]/  }  "
    read -r -a tw <<< "$tg"
    for t in ${tw[@]+"${tw[@]}"}; do
        t=${t//[^a-z0-9_.+-]/ }
        t=${t##* }
        [ -n "$t" ] || continue
        s=${u//" $t "/}
        [ $(( (${#u} - ${#s}) / (${#t} + 2) )) -lt 2 ] || return 1
    done
    if [ -n "$tg" ]; then
        case $- in *f*) s=1 ;; *) s=0 ;; esac
        set -f
        for w in ${out//[;&|<>]/ }; do
            case "$w" in *[*?[]*|*[@+!?*]'('*) : ;; *) continue ;; esac
            w=${w##*/}
            case "$w" in *[\(\)]*) [ "$s" = 1 ] || set +f; return 1 ;; esac
            for t in ${tw[@]+"${tw[@]}"}; do
                # shellcheck disable=SC2053 # $w is the glob, on purpose
                if [[ ${t##*/} == $w ]]; then [ "$s" = 1 ] || set +f; return 1; fi
            done
        done
        [ "$s" = 1 ] || set +f
    fi
    _DCNB=$out _DCBD=$bd
}

_say_operand() {
    local had_noglob=0 w i=0 n=0
    local -a fw=() ow=()
    case $- in *f*) had_noglob=1 ;; esac
    set -f
    for w in $cmd_lc; do fw[n]=$w; n=$((n + 1)); done
    for w in $cmd_n; do ow[${#ow[@]}]=$w; done
    while [ "$i" -lt "$n" ]; do
        case "${fw[i]}" in
            *settings.json* | *settings.local.json* | *.claude | *.claude[!a-z0-9_.-]*)
                w=${fw[i]}
                [ "${#ow[@]}" != "$n" ] || w=${ow[i]}
                printf 'matched operand: %s\n' "${w:0:160}" >&2
                break
                ;;
        esac
        i=$((i + 1))
    done
    if [ "$i" -ge "$n" ] && [ -n "${tree_dest:-}" ]; then
        printf 'matched operand: %s\n' "${tree_dest:0:160}" >&2
    fi
    if [ "$had_noglob" = 1 ]; then set -f; else set +f; fi
    return 0
}

_dc_unquoted() {
    local LC_ALL=C
    local s=$1 i=0 n=${#1} ch q='' qs=0 sp
    _DCU=''
    while [ "$i" -lt "$n" ]; do
        ch=${s:i:1}
        i=$((i + 1))
        case "$q" in
            "'"|'"')
                case "$q$ch" in
                    \"\\) i=$((i + 1)) ;;
                    "''"|'""')
                        sp=${s:qs:i-1-qs} q=''
                        # shellcheck disable=SC2016 # the literal `$home` text
                        case "$ch:$sp" in
                            '":$home'|'":${home}') _DCU=$_DCU'$home' ;;
                            *)
                                case "${_DCU: -1}" in
                                    ''|[[:space:]/=:\<\>\|\;\&\(\`])
                                        case "$ch:$sp" in
                                            *:|*:.*|'":$'*|'":`'*) _DCU=$_DCU'*' ;;
                                            *) _DCU=$_DCU'_' ;;
                                        esac
                                        ;;
                                    *) _DCU=$_DCU'*' ;;
                                esac
                                ;;
                        esac
                        ;;
                esac
                ;;
            *)
                case "$ch" in
                    "'"|'"') q=$ch qs=$i ;;
                    \\) i=$((i + 1)) _DCU=$_DCU'*' ;;
                    *) _DCU=$_DCU$ch ;;
                esac
                ;;
        esac
    done
    [ -z "$q" ] || _DCU=$_DCU'*'
}

_verb_segment() {
    local seg
    seg=$(printf '%s' "$1" | tr ';&|#' '\n' | grep -E "$2" | head -1)
    [ -n "$seg" ] && printf '%s' "$seg" || printf '%s' "$1"
}

_tar_verb_mode() {
    local seg
    seg=$(_verb_segment "$1" '(^|[^a-zA-Z0-9_])(g?tar|bsdtar)([^a-zA-Z0-9_]|$)')
    case "$seg" in
        *' -c'*|*'--create'*|*' -t'*|*'--list'*) return 1 ;;
    esac
    case "$seg" in
        *' tar '[ct]*|*' gtar '[ct]*|*' bsdtar '[ct]*) return 1 ;;
        'tar '[ct]*|'gtar '[ct]*|'bsdtar '[ct]*) return 1 ;;
    esac
    return 0
}

_unzip_verb_mode() {
    local seg
    seg=$(_verb_segment "$1" '(^|[^a-z0-9_])unzip([^a-z0-9_]|$)')
    case "$seg" in
        *' unzip '-[ltv]*|unzip' '-[ltv]*) return 1 ;;
    esac
    return 0
}

_gh_write_text() {
    local re='(^|[^a-z0-9_])gh([^a-z0-9_].*)?[^a-z0-9_-]((release|run|attestation)[[:space:]]+([^;&|]*[[:space:]])?download|(gist|repo)[[:space:]]+([^;&|]*[[:space:]])?clone)([^a-z0-9_-]|$)'
    [[ $1 =~ $re ]]
}

_tok_gh_write() {
    local k=0 sg s
    local -a segtxt segx
    [ "$TOK" = 1 ] || return 0
    while [ "$k" -lt "$ST_N" ]; do
        sg=${ST_S[k]}
        segtxt[sg]="${segtxt[sg]:-} ${ST_LW[k]}"
        if [ "${ST_X[k]}" != 0 ]; then segx[sg]=1; fi
        k=$((k + 1))
    done
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        if [[ ${segtxt[s]:-} =~ (^|[^a-z0-9_])gh([^a-z0-9_]|$) ]]; then
            [ "${segx[s]:-0}" = 0 ] || return 0
            _gh_write_text "${segtxt[s]}" && return 0
        fi
        s=$((s + 1))
    done
    return 1
}

has_write_verb_or_target_flag() {
    local c="$1" n="$2" out seg
    local re_vb='(^|[^a-z0-9_])(cp|mv|install|rsync|dd|tee|truncate)([^a-z0-9_]|$)'
    out=$(printf '%s' "$c" | grep -E "$re_vb") || true
    if [ -n "$out" ]; then
        [ "$tool_name" = Bash ] || return 0
        _tok_part_write "$re_vb" && return 0
    fi

    local re_ln='(^|[^a-z0-9_])ln([^a-z0-9_]|$)'
    out=$(printf '%s' "$c" | grep -E "$re_ln") || true
    if [ -n "$out" ]; then
        [ "$tool_name" = Bash ] || return 0
        _tok_ln_write "$re_ln" && return 0
    fi

    local re_tar='(^|[^a-z0-9_])(g?tar|bsdtar)([^a-z0-9_]|$)'
    local re_unzip='(^|[^a-z0-9_])unzip([^a-z0-9_]|$)'
    local re_co='(^|[^a-z0-9_])(checkout|restore)([^a-z0-9_]|$)'
    local re_gh='(^|[^a-z0-9_])gh([^a-z0-9_]|$)'
    if [[ $c =~ $re_gh ]]; then
        if [ "$tool_name" = Bash ]; then
            if _tok_gh_write; then GH_WRITE=1; return 0; fi
        elif _gh_write_text "$c"; then
            GH_WRITE=1
            return 0
        fi
    fi

    out=$(printf '%s' "$c" | grep -E "$re_tar") || true
    if [ -n "$out" ]; then
        if [ "$tool_name" = Bash ]; then
            _tok_verb_write tar "$re_tar" && return 0
        elif _tar_verb_mode "$n"; then
            return 0
        fi
    fi

    out=$(printf '%s' "$c" | grep -E "$re_unzip") || true
    if [ -n "$out" ]; then
        if [ "$tool_name" = Bash ]; then
            _tok_verb_write unzip "$re_unzip" && return 0
        elif _unzip_verb_mode "$c"; then
            return 0
        fi
    fi

    out=$(printf '%s' "$c" | grep -E "$re_co") || true
    if [ -n "$out" ] && [ "$tool_name" = Bash ]; then
        _tok_verb_write checkout "$re_co" && return 0
    elif [ -n "$out" ]; then
        seg=$(_verb_segment "$c" "$re_co")
        out=$(printf '%s' "$seg" | grep -E '(^|[^a-z0-9_])git([^a-z0-9_]|$)') || true
        [ -n "$out" ] && return 0
    fi

    if [ "$tool_name" = Bash ]; then
        _tok_unjudged_verb "$c" "$n" && return 0
    fi

    return 1
}

lex_resolve() {
    local base="$1" op="$2" joined part n=0
    local -a out
    case "$op" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) joined="$op" ;;
        *) joined="$base/$op" ;;
    esac
    local IFS=/
    set -f
    for part in $joined; do
        case "$part" in
            ''|'.') : ;;
            '..')
                if [ "$n" -gt 0 ]; then
                    n=$((n - 1))
                    unset "out[$n]"
                fi
                ;;
            *) out[n]=$part; n=$((n + 1)) ;;
        esac
    done
    set +f
    local i=0 res=''
    while [ "$i" -lt "$n" ]; do
        res="$res/${out[$i]}"
        i=$((i + 1))
    done
    [ -n "$res" ] && printf '%s\n' "$res" || printf '/\n'
}

has_unquoted_brace_group() {
    [[ "$1" =~ \{[^{}]*,[^{}]*\} ]]
}
has_brace_climb_word() {
    local w="$1"
    case "$w" in */*) : ;; *) return 1 ;; esac
    [[ "$w" =~ \{[^{}]*,[^{}]*\} ]] || return 1
    case "$w" in *..*) return 0 ;; esac
    [[ "$w" =~ \{[^{}]*\.[^{}]*\} ]] && return 0
    case "$w" in *.*) [[ "$w" =~ \{,|,\}|,, ]] && return 0 ;; esac
    return 1
}

changes_directory() {
    local out
    out=$(printf '%s' "$1" | grep -E '(^|[^a-z0-9_])(cd|pushd|popd)([^a-z0-9_]|$)') || true
    [ -n "$out" ] && return 0
    out=$(printf '%s' "$2" | grep -E '(^|[^A-Za-z0-9_-])(-C|--chdir)([^A-Za-z0-9_-]|$)') || true
    [ -n "$out" ]
}

_EH=''
_exp_home() {
    # shellcheck disable=SC2088,SC2016 # `~/` and `$HOME` are matched as the literal text typed
    case "$1" in
        '$HOME'|'${HOME}'|'~') _EH=${HOME:-} ;;
        '$HOME/'*) _EH=${HOME:-}/${1#'$HOME/'} ;;
        '${HOME}/'*) _EH=${HOME:-}/${1#'${HOME}/'} ;;
        '~/'*) _EH=${HOME:-}/${1#'~/'} ;;
        *) _EH=$1 ;;
    esac
}

_SLC=''
_settings_leaf_candidates() {
    local leaf="$1" glob="$2" a pat pre rest nc=0 n
    _SLC=''
    case "$leaf" in
        *[*?[]*|*'{'*|*'~'*|*:*|*.|*' '|*'('*|*')'*) : ;;
        *) return 0 ;;
    esac
    a=${leaf%%:*}
    while :; do
        case "$a" in *.|*' ') a=${a%?} ;; *) break ;; esac
    done
    shopt -q nocasematch && nc=1
    shopt -s nocasematch
    if [ "$a" != "$leaf" ]; then
        case "$a" in
            settings.json) _SLC='settings.json' ;;
            settings.local.json) _SLC='settings.local.json' ;;
            settin~[0-9]*.jso) _SLC='settings.json settings.local.json' ;;
        esac
    elif [[ "$leaf" == settin~[0-9]*.jso ]]; then
        _SLC='settings.json settings.local.json'
    fi
    if [ "$glob" = 1 ]; then
        pat=$leaf
        while :; do
            case "$pat" in *'('*) : ;; *) break ;; esac
            pre=${pat%%'('*}
            rest=${pat#*'('}
            case "$pre" in *[@+!?*]) pre=${pre%?} ;; esac
            case "$rest" in *')'*) pat="$pre*${rest##*')'}" ;; *) pat="$pre*$rest" ;; esac
        done
        pat=${pat//[)]/*}
        while :; do
            case "$pat" in *'{'*) : ;; *) break ;; esac
            pre=${pat%%'{'*}
            rest=${pat#*'{'}
            case "$rest" in *'}'*) pat="$pre*${rest#*'}'}" ;; *) pat="$pre*$rest" ;; esac
        done
        pat=${pat//\}/*}
        case "$pat" in *[!*]*) : ;; *) case "$leaf" in *[@+!?*]'('*) : ;; *) pat='' ;; esac ;; esac
        case "$pat" in
            *[*?[]*)
                for n in settings.json settings.local.json; do
                    # shellcheck disable=SC2053 # $pat is the glob, on purpose
                    if [[ "$n" == $pat ]]; then
                        case " $_SLC " in *" $n "*) : ;; *) _SLC="${_SLC:+$_SLC }$n" ;; esac
                    fi
                done
                ;;
        esac
    fi
    [ "$nc" = 1 ] || shopt -u nocasematch
    return 0
}

input=$(cat)
tool_name=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)

cwd=$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null || true)
[ -n "$cwd" ] || cwd="$PWD"

nested_wt_primary=""
case "$cwd" in
    */.claude/worktrees/*) nested_wt_primary=${cwd%%/.claude/worktrees/*} ;;
esac

if [ "$tool_name" = "Bash" ] || [ "$tool_name" = "PowerShell" ]; then
    cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
    cmd_n=$cmd
    SHFMT_NOTE=0
    hd_bsnl=$'\\\n'
    case "$cmd" in
        *"$hd_bsnl"*) ;;
        *'<<'*)
            if { [ -r "$SCRIPT_DIR/../lib/bash-ast.sh" ] && . "$SCRIPT_DIR/../lib/bash-ast.sh"; } 2>/dev/null; then
                hd_rc=0
                hd_pos=$(bash_ast_positions "$cmd" 2>/dev/null) || hd_rc=$? # swallow-ok: the rc is read next
                if [ "$hd_rc" -eq 2 ]; then
                    SHFMT_NOTE=1
                elif [ "$hd_rc" -eq 0 ]; then
                    hd_quoted=false
                    hd_bare="<<([^-[:blank:]'\"\\\\]|(-|-?[[:blank:]]+)[^[:blank:]'\"\\\\])"
                    [[ $cmd =~ $hd_bare ]] || hd_quoted=true
                    hd_text=$(printf '%s' "$hd_pos" | jq --argjson quoted "$hd_quoted" -r '
                        def body_ok: .text != null and (.text | contains("\\") | not);
                        def plain: .opaque == null and (.via | length) == 0 and (.assigns | length) == 0;
                        def gitsub:
                            if .prog == "git" and .argv[0].raw == "git" and all(.argv[]; .t == "lit" and (.g | not))
                            then .argv[1].raw else null end;
                        def reads($f):
                            gitsub == "commit" and ([.argv[].v] as $a
                                | any(range($a | length); $a[.] == "-F" and $a[. + 1] == $f)
                                    and ([$a[] | select(test("^(-[A-Za-z]*F|--fi)"))] | length) == 1);
                        def msg_writer:
                            .prog == "cat" and [.argv[].raw] == ["cat"] and (.redirs | length) == 2
                            and any(.redirs[]; .hdoc and body_ok)
                            and any(.redirs[]; .op == ">" and .fd == null and .w.t == "lit" and (.w.g | not)
                                and (.w.v | test("\\.(txt|md|msg)$"))
                                and (.w.v | test("(^|/)\\.git/|^/(dev|proc)/") | not));
                        def beside:
                            (.redirs | length) == 0
                            and (((.prog == "cd" or .prog == "chmod") and .argv[0].raw == .prog)
                                or ((gitsub | IN("add", "commit", "log", "rev-parse", "status"))
                                    and all(.argv[]; .v | startswith("--ou") | not)));
                        def commit_message:
                            . as $all
                            | [.[] | select(any(.redirs[]?; .hdoc == true))] as $h
                            | $quoted and ($h | length) == 1 and all(.[]; plain)
                                and ($h[0]
                                    | if gitsub == "commit"
                                        then reads("-") and (.redirs | length) == 1 and (.redirs[0] | body_ok and .fd == null)
                                        elif msg_writer then (.redirs[] | select(.hdoc != true) | .w.v) as $f
                                            | any($all[]; reads($f))
                                        else false end)
                                and all(.[]; any(.redirs[]?; .hdoc == true) or beside);
                        if length > 0
                            and ((all(.[]; ((.prog == "cat" and .argv[0].raw == "cat") or (.prog == "tee" and .argv[0].raw == "tee")) and plain
                                    and all(.redirs[]?;
                                        if .hdoc == true then body_ok
                                        else (.op == ">" or .op == ">>") and .w.t == "lit"
                                            and (.w.raw | test("^/(dev|proc)/") | not) end))
                                  and any(.[]; any(.redirs[]?; .hdoc == true)))
                                or commit_message)
                        then [.[] | ([.argv[].raw]
                            + [.redirs[] | select(.hdoc != true) | ((.fd // "") | tostring) + .op + " " + (.w.raw // "")])
                            | join(" ")] | join(" ; ")
                        else empty end' 2>/dev/null) || hd_text="" # swallow-ok: an empty text keeps the whole command
                    if [ -n "$hd_text" ]; then
                        cmd=$hd_text
                        cmd_n=$cmd
                    fi
                fi
            fi
            ;;
    esac
    CD_B=() CD_UNK=${HIMMEL_LSB_CDUNK:-0} CD_DONE=0
    if [ -n "${HIMMEL_LSB_CDB:-}" ]; then
        while IFS= read -r w; do
            [ -z "$w" ] || CD_B[${#CD_B[@]}]=$w
        done <<< "$HIMMEL_LSB_CDB"
    fi
    _cd_add() {
        local t b
        local -a nb
        case "/$1/" in */../*) CD_UNK=1; return 0 ;; esac
        _exp_home "$1"
        t=$_EH
        case "$t" in
            /*|[A-Za-z]:/*|[A-Za-z]:\\*) nb=("$t") ;;
            *)
                nb=("$cwd/$t")
                for b in ${CD_B[@]+"${CD_B[@]}"}; do nb[${#nb[@]}]="$b/$t"; done
                ;;
        esac
        for b in "${nb[@]}"; do CD_B[${#CD_B[@]}]=$b; done
        [ "${#CD_B[@]}" -le 16 ] || CD_UNK=1
    }
    _cd_bases() {
        local i=0 j n s=0 t w
        local -a ws=() sg=() ux=() ro=()
        CD_DONE=1
        [ -z "${CDPATH:-}" ] || CD_UNK=1
        case "${cmd//[\"\'\\]/}" in *CDPATH*) CD_UNK=1 ;; esac
        if [ "$TOK" = 1 ]; then
            while [ "$i" -lt "$ST_N" ]; do
                ws[i]=${ST_W[i]} sg[i]=${ST_S[i]} ro[i]=${ST_RO[i]} ux[i]=0
                [ "${ST_X[i]}" = 0 ] && [ "${ST_G[i]}" = 0 ] || ux[i]=1
                i=$((i + 1))
            done
        else
            case $- in *f*) _had_noglob=1 ;; *) _had_noglob=0 ;; esac
            set -f
            for w in ${cmd_n//[;&|]/ ; }; do
                if [ "$w" = ';' ]; then s=$((s + 1)); continue; fi
                i=${#ws[@]}
                ws[i]=$w sg[i]=$s ro[i]='' ux[i]=0
                case "$w" in *[\$\`*?[\{]*) ux[i]=1 ;; esac
            done
            if [ "$_had_noglob" = 1 ]; then set -f; else set +f; fi
        fi
        n=${#ws[@]} i=0
        while [ "$i" -lt "$n" ]; do
            case "${ws[i]}" in
                popd) CD_UNK=1 ;;
                cd|pushd)
                    t='~' j=$((i + 1))
                    if [ "$TOK" = 1 ]; then
                        # shellcheck disable=SC2016 # literal separator text
                        case "${ST_SEP[sg[i]]-}" in '$('|'`'|'<('|'>(') t='' CD_UNK=1 ;; esac
                    fi
                    while [ -n "$t" ] && [ "$j" -lt "$n" ] && [ "${sg[j]}" = "${sg[i]}" ]; do
                        if [ -n "${ro[j]}" ]; then j=$((j + 1)); continue; fi
                        case "${ws[j]}" in
                            -) t='' CD_UNK=1 ;;
                            -*) j=$((j + 1)); continue ;;
                            *) if [ "${ux[j]}" = 1 ]; then t='' CD_UNK=1; else t=${ws[j]}; fi ;;
                        esac
                        break
                    done
                    [ -z "$t" ] || _cd_add "$t"
                    ;;
            esac
            [ "$CD_UNK" = 0 ] || return 0
            i=$((i + 1))
        done
    }
    if [ "$tool_name" = Bash ]; then
        st_lower "$cmd"
        if st_tokenize "$ST_LOWER"; then
            ST_LW=("${ST_W[@]}") lw_n=$ST_N lw_nseg=$ST_NSEG
            if st_tokenize "$cmd" && [ "$ST_HEREDOC" = 0 ] \
                && [ "$ST_N" = "$lw_n" ] && [ "$ST_NSEG" = "$lw_nseg" ]; then
                if [ "$ST_ANSIC" = 0 ]; then TOK=1; else TOK_ANSIC=1; fi
            fi
        fi
        if [ "$TOK" = 1 ]; then
            widx=0
            while [ "$widx" -lt "$ST_N" ]; do
                if [ "${ST_SEP[ST_S[widx]]-}" = '(' ] \
                    && { [ $((widx + 1)) = "$ST_N" ] || [ "${ST_S[widx + 1]}" != "${ST_S[widx]}" ]; }; then
                    case "${ST_W[widx]}" in '!') ;; *[@+!?*]) TOK=0; break ;; esac
                fi
                widx=$((widx + 1))
            done
        fi
        if [ "$TOK" = 1 ]; then
            case "$ST_LOWER" in *cd*|*pushd*|*popd*) _cd_bases ;; esac
            cdb=''
            for w in ${CD_B[@]+"${CD_B[@]}"}; do cdb=$cdb$w$'\n'; done
            idepth=${HIMMEL_LSB_DEPTH:-0}
            case "$idepth" in '' | *[!0-9]*) idepth=0 ;; esac
            itally=''
            [ "$idepth" = 0 ] || itally=${HIMMEL_LSB_TALLY-}
            _lsb_spend() {
                local spent
                if [ -z "$itally" ]; then
                    [ "$idepth" = 0 ] || return 1
                    itally=$(mktemp "${TMPDIR:-/tmp}/lsb-tally.XXXXXX") || return 1
                    trap 'rm -f "$itally"' EXIT
                fi
                [ -f "$itally" ] && printf x >>"$itally" || return 1
                spent=$(wc -c <"$itally") || return 1
                spent=${spent//[!0-9]/}
                [ -n "$spent" ] && [ "$spent" -le 16 ]
            }
            _lsb_body() {
                [ -n "$1" ] || return 0
                if [ "$idepth" -ge 3 ]; then
                    if [ "${EDIT_LIVE_SETTINGS_OK:-0}" != "1" ]; then
                        deny_message "a $tool_name command" "$cmd" "interpreter bodies (eval, bash -c) nested more than 3 deep are not judged, so they are refused fail-closed; run the innermost command directly"
                        exit 2
                    fi
                elif ! _lsb_spend; then
                    if [ "${EDIT_LIVE_SETTINGS_OK:-0}" != "1" ]; then
                        deny_message "a $tool_name command" "$cmd" "more than 16 nested command bodies (eval, bash -c, env -S, herestrings) in one command are not judged, so they are refused fail-closed; split it into smaller commands"
                        exit 2
                    fi
                elif ! jq -n --arg cmd "$1" --arg cwd "$cwd" \
                    '{tool_name: "Bash", tool_input: {command: $cmd, cwd: $cwd}}' \
                    | HIMMEL_LSB_DEPTH=$((idepth + 1)) HIMMEL_LSB_TALLY=$itally HIMMEL_LSB_CDB=$cdb HIMMEL_LSB_CDUNK=$CD_UNK \
                        bash "$SCRIPT_DIR/${BASH_SOURCE[0]##*/}"; then
                    echo "block-edit-live-settings: the refusal above is for the body of a bash/sh/zsh/dash -c, eval, env -S or herestring in: $cmd" >&2
                    exit 2
                fi
            }
            # shellcheck disable=SC1003,SC2016 # literal \ $ and ' bytes
            _envs_decode() {
                local LC_ALL=C t=$1 n k=0 c e st=u lit='' out='' w='' inw=0 name rest q="'"
                n=${#t}
                ENVS_BODY='' ENVS_FIRST='' ENVS_ENV=0 ENVS_EXP=0
                _envs_flush() {
                    [ -z "$lit" ] || { w="$w'${lit//$q/$q\\$q$q}'"; lit=''; }
                }
                _envs_endword() {
                    _envs_flush
                    if [ "$inw" = 1 ]; then
                        [ -n "$out" ] || ENVS_FIRST=${w//\'/}
                        case "$w" in "'env'" | *"/env'") ENVS_ENV=1 ;; esac
                        out="${out:+$out }${w:-''}"
                    fi
                    w='' inw=0
                }
                while [ "$k" -lt "$n" ]; do
                    c=${t:k:1}
                    k=$((k + 1))
                    case "$st:$c" in
                        u:' ' | u:$'\t' | u:$'\n' | u:$'\v' | u:$'\f' | u:$'\r') _envs_endword ;;
                        u:"'") st=s inw=1 ;;
                        u:'"') st=d inw=1 ;;
                        u:'#') [ "$inw" = 1 ] || return 1; lit=$lit$c ;;
                        s:"'" | d:'"') st=u ;;
                        u:'$' | d:'$')
                            [ "${t:k:1}" = '{' ] || return 1
                            rest=${t:k+1}
                            name=${rest%%\}*}
                            [ "$name" != "$rest" ] || return 1
                            case "$name" in '' | [0-9]* | *[!A-Za-z0-9_]*) return 1 ;; esac
                            k=$((k + ${#name} + 2))
                            _envs_flush
                            w="$w\"\${$name}\"" inw=1 ENVS_EXP=1
                            ;;
                        u:'\' | s:'\' | d:'\')
                            e=${t:k:1}
                            [ -n "$e" ] || return 1
                            k=$((k + 1))
                            case "$st:$e" in
                                [uds]:'\' | [us]:"'" | d:"'" | u:'"' | d:'"' | u:'#' | d:'#' | u:'$' | d:'$') lit=$lit$e inw=1 ;;
                                u:n | d:n) lit=$lit$'\n' inw=1 ;;
                                u:t | d:t) lit=$lit$'\t' inw=1 ;;
                                u:r | d:r) lit=$lit$'\r' inw=1 ;;
                                u:f | d:f) lit=$lit$'\f' inw=1 ;;
                                u:v | d:v) lit=$lit$'\v' inw=1 ;;
                                u:_) _envs_endword ;;
                                d:_) lit="$lit " inw=1 ;;
                                *) return 1 ;;
                            esac
                            ;;
                        *) lit=$lit$c inw=1 ;;
                    esac
                done
                [ "$st" = u ] || return 1
                _envs_endword
                case "$ENVS_FIRST" in -* | *=*) return 1 ;; esac
                ENVS_BODY=$out
            }
            ii=0 iseg=-1 icmd=0 iwr=0 iwn='' ioa=0 ishell=0
            while [ "$ii" -lt "$ST_N" ]; do
                ij=$((ii + 1)) ibw='' icw=0
                if [ "${ST_S[ii]}" != "$iseg" ]; then
                    iseg=${ST_S[ii]} icmd=1 iwr=0 ioa=0
                fi
                if [ "$icmd" = 1 ] && [ -z "${ST_RO[ii]}" ]; then
                    il=${ST_LW[ii]}
                    if [ "$ioa" = 1 ]; then
                        ioa=0
                    elif [ "$iwr" = 1 ] && case "$il" in -* | [0-9]*) true ;; *) false ;; esac; then
                        ! _wrapper_opt_arg "$iwn" "$il" || ioa=1
                        if [ "$iwn" = env ]; then
                            ibnext=-1
                            case "$il" in
                                --s*=*) ibw=${ST_W[ii]#*=} ibnext=$((ii + 1)) ;;
                                --s*) ibw=${ST_W[ii + 1]-} ibnext=$((ii + 2)) ;;
                                --*) ;;
                                *)
                                    iopt=${il#-}
                                    while [ -n "$iopt" ]; do
                                        case "$iopt" in
                                            [uc]*) break ;;
                                            s*)
                                                ibw=${ST_W[ii]:$((${#il} - ${#iopt} + 1))}
                                                ibnext=$((ii + 1))
                                                [ -n "$ibw" ] || { ibw=${ST_W[ii + 1]-}; ibnext=$((ii + 2)); }
                                                break
                                                ;;
                                        esac
                                        iopt=${iopt#?}
                                    done
                                    ;;
                            esac
                            if [ "$ibnext" -ge 0 ]; then
                                ik=$ibnext
                                while [ "$ik" -lt "$ST_N" ] && [ "${ST_S[ik]}" = "$iseg" ]; do
                                    if [ -z "${ST_RO[ik]}" ] && [ "${EDIT_LIVE_SETTINGS_OK:-0}" != "1" ]; then
                                        deny_message "a $tool_name command" "$cmd" "env -S text followed by further operands is spliced with them into one command that is not judged, so it is refused fail-closed; run the command directly"
                                        exit 2
                                    fi
                                    ik=$((ik + 1))
                                done
                            fi
                            ifw=${ibw#"${ibw%%[![:space:]]*}"}
                            ifw=${ifw%%[[:space:]]*}
                            ifw=${ifw//[\'\"]/}
                            case "$ifw" in
                                -* | *=*)
                                    if [ "${EDIT_LIVE_SETTINGS_OK:-0}" != "1" ]; then
                                        deny_message "a $tool_name command" "$cmd" "env -S text whose first word is an env option or NAME=VALUE is re-parsed by env itself and is not judged, so it is refused fail-closed; run the command directly"
                                        exit 2
                                    fi
                                    ;;
                            esac
                            case "$ibw" in
                                *\\* | *\$\{*)
                                    if _envs_decode "$ibw" && [ "$ENVS_ENV" = 0 ] \
                                        && { [ "$ENVS_EXP" = 0 ] \
                                            || case "$ENVS_FIRST" in echo | printf | true | false | pwd | test | cat | ls) true ;; *) false ;; esac; }; then
                                        ibw=$ENVS_BODY
                                    elif [ "${EDIT_LIVE_SETTINGS_OK:-0}" != "1" ]; then
                                        deny_message "a $tool_name command" "$cmd" "env -S text carrying a backslash escape or \${VAR} that is not fully understood (unknown escape, unterminated quote, \${...} beyond a plain name, nested env, a first word that is an env option or NAME=VALUE) is not judged, so it is refused fail-closed; run the command directly"
                                        exit 2
                                    fi
                                    ;;
                            esac
                        fi
                    elif [ "${ST_A[ii]}" != 1 ]; then
                        case "${il##*/}" in
                            if | then | else | elif | do | while | until | '!' | '{') ;;
                            env | sudo | doas | xargs | command | builtin | exec | nohup | nice | ionice | timeout | stdbuf | setsid | taskset | chrt | unbuffer | time | noglob | nocorrect)
                                iwr=1 iwn=${il##*/} ;;
                            *) icmd=0 icw=1 ;;
                        esac
                    fi
                fi
                case "${ST_LW[ii]##*/}" in
                    bash|sh|zsh|dash|ksh|mksh|ash|fish|eval|source|.) ishell=1 ;;
                esac
                case "${ST_LW[ii]##*/}" in
                    bash|sh|zsh|dash|ksh|mksh|ash|fish)
                        ic=0 iskip=0 iunc=0
                        while [ "$ij" -lt "$ST_N" ] && [ "${ST_S[ij]}" = "${ST_S[ii]}" ]; do
                            iw=${ST_W[ij]}
                            ij=$((ij + 1))
                            [ -z "${ST_RO[ij-1]}" ] || continue
                            if [ "$iskip" = 1 ]; then iskip=0; continue; fi
                            case "$iw" in
                                -o|+o|-O|+O|--rcfile|--init-file) iskip=1 iunc=$ic ;;
                                -|--|+c) iunc=1 ;;
                                --*) iunc=$ic ;;
                                -c) iunc=$ic ic=1 ;;
                                [-+]?) iunc=$ic ;;
                                [-+]*) iunc=1 ;;
                                *) [ "$ic" = 0 ] || ibw=$iw; break ;;
                            esac
                            if [ "$iunc" = 1 ]; then
                                ibw='' ix=$((ii + 1))
                                while [ "$ix" -lt "$ST_N" ] && [ "${ST_S[ix]}" = "${ST_S[ii]}" ]; do
                                    [ -n "${ST_RO[ix]}" ] || ibw="${ibw:+$ibw$'\n'}${ST_W[ix]}"
                                    ix=$((ix + 1))
                                done
                                break
                            fi
                        done
                        ;;
                    eval)
                        if [ "$icw" = 1 ]; then
                            while [ "$ij" -lt "$ST_N" ] && [ "${ST_S[ij]}" = "${ST_S[ii]}" ]; do
                                [ -n "${ST_RO[ij]}" ] || ibw="${ibw:+$ibw }${ST_W[ij]}"
                                ij=$((ij + 1))
                            done
                            ii=$((ij - 1))
                        fi
                        ;;
                esac
                _lsb_body "$ibw"
                ii=$((ii + 1))
            done
            if [ "$ishell" = 1 ]; then
                ii=0
                while [ "$ii" -lt "$ST_N" ]; do
                    case "${ST_RO[ii]}" in *'<<<') _lsb_body "${ST_W[ii]}" ;; esac
                    ii=$((ii + 1))
                done
            fi
        fi
    fi
    if [ "$tool_name" = "PowerShell" ]; then
        cmd_n=${cmd_n//$'`\r\n'/}
        cmd_n=${cmd_n//$'`\n'/}
        cmd_n=$(printf '%s' "$cmd_n" | tr "\\\\" '/' | tr -d "\"'\`")
    else
        cmd_n=${cmd_n//$'\\\r\n'/}
        cmd_n=${cmd_n//$'\\\n'/}
        case "$cmd_n" in
            *'$"'*)
                dq=$(printf '%s\n' "$cmd_n" | LC_ALL=C sed -n '/\$"/{s/\$"/"/g;p;}')
                cmd_n=$cmd_n$'\n'$dq
                ;;
        esac
        cmd_n=$(printf '%s' "$cmd_n" | tr -d "\"'\\\\")
    fi
    while :; do
        case "$cmd_n" in
            *//*) cmd_n=${cmd_n//\/\//\/} ;;
            */./*) cmd_n=${cmd_n//\/.\//\/} ;;
            *) break ;;
        esac
    done
    cmd_lc=$(printf '%s' "$cmd_n" | tr '[:upper:]' '[:lower:]')
    # shellcheck disable=SC2016 # literal backtick in a regex bracket, not expansion
    dc_zre='(^|[/[:space:]=:<>|;&(`])([.{*?[][^/[:space:];&|<>()`]*[(#^~`]|\$\(([^()]|\([^()]*\))*\)[^/[:space:];&|<>()`$])|/[@+!]?\([^/[:space:];&<>()`]*[|)#^~]'
    DC_ZFLIP=0 dc_zf=''
    DC_DOTS=0
    case "${cmd_lc//_/}" in
        *dotglob*|*globdots*|*globignore*|*setopt*|*shopt*|*emulate*|*options\[*|*[[:space:]+-]o[[:space:]]*) DC_DOTS=1 ;;
    esac
    dc_zq=0
    [[ $cmd_lc =~ $dc_zre ]] && dc_zq=1
    # shellcheck disable=SC2016 # a literal `$(`, not expansion
    case "${ST_LOWER-}" in *'$('*[\'\"\\]*) dc_zq=1 ;; esac
    if [ "$tool_name" = Bash ] && [ "$dc_zq" = 1 ] \
        && [ "$ST_HEREDOC" = 0 ] && [ "$ST_ANSIC" = 0 ]; then
        _dc_unquoted "$ST_LOWER"
        if [[ $_DCU =~ $dc_zre ]]; then
            _DC_QU=1
            _dc_name_fold "$_DCU"
            _DC_QU=0
            [ "$_DCF" = "$_DCU" ] || TOK=0 DC_ZFLIP=1 dc_zf=$_DCF
        fi
    fi
    dc_fold=1
    if [ "$TOK" = 1 ]; then
        dc_fold=0 widx=0
        while [ "$widx" -lt "$ST_N" ]; do
            if [ "${ST_G[widx]}" = 1 ] || [ "${ST_X[widx]}" = 1 ]; then
                _DC_XONLY=1
                [ "${ST_G[widx]}" = 0 ] || _DC_XONLY=0
                _dc_name_fold "${ST_LW[widx]}"
                _DC_XONLY=0
                [ "$_DCF" = "${ST_LW[widx]}" ] || dc_fold=1
                ST_LW[widx]=$_DCF
            fi
            widx=$((widx + 1))
        done
    fi
    if [ "$dc_fold" = 1 ]; then
        if [ "$TOK" = 0 ] && [ "$tool_name" = Bash ] \
            && _dc_data_bodies "$cmd_lc" "$cmd"; then
            _DC_MAIN=1
            _dc_name_fold "$_DCBD"
            _DC_MAIN=0
            dc_mf=$_DCF
            _dc_name_fold "$_DCNB"
            cmd_lc=$(paste -d '\0' <(printf '%s\n' "$dc_mf") <(printf '%s\n' "$_DCF"))
        else
            _dc_name_fold "$cmd_lc"
            cmd_lc=$_DCF
        fi
    fi
    [ "$DC_ZFLIP" = 0 ] || cmd_lc=$cmd_lc$'\n'$dc_zf

    mentions_settings=0
    set_lc=$cmd_lc
    HOST_GH=0 HOST_TXT=0
    if _host_text_masked; then
        if [ "$HOST_GH" = 1 ]; then set_lc=$HOST_LC; elif [ "$HOST_TXT" = 1 ]; then set_lc=$HOST_TLC; fi
    fi
    case "$set_lc" in
        *settings.json*|*settings.local.json*) mentions_settings=1 ;;
    esac

    ansi_c=0
    cmd_j=${cmd//$'\\\r\n'/}
    cmd_j=${cmd_j//$'\\\n'/}
    case "$cmd_j" in
        *"\$'"*)
            case "$cmd_lc" in
                *settings*|*claude*)
                    if [ "$TOK" = 1 ] && [ "$cmd_j" = "$cmd" ] \
                        && ! _ansi_in_param_brace "$cmd" \
                        && _tok_no_shell_ok; then
                        :
                    elif [ "$TOK_ANSIC" = 1 ] && [ "$cmd_j" = "$cmd" ] \
                        && ! _ansi_in_param_brace "$cmd" && _tok_no_shell_ok \
                        && _ansi_words_inert "$cmd_j"; then
                        :
                    elif [ "$TOK" = 1 ] && [ "$cmd_j" = "$cmd" ] \
                        && ! _ansi_in_param_brace "$cmd" \
                        && _ansi_only_pattern_ends "$cmd"; then
                        :
                    else
                        ansi_c=1; mentions_settings=1
                    fi
                    ;;
            esac
            ;;
    esac

    write_verb=0
    UJ_DEST=()
    GH_WRITE=0
    has_write_verb_or_target_flag "$cmd_lc" "$cmd_n" && write_verb=1

    dir_dest=0
    if mentions_dot_claude_dir_dest "$cmd_lc" && [ "$write_verb" = 1 ]; then
        dir_dest=1
    fi

    _NC_ON=0
    if shopt -q nocasematch; then _NC_ON=1; fi
    _COO_SEEN=$'\n'
    _coo_fork_check() {
        local w="$1" result seen=0
        case "$w" in
            *$'\n'*) ;;
            *)
                if [ "$_NC_ON" = 1 ]; then shopt -u nocasematch; fi
                case "$_COO_SEEN" in *$'\n'"$w"$'\n'*) seen=1 ;; esac
                if [ "$_NC_ON" = 1 ]; then shopt -s nocasematch; fi
                [ "$seen" = 0 ] || return 0
                _COO_SEEN=$_COO_SEEN$w$'\n'
                ;;
        esac
        result=$(check_claude_dir_target "$w")
        case "$result" in
            deny\ registry\ *) symlink_dest=1 registry_dest=1 ;;
            deny\ agy\ *) symlink_dest=1 agy_dest=1 ;;
            deny\ harness\ *) symlink_dest=1 harness_dest=1 ;;
            deny\ t3\ *) symlink_dest=1 t3_dest=1 ;;
            deny\ profiles\ *) symlink_dest=1 prof_t3=1 ;;
            deny\ *) symlink_dest=1 ;;
        esac
    }
    _check_one_operand() {
        local w="$1" resolved wabs wparent wleaf
        [ -n "$w" ] || return 0
        if [ -n "$nested_wt_primary" ]; then
            case "$w" in
                *..*)
                    resolved=$(lex_resolve "$cwd" "$w")
                    case "$resolved" in
                        "$nested_wt_primary/.claude/worktrees"|"$nested_wt_primary/.claude/worktrees/"*) : ;;
                        "$nested_wt_primary/.claude"|"$nested_wt_primary/.claude/"*) dirdest_climb=1 ;;
                    esac
                    ;;
            esac
        fi
        case "$w" in
            /*|[A-Za-z]:/*|[A-Za-z]:\\*) wabs="$w" ;;
            *) wabs="$cwd/$w" ;;
        esac
        if [ -e "$wabs" ] || [ -L "$wabs" ]; then
            _coo_fork_check "$w"
            return
        fi
        case "$wabs" in
            *[sS][eE][sS][sS][iI][oO][nN][sS]/*)
                wparent="${wabs%/*}"
                if [ -e "$wparent" ]; then
                    _coo_fork_check "$w"
                fi
                return
                ;;
        esac
        wleaf="${wabs##*/}"
        case "$wleaf" in
            [sS][eE][tT][tT][iI][nN][gG][sS].[jJ][sS][oO][nN]) : ;;
            [sS][eE][tT][tT][iI][nN][gG][sS].[lL][oO][cC][aA][lL].[jJ][sS][oO][nN]) : ;;
            *) return ;;
        esac
        wparent="${wabs%/*}"
        [ -n "$wparent" ] || wparent="/"
        if [ -e "$wparent" ]; then
            _coo_fork_check "$w"
        fi
    }
    _check_write_operand() {
        local w="$1" cand='' lname longopt='--target-directory'
        _check_one_operand "$w"
        case "$w" in
            of=*) cand=${w#of=} ;;
            --t*=*)
                lname=${w%%=*}
                case "$longopt" in "$lname"*) cand=${w#*=} ;; esac
                ;;
            --*) : ;;
            -*t*) cand=${w#-*t} ;;
        esac
        [ -z "$cand" ] || _check_one_operand "$cand"
    }
    dirdest_climb=0
    symlink_dest=0
    t3_dest=0
    registry_dest=0
    agy_dest=0
    harness_dest=0
    prof_t3=0 prof_dir=0
    fence_paths
    op_scan=0
    if [ "$write_verb" = 1 ]; then
        op_scan=1
    elif [ "$TOK" = 1 ]; then
        op_scan=2
    else
        case "$cmd_n" in *'>'*) op_scan=1 ;; esac
    fi
    if [ "$op_scan" != 0 ]; then
        if [ "$TOK" = 1 ]; then
            widx=0
            while [ "$widx" -lt "$ST_N" ]; do
                if [ "$op_scan" = 1 ]; then
                    _check_write_operand "${ST_W[widx]}"
                else
                    case "${ST_RO[widx]}" in *'>'*) _check_write_operand "${ST_W[widx]}" ;; esac
                fi
                widx=$((widx + 1))
            done
        else
            case $- in
                *f*) _had_noglob=1 ;;
                *) _had_noglob=0 ;;
            esac
            set -f
            for w in $cmd_n; do
                _check_write_operand "$w"
            done
            if [ "$_had_noglob" = 1 ]; then
                set -f
            else
                set +f
            fi
        fi
    fi
    if [ "$GH_WRITE" = 1 ]; then _check_one_operand .; fi
    if [ "$write_verb" = 0 ]; then
        for w in ${UJ_DEST[@]+"${UJ_DEST[@]}"}; do
            _check_write_operand "$w"
        done
    fi

    variant_dest=0
    _cv_op() {
        _check_one_operand "$1"
        case "/$1/" in */../*) _check_one_operand "$(lex_resolve "$cwd" "$1")" ;; esac
    }
    _CV_SEEN=$'\n'
    _check_variant() {
        local w="$1" glob="$2" rd="${3:-0}" dir leaf n sd seen=0
        [ "$variant_dest" = 0 ] || return 0
        case "$w" in
            */*) dir=${w%/*}; leaf=${w##*/}; [ -n "$dir" ] || dir=/ ;;
            *) dir=.; leaf=$w ;;
        esac
        _settings_leaf_candidates "$leaf" "$glob"
        [ -n "$_SLC" ] || return 0
        case "$w" in
            *$'\n'*) ;;
            *)
                if [ "$_NC_ON" = 1 ]; then shopt -u nocasematch; fi
                case "$_CV_SEEN" in *$'\n'"$w|$glob|$rd"$'\n'*) seen=1 ;; esac
                if [ "$_NC_ON" = 1 ]; then shopt -s nocasematch; fi
                [ "$seen" = 0 ] || return 0
                _CV_SEEN="$_CV_SEEN$w|$glob|$rd"$'\n'
                ;;
        esac
        _dc_name_fold "$dir"
        _exp_home "$_DCF"
        dir=$_EH
        for n in $_SLC; do
            sd=$symlink_dest
            symlink_dest=0
            _cv_op "${dir%/}/$n"
            case "$dir" in
                /*|[A-Za-z]:/*|[A-Za-z]:\\*) ;;
                *)
                    if [ "$rd" = 0 ]; then
                        [ "$CD_UNK" = 0 ] || symlink_dest=1
                        for b in ${CD_B[@]+"${CD_B[@]}"}; do
                            _cv_op "$b/${dir%/}/$n"
                        done
                    fi
                    ;;
            esac
            [ "$symlink_dest" = 0 ] || variant_dest=1
            symlink_dest=$sd
        done
    }
    _tree_copy_seg() {
        local v=$1 i n=${#OPW[@]} w d='' base hit=0 tnext=0 sd
        local -a pos=()
        i=$((v + 1))
        while [ "$i" -lt "$n" ]; do
            w=${OPW[i]}
            if [ "$TOK" = 1 ]; then
                [ "${ST_S[i]}" = "${ST_S[v]}" ] || break
                if [ -n "${ST_RO[i]}" ]; then i=$((i + 1)); continue; fi
            else
                case "$w" in
                    ';'|'&'|'&&'|'|'|'||'|'|&') break ;;
                    *'>'*|*'<'*) i=$((i + 1)); continue ;;
                    *[\;\&\|]) w=${w%?}; i=$n ;;
                esac
            fi
            i=$((i + 1))
            if [ "$tnext" = 1 ]; then d=$w; tnext=0; continue; fi
            case "$w" in
                '') continue ;;
                --target-directory=*) d=${w#*=}; continue ;;
                --target-directory) tnext=1; continue ;;
                -*)
                    if [ "${OPW[v]##*/}" = cp ]; then
                        case "$w" in
                            -[!-]*) case "${w#-}" in *t*) if [ -z "${w#*t}" ]; then tnext=1; else d=${w#*t}; fi ;; esac ;;
                        esac
                    fi
                    continue
                    ;;
            esac
            pos[${#pos[@]}]=$w
        done
        if [ -z "$d" ] && [ "${#pos[@]}" -gt 0 ]; then
            d=${pos[${#pos[@]}-1]}
            unset "pos[${#pos[@]}-1]"
        fi
        [ -n "$d" ] || return 0
        for w in ${pos[@]+"${pos[@]}"}; do
            _exp_home "$w"
            case "$_EH" in /*|[A-Za-z]:/*|[A-Za-z]:\\*) base=$_EH ;; *) base="$cwd/$_EH" ;; esac
            if [ -d "$base" ] && { [ -e "$base/.claude/settings.json" ] || [ -e "$base/.claude/settings.local.json" ]; }; then
                hit=1
                break
            fi
        done
        [ "$hit" = 1 ] || return 0
        _exp_home "$d"
        sd=$symlink_dest
        symlink_dest=0
        _check_one_operand "${_EH%/}/.claude/settings.json"
        [ "$symlink_dest" = 0 ] || { variant_dest=1; tree_dest=$d; }
        symlink_dest=$sd
    }
    _check_tree_copy() {
        local i=0 n=${#OPW[@]}
        while [ "$i" -lt "$n" ]; do
            case "${OPW[i]##*/}" in cp|rsync) _tree_copy_seg "$i" ;; esac
            i=$((i + 1))
        done
    }
    OPW=()
    OPG=()
    if [ "$TOK" = 1 ]; then
        if [ "$ST_N" -gt 0 ]; then
            OPW=("${ST_W[@]}")
            OPG=("${ST_G[@]}")
        fi
    else
        case $- in *f*) _had_noglob=1 ;; *) _had_noglob=0 ;; esac
        set -f
        for w in $cmd_n; do OPW[${#OPW[@]}]=$w; OPG[${#OPG[@]}]=1; done
        if [ "$_had_noglob" = 1 ]; then set -f; else set +f; fi
    fi
    [ "$CD_DONE" = 1 ] || case "$cmd_lc" in *cd*|*pushd*|*popd*) _cd_bases ;; esac
    SEGRD=()
    if [ "$TOK" = 1 ]; then
        widx=0
        while [ "$widx" -lt "$ST_N" ]; do
            w=${ST_S[widx]}
            if [ -z "${SEGRD[w]-}" ] && [ -z "${ST_RO[widx]}" ] && [ "${ST_A[widx]}" = 0 ]; then
                SEGRD[w]=0
                if [ "${ST_X[widx]}" = 0 ] && [ "${ST_G[widx]}" = 0 ]; then
                    case "${ST_LW[widx]}" in ls|cat|head|tail|grep|wc|diff|cut) SEGRD[w]=1 ;; esac
                fi
            fi
            widx=$((widx + 1))
        done
    fi
    widx=0
    while [ "$widx" -lt "${#OPW[@]}" ]; do
        rd=0
        if [ "$TOK" = 1 ] && [ -z "${ST_RO[widx]}" ] && [ "${SEGRD[ST_S[widx]]-0}" = 1 ]; then rd=1; fi
        _check_variant "${OPW[widx]}" "${OPG[widx]}" "$rd"
        if [ "$TOK" = 0 ]; then
            w=${OPW[widx]}
            case "$w" in *'('*) w=${w//[;&<>]/ } ;; *) w=${w//[;&|<>]/ } ;; esac
            if [ "$w" != "${OPW[widx]}" ]; then
                set -f
                for w in $w; do _check_variant "$w" 1; done
                if [ "$_had_noglob" = 1 ]; then set -f; else set +f; fi
            fi
        fi
        widx=$((widx + 1))
    done
    [ "$write_verb" = 0 ] || _check_tree_copy

    brace_dir_dest=0
    if has_unquoted_brace_group "$cmd_n" \
        && { [ "$mentions_settings" = "1" ] \
            || { [ "$write_verb" = 1 ] && { [ "$dir_dest" = "1" ] || [ -n "$nested_wt_primary" ]; }; }; }; then
        brace_dir_dest=1
        if [ "$mentions_settings" = 0 ] && [ "$TOK" = 1 ]; then
            brace_dir_dest=0 widx=0
            while [ "$widx" -lt "$ST_N" ]; do
                w=${ST_W[widx]}
                if [ "${ST_G[widx]}" = 1 ] && has_unquoted_brace_group "$w"; then
                    if has_brace_climb_word "$w"; then brace_dir_dest=1; break; fi
                    case "$w" in */*) case "${w%/*}" in *'{'*) brace_dir_dest=1; break ;; esac ;; esac
                fi
                widx=$((widx + 1))
            done
        fi
    fi
    if [ "$brace_dir_dest" = 0 ] && [ "$write_verb" = 0 ] && [ -n "$nested_wt_primary" ] \
        && has_unquoted_brace_group "$cmd_n"; then
        if [ "$TOK" = 1 ]; then
            widx=0
            while [ "$widx" -lt "$ST_N" ]; do
                if [ "${ST_G[widx]}" = 1 ] && has_brace_climb_word "${ST_W[widx]}"; then brace_dir_dest=1; break; fi
                widx=$((widx + 1))
            done
        else
            case $- in *f*) _had_noglob=1 ;; *) _had_noglob=0 ;; esac
            set -f
            for w in $cmd_n; do
                if has_brace_climb_word "$w"; then brace_dir_dest=1; break; fi
            done
            if [ "$_had_noglob" = 1 ]; then set -f; else set +f; fi
        fi
    fi

    if interp_home_write "$(printf '%s' "$cmd" | tr '[:upper:]' '[:lower:]')" \
        && [ "${EDIT_LIVE_SETTINGS_OK:-0}" != "1" ] \
        && ! python_heredoc_scratch_write "$cmd"; then
        deny_message "a $tool_name command" "$cmd" "an interpreter (python/node/perl/ruby) both reads the home directory (expanduser, homedir(), Path.home(), \$ENV{HOME}, os.environ['HOME']) and writes a file, so it can build ~/.claude/settings*.json at run time; write the file from a worktree path instead"
        exit 2
    fi

    if [ "$t3_dest" = 0 ] && mentions_t3_settings "$cmd_lc"; then
        t3_dest=1
    fi
    if [ "$t3_dest" = 0 ] && [ "$write_verb" = 1 ] && mentions_t3_dir_dest "$cmd_lc"; then
        t3_dest=1
    fi
    if [ "$registry_dest" = 0 ]; then
        reg_lc=$cmd_lc
        if _host_text_masked; then reg_lc=$HOST_LC; fi
        if mentions_claude_registry "$reg_lc"; then registry_dest=1; fi
    fi
    if [ "$agy_dest" = 0 ] && mentions_agy_live_config "$cmd_lc"; then
        agy_dest=1
    fi
    if [ "$agy_dest" = 0 ] && agy_cli_writes; then
        agy_dest=1
    fi
    if [ "$harness_dest" = 0 ] && { mentions_harness_registry "$cmd_lc" || cwd_in_harness_registry; }; then
        harness_dest=1
    fi
    profiles_scan

    if [ "$mentions_settings" = "0" ] && [ "$dir_dest" = "0" ] && [ "$dirdest_climb" = "0" ] \
        && [ "$symlink_dest" = "0" ] && [ "$brace_dir_dest" = "0" ] && [ "$variant_dest" = "0" ] \
        && [ "$t3_dest" = "0" ] && [ "$registry_dest" = "0" ] && [ "$agy_dest" = "0" ] \
        && [ "$harness_dest" = "0" ] && [ "$prof_t3" = "0" ] && [ "$prof_dir" = "0" ]; then
        exit 0
    fi

    resolve_repo_context

    live=0
    if [ "$is_primary_cwd" = "1" ] || [ "$ansi_c" = "1" ] || [ "$dirdest_climb" = "1" ] \
        || [ "$symlink_dest" = "1" ] || [ "$brace_dir_dest" = "1" ] || [ "$variant_dest" = "1" ] \
        || [ "$t3_dest" = "1" ] || [ "$registry_dest" = "1" ] || [ "$agy_dest" = "1" ] \
        || [ "$harness_dest" = "1" ] || [ "$prof_t3" = "1" ] || [ "$prof_dir" = "1" ]; then
        live=1
    elif changes_directory "$cmd_lc" "$cmd_n"; then
        live=1
    else
        if has_traversal_dots "$cmd_lc"; then
            live=1
        fi
        if [ "$live" = "0" ] && mentions_primary_or_home "$cmd_lc"; then
            live=1
        elif [ "$live" = "0" ] && [ -z "$primary_root_lc" ]; then
            live=1
        fi
    fi

    if [ "$live" = "0" ]; then
        exit 0
    fi

    _RO_LS=1
    if [ "$TOK" = 1 ] && [ "$dir_dest" = "1" ] && [ "$dirdest_climb" = "0" ] \
        && [ "$symlink_dest" = "0" ] && [ "$brace_dir_dest" = "0" ] \
        && [ "$mentions_settings" = "0" ] && [ "$variant_dest" = "0" ] && [ "$t3_dest" = "0" ] \
        && [ "$registry_dest" = "0" ] && [ "$agy_dest" = "0" ] && [ "$harness_dest" = "0" ] \
        && [ "$prof_t3" = "0" ] && [ "$prof_dir" = "0" ]; then
        _tok_readonly_ok && exit 0
    fi
    if [ "$prof_dir" = "0" ] && { [ "$mentions_settings" = "1" ] || [ "$variant_dest" = "1" ] || [ "$t3_dest" = "1" ] \
        || [ "$registry_dest" = "1" ] || [ "$agy_dest" = "1" ] || [ "$harness_dest" = "1" ] || [ "$prof_t3" = "1" ]; }; then
        if [ "$TOK" = 1 ]; then
            _tok_readonly_ok && exit 0
        elif is_readonly_allowlisted "$cmd_lc"; then
            exit 0
        fi
        python_heredoc_readonly "$cmd" && exit 0
        python_heredoc_scratch_write "$cmd" && exit 0
    fi

    if [ "${EDIT_LIVE_SETTINGS_OK:-0}" = "1" ]; then
        exit 0
    fi

    if [ "$registry_dest" = "1" ]; then
        registry_deny_message "a $tool_name command" "$cmd"
    elif [ "$agy_dest" = "1" ]; then
        agy_deny_message "a $tool_name command" "$cmd"
    elif [ "$t3_dest" = "1" ]; then
        t3_deny_message "a $tool_name command" "$cmd"
    elif [ "$harness_dest" = "1" ]; then
        harness_deny_message "a $tool_name command" "$cmd"
    elif [ "$prof_t3" = "1" ] || [ "$prof_dir" = "1" ]; then
        profiles_deny_message "a $tool_name command" "$cmd"
    elif [ "$mentions_settings" = "0" ] && [ "$variant_dest" = "1" ]; then
        deny_message "a $tool_name command" "$cmd" "a word can spell a live settings.json/settings.local.json (a glob, brace or bracket leaf, a Windows alias such as a trailing dot, ::\$DATA or an 8.3 name, or a recursive cp/rsync of a tree carrying .claude/settings*.json into the directory above a live .claude)"
        _say_operand
    elif [ "$mentions_settings" = "1" ]; then
        deny_message "a $tool_name command" "$cmd" "the command text names a live settings.json/settings.local.json (worktree-relative spellings of the worktree's OWN copy are exempt; this one resolves to the primary checkout or \$HOME)"
        _say_operand
    else
        deny_message "a $tool_name command" "$cmd" "the command targets the primary checkout's .claude/ directory itself (cp/mv/install/rsync/ln/dd/tee/truncate/tar/gtar/bsdtar/unzip, git checkout/restore, or a -t/--target-directory destination)"
        _say_operand
    fi
    exit 2
fi

target=$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // .tool_input.path // empty' 2>/dev/null || true)
[ -n "$target" ] || exit 0

fence_paths
result=$(check_target "$target")
case "$result" in
    deny\ registry\ *)
        if [ "${EDIT_LIVE_SETTINGS_OK:-0}" = "1" ]; then
            exit 0
        fi
        registry_deny_message "$tool_name" "$target"
        exit 2
        ;;
    deny\ agy\ *)
        if [ "${EDIT_LIVE_SETTINGS_OK:-0}" = "1" ]; then
            exit 0
        fi
        agy_deny_message "$tool_name" "$target"
        exit 2
        ;;
    deny\ t3\ *)
        if [ "${EDIT_LIVE_SETTINGS_OK:-0}" = "1" ]; then
            exit 0
        fi
        t3_deny_message "$tool_name" "$target"
        exit 2
        ;;
    deny\ profiles\ *)
        if [ "${EDIT_LIVE_SETTINGS_OK:-0}" = "1" ]; then
            exit 0
        fi
        profiles_deny_message "$tool_name" "$target"
        exit 2
        ;;
    deny\ harness\ *)
        if [ "${EDIT_LIVE_SETTINGS_OK:-0}" = "1" ]; then
            exit 0
        fi
        harness_deny_message "$tool_name" "$target"
        exit 2
        ;;
    deny\ *)
        if [ "${EDIT_LIVE_SETTINGS_OK:-0}" = "1" ]; then
            exit 0
        fi
        deny_message "$tool_name" "$target" "${result#deny }"
        exit 2
        ;;
    unknown)
        echo "block-edit-live-settings: canonicalisation failed for '$target' — refusing to evaluate" >&2
        exit 2
        ;;
    *)
        exit 0
        ;;
esac
