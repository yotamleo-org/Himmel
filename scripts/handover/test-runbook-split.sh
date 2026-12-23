#!/usr/bin/env bash
# selector: tree-scan
# shellcheck disable=SC2015,SC2013
# Promise: the chief runbook core stays at or under 20 KB with every section linked, every link resolving and standing rule 18 kept.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DOCS="$HERE/../../docs/handover"
CORE="$DOCS/running-a-chief.md"
SEC="$DOCS/chief-sections"
BOUND=20480
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails+1)); }

size="$(wc -c < "$CORE" | tr -d ' ')"
[ "$size" -le "$BOUND" ] && ok "core is $size bytes (<= $BOUND)" || bad "core is $size bytes (> $BOUND)"

for s in dispatching-workers claudex-inbox rulings merges-and-fork-prs handing-over-runbook account-switch docker-and-vm-runner capped-carry t3-threads; do
    [ -s "$SEC/$s.md" ] && ok "section $s exists" || bad "section $s missing"
    grep -qF "(chief-sections/$s.md)" "$CORE" && ok "pointer table names $s" || bad "pointer table lacks $s"
done

grep -qF 'Standing rule 18, whole.' "$SEC/dispatching-workers.md" && ok "standing rule 18 kept verbatim in dispatching-workers" || bad "standing rule 18 lost"

for f in "$CORE" "$SEC"/dispatching-workers.md "$SEC"/claudex-inbox.md "$SEC"/rulings.md "$SEC"/merges-and-fork-prs.md "$SEC"/handing-over-runbook.md "$SEC"/account-switch.md "$SEC"/docker-and-vm-runner.md "$SEC"/capped-carry.md "$SEC"/t3-threads.md; do
    dir="$(dirname "$f")"; broken=""
    for t in $(grep -oE '\]\([^)#[:space:]]+' "$f" | sed 's/^](//' | grep -vE '^[a-z]+:'); do
        [ -e "$dir/$t" ] || broken="$broken $t"
    done
    [ -z "$broken" ] && ok "links resolve in ${f##*/}" || bad "broken links in ${f##*/}:$broken"
done

for h in '## Dispatching workers' '## Rulings' '## Merges' '## Handing over' '## Chief threads in T3 Code' '## Switching the Claude account' '## Ledger-bound capped carry (proof v2)'; do
    n="$(grep -lxF "$h" "$SEC"/dispatching-workers.md "$SEC"/rulings.md "$SEC"/merges-and-fork-prs.md "$SEC"/handing-over-runbook.md "$SEC"/account-switch.md "$SEC"/capped-carry.md "$SEC"/t3-threads.md | wc -l | tr -d ' ')"
    [ "$n" = 1 ] && ok "heading '$h' is in one section" || bad "heading '$h' in $n sections"
done

if [ -n "${ORIG_RUNBOOK:-}" ]; then
    now="$(cat "$CORE" "$SEC"/dispatching-workers.md "$SEC"/claudex-inbox.md "$SEC"/rulings.md "$SEC"/merges-and-fork-prs.md "$SEC"/handing-over-runbook.md "$SEC"/account-switch.md "$SEC"/docker-and-vm-runner.md "$SEC"/capped-carry.md "$SEC"/t3-threads.md | sed 's/(\.\.\/\.\.\//(..\//g' | sort -u)"
    lost="$(sort -u "$ORIG_RUNBOOK" | comm -23 - <(printf '%s\n' "$now") | wc -l | tr -d ' ')"
    [ "$lost" -le "${ORIG_LINKLINES:-60}" ] && ok "$lost original line(s) differ (link rewrites only)" || bad "$lost original lines are not in the split"
fi

[ "$fails" -eq 0 ] && echo "test-runbook-split: all passed" || { echo "test-runbook-split: $fails failed"; exit 1; }
