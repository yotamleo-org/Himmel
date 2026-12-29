#!/usr/bin/env bash
# evidence: With the portable process queries forced, a new fleet control anchor takes its family id from uuidgen, lowercased, through the shared proc_uuid helper.
# not-shown: the macOS jq 1.7.1 parse fix in thread-slots.sh, which needs Apple jq, and a host with no procfs, where main already falls back to uuidgen (this moves that fallback to the shared helper)
# mutate: scripts/handover/chief-kit/fleet-manifest.sh::family=$(proc_uuid) || exit 1
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/handover/chief-kit/fleet-manifest.sh ] || { echo "setup: fleet-manifest.sh absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }

. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w=$(tmpdir) || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/m" || exit 2
printf '#!/bin/sh\necho 00000000-0000-4000-8000-00000000ABCD\n' > "$w/bin/uuidgen"
chmod +x "$w/bin/uuidgen"

PROC_QUERY_PORTABLE=1 PATH="$w/bin:$PATH" bash scripts/handover/chief-kit/fleet-manifest.sh control init "$w/m/chief.fleet.json" --target 5 >/dev/null 2>"$w/err" \
    || fail "control init failed: $(head -c 300 "$w/err")"
fam=$(jq -r '.family // empty' "$w/m/fleet-control.json" 2>/dev/null)
[ "$fam" = 00000000-0000-4000-8000-00000000abcd ] || fail "family was not the lowercased uuidgen value"
echo 'portable path: control init took the family id from uuidgen: ok'
echo 'EVIDENCE-CLAIM holds'
