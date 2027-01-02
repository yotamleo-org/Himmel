# shellcheck shell=bash
# guard-unwrap.sh — re-scan the forms a must-run guard's text matcher cannot
# see. Sourced by block-read-secrets, block-destructive-commands
# and block-infra-destroy.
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

_GU_TEXT_AWK='function q(re) { gsub("@", "\047", re); return re }
function at_start() {
  return "(^|[;&|(){}!\140\n]|(^|[ \t;\n])(then|do|else|nohup|exec|env|sudo|time|command|builtin|nice|setsid|timeout[ \t]+[^ \t\n]+)[ \t])[ \t]*([A-Za-z_][A-Za-z0-9_]*=[^ \t\n]*[ \t]+)*"
}
function starts_next(h, f, named) {
  if (named && f ~ /\.[A-Za-z]+$/ && h ~ /(^|[;&|({ \t\n])[.~\/][^ \t\n;&|]*$/) return 1
  return h ~ /(^|[^A-Za-z0-9_.-])((ba|z|da|k|mk|a|ya|po|fi|c|tc)?sh|source|node|bun|perl|ruby)(([ \t]+([-+][A-Za-z]*[oO]|--(rcfile|init-file)))?[ \t]+[^ \t\n;&|<"\047][^ \t\n;&|]*)*[ \t]*<[ \t]*["]?[^ \t\n;&|]*$/ ||
    h ~ /(^|[^A-Za-z0-9_.-])((ba|z|da|k|mk|a|ya|po|fi|c|tc)?sh|source|node|bun|perl|ruby)([ \t]+([-+][A-Za-z]*[oO]|--(rcfile|init-file))[ \t]+[^ \t\n;&|]+|[ \t]+[-+][^ \t\n;&|]*)*[ \t]+["]?[^- \t\n;&|][^ \t\n;&|]*$|(^|[^A-Za-z0-9_.-])((ba|z|da|k|mk|a|ya|po|fi|c|tc)?sh|source|node|bun|perl|ruby)([ \t]+([-+][A-Za-z]*[oO]|--(rcfile|init-file))[ \t]+[^ \t\n;&|]+|[ \t]+[-+][^ \t\n;&|]*)*[ \t]+["]?$/ ||
    h ~ (at_start() "[.][ \t]+[\"]?[^ \t\n;&|]*$") || h ~ (at_start() "[\"]?[.~\/][^ \t\n;&|]*$")
}
function note_targets(s,    m, w, piece, hit) {
  split("", target)
  m = split(s, piece, "\n")
  for (w = 1; w <= m; w++) {
    s = piece[w]
    while (match(s, />>?[|&]?[ \t]*["]?[^ \t;&|"]+|(^|[;&|({ \t])(tee|cp|mv|ln|install|rsync)[ \t][^;&|]*/)) {
      hit = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH); note_words(hit)
    }
  }
}
function note_words(s) {
  while (match(s, /[A-Za-z0-9_.-]+/)) { target[substr(s, RSTART, RLENGTH)] = 1; s = substr(s, RSTART + RLENGTH) }
}
function starts_a_file(s, text,    m, w, piece, h, t, f, named, shell, short) {
  m = split(s, piece, /[\n;&|]/); split("", known)
  for (w = 1; w <= m; w++) {
    t = piece[w]; h = "\n"; short = 0
    shell = t ~ /(^|[^A-Za-z0-9_.-])((ba|z|da|k|mk|a|ya|po|fi|c|tc)?sh|source|node|bun|perl|ruby)[ \t<]/
    if (!shell && t !~ /[.~\/]/) continue
    while (match(t, /[A-Za-z0-9_.-]+/)) {
      h = h substr(t, 1, RSTART - 1); f = substr(t, RSTART, RLENGTH); t = substr(t, RSTART + RLENGTH)
      if (length(h) > 2000 && shell) return 1
      if (length(h) > 600 && !shell) { h = substr(h, length(h) - 300); short = 1 }
      if (f ~ /^[^-]*[A-Za-z0-9]/ && t !~ /^\//) {
        if (!(f in known)) known[f] = index(text, f) > 0
        named = known[f]
        if ((named || f in target) && h !~ /([$]|[$][{]|>[ \t]*["]?[^ \t\n;&|]*)$/ &&
          (short && (h ~ /(^|[ \t])["]?[.~\/][^ \t]*$/ || h !~ /[ \t]/) || starts_next(h, f, named && f !~ /\.py$/))) return 1
      }
      h = h f
    }
  }
  return 0
}
function runs_unknown(t,    at, last, opt) {
  gsub(/(ba|z)?sh[ \t]+-n[ \t]+[^-+ \t\n][^ \t\n;&|]*/, "", t)
  gsub(/node[ \t]+--check[ \t]+[^- \t\n][^ \t\n;&|]*/, "", t)
  at = at_start()
  opt = "([ \t]+[-+][A-Za-z]*[oO][ \t]+[^ \t\n]+|[ \t]+[-+][^ \t\n<]*)*([ \t]+|[ \t]*<[ \t]*)"
  last = "[\"]?[^ \t\n;&|\"]*[$*?\140[{][^ \t\n;&|\"/]*([ \t\n;&|)\"]|$)"
  return t ~ ("(^|[^A-Za-z0-9_.-])(ba|z|da|k|mk|a|ya|po|fi|c|tc)?sh" opt last) ||
    t ~ ("(^|[;&|({/ \t\n])([.]|source|python[0-9.]*|node|bun|perl|ruby)" opt last) ||
    t ~ (at last) || t ~ (at "[\"]?[$\140]") ||
    t ~ (at "([^ \t\n;&|]*/)?(eval|xargs|parallel|make|just|run-parts)([^A-Za-z0-9_.-]|$)") ||
    t ~ (at "(mv|cp|ln|cat|install|rsync)[ \t][^\n;&|]*[*?[]") ||
    t ~ /[ \t]-(exec|ok)(dir)?[ \t]/ ||
    t ~ /[|]&?[ \t]*((sudo|env|command|exec|nohup|time|ssh)[ \t][^|;&\n]*)?([^ \t|;&]*[\/])?((ba|z|da|k|mk|a|ya|po|fi|c|tc)?sh|python[0-9.]*|node|perl|ruby)[ \t]*([-<>;&|)}"\n]|[\/]dev|$)/
}
function loaded_by_name(f, t) {
  if (!sub(/[.](py|js|mjs|cjs|ts)$/, "", f)) return 0
  return t ~ ("(python[0-9.]*[ \t]([^\n;&|]*[ \t])?-[A-Za-z]*m[ \t]*[\"\047]?|(^|[^A-Za-z0-9_])(import|from|require)[^A-Za-z0-9_\n]([^\n;]*[^A-Za-z0-9_\n])?)([A-Za-z0-9_]+[.])*" f "([^A-Za-z0-9_-]|$)")
}
function runs_by_itself(f, whole, t) {
  if (f !~ /[.]/ || whole ~ /(^|[\/"])[.][A-Za-z]/ || f ~ /^(package[.]json|conftest[.]py|setup[.]py|sitecustomize[.]py|__[a-z]+__[.]py)$/ || loaded_by_name(f, t)) return 1
  return f !~ /[.](md|txt|json|jsonl|diff|patch|html|csv|log)$/ && t ~ /(^|[;&|(){}! \t\n])(npm|npx|pnpm|yarn|bun|deno|pytest|unittest|cargo|go|docker|podman|just|bats|vitest)[ \t]/
}
function can_start(t) {
  return t ~ /__|subprocess|pexpect|popen|Popen|system[ \t]*\(|from[ \t]+os|import[ \t]+os[ \t]+as|os[ \t]*\.[ \t]*(system|popen|exec|spawn|posix|kill|fork|startfile|remove|unlink|rmdir|removedirs)|exec[ \t]*\(|eval[ \t]*\(|compile[ \t]*\(|importlib|import[ \t]+\*|pty|ctypes|shutil|rmtree|unlink|runpy|getattr|attrgetter|globals|locals|vars[ \t]*\(|builtins|multiprocessing|asyncio|pickle|marshal|signal|code[ \t]*\./
}
function base(f) { sub(/^.*\//, "", f); return f }
function only_looked_at(t) {
  gsub(/(ba|z)?sh[ \t]+-n([ \t]+[A-Za-z0-9_.\/~$}{"][A-Za-z0-9_.\/~$}{"-]*)+/, "", t)
  gsub(/node[ \t]+--check([ \t]+[A-Za-z0-9_.\/~$}{"][A-Za-z0-9_.\/~$}{"-]*)+/, "", t)
  gsub(/(chmod[ \t]+[+]x|shellcheck|git[ \t]+add)([ \t]+[A-Za-z0-9_.\/~$}{"-]+)+/, "", t)
  gsub(/[ \t](-[a-z]*F|--body-file|--title-file)[ \t]+[A-Za-z0-9_.\/~$}{"][A-Za-z0-9_.\/~$}{"-]*/, "", t)
  return t
}
function count(t, w,    n, p) {
  n = 0
  while ((p = index(t, w)) > 0) { n++; t = substr(t, p + length(w)) }
  return n
}
function grouped(t,    a, b) {
  gsub(/#[^\n]*/, "", t)
  a = gsub(/(^|[;&|({ \t\n])(if|for|while|until|case|select)([ \t\n]|$)/, "&", t)
  b = gsub(/(^|[;&|({ \t\n])(fi|done|esac)([; \t\n&|)]|$)/, "&", t)
  return a != b || gsub(/\{/, "", t) != gsub(/\}/, "", t)
}
function scan(s,    i, n, c, top, tag, dash, quoted, e) {
  n = length(s)
  for (i = 1; i <= n && !lost; i++) {
    c = substr(s, i, 1); top = substr(stack, length(stack), 1)
    if (top == "S") { if (c == "\047") stack = substr(stack, 1, length(stack) - 1); continue }
    if (c == "\\") { i++; continue }
    if (c == "\140") { lost = 1; break }
    if (c == "\"") { if (top == "D") stack = substr(stack, 1, length(stack) - 1); else stack = stack "D"; continue }
    if (c == "$" && substr(s, i + 1, 1) == "(") { stack = stack "P"; i++; continue }
    if (c == "$" && substr(s, i + 1, 1) == "{") { stack = stack "B"; i++; continue }
    if (top == "B") { if (c == "}") stack = substr(stack, 1, length(stack) - 1); else if (c == "\047") lost = 1; continue }
    if (top == "D") continue
    if (c == "\047") { if (substr(s, i - 1, 1) == "$") lost = 1; else stack = stack "S"; continue }
    if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t;&|(]/)) break
    if (c == "(") { stack = stack "P"; continue }
    if (c == ")") { if (top == "P") stack = substr(stack, 1, length(stack) - 1); else lost = 1; continue }
    if (substr(s, i, 3) == "<<<") { i += 2; continue }
    if (substr(s, i, 2) == "<<") {
      i += 2; dash = 0
      if (substr(s, i, 1) == "-") { dash = 1; i++ }
      while (substr(s, i, 1) ~ /[ \t]/) i++
      e = substr(s, i); quoted = 0
      if (match(e, q("^(@[A-Za-z_][A-Za-z0-9_]*@|\"[A-Za-z_][A-Za-z0-9_]*\")"))) quoted = 1
      else if (!match(e, /^[A-Za-z_][A-Za-z0-9_]*/)) { lost = 1; break }
      tag = substr(e, 1, RLENGTH); i += RLENGTH - 1
      if (substr(s, i + 1, 1) !~ /^[ \t;&|)<>]?$/) { lost = 1; break }
      gsub(/["\047]/, "", tag)
      np++; ptag[np] = tag; pdash[np] = dash; pquoted[np] = quoted
    }
  }
  if (!lost && substr(s, n, 1) == "\\" && stack == "" && s ~ /(^|[^\\])(\\\\)*\\$/) joined = 1; else joined = 0
}
BEGIN {
  while ((getline l) > 0) line[++rows] = l
  stack = ""; nb = 0; kept = ""
  w = q("^(.*(;|&&|\\|\\||&)[ \t]*|[ \t]*)cat[ \t]*(>>?[ \t]*(\"[^\"\140\\\\]*\"|[A-Za-z0-9_./~$}{-]+)[ \t]*<<-?[ \t]*[@\"][A-Za-z0-9_]+[@\"]|<<-?[ \t]*[@\"][A-Za-z0-9_]+[@\"][ \t]*>>?[ \t]*(\"[^\"\140\\\\]*\"|[A-Za-z0-9_./~$}{-]+))[ \t]*$")
  y = q("^(.*(;|&&|\\|\\||&)[ \t]*|[ \t]*)python[0-9.]*([ \t]+-[IBEsu]+)*[ \t]+-?[ \t]*<<-?[ \t]*[@\"][A-Za-z0-9_]+[@\"][ \t]*$")
  for (r = 1; r <= rows; r++) {
    open = stack; was = joined; np = 0
    scan(line[r]); kept = kept line[r] "\n"
    part[++np0] = line[r]; kind[np0] = "k"
    for (p = 1; p <= np; p++) {
      body = ""; closed = 0
      for (r++; r <= rows; r++) {
        t = line[r]; if (pdash[p]) sub(/^\t+/, "", t)
        if (t == ptag[p]) { closed = 1; break }
        body = body line[r] "\n"
      }
      if (!closed) { lost = 1; r = rows }
      o = part[np0]; k = "b"
      if (!lost && !was && np == 1 && pquoted[p] && open == "" && stack == "") {
        if (o ~ w) k = "w"; else if (o ~ y) k = "y"
      }
      nb++; part[++np0] = body; kind[np0] = k; opener[np0] = o
      if (k == "w") {
        f = o; sub(/^.*cat[ \t]*(<<-?[ \t]*[^ \t]+[ \t]*)?>>?[ \t]*/, "", f); sub(/[ \t]*<<.*$/, "", f); gsub(/["\t ]/, "", f); whole[np0] = f; name[np0] = base(f)
      }
      if (k == "y") early[np0] = grouped(kept)
      if (closed) { part[++np0] = line[r]; kind[np0] = "k"; kept = kept line[r] "\n" }
    }
  }
  if (lost) for (i = 1; i <= np0; i++) if (kind[i] != "k") kind[i] = "b"
  unknown = runs_unknown(kept)
  for (i = 1; i <= np0; i++) {
    if (kind[i] != "w" && kind[i] != "y") continue
    others = kept
    for (j = 1; j <= np0; j++) if (j != i && kind[j] != "k") others = others part[j]
    if (kind[i] == "w") {
      f = name[i]
      if (f == "" || f ~ /[^A-Za-z0-9_.-]/ || f !~ /[A-Za-z0-9]/ || unknown || runs_by_itself(f, whole[i], others)) continue
      others = only_looked_at(others); n = count(others, f)
      if (n == 1) cut[i] = 1
      else if (mode == "all" && f ~ /\.py$/ && !can_start(part[i]) && !grouped(kept)) {
        t = others; g = f; gsub(/\./, "\\.", g)
        m = gsub("(^|[;&|({ \t\n])python[0-9.]*([ \t]+-[IBEsu]+)*[ \t]+([A-Za-z0-9_./~$}{-]*/)?" g "([ \t;\n]|$)", "&", t)
        if (m == n - 1) cut[i] = 2
      }
    } else if (mode == "all" && !early[i] && !can_start(part[i]) && !unknown) cut[i] = 2
  }
  for (i = 1; i <= np0; i++) if (cut[i] == 2) {
    others = kept
    for (j = 1; j <= np0; j++) if (j != i && !cut[j] && (kind[j] == "w" && name[j] ~ /^[^.]*$|[.](ba|z)?sh$/ || kind[j] == "b" && opener[j] !~ /python/)) others = others part[j]
    gsub(/#![^\n]*/, "", others); others = only_looked_at(others)
    filled = others; gsub(/cat[ \t]*(<<-?[ \t]*[^ \t\n]+[ \t]*)?>>?[ \t]*[^ \t\n]+/, "", filled)
    note_targets(filled)
    if (starts_a_file(others, part[i])) cut[i] = 0
  }
  out = ""; some = 0
  for (i = 1; i <= np0; i++) {
    if (cut[i]) { some = 1; continue }
    if (kind[i] == "k") out = out part[i] "\n"; else out = out part[i]
  }
  if (!some) exit 3
  printf "%s", out
}'
guard_drop_text() {
    local kept
    GU_NO_TEXT=''
    case "$1" in *'<<'*) ;; *) GU_NO_TEXT=$1; return 0 ;; esac
    if kept=$(printf '%s\n' "$1" | LC_ALL=C awk -v mode="$2" "$_GU_TEXT_AWK" 2>/dev/null); then
        GU_NO_TEXT=$kept
    fi
    : "${GU_NO_TEXT:=$1}"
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
