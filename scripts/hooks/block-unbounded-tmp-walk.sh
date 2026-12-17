#!/usr/bin/env bash
# block-unbounded-tmp-walk.sh: PreToolUse Bash guard, refuses an unbounded recursive walk of the himmel_tmp root (decision 2105); probe first, then bound it.
# Hook I/O: tool-call JSON on stdin; exit 0 allows, exit 2 denies and stderr reaches Claude. A workflow guard: unparseable input is allowed. bash 3.2-safe.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
export LC_ALL=C

input=""
IFS= read -r -d '' input 2>/dev/null || true  # swallow-ok: read -d '' returns 1 at EOF on every input; empty input is allowed below
[ -n "$input" ] || exit 0
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-unbounded-tmp-walk.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
fields=$(jq -r '(.tool_name // "") + "\n" + ((.cwd // "") | tostring | gsub("\n"; " ")) + "\n" + (.tool_input.command // "")' <<<"$input" 2>/dev/null) || exit 0  # swallow-ok: a workflow guard allows a call it cannot parse
tool=${fields%%$'\n'*}
fields=${fields#*$'\n'}
cwd=${fields%%$'\n'*}
cmd=${fields#*$'\n'}

[ "$tool" = "Bash" ] || exit 0
if [ "${#cmd}" -le 4096 ]; then
    norm=${cmd//$'\\\n'/}
    normc=${norm//\\?/ }
    normc=${normc//[\"\'$]/ }
    normb=${norm//[\"\'\\$]/ }
    norm=${norm//[\"\'\\$]/}
else
    stx=$'\002'
    norm=$(printf '%s' "$cmd" | tr '\n' "$stx" | sed "s/\\\\${stx}//g" | tr "$stx" '\n' | tr -d "\"'\\\\\$" 2>/dev/null) || norm=$cmd  # swallow-ok: on a pipeline failure the raw text still prefilters on the literal name
    normb=$(printf '%s' "$cmd" | tr '\n' "$stx" | sed "s/\\\\${stx}//g" | tr "$stx" '\n' | tr "\"'\\\\\$" '    ' 2>/dev/null) || normb=$cmd  # swallow-ok: on a pipeline failure the raw text still prefilters on the literal name
    normc=$(printf '%s' "$cmd" | tr '\n' "$stx" | sed "s/\\\\${stx}//g" | sed 's/\\./ /g' | tr "$stx" '\n' | tr "\"'\$" '   ' 2>/dev/null) || normc=$cmd  # swallow-ok: on a pipeline failure the raw text still prefilters on the literal name
fi
case $cmd$norm$cwd in *himmel_tmp*) ;; *) exit 0 ;; esac
forcep=0
case $cmd in *\$\{*) case $cmd in *env*) forcep=1 ;; esac ;; esac

SEP=$'\001'
G6=$'\006'
G7=$'\007'
PM=$'\004'
PIN=$'\005'
NL=$'\n'
BS=$'\\'
ROOT_RE="(^|[^[:alnum:]_=!-])himmel_tmp(/+(\\.|\\*[^[:space:]\"')]*)?)*([\"')[:space:];&|<>]|\$)"
WALKER_RE='os\.walk|rglob\(|walk\(|glob\([^)]*\*\*|recursive[^[:alnum:]_=:]{0,2}[[:space:]]*[:=][[:space:]]*(true|True|TRUE|1)([^[:alnum:]_]|$)|File::Find|Find\.find|walkdir'
MAXD=8
TOOL_RE='(^|[^[:alnum:]_.-])(find|gfind|grep|egrep|fgrep|zgrep|rgrep|rg|ag|ack|fd|fdfind|tree|du|python[0-9.]*|node|nodejs|deno|bun|perl|ruby|php)([^[:alnum:]_.-]|$)'
REL_WALK_RE="os\\.walk\\([[:space:]]*[\"']([A-Za-z0-9_][A-Za-z0-9_./-]*)[\"']"
PARSE_RE='(^|[^[:alnum:]_.-])(find|gfind|grep|egrep|fgrep|zgrep|rgrep|rg|ag|ack|fd|fdfind|tree|ls)([^[:alnum:]_.-]|$)'
LS_RE='(^|[^[:alnum:]_.-])ls([^[:alnum:]_.-]|$)'
RECUR_RE='[[:space:]](-[a-zA-Z0-9]*R[a-zA-Z0-9]*|--recursive)([^[:alnum:]]|$)'

SEGS=''
SUBS=''
RS=$'\002'
ORM=$'\003'
SE=0
subst_end() {
    local s=$1 j=$2 n=${#1} d=1 q='' c wd='' cst='' cmds=1 term pe=-1
    while [ "$j" -lt "$n" ]; do
        c=${s:j:1}
        case $q in
            "'")
                [ "$c" != "'" ] || q=''
                ;;
            '"')
                if [ "$c" = "$BS" ]; then
                    j=$((j + 1))
                elif [ "$c" = '"' ]; then
                    q=''
                elif [ "$c" = '$' ] && [ "${s:j+1:1}" = '(' ]; then
                    subst_end "$s" $((j + 2))
                    j=$SE
                fi
                ;;
            A)
                if [ "$c" = "$BS" ]; then
                    j=$((j + 1))
                elif [ "$c" = "'" ]; then
                    q=''
                fi
                ;;
            *)
                if [[ $c == [[:alnum:]_] ]]; then
                    wd+=$c
                else
                    if [ -n "$wd" ]; then
                        case $c in [[:space:]] | ';' | '|' | '&' | '(' | ')' | '<' | '>') term=1 ;; *) term=0 ;; esac
                        if [ "$term" = 1 ] && [ "$cmds" = 1 ]; then
                            if [ "$wd" = case ]; then
                                cst+=,$d
                            elif [ "$wd" = "esac" ] && [ -n "$cst" ]; then
                                cst=${cst%,*}
                            fi
                        fi
                        case $wd in then | do | else | elif | if | while | until | time | in) ;; *) cmds=0 ;; esac
                        wd=''
                    fi
                    case $c in
                        ';' | '&' | '|' | "$NL" | '{') cmds=1 ;;
                        [[:space:]] | '!') ;;
                        *) cmds=0 ;;
                    esac
                    case $c in
                        "$BS")
                            pe=$((j + 2))
                            j=$((j + 1))
                            ;;
                        '#')
                            case ${s:j-1:1} in
                                [[:space:]] | ';' | '|' | '&' | '(')
                                    if [ "$pe" != "$j" ]; then
                                        while [ "$j" -lt "$n" ] && [ "${s:j:1}" != "$NL" ]; do j=$((j + 1)); done
                                        continue
                                    fi
                                    ;;
                            esac
                            ;;
                        "'") q="'" ;;
                        '"') q='"' ;;
                        '$')
                            if [ "${s:j+1:1}" = "'" ]; then
                                q=A
                                j=$((j + 1))
                            fi
                            ;;
                        '(')
                            d=$((d + 1))
                            cmds=1
                            ;;
                        ')')
                            if [ -z "$cst" ] || [ "$d" != "${cst##*,}" ]; then
                                d=$((d - 1))
                                if [ "$d" -le 0 ]; then
                                    SE=$j
                                    return
                                fi
                            fi
                            cmds=1
                            ;;
                    esac
                fi
                ;;
        esac
        j=$((j + 1))
    done
    SE=$((n - 1))
}
bt_end() {
    local s=$1 k=$(($2 + 1)) n=${#1}
    while [ "$k" -lt "$n" ] && [ "${s:k:1}" != '`' ]; do
        if [ "${s:k:1}" = "$BS" ]; then k=$((k + 1)); fi
        k=$((k + 1))
    done
    [ "$k" -lt "$n" ] || k=$((n - 1))
    SE=$k
}
HS=''
heredoc_subs() {
    local b=$1 p=0 rest pre pos
    HS=''
    while :; do
        rest=${b:p}
        case $rest in *"\$("*) ;; *) break ;; esac
        pre=${rest%%"\$("*}
        pos=$((p + ${#pre}))
        p=$((pos + 2))
        [ "${b:pos-1:1}" != "$BS" ] || [ "$pos" = 0 ] || continue
        subst_end "$b" "$p"
        HS+=${b:pos+2:SE-pos-2}$SEP
        p=$((SE + 1))
    done
    p=0
    while :; do
        rest=${b:p}
        case $rest in *'`'*) ;; *) break ;; esac
        pre=${rest%%'`'*}
        pos=$((p + ${#pre}))
        p=$((pos + 1))
        [ "${b:pos-1:1}" != "$BS" ] || [ "$pos" = 0 ] || continue
        bt_end "$b" "$pos"
        HS+=${b:pos+1:SE-pos-1}$SEP
        p=$((SE + 1))
    done
}
split_segments() {
    local s=$1 n=${#1} i=0 c q='' cur='' cursubs='' pend='' tag line rest j w pe=-1 hq hb prevpipe=0 iso nxt pc newprev didx att cnt t nk reach
    SEGS=''
    SUBS=''
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        if [ "$q" = "'" ]; then
            cur+=$c
            [ "$c" != "'" ] || q=''
        elif [ "$q" = A ]; then
            if [ "$c" = "$BS" ]; then
                cur+=$c${s:i+1:1}
                i=$((i + 1))
            else
                cur+=$c
                [ "$c" != "'" ] || q=''
            fi
        elif [ "$q" = '"' ]; then
            if [ "$c" = "$BS" ] && [ "${s:i+1:1}" = "$NL" ]; then
                i=$((i + 1))
            elif [ "$c" = "$BS" ]; then
                cur+=$c${s:i+1:1}
                i=$((i + 1))
            elif [ "$c" = '$' ] && [ "${s:i+1:1}" = '(' ]; then
                subst_end "$s" $((i + 2))
                cursubs+=${s:i+2:SE-i-2}$SEP
                cur+=${s:i:SE-i+1}
                i=$SE
            elif [ "$c" = '`' ]; then
                bt_end "$s" "$i"
                cursubs+=${s:i+1:SE-i-1}$SEP
                cur+=${s:i:SE-i+1}
                i=$SE
            else
                cur+=$c
                [ "$c" != '"' ] || q=''
            fi
        else
            case $c in
                "'" | '"') q=$c cur+=$c ;;
                '$')
                    cur+=$c
                    if [ "${s:i+1:1}" = "'" ]; then
                        cur+="'"
                        q=A
                        i=$((i + 1))
                    elif [ "${s:i+1:1}" = '(' ]; then
                        subst_end "$s" $((i + 2))
                        cursubs+=${s:i+2:SE-i-2}$SEP
                        cur+=${s:i:SE-i+1}
                        i=$SE
                    fi
                    ;;
                '`')
                    bt_end "$s" "$i"
                    cursubs+=${s:i+1:SE-i-1}$SEP
                    cur+=${s:i:SE-i+1}
                    i=$SE
                    ;;
                '#')
                    if [ -z "$cur" ] || { [[ ${cur: -1} == [[:space:]] ]] && [ "$pe" != "$i" ]; }; then
                        while [ "$i" -lt "$n" ] && [ "${s:i:1}" != "$NL" ]; do i=$((i + 1)); done
                        continue
                    fi
                    cur+=$c
                    ;;
                "$BS")
                    if [ "${s:i+1:1}" != "$NL" ]; then cur+=$c${s:i+1:1}; pe=$((i + 2)); fi
                    i=$((i + 1))
                    ;;
                '<')
                    cur+=$c
                    if [ "${s:i:2}" = '<<' ] && [ "${s:i:3}" != '<<<' ]; then
                        cur+='<'
                        i=$((i + 1))
                        j=$((i + 1))
                        [ "${s:j:1}" != '-' ] || j=$((j + 1))
                        while [ "${s:j:1}" = ' ' ]; do j=$((j + 1)); done
                        rest=${s:j}
                        hq=U
                        case $rest in
                            "'"*) w=${rest#\'} tag=${w%%\'*} hq=Q ;;
                            '"'*) w=${rest#\"} tag=${w%%\"*} hq=Q ;;
                            *)
                                tag=${rest%%[[:space:];&|<>()]*}
                                if [[ $tag == "$BS"* ]]; then tag=${tag#"$BS"} hq=Q; fi
                                ;;
                        esac
                        t=${SEGS//[!$SEP]/}
                        [ -z "$tag" ] || pend+=$hq${#t}$G7$tag$SEP
                    fi
                    ;;
                '(')
                    push_seg 0 "$prevpipe"
                    prevpipe=0
                    SUBS+=$cursubs$RS
                    cursubs=''
                    if [[ ${cur#"$ORM"} =~ ^([[:space:]]*(if|elif|then|else|do|while|until|!|\{|time([[:space:]]+-p)?)([[:space:]]|$))*[[:space:]]*$ ]]; then
                        subst_end "$s" $((i + 1))
                        SEGS+=$SEP
                        SUBS+=${s:i+1:SE-i-1}$SEP$RS
                        i=$SE
                    fi
                    cur=''
                    ;;
                ';' | '&' | '|' | ')')
                    nxt=${s:i+1:1}
                    pc=''
                    [ "$i" -eq 0 ] || pc=${s:i-1:1}
                    if [ "$c" = '&' ] && { [ "$pc" = '>' ] || [ "$pc" = '<' ] || [ "$nxt" = '>' ]; }; then
                        cur+=$c
                        i=$((i + 1))
                        continue
                    fi
                    iso=0
                    newprev=0
                    case $c in
                        '|')
                            if [ "$nxt" != '|' ]; then
                                iso=1
                                newprev=1
                            fi
                            ;;
                        '&')
                            if [ "$pc" = '|' ]; then
                                newprev=$prevpipe
                            elif [ "$nxt" != '&' ] && [ "$nxt" != '>' ] && [ "$pc" != '&' ] && [ "$pc" != '>' ] && [ "$pc" != '<' ]; then
                                iso=1
                            fi
                            ;;
                    esac
                    if [ "$c" = '|' ] && [ "$nxt" = '|' ]; then
                        [[ $cur == "$ORM"* ]] || cur=$ORM$cur
                        push_seg "$iso" "$prevpipe"
                        cur=$ORM
                        i=$((i + 1))
                    else
                        push_seg "$iso" "$prevpipe"
                        cur=''
                    fi
                    prevpipe=$newprev
                    SUBS+=$cursubs$RS
                    cursubs=''
                    ;;
                "$NL")
                    cur+=$c
                    i=$((i + 1))
                    t=${SEGS//[!$SEP]/}
                    cnt=${#t}
                    while [ -n "$pend" ]; do
                        tag=${pend%%"$SEP"*}
                        pend=${pend#*"$SEP"}
                        hq=${tag:0:1}
                        tag=${tag:1}
                        didx=${tag%%"$G7"*}
                        tag=${tag#*"$G7"}
                        hb=''
                        while [ "$i" -lt "$n" ]; do
                            rest=${s:i}
                            line=${rest%%"$NL"*}
                            i=$((i + ${#line} + 1))
                            line=${line#"${line%%[!$'\t']*}"}
                            [ "$line" != "$tag" ] || break
                            hb+=$line$NL
                        done
                        att=$NL$hb
                        reach=1
                        if [ "$didx" -lt "$cnt" ]; then
                            seg_append "$didx" "$att"
                            nk=$didx
                            while [ "$nk" -lt "$cnt" ]; do
                                nk=$((nk + 1))
                                if [ "$nk" -lt "$cnt" ]; then
                                    seg_has_pin "$nk" || { reach=0; break; }
                                    seg_append "$nk" "$att"
                                else
                                    [ "$prevpipe" = 1 ] || reach=0
                                fi
                            done
                        fi
                        if [ "$reach" = 1 ]; then cur+=$hb; fi
                        if [ "$hq" = U ]; then
                            heredoc_subs "$hb"
                            cursubs+=$HS
                        fi
                    done
                    push_seg 0 "$prevpipe"
                    [[ $cur != *[![:space:]]* ]] || prevpipe=0
                    SUBS+=$cursubs$RS
                    cursubs=''
                    cur=''
                    continue
                    ;;
                *) cur+=$c ;;
            esac
        fi
        i=$((i + 1))
    done
    push_seg 0 "$prevpipe"
    SEGS=${SEGS%"$SEP"}
    SUBS+=$cursubs
}
seg_has_pin() {
    local k=$1 rest=$SEGS m=0 one
    while [ "$m" -lt "$k" ]; do
        rest=${rest#*"$SEP"}
        m=$((m + 1))
    done
    one=${rest%%"$SEP"*}
    one=${one#"$ORM"}
    one=${one#"$PM"}
    [[ $one == "$PIN"* ]]
}
seg_append() {
    local k=$1 add=$2 head='' rest=$SEGS m=0 one
    while [ "$m" -lt "$k" ]; do
        head+=${rest%%"$SEP"*}$SEP
        rest=${rest#*"$SEP"}
        m=$((m + 1))
    done
    one=${rest%%"$SEP"*}
    SEGS=$head$one$add${rest#"$one"}
}
push_seg() {
    local pf=''
    [ "$1" = 0 ] || pf=$PM
    [ "$2" = 0 ] || pf+=$PIN
    if [[ $cur == "$ORM"* ]]; then SEGS+=$ORM$pf${cur#"$ORM"}$SEP; else SEGS+=$pf$cur$SEP; fi
}

TW=()
HSTR=''
nw=0
NLI=-1
NLP=-1
tokenize() {
    local s=$1 n=${#1} i=0 c w='' has=0 q='' redir=0
    HSTR=''
    TW=()
    nw=0
    NLI=-1
    NLP=-1
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        case $q in
            "'")
                if [ "$c" = "'" ]; then q=''; else w+=$c; fi
                ;;
            A)
                if [ "$c" = "$BS" ]; then
                    w+=${s:i+1:1}
                    i=$((i + 1))
                elif [ "$c" = "'" ]; then q=''; else w+=$c; fi
                ;;
            '"')
                if [ "$c" = "$BS" ]; then
                    w+=${s:i+1:1}
                    i=$((i + 1))
                elif [ "$c" = '$' ] && [ "${s:i+1:1}" = '(' ]; then
                    subst_end "$s" $((i + 2))
                    w+=${s:i:SE-i+1}
                    i=$SE
                elif [ "$c" = '`' ]; then
                    bt_end "$s" "$i"
                    w+=${s:i:SE-i+1}
                    i=$SE
                elif [ "$c" = '"' ]; then q=''; else w+=$c; fi
                ;;
            *)
                case $c in
                    "'") q="'" has=1 ;;
                    '"') q='"' has=1 ;;
                    '$')
                        if [ "${s:i+1:1}" = "'" ]; then
                            q=A
                            has=1
                            i=$((i + 1))
                        elif [ "${s:i+1:1}" = '(' ]; then
                            subst_end "$s" $((i + 2))
                            w+=${s:i:SE-i+1}
                            has=1
                            i=$SE
                        else
                            w+=$c
                        fi
                        ;;
                    '`')
                        bt_end "$s" "$i"
                        w+=${s:i:SE-i+1}
                        has=1
                        i=$SE
                        ;;
                    "$BS")
                        w+=${s:i+1:1}
                        has=1
                        i=$((i + 1))
                        ;;
                    [[:space:]])
                        if [ -n "$w" ] || [ "$has" = 1 ]; then emit_word; fi
                        w=''
                        has=0
                        if [ "$c" = "$NL" ] && [ "$NLI" -lt 0 ]; then
                            NLI=$nw
                            NLP=$i
                            i=$n
                        fi
                        ;;
                    '<' | '>')
                        if [ "$has" = 1 ] || [[ $w == *[![:digit:]]* ]]; then emit_word; fi
                        w=''
                        has=0
                        redir=1
                        if [ "${s:i:3}" = '<<<' ]; then
                            redir=2
                            i=$((i + 2))
                        fi
                        if [ "${s:i+1:1}" = '&' ]; then i=$((i + 1)); fi
                        ;;
                    '&')
                        if [ "${s:i+1:1}" = '>' ]; then
                            if [ -n "$w" ] || [ "$has" = 1 ]; then emit_word; fi
                            w=''
                            has=0
                            redir=1
                        else
                            w+=$c
                        fi
                        ;;
                    *) w+=$c ;;
                esac
                ;;
        esac
        i=$((i + 1))
    done
    if [ -n "$w" ] || [ "$has" = 1 ]; then emit_word; fi
}
emit_word() {
    if [ "$redir" = 2 ]; then
        HSTR+=$w$NL
        redir=0
    elif [ "$redir" = 1 ]; then
        redir=0
    else
        TW[nw]=$w
        nw=$((nw + 1))
    fi
}

in_root=0
lvl=0
LV=0
stdin_ok=0
walk_level() {
    local cur=$1 w=$2 rest comp pre
    LV=$cur
    [ -n "$w" ] || return 0
    case /$w/ in
        */himmel_tmp/*)
            pre=${w%%himmel_tmp*}
            if [ -z "$pre" ] || [ "${pre: -1}" = / ]; then
                LV=1
                rest=${w#*himmel_tmp}
            else
                LV=0
                return 0
            fi
            ;;
        *)
            case $w in
                /* | '~'* | '$'*)
                    LV=0
                    return 0
                    ;;
            esac
            [ "$cur" -ge 1 ] || return 0
            rest=$w
            ;;
    esac
    while [ -n "$rest" ]; do
        comp=${rest%%/*}
        if [[ $rest == */* ]]; then rest=${rest#*/}; else rest=''; fi
        case $comp in
            '' | .) ;;
            ..) [ "$LV" -le 0 ] || LV=$((LV - 1)) ;;
            *) LV=$((LV + 1)) ;;
        esac
    done
}
set_lvl() {
    lvl=${stk%% *}
    in_root=0
    [ "$lvl" != 1 ] || in_root=1
}
is_root_word() {
    local w=$1 w2 last
    w2=$w
    while [ -n "$w2" ]; do
        last=${w2##*/}
        if [ -z "$last" ] || [ "$last" = . ] || [[ $last == \** ]]; then
            if [[ $w2 == */* ]]; then w2=${w2%/*}; else w2=''; fi
        else
            break
        fi
    done
    [ -n "$w" ] || return 1
    if [ -z "$w2" ]; then
        case $w in /* | '~'* | '$'*) return 1 ;; esac
    fi
    walk_level "$lvl" "$w2"
    [ "$LV" = 1 ]
}

PO=()
npo=0
ON=()
OV=()
non=0
parse_args() {
    local shortarg=$1 longarg=" $2 " j=$3 w val rest ch
    PO=()
    npo=0
    ON=()
    OV=()
    non=0
    while [ "$j" -lt "$nw" ]; do
        w=${TW[j]}
        j=$((j + 1))
        case $w in
            --)
                while [ "$j" -lt "$nw" ]; do
                    PO[npo]=${TW[j]}
                    npo=$((npo + 1))
                    j=$((j + 1))
                done
                ;;
            --*=*)
                ON[non]=${w%%=*}
                OV[non]=${w#*=}
                non=$((non + 1))
                ;;
            --*)
                val=''
                if [[ $longarg == *" ${w#--} "* ]] && [ "$j" -lt "$nw" ]; then
                    val=${TW[j]}
                    j=$((j + 1))
                fi
                ON[non]=$w
                OV[non]=$val
                non=$((non + 1))
                ;;
            -?*)
                rest=${w#-}
                while [ -n "$rest" ]; do
                    ch=${rest:0:1}
                    rest=${rest:1}
                    val=''
                    if [[ $shortarg == *"$ch"* ]]; then
                        if [ -n "$rest" ]; then
                            val=$rest
                            rest=''
                        elif [ "$j" -lt "$nw" ]; then
                            val=${TW[j]}
                            j=$((j + 1))
                        fi
                    fi
                    ON[non]=-$ch
                    OV[non]=$val
                    non=$((non + 1))
                done
                ;;
            *)
                PO[npo]=$w
                npo=$((npo + 1))
                ;;
        esac
    done
}

has_opt() {
    local k name
    for ((k = 0; k < non; k++)); do
        for name in "$@"; do
            [ "${ON[k]}" != "$name" ] || return 0
        done
    done
    return 1
}

opt_depth_ok() {
    local k name last=''
    for ((k = 0; k < non; k++)); do
        for name in "$@"; do
            if [ "${ON[k]}" = "$name" ]; then last=${OV[k]}; fi
        done
    done
    [[ $last =~ ^[012]$ ]]
}

paths_hit() {
    local k skip=$1
    for ((k = skip; k < npo; k++)); do
        ! is_root_word "${PO[k]}" || return 0
    done
    for ((k = 0; k < non; k++)); do
        case ${ON[k]} in
            --search-path | --base-directory) ! is_root_word "${OV[k]}" || return 0 ;;
        esac
    done
    [ "$npo" -le "$skip" ] && [ "$in_root" = 1 ] && [ "$stdin_ok" != 1 ] && return 0
    return 1
}

strip_fd_exec() {
    local j=$1 m=$1 w pre
    while [ "$j" -lt "$nw" ]; do
        w=${TW[j]}
        pre=''
        if [[ $w == -[!-]* ]]; then
            pre=${w#-}
            pre=${pre%%[xX]*}
            [ "$pre" != "${w#-}" ] || pre=-
        fi
        case $w in
            --)
                while [ "$j" -lt "$nw" ]; do
                    TW[m]=${TW[j]}
                    m=$((m + 1))
                    j=$((j + 1))
                done
                ;;
            -x | -X | --exec | --exec-batch)
                j=$((j + 1))
                while [ "$j" -lt "$nw" ] && [ "${TW[j]}" != ';' ]; do j=$((j + 1)); done
                j=$((j + 1))
                ;;
            -[!-]*)
                if [ "$pre" != - ] && [[ $pre != *[dEetScjo]* ]]; then
                    j=$((j + 1))
                    while [ "$j" -lt "$nw" ] && [ "${TW[j]}" != ';' ]; do j=$((j + 1)); done
                    j=$((j + 1))
                else
                    TW[m]=$w
                    m=$((m + 1))
                    j=$((j + 1))
                fi
                ;;
            *)
                TW[m]=${TW[j]}
                m=$((m + 1))
                j=$((j + 1))
                ;;
        esac
    done
    nw=$m
}

find_check() {
    local j=$1 w maxd=-1 v hit=0 npaths=0
    while [ "$j" -lt "$nw" ]; do
        case ${TW[j]} in
            -H | -L | -P | -O* | -x | -s | -E | -X | -d | -[HLPEXdsx][HLPEXdsx]*) j=$((j + 1)) ;;
            -D) j=$((j + 2)) ;;
            -f)
                npaths=$((npaths + 1))
                ! is_root_word "${TW[j + 1]:-}" || hit=1
                j=$((j + 2))
                ;;
            --)
                j=$((j + 1))
                break
                ;;
            *) break ;;
        esac
    done
    while [ "$j" -lt "$nw" ]; do
        w=${TW[j]}
        case $w in
            -* | '!' | '(' | ')' | ',') break ;;
        esac
        npaths=$((npaths + 1))
        ! is_root_word "$w" || hit=1
        j=$((j + 1))
    done
    [ "$npaths" -gt 0 ] || [ "$in_root" = 0 ] || hit=1
    while [ "$j" -lt "$nw" ]; do
        w=${TW[j]}
        j=$((j + 1))
        case $w in
            -maxdepth)
                v=${TW[j]:-}
                j=$((j + 1))
                if [[ $v =~ ^[0-9]+$ ]]; then
                    [ "$v" -le "$maxd" ] || maxd=$v
                else
                    maxd=999
                fi
                ;;
            -exec | -execdir | -ok | -okdir)
                v=''
                while [ "$j" -lt "$nw" ] && [ "${TW[j]}" != ';' ] && { [ "${TW[j]}" != '+' ] || [ "$v" != '{}' ]; }; do
                    v=${TW[j]}
                    j=$((j + 1))
                done
                j=$((j + 1))
                ;;
            -fprintf) j=$((j + 2)) ;;
            -name | -iname | -path | -ipath | -wholename | -iwholename | -regex | -iregex | -lname | -ilname | -type | -xtype | -user | -group | -perm | -size | -newer | -newer?? | -anewer | -cnewer | -mtime | -ctime | -atime | -mmin | -cmin | -amin | -fstype | -samefile | -links | -inum | -uid | -gid | -printf | -fprint | -fprint0 | -fls | -mindepth | -regextype | -context)
                j=$((j + 1))
                ;;
        esac
    done
    if [ "$hit" = 1 ] && { [ "$maxd" -lt 0 ] || [ "$maxd" -gt 2 ]; }; then deny "find without -maxdepth 0|1|2"; fi
}

deny() {
    {
        echo "block-unbounded-tmp-walk: refused, $1 over the himmel_tmp root."
        echo "A walk of the whole temp root crosses every ticket's scratch tree; an unbounded Python os.walk there reached 14 GB RSS and tripped the host low-memory alert (decision 2105)."
        echo "Probe first, then bound it:"
        echo "  ls ~/himmel_tmp | wc -l                                (count the entries, no walk)"
        echo "  ls -la ~/himmel_tmp ; stat ~/himmel_tmp/<TICKET>       (look at one level)"
        echo "  find ~/himmel_tmp -maxdepth 1                          (or -maxdepth 2)"
        echo "  grep -rn PATTERN ~/himmel_tmp/<TICKET>/                (aim at one subdirectory or file)"
    } >&2
    exit 2
}

DM=0
dir_index() {
    local n=$((10#${1:1}))
    if [ "${1:0:1}" = + ]; then DM=$n; else DM=$(($2 - 1 - n)); fi
    [ "$DM" -ge 0 ] && [ "$DM" -lt "$2" ]
}

SA=''
SB=''
stk_split() {
    local r=$stk m=$1
    SA=''
    while [ "$m" -gt 0 ]; do
        SA+=${r%% *}' '
        r=${r#* }
        m=$((m - 1))
    done
    SB=$r
}

dir_op() {
    local cw=$1 j=$2 k='' nflag=0 idx='' nx=0 len m rot w dash=0 olv=$lvl ostk=$stk hd tl sec
    for ((; j < nw; j++)); do
        w=${TW[j]}
        case $w in
            -n) nflag=1 ;;
            -) dash=1 ;;
            -*)
                if [ "$cw" != cd ] && [[ $w =~ ^[-+][0-9]+$ ]]; then idx=$w; fi
                ;;
            +[0-9]*)
                if [ "$cw" != cd ] && [[ $w =~ ^[-+][0-9]+$ ]]; then idx=$w; elif [ -z "$k" ]; then k=$w; fi
                ;;
            *) [ -n "$k" ] || k=$w ;;
        esac
    done
    if [ -n "$k" ]; then
        walk_level "$lvl" "$k"
        nx=$LV
    fi
    if [ "$cw" = cd ] && [ "$dash" = 1 ] && [ -z "$k" ]; then nx=$pin; fi
    len=${stk//[^ ]/}
    len=${#len}
    hd=${stk%% *}
    tl=${stk#* }
    case $cw in
        cd) stk=$nx' '$tl ;;
        pushd)
            if [ -n "$idx" ]; then
                dir_index "$idx" "$len" || return 0
                m=$DM
                if [ "$m" -gt 0 ]; then
                    stk_split "$m"
                    rot=$SB$SA
                    if [ "$nflag" = 1 ]; then stk=$hd' '${rot#* }; else stk=$rot; fi
                fi
            elif [ -n "$k" ]; then
                if [ "$nflag" = 1 ]; then stk=$hd' '$nx' '$tl; else stk=$nx' '$stk; fi
            elif [ "$nflag" = 0 ] && [ "$len" -ge 2 ]; then
                sec=${tl%% *}
                stk=$sec' '$hd' '${tl#* }
            fi
            ;;
        popd)
            [ "$len" -ge 2 ] || return 0
            m=0
            if [ -n "$idx" ]; then
                dir_index "$idx" "$len" || return 0
                m=$DM
            fi
            if [ "$m" = 0 ]; then
                if [ "$nflag" = 1 ]; then stk=$hd' '${tl#* }; else stk=$tl; fi
            else
                stk_split "$m"
                stk=$SA${SB#* }
            fi
            ;;
    esac
    set_lvl
    pin=$olv
    if [ "$cond" = 1 ] && [ "$olv" -ge 1 ] && [ "$lvl" != 1 ]; then
        stk=$ostk
        set_lvl
    fi
}

SW=()
NT=()
nsw=0
SWV=0
SWBAD=0
split_env_s() {
    local s=$1 n=${#1} i=0 c w='' has=0 q='' name rest
    SW=()
    nsw=0
    SWV=0
    SWBAD=0
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        if [ "$q" != "'" ] && [ "$c" = '$' ] && [ "${s:i+1:1}" = '{' ]; then
            rest=${s:i+2}
            name=${rest%%\}*}
            if [[ $rest == *\}* ]] && [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
                SWV=1
                w+="\${$name}"
                has=1
                i=$((i + ${#name} + 3))
                continue
            fi
        fi
        case $q in
            "'")
                if [ "$c" = "'" ]; then
                    q=''
                elif [ "$c" = "$BS" ] && { [ "${s:i+1:1}" = "$BS" ] || [ "${s:i+1:1}" = "'" ]; }; then
                    i=$((i + 1))
                    w+=${s:i:1}
                else
                    w+=$c
                fi
                ;;
            '"')
                if [ "$c" = "$BS" ]; then
                    i=$((i + 1))
                    c=${s:i:1}
                    case $c in
                        c)
                            SW=()
                            nsw=0
                            SWBAD=1
                            return
                            ;;
                        n) w+=$'\n' ;;
                        r) w+=$'\r' ;;
                        t) w+=$'\t' ;;
                        f) w+=$'\f' ;;
                        v) w+=$'\v' ;;
                        _) w+=' ' ;;
                        *) w+=$c ;;
                    esac
                elif [ "$c" = '"' ]; then
                    q=''
                else
                    w+=$c
                fi
                ;;
            *)
                case $c in
                    "'")
                        q="'"
                        has=1
                        ;;
                    '"')
                        q='"'
                        has=1
                        ;;
                    "$BS")
                        i=$((i + 1))
                        c=${s:i:1}
                        case $c in
                            c) i=$n ;;
                            n) w+=$'\n' has=1 ;;
                            r) w+=$'\r' has=1 ;;
                            t) w+=$'\t' has=1 ;;
                            f) w+=$'\f' has=1 ;;
                            v) w+=$'\v' has=1 ;;
                            _)
                                if [ -n "$w" ] || [ "$has" = 1 ]; then
                                    SW[nsw]=$w
                                    nsw=$((nsw + 1))
                                fi
                                w=''
                                has=0
                                ;;
                            *)
                                w+=$c
                                has=1
                                ;;
                        esac
                        ;;
                    [[:space:]])
                        if [ -n "$w" ] || [ "$has" = 1 ]; then
                            SW[nsw]=$w
                            nsw=$((nsw + 1))
                        fi
                        w=''
                        has=0
                        ;;
                    '#')
                        if [ -z "$w" ] && [ "$has" = 0 ]; then i=$n; else w+=$c; fi
                        ;;
                    *) w+=$c ;;
                esac
                ;;
        esac
        i=$((i + 1))
    done
    if [ -n "$w" ] || [ "$has" = 1 ]; then
        SW[nsw]=$w
        nsw=$((nsw + 1))
    fi
}

GI=0
group_iso() {
    local r=$1 g d=$3 pm w1
    GI=0
    if [ "$2" = 1 ]; then
        GI=1
        return 0
    fi
    while [ -n "$r" ]; do
        g=${r%%"$SEP"*}
        if [ "$g" != "$r" ]; then r=${r#*"$SEP"}; else r=''; fi
        g=${g#"$ORM"}
        pm=0
        [[ $g != "$PM"* ]] || pm=1
        g=${g#"$PM"}
        g=${g#"$PIN"}
        while :; do
            g=${g#"${g%%[![:space:]]*}"}
            w1=${g%%[[:space:]]*}
            case $w1 in
                if | elif | then | else | do | while | until | '!' | time)
                    g=${g#"$w1"}
                    continue
                    ;;
            esac
            case $g in
                '{' | '{'[[:space:]]*)
                    d=$((d + 1))
                    g=${g#\{}
                    ;;
                '}' | '}'[[:space:]\<\>\&0-9]*)
                    d=$((d - 1))
                    if [ "$d" -lt "$4" ]; then
                        GI=$pm
                        return 0
                    fi
                    g=${g#\}}
                    ;;
                *) break ;;
            esac
        done
    done
}

check_text() {
    local text=$1 depth=$2 stk="$3 $4" pin=${5:-0} cond=0 iso fed ssv spin slvl sin wl wlv lim sflag g sec cl ch gf hs sv scnt nwn gopen gclose gst='' gsave='' sn segs subs seg sub segsubs i cw body j w k wrap='' lvl in_root
    set_lvl
    if [ "$depth" -ge "$MAXD" ]; then
        if [ "$in_root" = 1 ] || [[ $text =~ $ROOT_RE ]]; then
            if [[ $text =~ $WALKER_RE ]] || [[ $text =~ $TOOL_RE ]] || { [[ $text =~ $LS_RE ]] && [[ $text =~ $RECUR_RE ]]; }; then deny "a walk nested past $MAXD levels"; fi
        fi
        return
    fi
    split_segments "$text"
    segs=$SEGS
    subs=$SUBS
    while :; do
        seg=${segs%%"$SEP"*}
        if [ "$seg" != "$segs" ]; then segs=${segs#*"$SEP"}; else segs=''; fi
        segsubs=${subs%%"$RS"*}
        if [ "$segsubs" != "$subs" ]; then subs=${subs#*"$RS"}; else subs=''; fi
        cond=0
        if [[ $seg == "$ORM"* ]]; then
            cond=1
            seg=${seg#"$ORM"}
        fi
        iso=0
        fed=0
        if [[ $seg == "$PM"* ]]; then
            iso=1
            seg=${seg#"$PM"}
        fi
        if [[ $seg == "$PIN"* ]]; then
            fed=1
            seg=${seg#"$PIN"}
        fi
        ssv=$stk
        spin=$pin
        while [ -n "$segsubs" ]; do
            sub=${segsubs%%"$SEP"*}
            segsubs=${segsubs#*"$SEP"}
            if [ "$depth" -lt "$MAXD" ] && [ -n "$sub" ]; then check_text "$sub" $((depth + 1)) "${stk%% *}" "${stk#* }" "$pin"; fi
        done
        tokenize "$seg"
        i=0
        cw=''
        wrap=''
        wl=''
        hs=0
        scnt=0
        wlv=$lvl
        gopen=0
        gclose=0
        stdin_ok=0
        while [ "$i" -lt "$nw" ]; do
            case ${TW[i]} in
                if | elif | while | until | then | else | do)
                    cond=1
                    i=$((i + 1))
                    ;;
                '{')
                    gopen=$((gopen + 1))
                    i=$((i + 1))
                    ;;
                [A-Za-z_]*=* | '!' | [0-9]*) i=$((i + 1)) ;;
                sudo | env | nice | nohup | exec | command | builtin | time | timeout | stdbuf | ionice | setsid | xargs | watch)
                    wrap=${TW[i]}
                    i=$((i + 1))
                    ;;
                -*)
                    case $wrap:${TW[i]} in
                        env:-[!-]*)
                            cl=${TW[i]#-}
                            i=$((i + 1))
                            while [ -n "$cl" ]; do
                                ch=${cl:0:1}
                                cl=${cl:1}
                                case $ch in
                                    C)
                                        if [ -n "$cl" ]; then
                                            walk_level "$wlv" "$cl"
                                        else
                                            walk_level "$wlv" "${TW[i]:-}"
                                            i=$((i + 1))
                                        fi
                                        wlv=$LV
                                        wl=1
                                        cl=''
                                        ;;
                                    S)
                                        if [ -n "$cl" ]; then
                                            sv=$cl
                                        else
                                            sv=${TW[i]:-}
                                            i=$((i + 1))
                                        fi
                                        hs=1
                                        cl=''
                                        ;;
                                    u | a)
                                        [ -n "$cl" ] || i=$((i + 1))
                                        cl=''
                                        ;;
                                esac
                            done
                            ;;
                        env:--s*=*)
                            sv=${TW[i]#*=}
                            hs=1
                            i=$((i + 1))
                            ;;
                        env:--s*)
                            sv=${TW[i + 1]:-}
                            hs=1
                            i=$((i + 2))
                            ;;
                        env:--c*=* | sudo:--chd*=*)
                            walk_level "$wlv" "${TW[i]#*=}"
                            wlv=$LV
                            wl=1
                            i=$((i + 1))
                            ;;
                        env:--c* | sudo:-D | sudo:--chd*)
                            walk_level "$wlv" "${TW[i + 1]:-}"
                            wlv=$LV
                            wl=1
                            i=$((i + 2))
                            ;;
                        sudo:-D?*)
                            walk_level "$wlv" "${TW[i]#-D}"
                            wlv=$LV
                            wl=1
                            i=$((i + 1))
                            ;;
                        sudo:-[!-]*D*)
                            sdp=${TW[i]#-}
                            i=$((i + 1))
                            if [[ ${sdp%%D*} != *[ughprtURC]* ]]; then
                                sdv=${sdp#*D}
                                if [ -z "$sdv" ]; then
                                    sdv=${TW[i]:-}
                                    i=$((i + 1))
                                fi
                                walk_level "$wlv" "$sdv"
                                wlv=$LV
                                wl=1
                            fi
                            ;;
                        env:--u*=* | env:--a*=* | env:--e*=* | time:--f*=* | time:--o*=* | timeout:--k*=* | timeout:--s*=* | stdbuf:--[ioe]*=* | nice:--a*=* | ionice:--[cpu]*=* | sudo:--cl*=* | sudo:--co*=* | sudo:--chr*=* | sudo:--g*=* | sudo:--ho*=* | sudo:--o*=* | sudo:--pro*=* | sudo:--ro*=* | sudo:--t*=* | sudo:--u*=* | xargs:--a*=* | xargs:--d*=* | xargs:--max-[acp]*=* | xargs:--p*=* | watch:--i*=* | watch:--eq*=* | watch:--s*=*) i=$((i + 1)) ;;
                        time:-[fo]?* | time:-[!-]*[fo]?*) i=$((i + 1)) ;;
                        timeout:-s | timeout:-k | stdbuf:-i | stdbuf:-o | stdbuf:-e | nice:-n | ionice:-c | ionice:-n | ionice:-p | ionice:-P | ionice:-u | sudo:-u | sudo:-g | sudo:-h | sudo:-p | sudo:-r | sudo:-t | sudo:-U | sudo:-R | sudo:-C | xargs:-I | xargs:-d | xargs:-E | xargs:-a | xargs:-s | xargs:-n | xargs:-L | xargs:-P | watch:-n | time:-f | time:-o | time:-[!-]*[fo] | sudo:-[!-]*[ughprtURC] | xargs:-[!-]*[IdEasnLP] | timeout:-[!-]*[sk] | stdbuf:-[!-]*[ioe] | nice:-[!-]*n | ionice:-[!-]*[cnpPu] | timeout:--k* | timeout:--s* | stdbuf:--[ioe]* | nice:--a* | ionice:--[cpu]* | sudo:--cl* | sudo:--co* | sudo:--chr* | sudo:--g* | sudo:--ho* | sudo:--o* | sudo:--pro* | sudo:--ro* | sudo:--t* | sudo:--u* | xargs:--a* | xargs:--d* | xargs:--max-[acp]* | xargs:--p* | watch:--i* | watch:--eq* | watch:--s* | env:--u* | env:--a* | env:--e* | time:--f* | time:--o*) i=$((i + 2)) ;;
                        *) i=$((i + 1)) ;;
                    esac
                    if [ "$hs" = 1 ]; then
                        hs=0
                        scnt=$((scnt + 1))
                        if [ "$scnt" -ge "$MAXD" ]; then
                            if [ "$in_root" = 1 ] || [[ $seg =~ $ROOT_RE ]]; then deny "an env -S nested past $MAXD levels"; fi
                            i=$nw
                        else
                            split_env_s "$sv"
                            if [ "$SWV" = 1 ]; then deny "an env -S that expands a variable the guard cannot read"; fi
                            if [ "$SWBAD" = 1 ]; then
                                i=$nw
                                break
                            fi
                            nwn=0
                            for ((k = 0; k < nsw; k++)); do
                                NT[nwn]=${SW[k]}
                                nwn=$((nwn + 1))
                            done
                            for ((k = i; k < nw; k++)); do
                                NT[nwn]=${TW[k]}
                                nwn=$((nwn + 1))
                            done
                            TW=()
                            for ((k = 0; k < nwn; k++)); do TW[k]=${NT[k]}; done
                            nw=$nwn
                            [ "$NLI" -lt 0 ] || NLI=$nw
                            i=0
                        fi
                    fi
                    ;;
                */sudo | */env | */nice | */nohup | */time | */timeout | */stdbuf | */ionice | */setsid | */xargs | */watch)
                    wrap=${TW[i]##*/}
                    i=$((i + 1))
                    ;;
                *[[:space:]]*)
                    if [ "$wrap" = watch ] && [ "$depth" -lt "$MAXD" ]; then
                        check_text "${TW[i]}" $((depth + 1)) "$lvl" "" "$pin"
                        i=$nw
                    fi
                    cw=${TW[i]:-}
                    cw=${cw##*/}
                    break
                    ;;
                *)
                    cw=${TW[i]##*/}
                    break
                    ;;
            esac
        done
        j=1
        while [ "$j" -le "$gopen" ]; do
            gf=0
            [ "$j" != 1 ] || gf=$fed
            group_iso "$segs" "$gf" "$gopen" "$j"
            if [ "$GI" = 1 ]; then
                gsave+=$stk$G7$pin$G6
                gst+=I
            else
                gst+=N
            fi
            j=$((j + 1))
        done
        if [ -n "$cw" ]; then
            i=$((i + 1))
            slvl=$lvl
            sin=$in_root
            if [ -n "$wl" ]; then
                lvl=$wlv
                in_root=0
                [ "$lvl" != 1 ] || in_root=1
            fi
            case $cw in
                cd | pushd | popd) dir_op "$cw" "$i" ;;
                '}' | '}'[0-9]) gclose=1 ;;
                dirs)
                    for ((j = i; j < nw; j++)); do
                        if [[ ${TW[j]} == -*c* && ${TW[j]} != --* ]]; then stk=${stk%% *}' '; fi
                    done
                    ;;
                find | gfind) find_check "$i" ;;
                grep | egrep | fgrep | zgrep | rgrep)
                    parse_args efmABCdD 'regexp file max-count after-context before-context context directories devices include exclude exclude-dir exclude-from label binary-files group-separator' "$i"
                    k=1
                    ! has_opt -e -f --regexp --file || k=0
                    if { [ "$cw" = rgrep ] || has_opt -r -R --recursive --dereference-recursive || opt_value_is recurse -d --directories; } && paths_hit "$k"; then deny "a recursive $cw"; fi
                    ;;
                rg)
                    parse_args ABCEefgjMmrTtd 'after-context before-context context encoding regexp file glob iglob type type-not type-add max-count max-depth max-filesize threads max-columns replace sort sortr pre pre-glob ignore-file path-separator colors color context-separator field-context-separator field-match-separator engine dfa-size-limit regex-size-limit' "$i"
                    k=1
                    ! has_opt -e -f --regexp --file --files || k=0
                    stdin_ok=$fed
                    ! has_opt --files || stdin_ok=0
                    if paths_hit "$k" && ! opt_depth_ok -d --max-depth; then deny "rg without --max-depth 1|2"; fi
                    ;;
                ag)
                    parse_args ABCGgmp 'depth ignore ignore-dir file-search-regex after before context max-count path-to-ignore pager workers width' "$i"
                    k=1
                    ! has_opt -g --file-search-regex || k=0
                    stdin_ok=$fed
                    ! has_opt -g --file-search-regex -l -L || stdin_ok=0
                    if paths_hit "$k" && ! opt_depth_ok --depth; then deny "ag without --depth 1|2"; fi
                    ;;
                ack)
                    parse_args ABCmg 'after-context before-context context max-count type ignore-dir noignore-dir ignore-file output pager match' "$i"
                    k=1
                    ! has_opt -f -g --match || k=0
                    stdin_ok=$fed
                    ! has_opt -f -g --nofilter --no-filter || stdin_ok=0
                    if paths_hit "$k"; then deny "ack (it has no depth bound)"; fi
                    ;;
                fd | fdfind)
                    strip_fd_exec "$i"
                    parse_args dEetSxXcjo 'max-depth maxdepth min-depth exact-depth extension exclude type size exec exec-batch color threads changed-within changed-before newer older owner base-directory search-path ignore-file' "$i"
                    fdl=$lvl
                    fdi=$in_root
                    fdh=0
                    for ((k = 0; k < non; k++)); do
                        [ "${ON[k]}" = --base-directory ] || continue
                        ! is_root_word "${OV[k]}" || fdh=1
                        walk_level "$fdl" "${OV[k]}"
                        lvl=$LV
                        in_root=0
                        [ "$lvl" != 1 ] || in_root=1
                    done
                    ! paths_hit 1 || fdh=1
                    lvl=$fdl
                    in_root=$fdi
                    if [ "$fdh" = 1 ] && ! opt_depth_ok -d --max-depth --maxdepth --exact-depth; then deny "$cw without -d 1|2"; fi
                    ;;
                tree)
                    parse_args LPIoHT 'charset filelimit sort timefmt' "$i"
                    if paths_hit 0 && ! opt_depth_ok -L; then deny "tree without -L 1|2"; fi
                    ;;
                ls)
                    parse_args IwT 'ignore width tabsize time sort format indicator-style quoting-style block-size time-style hide' "$i"
                    if has_opt -R --recursive && paths_hit 0; then deny "ls -R"; fi
                    ;;
                python | python[0-9]* | node | nodejs | deno | bun | perl | ruby | php)
                    body=${seg//next(os.walk(/}
                    while [[ $body =~ $REL_WALK_RE ]] && [[ ${BASH_REMATCH[1]} != *..* && ${BASH_REMATCH[1]} != *himmel_tmp* ]]; do body=${body/"${BASH_REMATCH[0]}"/}; done
                    sn=${seg//[\"\'\\$]/}
                    if { [ "$in_root" = 1 ] || [[ $seg =~ $ROOT_RE ]] || [[ $sn =~ $ROOT_RE ]]; } && [[ $body =~ $WALKER_RE ]]; then deny "a $cw directory walker (os.walk / rglob / glob '**')"; fi
                    ;;
                bash | sh | zsh | dash | ksh)
                    if [ "$depth" -lt "$MAXD" ]; then
                        j=$i
                        k=0
                        lim=$nw
                        sflag=0
                        [ "$NLI" -lt 0 ] || lim=$NLI
                        while [ "$j" -lt "$lim" ]; do
                            w=${TW[j]}
                            case $w in
                                --rcfile | --init-file) j=$((j + 1)) ;;
                                -- | -)
                                    j=$((j + 1))
                                    break
                                    ;;
                                --*) ;;
                                [-+][a-zA-Z]*)
                                    body=${w//[!oO]/}
                                    j=$((j + ${#body}))
                                    if [[ $w == -*c* ]]; then k=1; fi
                                    if [[ $w == -*s* ]]; then sflag=1; fi
                                    ;;
                                *) break ;;
                            esac
                            j=$((j + 1))
                        done
                        if [ "$k" = 1 ] && [ "$j" -lt "$lim" ]; then
                            check_text "${TW[j]}" $((depth + 1)) "$lvl" "" "$pin"
                        elif [ "$k" = 0 ] && { [ "$j" -ge "$lim" ] || [ "$sflag" = 1 ]; } && [ "$NLI" -ge 0 ]; then
                            check_text "${seg:NLP+1}" $((depth + 1)) "$lvl" "" "$pin"
                        fi
                        if [ "$k" = 0 ] && [ -n "$HSTR" ]; then
                            check_text "$HSTR" $((depth + 1)) "$lvl" "" "$pin"
                        fi
                    fi
                    ;;
                eval)
                    if [ "$depth" -lt "$MAXD" ]; then
                        body=''
                        for ((j = i; j < nw; j++)); do body+=${TW[j]}' '; done
                        check_text "$body" $((depth + 1)) "${stk%% *}" "${stk#* }" "$pin"
                    fi
                    ;;
            esac
            if [ -n "$wl" ]; then
                lvl=$slvl
                in_root=$sin
            fi
        fi
        if [ "$iso" = 1 ] || { [ "$fed" = 1 ] && [ "$gopen" = 0 ]; }; then
            stk=$ssv
            pin=$spin
            set_lvl
        fi
        if [ "$gclose" = 1 ] && [ -n "$gst" ]; then
            if [ "${gst: -1}" = I ]; then
                g=${gsave%"$G6"}
                sec=${g##*"$G6"}
                gsave=${g%"$sec"}
                stk=${sec%%"$G7"*}
                pin=${sec#*"$G7"}
                set_lvl
            fi
            gst=${gst%?}
        fi
        [ -n "$segs" ] || break
    done
}

opt_value_is() {
    local want=$1 k name
    shift
    for ((k = 0; k < non; k++)); do
        for name in "$@"; do
            if [ "${ON[k]}" = "$name" ] && [ "${OV[k]}" = "$want" ]; then return 0; fi
        done
    done
    return 1
}

case "${BASH_SOURCE[0]}" in
    */*) gee_lib=${BASH_SOURCE[0]%/*}/../lib/guard-empty-expansion.sh ;;
    *) gee_lib=../lib/guard-empty-expansion.sh ;;
esac
# shellcheck source=../lib/guard-empty-expansion.sh
if { [ -r "$gee_lib" ] && . "$gee_lib"; } 2>/dev/null; then
    guard_expansion_recheck "${BASH_SOURCE[0]}" "$input" "$cmd" || exit 2
fi

lvl0=0
if [ -n "$cwd" ]; then
    walk_level 0 "$cwd"
    lvl0=$LV
fi
if [ "${#cmd}" -gt 32768 ]; then
    scan=$norm$NL$normb$NL$normc
    if [ "$lvl0" -ge 1 ] || [[ $norm =~ $ROOT_RE ]]; then
        if [[ $scan =~ $WALKER_RE ]] || [[ $scan =~ $TOOL_RE ]] || { [[ $scan =~ $LS_RE ]] && [[ $scan =~ $RECUR_RE ]]; }; then deny "an oversized command (over 32768 bytes) that names the root beside a walk tool"; fi
    fi
    exit 0
fi
[ "$forcep" = 1 ] || [[ $norm =~ $PARSE_RE ]] || [[ $normb =~ $PARSE_RE ]] || [[ $normc =~ $PARSE_RE ]] || [[ $norm =~ $WALKER_RE ]] || exit 0
check_text "$cmd" 0 "$lvl0" ""
exit 0
