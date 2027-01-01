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
for cmd in bash sh git uname dirname basename head sed grep mkdir node sha256sum shasum cut chmod mv rm cat tr env; do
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

# shellcheck disable=SC2016
tricky_prof="$TMP/prof\$HOME/sub\`echo PWNED\`"
mkdir -p "$tricky_prof" "$TMP/stub-bin" || exit 1
cat > "$TMP/stub-bin/claude" <<'SH'
#!/bin/sh
printf '%s\n' "$@" > "$CLAUDE_ARGV_OUT"
SH
chmod +x "$TMP/stub-bin/claude"
expected_mcp=$(HIMMEL_PROFILE_SETTINGS_DIR="$tricky_prof" bash "$ROOT/scripts/lanes/profile-settings.sh" chief --mcp-config)

out_at=$(HIMMEL_PROFILE_SETTINGS_DIR="$tricky_prof" PATH="$TMP/with-at" bash "$SR" 07:22 "$TMP/chief-doc.md" 2>&1)
rc=$?
assert_rc "T6a tricky MCP dir with at rc=0" 0 "$rc"
at_cmd=$(printf '%s\n' "$out_at" | grep '^claude --settings ' | head -n 1)
CLAUDE_ARGV_OUT="$TMP/t6a-argv" PATH="$TMP/stub-bin:$PATH" sh -c "$at_cmd"
got_at_mcp=$(awk '$0 == "--mcp-config" { getline; print; exit }' "$TMP/t6a-argv")
if [ "$got_at_mcp" = "$expected_mcp" ]; then
    echo "PASS T6a at branch preserves literal dollar and backtick in MCP path"
else
    echo "FAIL T6a at branch expanded MCP path: got [$got_at_mcp], want [$expected_mcp]"
    FAILED=$((FAILED + 1))
fi

out_cron=$(HIMMEL_PROFILE_SETTINGS_DIR="$tricky_prof" PATH="$TMP/no-at" bash "$SR" 07:22 "$TMP/chief-doc.md" 2>&1)
rc=$?
assert_rc "T6b tricky MCP dir with crontab rc=0" 0 "$rc"
cron_line=$(printf '%s\n' "$out_cron" | grep 'crontab -$' | head -n 1)
cat > "$TMP/stub-bin/crontab" <<'SH'
#!/bin/sh
if [ "$1" = "-l" ]; then exit 0; fi
cat > "$CRON_OUT"
SH
chmod +x "$TMP/stub-bin/crontab"
CRON_OUT="$TMP/t6b-cron" PATH="$TMP/stub-bin:$PATH" sh -c "$cron_line"
cron_cmd=$(sed 's/^[^ ]* [^ ]* [^ ]* [^ ]* [^ ]* //' "$TMP/t6b-cron")
CLAUDE_ARGV_OUT="$TMP/t6b-argv" PATH="$TMP/stub-bin:$PATH" sh -c "$cron_cmd"
got_cron_mcp=$(awk '$0 == "--mcp-config" { getline; print; exit }' "$TMP/t6b-argv")
if [ "$got_cron_mcp" = "$expected_mcp" ]; then
    echo "PASS T6b crontab branch preserves literal dollar and backtick in MCP path"
else
    echo "FAIL T6b crontab branch expanded MCP path: got [$got_cron_mcp], want [$expected_mcp]"
    FAILED=$((FAILED + 1))
fi

remove_line=$(printf '%s\n' "$out_cron" | grep 'crontab -$' | tail -n 1)
mkdir -p "$TMP/read-bin" || exit 1
cat > "$TMP/read-bin/crontab" <<'SH'
#!/bin/sh
if [ "$1" = "-l" ]; then
    case "$READ" in
        ok) cat "$CRON_OUT"; exit 0 ;;
        warn) cat "$CRON_OUT"; echo "crontab: a harmless warning" >&2; exit 0 ;;
        none) echo "no crontab for $(id -un)" >&2 ;;
        rows) cat "$CRON_OUT"; echo "no crontab for $(id -un)" >&2 ;;
        flaky) [ ! -e "$CRON_OUT.again" ] || echo "no crontab for $(id -un)" >&2; : > "$CRON_OUT.again" ;;
        path) echo "crontab: cannot read /srv/no crontab for x/spool: Permission denied" >&2 ;;
    esac
    exit 1
fi
cat > "$CRON_OUT"
SH
chmod +x "$TMP/read-bin/crontab"
printed() {
    printf '0 3 * * * keepme\n9 9 * * * old HIMMEL-Resume-x\n' > "$TMP/t7-cron"
    READ="$1" CRON_OUT="$TMP/t7-cron" PATH="$TMP/read-bin:$PATH" sh -c "$2" >/dev/null 2>&1
    printf '%s %s %s' "$(grep -c keepme "$TMP/t7-cron")" "$(grep -c HIMMEL-Resume-x "$TMP/t7-cron")" "$(grep -c 'claude --settings' "$TMP/t7-cron")"
}
for read in path silent rows flaky; do
    assert_rc "T7 printed install after a failed read ($read) changes nothing" "1 1 0" "$(printed "$read" "$cron_line")"
    assert_rc "T7 printed removal after a failed read ($read) changes nothing" "1 1 0" "$(printed "$read" "$remove_line")"
done
assert_rc "T7 printed install keeps the other jobs" "1 1 1" "$(printed ok "$cron_line")"
assert_rc "T7 printed install after a read with a warning keeps the other jobs" "1 1 1" "$(printed warn "$cron_line")"
assert_rc "T7 a warning of the read stays out of the schedule" 0 "$(grep -c 'harmless warning' "$TMP/t7-cron")"
assert_rc "T7 printed install works without a crontab" "0 0 1" "$(printed none "$cron_line")"
assert_rc "T7 printed removal keeps the other jobs" "1 1 0" "$(printed ok "$cron_line
$remove_line")"

second_line=$(HIMMEL_PROFILE_SETTINGS_DIR="$tricky_prof" PATH="$TMP/no-at" bash "$SR" 08:33 "$TMP/chief-doc.md" 2>&1 | grep 'crontab -$' | head -n 1)
assert_rc "T7 removing one resume job keeps the other one" "1 1 1" "$(printed ok "$cron_line
$second_line
$remove_line")"
assert_rc "T7 the resume job that is left is the other one" 1 "$(grep -c '^33 08 .*claude --settings' "$TMP/t7-cron")"

pct_prof="$TMP/100%/profiles"
mkdir -p "$pct_prof" || exit 1
expected_pct_mcp=$(HIMMEL_PROFILE_SETTINGS_DIR="$pct_prof" bash "$ROOT/scripts/lanes/profile-settings.sh" chief --mcp-config)
out_pct=$(HIMMEL_PROFILE_SETTINGS_DIR="$pct_prof" PATH="$TMP/no-at" bash "$SR" 07:22 "$TMP/chief-doc.md" 2>&1)
rc=$?
assert_rc "T6c 100% folder with crontab rc=0" 0 "$rc"
pct_cron_line=$(printf '%s\n' "$out_pct" | grep 'crontab -$' | head -n 1)
CRON_OUT="$TMP/t6c-cron" PATH="$TMP/stub-bin:$PATH" sh -c "$pct_cron_line"
pct_entry=$(cat "$TMP/t6c-cron")
assert_contains "T6c crontab entry escapes percent as \\%" '100\%' "$pct_entry"
assert_not_contains "T6c crontab entry has no unescaped 100%" '100%/' "$pct_entry"
pct_cmd=$(sed -e 's/^[^ ]* [^ ]* [^ ]* [^ ]* [^ ]* //' -e 's/\\%/%/g' "$TMP/t6c-cron")
CLAUDE_ARGV_OUT="$TMP/t6c-argv" PATH="$TMP/stub-bin:$PATH" sh -c "$pct_cmd"
got_pct_mcp=$(awk '$0 == "--mcp-config" { getline; print; exit }' "$TMP/t6c-argv")
if [ "$got_pct_mcp" = "$expected_pct_mcp" ]; then
    echo "PASS T6c crontab branch preserves literal 100% after cron unescaping"
else
    echo "FAIL T6c crontab branch lost 100% MCP path: got [$got_pct_mcp], want [$expected_pct_mcp]"
    FAILED=$((FAILED + 1))
fi

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
