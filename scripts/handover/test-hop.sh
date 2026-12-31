#!/usr/bin/env bash
# Smoke test for scripts/handover/hop.sh.
#
# Covers the snapshot-writing path, the printed command, and that nothing is
# scheduled.
set -uo pipefail

HOP="$(cd "$(dirname "$0")" && pwd)/hop.sh"
[ -x "$HOP" ] || chmod +x "$HOP"

unset HOP_PROFILE HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_LEG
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
out=$(env HIMMEL_CONSOLE_LEG=1 bash "$HOP" --handover-root "$TMP/handovers/$SLUG" --message m --print --dry-run 2>&1)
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


if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
