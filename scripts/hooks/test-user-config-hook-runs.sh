#!/usr/bin/env bash
# Promise: the hook line that himmel once wrote into a user's Hermes profile keeps running both of its hooks.
# Platform guard: bash 3.2+, node, git, jq.
# selector: names run-hook-with-bash.js refresh-where-are-we-on-end.sh telegram-session-end.sh detach.sh
set -u
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" || exit 1
node="$(command -v node)" || { echo "FAIL: node is required"; exit 1; }
# shellcheck source=../lib/himmel-tmp.sh
. "$root/scripts/lib/himmel-tmp.sh" || exit 1
work="$(himmel_tmp_mkdir user-config-hook-runs)" || exit 1
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin" "$work/home" "$work/state" "$work/session" || exit 1
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$work/relay" > "$work/bin/bun"
chmod +x "$work/bin/bun"
git -C "$work/session" init -q || exit 1

run() {
    printf '{"session_id":"s1","cwd":"%s","reason":"other"}' "$work/session" |
        env -u TELEGRAM_GROUP_CHAT_ID -u HIMMEL_SESSION_STATUS HOME="$work/home" PATH="$work/bin:$PATH" \
            HIMMEL_REPO="$work/session" HIMMEL_DETACH_INLINE=1 HIMMEL_STOP_QUEUE_DIR="$work/queue" \
            HIMMEL_WHERE_ARE_WE=1 WHERE_ARE_WE_STATE_DIR="$work/state" \
            HIMMEL_WHERE_ARE_WE_COLLECT_CMD="touch '$work/refreshed'" \
            sh -c "$1" > "$work/out" 2>&1
}

line="\"$node\" \"$root/scripts/hooks/run-hook-with-bash.js\" --chain --lifecycle \"$root/scripts/hooks/refresh-where-are-we-on-end.sh\" \"$root/scripts/hooks/telegram-session-end.sh\""
fail=0
run "$line"
rc=$?
i=0
while { [ ! -e "$work/refreshed" ] || [ ! -e "$work/relay" ]; } && [ "$i" -lt 300 ]; do
    sleep 0.1
    i=$((i + 1))
done
check() {
    if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (want $2, got $3)"; fail=1; fi
}
check "the hook line in a user's Hermes profile exits 0" 0 "$rc"
check "its first hook ran" yes "$([ -e "$work/refreshed" ] && echo yes || echo no)"
check "its second hook ran" yes "$(grep -q 'session-status\.ts sessionend' "$work/relay" 2>/dev/null && echo yes || echo no)"
check "its output names Hermes" no "$(grep -qi hermes "$work/out" && echo yes || echo no)"
[ "$fail" -eq 0 ] || cat "$work/out"
exit "$fail"
