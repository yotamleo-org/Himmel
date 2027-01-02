#!/usr/bin/env bash
# Promise: X's own interface is asked only when the user chose it, Himmel allows it and the monthly limit has room, never for a health vault, and then nothing goes to FxTwitter
# Tests: marketplace/plugins/obsidian-triage/tools/lib/x-api.mjs
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../../../.." && pwd)"

pass=0; fail=0
assert() {
  local desc="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then echo "  PASS  $desc"; pass=$((pass+1));
  else echo "  FAIL  $desc"; echo "         expected: $expected"; echo "         actual:   $actual"; fail=$((fail+1)); fi
}
has() { case "$2" in *"$1"*) echo yes ;; *) echo no ;; esac; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/x-api.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" XDG_STATE_HOME="$tmp/xdg" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_SECRETS_KEYRING=off ASKED="$tmp/asked"
unset HIMMEL_LUNA_CONFIG_PATH
mkdir -p "$HOME/.himmel"

for copy in "$tmp/repo" "$tmp/row"; do
  mkdir -p "$copy"
  (cd "$REPO" && tar --exclude=node_modules -cf - marketplace/plugins/obsidian-triage/tools scripts/lib scripts/guardrails scripts/himmelctl/lib) | (cd "$copy" && tar -xf -)
  ln -s "$REPO/marketplace/plugins/obsidian-triage/tools/node_modules" "$copy/marketplace/plugins/obsidian-triage/tools/node_modules"
done
node - "$tmp/row/scripts/guardrails/egress-matrix.json" <<'EOF'
const fs = require("fs"), f = process.argv[2], m = JSON.parse(fs.readFileSync(f, "utf8"));
m.rules.unshift({ corpus: "salus", provider: "x-api", purpose: "*", verdict: "deny", hard: true, why: "test" },
  { corpus: "luna-clippings", provider: "x-api", purpose: "enrichment", verdict: "conditional", condition: "test", why: "test" });
fs.writeFileSync(f, JSON.stringify(m));
EOF

cat > "$tmp/fetch.mjs" <<'EOF'
import { appendFileSync } from "node:fs";
const json = (o) => new Response(JSON.stringify(o), { headers: { "content-type": "application/json" } });
globalThis.fetch = async (url, init = {}) => {
  const u = new URL(url);
  appendFileSync(process.env.ASKED, `${u.host}${u.pathname} ${init.headers?.Authorization || "-"}\n`);
  if (u.host !== "api.x.com") return json({ code: 200, thread: [], status: null, tweet: { text: "The words that FxTwitter gives back for this post, long enough to count.", author: { screen_name: "paylane" } } });
  if (u.pathname.endsWith("/404")) return json({ errors: [{ title: "Not Found Error", type: "https://api.x.com/2/problems/resource-not-found" }] });
  if (u.pathname.endsWith("/333")) return json({ data: { id: "333", text: "https://t.co/abc", article_title: "A long article" } });
  return json({ data: { id: "111", text: "The first words of a long post …", created_at: "2027-01-01T10:00:00.000Z",
    note_post: { text: "The first words of a long post and all the rest of it &amp; a link https://t.co/abc", entities: { urls: [{ url: "https://t.co/abc", expanded_url: "https://example.com/rest" }] } },
    public_metrics: { reply_count: 3, like_count: 7, repost_count: 1, quote_count: 0, impression_count: 90 } } });
};
EOF

vault() {
  V="$tmp/$1"; mkdir -p "$V/.obsidian" "$V/Clippings"
  export LUNA_STATE_DIR="$V.state"
  : > "$ASKED"
}
note() { printf -- '---\ntitle: t\nsource: https://x.com/%s\ntype: tweet\nprocessed: true\n%s---\n\n# t\n' "$2" "${3:-}" > "$V/Clippings/$1.md"; }
chosen() { printf '{"version": 1, "egress": {"x_api_posts_per_month": %s}}\n' "$1" > "$HOME/.himmel/config.json"; }
TOOLS="marketplace/plugins/obsidian-triage/tools"
enrich() { out="$(NODE_OPTIONS="--import=$tmp/fetch.mjs" node "$tmp/$1/$TOOLS/fxtwitter-enrich.mjs" --vault "$V" 2>&1)"; }
asked() { sed 's/ .*//' "$ASKED" | tr '\n' ' '; }
LEDGER="$HOME/.himmel/state/x-api-ledger.jsonl"
lines() { if [ -e "$LEDGER" ]; then wc -l < "$LEDGER" | tr -d ' '; else echo 0; fi; }
sum() { cksum < "$V/Clippings/post.md"; }
export X_API_BEARER_TOKEN=made-up-key

echo "nobody chose it"
vault plain; note post paylane/status/111
enrich row
assert "FxTwitter reads the post as before" "yes no" "$(has api.fxtwitter.com/paylane/status/111 "$(asked)") $(has api.x.com "$(asked)")"
assert "the note names it" yes "$(has "enrichment_source: fxtwitter" "$(cat "$V/Clippings/post.md")")"

echo "chosen, but Himmel's list has no line for it"
chosen 2
vault closed; note post paylane/status/111
enrich repo
assert "nobody is asked" " 0" "$(asked) $(lines)"
assert "the answer says why" yes "$(has "Himmel does not allow X's interface yet" "$out")"

echo "chosen and allowed"
vault health; : > "$V/.salus"; note post paylane/status/111
enrich row
assert "never for a health vault" " 0" "$(asked) $(lines)"
vault nokey; note post paylane/status/111
X_API_BEARER_TOKEN='' enrich row
assert "without a key nobody is asked" " 0 yes" "$(asked) $(lines) $(has "the key for X's interface is missing" "$out")"
vault open; note post paylane/status/111
enrich row
text="$(cat "$V/Clippings/post.md")"
assert "only X is asked, once, with the key" "api.x.com/2/tweets/111 Bearer made-up-key" "$(cat "$ASKED")"
assert "the whole post is in the note, with its links" yes "$(has "and all the rest of it & a link https://example.com/rest" "$text")"
assert "the note names the way" "yes no" "$(has "enrichment_source: x-api" "$text") $(has fxtwitter "$text")"
assert "the spending is written down, without the key" "1 no" "$(lines) $(has made-up "$(cat "$LEDGER")")"
vault gone; note post paylane/status/404
enrich row; enrich row
assert "a deleted post is asked for once, and the note says so" "api.x.com/2/tweets/404  yes" "$(asked) $(has "last_error: post_not_found" "$(cat "$V/Clippings/post.md")")"
vault full; note post paylane/status/111
enrich row
assert "above the limit nobody is asked" " 2 yes" "$(asked) $(lines) $(has "the limit of 2 posts a month is reached" "$out")"

echo "what X's interface does not give"
chosen 9
vault left; note post paylane/status/111
enrich row
text="$(cat "$V/Clippings/post.md")"
assert "the note says what was left out, and claims nothing about a quoted post" "yes no" "$(has "enrichment_left_out: " "$text") $(has tweet_has_quote "$text")"
vault article; note post paylane/status/333
enrich row; enrich row
assert "an article is paid for once, and the note says it was not read" "api.x.com/2/tweets/333 yes" "$(asked | sed 's/ $//') $(has "last_error: article_not_read" "$(cat "$V/Clippings/post.md")")"
vault quote; note post paylane/status/111 $'enriched_at: 2026-12-01\nenrichment_source: fxtwitter\ntweet_has_quote: true\n'
printf '\n## Crawled content\n<!-- enriched 2026-12-01 via fxtwitter (quote-context) -->\n\nkept words\n' >> "$V/Clippings/post.md"; before="$(sum)"
NODE_OPTIONS="--import=$tmp/fetch.mjs" node "$tmp/row/$TOOLS/fxtwitter-enrich.mjs" --vault "$V" --reenrich-quote-only > "$tmp/quote.out" 2>&1
assert "a quoted post that is in the note stays" " $before" "$(asked) $(sum)"
vault nested; mkdir -p "$V/Clippings/private"; : > "$V/Clippings/private/.salus"; note private/post paylane/status/111
enrich row
assert "never for a health folder below the clips" "" "$(asked)"

echo "an installed copy of the plugin"
mkdir -p "$tmp/cache/a/b/c/d"; cp -R "$tmp/row/$TOOLS" "$tmp/cache/a/b/c/d/tools"
cat > "$tmp/account.mjs" <<'EOF'
import os from "node:os";
import { syncBuiltinESMExports } from "node:module";
os.userInfo = () => ({ homedir: process.env.HOME });
syncBuiltinESMExports();
EOF
installed() { NODE_OPTIONS="--import=$tmp/account.mjs --import=$tmp/fetch.mjs" HIMMEL_REPO="$1" node "$tmp/cache/a/b/c/d/tools/fxtwitter-enrich.mjs" --vault "$V" > "$tmp/installed.out" 2>&1; }
vault lost; note post paylane/status/111
installed ""
assert "without Himmel's folder nobody is asked" " yes" "$(asked) $(has "set HIMMEL_REPO to it" "$(cat "$tmp/installed.out")")"
installed "$tmp/row"
assert "with it the post is read through X" "api.x.com/2/tweets/111 " "$(asked)"

echo "two runs for the last free post"
rm "$LEDGER"; chosen 1
for n in 1 2 3 4; do
  vault "race$n"; note post paylane/status/111
done
: > "$ASKED"
for n in 1 2 3 4; do
  NODE_OPTIONS="--import=$tmp/fetch.mjs" LUNA_STATE_DIR="$tmp/race$n.state" node "$tmp/row/$TOOLS/fxtwitter-enrich.mjs" --vault "$tmp/race$n" > "$tmp/race$n.out" 2>&1 &
done
wait
assert "only one is sent" "api.x.com/2/tweets/111 " "$(asked)"
now="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
printf '{"ts":"%s","post":"1","usd":0.005,"n":"late"}\n{"ts":"%s","unsent":"late"}\n' "$now" "$now" > "$LEDGER"
vault late; note post paylane/status/111
enrich row
assert "a run that came too late and sent nothing does not count" "api.x.com/2/tweets/111 " "$(asked)"

echo "the other steps"
cat > "$tmp/fxt" <<'EOF'
#!/bin/sh
echo "fxtwitter $*" >> "$ASKED"
EOF
chmod +x "$tmp/fxt"
media() { X_MEDIA_FXT_CMD="$tmp/fxt" python3 -IB "$tmp/row/$TOOLS/x-media-fetch.py" "$V" --reprobe-no-video --live > "$tmp/media.out" 2>&1; }
vault steps; note post paylane/status/111 $'enriched_at: 2026-12-01\nneeds_thread: true\nmedia_probe_at: 2026-12-01\nmedia_probe_result: no-video\n'
NODE_OPTIONS="--import=$tmp/fetch.mjs" node "$tmp/row/$TOOLS/x-thread-backfill.mjs" --vault "$V" --apply > "$tmp/thread.out" 2>&1
media
assert "threads and videos ask FxTwitter for nothing" "" "$(asked)"
rm "$HOME/.himmel/config.json"
media
assert "without the choice the video is looked up again" "fxtwitter " "$(asked)"

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
