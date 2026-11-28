#!/usr/bin/env bash
# Smoke test for scripts/handover/cap-reset-time.sh.
#
# Exercises:
# - missing cache → rc=2
# - stale cache (rc=2) vs --max-age 0 bypass
# - missing window field → rc=3
# - --window five-hour | seven-day | invalid
# - --raw, --epoch, default (HH:MM)
# - unknown arg → rc=1
set -uo pipefail

CAP="$(cd "$(dirname "$0")" && pwd)/cap-reset-time.sh"
[ -x "$CAP" ] || chmod +x "$CAP"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_match() {
    local label="$1" pattern="$2" actual="$3"
    if [[ "$actual" =~ $pattern ]]; then
        echo "PASS $label"
    else
        echo "FAIL $label — output '$actual' did not match '$pattern'"
        FAILED=$((FAILED + 1))
    fi
}

FAILED=0

export HOME="$TMP/home"; mkdir -p "$HOME"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-cap-reset-test"}}' > "$HOME/.claude.json"
IDLIB="$(cd "$(dirname "$0")" && pwd)/../lib/usage-cache-identity.sh"
# shellcheck source=../lib/usage-cache-identity.sh
# shellcheck disable=SC1091
. "$IDLIB"
ACCT="$(current_account_hash)"

FIXTURE="$TMP/cache.json"
cat > "$FIXTURE" <<EOF
{"five_hour":{"utilization":42.0,"resets_at":"2026-05-25T11:40:01.173252+00:00"},"seven_day":{"utilization":15.0,"resets_at":"2026-05-30T09:00:00+00:00"},"seven_day_oauth_apps":null,"account":"$ACCT"}
EOF

out=$(bash "$CAP" --cache "$FIXTURE" --max-age 0 2>&1)
rc=$?
assert_rc "T1 rc=0" 0 "$rc"
assert_match "T1 HH:MM shape" '^[0-2][0-9]:[0-5][0-9]$' "$out"

out=$(bash "$CAP" --cache "$FIXTURE" --max-age 0 --raw 2>&1)
assert_rc "T2 --raw rc=0" 0 "$?"
assert_match "T2 --raw is ISO 8601" '^2026-05-25T11:40:01\.173252\+00:00$' "$out"

out=$(bash "$CAP" --cache "$FIXTURE" --max-age 0 --epoch 2>&1)
assert_rc "T3 --epoch rc=0" 0 "$?"
assert_match "T3 --epoch is int" '^[0-9]+$' "$out"

out=$(bash "$CAP" --cache "$FIXTURE" --max-age 0 --window seven-day 2>&1)
assert_rc "T4 --window seven-day rc=0" 0 "$?"
assert_match "T4 seven-day HH:MM shape" '^[0-2][0-9]:[0-5][0-9]$' "$out"

bash "$CAP" --cache "$FIXTURE" --max-age 0 --window seven-year >/dev/null 2>&1
assert_rc "T5 invalid window rc=1" 1 "$?"

bash "$CAP" --cache "$TMP/does-not-exist.json" --max-age 0 >/dev/null 2>&1
assert_rc "T6 missing cache rc=2" 2 "$?"

touch -d "1 hour ago" "$FIXTURE" 2>/dev/null \
    || touch -t "$(date -v -1H +%Y%m%d%H%M.%S 2>/dev/null)" "$FIXTURE" 2>/dev/null \
    || true
bash "$CAP" --cache "$FIXTURE" >/dev/null 2>&1
assert_rc "T7 stale cache rc=2" 2 "$?"

bash "$CAP" --cache "$FIXTURE" --max-age 0 >/dev/null 2>&1
assert_rc "T8 --max-age 0 bypasses staleness" 0 "$?"

NULL_FIXTURE="$TMP/cache-null.json"
cat > "$NULL_FIXTURE" <<'EOF'
{"five_hour":{"utilization":0.0,"resets_at":null},"seven_day":{"utilization":0.0,"resets_at":null}}
EOF
bash "$CAP" --cache "$NULL_FIXTURE" --max-age 0 >/dev/null 2>&1
assert_rc "T9 null resets_at rc=3" 3 "$?"

bash "$CAP" --bogus-flag >/dev/null 2>&1
assert_rc "T10 unknown arg rc=1" 1 "$?"

bash "$CAP" --help >/dev/null 2>&1
assert_rc "T11 --help rc=0" 0 "$?"

bash "$CAP" --cache "$FIXTURE" --max-age 0 --window five_hour >/dev/null 2>&1
assert_rc "T12 underscore window form rc=0" 0 "$?"

EPOCH_FIXTURE="$TMP/cache-epoch.json"
cat > "$EPOCH_FIXTURE" <<EOF
{"five_hour":{"utilization":42.0,"resets_at":"1783760400"},"seven_day":{"utilization":93.0,"resets_at":"1783760400"},"seven_day_oauth_apps":null,"account":"$ACCT"}
EOF

out=$(bash "$CAP" --cache "$EPOCH_FIXTURE" --max-age 0 2>&1)
rc=$?
assert_rc "T14 epoch five-hour rc=0" 0 "$rc"
assert_match "T14 epoch five-hour HH:MM shape" '^[0-2][0-9]:[0-5][0-9]$' "$out"

out=$(bash "$CAP" --cache "$EPOCH_FIXTURE" --max-age 0 --epoch 2>&1)
assert_rc "T15 epoch five-hour --epoch rc=0" 0 "$?"
assert_match "T15 epoch five-hour --epoch value" '^1783760400$' "$out"

out=$(bash "$CAP" --cache "$EPOCH_FIXTURE" --max-age 0 --raw 2>&1)
assert_rc "T16 epoch five-hour --raw rc=0" 0 "$?"
assert_match "T16 epoch five-hour --raw value" '^1783760400$' "$out"

out=$(bash "$CAP" --cache "$EPOCH_FIXTURE" --max-age 0 --window seven-day 2>&1)
assert_rc "T17 epoch seven-day rc=0" 0 "$?"
assert_match "T17 epoch seven-day HH:MM shape" '^[0-2][0-9]:[0-5][0-9]$' "$out"

out=$(bash "$CAP" --cache "$EPOCH_FIXTURE" --max-age 0 --window seven-day --epoch 2>&1)
assert_rc "T18 epoch seven-day --epoch rc=0" 0 "$?"
assert_match "T18 epoch seven-day --epoch value" '^1783760400$' "$out"

if timeout --version 2>/dev/null | grep -qi coreutils; then
    mkdir -p "$TMP/wedged-bin"
    cat > "$TMP/wedged-bin/python3" <<'EOF'
#!/usr/bin/env bash
trap '' TERM
sleep 30
EOF
    chmod +x "$TMP/wedged-bin/python3"
    start=$(date +%s)
    out=$(PATH="$TMP/wedged-bin:$PATH" PY_ARMOR_TIMEOUT=1 PY_ARMOR_KILL_AFTER=1 \
        bash "$CAP" --cache "$FIXTURE" --max-age 0 2>&1)
    rc=$?
    elapsed=$(( $(date +%s) - start ))
    assert_rc "T13 wedged stub fails with rc=3" 3 "$rc"
    assert_match "T13 wedged stub surfaces a clean ERR line" 'ERR cap-reset-time:' "$out"
    if [ "$elapsed" -lt 15 ]; then
        echo "PASS T13 bounded (${elapsed}s)"
    else
        echo "FAIL T13 bounded — took ${elapsed}s"
        FAILED=$((FAILED + 1))
    fi

    start=$(date +%s)
    out=$(PATH="$TMP/wedged-bin:$PATH" PY_ARMOR_TIMEOUT=1 PY_ARMOR_KILL_AFTER=1 \
        bash "$CAP" --cache "$EPOCH_FIXTURE" --max-age 0 --epoch 2>&1)
    rc=$?
    elapsed=$(( $(date +%s) - start ))
    assert_rc "T19 epoch survives wedged stub rc=0" 0 "$rc"
    assert_match "T19 epoch value despite wedged stub" '^1783760400$' "$out"
    if [ "$elapsed" -lt 15 ]; then
        echo "PASS T19 bounded (${elapsed}s)"
    else
        echo "FAIL T19 bounded — took ${elapsed}s"
        FAILED=$((FAILED + 1))
    fi
else
    echo "SKIP T13 (no GNU coreutils timeout on this runner)"
fi

MISMATCH_FIXTURE="$TMP/cache-mismatch.json"
cat > "$MISMATCH_FIXTURE" <<'EOF'
{"five_hour":{"utilization":42.0,"resets_at":"2026-05-25T11:40:01.173252+00:00"},"seven_day":{"utilization":15.0,"resets_at":"2026-05-30T09:00:00+00:00"},"account":"uuid-hash-of-a-different-account"}
EOF
out=$(bash "$CAP" --cache "$MISMATCH_FIXTURE" --max-age 0 2>&1)
rc=$?
assert_rc "T20 account-mismatched cache rc=3" 3 "$rc"
assert_match "T20 account-mismatched cache ERR line" 'does not match the current session' "$out"

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
