#!/usr/bin/env bash
# expires: 2026-12-11
# needs: station
merge=1795770113
class="denied/guard-worker-context-handoff"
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
    reduce inputs as $r ({known: 0, recovered: 0, all: 0, newest: "", inwin: 0};
        (if ($r.ts // "") > .newest then .newest = $r.ts else . end)
        | (if (($r.last_ts // 0) / 1000) >= $ps and (($r.last_ts // 0) / 1000) < $pe then .inwin += 1 else . end)
        | (($r.last_ts // 0) / 1000) as $t
        | if $r.class == $c and $t >= $ps and $t < $pe then
            .all += ($r.count // 0)
            | (if $r.recovered != null then .known += ($r.count // 0) else . end)
            | (if $r.recovered == true then .recovered += ($r.count // 0) else . end)
          else . end)' "$ledger")" || { echo "cannot read the failure ledger"; exit 2; }
all="$(jq -r '.all' <<< "$res")"
known="$(jq -r '.known' <<< "$res")"
rec="$(jq -r '.recovered' <<< "$res")"
newest="$(jq -r '.newest' <<< "$res")"
inwin="$(jq -r '.inwin' <<< "$res")"
if [[ "$newest" < "$(iso $(( end - day )))" ]]; then
    echo "the ledger's newest row ($newest) is older than the last day of the window: not yet"
    exit 2
fi
[ "$inwin" -gt 0 ] || { echo "the ledger holds no row at all inside the window: its coverage is not established, not yet"; exit 2; }
echo "$class: $all denials, $known with a recorded outcome, $rec recovered, in the 7 days from $(iso "$start") (after the merge)"
[ "$known" -gt 0 ] || { echo "no denial with a recorded outcome in the window: no recovery rate to read"; exit 2; }
if [ $(( rec * 2 )) -gt "$known" ]; then
    echo "the recovery rate is above 0.5"
    exit 0
fi
echo "the recovery rate is not above 0.5: the remaining cause needs a filed ticket"
exit 2
