#!/usr/bin/env bash
# evidence: the frozen review-panel fixtures hold the doc-pair case-25 (one seeded cross-file defect) and case-26 (its clean twin), which differ in one line, the negotiated revision in the himmel-bus row.
# not-shown: score.py lint of the pair, which rebuilds the diffs on their base commit and so needs git history
# not-shown: any critic run or score on the new pair (no live eval sweep, so no Codex spend)
set -u

rp="scripts/eval/review-panel"
a="$rp/fixtures/case-25.patch"
b="$rp/fixtures/case-26.patch"
for f in "$a" "$b"; do
    if [ ! -f "$f" ]; then
        echo "EVIDENCE-CLAIM fails: $f is absent at this commit"
        exit 1
    fi
done

echo "1. the key rows for the pair"
rows="$(jq -r '.cases | to_entries[] | select(.value.pair == "doc-a") | "\(.key) \(.value.kind) defects \(.value.defects | length)"' "$rp/key/seeds.json")"
echo "$rows"

echo "2. the lines that differ between the two fixtures"
changed="$(diff "$b" "$a" | grep -c '^>')"
old="$(diff "$b" "$a" | grep '^<' | grep -o '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]')"
new="$(diff "$b" "$a" | grep '^>' | grep -o '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]')"
echo "   $changed changed line: clean $old, seeded $new"

if [ "$rows" = $'case-25 seeded defects 1\ncase-26 clean defects 0' ] &&
    [ "$changed" = 1 ] && [ "$old" = 2025-11-25 ] && [ "$new" = 2026-07-28 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the key rows or the fixture difference are not as claimed"
exit 1
