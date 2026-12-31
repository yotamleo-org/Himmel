#!/usr/bin/env bash
# Promise: schedule-resume.sh passes the profile MCP allowlist with --strict-mcp-config and fails closed if it cannot resolve.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
SR="$HERE/schedule-resume.sh"
ROOT="$(cd "$HERE/../.." && pwd -P)"
# shellcheck source=../lib/fixture-tempdir.sh
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$TMP"' EXIT

FAILED=0
export HIMMEL_TEST_FIXTURE=1
export HIMMEL_PROFILE_SETTINGS_DIR="$TMP/profiles"

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label — output missing: $needle"; FAILED=$((FAILED + 1)) ;;
    esac
}

assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "FAIL $label — output unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $label" ;;
    esac
}

mkdir -p "$TMP/with-at" "$TMP/no-at" || exit 1
for cmd in bash sh uname dirname basename head sed grep mkdir node sha256sum shasum cut chmod mv rm cat tr env; do
    p="$(command -v "$cmd")" || continue
    ln -sf "$p" "$TMP/with-at/$cmd"
    ln -sf "$p" "$TMP/no-at/$cmd"
done
printf '#!/bin/sh\nexit 0\n' > "$TMP/with-at/at"
chmod +x "$TMP/with-at/at"

printf '# CHIEF session\n' > "$TMP/chief-doc.md"
printf '# worker\nRETASK token T-x\n' > "$TMP/worker-doc.md"
printf '# regular notes\n' > "$TMP/user-doc.md"

out=$(PATH="$TMP/with-at" bash "$SR" 07:22 "$TMP/chief-doc.md" 2>&1)
rc=$?
assert_rc "T1 chief with at rc=0" 0 "$rc"
assert_contains "T1 chief with at passes --settings" "/chief.json\"" "$out"
assert_contains "T1 chief with at passes --mcp-config and --strict-mcp-config" "/chief.mcp.json\" --strict-mcp-config" "$out"
assert_contains "T1 chief with at uses at heredoc" "at 07:22 <<'CMD'" "$out"

out=$(PATH="$TMP/no-at" bash "$SR" 07:22 "$TMP/chief-doc.md" 2>&1)
rc=$?
assert_rc "T2 chief without at (crontab fallback) rc=0" 0 "$rc"
assert_contains "T2 chief crontab passes --settings" "/chief.json\\\"" "$out"
assert_contains "T2 chief crontab passes --mcp-config and --strict-mcp-config" "/chief.mcp.json\\\" --strict-mcp-config" "$out"
assert_contains "T2 chief crontab uses crontab" "crontab -" "$out"

out=$(PATH="$TMP/with-at" bash "$SR" 08:15 "$TMP/worker-doc.md" 2>&1)
rc=$?
assert_rc "T3 worker with at rc=0" 0 "$rc"
assert_contains "T3 worker passes --settings" "/worker-impl.json\"" "$out"
assert_contains "T3 worker passes --mcp-config and --strict-mcp-config" "/worker-impl.mcp.json\" --strict-mcp-config" "$out"

out=$(PATH="$TMP/with-at" bash "$SR" 09:00 "$TMP/user-doc.md" 2>&1)
rc=$?
assert_rc "T4 plain user doc rc=0" 0 "$rc"
assert_contains "T4 plain user doc passes --settings" "/user.json\"" "$out"
assert_not_contains "T4 plain user doc omits --mcp-config" "--mcp-config" "$out"
assert_not_contains "T4 plain user doc omits --strict-mcp-config" "--strict-mcp-config" "$out"

python3 - "$ROOT/scripts/lanes/plugin-profiles.json" "$TMP/bad-mcp-registry.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["chief"]["mcpServers"] = ["qmd", "no-such-mcp-server-sr"]
json.dump(d, open(sys.argv[2], "w"))
PY
out=$(PLUGIN_PROFILES_REGISTRY="$TMP/bad-mcp-registry.json" PATH="$TMP/with-at" bash "$SR" 07:22 "$TMP/chief-doc.md" 2>&1)
rc=$?
assert_rc "T5 unresolved MCP allowlist fails closed rc=2" 2 "$rc"
assert_not_contains "T5 unresolved MCP allowlist emits no claude command" "claude --settings" "$out"

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
