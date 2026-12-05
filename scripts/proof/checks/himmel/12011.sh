#!/usr/bin/env bash
# expires: 2026-12-14
# needs: station
merge=1796029452
before=21
outbox="$HOME/.claude/handover/bridge/monitor/outbox.jsonl"
command -v jq >/dev/null 2>&1 || { echo "no jq on this station"; exit 2; }
[ -f "$outbox" ] || { echo "no monitor outbox at $outbox"; exit 2; }
day=86400
end=$(( $(date -u +%s) / day * day ))
start=$(( end - day ))
iso() { jq -nr --argjson e "$1" '$e | todate'; }
[ "$start" -ge $(( merge + day )) ] || { echo "the day $(iso "$start") is not a full day after the merge at $(iso "$merge"): not yet"; exit 2; }
res="$(jq -nc --arg d "$(iso "$start" | cut -c1-10)" '
    reduce inputs as $r ({rows: 0, npx: 0};
        if (($r.at // "")[0:10]) == $d then
            .rows += 1 | (if (($r.text // "") | test("^grant [a-z0-9]+ for `npx`")) then .npx += 1 else . end)
        else . end)' "$outbox")" || { echo "cannot read the monitor outbox"; exit 2; }
rows="$(jq -r '.rows' <<< "$res")"
npx="$(jq -r '.npx' <<< "$res")"
[ "$rows" -gt 0 ] || { echo "the outbox has no row at all for $(iso "$start" | cut -c1-10): its window is not readable yet"; exit 2; }
echo "npx grant requests on $(iso "$start" | cut -c1-10) (a full day after the merge): $npx, against $before in the 24 h before; $rows outbox rows that day"
[ "$npx" -lt "$before" ] || exit 1
echo "the 24 h count is lower than before"
exit 0
