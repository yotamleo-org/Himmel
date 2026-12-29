#!/usr/bin/env bash
# PreToolUse hook (Bash) - deny a bare invocation of a repo shell test suite
# and name the scripts/quiet-run.sh replacement.
#
# WHY: scripts/quiet-run.sh already exists, is cataloged
# (docs/commands-catalog.md, /quiet-run), and CLAUDE.md's Tests section
# explains why quiet reporters are deliberate. None of that prose produced
# compliance - sessions kept running suites bare, then burned several
# tail/grep round-trips fishing the PASS/FAIL line out of a noisy background
# run. himmel already measured that an advisory PreToolUse hook
# (additionalContext) does not change behaviour. What DOES work here,
# observed twice in one session and obeyed on the first bounce, is deny +
# name the exact replacement - the same pattern as the tokensave grep guard
# and block-graphify-egress.sh. This hook follows that shape: it never
# rewrites the command (a silent rewrite would hide what actually ran), it
# only refuses and prints the copy-pasteable quiet-run form.
#
# SCOPE - deliberately narrow, because over-matching is the main way this
# hook can fail (it would become the next thing people bypass): ONLY
# scripts/**/test-*.sh and scripts/ci/run-shell-tests.sh, and ONLY when one
# is actually being EXECUTED (`bash <path>`, `sh <path>`, or `./<path>` at
# command position) - not merely mentioned as an argument to cat/grep/etc.
# `node --test`, `bun test`, and everything else are untouched; those
# already have their own quiet reporters by convention.
#
# Hook I/O contract (mirrors the other PreToolUse Bash guards): input is
# JSON on stdin.
#   exit 0 - allow
#   exit 2 - block; stderr is shown to Claude and the user
#
# Fail OPEN (exit 0) on anything this hook cannot evaluate (no jq,
# unparseable JSON, non-Bash tool). This is a workflow nudge, not a security
# fence - it must never become the reason an unrelated command can't run.
#
# Bypass: QUIET_RUN_BYPASS=1 in the shell that launched the agent (session-
# sticky; a per-call prefix does not work), mirroring
# TOKENSAVE_DISABLE_GREP_HOOK=1.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "require-quiet-run.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

if [ "${QUIET_RUN_BYPASS:-0}" = "1" ]; then
    exit 0
fi

command -v jq >/dev/null 2>&1 || exit 0

input=""
IFS= read -r -d '' input 2>/dev/null || true

result=$(jq -r '(.tool_name // "") + "\n" + (.tool_input.command // .tool_input.cmd // "")' <<<"$input" 2>/dev/null) || exit 0
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"
cmd="${cmd//$'\r'/}"

[ "$tool" = "Bash" ] || exit 0
[ -n "$cmd" ] || exit 0

if :; then
    case "${BASH_SOURCE[0]}" in
        */*) _gu_lib=${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh ;;
        *) _gu_lib=lib/guard-unwrap.sh ;;
    esac
    # shellcheck source=lib/guard-unwrap.sh
    if ! { [ -r "$_gu_lib" ] && . "$_gu_lib"; } 2>/dev/null; then
        echo "require-quiet-run: cannot load $_gu_lib - failing closed" >&2
        exit 2
    fi
    guard_unwrap "${BASH_SOURCE[0]}" "$cmd" || exit 2
fi

strip_lead() {
    local s=$1 prev="" w
    while [ "$s" != "$prev" ]; do
        prev=$s
        s=${s#"${s%%[![:space:]]*}"}
        case $s in
            "if "*|"then "*|"elif "*|"else "*|"while "*|"until "*|"do "*|"time "*|"env "*|"! "*)
                s=${s#* }
                ;;
            *)
                w=${s%%[[:space:]]*}
                case $w in
                    *=*) s=${s#"$w"} ;;
                    *) break ;;
                esac
                ;;
        esac
    done
    printf '%s' "$s"
}

HEREDOC_INTRO_RE="(^|[^<])<<(-)?[[:space:]]*('([^']*)'|\"([^\"]*)\"|(\\\\?)([A-Za-z0-9_.-]+))"

SHELL_FED_RE='^(bash|sh|zsh|source|\.)([[:space:]]|$)'

line_invokes_shell() {
    local ln=$1 seg found=0
    while IFS= read -r seg || [ -n "$seg" ]; do
        if [ "$found" = "0" ]; then
            case $seg in
                *'<<'*) found=1 ;;
                *) continue ;;
            esac
        fi
        seg=$(strip_lead "$seg")
        [[ $seg =~ $SHELL_FED_RE ]] && return 0
    done < <(printf '%s' "$ln" | tr ';&|(){}`' '\n')
    return 1
}

strip_tabs() {
    local s=$1
    while [ "${s#$'\t'}" != "$s" ]; do
        s=${s#$'\t'}
    done
    printf '%s' "$s"
}

_qr_until() {
    local p=$1 pat=$2 w=256 chunk
    while :; do
        if [ "$p" -lt "$_wb" ] || [ "$p" -ge "$_we" ]; then
            _wb=$p; _ww=${s:$p:$w}; _we=$((p + ${#_ww}))
        fi
        chunk=${_ww:$((p - _wb))}
        # shellcheck disable=SC2295  # $pat is a glob on purpose, unquoted
        _QR_PRE=${chunk%%$pat*}
        if [ "$_QR_PRE" != "$chunk" ]; then _QR_HIT=1; return 0; fi
        if [ "$_we" -ge "$n" ]; then _QR_HIT=0; return 0; fi
        w=$(((_we - _wb) * 2))
        _wb=$p; _ww=${s:$p:$w}; _we=$((p + ${#_ww}))
    done
}

_qr_at() {
    local p=$1 l=$2
    if [ "$p" -lt "$_wb" ] || [ "$((p + l))" -gt "$_we" ]; then
        _wb=$p; _ww=${s:$p:256}; _we=$((p + ${#_ww}))
    fi
    _QR_TXT=${_ww:$((p - _wb)):$l}
}

scan_quotes() {
    local LC_ALL=C
    local mode=$1 s=$2
    local out="" acc="" i=0 n=${#s} j closed cj span blank _wb=0 _ww="" _we=0
    local _QR_PRE _QR_HIT _QR_TXT
    while [ "$i" -lt "$n" ]; do
        if [ "${#acc}" -gt 2048 ]; then out+=$acc; acc=""; fi
        _qr_at "$i" 1
        case $_QR_TXT in
            "'")
                _qr_until "$((i + 1))" "'"
                closed=0
                if [ "$_QR_HIT" = 1 ]; then
                    closed=1
                    span=$_QR_PRE
                    j=$((i + 1 + ${#span}))
                fi
                if [ "$closed" = "1" ]; then
                    if [ "$mode" = "detect" ]; then
                        printf -v blank '%*s' "${#span}" ''
                        acc+="'${blank}'"
                    else
                        neutralize_chars "$span"
                        acc+=$REPLY
                    fi
                    i=$((j + 1))
                else
                    acc+=${s:$i}
                    i=$n
                fi
                ;;
            '"')
                j=$((i + 1)); closed=0; span=""
                while [ "$j" -lt "$n" ]; do
                    _qr_until "$j" '[\\"]'
                    [ "$_QR_HIT" = 1 ] || break
                    span+=$_QR_PRE
                    j=$((j + ${#_QR_PRE}))
                    _qr_at "$j" 1
                    cj=$_QR_TXT
                    if [ "$cj" = "\\" ]; then
                        _qr_at "$j" 2
                        span+=$_QR_TXT
                        j=$((j + 2))
                        continue
                    fi
                    closed=1; break
                done
                if [ "$closed" = "1" ]; then
                    if [ "$mode" = "detect" ]; then
                        printf -v blank '%*s' "${#span}" ''
                        acc+="\"${blank}\""
                    else
                        # shellcheck disable=SC2016  # literal-substring case pattern, not meant to expand
                        case $span in
                            *'$('*|*'`'*)
                                acc+="\"${span}\""
                                ;;
                            *)
                                neutralize_chars "$span"
                                acc+=$REPLY
                                ;;
                        esac
                    fi
                    i=$((j + 1))
                else
                    acc+=${s:$i}
                    i=$n
                fi
                ;;
            *)
                _qr_until "$i" "['\"]"
                acc+=$_QR_PRE
                i=$((i + ${#_QR_PRE}))
                ;;
        esac
    done
    printf '%s' "$out$acc"
}

neutralize_chars() {
    local LC_ALL=C
    local s=$1
    local seps=$';&|(){}`\n'
    REPLY=${s//[$seps]/ }
}

neutralize_quoted_separators() {
    scan_quotes "stage2" "$1"
}

blank_quoted_spans() {
    scan_quotes "detect" "$1"
}

strip_heredoc_bodies() {
    local text=$1
    local out="" line detect_line delim="" dash="" shell_fed="" delim_literal="" body="" in_heredoc=0 term keep

    while IFS= read -r line || [ -n "$line" ]; do
        if [ "$in_heredoc" = "1" ]; then
            term=$line
            [ "$dash" = "-" ] && term=$(strip_tabs "$term")
            if [ "$term" = "$delim" ]; then
                in_heredoc=0
                keep=0
                if [ "$shell_fed" = "1" ]; then
                    keep=1
                elif [ "$delim_literal" = "0" ]; then
                    # shellcheck disable=SC2016  # literal-substring case pattern, not meant to expand
                    case $body in
                        *'$('*|*'`'*) keep=1 ;;
                    esac
                fi
                [ "$keep" = "1" ] && out+="$body"
                out+="$line"$'\n'
                body=""
            else
                body+="$line"$'\n'
            fi
            continue
        fi

        out+="$line"$'\n'
        detect_line=$(blank_quoted_spans "$line")
        if [[ $detect_line =~ $HEREDOC_INTRO_RE ]] && [[ $line =~ $HEREDOC_INTRO_RE ]]; then
            dash="${BASH_REMATCH[2]}"
            if [ -n "${BASH_REMATCH[4]}" ]; then
                delim="${BASH_REMATCH[4]}"
                delim_literal=1
            elif [ -n "${BASH_REMATCH[5]}" ]; then
                delim="${BASH_REMATCH[5]}"
                delim_literal=1
            else
                delim="${BASH_REMATCH[7]}"
                if [ -n "${BASH_REMATCH[6]}" ]; then delim_literal=1; else delim_literal=0; fi
            fi
            if line_invokes_shell "$line"; then shell_fed=1; else shell_fed=0; fi
            in_heredoc=1
            body=""
        fi
    done <<<"$text"

    [ "$in_heredoc" = "1" ] && out="${out}${body}"

    printf '%s' "$out"
}

cmd_stage1=$(strip_heredoc_bodies "$cmd")
cmd_stage2=$(neutralize_quoted_separators "$cmd_stage1")

cmd_norm=$(tr '\n\r' ';;' <<<"$cmd_stage2")

PGREP_WAIT_RE='(^|[^[:alnum:]_-])(until[[:space:]]+![^;]*|while[[:space:]]+([^![:space:]][^;]*)?)pgrep[[:space:]]'
PGREP_HEAD_RE='(until[[:space:]]+!|while[[:space:]]+[^![:space:]])[^;]*'
PGREP_ARG_RE="pgrep[[:space:]]+((-[[:alnum:]]+[[:space:]]+)*)('([^']*)'|\"([^\"]*)\"|([^[:space:];&|)]+))"

if [[ $cmd_stage2 =~ $PGREP_WAIT_RE ]]; then
  heads=$cmd_stage1
  while [[ $heads =~ $PGREP_HEAD_RE ]]; do
    rest=${BASH_REMATCH[0]}
    heads=${heads#*"$rest"}
    while [[ $rest =~ $PGREP_ARG_RE ]]; do
        wait_flags=${BASH_REMATCH[1]}
        wait_pat=${BASH_REMATCH[4]}${BASH_REMATCH[5]}${BASH_REMATCH[6]}
        rest=${rest#*"${BASH_REMATCH[0]}"}
        case $wait_flags in *x*) continue ;; *f*) ;; *) continue ;; esac
        [ -n "$wait_pat" ] || continue
        if [[ $cmd =~ $wait_pat ]]; then
            {
                printf 'require-quiet-run: self-matching pgrep -f wait refused.\n\n'
                printf 'The pattern %s occurs in this very command, and the shell running it\n' "$wait_pat"
                printf 'carries the command line, so pgrep -f always finds its own wrapper and\n'
                printf 'the loop never ends. Wait on something that cannot match itself:\n\n'
                printf '  tail --pid=<pid> -f /dev/null     # or: wait <pid>\n'
                printf '  the background task'"'"'s own output file (until grep -q DONE <file>)\n'
                printf '  a bracketed pattern: pgrep -f '"'"'[c]lear-cr-marker.sh'"'"'\n\n'
                printf 'Bypass: QUIET_RUN_BYPASS=1 <launching shell>; a per-call prefix does not work.\n'
            } >&2
            exit 2
        fi
    done
  done
fi

SUITE='(scripts/([[:alnum:]_/-]*/)?test-[[:alnum:]_.-]+\.sh|scripts/ci/run-shell-tests\.sh)'
QUIET_RUN='scripts/quiet-run\.sh'

QUIET_RUN_INTERP_RE="^[[:space:]]*(bash|sh)[[:space:]]+(\./)?${QUIET_RUN}"
QUIET_RUN_DIRECT_RE="^[[:space:]]*\./${QUIET_RUN}"
INTERP_RE="^[[:space:]]*(bash|sh)[[:space:]]+(\./)?${SUITE}"
DIRECT_RE="^[[:space:]]*\./${SUITE}"

suite_path=""
while IFS= read -r seg || [ -n "$seg" ]; do
    seg=$(strip_lead "$seg")
    [ -n "$seg" ] || continue
    if [[ $seg =~ $QUIET_RUN_INTERP_RE ]] || [[ $seg =~ $QUIET_RUN_DIRECT_RE ]]; then
        continue
    fi
    if [[ $seg =~ $INTERP_RE ]]; then
        suite_path="${BASH_REMATCH[3]}"
        break
    elif [[ $seg =~ $DIRECT_RE ]]; then
        suite_path="${BASH_REMATCH[1]}"
        break
    fi
done < <(printf '%s' "$cmd_norm" | tr ';&|(){}`' '\n')

[ -n "$suite_path" ] || exit 0

suite_label=suite
case "$suite_path" in scripts/ci/run-shell-tests.sh) suite_label=shell-unit ;; esac

{
    printf 'require-quiet-run: bare repo test-suite run refused.\n\n'
    printf 'scripts/quiet-run.sh already exists for this (docs/commands-catalog.md,\n'
    printf '/quiet-run) - it runs the noisy suite, suppresses output, and prints ONE\n'
    printf 'OK/ERR line with the log path, instead of a hand-rolled background run\n'
    printf 'chased with tail/grep for the PASS/FAIL line. Run it wrapped;\n'
    printf 'only the literal labels "suite" and "shell-unit" are pre-approved, not a\n'
    printf 'derived name:\n\n'
    printf '  bash scripts/quiet-run.sh %s -- bash %s\n\n' "$suite_label" "$suite_path"
    printf 'Append nothing to it: no > redirect, no 2>&1, no | pipe, no "; echo rc", no\n'
    printf 'timeout/env prefix. quiet-run keeps the full log and prints its path on a\n'
    printf 'failure; Read the log path for the failing assertion (RED-first included).\n\n'
    printf 'Bypass (streaming output genuinely needed): QUIET_RUN_BYPASS=1 <launching\n'
    printf 'shell>; a per-call prefix does not work.\n'
} >&2
exit 2
