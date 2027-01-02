#!/usr/bin/env bash
# evidence: a fetched page is stored with its text and without its page state, style and script blocks and a docs site's data dump on its last line; a page of only such blocks stays a retryable partial with a reason; a quoted code block is kept; a clip stored before is left byte for byte.
# verify: fix
# mutate: marketplace/plugins/obsidian-triage/tools/harvest-clip-body-batch.py::            md = strip_render_data(md)
# not-shown: a live fetch by Firecrawl (https://docs.firecrawl.dev) or the local headless browser: made-up answers stand in; the operator's vault and macOS
set -uo pipefail
export HARVEST_PAGE_LOOK=off

tool="$PWD/marketplace/plugins/obsidian-triage/tools/harvest-clip-body-batch.py"
w="$(mktemp -d "${TMPDIR:?}/ev-10458.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" LUNA_STATE_DIR="$w/state" HIMMEL_FIRECRAWL_LEDGER="$w/ledger.jsonl" PYTHONDONTWRITEBYTECODE=1
mkdir -p "$HOME" "$w/pages" "$w/clips" "$w/old" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
bad=""

{
    echo "# Install the widget"
    for i in 1 2 3 4 5 6 7 8; do
        printf '\nParagraph %s explains one more step of the widget setup in ordinary words that a reader needs.\n' "$i"
    done
} >"$w/text.md"
cat >"$w/data.md" <<'EOF'
{"props":{"pageProps":{"nav":["one","two"]}},"page":"/docs","query":{},"buildId":"b1"}

<style>.nav{color:red}
.foot{margin:0}</style>

<script>
(function(){var a = 1; boot(a);})();
</script>

{"docsConfig":{"name":"Made up"},"deployment":"d1"}{"page":{"slug":"/en/made-up"}}
EOF
{ cat "$w/text.md"; echo; cat "$w/data.md"; } >"$w/pages/tail.md"
cp "$w/data.md" "$w/pages/only.md"
{ cat "$w/text.md"; printf '\n```html\n'; cat "$w/data.md"; printf '```\n'; } >"$w/pages/quoted.md"

cat >"$w/fetch.py" <<'EOF'
import importlib.util
import io
import json
import socket
import sys
import urllib.request
from pathlib import Path

tool, work, name = sys.argv[1], Path(sys.argv[2]), sys.argv[3]
spec = importlib.util.spec_from_file_location("harvest_batch", tool)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
mod.TODAY = "2026-10-04"
mod._resolve_host = lambda *a, **k: [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 0))]
page = (work / "pages" / f"{name}.md").read_text(encoding="utf-8")
urllib.request.urlopen = lambda req, timeout=None: io.BytesIO(json.dumps({"success": True, "data": {"markdown": page}}).encode())
clip = work / "clips" / f"{name}.md"
clip.write_text(f"---\ntype: article\nsource: https://example.com/{name}\n---\nshort.\n", encoding="utf-8")
glyph, message, _ = mod.process_clip(clip, False, mod.ScrapeChain([mod.FirecrawlClient("k", budget=5)], 5), mod.UrlRules())
print(f"   {'harvested' if glyph == 'v' else 'partial' if glyph == '~' else 'failed'}: {message[:150]}")
EOF
fetch() { python3 "$w/fetch.py" "$tool" "$w" "$1" 2>&1 | tail -n 1; }
section() { sed -n '/^<!-- harvest-clips/,/^short\.$/p' "$1" | sed '1,2d;$d' | sed '$d'; }

echo "1. a page whose text is followed by page state, a style block and a script"
fetch tail
section "$w/clips/tail.md" >"$w/got.md"
echo "   lines fetched: $(wc -l <"$w/pages/tail.md" | tr -d ' '), lines stored: $(wc -l <"$w/got.md" | tr -d ' '), lines of text: $(wc -l <"$w/text.md" | tr -d ' ')"
cmp -s "$w/got.md" "$w/text.md" || bad="$bad tail-stored"

echo "2. a page of only such blocks"
out="$(fetch only)"
printf '%s\n' "$out"
case "$out" in *"partial: "*"mostly page rendering data"*) ;; *) bad="$bad no-reason" ;; esac
grep -q '^harvest_status: partial$' "$w/clips/only.md" || bad="$bad not-partial"
if grep -q '^harvested_at:' "$w/clips/only.md"; then bad="$bad stamped-harvested"; fi

echo "3. an article that quotes the same blocks in a code fence"
fetch quoted
section "$w/clips/quoted.md" >"$w/got.md"
if cmp -s "$w/got.md" "$w/pages/quoted.md"; then echo "   stored unchanged"; else echo "   CHANGED"; bad="$bad quote-changed"; fi

echo "4. a clip stored before, whose section is mostly such blocks"
{
    printf -- '---\nsource: https://example.com/old\nharvested_at: 2026-10-01\nharvest_skill: local-headless\nharvest_status: ok\n---\n## Harvested content\n<!-- harvest-clips 2026-10-01 via local-headless (https://example.com/old) -->\n\n'
    cat "$w/data.md" "$w/data.md" "$w/data.md"
    printf '\n## Source\nx\n'
} >"$w/clips/old.md"
cp "$w/clips/old.md" "$w/before.md"
cp "$w/text.md" "$w/pages/old.md"
cat >"$w/again.py" <<'EOF'
import importlib.util
import sys
from pathlib import Path

tool, clip = sys.argv[1], Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("harvest_batch", tool)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


class Refuses:
    remaining = 5

    def scrape(self, url):
        return "# New\n\n" + "word " * 100


mod.process_clip(clip, False, Refuses(), mod.UrlRules())
EOF
python3 "$w/again.py" "$tool" "$w/clips/old.md" >/dev/null 2>&1 || bad="$bad old-run"
if cmp -s "$w/clips/old.md" "$w/before.md"; then echo "   left byte for byte"; else echo "   CHANGED"; bad="$bad old-changed"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
