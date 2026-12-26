#!/usr/bin/env bash
# evidence: the Boat pool suite runs as three suites — each of the five groups of 100 dollar plan rows is asked for by exactly one of the two new suite files, and the suite without a part asks for none of them.
# verify: fix
# mutate: scripts/vm/boat/test-boat-pool.sh::paid100-b)
# not-shown: the time of each suite on a CI shard, which the pull request's CI run measures (https://github.com/yotamleo-org/Himmel), and a run of the suites themselves
set -u

dir="scripts/vm/boat"
main="$dir/test-boat-pool.sh"
[ -f "$main" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

bad="" asked=""
for part in a b; do
    file="$dir/test-boat-pool-paid100-$part.sh"
    if grep -qxF "exec bash \"\$(dirname \"\$0\")/test-boat-pool.sh\" paid100-$part" "$file" 2>/dev/null; then
        groups="$(sed -n "s/^    paid100-$part) groups=\"\(.*\)\" ;;\$/\1/p" "$main")"
        echo "${file##*/}: asks for: ${groups:-nothing}"
        asked="$asked $groups"
    else
        echo "${file##*/}: absent or does not ask for its part"
        bad="$bad part-$part"
    fi
done
grep -qxF '    "") groups="" ;;' "$main" || { echo "without a part: not free of the groups"; bad="$bad no-part"; }

defined="$(sed -nE 's/^paid100_(yeses|answers|limits|day|waits)\(\) \{$/\1/p' "$main" | sort | xargs)"
asked="$(tr ' ' '\n' <<<"$asked" | sort | xargs)"
echo "groups in the suite: $defined; asked for: ${asked:-none}"
[ "$(wc -w <<<"$defined")" -eq 5 ] && [ "$asked" = "$defined" ] || bad="$bad groups"

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
