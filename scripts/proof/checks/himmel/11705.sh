#!/usr/bin/env bash
# expires: 2026-12-21
# needs: station
merge=1796186648
ledger="$HOME/.himmel/state/usage/route-ledger.jsonl"
command -v jq >/dev/null 2>&1 || { echo "no jq on this station"; exit 2; }
[ -f "$ledger" ] || { echo "no route ledger at $ledger"; exit 2; }
day=86400
today=$(( $(date -u +%s) / day * day ))
start=$(( merge / day * day + day ))
end=$(( start + 7 * day ))
iso() { jq -nr --argjson e "$1" '$e | todate'; }
[ "$today" -ge "$end" ] || { echo "the 7 days after the merge ($(iso "$start") to $(iso "$end")) are not over: not yet"; exit 2; }
res="$(jq -nc --arg s "$(iso "$start" | cut -c1-10)" --arg e "$(iso "$end" | cut -c1-10)" --arg l "$(iso $((end - day)) | cut -c1-10)" '
    [inputs | select((.time // "")[0:10] >= $s and (.time // "")[0:10] < $e)] as $w
    | ([$w[] | select(.event == "step" and .class != "leaf" and .route_id) | .route_id] | unique) as $stepped
    | [$w[] | select(.event == "ask" and .class == "leaf" and (.route_id // "") != "")] as $asks
    | {any: ([$w[] | select(.event == "ask" and (.time // "")[0:10] == $l)] | length), asks: ($asks | length), missed: ([$asks[] | select(.route_id and (.route_id | IN($stepped[])))] | length)}' "$ledger")" || { echo "cannot read the route ledger"; exit 2; }
asks="$(jq -r '.asks' <<< "$res")"
missed="$(jq -r '.missed' <<< "$res")"
any="$(jq -r '.any' <<< "$res")"
[ "$any" -gt 0 ] || { echo "the route ledger holds no ask row on the last day of the window: its coverage is not established, not yet"; exit 2; }
[ "$asks" -gt 0 ] || { echo "no Haiku-class (leaf) ask in the 7 days after the merge: no miss rate to read"; exit 2; }
echo "Haiku miss rate over the 7 days from $(iso "$start"): $missed of $asks leaf asks stepped to a larger model ($(( missed * 100 / asks )) percent)"
exit 0
