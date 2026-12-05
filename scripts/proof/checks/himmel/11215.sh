#!/usr/bin/env bash
# expires: 2026-12-18
# needs: station
merge=1795767159
root="$HOME/.himmel/eval/review-panel"
command -v jq >/dev/null 2>&1 || { echo "no jq on this station"; exit 2; }
[ -d "$root" ] || { echo "no review panel folder at $root"; exit 2; }
complete=0
recorded=0
for m in "$root"/*paired*/*/run-manifest.json; do
    [ -f "$m" ] || continue
    row="$(jq -r --argjson merge "$merge" '
        select((.started_at // "") != "" and (.finished_at // "") != "")
        | select((.started_at | fromdateiso8601) > $merge)
        | [(.finished_at | fromdateiso8601) - (.started_at | fromdateiso8601),
           ([.. | objects | select(has("CRITIC_PARALLEL")) | .CRITIC_PARALLEL] | first // "none")] | map(tostring) | join(" ")' "$m" 2>/dev/null)" || continue
    [ -n "$row" ] || continue
    complete=$((complete + 1))
    read -r wall par <<< "$row"
    if [ "$par" != "none" ]; then
        recorded=$((recorded + 1))
        echo "paired sweep manifest ${m#"$root"/}: CRITIC_PARALLEL=$par, wall time ${wall}s"
    fi
done
[ "$complete" -gt 0 ] || { echo "no finished paired sweep manifest since the merge: not yet"; exit 2; }
[ "$recorded" -gt 0 ] || { echo "$complete finished paired sweep manifest(s) since the merge, none records the parallel setting"; exit 1; }
echo "$recorded of $complete finished paired sweep manifest(s) since the merge record the parallel setting and the wall time"
exit 0
