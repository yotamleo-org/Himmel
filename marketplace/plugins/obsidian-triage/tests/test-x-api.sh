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
vault gone; note post paylane/status/404; before="$(sum)"
enrich row; after="$(sum)"
assert "a deleted post leaves the note as it was" "yes $before" "$(has "Not Found Error" "$out") $after"
vault full; note post paylane/status/111
enrich row
assert "above the limit nobody is asked" " 2 yes" "$(asked) $(lines) $(has "the limit of 2 posts a month is reached" "$out")"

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
