#!/usr/bin/env bash
# nwo.sh — repo "name-with-owner" canonicalization + comparison.
#
# MOVED VERBATIM out of scripts/lib/review-merge-gate.sh, which grew these helpers
# for the merge gate. They are now shared: the CodeRabbit TRIGGER
# path (scripts/lib/coderabbit-trigger-ledger.sh) has to answer the same question the
# merge gate does — "is this PR's repo OUR repo?" — and re-deriving origin-URL
# parsing there would be a second implementation of the ssh/https/userinfo/port
# cases these already handle.
#
# Sourced (not run); its own file rather than sourced-from-cr-merge-gate.sh
# because review-merge-gate.sh pulls in five further libs, each behind a
# `$(cd … && pwd)` fork — ~1s each on Git Bash (see the perf note in
# _cmg_canon_nwo below) — and the trigger path runs inside a PostToolUse hook.
#
# The `_cmg_` prefix is DELIBERATELY retained: renaming would churn 16 call
# sites and comments in a load-bearing merge gate for zero behaviour change.
# bash 3.2-safe; uses only `return`, never `exit`.

# _cmg_canon_nwo <value> — canonical lowercase "owner/name", rc 1 if <value> is
# not one — as canonical "HOST/OWNER/NAME", host included. Two spellings would
# otherwise smuggle a merge past the gate (coderabbit-9), because anything that
# fails to compare equal to the local repo is treated as a foreign target and
# NOT gated:
#   - CASE: GitHub owner/name is case-insensitive, so `--repo O/R` is the SAME
#     repo as origin `o/r`. A bare string compare called it foreign.
#   - HOST: `gh` accepts `[HOST/]OWNER/REPO`, so `--repo github.com/o/r` is also
#     the same repo; the 3-segment form was being binned as malformed.
# The host is CARRIED, not dropped (coderabbit-11): `github.com/o/r` and
# `ghe.corp/o/r` are DIFFERENT repos that share an owner/name, and dropping the
# host made them compare equal — applying the local github availability answer to
# a GHE target. A bare `owner/repo` has no host, so it defaults to github.com
# (gh's own default host), which is what makes the common `--repo o/r` still
# match a `github.com/...` origin.
# Returns its answer in $_CMG_CANON rather than on stdout, and compares with a
# scoped `nocasematch` instead of lowercasing through `tr`. That is a
# PERFORMANCE contract, not a style choice: this gate runs in a PreToolUse hook
# on every `gh pr merge`, and on Git Bash a single fork costs ~1s. The first
# draft (`$(printf ... | tr ...)` twice per call) added ~3s to every merge and
# pushed the test suite past a 150s timeout. Parameter expansion forks nothing.
# (bash 3.2 has no ${v,,}, so nocasematch is the portable way to compare.)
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

# _cmg_local_nwo — this clone's own <host>/<owner>/<name>, from origin. Empty
# when there is no origin or it is unparseable. Handles both URL shapes:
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
