#!/usr/bin/env bash
set -uo pipefail

root=$(git rev-parse --show-toplevel) || exit 2
cd "$root" || exit 2
baseline=scripts/lint/ruff-baseline.tsv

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
    { printf '%s' "${now:+$now$'\n'}" > "$baseline.new" && mv "$baseline.new" "$baseline"; } || {
        rm -f "$baseline.new"
        echo "check-ruff: the baseline was not written" >&2
        exit 2
    }
    exit 0
fi

[ -f "$baseline" ] || { echo "check-ruff: $baseline is missing" >&2; exit 2; }
printf '%s\n' "$now" | awk -F'\t' '
    FILENAME != "-" {
        if (NF != 3 || $3 !~ /^[1-9][0-9]*$/ || ($1 FS $2) in base) { printf "BAD  baseline line %d\n", FNR; broken = 1 }
        base[$1 FS $2] = $3
        next
    }
    NF == 3 {
        seen[$1 FS $2] = 1
        if ($3 + 0 > base[$1 FS $2] + 0) { printf "NEW  %s %s: %d found, %d listed\n", $1, $2, $3, base[$1 FS $2]; bad = 1 }
        else if ($3 + 0 < base[$1 FS $2] + 0) { printf "STALE %s %s: %d found, %d listed: lower the line\n", $1, $2, $3, base[$1 FS $2]; bad = 1 }
    }
    END {
        if (broken) exit 2
        for (k in base) if (!(k in seen)) { split(k, p, FS); printf "STALE %s %s: none found: remove the line\n", p[1], p[2]; bad = 1 }
        exit bad
    }' "$baseline" -
rc=$?
[ "$rc" -eq 0 ] && echo "check-ruff: nothing above the baseline"
exit "$rc"
