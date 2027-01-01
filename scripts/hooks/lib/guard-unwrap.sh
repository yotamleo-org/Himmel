# shellcheck shell=bash
# guard-unwrap.sh — re-scan the forms a must-run guard's text matcher cannot
# see. Sourced by block-read-secrets, block-destructive-commands,
# block-tail-pipe-on-gates, require-quiet-run and block-infra-destroy.
#
# Each of those hooks matches the command TEXT. The shell runs a different
# text whenever it removes quotes (`g'i't stash`), drops a wrapper
# (`env X=1 timeout 5 git stash`), joins a backslash-newline, or runs a string
# as a new command (`bash -c '…'`, `sh -ec`, `zsh -c` at any depth, `eval`,
# `env -S`). Teaching every matcher every spelling is the arms race this lib
# ends: guard_unwrap tokenizes the command once with the canonical
# shell-tokenize.sh, derives the text the shell would run, and feeds it back
# through the SAME hook as a fresh call. The hook's own scan of the original
# still runs, so a variant can only add a deny, never remove one.
#
# One child call per nesting level: the child's command is the rendered form
# (quotes removed, wrappers stripped) when there is one, else the `-c`/`eval`
# bodies joined by newlines. The child unwraps again, so depth N costs N runs.
# Past GU_MAX_DEPTH levels, or past GU_MAX_VARIANTS bodies in one command, the
# call DENIES: a form this lib will not read counts as a denied one.
#
# A command the tokenizer does not model (an unterminated quote, `;;`, more
# than 8 KiB) is retried with every `${…}` expansion replaced by a bare name,
# then with every heredoc body dropped. If it still fails, the call DENIES
# when its text (heredoc bodies dropped) shows a nested shell `-c`, an
# `eval`, or a quoted/escaped command word, and otherwise falls back to the
# hook's own scan alone.
#
#
# Exports to the caller after guard_unwrap returns 0:
#   GU_CWD_UNKNOWN  1 when this command (cd, pushd, popd, env -C, sudo -D) or
#                   an enclosing one moved the cwd, so a glob in it does not
#                   expand against the hook's cwd
#   GU_TOKENIZED       1 when the tokenizer read the command (ST_* hold it)
#   GU_FLATTENED    1 when the tokenizer read a rewrite of the command, not the
#                   command: every `${…}` replaced by `${GU}`, or heredoc bodies
#                   dropped. ST_* then hold the rewrite's words, which leave out
#                   what those expansions held
#   GU_SW[s]        the non-redirect word indices of segment s, space-joined
#   GU_CORE[s]      the position in GU_SW[s] of segment s's command word,
#                   after wrappers, assignments and keywords
#   GU_LOOKUP[s]    1 when segment s is `command -v/-V` (lookup only)

_gu_dir=${BASH_SOURCE[0]%/*}
[ "$_gu_dir" != "${BASH_SOURCE[0]}" ] || _gu_dir=.
# shellcheck source=shell-tokenize.sh
{ [ -r "$_gu_dir/shell-tokenize.sh" ] && . "$_gu_dir/shell-tokenize.sh"; } 2>/dev/null || return 1
declare -F st_tokenize >/dev/null || return 1

_GU_SQ="'"
# shellcheck disable=SC1003 # a lone backslash, not an escaped quote
_GU_BS='\'
GU_MAX_DEPTH=8
GU_MAX_VARIANTS=32
GU_SHELLS=' bash sh zsh dash ksh mksh ash yash posh '

# shellcheck disable=SC2016 # literal $ in the character classes
_gu_render_word() {
    local w=${ST_W[$1]} re_plain='^[A-Za-z0-9_./:@%+,=~^-]+$'
    local re_glob='^[][A-Za-z0-9_./:@%+,=~^*?{}!-]+$' re_var='^[A-Za-z0-9_./:@%+,=~^${}-]+$'
    GU_BARE=1
    if [[ $w =~ $re_plain ]]; then GU_RW=$w; return 0; fi
    if [ "${ST_G[$1]}" = 1 ] && [[ $w =~ $re_glob ]]; then GU_RW=$w; return 0; fi
    if [ "${ST_X[$1]}" = 1 ] && [[ $w =~ $re_var ]]; then GU_RW=$w; return 0; fi
    GU_BARE=0
    GU_RW="'${w//$_GU_SQ/$_GU_SQ$_GU_BS$_GU_SQ$_GU_SQ}'"
}

_gu_add() {
    GU_V[${#GU_V[@]}]=$1
}

_gu_value() {
    case "$1:$2" in
        env:C|env:--chdir|sudo:D|sudo:--chdir) GU_SHIFT=1 ;;
        env:S|env:--split-string) _gu_add "$3"; GU_VS[${#GU_VS[@]}]=$3 ;;
    esac
}

_gu_short_vals() {
    case "$1" in
        env) GU_SV=uCS ;;
        exec) GU_SV=a ;;
        nice) GU_SV=n ;;
        ionice) GU_SV=cnp ;;
        timeout) GU_SV=sk ;;
        time) GU_SV=fo ;;
        stdbuf) GU_SV=ioe ;;
        sudo) GU_SV=ughpCDrtUT ;;
        doas) GU_SV=uC ;;
        xargs) GU_SV=InLPsdEa ;;
        *) GU_SV='' ;;
    esac
}

_gu_long_val() {
    case "$1:$2" in
        env:--unset|env:--chdir|env:--split-string) return 0 ;;
        nice:--adjustment|ionice:--class|ionice:--classdata|ionice:--pid) return 0 ;;
        timeout:--signal|timeout:--kill-after|time:--format|time:--output) return 0 ;;
        stdbuf:--input|stdbuf:--output|stdbuf:--error) return 0 ;;
        sudo:--user|sudo:--group|sudo:--host|sudo:--prompt|sudo:--chdir) return 0 ;;
        sudo:--role|sudo:--type|sudo:--other-user|sudo:--close-from) return 0 ;;
        sudo:--command-timeout) return 0 ;;
        xargs:--arg-file|xargs:--max-args|xargs:--max-procs|xargs:--max-chars) return 0 ;;
        xargs:--delimiter|xargs:--eof|xargs:--max-lines) return 0 ;;
    esac
    return 1
}

_gu_core() {
    local s=$1 n p=0 k w b wrap='' endopt=0 dur=0 val='' opt l c j
    local -a idx
    read -r -a idx <<<"${GU_SW[s]}"
    n=${#idx[@]}
    GU_LOOKUP[s]=0
    while [ "$p" -lt "$n" ]; do
        k=${idx[p]}
        w=${ST_W[k]}
        if [ -n "$val" ]; then
            _gu_value "$wrap" "$val" "$w"; val=''; p=$((p + 1)); continue
        fi
        if [ "${ST_A[k]}" = 1 ] && { [ -z "$wrap" ] || [ "$wrap" = env ]; }; then
            GU_STRIP=1; p=$((p + 1)); continue
        fi
        if [ "$wrap" = env ]; then
            case "$w" in
                [A-Za-z_]*=*) GU_STRIP=1; p=$((p + 1)); continue ;;
            esac
        fi
        if [ -n "$wrap" ] && [ "$endopt" = 0 ]; then
            case "$w" in
                --) endopt=1; p=$((p + 1)); continue ;;
                --*=*)
                    opt=${w%%=*}
                    _gu_value "$wrap" "$opt" "${w#*=}"
                    p=$((p + 1)); continue ;;
                --?*)
                    if _gu_long_val "$wrap" "$w"; then val=$w; fi
                    p=$((p + 1)); continue ;;
                -?*)
                    if [ "$wrap" = command ]; then
                        case "$w" in *[vV]*) GU_LOOKUP[s]=1; GU_CORE[s]=$n; return 0 ;; esac
                    fi
                    _gu_short_vals "$wrap"
                    l=${w#-}
                    j=0
                    while [ "$j" -lt "${#l}" ]; do
                        c=${l:j:1}
                        case "$GU_SV" in
                            *"$c"*)
                                if [ "$((j + 1))" -lt "${#l}" ]; then
                                    _gu_value "$wrap" "$c" "${l:j+1}"
                                else
                                    val=$c
                                fi
                                break ;;
                        esac
                        j=$((j + 1))
                    done
                    p=$((p + 1)); continue ;;
            esac
        fi
        if [ "$dur" = 1 ]; then dur=0; p=$((p + 1)); continue; fi
        b=${w##*/}
        case "$b" in
            env|command|builtin|exec|nohup|setsid|nice|ionice|timeout|time|stdbuf|sudo|doas|xargs)
                wrap=$b; endopt=0; dur=0
                [ "$b" != timeout ] || dur=1
                [ "$b" != xargs ] || [ -n "${GU_XA[s]:-}" ] || GU_XA[s]=$p
                GU_STRIP=1; p=$((p + 1)); continue ;;
            '!'|'{'|if|then|else|elif|while|until|do)
                wrap=''; endopt=0; dur=0
                GU_STRIP=1; p=$((p + 1)); continue ;;
            cd|pushd|popd) GU_SHIFT=1 ;;
        esac
        break
    done
    GU_CORE[s]=$p
}

_gu_shell_bodies() {
    local s=$1 n j q w b found nval l
    local -a idx
    read -r -a idx <<<"${GU_SW[s]}"
    n=${#idx[@]}
    if [ "$n" -gt 0 ] && [ "${GU_CORE[s]:-0}" = 0 ] && [ "$GU_FUNC" = 0 ]; then
        case "${ST_W[idx[0]]}" in
            echo|printf|:|true|false|test|\[) return 0 ;;
        esac
    fi
    j=0
    while [ "$j" -lt "$n" ]; do
        b=${ST_W[idx[j]]##*/}
        b=${b%.exe}
        case "$GU_SHELLS" in
            *" $b "*) ;;
            *) j=$((j + 1)); continue ;;
        esac
        found=0
        q=$((j + 1))
        while [ "$q" -lt "$n" ]; do
            w=${ST_W[idx[q]]}
            case "$w" in
                --) q=$((q + 1)); break ;;
                --rcfile|--init-file) q=$((q + 2)) ;;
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
            _gu_add "${ST_W[idx[q]]}"
        fi
        j=$((j + 1))
    done
}

_gu_starter() {
    GU_OP='' GU_RAW=0 GU_SV='' GU_CO='' GU_LV=''
    case "$1" in
        find|gfind|bfs) GU_OP=list GU_CO=' -exec -execdir -ok -okdir ' ;;
        fd|fdfind) GU_OP=list GU_SV=dEetScjoC GU_CO=' -x -X --exec --exec-batch ' ;;
        flock) GU_OP=1 GU_SV=wE GU_CO=' c --command ' GU_LV=' --timeout --wait --conflict-exit-code ' ;;
        taskset) GU_OP=1 ;;
        systemd-run) GU_OP=0 GU_SV=pEuMH GU_LV=' --property --setenv --unit --uid --gid --nice --working-directory --slice --description --machine --host --service-type --on-active --on-calendar ' ;;
        watch) GU_OP=0 GU_RAW=1 GU_SV=nqs GU_LV=' --interval --equexit --shotsdir ' ;;
        parallel) GU_OP=0 GU_RAW=1 GU_SV=jINnPSLsCaE GU_LV=' --jobs --delay --timeout --retries --joblog --results --tmpdir --workdir --max-args --max-procs --arg-file --colsep --sshlogin --sshloginfile --tagstring --halt --load --memfree --nice --block --env ' ;;
        ssh) GU_OP=1 GU_SV=BbcDEeFIiJLlmOpPQRSWw GU_CO=' o ' ;;
        script) GU_OP=1 GU_SV=EIOBTmo GU_CO=' c --command ' GU_LV=' --echo --log-in --log-out --log-io --log-timing --logging-format --output-limit ' ;;
        su) GU_SV=gGswu GU_CO=' c --command --session-command ' ;;
        rsync) GU_SV=fBMT GU_CO=' e --rsh --rsync-path ' ;;
        tar|gtar) GU_SV=fCTXbgHKLNVF GU_CO=' I --use-compress-program --to-command --checkpoint-action ' ;;
        git) GU_OP=sub GU_SV=C GU_CO=' c ' GU_LV=' --git-dir --work-tree --namespace --config-env ' ;;
        'git bisect'|'git submodule') GU_OP=sub ;;
        'git bisect run') GU_OP=0 ;;
        'git submodule foreach') GU_OP=0 GU_RAW=1 ;;
        'git rebase') GU_SV=sX GU_CO=' x --exec ' ;;
        'git clone'|'git fetch'|'git pull'|'git push'|'git ls-remote'|'git archive') GU_CO=' --upload-pack --receive-pack --exec ' ;;
        *) return 1 ;;
    esac
}

_gu_start() {
    local nl=$'\n'
    [ -n "$2" ] || return 0
    if [ "$1" = 1 ]; then GU_RT="$GU_RT${GU_RT:+$nl}$2"; else GU_ST="$GU_ST${GU_ST:+$nl}$2"; fi
}

_gu_started_by() {
    local v=$3
    [[ $GU_CO == *" $2 "* ]] || return 0
    case "$1:$2:$v" in
        git:c:alias.*=*)
            v=${v#*=}
            case "$v" in '!'*) v=${v#?} ;; ?*) v="git $v" ;; esac ;;
        git:c:core.sshCommand=*|git:c:core.sshcommand=*|git:c:core.pager=*|git:c:core.editor=*|git:c:core.fsmonitor=*|git:c:sequence.editor=*|git:c:diff.external=*|git:c:pager.*=*) v=${v#*=} ;;
        ssh:o:ProxyCommand[=\ ]*|ssh:o:proxycommand[=\ ]*|ssh:o:LocalCommand[=\ ]*|ssh:o:localcommand[=\ ]*) v=${v#*[=\ ]} ;;
        tar:--checkpoint-action:exec=*|gtar:--checkpoint-action:exec=*) v=${v#exec=} ;;
        git:c:*|ssh:o:*|tar:--checkpoint-action:*|gtar:--checkpoint-action:*) return 0 ;;
    esac
    _gu_start 1 "$v"
}

_gu_started_word() {
    local w=${ST_W[$1]}
    if [ "$w" = '{}' ]; then
        GU_RW="'{}'"
    elif [ "$GU_RAW" = 1 ]; then
        GU_RW=$w
    elif [ "${GU_QUOTE_ARGS:-0}" = 1 ] && [ "${ST_Q[$1]}" = 1 ]; then
        GU_RW="'${w//$_GU_SQ/$_GU_SQ$_GU_BS$_GU_SQ$_GU_SQ}'"
    else
        _gu_render_word "$1"
    fi
}

_gu_started() {
    local s=$1 n p name w l c pend='' ended=0 open=0 prev='' text=''
    local -a idx
    read -r -a idx <<<"${GU_SW[s]}"
    n=${#idx[@]}
    p=${GU_CORE[s]}
    [ "$p" -lt "$n" ] || return 0
    name=${ST_W[idx[p]]##*/}
    _gu_starter "$name" || return 0
    p=$((p + 1))
    while [ "$p" -lt "$n" ]; do
        w=${ST_W[idx[p]]}
        p=$((p + 1))
        if [ "$GU_OP" = list ]; then
            c='' l=''
            if [ "$open" != 1 ] || [ -z "$text" ]; then
                c=$w
                if [ -n "$GU_SV" ]; then
                    case "$w" in
                        --*=*) c=${w%%=*} l=${w#*=} ;;
                        -[!-]*)
                            l=${w#-}
                            while [ -n "$l" ]; do
                                c=-${l:0:1}
                                l=${l:1}
                                [[ $GU_CO != *" $c "* ]] || break
                                [[ $GU_SV != *"${c#-}"* ]] || l=''
                            done ;;
                    esac
                fi
            fi
            if [[ $GU_CO == *" $c "* ]]; then
                _gu_start 0 "$text"
                text='' open=1
                if [ -n "$l" ]; then
                    text="'${l//$_GU_SQ/$_GU_SQ$_GU_BS$_GU_SQ$_GU_SQ}'" open=2
                fi
            elif [ "$open" != 0 ]; then
                if [ "$w" = ';' ] || [ "$prev $w" = '{} +' ]; then
                    _gu_start 0 "$text"
                    text='' open=0
                else
                    _gu_started_word "${idx[p - 1]}"
                    text="$text${text:+ }$GU_RW"
                fi
            fi
            prev=$w
            continue
        fi
        if [ -n "$pend" ]; then
            _gu_started_by "$name" "$pend" "$w"; pend=''; continue
        fi
        if [ "$ended" = 0 ]; then
            case "$w" in
                --) ended=1; continue ;;
                --*=*) _gu_started_by "$name" "${w%%=*}" "${w#*=}"; continue ;;
                --*)
                    [[ $GU_CO$GU_LV != *" $w "* ]] || pend=$w
                    continue ;;
                -?*)
                    l=${w#-}
                    while [ -n "$l" ]; do
                        c=${l:0:1}
                        l=${l:1}
                        [[ $GU_CO == *" $c "* || $GU_SV == *"$c"* ]] || continue
                        if [ -n "$l" ]; then _gu_started_by "$name" "$c" "$l"; else pend=$c; fi
                        break
                    done
                    continue ;;
            esac
        fi
        case "$GU_OP" in
            '') continue ;;
            sub)
                name="$name $w"
                _gu_starter "$name" || return 0
                ended=0
                continue ;;
            0) [ "$name" != ssh ] || return 0 ;;
            *) GU_OP=$((GU_OP - 1)); continue ;;
        esac
        p=$((p - 1))
        while [ "$p" -lt "$n" ]; do
            _gu_started_word "${idx[p]}"
            text="$text${text:+ }$GU_RW"
            p=$((p + 1))
        done
    done
    _gu_start "$GU_RAW" "$text"
}

_gu_fallback() {
    local re_nest='(^|[^A-Za-z0-9_.-])(ba|z|da|k|mk|a|ya|po)?sh(\.exe)?["'"'"']?[[:space:]]+([-+][A-Za-z]*[[:space:]]+)*["'"'"']?[-+][A-Za-z]*c'
    local re_eval='(^|[;&|(`[:space:]])eval[[:space:]]'
    local re_split='(^|[;&|(`]|\$\()[[:space:]]*[A-Za-z0-9_./-]*[A-Za-z0-9_./-]["'"'"'\\][^[:space:]]*'
    [[ $1 =~ $re_nest ]] && return 0
    [[ $1 =~ $re_eval ]] && return 0
    [[ $1 =~ $re_split ]] && return 0
    return 1
}

_gu_flatten_params() {
    local LC_ALL=C part out=''
    # shellcheck disable=SC2016 # a literal ${GU}, expanded by nobody
    while IFS= read -r -d '}' part; do
        case "$part" in
            *'${'*) out+=${part%%'${'*}'${GU}' ;;
            *) out+="$part}" ;;
        esac
    done <<<"$1"
    GU_FLAT=$out${part%$'\n'}
}

_gu_strip_heredocs() {
    local line out='' rest d t re='(^|[^<])<<(-?)[[:space:]]*("[A-Za-z_][A-Za-z0-9_]*"|'"'"'[A-Za-z_][A-Za-z0-9_]*'"'"'|[A-Za-z_][A-Za-z0-9_]*)'
    local -a pend=()
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "${#pend[@]}" -gt 0 ]; then
            t=$line
            case "${pend[0]}" in -*) t=${t#"${t%%[!$'\t']*}"} ;; esac
            if [ "$t" = "${pend[0]#-}" ]; then
                out=$out$line$'\n'
                pend=("${pend[@]:1}")
            fi
            continue
        fi
        out=$out$line$'\n'
        rest=$line
        while [[ $rest =~ $re ]]; do
            d=${BASH_REMATCH[3]//[\"\']/}
            [ -z "${BASH_REMATCH[2]}" ] || d=-$d
            pend[${#pend[@]}]=$d
            rest=${rest#*"${BASH_REMATCH[0]}"}
        done
    done <<<"$1"
    GU_NOHD=${out%$'\n'}
}

guard_drop_rtk() {
    local s=$1 re start step one
    start=$'(^|[;&|({`\n]|-[A-Za-z]*c[[:space:]]+["\']|(^|[[:space:]])(sudo|env|command|nohup|time|xargs|then|do|else|timeout[^;&|]*[[:space:]][0-9.]+[smhd]?)[[:space:]])'
    start+='[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
    re="($start)([^[:space:];&|\"'(]*/)?rtk([[:blank:]]+-[A-Za-z-]+)*[[:blank:]]+((proxy|bypass|err|test|summary|run|read|smart|json|log)([[:blank:]]+|\$)((--skip-env|--shell(=|[[:blank:]]+)[^[:space:]]+)[[:blank:]]+)*)?"
    one=$'^("([^"\\\\]|\\\\.)*"|\'[^\']*\')[[:space:]]*($|[;&|)<>#\n]|[0-9]+[<>])'
    while [[ $s == *rtk* && $s =~ $re ]]; do
        case ${BASH_REMATCH[9]} in
            proxy | bypass | err | test | summary | run)
                local m=${BASH_REMATCH[0]} p=${BASH_REMATCH[1]} rest
                rest=${s#*"$m"}
                step=''
                case $rest in
                    -c*) step='sh ' ;;
                    --command[=[:blank:]]*)
                        s=${s/"$m--command="/"$m-c "}
                        s=${s/"$m--command"/"$m-c"}
                        step='sh ' ;;
                    *) if [[ $rest =~ $one ]]; then step='sh -c '; fi ;;
                esac
                s=${s/"$m"/"$p$step"}
                continue ;;
            read | smart | json | log) step='cat ' ;;
            *) step='' ;;
        esac
        s=${s/"${BASH_REMATCH[0]}"/"${BASH_REMATCH[1]}$step"}
    done
    # shellcheck disable=SC2034 # the caller reads it
    GU_NO_RTK=$s
}

_GU_BLANKS=$'s/[\v\f]/ /g;s/\xc2[\x85\xa0]/ /g;s/\xe1\x9a\x80/ /g;s/\xe2\x80[\x80-\x8a\xa8\xa9\xaf]/ /g;s/\xe2\x81\x9f/ /g;s/\xe3\x80\x80/ /g'
has_special_blank() {
    local LC_ALL=C
    case "$1" in
        *[$'\v\f']* | *$'\xc2'[$'\x85\xa0']* | *$'\xe1\x9a\x80'* | *$'\xe2\x80'[$'\x80'-$'\x8a\xa8\xa9\xaf']* | *$'\xe2\x81\x9f'* | *$'\xe3\x80\x80'*) return 0 ;;
    esac
    return 1
}
guard_plain_blanks() {
    local hook=$1 tool=$2 cmd=$3 plain child err
    has_special_blank "$cmd" || return 0
    if ! plain=$(printf '%s' "$cmd" | LC_ALL=C command sed "$_GU_BLANKS"); then
        echo "guard-unwrap: cannot read the blanks of this command - failing closed" >&2
        return 2
    fi
    [ "$plain" != "$cmd" ] || return 0
    if ! child=$(printf '%s' "$plain" | jq -Rsc --arg t "$tool" '{tool_name:$t,tool_input:{command:.}}' 2>/dev/null); then
        echo "guard-unwrap: cannot build the call with plain blanks - failing closed" >&2
        return 2
    fi
    ! err=$("${BASH:-bash}" "$hook" <<<"$child" 2>&1 >/dev/null) || return 0
    [ -z "$err" ] || printf '%s\n' "$err" >&2
    echo "    (denied with its special blanks read as ordinary spaces, as PowerShell reads them)" >&2
    return 2
}

guard_unwrap() {
    local hook=$1 cmd=$2 depth=${GUARD_UNWRAP_DEPTH:-0} s k w e sep render='' seg child first
    local trigger=0 nl=$'\n' err rc cwd_env xrender='' xseg vs='' xkept=${GUARD_UNWRAP_XKEPT:-0} ci=0 noskip
    local -a children=()
    GU_V=() GU_VS=() GU_SW=() GU_SR=() GU_CORE=() GU_LOOKUP=() GU_XA=()
    GU_SHIFT=0 GU_STRIP=0 GU_TOKENIZED=0 GU_FLATTENED=0 GU_FUNC=0 GU_ST='' GU_RT=''
    GU_CWD_UNKNOWN=0
    [ "${GUARD_UNWRAP_CWD:-}" != unknown ] || GU_CWD_UNKNOWN=1
    case "$depth" in ''|*[!0-9]*) depth=$GU_MAX_DEPTH ;; esac
    unset GUARD_UNWRAP_XKEPT
    [ "$depth" -gt 0 ] || xkept=0
    noskip=${GUARD_UNWRAP_NOSKIP:-0}
    unset GUARD_UNWRAP_NOSKIP

    if ! st_tokenize "$cmd"; then
        _gu_flatten_params "$cmd"
        _gu_strip_heredocs "$GU_FLAT"
        if { [ "$GU_FLAT" = "$cmd" ] || ! st_tokenize "$GU_FLAT"; } \
            && { [ "$GU_NOHD" = "$GU_FLAT" ] || ! st_tokenize "$GU_NOHD"; }; then
            if _gu_fallback "$GU_NOHD"; then
                echo "guard-unwrap: refusing a command whose quoting this guard cannot read and that runs a nested shell, an eval or a quoted command word." >&2
                if [ "${GUARD_EXPANSION_DEPTH:-0}" = 0 ]; then
                    printf '%s\n' '    Cause: this guard'\''s tokenizer could not read the command as written: a backtick inside double quotes (it opens a command substitution; a Markdown fence such as ```bash in a "…" grep pattern is the usual case), an unterminated quote or heredoc (bash -n fails), a case arm ending in ;;, or more than 8 KiB.' >&2
                    printf '%s\n' '    Retry: put a pattern that holds a backtick or a quote in single quotes, or write it to a file with the Write tool and pass the file (grep -f <file>); split a case statement or a long command into separate calls; edit a file with the Edit tool.' >&2
                    printf '%s\n' '    Single-run bypass: the operator runs the command once in their own terminal, where no hook runs; no launch switch skips this check in every hook that runs it.' >&2
                fi
                return 2
            fi
            if [[ $GU_NOHD =~ (^|[^A-Za-z0-9_-])(cd|pushd|popd)[[:space:]]|(^|[^A-Za-z0-9_-])env[[:space:]].*(-C|--chdir) ]]; then
                GU_CWD_UNKNOWN=1
            fi
            return 0
        fi
        # shellcheck disable=SC2034 # read by the sourcing hook
        GU_FLATTENED=1
    fi
    # shellcheck disable=SC2034 # read by the sourcing hook
    GU_TOKENIZED=1
    GU_FUNC=1
    if [ "$depth" = 0 ] && [ "$noskip" != 1 ]; then
        case "$cmd" in
            *[\$\`\(\)\;\&\|\<\>]*|*"$nl"*) ;;
            *) GU_FUNC=0 ;;
        esac
    fi

    k=0
    while [ "$k" -lt "$ST_N" ]; do
        s=${ST_S[k]}
        if [ -z "${ST_RO[k]}" ]; then
            GU_SW[s]="${GU_SW[s]:-} $k"
        else
            GU_SR[s]="${GU_SR[s]:-} $k"
        fi
        k=$((k + 1))
    done

    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        : "${GU_SW[s]:=}"
        _gu_core "$s"
        _gu_shell_bodies "$s"
        _gu_started "$s"
        s=$((s + 1))
    done
    [ "$GU_SHIFT" = 0 ] || GU_CWD_UNKNOWN=1

    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        local -a idx=()
        read -r -a idx <<<"${GU_SW[s]}"
        seg='' xseg=''
        if [ "${GU_LOOKUP[s]}" = 0 ]; then
            k=${GU_CORE[s]}
            if [ "$k" -lt "${#idx[@]}" ] && [ "${ST_W[idx[k]]##*/}" = eval ]; then
                e=''
                w=$((k + 1))
                while [ "$w" -lt "${#idx[@]}" ]; do
                    e="$e${e:+ }${ST_W[idx[w]]}"
                    w=$((w + 1))
                done
                [ -z "$e" ] || _gu_add "$e"
            fi
            first=${GU_CORE[s]}
            while [ "$k" -lt "${#idx[@]}" ]; do
                _gu_render_word "${idx[k]}"
                w=${ST_W[idx[k]]}
                if [ "${GU_QUOTE_ARGS:-0}" = 1 ] && [ "$k" != "$first" ] && [ "${ST_Q[idx[k]]}" = 1 ]; then
                    GU_RW="'${w//$_GU_SQ/$_GU_SQ$_GU_BS$_GU_SQ$_GU_SQ}'"
                    if [ "${ST_X[idx[k]]}" = 0 ] && [[ $cmd != *"$GU_RW"* ]] \
                        && [[ $cmd != *"\"$w\""* ]]; then
                        trigger=1
                    fi
                elif [ "$GU_BARE" = 1 ] && [ "${ST_Q[idx[k]]}" = 1 ] && [ "${ST_X[idx[k]]}" = 0 ]; then
                    trigger=1
                fi
                seg="$seg${seg:+ }$GU_RW"
                k=$((k + 1))
            done
            k=${GU_XA[s]:-$first}
            while [ "$k" -lt "$first" ]; do
                _gu_render_word "${idx[k]}"
                xseg="$xseg${xseg:+ }$GU_RW"
                k=$((k + 1))
            done
            xseg="$xseg${xseg:+${seg:+ }}$seg"
        fi
        for k in ${GU_SR[s]:-}; do
            case "${ST_RO[k]}" in
                '<<'|'<<-'|[0-9]'<<'|[0-9]'<<-') ;;
                *)
                    _gu_render_word "$k"
                    seg="$seg${seg:+ }${ST_RO[k]}$GU_RW"
                    xseg="$xseg${xseg:+ }${ST_RO[k]}$GU_RW" ;;
            esac
        done
        if [ -n "$seg" ]; then
            sep=${ST_SEP[s]}
            case "$sep" in
                '&&'|'||'|'|'|'|&'|'&') ;;
                '') ;;
                *) sep=';' ;;
            esac
            render="$render$seg${sep:+ $sep }"
            xrender="$xrender$xseg${sep:+ $sep }"
        fi
        s=$((s + 1))
    done
    [ "$GU_STRIP" = 0 ] || { trigger=1; noskip=1; }
    # shellcheck disable=SC1003 # a literal backslash before the newline
    case "$cmd" in *'\'$'\n'*) trigger=1 ;; esac

    if [ "${#GU_V[@]}" -gt "$GU_MAX_VARIANTS" ]; then
        echo "guard-unwrap: refusing a command with more than $GU_MAX_VARIANTS nested shell bodies." >&2
        return 2
    fi
    if [ "$trigger" = 1 ]; then
        for e in "${GU_VS[@]+"${GU_VS[@]}"}"; do vs="$vs$nl$e"; done
        children=("$render$vs")
        [ "$xrender" = "$render" ] || children[1]="$xrender$vs"
    else
        child=''
        for e in "${GU_V[@]+"${GU_V[@]}"}"; do child="$child${child:+$nl}$e"; done
        children=("$child" "$GU_ST" "$GU_RT")
    fi

    [ "$xkept" != 1 ] || children=()

    cwd_env=''
    [ "$GU_CWD_UNKNOWN" = 0 ] || cwd_env=unknown
    rc=0
    for child in "${children[@]+"${children[@]}"}"; do
        ci=$((ci + 1))
        [ -n "$child" ] || continue
        [ "$child" != "$cmd" ] || continue
        if [ "$depth" -ge "$GU_MAX_DEPTH" ]; then
            echo "guard-unwrap: refusing a command nested more than $GU_MAX_DEPTH levels deep." >&2
            return 2
        fi
        if ! child=$(jq -cn --arg c "$child" '{tool_name:"Bash",tool_input:{command:$c}}' 2>/dev/null); then
            echo "guard-unwrap: cannot build the unwrapped call - failing closed" >&2
            return 2
        fi
        if err=$(GUARD_UNWRAP_DEPTH=$((depth + 1)) GUARD_UNWRAP_CWD=$cwd_env GUARD_UNWRAP_XKEPT=$((ci > 1 ? trigger : 0)) GUARD_UNWRAP_NOSKIP=$noskip "${BASH:-bash}" "$hook" <<<"$child" 2>&1 >/dev/null); then
            continue
        else
            rc=$?
        fi
        break
    done
    [ "$rc" != 0 ] || return 0
    [ -z "$err" ] || printf '%s\n' "$err" >&2
    if [ "$depth" = 0 ]; then
        echo "    (denied in the form the shell actually runs: quotes removed, wrappers stripped, nested shell bodies read; rc=$rc)" >&2
    fi
    return 2
}
