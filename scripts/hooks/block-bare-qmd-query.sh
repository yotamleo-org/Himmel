#!/usr/bin/env bash
# PreToolUse hook for Bash.
#
# An agent's bare `qmd query|search|vsearch` in Bash
# can orphan a GPU-bound bun process for hours. The qmd launcher is a node
# trampoline that forwards no signals, so whatever kills it — the Bash tool's
# own timeout, a `timeout 60` prefix, the session ending — leaves the bun child
# running, reparented to init. Five such orphans ran at ~99 % CPU and up to
# 4.4 GB of VRAM for ~15 h. The himmel scripts route qmd through
# scripts/lib/qmd-bounded.sh, which kills the whole process group; this guard
# sends ad-hoc agent calls there too.
#
# REFUSED: the search verbs (`query`, `search`, `vsearch` — the ones that load
# models) when qmd is the invoked program, reached directly or through the
# launcher chain (`bun …/qmd.ts`, `node …/bin/qmd`, `bunx @tobilu/qmd`), behind
# any of the wrappers below. `timeout`, `nice`, `env` and the like are wrappers,
# NOT bounds: plain timeout(1) is exactly what fails to reap bun.
# ALLOWED: every other qmd verb (`status`, `update`, `embed`, `collection`,
# `get`, …); `bash …/qmd-bounded.sh <verb> …`, whose program is the wrapper
# script; a `qmd_bounded <secs> qmd query …` call inside a sourced script, where
# qmd is an argument and not the program; and a mere mention (`grep "qmd
# query"`, `echo qmd query`).
#
# The grammar is block-git-stash.sh's command-position shape, with
# a wider wrapper set because the wrapper is the evasion here. It is a regex,
# not a shell parser, with the siblings' residuals in both directions: a
# separator inside quoted data (`git commit -m "a; qmd query b"`) reads as a
# command boundary and is a false DENY — the safe direction — and variable
# indirection (`q=qmd; $q query`) is a miss. The reader-only exemption drops
# that false DENY where every command run is a reader (readers_only below):
# `grep -E 'a|qmd query' f | head` is a pattern, not a boundary.
#
# The regex also runs over the command's words after bash-style
# quote removal (qmd_words below), so a verb or program spelled through
# quote-splitting (`qmd "qu"ery`), `$'…'` (`qmd $'\x71uery'`) or a backslash
# (`qmd \query`, `q"md" query`) is refused, and `qmd "query"" notes"` — the
# one argument `query notes` — is not.
#
# The command-position model (scripts/lib/bash-ast.sh) reads the command first
# when it names qmd: a position that runs qmd with a search verb (brace
# expansion included) is refused, and a command in which no position names qmd
# except a wrapper that runs another program is allowed. Anything else — any
# other position naming qmd in its arguments or heredoc, an assignment, an opaque
# position, an interpreter with no literal body, a pipe consumer beside a
# mention, a command over 8 KiB — is left to the regex reader below.
# find's -exec, -execdir, -ok and -okdir argv is a program, so the model reads each
# one as its own position: those four actions are all find has that run a program.
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 - allow
#   2 - block; stderr is shown to the model/user
#
# Bypass: set QMD_UNBOUNDED_OK=1 in the shell that launched the agent.
# Session-sticky; restart without it to re-enable the guard.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail

# shellcheck disable=SC2154 # rc is assigned inside the trap string.
trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then exit 2; fi' EXIT

if [ "${QMD_UNBOUNDED_OK:-0}" = "1" ]; then
    exit 0
fi

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-bare-qmd-query.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    echo "block-bare-qmd-query: jq not on PATH - refusing to evaluate; install jq" >&2
    exit 2
fi

input=""
IFS= read -r -d '' input 2>/dev/null || true
case "$input" in
    *[![:space:]]*) ;;
    *) echo "block-bare-qmd-query: empty/blank stdin - failing closed" >&2; exit 2 ;;
esac
if ! result=$(jq -r 'if (. == null or . == false) then error("bad-shape") else ((try (.tool_input | if has("command") and .command != null then .command else .cmd end) catch null) as $c | if ($c != null and ($c|type) != "string") then error("non-string-command") else (((try (.tool_name) catch null) // "" | tostring) + "\n" + ($c // "")) end) end' <<<"$input" 2>/dev/null); then
    echo "block-bare-qmd-query: malformed/truncated JSON on stdin - failing closed" >&2
    exit 2
fi
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"
case "$tool" in
    Bash|"") ;;
    *) exit 0 ;;
esac

[ -z "$cmd" ] && exit 0

case "${BASH_SOURCE[0]}" in
    */*) _gee_lib=${BASH_SOURCE[0]%/*}/../lib/guard-empty-expansion.sh ;;
    *) _gee_lib=../lib/guard-empty-expansion.sh ;;
esac
# shellcheck source=../lib/guard-empty-expansion.sh
if ! { [ -r "$_gee_lib" ] && . "$_gee_lib"; } 2>/dev/null; then
    echo "block-bare-qmd-query: cannot load $_gee_lib - failing closed" >&2
    exit 2
fi
guard_expansion_recheck "${BASH_SOURCE[0]}" "$input" "$cmd" 'qmd' || exit 2

# shellcheck disable=SC1003,SC2016 # literal backslash, $ and ` bytes
qmd_words() {
    local LC_ALL=C
    local s="$1" out='' dec='' ctx='' top='' c c2 d v dv i=0 n ws=1 drop k qp='' emp=0 m ro rd pc nc
    n=${#s}
    [ "$n" -le 16384 ] || return 1
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        c2=${s:i+1:1}
        top=''
        [ -z "$ctx" ] || top=${ctx:${#ctx}-1:1}
        case "$top$c" in [SD]\'|[SD]\") qp="$qp $i" ;; esac
        if [ "$top" = S ]; then
            if [ "$c" = "'" ]; then
                ctx=${ctx%?}
                if [ "$emp" = 1 ]; then out=$out$'\001' dec=$dec$'\001' emp=0; fi
            else
                emp=0; _qw_q "$c"
            fi
            i=$((i + 1))
            continue
        fi
        if [ "$top" = D ]; then
            if [ "$c" != '"' ] && { [ "$c" != '\' ] || [ "$c2" != $'\n' ]; }; then emp=0; fi
            case "$c" in
                '"')
                    ctx=${ctx%?}; ws=0; i=$((i + 1))
                    if [ "$emp" = 1 ]; then out=$out$'\001' dec=$dec$'\001' emp=0; fi
                    ;;
                '\')
                    case "$c2" in
                        '$'|'`'|'"'|'\') _qw_q "$c2"; i=$((i + 2)) ;;
                        $'\n') i=$((i + 2)) ;;
                        *) _qw_q '\'; i=$((i + 1)) ;;
                    esac
                    ;;
                '$')
                    if [ "$c2" = '(' ]; then
                        out=$out'$(' dec=$dec'$('; ctx=${ctx}P; ws=1; i=$((i + 2))
                    else
                        out=$out'$' dec=$dec'$'; i=$((i + 1))
                    fi
                    ;;
                '`') out=$out'`' dec=$dec'`'; ctx=${ctx}B; ws=1; i=$((i + 1)) ;;
                *) _qw_q "$c"; i=$((i + 1)) ;;
            esac
            continue
        fi
        case "$c" in
            "'") ctx=${ctx}S; ws=0; emp=1; i=$((i + 1)) ;;
            '"') ctx=${ctx}D; ws=0; emp=1; i=$((i + 1)) ;;
            '\')
                case "$c2" in
                    $'\n') ;;
                    '') _qw_q '\' ;;
                    *) _qw_q "$c2"; ws=0 ;;
                esac
                i=$((i + 2))
                ;;
            '$')
                ws=0
                if [ "$c2" = '"' ]; then
                    ctx=${ctx}D; emp=1; i=$((i + 2))
                elif [ "$c2" = '(' ] && [ "${s:i+2:1}" = '(' ]; then
                    k=$((i + 3)) d=2
                    while [ "$d" -gt 0 ]; do
                        [ "$k" -lt "$n" ] || return 1
                        case "${s:k:1}" in
                            '(') d=$((d + 1)) ;;
                            ')') d=$((d - 1)) ;;
                            "'"|'"'|'\'|'`') return 1 ;;
                            '$') [ "${s:k+1:1}" != '(' ] || return 1 ;;
                        esac
                        k=$((k + 1))
                    done
                    [ "${s:k-2:1}" = ')' ] || return 1
                    out=${out}0 dec=${dec}0; i=$k
                elif [ "$c2" = "'" ]; then
                    i=$((i + 2)) drop=0 m=${#out}
                    while :; do
                        [ "$i" -lt "$n" ] || return 1
                        c=${s:i:1}
                        case "$c" in "'"|'"') qp="$qp $i" ;; esac
                        if [ "$c" = "'" ]; then
                            if [ "${#out}" -eq "$m" ]; then out=$out$'\001' dec=$dec$'\001'; fi
                            i=$((i + 1)); break
                        fi
                        if [ "$c" != '\' ]; then
                            [ "$drop" = 1 ] || _qw_q "$c"
                            i=$((i + 1))
                            continue
                        fi
                        c2=${s:i+1:1}
                        v=-1 k=0 dv=''
                        case "$c2" in
                            [0-7])
                                d=$c2 k=2
                                while [ "$k" -lt 4 ]; do
                                    case "${s:i+k:1}" in [0-7]) d=$d${s:i+k:1}; k=$((k + 1)) ;; *) break ;; esac
                                done
                                v=$(( 8#$d & 255 ))
                                ;;
                            x|u|U)
                                case "$c2" in x) d=2 ;; u) d=4 ;; U) d=8 ;; esac
                                v='' k=2
                                while [ "$k" -lt $((d + 2)) ]; do
                                    case "${s:i+k:1}" in [0-9a-fA-F]) v=$v${s:i+k:1}; k=$((k + 1)) ;; *) break ;; esac
                                done
                                if [ -n "$v" ]; then
                                    v=$(( 16#$v ))
                                    [ "$c2" != x ] || v=$(( v & 255 ))
                                else
                                    v=-1 k=1
                                fi
                                ;;
                            c)
                                case "${s:i+2:1}" in
                                    "'"|'') return 1 ;;
                                    '@'|'`'|' ') v=0 k=3 ;;
                                    *)
                                        printf -v dv '%d' "'${s:i+2:1}"; dv=$(( dv & 31 ))
                                        if [ "$dv" = 9 ] || [ "$dv" = 10 ]; then v=1 k=3; else v=-2 k=2 dv=''; fi
                                        ;;
                                esac
                                ;;
                            C|M)
                                case "${s:i+2:1}${s:i+3:1}" in
                                    -"'"|-'\'|-) v=-3 k=3 ;;
                                    -?)
                                        v=1 k=4
                                        if [ "$c2" = C ]; then
                                            printf -v dv '%d' "'${s:i+3:1}"; dv=$(( dv & 31 ))
                                            [ "$dv" = 9 ] || [ "$dv" = 10 ] || dv=''
                                        fi
                                        ;;
                                    *) v=-3 k=2 ;;
                                esac
                                ;;
                            n) v=1 k=2 dv=10 ;;
                            t) v=1 k=2 dv=9 ;;
                            a|b|e|E|f|r|v) v=1 k=2 ;;
                            '\'|"'"|'"'|'?') v=-2 k=2 ;;
                            *) v=-2 k=2 ;;
                        esac
                        if [ "$drop" = 0 ]; then
                            if [ "$v" -eq 0 ]; then
                                drop=1
                            elif [ "$v" -eq -3 ]; then
                                :
                            elif [ "$v" -eq -2 ]; then
                                _qw_q "$c2"
                            elif [ "$v" -gt 32 ] && [ "$v" -lt 127 ]; then
                                printf -v d '%03o' "$v"
                                printf -v d '%b' "\\0$d"
                                _qw_q "$d"
                            elif [ "$v" -ne -1 ]; then
                                out=${out}_
                                [ -n "$dv" ] || dv=$v
                                if [ "$dv" -gt 0 ] && [ "$dv" -lt 127 ]; then
                                    printf -v d '%03o' "$dv"
                                    printf -v d '%b' "\\0$d"
                                    dec=$dec$d
                                else
                                    dec=$dec'?'
                                fi
                            else
                                _qw_q '\'
                            fi
                        fi
                        i=$((i + k))
                    done
                else
                    out=$out'$' dec=$dec'$'; i=$((i + 1))
                fi
                ;;
            '#')
                if [ "$ws" = 1 ]; then
                    while [ "$i" -lt "$n" ] && [ "${s:i:1}" != $'\n' ]; do i=$((i + 1)); done
                else
                    out=$out'#' dec=$dec'#'; i=$((i + 1))
                fi
                ;;
            '<')
                if [ "$c2" = '<' ]; then
                    [ "${s:i+2:1}" = '<' ] || return 1
                    out=$out'<<<' dec=$dec'<<<'; i=$((i + 3))
                else
                    out=$out'<' dec=$dec'<'; i=$((i + 1))
                fi
                ws=1
                ;;
            '(') [ "$top" != P ] || ctx=${ctx}P; out=$out'(' dec=$dec'('; ws=1; i=$((i + 1)) ;;
            ')') [ "$top" != P ] || ctx=${ctx%?}; out=$out')' dec=$dec')'; ws=0; i=$((i + 1)) ;;
            '`') [ "$top" != B ] || ctx=${ctx%?}; out=$out'`' dec=$dec'`'; ws=0; i=$((i + 1)) ;;
            $'\n'|$'\r') out=$out';' dec=$dec';'; ws=1; i=$((i + 1)) ;;
            ' '|$'\t'|';'|'&'|'|'|'>') out=$out$c dec=$dec$c; ws=1; i=$((i + 1)) ;;
            *) out=$out$c dec=$dec$c; ws=0; i=$((i + 1)) ;;
        esac
    done
    [ -z "$ctx" ] || return 1
    case $out in
        *$'\001'*)
            m=${#out} i=0 ro='' rd=''
            while [ "$i" -lt "$m" ]; do
                c=${out:i:1}
                if [ "$c" != $'\001' ]; then ro=$ro$c rd=$rd${dec:i:1}; i=$((i + 1)); continue; fi
                k=$i
                while [ "${out:k:1}" = $'\001' ]; do k=$((k + 1)); done
                pc='' nc=${out:k:1}
                [ "$i" -eq 0 ] || pc=${out:i-1:1}
                case "$pc" in
                    ''|' '|$'\t'|';'|'&'|'|'|'<'|'>'|'('|'`')
                        case "$nc" in
                            ''|' '|$'\t'|';'|'&'|'|'|'<'|'>'|')'|'`') ro=${ro}_ rd=${rd}$'\001' ;;
                        esac
                        ;;
                esac
                i=$k
            done
            out=$ro dec=$rd
            ;;
    esac
    printf '%s\n:%s\n%s.' "$out" "$qp" "$dec"
}
_qw_q() {
    case "$1" in
        [[:alnum:]./~@:,+=%^-]) out=$out$1 ;;
        *) out=${out}_ ;;
    esac
    dec=$dec$1
}

EXEPFX='["'\'']?([a-z]:)?([^[:space:]|;&(`"'\'']*[/\\])?'
ASSIGN='[[:alnum:]_]+=('\''[^'\'']*'\''|"[^"]*"|[^[:space:]|;&]*)'
SEP='([[:space:]]|\\[[:space:]]*;+)+[[:space:]]*'
OPTV='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*'
TMUXSUB='(new(-session|-window)?|neww|split(-window|w)|respawn(-pane|-window|p|w)|run(-shell)?)'
TMUXREST="[[:space:]]${TMUXSUB}([[:space:]].*)?\$"
WRAP='(sudo|doas|nice|ionice|chrt|taskset|stdbuf|setsid|nohup|command|builtin|busybox|exec|eval|coproc|time|xargs|watch|unbuffer|parallel|systemd-run|systemd-inhibit|su|runuser|script|setpriv|unshare|nsenter|firejail|xvfb-run|strace|ltrace|chpst|cgexec|pkexec|screen|elvish|nu|xonsh|pwsh(\.exe)?|powershell(\.exe)?|fish|(r?ba|z|da|k|mk|lk|ok|pdk|po|ya|a|tc|c)?sh(\.exe)?)'"$OPTV"
WRAP="($WRAP|timeout${OPTV}[[:space:]]+[0-9.]+[smhd]?|(flock|chroot|sg)${OPTV}[[:space:]]+[^-[:space:]][^[:space:]]*|bwrap([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*([[:space:]]+[^-[:space:]][^[:space:]]*)?)?)*|tmux${OPTV}[[:space:]]+${TMUXSUB}${OPTV}|env([[:space:]]+(-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?|$ASSIGN))*|if|then|else|elif|do|while|until|!)"
CMDREST='[[:space:]]*(('"$ASSIGN"'|=?'"$EXEPFX$WRAP"')[[:space:]]+)*=?'"$EXEPFX"
CMDPOS='(^|[|;&()`{])'"$CMDREST"
RUNTIME='((bun|node|bunx|npx|deno)(\.exe)?["'\'']?'"$OPTV"'[[:space:]]+((run|x)[[:space:]]+)?'"$EXEPFX"')?'
QMDPROG="${RUNTIME}"'qmd(\.(ts|js|mjs|cjs|exe|cmd))?["'\'']?'
QMDOPTVAL='('\''[^'\'']*'\''|"[^"]*"|[^-[:space:]][^[:space:]]*)'
QMDOPTS='('"${SEP}"'-[^[:space:]]+('"${SEP}${QMDOPTVAL}"')?)*'
QMDVERB='(query|search|vsearch)'
BARE="${CMDPOS}${QMDPROG}${QMDOPTS}${SEP}"'('"${QMDVERB}"'|"'"${QMDVERB}"'"|'\''('"${QMDVERB}"')'\'')'
BOUND='([^[:alnum:]_-]|$)'
RAWBOUND='([^[:alnum:]_"'\''-]|$)'
BAREEND="$BARE"'$'
qp_deny() {
    local LC_ALL=C p
    for p in $1; do
        case "${cmd_lc:0:p}" in *query|*search|*query[\"\']|*search[\"\']) ;; *) continue ;; esac
        [[ ${cmd_lc:0:p} =~ $BAREEND ]] && return 0
    done
    return 1
}

# shellcheck disable=SC1003 # a literal backslash in the tr set
ansi_q() {
    local t=${cmd//\\$'\n'/}
    t=${t//\$\'/$'\002'}
    t=${t//\$\"/$'\002'}
    printf '%s' "$t" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;' | LC_ALL=C tr -d '"'\''\\'
}
AQ_PROG='[^[:space:];&|]*'$'\002''[^[:space:];&|]*'
AQ_ARGS="${CMDPOS}${QMDPROG}[[:space:]][^;&|]*"$'\002'
AQ_WORD="${CMDPOS}${AQ_PROG}[[:space:]][^;&|]*("$'\002'"|${QMDVERB})"
SUBPROG='(^|[|;&)`{])'"$CMDREST"'(\$\(|`)'
SUBTOP='(^|[|;&{])'"$CMDREST"'(\$\(|`)'
CASEWORD='(^|[^[:alnum:]_])case[[:space:]]'
POSPROG='(^|[|;&()`{])'"$CMDREST"'\$\{?[@*0-9]'
POSVERB="${CMDPOS}${QMDPROG}${QMDOPTS}${SEP}"'\$\{?[@*0-9]'
NESTSEP=' '$'\t'';&|()`<>'
NESTWORD='(^|[^[:alnum:]_.-])((r?ba|z|da|k|mk|lk|ok|pdk|po|ya|a|tc|c)?sh|fish|elvish|nu|xonsh|pwsh|powershell|sg|su|runuser|script|flock|source|at|batch|eval|watch|parallel|tmux|screen|env|alias|xargs|python[0-9.]*|pypy[0-9]*|perl[0-9.]*|ruby|irb|node|nodejs|bun|deno|php|lua|luajit|tclsh|expect|rscript|osascript|ssh|docker|podman|nerdctl|kubectl|oc|lxc|incus|distrobox|toolbox)(\.exe)?([^[:alnum:]_.-]|$)|<<<|<\('
FILTPROG='^&?[[:space:]]*(xargs([[:space:]]+-([0rtx]+|[nlps][[:space:]]*[0-9]+))*[[:space:]]+)?(/usr/bin/|/bin/)?(grep|egrep|fgrep|rg|sed|awk|gawk|mawk|nawk|head|tail|wc|sort|uniq|cut|tr|cat|column|jq)([[:space:]]|$)'
FILTDECO='\|&?[[:space:]]*[^[:space:]|;&()<>]*["'\''\\]'
FILTREDEF='(^|[^[:alnum:]_])(alias|function|hash|enable|path=)|(^|[;&|({][[:space:]]*|(builtin|command|eval|exec)[[:space:]]+)(source|\.)([[:space:]]|$)|\([[:space:]]*\)'
AWKOPT='(^|[[:space:]])-[^Fv[:space:]]'
PIPENL='\|&?[[:space:]]*;'
# shellcheck disable=SC2016 # literal ` bytes
pipe_filter() {
    local s=$1 d=$2 p x nxt=0 ws
    [ "$nofilt" = 0 ] || return 1
    [[ $s =~ $FILTPROG ]] || return 1
    [[ $d =~ $FILTPROG ]] || return 1
    p=${BASH_REMATCH[5]}
    if [ -n "${BASH_REMATCH[1]}" ]; then
        case "$p" in sed|awk|gawk|mawk|nawk|rg|sort) return 1 ;; esac
    fi
    d=${d:${#BASH_REMATCH[0]}}
    d=${d//$'\n'/ }
    case "${s#&}" in *'('*|*')'*|*'`'*|*';'*|*'&'*|*'|'*|*'{'*|*'}'*|*[[:space:]]--*) return 1 ;; esac
    case "$s$d" in *'$'*|*'`'*|*'<('*|*'>('*) return 1 ;; esac
    case "$p" in
        sed)
            read -r -a ws <<<"$d"
            for x in ${ws[@]+"${ws[@]}"}; do
                if [ "$nxt" = 1 ]; then
                    nxt=0
                    case "$x" in *[ewW]*) return 1 ;; esac
                    continue
                fi
                case "$x" in
                    -e) nxt=1 ;;
                    -|-[nErsuz]|-[nErsuz][nErsuz]|-[nErsuz][nErsuz][nErsuz]) ;;
                    -*|*[ewW]*) return 1 ;;
                esac
            done
            [ "$nxt" = 0 ] || return 1
            ;;
        awk|gawk|mawk|nawk)
            case "$d" in *system*|*getline*|*'|'*|*'@'*) return 1 ;; esac
            if [[ $d =~ $AWKOPT ]]; then return 1; fi
            ;;
    esac
    return 0
}
ENVSPLIT='^(-[[:alpha:]]*S|--split-string(=|$))'
nest_mode() {
    case "${1%.exe}" in
        sh|bash|rbash|zsh|dash|ksh|mksh|lksh|oksh|pdksh|ash|yash|posh|csh|tcsh|fish|elvish|nu|xonsh|pwsh|powershell|sg|su|runuser|script|flock) mode='sh' ;;
        source|.|at|batch) mode='src' ;;
        eval) mode='eval' ;;
        watch|parallel) mode='run' ;;
        tmux) mode='tmux' ;;
        screen) mode='screen' ;;
        ssh|docker|podman|nerdctl|kubectl|oc|lxc|incus|distrobox|toolbox) mode='rem' ;;
        python|python[0-9]|python[0-9].[0-9]|python[0-9].[0-9][0-9]|pypy|pypy[0-9]|perl|perl[0-9]*|ruby|irb|node|nodejs|bun|deno|php|lua|luajit|tclsh|expect|rscript|osascript) mode='int' ;;
        env) mode='env' ;;
        alias) mode='alias' ;;
        *) return 1 ;;
    esac
}
_qmd_verb_words() {
    local LC_ALL=C
    [[ $1 =~ (^|[^[:alnum:]-]|(^|[^[:alnum:]])-)qmd(-bounded\.sh|-fork)?([^[:alnum:]-]|$) ]] &&
        [[ $1 =~ (^|[^[:alnum:]-]|(^|[^[:alnum:]])-)(query|search|vsearch)([^[:alnum:]-]|$) ]]
}
# shellcheck disable=SC1003 # a literal backslash in the tr set
_nv_fold() { printf '%s' "$1" | LC_ALL=C tr -d '"'\''\\' | LC_ALL=C tr '[:upper:]' '[:lower:]'; }
_nv_fold_esc() {
    printf '%s' "$1" | LC_ALL=C sed -E 's/\\([xX][0-9a-fA-F]{1,2}|[uU][0-9a-fA-F]{1,8}|0[0-7]{1,3}|[0-7]{1,3}|.)/ /g; s/_([xX][0-9a-fA-F]{1,2}|[uU][0-9a-fA-F]{1,8}|0[0-7]{1,3}|[0-7]{1,3}|[ntrvabfe])/ /g' |
        LC_ALL=C tr -d '"'\''' | LC_ALL=C tr '[:upper:]' '[:lower:]'
}
names_verb() {
    local s
    s=$(_nv_fold "$1")
    if _qmd_verb_words "$s"; then return 0; fi
    s=$(_nv_fold_esc "$1")
    _qmd_verb_words "$s"
}
names_verb_cat() {
    local s
    s=$(_nv_fold "$1")
    [[ $s == *qmd* ]] && [[ $s == *query* || $s == *search* ]]
}
names_verb_nb() {
    _nvnb_folded "$(_nv_fold "$1")" || _nvnb_folded "$(_nv_fold_esc "$1")"
}
_nvnb_folded() {
    local s=$1 seg w rest='' ws k ok
    s=${s//qmd-bounded.sh/ }
    [[ $s == *qmd* ]] || return 1
    s=$(printf '%s' "$s" | LC_ALL=C tr '|;&(){}`<>' '\n')
    while IFS= read -r seg; do
        read -r -a ws <<<"$seg" || true
        k=0
        while [ "$k" -lt "${#ws[@]}" ]; do
            case "${ws[k]}" in [a-z_]*=*) k=$((k + 1)) ;; *) break ;; esac
        done
        w=${ws[k]:-}
        w=${w##*/}
        case "$w" in
            rg|grep|egrep|fgrep)
                ok=1
                for k in "${!ws[@]}"; do
                    [ "$k" -gt 0 ] || continue
                    case "${ws[k]}" in
                        --) break ;;
                        --recursive|--line-number|--files-with-matches|--ignore-case|--no-filename|--with-filename|--count|--word-regexp|--fixed-strings|--extended-regexp|--no-messages|--hidden|--include=*|--exclude=*|--glob=*|--type=*|--max-count=*) ;;
                        -*)
                            case "${ws[k]}" in
                                --*) ok=0 ;;
                                *)
                                    [[ ${ws[k]} =~ ^-[A-Za-z0-9]+$ ]] || ok=0
                                    [ "$w" != rg ] || [[ ${ws[k]} != *r* ]] || ok=0
                                    ;;
                            esac
                            ;;
                    esac
                done
                if [ "$ok" = 0 ]; then rest="$rest$seg"$'\n'; fi
                ;;
            *) rest="$rest$seg"$'\n' ;;
        esac
    done <<<"$s"
    _qmd_verb_words "$rest"
}
# shellcheck disable=SC2016 # literal $ and ` bytes
_stage_end() {
    local k=$1 c pd=0 bq=0
    while [ "$k" -lt "$n" ]; do
        c=${w:k:1}
        if [ "$bq" = 1 ]; then
            [ "$c" != '`' ] || bq=0
        elif [ "$pd" -gt 0 ]; then
            case "$c" in '(') pd=$((pd + 1)) ;; ')') pd=$((pd - 1)) ;; esac
        else
            case "$c" in
                '(') case "${w:k-1:1}" in '$'|'<'|'>') pd=1 ;; *) break ;; esac ;;
                '`') bq=1 ;;
                ';'|'|'|')') break ;;
                '&') case "${w:k-1:1}${w:k+1:1}" in '>'*|'<'*|*'>') ;; *) break ;; esac ;;
            esac
        fi
        k=$((k + 1))
    done
    se=$k
}
# shellcheck disable=SC2016 # a literal $ byte
_filt() {
    local s=$1 d=$2 m='' x k
    while [[ $d == *'$'* ]]; do
        x=${d%%\$*}
        k=$((${#m} + ${#x}))
        if [ "${s:k:1}" = '$' ]; then m=$m$x'$'; else m=$m$x'_'; fi
        d=${d:${#x}+1}
    done
    pipe_filter "$s" "$m$d"
}
_prod_verb() {
    if [ "$nk" != "$pfrom,$pipe,$1" ]; then
        nk="$pfrom,$pipe,$1" nr=1
        if [ "$1" = 1 ]; then
            names_verb_nb "${dec:pfrom+1:pipe-pfrom-1}" || nr=0
        else
            names_verb "${dec:pfrom+1:pipe-pfrom-1}" || nr=0
        fi
    fi
    [ "$nr" = 1 ]
}
# shellcheck disable=SC2016 # literal $ and ` bytes in the regex
XARGSSAFE='^xargs([[:space:]]+-([0rtx]+|[nlps][[:space:]]*[0-9]+))*[[:space:]]+(echo|printf|ls|basename|dirname|realpath|readlink|stat|file|du|md5sum|sha1sum|sha256sum|cat|head|tail|wc|uniq|cut|tr|column|jq|grep|egrep|fgrep)([[:space:]][^`$(){};&|<>]*)?$'
_xargs_safe() {
    [ "$nofilt" = 0 ] || return 1
    [[ $1 =~ $XARGSSAFE ]] && [[ $2 =~ $XARGSSAFE ]]
}
# shellcheck disable=SC2016 # literal $ and ` bytes in the regexes
_int_reader() {
    local s=$1 lc
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    if [[ $s =~ ^(python[0-9.]*)[[:space:]]+-m[[:space:]]+json\.tool([[:space:]]+[A-Za-z0-9_./=,:-]+)*$ ]]; then
        return 0
    fi
    if [[ $s =~ ^(python[0-9.]*|node|nodejs|perl|ruby)[[:space:]]+-[lnpa]*[cep][[:space:]]+[^[:space:]]+$ ]]; then
        lc=$(printf '%s' "$2" | LC_ALL=C tr '[:upper:]' '[:lower:]')
        [[ $lc == *'/dev/'* || $lc == *'/proc/'* || $lc == *'`'* || $lc == *'$('* || $lc == *'__'* ]] && return 1
        [[ $lc =~ (exec|eval|system|popen|spawn|subprocess|child_process|compile|runpy|importlib|getattr|globals|locals|builtins|ctypes|require|import\(|os\.|vm\.|function|(^|[^[:alnum:]_])(code|pty|open|read_file)([^[:alnum:]_]|$)) ]] && return 1
        local id
        while IFS= read -r id; do
            case $id in
                ''|[0-9]*) ;;
                python[0-9]*|node|nodejs|perl|ruby|c|e|p|ne|pe|lne|lpe|ane|ape|nae|pae|lane|lape) ;;
                pipe|import|sys|print|printf|say|puts|stdin|read|readlines|readline|line|lines|for|in|if|while|chomp|split|join|sort|length|len|strip|rstrip|lstrip|lower|upper|json|load|loads|dumps|str|int|range|sorted|set|list|end|flush|write|stdout|each|gets|console|log|process|_) ;;
                *) return 1 ;;
            esac
        done < <(printf '%s\n' "$lc" | LC_ALL=C tr -c 'a-z0-9_' '\n')
        return 0
    fi
    if [[ $s =~ ^(python[0-9.]*|node|nodejs|perl|ruby)[[:space:]]+[A-Za-z0-9_.-][A-Za-z0-9_./-]*\.(py|js|mjs|cjs|pl|rb)([[:space:]]+[A-Za-z0-9_./=,:-]+)*$ ]]; then
        return 0
    fi
    return 1
}
_qn_runs() {
    local s=$1 nb
    if [ "$sk" != "$pipe" ] || [ "$s" -ge "$se" ]; then
        _stage_end "$s"
        sk=$pipe sf=0
        if _filt "${w:pipe+1:se-pipe-1}" "${dec:pipe+1:se-pipe-1}"; then sf=1; fi
    fi
    [ "$sf" = 0 ] || return 1
    if [ "$pp" = 1 ] && _filt "${w:s:se-s}" "${dec:s:se-s}"; then return 1; fi
    nb=0
    if [ "${2:-}" = x ] && _xargs_safe "${w:s:se-s}" "${dec:s:se-s}"; then nb=1; fi
    _prod_verb "$nb"
}
_wr_add() { wr="$wr ${1#./} "; }
_ran_written() {
    case "$wr" in
        *" ${1#./} "*)
            if [ "${2:-0}" = 1 ]; then
                names_verb_nb "$w" || names_verb_nb "$allw"
            else
                names_verb "$w" || names_verb "$allw"
            fi
            ;;
        *) return 1 ;;
    esac
}
_envfile_written() {
    local rest=$1 f
    [ -n "$wr" ] || return 1
    while [[ $rest =~ (^|[^[:alnum:]_])(bash_env|env)=([^[:space:];\&\|\<\>\(\)]+) ]]; do
        f=${BASH_REMATCH[3]}
        rest=${rest#*"${BASH_REMATCH[0]}"}
        case "$wr" in *" ${f#./} "*) names_verb "$1" && return 0 ;; esac
    done
    return 1
}
# shellcheck disable=SC1003 # a literal backslash
_screen_dec() {
    local s=$1 i=0 m=${#1} c d k
    sd=''
    while [ "$i" -lt "$m" ]; do
        c=${s:i:1}
        if [ "$c" = '\' ]; then
            d=${s:i+1:1} k=1
            case "$d" in
                [0-7])
                    while [ "$k" -lt 3 ]; do
                        case "${s:i+1+k:1}" in [0-7]) d=$d${s:i+1+k:1}; k=$((k + 1)) ;; *) break ;; esac
                    done
                    d=$(( 8#$d & 255 ))
                    if [ "$d" -gt 32 ] && [ "$d" -lt 127 ]; then
                        printf -v d '%03o' "$d"
                        printf -v d '%b' "\\0$d"
                    else
                        d=' '
                    fi
                    ;;
                n|r) d=' ' ;;
            esac
            sd=$sd$d
            i=$((i + 1 + k))
        elif [ "$c" = '^' ] && [ -n "${s:i+1:1}" ]; then
            i=$((i + 2))
        else
            sd=$sd$c
            i=$((i + 1))
        fi
    done
}
# shellcheck disable=SC2016 # literal $ and ` bytes
qmd_nested() {
    local LC_ALL=C w=$1 dec=$2 depth=$3 n i=0 j e c t v mode hasc pd bq scr rd rdop k piped sgw
    n=${#w}
    if [ "$n" -gt 8192 ]; then
        if [[ $w =~ $NESTWORD ]]; then
            deny=1
        elif names_verb "$dec" && ! readers_only "$w"; then
            deny=1
        fi
        return 0
    fi
    local lb=-1 pipe='' pfrom=-1 fs='' fb='' fr pc=0 pp=1 ro=0 te=0 tw ws ri=0 sw='' so sr
    local sk='' se=0 sf=0 nk='' nr=0 pk=-1 e0 nw enc fo ia ct sj tk hx hs tx sd x oa sx atw xk nbw
    while [ "$i" -lt "$n" ]; do
        c=${w:i:1}
        case "$NESTSEP" in
            *"$c"*)
                k=''
                [ "$i" -eq 0 ] || k=${w:i-1:1}
                case "$c" in
                    '|')
                        if [ "${w:i+1:1}" != '|' ] && [ "$k" != '|' ]; then
                            [ -n "$pipe" ] || pfrom=$lb
                            pipe=$i pc=1
                        else
                            pipe=$fb pc=0
                        fi
                        lb=$i pp=1 te=0 ro=0
                        [ "$k" != '>' ] || ro=1
                        ;;
                    '&')
                        if [ "$k" != '|' ] && [ "$k" != '>' ] && [ "$k" != '<' ] && [ "${w:i+1:1}" != '>' ]; then
                            pipe=$fb lb=$i pc=0 pp=1 te=0 ro=0
                        fi
                        ;;
                    ';')
                        if [ "$pc" = 1 ]; then pipe=$i; else pipe=$fb; fi
                        lb=$i pp=1 te=0 ro=0
                        ;;
                    '>') ro=1 pc=0 ;;
                    '<')
                        ro=0 pc=0 ri=0
                        if [ "$k" != '<' ] && [ "${w:i+1:1}" != '<' ]; then ri=1; fi
                        ;;
                    '('|')'|'`')
                        pc=0 te=0 ro=0
                        if [ "$c" = '`' ] && [ "${fs##*,}" != b ] && [ -n "$pipe" ] && [ "$pp" = 1 ] &&
                            _qn_runs "$i"; then
                            deny=1
                            return 0
                        fi
                        pp=1
                        if [ "$c" = ')' ] || { [ "$c" = '`' ] && [ "${fs##*,}" = b ]; }; then
                            if [ -n "$fs" ]; then
                                fr=${fs##*/} fs=${fs%/*}
                                lb=${fr%%,*} fr=${fr#*,}
                                pipe=${fr%%,*} fr=${fr#*,}
                                fb=${fr%%,*}
                            else
                                pipe=$fb lb=$i
                            fi
                        else
                            k=p
                            [ "$c" != '`' ] || k=b
                            fs="$fs/$lb,$pipe,$fb,$k"
                            [ -z "$pipe" ] || fb=$pipe
                            lb=$i
                        fi
                        ;;
                esac
                i=$((i + 1))
                continue
                ;;
        esac
        j=$i
        while [ "$j" -lt "$n" ]; do
            case "$NESTSEP" in *"${w:j:1}"*) break ;; esac
            j=$((j + 1))
        done
        t=${w:i:j-i}
        tw=$t ws=$i
        i=$j
        pc=0
        if [ -n "$pipe" ]; then
            case "$t" in '{'|while|until|for|if|case|select) fb=$pipe ;; esac
        fi
        if [ "$ro" = 1 ]; then
            _wr_add "$tw"
        elif [ "$te" = 1 ]; then
            case "$tw" in -*) ;; *) _wr_add "$tw" ;; esac
        fi
        if [ "$ri" = 1 ]; then
            ri=0
            case "$wr" in *" ${tw#./} "*) sw=$lb ;; esac
        fi
        t=${t#=}
        t=${t##*/}
        [ "$t" != tee ] || te=1
        if [ -n "$pipe" ]; then
            x=0
            xk=''
            if [ "$t" = xargs ]; then
                x=1 xk=x
            elif [ "$pp" = 1 ]; then
                case "$tw" in
                    '$'*) x=1 ;;
                    *) case "$t" in grep|egrep|fgrep|rg|sed|awk|gawk|mawk|nawk|head|tail|wc|sort|uniq|cut|tr|cat|column|jq) x=1 ;; esac ;;
                esac
            fi
            if [ "$x" = 1 ] && _qn_runs "$ws" "$xk"; then deny=1; return 0; fi
        fi
        if [ "$ro" = 1 ]; then
            ro=0
        elif [[ $tw =~ ^[[:alnum:]_]+= ]] || { [[ ${w:j:1} == [\<\>] ]] && [[ $tw =~ ^[0-9]+$ ]]; }; then
            :
        else
            case "$tw" in do|then|else|elif|if|while|until|'!'|time|'{'|exec|command|builtin) pp=1 ;; *) pp=0 ;; esac
        fi
        case "${t%.exe}" in
            sudo|firejail)
                x=${dec:i}
                x=${x%%[;|&()$'\n']*}
                x=${x//$'\001'/}
                if [[ $x == *[qQ]* ]]; then
                    qmd_check "exec $x" $((depth + 1))
                    if [ "$deny" = 1 ]; then return 0; fi
                fi
                ;;
        esac
        nest_mode "$t" || continue
        pp=0
        piped=$pipe nw=${t%.exe} e0=$i enc=0 fo=0 ia=0 ct='' sj='' tk=0 hx=0 hs=0 tx=0
        so=0 sr=0 ss=0
        oa=0 sx=0 atw=0
        case "$nw" in at|batch) atw=1 ;; esac
        [ "$sw" != "$lb" ] || sr=1
        if { [ "$mode" = screen ] || [ "$mode" = rem ]; } && [ "$e0" -lt "$pk" ]; then continue; fi
        e=$i hasc=0 scr='' rd=0
        sgw=0
        [ "$t" != sg ] || sgw=1
        while :; do
            while [ "$e" -lt "$n" ]; do
                case "${w:e:1}" in ' '|$'\t') e=$((e + 1)) ;; *) break ;; esac
            done
            if [ "$e" -ge "$n" ]; then break; fi
            if [[ ${w:e:2} == '&>' ]] || [[ ${w:e:1} == [\<\>] ]]; then
                k=$e
                while [ "$e" -lt "$n" ]; do
                    case "${w:e:1}" in '<'|'>'|'&'|'|') e=$((e + 1)) ;; *) break ;; esac
                done
                rdop=${w:k:e-k}
                if [ "$rdop" = '<' ] && [ "${w:e:1}" = '(' ] &&
                    { [ "$mode" = sh ] || [ "$mode" = src ] || [ "$mode" = int ]; }; then
                    k=$e pd=0
                    while [ "$k" -lt "$n" ]; do
                        case "${w:k:1}" in
                            '(') pd=$((pd + 1)) ;;
                            ')') pd=$((pd - 1)); [ "$pd" -gt 0 ] || break ;;
                        esac
                        k=$((k + 1))
                    done
                    if names_verb "${dec:e:k-e}"; then deny=1; return 0; fi
                    e=$((k + 1))
                    continue
                fi
                rd=1
                continue
            fi
            case "${w:e:1}" in ';'|'&'|'|'|'('|')') break ;; esac
            j=$e pd=0 bq=0
            while [ "$j" -lt "$n" ]; do
                c=${w:j:1}
                if [ "$bq" = 1 ]; then
                    if [ "$c" = '`' ]; then bq=0; fi
                elif [ "$pd" -gt 0 ]; then
                    case "$c" in '(') pd=$((pd + 1)) ;; ')') pd=$((pd - 1)) ;; esac
                elif [ "$c" = '$' ] && [ "${w:j+1:1}" = '(' ]; then
                    pd=1 j=$((j + 1))
                elif [ "$c" = '`' ]; then
                    bq=1
                else
                    case "$c" in ' '|$'\t'|';'|'&'|'|'|'('|')'|'<'|'>') break ;; esac
                fi
                j=$((j + 1))
            done
            t=${w:e:j-e}
            v=${dec:e:j-e}
            e=$j
            if [ "$rd" = 1 ]; then
                rd=0
                [[ $rdop != *'>'* ]] || _wr_add "$t"
                if [ "$rdop" = '<<<' ]; then
                    sr=1
                elif [ "$rdop" = '<' ]; then
                    case "$wr" in *" ${t#./} "*) sr=1 ;; esac
                fi
                if [ "$rdop" = '<<<' ] && { [ "$mode" = sh ] || [ "$mode" = src ]; }; then
                    qmd_check "$v" $((depth + 1))
                    if [ "$deny" = 1 ]; then return 0; fi
                elif [ "$rdop" = '<<<' ] && [ "$mode" = int ] && names_verb "$v"; then
                    deny=1
                    return 0
                elif [[ $t == *'$('* ]] || [[ $t == *'`'* ]]; then
                    qmd_check "$t" $((depth + 1))
                    if [ "$deny" = 1 ]; then return 0; fi
                fi
            elif [[ ${w:e:1} == [\<\>] ]] && [[ $t =~ ^([0-9]+|\{[[:alpha:]_][[:alnum:]_]*\})$ ]]; then
                :
            elif [ "$mode" = tmux ] || [ "$mode" = screen ] || [ "$mode" = rem ]; then
                [ "$mode" != tmux ] || scr="$scr $v"
                case "$t" in *'$'*|*'`'*) tx=1 ;; esac
                x=$v
                if [ "$mode" = tmux ]; then
                    if [ "$v" = ';' ]; then
                        tk=0 hx=0
                    elif [ "$hs" = 1 ]; then
                        hs=0
                    elif [ "$tk" = 1 ] && [[ $v == -* ]]; then
                        [[ $v != -*H* ]] || hx=1
                        [[ ! $v =~ ^-[[:alpha:]]*[tNc]$ ]] || hs=1
                    elif [ "$hx" = 1 ]; then
                        if [[ $v =~ ^[0-9a-fA-F]{1,2}$ ]]; then
                            printf -v x '%b' "\\x$v"
                        else
                            deny=1
                            return 0
                        fi
                    fi
                    case "$t" in send-keys|send) tk=1 ;; esac
                fi
                ct=$ct$x sj="$sj $v"
            elif [ "$mode" = eval ] || [ "$mode" = run ]; then
                if [ "$v" = $'\001' ]; then :
                elif [ -n "$scr" ] || [ "$mode" != eval ] || [ "$t" != '--' ]; then scr="$scr $v"; fi
            elif [ "$mode" = alias ]; then
                c=$(printf '%s' "${v#*=}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
                if [[ $v == *=* ]] && [[ ${c//[\"\'\\]/} == *qmd* ]] && names_verb "qmd $w"; then
                    deny=1
                    return 0
                fi
            elif [ "$mode" = env ] && [[ $v =~ $ENVSPLIT ]]; then
                mode=run
                scr=" ${v#"${BASH_REMATCH[0]}"}"
            elif [ "$enc" = 1 ]; then
                enc=2 so=1
                if ! command -v base64 >/dev/null 2>&1 ||
                    ! x=$(printf '%s' "$v" | base64 -d 2>/dev/null | LC_ALL=C tr -d '\000') ||
                    [ -z "$x" ] || names_verb "$x"; then
                    deny=1
                    return 0
                fi
                qmd_check "$x" $((depth + 1))
                if [ "$deny" = 1 ]; then return 0; fi
            elif [ "$mode" = int ]; then
                if [ "$ia" = 1 ]; then
                    ia=0 so=1
                    if names_verb "$v"; then deny=1; return 0; fi
                elif [[ $t == -* ]]; then
                    if names_verb "$v"; then deny=1; return 0; fi
                    case "$nw" in
                        python*|pypy*|tclsh|expect) x=c ;;
                        node|nodejs|bun) x=ep ;;
                        php) x=r ;;
                        *) x=e ;;
                    esac
                    if [[ $t =~ ^-[[:alnum:]]*[$x]$ ]] || [[ $t =~ ^--(eval|print)$ ]]; then ia=1; fi
                elif [ "$nw" = deno ] && [ "$t" = eval ] && [ "$fo" = 0 ]; then
                    ia=1 fo=1
                elif [[ $t == *'$('* ]] || [[ $t == *'`'* ]]; then
                    qmd_check "$t" $((depth + 1))
                    if [ "$deny" = 1 ]; then return 0; fi
                else
                    c=${t#=} k=$mode
                    if nest_mode "${c##*/}"; then
                        mode=$k so=1
                        e=$((j - ${#t}))
                        break
                    fi
                    fo=1
                    nbw=$so
                    case "$v" in */dev/*|dev/*|*/proc/*|proc/*) ;; *) so=1 ;; esac
                    if _ran_written "$t" "$nbw"; then deny=1; return 0; fi
                fi
            elif [ "$hasc" = 0 ]; then
                x=${t#-} x=${x#-}
                [ "$x" != "$t" ] || x=${t#/}
                if [ "$mode" = sh ] && { [ "$nw" = pwsh ] || [ "$nw" = powershell ]; } && [ "$x" != "$t" ] &&
                    [[ $x =~ ^[a-z]+$ ]] && { [ "$x" = ec ] || [[ encodedcommand == "$x"* ]]; }; then
                    enc=1
                elif [ "$mode" = sh ] && [[ $t =~ ^-[[:alpha:]]*[cC][[:alpha:]]*$ || $t =~ ^--(session-)?command$ ]]; then
                    hasc=1
                elif [ "$mode" = sh ] && [[ $t =~ ^--(session-)?command= ]]; then
                    hasc=1 so=1
                    qmd_check "${v#*=}" $((depth + 1))
                    if [ "$deny" = 1 ]; then return 0; fi
                elif [ "$mode" != env ] && { [[ $t == *'$('* ]] || [[ $t == *'`'* ]]; }; then
                    qmd_check "$t" $((depth + 1))
                    if [ "$deny" = 1 ]; then return 0; fi
                else
                    if [ "$mode" = sh ] && [ "$so" = 0 ] && [[ $t =~ ^-[[:alpha:]]*s[[:alpha:]]*$ ]]; then ss=1; fi
                    if [ "$oa" != 0 ]; then
                        if [ "$oa" = 2 ] && _ran_written "$t"; then deny=1; return 0; fi
                        oa=0
                    elif [ "$mode" = sh ] && [[ $nw =~ ^(sh|bash|rbash|zsh|dash|ksh|mksh|lksh|oksh|pdksh|ash|yash|posh|csh|tcsh|fish)$ ]] &&
                        [[ $t =~ ^[-+][[:alpha:]]*[oO]$ || $t =~ ^--(rcfile|init-file)$ ]]; then
                        oa=1
                        [[ $t == --* ]] && oa=2
                    elif [ "$atw" = 1 ]; then
                        if [[ $t = -f || $t = --file ]]; then so=1; fi
                        if _ran_written "$t"; then deny=1; return 0; fi
                    elif [ "$mode" != env ] && [[ $t != -* ]]; then
                        if [ "$ss" = 0 ]; then
                            case "$v" in */dev/*|dev/*|*/proc/*|proc/*) ;; *) so=1 ;; esac
                        fi
                        if _ran_written "$t"; then deny=1; return 0; fi
                    fi
                    c=${t#=} k=$mode
                    if nest_mode "${c##*/}"; then
                        mode=$k so=1
                        e=$((j - ${#t}))
                        break
                    fi
                    if [ "$sgw" = 1 ]; then
                        case "$v" in
                            *[qQ]*|*'$'*|*'`'*) qmd_check "$v" $((depth + 1)) ;;
                        esac
                        if [ "$deny" = 1 ]; then return 0; fi
                    fi
                fi
            else
                if [[ $v =~ /dev/stdin|/dev/fd/0|/proc/[^[:space:]]*/fd/0 || $v =~ $NESTWORD ]]; then sx=1; fi
                [ "$sx" = 1 ] || so=1
                case "$v" in
                    *[qQ]*|*'$'*|*'`'*) qmd_check "$v" $((depth + 1)) ;;
                    *) if [ -n "$wr" ]; then qmd_check "$v" $((depth + 1)); fi ;;
                esac
                if [ "$deny" = 1 ]; then return 0; fi
            fi
        done
        i=$e
        if [ "$mode" = screen ] || [ "$mode" = rem ]; then i=$e0 pk=$e; fi
        if { [ "$mode" = sh ] || [ "$mode" = src ] || [ "$mode" = int ]; } && [ "$so" = 0 ] && [ -n "$wr" ] &&
            { [ "$sr" = 1 ] || [ -n "$piped" ] || [ "$hasc" = 1 ]; } && names_verb "$w"; then
            deny=1
            return 0
        fi
        if [ -n "$piped" ] && [ "$mode" != env ] && [ "$mode" != alias ] &&
            { [[ ${w:e} =~ $PIPENL ]] || ! pipe_filter "${w:piped+1:e-piped-1}" "${dec:piped+1:e-piped-1}"; }; then
            if [ "$mode" = int ] && [ "$so" = 1 ] && [ "$sx" = 0 ] &&
                _int_reader "${w:piped+1:e-piped-1}" "${dec:piped+1:e-piped-1}"; then
                if names_verb_nb "${dec:pfrom+1:piped-pfrom-1}"; then deny=1; return 0; fi
            elif names_verb "${dec:pfrom+1:piped-pfrom-1}"; then
                deny=1
                return 0
            fi
        fi
        if [ -n "$scr" ]; then
            if [ "$mode" = run ]; then scr="exec$scr"; fi
            if [ "$mode" = tmux ]; then
                if [[ $scr =~ $TMUXREST ]]; then
                    scr="exec${BASH_REMATCH[0]#*"${BASH_REMATCH[1]}"}"
                else
                    scr=''
                fi
            fi
            qmd_check "$scr" $((depth + 1))
            if [ "$deny" = 1 ]; then return 0; fi
        fi
        case "$mode" in
            tmux|screen)
                if [ "$mode" = screen ]; then _screen_dec "$ct"; ct=$sd; fi
                if [[ $ct == *[qQ]* ]] && names_verb_cat "$ct"; then deny=1; return 0; fi
                ;;
            rem)
                if [[ $sj == *[qQ]* ]] && names_verb_nb "$sj"; then deny=1; return 0; fi
                case "$sj" in
                    *[qQ]*|*'$'*|*'`'*) qmd_check "$sj" $((depth + 1)) ;;
                esac
                if [ "$deny" = 1 ]; then return 0; fi
                ;;
        esac
        if [ "$tx" = 1 ]; then
            if [ "$mode" = rem ]; then
                if names_verb_nb "$w"; then deny=1; return 0; fi
            elif names_verb "$w"; then
                deny=1
                return 0
            fi
        fi
    done
    if _envfile_written "$w"; then deny=1; fi
    return 0
}

QREADERS=' grep egrep fgrep cat head tail wc ls '
readers_only() {
    local t=$1 seg w
    # shellcheck disable=SC2016,SC2020 # a literal backtick in the tr set; one \n per set member
    t=$(printf '%s' "$t" | LC_ALL=C sed -e 's/>&/> /g' -e 's/&>/ >/g' |
        LC_ALL=C tr '|;&(){}`' '\n\n\n\n\n\n\n\n') || return 1
    while IFS= read -r seg; do
        read -r w _ <<<"$seg" || true
        [ -n "$w" ] || continue
        case "$QREADERS" in *" $w "*) ;; *) return 1 ;; esac
    done <<<"$t"
    return 0
}

DYNCAND=' tmux screen pwsh powershell '
DYNBODY='(^|[^[:alnum:]_.-])(tmux|screen|pwsh|powershell)(\.exe)?([^[:alnum:]_.-]|$)'
DYNRUN='^[^;|&(){}<>$`]+'
VARASSIGN='(^|[;&|[:space:](){])([A-Za-z_][A-Za-z0-9_]*)=("[^"$`\\]*"|'\''[^'\'']*'\''|[^[:space:];&|$`()"'\''\\<>]*)'
DYNWRAP=' sudo doas nice ionice chrt taskset stdbuf setsid nohup command builtin exec time timeout env xargs if then else elif do while until ! eval watch unbuffer '
_dyn_cand() {
    local b=${1##*/}
    b=${b%.exe}
    case "$DYNCAND" in *" $b "*) return 0 ;; esac
    return 1
}
_dyn_glob() {
    local b=${1##*/} p
    case "$b" in *[\*\?\[]*) ;; *) return 1 ;; esac
    for p in tmux screen pwsh powershell tmux.exe screen.exe pwsh.exe powershell.exe; do
        # shellcheck disable=SC2053 # $b is the glob under test
        [[ $p == $b ]] && return 0
    done
    return 1
}
_dyn_tail_ok() {
    local b
    case "$1" in
        /*) b=${1##*/} ;;
        *) return 1 ;;
    esac
    case "$b" in *'$'*|*'`'*|*[\*\?\[]*) return 1 ;; esac
    _dyn_cand "$b" && return 1
    return 0
}
_dyn_body() {
    local k=$1 d=0 s=-1 c
    bd=''
    while [ "$k" -lt "$n" ]; do
        c=${t:k:1}
        if [ "$c" = '{' ]; then
            [ "$s" -ge 0 ] || s=$((k + 1))
            d=$((d + 1))
        elif [ "$c" = '}' ] && [ "$d" -gt 0 ]; then
            d=$((d - 1))
            if [ "$d" -eq 0 ]; then bd=${t:s:k-s}; return 0; fi
        elif [ "$s" -lt 0 ] && [ "$c" != ' ' ] && [ "$c" != '(' ] && [ "$c" != ')' ] && [ "$c" != $'\t' ]; then
            return 0
        fi
        k=$((k + 1))
    done
    [ "$s" -lt 0 ] || bd=${t:s}
}
dyn_check() {
    local LC_ALL=C t=$1 dp=$2 ar=${3:-0} n i=0 j c pd bq pp=1 w nx k s inner subs sp sa sb lastd tail nm r
    local adang=' ' fdang=' ' vdyn=' ' wopt=0 wx=0 aln='' wo=0 al=0 vm=0 fn=0 bd dk
    n=${#t}
    if [ "$dp" -gt 4 ]; then deny=1; return 0; fi
    while [ "$i" -lt "$n" ]; do
        c=${t:i:1}
        case "$c" in
            ' '|$'\t') i=$((i + 1)); continue ;;
            ';'|'|'|'&'|'{'|'}'|'('|')') pp=1 wo=0 wopt=0 al=0 aln='' vm=0; i=$((i + 1)); continue ;;
            '<'|'>')
                while [ "$i" -lt "$n" ]; do
                    case "${t:i:1}" in '<'|'>'|'&'|'|') i=$((i + 1)) ;; *) break ;; esac
                done
                [ "${t:i:1}" = '(' ] && continue
                while [ "$i" -lt "$n" ] && { [ "${t:i:1}" = ' ' ] || [ "${t:i:1}" = $'\t' ]; }; do i=$((i + 1)); done
                while [ "$i" -lt "$n" ]; do
                    case "${t:i:1}" in ' '|$'\t'|';'|'&'|'|'|'('|')'|'<'|'>') break ;; esac
                    i=$((i + 1))
                done
                continue
                ;;
        esac
        if [ "$pp" = 0 ] && [ "$al" = 0 ] && [ "$vm" = 0 ] && [[ ${t:i} =~ $DYNRUN ]]; then
            s=${BASH_REMATCH[0]}
            case "$s" in
                *-v*) ;;
                *) i=$((i + ${#s})); continue ;;
            esac
        fi
        j=$i pd=0 bq=0 subs='' s=0 lastd=-1
        while [ "$j" -lt "$n" ]; do
            c=${t:j:1}
            if [ "$bq" = 1 ]; then
                if [ "$c" = '`' ]; then bq=0; subs="$subs $s:$j"; lastd=$j; fi
            elif [ "$pd" -gt 0 ]; then
                case "$c" in
                    '(') pd=$((pd + 1)) ;;
                    ')') pd=$((pd - 1)); if [ "$pd" -eq 0 ]; then subs="$subs $s:$j"; lastd=$j; fi ;;
                esac
            elif [ "$c" = '$' ] && [ "${t:j+1:1}" = '(' ]; then
                pd=1 s=$((j + 2)); j=$((j + 1))
            elif [ "$c" = '$' ] && [ "${t:j+1:1}" = '{' ]; then
                k=$j
                while [ "$k" -lt "$n" ] && [ "${t:k:1}" != '}' ]; do k=$((k + 1)); done
                inner=${t:j+2:k-j-2}
                inner=${inner%%[!a-z0-9_]*}
                case "$vdyn" in *" $inner "*) lastd=$k ;; esac
                j=$k
            elif [ "$c" = '$' ]; then
                k=$((j + 1))
                while [ "$k" -lt "$n" ]; do
                    case "${t:k:1}" in [a-z0-9_]) k=$((k + 1)) ;; *) break ;; esac
                done
                inner=${t:j+1:k-j-1}
                case "$vdyn" in *" $inner "*) lastd=$((k - 1)) ;; esac
            elif [ "$c" = '`' ]; then
                bq=1 s=$((j + 1))
            else
                case "$c" in ' '|$'\t'|';'|'&'|'|'|'('|')'|'<'|'>'|'{'|'}') break ;; esac
            fi
            j=$((j + 1))
        done
        w=${t:i:j-i}
        nx=${t:j:1}
        for sp in $subs; do
            sa=${sp%%:*} sb=${sp#*:}
            inner=${t:sa:sb-sa}
            r=0
            # shellcheck disable=SC2016 # a literal $(
            if [ "${t:sa-2:2}" = '$(' ] && [ "${inner:0:1}" = '(' ]; then r=1; fi
            dyn_check "$inner" $((dp + 1)) "$r"
            if [ "$deny" = 1 ]; then return 0; fi
        done
        if [ "$pp" = 1 ] && [ "$ar" = 0 ]; then
            if [ "$nx" = ')' ] && [ -z "$subs" ]; then i=$j; continue; fi
            if [ "$wo" = 1 ] && [[ $w == -* ]]; then
                wopt=1; i=$j; continue
            fi
            if [ "$wo" = 1 ] && [[ $w =~ ^[0-9.]+[smhd]?$ ]]; then
                i=$j; continue
            fi
            wx=$wopt wopt=0 wo=0
            if [[ $w =~ ^[a-z_][a-z0-9_]*= ]]; then
                nm=${w%%=*}
                case "${w#*=}" in *'$'*|*'`'*) vdyn="$vdyn$nm " ;; esac
                i=$j; continue
            fi
            if [ "$fn" = 1 ]; then
                fn=0
                _dyn_body "$j"
                # shellcheck disable=SC2016 # a literal $(
                if [[ $bd =~ $DYNBODY ]] || [[ $bd == *'$('* || $bd == *'`'* ]]; then fdang="$fdang$w "; fi
                i=$j; pp=0; continue
            fi
            case "$DYNWRAP" in *" $w "*) wo=1; i=$j; continue ;; esac
            case "$w" in
                function) fn=1; i=$j; continue ;;
                read|mapfile|readarray) vm=1 ;;
                for) vm=2 ;;
                alias) al=1 ;;
            esac
            k=$j
            while [ "$k" -lt "$n" ] && [ "${t:k:1}" = ' ' ]; do k=$((k + 1)); done
            if [ "${t:k:2}" = '()' ] && [ -z "$subs" ]; then
                _dyn_body "$((k + 2))"
                # shellcheck disable=SC2016 # a literal $(
                if [[ $bd =~ $DYNBODY ]] || [[ $bd == *'$('* || $bd == *'`'* ]]; then fdang="$fdang$w "; fi
                i=$j; pp=0; continue
            fi
            dk=${w##*/}
            if [ -z "$dk" ] && [ -z "$subs" ] && [[ $w != *'$'* ]]; then dk=$w; fi
            case "$adang$fdang" in *" $dk "*) deny=1; return 0 ;; esac
            if [ -n "$subs" ] || [[ $w == *'$'* ]]; then
                if [ "$lastd" -ge 0 ]; then
                    tail=${w:lastd+1-i}
                    _dyn_tail_ok "$tail" || { deny=1; return 0; }
                fi
            fi
            if _dyn_glob "$w"; then deny=1; return 0; fi
            if [ "$wx" = 1 ]; then wo=1; else pp=0; fi
        else
            if [ "$al" = 1 ] && [[ $w == *=* ]]; then
                nm=${w%%=*} r=${w#*=}
                if [[ $r =~ $DYNBODY ]] || [[ $r == *'$'* || $r == *'`'* ]]; then
                    adang="$adang${nm##*/} "
                fi
                while :; do
                    if _dyn_cand "${r%%_*}" || _dyn_glob "${r%%_*}"; then
                        adang="$adang${nm##*/} "
                        break
                    fi
                    [[ $r == *_* ]] || break
                    r=${r#*_}
                done
                aln=${nm##*/}
            elif [ "$al" = 1 ] && [ -n "$aln" ] && { _dyn_cand "$w" || _dyn_glob "$w"; }; then
                adang="$adang$aln "
            fi
            case "$vm" in
                1) [[ $w == -* ]] || vdyn="$vdyn$w " ;;
                2) vdyn="$vdyn$w "; vm=0 ;;
            esac
            if [ "$w" = '-v' ]; then vm=2; fi
        fi
        i=$j
    done
    return 0
}
dyn_early() {
    local res
    [[ $1 == *['*?[$`']* ]] || return 0
    [ "${#1}" -le 16384 ] || return 0
    res=$(qmd_words "$1") || return 0
    res=$(printf '%s' "${res%%$'\n'*}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    dyn_check "$res" 0
    if [ "$deny" = 1 ]; then dynd=1; fi
}
_resolve_vars() {
    local LC_ALL=C r=$1 rest=$1 nm val out pre post m head tail base=0 k=0 n pos
    local -a ends=() nms=() vals=()
    rcmd=$1
    [[ $r == *=* && $r == *'$'* ]] || return 1
    [ "${#r}" -le 16384 ] || return 1
    while [[ $rest =~ $VARASSIGN ]]; do
        m=${BASH_REMATCH[0]} nm=${BASH_REMATCH[2]} val=${BASH_REMATCH[3]}
        pre=${rest%%"$m"*}
        base=$((base + ${#pre} + ${#m}))
        rest=${rest#*"$m"}
        case "$val" in
            \"*\") val=${val#\"} val=${val%\"} ;;
            \'*\') val=${val#\'} val=${val%\'} ;;
        esac
        ends[k]=$base nms[k]=$nm vals[k]=$val
        k=$((k + 1))
    done
    n=$k
    while [ "$k" -gt 0 ]; do
        k=$((k - 1))
        pos=${ends[k]} nm=${nms[k]} val=$'\001'$k$'\002'
        head=${r:0:pos} tail=${r:pos}
        tail=${tail//"\${$nm}"/$val}
        out=''
        while [[ $tail == *"\$$nm"* ]]; do
            pre=${tail%%"\$$nm"*}
            post=${tail#*"\$$nm"}
            case "${post:0:1}" in
                [A-Za-z0-9_]) out="$out$pre\$$nm" ;;
                *) out=$out$pre$val ;;
            esac
            tail=$post
        done
        r=$head$out$tail
    done
    while [ "$k" -lt "$n" ]; do
        r=${r//$'\001'$k$'\002'/${vals[k]}}
        k=$((k + 1))
    done
    rcmd=$r
    [ "$rcmd" != "$1" ]
}

qmd_check() {
    local cmd=$1 depth=$2 cmd_lc crude res words words_lc dec aq raw
    checks=$((checks + 1))
    if [ "$depth" -gt 4 ] || [ "$checks" -gt 64 ]; then deny=1; return 0; fi
    if _resolve_vars "$cmd"; then
        res=$rcmd
        qmd_check "$res" "$depth"
        if [ "$deny" = 1 ]; then return 0; fi
    fi
    cmd_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;')
    crude=${cmd//\\$'\n'/}
    crude=$(printf '%s' "$crude" | LC_ALL=C tr '[:upper:]\n\r' '[:lower:];;')
    crude=${crude//\$\'/\'}
    crude=${crude//\$\"/\"}
    # shellcheck disable=SC1003 # a literal backslash in the tr set
    crude=$(printf '%s' "$crude" | LC_ALL=C tr -d '"'\''\\')

    case "$cmd_lc$crude" in
        *qmd*|*\$\'*|*\$\"*|*tmux*|*screen*|*pwsh*|*powershell*) ;;
        *) [ -n "$wr" ] || { dyn_early "$cmd"; return 0; } ;;
    esac
    if [[ $cmd =~ $FILTDECO ]] || [[ $cmd_lc =~ $FILTREDEF ]] ||
        [[ $cmd == *"\$'"* ]] || [[ $cmd == *'$"'* ]]; then
        nofilt=1
    fi
    if [ "$depth" -gt 0 ]; then
        nested=$((nested + ${#cmd}))
        if [ "$nested" -gt 8192 ]; then deny=1; return 0; fi
    fi
    if res=$(qmd_words "$cmd"); then
        words=${res%%$'\n'*}
        res=${res#*$'\n'}
        dec=${res#*$'\n'}
        dec=${dec%.}
        res=${res%%$'\n'*}
        words_lc=$(printf '%s' "$words" | LC_ALL=C tr '[:upper:]' '[:lower:]')
        raw=1
        readers_only "$words_lc" && raw=0
        [ "$depth" -gt 0 ] || allw=$words_lc
        dyn_check "$words_lc" 0
        if [ "$deny" = 1 ]; then
            dynd=1
        elif [[ $words_lc =~ $BARE$BOUND ]]; then
            deny=1
        elif [ "$raw" = 1 ] && [[ $cmd_lc =~ $BARE$RAWBOUND ]]; then
            deny=1
        elif [ "$raw" = 1 ] && qp_deny "${res#:}"; then
            deny=1
        elif [ "$depth" -gt 0 ] && [[ $words_lc =~ $SUBPROG ]]; then
            deny=1
        elif [[ $crude == *qmd* ]] && { [[ $words_lc =~ $SUBTOP ]] ||
            { [[ $words_lc =~ $CASEWORD ]] && [[ $words_lc =~ $SUBPROG ]]; }; }; then
            deny=1
        elif { [[ $words_lc =~ $POSPROG ]] || [[ $words_lc =~ $POSVERB ]]; } && names_verb "$words_lc"; then
            deny=1
        else
            qmd_nested "$words_lc" "$dec" "$depth"
        fi
    elif [ "$depth" -gt 0 ] && [[ $crude == *qmd* ]]; then
        deny=1
    elif [[ $cmd == *"\\c'"* ]] && [[ $crude == *qmd* ]]; then
        deny=1
    elif [ "$(printf '%s' "$cmd" | LC_ALL=C wc -c)" -gt 16384 ] &&
        { { [[ $crude == *qmd* ]] &&
            { [[ $crude == *query* || $crude == *search* ]] || [[ $cmd == *"\$'"* || $cmd == *'$"'* ]]; }; } ||
            [[ $cmd_lc$crude == *tmux* || $cmd_lc$crude == *screen* ||
                $cmd_lc$crude == *pwsh* || $cmd_lc$crude == *powershell* ]] ||
            [[ $cmd == *"\$'"* ]]; }; then
        deny=1
    elif [[ $cmd_lc =~ $BARE$BOUND ]] || [[ $crude =~ $BARE$BOUND ]]; then
        deny=1
    else
        aq=$(ansi_q)
        if [[ $aq =~ $AQ_ARGS ]] || [[ $aq =~ $AQ_WORD ]]; then
            deny=1
        fi
    fi
    return 0
}

IFS= read -r -d '' QA_JQ <<'QA_JQ_EOF' || true # swallow-ok: read -d '' returns 1 at the heredoc's end
def lc: (. // "") | ascii_downcase;
def b: lc | sub("^.*[/\\\\]"; "") | sub("\\.(exe|cmd)$"; "");
def wv: if .t == "lit" then .v else (.raw // "") end;
def isq: .t == "lit" and ((.v | b) | test("^qmd(\\.(ts|js|mjs|cjs))?$"));
def isverb: .t == "lit" and ((.v | lc) | IN("query", "search", "vsearch"));
def interp: (.prog | b) | test("^(bash|sh|zsh|dash|ksh|rbash|mksh|ash|fish|csh|tcsh|busybox|python[0-9.]*|pypy[0-9]*|perl[0-9.]*|ruby[0-9.]*|node|nodejs|deno|bun|awk|gawk|mawk|nawk|php[0-9.]*|lua[0-9.]*|tclsh[0-9.]*|osascript)$");
def wrapper: "bun", "bunx", "node", "nodejs", "npx", "deno", "timeout", "nice", "ionice", "chrt", "taskset", "stdbuf", "setsid", "nohup", "time", "command", "builtin", "exec", "env", "sudo", "doas", "xargs", "watch", "unbuffer", "flock", "unshare", "nsenter", "chroot", "strace", "ltrace", "firejail", "bwrap", "systemd-run", "su", "runuser", "pkexec";
def runtime: "bun", "bunx", "node", "nodejs", "npx", "deno";
def runq:
  .argv as $a
  | if ($a | length) == 0 then null
    elif ($a[0] | isq) then {r: $a[1:], stop: true}
    elif ((.prog | b) | IN(wrapper)) or (($a[0] | wv | b) | IN(wrapper)) then
      ([range(0; $a | length) | select($a[.] | isq)] | first) as $j
      | if $j == null then null
        elif ($a[1:$j] | all(.[]; .t == "lit" and (.v | (test("^-|^[0-9.]+[smhd]?$|=") or (b | IN(wrapper)))))) | not then null
        else {r: $a[$j + 1:], stop: (((.prog | b) | IN(runtime)) or (($a[0] | wv | b) | IN(runtime)))} end
    else null end;
def qverdict($q):
  $q.r as $w
  | [range(0; $w | length) as $i | $w[$i] as $x
     | if $x.t != "lit" then "legacy"
       elif $q.stop and (($x.v // "") | length) == 0
            and ($i == 0 or (($w[$i - 1].t == "lit") and (($w[$i - 1].v | startswith("-")) | not))) then "allow"
       elif $x | isverb then "deny"
       else empty end]
  | (first // "allow");
def findact: "-exec", "-execdir", "-ok", "-okdir";
# An action's argv ends at `;` or at `{} +`.
def actionargv: . as $w
  | ([range(0; $w | length) | select($w[.].t == "lit" and ($w[.].v == ";" or ($w[.].v == "+" and . > 0 and $w[. - 1].t == "lit" and $w[. - 1].v == "{}")))] | first) as $e
  | if $e == null then $w else $w[:$e] end;
# Each action's argv. An action's own words are its program's arguments, not another
# action; the walk resumes early only past a word that may turn out to be the terminator.
def actionargvs: . as $a
  | ([range(0; $a | length) | select($a[.].t == "lit" and ($a[.].v | IN(findact)))] | first) as $s
  | if $s == null then empty
    else ($a[$s + 1:] | actionargv) as $v
      | $v, ($a[($s + 2 + (([range(0; $v | length) | select($v[.].t != "lit" or $v[.].g)] | first) // ($v | length))):] | actionargvs)
    end;
# A runner's program is its first word past flags, a bare flag's value, numbers,
# assignments and other wrappers, so `nice -n 5 find` runs find and `nice echo find` does not.
def runnerfind: .argv as $a
  | ([range(1; $a | length) | select($a[.].t == "lit" and (($a[.].v | b) == "find"))] | first) as $f
  | $f != null and all(range(1; $f); . as $i
      | ($a[$i] | .t == "lit" and (.v | test("^-|^[0-9.]+[smhd]?$|=") or (b | IN(wrapper))))
        or ($a[$i - 1] | .t == "lit" and (.v | test("^-[A-Za-z]$"))));
# find itself, or a runner whose program is find.
def runsfind: ((.prog | b) == "find") or (((.opaque // "") | startswith("it runs its arguments")) and runnerfind);
def findq: .argv as $a
  | runsfind and ([$a | actionargvs
      | {argv: ., prog: null}
      | runq as $q | $q != null and (qverdict($q) == "deny")] | any);
def words: [.argv[] | wv] | join(" ") | ascii_downcase;
def mention: ([.argv[] | wv] + [(.redirs // [])[] | ((.text // ""), (.w.raw // ""))]) | join(" ") | ascii_downcase | contains("qmd");
def namesverb: words | test("qmd.*(^|[^a-z0-9_-])(query|search|vsearch)([^a-z0-9_-]|$)");
def inpipe: any((.in // [])[]; . == "pipe");
def viaenv: (.via // []) | any(. == "env");
# Three shapes that only MENTION qmd, where the regex reader sees a
# quoted `|` or `;` as a command boundary. Each is allowed on the parsed position,
# where a quoted separator is no boundary, and only for these programs:
#   datascript  the sanctioned wrapper or the results-bullet writer, all-literal
#               arguments (a substitution is its own position and still read),
#               no env, no assignment, no heredoc text
#   findreader  find whose every -exec/-execdir/-ok/-okdir runs a plain reader
#   plainfilter a pipe consumer that is a plain non-executing filter (no --pre)
def lits: [.argv[]] | all(.[]; .t == "lit");
def plainpos: ((.assigns // []) | length) == 0 and ((.via // []) | length) == 0 and ((.redirs // []) | all(.[]; (.text // "") == ""));
def scriptb: (if ((.prog | b) | IN("bash", "sh")) then .argv[1] else .argv[0] end) | if . == null then "" else ((.v // "") | b) end;
def datascript: plainpos and lits and (.opaque == null) and (.body == null) and (scriptb | IN("qmd-bounded.sh", "append-results.sh"));
def execprogs: [.argv | . as $a | range(0; length) | select($a[.].v | IN("-exec", "-execdir", "-ok", "-okdir")) | (($a[. + 1].v // "") | b)];
def findreader: ((.prog | b) == "find") and (.opaque == "find runs a command") and plainpos and lits
  and (execprogs | length > 0) and (execprogs | all(.[]; IN("grep", "egrep", "fgrep", "cat", "head", "tail", "wc", "ls")))
  and ([.argv[] | .v | startswith("--pre")] | any | not);
def plainfilter: plainpos and lits and (.opaque == null) and (.body == null) and ((.prog | b) | IN("grep", "egrep", "fgrep", "head", "tail", "wc", "cat", "cut"))
  and ([.argv[] | .v | startswith("--pre")] | any | not);
def posv($men):
  runq as $q
  | if findq then "deny"
    elif viaenv then (if $q != null then qverdict($q) else "legacy" end | if . == "deny" then "deny" else "legacy" end)
    elif ((.assigns // []) | length) > 0 then "legacy"
    elif $q != null then qverdict($q)
    elif datascript then "allow"
    elif findreader then "allow"
    elif (.opaque != null) or (interp and (.body == null)) then "legacy"
    elif inpipe and plainfilter then "allow"
    elif mention then "legacy"
    elif $men and inpipe then "legacy"
    else "allow" end;
([.[] | select(runq == null and mention)] | length > 0) as $men
| [.[] | posv($men)] as $v
| if any($v[]; . == "deny") then "deny"
  elif any($v[]; . == "legacy") then "legacy"
  else "allow" end
QA_JQ_EOF

deny=0 checks=0 nested=0 nofilt=0 wr="" allw="" rcmd="" dynd=0
cmd_nq=$(printf '%s' "${cmd//\\$'\n'/}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -d "'\"\\\\")
qa_verdict=legacy
[ "${#cmd}" -le 8192 ] || cmd_nq=
case "$cmd_nq" in
    *qmd*)
        qa_lib=${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh
        # shellcheck source=../lib/bash-ast.sh
        if ! { [ -r "$qa_lib" ] && . "$qa_lib"; } 2>/dev/null; then
            echo "block-bare-qmd-query: cannot load $qa_lib - failing closed" >&2
            exit 2
        fi
        qa_rc=0
        qa_pos=$(bash_ast_positions "$cmd" 2>/dev/null) || qa_rc=$? # swallow-ok: the rc is read next
        case "$qa_rc" in
            0)
                # swallow-ok: a jq failure leaves the verdict legacy, so qmd_check decides
                qa_verdict=$(printf '%s' "$qa_pos" | jq -r "$QA_JQ" 2>/dev/null) || qa_verdict=legacy
                ;;
            2)
                case "$cmd_nq" in
                    *query* | *search*)
                        echo "block-bare-qmd-query: shfmt not on PATH, so this command that names qmd and a search verb cannot be read; refusing. Install shfmt (a station install goes to a test VM first) or bypass with QMD_UNBOUNDED_OK=1." >&2
                        exit 2
                        ;;
                esac
                ;;
            5)
                echo "block-bare-qmd-query: the command model timed out, so this command that names qmd cannot be read; refusing. Split the command, or bypass with QMD_UNBOUNDED_OK=1." >&2
                exit 2
                ;;
        esac
        ;;
esac
case "$qa_verdict" in
    deny) deny=1 ;;
    allow) exit 0 ;;
    *) qmd_check "$cmd" 0 ;;
esac

if [ "$deny" = 1 ]; then
    bounded="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" 2>/dev/null && pwd)/qmd-bounded.sh"
    cmd_nowrap=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    cmd_nowrap=${cmd_nowrap//qmd-bounded.sh/}
    cmd_nowrap=${cmd_nowrap//qmd:\/\//}
    if [[ $cmd == *qmd-bounded.sh* && $cmd_nowrap != *qmd* ]]; then
        cat >&2 <<DENY
block-bare-qmd-query: this command names the sanctioned qmd-bounded.sh wrapper, but its shape could not be read as safe, so it is refused (it is not a bare qmd call).

Run the wrapper alone, then filter its output in a second call or a file:
    bash $bounded query -c <collection> "<question>" > out.txt
    grep -E '<pattern>' out.txt
A piped stage that runs its input (sh, xargs, an interpreter with no script) or a launcher around the wrapper is what trips this.

Bypass (deliberate, session-sticky): launch with QMD_UNBOUNDED_OK=1.
DENY
        exit 2
    fi
    if [ "$dynd" = 1 ]; then
        cat >&2 <<DENY
block-bare-qmd-query: a word in this command's program position is a command substitution, a glob, a variable bound at run time or a function, so the guard cannot rule out that it runs a qmd search; it is refused (it is not necessarily a bare qmd call).

Spell the program out in the command: run a substitution in its own call and write its printed value in, or write the literal name a glob, a variable or a function stands for. A real qmd search runs under the group deadline:
    bash $bounded query -c <collection> "<question>"

Bypass (deliberate, session-sticky): launch with QMD_UNBOUNDED_OK=1.
DENY
        exit 2
    fi
    cat >&2 <<DENY
block-bare-qmd-query: a bare qmd query/search/vsearch is refused.

The qmd launcher forwards no signals, so when this call is killed — by the Bash
tool's timeout, a timeout(1) prefix or the session ending — its bun child keeps
running on the GPU, orphaned. Five such queries ran for ~15 h.

Run it under the group deadline instead (default ${QMD_TIMEOUT_SECS:-300} s, set QMD_TIMEOUT_SECS):
    bash $bounded query -c <collection> "<question>"
or use the qmd MCP tool (mcp__qmd__query), which the harness manages.

Non-search verbs (status, update, embed, collection, get) are not refused.
Bypass (deliberate, session-sticky): launch with QMD_UNBOUNDED_OK=1.
DENY
    exit 2
fi

exit 0
