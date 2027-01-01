#!/usr/bin/env bash
# test-advisory-rows.sh: suite for advisory-rows.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
HELPER="$REPO/scripts/handover/advisory-rows.sh"
OLD_HELPER="$HERE/advisory-rows.sh"
tmp="$(mktemp -d)"
# shellcheck disable=SC2064
trap "rm -rf $tmp" EXIT
fails=0

check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else
        echo "FAIL - $1: got [$2] want [$3]"; fails=$((fails + 1)); fi
}

printf '%s' '{"panel":[
  {"slug":"codex","model":"gpt-5.5","tier":"paid"},
  {"slug":"glm","model":"glm-5.2","tier":"paid"}]}' > "$tmp/paid.json"
out_paid="$(bash "$HELPER" "$tmp/paid.json")"
check "paid-only: codex enumerated" "$(printf '%s\n' "$out_paid" | grep -c '^codex	gpt-5.5$')" "1"
check "paid-only: glm enumerated"   "$(printf '%s\n' "$out_paid" | grep -c '^glm	glm-5.2$')" "1"
check "paid-only: exactly 2 rows"   "$(printf '%s\n' "$out_paid" | grep -c '	')" "2"

printf '%s' '{"panel":[
  {"slug":"codex","model":"gpt-5.5","tier":"paid"},
  {"slug":"glm","model":"glm-5.2","tier":"paid"},
  {"slug":"freebie","model":"m/free","tier":"free"}]}' > "$tmp/mixed.json"
out_mixed="$(bash "$HELPER" "$tmp/mixed.json")"
check "free-present: free row enumerated"  "$(printf '%s\n' "$out_mixed" | grep -c '^freebie	m/free$')" "1"
check "free-present: paid codex suppressed" "$(printf '%s\n' "$out_mixed" | grep -c 'codex')" "0"
check "free-present: paid glm suppressed"   "$(printf '%s\n' "$out_mixed" | grep -c 'glm')" "0"

printf '%s' '{"panel":[]}' > "$tmp/empty.json"
out_empty="$(bash "$HELPER" "$tmp/empty.json")"
check "empty registry: no rows" "$(printf '%s' "$out_empty" | wc -c | tr -d '[:space:]')" "0"

out_help="$(bash "$HELPER" --help 2>&1)"; rc_help=$?
check "new path --help exits 0" "$rc_help" "0"
check "new path --help prints usage" "$(printf '%s\n' "$out_help" | grep -cF 'Usage: advisory-rows.sh [<critics.json>]')" "1"
check "new path --help notes fallback critics.json" "$(printf '%s\n' "$out_help" | grep -cF 'beside this script (or ../cr/critics.json)')" "1"

out_def_new="$(bash "$HELPER")"; rc_def_new=$?
out_def_old="$(bash "$OLD_HELPER")"; rc_def_old=$?
check "default registry: new path exits 0" "$rc_def_new" "0"
check "default registry: old path exits 0" "$rc_def_old" "0"
check "default registry: new path emits at least one row" "$([ -n "$out_def_new" ] && echo yes || echo no)" "yes"
check "default registry: old path matches new path" "$out_def_old" "$out_def_new"

out_old_paid="$(bash "$OLD_HELPER" "$tmp/paid.json")"
check "old path: paid-only matches new path" "$out_old_paid" "$out_paid"
out_old_help="$(bash "$OLD_HELPER" --help 2>&1)"; rc_old_help=$?
check "old path --help exits 0" "$rc_old_help" "0"
check "old path --help prints usage" "$(printf '%s\n' "$out_old_help" | grep -cF 'Usage: advisory-rows.sh [<critics.json>]')" "1"
check "old path --help notes fallback critics.json" "$(printf '%s\n' "$out_old_help" | grep -cF 'beside this script (or ../cr/critics.json)')" "1"

mkdir -p "$tmp/fwd/real/scripts/cr" "$tmp/fwd/real/scripts/handover"
cp "$OLD_HELPER" "$tmp/fwd/real/scripts/cr/advisory-rows.sh"
printf '%s\n' '#!/usr/bin/env bash' 'printf "sentinel-forwarded:%s\n" "$*"' 'exit 17' > "$tmp/fwd/real/scripts/handover/advisory-rows.sh"
chmod +x "$tmp/fwd/real/scripts/handover/advisory-rows.sh"
out_fwd="$(bash "$tmp/fwd/real/scripts/cr/advisory-rows.sh" --probe one 2>&1)"; rc_fwd=$?
check "old path forwards exit code to ../handover/advisory-rows.sh" "$rc_fwd" "17"
check "old path forwards arguments to ../handover/advisory-rows.sh" "$out_fwd" "sentinel-forwarded:--probe one"
ln -s "$tmp/fwd/real/scripts/cr" "$tmp/fwd/linked-cr"
out_sym="$(bash "$tmp/fwd/linked-cr/advisory-rows.sh" --sym two 2>&1)"; rc_sym=$?
check "symlinked scripts/cr forwards exit code" "$rc_sym" "17"
check "symlinked scripts/cr forwards arguments" "$out_sym" "sentinel-forwarded:--sym two"

if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "$fails FAILED"
    exit 1
fi
