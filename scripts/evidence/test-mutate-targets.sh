#!/usr/bin/env bash
# Promise: every declared mutation selects a non-structural line and leaves parseable source.
# Layer: static replay over the current tree. PR eligibility and driver outcomes require record.sh.
# Nearest test: test-record.sh checks apply_mutant on synthetic base/head pairs.
set -uo pipefail

cd "$(dirname "$0")/../.." || exit 1
. scripts/lib/prim.sh || exit 1
scratch=$(tmpdir) || exit 1
trap 'rm -rf "$scratch"' EXIT

check_target() {
    local path=${1%:*} line=${1##*:} body mutant
    [[ $1 =~ ^[A-Za-z0-9_./-]+:[1-9][0-9]*$ && $path != /* && /$path/ != */../* ]] || return 1
    path="./$path"
    [[ -f $path && ! -L $path ]] || return 1
    body=$(sed -n "${line}p" "$path") || return 1
    body="${body//[[:space:]]/}"
    case "$path" in
        *.sh|*.py) body="${body%%#*}" ;;
        *.tsv) [[ $body != \#* ]] || return 1 ;;
        *.json) case "$body" in '['|']'|'},'|'],') return 1 ;; esac ;;
    esac
    case "$body" in
        ''|'fi'|'done'|'esac'|'then'|'else'|'else:'|'finally:'|'except:'|'do'|'{'|'}'|'('|')'|';;') return 1 ;;
    esac
    mutant="$scratch/mutant.${path##*.}"
    awk -v n="$line" 'NR == n { $0 = "" } { print }' "$path" > "$mutant" || return 1
    case "$path" in
        *.sh) bash -n "$mutant" ;;
        *.py) python3 -I -m py_compile "$mutant" ;;
        *.mjs|*.js|*.cjs) node --check "$mutant" ;;
        *.ts|*.tsx|*.jsx) bun build --no-bundle "$mutant" >/dev/null ;;
        *.json) python3 -I -c 'import json, sys; json.load(sys.stdin, parse_constant=sys.exit)' < "$mutant" ;;
        *.css|*.html|*.tsv) true ;;
        *) return 1 ;;
    esac
}

total=0
failed=0
for driver in scripts/evidence/drivers/*/*.sh; do
    header=$(awk '!/^#/ { past = 1 } /^# mutate:/ { if (past || seen++) print "header-invalid"; sub(/^# mutate:[ \t]*/, ""); sub(/[ \t\r]+$/, ""); print }' "$driver") || exit 1
    [[ -n $header ]] || continue
    total=$((total + 1))
    if [[ $header == *$'\n'* ]] || ! check_target "$header"; then
        echo "FAIL $driver -> $header" >&2
        failed=$((failed + 1))
    fi
done
echo "Mutation targets: $((total - failed))/$total passed, $failed failed"
[[ $total -gt 0 && $failed -eq 0 ]]
