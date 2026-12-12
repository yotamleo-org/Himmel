#!/usr/bin/env bash
# evidence: the T3 slot census gives delegated children and a double binding one row each, keeps a running thread held under a stale WRAPPED, and binds encoded thread ids.
# not-shown: the live T3 host, which has no census flags yet (a stub CLI answers the thread list; on the live host the census reads unreadable no-census)
# not-shown: the bank preflight's FLEET line, tick.sh, and macOS
set -u

. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: no prim.sh"; exit 1; }
W="$(tmpdir)" || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$W"' EXIT
H="$W/himmel"; B="$W/state/himmel"
mkdir -p "$W/home" "$H" "$B"
cp -R scripts "$H/"
git -C "$H" init -q

child="thread:delegated-task:command%3Amcp%3A$(printf 'a%.0s' $(seq 1 100))"
printf '[%s,%s,%s,%s]\n' \
    '{"threadId":"th-twice","title":"DEMO-1 build","status":"running","latestRunId":"r1"}' \
    '{"threadId":"th-wrapped","title":"DEMO-2 build","status":"running","latestRunId":"r2"}' \
    "{\"threadId\":\"$child\",\"title\":\"delegated helper\",\"status\":\"running\",\"latestRunId\":\"r3\",\"relationshipToParent\":\"subagent\"}" \
    '{"threadId":"th-unbound","title":"delegated, never bound","status":"running","latestRunId":"r4","relationshipToParent":"subagent"}' >"$W/list.json"
printf '#!/bin/sh\ncat "%s"\n' "$W/list.json" >"$W/t3"
chmod +x "$W/t3"

: >"$B/DEMO-1-a.md"; : >"$B/DEMO-1-b.md"; : >"$B/DEMO-3-child.md"
printf -- '- 10:00 WRAPPED done\n' >"$B/DEMO-2-a.md"
row() { printf '{"doc":"%s","label":"%s","lane":"t3","t3_thread":"%s"}' "$B/$1.md" "$1" "$2"; }
printf '{"schema":1,"workers":[%s,%s]}\n' "$(row DEMO-1-a th-twice)" "$(row DEMO-2-a th-wrapped)" >"$B/one.fleet.json"
printf '{"schema":1,"workers":[%s]}\n' "$(row DEMO-1-b th-twice)" >"$B/two.fleet.json"
bash "$H/scripts/handover/chief-kit/fleet-manifest.sh" add "$B/three.fleet.json" "$B/DEMO-3-child.md" --lane t3 >/dev/null 2>&1

echo "fleet-manifest t3 set with a delegated child's encoded thread id (${#child} characters):"
bash "$H/scripts/handover/chief-kit/fleet-manifest.sh" t3 set "$B/three.fleet.json" "$B/DEMO-3-child.md" --thread "$child" >/dev/null 2>&1
bound=$?
echo "   exit $bound"

echo "Four running threads: one bound in two manifests, one with a WRAPPED doc, a bound delegate, an unbound delegate."
echo "thread-slots.sh prints:"
proj=JIRA_PROJECT_
pk="${proj}KEY=DEMO"
out="$(env -i PATH="$PATH" HOME="$W/home" TMPDIR="$W" "$pk" T3_SEND_BIN="$W/t3" \
    bash "$H/scripts/t3/thread-slots.sh" --bucket "$B" 2>&1 </dev/null)"
rc=$?
printf '%s\n' "$out" | awk -F'\t' 'NF >= 4 { print "   " $1 " " substr($4, 1, 24) } NF < 4 { print "   " $0 }'
line="$(printf '%s\n' "$out" | tail -n 1)"
rows="$(printf '%s\n' "$out" | awk -F'\t' 'NF >= 4 { print $1 " " $4 }' | sort)"
want="$(printf '%s\n' "occupied th-twice" "occupied th-wrapped" "occupied $child" "unbound th-unbound" | sort)"

if [ "$bound" = 0 ] && [ "$rc" = 0 ] && [ "$rows" = "$want" ] && [ "$line" = "slots t3=4 pending=0 ciwait=0 held=0 idle=0" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: want the encoded id bound and one slot row per running thread"
exit 1
