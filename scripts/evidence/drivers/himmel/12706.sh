#!/usr/bin/env bash
# evidence: a clip written by the Telegram writer or changed by the harvest writer lands in the fast-index queue with an enrichment_state, and a skipped re-run queues nothing.
# not-shown: the fxtwitter, instagram, youtube, x-media, ig-media, feed and visual-digest writers (they need a network or media stubs; their own suites cover them)
# not-shown: the Tier-1 run that drains the queue (the queue's own evidence covers it) and the live luna vault
set -u
export HARVEST_PAGE_LOOK=off

tools="marketplace/plugins/obsidian-triage/tools"
w="$(mktemp -d "${TMPDIR:?}/ev-12706.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
clips="$w/vault/Clippings"
mkdir -p "$w/vault/.obsidian" "$clips"
export LUNA_STATE_DIR="$w/state" HARVEST_SCRAPE_DENY=all
queue="$w/state/qmd-dirty-paths.queue"
bad=""
queued() { if [ -f "$queue" ]; then grep -cxF -- "$1" "$queue"; else echo 0; fi; }
state() { sed -n 's/^enrichment_state: //p' "$1" | head -n 1; }
show() {
    echo "   queue entries: $(queued "$1")"
    s="$(state "$1")"
    p="$(sed -n 's/^pending_stages: //p' "$1" | head -n 1)"
    echo "   in the note: enrichment_state ${s:-absent}, pending_stages ${p:-absent} (frontmatter)"
}
clip() {
    node "$tools/telegram-clip.mjs" --vault "$w/vault" --sender demo --msg-id 7 --ts 2026-12-12T10:00:00Z \
        --text "https://example.com/quokka" | sed -e "s|$w|<scratch>|g" -e 's|Clippings/telegram-7-[^ ]*\.md|<the clip>|g'
}

echo "1. the Telegram writer clips a link into a scratch vault"
clip
tg="$(find "$clips" -name 'telegram-7-*.md')"
[ -n "$tg" ] || { echo "EVIDENCE-CLAIM fails: the clip was not written"; exit 1; }
show "$tg"
[ "$(queued "$tg")" = "1" ] || bad="$bad telegram-queue"
[ "$(state "$tg")" = "stub" ] || bad="$bad telegram-state"

echo "2. RED control: the same message again is skipped and queues nothing more"
had="$(queued "$tg")"
clip
echo "   queue entries: $(queued "$tg")"
[ "$(queued "$tg")" = "$had" ] || bad="$bad skip-queued"

echo "3. the harvest writer marks a captured article"
art="$clips/article.md"
printf -- '---\ntitle: Wombat\nsource: https://example.com/wombat\ntype: article\n---\n\n# Wombat\n\n## Key Points\n\nThe wombat paragraph holds real captured text about a burrowing marsupial.\nIt digs long tunnels, sleeps through the day and grazes on grasses after dusk.\n' > "$art"
python3 "$tools/harvest-clip-body-batch.py" "$w/vault" >/dev/null 2>&1
echo "   harvested_at: $(sed -n 's/^harvested_at: //p' "$art")"
show "$art"
grep -q '^harvested_at: ' "$art" || bad="$bad harvest-did-not-run"
[ "$(queued "$art")" = "1" ] || bad="$bad harvest-queue"
[ -n "$(state "$art")" ] || bad="$bad harvest-state"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
