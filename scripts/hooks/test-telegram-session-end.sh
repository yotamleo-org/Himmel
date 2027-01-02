#!/usr/bin/env bash
# Hermetic smoke test for scripts/hooks/telegram-session-end.sh.
#
# Builds a throwaway git repo + transcript, drives the hook in CHILD MODE
# (`__himmel_detached <payload-file>`, same seam test-jira-nudge-on-end.sh
# uses) with a stub `bun` on PATH, and asserts: (1) HIMMEL_SESSION_STATUS=0
# -> silent no-op, bun never invoked, and no chat id from a repo .env reaches
# the relay; (2) bun invoked with the "sessionend" arg + the composed TG_* env, including the
# transcript-extracted last-assistant text; (3) a salus-named repo still
# relays a status but NEVER forwards transcript content (TG_LAST_ASSISTANT
# stays empty — the guard trips before extraction, not after).
#
# The detach primitive itself (setsid/disown branches) is covered by
# scripts/lib/test-detach.sh; this test only asserts the hook's own contract.
#
# Usage: bash scripts/hooks/test-telegram-session-end.sh
set -uo pipefail

HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOK_DIR/telegram-session-end.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HOOK_DIR/../lib/fixture-tempdir.sh"

FAILED=0
PASSED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

ROOT_TMP="$(fixture_mktemp_dir)" || exit 1
DISK=""
trap 'rm -rf "$ROOT_TMP" ${DISK:+"$DISK"}' EXIT
# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
DISK="$(. "$HOOK_DIR/../lib/himmel-tmp.sh" && himmel_tmp_mkdir telegram-end-test)" || { echo "FAIL no disk folder for the temp folder row"; exit 1; }

STUB_DIR="$ROOT_TMP/stubs"
mkdir -p "$STUB_DIR"
BUN_LOG="$ROOT_TMP/bun-invocations.log"
BUN_ARGS="$ROOT_TMP/bun-args.log"
cat > "$STUB_DIR/bun" <<EOF
#!/usr/bin/env bash
{
    printf 'ARGS=%s\n' "\$*"
    printf 'TELEGRAM_GROUP_CHAT_ID=%s\n' "\${TELEGRAM_GROUP_CHAT_ID:-}"
    printf 'TG_REPO_NAME=%s\n' "\${TG_REPO_NAME:-}"
    printf 'TG_BRANCH=%s\n' "\${TG_BRANCH:-}"
    printf 'TG_LAST_ASSISTANT=%s\n' "\${TG_LAST_ASSISTANT:-}"
} >> "$BUN_ARGS"
echo called >> "$BUN_LOG"
exit 0
EOF
chmod +x "$STUB_DIR/bun"

build_case() {
    local name="$1"
    CASE_REPO="$(mktemp -d "$ROOT_TMP/${name}.XXXXXX")" || return 1
    git -C "$CASE_REPO" init -q
    git -C "$CASE_REPO" config core.hooksPath /dev/null
    git -C "$CASE_REPO" config commit.gpgsign false
    git -C "$CASE_REPO" config user.email t@t.t
    git -C "$CASE_REPO" config user.name tester
    git -C "$CASE_REPO" remote add origin "https://github.com/acme/${name}.git"
    echo x > "$CASE_REPO/f.txt"
    git -C "$CASE_REPO" add f.txt
    git -C "$CASE_REPO" commit -q --no-verify -m init

    local tx="$CASE_REPO/transcript.jsonl"
    printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Implemented the feature."}]}}\n' > "$tx"

    CASE_PAYLOAD="$(printf '{"cwd":"%s","transcript_path":"%s","reason":"other"}' "$CASE_REPO" "$tx")"
}

run_hook() {
    local mode="$1"
    rm -f "$BUN_LOG" "$BUN_ARGS"
    local pf
    pf="$(mktemp "$ROOT_TMP/payload.XXXXXX")"
    printf '%s' "$CASE_PAYLOAD" > "$pf"
    if [ "$mode" = off ]; then
        env -u TELEGRAM_GROUP_CHAT_ID PATH="$STUB_DIR:$PATH" HIMMEL_SESSION_STATUS=0 HIMMEL_DETACH_INLINE=1 \
            bash "$HOOK" __himmel_detached "$pf" >/dev/null 2>&1
        return 0
    elif [ "$mode" = empty ]; then
        env -u HIMMEL_SESSION_STATUS TELEGRAM_GROUP_CHAT_ID= PATH="$STUB_DIR:$PATH" HIMMEL_DETACH_INLINE=1 \
            bash "$HOOK" __himmel_detached "$pf" >/dev/null 2>&1
        return 0
    fi
    env -u TELEGRAM_GROUP_CHAT_ID -u HIMMEL_SESSION_STATUS PATH="$STUB_DIR:$PATH" \
        bash "$HOOK" __himmel_detached "$pf" >/dev/null 2>&1
    local w=0
    while [ ! -f "$BUN_LOG" ] && [ "$w" -lt 300 ]; do sleep 0.1; w=$((w + 1)); done
}

build_case "himmel"
run_hook off
if [ ! -f "$BUN_LOG" ]; then pass "HIMMEL_SESSION_STATUS=0: bun never invoked (silent no-op)"; else fail "HIMMEL_SESSION_STATUS=0: bun never invoked (silent no-op)"; fi
run_hook ""
if [ -f "$BUN_LOG" ]; then pass "switch unset: bun invoked (the off case above is live)"; else fail "switch unset: bun invoked (the off case above is live)"; fi

run_hook empty
if [ ! -f "$BUN_LOG" ]; then pass "TELEGRAM_GROUP_CHAT_ID set empty: bun never invoked"; else fail "TELEGRAM_GROUP_CHAT_ID set empty: bun never invoked"; fi

build_case "himmel"
printf 'TELEGRAM_GROUP_CHAT_ID=-1009999\n' > "$CASE_REPO/.env"
run_hook ""
if grep -q '^TELEGRAM_GROUP_CHAT_ID=$' "$BUN_ARGS" 2>/dev/null; then pass "no chat id reaches the relay"; else fail "no chat id reaches the relay (got: $(cat "$BUN_ARGS" 2>/dev/null))"; fi

build_case "himmel"
run_hook ""
if [ -f "$BUN_LOG" ] && [ "$(grep -c . "$BUN_LOG")" = "1" ]; then pass "bun invoked exactly once"; else fail "bun invoked exactly once"; fi
if grep -q 'ARGS=run .*session-status\.ts sessionend' "$BUN_ARGS" 2>/dev/null; then
    pass "bun invoked with the 'sessionend' arg"
else
    fail "bun invoked with the 'sessionend' arg (got: $(cat "$BUN_ARGS" 2>/dev/null))"
fi
if grep -q '^TG_REPO_NAME=himmel$' "$BUN_ARGS" 2>/dev/null; then pass "TG_REPO_NAME passed through"; else fail "TG_REPO_NAME passed through"; fi
if grep -q '^TG_LAST_ASSISTANT=Implemented the feature\.$' "$BUN_ARGS" 2>/dev/null; then
    pass "TG_LAST_ASSISTANT extracted from the transcript"
else
    fail "TG_LAST_ASSISTANT extracted from the transcript (got: $(cat "$BUN_ARGS" 2>/dev/null))"
fi

build_case "salus-vault"
run_hook ""
if [ -f "$BUN_LOG" ]; then pass "salus repo: bun still invoked (status still relays, redacted downstream)"; else fail "salus repo: bun still invoked"; fi
if grep -q '^TG_LAST_ASSISTANT=$' "$BUN_ARGS" 2>/dev/null; then
    pass "salus repo: TG_LAST_ASSISTANT never populated (transcript content never read)"
else
    fail "salus repo: TG_LAST_ASSISTANT never populated (got: $(cat "$BUN_ARGS" 2>/dev/null))"
fi

. "$HOOK_DIR/../lib/timeout-bin.sh"
if [ -n "$_TIMEOUT_BIN" ]; then
    build_case "himmel"
    rm -f "$BUN_LOG" "$BUN_ARGS"
    delay4=15
    _t0=$(date +%s)
    printf '%s' "$CASE_PAYLOAD" | "$_TIMEOUT_BIN" 60 env PATH="$STUB_DIR:$PATH" \
        TMPDIR="$ROOT_TMP" HIMMEL_STOP_QUEUE_OFF=1 \
        TELEGRAM_SESSION_END_TEST_DELAY=$delay4 \
        bash "$HOOK" >/dev/null 2>&1; rc4=$?
    _elapsed=$(( $(date +%s) - _t0 ))
    bun_at_return=no; [ -f "$BUN_LOG" ] && bun_at_return=yes
    w=0; while [ ! -f "$BUN_LOG" ] && [ "$w" -lt 600 ]; do sleep 0.1; w=$((w + 1)); done
    _relayed=$(( $(date +%s) - _t0 ))
    if [ "$rc4" = 0 ] && [ "$_elapsed" -lt "$delay4" ] && [ "$bun_at_return" = no ] && [ -f "$BUN_LOG" ] && [ "$_relayed" -ge $((delay4 - 1)) ]; then
        pass "slow child body: parent returns before the child relays AND child relays async after the delay"
    else
        fail "slow child body: rc=$rc4 parent-returned-after=${_elapsed}s relayed-after=${_relayed}s (delay ${delay4}s) bun-at-return=$bun_at_return bun-after=$([ -f "$BUN_LOG" ] && echo yes || echo no)"
    fi
else
    echo "SKIP slow-child-fast-parent (no GNU coreutils timeout on this runner)"
fi

build_case "himmel"
printf '%s' "$CASE_PAYLOAD" | env -u TMPDIR -u HIMMEL_DETACH_INLINE PATH="$STUB_DIR:$PATH" \
    HIMMEL_TMP_ROOT="$DISK/root" HIMMEL_STOP_QUEUE_OFF=1 \
    HIMMEL_SESSION_STATUS=0 TELEGRAM_SESSION_END_TEST_DELAY=5 \
    bash "$HOOK" >/dev/null 2>&1
parked="$(ls -A "$DISK/root" 2>/dev/null)"
case "$parked" in
    telegram-session-end-payload.*) pass "no TMPDIR: the payload file is in the disk temp folder" ;;
    *) fail "no TMPDIR: the payload file is in the disk temp folder (found: $parked)" ;;
esac
w=0; while [ -n "$(ls -A "$DISK/root" 2>/dev/null)" ] && [ "$w" -lt 60 ]; do sleep 1; w=$((w + 1)); done
if [ -n "$parked" ] && [ -z "$(ls -A "$DISK/root")" ]; then pass "no TMPDIR: the payload file is gone after the child ran"; else fail "no TMPDIR: the payload file is gone after the child ran"; fi

echo "---"
echo "PASSED=$PASSED FAILED=$FAILED"
[ "$FAILED" -eq 0 ]
