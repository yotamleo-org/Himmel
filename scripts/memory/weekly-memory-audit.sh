#!/usr/bin/env bash
# billed-opt-in: --billed|HIMMEL_BILLED_OK
# standalone-cli: operator — weekly, by hand or from the operator's cron; reports only
# weekly-memory-audit.sh [--billed] [--memdir D] [--repo D] [--corrections-dir D] [--state-file F] [--usage-log F] [--slice-size N] [--max-bytes N] [--date YYYY-MM-DD]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 1
# shellcheck source=../lib/memory-slug.sh
. "$HERE/../lib/memory-slug.sh"
PY="$HERE/weekly-memory-audit.py"
STATE_ROOT="${HOME:?HOME is not set}/.himmel/state"

BILLED=0
MEMDIR="${MEMDIR:-}"
REPO="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)"  # swallow-ok: empty means not in a checkout, refused below
CORR="$STATE_ROOT/memory-corrections"
STATE="$STATE_ROOT/weekly-memory-audit.json"
USAGE_LOG="$STATE_ROOT/weekly-memory-audit-usage.jsonl"
SLICE="${WMA_SLICE_SIZE:-15}"
MAXB=60000
NOTECAP=8000
DATE="$(date -u +%Y-%m-%d)"
while [ $# -gt 0 ]; do
  case "$1" in
    --memdir|--repo|--corrections-dir|--state-file|--usage-log|--slice-size|--max-bytes|--date)
      [ $# -ge 2 ] || { echo "weekly-memory-audit: $1 needs a value" >&2; exit 2; } ;;
  esac
  case "$1" in
    --billed) BILLED=1; shift ;;
    --memdir) MEMDIR="$2"; shift 2 ;;
    --repo) REPO="$2"; shift 2 ;;
    --corrections-dir) CORR="$2"; shift 2 ;;
    --state-file) STATE="$2"; shift 2 ;;
    --usage-log) USAGE_LOG="$2"; shift 2 ;;
    --slice-size) SLICE="$2"; shift 2 ;;
    --max-bytes) MAXB="$2"; shift 2 ;;
    --date) DATE="$2"; shift 2 ;;
    *) echo "weekly-memory-audit: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
for v in SLICE MAXB; do
  case "${!v}" in ''|*[!0-9]*|0) echo "weekly-memory-audit: $v must be a positive whole number" >&2; exit 2 ;; esac
done
case "$DATE" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) echo "weekly-memory-audit: --date must look like 2026-12-17" >&2; exit 2 ;; esac

if [ "$BILLED" != 1 ] && [ "${HIMMEL_BILLED_OK:-}" != 1 ]; then
  echo "weekly-memory-audit: refusing a billed claude run without --billed or HIMMEL_BILLED_OK=1" >&2
  exit 2
fi

if [ -z "$MEMDIR" ]; then MEMDIR="$(memory_resolve_memdir)" || exit 2; fi
[ -d "$MEMDIR" ] || { echo "weekly-memory-audit: memory dir not found: $MEMDIR" >&2; exit 2; }
[ -n "$REPO" ] && [ -d "$REPO" ] || { echo "weekly-memory-audit: cannot find the repo; pass --repo" >&2; exit 2; }
MEM_ABS="$(cd "$MEMDIR" && pwd -P)"
for p in "$CORR" "$STATE" "$USAGE_LOG"; do
  d="$p"; [ "$p" = "$CORR" ] || d="$(dirname "$p")"
  abs="$(python3 -I -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$d")"
  case "$abs/" in "$MEM_ABS"/*) echo "weekly-memory-audit: '$p' is inside the memory store, which this audit never writes" >&2; exit 2 ;; esac
done

if [ -n "${WMA_PREFLIGHT_CMD:-}" ]; then pf="$("$WMA_PREFLIGHT_CMD" 2>/dev/null | tail -n 1)"  # swallow-ok: only the last stdout line is the verdict; an empty one is a skip below
else pf="$(CADENCE_USAGE_WORKER=weekly-memory-audit bash "$HERE/../lib/usage-preflight.sh" 2>/dev/null | tail -n 1)"; fi  # swallow-ok: same verdict read, empty or non-PROCEED skips
case "$pf" in
  PROCEED*) ;;
  *) echo "weekly-memory-audit: skipped, preflight said: ${pf:-<nothing>}"; exit 0 ;;
esac

CLAUDE="${WMA_CLAUDE:-$(command -v claude 2>/dev/null)}"  # swallow-ok: empty means claude is not on PATH, refused below
[ -n "$CLAUDE" ] || { echo "weekly-memory-audit: claude is not on PATH" >&2; exit 1; }

run_locked() {
  local work out rc
  work="$(tmpdir)" || return 1
  trap 'rm -rf "$work"' RETURN
  out="$(python3 -I "$PY" pick "$MEMDIR" "$STATE" "$SLICE" "$MAXB" "$NOTECAP" "$work" "$REPO")" || return 1
  echo "weekly-memory-audit: $out"
  case "$out" in picked=0\ *) echo "weekly-memory-audit: nothing to audit, no claude call"; return 0 ;; esac
  # launch-profile-ok: a tool-free auditor (--tools ""), so no tool profile applies
  ( cd "$work" && CLAUDE_CODE_MAX_OUTPUT_TOKENS=4000 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 "$CLAUDE" -p "Audit the memory notes on stdin. Reply with the JSON object only." \
    --model sonnet --output-format json --permission-mode plan --tools "" --max-turns 1 \
    --safe-mode --strict-mcp-config --no-session-persistence \
    < "$work/prompt.txt" > "$work/envelope.json" 2> "$work/claude.err" )
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "weekly-memory-audit: claude exited $rc: $(head -c 300 "$work/claude.err")" >&2
    printf '{"is_error": true}\n' > "$work/envelope.json"
    python3 -I "$PY" apply "$work/slice.json" "$work/envelope.json" "$REPO" "$CORR" "$DATE" "$STATE" "$USAGE_LOG" 2>/dev/null  # swallow-ok: apply only records the failed call here and always dies on the error envelope
    return 1
  fi
  python3 -I "$PY" apply "$work/slice.json" "$work/envelope.json" "$REPO" "$CORR" "$DATE" "$STATE" "$USAGE_LOG"
}

mkdir -p "$(dirname "$STATE")" || exit 1
with_lock "$STATE.lock" run_locked
