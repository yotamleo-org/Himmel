#!/usr/bin/env bash
# expires: 2026-12-17
# needs: station
merge=1795740769
class="denied/block-subagent-release-operator"
limit=10
ledger="$HOME/.himmel/leg-failures.jsonl"
command -v jq >/dev/null 2>&1 || { echo "no jq on this station"; exit 2; }
[ -f "$ledger" ] || { echo "no failure ledger at $ledger"; exit 2; }
day=86400
end=$(( $(date -u +%s) / day * day ))
start=$(( end - 7 * day ))
mday=$(( merge / day * day ))
iso() { jq -nr --argjson e "$1" '$e | todate'; }
[ "$start" -ge $(( mday + day )) ] || { echo "the 7 days ending $(iso "$end") are not all after the merge day $(iso "$mday"): not yet"; exit 2; }
res="$(jq -nc --arg c "$class" --argjson ps "$start" --argjson pe "$end" '
    reduce inputs as $r ({n: 0, newest: "", inwin: 0};
        (if ($r.ts // "") > .newest then .newest = $r.ts else . end)
        | (if (($r.last_ts // 0) / 1000) >= $ps and (($r.last_ts // 0) / 1000) < $pe then .inwin += 1 else . end)
        | (($r.last_ts // 0) / 1000) as $t
        | if $r.class == $c and $t >= $ps and $t < $pe then .n += ($r.count // 0) else . end)' "$ledger")" || { echo "cannot read the failure ledger"; exit 2; }
n="$(jq -r '.n' <<< "$res")"
newest="$(jq -r '.newest' <<< "$res")"
inwin="$(jq -r '.inwin' <<< "$res")"
if [[ "$newest" < "$(iso $(( end - day )))" ]]; then
    echo "the ledger's newest row ($newest) is older than the last day of the window: not yet"
    exit 2
fi
[ "$inwin" -gt 0 ] || { echo "the ledger holds no row at all inside the window: its coverage is not established, not yet"; exit 2; }
echo "$class: $n in the 7 days from $(iso "$start") (after the merge); limit $limit"
[ "$n" -le "$limit" ] || exit 1
echo "the 7-day count is at most $limit"
exit 0
