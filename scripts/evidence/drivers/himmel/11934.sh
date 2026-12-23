#!/usr/bin/env bash
# verify: fix
# mutate: scripts/telegram/poller.ts::await run(session, tag.model ?? undefined);
# tools: bun
# evidence: The new-comment gate leaves a commented file in the clip scanner's vendor folder alone, still refuses one beside it, and a ticket key inside the folder is still refused. A Telegram group message starts a run although a Hermes classifier would discard it, and a stranger still gets none. (https://core.telegram.org/bots/api#message)
# not-shown: a real Telegram chat, the live bridge and a real bounded run (https://core.telegram.org/bots/api#message)
# not-shown: CI reading the base copy of the list on a later pull request (https://docs.github.com/en/actions)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lint="$PWD/scripts/lint"
repo="$PWD"
. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
. scripts/lib/git-clean.sh || fail "no scripts/lib/git-clean.sh"
git_env_scrub
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT

git -C "$w" init -q || fail "cannot make a scratch repo"
mkdir -p "$w/scripts/lint" || fail "cannot make the baseline folder"
: > "$w/scripts/lint/comment-baseline.tsv"
git -C "$w" add -A || fail "cannot stage the base"
git -C "$w" -c user.name=t -c user.email=t -c core.hooksPath=/dev/null commit -qm base ||
    fail "cannot commit the base"

gate() {
    (cd "$w" && bash "$lint/$1" --staged >/dev/null 2>&1)
}
stage() {
    git -C "$w" reset -q || fail "cannot reset the scratch index"
    mkdir -p "$w/$(dirname "$1")" || fail "cannot make $1"
    printf '%s\n' 'x = 1' "$2" 'y = 2' > "$w/$1"
    git -C "$w" add -- "$1" || fail "cannot stage $1"
}

tools=marketplace/plugins/obsidian-triage/tools
stage "$tools/vendor/a.py" '# upstream comment'
gate check-new-comments.sh; inside=$?
stage "$tools/b.py" '# upstream comment'
gate check-new-comments.sh; beside=$?
key="$(printf '%s-%s' HIMMEL 1)"
stage "$tools/vendor/c.py" "# see $key for why"
gate check-history-comments.sh; keyed=$?
echo "comment gate: inside the folder exit $inside, beside it exit $beside"
echo "ticket-key gate inside the folder: exit $keyed"

[ "$inside" -eq 0 ] || fail "the file in the vendor folder is refused"
[ "$beside" -eq 1 ] || fail "the file beside the folder is not refused"
[ "$keyed" -eq 1 ] || fail "a ticket key inside the folder is accepted"

check_telegram_without_classifier() {
    local fake="$w/hermes-py" probe="$w/bridge-probe.mjs" out
    { printf '%s\n' '#!/bin/sh' 'echo ignore' > "$fake" && chmod +x "$fake"; } || fail "cannot make the fake hermes"
    mkdir -p "$w/home" "$w/bridge" || fail "no scratch bridge"
    cat > "$probe" <<'EOF'
const [repo, root] = process.argv.slice(2);
const p = await import(repo + "/scripts/telegram/poller.ts");
const ran = [];
const run = async (session) => { ran.push(session); };
const allow = p.makeAllow({ allowFrom: ["5"], groups: { "-50": {} } });
await p.ingestUpdates(root, [{ update_id: 1, message: { message_id: 1, chat: { id: 9 }, from: { id: 9 }, text: "hi" } }], allow);
const stranger = await Bun.file(root + "/inbound.jsonl").exists();
await p.handleInbound(root, { from: 9, chat_id: -50, text: "lol nice" }, run);
console.log("stranger queued: " + stranger);
console.log("group message ran: " + (ran.join() || "nothing"));
EOF
    out="$(HOME="$w/home" HIMMEL_CONFIG_DIR="$w/home" HERMES_PY="$fake" TELEGRAM_TRIAGE=on \
        bun "$probe" "$repo" "$w/bridge")" || fail "the bridge probe crashed"
    printf '%s\n' "$out" | grep -E '^(stranger queued|group message ran):'
    printf '%s\n' "$out" | grep -qx 'stranger queued: false' || fail "a stranger's message is queued"
    printf '%s\n' "$out" | grep -qx 'group message ran: group_-50' || fail "the group message starts no run"
}
check_telegram_without_classifier

echo "EVIDENCE-CLAIM holds"
