#!/usr/bin/env bash

left_at_reset() {
    awk -v u="$1" -v r="$2" -v h="$3" 'BEGIN { v = 100 - (u + r * h); if (v < 0) v = 0; printf "%.1f\n", v }'
}

reset_hours() {
    local at="$1" now="$2" ep
    case "$at" in
        ''|*[!0-9]*) ep="$(jq -rn --arg r "$at" '$r | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | try fromdateiso8601 catch empty' 2>/dev/null)" ;;
        *) ep="$at" ;;
    esac
    case "$ep" in ''|*[!0-9]*) echo '?'; return 0 ;; esac
    case "$now" in ''|*[!0-9]*) echo '?'; return 0 ;; esac
    [ "$ep" -gt "$now" ] || { echo '?'; return 0; }
    awk -v r="$ep" -v n="$now" 'BEGIN { printf "%.6f\n", (r - n) / 3600 }'
}

_usage_left_reverse() {
    # read-sink-ok: the caller's own cadence ledger, parsed as JSON rows; no line is passed on
    if command -v tac >/dev/null 2>&1; then tac "$1"; else tail -r "$1"; fi
}

login_samples() {
    [ -r "$1" ] || return 0
    _usage_left_reverse "$1" 2>/dev/null | jq -Rrn --arg a "$2" --argjson since "$3" \
        --argjson max "${CADENCE_USAGE_MAX_AGE:-600}" --arg extra "${4:-}" '
        def num: if type == "string" and test("\\A[0-9]+([.][0-9]+)?\\z") then . else null end;
        label $out | inputs | fromjson? | objects
        | (.ts | try fromdateiso8601 catch null) as $t | select($t != null)
        | if $t < $since then break $out else . end
        | select(.account == $a) | . as $r
        | (.seven_day | num) as $sd | (.age | num) as $age
        | select($sd != null and $age != null and ($age | tonumber) <= $max)
        | ($t - ($age | tonumber)) as $d | select($d >= $since)
        | [$d, $sd] + [ ($extra | split(",")[]) as $k
            | ($r[$k] // "" | tostring | gsub("[^0-9TZ:.-]"; "")) | if . == "" then "-" else . end ]
        | map(tostring) | join(" ")' 2>/dev/null
}
