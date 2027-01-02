#!/usr/bin/env bash
set -uo pipefail
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi

root=$(git rev-parse --show-toplevel) || exit 2
cd "$root" || exit 2
baseline=scripts/lint/ruff-baseline.tsv
here=$(cd "$(dirname "$0")" && pwd -P) || exit 2

from=""
if [ "${1:-}" = --base ]; then
    from=${2:-}
    [ -n "$from" ] || { echo "check-ruff: --base needs a commit" >&2; exit 2; }
    git rev-parse -q --verify "$from^{commit}" > /dev/null || { echo "check-ruff: cannot read $from" >&2; exit 2; }
fi

command -v "${RUFF_BIN:-ruff}" > /dev/null || {
    pin=.github/ci-image/requirements-ruff.txt
    echo "check-ruff: ruff is missing; install the pinned version: uv tool install $(grep -oE '^ruff==[0-9.]+' "$pin") (the pin is in $pin)" >&2
    exit 2
}
json=$(git ls-files -z -- '*.py' '*.pyi' |
    xargs -0 "${RUFF_BIN:-ruff}" check --config "$here/ruff.toml" --no-cache --exit-zero --output-format=json) || {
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
if [ -n "$from" ] && git cat-file -e "$from:$baseline" 2>/dev/null; then
    moved=$(git -c core.quotePath=false diff --name-status -M --diff-filter=R "$from" HEAD --) || {
        echo "check-ruff: cannot compare with $from" >&2
        exit 2
    }
    grown=$(git show "$from:$baseline" | MOVED="$moved" awk -F'\t' '
        BEGIN { n = split(ENVIRON["MOVED"], list, "\n"); for (i = 1; i <= n; i++) if (split(list[i], p, FS) == 3) now[p[2]] = p[3] }
        FILENAME == "-" { was[(($1 in now) ? now[$1] : $1) FS $2] += $3; next }
        $3 + 0 > was[$1 FS $2] + 0 { printf "GROWN %s %s: %d listed, %d before: the list only shrinks, fix the finding\n", $1, $2, $3, was[$1 FS $2] }' - "$baseline") || {
        echo "check-ruff: the baseline was not compared with $from" >&2
        exit 2
    }
fi
printf '%s\n' "$now" | awk -F'\t' -v refresh='refresh with: bash scripts/lint/check-ruff.sh --write-baseline' '
    FILENAME != "-" {
        if (NF != 3 || $3 !~ /^[1-9][0-9]*$/ || ($1 FS $2) in base) { printf "BAD  baseline line %d\n", FNR; broken = 1 }
        base[$1 FS $2] = $3
        next
    }
    NF == 3 {
        seen[$1 FS $2] = 1
        if ($3 + 0 > base[$1 FS $2] + 0) { printf "NEW  %s %s: %d found, %d listed\n", $1, $2, $3, base[$1 FS $2]; bad = 1 }
        else if ($3 + 0 < base[$1 FS $2] + 0) { printf "WARN stale %s %s: %d found, %d listed: %s\n", $1, $2, $3, base[$1 FS $2], refresh }
    }
    END {
        if (broken) exit 2
        for (k in base) if (!(k in seen)) { split(k, p, FS); printf "WARN stale %s %s: none found: %s\n", p[1], p[2], refresh }
        exit bad
    }' "$baseline" -
rc=$?
if [ -n "$grown" ]; then
    printf '%s\n' "$grown"
    [ "$rc" -ne 0 ] || rc=1
fi
[ "$rc" -eq 0 ] && echo "check-ruff: nothing above the baseline"
exit "$rc"
