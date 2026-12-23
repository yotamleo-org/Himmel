#!/usr/bin/env bash
# scripts/handover/resume-context.sh — resume panel for one handover item:
# open bugs (avoid re-trying failed fixes) + the latest CR-findings block
# Read-only; prints nothing for a clean item.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"

item=""
while [ $# -gt 0 ]; do case "$1" in
  --item) item="$2"; shift 2;;
  *) echo "resume-context.sh: unknown arg $1" >&2; exit 2;;
esac; done
[ -n "$item" ] || { echo "resume-context.sh: --item required" >&2; exit 2; }

bugs="$item/bugs.md"
if [ -f "$bugs" ]; then
  open_out="$(bash "$HERE/bug.sh" list --bugs "$bugs" --open)" || echo "resume-context.sh: bug.sh list failed, open bugs unavailable" >&2
  if [ -n "$open_out" ]; then
    printf '### Open bugs (avoid re-trying failed fixes)\n%s\n\n' "$open_out"
  fi
fi

key="$(basename "$item" | grep -oE '^[A-Za-z][A-Za-z0-9]*-[0-9]+' || true)"
if [ -n "$key" ] && [ -f "$HERE/../cr/cr-pending-audit.sh" ]; then
  audit_out="$(bash "$HERE/../cr/cr-pending-audit.sh" --ticket "$key" 2>/dev/null)" || true
  if [ -n "$audit_out" ]; then
    printf '### Pending CR markers (machine-classified — trust this over inherited prose)\n%s\n\n' "$audit_out"
  fi
fi

notes="$item/reviewer-notes.md"
if [ -f "$notes" ] && grep -qE '^## CR Findings[[:space:]]*$' "$notes"; then
  cr="$(awk '
    /^## CR Findings[[:space:]]*$/ { incr=1; next }
    incr && /^## / && !/^### / { incr=0 }
    incr && /^### / { blk=$0 ORS; next }
    incr { blk=blk $0 ORS }
    END { printf "%s", blk }
  ' "$notes")"
  if [ -n "$cr" ]; then
    printf '### Latest CR findings\n%s\n' "$cr"
  fi
fi
