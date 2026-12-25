#!/usr/bin/env bash
# evidence: a stale chief waiter raises its alarm when its last status line says sampling or counts a hung predecessor (lines written by the waiter's own writer; run with bun, https://bun.sh/docs)
# verify: fix
# mutate: scripts/telegram/chief-heartbeat-watch.ts::const HEARTBEAT_RE
# tools: bun
# not-shown: a real alert sent over the chat bridge (https://core.telegram.org/bots/api)
# shellcheck disable=SC2034
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13906.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bus/consoles" || fail "fixture folders"

eval "$(sed -n '/^heartbeat() {/,/^}/p' "$repo/scripts/handover/chief-kit/chief-wait.sh")"
write() {
    hb_file="$w/bus/consoles/$1.md.wait" cur_hash=abc tick_state=ok CHIEF_WAIT_ROOT_PID=4242 pred_hangs=$3
    heartbeat "$2" || fail "the writer failed"
    echo "line $1: $(cat "$hb_file")"
}
write plain waiting 0
write counted waiting 1
write sampling sampling 0

printf '%s\n' \
    "import { checkStaleHeartbeats } from \"$repo/scripts/telegram/chief-heartbeat-watch.ts\";" \
    'const got: string[] = [];' \
    "await checkStaleHeartbeats(\"$w/bus\", Date.now() + 3600_000, 360_000, new Map(), async () => true, async (n) => { got.push(n); });" \
    'console.log("alerts=" + got.sort().join(","));' > "$w/t.ts"
out="$(bun "$w/t.ts" 2>&1)" || fail "the watcher did not run"
echo "$out"
[ "$out" = "alerts=counted,plain,sampling" ] || fail "not every stale line raised an alarm"
echo "EVIDENCE-CLAIM holds"
