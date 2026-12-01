#!/usr/bin/env bash
# expires: 2026-12-15
# needs: station

day=2026-12-02
store="${HOME}/.himmel/state/usage/records.jsonl"
evidence=
if [ -f "$store" ]; then
    # shellcheck disable=SC2016
    evidence=$(jq -ner --arg day "$day" '
      reduce (inputs | select(.kind == "phase-cost")) as $r
        ({rows: {}, later: false};
         if $r.day == $day then .rows[[$r.session, $r.phase] | tojson] = $r
         elif $r.day > $day and ($r.day | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")) and $r.calls > 0
         then .later = true
         else . end)
      | select(.later) | [.rows[] | select(.calls > 0)] as $rows
      | select(all($rows[]; (.usd | type) == "number" and .usd >= 0 and .mark != "unpriced"))
      | [$rows[] | .usd] | (add * 10000 | round / 10000) as $total
      | select($total > 0)
      | [$rows[] | select(.phase == "chief-turns") | .usd]
      | select(length > 0) | (add * 10000 | round / 10000) as $chief
      | ($chief / $total * 1000 | round / 10) as $share
      | (if $share < 27.7 then "pass " else "fail " end)
        + "\($day) UTC chief share \($share)% vs 27.7% baseline"
    ' "$store" 2>/dev/null) || evidence=
fi
case "$evidence" in
    pass\ *) printf '%s\n' "${evidence#pass }"; exit 0 ;;
    fail\ *) printf '%s\n' "${evidence#fail }"; exit 1 ;;
esac
echo "Full-day cost-by-phase reading unavailable"
exit 2
