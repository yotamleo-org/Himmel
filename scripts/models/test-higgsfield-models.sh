#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CHECK="$HERE/check-higgsfield-models.sh"
CATALOG="$HERE/higgsfield-models.json"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }

# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir hf-models-test)" || exit 1
trap 'rm -rf "$T"' EXIT

if bash "$CHECK" >/dev/null 2>&1; then
  ok "offline catalog check passes on shipped higgsfield-models.json"
else
  bad "offline catalog check failed on shipped higgsfield-models.json"
fi

jq '[.models[] | {job_type, display_name, type}] + [{"job_type":"seedance_3_0","display_name":"Seedance 3.0","type":"video"}]' "$CATALOG" > "$T/live-new.json"
out="$(bash "$CHECK" --live-json "$T/live-new.json" 2>&1 || true)"
if grep -q 'NEW_MODEL.*seedance_3_0' <<< "$out"; then
  ok "live drift check flags newly shipped model (seedance_3_0)"
else
  bad "live drift check missed newly shipped model: $out"
fi

jq '[.models[:-1][] | {job_type, display_name, type}]' "$CATALOG" > "$T/live-removed.json"
removed_id="$(jq -r '.models[-1].job_type' "$CATALOG")"
out="$(bash "$CHECK" --live-json "$T/live-removed.json" 2>&1 || true)"
if grep -q "REMOVED_MODEL.*$removed_id" <<< "$out"; then
  ok "live drift check flags removed model ($removed_id)"
else
  bad "live drift check missed removed model ($removed_id): $out"
fi

jq '[.models[] | {job_type, display_name, type}]' "$CATALOG" > "$T/live-match.json"
if bash "$CHECK" --live-json "$T/live-match.json" >/dev/null 2>&1; then
  ok "live drift check passes when live catalog matches tracked models"
else
  bad "live drift check failed on matching snapshot"
fi

jq '.plugin_version = "9.9.9"' "$CATALOG" > "$T/bad-ver.json"
if ! bash "$CHECK" --catalog "$T/bad-ver.json" >/dev/null 2>&1; then
  ok "offline check refuses plugin_version mismatch"
else
  bad "offline check accepted mismatched plugin_version"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
