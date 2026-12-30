#!/usr/bin/env bash
# guard-implementor-dispatch.sh — PreToolUse hook (matcher "Agent"): compose
# lane routing with the bank-aware cost guard.
#
# The policies answer independent questions:
#   1. If an external implementation lane is registry-available, runnable,
#      READY, AND bank-funded, refuse an implementation-shaped
#      in-process Agent dispatch and name that lane. A lane failing any worker
#      falls through to the other lane (or the bank guard) rather
#      than refusing toward it. Readiness is MEASURED, not asserted: a lane
#      under a readiness gate (lanes.json readiness.passesRequired) must show
#      that many trailing consecutive verify-return PASSes in the flow-runs
#      ledger — so a ruled-down lane is skipped like a spent
#      bank instead of stranding the sanctioned in-process Claude-tier path.
#   2. If no lane is available but the live 5-hour bank is near exhaustion,
#      retain the bank guard's HARD refusal / WARN advisory policy.
#
# Lane routing never refuses toward a lane whose required bank windows are
# unknown: missing/unreadable evidence is loud and skips that lane. A parent-bank
# HARD refusal requires fresh numeric utilization for a window the parent lane
# actually has and a provably live resets_at value.
# Missing/unparseable resets_at downgrades HARD to the visible WARN advisory.
#
# Haiku always allows: it is already the cheap bulk-mechanical tier. Known
# read-only helpers and external-lane wrappers also allow. Plan remains exempt
# from lane routing, but retains the bank guard's eligibility.
#
# Escape hatches (set in the shell that LAUNCHED Claude Code; session-sticky):
#   IMPL_GUARD_OK=1       deliberate one-session carve-out
#   IMPL_GUARD_DISABLE=1  emergency kill switch
# Every use is warned and appended to IMPL_GUARD_LOG (default
# ~/.claude/lane-routing-guard/overrides.jsonl), best-effort.
#
# Test seams:
#   LANES_REGISTRY                 consumed by scripts/lanes/resolve.mjs
#   IMPL_GUARD_LOG                 override audit-log path
#   IMPL_GUARD_CACHE_PATH          statusline usage cache
#   IMPL_GUARD_CACHE_MAX_AGE_SECS  cache staleness bound (default 300)
#   IMPL_GUARD_HARD                bank refusal threshold (default 80)
#   IMPL_GUARD_WARN                bank advisory threshold (default 65)
#   IMPL_GUARD_WEEKLY_HARD         seven-day bank refusal threshold (default 100)
#   IMPL_GUARD_WEEKLY_WARN         seven-day bank advisory threshold (default 100)
# The four threshold overrides above are validated as positive numbers; a
# non-numeric, zero, or negative override is warned and replaced with its
# documented default rather than reaching the awk ratio math below as a
# divide-by-zero.
#   IMPL_GUARD_USAGE_STATUS_CMD    override the funded-bank probe command (tests stub it; default `bun scripts/lanes/usage-status.ts`)
#   IMPL_GUARD_USAGE_BUDGET_SECS   funded-bank probe wall-clock budget (default 4)
#   IMPL_GUARD_READINESS_CMD       override the lane-readiness probe command (tests stub it; default `node scripts/lanes/lane-readiness.mjs`)
#   IMPL_GUARD_READINESS_BUDGET_SECS  lane-readiness probe wall-clock budget (default 4)
#   IMPL_GUARD_ROUND_BUDGET_SECS   round-guard probe wall-clock budget (default 4)
#
# this hook is also the Agent-dispatch chokepoint for the
# reviewed-round guard (scripts/telegram/round-guard.ts) — the
# same predicate spawn-claudex.ts / spawn-common.ts already apply, now covering the
# in-process Agent-tool dispatch path those scripts never see. Unlike
# every other probe above, a payload cwd that IS given but whose round-guard
# probe cannot be evaluated (bun missing, script missing, probe crash/timeout)
# fails CLOSED, not open — see the comment at its call site.
#
# Exit codes: 0 allow; 2 refuse. Bash 3.2-compatible.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-implementor-dispatch.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

warn() { echo "guard-implementor-dispatch: $*" >&2; }

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

valid_threshold() {
    local value="$1" default="$2" name="$3" ok
    ok=$(awk -v v="$value" 'BEGIN{ print (v ~ /^[0-9]+(\.[0-9]+)?$/ && v+0 > 0) ? 1 : 0 }' 2>/dev/null)
    if [ "$ok" = "1" ]; then
        printf '%s' "$value"
    else
        warn "$name=$value is not a positive number — using default $default"
        printf '%s' "$default"
    fi
}

input=$(cat 2>/dev/null || true)

log_override() {
    local override="$1" log now session subagent model log_dir
    log="${IMPL_GUARD_LOG:-${HOME:-}/.claude/lane-routing-guard/overrides.jsonl}"
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf 'unknown')
    session=""
    subagent=""
    model=""
    log_dir=$(dirname "$log" 2>/dev/null || true)
    if [ -n "$log_dir" ]; then
        mkdir -p "$log_dir" 2>/dev/null || true
    fi
    if command -v jq >/dev/null 2>&1; then
        session=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)
        subagent=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type // empty' 2>/dev/null || true)
        model=$(printf '%s' "$input" | jq -r '.tool_input.model // empty' 2>/dev/null || true)
        jq -nc --arg ts "$now" --arg o "$override" --arg s "$session" --arg a "$subagent" --arg m "$model" \
            '{ts:$ts,override:$o,session:$s,subagent_type:$a,model:$m}' >> "$log" 2>/dev/null || true
    else
        printf '{"ts":"%s","override":"%s","session":"","subagent_type":"","model":""}\n' \
            "$now" "$override" >> "$log" 2>/dev/null || true
    fi
    warn "$override=1 — allowing by explicit session override; audit log: $log"
}

if [ "${IMPL_GUARD_OK:-0}" = "1" ]; then
    log_override IMPL_GUARD_OK
    exit 0
fi
if [ "${IMPL_GUARD_DISABLE:-0}" = "1" ]; then
    log_override IMPL_GUARD_DISABLE
    exit 0
fi

command -v jq >/dev/null 2>&1 || { warn "jq not on PATH — allowing (fail-open)"; exit 0; }
[ -n "$input" ] || exit 0

if ! tool=$(printf '%s' "$input" | jq -r '.tool_name | select(type == "string") // empty' 2>/dev/null); then
    warn "cannot parse hook input — allowing (fail-open)"
    exit 0
fi
[ "$tool" = "Agent" ] || exit 0

subagent_type=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type | select(type == "string") // empty' 2>/dev/null || true)
model=$(printf '%s' "$input" | jq -r '.tool_input.model | select(type == "string") // empty' 2>/dev/null || true)
text=$(printf '%s' "$input" | jq -r '[.tool_input.description, .tool_input.prompt] | map(select(type == "string")) | join("\n")' 2>/dev/null || true)
[ -n "$text" ] || exit 0

model_lc=$(printf '%s' "$model" | tr '[:upper:]' '[:lower:]')
case "$model_lc" in
    *haiku*) exit 0 ;;
esac

ro_judge_pinned() {
    local f t
    f="$(dirname "${BASH_SOURCE[0]}")/../../.claude/agents/$1.md"
    [ -f "$f" ] && [ -r "$f" ] || return 1
    t="$(awk 'NR == 1 { if ($0 != "---") exit; next } /^---$/ { exit } /^tools:/ { n++; t = $0 } END { if (n == 1) print t }' "$f")"
    [ "$t" = "tools: Read, Grep, Glob, Bash" ] || [ "$t" = "tools: Read, Grep, Glob, Bash, Write" ] \
        || [ "$t" = "tools: Read, Grep, Glob, Bash, Write, WebFetch, WebSearch" ] \
        || [ "$t" = "tools: Read, Bash" ] || [ "$t" = "tools: Read, Bash, Write" ] \
        || [ "$t" = "tools: Read, Bash, Write, WebFetch, WebSearch" ]
}
closure_pinned() {
    local f t
    f="$(dirname "${BASH_SOURCE[0]}")/../../.claude/agents/$1.md"
    [ -f "$f" ] && [ -r "$f" ] || return 1
    t="$(awk 'NR == 1 { if ($0 != "---") exit; next } /^---$/ { exit } /^tools:/ { n++; t = $0 } END { if (n == 1) print t }' "$f")"
    [ "$t" = "tools: $2" ]
}
lane_exempt=0
case "$subagent_type" in
    Explore|gemini-subagent|statusline-setup|himmel-ops:claudex-subagent|codex:codex-rescue)
        exit 0
        ;;
    judge-ro)
        ro_judge_pinned "$subagent_type" && exit 0
        ;;
    Plan)
        lane_exempt=1
        ;;
    closure-writer)
        closure_pinned closure-writer 'Read, Edit' && lane_exempt=1
        ;;
    closure-critic)
        closure_pinned closure-critic 'Read, Bash, Write' && lane_exempt=1
        ;;
esac

implementation=0
operational_context=0
research=0
followed_by_action=0
gate_action=0
read_only_declared=0
imperative_verb=0

# shellcheck disable=SC2016 # the backticks are literal regex, not expansions
data_stripped_text=$(printf '%s\n' "$text" | tr '[:upper:]' '[:lower:]' | awk '
    {
        s = $0; ind = match(s, /^ */) ? RLENGTH : 0; sub(/^ +/, "", s)
        c = substr(s, 1, 1); n = 0; rest = ""
        if (ind <= 3 && (c == "`" || c == "~")) {
            while (substr(s, n + 1, 1) == c) n++
            rest = substr(s, n + 1)
        } else c = ""
    }
    inf {
        if (c == fc && n >= fl && rest ~ /^[[:space:]]*$/) { inf = 0; buf = ""; next }
        buf = buf $0 "\n"; next
    }
    n >= 3 && !(c == "`" && index(rest, "`")) { inf = 1; fc = c; fl = n; buf = $0 "\n"; next }
    index($0, "``") { print; next }
    { gsub(/`[^`]*`/, " "); print }
    END { if (inf) printf "%s", buf }
')
implementation_text=$(printf '%s' "$data_stripped_text" | sed -E '
    s/how[[:space:]]+to[[:space:]]+(implement|fix|land)/ /g
    s/(apply|commit|push|land|merge|ship)[[:space:]]+(the[[:space:]]+|a[[:space:]]+)?fix/applyprotected/g
    s/((this|that|its|prior|previous|earlier|existing)[[:space:]]+|committed[[:space:]]+(a|the)[[:space:]]+|(a|an|the)[[:space:]]+)fix(ed)?/ /g
    s/(^|[^[:alnum:]_])fixed([^[:alnum:]_]|$)/\1 \2/g
    s/applyprotected/apply the fix/g
')
if grepq "$implementation_text" -Eq '(^|[^[:alnum:]_])(implement|fix|land)([^[:alnum:]_]|$)|apply (the |a )?(fix|change)|write (the )?(code|implementation)|make (the )?(change|changes|test(s)? pass)|address (the |all |every )?((coderabbit|cr|review(er)?) )?(comment(s)?|finding(s)?|feedback)|resolve (the |all |every )?((coderabbit|cr|review(er)?) )?(comment(s)?|finding(s)?|feedback)|git commit|commit (the |these )?changes|commit message|attestation trailer|platforms tested:|security reviewed:'; then
    implementation=1
fi

imperative_text=$(printf '%s' "$implementation_text" | sed -E 's/(^|[^[:alnum:]_])to[[:space:]]+(implement|fix|land|apply)/\1 /g')
if grepq "$imperative_text" -Eq '(^|[.!?;][[:space:]]*)((please|now|just|kindly|first|then)[[:space:]]+)*(implement|fix|land|apply)([^[:alnum:]_]|$)|(^|[^[:alnum:]_])(implement|fix|land|apply)[[:space:]]+(the|a|an|this|that|it|its)([^[:alnum:]_]|$)'; then
    imperative_verb=1
fi

if grepq "$text" -Eqi '(^|[^[:alnum:]_])(research|explore|investigate|analy[sz]e|review|audit|plan|design|locate|trace|explain|read-only)([^[:alnum:]_]|$)'; then
    research=1
fi
if grepq "$text" -Eqi '(^|[^[:alnum:]_])(then|and)([[:space:][:punct:]]+)(implement|fix|land|apply|edit|modify|commit)([^[:alnum:]_]|$)'; then
    gate_action=1
fi

if grepq "$text" -Eqi '(^|[^[:alnum:]_])(then|and)([[:space:][:punct:]]+)write([^[:alnum:]_]|$)'; then
    lower_text=$(printf '%s' "$text" | tr '[:upper:]' '[:lower:]')
    write_trigger=$(printf '%s' "$lower_text" | grep -Eo '(^|[^[:alnum:]_])(then|and)[[:space:][:punct:]]+write' | head -1)
    write_tail=${lower_text#*"$write_trigger"}
    if [ -n "$write_trigger" ] \
        && grepq "$write_tail" -Eq '^[[:space:]]+((a|an|the)[[:space:]]+)?(summary|report|findings|notes|answer|overview|write-up)([^[:alnum:]_]|$)' \
        && ! grepq "$write_tail" -Eq '/|\.[a-zA-Z][a-zA-Z0-9]*([^[:alnum:]]|$)|[[:space:]](to|into)[[:space:]]|(then|and)[[:space:][:punct:]]+(implement|fix|land|apply|edit|modify|commit|write)'; then
        :
    else
        gate_action=1
    fi
fi

if grepq "$text" -Eqi '(^|[^[:alnum:]_])(then|and)([[:space:][:punct:]]+)(implement|fix|land|apply|write|edit|modify|commit)([^[:alnum:]_]|$)'; then
    followed_by_action=1
fi
if grepq "$text" -Eqi '(\.claude[/\\]worktrees[/\\]|--worktree([=[:space:]]|$)|platforms tested:|security reviewed:|attestation trailer|git commit|commit (the |these )?changes)'; then
    operational_context=1
fi

if grepq "$text" -Eqi 'do[[:space:]]+not[[:space:]]+edit|analysis[[:space:]]+only|read[-[:space:]]+only[[:space:]]*([.,;:!]|$)|read[-[:space:]]+only[[:space:]]+(task|review|analysis|audit|brief|mode|dispatch|pass)|plan[[:space:]]+only|return[[:space:]]+[^.!?;]*((as[[:space:]]+text)|recommendation)|produce[[:space:]]+[^.!?;]*(plan|recommendation)'; then
    read_only_declared=1
fi

[ "$implementation" = "1" ] || [ "$operational_context" = "1" ] || [ "$gate_action" = "1" ] || exit 0
if [ "$research" = "1" ] && [ "$implementation" = "0" ] && [ "$followed_by_action" = "0" ] && [ "$operational_context" = "0" ]; then
    exit 0
fi

if [ "$read_only_declared" = "1" ] && [ "$imperative_verb" = "0" ] && [ "$followed_by_action" = "0" ] && [ "$operational_context" = "0" ]; then
    exit 0
fi

hook_dir=$(cd "$(dirname "$0")" && pwd)
repo_root="${CLAUDE_PROJECT_DIR:-}"
[ -n "$repo_root" ] || repo_root=$(cd "$hook_dir/../.." && pwd)

lane_runnable() {
    local id="$1" script="$2"
    if ! command -v bun >/dev/null 2>&1; then
        warn "lane '$id' is registry-available but bun is not on PATH — skipping it, not refusing toward it"
        return 1
    fi
    if [ ! -f "$script" ]; then
        warn "lane '$id' is registry-available but its dispatcher is missing ($script) — skipping it, not refusing toward it"
        return 1
    fi
    return 0
}

_run_bounded() {
    local budget_secs="$1" cmd="$2"
    local cap pid start rc
    cap=$(mktemp "${TMPDIR:-/tmp}/himmel-bank-status.XXXXXX" 2>/dev/null) || cap=""
    set -m
    bash -c "$cmd" >"${cap:-/dev/null}" 2>&1 &
    pid=$!
    set +m
    start=$SECONDS
    while [ $((SECONDS - start)) -lt "$budget_secs" ] && kill -0 "$pid" 2>/dev/null; do
        sleep 1
    done
    rc=0
    if kill -0 "$pid" 2>/dev/null; then
        kill -KILL -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        rc=124
    else
        wait "$pid" 2>/dev/null || rc=$?
    fi
    [ -n "$cap" ] && cat "$cap" 2>/dev/null
    [ -n "$cap" ] && rm -f "$cap"
    return "$rc"
}

lane_funded() {
    local id="$1" cmd budget out rc state lid lstate _detail
    budget="${IMPL_GUARD_USAGE_BUDGET_SECS:-4}"
    cmd="${IMPL_GUARD_USAGE_STATUS_CMD:-}"
    if [ -z "$cmd" ]; then
        if ! command -v bun >/dev/null 2>&1; then
            warn "lane '$id' bank-status probe needs bun, which is not on PATH — bank UNKNOWN; skipping it"
            return 1
        fi
        if [ ! -f "$repo_root/scripts/lanes/usage-status.ts" ]; then
            warn "lane '$id' bank-status probe is missing ($repo_root/scripts/lanes/usage-status.ts) — bank UNKNOWN; skipping it"
            return 1
        fi
        cmd="bun \"$repo_root/scripts/lanes/usage-status.ts\""
    fi
    rc=0
    out=$(_run_bounded "$budget" "$cmd") || rc=$?
    if [ "$rc" -ne 0 ]; then
        warn "lane '$id' bank-status probe did not finish cleanly (rc=$rc) — bank UNKNOWN; skipping it"
        return 1
    fi
    state=""
    while IFS=' ' read -r lid lstate _detail; do
        [ -n "$lid" ] || continue
        if [ "$lid" = "$id" ]; then
            state="$lstate"
            break
        fi
    done <<< "$out"
    case "$state" in
        spent)
            warn "lane '$id' is runnable but its bank is spent — skipping it, not refusing toward it"
            return 1
            ;;
        funded)
            return 0
            ;;
        unknown)
            warn "lane '$id' bank is UNKNOWN — skipping it; inspect /lanes for the missing required window"
            return 1
            ;;
        *)
            if [ -z "$state" ]; then
                warn "lane '$id' bank-status probe returned no '$id' line — bank UNKNOWN; skipping it"
            else
                warn "lane '$id' bank-status probe returned an unrecognised state ('$state') — bank UNKNOWN; skipping it"
            fi
            return 1
            ;;
    esac
}

lane_ready() {
    local id="$1" cmd budget out rc state lid lstate
    budget="${IMPL_GUARD_READINESS_BUDGET_SECS:-4}"
    if [ -n "${IMPL_GUARD_READINESS_CMD:-}" ]; then
        cmd="$IMPL_GUARD_READINESS_CMD"
    else
        if ! command -v node >/dev/null 2>&1; then
            warn "lane '$id' readiness probe needs node, which is not on PATH — treating it as ready (fail-open)"
            return 0
        fi
        if [ ! -f "$repo_root/scripts/lanes/lane-readiness.mjs" ]; then
            warn "lane '$id' readiness probe is missing ($repo_root/scripts/lanes/lane-readiness.mjs) — treating it as ready (fail-open)"
            return 0
        fi
        cmd="node \"$repo_root/scripts/lanes/lane-readiness.mjs\""
    fi
    rc=0
    out=$(_run_bounded "$budget" "$cmd") || rc=$?
    if [ "$rc" -ne 0 ]; then
        warn "lane '$id' readiness probe did not finish cleanly (rc=$rc) — treating it as ready (fail-open)"
        return 0
    fi
    state=""
    while IFS=' ' read -r lid lstate; do
        [ -n "$lid" ] || continue
        if [ "$lid" = "$id" ]; then
            state="$lstate"
            break
        fi
    done <<< "$out"
    case "$state" in
        down)
            warn "lane '$id' is runnable but its readiness gate is unmet (verify-return ledger) — skipping it, not refusing toward it"
            return 1
            ;;
        ready)
            return 0
            ;;
        *)
            if [ -z "$state" ]; then
                warn "lane '$id' readiness probe returned no '$id' line — treating it as ready (fail-open)"
            else
                warn "lane '$id' readiness probe returned an unrecognised state ('$state') — treating it as ready (fail-open)"
            fi
            return 0
            ;;
    esac
}

round_cwd=$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null || true)
if [ -n "$round_cwd" ]; then
    round_task_file=$(mktemp "${TMPDIR:-/tmp}/himmel-round-guard.XXXXXX" 2>/dev/null) || round_task_file=""
    round_task_path="$round_task_file"
    if [ -n "$round_task_file" ]; then
        printf '%s' "$text" > "$round_task_file" 2>/dev/null || round_task_file=""
    fi
    round_cmd=""
    if [ -n "$round_task_file" ]; then
        if command -v bun >/dev/null 2>&1 && [ -f "$repo_root/scripts/telegram/round-guard.ts" ]; then
            round_cmd="bun $(printf '%q' "$repo_root/scripts/telegram/round-guard.ts") check --cwd $(printf '%q' "$round_cwd") --task-file $(printf '%q' "$round_task_file")"
        fi
    fi
    if [ -z "$round_cmd" ]; then
        printf 'guard-implementor-dispatch: REFUSED (round guard): the reviewed-round predicate could not be evaluated for this implementor dispatch (bun missing, scripts/telegram/round-guard.ts missing, or a temp file could not be created; dispatch cwd: %s) — fix the environment and re-dispatch, or IMPL_GUARD_DISABLE=1 to bypass every check in this hook.\n' "$round_cwd" >&2
        [ -n "$round_task_path" ] && rm -f "$round_task_path" 2>/dev/null
        exit 2
    fi
    round_rc=0
    round_out=$(_run_bounded "${IMPL_GUARD_ROUND_BUDGET_SECS:-4}" "$round_cmd") || round_rc=$?
    rm -f "$round_task_path" 2>/dev/null
    case "$round_rc" in
        0)
            [ -n "$round_out" ] && warn "$round_out"
            ;;
        2)
            printf '%s\n' "$round_out" >&2
            exit 2
            ;;
        *)
            printf 'guard-implementor-dispatch: REFUSED (round guard): the reviewed-round predicate did not finish cleanly (rc=%s) for this implementor dispatch — failing CLOSED. Output: %s\n' "$round_rc" "$round_out" >&2
            exit 2
            ;;
    esac
fi

lane=""
reg_claudex=0
_wg_lane_steering=1
if [ -r "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh" ]; then
    # shellcheck source=../lib/workflow-guards.sh
    . "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh"
    if command -v workflow_guard_enabled >/dev/null 2>&1 && ! workflow_guard_enabled implementor_lane_steering; then _wg_lane_steering=0; fi
fi
if [ "$lane_exempt" != "1" ] && [ "$_wg_lane_steering" = "1" ]; then
    resolver="$repo_root/scripts/lanes/resolve.mjs"
    if ! command -v node >/dev/null 2>&1; then
        warn "node not on PATH — cannot resolve implementation lanes; continuing to bank guard"
    elif [ ! -f "$resolver" ]; then
        warn "lane resolver missing ($resolver) — continuing to bank guard"
    elif ! lanes=$(node "$resolver" --json 2>/dev/null); then
        warn "lane resolver failed — continuing to bank guard"
    elif ! printf '%s' "$lanes" | jq -e 'type == "array"' >/dev/null 2>&1; then
        warn "lane resolver returned invalid JSON — continuing to bank guard"
    else
        reg_claudex=$(printf '%s' "$lanes" | jq -r 'if any(.[]; .id == "claudex") then "1" else "0" end' 2>/dev/null || echo 0)
        if [ "$reg_claudex" = "1" ] && lane_runnable claudex "$repo_root/scripts/telegram/spawn-claudex.ts" && lane_ready claudex && lane_funded claudex; then
            lane="claudex"
        fi
    fi
fi

case "$lane" in
    claudex)
        replacement="bun scripts/telegram/spawn-claudex.ts '<prompt>' --name <slug> --timeout-mins <n> --effort high"
        ;;
    *)
        replacement=""
        ;;
esac

if [ -n "$replacement" ]; then
    printf 'guard-implementor-dispatch: refusing implementation-shaped Agent dispatch while %s is available; use: %s (read-only research/planning: dispatch with subagent_type: "Plan", lane-exempt; override: relaunch with IMPL_GUARD_OK=1)\n' "$lane" "$replacement" >&2
    exit 2
fi

subagent_in_set=0
case "$subagent_type" in
    general-purpose|claude|Plan|brief-drafter|edit-runner|closure-writer|closure-critic) subagent_in_set=1 ;;
esac
model_in_set=0
case "$model_lc" in
    sonnet|opus|fable|'') model_in_set=1 ;;
esac
eligible_deny=0
[ "$subagent_in_set" = "1" ] && [ "$model_in_set" = "1" ] && eligible_deny=1

shape="${subagent_type:-<no-subagent_type>}/${model:-<no-model>}"
CACHE_PATH="${IMPL_GUARD_CACHE_PATH:-/tmp/claude/statusline-usage-cache.json}"
MAX_AGE="${IMPL_GUARD_CACHE_MAX_AGE_SECS:-300}"
HARD="${IMPL_GUARD_HARD:-80}"
HARD=$(valid_threshold "$HARD" 80 IMPL_GUARD_HARD)
WARN_T="${IMPL_GUARD_WARN:-65}"
WARN_T=$(valid_threshold "$WARN_T" 65 IMPL_GUARD_WARN)
WEEKLY_HARD="${IMPL_GUARD_WEEKLY_HARD:-100}"
WEEKLY_HARD=$(valid_threshold "$WEEKLY_HARD" 100 IMPL_GUARD_WEEKLY_HARD)
WEEKLY_WARN="${IMPL_GUARD_WEEKLY_WARN:-100}"
WEEKLY_WARN=$(valid_threshold "$WEEKLY_WARN" 100 IMPL_GUARD_WEEKLY_WARN)

_py_lib="$hook_dir/../lib/py-armor.sh"
[ -f "$_py_lib" ] || _py_lib="${CLAUDE_PROJECT_DIR:-}/scripts/lib/py-armor.sh"
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
if ! . "$_py_lib" 2>/dev/null; then
    warn "cannot source py-armor.sh (tried $hook_dir/../lib and \$CLAUDE_PROJECT_DIR/scripts/lib) — cannot verify bank utilization for $shape; allowing"
    exit 0
fi

if [ ! -f "$CACHE_PATH" ]; then
    warn "usage cache not found ($CACHE_PATH) — cannot verify bank utilization for $shape; allowing"
    exit 0
fi

cache_mtime=$(py_armor_mtime "$CACHE_PATH")
case "$cache_mtime" in
    ''|*[!0-9]*)
        warn "cannot stat usage cache ($CACHE_PATH) — cannot verify bank utilization for $shape; allowing"
        exit 0
        ;;
esac
now=$(date +%s)
age=$(( now - cache_mtime ))
if [ "$age" -gt "$MAX_AGE" ]; then
    warn "usage cache stale (age ${age}s > ${MAX_AGE}s) — cannot verify bank utilization for $shape; allowing"
    exit 0
fi

_lift_lib="$hook_dir/../lib/usage-lift.sh"
# shellcheck source=../lib/usage-lift.sh
# shellcheck disable=SC1091
if { [ -r "$_lift_lib" ] && . "$_lift_lib"; } 2>/dev/null; then
    if usage_lift_valid "$CACHE_PATH"; then
        if [ -z "${IMPL_GUARD_WEEKLY_HARD:-}" ]; then WEEKLY_HARD=100; fi
        if [ "${USAGE_LIFT_STANDING:-false}" = true ] && [ -z "${IMPL_GUARD_HARD:-}" ]; then
            HARD=$(valid_threshold "${CADENCE_USAGE_MAX_PCT:-100}" 80 CADENCE_USAGE_MAX_PCT)
            if awk -v v="$HARD" 'BEGIN{ exit !(v+0 > 100) }'; then HARD=100; fi
        fi
    elif [ "${USAGE_LIFT_REASON:-unknown}" != missing ]; then
        warn "weekly budget override (usage lift) invalid (${USAGE_LIFT_REASON:-unknown}) — retaining default HARD thresholds unless explicitly overridden"
    fi
else
    warn "weekly budget override (usage lift) validator unreadable — retaining default HARD thresholds unless explicitly overridden"
fi

FIVE_USABLE=0
FIVE_RESETS_LIVE=0
FIVE_IS_HARD=0
FIVE_IS_WARN=0
FIVE_DISP=""
FIVE_REASON=""
five_util=$(jq -r '
    (.five_hour.utilization) as $u
    | if ($u == null) then "UNKNOWN"
      elif ($u | type) != "number" then "UNKNOWN"
      elif ($u < 0 or $u > 100) then "UNKNOWN"
      else ($u | tostring)
      end
' "$CACHE_PATH" 2>/dev/null)
[ -n "$five_util" ] || five_util="UNKNOWN"

if [ "$five_util" = "UNKNOWN" ]; then
    FIVE_REASON="5-hour bank utilization unusable (null / non-numeric / out-of-range) for $shape — 5-hour window does not contribute"
else
    five_resets_at=$(jq -r '
        (.five_hour.resets_at // empty) as $r
        | ($r | tostring) as $s
        | if ($s | test("^[0-9]+$")) then $s
          elif ($s | test("T")) then (try ($s | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601 | tostring) catch "")
          else "" end
    ' "$CACHE_PATH" 2>/dev/null)
    five_expired=0
    if [ -n "$five_resets_at" ]; then
        now_epoch=$(date +%s)
        if [ "$now_epoch" -ge "$five_resets_at" ] 2>/dev/null; then
            FIVE_REASON="usage cache five_hour window expired (resets_at $five_resets_at <= now $now_epoch) — bank has reset since this value; 5-hour window does not contribute"
            five_expired=1
        else
            FIVE_RESETS_LIVE=1
        fi
    fi
    if [ "$five_expired" != "1" ]; then
        FIVE_USABLE=1
        FIVE_IS_HARD=$(awk -v v="$five_util" -v t="$HARD" 'BEGIN{print (v>=t)?1:0}')
        FIVE_IS_WARN=$(awk -v v="$five_util" -v t="$WARN_T" 'BEGIN{print (v>=t)?1:0}')
        FIVE_DISP=$(awk -v v="$five_util" 'BEGIN{printf "%.0f", v}')
        if [ "$FIVE_IS_HARD" = "1" ] && [ "$eligible_deny" = "1" ] && [ "$FIVE_RESETS_LIVE" != "1" ]; then
            FIVE_IS_WARN=1
        fi
    fi
fi

SEVEN_USABLE=0
SEVEN_RESETS_LIVE=0
SEVEN_IS_HARD=0
SEVEN_IS_WARN=0
SEVEN_DISP=""
SEVEN_REASON=""
seven_util=$(jq -r '
    (.seven_day.utilization) as $u
    | if ($u == null) then "UNKNOWN"
      elif ($u | type) != "number" then "UNKNOWN"
      elif ($u < 0 or $u > 100) then "UNKNOWN"
      else ($u | tostring)
      end
' "$CACHE_PATH" 2>/dev/null)
[ -n "$seven_util" ] || seven_util="UNKNOWN"

if [ "$seven_util" = "UNKNOWN" ]; then
    SEVEN_REASON="7-day bank utilization unusable (null / non-numeric / out-of-range, or absent) for $shape — 7-day window does not contribute"
else
    seven_resets_at=$(jq -r '
        (.seven_day.resets_at // empty) as $r
        | ($r | tostring) as $s
        | if ($s | test("^[0-9]+$")) then $s
          elif ($s | test("T")) then (try ($s | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601 | tostring) catch "")
          else "" end
    ' "$CACHE_PATH" 2>/dev/null)
    seven_expired=0
    if [ -n "$seven_resets_at" ]; then
        now_epoch=$(date +%s)
        if [ "$now_epoch" -ge "$seven_resets_at" ] 2>/dev/null; then
            SEVEN_REASON="usage cache seven_day window expired (resets_at $seven_resets_at <= now $now_epoch) — bank has reset since this value; 7-day window does not contribute"
            seven_expired=1
        else
            SEVEN_RESETS_LIVE=1
        fi
    fi
    if [ "$seven_expired" != "1" ]; then
        SEVEN_USABLE=1
        SEVEN_IS_HARD=$(awk -v v="$seven_util" -v t="$WEEKLY_HARD" 'BEGIN{print (v>=t)?1:0}')
        SEVEN_IS_WARN=$(awk -v v="$seven_util" -v t="$WEEKLY_WARN" 'BEGIN{print (v>=t)?1:0}')
        SEVEN_DISP=$(awk -v v="$seven_util" 'BEGIN{printf "%.0f", v}')
        if [ "$SEVEN_IS_HARD" = "1" ] && [ "$eligible_deny" = "1" ] && [ "$SEVEN_RESETS_LIVE" != "1" ]; then
            SEVEN_IS_WARN=1
        fi
    fi
fi

if [ "$FIVE_USABLE" != "1" ] && [ "$SEVEN_USABLE" != "1" ]; then
    [ -n "$FIVE_REASON" ] && warn "$FIVE_REASON"
    [ -n "$SEVEN_REASON" ] && warn "$SEVEN_REASON"
    warn "neither the 5-hour nor the 7-day bank window is usable — cannot verify bank utilization for $shape; allowing"
    exit 0
fi

hard_window=""
if [ "$eligible_deny" = "1" ]; then
    if [ "$FIVE_IS_HARD" = "1" ] && [ "$FIVE_RESETS_LIVE" = "1" ]; then
        hard_window="five_hour"
    fi
    if [ "$SEVEN_IS_HARD" = "1" ] && [ "$SEVEN_RESETS_LIVE" = "1" ]; then
        if [ -z "$hard_window" ]; then
            hard_window="seven_day"
        else
            hard_window=$(awk -v fu="$five_util" -v fh="$HARD" -v su="$seven_util" -v sh="$WEEKLY_HARD" \
                'BEGIN{ print ((su/sh) > (fu/fh)) ? "seven_day" : "five_hour" }')
        fi
    fi
fi

if [ -n "$hard_window" ]; then
    if [ "$hard_window" = "seven_day" ]; then
        win_label="7-day"; win_disp="$SEVEN_DISP"; win_thresh="$WEEKLY_HARD"
    else
        win_label="5-hour"; win_disp="$FIVE_DISP"; win_thresh="$HARD"
    fi
    cat >&2 <<EOF
guard-implementor-dispatch: ${win_label} bank at ${win_disp}% (>= HARD ${win_thresh}%) —
refusing this implementor-shaped Agent dispatch ($shape, impl-shaped prompt
detected).

At this utilization, route implementation / CR-fix work through a cheaper
lane instead of burning the scarce Sonnet/Opus/Fable weekly quota:

    codex:codex-rescue — Codex lane
    /lanes             — live lane inventory for this machine

Deliberate override: relaunch with IMPL_GUARD_OK=1 in the launching shell.
EOF
    exit 2
fi

warn_window=""
if [ "$FIVE_IS_WARN" = "1" ]; then
    warn_window="five_hour"
fi
if [ "$SEVEN_IS_WARN" = "1" ]; then
    if [ -z "$warn_window" ]; then
        warn_window="seven_day"
    else
        warn_window=$(awk -v fu="$five_util" -v fw="$WARN_T" -v su="$seven_util" -v sw="$WEEKLY_WARN" \
            'BEGIN{ print ((su/sw) > (fu/fw)) ? "seven_day" : "five_hour" }')
    fi
fi

if [ -n "$warn_window" ]; then
    if [ "$warn_window" = "seven_day" ]; then
        win_label="7-day"; win_disp="$SEVEN_DISP"; win_thresh="$WEEKLY_WARN"
    else
        win_label="5-hour"; win_disp="$FIVE_DISP"; win_thresh="$WARN_T"
    fi
    reason=$(printf '%s' "guard-implementor-dispatch: ${win_label} bank at ${win_disp}% (>= WARN ${win_thresh}%) — this $shape implementor dispatch is costly; consider codex:codex-rescue or /lanes instead. (IMPL_GUARD_OK=1 to silence)" | jq -Rs . 2>/dev/null) \
        || reason='"guard-implementor-dispatch: costly implementor dispatch — consider a cheaper lane"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":%s}}\n' "$reason"
fi

exit 0
