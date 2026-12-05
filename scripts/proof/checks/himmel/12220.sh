#!/usr/bin/env bash
# expires: 2026-12-15
# needs: station
fix_day="2026-12-01"
ledger="$PROOF_BUCKET/owed.jsonl"
[ -f "$ledger" ] || { echo "no owed ledger at $ledger"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "no jq on this station"; exit 2; }
day="$(jq -nr '(now - 86400) | strftime("%Y-%m-%d")')" || { echo "cannot compute the day"; exit 2; }
[ "$day" \> "$fix_day" ] || { echo "the last full day $day is not after the fix day $fix_day: not yet"; exit 2; }
adds="$(jq -s --arg d "$day" '[.[] | select(.op == "add" and ((.ts // "") | startswith($d)))] | length' "$ledger")" || { echo "cannot read the ledger"; exit 2; }
[ "$adds" -gt 0 ] || { echo "the ledger gained no add row on $day: nothing to count"; exit 2; }
bare="$(jq -s --arg d "$day" '[.[] | select(.op == "add" and ((.ts // "") | startswith($d)) and ((.text // "") | test("PR #?[0-9]+|#[0-9]{3,}") | not))] | length' "$ledger")" || { echo "cannot count the ledger rows"; exit 2; }
echo "ledger add rows on $day: $adds, of them $bare name no pull request"
[ "$bare" -lt 20 ] || { echo "$bare rows without a pull request, the limit is under 20"; exit 1; }
echo "under 20 add rows without a pull request on $day"
exit 0
