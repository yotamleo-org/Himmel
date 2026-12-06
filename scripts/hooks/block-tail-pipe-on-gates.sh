#!/usr/bin/env bash
# PreToolUse Bash guard — DENY piping an exit-code-critical himmel gate command
# into `tail`/`head`.
#
# WHY: `cmd | tail` makes `$?` the status of TAIL, not of `cmd`. Agents here trim
# output for context constantly and then read the exit code — silently getting 0
# from a command that failed. The highest-consequence instance: a gate
# orchestrator ran `clear-review-marker.sh … | tail` and read `CLEAR_RC=0` when the
# true exit was 16, so it believed the CR gate had CLEARED when it had not. The
# CR marker is the control that HARD-BLOCKS `gh pr create` until a clean review,
# so that misread defeats the review gate itself.
#
# This is structural because prose already failed at EVERY level it was applied
# (house doctrine: on the second drift, escalate to a hook, not to stronger
# prose). It sat in the dispatch handover's TRAPS section for multiple workers; on
# worker 11 the judge did it twice AND the gate orchestrator produced the CLEAR_RC
# incident; on worker 12 the judge put it in the orchestrator's brief in bold as the
# FIRST listed trap, with that incident quoted — and the orchestrator then ran
# `bash scripts/ci/run-shell-tests.sh scripts/handover 2>&1 | tail -80` anyway.
#
# CONTRACT:
#   * DENY (exit 2, reason on stderr) when a logical command line contains a
#     pipeline in which ANY stage before the last INVOKES a registered gate
#     command and whose LAST stage is `tail`/`head` (`echo x |
#     xargs <gate> | tail` truncates the gate too). Stages between are
#     irrelevant — `gate | grep x | tail` denies too — and `2>&1` is a
#     redirection, not a stage. A
#     command substitution or group is its own pipeline, so `RC=$(gate | tail)`
#     and `( gate | tail )` are caught like the bare form.
#   * "INVOKES" means COMMAND POSITION, not "mentions": the first stage is
#     tokenised, then leading `VAR=value` assignments, leading redirections
#     (`2>/dev/null`, `2> /dev/null`), grouping/negation prefixes
#     (`(`, `{`, `!`), compound-command keywords (`if`, `elif`, `while`, `until`,
#     `then`, `do`, `else`) and a bounded launcher set (`bash`, `sh`, `zsh`,
#     `env`, `command`, `exec`, `nohup`, `time`, `sudo`, `nice`, `timeout`,
#     `xargs`, with or without a directory prefix) are stepped over, and the
#     next token must END with a
#     registered path. So `grep -n x scripts/check-ci.sh | tail` is a
#     READ of the gate script and passes, while `bash scripts/check-ci.sh | tail`
#     is an invocation and denies. A launcher's own OPTIONS (`bash -x <gate>`,
#     `bash -- <gate>`) are stepped over too, but only once a launcher has been
#     seen — a leading `-something` on its own is not that shape. Each launcher
#     carries its OWN small table of the options that take an OPERAND:
#     `-p` is sudo's prompt but time's bare portability flag, and
#     `-S` is env's split-string but sudo's bare stdin flag, so one flat
#     launcher-agnostic list mis-parsed both directions. `timeout` additionally
#     steps over its positional DURATION. Tables, not a general option parser —
#     an unlisted `--opt=value` carries its own operand and needs no entry.
#     BOTH ends of the pipeline use this same walk, so `| env tail`,
#     `| command head` and `| FOO=1 tail` are recognised as tail/head too.
#   * Registered paths (the ticket's small, high-value allow-list), matched
#     forward-slash only and anchored at a `/` boundary, so `bash …`,
#     `./scripts/…`, `"$ROOT/scripts/…"` and an absolute path all count while a
#     lookalike suffix does not:
#       scripts/cr/clear-review-marker.sh, scripts/ci/run-shell-tests.sh,
#       scripts/check-ci.sh, scripts/handover/merge-on-green.sh,
#       scripts/handover/pr-merge.sh, and scripts/<dir>/test-*.sh.
#     A backslash-separated Windows path is a documented miss — nothing here
#     writes one, and a miss forfeits guidance only.
#   * ALSO DENY a registered gate followed by a later segment
#     (`gate; echo done`, `gate && x`, `gate || x`) anywhere in the command,
#     newline and lone `&` separators included; each `$(...)`/backtick body is its
#     own unit. A gate must be the final segment so the task exit status is the
#     gate's (twice a background check-ci.sh exit 3 was reported as exit 0).
#     Allowed: the gate as the last segment, a gate followed only by a redirect,
#     later segments that are all gates joined by `&&`, `gate || exit <nonzero>`,
#     the segment RIGHT AFTER the gate surfacing its status (`echo`/`printf`/
#     `exit` of an unescaped `$?`, `${?}`, `$PIPESTATUS[` or `${PIPESTATUS[`; the
#     prescribed `gate > f 2>&1; echo "RC=$?"` shape; `rc=$?` needs a later
#     echo/exit reading `$rc` back), a gate that is an `if`/`elif`/`while`/
#     `until` condition, `bash -n <gate>` (not a run), and closing keywords
#     (`done`, `fi`). `quiet-run.sh <label> -- <gate>` and a `case` arm prefix are
#     stepped over. The scan is linear (per-statement flags, a backward suffix
#     array), in-process, no forks. An arm of a multi-arm `case` followed by
#     another arm, and an `else` arm after a gate, are denied (fail closed).
#     Checked on the ORIGINAL text only (GUARD_UNWRAP_DEPTH=0).
#
# BYPASS: a same-line `# tail-pipe-ok: <reason>` marker on the offending
# physical line — for the genuine case where the exit code really does not matter. It
# is deliberately NOT an env prefix (the shape scripts/hooks/CLAUDE.md documents for PreToolUse
# bypasses): a `VAR=1 bash scripts/…` prefix on a sanctioned chokepoint is itself
# denied by block-chokepoint-env-prefix.sh, and a per-call env prefix cannot
# reach a hook process anyway. The marker is honoured only where it
# is real shell text — one carried inside a quoted argument is data, not an
# opt-out. Presence is what is verified, not the reason's content.
#
# SCANNER CEILING (deliberate, bounded — ADJUDICATED): this is a
# flat character walk, not a shell parser. It tracks quotes (with double-quote
# backslash escapes, whose escaped character is emitted as DATA so no later walk
# can read it as syntax), comments, escapes, one level of command substitution,
# per-launcher operand tables, and the statement/pipeline operators — enough for
# the shapes agents actually write. Anything it cannot resolve withdraws rather
# than guesses.
#
# The residual list, complete and deliberate. The hook grows
# only by SMALL bounded pieces and names the rest as its ceiling: 13 panel rounds
# of lexer-completeness chasing established that a complete POSIX
# lexer is not the scope of an advisory-shaped deny hook. Every gap here forfeits
# GUIDANCE only — the pre-hook status quo — and can never widen any grant.
#   * NAMED CEILING: a gate invoked from INSIDE a `-c` payload is read by the
#     command-position model, not this scanner: the payload body takes the
#     pipeline stage of its caller, so `bash -c 'scripts/check-ci.sh' | tail`
#     is denied. A pipe INSIDE the payload is the body's own pipeline, so
#     `bash -c '<gate> | cat' | tail` is not seen, and neither is a gate the
#     model cannot read (a non-literal word, a shell reading stdin).
#   * an UNQUOTED heredoc (`<<`), whose body text a scanner this flat cannot tell
#     from syntax and which in this repo very often documents this exact shape;
#     only the variant forms (st_expand) judge the command with the
#     bodies cut out and each `$(...)` of an unquoted body lifted to its own line.
#     A live `$` in an unquoted body beside a named gate is denied
#     (heredoc_reexpands_gate). Its body walk reads a delimiter by its text alone;
#     when its opener count differs from normalise()'s count of unquoted `<<`,
#     or a body never terminates (a `<<` in a quote, a delimiter with a space,
#     a fake delimiter swallowing the real body), it falls back to the coarse
#     rule: any `$` after the first `<<` plus a gate anywhere in the command.
#     The `# tail-pipe-ok:` marker exempts only a line that carries a heredoc
#     opener or names a gate.
#   * a command over the 16KB cost bound (see below).
#   * a backslash-separated Windows path to a gate — nothing here writes one.
# A real tokenizer stays the upgrade path if a genuine command ever trips on it.
# bash 3.2-compatible.
set -fuo pipefail

input=""
IFS= read -r -d '' input 2>/dev/null || true
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-tail-pipe-on-gates.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || exit 0
guard_long_opt_name() {
    local tok="$1" rest
    rest="${tok#--}"
    # shellcheck disable=SC2034 # GUARD_LOPT_VAL kept for parity with lib.sh's real guard_long_opt_name; this file's callers only test GUARD_LOPT_HAS_EQ
    case "$rest" in
        *=*) GUARD_LOPT_NAME="${rest%%=*}"; GUARD_LOPT_VAL="${rest#*=}"; GUARD_LOPT_HAS_EQ=1 ;;
        *)   GUARD_LOPT_NAME="$rest"; GUARD_LOPT_VAL=""; GUARD_LOPT_HAS_EQ=0 ;;
    esac
}
guard_is_long_abbrev() {
    local full="$1" tok="$2"
    guard_long_opt_name "$tok"
    [ -n "$GUARD_LOPT_NAME" ] || return 1
    case "$full" in
        "$GUARD_LOPT_NAME"*) return 0 ;;
        *) return 1 ;;
    esac
}
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
[ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh" 2>/dev/null
[ -n "$input" ] || exit 0

result=$(jq -r '(.tool_name // "") + "\n" + (.tool_input.command // "")' <<<"$input" 2>/dev/null) || exit 0
tool="${result%%$'\n'*}"
tool="${tool%$'\r'}"
cmd="${result#*$'\n'}"
[ "$tool" = "Bash" ] || exit 0
[ -n "$cmd" ] || exit 0

_tp_crhd=0
case $cmd in *$'\r'*'<<'* | *'<<'*$'\r'*) _tp_crhd=1 ;; esac
cmd=${cmd//$'\r'/}

_tp_variant=${GUARD_TAILPIPE_VARIANT:-}
unset GUARD_TAILPIPE_VARIANT

if :; then
    case "${BASH_SOURCE[0]}" in
        */*) _gu_lib=${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh ;;
        *) _gu_lib=lib/guard-unwrap.sh ;;
    esac
    # shellcheck source=lib/guard-unwrap.sh
    if ! { [ -r "$_gu_lib" ] && . "$_gu_lib"; } 2>/dev/null; then
        echo "block-tail-pipe-on-gates: cannot load $_gu_lib - failing closed" >&2
        exit 2
    fi
    guard_unwrap "${BASH_SOURCE[0]}" "$cmd" || exit 2
fi

GATE_RE='(^|/)scripts/(cr/clear-review-marker\.sh|ci/run-shell-tests\.sh|check-ci\.sh|handover/merge-on-green\.sh|handover/pr-merge\.sh|[A-Za-z0-9._-]+/test-[A-Za-z0-9._-]*\.sh)$'
ENV_SPLIT_SENTINEL='<env-split-string>'
NL=$'\n'
LIFT=$'\001'
C_AND=$'\002'
C_OR=$'\003'
C_SEMI=$'\004'
GATE_ANY=${GATE_RE#'(^|/)'}
GATE_ANY=${GATE_ANY%'$'}

# shellcheck disable=SC2317,SC2329 # called by cmdpos_clean_for as its <names-fn>
tp_names_gate() { [[ $1 =~ $GATE_ANY ]]; }
if [ "$_tp_crhd" = 0 ] \
    && { [ -r "$SCRIPT_DIR/lib-cmdpos-clean.sh" ] && . "$SCRIPT_DIR/lib-cmdpos-clean.sh"; } 2>/dev/null \
    && cmdpos_clean_for tp_names_gate "$cmd"; then
    exit 0
fi
IP=''
SG=0
SURF_VAR=''
TAB=$'\t'
MARK='#tail-pipe-ok:'
HEREDOC_MARK='HEREDOCSEEN'
offender=""
kind=pipe

[ "${#cmd}" -gt 16000 ] && exit 0

case $cmd in
    *'$'* | *'<<'*)
        _tp_depth=${GUARD_UNWRAP_DEPTH:-0}
        case "$_tp_depth" in '' | *[!0-9]*) _tp_depth=$GU_MAX_DEPTH ;; esac
        _tp_prev=$cmd
        for _tp_mode in text empty; do
            if ! st_expand "$_tp_mode" "$cmd"; then
                echo "block-tail-pipe-on-gates: cannot model this command's expansions (nested too deep, or a dollar-quote word read three ways) - failing closed" >&2
                exit 2
            fi
            _tp_v=$ST_EXP
            { [ "$_tp_v" != "$cmd" ] && [ "$_tp_v" != "$_tp_prev" ]; } || continue
            _tp_prev=$_tp_v
            _tp_t=${_tp_v//\\/}; _tp_t=${_tp_t//\"/}; _tp_t=${_tp_t//\'/}
            if ! [[ $_tp_t =~ $GATE_ANY ]]; then
                case $_tp_t in *env*) ;; *) continue ;; esac
            fi
            if [ "$_tp_depth" -ge "$GU_MAX_DEPTH" ]; then
                echo "block-tail-pipe-on-gates: refusing a command nested more than $GU_MAX_DEPTH levels deep." >&2
                exit 2
            fi
            if ! _tp_json=$(jq -cn --arg c "$_tp_v" '{tool_name:"Bash",tool_input:{command:$c}}' 2>/dev/null); then
                echo "block-tail-pipe-on-gates: cannot build the expanded call - failing closed" >&2
                exit 2
            fi
            if ! _tp_err=$(GUARD_UNWRAP_DEPTH=$((_tp_depth + 1)) GUARD_TAILPIPE_VARIANT=$_tp_mode "${BASH:-bash}" "${BASH_SOURCE[0]}" <<<"$_tp_json" 2>&1 >/dev/null); then
                [ -z "$_tp_err" ] || printf '%s\n' "$_tp_err" >&2
                echo "    (denied in the form the shell runs once parameter expansion is done and heredoc bodies are set aside)" >&2
                exit 2
            fi
        done ;;
esac

split_bytes() {
    local c k=0
    SC=()
    while [ "$k" -lt "$2" ] && IFS= read -r -d '' -n1 c; do
        SC[k]=$c; k=$((k + 1))
    done <<<"$1"
}

#     collapses to the bare `#tail-pipe-ok:` token, which is how the bypass
normalise() {
    local s=$1 LC_ALL=C
    local -a SC
    local n=${#s} i=0 j d c ch qq p=$NL q='' out='' extra='' ctext
    split_bytes "$s" "$n"
    while [ "$i" -lt "$n" ]; do
        c=${SC[i]-}
        if [ "$q" != "'" ]; then
            j=-1
            if [ "$c" = '`' ]; then
                j=$((i + 1))
                while [ "$j" -lt "$n" ]; do
                    case ${SC[j]-} in
                        \\) j=$((j + 1)) ;;
                        '`') break ;;
                    esac
                    j=$((j + 1))
                done
                extra+="$NL$LIFT$(normalise "${s:$((i + 1)):$((j - i - 1))}")"
            elif [ "$c" = '$' ] && [ "${SC[i + 1]-}" = '(' ]; then
                j=$((i + 2)); d=1; qq=''
                while [ "$j" -lt "$n" ]; do
                    ch=${SC[j]-}
                    if [ -n "$qq" ]; then
                        [ "$ch" = "$qq" ] && qq=''
                    else
                        case $ch in
                            "'" | '"') qq=$ch ;;
                            \\) j=$((j + 1)) ;;
                            '(') d=$((d + 1)) ;;
                            ')') d=$((d - 1)); [ "$d" -eq 0 ] && break ;;
                        esac
                    fi
                    j=$((j + 1))
                done
                if [ "${SC[i + 2]-}" = '(' ]; then
                    ctext=${s:$((i + 2)):$((j - i - 1))}
                    ctext=${ctext//</ }
                    ctext=${ctext//>/ }
                    extra+="$NL$LIFT$(normalise "$ctext")"
                    out=${out}ARITH
                    p=' '; i=$((j + 1)); continue
                fi
                extra+="$NL$LIFT$(normalise "${s:$((i + 2)):$((j - i - 2))}")"
            fi
            if [ "$j" -ge 0 ]; then
                out=${out}SUBST
                p=' '; i=$((j + 1)); continue
            fi
        fi
        if [ -n "$q" ]; then
            if [ "$q" = '"' ] && [ "$c" = "\\" ]; then
                c=${SC[i + 1]-}
                case $c in
                    '|' | ';' | '&' | "$NL") c=' ' ;;
                    '"' | "'") c='_' ;;
                    '$') c='\$' ;;
                esac
                out+=$c; p=$c; i=$((i + 2)); continue
            fi
            if [ "$c" = "$q" ]; then
                q=''
            else
                case $c in '|' | ';' | '&' | "$NL") c=' ' ;; esac
            fi
            out+=$c; p=$c; i=$((i + 1)); continue
        fi
        case $c in
            "'" | '"') q=$c ;;
            '&')
                case $p in
                    '>' | '|' | '&') ;;
                    *) case ${SC[i + 1]-} in
                           '&' | '>') ;;
                           *) c=$NL ;;
                       esac ;;
                esac
                ;;
            '<')
                if [ "${SC[i + 1]-}" = '<' ]; then
                    if [ "${SC[i + 2]-}" = '<' ]; then
                        out+='<<<'
                        p=' '; i=$((i + 3)); continue
                    fi
                    out=${out}${HEREDOC_MARK}
                    p=' '; i=$((i + 2)); continue
                fi
                ;;
            \\)
                if [ "${SC[i + 1]-}" = "$NL" ]; then i=$((i + 2)); continue; fi
                case ${SC[i + 1]-} in
                    '|' | ';' | '&' | '#') out+=" " ;;
                    ' ' | "$TAB" | '"' | "'") out+="_" ;;
                    '$') out+='\$' ;;
                    *) out+=${SC[i + 1]-} ;;
                esac
                # `x\ # tail-pipe-ok: …` fake the opt-out (panel r9, codex-1).
                p='x'; i=$((i + 2)); continue
                ;;
            '#')
                case $p in
                    ' ' | "$TAB" | "$NL" | '(' | '{' | ';' | '|' | '&')
                        j=$i
                        while [ "$j" -lt "$n" ] && [ "${SC[j]-}" != "$NL" ]; do j=$((j + 1)); done
                        # mere mention — `# no tail-pipe-ok: marker supplied` —
                        ctext=${s:$((i + 1)):$((j - i - 1))}
                        while :; do
                            case $ctext in
                                ' '* | "$TAB"*) ctext=${ctext#?} ;;
                                *) break ;;
                            esac
                        done
                        case $ctext in 'tail-pipe-ok:'*) out+=$MARK ;; esac
                        i=$j; p=$NL
                        continue
                        ;;
                esac
                ;;
        esac
        out+=$c
        p=$c
        i=$((i + 1))
    done
    printf '%s' "$out$extra"
}

invoked_program_v() {
    local tok stripped base skip_next=0 pending='' dq sq launcher='' pos_skip=0
    IP=''
    for tok in $1; do
        if [ -n "$pending" ]; then pending="$pending $tok"; else pending=$tok; fi
        dq=''; sq=0
        while [ "$sq" -lt "${#pending}" ]; do
            case ${pending:$sq:1} in
                "'" | '"')
                    if [ -z "$dq" ]; then dq=${pending:$sq:1}
                    elif [ "$dq" = "${pending:$sq:1}" ]; then dq=''
                    fi
                    ;;
            esac
            sq=$((sq + 1))
        done
        [ -n "$dq" ] && continue
        stripped=${pending//\"/}
        stripped=${stripped//\'/}
        pending=''
        if [ "$skip_next" = 1 ]; then skip_next=0; continue; fi
        case $stripped in
            *'>'* | *'<'*)
                case $stripped in *'>' | *'<') skip_next=1 ;; esac
                continue
                ;;
        esac
        while :; do
            case $stripped in
                '('* | '{'* | '!'*) stripped=${stripped#?} ;;
                *')' | *'}') stripped=${stripped%?} ;;
                *) break ;;
            esac
        done
        [ -n "$stripped" ] || continue
        case $stripped in
            [A-Za-z_]*=*) continue ;;
        esac
        base=${stripped##*/}
        case $base in
            bash | sh | zsh | env | command | exec | nohup | time | sudo | \
            nice | timeout | xargs)
                launcher=$base
                [ "$base" = timeout ] && pos_skip=1
                continue ;;
            if | elif | while | until | then | do | else) continue ;;
        esac
        if [ -n "$launcher" ]; then
            case $launcher in
                bash | sh | zsh)
                    case $stripped in
                        -c | -o | -O | --rcfile | --init-file) skip_next=1; continue ;;
                        -n) return 0 ;;
                    esac ;;
                sudo)
                    case $stripped in
                        -u | -g | -C | -h | -p | -D | -R | -T | -U) skip_next=1; continue ;;
                        --*)
                            if guard_is_long_abbrev "user" "$stripped" \
                                || guard_is_long_abbrev "group" "$stripped" \
                                || guard_is_long_abbrev "close-from" "$stripped" \
                                || guard_is_long_abbrev "host" "$stripped" \
                                || guard_is_long_abbrev "prompt" "$stripped" \
                                || guard_is_long_abbrev "chdir" "$stripped" \
                                || guard_is_long_abbrev "chroot" "$stripped" \
                                || guard_is_long_abbrev "command-timeout" "$stripped" \
                                || guard_is_long_abbrev "other-user" "$stripped"; then
                                [ "$GUARD_LOPT_HAS_EQ" = 1 ] || skip_next=1
                                continue
                            fi ;;
                    esac ;;
                env)
                    case $stripped in
                        -u | -C | -a) skip_next=1; continue ;;
                        -S | -S*)
                            IP=$ENV_SPLIT_SENTINEL
                            return 0 ;;
                        -[iv0]*)
                            guard_bundle=${stripped#-}
                            guard_idx=0
                            guard_is_split=0
                            guard_last=$((${#guard_bundle} - 1))
                            while [ "$guard_idx" -lt "${#guard_bundle}" ]; do
                                case ${guard_bundle:$guard_idx:1} in
                                    S) guard_is_split=1; break ;;
                                    i | v | 0) ;;
                                    u | C | a)
                                        [ "$guard_idx" -eq "$guard_last" ] && skip_next=1
                                        break ;;
                                    *) break ;;
                                esac
                                guard_idx=$((guard_idx + 1))
                            done
                            if [ "$guard_is_split" = 1 ]; then
                                IP=$ENV_SPLIT_SENTINEL
                                return 0
                            fi ;;
                        --*)
                            if guard_is_long_abbrev "split-string" "$stripped"; then
                                IP=$ENV_SPLIT_SENTINEL
                                return 0
                            fi
                            if guard_is_long_abbrev "unset" "$stripped" \
                                || guard_is_long_abbrev "chdir" "$stripped" \
                                || guard_is_long_abbrev "argv0" "$stripped"; then
                                [ "$GUARD_LOPT_HAS_EQ" = 1 ] || skip_next=1
                                continue
                            fi ;;
                    esac ;;
                nice)
                    case $stripped in
                        -n) skip_next=1; continue ;;
                        --*)
                            if guard_is_long_abbrev "adjustment" "$stripped"; then
                                [ "$GUARD_LOPT_HAS_EQ" = 1 ] || skip_next=1
                                continue
                            fi ;;
                    esac ;;
                timeout)
                    case $stripped in
                        -s | -k) skip_next=1; continue ;;
                        --*)
                            if guard_is_long_abbrev "signal" "$stripped" \
                                || guard_is_long_abbrev "kill-after" "$stripped"; then
                                [ "$GUARD_LOPT_HAS_EQ" = 1 ] || skip_next=1
                                continue
                            fi ;;
                    esac ;;
                xargs)
                    case $stripped in
                        -I | -n | -P | -L | -d | -a | -s | -E) skip_next=1; continue ;;
                        --*)
                            if guard_is_long_abbrev "replace" "$stripped" \
                                || guard_is_long_abbrev "max-lines" "$stripped" \
                                || guard_is_long_abbrev "eof" "$stripped"; then
                                continue
                            fi
                            if guard_is_long_abbrev "max-args" "$stripped" \
                                || guard_is_long_abbrev "max-procs" "$stripped" \
                                || guard_is_long_abbrev "delimiter" "$stripped" \
                                || guard_is_long_abbrev "arg-file" "$stripped" \
                                || guard_is_long_abbrev "max-chars" "$stripped" \
                                || guard_is_long_abbrev "process-slot-var" "$stripped"; then
                                [ "$GUARD_LOPT_HAS_EQ" = 1 ] || skip_next=1
                                continue
                            fi ;;
                    esac ;;
                exec)
                    case $stripped in -a) skip_next=1; continue ;; esac ;;
                time)
                    case $stripped in
                        -f | -o) skip_next=1; continue ;;
                        --*)
                            if guard_is_long_abbrev "format" "$stripped" \
                                || guard_is_long_abbrev "output" "$stripped"; then
                                [ "$GUARD_LOPT_HAS_EQ" = 1 ] || skip_next=1
                                continue
                            fi ;;
                    esac ;;
            esac
            case $stripped in -*) continue ;; esac
            if [ "$pos_skip" -gt 0 ]; then pos_skip=$((pos_skip - 1)); continue; fi
        fi
        IP=$stripped
        return 0
    done
}
invoked_program() {
    invoked_program_v "$1"
    printf '%s' "$IP"
}

stage_has_unquoted_angle() {
    local str=$1 i=0 n dq='' LC_ALL=C
    local -a SC
    n=${#str}
    split_bytes "$str" "$n"
    while [ "$i" -lt "$n" ]; do
        case ${SC[i]-} in
            "'" | '"')
                if [ -z "$dq" ]; then dq=${SC[i]-}
                elif [ "$dq" = "${SC[i]-}" ]; then dq=''
                fi
                ;;
            '<' | '>')
                [ -z "$dq" ] && return 0 ;;
        esac
        i=$((i + 1))
    done
    return 1
}

stage_mentions_gate() {
    local w stripped
    for w in $1; do
        stripped=${w//\"/}
        stripped=${stripped//\'/}
        [ -n "$stripped" ] || continue
        grep -qE "$GATE_RE" <<<"$stripped" && return 0
    done
    return 1
}

stage_runs_gate() {
    local st=$1 w after
    st=${st#"${st%%[![:space:]]*}"}
    case $st in 'case '*' in '*) st=${st#*' in '} ;; esac
    st=${st#"${st%%[![:space:]]*}"}
    w=${st%%[[:space:]]*}
    case $w in
        *')') [[ $w =~ $GATE_ANY ]] || st=${st#"$w"} ;;
    esac
    while :; do
        invoked_program_v "$st"
        [ -n "$IP" ] && [ "$IP" != "$ENV_SPLIT_SENTINEL" ] || return 1
        case ${IP##*/} in
            quiet-run.sh)
                after=${st#*quiet-run.sh}
                after=${after#"${after%%[![:space:]]*}"}
                case $after in
                    *' -- '*) st=${after#*' -- '} ;;
                    *) st=${after#*[[:space:]]} ;;
                esac
                continue ;;
        esac
        [[ $IP =~ $GATE_RE ]]
        return
    done
}

stmt_gate_flag() {
    local rest=$1 q st
    SG=0
    q=${rest//\"/}
    q=${q//\'/}
    [[ $q =~ $GATE_ANY ]] || return 0
    while :; do
        st=${rest%%|*}; st=${st#&}
        if stage_runs_gate "$st"; then SG=1; return 0; fi
        case "$rest" in *'|'*) rest=${rest#*|} ;; *) return 0 ;; esac
    done
}

status_surfaced() {
    local sq=$1 pre post fw
    SURF_VAR=''
    while :; do
        case $sq in
            *\'*\'*) pre=${sq%%\'*}; post=${sq#*\'}; sq=$pre${post#*\'} ;;
            *) break ;;
        esac
    done
    sq=${sq//\\\$/}
    # shellcheck disable=SC2016 # literal `$?` / `${PIPESTATUS[` are what is looked for
    case $sq in
        *'$?'* | *'${?}'* | *'$PIPESTATUS['* | *'${PIPESTATUS['*) ;;
        *) return 1 ;;
    esac
    fw=${sq%%[[:space:]]*}
    case $fw in
        echo | printf | exit) return 0 ;;
        [A-Za-z_]*=*) SURF_VAR=${fw%%=*}; return 0 ;;
    esac
    return 1
}

exit_nonzero() {
    local s=$1
    s=${s%"${s##*[![:space:]]}"}
    # shellcheck disable=SC2016 # literal `$?`
    case $s in
        'exit' | 'exit $?' | 'exit "$?"' | 'exit ${?}') return 0 ;;
    esac
    [[ $s =~ ^exit[[:space:]]+[1-9][0-9]*$ ]]
}

#     it), or whose physical line carries `# tail-pipe-ok:`.
scan_unit() {
    local t=$1 line st ks kd w n=0 i j nm after in_cond=0 ln=-1
    local -a S K G R L ML
    S=(); K=(); G=(); R=(); L=(); ML=()
    t=${t//&&/$NL$C_AND}
    t=${t//||/$NL$C_OR}
    t=${t//;/$NL$C_SEMI}
    while IFS= read -r line; do
        kd=N
        case $line in
            "$C_AND"*) kd=A; line=${line#?} ;;
            "$C_OR"*) kd=O; line=${line#?} ;;
            "$C_SEMI"*) kd=S; line=${line#?} ;;
            *) ln=$((ln + 1)) ;;
        esac
        st=${line#"${line%%[![:space:]]*}"}
        st=${st%"${st##*[![:space:]]}"}
        [ -n "$st" ] || continue
        case $st in *"$MARK"*) ML[ln]=1 ;; esac
        [ "$st" = "$MARK" ] && continue
        [[ $st =~ ^([[:space:]]*(done|fi|esac|\}|\)))+[[:space:]]*$ ]] && continue
        ks=$st
        while :; do
            case $ks in
                '('* | '{'* | '!'*) ks=${ks#?}; ks=${ks#"${ks%%[![:space:]]*}"} ;;
                *) break ;;
            esac
        done
        case $ks in
            'if '* | 'elif '* | 'while '* | 'until '*) in_cond=1 ;;
            'then' | 'then '* | 'do' | 'do '* | 'else' | 'else '*) in_cond=0 ;;
        esac
        stmt_gate_flag "$st"
        S[n]=$st; K[n]=$kd; L[n]=$ln; R[n]=$SG
        if [ "$in_cond" = 1 ]; then G[n]=0; else G[n]=$SG; fi
        n=$((n + 1))
    done <<EOF
$t
EOF
    local -a T
    i=$((n - 1))
    while [ "$i" -ge 0 ]; do
        if [ "${R[i]}" = 1 ] && { [ "$i" -eq "$((n - 1))" ] || { [ "${K[i + 1]}" = A ] && [ "${T[i + 1]}" = 1 ]; }; }; then
            T[i]=1
        else
            T[i]=0
        fi
        i=$((i - 1))
    done
    i=0
    while [ "$((i + 1))" -lt "$n" ]; do
        if [ "${G[i]}" = 1 ] && [ "${T[i]}" = 0 ] && [ -z "${ML[${L[i]}]-}" ]; then
            if [ "${K[i + 1]}" = O ] && exit_nonzero "${S[i + 1]}"; then
                i=$((i + 1)); continue
            fi
            if status_surfaced "${S[i + 1]}"; then
                if [ -z "$SURF_VAR" ]; then i=$((i + 1)); continue; fi
                nm=$SURF_VAR; j=$((i + 2))
                while [ "$j" -lt "$n" ] && [ "${R[j]}" = 0 ]; do
                    w=${S[j]%%[[:space:]]*}
                    after=${S[j]#"$w"}
                    case $w in
                        echo | printf | exit)
                            case $after in *"\$$nm"* | *"\${$nm}"*) i=$((i + 1)); continue 2 ;; esac ;;
                    esac
                    j=$((j + 1))
                done
            fi
            offender=${S[i]}; kind=trailing
            return 0
        fi
        i=$((i + 1))
    done
    return 1
}

scan_trailing_all() {
    local line unit=''
    while IFS= read -r line; do
        case $line in
            "$LIFT"*)
                if [ -n "$unit" ]; then scan_unit "$unit" && return 0; fi
                unit=${line#"$LIFT"} ;;
            *) unit="$unit$NL$line" ;;
        esac
    done <<EOF
$1
EOF
    [ -z "$unit" ] || scan_unit "$unit"
}

scan_line() {
    local line=$1 stmts pipeline first last stages
    case "$line" in *"$MARK"*) return 0 ;; esac

    stmts=${line//&&/$NL}
    stmts=${stmts//||/$NL}
    stmts=${stmts//;/$NL}

    while IFS= read -r pipeline; do
        case "$pipeline" in *'|'*) ;; *) continue ;; esac
        last=${pipeline##*|}
        last=${last#&}
        case $(invoked_program "$last") in
            tail | head | */tail | */head | "$ENV_SPLIT_SENTINEL") ;;
            *) continue ;;
        esac
        stages=${pipeline%|*}
        while :; do
            first=${stages%%|*}
            first=${first#&}
            if stage_invokes_gate "$first"; then
                offender=$pipeline
                return 0
            fi
            case "$stages" in *'|'*) stages=${stages#*|} ;; *) break ;; esac
        done
    done <<EOF
$stmts
EOF
}

stage_invokes_gate() {
    local prog
    if stage_has_unquoted_angle "$1" && stage_mentions_gate "$1"; then
        return 0
    fi
    prog=$(invoked_program "$1")
    [ -n "$prog" ] || return 1
    if [ "$prog" != "$ENV_SPLIT_SENTINEL" ]; then
        gate_match=$(printf '%s' "$prog" | grep -E "$GATE_RE")
        [ -n "$gate_match" ] || return 1
    fi
    return 0
}

normalised=$(normalise "$cmd")

heredoc_reexpands_gate() {
    local line rest word delim tabs outside='' live=0 q s re
    local -a hd_d hd_s hd_q
    local hd_n=0 hd_i=0
    re='<<(-?)[[:space:]]*([^[:space:];&|<>()]+)'
    while IFS= read -r line; do
        if [ "$hd_i" -lt "$hd_n" ]; then
            tabs=$line
            if [ "${hd_s[hd_i]}" = 1 ]; then
                while [ "${tabs:0:1}" = $'\t' ]; do tabs=${tabs:1}; done
            fi
            if [ "$tabs" = "${hd_d[hd_i]}" ]; then
                hd_i=$((hd_i + 1))
            elif [ "${hd_q[hd_i]}" = 0 ]; then
                case $line in *'$'*) live=1 ;; esac
            fi
            continue
        fi
        outside=$outside$NL$line
        rest=${line//<<</ }
        while [[ $rest =~ $re ]]; do
            word=${BASH_REMATCH[2]} s=0 q=0
            [ -z "${BASH_REMATCH[1]}" ] || s=1
            case $word in *["'\"\\"]*) q=1 ;; esac
            delim=${word//[\'\"\\]/}
            case $word in '$'["'\""]*) delim=${delim#\$} ;; esac
            hd_d[hd_n]=$delim hd_s[hd_n]=$s hd_q[hd_n]=$q
            hd_n=$((hd_n + 1))
            rest=${rest#*"${BASH_REMATCH[0]}"}
        done
    done <<EOF
$1
EOF
    if [ "$2" = 1 ] || [ "$hd_n" != "$3" ] || [ "$hd_i" != "$hd_n" ]; then
        live=0
        case ${1#*'<<'} in *'$'*) live=1 ;; esac
        [ "$live" = 1 ] && [[ $1 =~ $GATE_ANY ]]
        return
    fi
    [ "$live" = 1 ] && [[ $outside =~ $GATE_ANY ]]
}

# marker_on_relevant_line TEXT — 0 when a `# tail-pipe-ok:` marker sits on a
marker_on_relevant_line() {
    local mk_line
    while IFS= read -r mk_line; do
        case $mk_line in
            *"$MARK"*)
                case $mk_line in *"$HEREDOC_MARK"*) return 0 ;; esac
                [[ $mk_line =~ $GATE_ANY ]] && return 0 ;;
        esac
    done <<EOF
$1
EOF
    return 1
}

case $normalised in
    *"$HEREDOC_MARK"*)
        marker_on_relevant_line "$normalised" && exit 0
        _tp_hd_tmp=${normalised//"$HEREDOC_MARK"/}
        _tp_hd_real=$(((${#normalised} - ${#_tp_hd_tmp}) / ${#HEREDOC_MARK}))
        heredoc_reexpands_gate "$cmd" "$_tp_crhd" "$_tp_hd_real" || exit 0
        printf '%s\n' \
          "block-tail-pipe-on-gates: DENIED — an unquoted heredoc body with a live \$ beside a command that names a himmel gate. \${x@P}, \${_@P} or an arithmetic subscript in the body can re-expand a quoted gate, so the body is code, and a gate piped to tail/head there loses its exit code." \
          "Quote the delimiter so the body is data:" \
          "    cat <<'EOF'" \
          "Choose the existing sanctioned form for the command you intended:" \
          "    Repo test suite (scripts/**/test-*.sh): bash scripts/quiet-run.sh suite -- bash <suite>" \
          "    Shell suite runner: bash scripts/quiet-run.sh shell-unit -- bash scripts/ci/run-shell-tests.sh" \
          "    Other gate: run its existing sanctioned literal Bash invocation by itself." \
          "Append nothing: no pipe, redirect, timeout/env prefix, or trailing command." \
          "Use the Bash tool's exit status; read any log path printed by the sanctioned command separately." \
          "Use trusted command operands; do not reconstruct a command from this diagnostic." \
          "If the exit code genuinely does not matter here, add a same-line marker: \`# tail-pipe-ok: <reason>\`." >&2
        exit 2 ;;
esac

if [ "${GUARD_UNWRAP_DEPTH:-0}" = 0 ] || [ "$_tp_variant" = text ]; then
    scan_trailing_all "$normalised" || true
fi

logical=""
while [ -z "$offender" ] && IFS= read -r raw; do
    raw=${raw#"$LIFT"}
    rstripped=${raw%"${raw##*[![:space:]]}"}
    case "$rstripped" in
        *'|' | *'|&') logical="$logical$rstripped "; continue ;;
    esac
    scan_line "$logical$raw"
    logical=""
    [ -n "$offender" ] && break
done <<EOF
$normalised
EOF
[ -z "$offender" ] && [ -n "$logical" ] && scan_line "$logical"

# swallow-ok: read -d '' on a literal heredoc always returns 1 at EOF
IFS= read -r -d '' TP_JQ <<'TP_JQ_EOF' || true
def words: [.argv[] | .raw] | join(" ");
def gate($re): ((.argv[0].v? // "") | test($re))
  or (((.prog // "") | test("^(bash|sh|zsh|dash|ksh)$"))
      and (([.argv[1:][] | select(.t == "lit") | .v | select(startswith("-") | not)] | .[0] // "") | test($re)));
[.[] | select(.pipe != null)] as $ps
| first($ps[] | select(gate($re) and .pipe.stage < .pipe.n - 1) as $g
        | $ps[] | select(.pipe.id == $g.pipe.id and .pipe.stage == .pipe.n - 1
                         and ((.prog // "") | IN("tail", "head")))
        | ($g | words) + " | … | " + words) // empty
TP_JQ_EOF
if [ -z "$offender" ] && [ "${GUARD_UNWRAP_DEPTH:-0}" = 0 ] && [ -z "$_tp_variant" ] \
    && [[ $cmd =~ $GATE_ANY ]] && [[ $cmd =~ (tail|head) ]] \
    && ! marker_on_relevant_line "$normalised"; then
    _tp_lib=${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh
    _tp_hit=
    # shellcheck source=../lib/bash-ast.sh
    if { [ -r "$_tp_lib" ] && . "$_tp_lib"; } 2>/dev/null; then
        _tp_rc=0
        _tp_pos=$(bash_ast_positions "$cmd" 2>/dev/null) || _tp_rc=$? # swallow-ok: the rc is read next
        if [ "$_tp_rc" = 5 ]; then
            echo "block-tail-pipe-on-gates: the command model timed out, so this command that names a gate and tail/head cannot be read; refusing. Split the command." >&2
            exit 2
        fi
        # swallow-ok: the model only adds denies; a failed parse leaves the scanner verdict
        _tp_hit=$(printf '%s' "$_tp_pos" | jq -r --arg re "$GATE_RE" "$TP_JQ" 2>/dev/null)
    fi
    if [ -n "$_tp_hit" ]; then
        offender=$_tp_hit
        kind=pipe
    fi
fi

[ -n "$offender" ] || exit 0

if [ "$kind" = trailing ]; then
    printf '%s\n' \
      "block-tail-pipe-on-gates: DENIED — a gate must be the final segment so the task exit status is the gate's. A later \`;\`/\`&&\`/\`||\` segment replaces \$?, so a failing gate (e.g. check-ci.sh exit 3) is reported as the later command's exit 0." \
      "Offending segment:" \
      "    $(printf '%s' "$offender" | sed 's/^[[:space:]]*//')" \
      "Choose the existing sanctioned form for the command you intended:" \
      "    Repo test suite (scripts/**/test-*.sh): bash scripts/quiet-run.sh suite -- bash <suite>" \
      "    Shell suite runner: bash scripts/quiet-run.sh shell-unit -- bash scripts/ci/run-shell-tests.sh" \
      "    Other gate: run its existing sanctioned literal Bash invocation by itself." \
      "Append nothing: no pipe, redirect, timeout/env prefix, or trailing command." \
      "Use the Bash tool's exit status; read any log path printed by the sanctioned command separately." \
      "Use trusted command operands; do not reconstruct a command from this diagnostic." \
      "If the exit code genuinely does not matter here, add a same-line marker: \`# tail-pipe-ok: <reason>\`." >&2
    exit 2
fi

printf '%s\n' \
  "block-tail-pipe-on-gates: DENIED — this pipes an exit-code-critical himmel gate command into tail/head. Unless the invoking shell has \`pipefail\` set (a Bash tool call cannot assume it does), \$? becomes tail's status (0) and the gate's real exit code is LOST. That misread is what made a session record CLEAR_RC=0 when clear-review-marker.sh had exited 16. Even under pipefail the \`| tail\` throws away the head of the output several incidents needed to diagnose." \
  "Offending pipeline:" \
  "    $(printf '%s' "$offender" | sed 's/^[[:space:]]*//')" \
  "Choose the existing sanctioned form for the command you intended:" \
  "    Repo test suite (scripts/**/test-*.sh): bash scripts/quiet-run.sh suite -- bash <suite>" \
  "    Shell suite runner: bash scripts/quiet-run.sh shell-unit -- bash scripts/ci/run-shell-tests.sh" \
  "    Other gate: run its existing sanctioned literal Bash invocation by itself." \
  "Append nothing: no pipe, redirect, timeout/env prefix, or trailing command." \
  "Use the Bash tool's exit status; read any log path printed by the sanctioned command separately." \
  "Use trusted command operands; do not reconstruct a command from this diagnostic." \
  "(\${PIPESTATUS[0]} recovers the exit code too, but discards the head of the output that several incidents needed to diagnose.)" \
  "If the exit code genuinely does not matter here, add a same-line marker: \`# tail-pipe-ok: <reason>\`." >&2
exit 2
