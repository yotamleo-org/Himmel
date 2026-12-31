#!/usr/bin/env bash
# scripts/handover/append-cr-bugs.sh — CR->bug-tracker bridge.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; BUG="$HERE/bug.sh"
TAB="$(printf '\t')"

bugs="" findings="" avail=""
while [ $# -gt 0 ]; do case "$1" in
  --bugs) bugs="$2"; shift 2;; --findings) findings="$2"; shift 2;;
  --avail) avail="$2"; shift 2;;
  *) echo "append-cr-bugs: unknown arg $1" >&2; exit 0;;
esac; done
{ [ -n "$bugs" ] && [ -f "$findings" ]; } || { echo "append-cr-bugs: need --bugs + an existing --findings file" >&2; exit 0; }

slug_of(){ printf '%s' "${1%-*}"; }

avail_ok(){
  [ -n "$avail" ] && [ -f "$avail" ] || return 1
  awk -F'\t' -v s="$1" '$1==s && $2=="ok"{f=1} END{exit !f}' "$avail"
}

present=""
while IFS="$(printf '\t')" read -r fid sev sym || [ -n "$fid" ]; do
  [ -n "$fid" ] || continue
  present="$present $fid"
  match="$(bash "$BUG" find --bugs "$bugs" --finding-id "$fid" 2>/dev/null || true)"
  if [ -z "$match" ]; then
    bash "$BUG" add --bugs "$bugs" --symptom "${sym:-$fid ($sev)}" --finding-id "$fid" >/dev/null 2>&1 || true
  else
    bn="${match%%"$TAB"*}"; st="${match#*"$TAB"}"
    [ "$st" = "resolved" ] && { bash "$BUG" status --bugs "$bugs" --id "$bn" --to open >/dev/null 2>&1 || true; }
  fi
done < "$findings"

[ -f "$bugs" ] || exit 0
{ grep -oE '^- \*\*CR finding:\*\* [A-Za-z0-9._-]+$' "$bugs" 2>/dev/null || true; } | awk '{print $NF}' | sort -u | while read -r fid; do
  [ -n "$fid" ] || continue
  case " $present " in *" $fid "*) continue;; esac
  m="$(bash "$BUG" find --bugs "$bugs" --finding-id "$fid" 2>/dev/null || true)"
  [ -n "$m" ] || continue
  bn="${m%%"$TAB"*}"; st="${m#*"$TAB"}"
  { [ "$st" = "open" ] || [ "$st" = "fixing" ]; } || continue
  if avail_ok "$(slug_of "$fid")"; then
    bash "$BUG" status --bugs "$bugs" --id "$bn" --to resolved >/dev/null 2>&1 || true
  fi
done

exit 0
