#!/usr/bin/env bash
# evidence: A fleet control anchor is created on a host with no procfs (stock macOS) by taking its family id from uuidgen, lowercased, instead of failing on the missing /proc uuid file.
# not-shown: the full bank-preflight fleet suite on stock macOS, which test-bank-preflight-fleet.sh covers
# mutate: scripts/handover/chief-kit/fleet-manifest.sh:128
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/handover/chief-kit/fleet-manifest.sh ] || { echo "setup: fleet-manifest.sh absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12719s2.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/m" || exit 2
printf '#!/bin/sh\necho 00000000-0000-4000-8000-00000000ABCD\n' > "$w/bin/uuidgen"
chmod +x "$w/bin/uuidgen"

PROC_QUERY_PORTABLE=1 PATH="$w/bin:$PATH" bash scripts/handover/chief-kit/fleet-manifest.sh control init "$w/m/chief.fleet.json" --target 5 >/dev/null 2>"$w/err" \
    || fail "control init failed: $(head -c 300 "$w/err")"
fam=$(jq -r '.family // empty' "$w/m/fleet-control.json" 2>/dev/null)
echo "  family: $fam"
[ "$fam" = 00000000-0000-4000-8000-00000000abcd ] || fail "family was not the lowercased uuidgen value"
echo 'control init on a host without procfs took the family id from uuidgen, lowercased.'
echo 'EVIDENCE-CLAIM holds'
