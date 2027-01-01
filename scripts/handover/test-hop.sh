#!/usr/bin/env bash
# Smoke test for scripts/handover/hop.sh.
#
# Covers the snapshot-writing path, the printed command, and that nothing is
# scheduled.
set -uo pipefail

HOP="$(cd "$(dirname "$0")" && pwd)/hop.sh"
[ -x "$HOP" ] || chmod +x "$HOP"

unset HOP_PROFILE HOP_MODEL HIMMEL_SESSION_MODEL ANTHROPIC_MODEL ANTHROPIC_BASE_URL HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_LEG WORKER_SESSION_LANE
unset CLAUDE_CODE_SESSION_ID CLAUDE_PID WORKER_SESSION_ID WORKER_SESSION_DOC HEADED_ARM_LAUNCH_RECORD HIMMEL_BUS_NAME CONTEXT_FILL_TRANSCRIPT SESSION_NAME_CMDLINE_FILE
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CMD GH_CMD
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/claude"
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/gh"
chmod +x "$TMP/bin/claude" "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"
SLUG="dpz$$"
mkdir -p "$TMP/handovers/$SLUG"
export HOME="$TMP/home" HIMMEL_CONFIG_DIR="$TMP/home/.himmel" HANDOVER_DIR="$TMP/handovers" USER_SLUG="$SLUG" GIT_ALLOW_PROTOCOL=none
setup_root() {
    git init -q "$TMP/handovers" || return 1
    git -C "$TMP/handovers" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m fixture || return 1
    git -C "$TMP/handovers" branch "handover/$SLUG-fixture"
}
setup_root || { echo "FAIL setup: the fixture handover root"; exit 1; }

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

FAILED=0
export HIMMEL_PROFILE_SETTINGS_DIR="$TMP/profiles"
export HIMMELCTL_CACHE_DIR="$TMP/cache"
export CLAUDE_CONFIG_DIR="$TMP/claude-cfg"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message "test message" --print --dry-run 2>&1)
rc=$?
assert_rc "T1 print dry-run rc=0" 0 "$rc"
assert_contains "T1 mentions snapshot path" "$TMP/handovers/$SLUG/context-hop-" "$out"
assert_contains "T1 prints operator command" "\"load" "$out"
assert_contains "T1 embeds message in snapshot body" "test message" "$out"
assert_contains "T1 operator command applies --settings" "claude --settings '" "$out"
assert_contains "T1 default role profile is user" "/user.json'" "$out"
out=$(env HIMMEL_CONSOLE_DOC=/x/doc.md bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
assert_contains "T1 chief hop uses the chief profile" "/chief.json'" "$out"
out=$(env HIMMEL_CONSOLE_LEG=1 HOP_MODEL=claude-sonnet-5-5 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
assert_contains "T1 worker hop uses worker-impl" "/worker-impl.json'" "$out"
out=$(env HOP_PROFILE=bare HIMMEL_CONSOLE_DOC=/x/doc.md bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
assert_contains "T1 HOP_PROFILE overrides the inferred role" "/bare.json'" "$out"
out=$(env HOP_PROFILE=no-such-profile bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T1 unknown profile fails closed" 2 "$rc"

printf '# worker\n> profile: design\nRETASK token T-x\n' > "$TMP/design-worker.md"
printf '# worker\nRETASK token T-x\n' > "$TMP/plain-worker.md"
out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --doc "$TMP/design-worker.md" --message m --print --dry-run 2>&1)
assert_contains "T1b --doc with an explicit profile hops as design" "/design.json'" "$out"
out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --doc "$TMP/plain-worker.md" --message m --print --dry-run 2>&1)
assert_contains "T1b --doc worker doc hops as worker-impl" "/worker-impl.json'" "$out"
out=$(env HIMMEL_CONSOLE_DOC="$TMP/design-worker.md" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
assert_contains "T1b HIMMEL_CONSOLE_DOC file is read for its role" "/design.json'" "$out"
out=$(env HOP_PROFILE=bare bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --doc "$TMP/design-worker.md" --message m --print --dry-run 2>&1)
assert_contains "T1b HOP_PROFILE beats the doc" "/bare.json'" "$out"
out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --doc "$TMP/no-such-doc.md" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T1b missing --doc is a usage error" 1 "$rc"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message "test" --dry-run 2>&1)
rc=$?
assert_rc "T2 default dry-run rc=0" 0 "$rc"
assert_contains "T2 default mode prints the operator command" "claude --settings '" "$out"
assert_not_contains "T2 nothing is scheduled" "would invoke" "$out"

for gone in --delay --schedule --force; do
    bash "$HOP" --handover-root "$TMP/handovers/$SLUG" "$gone" --dry-run >/dev/null 2>&1
    assert_rc "T3 $gone is gone with the timed relaunch" 1 "$?"
done

bash "$HOP" --handover-root "$TMP/does-not-exist" --dry-run >/dev/null 2>&1
rc=$?
assert_rc "T6 missing handover root rc=2" 2 "$rc"

bash "$HOP" --bogus-flag >/dev/null 2>&1
rc=$?
assert_rc "T7 unknown arg rc=1" 1 "$rc"

before=$(find "$TMP/handovers/$SLUG" -name "context-hop-*.md" 2>/dev/null | wc -l)
bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message "live write test" --print >/dev/null 2>&1
rc=$?
assert_rc "T8 live --print rc=0" 0 "$rc"
after=$(find "$TMP/handovers/$SLUG" -name "context-hop-*.md" 2>/dev/null | wc -l)
if [ "$after" -eq $((before + 1)) ]; then
    echo "PASS T8 snapshot file created"
else
    echo "FAIL T8 expected $((before + 1)) snapshots, found $after"
    FAILED=$((FAILED + 1))
fi

snapshot=$(find "$TMP/handovers/$SLUG" -name "context-hop-*.md" | head -1)
[ -f "$snapshot" ] && body=$(cat "$snapshot") || body=""
assert_contains "T9 snapshot has frontmatter" "session_kind: context-hop snapshot" "$body"
assert_contains "T9 snapshot has operator message section" "Operator message" "$body"
assert_contains "T9 snapshot embeds the live message" "live write test" "$body"
assert_contains "T9 snapshot has cold-start prompt" "Cold-start context-hop" "$body"

bash "$HOP" --help >/dev/null 2>&1
rc=$?
assert_rc "T10 --help rc=0" 0 "$rc"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message "origin-test" --dry-run 2>&1)
assert_contains "T12 snapshot has an 'Origin repo' line" "Origin repo:" "$out"

mkdir -p "$TMP/state/tester"
out=$(HANDOVER_DIR="$TMP/state" USER_SLUG=tester bash "$HOP" --message "h335" --print --dry-run 2>&1)
rc=$?
assert_rc "T15 HANDOVER_DIR resolution rc=0" 0 "$rc"
assert_contains "T15 snapshot under <HANDOVER_DIR>/<USER_SLUG>" "$TMP/state/tester/context-hop-" "$out"

assert_contains "T16 body cites resolved root" "$TMP/state/tester/next-session-resume.md" "$out"
assert_not_contains "T16 no hardcoded handover-repo path in output" "handovers/" "$out"

out=$(HANDOVER_DIR="$TMP/state-missing" USER_SLUG=tester bash "$HOP" --print --dry-run 2>&1)
rc=$?
assert_rc "T17 missing HANDOVER_DIR fail-closed rc=2" 2 "$rc"
assert_contains "T17 diagnostic" "cannot resolve handover root" "$out"

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
own="$TMP/own-checkout"
mkdir -p "$own/scripts"
cp -r "$ROOT/scripts/lib" "$own/scripts/lib"
cp -r "$ROOT/scripts/handover" "$own/scripts/handover"
cp -r "$ROOT/scripts/lanes" "$own/scripts/lanes"
mkdir -p "$own/state-fixture/ownslug"
printf 'HANDOVER_DIR=%s\nUSER_SLUG=ownslug\n' "$own/state-fixture" > "$own/.env"
foreign="$TMP/foreign-repo"
mkdir -p "$foreign/nested"
( cd "$foreign" && git init -q )

mkdir "$TMP/t18-home"
out=$(cd "$foreign/nested" && env -u HANDOVER_DIR -u USER_SLUG -u HIMMEL_CONFIG_DIR HOME="$TMP/t18-home" bash "$own/scripts/handover/hop.sh" --message "dotenv-root" --print --dry-run 2>&1)
rc=$?
assert_rc "T18 own-checkout .env resolves rc=0" 0 "$rc"
assert_contains "T18 snapshot under own-checkout's HANDOVER_DIR, not the foreign CWD repo" "$own/state-fixture/ownslug/context-hop-" "$out"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message "banner" 2>&1)
assert_contains "T19 live default run says nothing was scheduled" "Nothing was scheduled" "$out"
assert_contains "T19 live default run prints the operator command" "claude --settings '" "$out"
assert_contains "T19 live run sweeps the fixture root, never a configured one" "handover/$SLUG-fixture" "$out"

printf '# real handover\n' > "$TMP/real-handover.md"
snap_before=$(find "$TMP/handovers/$SLUG" -name 'context-hop-*.md' | wc -l)
out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover "$TMP/real-handover.md" --dry-run 2>&1)
rc=$?
assert_rc "T21 --handover dry-run rc=0" 0 "$rc"
assert_contains "T21 command loads the named handover" "load $TMP/real-handover.md" "$out"
assert_not_contains "T21 no snapshot path in the output" "context-hop-" "$out"
out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover "$TMP/real-handover.md" --print --dry-run 2>&1)
assert_contains "T21 print mode loads the named handover" "load $TMP/real-handover.md" "$out"
assert_not_contains "T21 print mode names no snapshot" "context-hop-" "$out"

bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover "$TMP/real-handover.md" --print >/dev/null 2>&1
assert_rc "T22 live --handover --print rc=0" 0 "$?"
snap_after=$(find "$TMP/handovers/$SLUG" -name 'context-hop-*.md' | wc -l)
if [ "$snap_after" = "$snap_before" ]; then echo "PASS T22 live --handover wrote no snapshot"
else echo "FAIL T22 snapshot count $snap_before -> $snap_after"; FAILED=$((FAILED + 1)); fi

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover "$TMP/nope.md" --dry-run 2>&1)
rc=$?
assert_rc "T23 missing --handover file rc=1" 1 "$rc"
assert_contains "T23 ERR names the flag" "ERR hop: --handover is not a file" "$out"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover= --dry-run 2>&1)
assert_rc "T23b --handover= rc=1" 1 "$?"
out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --dry-run --handover 2>&1)
assert_rc "T23b trailing --handover rc=1" 1 "$?"
assert_contains "T23b trailing flag ERR" "ERR hop: --handover is not a file" "$out"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover "$TMP/real-handover.md" --message m --dry-run 2>&1)
rc=$?
assert_rc "T24 --handover with --message rc=1" 1 "$rc"
assert_contains "T24 ERR explains" "ERR hop: --handover and --message are mutually exclusive" "$out"

mkdir -p "$TMP/cache/launch-logs" "$TMP/claude-cfg/projects/proj1"
T25_SID="11111111-2222-3333-4444-555555555555"
printf 'headed-arm-worker: profile=worker-impl lane=native model=claude-sonnet-5-5 role=impl session=PROJ-1-w1 session_id=%s launched=2026-12-30T10:00:00Z\n' "$T25_SID" \
    > "$TMP/cache/launch-logs/PROJ-1-w1.log"
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_CODE_SESSION_ID="$T25_SID" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25a worker hop with launch record rc=0" 0 "$rc"
assert_contains "T25a printed command carries launch-record model" "--model claude-sonnet-5-5 " "$out"
assert_contains "T25a worker hop carries worker-impl MCP allowlist" "/worker-impl.mcp.json --strict-mcp-config " "$out"

T25_SID2="22222222-2222-3333-4444-555555555555"
printf 'headed-arm-worker: profile=worker-impl lane=native model=default role=impl session=PROJ-2-w1 session_id=%s launched=2026-12-30T10:00:00Z\n' "$T25_SID2" \
    > "$TMP/cache/launch-logs/PROJ-2-w1.log"
cat > "$TMP/claude-cfg/projects/proj1/$T25_SID2.jsonl" <<'JSONL'
{"type":"assistant","isSidechain":false,"message":{"model":"claude-sonnet-5-5"}}
{"type":"assistant","isSidechain":true,"message":{"model":"claude-haiku-5-5"}}
{"type":"assistant","isSidechain":false,"message":{"model":"<synthetic>"}}
JSONL
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_CODE_SESSION_ID="$T25_SID2" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25b worker hop falls back from model=default to transcript rc=0" 0 "$rc"
assert_contains "T25b printed command carries transcript model" "--model claude-sonnet-5-5 " "$out"
assert_not_contains "T25b ignores sidechain model" "claude-haiku-5-5" "$out"
assert_not_contains "T25b ignores synthetic model" "<synthetic>" "$out"

printf 'claude\0--model\0claude-sonnet-5-5\0' > "$TMP/t25-cmdline"
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_PID=4242 SESSION_NAME_CMDLINE_FILE="$TMP/t25-cmdline" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25c worker hop reads model from claude cmdline rc=0" 0 "$rc"
assert_contains "T25c printed command carries cmdline model" "--model claude-sonnet-5-5 " "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_CODE_SESSION_ID="$T25_SID" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --model claude-opus-5-5 --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25d --model flag overrides launch record rc=0" 0 "$rc"
assert_contains "T25d printed command carries explicit --model" "--model claude-opus-5-5 " "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25e worker hop refuses when no model can be read rc=2" 2 "$rc"
assert_contains "T25e refusal names --model and HOP_MODEL" "--model" "$out"
assert_not_contains "T25e refusal prints no claude command" "claude --settings" "$out"

out=$(env CLAUDE_CODE_SESSION_ID="$T25_SID2" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25f non-leg hop with readable transcript model rc=0" 0 "$rc"
assert_contains "T25f non-leg hop prints transcript model" "--model claude-sonnet-5-5 " "$out"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25g plain user hop without model stays rc=0" 0 "$rc"
assert_not_contains "T25g plain user hop without model omits --model" "--model " "$out"

bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --model= --dry-run >/dev/null 2>&1
assert_rc "T25h empty --model= rc=1" 1 "$?"
bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --dry-run --model >/dev/null 2>&1
assert_rc "T25h trailing --model rc=1" 1 "$?"

T25_SID3="33333333-2222-3333-4444-555555555555"
printf 'headed-arm-worker: profile=worker-impl lane=native model=claude-opus-5-5 role=impl session=PROJ-3-w1 session_id=%s launched=2026-12-30T10:00:00Z\n' "$T25_SID3" \
    > "$TMP/cache/launch-logs/PROJ-3-w1.log"
printf '{"type":"assistant","isSidechain":false,"message":{"model":"claude-sonnet-5-5"}}\n' \
    > "$TMP/claude-cfg/projects/proj1/$T25_SID3.jsonl"
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_CODE_SESSION_ID="$T25_SID3" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25i mid-session model switch rc=0" 0 "$rc"
assert_contains "T25i transcript model beats older launch record" "--model claude-sonnet-5-5 " "$out"
assert_not_contains "T25i does not keep stale launch-record model" "claude-opus-5-5" "$out"

T25_SID4="44444444-2222-3333-4444-555555555555"
printf 'headed-arm-worker: profile=worker-impl lane=native model=claude-opus-5-5[1m] role=impl session=PROJ-4-w1 session_id=%s launched=2026-12-30T10:00:00Z\n' "$T25_SID4" \
    > "$TMP/cache/launch-logs/PROJ-4-w1.log"
printf '{"type":"assistant","isSidechain":false,"message":{"model":"claude-opus-5-5"}}\n' \
    > "$TMP/claude-cfg/projects/proj1/$T25_SID4.jsonl"
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_CODE_SESSION_ID="$T25_SID4" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25j 1m suffix preserved when base model agrees rc=0" 0 "$rc"
assert_contains "T25j keeps [1m] suffix from launch record" '--model claude-opus-5-5\[1m\] ' "$out"

T25_SID5="55555555-2222-3333-4444-555555555555"
printf 'headed-arm-worker: profile=worker-impl lane=claudex model=gpt-6.1-sol role=impl session=PROJ-5-w1 session_id=%s launched=2026-12-30T10:00:00Z\n' "$T25_SID5" \
    > "$TMP/cache/launch-logs/PROJ-5-w1.log"
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_CODE_SESSION_ID="$T25_SID5" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25k non-native lane refused rc=2" 2 "$rc"
assert_contains "T25k refusal names non-native lane" "claudex" "$out"
assert_not_contains "T25k refusal emits no claude command" "claude --settings" "$out"
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_CODE_SESSION_ID="$T25_SID5" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --model claude-sonnet-5-5 --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25k explicit --model overrides non-native lane refusal rc=0" 0 "$rc"
assert_contains "T25k explicit --model prints native model" "--model claude-sonnet-5-5 " "$out"

T25_SID6="66666666-2222-3333-4444-555555555555"
printf '{"type":"assistant","isSidechain":false,"message":{"model":"anthropic/claude-sonnet-5.5"}}\n' \
    > "$TMP/claude-cfg/projects/proj1/$T25_SID6.jsonl"
out=$(env CLAUDE_CODE_SESSION_ID="$T25_SID6" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25l openrouter transcript model without launch record refused rc=2" 2 "$rc"
assert_contains "T25l refusal names the non-native model" "anthropic/claude-sonnet-5.5" "$out"
assert_not_contains "T25l refusal prints no claude command" "claude --settings" "$out"

T25_SID7="77777777-2222-3333-4444-555555555555"
printf '{"type":"assistant","isSidechain":false,"message":{"model":"deepseek-flash"}}\n' \
    > "$TMP/claude-cfg/projects/proj1/$T25_SID7.jsonl"
out=$(env CLAUDE_CODE_SESSION_ID="$T25_SID7" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25l deepseek transcript model without launch record refused rc=2" 2 "$rc"
assert_contains "T25l refusal names deepseek-flash" "deepseek-flash" "$out"
assert_not_contains "T25l deepseek refusal prints no claude command" "claude --settings" "$out"

out=$(env ANTHROPIC_BASE_URL="https://openrouter.ai/api" CLAUDE_CODE_SESSION_ID="$T25_SID2" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25l custom ANTHROPIC_BASE_URL refused rc=2" 2 "$rc"
assert_not_contains "T25l custom endpoint prints no claude command" "claude --settings" "$out"

T25_SID8="88888888-2222-3333-4444-555555555555"
printf 'headed-arm-worker: profile=worker-impl lane=claudex model=gpt-6.1-sol role=impl session=reused-bus launched=2026-12-29T10:00:00Z\n' \
    > "$TMP/cache/launch-logs/reused-bus.log"
printf '{"type":"assistant","isSidechain":false,"message":{"model":"claude-sonnet-5-5"}}\n' \
    > "$TMP/claude-cfg/projects/proj1/$T25_SID8.jsonl"
out=$(env HIMMEL_CONSOLE_LEG=1 HIMMEL_BUS_NAME=reused-bus CLAUDE_CODE_SESSION_ID="$T25_SID8" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25m native session transcript beats stale unverified fallback launch log rc=0" 0 "$rc"
assert_contains "T25m prints native transcript model instead of refusing on stale bus log" "--model claude-sonnet-5-5 " "$out"

T25_SID9="99999999-2222-3333-4444-555555555555"
printf 'claude\0--model\0claude-opus-4-6[1m]\0' > "$TMP/t25n-cmdline"
printf '{"type":"assistant","isSidechain":false,"message":{"model":"claude-opus-4-6"}}\n' \
    > "$TMP/claude-cfg/projects/proj1/$T25_SID9.jsonl"
out=$(env HIMMEL_CONSOLE_DOC=/x/doc.md CLAUDE_PID=5151 SESSION_NAME_CMDLINE_FILE="$TMP/t25n-cmdline" CLAUDE_CODE_SESSION_ID="$T25_SID9" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25n chief hop with [1m] cmdline and bare transcript rc=0" 0 "$rc"
assert_contains "T25n preserves [1m] suffix from chief cmdline" '--model claude-opus-4-6\[1m\] ' "$out"

T25_SID10="aaaaaaaa-2222-3333-4444-555555555555"
printf 'headed-arm-worker: profile=worker-impl lane=claudex model=gpt-6.1-sol role=impl session=other-sess-bus session_id=00000000-0000-0000-0000-000000000001 launched=2026-12-29T10:00:00Z\n' \
    > "$TMP/cache/launch-logs/other-sess-bus.log"
out=$(env HIMMEL_CONSOLE_LEG=1 HIMMEL_BUS_NAME=other-sess-bus CLAUDE_CODE_SESSION_ID="$T25_SID10" ANTHROPIC_MODEL=claude-sonnet-5-5 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25o foreign bus log skipped and falls through to ANTHROPIC_MODEL rc=0" 0 "$rc"
assert_contains "T25o uses ANTHROPIC_MODEL instead of foreign bus log" "--model claude-sonnet-5-5 " "$out"

printf '# worker\nRETASK token T-x\n' > "$TMP/other-sess-doc.md"
printf 'headed-arm-worker: profile=worker-impl lane=native model=claude-opus-5-5 role=impl session=other-sess-doc session_id=00000000-0000-0000-0000-000000000002 launched=2026-12-29T10:00:00Z\n' \
    > "$TMP/cache/launch-logs/other-sess-doc.log"
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_CODE_SESSION_ID="$T25_SID10" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --doc "$TMP/other-sess-doc.md" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25o foreign doc log skipped and falls through to normal refusal rc=2" 2 "$rc"
assert_not_contains "T25o does not reuse foreign doc log model" "claude-opus-5-5" "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 HEADED_ARM_LAUNCH_RECORD="$TMP/cache/launch-logs/other-sess-bus.log" CLAUDE_CODE_SESSION_ID="$T25_SID10" ANTHROPIC_MODEL=claude-sonnet-5-5 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25p foreign HEADED_ARM_LAUNCH_RECORD skipped rc=0" 0 "$rc"
assert_contains "T25p falls through to ANTHROPIC_MODEL instead of foreign launch record" "--model claude-sonnet-5-5 " "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 HEADED_ARM_LAUNCH_RECORD="$TMP/cache/launch-logs/reused-bus.log" CLAUDE_CODE_SESSION_ID="$T25_SID8" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25r unverified HEADED_ARM_LAUNCH_RECORD does not block native transcript rc=0" 0 "$rc"
assert_contains "T25r native transcript beats stale unverified HEADED_ARM_LAUNCH_RECORD" "--model claude-sonnet-5-5 " "$out"

T25_SID11="bbbbbbbb-2222-3333-4444-555555555555"
printf 'headed-arm-worker: profile=worker-impl lane=native model=default role=impl session=PROJ-11-w1 session_id=%s launched=2026-12-30T10:00:00Z\n' "$T25_SID11" \
    > "$TMP/cache/launch-logs/PROJ-11-w1.log"
out=$(env HIMMEL_CONSOLE_LEG=1 HEADED_ARM_LAUNCH_RECORD="$TMP/cache/launch-logs/reused-bus.log" CLAUDE_CODE_SESSION_ID="$T25_SID11" ANTHROPIC_MODEL=claude-sonnet-5-5 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25s verified model=default record skips stale unverified launch record rc=0" 0 "$rc"
assert_contains "T25s falls through to ANTHROPIC_MODEL instead of stale claudex record" "--model claude-sonnet-5-5 " "$out"

printf 'headed-arm-worker: profile=worker-impl lane=native model=default role=impl session=nosid-lr launched=2026-12-30T10:00:00Z\n' \
    > "$TMP/cache/launch-logs/nosid-lr.log"
printf 'headed-arm-worker: profile=worker-impl lane=native model=claude-opus-5-5 role=impl session=nosid-bus launched=2026-12-30T10:00:00Z\n' \
    > "$TMP/cache/launch-logs/nosid-bus.log"
out=$(env HIMMEL_CONSOLE_LEG=1 HEADED_ARM_LAUNCH_RECORD="$TMP/cache/launch-logs/nosid-lr.log" HIMMEL_BUS_NAME=nosid-bus bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25t no-sid default HEADED_ARM_LAUNCH_RECORD falls through to bus log rc=0" 0 "$rc"
assert_contains "T25t uses bus log model when no-sid launch record says model=default" "--model claude-opus-5-5 " "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 WORKER_SESSION_LANE=claudex HOP_MODEL=claude-sonnet-5-5 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25u HOP_MODEL does not bypass non-native lane rc=2" 2 "$rc"
assert_not_contains "T25u HOP_MODEL on non-native lane prints no command" "claude --settings" "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 HOP_MODEL=gpt-6.1-sol bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25u non-native HOP_MODEL refused rc=2" 2 "$rc"
assert_not_contains "T25u non-native HOP_MODEL prints no command" "claude --settings" "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 HEADED_ARM_LAUNCH_RECORD="$TMP/cache/launch-logs/reused-bus.log" CONTEXT_FILL_TRANSCRIPT="$TMP/claude-cfg/projects/proj1/$T25_SID8.jsonl" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25v no-sid CONTEXT_FILL_TRANSCRIPT beats stale non-native HEADED_ARM_LAUNCH_RECORD rc=0" 0 "$rc"
assert_contains "T25v prints transcript model over stale no-sid launch record" "--model claude-sonnet-5-5 " "$out"

out=$(env HIMMEL_CONSOLE_DOC=/x/doc.md ANTHROPIC_MODEL="opus[1m]" CONTEXT_FILL_TRANSCRIPT="$TMP/claude-cfg/projects/proj1/$T25_SID9.jsonl" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25w ANTHROPIC_MODEL=opus[1m] with bare transcript id rc=0" 0 "$rc"
assert_contains "T25w preserves [1m] suffix from ANTHROPIC_MODEL alias" '--model claude-opus-4-6\[1m\] ' "$out"

printf 'claude\0--model\0gpt-6.1-sol\0' > "$TMP/t25x-cmdline"
out=$(env HIMMEL_CONSOLE_LEG=1 CLAUDE_PID=5153 SESSION_NAME_CMDLINE_FILE="$TMP/t25x-cmdline" HOP_MODEL=claude-sonnet-5-5 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25x HOP_MODEL does not bypass non-native cmdline model rc=2" 2 "$rc"
assert_not_contains "T25x non-native cmdline with HOP_MODEL prints no command" "claude --settings" "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 HIMMEL_BUS_NAME=reused-bus HOP_MODEL=claude-sonnet-5-5 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25x HOP_MODEL does not bypass non-native fallback bus log rc=2" 2 "$rc"
assert_not_contains "T25x non-native fallback log with HOP_MODEL prints no command" "claude --settings" "$out"

out=$(env HIMMEL_CONSOLE_LEG=1 HIMMEL_SESSION_MODEL=gpt-6.1-sol CONTEXT_FILL_TRANSCRIPT="$TMP/claude-cfg/projects/proj1/$T25_SID8.jsonl" HOP_MODEL=claude-sonnet-5-5 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25x non-native HIMMEL_SESSION_MODEL refuses even with transcript and HOP_MODEL rc=2" 2 "$rc"
assert_not_contains "T25x non-native HIMMEL_SESSION_MODEL prints no command" "claude --settings" "$out"

printf 'claude\0--model\0opus\0' > "$TMP/t25y-cmdline"
out=$(env HIMMEL_CONSOLE_DOC=/x/doc.md CLAUDE_PID=5154 SESSION_NAME_CMDLINE_FILE="$TMP/t25y-cmdline" ANTHROPIC_MODEL="opus[1m]" CONTEXT_FILL_TRANSCRIPT="$TMP/claude-cfg/projects/proj1/$T25_SID9.jsonl" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25y explicit --model opus cmdline beats ANTHROPIC_MODEL=opus[1m] rc=0" 0 "$rc"
assert_contains "T25y keeps bare opus id without adding [1m]" "--model claude-opus-4-6 " "$out"
assert_not_contains "T25y does not append [1m] when cmdline chose bare opus" '\[1m\]' "$out"

printf 'claude\0--model\0opus[1m]\0' > "$TMP/t25q-cmdline"
out=$(env HIMMEL_CONSOLE_DOC=/x/doc.md CLAUDE_PID=5152 SESSION_NAME_CMDLINE_FILE="$TMP/t25q-cmdline" CLAUDE_CODE_SESSION_ID="$T25_SID9" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T25q opus[1m] alias cmdline with full transcript id rc=0" 0 "$rc"
assert_contains "T25q preserves [1m] suffix across alias to full id" '--model claude-opus-4-6\[1m\] ' "$out"

out=$(env HIMMEL_CONSOLE_DOC=/x/doc.md bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T26a chief hop rc=0" 0 "$rc"
assert_contains "T26a chief hop carries --mcp-config and --strict-mcp-config" "/chief.mcp.json --strict-mcp-config" "$out"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
assert_not_contains "T26b user hop omits --mcp-config" "--mcp-config" "$out"
assert_not_contains "T26b user hop omits --strict-mcp-config" "--strict-mcp-config" "$out"

python3 - "$ROOT/scripts/lanes/plugin-profiles.json" "$TMP/bad-mcp-registry.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["chief"]["mcpServers"] = ["qmd", "no-such-mcp-server-test"]
json.dump(d, open(sys.argv[2], "w"))
PY
out=$(env PLUGIN_PROFILES_REGISTRY="$TMP/bad-mcp-registry.json" HIMMEL_CONSOLE_DOC=/x/doc.md bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
rc=$?
assert_rc "T26c unresolved MCP allowlist fails closed rc=2" 2 "$rc"
assert_not_contains "T26c unresolved MCP allowlist prints no claude command" "claude --settings" "$out"

relrepo="$TMP/relrepo"
mkdir -p "$relrepo/sub" "$relrepo/other"
( cd "$relrepo" && git init -q )
printf '# relative handover\n' > "$relrepo/sub/my-handover.md"
relrepo_abs="$(cd -P "$relrepo" && pwd -P)"
out=$(cd "$relrepo/sub" && CDPATH="$relrepo" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover my-handover.md --print 2>&1)
rc=$?
assert_rc "T27a live relative --handover from subfolder rc=0" 0 "$rc"
assert_contains "T27a printed command uses absolute handover path" "\"load $relrepo_abs/sub/my-handover.md\"" "$out"
assert_not_contains "T27a printed command does not keep bare relative path" "\"load my-handover.md\"" "$out"
assert_not_contains "T27a live --handover does not claim SNAPSHOT WRITTEN" "SNAPSHOT WRITTEN" "$out"
assert_contains "T27a live --handover names Handover path" "Handover: $relrepo_abs/sub/my-handover.md" "$out"

out=$(cd "$relrepo/other" && bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover ../sub/my-handover.md --dry-run 2>&1)
rc=$?
assert_rc "T27b dry-run relative ../ --handover rc=0" 0 "$rc"
assert_contains "T27b dry-run resolves ../ handover to absolute path" "\"load $relrepo_abs/sub/my-handover.md\"" "$out"

out=$(bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message "live snap banner" 2>&1)
rc=$?
assert_rc "T27c live snapshot run rc=0" 0 "$rc"
assert_contains "T27c live snapshot run still prints SNAPSHOT WRITTEN" "CONTEXT-HOP SNAPSHOT WRITTEN" "$out"

# shellcheck disable=SC2016
tricky_dir="$relrepo/dir\$HOME/sub\`echo PWNED\`"
mkdir -p "$tricky_dir"
printf '# tricky handover\n' > "$tricky_dir/my-handover.md"
tricky_abs="$(cd -P "$tricky_dir" && pwd -P)/my-handover.md"
out=$(cd "$tricky_dir" && bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover my-handover.md --dry-run 2>&1)
rc=$?
assert_rc "T27d tricky dollar/backtick folder --handover rc=0" 0 "$rc"
cmd_line=$(printf '%s\n' "$out" | grep 'claude --settings ' | head -n 1)
cat > "$TMP/bin/claude" <<'SH'
#!/bin/sh
printf '%s\n' "$@" > "$CLAUDE_ARGV_OUT"
SH
chmod +x "$TMP/bin/claude"
CLAUDE_ARGV_OUT="$TMP/t27d-argv" sh -c "$cmd_line"
got_prompt=$(tail -n 1 "$TMP/t27d-argv")
if [ "$got_prompt" = "load $tricky_abs" ]; then
    echo "PASS T27d pasted command preserves literal dollar and backtick in handover path"
else
    echo "FAIL T27d pasted command expanded handover path: got [$got_prompt], want [load $tricky_abs]"
    FAILED=$((FAILED + 1))
fi
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/claude"
chmod +x "$TMP/bin/claude"

link_base="$TMP/linkdots"
mkdir -p "$link_base/real/sub" "$link_base/from"
printf 'x\n' > "$link_base/real/handover.md"
ln -s "$link_base/real/sub" "$link_base/from/link"
out=$(cd "$link_base/from" && bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --handover link/../handover.md --dry-run 2>&1)
rc=$?
assert_rc "T27f link/.. handover rc=0" 0 "$rc"
want_link="$(cd -P "$link_base/real" && pwd -P)/handover.md"
if printf '%s\n' "$out" | grep -qF "$want_link"; then
    echo "PASS T27f link/.. resolves as the file check did"
else
    echo "FAIL T27f link/.. path: want [$want_link]"
    FAILED=$((FAILED + 1))
fi

apos_prof="$TMP/o'reilly/profiles"
mkdir -p "$apos_prof"
expected_apos_settings=$(HIMMEL_PROFILE_SETTINGS_DIR="$apos_prof" bash "$ROOT/scripts/lanes/profile-settings.sh" user)
out=$(HIMMEL_PROFILE_SETTINGS_DIR="$apos_prof" bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --dry-run 2>&1)
rc=$?
assert_rc "T27e apostrophe settings path rc=0" 0 "$rc"
apos_cmd=$(printf '%s\n' "$out" | grep 'claude --settings ' | head -n 1)
cat > "$TMP/bin/claude" <<'SH'
#!/bin/sh
printf '%s\n' "$@" > "$CLAUDE_ARGV_OUT"
SH
chmod +x "$TMP/bin/claude"
CLAUDE_ARGV_OUT="$TMP/t27e-argv" sh -c "$apos_cmd" 2>/dev/null
sh_rc=$?
assert_rc "T27e pasted apostrophe command parses cleanly rc=0" 0 "$sh_rc"
got_apos_settings=""
[ -f "$TMP/t27e-argv" ] && got_apos_settings=$(awk '$0 == "--settings" { getline; print; exit }' "$TMP/t27e-argv")
if [ "$got_apos_settings" = "$expected_apos_settings" ]; then
    echo "PASS T27e apostrophe settings path preserved verbatim"
else
    echo "FAIL T27e apostrophe settings path broken: got [$got_apos_settings], want [$expected_apos_settings]"
    FAILED=$((FAILED + 1))
fi
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/claude"
chmod +x "$TMP/bin/claude"


if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
