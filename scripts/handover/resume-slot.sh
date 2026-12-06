#!/usr/bin/env bash
# resume-slot.sh — pick the BEST relaunch slot from current usage.
#
# arm-resume.sh's `--time auto` always returned the next cap RESET, so it
# parked the next session hours away even when the bank was wide open. That
# wastes available quota. This script makes the choice usage-AWARE:
#
#   * If every rate-limit window has headroom (utilization < --threshold),
#     relaunch ASAP — now + --buffer-min minutes (just enough for the current
#     session to /exit). Maximize throughput; don't space sessions out.
#   * If a window is at/over the threshold (effectively exhausted), wait until
#     that window resets. When several are exhausted, wait for the LATEST reset
#     (the binding constraint). A new session before then would just stall.
#
# Source: yotamleo/claude-statusline usage cache (same as cap-reset-time.sh):
#   /tmp/claude/statusline-usage-cache.json — rewritten every ~60s while a
#   claude session is live. Schema:
#     { "five_hour": { "utilization": <float %>, "resets_at": "<ISO8601 UTC>" },
#       "seven_day": { "utilization": <float %>, "resets_at": "<ISO8601 UTC>" } }
#   Schema drift: newer statusline builds write resets_at as
#   a RAW EPOCH STRING like "1783760400" — both forms are accepted.
#
# Usage:
#   bash scripts/handover/resume-slot.sh                 # prints HH:MM 24h local
#   bash scripts/handover/resume-slot.sh --emit epoch    # seconds-since-epoch
#   bash scripts/handover/resume-slot.sh --emit iso      # ISO 8601 local
#   bash scripts/handover/resume-slot.sh --emit reason   # human one-liner (why)
#   bash scripts/handover/resume-slot.sh --emit all      # epoch<TAB>hhmm<TAB>reason
#
# Optional:
#   --threshold <pct>   Utilization at/above which a window counts as
#                       exhausted. Must be 0-100. Default 90. Env override:
#                       RESUME_SLOT_THRESHOLD — an explicit
#                       flag still wins; a non-numeric OR out-of-range env
#                       value falls back to the default instead of erroring
#                       (an out-of-range FLAG errors). This is the
#                       SECOND, independent bank wall: the auto-arm watchdog
#                       has its own AUTO_ARM_THRESHOLD (scripts/hooks/
#                       auto-arm-on-cap.sh) and raising one does NOT raise
#                       the other.
#   --buffer-min <min>  Minutes from now for the ASAP slot. Default 4.
#   --cache <path>      Override cache path.
#   --max-age <s>       Refuse if cache older than <s>s. Default 300. 0 skips.
#
# Exit codes:
#   0  printed the chosen slot
#   1  usage / input error
#   2  cache not found OR stale (>--max-age) OR unparseable
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/py-armor.sh"

THRESHOLD_DEFAULT=90
THRESHOLD="${RESUME_SLOT_THRESHOLD:-$THRESHOLD_DEFAULT}"
THRESHOLD_FROM_ENV=1
BUFFER_MIN=4
CACHE_PATH="/tmp/claude/statusline-usage-cache.json"
MAX_AGE_SEC=300
EMIT=hhmm

usage() {
    cat <<'EOF'
Usage: resume-slot.sh [--threshold <pct>] [--buffer-min <min>]
                      [--cache <path>] [--max-age <s>]
                      [--emit hhmm|epoch|iso|reason|all]

Reads the claude-statusline usage cache and prints the best relaunch slot:
ASAP (now + buffer) when the bank has headroom, else the latest reset of any
exhausted window. Default emit: HH:MM 24h local.

Threshold must be 0-100; default 90. Override with RESUME_SLOT_THRESHOLD in the
environment (an explicit --threshold wins; a non-numeric or out-of-range env
value falls back to 90). The auto-arm watchdog's AUTO_ARM_THRESHOLD is a
SEPARATE wall — raising one does not raise the other.
EOF
}

_need_val() {
    if [ $# -lt 2 ]; then
        echo "ERR resume-slot: $1 needs a value" >&2; usage >&2; exit 1
    fi
    case "$2" in
        --*) echo "ERR resume-slot: $1 needs a value (got the option '$2')" >&2; usage >&2; exit 1 ;;
    esac
}

while [ $# -gt 0 ]; do
    case "$1" in
        --threshold)    _need_val "$@"; THRESHOLD="$2"; THRESHOLD_FROM_ENV=0; shift 2 ;;
        --threshold=*)  THRESHOLD="${1#--threshold=}"; THRESHOLD_FROM_ENV=0; shift ;;
        --buffer-min)   _need_val "$@"; BUFFER_MIN="$2"; shift 2 ;;
        --buffer-min=*) BUFFER_MIN="${1#--buffer-min=}"; shift ;;
        --cache)        _need_val "$@"; CACHE_PATH="$2"; shift 2 ;;
        --cache=*)      CACHE_PATH="${1#--cache=}"; shift ;;
        --max-age)      _need_val "$@"; MAX_AGE_SEC="$2"; shift 2 ;;
        --max-age=*)    MAX_AGE_SEC="${1#--max-age=}"; shift ;;
        --emit)         _need_val "$@"; EMIT="$2"; shift 2 ;;
        --emit=*)       EMIT="${1#--emit=}"; shift ;;
        -h|--help)      usage; exit 0 ;;
        *) echo "ERR resume-slot: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

case "$EMIT" in hhmm|epoch|iso|reason|all) ;; *)
    echo "ERR resume-slot: --emit must be hhmm|epoch|iso|reason|all, got: $EMIT" >&2; exit 1 ;;
esac
if ! [[ "$THRESHOLD" =~ ^[0-9]+(\.[0-9]+)?$ ]] \
   || ! awk -v t="$THRESHOLD" 'BEGIN { exit !(t >= 0 && t <= 100) }'; then
    if [ "$THRESHOLD_FROM_ENV" -eq 1 ]; then
        THRESHOLD="$THRESHOLD_DEFAULT"
    else
        echo "ERR resume-slot: --threshold must be a number in 0-100, got: $THRESHOLD" >&2; exit 1
    fi
fi
if ! [[ "$BUFFER_MIN" =~ ^[0-9]+$ ]]; then
    echo "ERR resume-slot: --buffer-min must be a non-negative integer, got: $BUFFER_MIN" >&2; exit 1
fi
if ! [[ "$MAX_AGE_SEC" =~ ^[0-9]+$ ]]; then
    echo "ERR resume-slot: --max-age must be a non-negative integer, got: $MAX_AGE_SEC" >&2; exit 1
fi

if [ ! -f "$CACHE_PATH" ]; then
    echo "ERR resume-slot: cache not found: $CACHE_PATH" >&2
    echo "    Open Claude Code once to populate the statusline usage cache." >&2
    exit 2
fi

if [ "$MAX_AGE_SEC" -gt 0 ]; then
    cache_mtime=$(py_armor_mtime "$CACHE_PATH")
    if [ -z "$cache_mtime" ]; then
        echo "ERR resume-slot: could not stat cache file: $CACHE_PATH" >&2; exit 2
    fi
    age=$(( $(date +%s) - cache_mtime ))
    if [ "$age" -gt "$MAX_AGE_SEC" ]; then
        echo "ERR resume-slot: cache stale (age ${age}s > max-age ${MAX_AGE_SEC}s)" >&2
        echo "    Statusline rewrites every ~60s during a live session. Open Claude" >&2
        echo "    Code or pass --max-age 0 to skip the freshness check." >&2
        exit 2
    fi
fi

IDLIB="$SCRIPT_DIR/../lib/usage-cache-identity.sh"
# shellcheck source=../lib/usage-cache-identity.sh
if ! { [ -r "$IDLIB" ] && . "$IDLIB"; } 2>/dev/null; then
    usage_cache_account_mismatch() { return 0; }
fi
if usage_cache_account_mismatch "$CACHE_PATH"; then
    echo "ERR resume-slot: usage cache account does not match the current session" >&2
    exit 2
fi

set +e
py_armor_capture - "$CACHE_PATH" "$THRESHOLD" "$BUFFER_MIN" "$EMIT" <<'PY'
import json, sys, time
from datetime import datetime, timezone

cache_path, threshold_s, buffer_s, emit = sys.argv[1:5]
threshold = float(threshold_s)
buffer_min = int(buffer_s)

def die(msg):
    sys.stderr.write("ERR resume-slot: " + msg + "\n")
    sys.exit(2)

try:
    with open(cache_path) as f:
        data = json.load(f)
except (OSError, ValueError) as e:
    die(f"cannot parse usage cache {cache_path}: {e}")
if not isinstance(data, dict):
    die("usage cache is not a JSON object")

now = time.time()
windows = ("five_hour", "seven_day")
# Schema-drift guard: a fresh-but-structurally-wrong cache (renamed/missing
# window keys) must NOT silently coerce to 0% and pick ASAP. Require at least
# one recognised window object.
if not any(isinstance(data.get(w), dict) for w in windows):
    die("usage cache has neither five_hour nor seven_day window (schema mismatch?)")

def reset_epoch(window):
    iso = (data.get(window) or {}).get("resets_at")
    if not iso:
        return None
    # Schema drift: newer
    # statusline builds write resets_at as a raw epoch — a bare digit string
    # like "1783760400" (or a JSON number). Mirror cap-reset-time.sh: detect
    # that form first, before the ISO 8601 path.
    if isinstance(iso, (int, float)):
        return float(iso)
    if str(iso).isdigit():
        return float(iso)
    try:
        dt = datetime.fromisoformat(iso)
    except ValueError:
        base, _, _ = iso.partition(".")
        try:
            dt = datetime.fromisoformat(base + "+00:00")
        except ValueError:
            return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.timestamp()

def util(window):
    raw = (data.get(window) or {}).get("utilization")
    if raw is None:
        die(f"{window.replace('_','-')} utilization is null — unusable signal; "
            "wait for the statusline cache to refresh or pass --time HH:MM")
    try:
        return float(raw)
    except (TypeError, ValueError):
        die(f"{window.replace('_','-')} utilization is not a number ({raw!r}) — "
            "unusable signal; wait for the statusline cache to refresh or pass --time HH:MM")

exhausted = []
for w in windows:
    if util(w) >= threshold:
        e = reset_epoch(w)
        # Exhausted but no known reset -> we cannot pick a safe wait time, and
        # scheduling ASAP would relaunch straight into a stalled window. Fail
        # loud instead of silently classifying it as headroom.
        if e is None:
            die(f"{w.replace('_','-')} exhausted ({util(w):.0f}%) but resets_at "
                "missing/unparseable -- cannot pick a safe slot; wait for the "
                "cap reset or pass --time HH:MM")
        exhausted.append((w, e))

asap = now + buffer_min * 60
# with an operator-raised threshold (RESUME_SLOT_THRESHOLD=97 on
# 2026-08-19) a 96% weekly is "free" by the rule and resolves ASAP — correct,
# but it launched a session straight into a nearly exhausted weekly bank with
# nothing louder than the 96% inside the reason string. Any window at/over
# NEAR_WALL_PCT that still counts as headroom gets a WARN on stderr naming the
# window, the threshold and its reset, so an ASAP into a near-wall bank is a
# visible choice, never a quiet one. The slot itself is unchanged.
NEAR_WALL_PCT = 85.0
if not exhausted:
    target = asap
    detail = ", ".join(f"{w.replace('_','-')}={util(w):.0f}%" for w in windows)
    reason = f"bank free ({detail} < {threshold:.0f}%) -> ASAP (+{buffer_min}m)"
    for w in windows:
        if util(w) >= NEAR_WALL_PCT:
            e = reset_epoch(w)
            when = (datetime.fromtimestamp(e).astimezone().strftime("%Y-%m-%d %H:%M %Z")
                    if e is not None else "unknown")
            sys.stderr.write(
                f"WARN resume-slot: {w.replace('_','-')}={util(w):.0f}% is under the {threshold:.0f}% "
                f"threshold but near the wall -- arming ASAP into a nearly exhausted bank "
                f"(resets {when}); pass --time HH:MM to park past the reset if that is not intended\n")
else:
    # Wait for the LATEST reset among exhausted windows (binding constraint).
    w, target = max(exhausted, key=lambda t: t[1])
    # Clock-skew guard: a reset already in the past but util still high ->
    # don't schedule in the past; go ASAP and let the next arm re-evaluate.
    if target <= now:
        target = asap
        reason = f"exhausted {w.replace('_','-')} reset already passed -> ASAP (+{buffer_min}m)"
    else:
        names = ", ".join(f"{ww.replace('_','-')}={util(ww):.0f}%" for ww, _ in exhausted)
        reason = f"exhausted ({names} >= {threshold:.0f}%) -> wait for {w.replace('_','-')} reset"

target = int(round(target))
local = datetime.fromtimestamp(target).astimezone()
hhmm = local.strftime("%H:%M")
iso = local.strftime("%Y-%m-%dT%H:%M:%S%z")

if emit == "epoch":
    out = str(target)
elif emit == "iso":
    out = iso
elif emit == "reason":
    out = reason
elif emit == "all":
    out = f"{target}\t{hhmm}\t{reason}"
else:  # hhmm
    out = hhmm
sys.stdout.write(out + "\n")
PY
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
        echo "ERR resume-slot: python3 timed out/killed (rc=$rc — wedged interpreter?)" >&2
    fi
    exit "$rc"
fi
printf '%s\n' "$PY_ARMOR_OUT"
