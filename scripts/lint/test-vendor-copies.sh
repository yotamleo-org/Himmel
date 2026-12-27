#!/usr/bin/env bash
# Promise: a file that the comment gate leaves out as a byte-identical copy equals its source, or this suite fails and names it.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SELF_DIR/../.." && pwd)"
LIST="$SELF_DIR/ticket-ref-allow.tsv"
# shellcheck source=../lib/prim.sh
. "$SELF_DIR/../lib/prim.sh"
T="$(tmpdir)" || { echo "FAIL: tmpdir failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

copy_rows() {
    awk -F'\t' '$1 == "vendor" && sub(/^byte-identical copy of /, "", $4) {
        path = $2
        anchored = sub(/^\^/, "", path) + sub(/\$$/, "", path)
        literal = path
        gsub(/\\\./, "", literal)
        gsub(/\\\./, ".", path)
        if (anchored != 2 || literal !~ /^[A-Za-z0-9_\/-]+$/) path = "NOT-ONE-PATH:" $2
        print path "\t" $4
    }' "$1"
}

check_copies() {
    local root="$1" list="$2" copy source rc=0
    while IFS=$'\t' read -r copy source; do
        case "$copy" in NOT-ONE-PATH:*) echo "$copy: the row must name exactly one path"; rc=1; continue ;; esac
        if [ ! -f "$root/$source" ]; then
            echo "$copy: its source $source does not exist"; rc=1
        elif [ ! -e "$root/$copy" ] && [ ! -L "$root/$copy" ]; then
            echo "$copy: not there yet"
        elif cmp -s "$root/$source" "$root/$copy" 2>/dev/null; then
            echo "$copy: same as $source"
        else
            echo "$copy: differs from $source"; rc=1
        fi
    done < <(copy_rows "$list")
    return "$rc"
}

if out="$(check_copies "$ROOT" "$LIST")"; then
    pass "every exempt copy in the repository equals its source"
else
    fail "an exempt copy in the repository is not a true copy"
fi
printf '%s\n' "$out"
for name in codex-hook-adapter.sh record-hook-integrity.sh hook-integrity-lock.sh; do
    case "$out" in
        *"marketplace/plugins/himmel-ops/hooks/$name: "*) pass "$name is checked" ;;
        *) fail "$name is not checked" ;;
    esac
done

expect() {
    local want="$1" words="$2" label="$3" got rc=0
    got="$(check_copies "$T/r" "$T/list")" || rc=$?
    case "$rc:$got" in
        "$want:"*"$words"*) pass "$label" ;;
        *) fail "$label (exit $rc: $got)" ;;
    esac
}

COPY=plug/hooks/a-b.sh
mkdir -p "$T/r/src" "$T/r/plug/hooks"
printf 'echo one\n' > "$T/r/src/a-b.sh"
printf 'vendor\t^plug/hooks/a-b\\.sh$\t\tbyte-identical copy of src/a-b.sh\n' > "$T/list"
expect 0 "$COPY: not there yet" "a copy that does not exist yet passes"
cp "$T/r/src/a-b.sh" "$T/r/$COPY"
expect 0 "$COPY: same as src/a-b.sh" "a true copy passes"
printf 'echo onE\n' > "$T/r/$COPY"
expect 1 "$COPY: differs from src/a-b.sh" "one changed byte in the copy fails and names the file"
rm "$T/r/$COPY"
ln -s nowhere "$T/r/$COPY"
expect 1 "$COPY: differs from src/a-b.sh" "a link that leads nowhere fails"
rm "$T/r/src/a-b.sh"
expect 1 "its source src/a-b.sh does not exist" "a copy without its source fails"
printf 'vendor\t^plug/hooks/\t\tbyte-identical copy of src/a-b.sh\n' > "$T/list"
expect 1 "must name exactly one path" "a row for a whole folder fails"
printf 'vendor\t^plug/hooks/a-b.sh$\t\tbyte-identical copy of src/a-b.sh\n' > "$T/list"
expect 1 "must name exactly one path" "a row with an unescaped dot, which fits other names too, fails"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
