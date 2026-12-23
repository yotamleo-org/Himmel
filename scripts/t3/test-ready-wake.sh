#!/usr/bin/env bash
# scripts/t3/test-ready-wake.sh - fixture suite for ready-wake.sh.
# Promise: a worker READY with no reachable chief wake target, or a failed send, would pass silently instead of failing loud.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SUT="$HERE/ready-wake.sh"
T="$(mktemp -d "${TMPDIR:?}/ready-wake-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_rc() { local n="$1" want="$2" rc; shift 2; "$@" >"$T/out" 2>"$T/err"; rc=$?; if [ "$rc" = "$want" ]; then ok "$n"; else bad "$n (rc=$rc)"; fi; }
expect_in() { if grep -q -- "$2" "$3"; then ok "$1"; else bad "$1 (missing: $2)"; fi; }

cat > "$T/send-ok" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1" > "$STUB_TARGET"
cat "$2" > "$STUB_MSG" # read-sink-ok: test stub reads the message file ready-wake.sh just made
exit 0
STUB
cat > "$T/send-fail" <<'STUB'
#!/usr/bin/env bash
exit 7
STUB
chmod +x "$T/send-ok" "$T/send-fail"
export STUB_TARGET="$T/target" STUB_MSG="$T/msg"
unset T3_DELEGATED_CHILD T3_PARENT_THREAD_ID HIMMEL_CHIEF_THREAD_ID

export T3_DELEGATED_CHILD=1 READY_WAKE_SEND_CMD="$T/send-fail"
expect_rc "delegated child wakes by completion" 0 bash "$SUT" send --pr 5
expect_in "delegated child names its mode" "READY-WAKE mode=delegated-completion" "$T/out"
expect_rc "delegated child with a malformed chief id still refuses" 2 bash "$SUT" check --chief-thread --pr-park
unset T3_DELEGATED_CHILD
T3_PARENT_THREAD_ID=parent-1 expect_rc "parent thread id counts as delegated" 0 bash "$SUT" send

export READY_WAKE_SEND_CMD="$T/send-ok"
expect_rc "explicit chief thread sends" 0 bash "$SUT" send --chief-thread chief-1 --pr 12 --url https://example.test/pr/12 --head abc123
expect_in "send reached the chief target" "^chief-1$" "$T/target"
expect_in "message carries the PR and head" "READY pr=12 url=https://example.test/pr/12 head=abc123" "$T/msg"
rm -f "$T/target"
HIMMEL_CHIEF_THREAD_ID=chief-env expect_rc "env chief thread sends" 0 bash "$SUT" send --pr 3
expect_in "env target reached" "^chief-env$" "$T/target"
rm -f "$T/target"
expect_rc "check validates without sending" 0 bash "$SUT" check --chief-thread chief-1
if [ ! -e "$T/target" ]; then ok "check sends nothing"; else bad "check sends nothing"; fi

export READY_WAKE_SEND_CMD="$T/send-fail"
expect_rc "send failure fails loud" 1 bash "$SUT" send --chief-thread chief-1
expect_in "failure names target and rc" "chief thread 'chief-1' exited rc=7" "$T/err"

expect_rc "no wake target refuses with rc 2" 2 bash "$SUT" send
expect_in "refusal says no chief wake target reachable" "READY-WAKE REFUSED: no chief wake target reachable" "$T/err"
expect_rc "check without a target refuses with rc 2" 2 bash "$SUT" check
expect_rc "invalid target refuses with rc 2" 2 bash "$SUT" send --chief-thread 'a b;rm'
expect_rc "unknown mode is a usage error" 2 bash "$SUT" nope
expect_rc "unknown arg is a usage error" 2 bash "$SUT" send --bogus

echo "ready-wake: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
