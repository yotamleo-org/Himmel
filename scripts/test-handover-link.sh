#!/usr/bin/env bash
# Smoke test for scripts/handover-link.sh CLI.
set -uo pipefail

CLI="$(cd "$(dirname "$0")" && pwd)/handover-link.sh"
[ -x "$CLI" ] || chmod +x "$CLI"

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_stdout_has() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *)
            echo "FAIL $label — stdout missing: $needle"
            FAILED=$((FAILED + 1))
            ;;
    esac
}

FAILED=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# shellcheck disable=SC1091
{ . "$(dirname "$0")/lib/testlib-config-isolation.sh" && isolate_himmel_config "$TMP"; } || { echo "FAIL - config isolation unavailable" >&2; exit 1; }

mkdir -p "$TMP/dotenv-cache"; : > "$TMP/dotenv-cache/.env"
export HIMMELCTL_CACHE_DIR="$TMP/dotenv-cache"

unset HANDOVER_DIR
out=$(bash "$CLI" 2>&1)
rc=$?
assert_rc "T1 status default mode A" 0 "$rc"
assert_stdout_has "T1 reports mode A" "mode:       A" "$out"

mkdir -p "$TMP/ext"
out=$(HANDOVER_DIR="$TMP/ext" bash "$CLI" status 2>&1)
rc=$?
assert_rc "T2 status mode B" 0 "$rc"
assert_stdout_has "T2 reports mode B" "mode:       B" "$out"

HANDOVER_DIR="$TMP/does-not-exist" bash "$CLI" doctor >/dev/null 2>&1
assert_rc "T3 doctor fails on missing HANDOVER_DIR" 1 "$?"

REPO=$(git rev-parse --show-toplevel)
mkdir -p "$REPO/.tmp-handover-self"
HANDOVER_DIR="$REPO/.tmp-handover-self" bash "$CLI" doctor >/dev/null 2>&1
rc=$?
rm -rf "$REPO/.tmp-handover-self"
assert_rc "T4 doctor flags HANDOVER_DIR inside repo" 1 "$rc"

out=$(bash "$CLI" --help 2>&1)
rc=$?
assert_rc "T5 --help rc=0" 0 "$rc"
assert_stdout_has "T5 --help prints usage" "Usage:" "$out"

bash "$CLI" wat >/dev/null 2>&1
assert_rc "T6 unknown verb rc=64" 64 "$?"

unset HANDOVER_DIR
T7REPO="$TMP/modeA-repo"
mkdir -p "$T7REPO/handovers"
git init -q "$T7REPO"
( cd "$T7REPO" && bash "$CLI" doctor ) >/dev/null 2>&1
assert_rc "T7 doctor mode A healthy" 0 "$?"

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
