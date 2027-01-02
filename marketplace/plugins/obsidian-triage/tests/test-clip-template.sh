#!/usr/bin/env bash
# Promise: a link sent to the bot is saved in the form the user has for its kind of page, in this vault or in all, a broken form is refused, and without the file the note is the same as before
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

own() { mkdir -p "$1"; printf 'ours for %s: {{title}} {{link}}\n' "$3" > "$1/$2.md"; }
vault kinds
own "$HOME/.himmel/clip-templates" reddit "Reddit, everywhere"
own "$HOME/.himmel/clip-templates" repos "projects, everywhere"
own "$V/.clip-templates" repos "projects, here"
send 7 'One https://github.com/example/project'
assert "the form for this vault goes before the one for all" "ours for projects, here: One https://github.com/example/project" "$(body "$note" | tail -n 1)"
send 8 'Two https://www.reddit.com/r/example/comments/1/a/'
assert "a form for all vaults counts" "ours for Reddit, everywhere: Two https://www.reddit.com/r/example/comments/1/a/" "$(body "$note" | tail -n 1)"
send 9 'Three https://example.com/three'
assert "another kind keeps Himmel's form" "yes " "$(has "## Source" "$(body "$note")") $(value "$note" clip_form)"

form() { node "$TOOLS/clip-form.mjs" "$@" 2>&1; }
assert "the preview shows the form that counts" "yes yes yes" "$(has "form: .clip-templates/repos.md" "$(form show repos --vault "$V")") $(has "form: ~/.himmel/clip-templates/reddit.md" "$(form show reddit --vault "$V")") $(has "form: Himmel's" "$(form show page --vault "$V")")"
assert "a copy of Himmel's form is the user's to change" "$V/.clip-templates/page.md" "$(form copy page --vault "$V")"
printf 'mine: {{title}}\n' > "$V/.clip-templates/page.md"
assert "and is never replaced" yes "$(has "you already have a form of your own" "$(form copy page --vault "$V")")"
assert "the preview shows the change" yes "$(has "mine: Worth a look for the next project" "$(form show page --vault "$V")")"
send 10 'Ten https://example.com/ten'
assert "and so does the next note" "mine: Ten" "$(body "$note" | tail -n 1)"

copy="$tmp/tools"; cp -R "$TOOLS" "$copy"; rm -rf "$HOME/.himmel/clip-templates"
printf 'changed by Himmel: {{title}}\n\n## Source\n{{link}}\n' > "$copy/clip-templates/page.md"
printf '# {{title}}\n\nA first line by Himmel.\n\n{{sent}}\n\n{{text}}\n\n## Source\n{{link}}\n' > "$copy/clip-templates/x.md"
vault ours; mkdir "$V/.clip-templates"; printf 'text: {{text}}\n' > "$V/.clip-templates/x.md"
TOOLS="$copy"
send 12 'Twelve https://x.com/paylane/status/112'
text="$(body "$note")"
assert "the text of a post is only what was read, whatever Himmel's form holds" "yes no no" "$(has "Signed webhooks arrive in March" "$text") $(has "A first line by Himmel" "$text") $(has Twelve "$text")"
assert "the preview has text only where a note has it" "yes no" "$(has "Here stands the text" "$(form show x --vault "$V")") $(has "Here stands the text" "$(form show reddit --vault "$V")")"
vault words
send 13 'Thirteen https://x.com/paylane/status/113'
assert "a post sent with words of your own is read too" "yes yes" "$(has Thirteen "$(body "$note")") $(has "Signed webhooks arrive in March" "$(body "$note")")"
send 11 'Eleven https://example.com/eleven'
assert "Himmel's own file is the one the note is made from" "$(printf '\nchanged by Himmel: Eleven\n\n## Source\nhttps://example.com/eleven')" "$(body "$note")"
assert "and the one the preview shows" yes "$(has "changed by Himmel: Worth a look" "$(form show page --vault "$V")")"

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
