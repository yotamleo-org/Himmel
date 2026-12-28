#!/usr/bin/env bash
# auto-arm-on-subagent-cap.sh — PostToolUse hook: auto-arm a resume when the
# usage cap surfaces as a subagent (Agent tool) result text.
#
# WHY: The PreToolUse hook auto-arm-on-cap.sh detects the cap through the
# statusline usage cache. But when the cap hits MID-AGENT-WAVE the session's
# own tool calls keep succeeding while the SUBAGENTS return
# "You have hit your session limit" as their tool RESULT text. The PreToolUse
# hook never fires on a successful call and the statusline cache (frozen at
# session start on this setup) reads low — so the cap can land with NO armed
# resume and NO handover (observed 2026-06-10/11, chunk-3 session).
#
# This hook closes that gap: it fires AFTER every Agent tool call, scans the
# result for the session-limit sentinel strings, and if found triggers the
# same arm + one-shot-block path as auto-arm-on-cap.sh.
#
# Detection sentinels (case-insensitive, substring match on raw result text):
#   "You have hit your session limit"    — primary subagent cap string
#   "usage limit reached"                — alternate Claude cap phrasing
# Deliberately NO broader "claude usage limit" variant: a research subagent
# whose legitimate result text merely DISCUSSES Claude usage limits must not
# trip a spurious one-shot block + arm (verification CR on PR #452).
#
# Input: PostToolUse JSON on stdin:
#   { "session_id": "...", "tool_name": "Agent",
#     "tool_input": {...}, "tool_response": { "type": "tool_result",
#       "content": "You have hit your session limit ..." } }
# The tool_response.content may be a string or an array; both are scanned.
#
# Output / exit semantics (same WATCHDOG contract as auto-arm-on-cap.sh):
#   - exit 0 → allow / no action (disabled, wrong tool, no sentinel, already
#               fired this session, arm succeeded).
#   - exit 1 → allow; stderr surfaces. Watchdog MALFUNCTION (missing arm bin,
#               snapshot unwritable everywhere, py-armor missing, arm failed).
#   - exit 2 → block this one tool call; stderr fed to the model. Cap detected
#               — resume armed (or already armed); write a handover NOW. One-
#               shot per session to avoid blocking every remaining subagent.
#
# Env knobs (all optional):
#   AUTO_ARM_DISABLE=1           kill switch (shared with auto-arm-on-cap.sh)
#   AUTO_ARM_SUBAGENT_DISABLE=1  extra kill switch for this hook only
#   AUTO_ARM_STATE_DIR           throttle/fired marker dir (default /tmp/claude)
#   AUTO_ARM_BIN                 arm-resume.sh override (tests stub this)
#   CLAUDE_PROJECT_DIR           project root (library lookup + git state)
set -euo pipefail

warn() { echo "auto-arm-on-subagent-cap: $*" >&2; }

t3_thread=0
[ "${CLAUDE_CODE_ENTRYPOINT:-}" = t3-code ] && [ "${HIMMEL_ARMED_RELAUNCH:-}" != 1 ] && t3_thread=1
t3_wake_steps() {
    echo "ACTION REQUIRED, now:"
    echo "1. Schedule this thread's own wake with T3's scheduled task: load mcp__t3-code__schedule_task (ToolSearch),"
    echo "   then call it with schedule {\"type\":\"once\",\"runAt\":\"<ISO time, $1>\"}, bindToCurrentThread true and"
    echo "   prompt \"$2\""
    echo "   This is the operator's standing auto-resume, so it needs no further yes."
    echo "2. Write a full handover NOW, finish or park the in-flight step, then end the turn."
    echo "No such tool here? Say so in the handover. Do not start a terminal Claude."
    echo "Wake already scheduled for this window? Carry on and schedule no second one."
}
t3_note_ask() {
    local n=0 line me="$$.$RANDOM"
    printf '%s\n' "$me" 2>/dev/null >> "$1.asks" || return 1
    while IFS= read -r line; do n=$((n + 1)); [ "$line" != "$me" ] || break; done < "$1.asks"
    [ "$n" -lt 3 ] || : 2>/dev/null > "$1"
    [ "$n" -le 3 ] || return 2
}

payload=""
IFS= read -t 5 -r payload 2>/dev/null || true

[ "${AUTO_ARM_DISABLE:-0}" = "1" ] && exit 0
[ "${AUTO_ARM_SUBAGENT_DISABLE:-0}" = "1" ] && exit 0

hook_dir=$(cd "$(dirname "$0")" && pwd)
project_dir="${CLAUDE_PROJECT_DIR:-}"
# shellcheck source=/dev/null
{ [ -r "$hook_dir/../lib/prim.sh" ] && . "$hook_dir/../lib/prim.sh"; } 2>/dev/null || true

_py_lib="$hook_dir/../lib/py-armor.sh"
[ -f "$_py_lib" ] || _py_lib="$project_dir/scripts/lib/py-armor.sh"
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
if ! { [ -r "$_py_lib" ] && . "$_py_lib"; } 2>/dev/null; then
    warn "MALFUNCTION: cannot source py-armor.sh (tried $hook_dir/../lib and \$CLAUDE_PROJECT_DIR/scripts/lib)"
    exit 1
fi

STATE_DIR="${AUTO_ARM_STATE_DIR:-/tmp/claude}"
ARM_BIN="${AUTO_ARM_BIN:-$hook_dir/../handover/arm-resume.sh}"

[ -z "$payload" ] && exit 0

mkdir -p "$STATE_DIR" 2>/dev/null || { warn "MALFUNCTION: cannot create state dir $STATE_DIR"; exit 1; }
parse_out="$STATE_DIR/auto-arm-sub-parse.$$"
payload_tmp="$STATE_DIR/auto-arm-sub-payload.$$"
printf '%s\n' "$payload" > "$payload_tmp" 2>/dev/null || true
set +e
py_armor - "$payload_tmp" <<'PY' >"$parse_out" 2>/dev/null
import json, sys
try:
    with open(sys.argv[1]) as f:
        data = json.load(f)
except Exception:
    print("SKIP")
    sys.exit(0)
if not isinstance(data, dict):
    print("SKIP")
    sys.exit(0)
tool = (data.get("tool_name") or "").strip()
if tool != "Agent":
    print("NOT_AGENT")
    sys.exit(0)
resp = data.get("tool_response") or {}
# tool_response may be {"type":"tool_result","content":"..."} or
# {"type":"tool_result","content":[...]} or the response object itself.
content = resp.get("content") if isinstance(resp, dict) else resp
if content is None:
    # Try top-level output field used in some hook versions
    content = data.get("output") or ""
if isinstance(content, list):
    parts = []
    for item in content:
        if isinstance(item, dict):
            parts.append(item.get("text") or item.get("content") or "")
        elif isinstance(item, str):
            parts.append(item)
    content = "\n".join(str(p) for p in parts)
if not isinstance(content, str):
    content = str(content)
# Strip tabs from sid: a malformed session_id with a tab would corrupt the
# tab-delimited output format and break the fired_marker key, causing the
# one-shot dedup to fail (second sentinel → second block instead of pass).
sid = (data.get("session_id") or "nosession").strip().replace("\t", "")[:12]
if not sid:
    sid = "nosession"
# tab-delimit: AGENT_RESULT<TAB>sid<TAB>content
# Strip tabs from content too (safe: sentinel patterns never contain tabs).
print("AGENT_RESULT\t" + sid + "\t" + content.replace("\n", " ").replace("\r", " ").replace("\t", " "))
PY
parse_rc=$?
set -e
parse_line=$(head -1 "$parse_out" 2>/dev/null || echo "")
rm -f "$parse_out" "$payload_tmp" 2>/dev/null || true

if [ "$parse_rc" -ne 0 ] || [ -z "$parse_line" ]; then
    exit 0
fi

case "$parse_line" in
    NOT_AGENT|SKIP) exit 0 ;;
    AGENT_RESULT*) ;;
    *) exit 0 ;;
esac

sid=$(printf '%s' "$parse_line" | cut -f2)
result_text=$(printf '%s' "$parse_line" | cut -f3-)

[ -z "$sid" ] && sid="nosession"

cap_detected=0
lowered=$(printf '%s' "$result_text" | tr '[:upper:]' '[:lower:]')
# shellcheck disable=SC2016  # literal sed patterns — no expansion wanted
stripped=$(printf '%s' "$lowered" | sed 's/`[^`]*`//g; s/"[^"]*"//g') || stripped="$lowered"
case "$stripped" in
    *"you have hit your session limit"*) cap_detected=1 ;;
    *"usage limit reached"*) cap_detected=1 ;;
esac
[ "$cap_detected" = "0" ] && exit 0

fired_key=$(printf 'sub-%s' "$sid" | tr -c 'A-Za-z0-9._-' '-')
fired_marker="$STATE_DIR/auto-arm-fired-$fired_key"
[ -f "$fired_marker" ] && exit 0

cwd_repo=""
branch=""
dirty=""
if [ -n "$project_dir" ]; then
    cwd_repo=$(git -C "$project_dir" rev-parse --show-toplevel 2>/dev/null || echo "$project_dir")
    branch=$(git -C "$project_dir" branch --show-current 2>/dev/null || echo "")
    dirty=$(git -C "$project_dir" status --short 2>/dev/null | head -20 || echo "")
fi

resolve_snapshot_dir() {
    local dir="" lib
    lib="$hook_dir/../lib/handover-path.sh"
    [ -f "$lib" ] || lib="$project_dir/scripts/lib/handover-path.sh"
    if [ -f "$lib" ]; then
        # shellcheck disable=SC1091
        if . "$hook_dir/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
        set +e
        # shellcheck source=../lib/handover-path.sh
        # shellcheck disable=SC1090,SC1091
        dir=$( (cd "$hook_dir" 2>/dev/null && . "$lib" 2>/dev/null && handover_root 2>/dev/null) ) || dir=""
        set -e
    fi
    [ -n "$dir" ] || dir="$STATE_DIR"
    printf '%s\n' "$dir"
}

snapshot_dir=$(resolve_snapshot_dir)
ts=$(date -u +%Y%m%dT%H%M%SZ)

write_snapshot() {
    {
        echo "---"
        echo "type: handover"
        echo "task: auto-arm subagent-cap snapshot (in-flight subagent hit session limit)"
        echo "created: $ts"
        echo "armed-by: auto-arm-on-subagent-cap hook"
        [ -n "$cwd_repo" ] && echo "resume_cwd: $cwd_repo"
        echo "---"
        echo
        echo "# Auto-armed resume — subagent hit usage cap mid-wave"
        echo
        echo "The auto-arm-on-subagent-cap hook detected the session-limit"
        echo "sentinel in an Agent tool result. The main-loop is still responsive but"
        echo "subagents are capped — further Agent dispatches will fail with the same"
        echo "message until the cap resets."
        echo
        echo "## Mechanical state at arm time"
        echo
        echo "- repo: ${cwd_repo:-unknown}"
        echo "- branch: ${branch:-unknown}"
        echo "- dirty files (first 20):"
        if [ -n "$dirty" ]; then
            printf '%s\n' "$dirty" | sed 's/^/    /'
        else
            echo "    (clean or unknown)"
        fi
        echo
        echo "## Resume instructions"
        echo
        echo "1. Run /handover-resume-armed to surface the origin session's transcript + stop point."
        echo "2. Check TaskList / the session's task tracking for in-flight work."
        echo "3. Check git status across .claude/worktrees/ for uncommitted work."
        echo "4. A richer operator-facing handover may exist next to this file"
        echo "   (the origin session was told to write one when this fired)."
    } > "$1" 2>/dev/null
}

snapshot="$snapshot_dir/auto-arm-status-$fired_key.md"
if ! write_snapshot "$snapshot"; then
    snapshot="$STATE_DIR/auto-arm-status-$fired_key.md"
    if ! write_snapshot "$snapshot"; then
        _tmp_snap_dir=""
        if _tmp_snap_dir=$(tmpdir 2>/dev/null); then
            snapshot="$_tmp_snap_dir/auto-arm-status-$fired_key.md"
        fi
        if [ -z "$_tmp_snap_dir" ] || ! write_snapshot "$snapshot"; then
            warn "MALFUNCTION: cannot write status snapshot anywhere ($snapshot_dir, $STATE_DIR, or tmpdir)"
            exit 1
        fi
    fi
fi

if [ "$t3_thread" = 1 ]; then
    ask=0
    t3_note_ask "$fired_marker" || ask=$?
    [ "$ask" != 2 ] || exit 0
    if [ "$ask" != 0 ]; then
        warn "cannot write the marker $fired_marker.asks. Snapshot: $snapshot. Schedule this thread's wake, write a handover and wind down."
        exit 1
    fi
    {
        echo "auto-arm-on-subagent-cap: in-flight subagent returned session-limit sentinel. This is a T3 Code thread, so NO terminal Claude was started."
        echo "Status snapshot: $snapshot"
        t3_wake_steps "2 minutes after the reset the Agent result names, 5 hours from now if it names none" "The usage window has reset. Continue from the handover written before this wake, else from $snapshot"
    } >&2
    exit 2
fi

if [ ! -f "$ARM_BIN" ]; then
    warn "MALFUNCTION: arm-resume not found at $ARM_BIN; snapshot written to $snapshot but NOT armed"
    exit 1
fi
set +e
arm_out=$(bash "$ARM_BIN" --dedup-any --time smart --handover "$snapshot" 2>&1)
arm_rc=$?
set -e

case "$arm_rc" in
    0|3)
        touch "$fired_marker" 2>/dev/null || true
        armed_word="RESUME ARMED (--time smart)"
        [ "$arm_rc" = "3" ] && armed_word="a resume is ALREADY armed (dedup)"
        {
            echo "auto-arm-on-subagent-cap: in-flight subagent returned session-limit sentinel — ${armed_word}."
            echo "Status snapshot: $snapshot"
            echo "ACTION REQUIRED: write a full handover NOW (it will be picked up on resume),"
            echo "finish or park the in-flight step, then wind down. This block fires once;"
            echo "your next tool call will proceed."
        } >&2
        exit 2
        ;;
    *)
        warn "MALFUNCTION: arm-resume.sh failed (rc=$arm_rc); snapshot at $snapshot. Output: $arm_out"
        exit 1
        ;;
esac
