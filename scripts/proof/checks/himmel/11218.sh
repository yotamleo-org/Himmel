#!/usr/bin/env bash
# expires: 2026-12-17
# needs: station
merge=1795678255
limit=20
ledger="$HOME/.himmel/leg-failures.jsonl"
command -v jq >/dev/null 2>&1 || { echo "no jq on this station"; exit 2; }
[ -f "$ledger" ] || { echo "no failure ledger at $ledger"; exit 2; }
day=86400
end=$(( $(date -u +%s) / day * day ))
start=$(( end - 7 * day ))
mday=$(( merge / day * day ))
iso() { jq -nr --argjson e "$1" '$e | todate'; }
[ "$start" -ge $(( mday + day )) ] || { echo "the 7 days ending $(iso "$end") are not all after the merge day $(iso "$mday"): not yet"; exit 2; }
res="$(jq -nc --argjson ps "$start" --argjson pe "$end" '
    reduce inputs as $r ({grep: 0, glob: 0, newest: "", inwin: 0};
        (if ($r.ts // "") > .newest then .newest = $r.ts else . end)
        | (if (($r.last_ts // 0) / 1000) >= $ps and (($r.last_ts // 0) / 1000) < $pe then .inwin += 1 else . end)
        | (($r.last_ts // 0) / 1000) as $t
        | if $t >= $ps and $t < $pe then
            (if $r.class == "error/Grep" then .grep += ($r.count // 0)
             elif $r.class == "error/Glob" then .glob += ($r.count // 0) else . end)
          else . end)' "$ledger")" || { echo "cannot read the failure ledger"; exit 2; }
grep_n="$(jq -r '.grep' <<< "$res")"
glob_n="$(jq -r '.glob' <<< "$res")"
newest="$(jq -r '.newest' <<< "$res")"
inwin="$(jq -r '.inwin' <<< "$res")"
if [[ "$newest" < "$(iso $(( end - day )))" ]]; then
    echo "the ledger's newest row ($newest) is older than the last day of the window: not yet"
    exit 2
fi
[ "$inwin" -gt 0 ] || { echo "the ledger holds no row at all inside the window: its coverage is not established, not yet"; exit 2; }
total=$(( grep_n + glob_n ))
echo "error/Grep $grep_n plus error/Glob $glob_n = $total in the 7 days from $(iso "$start") (after the merge); limit $limit"
[ "$total" -le "$limit" ] || exit 1
echo "the 7-day count is at most $limit"
exit 0
