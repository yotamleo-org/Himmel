#!/usr/bin/env bash
# PreToolUse Bash guard for /pr-check's bare scripts/cr literals.
#
# The settings allow-list holds the exact literals
#
#     bash scripts/cr/pr-check-context.sh
#     bash scripts/cr/pr-check-env.sh CR_CLAUDE_AGENTS
#
# for every worker profile (`gateAllow` in scripts/lanes/plugin-profiles.json).
# .claude/settings.json carries no `Bash(bash scripts/*)`
# prefix rule; scripts/cr/, scripts/guardrails/ and scripts/hooks/ get no
# prefix allow at all now, only the exact literals below - but an exact
# literal still matches TEXT, so it auto-runs whatever bytes currently sit at
# that relative path in the caller's cwd, branch copy included. The runbook
# twins permit a relative spelling only when three conditions hold:
#
#   1. the himmel lane - the cwd's git-common-dir is "$HIMMEL_REPO/.git";
#   2. the cwd is the worktree root - `git rev-parse --show-prefix` is empty
#      (from a subdirectory the relative path names a local file there);
#   3. the worktree's scripts/cr/, scripts/guardrails/lib.sh and
#      scripts/lib/load-dotenv.sh (every file either script runs or sources)
#      are byte- and mode-equal to the HIMMEL_REPO anchor's.
#
# The allow rules match TEXT, so a worker that skipped or misread the runbook
# check auto-ran the branch copy - and a branch that edits the script itself
# controls the bytes that run before the script's own hand-off to the anchor.
# This hook classifies a command by the SCRIPT it runs, not by its text: any
# command that runs pr-check-context.sh or pr-check-env.sh through a relative
# path, in any spelling, is held to the three conditions. All hold -> exit 0
# silently (the permission rules decide as before); any fails, or cannot be
# evaluated -> exit 2, naming the canonical anchored fence as the remedy. It
# never emits an allow decision of its own, so it can only narrow what the
# permission layer would do.
#
# SELF-CONTAINED BY DESIGN: this file sources and execs nothing from the
# checkout under review - no scripts/guardrails/lib.sh, no scripts/cr/*. Its
# own bytes are the project hook path run-hook-with-bash.js pins at session
# start (hook-integrity.js), and the one file it sources, ../lib/bash-ast.sh
# beside it, sits in a directory the same pin covers; everything else it
# consults is git's answer about the cwd, with the repo's fsmonitor switched
# off and no filter ever run.
#
# FAILURE DIRECTION: FAIL CLOSED (scripts/hooks/CLAUDE.md) - a security fence,
# and a MUST_RUN_CHAIN_MEMBERS entry in run-hook-with-bash.js, so a starved run
# denies too. Unreadable stdin denies every call, as block-git-stash.sh in the
# same chain already does. There is no bypass variable: the canonical fence is
# always available and is the remedy.
#
#
# The targets are EVERY gate-allowed scripts/cr script (the
# `Bash(bash scripts/cr/...` rows of .claude/settings.json and the worker
# profiles' gateAllow). The other thirteen are held to the same three
# conditions over a narrower set: the entry file itself and
# scripts/cr/anchor-handoff.sh. Each of them sources that hand-off as its first
# statement, so an entry byte-equal to the anchor's still carries the line, the
# hand-off it sources is the anchor's too, and the relative run execs the
# ANCHOR's copy before any other byte - every lib it loads after that is the
# anchor's. A branch that deletes the line or edits the hand-off differs, and
# denies.
#
# A command that runs no program but readers only names a gate path, however
# it spells it, so the command-position proofs (cmdpos_clean, then
# mention_only_wide) allow it before any text classification. Beyond the plain
# readers, mention_only_wide proves these shapes inert:
#   - sort with only -b -d -f -g -h -i -M -n -r -R -s -u -V -z -k -t (no -o and
#     no --compress-program, which writes or runs a program), and uniq with
#     -c -d -i -u -z and at most one operand (a second is an output file);
#   - find with no -exec, -execdir, -ok, -okdir, -delete or -fprint/-fls action
#     (the actions that run or write);
#   - gh pr|issue|run view|list|status|checks|diff without -w/--web (the browser
#     is the one program those reads start);
#   - the checksum printers (sha*sum, md5sum, b2sum, cksum), which only read.
# A command that binds a name (a for loop variable, a NAME= outside
# MW_BIND_RE) is never admitted there: zsh evaluates math (a $NAME[...] subscript, a printf numeric
# conversion or * width) that reads a bound value, and a substitution inside it
# runs. sort, uniq, find, gh, sed and git take literal words only, and printf a
# literal format whose conversions are %s, %b and %q.
set -uo pipefail
set -f

TARGETS='clear-review-marker.sh cr-scores.sh
doc-freshness-advisory.sh docs-audit-panel.sh impacted-suites.sh known-findings.sh
ledger-append.sh orphan-check.sh panel-first-pass.sh pr-check-context.sh
pr-check-env.sh review-round.sh write-verdicts.sh'
FULL_GUARDED='scripts/cr scripts/guardrails/lib.sh scripts/lib/load-dotenv.sh'
GUARDED=$FULL_GUARDED

HTARGETS='scripts/handover/merge-on-green.sh scripts/handover/merge-fork-pr.sh
scripts/handover/console-kit/go.sh scripts/handover/chief-kit/go.sh
scripts/handover/console-kit/himmel-gate.sh scripts/handover/chief-kit/himmel-gate.sh
scripts/handover/console-kit/write-verdict.sh scripts/handover/chief-kit/write-verdict.sh
scripts/handover/console-kit/chief-wait.sh scripts/handover/chief-kit/chief-wait.sh'
HFORWARDERS='scripts/handover/console-kit/console-wait.sh scripts/handover/chief-kit/console-wait.sh'
# shellcheck disable=SC2016 # printed verbatim as the remedy, never expanded
FENCE='if himmel_repo=$(printenv HIMMEL_REPO | grep .); then
    bash "$himmel_repo/scripts/cr/pr-check-context.sh"
else
    echo "pr-check: HIMMEL_REPO is unset or empty" >&2
    exit 2
fi'
# shellcheck disable=SC2016 # a regex, matched as text
FENCE_RE='^if himmel_repo=\$\(printenv HIMMEL_REPO \| grep \.\) ?;? then bash "\$himmel_repo/scripts/cr/pr-check-context\.sh" ?;? else echo "[^"$`\\]*" >&2 ?;? exit 2 ?;? fi ?;?$'

anchor_remedy_dir() {
    local a="${HIMMEL_REPO:-}" r
    while [ "${a%/}" != "$a" ]; do a="${a%/}"; done
    case "$a" in /*) ;; *) return 1 ;; esac
    [ -d "$a/.git" ] || return 1
    case "$a" in */../* | */..) return 2 ;; esac
    r=$(cd -P "$a" 2>/dev/null && pwd -P) || return 1 # swallow-ok: a failed cd is rc 1, no usable anchor
    case "$r" in
        *[!A-Za-z0-9._/+-]* | */.claude/worktrees/*) return 2 ;;
    esac
    printf '%s' "$r"
}
remedy_cmd() {
    local d rc=0
    d=$(anchor_remedy_dir) || rc=$?
    case "$rc" in
        0) echo "bash $d/$1 $2" ;;
        2)
            case "${3:-}" in
                no-exempt)
                    echo "(HIMMEL_REPO's path cannot be printed unquoted, so no allow rule matches an anchored path here; the chief merges)"
                    ;;
                *)
                    if [ -z "${3:-}" ]; then
                        echo "bash \"\$HIMMEL_REPO/$1\" <unquoted-args>"
                    fi
                    echo "(HIMMEL_REPO's path cannot be printed unquoted, so no allow rule matches an anchored path here; the exempt spelling has none either, so the classifier judges it)"
                    ;;
            esac
            ;;
        *)
            echo "(HIMMEL_REPO is unset, relative, or not a primary checkout - a worktree is not one - so no runnable line can be printed: export HIMMEL_REPO to himmel's primary checkout in your launching shell)"
            ;;
    esac
}

shown=""
flat=""
deny() {
    {
        echo "guard-pr-check-literal: DENIED - \`$shown\`: $1"
        echo "A relative spelling of a gate-allowed scripts/cr or scripts/handover/ writer is allowed"
        echo "only in a himmel checkout, at its worktree root, on a tree whose copy of what it runs"
        echo "equals the HIMMEL_REPO anchor's byte for byte and mode for mode (compared raw, so a CRLF"
        echo "checkout differs): scripts/cr/, scripts/guardrails/lib.sh and scripts/lib/load-dotenv.sh"
        echo "for pr-check-context.sh / pr-check-env.sh; the script and scripts/cr/anchor-handoff.sh"
        echo "for every other target, merge-on-green.sh and chief-kit/go.sh included. An entry the"
        echo "branch never changed (any target but pr-check-context.sh / pr-check-env.sh) may instead"
        echo "equal its merge-base with main's copy."
        echo "If the command only mentions the script (a message, a heredoc): write the text with the"
        echo "Write tool and pass the file (-F, --body-file); or keep the line to plain readers (grep, cat,"
        echo "head, pgrep, rtk proxy <reader>) with no bash/sh, python, loop or \$( )."
        case "$flat" in
            *pr-check-env*)
                echo "Run the canonical spelling with step 0's printed himmel_dir instead:"
                echo
                echo "bash \"<himmel_dir>/scripts/cr/pr-check-env.sh\" CR_CLAUDE_AGENTS"
                ;;
            *pr-check*)
                echo "Run /pr-check step 0's canonical anchored fence instead:"
                echo
                echo "$FENCE"
                ;;
            *handover/merge-on-green*)
                echo "Run the anchor's copy by HIMMEL_REPO's own path (not step 0's himmel_dir, which is"
                echo "this worktree), as its own command:"
                echo
                remedy_cmd scripts/handover/merge-on-green.sh '<args>' no-exempt
                ;;
            *handover/merge-fork-pr*)
                echo "Run the anchor's copy by HIMMEL_REPO's own path (not step 0's himmel_dir, which is"
                echo "this worktree), as its own command:"
                echo
                remedy_cmd scripts/handover/merge-fork-pr.sh '<args>' no-exempt
                ;;
            *console-kit/himmel-gate* | *chief-kit/himmel-gate*)
                echo "Run the anchored spelling instead - EVERY argument must be unquoted:"
                echo
                # shellcheck disable=SC2016 # printed verbatim, never expanded
                echo 'bash "$HIMMEL_REPO/scripts/handover/chief-kit/himmel-gate.sh" <unquoted-args>'
                ;;
            *console-kit/go* | *chief-kit/go*)
                echo "Run the anchor's copy by step 0's printed himmel_dir instead, as its own command:"
                echo
                echo "bash \"<himmel_dir>/scripts/handover/chief-kit/go.sh\" <args>"
                ;;
            *console-kit/write-verdict* | *chief-kit/write-verdict*)
                echo "Run the anchor's copy by step 0's printed himmel_dir instead, as its own command:"
                echo
                echo "bash \"<himmel_dir>/scripts/handover/chief-kit/write-verdict.sh\" <args>"
                ;;
            *console-kit/console-wait* | *chief-kit/console-wait* | *console-kit/chief-wait* | *chief-kit/chief-wait*)
                echo "Run the anchor's copy by step 0's printed himmel_dir instead, as its own command:"
                echo
                echo "bash \"<himmel_dir>/scripts/handover/chief-kit/chief-wait.sh\" <args>"
                ;;
            *)
                echo "Run the anchor's copy by HIMMEL_REPO's own path (not step 0's himmel_dir, which is"
                echo "this worktree on the himmel lane), as its own command:"
                echo
                case "${entries:-}" in
                    ' '*' '*|'') remedy_cmd 'scripts/cr/<script>.sh' '<args>' ;;
                    *) remedy_cmd "scripts/cr/${entries# }" '<args>' ;;
                esac
                case "${entries:-}" in
                    ' known-findings.sh' | ' doc-freshness-advisory.sh')
                        echo "(no allow rule covers the anchored spelling of this script, so the classifier judges it)" ;;
                esac
                ;;
        esac
    } >&2
    exit 2
}

deny_anchor_var() {
    local h=$1 t=$2 rel=$3 d rc=0
    d=$(anchor_remedy_dir) || rc=$?
    shown=${cmd:0:200}
    {
        echo "guard-pr-check-literal: DENIED - \`$shown\`: the \$HIMMEL_REPO spelling of ${rel##*/} is refused. No allow rule can match a shell expansion, so the auto-mode classifier judges it and denies it as Merge Without Review. Run the same command with the anchor's path written out:"
        echo
        case "$rc" in
            0)
                printf '%s\n' "$h$d/$rel$t"
                if [ "$rel" = scripts/handover/merge-fork-pr.sh ]; then
                    echo "(no allow rule covers ${rel##*/}, so the classifier judges the anchored spelling too)"
                elif [ "$h" != "bash " ]; then
                    echo "(only bash <anchor>/$rel <args> matches an allow rule, so the classifier judges this form)"
                fi
                ;;
            2)
                if [ "$h" = "bash " ]; then
                    printf '%s\n' "bash $rel$t"
                    echo "(HIMMEL_REPO's path cannot be printed unquoted, so no allow rule matches an anchored path; this relative spelling runs from the worktree root on a tree whose copy equals the anchor's or its merge-base's. If it is refused too, the chief merges)"
                else
                    remedy_cmd "$rel" '' no-exempt
                fi
                ;;
            *) remedy_cmd "$rel" '' no-exempt ;;
        esac
    } >&2
    exit 2
}

# shellcheck disable=SC2016 # regex, matched as text
FROM_FILE_TOKEN_RE='--from-file[[:space:]]+([^[:space:]]+)'

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-pr-check-literal.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
input=""
IFS= read -r -d '' input 2>/dev/null || true
case "$input" in
    *[![:space:]]*) ;;
    *) echo "guard-pr-check-literal: empty/blank stdin - failing closed" >&2; exit 2 ;;
esac
if ! result=$(jq -r '(.tool_name // "" | tostring) + "\n" + (.cwd // "" | tostring | @json) + "\n" + (.tool_input.command // "" | tostring)' <<<"$input" 2>/dev/null); then
    echo "guard-pr-check-literal: malformed/truncated JSON on stdin - failing closed" >&2
    exit 2
fi
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
rest="${result#*$'\n'}"
cwd_json="${rest%%$'\n'*}"
cwd_json="${cwd_json%$'\r'}"
cmd="${rest#*$'\n'}"
jh_raw=$cmd cmd="${cmd//$'\r'/}"

case "$tool" in Bash|"") ;; *) exit 0 ;; esac

cmd_fill=""
if [[ $cmd =~ ^[[:space:]]*[A-Za-z][A-Za-z0-9]?=/ ]] && [ -r "${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh" ]; then
    # shellcheck source=../lib/bash-ast.sh
    cmd_fill=$(. "${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh" && bash_ast_fill_paths "$cmd")
fi
cmd=${cmd_fill:-$cmd}

_c_unquote() { local LC_ALL=C; REPLY=${1//[\'\"\\]/}; }
_c_ops_to_nl() { local LC_ALL=C; REPLY=${1//[;&|()<>\`]/$'\n'}; }
_c_ops_eq_to_nl() { local LC_ALL=C; REPLY=${1//[;&|()<>\`=]/$'\n'}; }
_c_join_continuations() { local LC_ALL=C; REPLY=${1//$'\\\n'/}; }
_c_join_continuations "$cmd"
_c_unquote "$REPLY"
flat=$REPLY
ZSH_PARAM_RE='(\{?[=~]|\{\(|\{?[a-zA-Z_][a-zA-Z0-9_]*\}?\[\()'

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

split_gate_word() {
    case "$1" in *'$'*/*.sh) ;; *) return 1 ;; esac
    case " $TARGETS $HTARGETS $HFORWARDERS " in
        *[[:space:]/]"${1##*/}"[[:space:]]*) return 0 ;;
    esac
    return 1
}

norm() {
    local -a parts out=()
    local p
    IFS=/ read -r -a parts <<<"$1"
    for p in ${parts[@]+"${parts[@]}"}; do
        case "$p" in
            ''|.) ;;
            *) out+=("$p") ;;
        esac
    done
    local IFS=/
    REPLY="${out[*]-}"
}

norm_dir() {
    local -a parts out=()
    local p n
    norm "$1"
    IFS=/ read -r -a parts <<<"$REPLY"
    for p in ${parts[@]+"${parts[@]}"}; do
        n=${#out[@]}
        if [ "$p" = .. ] && [ "$n" -gt 0 ] && [ "${out[n-1]}" != .. ]; then
            unset "out[n-1]"
        else
            out+=("$p")
        fi
    done
    local IFS=/
    REPLY="${out[*]-}"
}

scan_gate_bindings() {
    local k=0 sg=-1 cw=-1 verb='' w name value_sg=-1 value_var='' in_scripts=0 prefix='' read_var='' ST_LOWER
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_S[k]}" != "$sg" ]; then sg=${ST_S[k]}; cw=-1; verb=''; prefix=''; fi
        w=${ST_W[k]}
        name=''
        if [ "${ST_X[k]}" = 1 ] && split_gate_word "$w"; then split_gate_path=1; fi
        if [ "$sg" = "$value_sg" ]; then
            name=$value_var
        elif [[ ( ${ST_A[k]} = 1 || $w =~ ^[a-zA-Z_][a-zA-Z_0-9]*\+= ) &&
            ( $cw = -1 || $verb = export || $verb = local || $verb = declare || $verb = typeset || $verb = readonly ) ]]; then
            name=${w%%=*}
            name=${name%+}
            w=${w#*=}
            if [[ -z $w && ( ${ST_SEP[sg]:-} = '(' || ${ST_SEP[sg]:-} = "\$(" || ${ST_SEP[sg]:-} = '`' ) ]]; then
                value_sg=$((sg + 1)); value_var=$name
            fi
        elif [ "$cw" -lt 0 ] && [ -z "${ST_RO[k]}" ]; then
            case "$prefix:$w" in
                *:'{'|*:'!'|*:if|*:then|*:elif|*:else|*:do|*:while|*:until|*:time|*:builtin|*:command) prefix=$w ;;
                time:-p|command:-p) ;;
                *)
                    cw=$k; verb=${w##*/}
                    if [[ $verb = 'done' &&${ST_SEP[sg]:-} = '<(' && ${ST_S[k+1]:-} != "$sg" ]]; then
                        value_sg=$((sg + 1)); value_var=$read_var
                    fi ;;
            esac
        else
            case "$verb" in
                cd|pushd)
                    if [[ -z ${ST_RO[k]} && $w != -* ]]; then
                        norm_dir "$w"; st_lower "$REPLY"
                        case "$ST_LOWER" in
                            scripts/cr|*/scripts/cr|scripts/handover|*/scripts/handover|'$'*/cr|'$'*/handover) gate_cwd=1 ;;
                            cr|handover) if [[ $in_scripts = 1 && $w != /* ]]; then gate_cwd=1; fi ;;
                        esac
                        case "$ST_LOWER" in scripts|*/scripts) in_scripts=1 ;; '') ;; *) in_scripts=0 ;; esac
                    fi ;;
                for|select) if (( k > cw + 2 )) && [ "${ST_W[cw+2]}" = in ]; then name=${ST_W[cw+1]}; fi ;;
                done) if [[ ${ST_RO[k]} = *'<<<' ]]; then name=$read_var; fi ;;
                read|mapfile|readarray)
                    if [[ $verb = read && -z ${ST_RO[k]} ]]; then read_var=$w; fi
                    if [[ ${ST_RO[k]} = *'<<<' ]]; then
                        name=${ST_W[k-1]}
                    elif [[ ${ST_SEP[sg]:-} = '<(' && ${ST_S[k+1]:-} != "$sg" ]]; then
                        value_sg=$((sg + 1)); value_var=$w
                    fi ;;
                printf) if (( k > cw + 2 )) && [ "${ST_W[cw+1]}" = -v ]; then name=${ST_W[cw+2]}; fi ;;
            esac
        fi
        if [[ $name =~ ^[a-zA-Z_][a-zA-Z_0-9]*$ ]]; then
            norm_dir "$w"; st_lower "$REPLY"
            case "$ST_LOWER" in
                cr|handover|scripts/cr|*/scripts/cr|scripts/handover|*/scripts/handover|'$'*/cr|'$'*/handover)
                    gate_dir=1; gate_vars="$gate_vars $name" ;;
            esac
        fi
        k=$((k + 1))
    done
}

uses_gate_var() {
    local name
    for name in $gate_vars; do
        case "$1 " in *\$"$name"[!a-zA-Z_0-9]*|*\$\{"$name"[!a-zA-Z_0-9]*) return 0 ;; esac
    done
    return 1
}

gate_dir=0 gate_cwd=0 gate_vars='' split_gate_path=0
procsub_scan=$cmd procsub_re='<[[:space:]]+<\(' procsub_open='<('
while [[ $procsub_scan =~ $procsub_re ]]; do
    procsub_scan=${procsub_scan/"${BASH_REMATCH[0]}"/$procsub_open}
done
if [ "$procsub_scan" != "$cmd" ]; then
    st_tokenize "$procsub_scan" || :
    scan_gate_bindings
fi
PR_TOKENIZED=0
st_tokenize "$cmd" && PR_TOKENIZED=1
scan_gate_bindings
[ "$gate_cwd" = 0 ] || gate_dir=1
if [ "$PR_TOKENIZED" = 0 ]; then
    _c_ops_to_nl "$flat"
    for word in $REPLY; do
        if split_gate_word "$word"; then split_gate_path=1; break; fi
    done
    if [[ $flat =~ \$$ZSH_PARAM_RE || $flat =~ [^[:space:]\$=\;\&\|\<\>\(]\([^\)] ]]; then ST_ZSH=1; fi
fi
if [ "$ST_ZSH" = 1 ]; then
    case "$gate_dir$split_gate_path:$flat" in
        1?:*|?1:*|*[cC][rR]/*|*[hH]andover/*|*pr-check*)
            shown=${cmd:0:200}
            deny "a Zsh glob qualifier or parameter expansion beside a gate path cannot be proven inert. Use a plain glob or a literal reader argument." ;;
    esac
fi
if [ "$ST_ANSIC" = 1 ] && { [ "${BASH_VERSINFO[0]}" -lt 4 ] \
    || { [ "${BASH_VERSINFO[0]}" = 4 ] && [ "${BASH_VERSINFO[1]}" -lt 4 ]; }; }; then
    shown="$cmd"
    deny "ANSI-C quoted words cannot be classified safely by this bash version; use plain literal words"
fi
if [ "$PR_TOKENIZED" = 1 ] && [ "$ST_NSEG" -eq 1 ] && [ "$ST_SUBST$ST_HEREDOC$ST_ANSIC$ST_COMMENT" = 0000 ]; then
    tk_cmd=-1 tk_path=-1 tk_pre=0 tk_msg=0 tk_dropped=0 tk_flat='' ST_SED_SCRIPTS=''
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        if [ -z "${ST_RO[k]}" ]; then
            if [ "${ST_A[k]}" = 1 ]; then
                tk_pre=1
            else
                tk_cmd=$k
                break
            fi
        fi
        k=$((k + 1))
    done
    if [ "$tk_pre" = 0 ] && [ "$tk_cmd" -ge 0 ] && [ "${ST_X[tk_cmd]}${ST_G[tk_cmd]}" = 00 ]; then
        case "${ST_W[tk_cmd]}" in
            bash|sh)
                k=$((tk_cmd + 1))
                while [ "$k" -lt "$ST_N" ] && [ -n "${ST_RO[k]}" ]; do k=$((k + 1)); done
                if [ "$k" -lt "$ST_N" ] && [ "${ST_Q[k]}${ST_X[k]}${ST_G[k]}" = 000 ]; then
                    case "${ST_W[k]}" in *.sh) tk_path=$k ;; esac
                fi
                ;;
            *.sh) [ "${ST_Q[tk_cmd]}" = 1 ] || tk_path=$tk_cmd ;;
            sed) st_sed_args "$tk_cmd" 1 || ST_SED_SCRIPTS='' ;;
            gh)
                if [ "$((tk_cmd + 2))" -lt "$ST_N" ] && [ -z "${ST_RO[tk_cmd + 1]}${ST_RO[tk_cmd + 2]}" ] \
                    && [ "${ST_Q[tk_cmd + 1]}${ST_X[tk_cmd + 1]}${ST_G[tk_cmd + 1]}${ST_Q[tk_cmd + 2]}${ST_X[tk_cmd + 2]}${ST_G[tk_cmd + 2]}" = 000000 ]; then
                    case "${ST_W[tk_cmd + 1]} ${ST_W[tk_cmd + 2]}" in
                        'pr comment' | 'pr create' | 'pr edit' | 'pr review' | 'pr view' | \
                            'issue comment' | 'issue create' | 'issue edit' | 'issue view') tk_msg=1 ;;
                    esac
                fi
                ;;
            node)
                k=$((tk_cmd + 1))
                if [ "$k" -lt "$ST_N" ] && [ -z "${ST_RO[k]}" ] && [ "${ST_Q[k]}${ST_X[k]}${ST_G[k]}" = 000 ]; then
                    case "${HIMMEL_REPO:-}" in
                        /*) [ "${ST_W[k]}" != "$HIMMEL_REPO/scripts/jira/dist/index.js" ] || tk_msg=1 ;;
                    esac
                fi
                ;;
        esac
        k=0
        while [ "$k" -lt "$ST_N" ]; do
            tk_inert=0
            if [ "$k" -gt "$tk_cmd" ] && [ -z "${ST_RO[k]}" ] && [ "${ST_Q[k]}${ST_X[k]}${ST_G[k]}" = 100 ]; then
                case "${ST_W[tk_cmd]}" in
                    echo|printf|grep|egrep|fgrep|jq|cat|head|tail|wc) tk_inert=1 ;;
                    sed) case "$ST_SED_SCRIPTS " in *" $k "*) tk_inert=1 ;; esac ;;
                    *)
                        [ "$tk_msg" = 0 ] || tk_inert=1
                        [ "$tk_path" -lt 0 ] || [ "$k" -le "$tk_path" ] || tk_inert=1
                        ;;
                esac
            fi
            if [ "$tk_inert" = 1 ]; then
                tk_dropped=1
            else
                tk_flat="$tk_flat ${ST_RO[k]}${ST_W[k]}"
            fi
            k=$((k + 1))
        done
        if [ "$tk_dropped" = 1 ]; then
            flat=${tk_flat# }
            _c_unquote "$flat"
            flat=$REPLY
        fi
    fi
fi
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
mentions=0
names_target "$flat" && mentions=1
drop_braced_vars() {
    local t="$1" re='^(.*)\$\{[^}]*\}(.*)$'
    while [[ $t =~ $re ]]; do t="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"; done
    printf '%s' "$t"
}
if [ "$mentions" -eq 0 ] && [[ $cmd == *env*\$\{* ]] && [[ $cmd =~ -[a-zA-Z]*S|--s ]]; then
    _c_unquote "$cmd"
    names_target "$(drop_braced_vars "$REPLY")" && mentions=1
fi
prlit_nl=$'\n'
prlit_reader='(cat|tee|grep|wc|head|tail|diff|cmp)'
PRLIT_TEE_RE='(^|[^[:alnum:]_.-])tee([^[:alnum:]_.-]|$)'
PRLIT_INERT_REDIR_RE='(^|[^0-9&])([0-9]*>&[[:space:]]*([0-9]+|-)|([0-9]*|&)>[[:space:]]*/dev/null)([[:space:];&|)]|$)'
PRLIT_SHADOW_RE="(^|[;&|(\`{}${prlit_nl}[:space:]])(function[[:space:]]+${prlit_reader}([[:space:]]|\\()|${prlit_reader}[[:space:]]*\\(\\)|alias[[:space:]]+${prlit_reader}=)"
prlit_backstop() {
    local t=$1 m rep
    _c_unquote "$t"
    local dq=$REPLY
    names_target "$dq" || return 1
    [[ $t =~ $PRLIT_SHADOW_RE ]] && return 0
    [[ $t == *'<<<'* ]] && return 0
    [[ $t =~ $PRLIT_TEE_RE ]] && return 0
    [[ $dq =~ $PRLIT_TEE_RE ]] && return 0
    while [[ $t =~ $PRLIT_INERT_REDIR_RE ]]; do
        m=${BASH_REMATCH[0]}
        rep="${BASH_REMATCH[1]} ${BASH_REMATCH[5]}"
        t="${t%%"$m"*}${rep}${t#*"$m"}"
    done
    [[ $t == *'>'* ]]
}
git_read_to_file() {
    local k
    [[ $cmd == *'<<<'* || $cmd =~ $PRLIT_TEE_RE || $cmd =~ $PRLIT_SHADOW_RE ]] && return 1
    st_tokenize "$cmd" || return 1
    [ "$ST_NSEG" -eq 1 ] && [ "$ST_SUBST$ST_HEREDOC$ST_ANSIC$ST_COMMENT" = 0000 ] || return 1
    [ -z "${ST_RO[0]}" ] && [ "${ST_W[0]}" = git ] || return 1
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        [ "${ST_A[k]}${ST_Q[k]}${ST_X[k]}${ST_G[k]}" = 0000 ] || return 1
        [ -z "${ST_RO[k]}" ] && [[ ${ST_W[k]} == -* ]] && return 1
        if [ -n "${ST_RO[k]}" ] && names_target "${ST_W[k]}"; then return 1; fi
        k=$((k + 1))
    done
    local unsafe=$PR_GIT_UNSAFE gexec=$PR_GIT_EXEC rc=0
    git_mentions_only 0 || rc=1
    PR_GIT_UNSAFE=$unsafe PR_GIT_EXEC=$gexec
    return "$rc"
}
HD_READERS='cat head tail wc'
heredoc_data_only() {
    local k sg=-1 cw=-1 w
    st_tokenize "$cmd" || return 1
    [ "$ST_HEREDOC$ST_SUBST$ST_ANSIC" = 100 ] || return 1
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_S[k]}" != "$sg" ]; then sg=${ST_S[k]}; cw=-1; fi
        w=${ST_W[k]}
        case "${w##*/}" in
            bash|sh|zsh|dash|ksh|mksh|busybox|toybox|source|.|eval|time|command|builtin|nohup|nice|stdbuf|sudo|env|exec|timeout|xargs|ssh) return 1 ;;
        esac
        case "$w" in -exec|-ok|-execdir|-okdir) return 1 ;; esac
        [ "${ST_G[k]}" = 0 ] || return 1
        case "${ST_RO[k]}" in
            *'>&') case "$w" in *[!0-9-]* | '') return 1 ;; esac ;;
            *'>' | *'>|') [ "$w" = /dev/null ] || return 1 ;;
        esac
        if [ -z "${ST_RO[k]}" ] && [ "$cw" -lt 0 ]; then
            [ "${ST_A[k]}${ST_Q[k]}${ST_X[k]}${ST_G[k]}" = 0000 ] || return 1
            case " $HD_READERS cd echo printf mkdir " in *" $w "*) cw=$k ;; *) return 1 ;; esac
        fi
        case "${ST_RO[k]}" in
            *'<<'|*'<<-')
                [ "$cw" -ge 0 ] || return 1
                case " $HD_READERS " in *" ${ST_W[cw]} "*) ;; *) return 1 ;; esac
                ;;
        esac
        k=$((k + 1))
    done
    return 0
}
PR_READERS=' grep egrep fgrep cat head tail wc ls cut tr uniq nl jq '
PR_GIT_UNSAFE=0 PR_TOKFAIL=0 PR_GIT_EXEC=0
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
PR_RO_EXTRA=''
PR_RO_NOGIT=0
readers_only() {
    local k sg=-1 cw=-1 w
    # shellcheck disable=SC2016 # a literal ${ is matched, never expanded
    st_tokenize "$cmd" || {
        PR_TOKFAIL=1
        PR_GIT_UNSAFE=1
        return 1
    }
    [ "$ST_SUBST$ST_HEREDOC$ST_ANSIC$ST_COMMENT" = 0000 ] || return 1
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_S[k]}" != "$sg" ]; then sg=${ST_S[k]}; cw=-1; fi
        w=${ST_W[k]}
        case "${ST_RO[k]}" in
            *'>&') case "$w" in *[!0-9-]* | '') return 1 ;; esac ;;
            *'>' | *'>|') [ "$w" = /dev/null ] || return 1 ;;
        esac
        if [ -z "${ST_RO[k]}" ]; then
            if [ "$cw" -lt 0 ]; then
                [ "${ST_A[k]}${ST_Q[k]}${ST_X[k]}${ST_G[k]}" = 0000 ] || return 1
                case "$w" in
                    sed) st_sed_args "$k" 0 || return 1 ;; rg) rg_args_inert "$k" || return 1 ;;
                    git|/usr/bin/git) [ "$PR_RO_NOGIT" = 1 ] && return 1; git_mentions_only "$k" || return 1 ;;
                    *) case "$PR_READERS$PR_RO_EXTRA" in *" $w "*) ;; *) return 1 ;; esac ;;
                esac
                cw=$k
            fi
        fi
        k=$((k + 1))
    done
    return 0
}
early_prose_only() {
    local k
    [[ $cmd == *'<<<'* || $cmd =~ $PRLIT_TEE_RE || $cmd =~ $PRLIT_SHADOW_RE ]] && return 1
    PR_RO_EXTRA=' echo pgrep '
    PR_RO_NOGIT=1
    readers_only || { PR_RO_EXTRA=''; PR_RO_NOGIT=0; return 1; }
    PR_RO_EXTRA=''
    PR_RO_NOGIT=0
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        case "${ST_RO[k]}" in *'<<<'* | *'>>'*) return 1 ;; esac
        k=$((k + 1))
    done
    return 0
}
rg_args_inert() {
    local j=$(( $1 + 1 )) sg=${ST_S[$1]}
    [ -z "${RIPGREP_CONFIG_PATH:-}" ] || return 1
    case "$cmd" in *RIPGREP*) return 1 ;; esac
    while [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ]; do
        if [ -z "${ST_RO[j]}" ]; then
            [ "${ST_X[j]}${ST_G[j]}" = 00 ] || return 1
            case "${ST_W[j]}" in --pre* | --hostname-bin*) return 1 ;; esac
        fi
        j=$((j + 1))
    done
    return 0
}
case "$jh_raw" in
    cat*"<<"*"'"*)
        jh_lib=${BASH_SOURCE[0]%/*}/../lib/judge-heredoc.sh
        # shellcheck source=../lib/judge-heredoc.sh
        if { [ -r "$jh_lib" ] && . "$jh_lib"; } 2>/dev/null && judge_heredoc_write_ok "$jh_raw"; then
            exit 0
        fi
        ;;
esac
early_prose_only && exit 0
if prlit_backstop "$cmd" && ! git_read_to_file; then
    shown=${cmd//$'\n'/ }
    shown=${shown:0:200}
    deny "the command names a guarded script and can write text to a file or feed it as input (a '>' redirect that is not an fd dup or /dev/null, a <<< here-string, or tee), or shadows a reader (cat, tee, ...) with a function or alias - whatever later runs that file cannot be enumerated, so it cannot be proven safe. If the text contains '>' (an arrow in a message, a Results bullet), write it with the Write tool and pass the file (-F, --body-file, --comment-file), or use '→' / 'to' instead. Run each script as its own literal command."
fi
meta_value() {
    _c_join_continuations "$1"
    case "$REPLY" in
        *'$'* | *'`'* | *'*'* | *'?'* | *'['* | *'{'* | *\\*) return 0 ;;
    esac
    return 1
}
seg_script_call() {
    local seg=$1 k=0 idx=0 ws=()
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_S[k]}" = "$seg" ] && [ -z "${ST_RO[k]}" ]; then ws+=("${ST_W[k]}"); fi
        k=$((k + 1))
    done
    while :; do
        case "${ws[idx]:-}" in
            do | then | else | elif | if | while | until | '!' | '{') idx=$((idx + 1)) ;;
            *) break ;;
        esac
    done
    if [ "${ws[idx]:-}" = timeout ]; then idx=$((idx + 2)); fi
    case "${ws[idx]:-}" in
        bash | sh) ;;
        *) return 1 ;;
    esac
    case "${ws[idx + 1]:-}" in
        */*.sh) return 0 ;;
    esac
    return 1
}
seg_operand_tail() {
    local s=$1 p k depth=0
    [ "$s" -gt 0 ] && [ "${ST_SEP[s - 1]:-}" = ')' ] || return 1
    p=$((s - 1))
    while [ "$p" -ge 0 ]; do
        # shellcheck disable=SC2016 # the tokenizer's literal operator words
        case "${ST_SEP[p]}" in
            ')')
                k=0
                while [ "$k" -lt "$ST_N" ]; do
                    if [ "${ST_S[k]}" = "$p" ] && [ "${ST_W[k]}" = case ]; then return 1; fi
                    k=$((k + 1))
                done
                depth=$((depth + 1)) ;;
            '(')
                [ "$p" -ge 1 ] && [ "${ST_SEP[p - 1]}" = '$(' ] || return 1
                k=0
                while [ "$k" -lt "$ST_N" ]; do
                    if [ "${ST_S[k]}" = "$p" ]; then return 1; fi
                    k=$((k + 1))
                done
                depth=$((depth - 1)) ;;
            '$(' | '<(' | '>(')
                depth=$((depth - 1))
                if [ "$depth" -eq 0 ]; then
                    k=0
                    while [ "$k" -lt "$ST_N" ]; do
                        if [ "${ST_S[k]}" = "$p" ] && [ -z "${ST_RO[k]}" ] && [ "${ST_A[k]}" = 0 ]; then
                            seg_script_call "$p"
                            return $?
                        fi
                        k=$((k + 1))
                    done
                    return 1
                fi
                ;;
        esac
        p=$((p - 1))
    done
    return 1
}
seg_meta() {
    local i=$1 e=$2 w v opt c=-1 g=-1 gx='' sub='' key='' nv=0 exempt=0 rd=0 endsub=0
    local asg='^(GIT_[A-Za-z0-9_]*|EDITOR|VISUAL|PAGER)\+?=(.*)$'
    # shellcheck disable=SC2016 # literal $( and backtick are matched, never expanded
    case "${ST_SEP[ST_S[i]]:-}" in '$(' | '`' | '<(' | '>(') endsub=1 ;; esac
    while [ "$i" -lt "$e" ]; do
        w=${ST_W[i]}
        if [ -z "${ST_RO[i]}" ]; then
            if [[ $w =~ $asg ]]; then
                v=${BASH_REMATCH[2]}
                meta_value "$v" && return 0
                [ "$endsub" = 1 ] && [ "$i" -eq "$((e - 1))" ] && return 0
            fi
            if [ "$c" -lt 0 ]; then
                case "$w" in *=*) ;; *) c=$i ;; esac
            fi
            if [ "$g" -lt 0 ] && [ "$c" -ge 0 ]; then
                case "${w##*/}" in
                    git) g=$i ;;
                    git-?*) g=$i; gx=${w##*/}; gx=${gx#git-} ;;
                esac
            fi
        fi
        i=$((i + 1))
    done
    if [ "$c" -ge 0 ] && { [ "${ST_X[c]:-}" = 1 ] || [ "${ST_G[c]:-}" = 1 ]; } &&
        [ "${ST_W[c]}" != '{' ] && [ "${ST_W[c]}" != '[' ] && [ "${ST_W[c]}" != '[[' ] &&
        ! seg_operand_tail "${ST_S[c]}"; then
        i=$1
        while [ "$i" -lt "$e" ]; do
            if [ "$i" -ne "$c" ] && [ -z "${ST_RO[i]}" ]; then
                meta_value "${ST_W[i]}" && return 0
            fi
            i=$((i + 1))
        done
    fi
    [ "$g" -ge 0 ] || return 1
    if [ -n "$gx" ]; then
        sub=$gx
        i=$g
    else
        i=$((g + 1))
        while [ "$i" -lt "$e" ]; do
            w=${ST_W[i]}
            case "$w" in
                -c)
                    v=${ST_W[i + 1]:-}
                    case "$v" in *=*) meta_value "${v#*=}" && return 0 ;; esac
                    [ "$endsub" = 1 ] && [ "$((i + 1))" -ge "$((e - 1))" ] && return 0
                    i=$((i + 2)) ;;
                --config-env | --config-env=*) return 0 ;;
                -C | --git-dir | --work-tree | --namespace | --exec-path | --super-prefix) i=$((i + 2)) ;;
                -*) i=$((i + 1)) ;;
                *) sub=$w; break ;;
            esac
        done
    fi
    [ -n "$sub" ] || return 1
    i=$((i + 1))
    if [ "$sub" = config ]; then
        while [ "$i" -lt "$e" ]; do
            w=${ST_W[i]}
            case "$w" in
                -*) ;;
                *)
                    nv=$((nv + 1))
                    if [ "$nv" = 1 ]; then
                        _c_unquote "$w"
                        key=$REPLY
                    else
                        case "$key" in
                            user.name | user.email | user.signingkey | init.defaultBranch) ;;
                            *) meta_value "$w" && return 0 ;;
                        esac
                    fi ;;
            esac
            i=$((i + 1))
        done
        if [ "$endsub" = 1 ]; then
            case "$key" in
                user.name | user.email | user.signingkey | init.defaultBranch) ;;
                *) return 0 ;;
            esac
        fi
        return 1
    fi
    case "$sub" in commit | tag | notes) exempt=1 ;; esac
    case "$sub" in
        log | diff | show | status | grep | blame | ls-files | rev-parse | rev-list | describe | shortlog | cat-file | ls-tree | for-each-ref | branch | merge-base | diff-tree | name-rev | whatchanged) rd=1 ;;
        tag)
            w=$i
            tl=0
            to=0
            while [ "$w" -lt "$e" ] && [ "${ST_W[w]}" != -- ]; do
                case "${ST_W[w]}" in
                    -l | --list) tl=1 ;;
                    --sort=* | --sort | --format=* | --format | --column | --column=* | --no-column | \
                        --color | --color=* | --no-color | -i | --ignore-case | --omit-empty | -n | -n[0-9]* | \
                        --contains | --contains=* | --no-contains | --no-contains=* | \
                        --merged | --merged=* | --no-merged | --no-merged=* | --points-at | --points-at=*) ;;
                    -*) to=1 ;;
                esac
                w=$((w + 1))
            done
            if [ "$tl" = 1 ] && [ "$to" = 0 ]; then rd=1; fi ;;
    esac
    while [ "$i" -lt "$e" ]; do
        w=${ST_W[i]}
        [ "$w" = -- ] && break
        opt='' v=''
        case "$w" in
            --config-env | --config-env=*) return 0 ;;
            --?*=*) opt=${w%%=*}; v=${w#*=} ;;
            -O) opt=-O; v=${ST_W[i + 1]:-} ;;
            -O?*) opt=-O; v=${w#-O} ;;
            --?*) [ "$rd" = 1 ] || { opt=$w; v=${ST_W[i + 1]:-}; } ;;
            -*[mF]) [ "$rd" = 1 ] || [ "$exempt" = 1 ] || { meta_value "${w#-?}" && return 0; opt=-short; v=${ST_W[i + 1]:-}; } ;;
            -[!O-]?*) [ "$rd" = 1 ] || { opt=-short; v=${w#-?}; } ;;
            -[!O-]) [ "$rd" = 1 ] || { opt=-short; v=${ST_W[i + 1]:-}; } ;;
        esac
        case "$w" in --?*=* | -O?*) ;; *) case "$v" in -*) v='' ;; esac ;; esac
        if [ -n "$opt" ] && [ "$i" -lt "$e" ]; then
            case "$opt" in
                --message | --grep | --grep-reflog | --author | --committer | --since | --until | --after | --before | \
                    --format | --pretty | --date | --sort | --glob | --exclude | --branches | --tags | --remotes) ;;
                --file) [ "$exempt" = 1 ] || { meta_value "$v" && return 0; } ;;
                *)
                    meta_value "$v" && return 0
                    [ "$endsub" = 1 ] && [ "$((i + 1))" -ge "$((e - 1))" ] && return 0
                    ;;
            esac
        fi
        i=$((i + 1))
    done
    return 1
}
PR_LINE_GIT=0 PR_LINE_NAME='(GIT_[A-Za-z0-9_]*|EDITOR|VISUAL|PAGER)'
[[ $flat =~ (^|[^[:alnum:]_])git([^[:alnum:]_]|$) ]] && PR_LINE_GIT=1
[[ $flat =~ (^|[^[:alnum:]_])${PR_LINE_NAME}\+?= ]] && PR_LINE_GIT=1
if [ "$PR_LINE_GIT" = 1 ]; then
    pr_line_deny=''
    if [ "$PR_TOKENIZED" = 0 ]; then
        case "$cmd$flat" in
            *'$'* | *'`'* | *'*'* | *'?'* | *'['* | *'{'* | *\\*) pr_line_deny="the line could not be tokenized and carries a shell expansion character" ;;
        esac
    fi
    case "$flat" in *--config-env*) pr_line_deny="--config-env names an environment variable git executes as config" ;; esac
    if [ -z "$pr_line_deny" ]; then
        pr_n=$PR_LINE_NAME
        pr_sp='[[:space:]]'
        if [[ $flat =~ (^|[^[:alnum:]_])printf${pr_sp}+([^\;\&\|]*${pr_sp})?-v${pr_sp}*${pr_n}([^[:alnum:]_]|$) ||
            $flat =~ (^|[^[:alnum:]_])(read|mapfile|readarray|declare|typeset|local)${pr_sp}+([^\;\&\|]*${pr_sp})?${pr_n}([^[:alnum:]_]|$) ||
            $flat =~ (^|[^[:alnum:]_])for${pr_sp}+${pr_n}${pr_sp}+in([^[:alnum:]_]|$) ||
            $flat =~ (^|[^[:alnum:]_])export${pr_sp}+([^\;\&\|]*${pr_sp})?${pr_n}= ||
            ($flat == *'<<<'* && $flat =~ (^|[^[:alnum:]_])${pr_n}([^[:alnum:]_]|$)) ]]; then
            pr_line_deny="a builtin sets GIT_*/EDITOR/VISUAL/PAGER on a line that runs git"
        fi
    fi
    if [ -n "$pr_line_deny" ]; then
        deny "$pr_line_deny: git or the shell it spawns executes these values, and a second shell can build a guarded script path. Run the script as its own literal command, or use a plain value (GIT_EDITOR=vim git commit)."
    fi
fi
if [ "$PR_TOKENIZED" = 1 ]; then
    mk=0
    while [ "$mk" -lt "$ST_N" ]; do
        mek=$mk
        while [ "$mek" -lt "$ST_N" ] && [ "${ST_S[mek]}" = "${ST_S[mk]}" ]; do mek=$((mek + 1)); done
        if seg_meta "$mk" "$mek"; then
            shown=${cmd//$'\n'/ }
            shown=${shown:0:200}
            deny "a value git or the shell it spawns will execute (a GIT_*/EDITOR/VISUAL/PAGER assignment, git -c k=v, git config <key> <value>, a git option value) carries a shell expansion character (\$ \` * ? [ { or a backslash): a second shell can build a guarded script path from it. Use a plain value (less -R, vim, code --wait) or run the script as its own literal command."
        fi
        mk=$mek
    done
fi
INTERP_PRINT_RE='^[[:space:]]*(print|console\.log)\(('"'"'[^'"'"'\]*'"'"'|"[^"\]*")\);?[[:space:]]*$'
INTERP_SHELL_RE='(^|[^[:alnum:]_.-])(bash|sh|zsh|dash|ksh|source)[[:space:]]'
interp_code_inert() {
    local line
    st_lower "$1"
    [[ $ST_LOWER =~ $INTERP_SHELL_RE ]] && return 1
    while IFS= read -r line; do
        case "$line" in *[![:space:]]*) ;; *) continue ;; esac
        [[ $line =~ $INTERP_PRINT_RE ]] || return 1
    done <<<"$1"
    return 0
}
interp_data_only() {
    local k w mode='' code='' hd=0 delim='' argi=0 body='' line rest
    [ -z "${PYTHONPATH:-}${PYTHONHOME:-}${NODE_OPTIONS:-}${NODE_PATH:-}" ] || return 1
    st_tokenize "$cmd" || return 1
    [ "$ST_SUBST$ST_ANSIC$ST_COMMENT" = 000 ] || return 1
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        [ "${ST_S[k]}" = 0 ] || return 1
        w=${ST_W[k]}
        if [ -n "${ST_RO[k]}" ]; then
            case "${ST_RO[k]}" in
                '<<')
                    [ "$hd" = 0 ] && [ "${ST_Q[k]}${ST_X[k]}" = 10 ] || return 1
                    hd=1 delim=$w
                    ;;
                *'>&') case "$w" in *[!0-9-]* | '') return 1 ;; esac ;;
                *'>' | *'>|') [ "$w" = /dev/null ] || return 1 ;;
                *) return 1 ;;
            esac
        else
            [ "${ST_X[k]}${ST_G[k]}" = 00 ] || return 1
            case "$argi" in
                0)
                    [ "${ST_A[k]}${ST_Q[k]}" = 00 ] || return 1
                    case "$w" in python | python3 | node | nodejs) ;; *) return 1 ;; esac
                    ;;
                1) case "$w" in -c | -e) mode=code ;; -) mode=stdin ;; *) return 1 ;; esac ;;
                2) [ "$mode" = code ] || return 1; code=$w ;;
                *) return 1 ;;
            esac
            argi=$((argi + 1))
        fi
        k=$((k + 1))
    done
    case "$mode:$argi:$hd" in
        code:3:0) interp_code_inert "$code" ;;
        stdin:2:1 | :1:1)
            rest=${cmd#*$'\n'}
            [ "$rest" != "$cmd" ] || return 1
            while :; do
                line=${rest%%$'\n'*}
                if [ "$line" = "$delim" ]; then
                    if [ "$rest" = "$line" ]; then rest=''; else rest=${rest#*$'\n'}; fi
                    case "$rest" in *[![:space:]]*) return 1 ;; esac
                    interp_code_inert "$body"
                    return
                fi
                body=$body$line$'\n'
                [ "$rest" != "$line" ] || return 1
                rest=${rest#*$'\n'}
            done
            ;;
        *) return 1 ;;
    esac
}
readers_only && exit 0
interp_data_only && exit 0
rtk_proxy=0
if [ "$PR_TOKFAIL" = 0 ]; then
    k=0 sg=-1 cw=-1 rtk_flags=0
    [ "$ST_SUBST" = 1 ] && ! st_procsub_only && PR_GIT_UNSAFE=1
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_S[k]}" != "$sg" ]; then sg=${ST_S[k]}; cw=-1; rtk_flags=0; fi
        if [ -z "${ST_RO[k]}" ]; then
            case "${ST_W[k]}" in
                -*) ;;
                rtk|*/rtk) rtk_flags=1 ;;
                *)
                    if [[ $rtk_flags = 1 && ${ST_W[k]} =~ ^(proxy|bypass|run|err|test|summary)$ ]]; then rtk_proxy=1; fi
                    rtk_flags=0 ;;
            esac
            if [ "$cw" -lt 0 ]; then
                [ "${ST_X[k]}${ST_G[k]}" = 00 ] || [ "${ST_W[k]}" = '{' ] || PR_GIT_UNSAFE=1
                cw=$k
            fi
            case "${ST_W[k]##*/}" in git) git_mentions_only "$k" || : ;; esac
        fi
        k=$((k + 1))
    done
else
    case "$flat" in
        *rtk*proxy*|*rtk*bypass*|*rtk*run*|*rtk*err*|*rtk*test*|*rtk*summary*) rtk_proxy=1 ;;
    esac
fi
case "$gate_dir$split_gate_path:$flat" in
    1?:*|?1:*|*[cC][rR]/*|*[hH]andover/*) ;;
    *[][*?]*|*'{'*) [ "$mentions" -eq 1 ] || [ "$PR_GIT_EXEC" = 1 ] || ! heredoc_data_only || exit 0 ;;
    *) [ "$mentions" -eq 1 ] || [ "$PR_GIT_EXEC" = 1 ] || exit 0 ;;
esac

fence=${cmd//[$'\t\n\r']/ }
while :; do
    case "$fence" in *'  '*) fence=${fence//  / } ;; *) break ;; esac
done
fence=${fence# }
fence=${fence% }
[[ "$fence" =~ $FENCE_RE ]] && exit 0

envs_deferred=0
[[ $cmd =~ (^|[^[:alnum:]_])env[[:space:]].*(-S|--split-string) ]] && envs_deferred=1
if [ "$envs_deferred" = 0 ] && [ "$PR_GIT_UNSAFE" = 1 ] && { [ "$mentions" = 1 ] || [ "$PR_GIT_EXEC" = 1 ]; }; then
    shown=${cmd//$'\n'/ }
    shown=${shown:0:200}
    deny "git execution/config options or ambiguous option-value boundaries cannot be proven to be pathspec mentions (a guarded script is named, or the option runs a program whatever the pathspec); drop the option or run the script as its own literal command."
fi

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
seg_edhook() {
    local i=$1 e=$2 m=0 c=-1 g=-1 w b sub='' exempt=0 prev='' dd=0 asg='^[A-Za-z_][A-Za-z0-9_]*\+?='
    while [ "$i" -lt "$e" ]; do
        edword_names "${ST_W[i]}" && m=1
        i=$((i + 1))
    done
    [ "$m" = 1 ] || return 1
    i=$1
    while [ "$i" -lt "$e" ]; do
        w=${ST_W[i]}
        if [ -z "${ST_RO[i]}" ] && [[ $w =~ $asg ]] && edword_names "$w"; then return 0; fi
        if [ -z "${ST_RO[i]}" ] && [ "$c" -lt 0 ]; then
            case "$w" in *=*) ;; *) c=$i ;; esac
        fi
        [ "$g" -lt 0 ] && [ "$c" -ge 0 ] && [ -z "${ST_RO[i]}" ] && [ "${w##*/}" = git ] && g=$i
        i=$((i + 1))
    done
    if [ "$c" -ge 0 ]; then
        b=${ST_W[c]##*/}
        case "$b" in export | declare | typeset | local | readonly | read | alias) return 0 ;; esac
        if [ "$b" = printf ]; then
            i=$c
            while [ "$i" -lt "$e" ]; do
                case "${ST_W[i]}" in -v*) return 0 ;; esac
                i=$((i + 1))
            done
        fi
    fi
    [ "$g" -ge 0 ] || return 1
    i=$((g + 1))
    while [ "$i" -lt "$e" ]; do
        w=${ST_W[i]}
        case "$w" in
            -C | -c | --git-dir | --work-tree | --namespace | --exec-path | --super-prefix) i=$((i + 2)) ;;
            -*) i=$((i + 1)) ;;
            *) sub=$w; break ;;
        esac
    done
    [ -n "$sub" ] || return 1
    case "$sub" in
        commit | add | mv | rm | reset | ls-files | blame | cat-file | tag | notes | status | diff | log | show | grep | fetch | push | pull | switch | checkout | branch | rev-parse | merge-base) ;;
        worktree) [ "${ST_W[i + 1]}" = list ] || return 0 ;;
        *) return 0 ;;
    esac
    case "$sub" in commit | tag | notes) exempt=1 ;; esac
    i=$((i + 1))
    while [ "$i" -lt "$e" ]; do
        w=${ST_W[i]}
        if [ "$dd" = 0 ]; then
            if [ "$w" = -- ]; then dd=1
            elif edword_names "$w"; then
                case "$w" in
                    --message=* | --file=*) [ "$exempt" = 1 ] || return 0 ;;
                    -m* | -F*) [ "$exempt" = 1 ] || return 0 ;;
                    -*) return 0 ;;
                esac
                case "$prev" in
                    --message | --file | -m | -F) [ "$exempt" = 1 ] || return 0 ;;
                    --follow | --stat | --oneline | --name-only | --name-status | --cached | --staged | \
                        --stage | --porcelain | --line-porcelain | --list | --force | --no-*) ;;
                    --* | -O) return 0 ;;
                esac
            fi
        fi
        prev=$w
        i=$((i + 1))
    done
    return 1
}
if [ "$mentions" = 1 ]; then
    edhook=0
    case "$flat" in *GIT_CONFIG_*) edhook=1 ;; esac
    if [ "$PR_TOKFAIL" != 0 ]; then
        case "$flat" in *=* | *git*) edhook=1 ;; esac
    else
        k=0
        while [ "$edhook" = 0 ] && [ "$k" -lt "$ST_N" ]; do
            ek=$k
            while [ "$ek" -lt "$ST_N" ] && [ "${ST_S[ek]}" = "${ST_S[k]}" ]; do ek=$((ek + 1)); done
            if seg_edhook "$k" "$ek"; then edhook=1; fi
            k=$ek
        done
    fi
    edhook_pending=$edhook
fi
edhook_deny() {
    local shown=${cmd//$'\n'/ }
    shown=${shown:0:200}
    deny "the command names a guarded script as an assignment value, a git config value, a git option value or an argument of a git subcommand outside the safe set (GIT_EDITOR=, git config <key> <script>, git send-email --to-cmd=, GIT_CONFIG_*): git would run the script unread; run the script as its own literal command."
}

is_target() {
    local t rc=1
    shopt -s nocasematch
    for t in $TARGETS; do
        case "$1" in "$t") rc=0 ;; esac
        # shellcheck disable=SC2254 # $1 IS the pattern: a glob operand
        case "$1" in
            *[][*?]*) case "$t" in $1) rc=0 ;; esac ;;
        esac
    done
    shopt -u nocasematch
    return "$rc"
}

is_htarget() {
    local p t rc=1
    shopt -s nocasematch
    for p in $HTARGETS $HFORWARDERS; do
        t=${p##*/}
        case "$1" in "$t") rc=0 ;; esac
        # shellcheck disable=SC2254 # $1 IS the pattern: a glob operand
        case "$1" in
            *[][*?]*) case "$t" in $1) rc=0 ;; esac ;;
        esac
    done
    shopt -u nocasematch
    return "$rc"
}

GATE_REL=scripts/handover/console-kit/himmel-gate.sh
GATE_REL_NEW=scripts/handover/chief-kit/himmel-gate.sh
# shellcheck disable=SC2016 # a regex matching a literal $NAME, never expanded
CMDPOS_REF_RE='^(.*)\$(\{[A-Za-z_][A-Za-z0-9_]*\}|[A-Za-z_][A-Za-z0-9_]*)(.*)$'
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
MW_FREE=' grep egrep fgrep cat head tail wc ls cut tr nl jq echo cd sha256sum sha1sum sha224sum sha384sum sha512sum md5sum b2sum cksum pgrep ps uptime sleep nproc stat realpath basename dirname readlink pwd true shellcheck ' # prim-ok: reader names in a list, nothing is called
MW_BIND_RE='^(A|B|C|D|E|F|G|H|J|K|L|M|N|P|Q|R|S|T|U|V|W|X|Y|Z|DIR|OUT|REPO|ROOT|SC|SCR|SD|SP|WD|WT)=[A-Za-z0-9_./][A-Za-z0-9_./-]*$'
xargs_reader() {
    local j=$(($1 + 1))
    while [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "${ST_S[$1]}" ]; do
        [ -z "${ST_RO[j]}" ] && [ "${ST_X[j]}" = 0 ] || return 1
        case "${ST_W[j]}" in
            -r | -0 | '-I{}') ;;
            -n) j=$((j + 1)); [[ ${ST_W[j]:-} =~ ^[0-9]+$ ]] || return 1 ;;
            -I) j=$((j + 1)); [ "${ST_W[j]:-}" = '{}' ] || return 1 ;;
            *)
                [ "${ST_Q[j]}${ST_G[j]}" = 00 ] || return 1
                case "$MW_FREE" in *" ${ST_W[j]} "*) return 0 ;; esac
                return 1
                ;;
        esac
        j=$((j + 1))
    done
    return 1
}
mention_only_wide() {
    local k j h sg=-1 cw=-1 w t kind='' ops=0
    local -a mw_kind
    st_tokenize "$cmd" || return 1
    [ "$ST_ANSIC$ST_COMMENT" = 00 ] || return 1
    if [ "$ST_SUBST" = 1 ]; then
        st_procsub_only || return 1
    else
        k=0
        while [ "$k" -lt "$ST_NSEG" ]; do
            case "${ST_SEP[k]}" in '(' | ')') return 1 ;; esac
            k=$((k + 1))
        done
    fi
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        if [ "${ST_S[k]}" != "$sg" ]; then
            [ "$sg" -lt 0 ] || mw_kind[sg]=$kind
            sg=${ST_S[k]}; cw=-1; kind=''; ops=0
            if [ "$ST_SUBST" = 1 ] && [ "$sg" -gt 0 ] && [ "${ST_SEP[sg - 1]}" = ')' ]; then
                h=$((sg - 2))
                while [ "$h" -ge 2 ] && [ "${ST_SEP[h - 1]}" = ')' ]; do h=$((h - 2)); done
                [ "${mw_kind[h]:-}" = free ] || return 1
                cw=$k; kind=free
            fi
        fi
        w=${ST_W[k]}
        case "${ST_RO[k]}" in
            *'>&') case "$w" in *[!0-9-]* | '') return 1 ;; esac ;;
            *'>' | *'>|') [ "$w" = /dev/null ] || return 1 ;;
        esac
        if [ "${ST_X[k]}" = 1 ]; then
            [[ ! $w =~ \$(\{[A-Za-z_][A-Za-z0-9_]*\}|[A-Za-z_][A-Za-z0-9_]*|\?)\[ ]] || return 1
            t=$w
            t=${t//'$?'/}
            while [[ $t =~ $CMDPOS_REF_RE ]]; do t="${BASH_REMATCH[1]}${BASH_REMATCH[3]}"; done
            case "$t" in *'$'[A-Za-z0-9_\{\(\[\!\@\#\$\*\?\+=\~^-]*) return 1 ;; esac
        fi
        if [ -n "${ST_RO[k]}" ]; then
            k=$((k + 1))
            continue
        fi
        if [ "$kind" = free ] && [ "${ST_W[cw]}" = echo ] && [[ $w =~ ^[a-zA-Z_][a-zA-Z0-9_]*=\$\?$ ]]; then
            k=$((k + 1))
            continue
        fi
        if [ "${ST_A[k]}" = 1 ]; then
            [ "$cw" -lt 0 ] || [ "$kind" = assign ] || return 1
            [ "${ST_X[k]}${ST_G[k]}" = 00 ] && [[ $w =~ $MW_BIND_RE ]] || return 1
            cw=$k; kind=assign
            k=$((k + 1))
            continue
        fi
        [ "$kind" != assign ] || return 1
        if [ "$cw" -ge 0 ]; then
            [ "$kind" = free ] || [ "${ST_X[k]}${ST_G[k]}" = 00 ] || return 1
            case "$kind" in
                sort)
                    case "$w" in
                        -*) [[ $w =~ ^-([bdfghiMnrRsuVz]+|k[0-9.,a-zA-Z]+|t.)$ ]] || return 1 ;;
                    esac
                    ;;
                uniq)
                    case "$w" in
                        -*) [[ $w =~ ^-[cdiuz]+$ ]] || return 1 ;;
                        *) ops=$((ops + 1)); [ "$ops" -le 1 ] || return 1 ;;
                    esac
                    ;;
                find)
                    case "$w" in
                        -exec | -execdir | -ok | -okdir | -delete | -fprint | -fprint0 | -fprintf | -fls) return 1 ;;
                    esac
                    ;;
            esac
            k=$((k + 1))
            continue
        fi
        [ "${ST_Q[k]}${ST_X[k]}${ST_G[k]}" = 000 ] || return 1
        cw=$k
        case "$w" in
            rtk | timeout)
                if [ "$w" = rtk ]; then
                    while [ "$((k + 1))" -lt "$ST_N" ] && [ "${ST_S[k + 1]}" = "$sg" ] &&
                        [ -z "${ST_RO[k + 1]}" ] && [[ ${ST_W[k + 1]} =~ ^-v+$ ]]; do
                        k=$((k + 1))
                    done
                fi
                [ "$((k + 2))" -lt "$ST_N" ] && [ "${ST_S[k + 2]}" = "$sg" ] || return 1
                [ -z "${ST_RO[k + 1]}${ST_RO[k + 2]}" ] && [ "${ST_Q[k + 1]}${ST_X[k + 1]}${ST_G[k + 1]}" = 000 ] || return 1
                if [ "$w" = rtk ]; then
                    [ "${ST_W[k + 1]}" = proxy ] || return 1
                else
                    [[ ${ST_W[k + 1]} =~ ^[0-9]+([.][0-9]+)?[smhd]?$ ]] || return 1
                fi
                k=$((k + 2))
                [ "${ST_A[k]}" = 0 ] || return 1
                cw=-1
                continue
                ;;
            xargs) xargs_reader "$k" || return 1; kind=free ;;
            sed) st_sed_args "$k" 0 || return 1; kind=strict ;;
            git | /usr/bin/git) cmdpos_git "$k" || return 1; kind=strict ;;
            printf)
                j=$((k + 1))
                while [ "$j" -lt "$ST_N" ] && [ -n "${ST_RO[j]}" ]; do j=$((j + 1)); done
                [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ] || return 1
                [ "${ST_X[j]}${ST_G[j]}${ST_A[j]}" = 000 ] || return 1
                case "${ST_W[j]}" in -*) return 1 ;; esac
                t=${ST_W[j]//%%/}
                while [[ $t =~ %[-0-9.]*[sbq] ]]; do t=${t/"${BASH_REMATCH[0]}"/}; done
                case "$t" in *%*) return 1 ;; esac
                kind=free
                ;;
            sort) kind='sort' ;;
            uniq) kind='uniq' ;;
            find) kind='find' ;;
            gh)
                [ "$((k + 2))" -lt "$ST_N" ] && [ "${ST_S[k + 2]}" = "$sg" ] || return 1
                [ -z "${ST_RO[k + 1]}${ST_RO[k + 2]}" ] || return 1
                case "${ST_W[k + 1]}" in pr | issue | run) ;; *) return 1 ;; esac
                case "${ST_W[k + 2]}" in view | list | status | checks | diff) ;; *) return 1 ;; esac
                j=$((k + 1))
                while [ "$j" -lt "$ST_N" ] && [ "${ST_S[j]}" = "$sg" ]; do
                    [ -n "${ST_RO[j]}" ] || [[ ! ${ST_W[j]} =~ ^(-[a-zA-Z]*w|--w) ]] || return 1
                    j=$((j + 1))
                done
                kind=strict
                ;;
            *)
                case "$MW_FREE" in *" $w "*) kind=free ;; *) return 1 ;; esac
                ;;
        esac
        k=$((k + 1))
    done
    return 0
}
if cmdpos_clean || git_read_to_file || mention_only_wide; then
    [ "${edhook_pending:-0}" = 1 ] && edhook_deny
    exit 0
fi

_c_ops_to_nl "$flat"
simple=$REPLY
runs=0
chdir=0
wrapped=0
bare_runs=0
if [ "$rtk_proxy" = 1 ]; then runs=1; wrapped=1; bare_runs=1; fi
rgword=0
rgrun=0
while IFS= read -r line; do
    read -r -a w <<<"$line"
    i=0
    skip_opts=0
    while [ "$i" -lt "${#w[@]}" ]; do
        x=${w[$i]}
        case "$x" in ''|*[!0-9]*) ;; *) i=$((i + 1)); continue ;; esac
        case "$x" in
            [A-Za-z_]*=*) wrapped=1 ;;
            if|then|else|elif|do|while|until|'!'|'{'|'}') skip_opts=1 ;;
            time|command|builtin|nohup|nice|stdbuf|sudo|env|exec|timeout|xargs) skip_opts=1; runs=1; wrapped=1 ;;
            -C*|-D*|--chdir*|--directory*) [ "$skip_opts" -eq 1 ] || break; chdir=1 ;;
            -*|[0-9]*) [ "$skip_opts" -eq 1 ] || break ;;
            *) break ;;
        esac
        i=$((i + 1))
    done
    [ "$i" -lt "${#w[@]}" ] || continue
    cw=${w[$i]}
    case "${cw##*/}" in
        bash|sh|zsh|dash|ksh|mksh|busybox|toybox|source|.|eval) runs=1; bare_runs=1 ;;
        cd|pushd|popd) chdir=1 ;;
    esac
    case "$cw" in /dev/null|scripts/cr|scripts/handover) ;; */*|pr-check*) runs=1 ;; esac
    is_target "${cw##*/}" && runs=1
    is_htarget "${cw##*/}" && runs=1
done <<<"$simple"
# shellcheck disable=SC2086 # split into words on purpose; set -f is on
for x in $simple; do
    case "${x##*/}" in
        source|.) runs=1 ;;
        bash|sh|zsh|dash|ksh|mksh|busybox|toybox|eval) runs=1; bare_runs=1 ;;
        time|command|builtin|nohup|nice|stdbuf|sudo|env|exec|timeout|xargs) runs=1; wrapped=1; bare_runs=1 ;;
    esac
    case "$x" in
        -exec|-ok) runs=1 ;;
        -execdir|-okdir) runs=1 ;;
    esac
    [[ "$x" =~ ^[[:upper:]_][[:upper:][:digit:]_]*= ]] && wrapped=1
    [ "${x##*/}" != rg ] || rgword=1
    case "$x" in --pre | --pre=* | --hostname-bin | --hostname-bin=*) rgrun=1 ;; esac
done
[ "$rgword$rgrun" != 11 ] || { runs=1; wrapped=1; bare_runs=1; }
while IFS= read -r line; do
    read -r -a lw <<<"$line"
    j=0
    while [ "$j" -lt "${#lw[@]}" ]; do
        case "${lw[$j]}" in
            -execdir|-okdir)
                nextw=${lw[$((j + 1))]:-}
                case "${nextw##*/}" in
                    ''|bash|sh|zsh|dash|ksh|mksh|busybox|toybox|source|.|eval|time|command|builtin|nohup|nice|stdbuf|sudo|env|exec|timeout|xargs)
                        chdir=1 ;;
                    *)
                        case "$nextw" in
                            */*) chdir=1 ;;
                            *)
                                case "${nextw##*/}" in
                                    grep|cat|head|tail|wc|ls|stat|file|sha256sum|md5sum)
                                        is_target "${nextw##*/}" && chdir=1 ;;
                                    *) chdir=1 ;;
                                esac
                                ;;
                        esac
                        ;;
                esac
                ;;
        esac
        j=$((j + 1))
    done
done <<<"$simple"
[[ "$flat" =~ -(exec|execdir|ok|okdir)[[:space:]]+[^[:space:]]*\{\} ]] && bare_runs=1
[ "$runs" -eq 1 ] || { [ "${edhook_pending:-0}" = 1 ] && edhook_deny; exit 0; }

himmel_anchor_prefix=0
case "$flat" in
    *[\;\&\|\(\)\<\>\`]*|*$'\n'*) ;;
    *)
        if [ "$wrapped" -eq 0 ]; then
            case "$cmd" in
                *HIMMEL_REPO*)
                    rest=$cmd
                    n=0
                    while :; do
                        case "$rest" in *HIMMEL_REPO*) ;; *) break ;; esac
                        n=$((n + 1))
                        rest=${rest#*HIMMEL_REPO}
                    done
                    # shellcheck disable=SC1003 # literal quote/backslash match, not an escape
                    case "$cmd" in *"'"*|*'\'*) n=0 ;; esac
                    if [ "$n" -eq 1 ]; then
                        before=${cmd%%HIMMEL_REPO*}
                        after=${cmd#*HIMMEL_REPO}
                        # shellcheck disable=SC2016 # literal text match, never expanded
                        case "$before" in
                            *'"${')
                                head=${before%???}
                                case "$head" in
                                    ''|*[[:space:]])
                                        case "$after" in
                                            '}'/*'..'*|'}'/*'$'*) ;;
                                            '}'/*) himmel_anchor_prefix=1 ;;
                                        esac
                                        ;;
                                esac
                                ;;
                            *'${')
                                head=${before%??}
                                case "$head" in
                                    ''|*[[:space:]])
                                        case "$after" in
                                            '}'/*'..'*|'}'/*'$'*) ;;
                                            '}'/*) himmel_anchor_prefix=1 ;;
                                        esac
                                        ;;
                                esac
                                ;;
                            *'"$')
                                head=${before%??}
                                case "$head" in
                                    ''|*[[:space:]])
                                        case "$after" in
                                            *'..'*|*'$'*) ;;
                                            /*) himmel_anchor_prefix=1 ;;
                                        esac
                                        ;;
                                esac
                                ;;
                            *'$')
                                head=${before%?}
                                case "$head" in
                                    ''|*[[:space:]])
                                        case "$after" in
                                            *'..'*|*'$'*) ;;
                                            /*) himmel_anchor_prefix=1 ;;
                                        esac
                                        ;;
                                esac
                                ;;
                        esac
                    fi
                    ;;
            esac
        fi
        ;;
esac

if [ "$himmel_anchor_prefix" -eq 1 ]; then
    himmel_repo_ok=0
    case "${HIMMEL_REPO:-}" in
        /*) [ -f "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh" ] && himmel_repo_ok=1 ;;
    esac
    if [ "$himmel_repo_ok" -eq 0 ]; then
        deny "HIMMEL_REPO is unset, empty, not absolute, or its checkout has no scripts/cr/pr-check-step0.sh, so the \"\$HIMMEL_REPO/...\" anchor-prefix exemption cannot be trusted; export HIMMEL_REPO to himmel's primary checkout in your launching shell, or run the canonical fence non-anchor form."
    fi
fi

glob_is_literal_elsewhere() {
    local raw=$1 rel=$2 dir
    [ "$chdir" -eq 0 ] || return 1
    case "${rel##*/}" in *[][*?]*) ;; *) return 1 ;; esac
    case "$rel" in
        */*)
            dir=${raw%/*}
            case "$dir" in *[][*?{}~\$]*|*..*|*//*|*/./*) return 1 ;; esac
            shopt -s nocasematch
            case "/${rel%/*}" in
                */cr|*/scripts/cr/*|*/scripts/handover|*/scripts/handover/console-kit|*/scripts/handover/chief-kit)
                    shopt -u nocasematch; return 1 ;;
            esac
            shopt -u nocasematch
            return 0
            ;;
        '*') [ "$bare_runs" -eq 0 ] ;;
        *) return 1 ;;
    esac
}

hit=0
unresolved=""
scan_flat=$flat
scrub_inert_readers() {
    local s k w cw inert sealed any=0 sfacc='' sfsep='' rgcfg=0 sftxt nxt
    local -a seg_cw seg_inert seg_sealed seg_txt
    [ "$PR_TOKENIZED" = 1 ] || return 0
    st_tokenize "$cmd" || return 0
    [ "$ST_SUBST$ST_HEREDOC$ST_ANSIC$ST_COMMENT" = 0000 ] || return 0
    [ "$ST_NSEG" -gt 1 ] || return 0
    case "$cmd" in *RIPGREP*) rgcfg=1 ;; esac
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        case "${ST_SEP[s]}" in '(' | ')') return 0 ;; esac
        seg_inert[s]=0
        s=$((s + 1))
    done
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        s=${ST_S[k]}
        [ -n "${ST_RO[k]}" ] || [ -n "${seg_cw[s]:-}" ] || seg_cw[s]=$k
        seg_txt[s]="${seg_txt[s]:-} ${ST_RO[k]}${ST_W[k]}"
        k=$((k + 1))
    done
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        cw=${seg_cw[s]:-}
        inert=0
        if [ -n "$cw" ] && [ "${ST_A[cw]}${ST_Q[cw]}${ST_X[cw]}${ST_G[cw]}" = 0000 ]; then
            w=${ST_W[cw]}
            case "$w" in
                sed) st_sed_args "$cw" 0 && inert=1 ;;
                git | /usr/bin/git) git_mentions_only "$cw" && inert=1 ;;
                rg) [ "$rgcfg" = 0 ] && inert=1 ;;
                uniq) ;;
                *) case "$PR_READERS" in *" $w "*) inert=1 ;; esac ;;
            esac
        fi
        seg_inert[s]=$inert
        s=$((s + 1))
    done
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        s=${ST_S[k]}
        w=${ST_W[k]}
        if [ "${seg_inert[s]}" = 1 ]; then
            case "${ST_RO[k]}" in
                *'>&') case "$w" in *[!0-9-]* | '') seg_inert[s]=0 ;; esac ;;
                *'>' | *'>|') [ "$w" = /dev/null ] || seg_inert[s]=0 ;;
            esac
            if [ "${ST_W[seg_cw[s]]}" = rg ] && [ "$k" -ne "${seg_cw[s]}" ]; then
                case "$w" in --pre* | --hostname-bin*) seg_inert[s]=0 ;; esac
                [ "${ST_X[k]}" = 0 ] || seg_inert[s]=0
                if [ "${ST_G[k]}" = 1 ]; then
                    case "$w" in [A-Za-z0-9_./]*) ;; *) seg_inert[s]=0 ;; esac
                fi
            fi
        fi
        k=$((k + 1))
    done
    k=0
    while [ "$k" -lt "$ST_N" ]; do
        s=${ST_S[k]}
        if [ "${seg_inert[s]}" = 0 ]; then
            w=${ST_W[k]}
            case "${w%%=*}" in
                PATH | BASH_ENV | ENV | IFS | SHELLOPTS | BASHOPTS | CDPATH | GLOBIGNORE | PS4 | \
                    PROMPT_COMMAND | HOME | XDG_CONFIG_HOME | PAGER | GIT_* | RIPGREP* | LD_*) return 0 ;;
            esac
            if [ -z "${ST_RO[k]}" ]; then
                case "$w" in
                    '{' | '}' | do | done | then | fi | else | elif | 'esac' | [A-Za-z_]*'['*)
                        return 0 ;;
                esac
                case "$w" in
                    alias | unalias | function | eval | source | . | hash | enable | builtin | command | exec | trap | \
                        shopt | set | unset | readonly | declare | typeset | local | export | read | map[f]ile | read[a]rray | \
                        getopts | let | select | coproc | wait)
                        return 0 ;;
                    printf)
                        nxt=$((k + 1))
                        while [ "$nxt" -lt "$ST_N" ] && [ "${ST_S[nxt]}" = "$s" ]; do
                            case "${ST_W[nxt]}" in -v*) return 0 ;; esac
                            nxt=$((nxt + 1))
                        done ;;
                esac
            fi
        fi
        k=$((k + 1))
    done
    s=$((ST_NSEG - 1))
    while [ "$s" -ge 0 ]; do
        sealed=0
        if [ "${seg_inert[s]}" = 1 ]; then
            case "${ST_SEP[s]}" in
                '' | ';' | '&&' | '||' | nl) sealed=1 ;;
                '|' | '|&') [ "${seg_sealed[s + 1]:-0}" = 1 ] && sealed=1 ;;
            esac
        fi
        seg_sealed[s]=$sealed
        s=$((s - 1))
    done
    s=0
    while [ "$s" -lt "$ST_NSEG" ]; do
        if [ "${seg_sealed[s]}" = 1 ]; then
            any=1
        else
            sftxt=${seg_txt[s]:-}
            sfacc="$sfacc$sfsep${sftxt# }"
            sfsep=' ; '
        fi
        s=$((s + 1))
    done
    [ "$any" = 1 ] || return 0
    _c_unquote "$sfacc"
    scan_flat=$REPLY
    return 0
}
scrub_inert_readers
for word in $scan_flat; do
    case "$word" in *[cC][rR]/*|*[hH]andover/*) ;; *) continue ;; esac
    if [ "$himmel_anchor_prefix" -eq 1 ]; then
        # shellcheck disable=SC2016 # literal text match, never expanded
        case "$word" in '$HIMMEL_REPO/'*|'${HIMMEL_REPO}/'*) continue ;; esac
    fi
    case "$word" in
        *[][*?~\$\(\`]*|*'{'*|*'}'*) hit=1; unresolved=$word ;;
        /*) ;;
        *[[:upper:]]*) hit=1; unresolved=$word ;;
    esac
done
entries=""
hentries=""
KIT_OLD=scripts/handover/console-kit
KIT_NEW=scripts/handover/chief-kit
kit_new_spelled=0 kit_old_spelled=0
_c_ops_eq_to_nl "$scan_flat"
for tok in $REPLY; do
    if [ "$himmel_anchor_prefix" -eq 1 ]; then
        # shellcheck disable=SC2016 # literal text match, never expanded
        case "$tok" in '$HIMMEL_REPO/'*|'${HIMMEL_REPO}/'*) continue ;; esac
    fi
    case "$tok" in /*|'~'*) continue ;; esac
    case "$tok" in
        *'$'[A-Za-z_'{']*)
            if [[ $mentions = 1 || ( $gate_cwd = 1 && ( $bare_runs = 1 || $tok = */* ) ) ]] || uses_gate_var "$tok"; then
                hit=1; unresolved=$tok
            fi ;;
    esac
    case "$tok" in *'{'*|*'}'*) ! names_target "$tok" || { hit=1; unresolved=$tok; } ;; esac
    raw=$tok
    while :; do
        case "$tok" in *'{'*) ;; *) break ;; esac
        rest=${tok##*'{'}
        case "$rest" in *'}'*) ;; *) break ;; esac
        case "${rest%%'}'*}" in
            ?*) case "${rest%%'}'*}" in *,*|*..*) ;; *) tok=${tok%'{'*}%${rest%%'}'*}%${rest#*'}'}; continue ;; esac ;;
        esac
        tok=${tok%'{'*}'*'${rest#*'}'}
    done
    case "$tok" in *'{'*'}'*) hit=1; unresolved=$tok ;; esac
    norm "$tok"; rel=$REPLY
    if is_target "${rel##*/}" && ! glob_is_literal_elsewhere "$raw" "$rel"; then
        hit=1
        case "$rel" in
            scripts/cr/*)
                e=${rel#scripts/cr/}
                case " $TARGETS " in
                    *[[:space:]]"$e"[[:space:]]*)
                        case " $entries " in *" $e "*) ;; *) entries="$entries $e" ;; esac ;;
                    *) unresolved=$tok ;;
                esac
                ;;
            *) unresolved=$tok ;;
        esac
    elif is_htarget "${rel##*/}" && ! glob_is_literal_elsewhere "$raw" "$rel"; then
        hit=1
        case " $HTARGETS " in
            *[[:space:]]"$rel"[[:space:]]*)
                case "$rel" in
                    "$KIT_OLD"/*) rel=$KIT_NEW/${rel#"$KIT_OLD"/}; kit_old_spelled=1 ;;
                    "$KIT_NEW"/*) kit_new_spelled=1 ;;
                esac
                case " $hentries " in *" $rel "*) ;; *) hentries="$hentries $rel" ;; esac ;;
            *) unresolved=$tok ;;
        esac
    fi
done
split_operand() {
    local s="$1" c i=0 n q=''
    n=${#s}
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        case "$q$c" in
            "''"|'""') q='' ;;
            \'|\") q=$c ;;
            \\|\"\\) i=$((i + 1)) ;;
            ' '|$'\t') break ;;
        esac
        i=$((i + 1))
    done
    printf '%s' "${s:0:i}"
}
ENV_SPLIT_NEST_CAP=32
ENV_SPLIT_DEPTH=0
ENV_SPLIT_CAPPED=0
env_split_option() {
    local i j e w sk sg b k x depth=$ENV_SPLIT_DEPTH
    local -a nm=() nb=() pp=() fc=() fl=() wr=()
    if [ "$depth" -gt "$ENV_SPLIT_NEST_CAP" ]; then
        ENV_SPLIT_CAPPED=1
        return 0
    fi
    st_tokenize "$1" || return 0
    [ "$ST_ANSIC" = 0 ] || return 0
    i=0
    while [ "$i" -lt "$ST_N" ]; do
        j=$i
        i=$((i + 1))
        [ -z "${ST_RO[$j]}" ] || continue
        sg=${ST_S[$j]}
        w=${ST_W[$j]}
        if [ -z "${fc[sg]-}" ]; then
            case "$w" in
                [A-Za-z_]*=*) ;;
                if | then | else | elif | while | until | do | '{' | '!') ;;
                -* | env | command | exec | nohup | sudo | time) wr[sg]=1 ;;
                *) fc[sg]=$w ;;
            esac
        fi
    done
    sg=$((ST_NSEG - 1))
    while [ "$sg" -gt 0 ]; do
        if [ -n "${wr[sg]-}${fc[sg]-}" ]; then
            case "${wr[sg]-}${fc[sg]-}" in
                grep | egrep | fgrep | wc | which | type | echo | printf) ;;
                cat | head | tail | cut | uniq | tr | nl | fold | column | rev | tac) ;;
                true | false | : | test | '[' | cd | set | pwd | for | case | select | fi | done | 'esac' | '}') ;;
                *) fl[sg]=1 ;;
            esac
        fi
        if [ "${fl[sg]-}" = 1 ]; then
            case "${ST_SEP[sg - 1]-}" in
                '|' | '|&') pp[sg - 1]=1; fl[sg - 1]=1 ;;
                '(') fl[sg - 1]=1 ;;
                ';' | '&' | '&&' | '||' | nl)
                    k=$((sg - 1))
                    while [ "$k" -ge 0 ]; do
                        # shellcheck disable=SC2016
                        case "${ST_SEP[k]-}" in
                            '$(' | '`' | '<(' | '>(') break ;;
                            '|' | '|&') pp[k]=1; fl[k]=1 ;;
                        esac
                        k=$((k - 1))
                    done
                    ;;
            esac
        fi
        sg=$((sg - 1))
    done
    i=0
    while [ "$i" -lt "$ST_N" ]; do
        e=$i
        i=$((i + 1))
        w=${ST_W[$e]}
        if [ -z "${ST_RO[$e]}" ]; then
            sg=${ST_S[$e]}
            [ "${pp[sg]-}" != 1 ] || nm[sg]=1
            if [ "${nm[sg]-}" = 1 ]; then
                nb[sg]="${nb[sg]-} $w"
            else
                x=${w##*/}
                case "${x%.exe}" in
                    eval) nm[sg]=1 ;;
                    bash|sh|zsh|dash|ksh|mksh|ash|yash|posh) nm[sg]=0 ;;
                    --*) ;;
                    -*c*) [ "${nm[sg]-}" != 0 ] || nm[sg]=1 ;;
                esac
            fi
        fi
        [ "${w##*/}" = env ] || continue
        sk=0
        j=$i
        while [ "$j" -lt "$ST_N" ] && [ "${ST_S[$j]}" = "${ST_S[$e]}" ]; do
            w=${ST_W[$j]}
            [ "${ST_G[$j]}${ST_X[$j]}" = 00 ] || return 0
            if [ -n "${ST_RO[$j]}" ]; then j=$((j + 1)); continue; fi
            j=$((j + 1))
            if [ "$sk" -eq 1 ]; then sk=0; continue; fi
            case "$w" in
                --) break ;;
                --s*) return 0 ;;
                --u*=*|--c*=*|--a*=*) ;;
                --u*|--c*|--a*) sk=1 ;;
                --*) ;;
                -*S*) return 0 ;;
                -*[uCa]) sk=1 ;;
                -*|*=*) ;;
                *) break ;;
            esac
        done
    done
    for b in ${nb[@]+"${nb[@]}"}; do
        ENV_SPLIT_DEPTH=$((depth + 1))
        if env_split_option "$b"; then
            ENV_SPLIT_DEPTH=$depth
            return 0
        fi
        ENV_SPLIT_DEPTH=$depth
    done
    return 1
}
split_unresolvable_mention() {
    local s sw sx uw rest tail op env_seen=0
    env_split_option "$1" || return 1
    s=${1//[;&|$'\n']/ }
    read -r -a sw <<<"$s"
    tail=$s
    for sx in ${sw[@]+"${sw[@]}"}; do
        rest="$sx${tail#*"$sx"}"
        tail=${tail#*"$sx"}
        uw=${sx//[\'\"\\]/}
        if [ "$env_seen" -eq 0 ]; then
            uw=${uw##*[\(\`\\\{\$]}
            [ "${uw##*/}" = env ] && env_seen=1
            continue
        fi
        case "$uw" in --s*) ;; --*) continue ;; -*S*) ;; *) continue ;; esac
        case "$uw" in
            --s*=*) op=${rest#*=} ;;
            --s*|-*S)
                op=${rest#"$sx"}
                op=${op#"${op%%[![:blank:]]*}"} ;;
            *) op=${rest#*S} ;;
        esac
        op=$(split_operand "$op")
        case "$op" in *\\*|*'#'*|*'$'*|*$'\v'*|*$'\f'*|*$'\r'*) ;; *) continue ;; esac
        names_target "${rest//[\'\"\\]/}" && return 0
    done
    return 1
}
herestring_split_mention() {
    local k op hw w i=0
    [[ $1 == *'<<<'* ]] || return 1
    read -r -a hw <<<"${1%%<<<*}"
    while [ "$i" -lt "${#hw[@]}" ] && [[ ${hw[$i]} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do i=$((i + 1)); done
    w=${hw[$i]-}
    case "$1" in
    *'|'*|*\$\(*|*'`'*|*'<('*|*'>('*) ;;
    *) case "${w##*/}" in grep|cat|wc|head|tail|tee|diff|cmp) return 1 ;; esac ;;
    esac
    k=$1
    while [[ $k == *'<<<'* ]]; do
        k=${k#*<<<}
        op=$(split_operand "${k#"${k%%[![:blank:]]*}"}")
        case "$op" in \"*\"|\'*\') op=${op:1:${#op}-2} ;; esac
        split_unresolvable_mention "$op" && return 0
    done
    return 1
}
if [ "$hit" -eq 0 ] && [ "$mentions" -eq 1 ] && [ "$wrapped" -eq 1 ] \
    && { split_unresolvable_mention "$cmd" || herestring_split_mention "$cmd" || [ "$ENV_SPLIT_CAPPED" -eq 1 ]; }; then
    if [ "$ENV_SPLIT_CAPPED" -eq 1 ]; then
        deny "a shell body nested more than $ENV_SPLIT_NEST_CAP levels deep (eval / bash -c inside eval / bash -c) is not re-read past that depth, so an env -S inside it cannot be ruled out; flatten the command or run the guarded target by its literal spelling."
    fi
    deny "an env -S / --split-string string naming a guarded target cannot be fully resolved (a backslash escape, '#' or '\$' - GNU env -S: \\c ignores the rest, '#' comments, \${VAR} expands), so which script runs is unprovable; run the target by its literal spelling with no env -S wrapper."
fi
if [ "$envs_deferred" = 1 ] && [ "$PR_GIT_UNSAFE" = 1 ] && { [ "$mentions" = 1 ] || [ "$PR_GIT_EXEC" = 1 ]; }; then
    shown=${cmd//$'\n'/ }
    shown=${shown:0:200}
    deny "git execution/config options or ambiguous option-value boundaries cannot be proven to be pathspec mentions (a guarded script is named, or the option runs a program whatever the pathspec); drop the option or run the script as its own literal command."
fi
# shellcheck disable=SC2016 # a jq program, never expanded by bash
AST_JQ='def lit: .t == "lit" and (.g | not);
  def outw: (.op | test(">")) and ((.op == ">&" and .w != null and .w.t == "lit" and (.w.v | test("^([0-9]+-?|-)$"))) | not);
  def safew: .w != null and (((.w | lit) and ((.w.v | test("cr/|handover/"; "i")) | not)) or (.w.t == "dyn" and (.w.raw | test("^\"\\$\\{?[A-Za-z_][A-Za-z0-9_]*\\}?\"$"))));
  def emitter: (.prog == "echo" or .prog == "printf") and all(.argv[]; lit);
  def danger: test("^(PATH|BASH_ENV|ENV|IFS|CDPATH|HOME|PWD|OLDPWD|SHELLOPTS|BASHOPTS|GLOBIGNORE|PS4|PROMPT_COMMAND|HIMMEL_REPO|BASH_CMDS|BASH_ALIASES|LD_.*|GIT_.*|GH_.*|BROWSER|PAGER|MANPAGER|EDITOR|VISUAL|XDG_CONFIG_HOME|BASH_FUNC.*|path|cdpath|fpath|manpath|module_path)$");
  def gitro: ["status", "log", "diff", "show", "grep", "ls-files", "ls-tree", "rev-parse", "rev-list", "blame", "cat-file", "merge-base", "diff-tree"];
  def noopt: .t == "lit" and ((.g | not) or (.v | test("^[A-Za-z0-9_./]")));
  def gitread: .argv[1:] as $a
    | (if ($a[0].v // "") == "-C" then 2 else 0 end) as $s
    | all($a[:$s + 1][]; lit) and all($a[]; noopt) and ($a[$s] != null) and ($a[$s].v as $v | any(gitro[]; . == $v))
      and all($a[$s:][]; .v | test("^(-[^-]*O|-x$|--(o|exec|extcmd|ext-|textc|filt|upload-p|receive-p))") | not);
  def rgread: $rgc == "" and all(.argv[]; noopt) and all(.argv[1:][]; .v | test("^--(pre|hostname-bin|search-zip)|^-[^-]*z") | not);
  def ok: .opaque == null and ((.via // []) | length) == 0
    and ((((.assigns // []) | length) == 0) or (.prog == null and all(.assigns[]; danger | not)))
    and (. as $c | all(.redirs[]; (outw | not) or (.w != null and (.w | lit) and .w.v == "/dev/null") or ($ment == 0 and safew and ($c | emitter))))
    and (if .prog == null then true
         elif ((.argv[0] // {t: "dyn"}) | lit and (.v | contains("/") | not)) | not then false
         elif .prog == "bash" or .prog == "sh" then
             (.argv[1] // null) as $a
             | $a != null and ($a | lit) and ($a.v == $ar or $a.v == $rel)
         elif .prog == "printf" then
             (.argv[1] // null) as $a | $a == null or (($a | lit) and ($a.v | startswith("-") | not)
               and ($a.v | test("%[^a-zA-Z%]*[hlLqjzt]*n") | not))
         elif .prog == "gh" then
             (.argv | length) >= 3 and all(.argv[]; lit and (.v | test("^(-[a-zA-Z]*w|--w)") | not))
             and (.argv[1].v as $s | any("pr", "issue", "run"; . == $s))
             and (.argv[2].v as $s | any("view", "list", "status", "checks", "diff"; . == $s))
         elif .prog == "sort" then
             all(.argv[1:][]; lit and ((.v | test("^-([bdfgiMnrRsuVz]+|k[0-9.,a-zA-Z]+|t.)$")) or (.v | startswith("-") | not)))
         elif .prog == "uniq" then
             all(.argv[1:][]; lit and ((.v | test("^-[cdiuz]+$")) or (.v | startswith("-") | not)))
             and ([.argv[1:][] | select(.v | startswith("-") | not)] | length) <= 1
         elif .prog == "sed" then
             (.argv | length) >= 3 and (.argv[1] | lit and .v == "-n")
             and (.argv[2] | lit and (.v | test("^([0-9]+|\\$)(,([0-9]+|\\$))?p$")))
             and all(.argv[3:][]; lit and (.v | startswith("-") | not))
         elif .prog == "git" then gitread
         elif .prog == "rg" then rgread
         else .prog as $p | any("grep", "egrep", "fgrep", "cat", "head", "tail", "wc", "ls", "cut", "tr", "nl", "jq", "echo", "cd", "mkdir", "true", ":"; . == $p)
         end);
def writes: any(.[]; any(.redirs[]; outw and ((.w != null and (.w | lit) and .w.v == "/dev/null") | not)));
if all(.[]; ok) | not then "legacy"
elif any(.[]; .prog == "git") and any(.[]; .prog == "mkdir") then "legacy"
elif writes and (all(.[]; (.prog == "echo" or .prog == "printf") or (.prog == null and ((.assigns // []) | length) > 0)) | not) then "legacy"
elif any(.[]; (.prog == "bash" or .prog == "sh") and .argv[1].v == $rel) then
    (if any(.[]; .prog == "cd") then "legacy" else "data-rel" end)
else "data" end'
SHFMT_NOTED=0
ast_data_only() {
    local lib pos verdict here j jj
    local rel=scripts/handover/chief-kit/append-results.sh anchor=${HIMMEL_REPO:-}
    anchor=${anchor%/}
    [ -n "$anchor" ] || return 1
    _c_join_continuations "$cmd"
    j=$REPLY
    # shellcheck disable=SC2016 # literal patterns, never expanded
    case "$j" in *'@P'* | *'(('* | *'$['* | *'[['* | *'$('* | *'`'* | *'<('* | *'>('*) return 1 ;; esac
    # shellcheck disable=SC2016 # literal patterns, never expanded
    case "$j" in *'*('* | *'?('* | *'+('* | *'@('* | *'!('* | *'${('* | *'${~'* | *'$~'*) return 1 ;; esac
    [[ "$j" =~ [^[:space:]\;\&\|\<\>\(]\([^\)]*\)([[:space:]\;\&\|\<\>]|$) ]] && return 1
    [[ "$j" =~ \$\{[^}]*\[ ]] && return 1
    # shellcheck disable=SC2016 # literal pattern, never expanded
    case "$j" in *'${!'*) return 1 ;; esac
    [[ "$j" =~ \$\{[^}:]+:[^-=+?] ]] && return 1
    jj=$j
    while [[ "$jj" =~ [[:alnum:]_]\[[0-9]+\]\+?= ]]; do jj=${jj/"${BASH_REMATCH[0]}"/}; done
    [[ "$jj" =~ [[:alnum:]_]\[.*\]\+?= ]] && return 1
    [[ "$j" =~ (^|[^[:alnum:]_])(for|select)[[:space:]]+([[:alnum:]_]*[[:upper:]]|(path|cdpath|fpath|manpath|module_path)([^[:alnum:]_]|$)) ]] && return 1
    lib=${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh
    # shellcheck source=../lib/bash-ast.sh
    { [ -r "$lib" ] && . "$lib"; } 2>/dev/null || return 1
    if ! command -v shfmt >/dev/null 2>&1; then
        [ "$SHFMT_NOTED" = 1 ] || echo "guard-pr-check-literal: shfmt not on PATH, so this command is judged by its text alone. $BASH_AST_SHFMT_INSTALL" >&2
        SHFMT_NOTED=1
        return 1
    fi
    pos=$(bash_ast_positions "$cmd" 2>/dev/null) || return 1 # swallow-ok: any failure keeps the text scan
    verdict=$(printf '%s' "$pos" | jq -r --arg ar "$anchor/$rel" --arg rel "$rel" --argjson ment "$mentions" --arg rgc "${RIPGREP_CONFIG_PATH:-}" "$AST_JQ" 2>/dev/null) || return 1 # swallow-ok: a jq failure keeps the text scan
    case "$verdict" in
    data) return 0 ;;
    data-rel)
        here=$(jq -r '. + "."' <<<"$cwd_json" 2>/dev/null) || return 1 # swallow-ok: an undecodable cwd keeps the text scan
        here=${here%.}
        case "$here" in /*) ;; *) return 1 ;; esac
        cmp -s -- "$here/$rel" "$anchor/$rel"
        ;;
    *) return 1 ;;
    esac
}
anchor_var_word() {
    local LC_ALL=C s seg w="" q n
    ar_rest="" ar_tail=""
    n=${cmd//$'\t'/}
    case "$n" in *[[:cntrl:]]*) return 1 ;; esac
    case "$cmd" in *[\;\&\|\(\)\<\>\`]*) return 1 ;; esac
    case "$head" in *'$'* | *'#'*) return 1 ;; esac
    case "$head" in '' | *' ' | *$'\t') ;; *) return 1 ;; esac
    n=${head//[!\"]/}
    [ $((${#n} % 2)) -eq 0 ] || return 1
    # shellcheck disable=SC2016 # literal text match, never expanded
    case "$before" in
        *'"${') q=1; s=${after#\}} ;;
        *'${') q=0; s=${after#\}} ;;
        *'"$') q=1; s=$after ;;
        *'$') q=0; s=$after ;;
        *) return 1 ;;
    esac
    while :; do
        if [ "$q" -eq 0 ]; then
            seg=${s%%[[:blank:]\"]*}
            w=$w$seg
            s=${s#"$seg"}
            case "$s" in
                '"'*) q=1; w=$w'"'; s=${s#\"} ;;
                *) break ;;
            esac
        else
            seg=${s%%\"*}
            [ "$seg" != "$s" ] || return 1
            w=$w$seg'"'
            s=${s#"$seg"\"}
            q=0
        fi
    done
    ar_rest=${w//\"/}
    ar_tail=$s
}
if [ "$himmel_anchor_prefix" -eq 1 ] && anchor_var_word; then
    for merge_rel in scripts/handover/merge-on-green.sh scripts/handover/merge-fork-pr.sh; do
        if [ -f "$HIMMEL_REPO/$merge_rel" ] \
            && [ "$HIMMEL_REPO$ar_rest" -ef "$HIMMEL_REPO/$merge_rel" ] \
            && ! ast_data_only; then
            deny_anchor_var "$head" "$ar_tail" "$merge_rel"
        fi
    done
fi
[ "$hit" -eq 1 ] || { [ "${edhook_pending:-0}" = 1 ] && edhook_deny; exit 0; }
if ast_data_only; then
    [ "${edhook_pending:-0}" = 1 ] && edhook_deny
    exit 0
fi
case " $entries " in
    *' pr-check-context.sh '*|*' pr-check-env.sh '*) GUARDED=$FULL_GUARDED ;;
    *)
        GUARDED='scripts/cr/anchor-handoff.sh'
        for e in $entries; do GUARDED="$GUARDED scripts/cr/$e"; done
        ;;
esac
for e in $hentries; do
    case " $GUARDED " in
        *' scripts/cr/anchor-handoff.sh '*) ;;
        *) GUARDED="$GUARDED scripts/cr/anchor-handoff.sh" ;;
    esac
    GUARDED="$GUARDED $e"
    case "$e" in
        scripts/handover/chief-kit/go.sh)
            GUARDED="$GUARDED scripts/lib/go-gate.sh scripts/lib/handover-path.sh" ;;
    esac
done

shown=${cmd//$'\n'/ }
shown=${shown:0:200}

[ -z "$unresolved" ] \
    || deny "'$unresolved' does not resolve to this root's scripts/cr/ or scripts/handover/ writer by its text alone (a glob, a variable, or a path outside the root), so the bytes it runs cannot be checked."
[ "$chdir" -eq 0 ] \
    || deny "the command changes directory, so the relative path does not resolve against the cwd the conditions are checked in. Run the cd as a call of its own first, then the script alone in the next call."
case " $entries " in
    *' write-verdicts.sh '*|*' impacted-suites.sh '*)
        if [[ "$cmd" =~ $FROM_FILE_TOKEN_RE ]]; then
            ff_val=${BASH_REMATCH[1]}
            case "$ff_val" in
                *[\;\&\|\(\)\<\>\`\$\#\'\"\*\?\[\]\~]*)
                    deny "the --from-file path '$ff_val' is not a single literal token (a shell metacharacter, quote or glob is not accepted)." ;;
            esac
        fi
        ;;
esac
case "$flat" in
    *[\;\&\|\(\)\<\>\`]*|*$'\n'*) deny "the command is not one simple command, so the bytes checked at match time are not guaranteed to be the bytes that run." ;;
esac
[ "$wrapped" -eq 0 ] \
    || deny "the command runs the script through a wrapper or a VAR= prefix (BASH_ENV, PATH, ...), which can run other code or change what runs before the checked bytes do."
[ "${edhook_pending:-0}" = 1 ] && edhook_deny

for t in git awk sort find paste wc tr comm grep; do
    command -v "$t" >/dev/null 2>&1 \
        || deny "the hook's own tool '$t' is not on PATH, so the conditions cannot be evaluated."
done

cwd=$(jq -r '. + "."' <<<"$cwd_json" 2>/dev/null) \
    || deny "the payload cwd cannot be decoded."
cwd="${cwd%.}"
case "$cwd" in
    *$'\n'*|*$'\r'*) deny "the payload cwd carries a line break, so it cannot be trusted as a path." ;;
esac

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_REPLACE_REF_BASE
gitq() { git --no-replace-objects -C "$cwd" -c core.fsmonitor=false -c core.untrackedCache=false "$@"; }

[ -n "$cwd" ] || deny "the hook payload carries no cwd, so the conditions cannot be evaluated."
[ -d "$cwd" ] || deny "the cwd ($cwd) is not a directory."

repo="${HIMMEL_REPO:-}"
[ -n "$repo" ] || deny "HIMMEL_REPO is unset or empty, so the himmel lane cannot be proven."
repo="${repo%/}"
anchor_git=$(cd -P "$repo/.git" 2>/dev/null && pwd -P) \
    || deny "HIMMEL_REPO ($repo) has no .git directory."
if ! common=$(gitq rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || [ -z "$common" ]; then
    deny "the cwd ($cwd) is not inside a git checkout."
fi
common=$(cd -P "$common" 2>/dev/null && pwd -P) \
    || deny "the cwd's git-common-dir cannot be resolved."
[ "$common" = "$anchor_git" ] \
    || deny "not the himmel lane: the cwd's git-common-dir ($common) is not HIMMEL_REPO's ($anchor_git)."

prefix=$(gitq rev-parse --show-prefix 2>/dev/null) \
    || deny "the cwd's position in its worktree cannot be read."
[ -z "$prefix" ] \
    || deny "the cwd is not the worktree root (it is '$prefix' below it), so the relative path is not himmel's copy."

kit_of() {
    local h=$1/scripts/handover
    [ ! -L "$h/chief-kit" ] && [ ! -L "$h/console-kit" ] || return 1
    if [ -d "$h/console-kit" ] && [ ! -e "$h/chief-kit" ]; then
        echo console-kit
    elif [ -d "$h/chief-kit" ] && [ ! -e "$h/console-kit" ]; then
        echo chief-kit
    else
        return 1
    fi
}
kit_words() {
    local k=$1 w kw=''
    shift
    for w in "$@"; do
        case "$w" in "$KIT_NEW"/*) w=scripts/handover/$k/${w#"$KIT_NEW"/} ;; esac
        kw="$kw $w"
    done
    printf '%s\n' "${kw# }"
}
KIT_CANON_AWK='function canon(p) { if (index(p, "scripts/handover/console-kit/") == 1) return "scripts/handover/chief-kit/" substr(p, 30); return p }'
manifest() {
    local root=$1 kit=$2 odd files execs oids modes prune_dirs g
    prune_dirs='scripts scripts/cr'
    case " $GUARDED " in
        *" $KIT_NEW/"*)
            [ -n "$kit" ] || { printf 'ODD %s\n' "scripts/handover/chief-kit or console-kit (not exactly one real kit directory)"; return 0; }
            prune_dirs="$prune_dirs scripts/handover scripts/handover/$kit" ;;
        *' scripts/handover/merge-on-green.sh '* | *' scripts/handover/merge-fork-pr.sh '*)
            prune_dirs="$prune_dirs scripts/handover" ;;
    esac
    # shellcheck disable=SC2086 # $GUARDED is a fixed, space-free word list
    g=$(kit_words "$kit" $GUARDED)
    # shellcheck disable=SC2086 # prune_dirs and $g are fixed, space-free word lists
    odd=$(cd "$root" && {
        find $prune_dirs -prune ! -type d
        find $g \( ! -type d ! -type f \) -o -name '*[[:cntrl:]]*'
    } 2>/dev/null) || return 1
    [ -z "$odd" ] || { printf 'ODD %s\n' "$(printf '%s' "$odd" | tr '\n' ' ')"; return 0; }
    # shellcheck disable=SC2086 # as above
    files=$(cd "$root" && find $g -type f 2>/dev/null) || return 1
    [ -n "$files" ] || return 1
    # shellcheck disable=SC2086 # as above
    execs=$(cd "$root" && find $g -type f -perm -100 2>/dev/null) || return 1
    oids=$(printf '%s\n' "$files" \
        | git --no-replace-objects -C "$root" -c core.fsmonitor=false hash-object --no-filters --stdin-paths 2>/dev/null) || return 1
    modes=$(awk 'NR == FNR { x[$0] = 1; next } { print (($0 in x) ? "100755" : "100644") }' \
        <(printf '%s\n' "$execs") <(printf '%s\n' "$files")) || return 1
    [ "$(printf '%s\n' "$files" | wc -l)" = "$(printf '%s\n' "$oids" | wc -l)" ] || return 1
    [ "$(printf '%s\n' "$files" | wc -l)" = "$(printf '%s\n' "$modes" | wc -l)" ] || return 1
    paste -d' ' <(printf '%s\n' "$modes") <(printf '%s\n' "$oids") \
        <(printf '%s\n' "$files" | awk "$KIT_CANON_AWK"' { print canon($0) }') | LC_ALL=C sort
}
akit='' wkit=''
case " $GUARDED " in
    *" $KIT_NEW/"*)
        akit=$(kit_of "$repo") || akit=''
        wkit=$(kit_of "$cwd") || wkit=''
        ;;
esac
[ "$kit_new_spelled" = 0 ] || [ "$wkit" = chief-kit ] \
    || deny "the command spells scripts/handover/chief-kit/, but this tree keeps its kit writers in scripts/handover/console-kit/, so the chief-kit spelling runs bytes this check never hashed."
[ "$kit_old_spelled" = 0 ] || [ "$wkit" != chief-kit ] \
    || deny "the command spells scripts/handover/console-kit/, but this tree keeps its kit writers in scripts/handover/chief-kit/ and no console-kit path exists after the move: spell it scripts/handover/chief-kit/."
if ! want=$(manifest "$repo" "$akit") || [ -z "$want" ]; then
    deny "the HIMMEL_REPO anchor's scripts/cr/ and sourced libs ($repo) cannot be read and hashed."
fi
case "$want" in ODD\ *) deny "the HIMMEL_REPO anchor carries a non-regular file or a control-character name under the guarded paths: ${want#ODD }" ;; esac
anchorq() { git --no-replace-objects -C "$repo" -c core.fsmonitor=false -c core.quotePath=false "$@"; }
head_ref=$(anchorq symbolic-ref -q HEAD 2>/dev/null) || head_ref=""
[ "$head_ref" = refs/heads/main ] \
    || deny "the HIMMEL_REPO anchor ($repo) is not on refs/heads/main (its HEAD is '${head_ref:-detached}'), so its bytes are not main's."
# shellcheck disable=SC2046,SC2086 # $GUARDED is a fixed, space-free word list
if ! committed=$(anchorq ls-tree -r --full-tree refs/heads/main -- $(kit_words "$akit" $GUARDED) 2>/dev/null \
    | awk -F'\t' "$KIT_CANON_AWK"' { split($1, m, " "); print m[1] " " m[3] " " canon($2) }' | LC_ALL=C sort) || [ -z "$committed" ]; then
    deny "refs/heads/main's guarded paths in the HIMMEL_REPO anchor ($repo) cannot be listed."
fi
[ "$want" = "$committed" ] \
    || deny "the HIMMEL_REPO anchor's working tree ($repo) under the guarded paths is not refs/heads/main's committed bytes, so it cannot serve as the base."
if ! have=$(manifest "$cwd" "$wkit") || [ -z "$have" ]; then
    deny "the worktree's scripts/cr/ and sourced libs cannot be read and hashed."
fi
case "$have" in ODD\ *) deny "a non-regular file or a control-character name sits under the guarded paths: ${have#ODD }" ;; esac
behind_main_entries_ok() {
    local wt_head mb mkit=console-kit base e s mentries rest_have rest_want
    [ "$GUARDED" != "$FULL_GUARDED" ] || return 1
    mentries=$hentries
    for e in $entries; do mentries="$mentries scripts/cr/$e"; done
    [ -n "$mentries" ] || return 1
    wt_head=$(gitq rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null) || return 1 # swallow-ok: a failure denies
    mb=$(GIT_GRAFT_FILE=/dev/null anchorq -c core.commitGraph=false merge-base refs/heads/main "$wt_head" 2>/dev/null) || return 1 # swallow-ok: a failure denies
    [ -n "$mb" ] || return 1
    case "$(anchorq ls-tree "$mb" -- "$KIT_NEW" 2>/dev/null)" in '040000 tree '*) mkit=chief-kit ;; esac # swallow-ok: a failed read keeps console-kit, whose empty listing below denies
    # shellcheck disable=SC2046,SC2086 # $mentries is a fixed, space-free word list
    base=$(anchorq ls-tree -r --full-tree "$mb" -- $(kit_words "$mkit" $mentries) 2>/dev/null \
        | awk -F'\t' "$KIT_CANON_AWK"' { split($1, m, " "); print m[1] " " m[3] " " canon($2) }' | LC_ALL=C sort) || return 1
    [ -n "$base" ] || return 1
    [ "$(printf '%s\n' "$have" | awk -v e="$mentries" 'BEGIN { split(e, a, " "); for (i in a) h[a[i]] = 1 } ($3 in h)')" = "$base" ] || return 1
    for e in $mentries; do
        # shellcheck disable=SC2016 # the entries' literal source line
        case "$e" in
            scripts/cr/anchor-handoff.sh) return 1 ;;
            scripts/cr/*) s='.'' "$_ah_d/anchor-handoff.sh" || exit 2' ;;
            scripts/handover/merge-on-green.sh | scripts/handover/merge-fork-pr.sh) s='.'' "$_ah_d/../cr/anchor-handoff.sh" || exit 2' ;;
            scripts/handover/chief-kit/go.sh | scripts/handover/chief-kit/write-verdict.sh \
                | scripts/handover/chief-kit/chief-wait.sh) s='.'' "$_ah_d/../../cr/anchor-handoff.sh" || exit 2' ;;
            *) return 1 ;;
        esac
        # shellcheck disable=SC2016 # the entries' literal `_ah_d` line
        anchorq cat-file blob "$mb:$(kit_words "$mkit" "$e")" 2>/dev/null \
            | awk -v c='case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac' \
                -v s="$s" '
                d { next }
                /^[ \t]*(#|$)/ { next }
                n == 0 && /^set -u(o pipefail)?$/ { n = 1; next }
                n < 2 { if ($0 != c) d = 1; else n = 2; next }
                { f = ($0 == s); d = 1 }
                END { exit !f }' || return 1
    done
    rest_have=$(printf '%s\n' "$have" | awk -v e="$mentries" 'BEGIN { split(e, a, " "); for (i in a) h[a[i]] = 1 } !($3 in h)')
    rest_want=$(printf '%s\n' "$want" | awk -v e="$mentries" 'BEGIN { split(e, a, " "); for (i in a) h[a[i]] = 1 } !($3 in h)')
    [ "$rest_have" = "$rest_want" ]
}
if [ "$have" != "$want" ] && ! behind_main_entries_ok; then
    differ=$(LC_ALL=C comm -3 <(printf '%s\n' "$want") <(printf '%s\n' "$have") \
        | awk '{ sub(/^\t/, ""); sub(/^[^ ]* [^ ]* /, ""); print }' | LC_ALL=C sort -u | tr '\n' ' ')
    deny "this tree's copy of the bytes step 0 runs differs from the HIMMEL_REPO anchor's ($repo): $differ"
fi

exit 0
