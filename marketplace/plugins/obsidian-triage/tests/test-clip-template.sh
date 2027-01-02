#!/usr/bin/env bash
# Promise: a link sent to the bot is saved in the form of <vault>/.clip-template.md, a broken template is refused, and without the file the note is the same as before
# Tests: marketplace/plugins/obsidian-triage/tools/lib/clip-template.mjs
set -u -o pipefail
export HARVEST_PAGE_LOOK=off

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS="$(cd "$SCRIPT_DIR/../tools" && pwd)"

pass=0; fail=0
assert() {
  local desc="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then echo "  PASS  $desc"; pass=$((pass+1));
  else echo "  FAIL  $desc"; echo "         expected: $expected"; echo "         actual:   $actual"; fail=$((fail+1)); fi
}
has() { case "$2" in *"$1"*) echo yes ;; *) echo no ;; esac; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/clip-template.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" XDG_STATE_HOME="$tmp/xdg" HARVEST_SCRAPE_DENY=all TELEGRAM_CLIP_TODAY=2027-01-02
mkdir -p "$HOME"
cat > "$tmp/fetch.mjs" <<'EOF'
const json = (o) => new Response(JSON.stringify(o), { headers: { "content-type": "application/json" } });
globalThis.fetch = async (url) => String(url).includes("/999")
  ? new Response("down", { status: 500 })
  : String(url).includes("/thread/")
  ? json({ code: 200, thread: [], status: null })
  : json({ code: 200, tweet: { text: "Signed webhooks arrive in March, and {{why}} is only a word here.", author: { name: "Pay", screen_name: "paylane" } } });
EOF
export NODE_OPTIONS="--import=$tmp/fetch.mjs"

vault() {
  V="$tmp/$1"; mkdir -p "$V/.obsidian" "$V/Clippings"
  export LUNA_STATE_DIR="$V.state"
}
send() {
  out="$(node "$TOOLS/telegram-clip.mjs" --vault "$V" --sender u --msg-id "$1" --ts 2027-01-02T10:00:00Z --text "$2" 2>&1)"; rc=$?
  note="$(find "$V/Clippings" -name "telegram-$1-*.md")"
}
body() { awk 'n >= 2 { print } /^---$/ { n++ }' "$1"; }
value() { sed -n "s/^$2: *//p" "$1" | head -1; }

vault own
printf '# {{title}}\n{{link}}, {{ date }}\n\n## Why\n{{why}}\n\n## Post\n{{text}}\n' > "$V/.clip-template.md"
send 1 'We have to change payments $& https://example.com/march'
assert "the note has the form of the template" \
  "$(printf '\n# We have to change payments $&\nhttps://example.com/march, 2027-01-02\n\n## Why\nWe have to change payments $&\n\n## Post\n')" "$(body "$note")"
assert "title and link stay where the other steps look" 'https://example.com/march "We have to change payments $&"' "$(value "$note" source) $(value "$note" title)"
send 2 'https://x.com/paylane/status/111'
assert "the text of a post is in the note" yes "$(has "Signed webhooks arrive in March, and {{why}} is only a word here." "$(body "$note")")"
assert "nothing stands behind the form" no "$(has "## Source" "$(body "$note")")"

before="$(cat "$V"/Clippings/*.md | cksum)"
night="$(node "$TOOLS/fxtwitter-enrich.mjs" --vault "$V" 2>&1; python3 -IB "$TOOLS/harvest-clip-body-batch.py" "$V" 2>&1)"
assert "the nightly run leaves the notes as they are" "$before yes" "$(cat "$V"/Clippings/*.md | cksum) $(has "your own form" "$night")"

vault usual; printf '{{title}}\n{{link}}\n{{text}}\n' > "$V/.clip-template.md"
send 5 "$(printf 'A thought\nand its second line')"
assert "a message without a link keeps all its words" "yes " "$(has "and its second line" "$(body "$note")") $(value "$note" clip_form)"
send 6 https://x.com/paylane/status/999
assert "a post that could not be read stays open for the nightly run" "yes " "$(has "## Source" "$(body "$note")") $(value "$note" clip_form)"

for bad in 'See {{titel}}' ''; do
  vault bad; printf '%s' "$bad" > "$V/.clip-template.md"
  send 3 https://example.com/march
  assert "a broken template is refused: '$bad'" "2  yes" "$rc $note $(has ".clip-template.md" "$out")"
done
assert "the line names the wrong word" yes "$(vault bad; printf 'See {{titel}}' > "$V/.clip-template.md"; send 3 https://example.com/march; has "{{titel}} is not known" "$out")"

vault plain
send 4 'Read this https://example.com/march'
assert "without a template the note is the usual one" \
  "$(printf '\n# Read this\n\nRead this https://example.com/march\n\n## Source\n[https://example.com/march](https://example.com/march)')" "$(body "$note")"
assert "and carries no mark" "" "$(value "$note" clip_form)"

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
