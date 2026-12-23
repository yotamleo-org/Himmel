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
rows="$(jq -r '.cases | to_entries | map(select(.value.pair == "doc-a")) | sort_by(.key)[] | "\(.key) \(.value.kind) defects: \([.value.defects[].class] | join(",") | if . == "" then "none" else . end)"' "$rp/key/seeds.json")" || {
    echo "EVIDENCE-CLAIM fails: the key is unreadable"
    exit 1
}
echo "$rows"

echo "2. the lines that differ between the two fixtures"
delta="$(diff "$b" "$a")"
size="$(printf '%s\n' "$delta" | grep -c '')"
old="$(printf '%s\n' "$delta" | sed -n 's/^< //p')"
new="$(printf '%s\n' "$delta" | sed -n 's/^> //p')"
echo "   diff is $size lines; a one-line change is 4"

if [ "$rows" = $'case-25 seeded defects: cross-file\ncase-26 clean defects: none' ] &&
    [ "$size" = 4 ] && [[ $old == "+| \`himmel-bus\` |"* ]] && [[ $old == *2025-11-25* ]] &&
    [ "$new" = "${old/2025-11-25/2026-07-28}" ]; then
    echo "   the himmel-bus row changes only its revision: clean 2025-11-25, seeded 2026-07-28"
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the key rows or the fixture difference are not as claimed"
exit 1
