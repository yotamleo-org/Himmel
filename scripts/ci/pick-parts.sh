#!/usr/bin/env bash
# Splits the picked tests of a pull request over runners, sized by plan-shards.sh.
# Usage, from the top of a checkout: pick-parts.sh <picked list> <number of changed files>; pick-parts.sh --all-run-here <list of shell tests> (exit 1 when the runner leaves one out on this machine)
# Prints for GITHUB_OUTPUT: picked= and parts= (JSON; "<k>/<n>" for shell tests, "others" for the rest), go= (picked modules), go_here= (those GitHub may start no workflow for).
set -uo pipefail
[ "$#" = 2 ] || { echo "usage: pick-parts.sh <picked list> <number of changed files> | --all-run-here <list>" >&2; exit 2; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 2
if [ "$1" = --all-run-here ]; then
    runs=$(bash "$here/run-shell-tests.sh" --list --only-list "$2" . | sed -n 's/^\[RUN \] //p')
    left=$(grep -vxF "${runs:-none}" "$2")
    [ -z "$left" ] || { printf 'red: picked, but the runner leaves it out on this machine: %s\n' "$left" >&2; exit 1; }
    exit 0
fi
# https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#git-diff-comparisons
path_filter_reads=3000

tmp=$(mktemp -d -t pick-parts.XXXXXX) || exit 2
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
' "$here/suite-reasons.tsv" "$([ -s "$tmp/plan" ] && echo "$tmp/plan" || echo /dev/null)" "$tmp/shell" > "$list"
shards="" shard_total=1
if [ -s "$list" ]; then
    plan=$(bash "$here/plan-shards.sh" "${CI_MAX_SHARDS:-32}" . -- --only-list "$list") || exit 1
    shards=$(sed -n 's/^shards=\[\(.*\)\]$/\1/p' <<< "$plan" | tr ',' ' ')
    shard_total=$(sed -n 's/^shard_total=//p' <<< "$plan")
    [ -n "$shards" ] || shards=1
fi
parts=()
for k in $shards; do parts+=("$k/$shard_total"); done
if grep -qvE '\.sh$|^go:' "$1"; then parts+=(others); fi

go=$(sed -n 's/^go://p' "$1" | tr '\n' ' ')
for module in $go; do
    grep -qxF "      - '$module/**'" ".github/workflows/$module.yml" || { echo "pick-parts: no workflow runs the Go tests of $module" >&2; exit 1; }
done
go_here=""
if [ "$2" -gt "$path_filter_reads" ]; then go_here=$go; fi

printf 'picked=%s\n' "$( { cat "$list"; grep -vE '\.sh$|^go:' "$1"; } | jq -Rnc '[inputs]')"
printf 'parts=%s\n' "$(printf '%s\n' ${parts[@]+"${parts[@]}"} | jq -Rnc '[inputs | select(. != "")]')"
printf 'go=%s\ngo_here=%s\n' "${go% }" "${go_here% }"
