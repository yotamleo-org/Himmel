#!/usr/bin/env bash
# Splits the picked tests of a pull request over runners, sized by plan-shards.sh.
# Usage: pick-parts.sh <picked list> <number of changed files>, from the top of a checkout
# Prints for GITHUB_OUTPUT: picked= (JSON list without Go), parts= (JSON list: "<k>/<n>" for shell tests, "others" for the rest),
# go= (picked Go modules), go_here= (those of them whose own workflow GitHub may not start). Exit 1: a picked module has no workflow of its own.
set -uo pipefail
[ "$#" = 2 ] || { echo "usage: pick-parts.sh <picked list> <number of changed files>" >&2; exit 2; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 2
# https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#git-diff-comparisons
path_filter_reads=3000

list=$(mktemp -t pick-parts.XXXXXX) || exit 2
trap 'rm -f "$list"' EXIT
grep '\.sh$' "$1" > "$list"
shards="" shard_total=1
if [ -s "$list" ]; then
    plan=$(bash "$here/plan-shards.sh" "${CI_MAX_SHARDS:-32}" . -- --only-list "$list") || exit 1
    shards=$(sed -n 's/^shards=\[\(.*\)\]$/\1/p' <<< "$plan" | tr ',' ' ')
    shard_total=$(sed -n 's/^shard_total=//p' <<< "$plan")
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

printf 'picked=%s\n' "$(grep -v '^go:' "$1" | jq -Rnc '[inputs]')"
printf 'parts=%s\n' "$(printf '%s\n' ${parts[@]+"${parts[@]}"} | jq -Rnc '[inputs | select(. != "")]')"
printf 'go=%s\ngo_here=%s\n' "${go% }" "${go_here% }"
