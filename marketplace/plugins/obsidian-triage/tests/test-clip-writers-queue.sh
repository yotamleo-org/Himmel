#!/usr/bin/env bash
# Promise: every clip writer queues its note for the fast index and preserves existing note edits under concurrent writes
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

tmp="$(mktemp -d "${TMPDIR:-/tmp}/clip-writers.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" XDG_STATE_HOME="$tmp/xdg" HARVEST_SCRAPE_DENY=all IG_MEDIA_NO_SLEEP=1
mkdir -p "$HOME"

vault() {
  V="$tmp/$1"; mkdir -p "$V/.obsidian" "$V/Clippings"
  export LUNA_STATE_DIR="$V.state"
}
queued() { if grep -qxF -- "$1" "$LUNA_STATE_DIR/qmd-dirty-paths.queue" 2>/dev/null; then echo yes; else echo no; fi; }
field() { sed -n "s/^$2: *//p" "$1" | head -1; }

cat > "$tmp/fetch.mjs" <<'EOF'
const json = (o) => new Response(JSON.stringify(o), { headers: { "content-type": "application/json" } });
globalThis.fetch = async (url) => {
  const u = String(url);
  if (u.includes("instagram.com")) return new Response('<div class="Caption"><a class="CaptionUsername">someone</a><br><br>A long enough caption about queueing clips for the index.</div>');
  if (u.includes("/thread/")) return json({ code: 200, thread: [], status: null });
  return json({ code: 200, tweet: { text: "A plain tweet with enough words to read as real content for the reader.", author: { name: "A", screen_name: "a" } } });
};
EOF
export NODE_OPTIONS="--import=$tmp/fetch.mjs"

echo "telegram-clip"
vault tg
node "$TOOLS/telegram-clip.mjs" --vault "$V" --sender u --msg-id 1 --ts 2026-12-12T10:00:00Z --text "a note with no link, long enough to be worth keeping" >/dev/null 2>&1
note="$(find "$V/Clippings" -name 'telegram-1-*.md')"
assert "queued" yes "$(queued "$note")"
assert "nothing processed it yet: never enriched" stub "$(field "$note" enrichment_state)"
assert "pending_stages present" "[]" "$(field "$note" pending_stages)"
assert "enriched_at left to the enrichers" "" "$(field "$note" enriched_at)"
assert "ingested_at set" yes "$([ -n "$(field "$note" ingested_at)" ] && echo yes || echo no)"

node "$TOOLS/telegram-clip.mjs" --vault "$V" --sender u --msg-id 2 --ts 2026-12-12T10:00:00Z --text "https://example.com/post" >/dev/null 2>&1
note="$(find "$V/Clippings" -name 'telegram-2-*.md')"
assert "url-only clip is a stub" stub "$(field "$note" enrichment_state)"

node "$TOOLS/telegram-clip.mjs" --vault "$V" --sender u --msg-id 3 --ts 2026-12-12T10:00:00Z --text "https://x.com/a/status/111" >/dev/null 2>&1
note="$(find "$V/Clippings" -name 'telegram-3-*.md')"
assert "inline-enriched tweet is queued" yes "$(queued "$note")"
assert "inline enrich still ran" yes "$([ -n "$(field "$note" enriched_at)" ] && echo yes || echo no)"
assert "enriched tweet reports enriched" enriched "$(field "$note" enrichment_state)"

echo "fxtwitter-enrich"
vault fxt
note="$V/Clippings/t.md"
printf -- '---\ntitle: t\nsource: https://x.com/a/status/222\ntype: tweet\n---\n\n# t\n' > "$note"
node "$TOOLS/fxtwitter-enrich.mjs" --vault "$V" >/dev/null 2>&1
assert "queued" yes "$(queued "$note")"
assert "state enriched" enriched "$(field "$note" enrichment_state)"
: > "$LUNA_STATE_DIR/qmd-dirty-paths.queue"
cp "$note" "$tmp/before.md"
node "$TOOLS/fxtwitter-enrich.mjs" --vault "$V" >/dev/null 2>&1
assert "re-run: note byte-identical" yes "$(cmp -s "$note" "$tmp/before.md" && echo yes || echo no)"
assert "re-run: not queued again" no "$(queued "$note")"

echo "ig-embed-enrich"
vault ig
note="$V/Clippings/i.md"
printf -- '---\ntitle: i\nsource: https://www.instagram.com/p/ABC123/\ntype: instagram\n---\n\n# i\n' > "$note"
node "$TOOLS/ig-embed-enrich.mjs" --vault "$V" >/dev/null 2>&1
assert "queued" yes "$(queued "$note")"
assert "state field written" yes "$([ -n "$(field "$note" enrichment_state)" ] && echo yes || echo no)"

echo "rollback after an enrichment write"
cat > "$tmp/interrupt.mjs" <<'EOF'
import fs from "node:fs";
import { syncBuiltinESMExports } from "node:module";
const { writeFileSync, readFileSync } = fs;
let written = false;
fs.writeFileSync = (path, data, opts) => {
  writeFileSync(path, data, opts);
  if (path !== process.env.NOTE || written) return;
  written = true;
  if (process.env.EDIT === "yes") writeFileSync(path, "Edited by hand\n");
};
fs.readFileSync = (path, ...args) => {
  if (written && path === process.env.NOTE && process.env.EDIT === "no") {
    fs.readFileSync = readFileSync;
    syncBuiltinESMExports();
    throw new Error("interrupted verification");
  }
  return readFileSync(path, ...args);
};
syncBuiltinESMExports();
EOF
rollback() {
  local writer="$1" edit="$2"
  vault "rollback-$writer-$edit"
  note="$V/Clippings/test.md"
  printf -- '---\ntitle: t\nsource: %s\ntype: %s\n---\n\n# t\n' "$3" "$4" > "$note"
  cp "$note" "$tmp/original"
  out="$(NOTE="$note" EDIT="$edit" node --import "$tmp/interrupt.mjs" "$TOOLS/$writer.mjs" --vault "$V" 2>&1)"
  if [ "$edit" = yes ]; then
    assert "$writer skips rollback after an edit" yes "$(grep -qF 'post-write parse; clip changed after write; left in place' <<<"$out" && echo yes || echo no)"
    assert "$writer keeps the edit in the clip" yes "$(printf 'Edited by hand\n' | cmp -s "$note" - && echo yes || echo no)"
  else
    assert "$writer reports rollback after a read error" yes "$(grep -qF 'post-write read; reverted): interrupted verification' <<<"$out" && echo yes || echo no)"
    assert "$writer restores the original" yes "$(cmp -s "$note" "$tmp/original" && echo yes || echo no)"
  fi
}
for edit in yes no; do
  rollback fxtwitter-enrich "$edit" https://x.com/a/status/222 tweet
  rollback ig-embed-enrich "$edit" https://www.instagram.com/p/ABC123/ instagram
done

echo "playwright-crawl-youtube"
vault yt
note="$V/Clippings/y.md"
printf -- '---\ntitle: y\nsource: https://www.youtube.com/watch?v=abcdefghijk\ntype: youtube\nharvest_skill: clip-body\nharvest_look: clean\nharvested_at: 2026-12-12\n---\n\n# y\n' > "$note"
cat > "$tmp/py" <<'EOF'
#!/usr/bin/env bash
echo '{"status":"ok","title":"y","channel":"c","duration":"1:00","transcript":"words from the video transcript, plenty of them here"}'
EOF
chmod +x "$tmp/py"
YT_SCRAPLING_PYTHON="$tmp/py" node "$TOOLS/playwright-crawl-youtube.mjs" --vault "$V" >/dev/null 2>&1
assert "queued" yes "$(queued "$note")"
assert "state field written" yes "$([ -n "$(field "$note" enrichment_state)" ] && echo yes || echo no)"
assert "the added words are not looked at yet" not-looked-at "$(field "$note" harvest_look)"

echo "harvest-clip-body-batch"
vault hv
note="$V/Clippings/h.md"
{ printf -- '---\ntitle: h\nsource: https://example.com/h\ntype: article\n---\n\n# h\n\n## Key Points\n\n'
  for _ in 1 2 3 4 5 6 7 8; do printf 'A full paragraph of clipped article text with plenty of ordinary words in it.\n\n'; done; } > "$note"
python3 "$TOOLS/harvest-clip-body-batch.py" "$V" >/dev/null 2>&1
assert "harvested" yes "$([ -n "$(field "$note" harvested_at)" ] && echo yes || echo no)"
assert "queued" yes "$(queued "$note")"
assert "state enriched" enriched "$(field "$note" enrichment_state)"

echo "stamp rules"
unset NODE_OPTIONS
stamp() { STAMP_IN="$1" LIB="$TOOLS/lib/clip-queue.mjs" node --input-type=module -e '
const { stampState } = await import(process.env.LIB);
process.stdout.write(stampState(process.env.STAMP_IN, "2026-12-12T10:00:00Z"));'; }
out="$(stamp $'---\nneeds_thread: true\ntype: article\n---\nenough body text here to not be thin, really quite a lot of it\n')"
assert "legacy flag becomes a stage" "[thread]" "$(sed -n 's/^pending_stages: //p' <<<"$out")"
out="$(stamp $'---\ntype: article\nharvested_at: x\nenrichment_state: text_ready\npending_stages:\n  - thread\n  - visual_digest\n---\nbody\n')"
assert "cleared flag clears its stage, others kept" "[visual_digest]" "$(sed -n 's/^pending_stages: //p' <<<"$out")"
assert "block list leaves no orphan items" no "$(grep -q '^  - ' <<<"$out" && echo yes || echo no)"
out="$(stamp $'---\r\nenrichment_state: degraded_terminal\r\nterminal_reason: source_gone\r\n---\r\nbody\r\n')"
assert "terminal kept" degraded_terminal "$(sed -n 's/^enrichment_state: //p' <<<"$out" | tr -d '\r')"
assert "CRLF kept on added lines" 0 "$(grep -c '^ingested_at: [^\r]*Z$' <<<"$out")"
out="$(stamp $'no frontmatter\n')"
assert "no frontmatter untouched" "no frontmatter" "$out"
out="$(stamp $'---\nharvested_at: x\npending_stages:\n  - thread\n\n# kept by hand\n  - visual_digest\ntitle: t\n---\nbody\n')"
assert "blank and comment lines stay inside the rewritten list" "[visual_digest]" "$(sed -n 's/^pending_stages: //p' <<<"$out")"
assert "no orphan item after a blank or comment line" no "$(grep -q '^ *- ' <<<"$out" && echo yes || echo no)"
assert "the key after the list survives" t "$(sed -n 's/^title: //p' <<<"$out")"

echo "concurrent edits and dry runs"
vault race
note="$V/Clippings/r.md"
lib() { NOTE="$note" LIB="$TOOLS/lib/clip-queue.mjs" node --input-type=module -e "
import { readFileSync, writeFileSync } from 'node:fs';
const m = await import(process.env.LIB);
const note = process.env.NOTE;
$1" 2>&1; }
printf 'edited by hand\n' > "$note"
assert "a note changed since it was read is not replaced" "false" "$(lib "console.log(m.replaceIfUnchanged(note, Buffer.from('as first read'), 'stamped'))")"
assert "the edit survives" "edited by hand" "$(cat "$note")"
assert "no temp file left behind" "r.md" "$(ls -A "$V/Clippings")"
assert "an unchanged note is replaced" "true" "$(lib "console.log(m.replaceIfUnchanged(note, readFileSync(note), 'stamped'))")"
chmod 644 "$note"
assert "the temp file is private before it gets the note's mode" "600" "$(umask 022; lib "
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
const real = fs.fchmodSync;
fs.fchmodSync = (fd, mode) => { console.log((fs.fstatSync(fd).mode & 0o777).toString(8)); real(fd, mode); };
syncBuiltinESMExports();
m.replaceIfUnchanged(note, readFileSync(note), 'private');")"
assert "the note keeps its mode" "644" "$(stat -c %a "$note" 2>/dev/null || stat -f %Lp "$note")"
assert "another process's temp file is left alone" "theirs" "$(lib "
const t = note + '.state-tmp-' + process.pid;
writeFileSync(t, 'theirs');
try { m.replaceIfUnchanged(note, readFileSync(note), 'x'); } catch {}
console.log(readFileSync(t, 'utf8'));")"
printf 'keep me' > "$V/victim"
VICTIM="$V/victim" lib "
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
let swapped = false;
const swap = (p) => { if (!swapped && String(p).includes('.state-tmp-')) { swapped = true; fs.unlinkSync(p); fs.symlinkSync(process.env.VICTIM, p); } };
const open = fs.openSync, write = fs.writeFileSync;
fs.openSync = (p, ...a) => { const fd = open(p, ...a); swap(p); return fd; };
fs.writeFileSync = (p, d, o) => { write(p, d, o); if (o?.flag === 'wx') swap(p); };
syncBuiltinESMExports();
m.replaceIfUnchanged(note, readFileSync(note), 'redirected');" >/dev/null
assert "a temp name swapped for a link is not written through" "keep me" "$(cat "$V/victim")"
rm -f "$note"
printf -- '---\ntype: article\n---\nbody\n' > "$note"
lib "await m.trackClipWrite(note, async () => writeFileSync(note, readFileSync(note, 'utf8') + 'more\n'), { dryRun: true });" >/dev/null
assert "a change during a dry run is not queued" no "$(queued "$note")"
assert "and not stamped" "" "$(field "$note" enrichment_state)"
NOTE="$note" PYTHONPATH="$TOOLS/lib" python3 -c '
import os, pathlib, clip_queue
p = pathlib.Path(os.environ["NOTE"])
for _ in clip_queue.tracking([p], enabled=False):
    p.write_text(p.read_text() + "again\n")
'
assert "python tracking turned off queues nothing" no "$(queued "$note")"

echo
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
