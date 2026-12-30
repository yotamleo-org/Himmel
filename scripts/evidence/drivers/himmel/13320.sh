#!/usr/bin/env bash
# evidence: A "Needs you:" reply from the T3 thread the live-chief pointer names posts one chief-ask with that thread as sender and without owed or doc flags; the same ask again posts nothing, a worker thread posts nothing, and without a pointer nothing is posted and the run says so.
# verify: feature
# not-shown: a real Telegram message (https://core.telegram.org/bots/api#sendmessage) and a reply landing in a live T3 thread, which need the running bridge with its live-chief pointer
# mutate: scripts/handover/chief-kit/ask-mirror.sh::[ "$(live_thread)" = "$own" ] || exit 0
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
script="$PWD/scripts/handover/chief-kit/ask-mirror.sh"
[ -f "$script" ] || fail "no ask-mirror.sh at this ref"
common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common="$PWD/.git"
project="$(basename "$(dirname "$common")" | tr '[:upper:]' '[:lower:]')"

work="$(mktemp -d "${TMPDIR:?}/ev-13320.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone against either ref
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/handover/.locks/queue" "$work/bridge/consoles"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/calls"\n' "$work" > "$work/route"
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/refresh"
chmod +x "$work/route" "$work/refresh"

ask() {
    : > "$work/calls"
    jq -cn --arg m "$2" '{session_id:"s1", last_assistant_message:$m}' |
        T3CODE_THREAD_ID="$1" HANDOVER_DIR="$work/handover" BRIDGE_ROOT="$work/bridge" \
        ASK_MIRROR_ROUTE="$work/route" ASK_MIRROR_REFRESH="$work/refresh" bash "$script" 2> "$work/err" ||
        fail "the mirror crashed on thread $1"
    n="$(wc -l < "$work/calls" | tr -d ' ')"
    echo "   thread $1: $n post(s)"
}

jq -cn --arg p "$project" '{project:$p, thread:"mcp:launch:live", name:"chief"}' > "$work/bridge/consoles/live-chief.json"

echo "1. the live chief asks"
ask mcp:launch:live "Needs you: approve the restart."
sed 's/^/   /' "$work/calls"
[ "$n" -eq 1 ] || fail "the live chief's ask was not posted"
[ "$(cat "$work/calls")" = "reply --chief mcp:launch:live --kind chief-ask operator Needs you: approve the restart." ] ||
    fail "the post is not a thread-bound chief-ask"

echo "2. the same ask again"
ask mcp:launch:live "Needs you: approve the restart."
[ "$n" -eq 0 ] || fail "the same ask was posted twice"

echo "3. a worker thread asks"
ask mcp:launch:worker "Needs you: something a worker wrote."
[ "$n" -eq 0 ] || fail "a worker's ask was posted"

echo "4. no pointer"
rm -f "$work/bridge/consoles/live-chief.json"
ask mcp:launch:live "Needs you: sign the notes."
[ "$n" -eq 0 ] || fail "an ask was posted with no pointer"
grep -q 'no current live-chief pointer' "$work/err" || fail "the missing pointer was not reported"
echo "EVIDENCE-CLAIM holds"
