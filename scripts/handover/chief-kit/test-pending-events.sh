#!/usr/bin/env bash
# Promise: ask rows suppress lifecycle events and consume READY before becoming workers.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
tmp="$(. "$HERE/../../lib/himmel-tmp.sh" && himmel_tmp_mkdir pending-events-test)" || exit 1
trap 'rm -rf "$tmp"' EXIT

fails=0
check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: expected [$2], got [$3]"
        fails=$((fails + 1))
    fi
}
events() {
    local rc=0
    python3 -I "$HERE/pending-events.py" "$tmp/fleet.json" "$tmp/$1" '' > "$tmp/out" || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "pending-events.py failed (rc=$rc)"
        return "$rc"
    fi
    cut -d ' ' -f1-3 "$tmp/out"
}
fleet() {
    printf '{"workers":[{"label":"N1","doc":"%s"%s}]}\n' "$tmp/doc.md" "${1:-}" > "$tmp/fleet.json"
}

for marker in MERGED WRAPPED; do
    printf '%s\n' '- READY #1 h1' "- $marker #1" > "$tmp/doc.md"
    fleet ',"t3_kind":"ask"'
    out="$(events "$marker")"
    check "ask ending in $marker has no event" '' "$out"
    check "ask ending in $marker advances READY cursor" $'N1\t1' "$(cat "$tmp/$marker.wait.ready")"
    fleet
    check "worker ending in $marker has a cleanup event" "N1 $marker 2" "$(events "worker-$marker")"
done

printf '%s\n' '- READY #1 h1' '- READY #2 h2' > "$tmp/doc.md"
fleet ',"t3_kind":"ask"'
out="$(events transition)"
check 'ask consumes both READY lines' '' "$out"
fleet ',"t3_kind":"task"'
out="$(events transition)"
check 'former ask does not report its old READY lines' '' "$out"
printf '%s\n' '- READY #3 h3' >> "$tmp/doc.md"
check 'former ask reports a new READY' 'N1 READY 3' "$(events transition)"

for marker in MERGED WRAPPED; do
    printf '%s\n' '- READY #1 h1' "- $marker #1" > "$tmp/doc.md"
    printf 'OTHER MERGED 999\n' > "$tmp/ask-to-task-$marker.wait.r0"
    fleet ',"t3_kind":"ask"'
    rc=0; out="$(events "ask-to-task-$marker")" || rc=$?
    check "ask-to-task: ask ending in $marker exits 0" 0 "$rc"
    check "ask-to-task: ask ending in $marker emits nothing" '' "$out"
    check "ask-to-task: existing .wait.r0 ack preserved" '1' "$(grep -cx 'OTHER MERGED 999' "$tmp/ask-to-task-$marker.wait.r0")"
    fleet ',"t3_kind":"task"'
    rc=0; out="$(events "ask-to-task-$marker")" || rc=$?
    check "ask-to-task: former ask exits 0" 0 "$rc"
    check "ask-to-task: former ask does not emit old $marker" '' "$out"
    printf '%s\n' "- $marker #2" >> "$tmp/doc.md"
    check "ask-to-task: former ask emits a new $marker" "N1 $marker 3" "$(events "ask-to-task-$marker")"
done

[ "$fails" -eq 0 ]
