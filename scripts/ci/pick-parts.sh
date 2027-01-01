#!/usr/bin/env bash
# Splits the picked tests of a pull request over runners, sized by plan-shards.sh.
set -uo pipefail
case "$#:${1:-}" in
    2:--all-run-here | 3:--others | 1:[!-]*) ;;
    *) echo "usage: pick-parts.sh <picked list> | --all-run-here <list> | --others <k>/<n> <picked list>" >&2; exit 2 ;;
esac
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 2
if [ "$1" = --all-run-here ]; then
    runs=$(bash "$here/run-shell-tests.sh" --list --only-list "$2" . | sed -n 's/^\[RUN \] //p')
    left=$(grep -vxF "${runs:-none}" "$2")
    [ -z "$left" ] || { printf 'red: picked, but the runner leaves it out on this machine: %s\n' "$left" >&2; exit 1; }
    exit 0
fi
other_parts() {
    python3 -I - "$here/other-durations.tsv" "$@" <<'PY'
import os
import sys
from pathlib import Path

table, picked, *part = sys.argv[1:]
rows = (row.split("\t") for row in Path(table).read_text().splitlines())
seconds = {name: int(value) for name, value in rows}
entries = [(seconds.get(t, 10), t) for t in Path(picked).read_text().splitlines()
           if t and not t.endswith(".sh") and not t.startswith("go:")]
entries.sort(key=lambda item: item[0], reverse=True)

def split(n):
    loads = [0] * n
    groups = [[] for _ in loads]
    for duration, entry in entries:
        i = loads.index(min(loads))
        groups[i].append(entry)
        loads[i] += duration
    return groups, max(loads)

if part:
    k, n = map(int, part[0].split("/"))
    if not 1 <= k <= n <= len(entries):
        sys.exit("pick-parts: invalid or empty part " + part[0])
    groups, _ = split(n)
    for entry in groups[k - 1]:
        print(entry)
elif entries:
    cap = int(os.environ.get("CI_MAX_SHARDS") or 32)
    if cap < 1:
        sys.exit("pick-parts: CI_MAX_SHARDS must be positive")
    target = max(120, entries[0][0])
    for n in range(1, min(cap, len(entries)) + 1):
        _, longest = split(n)
        if longest <= target:
            break
    print(n)
else:
    print(0)
PY
}
if [ "$1" = --others ]; then
    other_parts "$3" "$2"
    exit $?
fi
# shellcheck source=../lib/prim.sh
. "$here/../lib/prim.sh" || exit 2
tmp=$(tmpdir) || exit 2
trap 'rm -rf "$tmp"' EXIT
list=$tmp/list
grep '\.sh$' "$1" > "$tmp/shell"
if [ -s "$tmp/shell" ]; then
    bash "$here/run-shell-tests.sh" --list --only-list "$tmp/shell" . > "$tmp/plan" 2> /dev/null || { echo "pick-parts: the runner cannot list the picked tests" >&2; exit 1; }
fi
awk -F '\t' '
    FILENAME == ARGV[1] { if ($1 == "skip") decided[$2] = $3; next }
    FILENAME == ARGV[2] {
        if (sub(/^\[SKIP\] /, "") && (cut = index($0, " — "))) {
            suite = substr($0, 1, cut - 1); why = substr($0, cut + length(" — "))
            if ((suite in decided && why == decided[suite]) || why ~ /^tier: daily /) left_out_by_decision[suite] = why
        }
        next
    }
    $0 in left_out_by_decision { print "not run here: " $0 " (" left_out_by_decision[$0] ")" > "/dev/stderr"; next }
    { print }
' "$here/suite-reasons.tsv" "$([ -s "$tmp/plan" ] && echo "$tmp/plan" || echo /dev/null)" "$tmp/shell" > "$list" || { echo "pick-parts: the table of skipped suites cannot be read" >&2; exit 1; }
shards="" shard_total=1
if [ -s "$list" ]; then
    plan=$(bash "$here/plan-shards.sh" "${CI_MAX_SHARDS:-32}" . -- --only-list "$list") || exit 1
    shard_total=$(sed -n 's/^shard_total=//p' <<< "$plan")
    shards=$(seq 1 "$shard_total")
fi
parts=()
for k in $shards; do parts+=("$k/$shard_total"); done
while IFS= read -r entry || [ -n "$entry" ]; do
    case "$entry" in
        '' | *.sh | go:*) continue ;;
        *.py)
            why=$(awk -F '\t' -v path="$entry" '$1 == "skip" && $2 == path { print $3; exit }' "$here/suite-reasons.tsv") || exit 1
            if [ -n "$why" ]; then
                echo "not run here: $entry ($why)" >&2
                continue
            fi
            wrapper=${entry%.py}.sh
            name=${entry##*/}
            if [ -s "$tmp/plan" ] && grep -qxF "[RUN ] $wrapper" "$tmp/plan" && grep -qE "^[^#]*${name//./[.]}" "$wrapper"; then
                echo "covered by $wrapper: $entry" >&2
                continue
            fi ;;
    esac
    printf '%s\n' "$entry"
done < "$1" > "$tmp/others" || exit 1
count=$(other_parts "$tmp/others") || exit 1
for ((k=1; k<=count; k++)); do parts+=("others $k/$count"); done

go=$(sed -n 's/^go://p' "$1" | tr '\n' ' ')

printf 'picked=%s\n' "$(cat "$list" "$tmp/others" | jq -Rnc '[inputs]')"
printf 'parts=%s\n' "$(printf '%s\n' ${parts[@]+"${parts[@]}"} | jq -Rnc '[inputs | select(. != "")]')"
printf 'go=%s\n' "${go% }"
