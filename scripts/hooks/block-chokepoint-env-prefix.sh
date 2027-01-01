#!/usr/bin/env bash
# block-chokepoint-env-prefix.sh -- PreToolUse hook (matcher "Bash|PowerShell"):
# DENY env-prefixed invocations of the REGISTERED sanctioned chokepoints.
#
# The sanctioned chokepoints (scripts/chokepoints.json -- one registry, one
# reader; the chokepoint paths x their seam variables live THERE, never
# hardcoded here, because a predicate written twice drifts: PR #1680's
# moonshot fence bypass and #1691's openrouter first-match-wins bug were both
# that defect class) hold standing permission allow-rules so an autonomous
# session may run them unattended. Each also accepts behavior-changing ENV
# OVERRIDES -- test seams and opt-ins (e.g. STOP_WORKER_BRIDGE_ROOT_OVERRIDE
# on stop-worker.sh, PR #1679; ARMAUTOMERGE on merge-on-green.sh). A per-call
# prefix
#     VAR=x bash scripts/handover/merge-on-green.sh
# cannot match the literal allow-rule (the native permission matcher bails
# on VAR= shapes), so it falls through to classifier judgment.
# This guard gives that class its structural home: registered seams are
# denied HERE, with an actionable message, instead of resting on the
# classifier. It is a belt for the sanctioned SET only -- NOT a general
# env-var ban -- and it does not rewrite the chokepoints themselves.
# (Judge context, PR #1679 final panel: an env-prefixed forge of the
# registry adds no marginal capability -- script-internal process
# termination is already hook-invisible for any self-authored script -- so
# this is posture, not an exploit fix.)
#
# INVARIANT (four findings, ONE class): a
# chokepoint is recognized ONLY when its registered path is the
# INVOKED-PROGRAM TOKEN of a command segment -- the shell word standing at
# the segment's command position after TOKENIZING the segment (quote-,
# escape-, and redirection-aware) and stepping over leading assignment
# words and recognized wrappers (env / eval / command / exec / nohup, an
# interpreter word bash / sh / . / source, grouping keywords) -- and a
# seam assignment counts ONLY when it is a leading assignment word (or an
# env/eval-carried assignment) of that SAME segment. Both failure
# directions of the old predicate are structurally impossible under this
# rule: a path in argument position is not the invoked-program token, so
# over-match cannot happen; and word identity comes from the tokenizer,
# not from an enumerated boundary character set, so there is no boundary
# list to leave a character out of -- under-match by "unlisted separator"
# cannot happen either. All four findings were instances of
# violating exactly this invariant: substring-searching a string, then
# patching the characters around the match.
#
# The env option arm: the scanner's model of `env` is
# DERIVED FROM env's real option grammar (the ENV_LONG_OPTS table below),
# not from an enumerated list of spellings -- three CR rounds of "add the
# spelling the last round missed" (-S, then the clustered -vS, then the
# separate operand of --unset / --chdir / --argv0) were one class, and
# this closed it as a class. For every option env accepts, the table
# records exactly one thing: what that option does to the words after it
# (nothing / consumes a data operand, separate or "="-attached /
# re-tokenizes its operand into a command line). Long names match
# exactly or by unique abbreviation (GNU getopt's long-option rule);
# "--" -- and the lone "-" operand -- ENDS option parsing, after which
# every word is assignments-then-command, never an option; and anything
# the table does not resolve gets the documented conservative DEFAULT
# (assume the option MAY consume an operand), so no spelling, known or
# future, can silently park command position on a would-be operand.
#
# That invariant has two more halves.
# The SHORT-cluster arm had no conservative default at all (an unknown
# letter returned "unknown", a bare word-skip) and lacked GNU's -a
# (the short spelling of --argv0): both are the long arm's default now.
# And a -S / --split-string operand does NOT re-enter a fresh shell
# command scan -- GNU env tokenizes the string (shell-like quoting and
# escapes plus the documented "\_" argument separator) and feeds the
# produced argv, with the CLI words after the operand appended, back
# through env's OWN option parsing (coreutils src/env.c,
# parse_split_string): a leading -i / -u / -C inside the string is an
# env OPTION, never the invoked program. scan_split_argv is that model.
#
# The property the whole family must satisfy: the scan is a positional
# SIMULATION of the argv each interpreter in the chain (shell, env, env's
# -S splitter) really receives, so every hand-off between stages must be ARGV-FAITHFUL --
# word count, word order, and word content INCLUDING ZERO-LENGTH WORDS
# -- and every consumption decision must come from the grammar of the
# interpreter that actually consumes the word. A grammar infidelity
# mis-models operand consumption; a REPRESENTATION infidelity is another
# failure: a word stream between stages of bare newline-delimited lines
# fails it, because a zero-length word is indistinguishable
# from no word in that encoding (and $(...) strips trailing newlines),
# so empty words -- which GNU env's -S splitter really produces from
# '' / "" and which real getopt really consumes as operands (env -a ''
# ARM=1 cmd runs cmd WITH the seam; verified on coreutils env) -- would be
# silently dropped, shifting every later word's role. That mis-denies
# as often as it mis-allowed (an empty word standing AT command
# position means nothing can exec, which is the allow direction).
# Closed structurally: every word line in every stream now carries a
# one-character ':' sentinel prefix (a zero-length word is the line
# ':'), producers always emit it, consumers always strip it, and the
# two-line verdict protocols detect a missing second line instead of
# misreading the verdict as the operand. No stage can drop or invent
# a word again without breaking the encoding visibly.
#
# The unassigned-clear class: `env -u NAME` / `env --unset
# NAME` / `env --unset=NAME` clear a registered seam with no assignment
# word, and an in-shell `unset NAME` / `export -n NAME` clears it with no
# assignment word EITHER, from a DIFFERENT segment than the chokepoint's --
# both defeat the INVARIANT's "assignment word" test above while producing
# the exact same effect an env-prefixed VAR=x is denied for. This does not
# loosen the INVARIANT; it names two more ways a segment's seam state can
# change, both still resolved against the SAME registered-name set the
# INVARIANT already checks:
#   - inside `env`'s option state, `-u`/`--unset`'s operand (attached,
#     "=", or the next word -- the same operand-class grammar
#     derives every other env option from) is added to that SEGMENT's
#     names exactly like a leading assignment word would be -- still SAME
#     SEGMENT, still gated on `env` being a recognized wrapper.
#   - `unset NAME` / `export -n NAME`, as a segment's own invoked-program
#     token, is NOT itself checked against the registry (neither is a
#     chokepoint path); instead its argument names are recorded and carried
#     to every LATER segment of the SAME top-level payload's scan_text
#     walk (never earlier ones -- shell execution order is left to right,
#     so an unset cannot retroactively clear a segment already run) --
#     deliberately cross-segment, because unsetting/un-exporting a shell
#     variable IS a cross-segment effect in the shell itself. Both paths
#     still gate the deny on check_invocation's membership test against
#     the matched chokepoint's OWN registered seam list, so a name that is
#     not a registered seam of anything changes nothing (over-match stays
#     closed the same way the assignment form closes it).
#
# `unset`/`export -n`'s OWN option scanning (scan_segment's `unset)` and
# `export)` arms) went through three CR rounds each finding the next edge
# a bash-option-VALIDITY model missed (-fn, the -f leading/trailing
# boundary, `--`, `-x`) -- the ruling is to stop modelling validity at
# all: for `unset`, or an `export` carrying `-n` anywhere in its leading
# run of option-shaped words (`--` and combined forms included), every
# remaining word that does not start with `-` is a candidate name, full
# stop -- no charset check, no leading-vs-trailing distinction, no
# invalid-option branch. This is DELIBERATELY fail-closed rather than
# fail-open: an invalid invocation (`unset -x NAME`) is denied too
# (documented over-deny -- real bash would refuse it and touch nothing
# anyway, so denying it here costs nothing and removes a parser this
# guard has no business re-implementing). Over-deny is the safe direction
# for a guard; a false ALLOW is the defect class this ticket exists for.
#
# The third clearing shape: a plain or exported ASSIGNMENT in
# an earlier segment -- `SEAM=0;` / `export SEAM=;` / `export SEAM=0 &&` --
# clears a registered seam with no `unset`/`export -n`/`env -u` in sight
# either. A segment consumed ENTIRELY as leading assignment words (no
# command word ever reached) is folded into UNSET_NAMES the same way
# `unset`/`export -n` are; `export NAME[=val]`, `-n` or not, is folded
# unconditionally too (`export` never leads into a command position, so
# every non-option word after it is a name, fail-closed, no value
# inspection -- `export SEAM=1` denies too, a documented arming-direction
# over-deny).
#
# The fourth clearing shape: `let`/`declare`/`typeset`/
# `readonly` all assign in the CURRENT shell exactly like a plain assignment
# word does, `printf -v NAME` and `read NAME` write a shell
# variable the same way, and the legacy `$[NAME=0]` arithmetic construct
# assigns too, all with no `unset`/`export -n`/`env -u`/plain assignment in
# sight. Same fail-closed posture, resolved against the SAME registered-name
# set: for `let`/`declare`/`typeset`/`readonly`/`read`, every remaining word
# that does not start with `-`, `=`-suffix stripped, is a candidate name
# (declare -p NAME denies too -- documented over-deny, no option-validity
# model); for `printf`, only `-v`'s operand (attached `-vNAME` or the next
# word) is a candidate -- printf's other arguments are format/data, not
# names. All fold into UNSET_NAMES for later segments exactly like `unset`
# does. `$[...]` is not a segmentation boundary (unlike `$(`/backtick) --
# a segment containing the literal `$[` anywhere has every `NAME=` word in
# it folded into UNSET_NAMES too, no bracket-depth tracking, same fail-closed
# direction. `local` is function-scoped and cannot precede a top-level
# chokepoint, so it is not modelled. `mapfile`/`readarray` DO
# fold: `mapfile NAME` converts a scalar seam into an array bash does not
# export to children, same clearing effect as `unset` -- word-bounded scan
# over every remaining word, same as `let`/`read`, no option-shape model.
#
# The fifth clearing shape: an arithmetic COMMAND `(( ... ))` or
# EXPANSION `$(( ... ))` whose body assigns a registered seam clears it in
# the current shell like `let` does. `((NAME=0))` was already denied only by
# accident (the split body reads as an assignment WORD); the spaced
# `(( NAME = 0 ))`, `+=`, `++`/`--` and comma-joined forms left no assignment
# word and were ALLOWED. segment_cmd now lifts each `((`/`$((` body out whole
# (arith_body, quoted `"$(( ))"` included), scan_segment folds the seam names
# it ASSIGNS (arith_fold). Unlike `let`/`$[...]` this fold names the assignment
# forms rather than denying every mention, because a comparison inside `(( ))`
# (`(( NAME == 0 ))`, `(( NAME > 0 ))`) is the ordinary idiom and must ALLOW.
#
# The round-2 '(' carve-out is CLOSED: an unquoted '(' / ')' / backtick
# (and `$(` / backtick inside double quotes) opens a fresh command
# position via segmentation, so subshell, $(...), and backtick-wrapped
# invocations are recognized. Known residual (documented, unchanged
# posture -- the determined-bypass class this belt does not target;
# the classifier still sees these commands): deliberately
# case-varied paths/vars, a path assembled from shell variables ($X.sh),
# PowerShell-native $env: syntax, sudo / xargs / find -exec wrappers (the
# transparent nice / timeout / stdbuf / ionice / chrt wrappers are NOT a
# residual: scan_segment steps over them, and an option
# wrapper_skip cannot model denies when the segment names a chokepoint),
# multi-statement command substitutions inside double quotes, and string
# reconstruction deeper than the bounded eval / `bash -c` recursion.
#
# DENY CHANNELS: structured permissionDecision:"deny" JSON on stdout (which
# overrides the exit code where parsed) PLUS exit 2 + stderr -- the
# belt-and-braces idiom; see orchestrator-inline-guard.sh and
# test-block-worker-write-fence.sh.
#
# FAIL-OPEN POSTURE: this guard is a belt AROUND chokepoints whose bare
# invocations are already governed by allow-rules + the classifier. Every
# unresolvable input -- missing jq, missing/unparseable registry, empty
# command, unexpected internal error -- ALLOWS. The deny fires only on
# positive evidence (registry entry + invoked-program match + registered
# seam assignment in the same segment). A broken registry must never brick
# the sanctioned bare invocations it exists to protect. Where the
# tokenizer mis-parses an exotic shape, it degrades toward quoted words
# and non-matching segments -- the allow direction -- never toward a
# spurious deny of a bare invocation.
#
# Bypass: set ENV_PREFIX_GUARD_OK=1 in the shell that launched Claude Code
# (Claude cannot inject env vars into hook processes; a per-call prefix
# does NOT reach a hook). Session-sticky; restart without it to re-enable.
# Or comment the hook out in .claude/settings.json.
#
# Env knobs (optional):
#   ENV_PREFIX_GUARD_OK=1   launching-shell bypass (see above)
#   CHOKEPOINT_REGISTRY     registry path override (test seam; default
#                           scripts/chokepoints.json, resolved beside this
#                           hook's parent directory)
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 - allow (default, fail-open)
#   2 - deny; stderr + the stdout JSON carry the reason
#
# bash 3.2-compatible (no ${var,,}, no mapfile, no associative arrays;
# plain indexed arrays only). ASCII only.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail

warn() { echo "block-chokepoint-env-prefix: $*" >&2; }

if [ "${ENV_PREFIX_GUARD_OK:-0}" = "1" ]; then
    exit 0
fi

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-chokepoint-env-prefix.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || { warn "jq not on PATH -- allowing (fail-open, no gate)"; exit 0; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGISTRY="${CHOKEPOINT_REGISTRY:-$SCRIPT_DIR/../chokepoints.json}"

input=""
IFS= read -r -d '' input 2>/dev/null || true
[ -n "$input" ] || exit 0

result=$(jq -r '(.tool_input // {}) as $t | ((.tool_name // "")|tostring) + "\n"
    + (if ($t | has("command")) and $t.command != null
       then (if ($t.command | type) == "string" then "s\n" + $t.command else "x\n" end)
       else "s\n" + (($t.cmd // "")|tostring) end)' <<<"$input" 2>/dev/null || true)
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"
kind="${cmd%%$'\n'*}"
kind="${kind%$'\r'}"
cmd="${cmd#*$'\n'}"
case "$tool" in
    Bash|PowerShell|"") ;;
    *) exit 0 ;;
esac
if [ "$kind" = "x" ]; then
    msg="block-chokepoint-env-prefix: refusing a ${tool:-tool} call whose tool_input.command is present but not a string, so the text that runs cannot be checked.

    Send the command as a JSON string. To bypass this guard intentionally,
    set ENV_PREFIX_GUARD_OK=1 in the LAUNCHING shell (a per-call prefix does
    not reach a hook process); restart without it to re-enable the guard."
    reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) \
        || reason='"block-chokepoint-env-prefix: tool_input.command is not a string -- refusing"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$msg" >&2
    exit 2
fi

[ -n "$cmd" ] || exit 0

case "$tool:$cmd" in
    Bash:cat*"<<"*"'"* | :cat*"<<"*"'"*)
        jh_lib=$SCRIPT_DIR/../lib/judge-heredoc.sh
        # shellcheck source=../lib/judge-heredoc.sh
        if { [ -r "$jh_lib" ] && . "$jh_lib"; } 2>/dev/null && judge_heredoc_write_ok "$cmd"; then
            exit 0
        fi
        ;;
esac

strip_evidence_heredocs() {
    local LC_ALL=C
    local text="$1" line tag path i=0 j n=0 out='' open_re wv_re rest stripped=0 bad=0
    local -a lines=()
    REPLY=$text
    case "$text" in *"<<'"*) ;; *) return 0 ;; esac
    case "$text" in */tmp/claude-*) ;; *) return 0 ;; esac
    open_re="^cat[[:blank:]]+>[[:blank:]]*(/tmp/claude-[0-9]+/[A-Za-z0-9_./+-]+\\.(md|txt))[[:blank:]]+<<[[:blank:]]*'([A-Za-z0-9_]+)'[[:blank:]]*\$"
    wv_re="^[[:blank:]]*(bash[[:blank:]]+)?((/\\.?[A-Za-z0-9_+-][A-Za-z0-9_.+-]*)+/)?scripts/handover/chief-kit/write-verdict\\.sh([[:blank:]]+[A-Za-z0-9_./=:+-]+)*[[:blank:]]*\$"
    while IFS= read -r line || [ -n "$line" ]; do
        lines[n]=$line; n=$((n + 1))
    done <<<"$text"
    while [ "$i" -lt "$n" ]; do
        line=${lines[$i]}
        i=$((i + 1))
        if [[ $line =~ $open_re ]]; then
            path=${BASH_REMATCH[1]}
            tag=${BASH_REMATCH[3]}
            j=$i
            while [ "$j" -lt "$n" ] && [ "${lines[$j]}" != "$tag" ]; do j=$((j + 1)); done
            rest=$text
            rest=${rest//"$line"/}
            rest=${rest//"--evidence-file $path"/}
            case "$path" in *..*) j=$n ;; esac
            case "$rest" in *"$path"*) j=$n ;; esac
            if [ "$j" -lt "$n" ]; then
                out+=$line$'\n'
                stripped=1
                i=$((j + 1))
                continue
            fi
            bad=1
        elif [ -n "${line//[[:blank:]]/}" ]; then
            if [[ $line =~ $wv_re ]]; then
                case "${BASH_REMATCH[2]}" in /tmp/*) bad=1 ;; esac
            else
                bad=1
            fi
        fi
        case "$line" in *[!\ -~$'\t']*) bad=1 ;; esac
        out+=$line$'\n'
    done
    if [ "$stripped" -eq 1 ] && [ "$bad" -eq 0 ]; then
        REPLY=${out%$'\n'}
    fi
}
raw_cmd=$cmd
strip_evidence_heredocs "$cmd"
cmd=$REPLY
raw_stripped=$cmd

cmd="${cmd//\\$'\r\n'/}"
cmd="${cmd//\\$'\n'/}"
cmd_flat=$(tr '\n\r' ';;' <<<"$cmd")

if [ ! -f "$REGISTRY" ]; then  # fail-open-ok: deliberate posture — "no registry → no gate" is this hook's documented stance; an existing-but-unreadable registry is NOT caught here (-f is a plain existence test), it falls through to the jq check below, which fails closed... to the SAME allow branch (jq cannot open it either), so the outcome is identical either way
    warn "registry not found at $REGISTRY -- allowing (fail-open, no gate)"
    exit 0
fi
if ! jq -e 'type == "object"' "$REGISTRY" >/dev/null 2>&1; then  # fail-open-ok: catches an unreadable-but-existing registry too (jq cannot open it) — same documented no-registry posture as above
    warn "registry at $REGISTRY is not a JSON object -- allowing (fail-open, no gate)"
    exit 0
fi

ASSIGN_RE='^[A-Za-z_][A-Za-z0-9_]*[+]?='

ARITH_TAG=$'\001ARITH\001'

split_bytes() {
    local c k=0
    SC=()
    while [ "$k" -lt "$2" ] && IFS= read -r -d '' -n1 c; do
        SC[k]=$c; k=$((k + 1))
    done <<<"$1"
}

arith_body() {
    local i="$2" j k=0 c
    local -a stk=()
    ARITH_BODY=''
    if [ "$AMATCH_BUILT" = "0" ]; then
        AMATCH_BUILT=1
        AMATCH=()
        while [ "$k" -lt "${#SC[@]}" ]; do
            c=${SC[k]-}
            case "$c" in
            '(') stk[${#stk[@]}]=$k ;;
            ')')
                if [ "${#stk[@]}" -gt 0 ]; then
                    AMATCH[${stk[${#stk[@]} - 1]}]=$k
                    unset "stk[${#stk[@]} - 1]"
                fi
                ;;
            esac
            k=$((k + 1))
        done
    fi
    j=${AMATCH[i - 1]-}
    [ -n "$j" ] || return 1
    [ "${SC[j + 1]-}" = ")" ] || return 1
    ARITH_BODY=${1:i:$((j - i))}
    return 0
}

arith_fold() {
    local body="$1" flat='' n re c i=0 k=0 d=0 ins='' nb=${#1}
    local -a spans
    local ns=0
    local ws='[[:space:]]*'
    while [ "$i" -lt "$nb" ]; do
        c=${body:i:1}
        if [ "$d" -eq 0 ]; then
            flat="$flat$c"
            if [ "$c" = "[" ]; then d=1; ins=''; fi
        else
            case "$c" in
            '[') d=$((d + 1)); ins="$ins$c" ;;
            ']')
                d=$((d - 1))
                if [ "$d" -eq 0 ]; then
                    flat="$flat]"; spans[ns]="$ins"; ns=$((ns + 1))
                else
                    ins="$ins$c"
                fi
                ;;
            *) ins="$ins$c" ;;
            esac
        fi
        i=$((i + 1))
    done
    if [ "$d" -ne 0 ]; then flat="$body"; ns=0; fi
    for n in $ALL_SEAM_VARS; do
        [ -n "$n" ] || continue
        re="(^|[^A-Za-z0-9_])${n}${ws}(\\[\\])?${ws}((\\+\\+|--)|(([-+*/%&|^]|<<|>>)?=([^=]|\$)))"
        if [[ $flat =~ $re ]]; then
            unset_add "$n"
            continue
        fi
        re="(\\+\\+|--)${ws}${n}(\$|[^A-Za-z0-9_])"
        if [[ $flat =~ $re ]]; then
            unset_add "$n"
        fi
    done
    while [ "$k" -lt "$ns" ]; do
        arith_fold "${spans[k]}"
        k=$((k + 1))
    done
}

segment_cmd() {
    local s="$1" seg='' c i n sub pdepth=0 confused=0 no_scope="${2:-0}" bdepth=0
    local cmdpos=1 kind='' lb='' nx='' ro=0
    local -a pkind SC AMATCH
    local ptop=0 LC_ALL=C AMATCH_BUILT=0
    n=${#s}
    split_bytes "$s" "$n"
    i=0
    while [ "$i" -lt "$n" ]; do
        c=${SC[i]-}
        case "$c" in
        \')
            seg+="$c"; i=$((i + 1))
            while [ "$i" -lt "$n" ]; do
                [ "${SC[i]-}" = "'" ] && { seg+="'"; i=$((i + 1)); break; }
                seg+="${SC[i]-}"; i=$((i + 1))
            done
            cmdpos=0
            ;;
        \")
            seg+="$c"; i=$((i + 1))
            sub=0
            while [ "$i" -lt "$n" ]; do
                c=${SC[i]-}
                case "$c" in
                \")
                    seg+="$c"; i=$((i + 1)); break
                    ;;
                \\)
                    seg+="$c"; i=$((i + 1))
                    [ "$i" -lt "$n" ] && { seg+="${SC[i]-}"; i=$((i + 1)); }
                    ;;
                \`)
                    if [ "$sub" = "0" ]; then
                        printf '%s\t%s\n' "$pdepth" "$seg\""; seg=''; sub=1
                    else
                        printf '%s\t%s\n' "$pdepth" "$seg"; seg='"'; sub=0
                    fi
                    i=$((i + 1))
                    ;;
                \$)
                    if [ "${SC[i + 1]-}" = "(" ]; then
                        if [ "${SC[i + 2]-}" = "(" ] && arith_body "$s" $((i + 3)); then
                            printf '%s\t%s\n' "$pdepth" "$ARITH_TAG$ARITH_BODY"
                        fi
                        printf '%s\t%s\n' "$pdepth" "$seg\""; seg=''; sub=1; i=$((i + 2))
                    else
                        seg+="$c"; i=$((i + 1))
                    fi
                    ;;
                \))
                    if [ "$sub" = "1" ]; then
                        printf '%s\t%s\n' "$pdepth" "$seg"; seg='"'; sub=0
                    else
                        seg+="$c"
                    fi
                    i=$((i + 1))
                    ;;
                \;|\||\&)
                    if [ "$sub" = "1" ]; then
                        printf '%s\t%s\n' "$pdepth" "$seg"; seg=''
                    else
                        seg+="$c"
                    fi
                    i=$((i + 1))
                    ;;
                *)
                    seg+="$c"; i=$((i + 1))
                    ;;
                esac
            done
            cmdpos=0
            ;;
        \$)
            if [ "${SC[i + 1]-}" = "[" ]; then
                seg+="\$["; i=$((i + 2))
                bdepth=1
                while [ "$i" -lt "$n" ] && [ "$bdepth" -gt 0 ]; do
                    c=${SC[i]-}
                    case "$c" in
                    \[) bdepth=$((bdepth + 1)) ;;
                    \]) bdepth=$((bdepth - 1)) ;;
                    esac
                    seg+="$c"; i=$((i + 1))
                done
                cmdpos=0
            else
                seg+="$c"; i=$((i + 1)); cmdpos=0
            fi
            ;;
        \\)
            seg+="$c"; i=$((i + 1))
            [ "$i" -lt "$n" ] && { seg+="${SC[i]-}"; i=$((i + 1)); }
            cmdpos=0
            ;;
        \{)
            seg+="$c"; i=$((i + 1)); cmdpos=1
            ;;
        \()
            if [ "${SC[i + 1]-}" = "(" ] && arith_body "$s" $((i + 2)); then
                printf '%s\t%s\n' "$pdepth" "$ARITH_TAG$ARITH_BODY"
            fi
            printf '%s\t%s\n' "$pdepth" "$seg"; seg=''
            if [ "$confused" = "0" ]; then
                kind='O'
                if [ "$no_scope" = "1" ]; then
                    kind='O'
                elif [ "$ptop" -gt 0 ] && [ "${pkind[$((ptop - 1))]}" = "O" ]; then
                    kind='O'
                elif [ "$cmdpos" = "1" ]; then
                    lb=''
                    [ "$i" -gt 0 ] && lb="${SC[i - 1]-}"
                    nx="${SC[i + 1]-}"
                    case "$lb" in
                    '$' | '<' | '>' | '=') kind='O' ;;
                    *)
                        if [ "$nx" = "(" ]; then
                            kind='O'
                        else
                            kind='S'
                        fi
                        ;;
                    esac
                fi
                pkind[ptop]="$kind"; ptop=$((ptop + 1))
                if [ "$kind" = "S" ]; then
                    pdepth=$((pdepth + 1))
                    cmdpos=1
                fi
            fi
            i=$((i + 1))
            ;;
        \))
            printf '%s\t%s\n' "$pdepth" "$seg"; seg=''
            if [ "$confused" = "0" ]; then
                if [ "$ptop" -gt 0 ]; then
                    ptop=$((ptop - 1))
                    if [ "${pkind[$ptop]}" = "S" ]; then
                        pdepth=$((pdepth - 1))
                        cmdpos=1
                    fi
                else
                    confused=1
                fi
            fi
            i=$((i + 1))
            ;;
        \&)
            if [ "$ro" = "1" ] || [ "${SC[i + 1]-}" = ">" ]; then
                seg+="$c"; i=$((i + 1)); ro=0; continue
            fi
            printf '%s\t%s\n' "$pdepth" "$seg"; seg=''; cmdpos=1; i=$((i + 1))
            ;;
        \|)
            if [ "$ro" = "1" ]; then
                seg+="$c"; i=$((i + 1)); ro=0; continue
            fi
            printf '%s\t%s\n' "$pdepth" "$seg"; seg=''; cmdpos=1; i=$((i + 1))
            ;;
        \;|\`|$'\n')
            printf '%s\t%s\n' "$pdepth" "$seg"; seg=''; cmdpos=1; i=$((i + 1))
            ;;
        ' ' | $'\t')
            seg+="$c"; i=$((i + 1))
            ;;
        * )
            seg+="$c"; i=$((i + 1)); cmdpos=0
            case "$c" in '<'|'>') ro=1; continue ;; esac
            ;;
        esac
        ro=0
    done
    printf '%s\t%s\n' "$pdepth" "$seg"
}

tokenize_seg() {
    local s="$1" w='' c i n have=0 skip_word=0 LC_ALL=C
    local -a SC
    n=${#s}
    split_bytes "$s" "$n"
    i=0
    while [ "$i" -lt "$n" ]; do
        c=${SC[i]-}
        case "$c" in
        ' '|$'\t')
            if [ "$have" = "1" ]; then
                if [ "$skip_word" = "1" ]; then skip_word=0; else printf ':%s\n' "$w"; fi
                w=''; have=0
            fi
            i=$((i + 1))
            ;;
        \')
            i=$((i + 1)); have=1
            while [ "$i" -lt "$n" ]; do
                [ "${SC[i]-}" = "'" ] && { i=$((i + 1)); break; }
                w+="${SC[i]-}"; i=$((i + 1))
            done
            ;;
        \")
            i=$((i + 1)); have=1
            while [ "$i" -lt "$n" ]; do
                c=${SC[i]-}
                if [ "$c" = '"' ]; then i=$((i + 1)); break; fi
                if [ "$c" = "\\" ]; then
                    i=$((i + 1))
                    if [ "$i" -lt "$n" ]; then
                        case "${SC[i]-}" in
                        '$'|'`'|'"'|\\) : ;;
                        *) w+="\\" ;;
                        esac
                        w+="${SC[i]-}"; i=$((i + 1))
                    fi
                    continue
                fi
                w+="$c"; i=$((i + 1))
            done
            ;;
        '#')
            if [ "${TOK_ENV_SPLIT:-0}" = "1" ] && [ "$have" = "0" ]; then
                break
            fi
            w+="$c"; i=$((i + 1)); have=1
            ;;
        \\)
            i=$((i + 1))
            if [ "$i" -lt "$n" ]; then
                if [ "${TOK_ENV_SPLIT:-0}" = "1" ] && [ "${SC[i]-}" = "_" ]; then
                    if [ "$have" = "1" ]; then
                        if [ "$skip_word" = "1" ]; then skip_word=0; else printf ':%s\n' "$w"; fi
                        w=''; have=0
                    fi
                    i=$((i + 1))
                else
                    w+="${SC[i]-}"; i=$((i + 1)); have=1
                fi
            fi
            ;;
        '<'|'>')
            if [ "$have" = "1" ]; then
                case "$w" in
                ''|*[!0-9]*)
                    if [ "$skip_word" = "1" ]; then skip_word=0; else printf ':%s\n' "$w"; fi
                    ;;
                *) : ;;
                esac
                w=''; have=0
            fi
            while [ "$i" -lt "$n" ]; do
                case "${SC[i]-}" in '<'|'>') i=$((i + 1)) ;; *) break ;; esac
            done
            if [ "${TOK_ENV_SPLIT:-0}" != "1" ]; then
                case "${SC[i]-}" in '&'|'|') i=$((i + 1)) ;; esac
            fi
            skip_word=1
            ;;
        '&')
            if [ "${TOK_ENV_SPLIT:-0}" != "1" ] && [ "${SC[i + 1]-}" = ">" ]; then
                if [ "$have" = "1" ]; then
                    if [ "$skip_word" = "1" ]; then skip_word=0; else printf ':%s\n' "$w"; fi
                    w=''; have=0
                fi
                i=$((i + 1))
                while [ "$i" -lt "$n" ]; do
                    case "${SC[i]-}" in '>') i=$((i + 1)) ;; *) break ;; esac
                done
                skip_word=1
            else
                w+="$c"; i=$((i + 1)); have=1
            fi
            ;;
        * )
            w+="$c"; i=$((i + 1)); have=1
            ;;
        esac
    done
    if [ "$have" = "1" ] && [ "$skip_word" != "1" ]; then
        printf ':%s\n' "$w"
    fi
}

requote_words() {
    local q='' w
    while IFS= read -r w; do
        [ -n "$w" ] || continue
        w=${w#:}
        w=${w//\'/\'\\\'\'}
        if [ -n "$q" ]; then q="$q '$w'"; else q="'$w'"; fi
    done
    printf '%s\n' "$q"
}

deny() {
    local script="$1" var="$2" msg reason
    msg="block-chokepoint-env-prefix: refusing an env-prefixed invocation of a sanctioned chokepoint.

    ${var}=... ${script}

    '${var}' is a registered seam variable for this chokepoint
    (scripts/chokepoints.json). himmel's rule: an env override or opt-in is
    set in the LAUNCHING shell (e.g. '${var}=1 claude'), never as a per-call
    prefix -- a per-call prefix does NOT work and cannot match the standing
    allow-rule either. Run the chokepoint bare (its own opt-in message says
    the same thing), or if this is a test seam, set it from the test suite's
    own process, not the agent's command line.

    Retry as ONE literal command: bash ${script} <same args>
    -- no VAR= prefix, no env wrapper, no \$VAR path.

    To bypass this guard intentionally, set ENV_PREFIX_GUARD_OK=1 in the
    shell that launched Claude Code (a per-call prefix does not reach a
    hook process); restart without it to re-enable the guard."
    reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) \
        || reason='"block-chokepoint-env-prefix: env-prefixed invocation of a sanctioned chokepoint -- set env overrides in the launching shell, not as a per-call prefix"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$msg" >&2
    exit 2
}

deny_unresolvable() {
    local script="$1" msg reason
    msg="block-chokepoint-env-prefix: refusing an env -S / --split-string invocation that mentions a sanctioned chokepoint.

    ${script}

    The split string cannot be fully resolved: it carries an escape, quote
    or character (e.g. \\c, \\t, '#', '\${') whose effect on the resulting
    argv this guard does not model, so it cannot prove no seam variable
    reaches the chokepoint. himmel's rule: set env overrides in the
    LAUNCHING shell, never per call. Run the chokepoint bare; if the text
    only mentions the chokepoint, move it into a file and pass the file.

    Retry as ONE literal command: bash ${script} <same args>
    -- no VAR= prefix, no env wrapper, no \$VAR path.

    To bypass this guard intentionally, set ENV_PREFIX_GUARD_OK=1 in the
    shell that launched Claude Code (a per-call prefix does not reach a
    hook process); restart without it to re-enable the guard."
    reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) \
        || reason='"block-chokepoint-env-prefix: env -S string mentioning a sanctioned chokepoint cannot be fully resolved -- run the chokepoint bare"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$msg" >&2
    exit 2
}

deny_raw_mention() {
    local script="$1" msg reason
    msg="block-chokepoint-env-prefix: refusing a command that names a sanctioned chokepoint together with its seam variable or an env -S / --split-string.

    ${script}

    This check runs on the raw command text before any parsing, so it
    ignores quoting, comments, functions and nesting, and it can over-deny
    (e.g. a command that only PRINTS the chokepoint name next to one of its
    seam variables). himmel's rule: set env overrides in the
    LAUNCHING shell, never per call; run the chokepoint bare. If the text
    only mentions the chokepoint, move it into a file and pass the file.

    Retry as ONE literal command: bash ${script} <same args>
    -- no VAR= prefix, no env wrapper, no \$VAR path.

    To bypass this guard intentionally, set ENV_PREFIX_GUARD_OK=1 in the
    shell that launched Claude Code (a per-call prefix does not reach a
    hook process); restart without it to re-enable the guard."
    reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) \
        || reason='"block-chokepoint-env-prefix: command names a sanctioned chokepoint with its seam variable or env -S -- run the chokepoint bare"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$msg" >&2
    exit 2
}

deny_text_layer() {
    local why="$1" msg reason
    msg="block-chokepoint-env-prefix: refusing a command that ${why}.

    This is the text layer for detached / non-Linux launches (setsid -f, at,
    a double-fork) where the in-session seam guard cannot see the call. It
    runs on the raw command text, ignores parsing and can over-deny.
    himmel's rule: set env overrides in the LAUNCHING shell, never per call;
    run the chokepoint bare with a literal path.

    Only EDITING or searching a file that merely names a seam variable,
    unset or -u beside a scripts/ path? Use the Edit tool, or Write the
    script to a file and run it as: python3 -I <file>. The command text
    then carries no seam word beside a path, so this layer stays quiet.

    To bypass this guard intentionally, set ENV_PREFIX_GUARD_OK=1 in the
    shell that launched Claude Code (a per-call prefix does not reach a
    hook process); restart without it to re-enable the guard."
    reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) \
        || reason='"block-chokepoint-env-prefix: obfuscated chokepoint path, shell-startup seam or seam clear beside a chokepoint -- set env overrides in the LAUNCHING shell, not per call"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$msg" >&2
    exit 2
}

CR=$'\r'
NL=$'\n'

relief_off() {
    local w prog=''
    [[ $1 =~ ^[A-Za-z0-9_./=:@%+,[:blank:]-]*$ ]] || return 0
    for w in $1; do
        case "$(printf '%s' "${w##*/}" | tr '[:upper:]' '[:lower:]')" in env) return 0 ;; esac
        [ -n "$prog" ] && continue
        [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*[+]?= ]] && return 0
        prog=$w
    done
    case "$prog" in
        grep|diff|ls|cat|head|tail|wc|stat|file|cut|uniq|cmp|basename|dirname|realpath|readlink|echo|printf) return 1 ;;
    esac
    return 0
}

env_like_word() {
    local base=${1##*/}
    [ "$base" = env ]
}

env_clear_opt() {
    local t="$1" w prev head=0 hit=1
    local long='(ignore-environment|unset)[[:alnum:]_-]*|(i|ig|ign|igno|ignor|ignore|ignore-|ignore-e|ignore-en|ignore-env|ignore-envi|ignore-envir|ignore-enviro|ignore-environ|ignore-environm|ignore-environme|ignore-environmen|u|un|uns|unse)([^[:alnum:]_-]|$)'
    local opt="(^|[^[:alnum:]_-]|\\\$[[:alnum:]_]+)-([ui]|[[:space:]]|\$|-($long))"
    if relief_off "${2-$t}"; then
        [[ $t =~ $opt ]] || return 1
        case $- in *f*) pobf_relief "${2-$t}" "$opt" && return 1 ;;
            *) set -f; pobf_relief "${2-$t}" "$opt" && { set +f; return 1; }; set +f ;;
        esac
        return 0
    fi
    prev=''
    for w in $t; do
        if [[ $w =~ $opt ]] && [ "$head" = 1 ]; then hit=0; break; fi
        if env_like_word "$w"; then head=1
        else
            case "$w" in
                -*|*=*) ;;
                *) case "$prev" in -*=*) head=0 ;; -*) ;; *) head=0 ;; esac ;;
            esac
        fi
        prev=$w
    done
    return $hit
}

seam_assigned() {
    local t="$1" v="$2" w prev='' el=0
    local re="(^|[^[:alnum:]_])${v}[+]?="
    if relief_off "$t"; then [[ $t =~ $re ]]; return; fi
    for w in $t; do
        if [[ $w =~ $re ]]; then
            case "$prev" in
                *=*) return 0 ;;
                --[A-Za-z]*) [ "$el" = 1 ] && return 0 ;;
                *) return 0 ;;
            esac
        fi
        env_like_word "$w" && el=1
        prev=$w
    done
    return 1
}

pobf_word() {
    local w
    for w in ${1//[;|&<>]/ }; do
        case "$w" in */*) ;; *) continue ;; esac
        w=${w//\$\(/}
        w=${w//\$\{/}
        case "${w#[#~]}" in *[\*\?\[\{\(\#^\~]*) return 0 ;; esac
    done
    return 1
}

pobf_tok() {
    if [ -n "$body" ]; then TOK[n]=$body; TK[n]=$q; F="$F$T1$n$T1"; n=$((n + 1)); fi
    body=''
}

pobf_rgshape() {
    local r=$1 o='' pre k w rc=1 fl=1 T1=$'\001'
    while :; do
        case "$r" in *"$T1"*"$T1"*) ;; *) break ;; esac
        pre=${r%%"$T1"*}; r=${r#*"$T1"}; k=${r%%"$T1"*}; r=${r#*"$T1"}
        o="$o$pre"
        case "${TK[k]-}" in
            S) o="${o}x" ;;
            D) case "${TOK[k]}" in *[\\\$\`]*) return 0 ;; esac; o="${o}x" ;;
            A) return 0 ;;
            *) o="$o " ;;
        esac
    done
    o="$o$r"
    case $- in *f*) fl=0 ;; esac
    set -f
    for w in ${o//[<>]/ }; do
        case "$w" in
            *\\*|*\$*|*\`*|'~'*|*[\*\?\[\{\}]*) rc=0; break ;;
        esac
    done
    [ "$fl" = 1 ] && set +f
    return "$rc"
}

pobf_exp() {
    local x=$1 m=$2 r='' seg ks='' lo=-1 hi=-1 prev=0 ov=0 k
    case "$x" in *"$T1"*) r=${x#*"$T1"} ;; esac
    while :; do
        case "$r" in *"$T1"*) ;; *) break ;; esac
        seg=${r%%"$T1"*}; r=${r:${#seg}+1}
        case "$seg" in ''|*[!0-9]*|0?*) prev=0; continue ;; esac
        if [ "${#seg}" -gt 9 ] || [ "$seg" -ge "$n" ]; then prev=0; continue; fi
        [ "$prev" = 1 ] && ov=1
        prev=1
        ks="$ks $seg"
        if [ "$lo" -lt 0 ] || [ "$seg" -lt "$lo" ]; then lo=$seg; fi
        [ "$seg" -gt "$hi" ] && hi=$seg
        [ "$m" = r ] && case "${TOK[seg]}" in *[!0-9]*) ;; *) ov=1 ;; esac
    done
    if [ "$ov" = 1 ]; then
        k=$lo
        [ "$m" = r ] && hi=$((n - 1))
        while [ "$k" -le "$hi" ]; do
            case "$x" in *"$T1"*"$T1"*) ;; *) break ;; esac
            pobf_put
            k=$((k + 1))
        done
    else
        for k in $ks; do pobf_put; done
    fi
    if [ "$m" = r ]; then
        k=${x##*[!"$NL"]}
        x=${x%"$k"}
    fi
    PX=$x
}

pobf_put() {
    case "$x" in
        *"$T1$k$T1"*)
            case "$m" in
                r) x=${x//"$T1$k$T1"/"${TOK[k]}"} ;;
                p) x=${x//"$T1$k$T1"/" ${TOK[k]} "} ;;
                *) x=${x//"$T1$k$T1"/ } ;;
            esac ;;
    esac
}

# git-env-ok: no git invocation; "git" is only a word matched in the screened command text
POBF_GIT_SAFE=' --oneline --stat --name-only --name-status --no-color --color --count --line-number --max-count --all --since --until --after --before --author --committer --grep --format --pretty --abbrev --abbrev-commit --short --porcelain --branch --cached --others --exclude-standard --ignore-case --files-with-matches --files-without-match --fixed-strings --extended-regexp --basic-regexp --perl-regexp --word-regexp --invert-match --no-index --untracked --show-toplevel --git-dir --abbrev-ref --verify --heads --tags --quiet --null --heading --break --and --or --not --all-match --recurse-submodules --text --full-name --first-parent --merges --no-merges --reverse --skip --diff-filter --follow --decorate --graph --date --shortstat --numstat --summary --patch --no-patch --stdin --revs-only --no-flags --flags --sq --default --symbolic --symbolic-full-name --is-inside-work-tree --is-bare-repository --show-cdup --show-prefix --git-common-dir --absolute-git-dir --deleted --modified --ignored --directory --error-unmatch --eol --stage --unmerged --killed '
POBF_XOPT_LONG='open-files-in-pager pager paginate exec ext-diff textconv output upload-pack receive-pack pre compress editor config-env'
pobf_xshort() {
    case "$1" in
        git) [[ $2 =~ ^-[^-]*O ]] ;;
        find) case "$2" in -exec*|-ok*|-fprint*|-fls*) return 0 ;; *) return 1 ;; esac ;;
        ls|cat|grep|egrep|fgrep|head|tail|wc|echo|diff|uniq|cut|stat|file|du|jq|basename|dirname|realpath|readlink|tr|column|nl|tac|rev|fold|fmt|paste|rm|test|'['|printf|sort|rg) return 1 ;;
        *) [[ $2 =~ ^-[^-]*[OxX] ]] ;;
    esac
}
pobf_xopt() {
    local rc fl=1
    case $- in *f*) fl=0 ;; esac
    set -f
    pobf_xopt_scan "$@" && rc=0 || rc=$?
    [ "$fl" = 1 ] && set +f
    return "$rc"
}
pobf_xopt_scan() {
    local w n p
    for w in $2; do
        if [[ $w == --* ]]; then
            n=${w%%=*}; n=${n#--}
            if [ -n "$n" ]; then
                for p in $POBF_XOPT_LONG; do
                    case "$p" in "$n"*) return 0 ;; esac
                done
            fi
        fi
        case "$w" in
            -*\\*|-*\'*|-*\"*) return 0 ;;
            --) ;;
            --open-files-in-pager*|--pager*|--paginate*|--exec*|--ext-diff*|--textconv*|--output*|--upload-pack*|--receive-pack*|--pre|--pre=*|--hostname-bin|--hostname-bin=*|--compress*|--editor*|--config-env*) return 0 ;;
            --*) [ "$1" = git ] || continue
                 case "$POBF_GIT_SAFE" in *" ${w%%=*} "*) ;; *) return 0 ;; esac ;;
            -*) pobf_xshort "$1" "$w" && return 0 ;;
        esac
    done
    return 1
}
pobf_xglob() {
    local w n rc=1 fl=1
    case $- in *f*) fl=0 ;; esac
    set -f
    for w in ${1//[<>]/ }; do
        case "$w" in '['|']'|'{'|'}'|'[['|']]') continue ;; esac
        n=${w%%=*}
        case "$w" in
            '{'*|'['*|'?'*|'*'*) rc=0; break ;;
        esac
        if [[ $n =~ ^-.*[\{\[?*] ]]; then rc=0; break; fi
        if [[ $w =~ \{(-|[^}]*,-) ]]; then rc=0; break; fi
    done
    [ "$fl" = 1 ] && set +f
    return "$rc"
}

# prim-ok: a command-name list the guard matches against, not a realpath call
POBF_NAMES='ls cat grep egrep fgrep head tail wc echo diff uniq cut stat file du jq basename dirname realpath readlink test tr column nl tac rev fold fmt paste rm find git bash sh zsh dash ksh mksh gh printf sort rg sed gsed awk gawk mawk python python3 node perl ruby command builtin time'

# shellcheck disable=SC2016,SC1003,SC2295
pobf_relief() {
    local t="$1" F='' L rest q md=U body='' n=0 hn=0 hi=0 hb='' cmp i j k c c2 w s x cls nf ostk bqi sub=0 bq=0 stack='' ap wr=0
    local PX p tl rd=0 ea sa eo=${2-} z xr cx
    local -a TOK TK HD HDASH HQ HIX ST SP SS CL CW C2 FL CO XP ED
    local SQ="'" DQ='"' BQ='`' T1=$'\001' T2=$'\002' T3=$'\003' T5=$'\005' TAB=$'\t'
    local g_dq="[${DQ}\\\\\$${BQ}]*"
    local g_uq="[${SQ}${DQ}\\\\\$#<()${BQ}]*"
    local g_sp="[\$();&|${BQ}${NL}]*"
    local re_an="^(([^${SQ}\\\\]|\\\\.)*)${SQ}(.*)\$"
    local re_hd="^<<(-?)[[:blank:]]*(${SQ}([^${SQ}]*)${SQ}|${DQ}([^${DQ}]*)${DQ}|\\\\?([^][:blank:];|&<>()${SQ}${DQ}\\\\]+))(.*)\$"
    local re_wr=">[>|]?[[:blank:]]*([^[:blank:];|&()<>${NL}]*)"
    local re_pa="[^][:blank:];|&()\$<>${BQ}=${NL}]\\(|\\)[^][:blank:];|&()<>${BQ}${NL}]"
    local re_eq="(^|[[:blank:];|&(${NL}])=\\("
    local re_ep="\\([[:blank:]]*\\)"
    local re_dw="(^|[^[:alnum:]_])(alias|unalias|function|hash|enable|disable|zmodload|autoload)([^[:alnum:]_]|\$)"
    local re_as="(^|[[:blank:];|&(${NL}])(PATH|path|LD_[[:alnum:]_]*|DYLD_[[:alnum:]_]*|IFS|BASH_ENV|ENV|ZDOTDIR)\\+?="
    local re_fp="(^|[^[:alnum:]_])(functions|dis_functions|aliases|dis_aliases|galiases|dis_galiases|saliases|dis_saliases|commands|BASH_ALIASES|BASH_CMDS|fpath|FPATH|enable|autoload)([^[:alnum:]_]|\$)"
    local re_sa="(^|[^[:alnum:]_])set([[:blank:]]+[-+][[:alnum:]]*)*[[:blank:]]+[-+][[:alnum:]]*A"
    local re_ix="readpipe|passthru|proc_open|syscall|fork|Open3|system|popen|shell=|subprocess|Popen|spawn|exec|eval|qx|os\\.|child_process|pty|__import__|importlib|getattr|require|ctypes|Kernel|open3|IO\\.|%x|${BQ}|\\|-|-\\|"
    case "$t" in *"$T1"*|*"$T2"*) return 1 ;; esac
    t=${t//\\$NL/}
    while IFS= read -r L; do
        if [ "$hi" -lt "$hn" ]; then
            cmp=$L
            [ "${HDASH[hi]}" = - ] && cmp=${L#"${L%%[!"$TAB"]*}"}
            if [ "$cmp" = "${HD[hi]}" ]; then
                TOK[HIX[hi]]=$hb; hb=''; hi=$((hi + 1))
                continue
            fi
            if [ "${HQ[hi]}" = 0 ]; then
                case "$L" in *'$('*|*"$BQ"*) return 1 ;; esac
            fi
            hb="$hb$L$NL"
            continue
        fi
        [[ $L =~ ^.*$ ]] || return 1
        rest=${L:0:256}; tl=${L:256}
        while :; do
            if [ -n "$tl" ] && [ "${#rest}" -lt 4 ]; then rest="$rest${tl:0:256}"; tl=${tl:256}; fi
            [ -n "$rest" ] || break
            q=${md#"${md%?}"}
            case "$q" in
                S)
                    case "$rest" in
                        *"$SQ"*)
                            p=${rest%%"$SQ"*}
                            body="$body$p"; rest=${rest:${#p}+1}; md=${md%?}; pobf_tok ;;
                        *) body="$body$rest"; rest='' ;;
                    esac
                    continue ;;
                A)
                    rest="$rest$tl"; tl=''
                    if [[ $rest =~ $re_an ]]; then
                        body="$body${BASH_REMATCH[1]}"; rest=${BASH_REMATCH[3]}; md=${md%?}; pobf_tok
                    else body="$body$rest"; rest=''; fi
                    continue ;;
                D)
                    p=${rest%%$g_dq}
                    body="$body$p"; rest=${rest:${#p}}
                    [ -n "$tl" ] && [ "${#rest}" -lt 4 ] && continue
                    case "$rest" in
                        '') ;;
                        "$DQ"*) md=${md%?}; pobf_tok; rest=${rest#?} ;;
                        '\') return 1 ;;
                        '\'*) body="$body${rest:0:2}"; rest=${rest#??} ;;
                        '$('*) pobf_tok; md="${md}C"; F="$F$T3\$("; rest=${rest#??} ;;
                        "$BQ"*) pobf_tok; md="${md}B"; F="$F $BQ"; rest=${rest#?} ;;
                        *) body="$body${rest:0:1}"; rest=${rest#?} ;;
                    esac
                    continue ;;
            esac
            p=${rest%%$g_uq}
            F="$F$p"; rest=${rest:${#p}}
            [ -n "$tl" ] && [ "${#rest}" -lt 4 ] && continue
            case "$rest" in
                '') ;;
                "$SQ"*) md="${md}S"; rest=${rest#?} ;;
                "$DQ"*) md="${md}D"; rest=${rest#?} ;;
                '$'"$SQ"*) md="${md}A"; rest=${rest#??} ;;
                '$('*) md="${md}C"; F="$F\$("; rest=${rest#??} ;;
                '$'*) F="$F\$"; rest=${rest#?} ;;
                '\') return 1 ;;
                '\'*) F="$F${rest:0:2}"; rest=${rest#??} ;;
                '#'*)
                    case "$F" in
                        ''|*[[:blank:]\;\|\&\(\)]|*"$NL"|*"$BQ") rest=''; tl='' ;;
                        *) F="$F#"; rest=${rest#?} ;;
                    esac ;;
                '('*) case "$q" in C|P) md="${md}P" ;; esac; F="$F("; rest=${rest#?} ;;
                ')'*)
                    F="$F)"; rest=${rest#?}
                    case "$q" in C|P) md=${md%?}; case "$md" in *D) F="$F$T5" ;; esac ;; esac ;;
                "$BQ"*)
                    F="$F$BQ"; rest=${rest#?}
                    if [ "$q" = B ]; then
                        md=${md%?}; case "$md" in *D) F="$F " ;; esac
                    else md="${md}B"; fi ;;
                '<<<'*) F="$F<<<"; rest=${rest#???} ;;
                '<<'*)
                    rest="$rest$tl"; tl=''
                    [[ $rest =~ $re_hd ]] || return 1
                    HDASH[hn]=${BASH_REMATCH[1]}
                    HD[hn]="${BASH_REMATCH[3]}${BASH_REMATCH[4]}${BASH_REMATCH[5]}"
                    case "${BASH_REMATCH[2]}" in "$SQ"*|"$DQ"*|'\'*) HQ[hn]=1 ;; *) HQ[hn]=0 ;; esac
                    rest=${BASH_REMATCH[6]}
                    HIX[hn]=$n; TOK[n]=''; F="$F $T1$n$T1 "; n=$((n + 1)); hn=$((hn + 1)) ;;
                *) F="$F${rest:0:1}"; rest=${rest#?} ;;
            esac
        done
        [ "$hi" -lt "$hn" ] && [ "$md" != U ] && return 1
        case "$md" in
            *[SDA]) body="$body$NL" ;;
            *) F="$F$NL" ;;
        esac
    done <<< "$t"
    [ "$md" = U ] && [ "$hi" = "$hn" ] || return 1
    case "$F" in *'<('*|*'>('*) return 1 ;; esac
    local FM=$F
    F=${F//$T3/ }; F=${F//$T5/ }
    local re_cp="(^|[;&|({!${NL}]|(^|[[:blank:]])(then|do|else|elif|builtin|command|exec|time|coproc|noglob|nocorrect|eval)[[:blank:]])[[:blank:]]*"
    local re_ev="${re_cp}eval([^[:alnum:]_]|\$)"
    local re_sr="(^|[^[:alnum:]_.])source([^[:alnum:]_]|\$)|${re_cp}\\.[[:blank:]]"
    [[ $F =~ $re_ev ]] && return 1
    [[ $F =~ $re_sr ]] && return 1
    local re_op="${T3}\\\$[[:blank:]]*\$"
    local sp=0
    local -a stk
    local re_dp='(^|[^$])\(\('
    [[ $F =~ $re_dp ]] && return 1
    local re_rd='^[0-9]*(<<<|<>|>>|>\||&>|<|>)(.*)$'
    local re_tr='(^|[^[:alnum:]_])(DEBUG|ERR|ZERR|RETURN)([^[:alnum:]_]|$)'
    local re_mc='[[:blank:]]-[[:alnum:]]*C'
    local re_ec='[[:blank:]]-[[:alnum:]]*c'
    local cw sk bj skf G sg
    local -a bqs
    G=${FM//\\$BQ/$'\004'}
    IFS=$BQ read -r -d '' -a bqs <<< "$G" || :
    for bj in "${!bqs[@]}"; do
        skf=0; [ "$bj" -gt 0 ] && [ $((bj % 2)) = 0 ] && skf=1
        sg=${bqs[bj]//>&/>}; sg=${sg//<&/<}; sg=${sg//&>/>}
        while IFS= read -r L; do
            [ "$skf" = 1 ] && { skf=0; continue; }
            cw=''; sk=0
            if [[ $L == "$T5"* ]]; then
                [ "$sp" -gt 0 ] || return 1
                sp=$((sp - 1)); cw=${stk[sp]}; L=${L#?}
                case "$L" in
                    ''|[[:blank:]]*) ;;
                    *[[:blank:]]*) L=${L#*[[:blank:]]} ;;
                    *) L='' ;;
                esac
            fi
            for w in $L; do
                case "$w" in
                    '[['|if|then|elif|else|fi|while|until|do|done|for|select|case|'esac'|in|function|coproc|time|'!'|'{'|'}'|always|foreach|repeat) return 1 ;;
                esac
            done
            for w in $L; do
                [ -n "$cw" ] && break
                [ "$sk" = 1 ] && { sk=0; continue; }
                case "$w" in
                    if|then|do|else|elif|while|until|'!'|'{'|'}'|time|coproc|nocorrect|noglob|builtin|command|exec|-*) continue ;;
                    repeat) sk=1; continue ;;
                esac
                if [[ $w =~ $re_rd ]]; then [ -z "${BASH_REMATCH[2]}" ] && sk=1; continue; fi
                [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?= ]] && continue
                cw=$w; break
            done
            case "$cw" in
                '') ;;
                *"$T1"*|*"$T2"*|*\\*|*\$*|*\{*|*\}*) return 1 ;;
                eval|source|.) return 1 ;;
                trap) [[ $L =~ $re_tr ]] && return 1 ;;
                mapfile|readarray) [[ $L =~ $re_mc ]] && return 1 ;;
                emulate) [[ $L =~ $re_ec ]] && return 1 ;;
            esac
            if [[ $L =~ $re_op ]]; then stk[sp]=$cw; sp=$((sp + 1)); fi
        done <<< "${sg//[;&|()]/$NL}"
    done
    [ "$sp" = 0 ] || return 1
    [[ $F =~ $re_ep || $F =~ $re_fp || $F =~ $re_sa ]] && return 1
    [[ $F =~ $re_eq || $F =~ $re_pa || $F =~ $re_dw || $F =~ $re_as ]] && return 1
    F=${F//[0-9]>&[0-9]/ }
    F=${F//>&[0-9]/ }
    F=${F//[0-9]>&-/ }
    F=${F//>&-/ }
    F=${F//<&[0-9]/ }
    F=${F//&>/>}
    F=${F//|&/|}
    rest=${F:0:256}; tl=${F:256}; s=''; i=0; ostk=''; bqi=0
    while :; do
        p=${rest%%$g_sp}
        s="$s$p"; rest=${rest:${#p}}
        if [ -n "$tl" ] && [ "${#rest}" -lt 4 ]; then rest="$rest${tl:0:256}"; tl=${tl:256}; continue; fi
        case "$rest" in '$'[!\(]*|'$') s="$s\$"; rest=${rest#?}; continue ;; esac
        sub=0; case "$stack" in *S*) sub=1 ;; esac
        [ "$bq" = 1 ] && sub=1
        ST[i]=$s; SS[i]=$sub; SP[i]=0; s=''
        [ -z "${CO[i]-}" ] && CO[i]=-1
        case "$rest" in
            '') i=$((i + 1)); break ;;
            '$(('*) stack="PP$stack"; ostk="- - $ostk"; rest=${rest#???} ;;
            '$('*) stack="S$stack"; ostk="$i $ostk"; rest=${rest#??} ;;
            '('*) stack="P$stack"; ostk="- $ostk"; rest=${rest#?} ;;
            ')'*)
                stack=${stack#?}; w=${ostk%% *}; ostk=${ostk#* }
                case "$w" in -|'') ;; *) CO[i + 1]=$w ;; esac
                rest=${rest#?} ;;
            "$BQ"*)
                if [ "$bq" = 0 ]; then bqi=$i; else CO[i + 1]=$bqi; fi
                bq=$((1 - bq)); rest=${rest#?} ;;
            '||'*|'&&'*|';;'*) rest=${rest#??} ;;
            '|'*) SP[i]=1; rest=${rest#?} ;;
            *) rest=${rest#?} ;;
        esac
        i=$((i + 1))
    done
    local rgcfg=0
    case "$t$F" in *RIPGREP_CONFIG_PATH*) rgcfg=1 ;; esac
    j=0
    while [ "$j" -lt "$i" ]; do
        s=${ST[j]//[<>]/ }
        c=''; c2=''; ap=0
        for w in $s; do
            [ -n "$c" ] && { c2=$w; break; }
            case "$w" in
                if|then|do|else|elif|while|until|'!'|'{'|'}'|time|command|builtin) continue ;;
            esac
            [[ $w =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]] && { ap=1; continue; }
            c=$w
        done
        case "$c" in /bin/*/*|/usr/bin/*/*) ;; /bin/*|/usr/bin/*) c=${c##*/} ;; esac
        pobf_exp "${ST[j]}" p; x=$PX; XP[j]=$x
        pobf_exp "${ST[j]}" r; xr=$PX
        cx=9
        FL[j]=0
        for x in "${XP[j]}" "$xr"; do
        cls=0
        case "$c" in
            ls|cat|grep|egrep|fgrep|head|tail|wc|echo|diff|uniq|cut|stat|file|du|jq|basename|dirname|realpath|readlink|tr|column|nl|tac|rev|fold|fmt|paste|rm) cls=2 ;;
            test|'[') case "$x" in *-v*) ;; *) cls=2 ;; esac ;;
            find) case "$x" in *-exec*|*-ok*|*-fprint*|*-fls*) ;; *) cls=2 ;; esac ;;
            git) case "$c2" in
                     grep|log|show|status|ls-files|rev-parse)
                         case "$x" in *--ext-diff*|*--textconv*|*--output*|*--open-files-in-pager*) ;;
                             *) [[ $x =~ (^|[[:space:]])-[[:alnum:]]*O ]] || cls=2 ;;
                         esac ;;
                 esac ;;
            bash|sh|zsh|dash|ksh|mksh)
                case "$c2" in -*|''|/dev/*|/proc/*) ;; *) [[ $c2 =~ ^[A-Za-z0-9_./+-]+$ ]] && cls=2 ;; esac ;;
            gh) [[ $x =~ extension|ext[[:space:]]|codespace|ssh|browse|alias|config ]] || cls=1 ;;
            printf) case "$x" in *-v*) ;; *) cls=2 ;; esac ;;
            sort) case "$x" in *--compress*) ;; *) cls=2 ;; esac ;;
            rg) [[ $x =~ --(pre|hostname-bin)([^[:alnum:]-]|$) ]] || cls=2 ;;
            python|python3|node) [[ $x =~ $re_ix ]] || cls=1 ;;
            perl|ruby) [[ $x =~ $re_ix || $x =~ open ]] || cls=1 ;;
        esac
        [ "$cls" -lt "$cx" ] && cx=$cls
        done
        cls=$cx; x=${XP[j]}
        [ "$ap" = 1 ] && case "$c" in bash|sh|zsh|dash|ksh|mksh) ;; *) cls=0 ;; esac
        ED[j]=0
        [ "$ap" = 0 ] && case "$c" in sed|gsed) ED[j]=1 ;; esac
        if [ "${CO[j]-}" -ge 0 ] 2>/dev/null && [ "${CO[j]}" -lt "$j" ]; then
            cls=${CL[CO[j]]}; c=${CW[CO[j]]}; c2=${C2[CO[j]]}; ED[j]=${ED[CO[j]]}
        fi
        [ "$cls" != 0 ] && { pobf_xopt "$c" "$x" || pobf_xopt "$c" "$xr" || pobf_xglob "${ST[j]}"; } && cls=0
        [ "$c" = rg ] && [ "$cls" != 0 ] && { [ "$rgcfg" = 1 ] || pobf_rgshape "${ST[j]}" || { [ "${CO[j]-}" -ge 0 ] 2>/dev/null && [ "${CO[j]}" -lt "$j" ]; }; } && cls=0
        CL[j]=$cls; CW[j]=$c; C2[j]=$c2
        [ "$cls" = 2 ] && FL[j]=1
        j=$((j + 1))
    done
    nf=0
    j=1
    while [ "$j" -lt "$i" ]; do
        [ "${SP[j - 1]}" = 1 ] && [ "${FL[j]}" = 0 ] && nf=1
        j=$((j + 1))
    done
    x=$F
    while [[ $x =~ $re_wr ]]; do
        w=${BASH_REMATCH[1]}
        x=${x/>/ }
        case "$w" in /dev/null|/dev/stderr|/dev/stdout|/dev/tty) continue ;; esac
        wr=1
        [ "$nf" = 1 ] && break
        if [ "$rd" = 0 ]; then
            rd=1; ea=$T2; sa=$T2; j=0
            while [ "$j" -lt "$i" ]; do
                pobf_exp "${CW[j]}" r; c=$PX
                ea="$ea$c$T2"
                case "$c" in
                    bash|sh|zsh|dash|ksh|mksh|source|.|exec|eval|xargs|env|nohup|setsid|timeout)
                        s=${ST[j]}
                        [ "${CL[j]}" = 2 ] && s=${C2[j]}
                        while [[ $s =~ $re_wr ]]; do s=${s/"${BASH_REMATCH[0]}"/ }; done
                        pobf_exp "$s" r; sa="$sa$PX$T2" ;;
                esac
                j=$((j + 1))
            done
        fi
        pobf_exp "$w" r; w=${PX##*/}
        [ -z "$w" ] && { nf=1; break; }
        case "$ea" in *"$w$T2"*) nf=1 ;; esac
        case "$sa" in *"$w"*) nf=1 ;; esac
    done
    j=0
    while [ "$j" -lt "$i" ]; do
        case "${CW[j]}" in
            tee|cp|mv|install|ln) wr=1 ;;
            dd) case "${ST[j]}" in *of=*) wr=1 ;; esac ;;
        esac
        j=$((j + 1))
    done
    if [ "$wr" = 1 ]; then
        j=0
        while [ "$j" -lt "$i" ]; do
            c=${CW[j]}
            case "$c" in
                '') ;;
                */*) nf=1 ;;
                *) case " $POBF_NAMES " in *" $c "*) ;; *) nf=1 ;; esac ;;
            esac
            j=$((j + 1))
        done
    fi
    j=0
    while [ "$j" -lt "$i" ]; do
        cls=${CL[j]}
        [ "$nf" = 1 ] && cls=0
        [ "${SS[j]}" = 1 ] && cls=0
        if [ -n "$eo" ]; then
            [ "$cls$nf${SS[j]}${ED[j]}" = 0001 ] && cls=1
            case "$cls" in
                2) ;;
                1) z=''
                   for w in ${ST[j]}; do
                       case "$w" in *"$T1"*) ;; -*) continue ;; esac
                       z="$z $w"
                   done
                   pobf_exp "$z" p
                   [[ $PX =~ $eo ]] && return 1 ;;
                *) [[ ${XP[j]} =~ $eo ]] && return 1 ;;
            esac
            j=$((j + 1))
            continue
        fi
        case "$cls" in
            2) ;;
            1) pobf_exp "${ST[j]}" s
               pobf_word "$PX" && return 1 ;;
            *) pobf_word "${XP[j]}" && return 1 ;;
        esac
        j=$((j + 1))
    done
    return 0
}

IFS= read -r -d '' OBF_AST_JQ <<'OBF_AST_EOF' || true # swallow-ok: read -d '' returns 1 at the heredoc's end
def lit: .t == "lit";
def wv: .v // "";
def isin($s): . as $x | $s | any(. == $x);
def shells: ["bash", "sh", "zsh", "dash", "ksh", "mksh"];
def verbs: ["export", "env", "exec", "eval", "declare", "typeset", "readonly",
  "local", "let", "unset", "source", ".", "getopts",
  "alias", "set", "shopt", "enable", "trap"] + shells;
def data: ["cd", "pwd", "echo", "cat", "head", "tail", "wc", "ls", "cut",
  "tr", "sort", "uniq", "nl", "jq", "grep", "egrep", "fgrep", "diff", "cmp",
  "comm", "paste", "column", "fold", "fmt", "base64", "od", "xxd",
  "hexdump", "sha256sum", "sha1sum", "md5sum", "cksum", "mkdir", "cp", "mv",
  "rm", "rmdir", "chmod", "touch", "ln", "date", "basename", "dirname",
  "realpath", "readlink", "stat", "file", "test", "[", "true", "false",
  "sleep", "tee", "mktemp", "seq", "du", "df", "find", "gh", "shellcheck",
  "shfmt", "tree", "rg"];
def pyspawn: "subprocess|environ|putenv|unsetenv|system|popen|fork|exec|spawn|Popen|commands\\.|__import__|__dict__|__builtins__|__getattribute__|__subclasses__|__globals__|__class__|__loader__|getattr|attrgetter|methodcaller|getmembers|modules|globals|locals|vars[[:space:]]*\\(|dir[[:space:]]*\\(|eval|compile|\\b(pty|ctypes|cffi|importlib|inspect|marshal|pickle|shelve|runpy|timeit|doctest|pdb|bdb|cProfile|profile|trace|code|codeop|webbrowser)\\b";
def jsspawn: "child_process|exec|spawn|fork|process(?!\\.(argv|stdout|stderr|exitCode|exit|cwd)\\b)|Bun|Deno|eval|Function|constructor|__proto__|prototype|globalThis|Reflect|Proxy|import[[:space:]]*\\(|worker_threads|\\b(global|this|module|arguments|vm)\\b|require(?![[:space:]]*\\([[:space:]]*[\"'](node:)?(fs|path)[\"'][[:space:]]*\\))";
def optw: lit and (wv | startswith("-") and . != "-" and . != "--");
def optglob: lit and .g and (wv | test("^[-*?\\[]"));
def noptglob: (.argv // []) as $a
  | ([range(1; $a | length) | select($a[.] | lit and (.g | not) and wv == "--")] | first // ($a | length)) as $e
  | ($a[1:$e] | all(.[]; optglob | not));
def hdin: (.redirs // []) as $r
  | ($r | all(.[]; ((.fd // "0") | test("^[0-9]+$")) and (((.op // "") | isin(["<&", ">&", "<>"])) | not)))
  and ($r | map(select((((.fd // "0") | tonumber) == 0) and (.hdoc or ((.op // "") | startswith("<")))))
    | length > 0 and (last | .hdoc));
def inline: .argv[1:] as $a
  | first(range(0; ($a | length) + 1) as $i | select(($a[$i] == null) or (($a[$i] | optw) | not)) | $i) as $n
  | ($a[:$n] | map(wv)) as $o
  | if .prog == "node" then (($o | any(.[]; isin(["-e", "-p", "--eval", "--print"])))
      and ($o | all(.[]; isin(["-e", "-p", "--eval", "--print", "--no-warnings"]) or test("^--input-type=(module|commonjs)$"))))
      or ((($a | map(select(lit) | wv)) == ["-"]) and hdin)
    else ($o | all(.[]; test("^-[bBdEhIOPqsSuvRx]*c?$")))
      and (($o | any(.[]; test("^-[bBdEhIOPqsSuvRx]*c$"))) or ((($a[$n] // null) | . != null and lit and wv == "-") and hdin)) end;
def plainname: test("^([a-z_][a-z0-9_]*|[A-Za-z_][A-Za-z0-9_]?)$");
def code_ok($rx): ((.argv[1:] | all(.[]; lit and ((wv | test($rx)) | not)))
  and ((.redirs // []) | all(.[]; (.hdoc | not) or ((.text // null) != null and ((.text | test($rx)) | not)))));
def lopt($names; $min): lit and (wv | startswith("--")
  and ((ltrimstr("--") | split("=")[0]) as $n | ($n | length) >= $min and ($names | any(.[]; startswith($n)))));
def runs_none:
  if .prog == "sort" then (.argv[1:] | all(.[]; lit and (lopt(["compress-program"]; 2) | not)))
  elif .prog == "gh" then ((.argv[1] // {t: "lit", v: ""}) | lit
    and (wv | isin(["pr", "issue", "run", "api", "repo", "release", "workflow", "search", "label", "status", "cache"])))
    and (.argv[1:] | all(.[]; lit and wv != "--"))
  elif .prog == "rg" then $rgc == "" and (.argv[1:] | all(.[]; lit and ((.g | not) or (wv | test("^[A-Za-z0-9_./]"))) and ((wv | test("^--(pre|hostname-bin|search-zip)|^-[^-]*z")) | not)))
  else true end;
def linep: .prog == "sed" and (.argv[1:] | all(.[]; lit)) and ((.argv[1:] | map(wv)) as $w
  | $w[0] == "-n" and (($w[1] // "") | test("^[0-9]+(,([0-9]+|[$]))?p(;[0-9]+(,([0-9]+|[$]))?p)*$"))
    and ($w[2:] | all(.[]; startswith("-") | not)));
def gitro: ["status", "log", "diff", "show", "grep", "ls-files", "ls-tree",
  "rev-parse", "rev-list", "blame", "cat-file", "describe", "shortlog",
  "merge-base", "name-rev", "for-each-ref", "show-ref", "diff-tree",
  "diff-files", "diff-index", "count-objects", "check-ignore"];
def rdonly: ["git", "cd", "pwd", "echo", "cat", "head", "tail", "wc", "ls",
  "cut", "tr", "nl", "jq", "grep", "egrep", "fgrep", "diff", "cmp", "comm",
  "paste", "column", "fold", "fmt", "basename", "dirname", "realpath",
  "readlink", "stat", "file", "test", "[", "true", "false", "seq", "du",
  "df", "date", "sleep", "printf", "shellcheck", "rg"];
def git_ok:
  .argv as $a
  | ({i: 1} | until(($a[.i] == null) or (($a[.i] | wv) | startswith("-") | not);
      if ($a[.i] | wv) == "-C" then .i += 2 else .i += 1 end) | .i) as $s
  | ($a[1:$s] | all(.[]; lit) and (map(wv) | . as $g
      | all(range(0; length); ($g[.] | isin(["-C", "--no-pager", "-P"])) or (. > 0 and $g[. - 1] == "-C"))))
  and (($a[$s] // {t: "lit", v: ""}) | lit and (wv | isin(gitro)))
  and ($a[$s:] | all(.[]; lit and (((wv | test("^(-O|--open-files-in-pager|--exec|-x$|--extcmd|--upload-pack|--receive-pack|--output)"))
       or lopt(["open-files-in-pager", "exec", "extcmd", "upload-pack", "receive-pack", "output", "ext-diff", "textconv", "filters"]; 1)) | not)));
def pos_ok($vr):
  (.opaque == null)
  and ((.via // []) | all(.[]; . != "env" and . != "exec"))
  and ((.assigns // []) | all(.[]; plainname))
  and (.argv[0] == null or (.argv[0] | lit and (.g | not)))
  and noptglob
  and (if .prog == null then true
       elif .prog == "printf" then $hard == "0" and ((.argv[1] // {t: "lit", v: ""}) | lit and ((wv | startswith("-")) | not))
       elif .prog == "git" then git_ok
       elif .prog | isin(["python3", "python"]) then $pyi == "" and inline and code_ok(pyspawn)
       elif .prog == "node" then inline and code_ok(jsspawn)
       elif .prog | isin(["sed", "awk", "gawk", "perl", "ruby"]) then code_ok($vr)
       elif .prog == "read" then $hard == "0" and ((.redirs // []) | length == 0)
         and (.argv[1:] | all(.[]; lit and (.g | not) and (wv | test("^(-[a-zA-Z]+|[a-z_][a-z0-9_]*)$"))))
       elif .prog | isin(data) then runs_none
       elif (.prog | isin(shells)) or (.prog | endswith(".sh")) then (.argv[1:] | all(.[]; (lit | not) or ((wv | isin(verbs)) | not)))
       else false end);
def shellish: (.prog // "") as $p | ($p | isin(shells)) or ($p | endswith(".sh"));
def outs: (.redirs // []) | map(select(((.op // "") | isin([">", ">>", ">|", "&>", "&>>"]))
  and ((.w // {}) | (lit and wv == "/dev/null") | not)));
def hdoc_to_file: ((.redirs // []) | any(.[]; .hdoc)) and ((outs | length) > 0 or .prog == "tee");
def carries($vr): ((.argv // []) | any(.[]; (lit | not) or (wv | test($vr))))
  or ((.redirs // []) | any(.[]; .hdoc and (((.text // null) == null) or (.text | test($vr)))));
def nocarry($vr): [to_entries[] | select(.value | carries($vr)) | .key] as $c
  | all(to_entries[] | select(.value.prog // "" | isin(["sed", "awk", "gawk", "perl", "ruby"])) | select(.value | linep | not) | .key;
      . as $r | $c | all(.[]; . == $r));
def rdpos: (.prog == null)
  or ((.prog | isin(rdonly)) and (.prog != "file"
    or (.argv[1:] | all(.[]; lit and ((wv | test("^-[[:alnum:]]*C|^--c")) | not)))))
  or ((.argv[1:] | all(.[]; lit)) and ((.argv[1:] | map(wv)) as $w
     | if .prog == "sed" then ($w | all(.[]; test("^-[[:alnum:]]*i|^--in|[wW]") | not))
       elif .prog == "sort" then ($w | all(.[]; test("^-[[:alnum:]]*o|^--o") | not))
       elif .prog == "uniq" then ($w | map(select(startswith("-") | not)) | length) <= 1
       else false end));
def gitsafe: (any(.[]; .prog == "git") | not)
  or all(.[]; rdpos and ((outs | length) == 0));
if all(.[]; pos_ok($vr)) and ((any(.[]; shellish) and any(.[]; (outs | length) > 0 or ((.redirs // []) | any(.[]; .hdoc)))) | not)
   and (any(.[]; hdoc_to_file) | not) and nocarry($vr) and gitsafe
then "allow" else "legacy" end
OBF_AST_EOF
obf_ast_relief() {
    local t="$1" vr="$2" hd="$3" u v pos lib="$SCRIPT_DIR/../lib/bash-ast.sh"
    local nl="(^|[^[:alnum:]_])" nr="([^[:alnum:]_]|$)"
    local clr='(declare|typeset|local)[[:space:]]+(.*[[:space:]])?\+[[:alnum:]]*x|(^|[^[:alnum:]_-])exec[[:space:]]+-|\$\{!|(^|[^[:alnum:]_-])export[[:space:]]+-[[:alnum:]]*n'
    [ "$tool" = Bash ] || return 1
    [[ $t =~ $clr ]] && return 1
    u=${t//[\'\"\\]/}
    case "$u" in *BASH_FUNC_*) return 1 ;; esac
    for v in $ALL_SEAM_VARS BASH_ENV ENV SHELLOPTS BASHOPTS extdebug HIMMEL_CONSOLE_LEG; do
        case "$v" in ''|*[!A-Za-z0-9_]*) continue ;; esac
        [[ $u =~ ${nl}${v}${nr} ]] && return 1
    done
    # shellcheck source=../lib/timeout-bin.sh
    { [ -r "$lib" ] && [ -r "$SCRIPT_DIR/../lib/timeout-bin.sh" ] && . "$SCRIPT_DIR/../lib/timeout-bin.sh"; } 2>/dev/null || return 1 # swallow-ok: no model or no resolver keeps the deny
    if [ -z "$_TIMEOUT_BIN" ]; then
        echo "block-chokepoint-env-prefix: no working timeout or gtimeout on PATH, so this command is judged by its text alone. Install coreutils: brew install coreutils (macOS), sudo apt-get install -y coreutils (Ubuntu), sudo pacman -S coreutils (Arch). A station install goes to a test VM first." >&2
        return 1
    fi
    if ! command -v shfmt >/dev/null 2>&1; then
        # shellcheck source=../lib/bash-ast.sh
        echo "block-chokepoint-env-prefix: shfmt not on PATH, so this command is judged by its text alone. $(. "$lib" >/dev/null 2>&1 && printf '%s' "$BASH_AST_SHFMT_INSTALL")" >&2
        return 1
    fi
    # shellcheck disable=SC2016 # $1/$2 expand in the child shell
    pos=$("$_TIMEOUT_BIN" --foreground 5 bash -c '. "$1" && bash_ast_positions "$2"' _ "$lib" "$t" 2>/dev/null) || return 1 # swallow-ok: a model error or timeout keeps the deny
    [ "$(printf '%s' "$pos" | jq -r --arg vr "$vr" --arg hard "$hd" --arg pyi "${PYTHONINSPECT:-}" --arg rgc "${RIPGREP_CONFIG_PATH:-}" "$OBF_AST_JQ" 2>/dev/null)" = allow ] # swallow-ok: a jq error is not allow, so the deny stands
}

raw_obfuscated() {
    local t="$1" w rest v wv vcmd clr d u kw ov tw='' cw='/.claude/worktrees/' xg=0 write=0 obf=0 hard=0 vdata=0 wonly=1 pobf=0 so=0 SQ="'"
    case "$t" in *'('*) xg=1 ;; esac
    wv='(export|env|exec|read|printf|declare|typeset|readonly|let|eval|unset|BASH_ENV|BASH_FUNC_[[:alnum:]_]*|SHELLOPTS|BASHOPTS|extdebug)'
    wv="(^|[^[:alnum:]_/-])$wv([^[:alnum:]_]|$)|[/-]$wv([^[:alnum:]_./-]|$)"
    local ansi_esc="\\\\[^ntr\\\\${SQ}\"abfv]"
    set -f
    for w in $(printf '%s' "$t" | tr ';|&()<>' '       '); do
        case "$w" in
            *'$'"$SQ"*)
                case "$w" in
                    */*|*.sh*) obf=1; hard=1 ;;
                    *) [[ $w =~ $ansi_esc ]] && { obf=1; hard=1; } ;;
                esac ;;
            *scripts/*)
                rest=${w#*scripts/}
                case "$w" in *//*) obf=1; hard=1 ;; esac
                d=$w
                if [ "$xg" = 0 ] && [[ $w =~ ^[A-Za-z0-9_./+-]+$ ]]; then
                    d=${w//"$cw"/\/}
                fi
                case "$d" in *'/.'*) obf=1; hard=1 ;; esac
                case "$rest" in
                    *'$'*) obf=1; hard=1 ;;
                    *[\*\?\[\{\#^\~]*) obf=1 ;;
                esac ;;
        esac
    done
    for w in $(printf '%s' "$t" | tr ';|&<>' '     '); do
        case "$w" in *scripts/*) case "${w#*scripts/}" in *'('*) obf=1; hard=1 ;; esac ;; esac
        case "$w" in */*) ;; *) continue ;; esac
        w=${w//\$\(/}
        w=${w//\$\{/}
        case "${w#[#~]}" in *[\*\?\[\{\(\#^\~]*) pobf=1 ;; esac
    done
    set +f
    _c_strip_expansion_openers "$t"; d=$REPLY
    kw='(then|do|else|elif|if|while|until|time|builtin|command|eval|\{|!|[[:alnum:]_]+=[^[:blank:]]*)'
    ov="(\"[^\"]*\"|${SQ}[^${SQ}]*${SQ}|[^[:blank:]\"$SQ]+)+"
    local _ro_q="[\"$SQ]" _ro_sep="[;|&(\`=$NL]" _ro_g1='[*?[{(^]' _ro_g2='[*?[{(#^~]'
    [[ $d =~ ((^|[^[:alnum:]_.-])(bash|sh|zsh|dash|ksh|mksh|source)${_ro_q}?([[:blank:]]+([-+][^-c[:blank:]]*[oO][^c[:blank:]]*([[:blank:]]+${ov})+|--(rcfile|init-file)[[:blank:]]+${ov}|--[^[:blank:]]*|-[^-c[:blank:]]*|\+[^c[:blank:]]*))*|(^|${_ro_sep})[[:blank:]]*(${kw}[[:blank:]]+)*\.)[[:blank:]]+(${_ro_g1}|[^#~[:blank:]-][^[:blank:]]*${_ro_g2}) ]] && so=1 && pobf=1
    [ "$obf$pobf" = 00 ] && return 0
    clr='(declare|typeset|local)[[:space:]]+(.*[[:space:]])?\+[[:alnum:]]*x|(^|[^[:alnum:]_-])exec[[:space:]]+-|\$\{!|(^|[^[:alnum:]_-])export[[:space:]]+-[[:alnum:]]*n'
    if [ "$obf" = 0 ]; then
        u=${t//[\'\"\\]/}
        rest=$u
        while [[ $rest =~ ^(.*)\$\{[^}]*\}(.*)$ ]]; do rest="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"; done
        u="$u$NL$rest"
        local seg="[^;|&$NL]*" nl="(^|[^[:alnum:]_])"
        [[ $t =~ $clr ]] && write=1
        [[ $u =~ ${nl}(BASH_ENV|BASH_FUNC_[[:alnum:]_]*|SHELLOPTS|BASHOPTS|extdebug|HIMMEL_CONSOLE_LEG)([^[:alnum:]_]|$) ]] && write=1
        [[ $u =~ ${nl}unset[[:blank:]]${seg}([\$\`]|-[[:alnum:]]*m) ]] && write=1
        [[ $u =~ ${nl}(export|declare|typeset|readonly|local|let)([[:blank:]]${seg})?[[:blank:]][^=[:blank:]]*[\$\`][^[:blank:]]*= ]] && write=1
        [[ $u =~ ${nl}printf[[:blank:]]+-v[[:blank:]]*[\$\`] ]] && write=1
        [[ $u =~ (^|[^[:alnum:]_.-])env([[:blank:]]${seg})?[[:blank:]]-(-?i|[[:alnum:]]*i|[[:blank:]]|$) ]] && write=1
        [[ $u =~ (^|[^[:alnum:]_.-])env([[:blank:]]${seg})?[[:blank:]](-[[:alnum:]]*u|--u[[:alnum:]-]*)[=[:blank:]]*[^[:blank:]]*[\$\`] ]] && write=1
        for v in $ALL_SEAM_VARS; do
            case "$v" in ''|*[!A-Za-z0-9_]*) continue ;; esac
            [[ $u =~ (^|[^[:alnum:]_\$\{])${v}[+]?= || $u =~ \$\{${v}:?= ]] && write=1
            [[ $u =~ (^|[^[:alnum:]_\$\{])${v}[[:blank:]]*([-+*/%^\|\&]|<<|>>)?=([^=]|$) ]] && write=1
            [[ $u =~ ${nl}(unset|export|read|declare|typeset|local|readonly|let|mapfile|readarray|getopts|for|select|-[[:alnum:]]*[vun]|--unset)([=[:blank:]]${seg})?[^[:alnum:]_]${v}([^[:alnum:]_]|$) ]] && write=1
        done
        [ "$write" = 1 ] || return 0
        if [ "$so" = 0 ]; then
            set -f
            pobf_relief "$t" && { set +f; return 0; }
            set +f
        fi
        obf_ast_relief "$raw_cmd" "$wv" "$hard" && return 0
        deny_text_layer "names a seam or clears the environment beside a path with a glob or grouping in a segment"
    fi
    if [[ $t =~ $wv ]]; then
        write=1
        tw=${BASH_REMATCH[2]:-${BASH_REMATCH[4]}}
        case "$tw" in BASH_FUNC_*) tw='BASH_FUNC_*' ;; esac
        tw="the word $tw"
        vcmd='(^|[;&|(){`'"$NL"']|\$\(|(^|[[:space:]])(then|do|else|elif|if|while|until|!)[[:space:]])'
        vcmd+='([[:space:]]*\\?(command|builtin|time|nohup)[[:space:]]+(-[^[:space:]]*[[:space:]]+)*)*'
        vcmd+='[[:space:]]*\\?(export|env|exec|read|printf|declare|typeset|readonly|let|eval|unset)([^[:alnum:]_]|$)'
        [[ $t =~ $vcmd ]] || vdata=1
    fi
    # shellcheck disable=SC2016 # ${! is the literal trigger text, not an expansion
    [[ $t =~ $clr ]] && { wonly=0; write=1; tw=${tw:-'declare +x, export -n, exec - or ${!'}; }
    env_clear_opt "$t" && { wonly=0; write=1; tw=${tw:-'an env-clearing -u, -i, --unset, --ignore-environment or bare -'}; }
    for v in $ALL_SEAM_VARS; do
        case "$v" in ''|*[!A-Za-z0-9_]*) continue ;; esac
        seam_assigned "$t" "$v" && { wonly=0; write=1; tw="the seam variable $v"; }
    done
    [ "$write" = 1 ] || return 0
    if [ "$hard" = 0 ] && [ "$so" = 0 ] && [ "$vdata" = 1 ] && [ "$wonly" = 1 ]; then
        set -f
        pobf_relief "$t" && { set +f; return 0; }
        set +f
    fi
    obf_ast_relief "$raw_cmd" "$wv" "$hard" && return 0
    deny_text_layer "writes a seam variable beside an obfuscated (glob, brace, ANSI-C or \$var) path under scripts/ (it matched $tw)"
}

names_base() {
    local t="$1" b="$2" pre l
    while :; do
        case "$t" in *"$b"*) ;; *) return 1 ;; esac
        pre=${t%%"$b"*}
        l=${pre#"${pre%?}"}
        case "$l" in
            [A-Za-z0-9_]) case "$pre" in *'$'*) case "${pre##*\$}" in *[!A-Za-z0-9_]*) ;; *) return 0 ;; esac ;; esac ;;
            [.-]) ;;
            *) return 0 ;;
        esac
        t=${t#"$pre"?}
    done
}

raw_strip() {
    local LC_ALL=C
    local t="$1"
    t=${t//\\$'\r\n'/}
    t=${t//\\$'\n'/}
    t=${t//[\'\"\\]/}
    case $t in
        *[!$'\001'-$'\177']*)
            local sp
            for sp in $'\302\205' $'\302\240' $'\341\232\200' \
                $'\342\200\200' $'\342\200\201' $'\342\200\202' $'\342\200\203' \
                $'\342\200\204' $'\342\200\205' $'\342\200\206' $'\342\200\207' \
                $'\342\200\210' $'\342\200\211' $'\342\200\212' $'\342\200\213' \
                $'\342\200\250' $'\342\200\251' $'\342\200\257' $'\342\201\237' \
                $'\343\200\200' $'\357\273\277'; do
                t=${t//"$sp"/ }
            done ;;
    esac
    strip_brace_exp "$t"
    RAW_T=$t
    RAW_U=$REPLY
}

_c_strip_expansion_openers() {
    local LC_ALL=C
    local x=${1//\$\(\(/}
    x=${x//\$\(/}
    REPLY=${x//\$\{/}
}

strip_brace_exp() {
    local piece seg k j nparts nsub cnt=0 np=0 idx q
    local -a pos parts sub chunks isd
    pos=()
    IFS='}' read -r -d '' -a parts <<< "$1x" || true
    nparts=${#parts[@]}
    parts[nparts - 1]=${parts[nparts - 1]%x$'\n'}
    for ((k = 0; k < nparts; k++)); do
        piece=${parts[k]}
        if [ -n "$piece" ]; then
            if [ "$cnt" -gt 0 ] && [ "${isd[cnt - 1]}" = 1 ] && [ "${piece:0:1}" = '{' ]; then
                pos[np]=$((cnt - 1)); np=$((np + 1))
            fi
            if [[ $piece == *'$'* ]]; then
                IFS='$' read -r -d '' -a sub <<< "${piece}x" || true
                nsub=${#sub[@]}
                sub[nsub - 1]=${sub[nsub - 1]%x$'\n'}
                if [ -n "${sub[0]}" ]; then
                    chunks[cnt]=${sub[0]}; isd[cnt]=0; cnt=$((cnt + 1))
                fi
                for ((j = 1; j < nsub; j++)); do
                    seg=${sub[j]}
                    [ "${seg:0:1}" = '{' ] && { pos[np]=$cnt; np=$((np + 1)); }
                    chunks[cnt]=\$$seg
                    isd[cnt]=0
                    [ -n "$seg" ] || isd[cnt]=1
                    cnt=$((cnt + 1))
                done
            else
                chunks[cnt]=$piece; isd[cnt]=0; cnt=$((cnt + 1))
            fi
        fi
        [ "$k" -lt $((nparts - 1)) ] || break
        if [ "$np" -gt 0 ]; then
            np=$((np - 1))
            idx=${pos[np]}
            for ((q = cnt - 1; q >= idx; q--)); do
                unset "chunks[$q]" "isd[$q]"
            done
            cnt=$idx
        else
            chunks[cnt]='}'; isd[cnt]=0; cnt=$((cnt + 1))
        fi
    done
    REPLY=""
    if [ "$cnt" -gt 0 ]; then
        local IFS=''
        REPLY="${chunks[*]}"
    fi
}

raw_mention() {
    local t="$1" any="$2" u script_path vars_list base v env_s=0
    local env_re='(^|[^[:alnum:]_-])env([^[:alnum:]_-].*)?(^|[^[:alnum:]_-])-(-s|[[:alnum:]]*S)'
    raw_strip "$t"
    t=$RAW_T
    u=$RAW_U
    t="$t$NL$u"
    [[ $t =~ $env_re ]] && env_s=1
    while IFS=$'\t' read -r script_path vars_list; do
        script_path=${script_path%"$CR"}
        vars_list=${vars_list%"$CR"}
        base=${script_path##*/}
        [ -n "$base" ] || continue
        names_base "$t" "$base" || continue
        [ "$any$env_s" = 00 ] || deny_raw_mention "$script_path"
        for v in $vars_list; do
            [[ $t =~ (^|[^[:alnum:]_])${v}[+]?= ]] && deny_raw_mention "$script_path"
        done
        [[ $t =~ (^|[^[:alnum:]_])IFS[+]?= ]] \
            && deny_text_layer "assigns IFS (a word-splitting character the text layer cannot enumerate) beside a sanctioned chokepoint"
        [[ $t =~ (^|[^[:alnum:]_])(BASH_ENV|BASH_FUNC_|SHELLOPTS|BASHOPTS) || $t =~ extdebug ]] \
            && deny_text_layer "sets bash startup state (BASH_ENV, BASH_FUNC_*, SHELLOPTS, BASHOPTS, extdebug) beside a sanctioned chokepoint"
        [[ $t =~ (^|[^[:alnum:]_-])env[[:space:]]+- ]] \
            && deny_text_layer "env with an option (clears or rewrites the environment) beside a sanctioned chokepoint"
        [[ $t =~ (^|[^[:alnum:]_-])setpriv[[:space:]]+(.*[[:space:]])?--res \
            || $t =~ (^|[^[:alnum:]_-])nix-shell[[:space:]]+(.*[[:space:]])?--pure([^[:alnum:]_-]|$) ]] \
            && deny_text_layer "setpriv --reset-env or nix-shell --pure (clears the environment) beside a sanctioned chokepoint"
        [[ $t =~ (declare|typeset|local)[[:space:]]+(.*[[:space:]])?\+[[:alnum:]]*x \
            || $t =~ (^|[^[:alnum:]_-])exec[[:space:]]+- \
            || $t == *\$\{!* \
            || $t =~ (^|[^[:alnum:]_-])export[[:space:]]+-[[:alnum:]]*n \
            || $t =~ (^|[^[:alnum:]_-])unset([^[:alnum:]_]|$) ]] \
            && deny_text_layer "drops or rewrites the environment (unset of anything, declare +x, exec -c, \${!, export -n, -u/-i/--unset*/--ignore-environment/bare -) beside a sanctioned chokepoint"
        env_clear_opt "$t" "$1" \
            && deny_text_layer "drops or rewrites the environment (unset of anything, declare +x, exec -c, \${!, export -n, -u/-i/--unset*/--ignore-environment/bare -) beside a sanctioned chokepoint"
    done <<<"$REG_LINES"
    return 0
}

UNSET_NAMES=''

UNSET_CAP=256
UNSET_COUNT=0
unset_add() {
    local arg n
    local -a ws
    for arg in "$@"; do
        IFS=$' \t\n' read -r -d '' -a ws <<<"$arg"
        for n in ${ws[@]+"${ws[@]}"}; do
            case " $UNSET_NAMES " in *" $n "*) continue ;; esac
            UNSET_NAMES="$UNSET_NAMES $n"
            UNSET_COUNT=$((UNSET_COUNT + 1))
            [ "$UNSET_COUNT" -le "$UNSET_CAP" ] || deny_unset_cap
        done
    done
}

deny_unset_cap() {
    local msg reason
    msg="block-chokepoint-env-prefix: refusing a command that assigns or clears more than $UNSET_CAP distinct variable names in the current shell.

    This guard tracks every name a command assigns or clears in the current
    shell so a later segment cannot run a sanctioned chokepoint with a
    cleared seam variable. The count covers every distinct name the command
    has assigned or cleared so far, inherited ones included. Past $UNSET_CAP
    names it fails closed rather than track an unbounded list. Split the
    command into smaller ones.

    To bypass this guard intentionally, set ENV_PREFIX_GUARD_OK=1 in the
    shell that launched Claude Code (a per-call prefix does not reach a
    hook process); restart without it to re-enable the guard."
    reason=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) \
        || reason='"block-chokepoint-env-prefix: command assigns or clears too many variable names to track -- split it"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    printf '%s\n' "$msg" >&2
    exit 2
}

check_invocation() {
    local word="$1" names="$2" script_path vars_list v n
    [ -n "$word" ] || return 0
    [ -n "${names// /}" ] || return 0
    while IFS=$'\t' read -r script_path vars_list; do
        script_path=${script_path%"$CR"}
        vars_list=${vars_list%"$CR"}
        [ -n "$script_path" ] || continue
        [ -n "$vars_list" ] || continue
        if [ "$word" != "$script_path" ]; then
            case "$word" in */"$script_path") ;; *) continue ;; esac
        fi
        # shellcheck disable=SC2086 # word-split of the space-joined list is intended
        for v in $vars_list; do
            case "$v" in ''|*[!A-Za-z0-9_]*) continue ;; esac
            # shellcheck disable=SC2086 # word-split of the space-joined list is intended
            for n in $names; do
                [ "$n" = "$v" ] && deny "$script_path" "$v"
            done
        done
    done <<<"$REG_LINES"
    return 0
}

env_short_cluster() {
    local word="$1" i=1 n c
    n=${#word}
    while [ "$i" -lt "$n" ]; do
        c=${word:i:1}
        case "$c" in
        i|0|v) i=$((i + 1)); continue ;;
        u)
            if [ $((i + 1)) -lt "$n" ]; then
                printf 'unset-attached\n%s\n' "${word:$((i + 1))}"
            else
                printf 'unset-next\n\n'
            fi
            return 0 ;;
        C|P|a)
            if [ $((i + 1)) -lt "$n" ]; then
                printf 'arg-attached\n\n'
            else
                printf 'arg-next\n\n'
            fi
            return 0 ;;
        S)
            if [ $((i + 1)) -lt "$n" ]; then
                printf 'split-attached\n%s\n' "${word:$((i + 1))}"
            else
                printf 'split-next\n\n'
            fi
            return 0 ;;
        *)
            if [ $((i + 1)) -lt "$n" ]; then
                printf 'arg-attached\n\n'
            else
                printf 'arg-next\n\n'
            fi
            return 0 ;;
        esac
    done
    printf 'flags\n\n'
    return 0
}

ENV_LONG_OPTS='
ignore-environment|flag
null|flag
debug|flag
unset|unset
chdir|arg
argv0|arg
block-signal|optarg
default-signal|optarg
ignore-signal|optarg
list-signal-handling|flag
split-string|split
help|flag
version|flag
'

env_long_option() {
    local word="$1" name='' val='' hasval=0 cls='' hits=0 line oname
    if [ "$word" = "--" ]; then printf 'endopts\n\n'; return 0; fi
    name=${word#--}
    case "$name" in
    *=*) hasval=1; val=${name#*=}; name=${name%%=*} ;;
    esac
    if [ -n "$name" ]; then
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            oname=${line%%|*}
            if [ "$oname" = "$name" ]; then cls=${line#*|}; hits=1; break; fi
        done <<EOF
$ENV_LONG_OPTS
EOF
        if [ "$hits" = "0" ]; then
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                oname=${line%%|*}
                case "$oname" in
                "$name"*) hits=$((hits + 1)); cls=${line#*|} ;;
                esac
            done <<EOF
$ENV_LONG_OPTS
EOF
        fi
    fi
    if [ "$hits" != "1" ]; then
        if [ "$hasval" = "1" ]; then printf 'consume-attached\n\n'
        else printf 'consume-next\n\n'; fi
        return 0
    fi
    case "$cls" in
    flag)
        printf 'flag\n\n' ;;
    arg|optarg)
        if [ "$hasval" = "1" ]; then printf 'consume-attached\n\n'
        elif [ "$cls" = "arg" ]; then printf 'consume-next\n\n'
        else printf 'flag\n\n'; fi ;;
    unset)
        if [ "$hasval" = "1" ]; then printf 'unset-attached\n%s\n' "$val"
        else printf 'unset-next\n\n'; fi ;;
    split)
        if [ "$hasval" = "1" ]; then printf 'split-attached\n%s\n' "$val"
        else printf 'split-next\n\n'; fi ;;
    esac
    return 0
}

split_unresolvable() {
    local s="$1" c i=0 n q=''
    n=${#s}
    case "$s" in *'#'*|*'$'*|*';'*|*$'\v'*|*$'\f'*|*$'\r'*) return 0 ;; esac
    while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        i=$((i + 1))
        case "$q$c" in
        "'\\") return 0 ;;
        "''"|'""') q='' ;;
        \'|\") q=$c ;;
        "'"*|'"'[!\\]) : ;;
        *\\)
            [ "$i" -lt "$n" ] || return 0
            c=${s:i:1}
            i=$((i + 1))
            if [ "$q" = '"' ]; then
                case "$c" in \\|\") ;; *) return 0 ;; esac
            else
                case "$c" in _|\\|\"|\') ;; *) return 0 ;; esac
            fi
            ;;
        esac
    done
    return 1
}

split_mention() {
    local t="$1" script_path vars_list base re='^(.*)\$\{[^}]*\}(.*)$'
    t=${t//[\'\"\\]/}
    while [[ $t =~ $re ]]; do t="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"; done
    while IFS=$'\t' read -r script_path vars_list; do
        script_path=${script_path%"$CR"}
        [ -n "$script_path" ] || continue
        base=${script_path##*/}
        [ -n "$base" ] || continue
        names_base "$t" "$base" && deny_unresolvable "$script_path"
    done <<<"$REG_LINES"
    return 0
}

scan_split_argv() {
    local text="$1" inames="$2" depth="$3" appended="$4"
    local words='' seg_text=''
    if [ "$depth" -gt 5 ]; then
        split_mention "$text$NL$appended"
        return 0
    fi
    if split_unresolvable "$text"; then
        split_mention "$text$NL$appended"
    fi
    TOK_ENV_SPLIT=1
    words=$(tokenize_seg "$text")
    TOK_ENV_SPLIT=0
    if [ -n "$appended" ]; then
        if [ -n "$words" ]; then words="$words${NL}$appended"; else words="$appended"; fi
    fi
    [ -n "$words" ] || return 0
    seg_text=$(printf '%s\n' "$words" | requote_words)
    [ -n "$seg_text" ] || return 0
    scan_segment "$seg_text" "$inames" "$depth" env
    return 0
}

WRAP_NEXT=-1
wrapper_skip() {
    local kind="$1" i="$2" w
    WRAP_NEXT=-1
    while [ "$i" -lt "$nw" ]; do
        w=${W[$i]}
        case "$w" in
        --) i=$((i + 1)); break ;;
        -?*) ;;
        *) break ;;
        esac
        case "$kind:$w" in
        nice:-n|nice:--adjustment|timeout:-s|timeout:-k|timeout:--signal|timeout:--kill-after|\
        stdbuf:-i|stdbuf:-o|stdbuf:-e|stdbuf:--input|stdbuf:--output|stdbuf:--error|\
        ionice:-c|ionice:-n|ionice:--class|ionice:--classdata)
            i=$((i + 2)) ;;
        nice:-n?*|nice:--adjustment=*|nice:-[0-9]*|\
        timeout:-s?*|timeout:-k?*|timeout:--signal=*|timeout:--kill-after=*|\
        timeout:--preserve-status|timeout:--foreground|timeout:-v|timeout:--verbose|\
        stdbuf:-i?*|stdbuf:-o?*|stdbuf:-e?*|stdbuf:--input=*|stdbuf:--output=*|stdbuf:--error=*|\
        ionice:-c?*|ionice:-n?*|ionice:-t|ionice:--ignore|ionice:--class=*|ionice:--classdata=*|\
        chrt:--batch|chrt:--deadline|chrt:--fifo|chrt:--idle|chrt:--other|chrt:--rr|\
        chrt:--reset-on-fork|chrt:--verbose|chrt:--max|chrt:--all-tasks)
            i=$((i + 1)) ;;
        chrt:--*) return 0 ;;
        chrt:-*[!abdfimorRv]*) return 0 ;;
        chrt:-*) i=$((i + 1)) ;;
        *) return 0 ;;
        esac
    done
    case "$kind" in
    timeout) [ "$i" -ge "$nw" ] || i=$((i + 1)) ;;
    chrt)
        if [ "$i" -lt "$nw" ]; then
            case "${W[$i]}" in
            *[!0-9]*) ;;
            *)
                i=$((i + 1))
                if [ "$i" -lt "$nw" ] && [ "${W[$i]}" = "--" ]; then i=$((i + 1)); fi ;;
            esac
        fi ;;
    esac
    [ "$i" -le "$nw" ] || i=$nw
    WRAP_NEXT=$i
    return 0
}

scan_segment() {
    local seg="$1" inames="$2" depth="$3"
    local -a W
    local w nw=0 j=0 k rest names asg_ok=1 expect_cstr=0
    local phase="${4:-start}"
    local env_endopts=0 lo_out lo_verdict lo_operand
    local cluster_out cluster_verdict cluster_operand
    local n
    if [[ $seg == "$ARITH_TAG"* ]]; then
        arith_fold "${seg#"$ARITH_TAG"}"
        return 0
    fi
    names="$inames"
    if [[ $seg == *'$['* ]]; then
        for n in $ALL_SEAM_VARS; do
            [ -n "$n" ] || continue
            if [[ $seg =~ (^|[^A-Za-z0-9_])"$n"($|[^A-Za-z0-9_]) ]]; then
                unset_add "$n"
                names="$names $n"
            fi
        done
    fi
    while IFS= read -r w; do
        [ -n "$w" ] || continue
        W[nw]="${w#:}"; nw=$((nw + 1))
    done <<<"$(tokenize_seg "$seg")"
    if [[ $seg == *'<<<'* ]]; then
        while [ "$j" -lt "$nw" ] && [[ ${W[$j]} =~ $ASSIGN_RE ]]; do j=$((j + 1)); done
        k=reader
        case "$cmd" in *'|'*|*\$\(*|*'`'*|*'<('*|*'>('*) k='' ;; esac
        w=${W[$j]-}
        case "$k${w##*/}" in
        readergrep|readercat|readerwc|readerhead|readertail|readertee|readerdiff|readercmp) : ;;
        *)
            k=$seg
            while [[ $k == *'<<<'* ]]; do
                k=${k#*<<<}
                IFS= read -r w <<<"$(tokenize_seg "$k")"
                scan_text "${w#:}" "$names" $((depth + 1))
            done
            ;;
        esac
        j=0
    fi
    while [ "$j" -lt "$nw" ]; do
        w=${W[$j]}
        case "$phase" in
        interp)
            if [ "$expect_cstr" = "1" ]; then
                scan_text "$w" "$names" $((depth + 1))
                return 0
            fi
            case "$w" in
            -c) expect_cstr=1; j=$((j + 1)); continue ;;
            -*) j=$((j + 1)); continue ;;
            esac
            check_invocation "$w" "$names"
            return 0
            ;;
        env)
            if [ "$env_endopts" = "0" ]; then
                case "$w" in
                --*)
                    lo_out=$(env_long_option "$w")
                    lo_verdict=${lo_out%%"$NL"*}
                    case "$lo_out" in
                    *"$NL"*) lo_operand=${lo_out#*"$NL"} ;;
                    *)       lo_operand='' ;;
                    esac
                    case "$lo_verdict" in
                    endopts)          env_endopts=1; j=$((j + 1)); continue ;;
                    flag)             j=$((j + 1)); continue ;;
                    consume-next)     j=$((j + 2)); continue ;;
                    consume-attached) j=$((j + 1)); continue ;;
                    unset-attached)
                        names="$names $lo_operand"
                        j=$((j + 1)); continue ;;
                    unset-next)
                        if [ $((j + 1)) -lt "$nw" ]; then
                            names="$names ${W[$((j + 1))]}"
                        fi
                        j=$((j + 2)); continue ;;
                    split-next)
                        j=$((j + 1))
                        [ "$j" -lt "$nw" ] || return 0
                        rest=''
                        k=$((j + 1))
                        while [ "$k" -lt "$nw" ]; do rest="$rest${NL}:${W[$k]}"; k=$((k + 1)); done
                        scan_split_argv "${W[$j]}" "$names" $((depth + 1)) "$rest"
                        return 0 ;;
                    split-attached)
                        rest=''
                        k=$((j + 1))
                        while [ "$k" -lt "$nw" ]; do rest="$rest${NL}:${W[$k]}"; k=$((k + 1)); done
                        scan_split_argv "$lo_operand" "$names" $((depth + 1)) "$rest"
                        return 0 ;;
                    esac
                    ;;
                -)
                    env_endopts=1; j=$((j + 1)); continue ;;
                -?*)
                    cluster_out=$(env_short_cluster "$w")
                    cluster_verdict=${cluster_out%%"$NL"*}
                    case "$cluster_out" in
                    *"$NL"*) cluster_operand=${cluster_out#*"$NL"} ;;
                    *)       cluster_operand='' ;;
                    esac
                    case "$cluster_verdict" in
                    arg-next) j=$((j + 2)); continue ;;
                    unset-attached)
                        names="$names $cluster_operand"
                        j=$((j + 1)); continue ;;
                    unset-next)
                        if [ $((j + 1)) -lt "$nw" ]; then
                            names="$names ${W[$((j + 1))]}"
                        fi
                        j=$((j + 2)); continue ;;
                    split-attached)
                        rest=''
                        k=$((j + 1))
                        while [ "$k" -lt "$nw" ]; do rest="$rest${NL}:${W[$k]}"; k=$((k + 1)); done
                        scan_split_argv "$cluster_operand" "$names" $((depth + 1)) "$rest"
                        return 0 ;;
                    split-next)
                        j=$((j + 1))
                        [ "$j" -lt "$nw" ] || return 0
                        rest=''
                        k=$((j + 1))
                        while [ "$k" -lt "$nw" ]; do rest="$rest${NL}:${W[$k]}"; k=$((k + 1)); done
                        scan_split_argv "${W[$j]}" "$names" $((depth + 1)) "$rest"
                        return 0 ;;
                    *) j=$((j + 1)); continue ;;
                    esac ;;
                esac
            fi
            if [[ $w =~ $ASSIGN_RE ]]; then
                w=${w%%=*}; names="$names ${w%+}"; j=$((j + 1)); continue
            fi
            phase=start; asg_ok=0
            continue
            ;;
        start)
            if [ "$asg_ok" = "1" ] && [[ $w =~ $ASSIGN_RE ]]; then
                w=${w%%=*}; names="$names ${w%+}"; j=$((j + 1)); continue
            fi
            case "$w" in
            env|*/env)
                [[ $seg == *[\<\>]* ]] && split_mention "$seg"
                phase='env'; env_endopts=0; j=$((j + 1)); continue ;;
            eval)
                rest=''; k=$((j + 1))
                while [ "$k" -lt "$nw" ]; do rest="$rest ${W[$k]}"; k=$((k + 1)); done
                scan_text "$rest" "$names" $((depth + 1))
                return 0 ;;
            bash|sh|*/bash|*/sh|bash.exe|*/bash.exe|sh.exe|*/sh.exe|.|source)
                phase=interp; j=$((j + 1)); continue ;;
            nice|*/nice|timeout|*/timeout|stdbuf|*/stdbuf|ionice|*/ionice|chrt|*/chrt)
                wrapper_skip "${w##*/}" $((j + 1))
                if [ "$WRAP_NEXT" -lt 0 ]; then split_mention "$seg"; return 0; fi
                asg_ok=0; j=$WRAP_NEXT; continue ;;
            command|exec|nohup)
                asg_ok=0; j=$((j + 1)); continue ;;
            \{|!|time|if|then|else|elif|do|while|until)
                asg_ok=1; j=$((j + 1)); continue ;;
            unset)
                k=$((j + 1))
                while [ "$k" -lt "$nw" ]; do
                    case "${W[$k]}" in
                    -*) ;;
                    *) unset_add "${W[$k]}" ;;
                    esac
                    k=$((k + 1))
                done
                return 0 ;;
            export)
                k=$((j + 1))
                while [ "$k" -lt "$nw" ]; do
                    case "${W[$k]}" in
                    -*) ;;
                    *) unset_add "${W[$k]%%=*}" ;;
                    esac
                    k=$((k + 1))
                done
                return 0
                ;;
            let|declare|typeset|readonly)
                k=$((j + 1))
                while [ "$k" -lt "$nw" ]; do
                    for n in $ALL_SEAM_VARS; do
                        [ -n "$n" ] || continue
                        if [[ "${W[$k]}" =~ (^|[^A-Za-z0-9_])"$n"($|[^A-Za-z0-9_]) ]]; then
                            unset_add "$n"
                        fi
                    done
                    k=$((k + 1))
                done
                return 0 ;;
            read)
                k=$((j + 1))
                while [ "$k" -lt "$nw" ]; do
                    for n in $ALL_SEAM_VARS; do
                        [ -n "$n" ] || continue
                        if [[ "${W[$k]}" =~ (^|[^A-Za-z0-9_])"$n"($|[^A-Za-z0-9_]) ]]; then
                            unset_add "$n"
                        fi
                    done
                    k=$((k + 1))
                done
                return 0 ;;
            mapfile|readarray)
                k=$((j + 1))
                while [ "$k" -lt "$nw" ]; do
                    for n in $ALL_SEAM_VARS; do
                        [ -n "$n" ] || continue
                        if [[ "${W[$k]}" =~ (^|[^A-Za-z0-9_])"$n"($|[^A-Za-z0-9_]) ]]; then
                            unset_add "$n"
                        fi
                    done
                    k=$((k + 1))
                done
                return 0 ;;
            printf)
                k=$((j + 1))
                while [ "$k" -lt "$nw" ]; do
                    case "${W[$k]}" in
                    -v)
                        if [ $((k + 1)) -lt "$nw" ]; then
                            for n in $ALL_SEAM_VARS; do
                                [ -n "$n" ] || continue
                                if [[ "${W[$((k + 1))]}" =~ (^|[^A-Za-z0-9_])"$n"($|[^A-Za-z0-9_]) ]]; then
                                    unset_add "$n"
                                fi
                            done
                        fi
                        k=$((k + 2)); continue ;;
                    -v?*)
                        for n in $ALL_SEAM_VARS; do
                            [ -n "$n" ] || continue
                            if [[ "${W[$k]#-v}" =~ (^|[^A-Za-z0-9_])"$n"($|[^A-Za-z0-9_]) ]]; then
                                unset_add "$n"
                            fi
                        done
                        k=$((k + 1)); continue ;;
                    -*) k=$((k + 1)); continue ;;
                    *) break ;;
                    esac
                done
                return 0 ;;
            esac
            check_invocation "$w" "$names"
            return 0
            ;;
        esac
    done
    if [ "$phase" = "start" ] && [ "$asg_ok" = "1" ]; then
        unset_add "$names"
    fi
    return 0
}

scan_text() {
    local text="$1" inames="$2" depth="$3" line pdepth seg cur=0 force=0
    local -a PSNAP PSNAPN
    [ "$depth" -le 5 ] || { raw_mention "$text" 1; return 0; }
    [ "$depth" -gt 0 ] && force=1
    while IFS= read -r line; do
        pdepth=${line%%$'\t'*}
        seg=${line#*$'\t'}
        if [ "$pdepth" -gt "$cur" ]; then
            PSNAP[pdepth]="$UNSET_NAMES"; PSNAPN[pdepth]=$UNSET_COUNT
            cur=$pdepth
        elif [ "$pdepth" -lt "$cur" ]; then
            UNSET_NAMES="${PSNAP[$((pdepth + 1))]}"; UNSET_COUNT=${PSNAPN[$((pdepth + 1))]}
            cur=$pdepth
        fi
        [[ $seg =~ [^[:space:]] ]] || continue
        scan_segment "$seg" "$inames $UNSET_NAMES" "$depth"
    done <<<"$(segment_cmd "$text" "$force")"
    return 0
}

REG_LINES=$(jq -r 'to_entries[] | "\(.key)\t\((.value.seam_env_vars // []) | join(" "))"' "$REGISTRY" 2>/dev/null) || REG_LINES=''
[ -n "$REG_LINES" ] || exit 0

ALL_SEAM_VARS=''
while IFS=$'\t' read -r _reg_path _reg_vars; do
    _reg_vars=${_reg_vars%"$CR"}
    ALL_SEAM_VARS="$ALL_SEAM_VARS $_reg_vars"
done <<<"$REG_LINES"

# shellcheck disable=SC2317,SC2329 # called by cmdpos_clean_for as its <names-fn>
cp_names_chokepoint() {
    local p rc=1
    shopt -s nocasematch
    while IFS=$'\t' read -r p _; do
        case "$1" in *"${p##*/}"*) rc=0 ;; esac
    done <<<"$REG_LINES"
    shopt -u nocasematch
    return "$rc"
}
if [ "$tool" = Bash ] \
    && { [ -r "$SCRIPT_DIR/lib-cmdpos-clean.sh" ] && . "$SCRIPT_DIR/lib-cmdpos-clean.sh"; } 2>/dev/null \
    && cmdpos_clean_for cp_names_chokepoint "$raw_cmd"; then
    exit 0
fi

raw_obfuscated "$raw_stripped"
raw_mention "$raw_cmd" 0
scan_text "$cmd_flat" "" 0

exit 0
