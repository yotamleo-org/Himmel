# shellcheck shell=bash
# shellcheck disable=SC2034,SC2016 # the verbatim block: HTARGETS, PR_TOKFAIL and hit are used in the guard only; CMDPOS_REF_RE matches a literal $
# git-env-ok: the word git appears only as a parsed command word; this file runs no git
# lib-cmdpos-clean.sh - the command-position predicate of guard-pr-check-literal.sh,
# shared with the guards that source it (block-chokepoint-env-prefix.sh,
# block-tail-pipe-on-gates.sh). Sourced, never run.
#
# cmdpos_clean_for <names-fn> <command> is true when no segment of <command>
# executes a script but the himmel-gate dispatcher by its anchored spelling:
# every command word is a reader (alone or after `timeout <duration>`), an
# inert sed, a pathspec-only git, echo, printf without -v, cd, or `bash
# "$HIMMEL_REPO/scripts/handover/chief-kit/himmel-gate.sh"`, with no VAR= word,
# substitution but a <(…) a reader reads, $'…', comment or write redirect. A guard whose rule is about how a script is EXECUTED (a seam var
# beside it, its rc piped away) has nothing to judge in such a command, so a
# mention in a commit message, grep, sed -n or quoted heredoc body is not one.
#
# The definitions from TARGETS through cmdpos_clean are guard-pr-check-literal.sh's own code, byte
# for byte: that hook is self-contained and integrity-pinned, so it keeps its
# copy and sources nothing, and test-cmdpos-clean.sh fails when a definition
# here drifts from its same-named one there. Edit there first, then copy.
#
# Relief only: a caller that cannot source this file, or gets false, runs its
# full scan unchanged. bash 3.2-compatible.

_cp_dir=${BASH_SOURCE[0]%/*}
[ "$_cp_dir" != "${BASH_SOURCE[0]}" ] || _cp_dir=.
if [ "$(type -t st_tokenize)" != function ]; then
    # shellcheck source=lib/shell-tokenize.sh
    { [ -r "$_cp_dir/lib/shell-tokenize.sh" ] && . "$_cp_dir/lib/shell-tokenize.sh"; } 2>/dev/null || return 1
fi

TARGETS='clear-review-marker.sh cr-scores.sh
doc-freshness-advisory.sh docs-audit-panel.sh impacted-suites.sh known-findings.sh
ledger-append.sh orphan-check.sh panel-first-pass.sh pr-check-context.sh
pr-check-env.sh review-round.sh write-verdicts.sh'
HTARGETS='scripts/handover/merge-on-green.sh scripts/handover/merge-fork-pr.sh
scripts/handover/console-kit/go.sh scripts/handover/chief-kit/go.sh
scripts/handover/console-kit/himmel-gate.sh scripts/handover/chief-kit/himmel-gate.sh
scripts/handover/console-kit/write-verdict.sh scripts/handover/chief-kit/write-verdict.sh
scripts/handover/console-kit/chief-wait.sh scripts/handover/chief-kit/chief-wait.sh'
PR_READERS=' grep egrep fgrep cat head tail wc ls cut tr uniq nl jq '
PR_GIT_UNSAFE=0 PR_TOKFAIL=0 PR_GIT_EXEC=0
GATE_REL=scripts/handover/console-kit/himmel-gate.sh
GATE_REL_NEW=scripts/handover/chief-kit/himmel-gate.sh
CMDPOS_REF_RE='^(.*)\$(\{[A-Za-z_][A-Za-z0-9_]*\}|[A-Za-z_][A-Za-z0-9_]*)(.*)$'
_c_unquote() { local LC_ALL=C; REPLY=${1//[\'\"\\]/}; }
_c_join_continuations() { local LC_ALL=C; REPLY=${1//$'\\\n'/}; }
names_target() {
    local t rc=1 pc=$1
    shopt -s nocasematch
    pc=${pc//pr-check-literal.sh/}
    pc=${pc//pr-check.md/}
    case "$pc" in *pr-check*) rc=0 ;; esac
    for t in $TARGETS; do
        case "$1" in *[cC][rR]/"${t%.sh}"*) rc=0 ;; esac
    done
    case "$1" in *[hH]andover/merge-on-green*) rc=0 ;; esac
    case "$1" in *[hH]andover/merge-fork-pr*) rc=0 ;; esac
    case "$1" in *[cC]onsole-kit/go*) rc=0 ;; esac
    case "$1" in *[cC]onsole-kit/himmel-gate*) rc=0 ;; esac
    case "$1" in *[cC]onsole-kit/write-verdict*) rc=0 ;; esac
    case "$1" in *[cC]onsole-kit/console-wait*) rc=0 ;; esac
    case "$1" in *[cC]onsole-kit/chief-wait*) rc=0 ;; esac
    case "$1" in *[cC]hief-kit/go*) rc=0 ;; esac
    case "$1" in *[cC]hief-kit/himmel-gate*) rc=0 ;; esac
    case "$1" in *[cC]hief-kit/write-verdict*) rc=0 ;; esac
    case "$1" in *[cC]hief-kit/console-wait*) rc=0 ;; esac
    case "$1" in *[cC]hief-kit/chief-wait*) rc=0 ;; esac
    shopt -u nocasematch
    return "$rc"
}
short_cluster_has_O() {
    local c ch vals=mbBDcFCtsXuSo
    case "$1" in --* | -) return 1 ;; -*) ;; *) return 1 ;; esac
    case "$2" in
        '*' | diff | log | show) case "$1" in *O*) return 0 ;; esac; return 1 ;;
        grep) vals=efABCm ;;
    esac
    c=${1#-}
    while [ -n "$c" ]; do
        ch=${c:0:1}; c=${c:1}
        [ "$ch" = O ] && return 0
        case "$vals" in *"$ch"*) return 1 ;; esac
    done
    return 1
}
st_procsub_only() {
    local s=0 h k w n=0
    [ "$ST_SUBST$ST_HEREDOC" = 10 ] || return 1
    while [ "$s" -lt "$ST_NSEG" ]; do
        # shellcheck disable=SC2016 # the tokenizer's literal operator words
        case "${ST_SEP[s]}" in
            '<(')
                [ "${ST_SEP[s + 1]:-}" = ')' ] || return 1
                h=$s
                while [ "$h" -ge 2 ] && [ "${ST_SEP[h - 1]}" = ')' ]; do h=$((h - 2)); done
                k=0 w=-1
                while [ "$k" -lt "$ST_N" ]; do
                    if [ "${ST_S[k]}" = "$h" ] && [ -z "${ST_RO[k]}" ]; then w=$k; break; fi
                    k=$((k + 1))
                done
                [ "$w" -ge 0 ] && [ "${ST_Q[w]}${ST_X[w]}${ST_G[w]}${ST_A[w]}" = 0000 ] || return 1
                case "$PR_READERS" in *" ${ST_W[w]} "*) ;; *) return 1 ;; esac
                n=$((n + 1)) ;;
            ')') [ "$s" -ge 1 ] && [ "${ST_SEP[s - 1]}" = '<(' ] || return 1 ;;
            '$(' | '`' | '>(' | '(') return 1 ;;
        esac
        s=$((s + 1))
    done
    [ "$n" -gt 0 ]
}
git_mentions_only() {
    local j=$(( $1 + 1 )) sg=${ST_S[$1]} w sub='' cached=0 dir=0 paths=0 xp=0 bad=0 xk nsub=0 es
    local bsub='' bnext=0 rsub=0 xc xch
    while [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ]; do
        w=${ST_W[j]}
        if [ -n "${ST_RO[j]}" ]; then j=$((j + 1)); continue; fi
        if [ "${ST_X[j]}${ST_G[j]}" != 00 ]; then
            if [ "$paths" != 1 ]; then
                case "$w" in -* | '{'* | '$'* | '*'* | '?'* | '['* | '~'* | *'$'*) PR_GIT_UNSAFE=1 ;; esac
            fi
            if [ -z "$sub" ]; then sub='*'; dir=0; fi
            if [ "$sub" = '*' ] && [ "$nsub" = 0 ] && [ "$paths" != 1 ]; then PR_GIT_UNSAFE=1; PR_GIT_EXEC=1; fi
            case "$bsub" in
                bisect) [ "$bnext" = 0 ] || { bnext=0; PR_GIT_EXEC=1; PR_GIT_UNSAFE=1; } ;;
            esac
            if [ "$rsub" = 1 ]; then
                case "$w" in
                    -* | '{'* | '$'* | '*'* | '?'* | '['* | '~'* | *'$'*) PR_GIT_EXEC=1; PR_GIT_UNSAFE=1 ;;
                esac
            fi
            xp=1; j=$((j + 1)); continue
        fi
        if [ "$paths" = 1 ]; then j=$((j + 1)); continue; fi
        es=$sub
        if [ -z "$sub" ] && [ "$nsub" = 0 ]; then es='*'; fi
        case "$w" in
            --oneline | --extended | --extended-regexp) ;;
            -c* | --config* | --exec* | --ex | --exe | --ex=* | --exe=* | \
                --upload* | --receive* | ext::* | \
                --o* | --ext*) PR_GIT_UNSAFE=1; bad=1 ;;
            *) if short_cluster_has_O "$w" "$es"; then PR_GIT_UNSAFE=1; bad=1; fi ;;
        esac
        case "$w" in
            --oneline | --on* | --output-indicator-* | --extended | --extended-regexp) ;;
            --exec* | --ex | --exe | --ex=* | --exe=* | \
                --upload* | --receive* | ext::* | --ext* | --op* | \
                --ou | --out | --outp | --outpu | --output | \
                --ou=* | --out=* | --outp=* | --outpu=* | --output=*) PR_GIT_EXEC=1 ;;
            -c* | --config*)
                if [ -n "$sub" ] && [ "${w#--}" = "$w" ]; then
                    if short_cluster_has_O "$w" "$es"; then
                        case "$sub" in diff | log | show) ;; *) PR_GIT_EXEC=1 ;; esac
                    fi
                else
                    case "$w" in
                        -c | --config-env) xk=${ST_W[j + 1]:-}; xk=${xk%%=*} ;;
                        --config-env=*) xk=${w#--config-env=}; xk=${xk%%=*} ;;
                        -c*) xk=${w#-c}; xk=${xk%%=*} ;;
                        *) xk=$w ;;
                    esac
                    xk=$(printf '%s' "$xk" | tr '[:upper:]' '[:lower:]')
                    case "$xk" in
                        *pager* | *alias.* | *filter.* | *textconv* | *fsmonitor* | *sshcommand* | *.command* | *external*) PR_GIT_EXEC=1 ;;
                    esac
                fi ;;
            -*) if short_cluster_has_O "$w" "$es"; then
                    case "$sub" in diff | log | show) ;; *) PR_GIT_EXEC=1 ;; esac
                fi ;;
        esac
        case "$bsub" in
            bisect) [ "$bnext" = 0 ] || {
                    bnext=0
                    [ "$w" != run ] || { PR_GIT_EXEC=1; PR_GIT_UNSAFE=1; }
                } ;;
        esac
        if [ "$rsub" = 1 ]; then
            case "$w" in
                --*) ;;
                -?*) xc=${w#-}
                    while [ -n "$xc" ]; do
                        xch=${xc:0:1}; xc=${xc:1}
                        case "$xch" in
                            x) PR_GIT_EXEC=1; PR_GIT_UNSAFE=1; break ;;
                            s|X|C|S|r) break ;;
                        esac
                    done ;;
            esac
        fi
        if [ "$sub" = '*' ]; then
            case "$w" in
                bisect) bsub=bisect; bnext=1 ;;
                rebase) rsub=1 ;;
                -*) ;;
                *) rsub=1; bsub=bisect; bnext=1 ;;
            esac
        fi
        if [ "$dir" = 1 ]; then
            dir=0
            [ "${ST_Q[j]}" = 0 ] || sub='*'
        elif [ -z "$sub" ]; then
            [ "${ST_Q[j]}" = 0 ] || bad=1
            case "$w" in
                -C) dir=1 ;;
                -c | --git-dir | --work-tree | --namespace | --super-prefix | \
                    --config-env | --attr-source) bad=1; dir=1 ;;
                --git-dir=* | --work-tree=* | --namespace=* | --super-prefix=* | \
                    --config-env=* | --attr-source=* | -C* | -c*) bad=1 ;;
                --no-pager) ;;
                grep|log|show|diff|add|restore|rm) sub=$w ;;
                -*) bad=1; [ "$nsub" = 1 ] || sub='*' ;;
                am | apply | archive | bisect | blame | branch | bundle | \
                    checkout | cherry-pick | clean | clone | commit | config | \
                    describe | fetch | format-patch | gc | init | \
                    ls-files | ls-tree | merge | mv | notes | pull | push | rebase | \
                    reflog | remote | reset | rev-list | rev-parse | revert | \
                    shortlog | stash | status | tag | worktree)
                    bad=1; nsub=1
                    case "$w" in bisect) bsub=bisect; bnext=1 ;; rebase) rsub=1 ;; esac ;;
                *) bad=1
                    if [ "$nsub" = 0 ]; then rsub=1; bsub=bisect; bnext=1; fi
                    [ "$nsub" = 1 ] || sub='*' ;;
            esac
            [ "${ST_Q[j]}" = 0 ] || sub='*'
        elif [ "$w" = -- ]; then
            if ! [[ ${ST_W[j - 1]} =~ ^-[0-9]+$ ]]; then
                case "${ST_W[j - 1]}" in
                    --cached|--staged|--oneline|--name-only|--name-status|--follow|--*=*|-n|-p|-A|-a|-u|-w|--stat) ;;
                    -*) PR_GIT_UNSAFE=1; bad=1 ;;
                esac
            fi
            paths=1
        elif [ "$w" = --cached ]; then
            cached=1
        fi
        j=$((j + 1))
    done
    [ "$bad" = 0 ] && [ "$xp" = 0 ] && [ -n "$sub" ] && [ "$dir" = 0 ] || return 1
    [ "$sub" != rm ] || [ "$cached" = 1 ]
}
edword_names() {
    local uw
    _c_join_continuations "$1"
    _c_unquote "$REPLY"
    uw=$REPLY
    case "$uw" in
        *.sh* | *scripts/* | *cr/* | *handover/*) names_target "$uw" ;;
        *) return 1 ;;
    esac
}
cmdpos_git() {
    local unsafe=$PR_GIT_UNSAFE gexec=$PR_GIT_EXEC j=$1 rc=0
    PR_GIT_UNSAFE=0 PR_GIT_EXEC=0
    if ! git_mentions_only "$1"; then
        [ "$PR_GIT_UNSAFE$PR_GIT_EXEC" = 00 ] || rc=1
        while [ "$rc" = 0 ] && [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "${ST_S[$1]}" ]; do
            ! edword_names "${ST_W[j]}" || rc=1
            j=$((j + 1))
        done
    fi
    PR_GIT_UNSAFE=$unsafe PR_GIT_EXEC=$gexec
    return "$rc"
}
cmdpos_clean() {
    local k j sg=-1 cw=-1 kind='' dk=-1 gates=0 gseg=-1 w t raw hit gold=0 gnew=0
    # shellcheck disable=SC2016 # the literal anchored spellings, never expanded
    local s1="\"\$HIMMEL_REPO/$GATE_REL\"" s2="\"\${HIMMEL_REPO}/$GATE_REL\""
    # shellcheck disable=SC2016 # as above
    local s3="\"\$HIMMEL_REPO/$GATE_REL_NEW\"" s4="\"\${HIMMEL_REPO}/$GATE_REL_NEW\""
    st_tokenize "$cmd" || return 1
    [ "$ST_ANSIC$ST_COMMENT" = 00 ] || return 1
    [ "$ST_SUBST" = 0 ] || st_procsub_only || return 1
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        [ "${ST_A[k]}" = 0 ] || return 1
        if [ "${ST_S[k]}" != "$sg" ]; then
            sg=${ST_S[k]}; cw=-1; kind=''
            if [ "$ST_SUBST" = 1 ] && [ "$sg" -gt 0 ] && [ "${ST_SEP[sg - 1]}" = ')' ]; then cw=$k; fi
        fi
        w=${ST_W[k]}
        case "${ST_RO[k]}" in
            *'>&') case "$w" in *[!0-9-]* | '') return 1 ;; esac ;;
            *'>' | *'>|') [ "$w" = /dev/null ] || return 1 ;;
        esac
        case "$kind" in
            strict) [ "${ST_X[k]}${ST_G[k]}" = 00 ] || return 1 ;;
            printf) case "$w" in -v*) return 1 ;; esac ;;
        esac
        if [ "${ST_X[k]}" = 1 ] && [ "$k" != "$dk" ]; then
            t=$w
            while [[ $t =~ $CMDPOS_REF_RE ]]; do t="${BASH_REMATCH[1]}${BASH_REMATCH[3]}"; done
            case "$t" in *'$'*) return 1 ;; esac
        fi
        if [ -z "${ST_RO[k]}" ] && [ "$cw" -lt 0 ]; then
            cw=$k
            [ "${ST_Q[k]}${ST_X[k]}${ST_G[k]}" = 000 ] || return 1
            case "$w" in
                bash)
                    [ "$ST_SUBST" = 0 ] || return 1
                    j=$((k + 1))
                    while [ "$j" -lt "$ST_N" ] && [ -n "${ST_RO[j]}" ]; do j=$((j + 1)); done
                    [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ] || return 1
                    [ "${ST_Q[j]}${ST_X[j]}${ST_G[j]}" = 110 ] || return 1
                    # shellcheck disable=SC2016 # literal text, never expanded
                    case "${ST_W[j]}" in
                        '$HIMMEL_REPO/'"$GATE_REL" | '${HIMMEL_REPO}/'"$GATE_REL") gold=1 ;;
                        '$HIMMEL_REPO/'"$GATE_REL_NEW" | '${HIMMEL_REPO}/'"$GATE_REL_NEW") gnew=1 ;;
                        *) return 1 ;;
                    esac
                    if [ "${ST_SEP[sg]}" = '|' ]; then
                        [ "$((j + 3))" -le "$ST_N" ] && [ "${ST_S[j + 2]}" = "$sg" ] || return 1
                        [ "$((j + 3))" = "$ST_N" ] || [ "${ST_S[j + 3]}" != "$sg" ] || return 1
                        case "${ST_W[j + 2]}" in --help | -h) ;; *) return 1 ;; esac
                        case "${ST_RO[j + 1]}${ST_RO[j + 2]}" in '') ;; *) return 1 ;; esac
                    fi
                    [ "$gseg" -ge 0 ] || gseg=$sg
                    dk=$j
                    gates=$((gates + 1))
                    ;;
                sed) st_sed_args "$k" 0 || return 1 ;;
                git | /usr/bin/git) cmdpos_git "$k" || return 1; kind=strict ;;
                printf) kind='printf' ;;
                timeout)
                    j=$((k + 2))
                    [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ] || return 1
                    [ "${ST_Q[k + 1]}${ST_X[k + 1]}${ST_G[k + 1]}${ST_RO[k + 1]}" = 000 ] || return 1
                    [[ ${ST_W[k + 1]} =~ ^[0-9]+([.][0-9]+)?[smhd]?$ ]] || return 1
                    [ "${ST_Q[j]}${ST_X[j]}${ST_G[j]}${ST_RO[j]}" = 000 ] || return 1
                    case "$PR_READERS" in *" ${ST_W[j]} "*) ;; *) return 1 ;; esac
                    ;;
                echo | cd) ;;
                *) case "$PR_READERS" in *" $w "*) ;; *) return 1 ;; esac ;;
            esac
        fi
        k=$((k + 1))
    done
    [ "$gates" -gt 0 ] || return 0
    k=$gseg
    while [ "$k" -lt "$ST_NSEG" ]; do
        case "${ST_SEP[k]}" in '' | '&&' | '|') ;; *) return 1 ;; esac
        k=$((k + 1))
    done
    case "${HIMMEL_REPO:-}" in /*) ;; *) return 1 ;; esac
    [ "$gold" = 0 ] || [ -f "$HIMMEL_REPO/$GATE_REL" ] || return 1
    [ "$gnew" = 0 ] || [ -f "$HIMMEL_REPO/$GATE_REL_NEW" ] || return 1
    raw=$cmd
    k=0
    while :; do
        case "$raw" in
            *"$s1"*) raw=${raw/"$s1"/ } ;;
            *"$s2"*) raw=${raw/"$s2"/ } ;;
            *"$s3"*) raw=${raw/"$s3"/ } ;;
            *"$s4"*) raw=${raw/"$s4"/ } ;;
            *) break ;;
        esac
        k=$((k + 1))
    done
    [ "$k" = "$gates" ] || return 1
    case "$raw" in *HIMMEL_REPO*) return 1 ;; esac
    return 0
}

CP_GITRO=' status log diff show grep ls-files ls-tree rev-parse rev-list blame
cat-file describe shortlog merge-base name-rev for-each-ref show-ref diff-tree
diff-files diff-index count-objects check-ignore '
cp_git_readonly() {
    local j=$(( $1 + 1 )) w n o sub=''
    while [ "$j" -lt "$2" ]; do
        if [ -n "${ST_RO[j]}" ]; then j=$((j + 1)); continue; fi
        w=${ST_W[j]}
        [ "${ST_X[j]}${ST_G[j]}" = 00 ] || return 1
        if [ -z "$sub" ]; then
            [ "${ST_Q[j]}" = 0 ] || return 1
            case "$w" in
                -C) [ "$((j + 1))" -lt "$2" ] && [ "${ST_X[j + 1]}${ST_G[j + 1]}" = 00 ] || return 1
                    j=$((j + 1)) ;;
                --no-pager | -P) ;;
                -*) return 1 ;;
                *) case "$CP_GITRO" in *[[:space:]]"$w"[[:space:]]*) sub=$w ;; *) return 1 ;; esac ;;
            esac
        else
            ! short_cluster_has_O "$w" "$sub" || return 1
            case "$w" in
                -x | -O* | --open-files-in-pager* | --exec* | --extcmd* | \
                    --upload-pack* | --receive-pack* | --output*) return 1 ;;
                --?*) n=${w#--}; n=${n%%=*}
                    for o in open-files-in-pager exec extcmd upload-pack receive-pack output ext-diff textconv filters; do
                        case "$o" in "$n"*) return 1 ;; esac
                    done ;;
            esac
        fi
        j=$((j + 1))
    done
    [ -n "$sub" ]
}

cmdpos_clean_for() {
    local cmd=$2 k ek cw w fmt rc=0 unsafe=$PR_GIT_UNSAFE gexec=$PR_GIT_EXEC nof=0
    local pn_re="%[-+ #0-9.*'hlLjzt]*n" pp='%%'
    case $- in *f*) ;; *) nof=1; set -f ;; esac
    case $cmd in *'<<'*\\$'\n'* | *\\$'\n'*'<<'*) rc=1 ;; esac
    [ "$rc" = 1 ] || cmdpos_clean || rc=1
    k=0
    while [ "$rc" = 0 ] && [ "$k" -lt "$ST_N" ]; do
        case "${ST_RO[k]}${ST_Q[k]}" in
            *'<<<'?) ;;
            *'<<0' | *'<<-0')
                w=${cmd#*'<<'}
                case ${w#*$'\n'} in *'$'*) rc=1 ;; esac ;;
        esac
        k=$((k + 1))
    done
    k=0
    while [ "$rc" = 0 ] && [ "$k" -lt "$ST_N" ]; do
        ek=$k cw=-1
        while [ "$ek" -lt "$ST_N" ] && [ "${ST_S[ek]}" = "${ST_S[k]}" ]; do
            [ "$cw" -ge 0 ] || [ -n "${ST_RO[ek]}" ] || cw=$ek
            ek=$((ek + 1))
        done
        if [ "$cw" -ge 0 ]; then
            case "${ST_W[cw]}" in
                git | /usr/bin/git)
                    if [ "${ST_W[cw + 1]:-}${ST_Q[cw + 1]:-1}" != commit0 ] \
                        && ! git_mentions_only "$cw"; then
                        cp_git_readonly "$cw" "$ek" || rc=1
                        w=$((cw + 1))
                        while [ "$w" -lt "$ek" ]; do
                            ! "$1" "${ST_W[w]}" || rc=1
                            w=$((w + 1))
                        done
                    fi ;;
                printf)
                    w=$((cw + 1)) fmt=0
                    while [ "$w" -lt "$ek" ]; do
                        [ "$fmt" = 1 ] || [ "${ST_X[w]}${ST_G[w]}" = 00 ] || rc=1
                        [[ ! ${ST_W[w]//"$pp"/} =~ $pn_re ]] || rc=1
                        case "$fmt${ST_W[w]}" in 0-?*) ;; 0*) fmt=1 ;; esac
                        w=$((w + 1))
                    done ;;
                sed)
                    w=$((cw + 1))
                    while [ "$w" -lt "$ek" ] && [ "${ST_W[w]}${ST_Q[w]}" != --0 ]; do
                        if [ -z "${ST_RO[w]}" ] && [ "${ST_X[w]}${ST_G[w]}" != 00 ]; then
                            case "${ST_W[w]}" in -* | '{'* | '$'* | '*'* | '?'* | '['* | '~'* | *'$'*) rc=1 ;; esac
                        fi
                        w=$((w + 1))
                    done ;;
            esac
        fi
        k=$ek
    done
    PR_GIT_UNSAFE=$unsafe PR_GIT_EXEC=$gexec
    [ "$nof" = 0 ] || set +f
    return "$rc"
}
