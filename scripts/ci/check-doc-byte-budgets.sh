#!/usr/bin/env bash
# Usage: check-doc-byte-budgets.sh [--values | <repo-relative path>...]
#   no argument: every row; with paths: those rows only.
# Exit: 0 all within budget · 1 any over · 2 any row cannot be measured (missing, a link, a link in its directory, no such row, no soft file); 2 wins over 1.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-doc-byte-budgets.sh: the doc pages listed in limits/soft.tsv stay within their byte budgets.
Usage: check-doc-byte-budgets.sh [--values | <repo-relative path>...]
No argument: every row. Paths: those rows only. --values: print <path><TAB><bytes> per live row, check no limit.
Exit: 0 all within budget, 1 any over, 2 a row cannot be measured (missing, a link, a link in its
directory, no such row, no soft file); 2 wins over 1.
EOF
  exit 2 ;;
esac

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)" || { echo "doc-byte-budgets: cannot resolve the repo root" >&2; exit 2; }

SOFT="$ROOT/limits/soft.tsv"
[ -f "$SOFT" ] || { echo "doc-byte-budgets: no limits/soft.tsv under the repo root, not measured"; exit 2; }
LIVE_DOCS="$(LC_ALL=C awk -F'\t' '$1 !~ /^#/ && $4 ~ /^doc:/ && $2 != "-" { print substr($4, 5) " " $2 " " $1 }' "$SOFT")" \
    || { echo "doc-byte-budgets: cannot read limits/soft.tsv"; exit 2; }

worst=0
note() { if [ "$1" -gt "$worst" ]; then worst="$1"; fi; }

missing() {
    echo "doc-byte-budgets: $1 is gone. If the page was removed on purpose, retire row $2 in limits/soft.tsv: set its limit to - and write why in its reason column."
}

measure() {
    local path="$1" id="$2" file="$ROOT/$1" dir
    if [ -L "$file" ]; then
        echo "doc-byte-budgets: $path is a symlink, not measured"; return 2
    fi
    if [ ! -f "$file" ]; then
        echo "doc-byte-budgets: $path is missing or not a regular file, not measured"
        missing "$path" "$id"
        return 2
    fi
    dir="$(CDPATH='' cd -- "$(dirname -- "$file")" && pwd -P)"
    if [ "$dir" != "$ROOT/$(dirname -- "$path")" ]; then
        echo "doc-byte-budgets: $path sits under a symlinked directory, not measured"; return 2
    fi
    n="$(wc -c < "$file")"; n=${n//[!0-9]/}
    return 0
}

check_row() {
    local path="$1" max="$2" id="$3" rc=0
    measure "$path" "$id" || rc=$?
    if [ "$rc" -ne 0 ]; then return "$rc"; fi
    if [ "$n" -le "$max" ]; then
        echo "doc-byte-budgets: ok $path $n <= $max"; return 0
    fi
    echo "doc-byte-budgets: $path is $n bytes, over its ${max}-byte budget (+$((n - max)))"; return 1
}

row_of() {
    local p m i
    while read -r p m i; do
        if [ "$p" = "$1" ]; then echo "$m $i"; return 0; fi
    done <<< "$LIVE_DOCS"
}

if [ "${1:-}" = "--values" ]; then
    while read -r p m i; do
        [ -n "$p" ] || continue
        rc=0; measure "$p" "$i" || rc=$?
        if [ "$rc" -eq 0 ]; then printf '%s\t%s\n' "$p" "$n"; fi
        note "$rc"
    done <<< "$LIVE_DOCS"
elif [ "$#" -eq 0 ]; then
    while read -r p m i; do
        [ -n "$p" ] || continue
        rc=0; check_row "$p" "$m" "$i" || rc=$?
        note "$rc"
    done <<< "$LIVE_DOCS"
else
    for arg in "$@"; do
        found="$(row_of "$arg")"
        if [ -z "$found" ]; then
            echo "doc-byte-budgets: $arg has no budget row, not measured"; note 2; continue
        fi
        read -r m i <<< "$found"
        rc=0; check_row "$arg" "$m" "$i" || rc=$?
        note "$rc"
    done
fi

exit "$worst"
