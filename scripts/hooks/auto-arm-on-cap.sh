#!/usr/bin/env bash
# auto-arm-on-cap.sh — PreToolUse hook: auto-arm a resume when the usage
# bank nears the cap (the detect half).
#
# ROOT CAUSE this kills: a session hits the usage cap mid-run with NO
# armed resume and NO status handover written — the operator wakes up to
# a cold, stateless restart. Prose ("remember to arm before cap") does
# not enforce; this hook does, structurally:
#
#   1. Every PreToolUse, throttled to one real check per
#      $AUTO_ARM_CHECK_INTERVAL (default 60s; the throttle costs one
#      stat() on the fast path).
#   2. Reads the claude-statusline usage cache (same source
#      resume-slot.sh / cap-reset-time.sh consume). MISSING cache →
#      quiet no-op (maybe no statusline is installed at all). STALE
#      cache → quiet no-op too, but NOT indefinitely: the
#      hook firing proves the session is LIVE, so a cache frozen past
#      $AUTO_ARM_STALE_ESCALATE_AGE across >= $AUTO_ARM_STALE_MIN_CHECKS
#      consecutive real checks means the statusline writer is not
#      refreshing and usage is INVISIBLE — the cap can land with no
#      armed resume (observed 2026-06-10/11). NOTE: on this setup that
#      is the NORM, not a freak malfunction — the statusline's
#      stdin-rates path never rewrites the cache during a live session,
#      so the cache freezes at session start and EVERY long session
#      crosses this bound; expect routine escalations until the
#      upstream statusline fix lands. The escalation fires
#      ONCE per frozen-cache mtime PER SESSION (each concurrent or
#      subsequent live session gets its own one-shot wind-down block;
#      the ARM itself stays globally deduped via arm-resume rc=3):
#      one-shot exit-2 block + SAFETY ARM at the stale cache's
#      five_hour resets_at when still in the future (a stale slot beats
#      no arm), else now+5h. The explicit HH:MM matters: --time smart
#      reads the SAME wedged cache and fail-closes on age>3600s, so
#      detect and recover would die together (the 2026-06-10 chain).
#   3. When ANY window's utilization >= $AUTO_ARM_THRESHOLD (or 90/100):
#      a. writes a mechanical status snapshot into the handover root
#         (resolved via scripts/lib/handover-path.sh; falls back to the
#         state dir if the root is unresolvable OR unwritable — the arm
#         matters more than the snapshot's address),
#      b. invokes arm-resume.sh --time smart --handover <snapshot>
#         (usage-aware slot: ASAP if quota-gauge returns, else the binding
#         window's reset — resume-slot.sh owns that logic),
#      c. BLOCKS the current tool call ONCE (exit 2) so the model is
#         told loudly: resume is armed, write a full handover NOW and
#         wind down. The fired marker is keyed per cap window AND per
#         session, so every concurrent session gets its own one-shot
#         block while arm-resume's HIMMEL-Resume-* dedup keeps the
#         scheduler at one job.
#   4. arm-resume rc=3 (a HIMMEL-Resume-* job already exists) counts as
#      success — the goal (a queued resume) is already met; the hook notes
#      that and allows the tool call. Any other arm failure surfaces
#      (exit 1 — non-blocking, stderr shown) and
#      retries next interval; after $AUTO_ARM_MAX_ARM_FAILURES
#      consecutive failures it escalates to the one-shot exit-2 block
#      anyway, telling the model the safety net is torn and to arm
#      manually. The snapshot is keyed per window+session and
#      overwritten in place on retries — no per-interval file spam.
#
# Boundary vs the supervisor: the supervisor parks the OWNER
# (telegram bridge) relaunch at cap reset. This hook arms a WORK-session
# resume. Both funnel through arm-resume.sh's HIMMEL-Resume-* dedup, so
# they cannot double-book the scheduler.
#
# Input: PreToolUse JSON on stdin. Read ONLY on the trip path (for
# session_id); the fast path leaves stdin untouched.
#
# Output / exit semantics (NON-STANDARD for this directory — this is a
# WATCHDOG, not a guard; see scripts/hooks/CLAUDE.md "fail-closed"
# convention, which this hook deliberately inverts):
#   - exit 0 → allow. Quiet for absence-of-signal paths (disabled,
#              throttled, no/unreadable cache, stale cache below the
#              escalation bound, below threshold, already fired this
#              window / already escalated this wedge by THIS session).
#              Non-Claude lane pass-through and arm-resume dedup emit a
#              one-line stderr note.
#   - exit 1 → allow; stderr surfaces to the user. Watchdog-MALFUNCTION
#              paths (cannot write state, python3 missing/crashed,
#              snapshot unwritable everywhere, arm-resume missing or
#              failing). A broken watchdog must be seen, not whisper
#              into a discarded stream. Also the nosession dedup skip:
#              with no session_id every session shares ONE escalated
#              marker, so "already escalated" may be suppressing a
#              sibling's wind-down notice — that skip stays visible.
#   - exit 2 → block this one tool call; stderr fed to the model
#              (resume armed / arm UNFIXABLE — write a handover now).
#              One-shot per session, keyed by cap window
#              (threshold trip) or wedge mtime (stale escalation).
#
# Env knobs (all optional):
#   AUTO_ARM_DISABLE=1          kill switch (set in the launching shell)
#   AUTO_ARM_THRESHOLD          % that trips the arm (five_hour 90, week 100).
#                               INDEPENDENT of the slot-resolution wall
#                               RESUME_SLOT_THRESHOLD (resume-slot.sh, same
#                               defaults), which decides ASAP-vs-wait once
#                               this hook has tripped. Raising one does NOT
#                               raise the other — set both.
#   AUTO_ARM_CACHE              usage-cache path override
#   AUTO_ARM_STATE_DIR          throttle/fired marker dir (default /tmp/claude)
#   AUTO_ARM_CHECK_INTERVAL     seconds between real checks (default 60)
#   AUTO_ARM_MAX_CACHE_AGE      max cache age seconds (default 300)
#   AUTO_ARM_MAX_ARM_FAILURES   consecutive arm failures before the
#                               escalation block (default 3)
#   AUTO_ARM_STALE_ESCALATE_AGE cache age (s) past which staleness stops
#                               being a quiet no-op (default 1800)
#   AUTO_ARM_STALE_MIN_CHECKS   consecutive stale real checks before the
#                               safety arm fires (default 3)
#   AUTO_ARM_BIN                arm-resume.sh override (tests stub this)
set -uo pipefail

warn() { echo "auto-arm-on-cap: $*" >&2; }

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

[ "${AUTO_ARM_DISABLE:-0}" = "1" ] && exit 0

hook_dir=$(cd "$(dirname "$0")" && pwd)
project_dir="${CLAUDE_PROJECT_DIR:-}"
_sl_lib="$hook_dir/../lib/session-lane.sh"
[ -f "$_sl_lib" ] || _sl_lib="$project_dir/scripts/lib/session-lane.sh"
# shellcheck source=../lib/session-lane.sh
# shellcheck disable=SC1090,SC1091
if { [ -r "$_sl_lib" ] && . "$_sl_lib"; } 2>/dev/null; then  # fail-open-ok: watchdog, a missing lane lib must never block the tool call
    if non_claude_lane=$(session_lane_signal); then
        warn "non-Claude lane detected ($non_claude_lane); passing through"
        exit 0
    fi
else
    warn "cannot source session-lane.sh (tried $hook_dir/../lib and \$CLAUDE_PROJECT_DIR/scripts/lib); lane check skipped"
fi
# shellcheck source=/dev/null
{ [ -r "$hook_dir/../lib/prim.sh" ] && . "$hook_dir/../lib/prim.sh"; } 2>/dev/null || true

_qg_lib="$hook_dir/../lib/quota-gauge-ledger.sh"
[ -f "$_qg_lib" ] || _qg_lib="$project_dir/scripts/lib/quota-gauge-ledger.sh"
# shellcheck source=../lib/quota-gauge-ledger.sh
# shellcheck disable=SC1090,SC1091
{ [ -r "$_qg_lib" ] && . "$_qg_lib"; } 2>/dev/null || true  # fail-open-ok: watchdog — a missing/unreadable ledger lib must never block the tool call this hook is watching (scripts/hooks/CLAUDE.md fail-open-vs-fail-closed rule)
quota_gauge_note_claude() {
    command -v quota_gauge_append >/dev/null 2>&1 || return 0
    quota_gauge_append "$(quota_gauge_row claude "$@")" 2>/dev/null || true
    return 0
}

_py_lib="$hook_dir/../lib/py-armor.sh"
[ -f "$_py_lib" ] || _py_lib="$project_dir/scripts/lib/py-armor.sh"
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
if ! { [ -r "$_py_lib" ] && . "$_py_lib"; } 2>/dev/null; then
    warn "MALFUNCTION: cannot source py-armor.sh (tried $hook_dir/../lib and \$CLAUDE_PROJECT_DIR/scripts/lib)"
    exit 1
fi

THRESHOLD="${AUTO_ARM_THRESHOLD:-90}"
WEEK_THRESHOLD="${AUTO_ARM_THRESHOLD:-100}"
CACHE_PATH="${AUTO_ARM_CACHE:-/tmp/claude/statusline-usage-cache.json}"
STATE_DIR="${AUTO_ARM_STATE_DIR:-/tmp/claude}"
CHECK_INTERVAL="${AUTO_ARM_CHECK_INTERVAL:-60}"
MAX_CACHE_AGE="${AUTO_ARM_MAX_CACHE_AGE:-300}"
MAX_ARM_FAILURES="${AUTO_ARM_MAX_ARM_FAILURES:-3}"
STALE_ESCALATE_AGE="${AUTO_ARM_STALE_ESCALATE_AGE:-1800}"
STALE_MIN_CHECKS="${AUTO_ARM_STALE_MIN_CHECKS:-3}"
ARM_BIN="${AUTO_ARM_BIN:-$hook_dir/../handover/arm-resume.sh}"

case "$THRESHOLD" in ''|*[!0-9.]*|*.*.*) THRESHOLD=90; WEEK_THRESHOLD=100 ;; esac
awk -v t="$THRESHOLD" 'BEGIN { exit !(t >= 0 && t <= 100) }' || { THRESHOLD=90; WEEK_THRESHOLD=100; }
case "$CHECK_INTERVAL" in ''|*[!0-9]*) CHECK_INTERVAL=60 ;; esac
case "$MAX_CACHE_AGE" in ''|*[!0-9]*) MAX_CACHE_AGE=300 ;; esac
case "$MAX_ARM_FAILURES" in ''|*[!0-9]*) MAX_ARM_FAILURES=3 ;; esac
case "$STALE_ESCALATE_AGE" in ''|*[!0-9]*) STALE_ESCALATE_AGE=1800 ;; esac
case "$STALE_MIN_CHECKS" in ''|*[!0-9]*) STALE_MIN_CHECKS=3 ;; esac

last_check="$STATE_DIR/auto-arm-last-check"
now=$(date +%s)
if [ -f "$last_check" ]; then
    lc_mtime=$(py_armor_mtime "$last_check")
    if [ -n "$lc_mtime" ] && [ $((now - lc_mtime)) -lt "$CHECK_INTERVAL" ]; then
        exit 0
    fi
fi
mkdir -p "$STATE_DIR" 2>/dev/null || { warn "MALFUNCTION: cannot create state dir $STATE_DIR"; exit 1; }
touch "$last_check" 2>/dev/null || true
find "$STATE_DIR" -maxdepth 1 \( -name 'auto-arm-fired-*' -o -name 'auto-arm-failcount-*' -o -name 'auto-arm-status-*.md' -o -name 'auto-arm-py-*' -o -name 'auto-arm-sid-out*' -o -name 'auto-arm-stale-*' \) -mtime +8 -delete 2>/dev/null || true

resolve_snapshot_dir() {
    local dir="" lib
    lib="$hook_dir/../lib/handover-path.sh"
    [ -f "$lib" ] || lib="$project_dir/scripts/lib/handover-path.sh"
    if [ -f "$lib" ]; then
        # shellcheck disable=SC1091
        if . "$hook_dir/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
        # shellcheck source=../lib/handover-path.sh
        # shellcheck disable=SC1090,SC1091
        dir=$( (cd "$hook_dir" 2>/dev/null && . "$lib" 2>/dev/null && handover_root 2>/dev/null) ) || dir=""
    fi
    [ -n "$dir" ] || dir="$STATE_DIR"
    printf '%s\n' "$dir"
}

collect_git_state() {
    cwd_repo=""
    branch=""
    dirty=""
    if [ -n "$project_dir" ]; then
        cwd_repo=$(git -C "$project_dir" rev-parse --show-toplevel 2>/dev/null || echo "$project_dir")
        branch=$(git -C "$project_dir" branch --show-current 2>/dev/null || echo "")
        dirty=$(git -C "$project_dir" status --short 2>/dev/null | head -20 || echo "")
    fi
}

read_session_id() {
    local payload sid_out
    payload=""
    IFS= read -t 5 -r payload 2>/dev/null || true
    sid_out="$STATE_DIR/auto-arm-sid-out.$$"
    printf '%s' "$payload" | py_armor -c 'import json,sys
try: print(json.load(sys.stdin).get("session_id") or "nosession")
except Exception: print("nosession")' >"$sid_out" 2>/dev/null
    sid=$(head -1 "$sid_out" 2>/dev/null || echo "")
    rm -f "$sid_out" 2>/dev/null || true
    [ -n "$sid" ] || sid="nosession"
    sid=$(printf '%.12s' "$sid")
    if [ "$sid" = "nosession" ]; then
        warn "no session_id in hook payload — per-session one-shot degrades to first-session-only"
    fi
}

[ -f "$CACHE_PATH" ] || exit 0
cache_mtime=$(py_armor_mtime "$CACHE_PATH")
[ -n "$cache_mtime" ] || exit 0
cache_age=$((now - cache_mtime))
stale_count_file="$STATE_DIR/auto-arm-stale-count"
if [ "$cache_age" -gt "$MAX_CACHE_AGE" ]; then
    if [ "$cache_age" -le "$STALE_ESCALATE_AGE" ]; then
        exit 0
    fi
    read_session_id
    stale_key=$(printf '%s-%s' "$cache_mtime" "$sid" | tr -c 'A-Za-z0-9._-' '-')
    stale_marker="$STATE_DIR/auto-arm-stale-escalated-$stale_key"
    if [ -f "$stale_marker" ]; then
        if [ "$sid" = "nosession" ]; then
            warn "stale escalation already delivered to another session; session_id unavailable — sharing one wind-down notice"
            exit 1
        fi
        exit 0
    fi
    stale_count=$(cat "$stale_count_file" 2>/dev/null || echo 0)
    case "$stale_count" in ''|*[!0-9]*) stale_count=0 ;; esac
    stale_count=$((stale_count + 1))
    if ! printf '%s' "$stale_count" > "$stale_count_file" 2>/dev/null; then
        warn "cannot persist stale counter at $stale_count_file — escalating immediately"
        stale_count="$STALE_MIN_CHECKS"
    fi
    [ "$stale_count" -lt "$STALE_MIN_CHECKS" ] && exit 0

    if [ "${AUTO_ARM_SAFETY_CHILD:-}" = "1" ]; then
        : > "$stale_marker" 2>/dev/null || true
        rm -f "$stale_count_file" 2>/dev/null || true
        warn "STATUSLINE WEDGED again (cache frozen ${cache_age}s) and this session IS an auto-arm safety child (AUTO_ARM_SAFETY_CHILD=1) — NOT arming another resume (depth limit). Wind down instead: verify/commit in-flight work, write a short operator briefing, then STOP. Do not start backlog work and do not arm."
        exit 1
    fi

    quota_gauge_note_claude "invisible" "" "" "" "statusline usage cache wedged"

    command -v python3 >/dev/null 2>&1 || { warn "MALFUNCTION: python3 missing — stale-cache safety arm impossible"; exit 1; }
    stale_slot_out="$STATE_DIR/auto-arm-stale-slot"
    py_armor - "$CACHE_PATH" "$THRESHOLD" "$WEEK_THRESHOLD" <<'PY' >"$stale_slot_out" 2>/dev/null
import json, sys, datetime
now = datetime.datetime.now().astimezone()
target = now + datetime.timedelta(hours=5)
source = "now+5h fallback (cached resets_at past/absent)"
try:
    limits = {"five_hour": float(sys.argv[2]), "seven_day": float(sys.argv[3])}
    lo = now + datetime.timedelta(seconds=120)
    hi = now + datetime.timedelta(hours=24)
    with open(sys.argv[1]) as f:
        data = json.load(f)
    if isinstance(data, dict):
        # pick the BINDING bank, not a hardcoded five_hour. A
        # candidate is a window whose utilization is a number >= threshold
        # AND whose resets_at parses AND lands in (now+120s, now+24h].
        # Among candidates the LATEST reset wins (the bank that stays
        # exhausted the longest). No candidate -> today's behavior below.
        candidates = []
        for w in ("five_hour", "seven_day"):
            o = data.get(w)
            if not isinstance(o, dict):
                continue
            try:
                u = float(o.get("utilization"))
            except (TypeError, ValueError):
                continue
            if not (0.0 <= u <= 1000.0):
                # Sanity ceiling, mirrored from the fresh-cache
                # threshold check: a leaked-timestamp utilization (~1.78e9)
                # must not elect a bank and drag the safety arm up to 24h out.
                continue
            if u < limits[w]:
                continue
            raw = o.get("resets_at")
            if not raw:
                continue
            try:
                dt = datetime.datetime.fromisoformat(str(raw).replace("Z", "+00:00")).astimezone()
            except Exception:
                continue
            if lo < dt <= hi:
                candidates.append((dt, w, raw))
        if candidates:
            dt, w, raw = max(candidates, key=lambda c: c[0])
            target, source = dt, "stale cache " + w + " resets_at " + str(raw)
        else:
            # EXACTLY today's behavior: the stale cache's five_hour
            # resets_at when in (now+120s, now+24h], else now+5h fallback.
            raw = (data.get("five_hour") or {}).get("resets_at")
            if raw:
                dt = datetime.datetime.fromisoformat(str(raw).replace("Z", "+00:00")).astimezone()
                if lo < dt <= hi:
                    target, source = dt, "stale cache resets_at " + str(raw)
except Exception:
    pass
print(target.strftime("%H:%M") + "\t" + source)
PY
    slot_rc=$?
    slot_line=$(head -1 "$stale_slot_out" 2>/dev/null || echo "")
    slot_hhmm=$(printf '%s' "$slot_line" | cut -f1)
    slot_source=$(printf '%s' "$slot_line" | cut -f2-)
    if [ "$slot_rc" -ne 0 ] || [ -z "$slot_hhmm" ]; then
        warn "MALFUNCTION: stale-cache slot python crashed (rc=$slot_rc) — cannot compute safety-arm time; retrying next interval"
        exit 1
    fi

    collect_git_state
    snapshot_dir=$(resolve_snapshot_dir)
    ts=$(date -u +%Y%m%dT%H%M%SZ)
    write_stale_snapshot() {
        {
            echo "---"
            echo "type: handover"
            echo "task: auto-arm SAFETY snapshot (statusline wedged, usage invisible)"
            echo "created: $ts"
            echo "armed-by: auto-arm-on-cap hook stale-cache escalation"
            [ -n "$cwd_repo" ] && echo "resume_cwd: $cwd_repo"
            echo "---"
            echo
            echo "# Safety-armed resume — statusline usage cache wedged"
            echo
            echo "The auto-arm-on-cap hook found the usage cache frozen for ${cache_age}s"
            echo "(escalation bound ${STALE_ESCALATE_AGE}s) across ${stale_count} consecutive"
            if [ "$t3_thread" = 1 ]; then
                echo "live checks. Utilization was INVISIBLE. This is a T3 Code thread: no terminal resume"
                echo "was armed, the thread schedules its own wake at ${slot_hhmm} (${slot_source})."
            else
                echo "live checks. Utilization was INVISIBLE, so a resume was safety-armed at"
                echo "${slot_hhmm} (${slot_source}) without waiting for a threshold crossing."
            fi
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
            echo "## Resume instructions — WIND DOWN, do not resume the backlog"
            echo
            echo "This snapshot is a SAFETY arm off a wedged usage cache, not a work"
            echo "handover: nobody chose this resume and nobody knows what the bank had"
            echo "left. Resuming the backlog from it is how one worker became a chain of"
            echo "self-arming +5h sessions. Your whole job is to land what"
            echo "is already in flight and stop."
            echo
            echo "1. Verify and COMMIT in-flight work: git status here and across"
            echo "   .claude/worktrees/. Commit or park it; do not start anything new."
            echo "2. Write a SHORT operator briefing next to this file: what was in"
            echo "   flight, what is committed, what the next session should pick up."
            echo "   A richer handover may already exist next to this file (the origin"
            echo "   session was told to write one when this fired) — extend it instead"
            echo "   of writing a second numbered file."
            echo "3. STOP. No backlog work, no new tickets, and do NOT arm another"
            echo "   resume — this session is marked AUTO_ARM_SAFETY_CHILD=1, so the"
            echo "   auto-arm hook will not arm one either."
            echo "4. Context if you need it: /handover-resume-armed surfaces the origin"
            echo "   session's transcript + stop point."
        } > "$1" 2>/dev/null
    }
    snapshot="$snapshot_dir/auto-arm-status-stale-$cache_mtime.md"
    if ! write_stale_snapshot "$snapshot"; then
        snapshot="$STATE_DIR/auto-arm-status-stale-$cache_mtime.md"
        if ! write_stale_snapshot "$snapshot"; then
            warn "MALFUNCTION: cannot write safety snapshot anywhere ($snapshot_dir nor $STATE_DIR)"
            exit 1
        fi
    fi

    if [ "$t3_thread" = 1 ]; then
        ask=0
        t3_note_ask "$stale_marker" || ask=$?
        [ "$ask" != 2 ] || exit 0
        if [ "$ask" != 0 ]; then
            warn "STATUSLINE WEDGED in a T3 thread, but the marker $stale_marker.asks is UNWRITABLE. Snapshot: $snapshot. Schedule this thread's wake, write a handover and wind down."
            exit 1
        fi
        rm -f "$stale_count_file" 2>/dev/null || true
        {
            echo "auto-arm-on-cap: STATUSLINE WEDGED — usage cache frozen for ${cache_age}s, usage is INVISIBLE. This is a T3 Code thread, so NO terminal Claude was started."
            echo "Status snapshot: $snapshot"
            t3_wake_steps "the next local ${slot_hhmm}" "Safety wake: commit the work in flight, write a short briefing, then stop. Do not schedule another wake. Snapshot: $snapshot"
        } >&2
        exit 2
    fi

    if [ ! -f "$ARM_BIN" ]; then
        warn "MALFUNCTION: arm-resume not found at $ARM_BIN; safety snapshot written to $snapshot but NOT armed"
        exit 1
    fi
    warn "automerge grant NOT carried across automatic re-arm (per-arm opt-in)"
    arm_out=$(ARM_RESUME_SAFETY_ARM=1 bash "$ARM_BIN" --dedup-any --safety-child --time "$slot_hhmm" --handover "$snapshot" 2>&1)
    arm_rc=$?
    case "$arm_rc" in
        0)
            armed_word="SAFETY RESUME ARMED at ${slot_hhmm}"
            if ! : > "$stale_marker" 2>/dev/null; then
                warn "STATUSLINE WEDGED and ${armed_word} (${slot_source}), but the one-shot marker $stale_marker is UNWRITABLE — cannot persist block-dedup state, so the exit-2 block is downgraded to this repeating warning. Snapshot: $snapshot. Write a full handover NOW and wind down."
                exit 1
            fi
            rm -f "$stale_count_file" 2>/dev/null || true
            {
                echo "auto-arm-on-cap: STATUSLINE WEDGED — usage cache frozen for ${cache_age}s (> ${STALE_ESCALATE_AGE}s) across ${stale_count} live checks."
                echo "On this setup that is ROUTINE, not a freak failure: the statusline's stdin-rates path never rewrites the cache mid-session, so it freezes at session start and long sessions land here until the upstream statusline fix."
                echo "Usage is INVISIBLE: the cap can land with no warning — ${armed_word} (${slot_source})."
                echo "Status snapshot: $snapshot"
                echo "ACTION REQUIRED: write a full handover NOW (it will be picked up on resume),"
                echo "finish or park the in-flight step, then wind down — the bank may already be"
                echo "near the cap. This block fires once per session; your next tool call will proceed."
            } >&2
            exit 2
            ;;
        3)
            if ! : > "$stale_marker" 2>/dev/null; then
                warn "STATUSLINE WEDGED and a resume is ALREADY armed (dedup), but the one-shot marker $stale_marker is UNWRITABLE. Snapshot: $snapshot."
                exit 1
            fi
            rm -f "$stale_count_file" 2>/dev/null || true
            warn "STATUSLINE WEDGED and a resume is ALREADY armed (dedup); allowing tool call. Snapshot: $snapshot."
            exit 0
            ;;
        *)
            warn "MALFUNCTION: stale-cache safety arm failed (rc=$arm_rc); retrying next interval. Output: $arm_out"
            exit 1
            ;;
    esac
fi
rm -f "$stale_count_file" 2>/dev/null || true

_id_lib="$hook_dir/../lib/usage-cache-identity.sh"
[ -f "$_id_lib" ] || _id_lib="$project_dir/scripts/lib/usage-cache-identity.sh"
# shellcheck source=../lib/usage-cache-identity.sh
# shellcheck disable=SC1090,SC1091
{ [ -r "$_id_lib" ] && . "$_id_lib"; } 2>/dev/null || usage_cache_account_mismatch() { return 0; }  # fail-open-ok: watchdog — a missing/unreadable identity lib must never block the tool call this hook is watching (scripts/hooks/CLAUDE.md fail-open-vs-fail-closed rule)
if usage_cache_account_mismatch "$CACHE_PATH"; then
    exit 0
fi

command -v python3 >/dev/null 2>&1 || { warn "MALFUNCTION: python3 missing — usage check impossible"; exit 1; }

py_err="$STATE_DIR/auto-arm-py-err"
py_out="$STATE_DIR/auto-arm-py-out"
FH_THRESHOLD="$THRESHOLD"
SD_THRESHOLD="$WEEK_THRESHOLD"
_lift_lib="$hook_dir/../lib/usage-lift.sh"
[ -r "$_lift_lib" ] || _lift_lib="$project_dir/scripts/lib/usage-lift.sh"
# shellcheck source=../lib/usage-lift.sh
# shellcheck disable=SC1091
if { [ -r "$_lift_lib" ] && . "$_lift_lib"; } 2>/dev/null && usage_lift_valid "$CACHE_PATH" 2>/dev/null; then
    SD_THRESHOLD=100
    if [ "${USAGE_LIFT_STANDING:-}" = true ] && [ -z "${CADENCE_USAGE_MAX_PCT:-}" ]; then FH_THRESHOLD=100; fi
fi
py_armor - "$CACHE_PATH" "$THRESHOLD" "$FH_THRESHOLD" "$SD_THRESHOLD" <<'PY' >"$py_out" 2>"$py_err"
import json, sys, time

try:
    threshold = float(sys.argv[2])
except Exception:
    sys.exit(3)  # bad threshold = config malfunction, NOT quiet bad-cache
# per-window trip thresholds (a valid bank lift raises them to 100).
try:
    thresholds = {"five_hour": float(sys.argv[3]), "seven_day": float(sys.argv[4])}
except Exception:
    thresholds = {"five_hour": threshold, "seven_day": threshold}
try:
    with open(sys.argv[1]) as f:
        data = json.load(f)
except Exception:
    sys.exit(2)
if not isinstance(data, dict):
    sys.exit(2)

WINDOW_LEN = {"five_hour": 5 * 3600, "seven_day": 7 * 86400}
# Sanity ceiling on utilization. Utilization
# is a 0-100 percentage (a small overage past 100 is conceivable); anything
# wildly beyond that is corruption, not a real cap. Observed 2026-06-29: the
# statusline writer leaked a Unix epoch timestamp (1782696700, ~1.78e9,
# decodes to 2026-06-29T01:31:40) into five_hour.utilization, and the watchdog
# armed a spurious resume because 1.78e9 >= 90 with 5 sessions running and no
# cap. A value outside [0, SANITY_MAX] is treated as UNKNOWN (like null), NOT
# as a 1.78-billion-percent cap. 1000 is 10x the cap -- impossible for a real
# reading, yet catches all timestamp-class garbage.
SANITY_MAX = 1000.0
now = time.time()
best = None
parseable = 0
unusable_windows = []
for w in ("five_hour", "seven_day"):
    o = data.get(w)
    if not isinstance(o, dict):
        continue
    if "utilization" not in o:
        continue  # schema drift — key absent, not explicitly null
    raw = o["utilization"]
    if raw is None:
        unusable_windows.append(w)
        sys.stderr.write(f"auto-arm-on-cap: {w.replace('_','-')} utilization is null — treating as UNKNOWN\n")
        continue
    try:
        u = float(raw)
    except (TypeError, ValueError):
        continue
    if not (0.0 <= u <= SANITY_MAX):
        # Numeric but out of plausible range — corrupt cache (e.g. a leaked
        # timestamp). Treat as UNKNOWN, NOT a cap: skip the window.
        unusable_windows.append(w)
        sys.stderr.write(f"auto-arm-on-cap: {w.replace('_','-')} utilization {u:.0f} out of plausible range [0,{SANITY_MAX:.0f}] — treating as UNKNOWN (corrupt cache, e.g. a leaked timestamp)\n")
        continue
    parseable += 1
    if u < thresholds[w]:
        continue  # below THIS window's trip point (lifted windows trip at 100)
    if best is None or u > best[0]:
        resets = o.get("resets_at")
        if resets:
            display, key = resets, resets
        else:
            bucket = int(now // WINDOW_LEN[w])
            display, key = "unknown", f"bucket{bucket}"
        best = (u, w, display, key)
if parseable == 0 and unusable_windows:
    sys.exit(4)  # fresh cache but all utilization fields unusable (null or out-of-range) — surface as MALFUNCTION
if parseable == 0:
    sys.exit(2)  # schema drift / no usable signal — NOT "0%, all fine"
if best is not None:
    print(f"TRIP\t{best[0]:.0f}\t{best[1]}\t{best[2]}\t{best[3]}")
else:
    print("OK")
PY
rc=$?
verdict=$(head -1 "$py_out" 2>/dev/null || echo "")
if [ "$rc" -eq 2 ]; then
    exit 0
fi
if [ "$rc" -eq 3 ]; then
    warn "MALFUNCTION: AUTO_ARM_THRESHOLD '$THRESHOLD' is not a number — watchdog cannot evaluate"
    exit 1
fi
if [ "$rc" -eq 4 ]; then
    warn "MALFUNCTION: all utilization fields are unusable (null or out-of-range) in a fresh cache — $(head -3 "$py_err" 2>/dev/null || echo 'no detail')"
    exit 1
fi
if [ "$rc" -ne 0 ]; then
    warn "MALFUNCTION: usage-check python crashed (rc=$rc): $(head -3 "$py_err" 2>/dev/null || echo 'no stderr captured')"
    exit 1
fi
if [ -s "$py_err" ]; then
    cat "$py_err" >&2
fi
case "$verdict" in TRIP*) ;; *) exit 0 ;; esac

util=$(printf '%s' "$verdict" | cut -f2)
window=$(printf '%s' "$verdict" | cut -f3)
resets_display=$(printf '%s' "$verdict" | cut -f4)
window_key=$(printf '%s' "$verdict" | cut -f5)
limit="$FH_THRESHOLD"
[ "$window" != seven_day ] || limit="$SD_THRESHOLD"

read_session_id

fired_key=$(printf '%s-%s-%s' "$window" "$window_key" "$sid" | tr -c 'A-Za-z0-9._-' '-')
fired_marker="$STATE_DIR/auto-arm-fired-$fired_key"
[ -f "$fired_marker" ] && exit 0

case "$window" in
    five_hour) _qg_window="5h" ;;
    seven_day) _qg_window="weekly" ;;
    *)         _qg_window="" ;;
esac
case "$resets_display" in
    unknown|bucket*) _qg_reset="" ;;
    *)               _qg_reset="$resets_display" ;;
esac
quota_gauge_note_claude "arm-threshold" "$util" "$_qg_window" "$_qg_reset" "auto-arm threshold trip"

window_only_key=$(printf '%s-%s' "$window" "$window_key" | tr -c 'A-Za-z0-9._-' '-')
failcount_file="$STATE_DIR/auto-arm-failcount-$window_only_key"

snapshot_dir=$(resolve_snapshot_dir)
ts=$(date -u +%Y%m%dT%H%M%SZ)
collect_git_state

write_snapshot() {
    {
        echo "---"
        echo "type: handover"
        echo "task: auto-arm cap snapshot (usage ${util}% >= ${limit}% on ${window})"
        echo "created: $ts"
        echo "armed-by: auto-arm-on-cap hook"
        [ -n "$cwd_repo" ] && echo "resume_cwd: $cwd_repo"
        echo "---"
        echo
        echo "# Auto-armed resume — usage cap approached"
        echo
        echo "The auto-arm-on-cap hook detected ${window} utilization at ${util}%"
        if [ "$t3_thread" = 1 ]; then
            echo "(threshold ${limit}%). This is a T3 Code thread: no terminal resume was armed,"
            echo "the thread schedules its own wake."
        else
            echo "(threshold ${limit}%) and armed a resume via arm-resume.sh --time smart."
        fi
        echo "Window resets at: ${resets_display}."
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
            warn "MALFUNCTION: cannot write status snapshot anywhere ($snapshot_dir, $STATE_DIR, or tmpdir) — session will NOT auto-arm"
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
    rm -f "$failcount_file" 2>/dev/null || true
    {
        echo "auto-arm-on-cap: usage ${util}% >= ${limit}% on ${window} — this is a T3 Code thread, so NO terminal Claude was started."
        echo "Status snapshot: $snapshot"
        t3_wake_steps "2 minutes after ${_qg_reset:-the reset, 5 hours from now if unknown}" "The usage window has reset. Continue from the handover written before this wake, else from $snapshot"
    } >&2
    exit 2
fi

if [ ! -f "$ARM_BIN" ]; then
    warn "MALFUNCTION: arm-resume not found at $ARM_BIN; snapshot written to $snapshot but NOT armed"
    exit 1
fi
warn "automerge grant NOT carried across automatic re-arm (per-arm opt-in)"
arm_out=$(ARM_RESUME_SAFETY_ARM=1 bash "$ARM_BIN" --dedup-any --time smart --handover "$snapshot" 2>&1)
arm_rc=$?

case "$arm_rc" in
    0)
        touch "$fired_marker" 2>/dev/null || true
        rm -f "$failcount_file" 2>/dev/null || true
        {
            echo "auto-arm-on-cap: usage ${util}% >= ${limit}% on ${window} — RESUME ARMED (--time smart)."
            echo "Status snapshot: $snapshot"
            echo "ACTION REQUIRED: write a full handover NOW (it will be picked up on resume),"
            echo "finish or park the in-flight step, then wind down. This block fires once;"
            echo "your next tool call will proceed."
        } >&2
        exit 2
        ;;
    3)
        touch "$fired_marker" 2>/dev/null || true
        rm -f "$failcount_file" 2>/dev/null || true
        warn "usage ${util}% >= ${limit}% on ${window} — a resume is ALREADY armed (dedup); allowing tool call. Status snapshot: $snapshot"
        exit 0
        ;;
    *)
        fails=$(cat "$failcount_file" 2>/dev/null || echo 0)
        case "$fails" in ''|*[!0-9]*) fails=0 ;; esac
        fails=$((fails + 1))
        _counter_unpersistable=0
        if ! printf '%s' "$fails" > "$failcount_file" 2>/dev/null; then
            warn "cannot persist failcount at $failcount_file — escalating immediately"
            _counter_unpersistable=1
            fails="$MAX_ARM_FAILURES"
        fi
        if [ "$fails" -ge "$MAX_ARM_FAILURES" ]; then
            touch "$fired_marker" 2>/dev/null || true
            rm -f "$failcount_file" 2>/dev/null || true
            {
                echo "auto-arm-on-cap: usage ${util}% >= ${limit}% on ${window} — COULD NOT ARM a resume"
                if [ "$_counter_unpersistable" -eq 1 ]; then
                    echo "(arm-resume.sh failed — counter unpersistable, escalating immediately (single observation), last rc=$arm_rc)."
                else
                    echo "(arm-resume.sh failed $fails consecutive times, last rc=$arm_rc)."
                fi
                echo "Last output: $arm_out"
                echo "ACTION REQUIRED: the auto-arm safety net is TORN. Arm manually"
                echo "(bash scripts/handover/arm-resume.sh --time smart --handover $snapshot),"
                echo "write a full handover NOW, and wind down."
            } >&2
            exit 2
        fi
        warn "MALFUNCTION: arm-resume.sh failed (rc=$arm_rc, consecutive=$fails/$MAX_ARM_FAILURES); retrying next interval. Output: $arm_out"
        exit 1
        ;;
esac
