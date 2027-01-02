#!/usr/bin/env bash
# Promise: a title with an emoji across its 80th place is cut before the emoji, so that the note holds only valid text.
set -u -o pipefail

TOOLS="$(cd "$(dirname "$0")/../tools" && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/title-cut.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export LUNA_STATE_DIR="$TMP/luna-state"
pass=0
fail=0
assert() {
    if [ "$2" = "$3" ]; then
        echo "  PASS  $1"
        pass=$((pass + 1))
    else
        printf '  FAIL  %s\n    expected: %s\n    actual:   %s\n' "$1" "$2" "$3"
        fail=$((fail + 1))
    fi
}

LETTERS="$(printf 'a%.0s' $(seq 1 79))"
LONG="$LETTERS😀 and more"

# enrich <name> <tweet json>: an empty Telegram clip filled from a saved answer
enrich() {
    mkdir -p "$TMP/$1/Clippings"
    printf -- '---\ntitle: "tweet from x.com/i/status/1"\nsource: https://x.com/i/status/1\ntype: tweet\ntags: []\nclipped_via: telegram\n---\n# tweet from x.com/i/status/1\n\nhttps://x.com/i/status/1\n' > "$TMP/$1/Clippings/clip.md"
    printf '{"code":200,"tweet":%s}\n' "$2" > "$TMP/$1.json"
    FXT_FIXTURE="$TMP/$1.json" node "$TOOLS/fxtwitter-enrich.mjs" --vault "$TMP/$1" --limit 1 > "$TMP/$1.out" 2>&1
}
title_of() { sed -n 's/^title: *//p' "$1" | tr -d "\"'"; }

AUTHOR='"author":{"screen_name":"example","name":"Example"}'
enrich post "{\"text\":\"$LONG\",$AUTHOR}"
assert "the title of a post" "$LETTERS" "$(title_of "$TMP/post/Clippings/clip.md")"
enrich quote "{\"text\":\"$LONG\",$AUTHOR,\"quote\":{\"text\":\"quoted\",$AUTHOR}}"
assert "the title of a post that quotes another" "$LETTERS" "$(title_of "$TMP/quote/Clippings/clip.md")"
enrich article "{\"text\":\"\",$AUTHOR,\"article\":{\"title\":\"$LONG\",\"content\":{\"blocks\":[{\"type\":\"unstyled\",\"text\":\"Body.\",\"entityRanges\":[],\"inlineStyleRanges\":[]}],\"entityMap\":{}}}}"
assert "the title of an article" "### $LETTERS" "$(grep '^### a' "$TMP/article/Clippings/clip.md")"

mkdir -p "$TMP/feed/.obsidian" "$TMP/feed/Clippings"
printf "<?xml version='1.0'?><feed xmlns='http://www.w3.org/2005/Atom'><title>t</title><entry><id>1</id><link href='https://example.com/1'/><title>%s</title><content>body</content></entry></feed>\n" "$LONG" > "$TMP/feed.xml"
printf 'file://%s aaa\n' "$TMP/feed.xml" > "$TMP/feed/.feed-clip-feeds"
node "$TOOLS/feed-clip.mjs" --vault "$TMP/feed" > "$TMP/feed.out" 2>&1
assert "the title of a feed clip" "$LETTERS" "$(title_of "$(find "$TMP/feed/Clippings" -name 'feed-*.md')")"

derive() { T="$1" LIB="$TOOLS/lib/telegram-clip.mjs" node --input-type=module -e \
    'const { deriveTitle } = await import(process.env.LIB); console.log(deriveTitle({ text: process.env.T, type: "note", source: null }))'; }
assert "the title of a Telegram clip" "$LETTERS" "$(derive "$LONG")"
assert "an emoji made of several parts stays whole or goes" "${LETTERS%aaaa}" "$(derive "${LETTERS%aaaa}👩‍👩‍👧 and more")"
assert "an emoji that ends at the 80th place stays" "${LETTERS%a}😀" "$(derive "${LETTERS%a}😀 and more")"

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
