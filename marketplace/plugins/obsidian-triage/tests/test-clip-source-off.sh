#!/usr/bin/env bash
# Promise: a clip source the user switched off in <vault>/.clip-settings.json is neither saved nor fetched, and without that file nothing changes
# Tests: marketplace/plugins/obsidian-triage/tools/lib/clip-settings.mjs, marketplace/plugins/obsidian-triage/tools/lib/clip_settings.py
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS="$(cd "$SCRIPT_DIR/../tools" && pwd)"

pass=0; fail=0
assert() {
  local desc="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then echo "  PASS  $desc"; pass=$((pass+1));
  else echo "  FAIL  $desc"; echo "         expected: $expected"; echo "         actual:   $actual"; fail=$((fail+1)); fi
}
has() { case "$2" in *"$1"*) echo yes ;; *) echo no ;; esac; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/clip-source-off.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" XDG_STATE_HOME="$tmp/xdg" HARVEST_SCRAPE_DENY=all IG_MEDIA_NO_SLEEP=1 TELEGRAM_CLIP_TODAY=2027-01-02
mkdir -p "$HOME" "$tmp/bin"

cat > "$tmp/fetch.mjs" <<'EOF'
import { appendFileSync } from "node:fs";
const json = (o) => new Response(JSON.stringify(o), { headers: { "content-type": "application/json" } });
globalThis.fetch = async (url) => {
  appendFileSync(process.env.FETCH_LOG, `${url}\n`);
  if (String(url).includes("/thread/")) return json({ code: 200, thread: [], status: null });
  return json({ code: 200, tweet: { text: "A plain post with enough words to read as real content for the reader.", author: { name: "A", screen_name: "a" } } });
};
EOF
export FETCH_LOG="$tmp/fetched" NODE_OPTIONS="--import=$tmp/fetch.mjs"
cat > "$tmp/bin/gh" <<'EOF'
#!/bin/sh
echo "gh $*" >> "$FETCH_LOG"
exit 1
EOF
chmod +x "$tmp/bin/gh"

vault() {
  V="$tmp/$1"; mkdir -p "$V/.obsidian" "$V/Clippings"
  export LUNA_STATE_DIR="$V.state"
  : > "$FETCH_LOG"
  [ -z "${2:-}" ] || printf '%s\n' "$2" > "$V/.clip-settings.json"
}
send() { out="$(node "$TOOLS/telegram-clip.mjs" --vault "$V" --sender u --msg-id "$1" --ts 2027-01-02T10:00:00Z --text "$2" 2>&1)"; rc=$?; }
notes() { find "$V/Clippings" -name '*.md' | wc -l | tr -d ' '; }
fetched() { wc -l < "$FETCH_LOG" | tr -d ' '; }
note() { printf -- '---\ntitle: t\nsource: %s\ntype: %s\n%s---\n\n# t\n\nshort.\n' "$2" "$3" "${4:-}" > "$V/Clippings/$1.md"; }
sum() { cat "$V"/Clippings/*.md | cksum; }

echo "a link sent to the bot"
send_off() {
  vault "off-$1" "{\"sources\": {\"$1\": false}}"
  send 1 "$2"
  assert "$1: not saved" "3 0 0" "$rc $(notes) $(fetched)"
  assert "$1: the answer says so" "$3" "$(printf '%s\n' "$out" | head -1)"
}
send_off x https://x.com/a/status/111 "posts on X are switched off"
send_off reddit https://old.reddit.com/r/a/comments/1 "Reddit is switched off"
send_off repos https://bitbucket.org/a/b "GitHub and Bitbucket are switched off"
send_off telegram https://example.com/post "clips from Telegram are switched off"
send_off all "a note without a link" "clips are switched off"

vault other '{"sources": {"x": false, "browser": false}}'
send 1 https://example.com/post
assert "another source is still saved" "0 1" "$rc $(notes)"
send 2 https://notx.com/a/status/1
assert "an address that only ends like X is another site" "0 2" "$rc $(notes)"

echo "a file that cannot be used"
for bad in '{' '[]' '{"sources": []}' '{"sources": {"redit": false}}' '{"sources": {"x": "no"}}'; do
  vault bad "$bad"
  send 1 https://example.com/post
  assert "nothing is saved with $bad" "2 0 yes" "$rc $(notes) $(has .clip-settings.json "$out")"
  out="$(python3 -IB "$TOOLS/harvest-clip-body-batch.py" "$V" 2>&1)"; rc=$?
  assert "the nightly run stops with $bad" "2 yes" "$rc $(has .clip-settings.json "$out")"
done

echo "clips that are saved already"
vault saved '{"sources": {"x": false, "repos": false, "telegram": false}}'
note post https://x.com/a/status/222 tweet
note repo https://github.com/a/b research
note sent https://example.com/sent article $'clipped_via: telegram\n'
before="$(sum)"
out="$(node "$TOOLS/fxtwitter-enrich.mjs" --vault "$V" 2>&1)"
assert "the post is not read" "0 yes" "$(fetched) $(has "posts on X are switched off" "$out")"
out="$(python3 -IB "$TOOLS/harvest-clip-body-batch.py" "$V" 2>&1)"; rc=$?
assert "the nightly run ends well" 0 "$rc"
for w in "post.md -- skipped (left alone): posts on X" "repo.md -- skipped (left alone): GitHub and Bitbucket" "sent.md -- skipped (left alone): clips from Telegram"; do
  assert "it names $w" yes "$(has "$w" "$out")"
done
assert "no note is changed" "$before" "$(sum)"
out="$(python3 -IB "$TOOLS/x-media-fetch.py" "$V" --live 2>&1)"; rc=$?
assert "no media is fetched" "0 yes" "$rc $(has "posts on X are switched off" "$out")"
printf '[{"repo": "a/b"}]\n' > "$V/.harvest-body-repos.jsonl"
out="$(GH_BIN="$tmp/bin/gh" python3 -IB "$TOOLS/ingest-clip-repos.py" "$V" 2>&1)"
assert "no project is looked up" "0 yes" "$(fetched) $(has '"off": "GitHub and Bitbucket are switched off"' "$out")"

echo "blogs"
vault blogs '{"sources": {"all": false}}'
printf 'https://github.com/a/b/releases.atom Releases\n' > "$tmp/feeds.txt"
out="$(node "$TOOLS/feed-clip.mjs" --vault "$V" --feeds "$tmp/feeds.txt" 2>&1)"; rc=$?
assert "no blog is read while clips are off" "0 yes" "$rc $(has "clips are switched off" "$out")"
vault releases '{"sources": {"repos": false}}'
out="$(node "$TOOLS/feed-clip.mjs" --vault "$V" --feeds "$tmp/feeds.txt" 2>&1)"; rc=$?
assert "a feed on a site that is off is not read" "0 yes yes" "$rc $(has "Releases: GitHub and Bitbucket are switched off" "$out") $(has "0 of 0 feeds read" "$out")"

echo "a YouTube clip"
vault video '{"sources": {"browser": false}}'
note talk "https://www.youtube.com/watch?v=abcdefghijk" research $'harvest_skill: clip-body\n'
before="$(sum)"
out="$(YT_SCRAPLING_PYTHON=/usr/bin/false node "$TOOLS/playwright-crawl-youtube.mjs" --vault "$V" 2>&1)"
assert "it is not read" "yes yes" "$(has "talk.md -- skipped (left alone): clips from the browser are switched off" "$out") $([ "$before" = "$(sum)" ] && echo yes)"

echo "a second look for a video"
vault again '{"sources": {"browser": false}}'
note post https://x.com/a/status/444 tweet $'media_probe_at: 2026-12-01\nmedia_probe_result: no-video\n'
out="$(python3 -IB "$TOOLS/x-media-fetch.py" "$V" --reprobe-no-video 2>&1)"
assert "a clip of a source that is off gets none" yes "$(has "0 clip(s) stamped no-video" "$out")"

echo "no settings"
vault plain
send 1 https://x.com/a/status/333
assert "a post is saved and read as before" "0 1 yes" "$rc $(notes) $([ "$(fetched)" -gt 0 ] && echo yes || echo no)"
note mine https://github.com/a/b research
out="$(python3 -IB "$TOOLS/harvest-clip-body-batch.py" "$V" 2>&1)"
assert "a project goes its usual way" yes "$(has "github-ingest needed" "$out")"

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
