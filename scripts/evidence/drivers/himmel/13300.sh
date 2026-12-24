#!/usr/bin/env bash
# verify: feature
# mutate: scripts/telegram/poller.ts::if (mark) for (const u of fresh) mark(u.message ?? u.channel_post);
# tools: bun
# evidence: the poller marks every message of a batch before the first transcription, hands the chief voice, photo and file lines with path, message id and reply-to, runs /chief in a reply chat, and turns a reaction row into a reaction with no text (https://core.telegram.org/bots/api#setmessagereaction)
# not-shown: a real Telegram chat, the live bridge, a real T3 thread, and how long a real reaction takes to appear (https://core.telegram.org/bots/api#setmessagereaction)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

run() {
    local label="$1" file="$2" names="$3" out rc
    echo "$label"
    out="$(bun test "$file" -t "$names" 2>&1)"
    rc=$?
    printf '%s\n' "$out" | grep -E '^\(fail\)|^ *[0-9]+ (pass|fail)$'
    [ "$rc" -eq 0 ] || fail "$label"
}

run "poller: marks, media records, reaction rows, the drain" scripts/telegram/poller.test.ts \
    'is marked|are marked|one plain line, never silence|carry message id|reaction row|refuses the reaction|drain never overlaps|reaches the code gates|audio is kept|refused mark|without a chat|names a chat|any other mark|no object|null inbound|nobody listed|says it is voice|off the allowlist|own private chat|its allowlist|never sends text'
run "reply chats: /chief, voice, photo, file, forward" scripts/telegram/reply-chat.test.ts \
    'chief chat|reach the chief with their path|/halt|file path is not|caption is refused|captioned with a path|quotes a transcript tag|with no default_chief|looks like a command|never makes an attachment voice'
run "telegram client: the reaction call" scripts/telegram/telegram-api.test.ts 'setMessageReaction'

echo "EVIDENCE-CLAIM holds"
exit 0
