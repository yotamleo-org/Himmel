#!/usr/bin/env bash
# scripts/hermes/invoke.sh — single chokepoint for shelling out to hermes-agent.
#
# All himmel entrypoints that need a hermes one-shot funnel through here so
# interpreter/model/toolset resolution lives in one place. Story 1 of the hermes critic pipeline.
#
# Why a prompt FILE (not stdin): hermes one-shot runs hung in the spike when
# stdin was consumed/closed.
# The prompt travels via a temp file read inside the python snippet.
#
# Toolsets: DEFAULT `todo` — hermes -z sets HERMES_YOLO_MODE=1 (auto-approves
# every tool call), so an unconstrained one-shot may execute terminal/browser
# tools with no human in the loop. `todo` is the minimal harmless built-in
# bundle (no fs / terminal / network). Callers that genuinely want tools must
# opt in via --toolsets.
#
# Auth: defers ENTIRELY to hermes (its own .env + config.yaml provider chain).
# No pre-flight credential check here.
#
# No retries. Exits with hermes' return code, UNLESS the watchdog below fires.
#
# Egress gate: before hermes is spawned, a --prompt-file under the
# handover root / luna vault / a .salus tree is checked against the egress
# matrix (scripts/hermes/egress-gate.sh -> scripts/guardrails/egress-matrix-eval.mjs)
# and REFUSED with rc 4 when the --provider is de-listed or unresolvable. Such a
# prompt needs an explicit --provider. Public-code prompts are not gated.
#
# Watchdog + deny-escalation: a parity_guard pre_tool_call DENY
# is not terminal to hermes — hermes' tool_executor.py feeds the block back to
# the model as an ordinary tool result and the agent may retry the same/an
# adjacent action; run_agent.py's max_iterations defaults to sys.maxsize, so an
# unattended run whose every tool call is denied can spin indefinitely, burning
# the bank silently. This chokepoint now bounds every one-shot two ways,
# mirroring dispatch-codex-exec.sh's watchdog:
#   1. a hard wall-clock timebox (HERMES_INVOKE_TIMEOUT, default 1800s — the
#      hermes-oneshot lane's own timeoutSeconds in scripts/lanes/lanes.json);
#   2. a poll for the deny-escalation marker parity_guard.py writes after N
#      identical (same tool + args hash) denies in a row
#      (PARITY_GUARD_DENY_ESCALATE_N, default 3) — the state directory is
#      created here and handed down via PARITY_GUARD_STATE_DIR so the guard
#      subprocess (a child of the hermes process this launches) can reach it.
# Either condition kills the hermes process TREE (scripts/lib/proc-tree.sh)
# and exits loudly: 124 for a wall-clock timeout (same code GNU `timeout` and
# the codex watchdog use), 125 for a deny-escalation abort. Start/end rows
# land in ~/.himmel/flow-runs.jsonl (scripts/lib/flow-run-ledger.sh),
# outcome complete|error|timeout|denied|truncated (the last added by the
# iteration-budget scan below).
#
# Iteration-budget truncation: separately from the watchdog,
# hermes' OWN turn loop can exhaust its "agent.max_turns" iteration budget
# (one API call per iteration; default 500, himmel_agent profile ships 150)
# and still exit 0 — the CLI prints "⚠ Iteration budget reached (N/max) —
# response may be incomplete" to stdout and calls it done. This chokepoint
# scans the captured hermes output for that banner and overrides rc to 126
# (outcome "truncated" in the ledger) so a truncated run can never read as a
# clean rc=0 pass. Knob: agent.max_turns in the profile config.yaml (or the
# legacy root-level max_turns / HERMES_MAX_ITERATIONS env var) — no invoke.sh
# flag for it.
#
# Usage:
#   invoke.sh "PONG"                                   # positional prompt
#   echo "hi" | invoke.sh -                            # read prompt from stdin
#   invoke.sh --model nvidia/nemotron-3-nano-30b-a3b "review this"
#   invoke.sh --prompt-file /tmp/big-pack.txt          # large prompt via file
#   invoke.sh --toolsets coding "do work with tools"
#   invoke.sh --log /tmp/run.log "PONG"
#
# Environment (see also the per-flag Usage section below):
#   HERMES_INVOKE_TIMEOUT       Watchdog wall-clock budget in seconds
#                                (default 1800; ceiling 86400).
#   PARITY_GUARD_DENY_ESCALATE_N  Identical-deny count that aborts the run
#                                (default 3; read by parity_guard.py, inherited
#                                by the hermes subprocess this launches).
#   HIMMEL_FLOW_RUNS_LEDGER     Ledger path override (tests).
#
# Bash 3.2 safe (macOS).
set -uo pipefail

usage() {
    cat >&2 <<'EOF'
Usage: invoke.sh [--model <name>] [--profile <name>] [--toolsets <list>]
                 [--prompt-file <path>] [--log <path>] [<prompt>|-]

  <prompt>           Prompt text. If `-` or omitted (and no --prompt-file),
                     read from stdin.
  --model <name>     Model override (hermes -m). Default: hermes config default.
  --provider <name>  Provider override (hermes --provider). Needed when the
                     model id is newer than hermes' internal catalog — without
                     it hermes silently routes unknown ids to its DEFAULT
                     provider (observed: an OpenRouter :free id routed to
                     codex instead of OpenRouter). Omit to keep hermes' own routing.
  --profile <name>   Run under this hermes profile (hermes -p), i.e. its SOUL +
                     config (e.g. himmel_agent = senior main-tier reviewer). Fail-
                     open: if the profile does not exist, warn and use the default
                     profile rather than error (hermes itself exits 1 on a missing
                     profile, which must never break a CR one-shot).
  --resolve-profile  Print the profile a launch with this --profile would pass
                     (its name, or `default` when absent) and exit 0; no call.
  --reasoning <lvl>  Reasoning effort for this run (hermes --reasoning): none,
                     minimal, low, medium, high, xhigh, max or ultra. Without
                     it the effort falls to the hermes profile's own setting,
                     which changes whenever that profile is edited.
  --toolsets <list>  Comma-separated hermes toolsets. Default: todo (minimal,
                     harmless — hermes one-shot auto-approves tool calls).
  --prompt-file <p>  Read the prompt from this file (large packs / diffs).
  --log <path>       Tee stdout + stderr to this log file.
  --receipt-file <p> Write a launch record to this file: before hermes starts,
                     the hermes version and the model, provider, effort and
                     profile put on its command line; after it returns, what
                     hermes reported about the run and its token counts.

Environment:
  HERMES_PY          Override the python interpreter used to run hermes
                     (default: the interpreter named by the PM-managed launcher's
                     `--print-runtime-command`, else hermes-agent/venv python;
                     tests inject a stub through this).
EOF
}

_resolve_profile_home() {
    _hh="${HERMES_HOME:-}"
    if [ -z "$_hh" ]; then
        if [ -n "${LOCALAPPDATA:-}" ]; then _hh="$LOCALAPPDATA/hermes"
        elif [ -d "$HOME/.hermes" ]; then _hh="$HOME/.hermes"
        else _hh="$HOME/.local/share/hermes"; fi
    fi
}

model=""
provider=""
profile=""
resolve_profile=0
reasoning=""
toolsets="todo"
prompt_file=""
log=""
receipt_file=""
prompt=""
prompt_set=0

while [ $# -gt 0 ]; do
    case "$1" in
        --model)
            [ $# -ge 2 ] || { echo "invoke.sh: --model requires a value" >&2; exit 2; }
            model="$2"; shift 2 ;;
        --provider)
            [ $# -ge 2 ] || { echo "invoke.sh: --provider requires a value" >&2; exit 2; }
            provider="$2"; shift 2 ;;
        --profile)
            [ $# -ge 2 ] || { echo "invoke.sh: --profile requires a value" >&2; exit 2; }
            profile="$2"; shift 2 ;;
        --resolve-profile)
            resolve_profile=1; shift ;;
        --reasoning)
            [ $# -ge 2 ] || { echo "invoke.sh: --reasoning requires a value" >&2; exit 2; }
            case "$2" in
                none|minimal|low|medium|high|xhigh|max|ultra) reasoning="$2" ;;
                *) echo "invoke.sh: --reasoning '$2' is not one of none|minimal|low|medium|high|xhigh|max|ultra" >&2; exit 2 ;;
            esac
            shift 2 ;;
        --toolsets)
            [ $# -ge 2 ] || { echo "invoke.sh: --toolsets requires a value" >&2; exit 2; }
            toolsets="$2"; shift 2 ;;
        --prompt-file)
            [ $# -ge 2 ] || { echo "invoke.sh: --prompt-file requires a value" >&2; exit 2; }
            prompt_file="$2"; shift 2 ;;
        --log)
            [ $# -ge 2 ] || { echo "invoke.sh: --log requires a value" >&2; exit 2; }
            log="$2"; shift 2 ;;
        --receipt-file)
            [ $# -ge 2 ] || { echo "invoke.sh: --receipt-file requires a value" >&2; exit 2; }
            receipt_file="$2"; shift 2 ;;
        -h|--help)
            usage; exit 0 ;;
        -)
            prompt_set=0; shift ;;
        --)
            shift
            if [ $# -gt 0 ]; then prompt="$1"; prompt_set=1; shift; fi
            break ;;
        -*)
            echo "invoke.sh: unknown flag: $1" >&2; usage; exit 2 ;;
        *)
            prompt="$1"; prompt_set=1; shift ;;
    esac
done

if [ "$resolve_profile" -eq 1 ]; then
    _passed="default"
    if [ -n "$profile" ]; then
        _resolve_profile_home
        if [ "$profile" = "default" ] || [ -d "$_hh/profiles/$profile" ]; then _passed="$profile"; fi
    fi
    printf '%s\n' "$_passed"
    exit 0
fi

tmp_prompt=""
snapdir=""
snapshot=""
watch_pid=""
timeout_flag=""
state_dir=""
scratch_log=""
usage_tmp=""
# shellcheck disable=SC2317,SC2329  # invoked indirectly via the EXIT trap (SC2329 = the renamed "function never invoked" check)
cleanup() {
    [ -n "$tmp_prompt" ] && rm -f "$tmp_prompt"
    [ -n "$usage_tmp" ] && rm -f "$usage_tmp"
    [ -n "$snapdir" ] && rm -rf "$snapdir"
    if [ -n "$watch_pid" ]; then
        kill -TERM -"$watch_pid" 2>/dev/null || kill -TERM "$watch_pid" 2>/dev/null
        wait "$watch_pid" 2>/dev/null
    fi
    [ -n "$timeout_flag" ] && rm -f "$timeout_flag" 2>/dev/null
    [ -n "$state_dir" ] && rm -rf "$state_dir" 2>/dev/null
    [ -n "$scratch_log" ] && rm -f "$scratch_log" 2>/dev/null
}
trap cleanup EXIT

if [ -n "$prompt_file" ]; then
    [ -f "$prompt_file" ] || { echo "invoke.sh: prompt file not found: $prompt_file" >&2; exit 2; }
    [ -s "$prompt_file" ] || { echo "invoke.sh: prompt file is empty: $prompt_file" >&2; exit 2; }
else
    if [ "$prompt_set" -eq 0 ]; then
        prompt="$(cat)"
    fi
    if [ -z "$prompt" ]; then
        echo "invoke.sh: empty prompt (none given and stdin was empty)" >&2
        exit 2
    fi
    tmp_prompt="$(mktemp "${TMPDIR:-/tmp}/hermes-prompt.XXXXXX")"
    printf '%s' "$prompt" > "$tmp_prompt"
    prompt_file="$tmp_prompt"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gate_out="$(bash "$SCRIPT_DIR/egress-gate.sh" --prompt-file "$prompt_file" --snapshot ${provider:+--provider "$provider"} ${model:+--model "$model"})" || exit 4
case "$gate_out" in */hermes-snapshot.*) ;; *) gate_out="" ;; esac
if [ -z "$gate_out" ] || [ ! -d "$gate_out" ] || [ -L "$gate_out" ]; then
    echo "invoke.sh: the egress gate returned no usable prompt snapshot — refusing to dispatch a prompt path that can change after the gate" >&2
    exit 4
fi
snapdir="$gate_out"
snapshot="$snapdir/prompt"
[ -s "$snapshot" ] || { echo "invoke.sh: prompt file is empty: $prompt_file" >&2; exit 2; }
prompt_file="$snapshot"

# shellcheck source=../lib/resolve-hermes-py.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/resolve-hermes-py.sh"
py="$(resolve_hermes_py)" || py=""
if [ -z "$py" ]; then
    echo "invoke.sh: hermes interpreter not found (set HERMES_PY or install hermes)" >&2
    exit 3
fi
hermes_src="$(_hermes_src_dir)"

# shellcheck source=../lib/flow-run-ledger.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/flow-run-ledger.sh"
# shellcheck source=../lib/proc-tree.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/proc-tree.sh"

invoke_timeout="${HERMES_INVOKE_TIMEOUT:-1800}"
case "$invoke_timeout" in
    ''|*[!0-9]*|0) echo "invoke.sh: HERMES_INVOKE_TIMEOUT must be a positive integer number of seconds, got '$invoke_timeout'" >&2; exit 2 ;;
esac
if [ "${#invoke_timeout}" -gt 6 ] || [ "$invoke_timeout" -gt 86400 ]; then
    echo "invoke.sh: HERMES_INVOKE_TIMEOUT=$invoke_timeout exceeds the 86400s (1 day) ceiling — refusing" >&2
    exit 2
fi

# shellcheck source=../lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh"
state_dir="$(tmpdir 2>/dev/null)" || state_dir=""
abort_marker=""
if [ -n "$state_dir" ]; then
    export PARITY_GUARD_STATE_DIR="$state_dir"
    abort_marker="$state_dir/abort"
else
    unset PARITY_GUARD_STATE_DIR
fi

timeout_flag="$(mktemp "${TMPDIR:-/tmp}/hermes-watchdog.XXXXXX" 2>/dev/null)" || timeout_flag=""
if [ -z "$timeout_flag" ]; then
    echo "invoke.sh: cannot create the watchdog flag file (mktemp failed; TMPDIR=${TMPDIR:-<unset>}) — refusing to run hermes with an unreadable watchdog verdict" >&2
    exit 2
fi

capture_log="$log"
if [ -z "$capture_log" ]; then
    scratch_log="$(mktemp "${TMPDIR:-/tmp}/hermes-invoke-cap.XXXXXX" 2>/dev/null)" || scratch_log=""
    capture_log="$scratch_log"
fi
if [ -z "$capture_log" ] || ! : > "$capture_log" 2>/dev/null; then
    echo "invoke.sh: cannot write a capture file for the iteration-budget scan ('${capture_log:-<mktemp failed>}'; TMPDIR=${TMPDIR:-<unset>}) — refusing to run hermes with an unobservable truncation verdict" >&2
    exit 2
fi

pf_native="$prompt_file"
if command -v cygpath >/dev/null 2>&1; then
    pf_native="$(cygpath -w "$prompt_file")"
fi

profile_arg=""
if [ -n "$profile" ]; then
    _resolve_profile_home
    if [ "$profile" = "default" ] || [ -d "$_hh/profiles/$profile" ]; then
        profile_arg="$profile"
    else
        echo "invoke.sh: hermes profile '$profile' not found under $_hh/profiles — using default profile" >&2
    fi
fi

write_receipt() {
    HERMES_RECEIPT_STEP="$1" HERMES_RECEIPT_FILE="$receipt_file" HERMES_RECEIPT_USAGE="$usage_tmp" \
    HERMES_ONESHOT_MODEL="$model" HERMES_ONESHOT_PROVIDER="$provider" HERMES_ONESHOT_PROFILE="$profile_arg" HERMES_ONESHOT_REASONING="$reasoning" HIMMEL_HERMES_SRC="$hermes_src" \
    "$py" -I -c '
import importlib.util, json, os, subprocess, sys
env = os.environ
path = env["HERMES_RECEIPT_FILE"]

def tool_version():
    src = env.get("HIMMEL_HERMES_SRC", "")
    if src and importlib.util.find_spec("hermes_cli") is None and os.path.isdir(os.path.join(src, "hermes_cli")):
        sys.path.insert(0, src)
    try:
        import hermes_bootstrap
    except ImportError:
        pass
    try:
        import hermes_cli
        version = getattr(hermes_cli, "__version__", None)
        root = os.path.dirname(os.path.dirname(os.path.abspath(hermes_cli.__file__)))
    except Exception:
        return None
    if not isinstance(version, str) or not version:
        return None
    if os.path.exists(os.path.join(root, ".git")):
        clean = {k: v for k, v in env.items() if not k.startswith("GIT_")}
        try:
            commit = subprocess.run(["git", "-C", root, "rev-parse", "--verify", "HEAD"], env=clean, capture_output=True, text=True, timeout=10).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            commit = ""
        if commit:
            return "%s (%s)" % (version, commit)
    return version

def word(value):
    return value if isinstance(value, str) and value else None

def count(value):
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) else None

if env["HERMES_RECEIPT_STEP"] == "begin":
    record = {"v": 1, "tool_version": tool_version(), "tool_version_source": "checkout", "passed": {
        "model": word(env.get("HERMES_ONESHOT_MODEL")), "provider": word(env.get("HERMES_ONESHOT_PROVIDER")),
        "effort": word(env.get("HERMES_ONESHOT_REASONING")), "profile": env.get("HERMES_ONESHOT_PROFILE") or "default"}}
else:
    with open(path, encoding="utf-8") as fh:
        record = json.load(fh)
    report = None
    try:
        with open(env["HERMES_RECEIPT_USAGE"], encoding="utf-8") as fh:
            report = json.load(fh)
    except (OSError, ValueError):
        pass
    if not isinstance(report, dict):
        report = None
    got = report or {}
    record["spawned"] = True
    record["reported"] = {"model": word(got.get("model")), "provider": word(got.get("provider")), "effort": None,
                          "model_usage_keys": None, "session_id": word(got.get("session_id"))}
    with_aux = got.get("total_including_auxiliary")
    record["usage"] = None if report is None else {
        "input_tokens": count(got.get("input_tokens")), "output_tokens": count(got.get("output_tokens")),
        "reasoning_tokens": count(got.get("reasoning_tokens")), "cache_read_tokens": count(got.get("cache_read_tokens")),
        "total_tokens": count(got.get("total_tokens")),
        "total_including_auxiliary": count(with_aux.get("total_tokens")) if isinstance(with_aux, dict) else None,
        "cost_usd": count(got.get("estimated_cost_usd")), "cost_status": word(got.get("cost_status"))}
with open(path + ".tmp", "w", encoding="utf-8") as fh:
    json.dump(record, fh)
    fh.write("\n")
os.replace(path + ".tmp", path)
' >/dev/null 2>&1
}
if [ -n "$receipt_file" ]; then
    usage_tmp="$(mktemp -t hermes-usage.XXXXXX 2>/dev/null)" || usage_tmp=""
    if ! write_receipt begin; then
        rm -f "$receipt_file.tmp" 2>/dev/null
        echo "invoke.sh: cannot write $receipt_file" >&2
        exit 2
    fi
fi

run_hermes() {
    HERMES_ONESHOT_USAGE_FILE="$usage_tmp" HERMES_PROMPT_FILE="$pf_native" HERMES_ONESHOT_MODEL="$model" HERMES_ONESHOT_PROVIDER="$provider" HERMES_ONESHOT_PROFILE="$profile_arg" HERMES_ONESHOT_TOOLSETS="$toolsets" HERMES_ONESHOT_REASONING="$reasoning" HIMMEL_HERMES_SRC="$hermes_src" \
    "$py" -I -c '
import os, sys, io
with io.open(os.environ["HERMES_PROMPT_FILE"], encoding="utf-8") as fh:
    prompt = fh.read()
import importlib.util
src = os.environ.get("HIMMEL_HERMES_SRC", "")
if src and importlib.util.find_spec("hermes_cli") is None and os.path.isdir(os.path.join(src, "hermes_cli")):
    sys.path.insert(0, src)
try:
    import hermes_bootstrap
    from hermes_constants import get_default_hermes_root
    os.environ["HERMES_HOME"] = os.environ.get("HERMES_HOME") or str(get_default_hermes_root())
except ImportError:
    pass
spec = importlib.util.find_spec("hermes_cli")
entry = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(spec.origin))), "hermes") if spec and spec.origin else ""
argv = [entry if os.path.isfile(entry) else "hermes", "--cli"]
model = os.environ.get("HERMES_ONESHOT_MODEL", "")
provider = os.environ.get("HERMES_ONESHOT_PROVIDER", "")
profile = os.environ.get("HERMES_ONESHOT_PROFILE", "")
toolsets = os.environ.get("HERMES_ONESHOT_TOOLSETS", "")
reasoning = os.environ.get("HERMES_ONESHOT_REASONING", "")
if profile:
    argv += ["-p", profile]
if model:
    argv += ["-m", model]
if provider:
    argv += ["--provider", provider]
if reasoning:
    argv += ["--reasoning", reasoning]
if toolsets:
    argv += ["-t", toolsets]
usage_file = os.environ.get("HERMES_ONESHOT_USAGE_FILE", "")
if usage_file:
    argv += ["--usage-file", usage_file]
argv += ["-z", prompt]
sys.argv = argv
from hermes_cli.main import main
main()
'
}

alibaba_quota_piggyback() {
    [ -n "$model" ] || return 0
    case "$model" in
        [Qq][Ww][Ee][Nn]*) : ;;
        *) return 0 ;;
    esac
    command -v bun >/dev/null 2>&1 || return 0
    local runner="$SCRIPT_DIR/../telegram/alibaba-probe-once.ts"
    [ -f "$runner" ] || return 0
    ( bun "$runner" >/dev/null 2>&1 || true ) &
    disown 2>/dev/null || true
}

started_at="$(date +%s)"
run_id="hermes-invoke-${started_at}-$$"
flow_run_append "$(flow_run_row_start "hermes-invoke" "$run_id" "" "$(hostname 2>/dev/null || echo unknown)" "hermes-invoke" "${model:-default}" "$PWD" "${log:-}" "$$")"

set -m
if [ -n "$capture_log" ]; then
    run_hermes > >(tee "$capture_log") 2>&1 &
else
    run_hermes &
fi
hermes_pid=$!
( while :; do
    proc_tree_process_alive "$hermes_pid"
    [ "$?" -eq 1 ] && exit 0
    if [ -n "$abort_marker" ] && [ -e "$abort_marker" ]; then
        printf 'denied' > "$timeout_flag"
        proc_tree_terminate "$hermes_pid" >&2
        exit 0
    fi
    now="$(date +%s)"
    if [ $((now - started_at)) -ge "$invoke_timeout" ]; then
        printf 'timeout' > "$timeout_flag"
        proc_tree_terminate "$hermes_pid" >&2
        exit 0
    fi
    sleep 1
done ) &
watch_pid=$!
set +m

wait "$hermes_pid"
rc=$?

if [ -s "$timeout_flag" ]; then
    wait "$watch_pid" 2>/dev/null
else
    kill -TERM -"$watch_pid" 2>/dev/null || kill -TERM "$watch_pid" 2>/dev/null
    wait "$watch_pid" 2>/dev/null
fi
watch_pid=""

wait 2>/dev/null

if [ -n "$receipt_file" ]; then
    if ! write_receipt "done"; then
        rm -f "$receipt_file.tmp" 2>/dev/null
        echo "invoke.sh: cannot write $receipt_file" >&2
    fi
fi

flag_reason="$(cat "$timeout_flag" 2>/dev/null || true)"
case "$flag_reason" in
    timeout)
        rc=124
        echo "invoke.sh: TIMEOUT after ${invoke_timeout}s — killed hermes process tree (raise the budget with HERMES_INVOKE_TIMEOUT)" >&2
        flow_run_append "$(flow_run_row_end "hermes-invoke" "$run_id" "" 124 timeout 1 "")"
        ;;
    denied)
        deny_reason="$(cat "$abort_marker" 2>/dev/null || true)"
        rc=125
        echo "invoke.sh: ABORTED — parity_guard denied the same tool call repeatedly (${deny_reason:-no reason captured}); killed hermes process tree" >&2
        flow_run_append "$(flow_run_row_end "hermes-invoke" "$run_id" "" 125 denied 1 "$deny_reason")"
        ;;
    *)
        budget_line=""
        if [ -n "$capture_log" ] && [ -f "$capture_log" ]; then
            budget_line="$(tail -n 20 "$capture_log" 2>/dev/null | grep -Eo 'Iteration budget (reached|exhausted) \([0-9]+/[0-9]+\) — (response may be incomplete|asking model to summarise|requesting summary\.\.\.)' | tail -1)"
        fi
        if [ -n "$budget_line" ]; then
            rc=126
            echo "invoke.sh: TRUNCATED — hermes hit its iteration budget (${budget_line}) — the response may be incomplete (knob: agent.max_turns in the profile config.yaml, or HERMES_MAX_ITERATIONS)" >&2
            flow_run_append "$(flow_run_row_end "hermes-invoke" "$run_id" "" 126 truncated 1 "$budget_line")"
        else
            outcome=complete
            if [ "$rc" -ne 0 ]; then
                outcome=error
                fail_tail=""
                if [ -n "$capture_log" ] && [ -f "$capture_log" ]; then
                    fail_tail="$(tail -n 20 "$capture_log" 2>/dev/null | tr -d '\r')"
                fi
                echo "invoke.sh: hermes exited $rc (model=${model:-<hermes default>} provider=${provider:-<hermes default>}) — output tail: ${fail_tail:-<no output captured>}" >&2
            fi
            flow_run_append "$(flow_run_row_end "hermes-invoke" "$run_id" "" "$rc" "$outcome" 1 "")"
        fi
        ;;
esac

alibaba_quota_piggyback
exit "$rc"
