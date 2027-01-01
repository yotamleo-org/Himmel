#!/usr/bin/env bash
set -uo pipefail

root=$(git rev-parse --show-toplevel) || exit 2
cd "$root" || exit 2
baseline=scripts/lint/ruff-baseline.tsv

range=""
touched=""
if [ "${1:-}" = --changed ]; then
    range=${2:-}
    [ -n "$range" ] || { echo "check-ruff: --changed needs a git range" >&2; exit 2; }
    touched=$(git -c core.quotePath=false diff --name-only --diff-filter=ACMR "$range" --) || {
        echo "check-ruff: cannot diff $range" >&2
        exit 2
    }
fi

json=$(git ls-files -z -- '*.py' '*.pyi' |
    xargs -0 "${RUFF_BIN:-ruff}" check --config scripts/lint/ruff.toml --no-cache --exit-zero --output-format=json) || {
    echo "check-ruff: ruff did not run" >&2
    exit 2
}
# shellcheck disable=SC2016
now=$(printf '%s' "$json" | jq -r --arg root "$root/" \
    '.[] | [(.filename | ltrimstr($root)), (.code // "syntax")] | @tsv') || {
    echo "check-ruff: ruff's output was not read" >&2
    exit 2
}
now=$(printf '%s\n' "$now" | awk -F'\t' -v OFS='\t' 'NF == 2 { n[$1 OFS $2]++ } END { for (k in n) print k, n[k] }' | LC_ALL=C sort) || {
    echo "check-ruff: the findings were not counted" >&2
    exit 2
}

if [ "${1:-}" = --write-baseline ]; then
    [ -n "$now" ] || [ ! -s "$baseline" ] || { echo "check-ruff: nothing found, the baseline is not emptied: delete $baseline first" >&2; exit 2; }
    { printf '%s' "${now:+$now$'\n'}" > "$baseline.new" && mv "$baseline.new" "$baseline"; } || {
        rm -f "$baseline.new"
        echo "check-ruff: the baseline was not written" >&2
        exit 2
    }
    exit 0
fi

[ -f "$baseline" ] || { echo "check-ruff: $baseline is missing" >&2; exit 2; }
grown=""
if [ -n "$range" ] && git cat-file -e "${range%%..*}:$baseline" 2>/dev/null; then
    grown=$(git show "${range%%..*}:$baseline" | awk -F'\t' '
        FILENAME == "-" { was[$2] += $3; next }
        { is[$2] += $3 }
        END { for (rule in is) if (is[rule] > was[rule] + 0) printf "GROWN %s: %d listed, %d before: the list only shrinks, fix the finding\n", rule, is[rule], was[rule] }' - "$baseline") || {
        echo "check-ruff: the baseline was not compared with $range" >&2
        exit 2
    }
fi
printf '%s\n' "$now" | SCOPED="$range" TOUCHED="$touched" awk -F'\t' -v refresh='refresh with: bash scripts/lint/check-ruff.sh --write-baseline' '
    BEGIN { n = split(ENVIRON["TOUCHED"], list, "\n"); for (i = 1; i <= n; i++) changed[list[i]] = 1 }
    function judged(file) { return ENVIRON["SCOPED"] == "" || (file in changed) }
    FILENAME != "-" {
        if (NF != 3 || $3 !~ /^[1-9][0-9]*$/ || ($1 FS $2) in base) { printf "BAD  baseline line %d\n", FNR; broken = 1 }
        base[$1 FS $2] = $3
        next
    }
    NF == 3 && judged($1) {
        seen[$1 FS $2] = 1
        if ($3 + 0 > base[$1 FS $2] + 0) { printf "NEW  %s %s: %d found, %d listed\n", $1, $2, $3, base[$1 FS $2]; bad = 1 }
        else if ($3 + 0 < base[$1 FS $2] + 0) { printf "WARN stale %s %s: %d found, %d listed: %s\n", $1, $2, $3, base[$1 FS $2], refresh }
    }
    END {
        if (broken) exit 2
        for (k in base) if (!(k in seen)) { split(k, p, FS); if (judged(p[1])) printf "WARN stale %s %s: none found: %s\n", p[1], p[2], refresh }
        exit bad
    }' "$baseline" -
rc=$?
if [ -n "$grown" ]; then
    printf '%s\n' "$grown"
    [ "$rc" -ne 0 ] || rc=1
fi
[ "$rc" -eq 0 ] && echo "check-ruff: nothing above the baseline"
exit "$rc"
