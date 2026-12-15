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
fields=$(jq -r '(.tool_name // "") + "\n" + (.tool_input.command // "")' <<<"$input" 2>/dev/null) || exit 0  # swallow-ok: a workflow guard allows a call it cannot parse
tool=${fields%%$'\n'*}
cmd=${fields#*$'\n'}

[ "$tool" = "Bash" ] || exit 0
case $cmd in *himmel_tmp*) ;; *) exit 0 ;; esac
[ "${#cmd}" -le 32768 ] || exit 0

SEP=$'\001'
NL=$'\n'
BS=$'\\'
ROOT_RE="(^|[^[:alnum:]_=!-])himmel_tmp(/(\\*[^[:space:]\"')]*)?)?([\"')[:space:]]|\$)"
MAXD_RE="-maxdepth[[:space:]=]+[\"']?[012]([^0-9]|\$)"
DEPTH_RE="(--max-depth|--maxdepth|--depth|-d|-L)[[:space:]=]+[\"']?[012]([^0-9]|\$)"
RECURSIVE_RE='(^|[[:space:]])(-[a-zA-Z]*[rR][a-zA-Z0-9]*|--recursive|--dereference-recursive)([[:space:]]|$)'
WALKER_RE='os\.walk|rglob\(|walk\(|glob\([^)]*\*\*|recursive[[:space:]]*[:=][[:space:]]*[Tt]rue|File::Find|Find\.find|walkdir|readdirSync[^)]*recursive'

SEGS=''
split_segments() {
    local s=$1 n=${#1} i=0 c q='' cur='' pend='' tag line rest j w pe=-1
    SEGS=''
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
                    fi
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
                        case $rest in
                            "'"*) w=${rest#\'} tag=${w%%\'*} ;;
                            '"'*) w=${rest#\"} tag=${w%%\"*} ;;
                            *) tag=${rest%%[[:space:];&|<>()]*} ;;
                        esac
                        [ -z "$tag" ] || pend+=$tag$SEP
                    fi
                    ;;
                ';' | '&' | '|' | '(' | ')' | '`')
                    SEGS+=$cur$SEP
                    cur=''
                    ;;
                "$NL")
                    cur+=$c
                    i=$((i + 1))
                    while [ -n "$pend" ]; do
                        tag=${pend%%"$SEP"*}
                        pend=${pend#*"$SEP"}
                        while [ "$i" -lt "$n" ]; do
                            rest=${s:i}
                            line=${rest%%"$NL"*}
                            i=$((i + ${#line} + 1))
                            cur+=$line$NL
                            line=${line#"${line%%[!$'\t']*}"}
                            [ "$line" != "$tag" ] || break
                        done
                    done
                    SEGS+=$cur$SEP
                    cur=''
                    continue
                    ;;
                *) cur+=$c ;;
            esac
        fi
        i=$((i + 1))
    done
    SEGS+=$cur
}

deny() {
    {
        echo "block-unbounded-tmp-walk: refused, $1 over the himmel_tmp root."
        echo "A walk of the whole temp root crosses every ticket's scratch tree; an unbounded Python os.walk there reached 14 GB RSS and tripped the host low-memory alert (decision 2105)."
        echo "Probe first, then bound it:"
        echo "  ls ~/himmel_tmp | wc -l ; du -sh ~/himmel_tmp/*        (count and size, no walk)"
        echo "  find ~/himmel_tmp -maxdepth 1                          (or -maxdepth 2)"
        echo "  grep -rn PATTERN ~/himmel_tmp/<TICKET>/                (aim at one subdirectory or file)"
    } >&2
    exit 2
}

check_text() {
    local text=$1 depth=$2 segs seg rest w cw body
    split_segments "$text"
    segs=$SEGS
    while :; do
        seg=${segs%%"$SEP"*}
        if [ "$seg" != "$segs" ]; then segs=${segs#*"$SEP"}; else segs=''; fi
        rest=$seg cw=''
        while :; do
            rest=${rest#"${rest%%[![:space:]]*}"}
            [ -n "$rest" ] || break
            w=${rest%%[[:space:]]*}
            rest=${rest#"$w"}
            w=${w//\$\'/\'}
            w=${w//\'/}
            w=${w//\"/}
            w=${w//"$BS"/}
            case $w in
                [A-Za-z_]*=* | sudo | env | nice | nohup | exec | command | builtin | time | timeout | stdbuf | ionice | setsid | xargs | watch | -* | [0-9]* | '!' | '{' | do | then | else | elif | if | while | until) ;;
                *)
                    cw=${w##*/}
                    break
                    ;;
            esac
        done
        if [ -n "$cw" ]; then
            case $cw in
                find | gfind)
                    if [[ $rest =~ $ROOT_RE ]] && ! [[ $rest =~ $MAXD_RE ]]; then deny "find without -maxdepth 1|2"; fi
                    ;;
                grep | egrep | fgrep | zgrep | rgrep)
                    if [[ $rest =~ $ROOT_RE ]] && { [ "$cw" = rgrep ] || [[ $rest =~ $RECURSIVE_RE ]]; }; then deny "a recursive $cw"; fi
                    ;;
                rg | ag | ack | fd | fdfind | tree)
                    if [[ $rest =~ $ROOT_RE ]] && ! [[ $rest =~ $DEPTH_RE ]]; then deny "$cw without a depth bound (-d 1|2)"; fi
                    ;;
                ls)
                    if [[ $rest =~ $ROOT_RE ]] && [[ $rest =~ $RECURSIVE_RE ]]; then deny "ls -R"; fi
                    ;;
                python | python[0-9]* | node | nodejs | deno | bun | perl | ruby | php)
                    body=${rest//next(os.walk(/}
                    if [[ $rest =~ $ROOT_RE ]] && [[ $body =~ $WALKER_RE ]]; then deny "a $cw directory walker (os.walk / rglob / glob '**')"; fi
                    ;;
                bash | sh | zsh | dash | ksh | eval)
                    if [ "$depth" -lt 2 ]; then
                        body=$rest
                        while :; do
                            body=${body#"${body%%[![:space:]]*}"}
                            case $body in
                                -*) body=${body#*[[:space:]]} ;;
                                *) break ;;
                            esac
                        done
                        body=${body//\"/}
                        body=${body//\'/}
                        check_text "$body" $((depth + 1))
                    fi
                    ;;
            esac
        fi
        [ -n "$segs" ] || break
    done
}

case "${BASH_SOURCE[0]}" in
    */*) gee_lib=${BASH_SOURCE[0]%/*}/../lib/guard-empty-expansion.sh ;;
    *) gee_lib=../lib/guard-empty-expansion.sh ;;
esac
# shellcheck source=../lib/guard-empty-expansion.sh
if { [ -r "$gee_lib" ] && . "$gee_lib"; } 2>/dev/null; then
    guard_expansion_recheck "${BASH_SOURCE[0]}" "$input" "$cmd" 'himmel_tmp' || exit 2
fi

check_text "$cmd" 0
exit 0
