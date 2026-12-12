#!/usr/bin/env bash
# evidence: the frozen review-panel fixtures hold the doc-pair case-25 (one seeded cross-file defect) and case-26 (its clean twin), and lint passes the key with 48 seeded, 48 clean, 0 problems.
# not-shown: any critic run or score on the new pair (no live eval sweep, so no Codex spend)
set -u

rp="scripts/eval/review-panel"
for f in "$rp/fixtures/case-25.patch" "$rp/fixtures/case-26.patch"; do
    if [ ! -f "$f" ]; then
        echo "EVIDENCE-CLAIM fails: $f is absent at this commit"
        exit 1
    fi
done

echo "1. the key rows for the pair"
rows="$(jq -c '.cases | {"case-25": ."case-25" | [.pair, .kind, (.defects | length)], "case-26": ."case-26" | [.pair, .kind, (.defects | length)]}' "$rp/key/seeds.json")"
echo "   $rows"

echo "2. lint the fixtures against the key"
out="$(python3 -B "$rp/score.py" lint 2>&1)"
rc=$?
echo "   $out"

if [ "$rows" = '{"case-25":["doc-a","seeded",1],"case-26":["doc-a","clean",0]}' ] &&
    [ "$rc" -eq 0 ] && [ "${out##*$'\n'}" = "review-panel lint: 48 seeded, 48 clean, 0 problem(s)" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: rows or lint differ"
exit 1
