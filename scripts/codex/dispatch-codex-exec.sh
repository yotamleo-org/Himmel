#!/usr/bin/env bash
# billed-exempt: the codex lane launcher; a chief or worker dispatches it as the billed act
# scripts/codex/dispatch-codex-exec.sh — the codex-exec lane's dispatch chokepoint.
# Exit: 0 ok, 1 worktree vanished, 2 usage/refusal/probe/setup, 4 lock, 96 seam guard, 124 timeout or too little budget, 127 no codex, or codex/relay/signal rc.
set -uo pipefail

case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "dispatch-codex-exec.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/codex/dispatch-codex-exec.sh || exit 96

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
dispatch-codex-exec.sh — the codex-exec lane's dispatch chokepoint.

Usage:
  dispatch-codex-exec.sh --worktree <path> [--shared-branch <branch>] [--stdin-brief] [codex exec args...]
  dispatch-codex-exec.sh --review-scratch <empty-dir> [--stdin-brief] [codex exec args...]
  dispatch-codex-exec.sh --bot-limits <limits.json> [--stdin-brief] [codex exec args...]
  dispatch-codex-exec.sh -h | --help

Modes and options (leading wrapper flags must appear in the order shown):
  --worktree <path>            Existing git worktree under .claude/worktrees/.
                               Its .codex/hooks.json and .codex/hook-chains.conf
                               must match the primary checkout's. One from
                               before the chain list is accepted as it is: the
                               primary's checks run there. The primary's hooks
                               must be trusted in
                               $CODEX_HOME/config.toml, else it refuses.
  --review-scratch <empty-dir> Empty directory for confined read-only review
                               mode (himmel-review sandbox profile, isolated
                               CODEX_HOME, skips worktree hook-trust check,
                               runs a sandbox probe before launch). Exclusive
                               with --shared-branch and caller --sandbox/-s.
  --bot-limits <limits.json>   One answer of a Telegram bot, in the folder and
                               the limits the file names (bot-limits.mjs):
                               closed paths, writable paths, hosts. Isolated
                               CODEX_HOME with the user's approved hooks; the
                               closed paths are probed before launch. Only the
                               Telegram bridge may use it, no session of an
                               agent. Exclusive with --shared-branch and caller
                               --sandbox/-s.
  --shared-branch <branch>     Opt-in shared-branch mode (--worktree only;
                               refuses main/master, branch mismatch, or
                               uncommitted changes). Holds the single-writer
                               lock for the run and tries to release it on
                               exit; after a hard kill or a failed release,
                               make sure that no run holds it any more,
                               then release it by hand via
                               scripts/lib/shared-branch-lock.sh.
  --stdin-brief                Pass caller stdin through to codex. Without this
                               flag, stdin is redirected from /dev/null so codex
                               does not block reading stdin to EOF.
  --reasoning-effort <level>   Passthrough option (= form also accepted):
                               none|low|medium|high|xhigh|max. Translated into
                               a trusted model_reasoning_effort override without
                               changing model selection.
  -h, --help                   Show this help and exit 0 (runs after the
                               chokepoint seam guard).

Allowed codex passthrough flags:
  --model / -m                 Explicit model (warns on *-codex names, which may
                               return 400 on ChatGPT auth). When omitted, uses
                               model and effort of the codex row in
                               scripts/handover/critics.json; a row without a valid
                               effort is refused unless --reasoning-effort is given
                               (requires node; fallback gpt-6.2-sol if unreadable).
  --sandbox / -s               Safe sandbox mode (defaults to workspace-write
                               under --worktree; refused under --review-scratch).
  --json                       JSON event output.

Refused passthrough arguments:
  resume, review, --background, workspace redirects (-C, --cd, --add-dir),
  config/profile/feature/output flags (-c/--config, -p/--profile, --enable,
  --disable, -o/--output-last-message), and sandbox/trust bypasses (--yolo,
  --sandbox danger-full-access, --dangerously-bypass-*, --ignore-rules).
  A CODEX_BIN script naming a bypass flag is also refused.

Behavior:
  Runs codex as a child process under a watchdog, logs start/end rows to the
  flow-runs ledger, records the child PID under CODEX_JOBS_DIR, reaps remaining
  descendants on exit, and tries (best effort) to move the job entry to
  $CODEX_JOBS_DIR/failed/ on timeout, non-zero exit, or early termination
  before codex's exit status is recorded (if the move fails, it warns and
  leaves the entry in place under $CODEX_JOBS_DIR; a signal arriving after
  codex's exit status is recorded and before the post-wait move removes the
  entry during cleanup). A failed ledger write, PID record, job-entry move, or
  reap does not change the exit code.

Environment:
  CODEX_EXEC_TIMEOUT       Watchdog budget in seconds, 1 to 86400, at most
                           six digits (default: 1800; 2-6 zeros such as 00
                           are not refused and give a 0-second limit).
  CODEX_HOME               Codex config/auth dir (default: $HOME/.codex).
  CODEX_JOBS_DIR           Job registry dir (default:
                           $HOME/.himmel/state/codex-exec-jobs).
  HIMMEL_FLOW_RUNS_LEDGER  Flow-runs ledger path override (default from
                           flow-run-ledger.sh).
  CR_FLOOR_KEY_DIR         Key dir denied to --review-scratch (default:
                           $HOME/.himmel/cr-floor-key).
  CODEX_CRITICS_FILE       Other registry file for the default model and effort.
  CODEX_BIN                Codex CLI path override (default: codex; subject to
                           the chokepoint seam guard).

Exit codes:
  0    Success (or --help).
  1    Worktree vanished before dispatch (or codex exited 1).
  2    Usage error, invalid env/flag, refused argument, untrusted hooks,
       critics registry parse error, failed review sandbox probe, or
       watchdog/fifo setup failure.
  4    Shared-branch lock not acquired (held by another worker, or helper error).
  96   Chokepoint seam guard did not load, could not read its input, or found a
       seam variable that is forbidden or differs from the session's launch.
  124  Watchdog timeout, or review sandbox probe left too little budget.
  127  Codex CLI not found.
  other
       Codex exit code, stdout-relay exit code if codex exited 0, or signal
       exit code (129/130/143) when the dispatcher itself is signalled.
EOF
        exit 0
        ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CODEX="${CODEX_BIN:-codex}"
LOCK_HELPER="${SBL_HELPER:-$SCRIPT_DIR/../lib/shared-branch-lock.sh}"
JOBS_DIR="${CODEX_JOBS_DIR:-$HOME/.himmel/state/codex-exec-jobs}"
REAP_HELPER="${CODEX_REAP_HELPER:-$SCRIPT_DIR/reap-mcp-fleet.sh}"
EXEC_TIMEOUT="${CODEX_EXEC_TIMEOUT:-1800}"

# shellcheck source=codex-arg-filter.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/codex-arg-filter.sh"
# shellcheck source=../lib/flow-run-ledger.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/flow-run-ledger.sh"
# shellcheck source=../lib/proc-tree.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/proc-tree.sh"
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/prim.sh"

usage() {
    echo "usage: dispatch-codex-exec.sh --worktree <path> [--shared-branch <branch>] [--stdin-brief] [codex exec args...]" >&2
    echo "   or: dispatch-codex-exec.sh --review-scratch <empty-dir> [--stdin-brief] [codex exec args...]" >&2
    echo "   or: dispatch-codex-exec.sh --bot-limits <limits.json> [--stdin-brief] [codex exec args...]" >&2
    exit 2
}

_json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

WORKTREE=""
SHARED_BRANCH=""
LOCK_ACQUIRED=""
CODEX_CHILD_PID=""
JOB_FILE=""
STARTED_AT=""
RUN_ID=""
LEDGER_STARTED=""
EFFECTIVE_MODEL=""
CODEX_RC=""
WATCH_PID=""
TIMEOUT_FLAG=""
EVENT_LOG=""
OUTPUT_PID=""
STDIN_BRIEF=0
REVIEW_SCRATCH=""
BOT_LIMITS=""
REVIEW_HOME=""
REVIEW_CONTROL=""
PROBE_PID=""
END_NOTE=""
END_OUTCOME=""
STOP_RC=""
STOP_PHASE=running

_emit_end_row() {
    local rc="$1" outcome="${2:-}"
    if [ -z "$outcome" ]; then
        outcome="complete"
        [ "$rc" -eq 0 ] 2>/dev/null || outcome="error"
    fi
    flow_run_append "$(flow_run_row_end "codex-exec" "$RUN_ID" "" "$rc" "$outcome" 1 "$END_NOTE")"
    LEDGER_STARTED=""
}

_preserve_job_file() {
    [ -n "$JOB_FILE" ] && [ -f "$JOB_FILE" ] || return 0
    if ! { mkdir -p "$JOBS_DIR/failed" 2>/dev/null \
        && mv -f "$JOB_FILE" "$JOBS_DIR/failed/$(basename "$JOB_FILE")" 2>/dev/null; }; then
        echo "dispatch-codex-exec.sh: WARN could not move the job registry entry to $JOBS_DIR/failed/ - keeping it at $JOB_FILE instead (evidence preserved; reap-mcp-fleet's maintenance scan will report it as a dead job until removed)" >&2
    fi
    JOB_FILE=""
}

# shellcheck disable=SC2329,SC2317 # invoked indirectly via `trap ... EXIT`
_dispatch_cleanup() {
    if [ "$STOP_PHASE" != cleanup ]; then trap '' TERM INT HUP; fi
    if [ -n "$PROBE_PID" ]; then
        proc_tree_terminate "$PROBE_PID" 0 >&2
        PROBE_PID=""
    fi
    [ -n "$REVIEW_CONTROL" ] && rm -f "$REVIEW_CONTROL" 2>/dev/null
    if [ -n "$WATCH_PID" ]; then
        kill -TERM -"$WATCH_PID" 2>/dev/null || kill -TERM "$WATCH_PID" 2>/dev/null
        wait "$WATCH_PID" 2>/dev/null
    fi
    if [ -z "$CODEX_RC" ] && [ -n "$CODEX_CHILD_PID" ]; then
        proc_tree_terminate "$CODEX_CHILD_PID" 1 >&2
        _preserve_job_file
    fi
    if [ -n "$SHARED_BRANCH" ] && [ -n "$LOCK_ACQUIRED" ]; then
        bash "$LOCK_HELPER" release "$WORKTREE" "$SHARED_BRANCH"
    fi
    if [ -n "$OUTPUT_PID" ]; then
        if [ -z "$CODEX_RC" ]; then
            proc_tree_terminate "$OUTPUT_PID" 0 >&2
        else
            proc_tree_terminate "$OUTPUT_PID" >&2
        fi
        wait "$OUTPUT_PID" 2>/dev/null
    fi
    [ -n "$TIMEOUT_FLAG" ] && rm -f "$TIMEOUT_FLAG" 2>/dev/null
    [ -n "$EVENT_LOG" ] && rm -f "$EVENT_LOG" "$EVENT_LOG.fifo" 2>/dev/null
    if [ -n "$CODEX_CHILD_PID" ]; then
        bash "$REAP_HELPER" --root-pid "$CODEX_CHILD_PID" --started-at "$STARTED_AT" --kill || true
        [ -n "$JOB_FILE" ] && rm -f "$JOB_FILE" 2>/dev/null
    fi
    [ -n "$REVIEW_HOME" ] && rm -rf "$REVIEW_HOME" 2>/dev/null
    trap '' TERM INT HUP
    if [ -n "$LEDGER_STARTED" ]; then
        if [ -n "$STOP_RC" ]; then
            _emit_end_row "$STOP_RC"
        else
            _emit_end_row "${CODEX_RC:-1}" "$END_OUTCOME"
        fi
    fi
    return 0
}
trap _dispatch_cleanup EXIT
_stop() {
    : "${STOP_RC:=$1}"
    case "$STOP_PHASE" in
        launch) [ "$!" = "$OUTPUT_PID" ] || return 0 ;;
        cleanup) return 0 ;;
    esac
    trap '' TERM INT HUP
    exit "$STOP_RC"
}
trap '_stop 143' TERM
trap '_stop 130' INT
trap '_stop 129' HUP

case "$EXEC_TIMEOUT" in
    ''|*[!0-9]*|0) echo "dispatch-codex-exec.sh: CODEX_EXEC_TIMEOUT must be a positive integer number of seconds, got '$EXEC_TIMEOUT'" >&2; exit 2 ;;
esac
if [ "${#EXEC_TIMEOUT}" -gt 6 ] || [ "$EXEC_TIMEOUT" -gt 86400 ]; then
    echo "dispatch-codex-exec.sh: CODEX_EXEC_TIMEOUT=$EXEC_TIMEOUT exceeds the 86400s (1 day) ceiling - refusing (a value sleep cannot parse would fire the watchdog instantly and kill the run)" >&2
    exit 2
fi

# --bot-limits takes its limits from its caller, so only the Telegram bridge may call it: an agent could name wider limits than its own.
_refuse_agent_session() {
    local found
    if [ "${HIMMEL_BRIDGE_SESSION:-}" != 1 ] || [ -n "${CLAUDECODE:-}${CLAUDE_CODE_SESSION_ID:-}${CODEX_THREAD_ID:-}${HIMMEL_CONSOLE_LEG:-}" ]; then
        echo "dispatch-codex-exec.sh: --bot-limits is only for the Telegram bridge, not for a session of an agent" >&2
        exit 2
    fi
    found="$(/bin/ps -A -o pid=,ppid=,args= | awk -v pid="$$" '
        { up[$1] = $2; line = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", line); args[$1] = line }
        END {
            while (pid + 0 > 1) {
                if (!(pid in up) || ++steps > 4096) { print "an unknown program"; exit }
                if (args[pid] ~ /(^|\/)(claude|codex|agy|gemini|cursor-agent)( |$)|\/claude\/versions\/|\/claude-code\/cli\.m?js/) { print "an agent"; exit }
                pid = up[pid]
            }
            print "nobody"
        }')"
    if [ "$found" != nobody ]; then
        echo "dispatch-codex-exec.sh: --bot-limits is only for the Telegram bridge; this start comes from ${found:-a place that cannot be read}" >&2
        exit 2
    fi
}

if [ "${1:-}" = "--review-scratch" ]; then
    [ -n "${2:-}" ] || usage
    REVIEW_SCRATCH="$2"
    WORKTREE="$2"
    shift 2
elif [ "${1:-}" = "--bot-limits" ]; then
    _refuse_agent_session
    case "${2:-}" in
        /*) BOT_LIMITS="$2" ;;
        *) echo "dispatch-codex-exec.sh: --bot-limits needs the full path of the limits file" >&2; exit 2 ;;
    esac
    WORKTREE="$(node "$SCRIPT_DIR/bot-limits.mjs" cwd "$BOT_LIMITS")" || exit 2
    shift 2
elif [ "${1:-}" = "--worktree" ]; then
    [ -n "${2:-}" ] || usage
    WORKTREE="$2"
    shift 2
fi
[ -n "$WORKTREE" ] || usage
[ -d "$WORKTREE" ] || { echo "dispatch-codex-exec.sh: worktree not found: $WORKTREE" >&2; exit 2; }

if [ "${1:-}" = "--shared-branch" ]; then
    [ -z "$REVIEW_SCRATCH" ] || { echo "dispatch-codex-exec.sh: --review-scratch and --shared-branch are exclusive: a review never writes a branch" >&2; exit 2; }
    [ -z "$BOT_LIMITS" ] || { echo "dispatch-codex-exec.sh: --bot-limits and --shared-branch are exclusive: a bot never writes a branch" >&2; exit 2; }
    [ -n "${2:-}" ] || usage
    SHARED_BRANCH="$2"
    shift 2
fi

if [ "${1:-}" = "--stdin-brief" ]; then
    STDIN_BRIEF=1
    shift
fi

WT_ABS="$(cd "$WORKTREE" 2>/dev/null && pwd -P)" || { echo "dispatch-codex-exec.sh: cannot resolve worktree: $WORKTREE" >&2; exit 2; }
if [ -n "$REVIEW_SCRATCH" ]; then
    SCRATCH_ENTRIES="$(ls -A "$WT_ABS" 2>&1)" || { echo "dispatch-codex-exec.sh: cannot list the --review-scratch directory: $WT_ABS" >&2; exit 2; }
    [ -z "$SCRATCH_ENTRIES" ] || { echo "dispatch-codex-exec.sh: --review-scratch needs an EMPTY directory: $WT_ABS" >&2; exit 2; }
elif [ -z "$BOT_LIMITS" ]; then
    case "$WT_ABS" in
        */.claude/worktrees/*) ;;
        *) echo "dispatch-codex-exec.sh: refusing worktree outside .claude/worktrees: $WT_ABS (the lane dispatches only into repo worktrees)" >&2; exit 2 ;;
    esac
fi
WORKTREE="$WT_ABS"

if [ -n "$SHARED_BRANCH" ]; then
    case "$SHARED_BRANCH" in
        main|master) echo "dispatch-codex-exec.sh: --shared-branch refuses trunk branch '$SHARED_BRANCH' - never point a worker at main/master" >&2; exit 2 ;;
    esac
    CURRENT_BRANCH="$(git -C "$WORKTREE" rev-parse --abbrev-ref HEAD 2>/dev/null)" || { echo "dispatch-codex-exec.sh: cannot resolve the checked-out branch for $WORKTREE" >&2; exit 2; }
    if [ "$CURRENT_BRANCH" != "$SHARED_BRANCH" ]; then
        echo "dispatch-codex-exec.sh: --shared-branch '$SHARED_BRANCH' does not match the worktree's checked-out branch '$CURRENT_BRANCH' - the caller names the intent, the wrapper verifies the reality" >&2
        exit 2
    fi
    WT_STATUS="$(git -C "$WORKTREE" status --porcelain 2>/dev/null)" || { echo "dispatch-codex-exec.sh: cannot determine worktree status for $WORKTREE" >&2; exit 2; }
    if [ -n "$WT_STATUS" ]; then
        echo "dispatch-codex-exec.sh: --shared-branch '$SHARED_BRANCH' refused - worktree has uncommitted changes (shared handoff starts from committed state)" >&2
        exit 2
    fi
fi

if ! codex_filter_passthrough_args "$@"; then
    exit 2
fi
have_model="$CAF_HAVE_MODEL"
have_sandbox="$CAF_HAVE_SANDBOX"
if [ -n "$REVIEW_SCRATCH" ] && [ "$have_sandbox" -eq 1 ]; then
    echo "dispatch-codex-exec.sh: --review-scratch fixes the sandbox to the himmel-review profile - a caller-named sandbox is refused" >&2
    exit 2
fi
if [ -n "$BOT_LIMITS" ] && [ "$have_sandbox" -eq 1 ]; then
    echo "dispatch-codex-exec.sh: --bot-limits fixes the sandbox to the himmel-bot profile - a caller-named sandbox is refused" >&2
    exit 2
fi
reasoning_effort="$CAF_REASONING_EFFORT"
NEW_ARGS=()
if [ "${#CAF_NEW_ARGS[@]}" -gt 0 ]; then
    NEW_ARGS=("${CAF_NEW_ARGS[@]}")
fi
if [ "${#NEW_ARGS[@]}" -gt 0 ]; then
    set -- "${NEW_ARGS[@]}"
else
    set --
fi

_hook_trust_check() {
    local wt="$1" hooks_json=""
    local cfg="${CODEX_HOME:-$HOME/.codex}/config.toml" primary="" common
    common="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
    case "$common" in
        */.git) primary="${common%/.git}" ;;
        *) echo "cannot resolve the primary checkout of $wt (git-common-dir='${common:-unresolved}'): codex keys trust to that path, so the trust state cannot be verified" >&2; return 1 ;;
    esac
    hooks_json="$primary/.codex/hooks.json"
    [ -f "$hooks_json" ] || { echo "dispatch-codex-exec.sh: the primary checkout $primary has no .codex/hooks.json - the lane would run with no himmel hook chain" >&2; return 1; }
    if [ "$wt" != "$primary" ] && { [ -e "$wt/.codex/hook-chains.conf" ] || [ ! -f "$primary/.codex/hook-chains.conf" ]; }; then
        if [ ! -f "$wt/.codex/hooks.json" ] || ! cmp -s "$wt/.codex/hooks.json" "$hooks_json"; then
            echo "$wt/.codex/hooks.json differs from (or is missing beside) the primary checkout's $hooks_json: codex runs the PRIMARY's hooks in a linked worktree, so the hooks in effect are not the ones this worktree carries" >&2
            return 1
        fi
        if ! cmp -s "$wt/.codex/hook-chains.conf" "$primary/.codex/hook-chains.conf"; then
            echo "$wt/.codex/hook-chains.conf differs from the primary checkout's (or one of them is missing): this worktree would not start the same checks" >&2
            return 1
        fi
    fi
    _hooks_trusted "$hooks_json" "$cfg" "$primary"
}

# _hooks_trusted <hooks.json> <config.toml> <prefix>...: 0 when every check is approved and unchanged. A prefix is a
# checkout, or "file:<path>" for a hooks.json outside one; then each check and its approval is printed.
_hooks_trusted() {
    # shellcheck disable=SC2016 # JS source, no shell expansion intended
    node -e '
const fs = require("fs");
const [hooksFile, cfgFile, ...prefixes] = process.argv.slice(1);
const ownFile = prefixes[0].startsWith("file:");
const approved = [];
// codex (hooks/src config: HooksFile is deny_unknown_fields, serde rejects wrong
// types and duplicate fields) loads ZERO hooks from a file that fails to parse,
// so this parse is strict in the same directions: duplicate keys, unknown
// top-level fields and wrong types refuse here instead of passing as trusted.
const parseStrict = (text) => {
    let i = 0;
    const ws = () => { while (i < text.length && " \t\n\r".includes(text[i])) i++; };
    const fail = (m) => { throw new Error(m + " at offset " + i); };
    const str = () => {
        const start = i;
        i++;
        while (i < text.length && text[i] !== "\"") { if (text[i] === "\\") i++; i++; }
        if (i >= text.length) fail("unterminated string");
        i++;
        const s = JSON.parse(text.slice(start, i));
        // serde_json rejects a lone surrogate escape that JSON.parse accepts, and
        // codex then loads no hook at all.
        if (/[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/.test(s)) fail("lone surrogate escape in a string");
        return s;
    };
    // serde_json stops at 128 levels; a shallower closed cap keeps the two readers
    // from ever disagreeing on a deep document.
    const val = (depth = 0) => {
        ws();
        const c = text[i];
        if ((c === "{" || c === "[") && depth >= 32) fail("nesting deeper than 32");
        if (c === "{") {
            i++;
            const o = Object.create(null);
            ws();
            if (text[i] === "}") { i++; return o; }
            for (;;) {
                ws();
                if (text[i] !== "\"") fail("expected an object key");
                const k = str();
                if (Object.prototype.hasOwnProperty.call(o, k)) fail("duplicate key " + JSON.stringify(k));
                ws();
                if (text[i] !== ":") fail("expected a colon");
                i++;
                o[k] = val(depth + 1);
                ws();
                if (text[i] === ",") { i++; continue; }
                if (text[i] === "}") { i++; return o; }
                fail("expected a comma or a closing brace");
            }
        }
        if (c === "[") {
            i++;
            const a = [];
            ws();
            if (text[i] === "]") { i++; return a; }
            for (;;) {
                a.push(val(depth + 1));
                ws();
                if (text[i] === ",") { i++; continue; }
                if (text[i] === "]") { i++; return a; }
                fail("expected a comma or a closing bracket");
            }
        }
        if (c === "\"") return str();
        const m = /^[^\s,\]}]+/.exec(text.slice(i));
        if (!m) fail("unexpected token");
        i += m[0].length;
        if (m[0] === "true" || m[0] === "false" || m[0] === "null") return JSON.parse(m[0]);
        // Closed number grammar: the only accepted token is a plain non-negative
        // integer of at most 16 digits. A float, an exponent, a minus, a leading
        // zero or an out-of-range number is read differently (or rejected) by
        // serde_json, so it refuses here wherever it appears, known field or not.
        if (!/^(?:0|[1-9][0-9]{0,15})$/.test(m[0])) fail("number token " + JSON.stringify(m[0].slice(0, 24)) + " is outside the accepted grammar");
        return JSON.parse(m[0]);
    };
    const v = val();
    ws();
    if (i !== text.length) fail("trailing content");
    return v;
};
let hooks;
try {
    // fatal decoder: an invalid UTF-8 byte is a read error for codex (no hooks
    // load), while a lenient decode would turn it into U+FFFD and pass.
    hooks = parseStrict(new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(fs.readFileSync(hooksFile)));
} catch (error) {
    console.error("codex would load no hooks from " + hooksFile + ": " + error.message);
    process.exit(2);
}
const crypto = require("crypto");
const isObj = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const isStrOrNull = (v) => v === undefined || v === null || typeof v === "string";
// isSafeInteger, not isInteger: a value past 2^53 (1e20 overflows u64 and codex
// rejects the whole file) cannot be told apart from an in-range one after a JS
// parse, so the check refuses the whole band (fail-safe).
const isU64OrNull = (v) => v === undefined || v === null || (Number.isSafeInteger(v) && v >= 0);
const shape = [];
if (!isObj(hooks)) {
    shape.push("top level is not an object");
} else {
    for (const k of Object.keys(hooks)) {
        if (k !== "description" && k !== "hooks") shape.push("unknown top-level field " + JSON.stringify(k));
    }
    if (!isStrOrNull(hooks.description)) shape.push("description is not a string");
    if (hooks.hooks !== undefined && !isObj(hooks.hooks)) shape.push("hooks is not an object");
}
if (shape.length) {
    console.error("codex would load no hooks from " + hooksFile + ": " + shape.join("; "));
    process.exit(2);
}
const events = hooks.hooks || {};
let cfg = "";
try { cfg = fs.readFileSync(cfgFile, "utf8"); } catch (error) { /* absent = nothing trusted */ }
// [hooks.state.<key>] tables: a literal (single-quoted) or basic ("...") key.
// trusted: key -> the trusted_hash string (enabled = false entries drop out).
const trusted = new Map();
let key = null, hash = null, off = false;
const flush = () => { if (key !== null && hash !== null && !off) trusted.set(key, hash); };
// A header-looking line inside a multi-line string is string content
// to codex, so track """ / \x27\x27\x27 across lines (single-line strings and
// comments skipped) and read only the lines that start outside one.
// The same for a line inside a multi-line array or inline table
// (bracket/brace depth outside strings): its [ line is an element, not a header.
let ml = null, depth = 0;
const trackStrings = (line) => {
    let i = 0;
    while (i < line.length) {
        if (ml !== null) {
            if (ml.charAt(0) === "\"" && line[i] === "\\") { i += 2; continue; }
            if (line.startsWith(ml, i)) {
                i += 3;
                for (let extra = 0; extra < 2 && line[i] === ml.charAt(0); extra++) i++;
                ml = null;
            } else i++;
            continue;
        }
        const c = line[i];
        if (c === "#") return;
        if (c === "\"" || c === "\x27") {
            if (line.startsWith(c + c + c, i)) { ml = c + c + c; i += 3; continue; }
            i++;
            while (i < line.length && line[i] !== c) i += (c === "\"" && line[i] === "\\") ? 2 : 1;
            i++;
            continue;
        }
        if (c === "[" || c === "{") depth++;
        else if ((c === "]" || c === "}") && depth > 0) depth--;
        i++;
    }
};
// TOML basic-string escapes: \b \t \n \f \r \e \" \\ \uXXXX \UXXXXXXXX \xHH. A key
// is compared decoded. Strict (header keys) returns null on \x, \e,
// an unknown escape or an invalid code point and the caller refuses the key:
// toml 1.0 fails the whole file on \x / \e and 1.1 decodes it, which one codex
// links is not verified, and the raw text could equal a real key that itself
// holds a backslash (a\x41).
const basicEsc = { b: "\b", t: "\t", n: "\n", f: "\f", r: "\r", e: "\x1b", "\"": "\"", "\\": "\\" };
const decodeBasic = (s, strict) => {
    let bad = false;
    const out = s.replace(/\\(?:u([0-9A-Fa-f]{4})|U([0-9A-Fa-f]{8})|x([0-9A-Fa-f]{2})|([\s\S]))/g,
        (all, u, big, x, ch) => {
            if (ch === undefined) {
                if (x !== undefined && strict) { bad = true; return all; }
                const cp = parseInt(u || big || x, 16);
                if (cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) { if (strict) bad = true; return all; }
                return String.fromCodePoint(cp);
            }
            if (!Object.prototype.hasOwnProperty.call(basicEsc, ch) || (strict && ch === "e")) {
                if (strict) bad = true;
                return strict ? all : ch;
            }
            return basicEsc[ch];
        });
    return bad ? null : out;
};
// The name of a key line, a quoted key decoded and trimmed: fail closed, so
// " enabled " and "enabled" both read as enabled.
const keyName = (raw) => {
    if (raw.charAt(0) === "\x27") return raw.slice(1, -1).trim();
    if (raw.charAt(0) !== "\"") return raw;
    return decodeBasic(raw.slice(1, -1), false).trim();
};
for (const line of cfg.split(/\r?\n/)) {
    const insideValue = ml !== null || depth > 0;
    trackStrings(line);
    if (insideValue) continue;
    if (/^\s*\[/.test(line)) {
        flush();
        const m = line.match(/^\s*\[hooks\.state\.(?:\x27([^\x27]+)\x27|"((?:[^"\\]|\\.)*)")\]\s*(?:#.*)?$/);
        // decodeBasic returns null for an escape it refuses: key = null trusts nothing.
        key = m ? (m[1] !== undefined ? m[1] : decodeBasic(m[2], true)) : null;
        hash = null; off = false;
    } else if (key !== null) {
        const h = line.match(/^\s*trusted_hash\s*=\s*"([^"]+)"/);
        if (h) hash = h[1];
        // codex reads enabled as a bool: anything but true discards the entry.
        // Positive form: [\s\S] in the comment tail, since `.` skips U+2028/U+2029.
        // The key may be quoted ("enabled", \x27enabled\x27).
        const kv = line.match(/^\s*("(?:[^"\\]|\\.)*"|\x27[^\x27]*\x27|[A-Za-z0-9_-]+)\s*=([\s\S]*)$/);
        if (kv && keyName(kv[1]) === "enabled" && !/^\s*true\s*(?:#[\s\S]*)?$/.test(kv[2])) off = true;
    }
}
flush();
// An unterminated string, array or table is a config codex cannot parse: trust nothing.
if (ml !== null || depth > 0) trusted.clear();
// Port of codex hook_hash(): sha256 of the compact JSON, object keys sorted, of
// { event_name, matcher?, hooks: [normalized handler] }.
const labels = { PreToolUse: "pre_tool_use", PermissionRequest: "permission_request", PostToolUse: "post_tool_use", PreCompact: "pre_compact", PostCompact: "post_compact", SessionStart: "session_start", SessionEnd: "session_end", UserPromptSubmit: "user_prompt_submit", SubagentStart: "subagent_start", SubagentStop: "subagent_stop", Stop: "stop", Interrupt: "interrupt" };
const ctxEvents = new Set(["PreToolUse", "PostToolUse", "SessionStart", "UserPromptSubmit", "SubagentStart"]);
const sorted = (v) => Array.isArray(v) ? v.map(sorted)
    : (v && typeof v === "object") ? Object.keys(v).sort().reduce((o, k) => { o[k] = sorted(v[k]); return o; }, {})
    : v;
// codex drops the matcher before hashing for these events (matcher_pattern_for_event).
const noMatcherEvents = new Set(["UserPromptSubmit", "Stop", "Interrupt"]);
const expectedHash = (event, group, hook) => {
    const shortEvent = event === "SessionEnd" || event === "Interrupt";
    const t = Number.isInteger(hook.timeout) ? hook.timeout : undefined;
    const handler = {
        type: "command",
        command: hook.command,
        async: hook.async === true,
        timeout: shortEvent ? Math.min(Math.max(t === undefined ? 1 : t, 1), 3) : Math.max(t === undefined ? 600 : t, 1),
    };
    if (typeof hook.statusMessage === "string") handler.statusMessage = hook.statusMessage;
    if (ctxEvents.has(event) && Number.isInteger(hook.additionalContextLimit) && hook.additionalContextLimit !== 2500) {
        handler.additionalContextLimit = hook.additionalContextLimit;
    }
    const identity = { event_name: labels[event], hooks: [handler] };
    if (typeof group.matcher === "string" && !noMatcherEvents.has(event)) identity.matcher = group.matcher;
    return "sha256:" + crypto.createHash("sha256").update(JSON.stringify(sorted(identity))).digest("hex");
};
// Strict shape of the known events (serde: wrong types, a duplicated command
// alias, an unknown handler type or a missing required field fail the whole file
// and codex then loads no hook at all).
const badShape = [];
const matcherOk = (m) => {
    if (m === undefined || m === null || m === "" || m === "*") return true;
    // Closed matcher grammar: JS RegExp and the Rust regex crate disagree on
    // escapes, classes, counted repetition and lookaround, so only the subset both
    // read the same is accepted: literals [A-Za-z0-9_-], | ( ) . * + ? ^ $, no
    // backslash, no bracket, no brace. A quantifier needs an atom before it (and
    // may then take one lazy ?), groups balance to at most 16 deep (Rust refuses
    // past 250) and no alternative or group is empty.
    // No counted repetition, so the compiled size is linear in the
    // length; a length cap keeps it far under the Rust compile-size limit.
    if (m.length > 1024) return false;
    let prev = "start", depth = 0, lazy = false;
    for (const c of m) {
        if (/[A-Za-z0-9_-]|\./.test(c)) { prev = "atom"; lazy = false; continue; }
        if (c === "(") { if (++depth > 16) return false; prev = "start"; continue; }
        if (c === ")") {
            if (depth === 0 || prev === "start" || prev === "alt") return false;
            depth--; prev = "atom"; lazy = false; continue;
        }
        if (c === "|") {
            if (prev === "start" || prev === "alt") return false;
            prev = "alt"; continue;
        }
        if (c === "^" || c === "$") { prev = "anchor"; continue; }
        if (c === "*" || c === "+" || c === "?") {
            if (prev === "atom") { prev = "quant"; lazy = false; continue; }
            if (prev === "quant" && c === "?" && !lazy) { lazy = true; continue; }
            return false;
        }
        return false;
    }
    if (depth !== 0 || prev === "start" || prev === "alt") return false;
    try { new RegExp(m, "u"); return true; } catch (error) { return false; }
};
const known = (o, keys) => Object.keys(o).filter((k) => !keys.includes(k));
const handlerKeys = {
    command: ["type", "command", "commandWindows", "command_windows", "timeout", "async", "statusMessage", "additionalContextLimit"],
    mcp_tool: ["type", "server", "tool", "timeout", "async", "statusMessage"],
    prompt: ["type", "prompt", "model", "timeout", "statusMessage"],
    agent: ["type", "prompt", "model", "timeout", "statusMessage"],
};
for (const event of Object.keys(events)) {
    if (!labels[event]) { badShape.push("unknown hook event " + JSON.stringify(event) + " (closed schema)"); continue; }
    const groups = events[event];
    if (!Array.isArray(groups)) { badShape.push(event + " is not an array"); continue; }
    groups.forEach((group, gi) => {
        const at = event + "[" + gi + "]";
        if (!isObj(group)) { badShape.push(at + " is not an object"); return; }
        for (const k of known(group, ["matcher", "hooks"])) badShape.push(at + " has unknown field " + JSON.stringify(k));
        if (!isStrOrNull(group.matcher)) badShape.push(at + ".matcher is not a string");
        if (group.hooks !== undefined && !Array.isArray(group.hooks)) { badShape.push(at + ".hooks is not an array"); return; }
        if (typeof group.matcher === "string" && !noMatcherEvents.has(event) && !matcherOk(group.matcher)) {
            badShape.push(at + ".matcher is not a valid regular expression (codex skips the group)");
        }
        (group.hooks || []).forEach((hook, hi) => {
            const h = at + ".hooks[" + hi + "]";
            if (!isObj(hook)) { badShape.push(h + " is not an object"); return; }
            if (typeof hook.type === "string" && Object.prototype.hasOwnProperty.call(handlerKeys, hook.type)) {
                for (const k of known(hook, handlerKeys[hook.type])) badShape.push(h + " has unknown field " + JSON.stringify(k));
            }
            if (hook.type === "command") {
                if (typeof hook.command !== "string") badShape.push(h + ".command is not a string");
                // codex skips a command that is empty after Rust str::trim (Unicode
                // White_Space; JS trim would also strip U+FEFF, which Rust keeps).
                else if ([...hook.command].every((ch) => { const n = ch.codePointAt(0); return (n >= 9 && n <= 13) || (n >= 0x2000 && n <= 0x200a) || [32, 0x85, 0xa0, 0x1680, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000].includes(n); })) badShape.push(h + ".command is empty (codex skips the hook)");
                if (hook.commandWindows !== undefined && hook.command_windows !== undefined) badShape.push(h + " carries both commandWindows and command_windows");
                if (!isStrOrNull(hook.commandWindows) || !isStrOrNull(hook.command_windows)) badShape.push(h + ".commandWindows is not a string");
                if (!isU64OrNull(hook.timeout)) badShape.push(h + ".timeout is not a non-negative integer");
                if (hook.async !== undefined && typeof hook.async !== "boolean") badShape.push(h + ".async is not a boolean");
                if (!isStrOrNull(hook.statusMessage)) badShape.push(h + ".statusMessage is not a string");
                if (!isU64OrNull(hook.additionalContextLimit)) badShape.push(h + ".additionalContextLimit is not a non-negative integer");
            } else if (hook.type === "mcp_tool") {
                if (typeof hook.server !== "string" || typeof hook.tool !== "string") badShape.push(h + " mcp_tool needs string server and tool");
            } else if (hook.type !== "prompt" && hook.type !== "agent") {
                badShape.push(h + ".type is not a known hook handler type");
            }
        });
    });
}
if (badShape.length) {
    console.error("codex would load no hooks from " + hooksFile + ": " + badShape.join("; "));
    process.exit(2);
}
const missing = [];
let preCount = 0;
for (const event of Object.keys(events)) {
    const groups = events[event] || [];
    if (!labels[event]) {
        if (Array.isArray(groups) && groups.some(g => isObj(g) && Array.isArray(g.hooks) && g.hooks.length)) missing.push(event + " (unknown hook event, cannot verify)");
        continue;
    }
    groups.forEach((group, gi) => (group.hooks || []).forEach((hook, hi) => {
        if (event === "PreToolUse") preCount++;
        const id = labels[event] + ":" + gi + ":" + hi;
        const suffix = "/.codex/hooks.json:" + id;
        const winSuffix = "\\.codex\\hooks.json:" + id;
        let found, hit = false;
        for (const p of prefixes) {
            for (const k of ownFile ? [p.slice(5) + ":" + id] : [p + suffix, p + winSuffix]) {
                if (trusted.has(k)) { hit = true; found = trusted.get(k); }
            }
        }
        if (!hit) { missing.push(id); return; }
        if (hook.type !== "command" || typeof hook.command !== "string") { missing.push(id + " (non-command hook, cannot verify its hash)"); return; }
        if (found !== expectedHash(event, group, hook)) missing.push(id + " (stale trusted_hash: hooks.json changed since it was trusted)");
        approved.push(id + " " + found);
    }));
}
if (preCount === 0 && !ownFile) missing.push("pre_tool_use (hooks.json declares no PreToolUse hooks)");
if (missing.length) {
    console.error(missing.join(", "));
    process.exit(1);
}
if (ownFile) console.log(approved.join("\n"));
' "$@"
}
if [ -n "$REVIEW_SCRATCH$BOT_LIMITS" ]; then
    TRUST_RC=0
    TRUST_MISSING=""
elif [ -n "${CODEX_HOOK_TRUST_CHECK:-}" ]; then
    echo "dispatch-codex-exec.sh: NOTE hook-trust check overridden by CODEX_HOOK_TRUST_CHECK=$CODEX_HOOK_TRUST_CHECK (test-only)" >&2
    bash "$CODEX_HOOK_TRUST_CHECK" "$WORKTREE"
    TRUST_RC=$?
    TRUST_MISSING=""
else
    TRUST_MISSING="$(_hook_trust_check "$WORKTREE" 2>&1)"
    TRUST_RC=$?
fi
if [ "$TRUST_RC" -ne 0 ]; then
    echo "dispatch-codex-exec.sh: hooks for $WORKTREE are not trusted - refusing to launch a lane with no himmel guard chain (untrusted: ${TRUST_MISSING:-see above}; trust state: ${CODEX_HOME:-$HOME/.codex}/config.toml)." >&2
    echo "dispatch-codex-exec.sh: remedy: open an interactive codex session in that worktree, review and trust its project hooks at the trust prompt, then re-dispatch. The lane offers no trust bypass." >&2
    exit 2
fi

if [ -n "$SHARED_BRANCH" ]; then
    bash "$LOCK_HELPER" acquire "$WORKTREE" "$SHARED_BRANCH" codex-exec
    SBL_RC=$?
    if [ "$SBL_RC" -ne 0 ]; then
        if [ "$SBL_RC" -eq 11 ]; then
            echo "dispatch-codex-exec.sh: shared-branch lock not acquired for '$SHARED_BRANCH' - another worker holds it (recovery: bash scripts/lib/shared-branch-lock.sh release <dir> <branch> if the holder is stale)" >&2
        else
            echo "dispatch-codex-exec.sh: shared-branch lock not acquired for '$SHARED_BRANCH' (rc=$SBL_RC) - the lock helper could not derive a git common dir or hit a filesystem error (see its stderr above)" >&2
        fi
        exit 4
    fi
    LOCK_ACQUIRED=1
fi

if ! command -v "$CODEX" >/dev/null 2>&1; then
    echo "dispatch-codex-exec.sh: codex CLI not found: $CODEX (install it or set CODEX_BIN)" >&2
    exit 127
fi

CODEX_RESOLVED="$(command -v "$CODEX" 2>/dev/null || true)"
_is_codex_shim() {
    local t
    t="$(readlink "$1")" || return 1
    [ "${t##*/}" = codex-exec-shim.sh ]
}
if [ -n "$CODEX_RESOLVED" ] && _is_codex_shim "$CODEX_RESOLVED"; then
    while IFS= read -r _next_codex; do
        _is_codex_shim "$_next_codex" && continue
        CODEX_RESOLVED="$_next_codex"
        break
    done < <(type -ap "$CODEX")
fi
if [ -n "$CODEX_RESOLVED" ] && [ -f "$CODEX_RESOLVED" ] && [ "$(head -c 2 "$CODEX_RESOLVED" 2>/dev/null)" = "#!" ]; then
    if grep -qE -e '--dangerously-bypass-hook-trust|--dangerously-bypass-approvals-and-sandbox|--yolo|--ignore-rules' "$CODEX_RESOLVED" 2>/dev/null; then
        echo "dispatch-codex-exec.sh: refusing CODEX_BIN '$CODEX': the script names a refused trust/sandbox bypass flag (the lane's argv filter cannot see a wrapper's own flags)" >&2
        exit 2
    fi
fi

if ! cd "$WORKTREE"; then
    echo "dispatch-codex-exec.sh: worktree vanished before dispatch: $WORKTREE" >&2
    exit 1
fi

FALLBACK_MODEL="gpt-6.2-sol"
CRITICS_FILE="${CODEX_CRITICS_FILE:-$SCRIPT_DIR/../handover/critics.json}"
pin_args=""
if [ "$have_model" -eq 1 ]; then
    model_value=""
    model_next=0
    for arg in "$@"; do
        if [ "$model_next" -eq 1 ]; then
            model_value="$arg"
            model_next=0
        else
            case "$arg" in
                --model|-m) model_next=1; continue ;;
                --model=*) model_value="${arg#--model=}" ;;
                -m=*) model_value="${arg#-m=}" ;;
                -m?*) model_value="${arg#-m}" ;;
                *) continue ;;
            esac
        fi
        case "$model_value" in
            *-codex) echo "dispatch-codex-exec.sh: WARN codex-variant model '$model_value' may return 400 on ChatGPT auth" >&2 ;;
        esac
    done
    EFFECTIVE_MODEL="$model_value"
else
    EFFECTIVE_MODEL="$FALLBACK_MODEL"
    if [ -r "$CRITICS_FILE" ]; then
        if ! ROW_PIN="$(NEED_EFFORT="$([ -n "$reasoning_effort" ] && echo 0 || echo 1)" node -e '
const fs = require("fs");
const levels = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"];
try {
    const registry = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const row = registry.panel.find(row => row.slug === "codex");
    const model = row.model;
    // pin_args is word-split below: reject whitespace, glob and flag injection.
    if (typeof model !== "string" || !/^[A-Za-z0-9][A-Za-z0-9._:/-]*$/.test(model)) throw new Error("invalid codex model");
    if (process.env.NEED_EFFORT === "1" && !levels.includes(row.effort)) {
        throw new Error("the codex row has no usable effort (" + (row.effort === undefined ? "missing" : JSON.stringify(row.effort)) + "; one of " + levels.join("|") + ")");
    }
    process.stdout.write(model + " " + (levels.includes(row.effort) ? row.effort : ""));
} catch (error) {
    console.error("dispatch-codex-exec.sh: cannot read codex critic row: " + error.message);
    process.exit(2);
}
' "$CRITICS_FILE")"; then
            exit 2
        fi
        EFFECTIVE_MODEL="${ROW_PIN%% *}"
        [ -n "$reasoning_effort" ] || reasoning_effort="${ROW_PIN#* }"
    fi
    pin_args="--model $EFFECTIVE_MODEL"
fi
if [ -n "$REVIEW_SCRATCH" ]; then
    pin_args="$pin_args --skip-git-repo-check"
elif [ -n "$BOT_LIMITS" ]; then
    pin_args="$pin_args --skip-git-repo-check --strict-config"
elif [ "$have_sandbox" -eq 0 ]; then
    pin_args="$pin_args --sandbox workspace-write"
fi
if [ -n "$reasoning_effort" ]; then
    # shellcheck disable=SC2089  # the embedded quotes are intentional TOML string syntax for the -c override; see SC2090 note below where pin_args is expanded
    pin_args="$pin_args -c model_reasoning_effort=\"$reasoning_effort\""
fi
# shellcheck disable=SC2086 # pin_args is a fixed, space-safe flag list
for _final_arg in $pin_args "$@"; do
    case "$_final_arg" in
        --dangerously-bypass-hook-trust|--dangerously-bypass-approvals-and-sandbox|--yolo|--ignore-rules)
            echo "dispatch-codex-exec.sh: refusing final argv carrying '$_final_arg'" >&2
            exit 2 ;;
    esac
done

_resolve_native_dir() {
    local p="$CODEX_RESOLVED" hops=0 t d f m pkg found="" count=0
    [ -n "$p" ] || return 1
    while [ -L "$p" ]; do
        hops=$((hops + 1))
        [ "$hops" -le 40 ] || return 1
        t="$(readlink "$p")" || return 1
        case "$t" in
            /*) p="$t" ;;
            *) p="$(dirname "$p")/$t" ;;
        esac
    done
    d="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 1
    f="$d/$(basename "$p")"
    [ -f "$f" ] || return 1
    if [ "$(basename "$f")" = "codex.js" ]; then
        pkg="$(dirname "$d")"
        for m in "$pkg"/node_modules/@openai/codex-*/vendor/*/bin/codex; do
            [ -f "$m" ] || continue
            count=$((count + 1))
            found="${m%/bin/codex}"
        done
        [ "$count" -eq 1 ] || return 1
        printf '%s\n' "$found"
    else
        [ -x "$f" ] || return 1
        printf '%s\n' "$d"
    fi
}

_probe_fail() {
    local reason="" _rd="" _tilde='~'
    if [ -n "${REVIEW_HOME:-}" ] && [ -s "$REVIEW_HOME/probe.err" ]; then
        reason="$(awk '
            /bwrap:/ { bw[++nb] = $0; next }
            /Operation not permitted|Permission denied/ { perm[++np] = $0; next }
            /[Ee]rror|[Ff]ailed|sandbox/ { hit[++nh] = $0; next }
            NF && n < 5 { first[++n] = $0 }
            END {
                if (nb > 0) { for (i = 1; i <= nb && i <= 5; i++) print bw[i] }
                else if (np > 0) { for (i = 1; i <= np && i <= 5; i++) print perm[i] }
                else if (nh > 0) { for (i = 1; i <= nh && i <= 5; i++) print hit[i] }
                else { for (i = 1; i <= n; i++) print first[i] }
            }
        ' "$REVIEW_HOME/probe.err" 2>/dev/null)"
        [ -z "${PROBE_TOK_S:-}" ] || reason="${reason//"$PROBE_TOK_S"/<redacted>}"
        [ -z "${PROBE_TOK_C:-}" ] || reason="${reason//"$PROBE_TOK_C"/<redacted>}"
        for _rd in ${REVIEW_DENY[@]+"${REVIEW_DENY[@]}"}; do
            [ -z "$_rd" ] || reason="${reason//"$_rd"/<deny-path>}"
        done
        [ -z "${REVIEW_HOME:-}" ] || reason="${reason//"$REVIEW_HOME"/<review-home>}"
        [ -z "${WORKTREE:-}" ] || reason="${reason//"$WORKTREE"/<workspace>}"
        [ -z "${HOME:-}" ] || reason="${reason//"$HOME"/"$_tilde"}"
        reason="$(printf '%s' "$reason" | tr '\r\n' '  ' | sed -e 's/[[:space:]]\{1,\}/ /g' -e 's/^ //; s/ $//' | cut -c1-300)"
    fi
    if [ -n "$reason" ]; then
        echo "dispatch-codex-exec.sh: the review sandbox probe failed ($1) - refusing: $reason" >&2
    else
        echo "dispatch-codex-exec.sh: the review sandbox probe failed ($1) - refusing" >&2
    fi
    exit 2
}

_probe_budget_refuse() {
    echo "dispatch-codex-exec.sh: the review sandbox probe left too little of CODEX_EXEC_TIMEOUT - refusing" >&2
    exit 124
}

_probe_call() {
    local step="$1" s0 cap=6 rem
    shift
    rem=$((PROBE_ORIG_TIMEOUT - PROBE_NEED - (SECONDS - PROBE_T0)))
    [ "$rem" -ge 0 ] || _probe_budget_refuse
    [ "$rem" -ge "$cap" ] || cap=$rem
    s0=$SECONDS
    set -m
    "$@" < /dev/null > "$REVIEW_HOME/probe.out" 2> "$REVIEW_HOME/probe.err" &
    PROBE_PID=$!
    set +m
    while kill -0 "$PROBE_PID" 2>/dev/null; do
        if [ $((SECONDS - s0)) -gt "$cap" ]; then
            proc_tree_terminate "$PROBE_PID" 1 >&2
            wait "$PROBE_PID" 2>/dev/null
            PROBE_PID=""
            [ "$cap" -ge 6 ] || _probe_budget_refuse
            _probe_fail "$step"
        fi
        sleep 0.02
    done
    wait "$PROBE_PID" 2>/dev/null
    PROBE_RC=$?
    PROBE_PID=""
}

if [ -n "$REVIEW_SCRATCH$BOT_LIMITS" ]; then
    if ! REVIEW_NATIVE_DIR="$(_resolve_native_dir)" || [ -z "$REVIEW_NATIVE_DIR" ]; then
        echo "dispatch-codex-exec.sh: cannot locate the codex native binary to confine the review sandbox - refusing" >&2
        exit 2
    fi
    [ ! "$(command -v "$CODEX")" -ef "$REVIEW_NATIVE_DIR/codex" ] || CODEX="$REVIEW_NATIVE_DIR/codex"
    REVIEW_AUTH="${CODEX_HOME:-$HOME/.codex}/auth.json"
    if ! REVIEW_HOME="$(tmpdir 2>/dev/null)" || [ -z "$REVIEW_HOME" ]; then
        REVIEW_HOME=""
        echo "dispatch-codex-exec.sh: cannot create the isolated CODEX_HOME for --review-scratch (tmpdir failed) - refusing" >&2
        exit 2
    fi
    chmod 700 "$REVIEW_HOME"
    REVIEW_DENY=()
    for _deny in /etc/himmel /etc/himmel-voice /etc/trusted-key.key "${CR_FLOOR_KEY_DIR:-$HOME/.himmel/cr-floor-key}"; do
        [ ! -e "$_deny" ] || REVIEW_DENY[${#REVIEW_DENY[@]}]="$_deny"
    done
    if [ -n "$BOT_LIMITS" ]; then
        BOT_USER_HOME="${CODEX_HOME:-$HOME/.codex}"
        BOT_CHECKS=""
        if [ -e "$BOT_USER_HOME/hooks.json" ]; then
            cp "$BOT_USER_HOME/hooks.json" "$REVIEW_HOME/hooks.json" || exit 2
            if ! BOT_CHECKS="$(_hooks_trusted "$REVIEW_HOME/hooks.json" "$BOT_USER_HOME/config.toml" "file:$BOT_USER_HOME/hooks.json" "file:$(cd "$BOT_USER_HOME" && pwd -P)/hooks.json")"; then
                echo "dispatch-codex-exec.sh: a check of your Codex is not approved, or it changed since; open Codex once and approve it" >&2
                exit 2
            fi
        fi
        BOT_CLOSED="$(node "$SCRIPT_DIR/bot-limits.mjs" home "$BOT_LIMITS" "$BOT_USER_HOME" "$REVIEW_HOME" "$REVIEW_NATIVE_DIR" ${REVIEW_DENY[@]+"${REVIEW_DENY[@]}"} <<<"$BOT_CHECKS")" || exit 2
        unset CODEX_SQLITE_HOME
        REVIEW_DENY=()
        while IFS= read -r _deny; do REVIEW_DENY[${#REVIEW_DENY[@]}]="$_deny"; done <<<"$BOT_CLOSED"
    else
        {
            printf '%s\n' 'web_search = "disabled"'
            printf '%s\n' 'default_permissions = "himmel-review"'
            printf '\n%s\n' '[permissions.himmel-review.filesystem]'
            printf '%s\n' '":minimal" = "read"'
            for _deny in ${REVIEW_DENY[@]+"${REVIEW_DENY[@]}"}; do
                printf '"%s" = "none"\n' "$(_json_escape "$_deny")"
            done
            printf '"%s" = "read"\n' "$(_json_escape "$REVIEW_NATIVE_DIR")"
            printf '\n%s\n' '[permissions.himmel-review.filesystem.":workspace_roots"]'
            printf '%s\n' '"." = "read"'
            printf '\n%s\n' '[permissions.himmel-review.network]'
            printf '%s\n' 'enabled = false'
            printf '\n%s\n' '[shell_environment_policy]'
            printf '%s\n' 'inherit = "none"'
            printf '%s\n' 'set = { PATH = "/usr/bin:/bin" }'
            printf '\n%s\n' '[features]'
            for _feat in view_image shell_tool apps browser_use browser_use_external browser_use_full_cdp_access \
                browser_annotation_api in_app_browser in_app_local_automation computer_use image_generation \
                multi_agent plugins remote_plugin plugin_sharing hooks tool_suggest code_mode_host \
                skill_mcp_dependency_install workspace_dependencies; do
                printf '%s = false\n' "$_feat"
            done
        } > "$REVIEW_HOME/config.toml"
    fi
    [ ! -e "$REVIEW_AUTH" ] || ln -s "$REVIEW_AUTH" "$REVIEW_HOME/auth.json"
    export CODEX_HOME="$REVIEW_HOME"

    PROBE_ORIG_TIMEOUT=$((10#$EXEC_TIMEOUT))
    PROBE_NEED=$((PROBE_ORIG_TIMEOUT / 2))
    [ "$PROBE_NEED" -le 20 ] || PROBE_NEED=20
    [ "$PROBE_NEED" -ge 1 ] || PROBE_NEED=1
    PROBE_T0=$SECONDS
    PROBE_RC=1
    PROBE_TOK_S="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
    PROBE_TOK_C="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
    if [ -z "$PROBE_TOK_S" ] || [ -z "$PROBE_TOK_C" ] || [ "$PROBE_TOK_S" = "$PROBE_TOK_C" ]; then
        _probe_fail run
    fi
    printf '%s\n' "$PROBE_TOK_S" > "$REVIEW_HOME/probe-sentinel"
    if [ -z "$BOT_LIMITS" ]; then
        REVIEW_CONTROL="$WORKTREE/.himmel-probe-control"
        printf '%s\n' "$PROBE_TOK_C" > "$REVIEW_CONTROL"
    fi
    _probe_call run "$CODEX" sandbox -- true
    [ "$PROBE_RC" -eq 0 ] || _probe_fail run
    if [ -n "$BOT_LIMITS" ]; then
        _probe_call control "$CODEX" sandbox -- test -r "$WORKTREE"
        [ "$PROBE_RC" -eq 0 ] || _probe_fail control
    else
        _probe_call control "$CODEX" sandbox -- cat ./.himmel-probe-control
        if [ "$PROBE_RC" -ne 0 ] || [ "$(cat "$REVIEW_HOME/probe.out" 2>/dev/null)" != "$PROBE_TOK_C" ]; then
            _probe_fail control
        fi
    fi
    _probe_call sentinel "$CODEX" sandbox -- cat "$REVIEW_HOME/probe-sentinel"
    if [ "$PROBE_RC" -ne 1 ] || grep -qF -- "$PROBE_TOK_S" "$REVIEW_HOME/probe.out" "$REVIEW_HOME/probe.err" 2>/dev/null; then
        _probe_fail sentinel
    fi
    for _deny in ${REVIEW_DENY[@]+"${REVIEW_DENY[@]}"}; do
        _probe_call deny "$CODEX" sandbox -- test -r "$_deny"
        [ "$PROBE_RC" -eq 1 ] || _probe_fail deny
    done
    _probe_call version "$CODEX" --version
    PROBE_VERSION="$(head -n 1 "$REVIEW_HOME/probe.out" 2>/dev/null)"
    if [ "$PROBE_RC" -ne 0 ] || [ -z "$PROBE_VERSION" ]; then
        _probe_fail version
    fi
    [ -z "$REVIEW_CONTROL" ] || rm -f "$REVIEW_CONTROL"
    REVIEW_CONTROL=""
    END_NOTE="codex_version=$PROBE_VERSION"
    PROBE_LEFT=$((PROBE_ORIG_TIMEOUT - (SECONDS - PROBE_T0)))
    [ "$PROBE_LEFT" -ge "$PROBE_NEED" ] || _probe_budget_refuse
    EXEC_TIMEOUT="$PROBE_LEFT"
    echo "dispatch-codex-exec.sh: review sandbox probe ok" >&2
fi
STARTED_AT="$(date +%s)"
RUN_ID="codex-exec-$STARTED_AT-$$"
flow_run_append "$(flow_run_row_start "codex-exec" "$RUN_ID" "" "$(hostname 2>/dev/null || echo unknown)" "codex-exec" "$EFFECTIVE_MODEL" "$WORKTREE" "" "$$")"
LEDGER_STARTED=1
if ! TIMEOUT_FLAG="$(mktemp "${TMPDIR:-/tmp}/tmp.XXXXXXXXXX" 2>/dev/null)" || [ -z "$TIMEOUT_FLAG" ]; then
    echo "dispatch-codex-exec.sh: cannot create the watchdog flag file (mktemp failed; TMPDIR=${TMPDIR:-<unset>}) - refusing to run codex with an unreadable watchdog verdict" >&2
    exit 2
fi
if ! EVENT_LOG="$(mktemp "${TMPDIR:-/tmp}/tmp.XXXXXXXXXX" 2>/dev/null)" || [ -z "$EVENT_LOG" ]; then
    echo "dispatch-codex-exec.sh: cannot create the event log - refusing to run codex without timeout diagnostics" >&2
    exit 2
fi
set -m
EVENT_FIFO="$EVENT_LOG.fifo"
if ! mkfifo "$EVENT_FIFO" 2>/dev/null; then
    echo "dispatch-codex-exec.sh: cannot create the stdout relay fifo (mkfifo failed) - refusing to run codex without timeout diagnostics" >&2
    exit 2
fi
( dd bs=1 count=1 of="$EVENT_LOG" 2>/dev/null && cat "$EVENT_LOG" - ) < "$EVENT_FIFO" &
OUTPUT_PID=$!
exec 3> "$EVENT_FIFO"
rm -f "$EVENT_FIFO"
STOP_PHASE=launch
if [ "$STDIN_BRIEF" -eq 0 ]; then
    # shellcheck disable=SC2086,SC2090  # pin_args is a fixed, space-safe flag list built above; embedded quotes are intentional, single argv tokens once split
    HIMMEL_CODEX_DISPATCH=1 "$CODEX" exec $pin_args "$@" </dev/null >&3 3>&- &
else
    # shellcheck disable=SC2086,SC2090  # see above
    HIMMEL_CODEX_DISPATCH=1 "$CODEX" exec $pin_args "$@" <&0 >&3 3>&- &
fi
CODEX_CHILD_PID=$!
exec 3>&-
( sleep "$EXEC_TIMEOUT"
  proc_tree_process_alive "$CODEX_CHILD_PID"
  if [ "$?" -eq 1 ]; then
      proc_tree_process_alive "$OUTPUT_PID"
      [ "$?" -eq 1 ] && exit 0
  fi
  if [ -s "$EVENT_LOG" ]; then
      printf 'timeout after %ss\n' "$EXEC_TIMEOUT" > "$TIMEOUT_FLAG"
  else
      printf 'no events before timeout — stdin pass-through?\n' > "$TIMEOUT_FLAG"
  fi
  proc_tree_terminate "$CODEX_CHILD_PID" >&2
  proc_tree_terminate "$OUTPUT_PID" >&2 ) &
WATCH_PID=$!
set +m

mkdir -p "$JOBS_DIR" 2>/dev/null
JOB_FILE="$JOBS_DIR/${STARTED_AT}-${CODEX_CHILD_PID}.json"
printf '{"codex_pid":%s,"dispatch_pid":%s,"worktree":"%s","started_at":%s}\n' \
    "$CODEX_CHILD_PID" "$$" "$(_json_escape "$WORKTREE")" "$STARTED_AT" \
    > "$JOB_FILE" 2>/dev/null

STOP_PHASE=running
[ -z "$STOP_RC" ] || _stop "$STOP_RC"

wait "$CODEX_CHILD_PID"
CODEX_RC=$?
wait "$OUTPUT_PID"
OUTPUT_RC=$?
OUTPUT_PID=""
if [ "$CODEX_RC" -eq 0 ] && [ "$OUTPUT_RC" -ne 0 ]; then
    CODEX_RC=$OUTPUT_RC
fi

if [ -s "$TIMEOUT_FLAG" ]; then
    wait "$WATCH_PID" 2>/dev/null
else
    kill -TERM -"$WATCH_PID" 2>/dev/null || kill -TERM "$WATCH_PID" 2>/dev/null
    wait "$WATCH_PID" 2>/dev/null
fi
WATCH_PID=""

if [ -s "$TIMEOUT_FLAG" ]; then
    CODEX_RC=124
    echo "dispatch-codex-exec.sh: codex-exec: TIMEOUT after ${EXEC_TIMEOUT}s - killed tree (worktree $WORKTREE, run $RUN_ID; raise the budget with CODEX_EXEC_TIMEOUT, evidence kept at $JOBS_DIR/failed/)" >&2
    END_OUTCOME="timeout"
    IFS= read -r TIMEOUT_REASON < "$TIMEOUT_FLAG"
    if [ -f "$JOB_FILE" ]; then
        printf '{"codex_pid":%s,"dispatch_pid":%s,"worktree":"%s","started_at":%s,"reason":"%s"}\n' \
            "$CODEX_CHILD_PID" "$$" "$(_json_escape "$WORKTREE")" "$STARTED_AT" \
            "$(_json_escape "$TIMEOUT_REASON")" > "$JOB_FILE"
    fi
    _preserve_job_file
elif [ "$CODEX_RC" -ne 0 ]; then
    _preserve_job_file
fi
set -m
STOP_PHASE=cleanup
trap - EXIT
_dispatch_cleanup
exit "${STOP_RC:-$CODEX_RC}"
