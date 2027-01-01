#!/usr/bin/env bash
# nwo.sh — repo "name-with-owner" canonicalization + comparison.
_cmg_canon_nwo() {
    local v="${1:-}" host="github.com"
    _CMG_CANON=""
    case "$v" in
        ''|*[!A-Za-z0-9._/-]*) return 1 ;;
        */*/*/*) return 1 ;;
        */*/*) host=${v%%/*}; v=${v#*/} ;;
    esac
    case "$v" in
        /*|*/) return 1 ;;
        */*) ;;
        *) return 1 ;;
    esac
    _CMG_CANON="$host/$v"
    return 0
}

_cmg_nwo_eq() {
    local rc=0 had=0
    shopt -q nocasematch && had=1
    shopt -s nocasematch
    [[ "$1" == "$2" ]] || rc=1
    [ "$had" -eq 1 ] || shopt -u nocasematch
    return "$rc"
}

_cmg_gh_env_matches_origin() {
    local origin="$1" target="${GH_REPO:-}" host="${GH_HOST:-}"
    if [ -z "$target" ]; then
        [ -z "$host" ] || _cmg_nwo_eq "$host" "${origin%%/*}"
        return
    fi
    case "$target" in
        */*/*) ;;
        *) target="${host:-github.com}/$target" ;;
    esac
    _cmg_canon_nwo "$target" && _cmg_nwo_eq "$_CMG_CANON" "$origin"
}

#   https://github.com/OWNER/NAME(.git)   git@github.com:OWNER/NAME(.git)
_cmg_local_nwo() {
    local url
    url=$(git config --get remote.origin.url 2>/dev/null) || return 1
    _cmg_url_nwo "$url"
}

_cmg_url_nwo() {
    local url="${1:-}" rest host_nwo host path
    [ -n "$url" ] || return 1
    rest=${url%.git}
    case "$url" in
        *://*) host_nwo=${rest#*://}; host_nwo=${host_nwo#*@} ;;
        *:*)   rest=${rest#*@};       host_nwo=${rest/://} ;;
        *) return 1 ;;
    esac
    host=${host_nwo%%/*}
    path=${host_nwo#*/}
    host=${host%%:*}
    host_nwo="$host/$path"
    case "$host_nwo" in
        */*/*/*|/*|*/) return 1 ;;
        */*/*) printf '%s\n' "$host_nwo" ;;
        *) return 1 ;;
    esac
}

_CMG_GH_ISSUE_CREATE_VFLAGS='-R --repo -t --title -b --body -F --body-file -a --assignee -l --label -m --milestone -p --project -T --template --recover --attach --blocked-by --blocking --parent --type'
_CMG_GH_API_VFLAGS='-X --method -H --header -f --raw-field -F --field --input -q --jq -t --template --cache -p --preview --hostname'

_cmg_gh_opt() {
    local mode=flag key='' table short='' long='' vflags
    if [ "${1:-}" = --field ]; then
        mode=field; key=${2:-}; table=${3:-}; shift 3
    else
        table=${1:-}; short=${2:-}; long=${3:-}; shift 3
        if [ "$short" = - ] && [ "$long" = - ]; then mode=endpoint; fi
    fi
    vflags=" ${!table:-} "
    local -a W=("$@")
    local n=${#W[@]} i=0 endopt=0 w flag val has voff j c rest state=1 foff='' fval='' moff='' mval=''
    while [ "$i" -lt "$n" ]; do
        w=${W[i]}
        if [ "$endopt" = 1 ]; then
            if [ "$mode" = endpoint ]; then printf '%s\t%s\n' "$i" "$w"; return 0; fi
            i=$((i + 1)); continue
        fi
        flag='' val='' has=0 voff=$i
        case "$w" in
            --) endopt=1; i=$((i + 1)); continue ;;
            --*=*) flag=${w%%=*}; val=${w#*=}; has=1 ;;
            --*) flag=$w ;;
            -?*)
                j=1
                while [ "$j" -lt "${#w}" ]; do
                    c=-${w:j:1}
                    case "$vflags" in
                        *" $c "*)
                            flag=$c; rest=${w:j+1}
                            if [ -n "$rest" ]; then
                                case "$rest" in =*) rest=${rest#=} ;; esac
                                val=$rest; has=1
                            fi
                            break ;;
                    esac
                    j=$((j + 1))
                done ;;
            *)
                if [ "$mode" = endpoint ]; then printf '%s\t%s\n' "$i" "$w"; return 0; fi
                i=$((i + 1)); continue ;;
        esac
        case "$vflags" in
            *" $flag "*)
                if [ "$has" = 0 ]; then
                    if [ $((i + 1)) -lt "$n" ]; then
                        val=${W[i+1]}; voff=$((i + 1)); has=1; i=$((i + 1))
                    fi
                fi ;;
            *) has=0 ;;
        esac
        i=$((i + 1))
        [ -n "$flag" ] || continue
        case "$mode" in
            flag)
                if [ "$flag" = "$short" ] || [ "$flag" = "$long" ]; then
                    if [ "$has" = 1 ] && [ -n "$val" ]; then state=0; foff=$voff; fval=$val; else state=2; fi
                fi ;;
            field)
                case "$flag" in
                    -f|--raw-field|-F|--field)
                        if [ "$has" = 0 ] || [ -z "$val" ]; then
                            state=2
                        elif [ "$key" = '*' ]; then
                            state=0; foff=$voff; fval=${val#*=}
                        else
                            case "$val" in
                                "$key="*)
                                    state=0; foff=$voff; fval=${val#*=}
                                    case "$flag" in -F|--field) moff=$voff; mval=$fval ;; esac ;;
                            esac
                        fi ;;
                esac ;;
        esac
    done
    if [ "$state" = 0 ]; then
        if [ -n "$moff" ]; then foff=$moff fval=$mval; fi
        printf '%s\t%s\n' "$foff" "$fval"
        return 0
    fi
    return "$state"
}
