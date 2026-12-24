#!/usr/bin/env bash
# evidence: the end-session hook writes the note to disk and never calls curl, with a saved rest-first setting and an Obsidian key file present.
# verify: fix
# not-shown: a real Claude Code session, which a synthetic transcript stands in for; a running Obsidian plugin (https://github.com/coddingtonbear/obsidian-local-rest-api); macOS
# mutate: scripts/hooks/end-session-wiki.sh::log_msg "wrote (local fs) ${REL_PATH}"
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
hook="$PWD/scripts/hooks/end-session-wiki.sh"
[ -f "$hook" ] || { echo "setup: hook script absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12520.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
plugin="$w/vault/.obsidian/plugins/obsidian-local-rest-api"
mkdir -p "$plugin" "$w/home" "$w/proj/.claude" "$w/bin" || { echo "setup: no fixture dirs"; exit 2; }
printf '{"apiKey":"planted"}\n' >"$plugin/data.json"
printf '{"write_order":"rest-first"}\n' >"$w/proj/.claude/end-session-wiki.json"
printf '#!/bin/sh\necho called >>"%s/curl.log"\nprintf 204\n' "$w" >"$w/bin/curl"
chmod +x "$w/bin/curl"
printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"Final turn of the session."}]}}' >"$w/t.jsonl"

printf '{"transcript_path":"%s","cwd":"%s","session_id":"s1","reason":"other","hook_event_name":"SessionEnd"}' "$w/t.jsonl" "$w/proj" |
    env OSTYPE=linux-gnu OS="" HOME="$w/home" PATH="$w/bin:$PATH" LUNA_VAULT_PATH="$w/vault" CLAUDE_PROJECT_DIR="$w/proj" bash "$hook" >/dev/null 2>&1

note="$(find "$w/vault/sessions" -type f -name '*.md' 2>/dev/null | head -n1)"
calls=0
[ -f "$w/curl.log" ] && calls="$(wc -l <"$w/curl.log" | tr -d ' ')"
echo "curl calls: $calls"
[ "$calls" = 0 ] || fail "the hook called curl"
[ -f "$note" ] || fail "no note was written to disk"
grep -Fq 'Final turn of the session.' "$note" || fail "the note does not carry the final turn"
grep -Rqs 'wrote (local fs) sessions/' "$w/home" ||fail "the hook log does not record the disk write"
echo "note on disk: sessions/$(basename "$(dirname "$(dirname "$note")")")/..."
echo "EVIDENCE-CLAIM holds"
