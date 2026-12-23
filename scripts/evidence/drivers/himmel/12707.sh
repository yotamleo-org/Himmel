#!/usr/bin/env bash
# evidence: a saved transcript artifact in _evidence is not counted as a clip and does not form a duplicate cluster with its own clip.
# not-shown: the frame sampler, the local visual digest and its provider deny list, and the media fetchers (they need media, a model or the network)
set -u

cd marketplace/plugins || { echo "setup: no plugin tree"; exit 2; }
cd obsidian-triage || { echo "setup: no plugin tree"; exit 2; }
tools="$PWD/tools"
fx=tests/fixtures
build="$PWD/$fx/clip-funnel/build-vault.sh"
for f in "$tools/dedup-sweep.mjs" "$tools/clip-funnel.mjs" "$build"; do
    [ -f "$f" ] || { echo "setup: $f is absent"; exit 2; }
done

w="$(mktemp -d "${TMPDIR:?}/ev-12707.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

mkdir -p "$w/v/Clippings/_evidence"
printf -- '---\nsource: "https://example.com/a"\nprocessed: true\n---\n## Body\n\nsome content here long enough\n' > "$w/v/Clippings/_evidence/plain.md"
cp "$w/v/Clippings/_evidence/plain.md" "$w/v/Clippings/_evidence/plain.transcript.md"
echo "== dedup-sweep --dry-run on one clip plus its transcript"
node "$tools/dedup-sweep.mjs" --vault "$w/v" --dry-run >"$w/dedup.log" 2>&1 || { echo "setup: dedup-sweep failed"; exit 2; }
grep -E 'indexed|url phase' "$w/dedup.log"
grep -q 'indexed 1 clips with frontmatter' "$w/dedup.log" || bad="$bad transcript-indexed"
grep -q 'url phase: 0 clusters, 0 dupes' "$w/dedup.log" || bad="$bad transcript-clustered"

bash "$build" "$w/f" >/dev/null || { echo "setup: no fixture vault"; exit 2; }
funnel() { node "$tools/clip-funnel.mjs" --vault "$w/f" --as-of 2026-06-28 2>/dev/null; }
before="$(funnel)" || { echo "setup: clip-funnel failed"; exit 2; }
printf -- '---\ntype: transcript\nprocessed: true\n---\n\n# Transcript\n\nhello\n' > "$w/f/Clippings/_evidence/e1.transcript.md"
after="$(funnel)" || { echo "setup: clip-funnel failed"; exit 2; }
echo "== clip-funnel with a transcript added to the fixture vault"
if [ "$before" = "$after" ]; then
    echo "   output unchanged"
else
    echo "   output changed"
    bad="$bad funnel-counted"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
