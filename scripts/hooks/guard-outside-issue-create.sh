#!/usr/bin/env bash
set -o pipefail

case "${BASH_SOURCE[0]}" in
    */*) GUARD_DIR=$(cd "${BASH_SOURCE[0]%/*}" 2>/dev/null && pwd) || GUARD_DIR=${BASH_SOURCE[0]%/*} ;; # swallow-ok: a missing dir falls back to the unresolved path, which the helper lookup then fails closed on
    *) GUARD_DIR=$(pwd) ;;
esac
HELPER="$GUARD_DIR/../lib/outside-issue-search.sh"

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-outside-issue-create.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
# shellcheck source=../lib/git-clean.sh
{ [ -r "${BASH_SOURCE[0]%/*}/../lib/git-clean.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/git-clean.sh"; } 2>/dev/null && git_env_scrub

payload=""
IFS= read -r -d '' payload 2>/dev/null || true # swallow-ok: read -d '' returns 1 at EOF
if ! command -v jq >/dev/null 2>&1; then
    echo "guard-outside-issue-create: jq missing, cannot read the call; allowing" >&2
    exit 0 # fail-open-ok: the payload cannot be read, so no create can be recognised
fi
if ! cmd=$(jq -er '.tool_input.command // empty' <<<"$payload" 2>/dev/null); then # swallow-ok: an unreadable payload is a documented fail-open, exited below
    echo "guard-outside-issue-create: unreadable payload; allowing" >&2
    exit 0 # fail-open-ok: a malformed payload is not a create the guard can know
fi
cwd=$(jq -r '.cwd // empty' <<<"$payload" 2>/dev/null) || cwd="" # swallow-ok: no cwd means a child call, which reads OIC_CWD

[ "${OUTSIDE_ISSUE_SEARCH_OK:-}" != 1 ] || exit 0

if [ -n "$cwd" ]; then
    OIC_CWD=$cwd
    case "$cmd" in
        *GH_REPO* | *GH_HOST*) OIC_GH_ENV_SEEN=1 ;;
        *) OIC_GH_ENV_SEEN=0 ;;
    esac
    export OIC_CWD OIC_GH_ENV_SEEN
fi

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh"; } 2>/dev/null; then
    echo "guard-outside-issue-create: cannot load $GUARD_DIR/lib/guard-unwrap.sh - failing closed" >&2
    exit 2
fi
guard_unwrap "${BASH_SOURCE[0]}" "$cmd" || exit 2

case "$cmd" in
    *issue*) ;;
    *) exit 0 ;;
esac

oic_deny() {
    printf '%s\n' "$1" >&2
    exit 2
}

oic_m1() {
    oic_deny "guard-outside-issue-create: no fresh duplicate search for $1 that chose a new issue and matches this title. Search first, with the title's keywords: bash $HELPER --repo $1 --ticket <YOUR-TICKET> --query \"<title keywords>\" [--action new|comment|link]. A match gets a comment or a link, not a new issue. Bypass (operator): OUTSIDE_ISSUE_SEARCH_OK=1 in the launching shell."
}

oic_m2() {
    oic_deny "guard-outside-issue-create: the fresh search for $1 chose $2: comment on or link the matching report instead of filing. If the hits are a different problem, record that: bash $HELPER --repo $1 --ticket <YOUR-TICKET> --query \"<title keywords>\" --action new."
}

oic_m3() {
    local repo=${OIC_REPO:-<owner>/<repo>}
    oic_deny "guard-outside-issue-create: cannot check this issue create ($1). Name the repo literally on github.com (gh issue create --repo $repo, or gh api repos/$repo/issues) and give a literal title with real keywords (--title, or a title= field), then search first: bash $HELPER --repo $repo --ticket <YOUR-TICKET> --query \"<title keywords>\". Bypass (operator): OUTSIDE_ISSUE_SEARCH_OK=1 in the launching shell."
}

oic_m4() {
    oic_deny "guard-outside-issue-create: this command mentions gh and issue but cannot be read, so it is treated as an issue create. Retry with the text in single quotes, or write the body to a file and pass it with --body-file or -F. Bypass (operator): OUTSIDE_ISSUE_SEARCH_OK=1 in the launching shell."
}

oic_m5() {
    oic_deny "guard-outside-issue-create: no fresh reproduction witness for $1. Reproduce the failure on the upstream default-branch HEAD (gh api repos/$1/commits/HEAD --jq .sha), then record it: bash $HELPER --witness --repo $1 --ticket $2 --sha <HEAD sha you tested> --command \"<command you ran>\" --failure \"<failure you observed>\". The record is your claim, not proof the command ran. Bypass (operator): OUTSIDE_ISSUE_SEARCH_OK=1 in the launching shell."
}

if [ "${GU_TOKENIZED:-0}" != 1 ]; then
    re_gh='(^|[^A-Za-z0-9_.-])gh([^A-Za-z0-9_-]|$)'
    if [[ $cmd =~ $re_gh ]]; then oic_m4; fi
    exit 0
fi

if ! { [ -r "${BASH_SOURCE[0]%/*}/../lib/nwo.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/nwo.sh"; } 2>/dev/null; then
    echo "guard-outside-issue-create: cannot load $GUARD_DIR/../lib/nwo.sh - failing closed" >&2
    exit 2
fi

WT=() WLIT=() WQ=()
OIC_DIDX=() OIC_DCORE=() OIC_DUNQ=() OIC_DSTART=()
OIC_OWN=""
OIC_OWN_DONE=0

oic_lit() {
    lit=1
    [ "${ST_X[$1]}" != 1 ] || lit=0
    [ "${ST_G[$1]}" != 1 ] || lit=0
    if [ "${GU_FLATTENED:-0}" = 1 ]; then
        # shellcheck disable=SC2016 # the literal marker guard_unwrap writes for a flattened ${...}
        case "${ST_W[$1]}" in *'${GU}'*) lit=0 ;; esac
    fi
}

oic_add() {
    local n=${#WT[@]}
    WT[n]=$2
    WLIT[n]=$3
    WQ[n]=$4
    OIC_DIDX[$1]="${OIC_DIDX[$1]:-} $n"
}

oic_own_owner() {
    local url nwo
    if [ "$OIC_OWN_DONE" = 0 ]; then
        OIC_OWN_DONE=1
        url=$(git -C "$GUARD_DIR/../.." config --get remote.origin.url 2>/dev/null) || url="" # swallow-ok: no origin leaves the own owner empty, so every target is outside
        if [ -n "$url" ] && nwo=$(_cmg_url_nwo "$url"); then OIC_OWN=${nwo%/*}; fi
    fi
}

oic_cwd_origin() {
    local cwd=${OIC_CWD:-} line url nwo first="" got=0
    [ -n "$cwd" ] && [ "${GU_CWD_UNKNOWN:-0}" != 1 ] || return 1
    git -C "$cwd" rev-parse --git-dir >/dev/null 2>&1 || return 1
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        url=${line#* }
        nwo=$(_cmg_url_nwo "$url") || return 1
        if [ "$got" = 0 ]; then
            first=$nwo
            got=1
        else
            _cmg_nwo_eq "$first" "$nwo" || return 1
        fi
    done <<<"$(git -C "$cwd" config --get-regexp '^remote\..*\.url$' 2>/dev/null)" # swallow-ok: no remotes fails the single-remote check
    [ "$got" = 1 ] || return 1
    OIC_ORIGIN=$first
}

oic_norm() {
    local s=$1 re_b='\$\{[^}]*\}' re_n='\$[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?(:[A-Za-z&])?'
    OIC_V=0
    while [[ $s =~ $re_n ]]; do
        s=${s/"${BASH_REMATCH[0]}"/}
        OIC_V=1
    done
    while [[ $s =~ $re_b ]]; do
        s=${s/"${BASH_REMATCH[0]}"/}
        OIC_V=1
    done
    OIC_N=$s
}

oic_skip() {
    OIC_I=$1
    while [ "$OIC_I" -lt "$2" ]; do
        OIC_W=${T[OIC_I]}
        if [ "${L[OIC_I]}" = 0 ]; then
            case "$OIC_W" in
                *\$*)
                    oic_norm "$OIC_W"
                    if [ "$OIC_V" = 1 ]; then
                        OIC_W=$OIC_N
                        if [ -z "$OIC_W" ]; then
                            OIC_I=$((OIC_I + 1))
                            continue
                        fi
                    fi ;;
            esac
        fi
        return 0
    done
    return 1
}

oic_check() {
    local core=$1 unq=$2 n=${#T[@]} sub verb b kind="" rest_from p out rc off val a ep mid post m endpoint_lit
    local cand="" have_repo=0 repo_lit=1 title="" tlit tr_ rest_n host_gh=0
    local pre_unk=0 pre_known=" $_CMG_GH_ISSUE_CREATE_VFLAGS $_CMG_GH_API_VFLAGS " cur step fl x
    local -a R=() RL=() Rp=() PL=()
    [ "$core" -lt "$n" ] || return 0
    oic_skip "$core" "$n" || return 0
    b=${OIC_W##*/}
    case "$b" in
        gh) ;;
        rtk)
            oic_skip $((OIC_I + 1)) "$n" || return 0
            if [ "$OIC_W" = proxy ]; then oic_skip $((OIC_I + 1)) "$n" || return 0; fi
            [ "${OIC_W##*/}" = gh ] || return 0 ;;
        *) return 0 ;;
    esac
    oic_skip $((OIC_I + 1)) "$n" || return 0
    while :; do
        cur=$OIC_I
        case "$OIC_W" in
            --) pre_unk=1; step=1 ;;
            -h | --help | --version | -w | --web | -e | --editor | -i | --include | --paginate | --silent | --slurp | --verbose) step=1 ;;
            --*=*)
                fl=${OIC_W%%=*}
                case "$pre_known" in *" $fl "*) ;; *) pre_unk=1 ;; esac
                step=1 ;;
            --*)
                case "$pre_known" in *" $OIC_W "*) ;; *) pre_unk=1 ;; esac
                step=2 ;;
            -?)
                case "$pre_known" in *" $OIC_W "*) ;; *) pre_unk=1 ;; esac
                step=2 ;;
            -?*)
                fl=${OIC_W:0:2}
                case "$pre_known" in *" $fl "*) ;; *) pre_unk=1 ;; esac
                step=1 ;;
            '$'*) pre_unk=1; step=1 ;;
            *) break ;;
        esac
        [ $((cur + step)) -le "$n" ] || return 0
        x=$cur
        while [ "$x" -lt $((cur + step)) ]; do
            R[${#R[@]}]=${T[x]}
            RL[${#RL[@]}]=${L[x]}
            x=$((x + 1))
        done
        oic_skip $((cur + step)) "$n" || return 0
    done
    sub=$OIC_I
    verb=$OIC_W
    rest_from=$((sub + 1))
    Rp=("${T[@]:rest_from}")
    PL=("${L[@]:rest_from}")
    R=("${R[@]}" "${Rp[@]}")
    RL=("${RL[@]}" "${PL[@]}")
    rest_n=${#Rp[@]}
    OIC_REPO=""
    case "$verb" in
        issue)
            [ "$rest_n" -gt 0 ] || return 0
            out=$(_cmg_gh_opt _CMG_GH_ISSUE_CREATE_VFLAGS - - "${Rp[@]}") || return 0
            p=${out#*$'\t'}
            case "$p" in create | new) kind=C1 ;; *) return 0 ;; esac ;;
        api)
            [ "$rest_n" -gt 0 ] || return 0
            out=$(_cmg_gh_opt _CMG_GH_API_VFLAGS - - "${Rp[@]}") || return 0
            off=${out%%$'\t'*}
            ep=${out#*$'\t'}
            endpoint_lit=${PL[off]}
            ep=${ep%%#*}
            ep=${ep%%\?*}
            ep=${ep#https://api.github.com/}
            while :; do
                case "$ep" in
                    *//*) ep=${ep//\/\//\/} ;;
                    *) break ;;
                esac
            done
            ep=${ep#/}
            ep=${ep%/}
            case "$ep" in
                repos/*/issues)
                    mid=${ep#repos/}
                    mid=${mid%/issues}
                    case "$mid" in
                        */*/* | /* | */) kind=C2U ;;
                        */*) kind=C2 ;;
                        *) kind=C2U ;;
                    esac ;;
                */issues) kind=C2U ;;
                *) return 0 ;;
            esac
            post=0
            if out=$(_cmg_gh_opt _CMG_GH_API_VFLAGS -X --method "${R[@]}"); then
                val=${out#*$'\t'}
                a=${out%%$'\t'*}
                if [ "${RL[a]}" != 1 ]; then
                    post=1
                else
                    case "$val" in [Pp][Oo][Ss][Tt]) post=1 ;; esac
                fi
            else
                rc=$?
                if [ "$rc" = 2 ]; then
                    post=1
                else
                    _cmg_gh_opt --field '*' _CMG_GH_API_VFLAGS "${R[@]}" >/dev/null
                    rc=$?
                    [ "$rc" = 1 ] || post=1
                    _cmg_gh_opt _CMG_GH_API_VFLAGS - --input "${R[@]}" >/dev/null
                    rc=$?
                    [ "$rc" = 1 ] || post=1
                fi
            fi
            [ "$post" = 1 ] || return 0
            if out=$(_cmg_gh_opt _CMG_GH_API_VFLAGS - --hostname "${R[@]}"); then
                val=${out#*$'\t'}
                a=${out%%$'\t'*}
                if [ "${RL[a]}" != 1 ]; then oic_m3 "host is not github.com"; fi
                _cmg_nwo_eq "$val" github.com || oic_m3 "host is not github.com"
                host_gh=1
            elif [ "$?" = 2 ]; then
                oic_m3 "host is not github.com"
            fi ;;
        *) return 0 ;;
    esac

    if [ "$pre_unk" = 1 ]; then oic_m3 "unrecognised option before the gh subcommand"; fi

    if [ "$unq" = 1 ]; then oic_m3 "unquoted substitution"; fi

    if [ "$kind" = C2U ]; then oic_m3 "repo not literal"; fi

    if [ "$kind" = C1 ]; then
        if out=$(_cmg_gh_opt _CMG_GH_ISSUE_CREATE_VFLAGS -R --repo "${R[@]}"); then
            cand=${out#*$'\t'}
            a=${out%%$'\t'*}
            have_repo=1
            repo_lit=${RL[a]}
        else
            rc=$?
            if [ "$rc" = 2 ]; then oic_m3 "repo not literal"; fi
        fi
    else
        case "$mid" in
            '{owner}/{repo}') ;;
            *)
                cand=$mid
                have_repo=1
                repo_lit=$endpoint_lit ;;
        esac
    fi

    if [ "${OIC_GH_ENV_SEEN:-0}" = 1 ]; then
        case "$cand" in
            */*/*) [ "$kind" != C1 ] || [ "$repo_lit" != 1 ] || have_repo=2 ;;
        esac
        [ "$have_repo" = 2 ] || oic_m3 "GH_REPO or GH_HOST in the command, use --repo github.com/<owner>/<repo>"
    fi

    if [ "$have_repo" = 0 ]; then
        if [ -n "${GH_REPO:-}" ]; then
            cand=$GH_REPO
        elif oic_cwd_origin; then
            cand=$OIC_ORIGIN
        else
            oic_m3 "no --repo in a multi-remote or moved checkout"
        fi
    elif [ "$repo_lit" != 1 ]; then
        oic_m3 "repo not literal"
    fi

    case "$cand" in
        */*/*) _cmg_canon_nwo "$cand" || oic_m3 "repo not literal" ;;
        *)
            if [ -n "${GH_HOST:-}" ] && [ "$host_gh" != 1 ]; then
                _cmg_canon_nwo "$GH_HOST/$cand" || oic_m3 "repo not literal"
            else
                _cmg_canon_nwo "$cand" || oic_m3 "repo not literal"
            fi ;;
    esac
    tr_=$_CMG_CANON
    _cmg_nwo_eq "${tr_%%/*}" github.com || oic_m3 "host is not github.com"
    OIC_REPO=${tr_#*/}

    oic_own_owner
    if [ -n "$OIC_OWN" ] && _cmg_nwo_eq "${tr_%/*}" "$OIC_OWN"; then return 0; fi

    tlit=0
    if [ "$kind" = C1 ]; then
        if out=$(_cmg_gh_opt _CMG_GH_ISSUE_CREATE_VFLAGS -t --title "${R[@]}"); then
            title=${out#*$'\t'}
            a=${out%%$'\t'*}
            tlit=${RL[a]}
        fi
    else
        _cmg_gh_opt _CMG_GH_API_VFLAGS - --input "${R[@]}" >/dev/null
        rc=$?
        if [ "$rc" = 1 ] && out=$(_cmg_gh_opt --field title _CMG_GH_API_VFLAGS "${R[@]}"); then
            title=${out#*$'\t'}
            a=${out%%$'\t'*}
            tlit=${RL[a]}
            case "$title" in @*) tlit=0 ;; esac
        fi
    fi
    if [ "$tlit" != 1 ] || [ -z "$title" ]; then oic_m3 "title not literal"; fi

    err=$(bash "$HELPER" --check --repo "$OIC_REPO" --need-action new --need-witness --title "$title" 2>&1 >/dev/null)
    rc=$?
    case "$rc" in
        0) return 0 ;;
        6) oic_m3 "title has no keyword: reword it" ;;
        5 | 1) oic_m1 "$OIC_REPO" ;;
        4)
            m=$(printf '%s\n' "$err" | sed -n 's/^action=//p' | tail -n 1)
            oic_m2 "$OIC_REPO" "${m:-another action}" ;;
        8)
            m=$(printf '%s\n' "$err" | sed -n 's/^ticket=//p' | tail -n 1)
            oic_m5 "$OIC_REPO" "${m:-<YOUR-TICKET>}" ;;
        *) oic_m3 "helper failed (exit $rc)" ;;
    esac
}

oic_close() {
    local d=$1 i core unq
    local -a T=() L=()
    for i in ${OIC_DIDX[$d]:-}; do
        T[${#T[@]}]=${WT[i]}
        L[${#L[@]}]=${WLIT[i]}
    done
    core=${OIC_DCORE[$d]:-0}
    unq=${OIC_DUNQ[$d]:-0}
    OIC_DIDX[d]=""
    OIC_DSTART[d]=0
    OIC_DUNQ[d]=0
    [ "${#T[@]}" -gt 0 ] || return 0
    oic_check "$core" "$unq"
}

# shellcheck disable=SC2016 # literal substitution markers
oic_walk() {
    local s=0 d=0 stk="" sep kind j k f last merge="" lit
    local -a idx
    while [ "$s" -lt "$ST_NSEG" ]; do
        idx=()
        read -r -a idx <<<"${GU_SW[s]:-}"
        if [ "${OIC_DSTART[d]:-0}" != 1 ]; then
            OIC_DSTART[d]=1
            OIC_DCORE[d]=${GU_CORE[s]:-0}
            OIC_DIDX[d]=""
            OIC_DUNQ[d]=0
        fi
        j=0
        while [ "$j" -lt "${#idx[@]}" ]; do
            k=${idx[j]}
            if [ "$j" = 0 ] && [ -n "$merge" ]; then
                WT[merge]=${WT[merge]}${ST_W[k]}
            else
                oic_lit "$k"
                oic_add "$d" "${ST_W[k]}" "$lit" "${ST_Q[k]}"
            fi
            j=$((j + 1))
        done
        merge=""
        sep=${ST_SEP[s]:-}
        kind=""
        case "$sep" in
            '$(') kind=open; stk=${stk}P ;;
            '<(' | '>(') kind=open; stk=${stk}R ;;
            '(') kind=open; stk=${stk}Q ;;
            '`')
                if [ "${stk: -1}" = B ]; then kind=close; else kind=open; stk=${stk}B; fi ;;
            ')') kind=close ;;
        esac
        case "$kind" in
            open)
                d=$((d + 1))
                OIC_DSTART[d]=0 ;;
            close)
                oic_close "$d"
                k=${stk: -1}
                stk=${stk%?}
                [ "$d" -le 0 ] || d=$((d - 1))
                case "$k" in
                    P | B)
                        last=${OIC_DIDX[$d]:-}
                        last=${last##* }
                        f=""
                        if [ $((s + 1)) -lt "$ST_NSEG" ]; then read -r f _ <<<"${GU_SW[s+1]:-}"; fi
                        if [ -n "$last" ] && [ -n "$f" ] && [ "${WQ[last]}" = 1 ] && [ "${ST_Q[f]}" = 1 ]; then
                            WT[last]="${WT[last]}\$(SUBST)"
                            WLIT[last]=0
                            merge=$last
                        else
                            oic_add "$d" '$(SUBST)' 0 0
                            OIC_DUNQ[d]=1
                        fi ;;
                    R) oic_add "$d" '<(SUBST)' 0 0 ;;
                esac ;;
            *) oic_close "$d" ;;
        esac
        s=$((s + 1))
    done
}

oic_walk
exit 0
