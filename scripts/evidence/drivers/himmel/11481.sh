#!/usr/bin/env bash
# evidence: the real spec page generator draws a fenced code block that is not a diagram as one pre element whose text equals the fence body byte for byte, without the language word, and still draws the svg fence as a figure.
# verify: fix
# mutate: scripts/telegram/spec-page-gen.py::else f"<pre><code>{html.escape(src
# not-shown: how a browser lays out and prints the pre element (https://developer.mozilla.org/en-US/docs/Web/HTML/Element/pre); the whole suite scripts/telegram/test-spec-page-gen.sh, which needs https://bun.sh
# shellcheck disable=SC2016 # the md fixture holds literal backticks
set -u

gen="$PWD/scripts/telegram/spec-page-gen.py"
w="$(mktemp -d "${TMPDIR:?}/ev-11481.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

svg='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="8" height="8"/></svg>'
printf 'map   a -> `b`\necho "<x>"' >"$w/body"
printf '# Spec\n\n## Diagrams\n\n```svg\n%s\n```\n\n## Commands\n\n```sh\n%s\n```\n' "$svg" "$(cat "$w/body")" >"$w/spec.md"

echo "1. the spec: an svg fence, then a two-line sh fence"
sed -n '/^## Commands/,$p' "$w/spec.md" | sed 's/^/   | /'
echo "2. generate the page"
python3 -I "$gen" "$w/spec.md" "$w/page.html" >/dev/null 2>&1 || { echo "EVIDENCE-CLAIM fails: the generator exited $?"; exit 1; }
echo "3. what the page holds below the diagram"
sed -n '/<h2>Commands<\/h2>/,/<\/body>/p' "$w/page.html" | sed '/<\/body>/d; s/^/   | /'

bad=""
python3 -I - "$w/page.html" "$w/body" <<'PY' || bad="$bad pre-text"
import sys
from html.parser import HTMLParser

pres, inside = [], False


class P(HTMLParser):
    def handle_starttag(self, tag, attrs):
        global inside
        if tag == "pre":
            inside = True
            pres.append("")

    def handle_endtag(self, tag):
        global inside
        if tag == "pre":
            inside = False

    def handle_data(self, data):
        if inside:
            pres[-1] += data


P().feed(open(sys.argv[1], encoding="utf-8").read())
same = pres == [open(sys.argv[2], encoding="utf-8").read()]
print(f"4. pre elements: {len(pres)}; text equals the fence body byte for byte: {'yes' if same else 'no'}")
sys.exit(0 if same else 1)
PY
if sed -n '/^<body>/,$p' "$w/page.html" | grep -qw sh; then bad="$bad language-word"; fi
grep -qF "<figure>$svg</figure>" "$w/page.html" || bad="$bad no-figure"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
