#!/usr/bin/env bash
# PreToolUse Bash guard — bounce jira CLI WRITE verbs in shapes that would
# otherwise fall through to the auto-mode classifier.
#
# WHY: jira CLI writes are operator-sanctioned (allow-lists them,
# auto-approve-safe-bash.sh grants them explicitly). But approval is decided on
# command SHAPE: the moment a sanctioned `create` is wrapped in `$(…)`, a
# heredoc, or chained with a segment the gateway cannot vet, the gateway stays
# silent and the call falls through to the auto-mode classifier — which judges
# the write cold and denies it as "[External System Writes] unrequested
# publishing". Incident (2026-07-16): two sanctioned creates denied inside a
# compound chain; the identical creates as literal single commands were
# auto-approved seconds later. Root cause = shape, not permission.
#
# This hook converts that opaque, non-actionable denial into a deterministic
# bounce that names the ONE sanctioned retry shape. Naming exactly one shape is
# deliberate: a second failure mode from the same incident had paced retries
# (Write, then a Bash heredoc of the same content) read as "[Auto Mode Bypass]"
# tool-shopping. An agent that is told the single correct next command does not
# probe.
#
# CONTRACT — the guard never widens and never narrows the gateway:
#   * It bounces ONLY commands the auto-approve gateway would NOT approve. The
#     gateway is consulted as a subprocess (single source of truth — no forked
#     copy of its safety model to drift). Gateway approves → this hook is
#     silent, the command runs exactly as it does today.
#   * Literal single jira writes (bare or `cd`-prefixed) are gateway-approved,
#     so they are never touched — that is the sanctioned shape.
#   * jira READ verbs are never bounced.
#
# Fail OPEN (exit 0) on anything we cannot evaluate — missing jq, unparseable
# input, no gateway script. A guard whose job is to improve a denial message
# must never become the reason a sanctioned write cannot run.
#
# KNOWN, DELIBERATE GAP — a QUOTED CLI path is blanked by quote_mask, so this
# guard does not detect it and stays silent, e.g.:
# `node "/c/Users/John Smith/…/index.js" create …`  # leak-allow: home-path doc example
# That is the correct behaviour, not an oversight: the gateway cannot vet
# a quoted binary either (it tokenises on spaces, so `"path` never matches the
# CLI), which means a checkout whose path contains whitespace has NO
# gateway-approvable jira shape at all — even a literal single write. Bouncing it
# with "issue ONE literal command" would be advice the agent has already followed
# and cannot act on — an unactionable loop, the exact failure this guard exists to
# remove. Staying silent leaves the pre-guidance status quo (classifier judges
# it) instead of making it worse. The upstream gap stays open.
#
# Same class, same reasoning — a QUOTED VERB (`… index.js "create" …`) is masked
# as data and not detected. Valid bash, but a shape nothing here writes; making
# quoted spans visible is what would let `grep 'index.js create'` false-bounce, so
# the trade is deliberate.
#
# The other deliberate misses, all for the same reason — the scanner is flat, and a
# guess it cannot justify risks ordering a write the command never made:
#   * CONDITIONAL writes (`a && …`, `a || …`, if/while/for/case bodies). The retry
#     guidance is unconditional, so it would strip the condition. Everything from the
#     first `&&`/`||` to the END of the command goes out of scope — which also drops
#     an unconditional write after a later `;` (`false && echo skip; node … create`).
#     Truncating per-STATEMENT instead would catch that, but a conditional RHS can be
#     a group whose body spans separators (`false && { echo; node … create; }`), and
#     group parens are blanked by then — so the two are indistinguishable here and the
#     narrower rule would bounce a write bash never runs. Wrong block > miss in cost,
#     so the whole tail goes. One exception: an `&&` whose left
#     operand is a bare `echo`/`true`/`:` (no pipe, redirect, group or substitution)
#     always succeeds, so it is a `;` — `echo ';' && node … create` is NOT conditional.
#     Masking also treats `\<newline>` as a continuation, `$'…'` as ANSI-C text and
#     an unquoted `$NAME` (+ zsh `:x`/`[…]`) as possibly empty, so a word can no
#     longer hide the CLI path from the scanner.
#   * Function DEFINITIONS — a definition anywhere disables detection for the WHOLE
#     command, so `f(){ :; }; node … create …` (an unconditional write after one) and
#     `deploy() { node … create; }; deploy` (define-then-invoke, which really writes)
#     are both missed. Scoping to the body needs brace tracking, and telling a real
#     invocation from a definition needs call-graph reasoning; a flat scanner would
#     have to guess, and guessing here is what orders writes that never happened.
#     Defining a shell function in the same call as a jira write is not a shape
#     anything in this repo produces.
#   * ERREXIT / `set -e` reachability (`set -e; false; node … create`). Whether a
#     preceding command FAILS (and so aborts the chain under errexit, leaving a later
#     write unreachable) is a RUNTIME fact — none of it has run when this PreToolUse
#     hook fires — so a flat scanner cannot prove the write unreachable. The
#     codex-adversarial "fail open for every statement after `set -e`" fix is WRONG
#     here: the common `set -e; node …/jira create --desc "$(…)"` is fully reachable
#     (nothing before it fails) and SHOULD bounce, and blanket post-`set -e`
#     fail-open would neuter the guard for exactly that shape. Accepted flat-scanner
#     limitation; the real reachability fix is a shell AST (separate, larger work).
#   * Multiple heredocs on a line, unparseable delimiters, whitespace CLI paths.
# Every gap forfeits GUIDANCE only — the write keeps its pre-guidance classifier
# denial, exactly as before this hook existed. None can produce a wrong block.
#
# Bypass (set in the shell that LAUNCHED Claude Code; a per-call prefix does
# NOT reach the hook process):
#   JIRA_COMPOUND_WRITE_OK=1 claude
#
# Exit codes: 0 — allow;  2 — bounce (stderr shown to Claude and the user).
# bash 3.2-compatible (no mapfile / associative arrays).
set -uo pipefail

is_write_verb() {
    case "$1" in
        create|comment|transition|edit|link|assign|move|watch|unwatch) return 0 ;;
        attach|project-create|sprint) return 0 ;;
        fix-version|affects-version|rank|unlink|resolution) return 0 ;;
        version-create|version-edit|version-release|version-archive|version-move) return 0 ;;
        edit-batch) return 0 ;;
        worklog) case "${2:-}" in add) return 0 ;; esac ;;
        roadmap) case "${2:-}" in set|sync-sprints) return 0 ;; esac ;;
        sector) case "${2:-}" in setup) return 0 ;; esac ;;
    esac
    return 1
}

hd_is_close() {
    local ln="$1"
    while [ "${ln%$'\r'}" != "$ln" ]; do ln="${ln%$'\r'}"; done
    [ "$hd_dash" = 1 ] && ln="${ln#"${ln%%[!$'\t']*}"}"
    [ "$ln" = "$hd" ]
}

split_bytes() {
    local c k=0
    SC=()
    while [ "$k" -lt "$2" ] && IFS= read -r -d '' -n1 c; do
        SC[k]=$c; k=$((k + 1))
    done <<<"$1"
}

quote_mask() {
    local s="$1" n i c nx st out top pv hd hd_set ln j hd_q hd_dash ad dq LC_ALL=C
    local esc_end=-1 hx ev ch nx2 bl nul=0 cpv="" cpi=-1
    local -a SC
    local -a stk
    local sp=0
    n=${#s}; i=0; st=0; out=""; pv=""; hd=""; hd_set=0; hd_q=0; hd_dash=0; ad=0
    split_bytes "$s" "$n"
    while [ "$i" -lt "$n" ]; do
        c="${SC[i]-}"
        nx="${SC[i + 1]-}"
        pv=""; [ "$i" -gt 0 ] && pv="${SC[i - 1]-}"
        if [ "$st" = 1 ]; then
            [ "$c" = "'" ] && st=0
            out+=" "; i=$((i + 1)); continue
        fi
        if [ "$st" = 6 ]; then
            case "$c" in
                '{') ad=$((ad + 1)) ;;
                '}') ad=$((ad - 1)); [ "$ad" -le 0 ] && st=0 ;;
            esac
            i=$((i + 1)); continue
        fi
        if [ "$st" = 5 ]; then
            if [ "$c" = '$' ] && [ "$nx" = '(' ] && [ "${SC[i + 2]-}" != '(' ]; then
                SUBST_SEEN=1; stk[sp]="5p"; sp=$((sp + 1)); st=0
                out+=""$'\n'" "; i=$((i + 2)); continue
            fi
            if [ "$c" = '`' ]; then
                SUBST_SEEN=1; stk[sp]="5b"; sp=$((sp + 1)); st=0
                out+=""$'\n'; i=$((i + 1)); continue
            fi
            case "$c" in
                '(') ad=$((ad + 1)) ;;
                ')') ad=$((ad - 1))
                     if [ "$ad" -le 0 ]; then
                         st=0
                         if [ "$sp" -gt 0 ]; then
                             top="${stk[$((sp - 1))]}"
                             case "$top" in
                                 *a) sp=$((sp - 1)); st="${top%a}" ;;
                             esac
                         fi
                     fi ;;
                '$') : ;;
            esac
            out+=" "; i=$((i + 1)); continue
        fi
        if [ "$st" = 4 ]; then
            if [ "$c" = '$' ] && [ "$nx" = '(' ] && [ "${SC[i + 2]-}" = '(' ]; then
                stk[sp]="4a"; sp=$((sp + 1)); ad=2; st=5
                out+="   "; i=$((i + 3)); continue
            fi
            if [ "$c" = '$' ] && [ "$nx" = '(' ]; then
                SUBST_SEEN=1; stk[sp]="4p"; sp=$((sp + 1)); st=0
                out+=""$'\n'" "; i=$((i + 2)); continue
            fi
            if [ "$c" = '`' ]; then
                SUBST_SEEN=1; stk[sp]="4b"; sp=$((sp + 1)); st=0
                out+=""$'\n'; i=$((i + 1)); continue
            fi
            case "$c" in
                '(') ad=$((ad + 1)) ;;
                ')') ad=$((ad - 1)); [ "$ad" -le 0 ] && st=0 ;;
            esac
            out+=" "; i=$((i + 1)); continue
        fi
        if [ "$st" = 3 ]; then
            if [ "$c" = "\\" ]; then out+="  "; i=$((i + 2)); continue; fi
            if [ "$c" = '$' ] && [ "$nx" = '(' ] && [ "${SC[i + 2]-}" = '(' ]; then
                stk[sp]="3a"; sp=$((sp + 1)); ad=2; st=5
                out+="   "; i=$((i + 3)); continue
            fi
            if [ "$c" = '$' ] && [ "$nx" = '(' ]; then
                SUBST_SEEN=1; stk[sp]="3p"; sp=$((sp + 1)); st=0
                out+=""$'\n'" "; i=$((i + 2)); continue
            fi
            if [ "$c" = '`' ]; then
                SUBST_SEEN=1; stk[sp]="3b"; sp=$((sp + 1)); st=0
                out+=""$'\n'; i=$((i + 1)); continue
            fi
            if [ "$c" = $'\n' ]; then
                j=$((i + 1)); ln=""
                while [ "$j" -lt "$n" ] && [ "${SC[j]-}" != $'\n' ]; do
                    ln+="${SC[j]-}"; j=$((j + 1))
                done
                if hd_is_close "$ln"; then
                    out+=""$'\n'; i=$((i + 1))
                    while [ "$i" -lt "$j" ]; do out+=" "; i=$((i + 1)); done
                    st=0; hd=""; hd_set=0; continue
                fi
                out+=" "; i=$((i + 1)); continue
            fi
            out+=" "; i=$((i + 1)); continue
        fi
        if [ "$st" = 2 ]; then
            if [ "$c" = "\\" ]; then out+="  "; i=$((i + 2)); continue; fi
            if [ "$c" = '$' ] && [ "$nx" = '(' ] && [ "${SC[i + 2]-}" = '(' ]; then
                stk[sp]="2a"; sp=$((sp + 1)); ad=2; st=5
                out+="   "; i=$((i + 3)); continue
            fi
            if [ "$c" = '$' ] && [ "$nx" = '(' ]; then
                SUBST_SEEN=1; stk[sp]="2p"; sp=$((sp + 1)); st=0
                out+=""$'\n'" "; i=$((i + 2)); continue
            fi
            if [ "$c" = '`' ]; then
                SUBST_SEEN=1; stk[sp]="2b"; sp=$((sp + 1)); st=0
                out+=""$'\n'; i=$((i + 1)); continue
            fi
            [ "$c" = '"' ] && st=0
            out+=" "; i=$((i + 1)); continue
        fi
        if [ "$c" = "\\" ]; then
            if [ "$nx" = $'\n' ]; then
                if [ "$i" = "$cpi" ]; then :
                elif [ "$i" = "$esc_end" ]; then cpv="x"
                else cpv="$pv"; fi
                i=$((i + 2)); cpi=$i; continue
            fi
            out+="  "; i=$((i + 2)); esc_end=$i; continue
        fi
        if [ "$c" = '$' ] && [ "$nx" = "'" ]; then
            i=$((i + 2)); nul=0
            while :; do
                [ "$i" -lt "$n" ] || return 1
                c="${SC[i]-}"
                if [ "$c" = "'" ]; then i=$((i + 1)); break; fi
                ch="$c"
                if [ "$c" = "\\" ]; then
                    ev="${SC[i + 1]-}"
                    ch="_"; j=$((i + 2)); hx=""
                    case "$ev" in
                        x|u|U)
                            case "$ev" in x) nx2=2 ;; u) nx2=4 ;; *) nx2=8 ;; esac
                            while [ "${#hx}" -lt "$nx2" ]; do
                                case "${SC[j]-}" in [0-9A-Fa-f]) hx+="${SC[j]}"; j=$((j + 1)) ;; *) break ;; esac
                            done
                            [ -n "$hx" ] && ch=$((16#$hx)) ;;
                        [0-7])
                            hx="$ev"
                            while [ "${#hx}" -lt 3 ]; do
                                case "${SC[j]-}" in [0-7]) hx+="${SC[j]}"; j=$((j + 1)) ;; *) break ;; esac
                            done
                            ch=$(( 8#$hx & 255 )) ;;
                        c) j=$((i + 3))
                           case "${SC[i + 2]-}" in '@'|'`') ch=0 ;; esac ;;
                        '') j=$((i + 1)) ;;
                    esac
                    [ "$ch" = 0 ] && nul=1
                    case "$ch" in
                        *[!0-9]*|'') ch="_" ;;
                        *) if [ "$ch" -gt 32 ] && [ "$ch" -lt 127 ]; then
                               printf -v ch '%b' "\\0$(printf '%o' "$ch")"
                           else ch="_"; fi ;;
                    esac
                    i=$j
                else
                    i=$((i + 1))
                fi
                [ "$nul" = 1 ] && continue
                case "$ch" in
                    [A-Za-z0-9/._:-]) out+="$ch" ;;
                    *) out+="_" ;;
                esac
            done
            continue
        fi
        case "$c" in
            "'") st=1; out+=" "; i=$((i + 1)); continue ;;
            '"') st=2; out+=" "; i=$((i + 1)); continue ;;
        esac
        if [ "$i" = "$cpi" ]; then pv="$cpv"; fi
        if [ "$c" = '#' ] && [ "$pv" != "$c" ] && [ "$i" != "$esc_end" ]; then
            case "$pv" in
                ''|' '|$'\t'|$'\n'|';'|'&'|'|'|'('|')')
                    while [ "$i" -lt "$n" ] && [ "${SC[i]-}" != $'\n' ]; do
                        out+=" "; i=$((i + 1))
                    done
                    continue ;;
            esac
        fi
        if [ "$c" = '<' ] && [ "$nx" = '<' ] && [ "${SC[i + 2]-}" != '<' ]; then
            [ "$hd_set" = 1 ] && return 1
            i=$((i + 2)); out+="  "; hd_q=0; hd_dash=0; hd_set=1; HEREDOC_SEEN=1
            [ "${SC[i]-}" = '-' ] && { hd_dash=1; out+=" "; i=$((i + 1)); }
            while [ "$i" -lt "$n" ]; do
                case "${SC[i]-}" in
                    ' '|$'\t') out+=" "; i=$((i + 1)) ;;
                    *) break ;;
                esac
            done
            case "${SC[i]-}" in '$') return 1 ;; esac
            hd=""; dq=""
            while [ "$i" -lt "$n" ]; do
                c="${SC[i]-}"
                if [ -n "$dq" ]; then
                    if [ "$c" = "$dq" ]; then dq=""; else hd+="$c"; fi
                    out+=" "; i=$((i + 1)); continue
                fi
                case "$c" in
                    $'\n'|$'\r'|' '|$'\t'|';'|'&'|'|'|'>') break ;;
                    "\\")
                        hd_q=1
                        i=$((i + 1)); out+=" "
                        [ "$i" -lt "$n" ] || return 1
                        hd+="${SC[i]-}" ;;
                    "'"|'"') hd_q=1; dq="$c" ;;
                    *) hd+="$c" ;;
                esac
                out+=" "; i=$((i + 1))
            done
            [ -n "$dq" ] && return 1
            continue
        fi
        if [ "$c" = $'\n' ] && [ "$hd_set" = 1 ] && [ "$hd_q" != 1 ]; then
            out+=""$'\n'; i=$((i + 1)); st=3; continue
        fi
        if [ "$c" = $'\n' ] && [ "$hd_set" = 1 ]; then
            out+=""$'\n'; i=$((i + 1))
            while [ "$i" -lt "$n" ]; do
                ln=""
                while [ "$i" -lt "$n" ] && [ "${SC[i]-}" != $'\n' ]; do
                    ln+="${SC[i]-}"; out+=" "; i=$((i + 1))
                done
                [ "$i" -lt "$n" ] && { out+=""$'\n'; i=$((i + 1)); }
                hd_is_close "$ln" && break
            done
            hd=""; hd_set=0; continue
        fi
        if [ "$c" = '$' ] && [ "$nx" = '{' ]; then
            ad=1; st=6; i=$((i + 2)); continue
        fi
        if [ "$c" = '$' ] && [ "$nx" = '(' ] && [ "${SC[i + 2]-}" = '(' ]; then
            ad=2; st=5; out+="   "; i=$((i + 3)); continue
        fi
        if [ "$c" = '(' ] && [ "$nx" = '(' ]; then
            ad=2; st=5; out+="  "; i=$((i + 2)); continue
        fi
        if [ "$c" = '$' ] && [ "$nx" = '(' ]; then
            SUBST_SEEN=1
            if [ "$pv" = '=' ]; then stk[sp]="0P"; else stk[sp]="0p"; fi
            sp=$((sp + 1)); out+=""$'\n'" "; i=$((i + 2)); continue
        fi
        if [ "$c" = '$' ]; then
            j=$((i + 1)); bl=0
            case "${SC[j]-}" in
                [A-Za-z_])
                    while [ "$j" -lt "$n" ]; do
                        case "${SC[j]-}" in [A-Za-z0-9_]) j=$((j + 1)) ;; *) break ;; esac
                    done
                    bl=1 ;;
                [1-9@*]) j=$((j + 1)); bl=1 ;;
            esac
            if [ "$bl" = 1 ]; then
                while :; do
                    case "${SC[j]-}" in
                        ':') case "${SC[j + 1]-}" in
                                 [A-Za-z]) j=$((j + 2)); continue ;;
                             esac ;;
                        '[') nx2=$((j + 1))
                             while [ "$nx2" -lt "$n" ]; do
                                 case "${SC[nx2]-}" in
                                     ']') break ;;
                                     ' '|$'\t'|$'\n'|';'|'&'|'|'|'"'|"'"|'$'|'`') nx2=$n; break ;;
                                 esac
                                 nx2=$((nx2 + 1))
                             done
                             if [ "$nx2" -lt "$n" ]; then j=$((nx2 + 1)); continue; fi ;;
                    esac
                    break
                done
                i=$j
                continue
            fi
        fi
        if [ "$c" = '(' ] && [ "$pv" = '=' ]; then
            ad=1; st=4; out+=" "; i=$((i + 1)); continue
        fi
        if { [ "$c" = '<' ] || [ "$c" = '>' ]; } && [ "$nx" = '(' ]; then
            SUBST_SEEN=1; stk[sp]="0p"; sp=$((sp + 1))
            out+=""$'\n'" "; i=$((i + 2)); continue
        fi
        if [ "$c" = '(' ]; then
            j=$((i + 1))
            while [ "$j" -lt "$n" ]; do
                case "${SC[j]-}" in
                    ' '|$'\t') j=$((j + 1)) ;;
                    *) break ;;
                esac
            done
            [ "${SC[j]-}" = ')' ] && FN_DEF=1
        fi
        if [ "$c" = '(' ]; then
            stk[sp]="0g"; sp=$((sp + 1)); out+=" "; i=$((i + 1)); continue
        fi
        if [ "$c" = ')' ] && [ "$sp" -gt 0 ]; then
            top="${stk[$((sp - 1))]}"
            case "$top" in
                *g) sp=$((sp - 1)); out+=" "; i=$((i + 1)); continue ;;
                *p) sp=$((sp - 1)); st="${top%p}"; out+=""$'\n'"_ "; i=$((i + 1)); continue ;;
                *P) sp=$((sp - 1)); st="${top%P}"; out+=""$'\n'; i=$((i + 1)); continue ;;
            esac
        fi
        if [ "$c" = '`' ]; then
            if [ "$sp" -gt 0 ]; then
                top="${stk[$((sp - 1))]}"
                case "$top" in
                    *b) sp=$((sp - 1)); st="${top%b}"; out+=""$'\n'"_ "; i=$((i + 1)); continue ;;
                esac
            fi
            SUBST_SEEN=1; stk[sp]="0b"; sp=$((sp + 1)); out+=""$'\n'; i=$((i + 1)); continue
        fi
        case "$c" in $'\n') NL_SEEN=1 ;; esac
        out+="$c"; i=$((i + 1))
    done
    [ "$st" = 0 ] && [ "$sp" -eq 0 ] || return 1
    MASKED="$out"
    return 0
}

is_help_form() {
    local k="$1" w tgt help="" fdre=$'^\003([0-9]+|-)$'
    local -a ws
    ws=()
    while [ "$k" -lt "$n" ]; do
        w="${a[$k]}"
        case "$w" in
            '<') return 1 ;;
            '>')
                k=$((k + 1)); tgt="${a[$k]:-}"
                [ "$tgt" = /dev/null ] || [[ $tgt =~ $fdre ]] || return 1 ;;
            [0-9]*)
                case "$w" in *[!0-9]*) return 1 ;; esac
                [ "${a[$((k + 1))]:-}" = '>' ] || return 1 ;;
            --help|-h) help="$w"; ws[${#ws[@]}]="$w" ;;
            *) ws[${#ws[@]}]="$w" ;;
        esac
        k=$((k + 1))
    done
    [ -n "$help" ] || return 1
    [ "${ws[$((${#ws[@]} - 1))]}" = "$help" ] || return 1
    [ "${#ws[@]}" -eq 2 ] || [ "${#ws[@]}" -eq 3 ] || return 1
    for w in "${ws[@]}"; do
        [ "$w" = "$help" ] && continue
        case "$w" in ''|[!a-z]*|*[!a-z-]*) return 1 ;; esac
    done
    return 0
}

raw_help_clean() {
    local r="$cmd" stmt pre p2 seen=0
    while :; do
        case "$r" in *scripts/jira/dist/index.js*) ;; *) [ "$seen" = 1 ]; return ;; esac
        r="${r#*scripts/jira/dist/index.js}"
        stmt="${r%%[;|$'\n']*} "
        pre="${stmt%%[[:space:]<>]--help*}"
        p2="${stmt%%[[:space:]<>]-h*}"
        [ "${#p2}" -lt "${#pre}" ] && pre="$p2"
        [ "$pre" = "$stmt" ] && continue
        seen=1
        case "$pre" in
            *\'*|*\"*|*'`'*|*'$'*|*\\*) return 1 ;;
        esac
        case " $pre " in *" -- "*) return 1 ;; esac
    done
}

segment_has_write() {
    local -a a
    local IFS=$' \t\n' seg="$1"
    DETECTED_PREFIX=""; DETECTED_JIRA_PREFIX=""; DETECTED_VAR=""
    seg="${seg//>/ > }"; seg="${seg//</ < }"
    set -f
    # shellcheck disable=SC2206 # intentional word split for tokenisation
    a=($seg)
    set +f
    local n=${#a[@]} i=0 j scr node_i scr_j
    local nm strict=0
    while [ "$i" -lt "$n" ]; do
        case "${a[$i]}" in
            command|nohup|exec)
                strict=1; i=$((i + 1)) ;;
            '{'|'!'|env|time)
                i=$((i + 1)) ;;
            '<'|'>')
                i=$((i + 1))
                case "${a[$i]:-}" in '<'|'>') ;; *) i=$((i + 1)) ;; esac ;;
            [0-9]*)
                case "${a[$i]}" in *[!0-9]*) break ;; esac
                case "${a[$((i + 1))]:-}" in '<'|'>') i=$((i + 1)) ;; *) break ;; esac ;;
            *=*)
                [ "$strict" = 1 ] && break
                nm="${a[$i]%%=*}"
                case "$nm" in
                    ''|[0-9]*|*[!A-Za-z0-9_]*) break ;;
                esac
                case "$nm" in
                    LANG|LANGUAGE|LC_[A-Z]*|TZ) ;;
                    *) [[ "${a[$i]}" =~ ^JIRA_PROJECT_KEY=[A-Z][A-Z0-9_]*$ ]] ||
                        DETECTED_PREFIX="${DETECTED_PREFIX:+$DETECTED_PREFIX }$nm=…" ;;
                esac
                case "$nm" in
                    JIRA_PROJECT_KEY) ;;
                    JIRA_*) DETECTED_JIRA_PREFIX="${DETECTED_JIRA_PREFIX:+$DETECTED_JIRA_PREFIX }$nm" ;;
                esac
                i=$((i + 1)) ;;
            *) break ;;
        esac
    done
    [ "$i" -lt "$n" ] || return 1
    case "${a[$i]}" in
        node|node.exe|*/node|*/node.exe) ;;
        *) return 1 ;;
    esac
    node_i=$i
    j=$((i + 1)); scr=""
    while [ "$j" -lt "$n" ]; do
        case "${a[$j]}" in
            -e|--eval|--eval=*|-p|--print|--print=*|-) return 1 ;;
            --run|--run=*) return 1 ;;
            -c|--check|-v|--version|-h|--help|--v8-options) return 1 ;;
            -r|--require|--import|--loader|--experimental-loader|-C|--conditions|--title)
                j=$((j + 2)) ;;
            --) j=$((j + 1))
                [ "$j" -lt "$n" ] && scr="${a[$j]}"
                break ;;
            -*) j=$((j + 1)) ;;
            *)  scr="${a[$j]}"; break ;;
        esac
    done
    case "$scr" in
        scripts/jira/dist/index.js|*/scripts/jira/dist/index.js) ;;
        __HIMMEL_JIRA_VAR_*__)
            DETECTED_VAR="${scr#__HIMMEL_JIRA_VAR_}"; DETECTED_VAR="${DETECTED_VAR%__}"
            scr=$(cli_var_value "$DETECTED_VAR") || return 1 ;;
        *) return 1 ;;
    esac
    DETECTED_SCRIPT="$scr"
    scr_j=$j
    j=$((j + 1))
    while [ "$j" -lt "$n" ]; do
        case "${a[$j]}" in
            -*) return 1 ;;
            '<'|'>')
                j=$((j + 1))
                case "${a[$j]:-}" in '<'|'>') ;; *) j=$((j + 1)) ;; esac ;;
            *)  if is_write_verb "${a[$j]}" "${a[$((j + 1))]:-}"; then
                    [ "$node_i" -eq 0 ] && [ "$scr_j" -eq 1 ] && [ -z "$DETECTED_VAR" ] &&
                        raw_help_clean && is_help_form "$j" && return 1
                    DETECTED_VERB="${a[$j]}"
                    [ "$DETECTED_VERB" = "worklog" ] && DETECTED_VERB="worklog add"
                    [ "$DETECTED_VERB" = "roadmap" ] && DETECTED_VERB="roadmap ${a[$((j + 1))]}"
                    [ "$DETECTED_VERB" = "sector" ] && DETECTED_VERB="sector setup"
                    return 0
                fi
                return 1 ;;
        esac
    done
    return 1
}

has_jira_write() {
    local t stmt sub seg kw ekw nm val rest exec_cmd et fd
    local -a ets
    local rest="$1" head lseg lok
    t=""
    while :; do
        case "$rest" in *'&&'*) ;; *) break ;; esac
        head="${rest%%&&*}"; rest="${rest#*&&}"
        lseg="${head##*[;&$'\n']}"
        lseg="${lseg#"${lseg%%[![:space:]]*}"}"
        lok=0
        case "$lseg" in
            echo|echo[[:space:]]*|true|true[[:space:]]*|:|:[[:space:]]*)
                case "$lseg" in
                    *['|<>(){}`']*|*$'\001'*) ;;
                    *) lok=1 ;;
                esac ;;
        esac
        if [ "$lok" = 1 ]; then
            t="$t$head"$'\n'
        else
            t="$t$head&&$rest"; rest=""; break
        fi
    done
    t="$t$rest"
    t="${t//&&/$'\001'}"
    t="${t//||/$'\001'}"
    t="${t%%$'\001'*}"
    t="${t//&>>/>>}"
    t="${t//&>/>}"
    for fd in 0 1 2 3 4 5 6 7 8 9 -; do t="${t//>&$fd/>$'\003'$fd}"; done
    t="${t//>&/>}"
    t="${t//>|/>}"
    t="${t//<&/<}"
    t="${t//[;&]/$'\n'}"
    while IFS= read -r stmt; do
        [ -n "$stmt" ] || continue
        kw="${stmt#"${stmt%%[![:space:]]*}"}"
        while : ; do
            case "$kw" in
                '{'|'{'[[:space:]]*|'!'|'!'[[:space:]]*)
                    kw="${kw#?}"; kw="${kw#"${kw%%[![:space:]]*}"}" ;;
                *) break ;;
            esac
        done
        ekw="$kw"
        while : ; do
            ekw="${ekw#"${ekw%%[![:space:]]*}"}"
            case "$ekw" in
                command[[:space:]]*|builtin[[:space:]]*)
                    ekw="${ekw#*[[:space:]]}"
                    continue ;;
            esac
            nm="${ekw%%=*}"
            case "$nm" in
                [A-Za-z_]*)
                    case "$nm" in *[!A-Za-z0-9_]*) nm="" ;; esac ;;
                *) nm="" ;;
            esac
            if [ -n "$nm" ] && [ "${ekw:${#nm}:1}" = '=' ]; then
                ekw="${ekw:$(( ${#nm} + 1 ))}"
                val="${ekw%%[[:space:]]*}"
                ekw="${ekw#"$val"}"
                continue
            fi
            break
        done
        case "$ekw" in
            exit|exit[[:space:]]*|exit'>'*|exit'<'*) break ;;
            exec|exec[[:space:]]*|exec'>'*|exec'<'*)
                rest="${ekw#exec}"
                rest="${rest#"${rest%%[![:space:]]*}"}"
                exec_cmd=0
                if [ -n "$rest" ]; then
                    set -f
                    # shellcheck disable=SC2206 # intentional word split for tokenisation
                    ets=($rest)
                    set +f
                    expect_target=0
                    for et in "${ets[@]}"; do
                        if [ "$expect_target" = 1 ]; then
                            expect_target=0
                            continue
                        fi
                        case "$et" in
                            [0-9]*'>'*|[0-9]*'<'*|'>'*|'<'*)
                                case "$et" in
                                    *'>'|*'<') expect_target=1 ;;
                                esac
                                ;;
                            *) exec_cmd=1; break ;;
                        esac
                    done
                fi
                [ "$exec_cmd" = 1 ] && break
                ;;
        esac
        case "$kw" in
            function|function[[:space:]]*|\
            if|if[[:space:]]*|elif|elif[[:space:]]*|else|else[[:space:]]*|\
            then|then[[:space:]]*|fi|fi[[:space:]]*|\
            while|while[[:space:]]*|until|until[[:space:]]*|\
            for|for[[:space:]]*|select|select[[:space:]]*|\
            do|do[[:space:]]*|done|done[[:space:]]*|\
            case|case[[:space:]]*|'esac'|'esac'[[:space:]]*)
                return 1 ;;
        esac
        sub="${stmt//[|()]/$'\n'}"
        while IFS= read -r seg; do
            [ -n "$seg" ] || continue
            segment_has_write "$seg" && return 0
        done <<SUBEOF
$sub
SUBEOF
    done <<EOF
$t
EOF
    return 1
}

CLI_VARS=""
cli_var_value() {
    local line
    while IFS= read -r line; do
        case "$line" in "$1="*) printf '%s' "${line#*=}"; return 0 ;; esac
    done <<VAREOF
$CLI_VARS
VAREOF
    return 1
}

assignment_at_command_position() {
    local s="$1" i n c q="" w
    n=${#s}; i=0
    while [ "$i" -lt "$n" ]; do
        c="${s:i:1}"
        case "$q" in
            "'") [ "$c" = "'" ] && q="" ;;
            '"') case "$c" in \\) i=$((i + 1)) ;; '"') q="" ;; esac ;;
            *) case "$c" in \\) i=$((i + 1)) ;; "'"|'"') q="$c" ;; esac ;;
        esac
        i=$((i + 1))
    done
    [ -z "$q" ] || return 1
    s="${s%"${s##*[![:space:]]}"}"
    case "$s" in ''|*[\;\&\|\(]|*$'\n') return 0 ;; esac
    w="${s##*[[:space:];&|(]}"
    case "$w" in
        export|local|declare|readonly|typeset|do|then|else|'{'|'!') return 0 ;;
        [A-Za-z_]*=*) case "${w%%=*}" in *[!A-Za-z0-9_]*) return 1 ;; esac; return 0 ;;
    esac
    return 1
}

assignment_is_statement() {
    local s="$1" re='^[A-Za-z_][A-Za-z0-9_]*=[^[:space:];&|]*'
    while :; do
        s="${s#"${s%%[![:space:]]*}"}"
        case "$s" in ''|[\;\&\|\)]*|$'\n'*) return 0 ;; esac
        [[ $s =~ $re ]] || return 1
        s="${s:${#BASH_REMATCH[0]}}"
    done
}

bind_cli_vars() {
    local rest="$cmd" name val re all="" bad="" tok pre post
    case "$cmd" in *=*scripts/jira/dist/index.js*) ;; *) return 0 ;; esac
    re='(^|[[:space:];&|(])([A-Za-z_][A-Za-z0-9_]*)=([^[:space:];&|]*)'
    local done="" head
    while [[ $rest =~ $re ]]; do
        name="${BASH_REMATCH[2]}"; val="${BASH_REMATCH[3]}"
        head="${rest%%"${BASH_REMATCH[0]}"*}${BASH_REMATCH[1]}"
        rest="${rest#*"${BASH_REMATCH[0]}"}"
        done="$done$head$name=$val"
        assignment_at_command_position "${done%"$name=$val"}" || continue
        assignment_is_statement "$rest" || continue
        case "$val" in \"*\"|\'*\') val="${val:1:${#val}-2}" ;; esac
        case "$all" in *" $name "*) bad="$bad $name " ;; esac
        case "$val" in
            scripts/jira/dist/index.js|*/scripts/jira/dist/index.js)
                all="$all $name "; CLI_VARS="${CLI_VARS:+$CLI_VARS$'\n'}$name=$val" ;;
            *) all="$all $name "; bad="$bad $name " ;;
        esac
    done
    [ -n "$CLI_VARS" ] || return 0
    local kept="" line
    while IFS= read -r line; do
        name="${line%%=*}"
        case "$bad" in *" $name "*) continue ;; esac
        re="(^|[[:space:];&|(])unset[[:space:]]([^;&|]*[[:space:]])?${name}([[:space:];&|)]|\$)"
        [[ $cmd =~ $re ]] && continue
        kept="${kept:+$kept$'\n'}$line"
        tok="__HIMMEL_JIRA_VAR_${name}__"
        cmd="${cmd//\"\$\{$name\}\"/$tok}"
        cmd="${cmd//\"\$$name\"/$tok}"
        cmd="${cmd//\$\{$name\}/$tok}"
        re="^(.*)\\\$${name}([^A-Za-z0-9_].*)?\$"
        while [[ $cmd =~ $re ]]; do
            pre="${BASH_REMATCH[1]}"; post="${BASH_REMATCH[2]}"
            cmd="$pre$tok$post"
        done
    done <<VAREOF
$CLI_VARS
VAREOF
    CLI_VARS="$kept"
}

loop_jira_write() {
    local t stmt kw found=0 xa depth=0 fd
    local -a xt
    LOOP_SEEN=0; XARGS_SEEN=0
    t="${1//&>>/>>}"; t="${t//&>/>}"
    for fd in 0 1 2 3 4 5 6 7 8 9 -; do t="${t//>&$fd/>$'\003'$fd}"; done
    t="${t//>&/>}"; t="${t//>|/>}"; t="${t//<&/<}"
    t="${t//&&/$'\n'}"; t="${t//||/$'\n'}"
    t="${t//[;&|()]/$'\n'}"
    while IFS= read -r stmt; do
        kw="${stmt#"${stmt%%[![:space:]]*}"}"
        while [ -n "$kw" ]; do
            case "$kw" in
                for|for[[:space:]]*|select|select[[:space:]]*)
                    depth=$((depth + 1)); kw="" ;;
                while|until) depth=$((depth + 1)); kw="" ;;
                while[[:space:]]*|until[[:space:]]*) depth=$((depth + 1)); kw="${kw#*[[:space:]]}" ;;
                done|done[[:space:]]*)
                    [ "$depth" -gt 0 ] && depth=$((depth - 1))
                    kw="${kw#done}" ;;
                '{'|'!') kw="" ;;
                '{'[[:space:]]*|'!'[[:space:]]*) kw="${kw#?}" ;;
                do|then|else|if|elif|time) kw="" ;;
                do[[:space:]]*|then[[:space:]]*|else[[:space:]]*|\
                if[[:space:]]*|elif[[:space:]]*|time[[:space:]]*)
                    kw="${kw#*[[:space:]]}" ;;
                *) break ;;
            esac
            kw="${kw#"${kw%%[![:space:]]*}"}"
        done
        [ -n "$kw" ] || continue
        xa=0
        case "$kw" in
            xargs|xargs[[:space:]]*)
                set -f
                # shellcheck disable=SC2206 # intentional word split for tokenisation
                xt=($kw)
                set +f
                local k=1
                while [ "$k" -lt "${#xt[@]}" ]; do
                    case "${xt[$k]}" in
                        -I|-n|-L|-P|-d|-E|-s|-a|--max-args|--max-procs|--max-lines|\
                        --delimiter|--arg-file|--eof|--max-chars|--process-slot-var)
                            k=$((k + 2)) ;;
                        -*) k=$((k + 1)) ;;
                        *) break ;;
                    esac
                done
                kw="${xt[*]:$k}"; xa=1 ;;
        esac
        [ "$depth" -gt 0 ] || [ "$xa" = 1 ] || continue
        if segment_has_write "$kw"; then
            [ "$depth" -gt 0 ] && LOOP_SEEN=1
            [ "$xa" = 1 ] && XARGS_SEEN=1
            found=1; break
        fi
    done <<EOF
$t
EOF
    [ "$found" = 1 ]
}

input=""
IFS= read -r -d '' input 2>/dev/null || true
[ "${JIRA_COMPOUND_WRITE_OK:-0}" = "1" ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0
[ -n "$input" ] || exit 0
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-jira-compound-write.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
result=$(jq -r '(.tool_name // "") + "\n" + (.tool_input.command // "")' <<<"$input" 2>/dev/null) || exit 0
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"
[ "$tool" = "Bash" ] || exit 0
[ -n "$cmd" ] || exit 0

FN_DEF=0; HEREDOC_SEEN=0; SUBST_SEEN=0; NL_SEEN=0
bind_cli_vars
quote_mask "$cmd" || exit 0
[ "$FN_DEF" = 1 ] && exit 0
if loop_jira_write "$MASKED"; then
    SHAPE_LOOP=1
else
    SHAPE_LOOP=0
    has_jira_write "$MASKED" || exit 0
fi

hook_dir=$(cd "$(dirname "$0")" && pwd)
gateway="$hook_dir/auto-approve-safe-bash.sh"
[ -f "$gateway" ] || exit 0
gw_rc=0
verdict=$(printf '%s' "$input" | bash "$gateway" 2>/dev/null) || gw_rc=$?
case "$verdict" in
    *'"permissionDecision":"allow"'*) exit 0 ;;
esac
[ "$gw_rc" -eq 0 ] || exit 0

jira_cli="${JIRA_CLI:-}"
if [ -z "$jira_cli" ]; then
    case "${DETECTED_SCRIPT:-}" in
        /*|[A-Za-z]:[/\\]*) jira_cli="$DETECTED_SCRIPT" ;;
        scripts/jira/dist/index.js|./scripts/jira/dist/index.js)
            printf '%s' "$MASKED" | grep -Eq '(^|[[:space:]();&|{}])cd([[:space:]]|$)' && exit 0 ;;
        *) exit 0 ;;
    esac
fi
if [ -z "$jira_cli" ]; then
    primary_root=$(cd "$hook_dir" 2>/dev/null &&
                   cd "$(git rev-parse --git-common-dir 2>/dev/null || echo .)/.." 2>/dev/null &&
                   pwd) || primary_root=""
    if [ -n "$primary_root" ] && [ -f "$primary_root/scripts/jira/dist/index.js" ]; then
        jira_cli="$primary_root/scripts/jira/dist/index.js"
    fi
fi
case "$jira_cli" in *[!A-Za-z0-9/:._-]*) exit 0 ;; esac
[ -z "$jira_cli" ] && jira_cli="<primary-checkout>/scripts/jira/dist/index.js"

verb_label="${DETECTED_VERB:-create}"
case "$verb_label" in
    create)         verb_args=' …same arguments as before… (inline body? pass it as --desc-file <path>)' ;;
    comment)        verb_args=' <TICKET> …same arguments as before… (inline body? pass it as --comment-file <path>)' ;;
    transition)     verb_args=' <TICKET> "<Status Name>"' ;;
    project-create) verb_args=' …same arguments as before…' ;;
    version-*)      verb_args=' <VERSION> …same arguments as before…' ;;
    rank|unlink|'roadmap sync-sprints') verb_args=' …same arguments as before…' ;;
    *)              verb_args=' <TICKET> …same arguments as before…' ;;
esac
shapes=""
add_shape() { shapes="${shapes:+$shapes; }$1"; }
# shellcheck disable=SC2016 # literal `$(…)` in the message, not an expansion
[ "$SUBST_SEEN" = 1 ] && add_shape 'command substitution `$(…)`'
[ "$HEREDOC_SEEN" = 1 ] && add_shape 'a heredoc'
case "$MASKED" in
    *';'*|*'|'*|*'&'*) add_shape 'a chained segment' ;;
    *) [ "$NL_SEEN" = 1 ] && [ "$HEREDOC_SEEN" != 1 ] && add_shape 'a chained segment' ;;
esac
[ "${LOOP_SEEN:-0}" = 1 ] && [ "$SHAPE_LOOP" = 1 ] && add_shape 'a loop (for/while/until/select) around the write'
[ "${XARGS_SEEN:-0}" = 1 ] && add_shape 'an xargs fan-out (one write per input item)'
[ -n "${DETECTED_VAR:-}" ] && add_shape "a variable CLI path \`\$${DETECTED_VAR}\` (write the path out)"
[ -n "${DETECTED_PREFIX:-}" ] &&
    add_shape "the env prefix ${DETECTED_PREFIX} (only a literal JIRA_PROJECT_KEY=<KEY> prefix is approvable)"
[ -n "$shapes" ] || shapes='a shape the auto-approve gateway cannot vet'

# shellcheck disable=SC2016 # single-quoted `$(…)`/`$1` in the message are literal text, not expansions
{
    printf 'block-jira-compound-write: refusing this jira WRITE command SHAPE (not the write itself).\n\n'
    printf 'Jira CLI writes are sanctioned. This command is refused because\n'
    printf 'of its shape: %s.\n' "$shapes"
    printf 'That makes the permission matcher bail out, so the write falls\n'
    printf 'through to the auto-mode classifier and is denied cold as\n'
    printf '"[External System Writes]". Rerunning it as-is will fail again.\n\n'
    if [ "$SHAPE_LOOP" = 1 ]; then
    printf 'Do exactly this — expand it yourself; ONE sanctioned retry shape, no other:\n\n'
    printf '  1. Work out every write the loop/xargs would perform (its item list, the\n'
    printf '     lines of its input file), and evaluate every condition yourself, both\n'
    printf '     in its body and around it (an enclosing if, a && or || before it):\n'
    printf '     issue only the writes the original would have run, maybe none.\n'
    printf '  2. If a write carries a body, write it to a file with the Write tool.\n'
    printf '  3. N writes = N literal commands: each one its OWN Bash call, issued one\n'
    printf '     after another in the original order, the CLI path written out, no\n'
    printf '     loop, no xargs, no $VAR, no chain:\n\n'
    else
    printf 'Do exactly this — ONE sanctioned retry shape, no other:\n\n'
    printf '  1. If the command carries a body, write it to a file with the Write tool\n'
    printf '     (not a heredoc, not `cat >`).\n'
    printf '  2. Reissue the SAME verb (`%s`) with the SAME arguments as ONE literal\n' "$verb_label"
    printf '     command, body passed by file:\n\n'
    fi
    printf '    node %s %s%s\n\n' "$jira_cli" "$verb_label" "$verb_args"
    printf '  Keep the verb you started with — do NOT substitute a different mutation,\n'
    printf '  and keep everything else you already had: every argument (--project and\n'
    printf '  other targeting options included) and a literal JIRA_PROJECT_KEY=<KEY>\n'
    printf '  prefix if you had one. A JIRA_PROJECT_KEY prefix that is not a bare\n'
    printf '  literal (quoted, $VAR, $(…)) is NOT dropped: rewrite it as the literal\n'
    printf '  JIRA_PROJECT_KEY=<KEY> it resolves to, or the write lands in the default\n'
    printf '  project. Drop any other non-JIRA_* VAR=value prefix (LANG/LC_*/TZ aside):\n'
    printf '  it alone makes the command unapprovable. Only an INLINE BODY moves, from\n'
    printf '  text to a file.\n'
    if [ -n "${DETECTED_JIRA_PREFIX:-}" ]; then
    printf '  The prefix %s targets Jira itself (instance, board or field):\n' "$DETECTED_JIRA_PREFIX"
    printf '  do NOT drop it — the write would land somewhere else. Instead stop and ask\n'
    printf '  your chief/operator how to run it'
    case " $DETECTED_JIRA_PREFIX " in
        *' JIRA_BOARD_ID '*) printf ' (JIRA_BOARD_ID: pass --board <id> if the verb takes it)' ;;
    esac
    printf '.\n'
    fi
    printf '  Filing/updating N tickets = N literal commands, not a chain.\n\n'
    [ "$SHAPE_LOOP" = 1 ] &&
    printf 'A classifier denial of a loop over jira writes is this same shape denial:\n  retry as N literal commands, never as another loop shape.\n\n'
    printf 'That shape auto-approves. Do NOT retry other shapes — a retry sequence across\n'
    printf 'shapes reads to the classifier as tool-shopping and gets denied as an auto-mode\n'
    printf 'bypass. If the literal shape is genuinely impossible, say so and ask.\n\n'
    printf 'Bypass for a real carve-out: JIRA_COMPOUND_WRITE_OK=1 claude (launching shell;\n'
    printf 'a per-call prefix does not work).\n'
} >&2
exit 2
