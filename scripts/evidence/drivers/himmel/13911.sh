#!/usr/bin/env bash
# evidence: a message reaches the newer running chief while its status line counts a hung predecessor (line written by the waiter's own writer; run with bun, https://bun.sh/docs)
# verify: fix
# mutate: scripts/telegram/chief-route.ts::const beat = parseHeartbeat(raw);
# tools: bun
# not-shown: a real chat message (https://core.telegram.org/bots/api)
# shellcheck disable=SC2034
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13911.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bus/consoles" "$w/home" || fail "fixture folders"
export HOME="$w/home"

eval "$(sed -n '/^heartbeat() {/,/^}/p' "$repo/scripts/handover/chief-kit/chief-wait.sh")"
old=HIMMEL-nextleg-2026-10-30A-chief new=HIMMEL-nextleg-2026-10-30B-chief
chief() {
    : > "$w/bus/consoles/$1.md" || fail "no inbox"
    printf '{"bucket":"himmel","project":"/repos/himmel"}' > "$w/bus/consoles/$1.md.meta.json"
    hb_file="$w/bus/consoles/$1.md.wait" cur_hash=abc tick_state=ok CHIEF_WAIT_ROOT_PID=4242 pred_hangs=$2
    heartbeat waiting || fail "the writer failed"
    echo "line $1: $(cat "$hb_file")"
}
chief "$old" 0
chief "$new" 1

printf '%s\n' \
    "import { routeToConsole } from \"$repo/scripts/telegram/chief-route.ts\";" \
    "await routeToConsole(\"$w/bus\", { from: 1, chat_id: 1 }, { kind: \"console\", name: \"\", text: \"stop the release\" }, async () => {});" > "$w/t.ts"
bun "$w/t.ts" || fail "the router did not run"
grep -q 'stop the release' "$w/bus/consoles/$new.md" || fail "the newer chief did not get the message"
! grep -q 'stop the release' "$w/bus/consoles/$old.md" || fail "the replaced chief got the message"
echo "the message is in the newer chief's inbox only"
echo "EVIDENCE-CLAIM holds"
