#!/usr/bin/env bash
# expires: 2026-12-15
# needs: station

start=2026-12-01T05:36:06
end=2026-12-02T05:36:06
evidence=
if [ -n "${PROOF_BUCKET:-}" ] && [ -f "$PROOF_BUCKET/chief-load.jsonl" ]; then
    # shellcheck disable=SC2016
    evidence=$(jq -ser --arg start "$start" --arg end "$end" '
      def stamp:
        strings | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$"))
        | (.[0:19] + "Z") as $whole | select(($whole | fromdateiso8601 | todateiso8601) == $whole)
        | sub("(?<seconds>:[0-9]{2})Z$"; "\(.seconds).0Z")
        | rtrimstr("Z") | sub("0+$"; "") | rtrimstr(".");
      def overlaps: .a < $end and (.b > $start or (.a == .b and .a == $start));
      [.[] | select(.backfill != true) |
        {shift, a: (.started_at | stamp // null), b: (.ended_at | stamp // null),
         n: .milestone_msgs, source: .transcript}]
      | if any(.[]; .a == null or .b == null or .a > .b) then error("unreadable shift interval") else . end
      | group_by(.shift)
      | map(select(any(.[]; overlaps)) | unique
          | if length == 1 and (.[0].shift | type == "string" and length > 0) then .[0]
                     else error("missing shift key or conflicting shift evidence") end)
      | sort_by(.a)
      | reduce .[] as $r ({through: $start, lower: 0, upper: 0};
          if $r.a > .through or $r.source != "read" or ($r.n | type) != "number"
             or $r.n < 0 or ($r.n | floor) != $r.n
          then error("incomplete shift evidence")
          else .through = ([.through, $r.b] | max)
            | .upper += $r.n
            | if $r.a >= $start and $r.b <= $end then .lower += $r.n else . end
          end)
      | select(.through >= $end)
      | (if .upper < 18 then "pass " elif .lower >= 18 then "fail " else "wait " end)
        + "First post-merge day: \(.lower)–\(.upper) milestone messages vs 18/day baseline"
    ' "$PROOF_BUCKET/chief-load.jsonl" 2>/dev/null) || evidence=
fi
case "$evidence" in
    pass\ *) printf '%s\n' "${evidence#pass }"; exit 0 ;;
    fail\ *) printf '%s\n' "${evidence#fail }"; exit 1 ;;
    wait\ *) printf '%s\n' "${evidence#wait }"; exit 2 ;;
esac
echo "First post-merge day lacks complete chief-load evidence"
exit 2
