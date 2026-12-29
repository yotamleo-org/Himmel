#!/usr/bin/env bash
# evidence: an X Article whose media sits under tweet.article is probed as photo, not no-video, and its list-form inline link and embedded chart reach the rendered markdown
# verify: fix
# mutate: marketplace/plugins/obsidian-triage/tools/x-media-fetch.py::art_videos, art_photos = _article_media(tweet)
# not-shown: the recovery and --backfill-articles switches (covered by the test suites) and the live fxtwitter and Scrapling reads (payload is synthetic)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
tools="$src/marketplace/plugins/obsidian-triage/tools"
[ -f "$tools/x-media-fetch.py" ] || fail "setup: no x-media-fetch.py"
. "$src/scripts/lib/prim.sh" || fail "setup: no prim.sh"
work=$(tmpdir) || fail "setup: tmpdir"
trap 'rm -rf "$work"' EXIT
export HOME="$work" PYTHONDONTWRITEBYTECODE=1

cat >"$work/article.json" <<'EOF'
{"code": 200, "tweet": {"article": {
  "cover_media": null,
  "media_entities": [
    {"media_id": "101",
     "media_info": {"__typename": "ApiImage",
       "original_img_url": "https://pbs.twimg.com/media/aaaa.jpg"}}
  ],
  "content": {
    "blocks": [
      {"type": "unstyled", "text": "Graph from here.", "entityRanges": [{"key": 15, "offset": 0, "length": 16}]},
      {"type": "atomic", "text": " ", "entityRanges": [{"key": 6, "offset": 0, "length": 1}]}
    ],
    "entityMap": [
      {"key": "6", "value": {"type": "MEDIA", "data": {"mediaItems": [{"mediaId": "101"}]}}},
      {"key": "15", "value": {"type": "LINK", "data": {"url": "https://example.com/graph"}}}
    ]
  }
}}}
EOF

echo "== 1. media probe of an article with one embedded chart and no tweet media"
printf '#!/usr/bin/env bash\ncat "%s"\n' "$work/article.json" >"$work/fxt"
chmod +x "$work/fxt"
probe=$(X_MEDIA_FXT_CMD="$work/fxt" python3 - "$tools/x-media-fetch.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("xm", sys.argv[1])
xm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(xm)
print(xm.fxt_probe({"shortcode": "1", "url": "https://x.com/u/status/1"})[0])
PY
) || fail "setup: probe did not run"
echo "probe result: $probe"
[ "$probe" = photo ] || fail "the article is probed as $probe"

echo
echo "== 2. rendered article markdown"
cat >"$work/md.mjs" <<'EOF'
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";
const { draftJsToMarkdown } = await import(pathToFileURL(process.argv[2]).href);
const a = JSON.parse(readFileSync(process.argv[3], "utf-8")).tweet.article;
console.log(draftJsToMarkdown(a.content, a.media_entities));
EOF
md=$(node "$work/md.mjs" "$tools/fxtwitter-enrich.mjs" "$work/article.json") || fail "setup: render did not run"
printf '%s\n' "$md"
grep -qF '[Graph from here.](https://example.com/graph)' <<<"$md" || fail "the inline link is dropped"
grep -qF '![Image](https://pbs.twimg.com/media/aaaa.jpg)' <<<"$md" || fail "the embedded chart is dropped"
echo
echo "EVIDENCE-CLAIM holds"
