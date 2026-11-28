#!/usr/bin/env bash
# Hermetic smoke test for scripts/hooks/telegram-notification.sh.
#
# Builds a throwaway git repo, drives the hook in CHILD MODE
# (`__himmel_detached <payload-file>`) with a stub `bun` on PATH, and asserts:
# (1) HIMMEL_SESSION_STATUS=0 -> silent no-op, bun never invoked, and no chat
# id from a repo .env reaches the relay; (2) bun invoked with the
# "notification" arg + the composed TG_* env; (3) a salus-named repo still
# relays a status but NEVER forwards the notification message text.
#
# Usage: bash scripts/hooks/test-telegram-notification.sh
set -uo pipefail

HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOK_DIR/telegram-notification.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HOOK_DIR/../lib/fixture-tempdir.sh"

FAILED=0
PASSED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

ROOT_TMP="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$ROOT_TMP"' EXIT

STUB_DIR="$ROOT_TMP/stubs"
mkdir -p "$STUB_DIR"
BUN_LOG="$ROOT_TMP/bun-invocations.log"
BUN_ARGS="$ROOT_TMP/bun-args.log"
cat > "$STUB_DIR/bun" <<EOF
#!/usr/bin/env bash
echo called >> "$BUN_LOG"
{
    printf 'ARGS=%s\n' "\$*"
    printf 'TELEGRAM_GROUP_CHAT_ID=%s\n' "\${TELEGRAM_GROUP_CHAT_ID:-}"
    printf 'TG_REPO_NAME=%s\n' "\${TG_REPO_NAME:-}"
    printf 'TG_NOTIFICATION_TYPE=%s\n' "\${TG_NOTIFICATION_TYPE:-}"
    printf 'TG_MESSAGE=%s\n' "\${TG_MESSAGE:-}"
} >> "$BUN_ARGS"
exit 0
EOF
chmod +x "$STUB_DIR/bun"

build_case() {
    # args: <repo_name>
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

    CASE_PAYLOAD="$(printf '{"cwd":"%s","notification_type":"permission_prompt","message":"Bash(rm -rf tmp) needs approval"}' "$CASE_REPO")"
}

run_hook() {
    local mode="$1" wait_secs="$2"
    rm -f "$BUN_LOG" "$BUN_ARGS"
    local pf
    pf="$(mktemp "$ROOT_TMP/payload.XXXXXX")"
    printf '%s' "$CASE_PAYLOAD" > "$pf"
    if [ "$mode" = off ]; then
        env -u TELEGRAM_GROUP_CHAT_ID PATH="$STUB_DIR:$PATH" HIMMEL_SESSION_STATUS=0 \
            bash "$HOOK" __himmel_detached "$pf" >/dev/null 2>&1
    elif [ "$mode" = empty ]; then
        env -u HIMMEL_SESSION_STATUS TELEGRAM_GROUP_CHAT_ID= PATH="$STUB_DIR:$PATH" \
            bash "$HOOK" __himmel_detached "$pf" >/dev/null 2>&1
    else
        env -u TELEGRAM_GROUP_CHAT_ID -u HIMMEL_SESSION_STATUS PATH="$STUB_DIR:$PATH" \
            bash "$HOOK" __himmel_detached "$pf" >/dev/null 2>&1
    fi
    local w=0
    while [ ! -f "$BUN_LOG" ] && [ "$w" -lt "$wait_secs" ]; do sleep 1; w=$((w + 1)); done
}

# 1. HIMMEL_SESSION_STATUS=0 -> silent no-op, bun never invoked; the switch
#    left unset on the same fixture relays (so the off case is not vacuous).
build_case "himmel"
run_hook off 2
if [ ! -f "$BUN_LOG" ]; then pass "HIMMEL_SESSION_STATUS=0: bun never invoked (silent no-op)"; else fail "HIMMEL_SESSION_STATUS=0: bun never invoked (silent no-op)"; fi
run_hook "" 5
if [ -f "$BUN_LOG" ]; then pass "switch unset: bun invoked (the off case above is live)"; else fail "switch unset: bun invoked (the off case above is live)"; fi

run_hook empty 2
if [ ! -f "$BUN_LOG" ]; then pass "TELEGRAM_GROUP_CHAT_ID set empty: bun never invoked"; else fail "TELEGRAM_GROUP_CHAT_ID set empty: bun never invoked"; fi

# 1b. A repo .env that still holds TELEGRAM_GROUP_CHAT_ID is never read: the
#     hook names no chat, the router picks it.
build_case "himmel"
printf 'TELEGRAM_GROUP_CHAT_ID=-1009999\n' > "$CASE_REPO/.env"
run_hook "" 5
if grep -q '^TELEGRAM_GROUP_CHAT_ID=$' "$BUN_ARGS" 2>/dev/null; then pass "no chat id reaches the relay"; else fail "no chat id reaches the relay (got: $(cat "$BUN_ARGS" 2>/dev/null))"; fi

# 2. Bun invoked with notification + composed env.
build_case "himmel"
run_hook "" 5
if [ -f "$BUN_LOG" ] && [ "$(grep -c . "$BUN_LOG")" = "1" ]; then pass "bun invoked exactly once"; else fail "bun invoked exactly once"; fi
if grep -q 'ARGS=run .*session-status\.ts notification' "$BUN_ARGS" 2>/dev/null; then
    pass "bun invoked with the 'notification' arg"
else
    fail "bun invoked with the 'notification' arg (got: $(cat "$BUN_ARGS" 2>/dev/null))"
fi
if grep -q '^TG_NOTIFICATION_TYPE=permission_prompt$' "$BUN_ARGS" 2>/dev/null; then pass "TG_NOTIFICATION_TYPE passed through"; else fail "TG_NOTIFICATION_TYPE passed through"; fi
if grep -q '^TG_MESSAGE=Bash(rm -rf tmp) needs approval$' "$BUN_ARGS" 2>/dev/null; then
    pass "TG_MESSAGE passed through"
else
    fail "TG_MESSAGE passed through (got: $(cat "$BUN_ARGS" 2>/dev/null))"
fi

# 3. Salus-named repo -> TG_MESSAGE cleared (never forwards notification text),
#    but the status still relays.
build_case "salus-vault"
run_hook "" 5
if [ -f "$BUN_LOG" ]; then pass "salus repo: bun still invoked (status still relays, redacted downstream)"; else fail "salus repo: bun still invoked"; fi
if grep -q '^TG_MESSAGE=$' "$BUN_ARGS" 2>/dev/null; then
    pass "salus repo: TG_MESSAGE cleared (notification text never forwarded)"
else
    fail "salus repo: TG_MESSAGE cleared (got: $(cat "$BUN_ARGS" 2>/dev/null))"
fi

echo "---"
echo "PASSED=$PASSED FAILED=$FAILED"
[ "$FAILED" -eq 0 ]
