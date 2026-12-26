#!/usr/bin/env bash
# Promise: a driver declares one mutation, or several for class refactor, and every declared mutation selects exactly one non-structural line, named by number or by text, and leaves parseable source.
# Layer: static replay over the current tree, or over the tree named by MUTATE_TARGETS_ROOT. PR eligibility and driver outcomes require record.sh.
# Nearest test: test-record.sh checks apply_mutant on synthetic base/head pairs.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "$0")" && pwd)"
SELF="$HERE/$(basename "$0")"
REPO="$(cd "$HERE/../.." && pwd)"
RESOLVER="$HERE/mutate-resolve.awk"
cd "${MUTATE_TARGETS_ROOT:-$REPO}" || exit 1
. "$REPO/scripts/lib/prim.sh" || exit 1
scratch=$(tmpdir) || exit 1
trap 'rm -rf "$scratch"' EXIT

resolve() { MUT_VALUE="$1" awk -f "$RESOLVER" "$2" 2>&1; }

cut_value() {
    local v=$1 k="" rest
    FORM=invalid TPATH="" TARG=""
    if [[ $v =~ ^(.*)::\+([0-9]+)$ ]]; then
        v=${BASH_REMATCH[1]} k=${BASH_REMATCH[2]}
        [[ $k =~ ^[1-9][0-9]?$ ]] && [[ $k -le 30 ]] || return 1
    fi
    [[ $v =~ ^([A-Za-z0-9_./-]+)(.*)$ ]] || return 1
    TPATH=${BASH_REMATCH[1]} rest=${BASH_REMATCH[2]}
    if [[ $TPATH == /* || /$TPATH/ == */../* ]]; then TPATH=""; return 1; fi
    if [[ $rest == ::* ]]; then
        TARG=${rest#::}
        [[ -n $TARG && $TARG != *$'\t'* ]] || { TPATH=""; return 1; }
        FORM=text
    elif [[ -z $k && $rest =~ ^:([1-9][0-9]*)$ ]]; then
        FORM=line TARG=${BASH_REMATCH[1]}
    else
        TPATH=""
        return 1
    fi
}

WORD=""
check_target() {
    local path line body mutant
    WORD=""
    cut_value "$1" || return 1
    path="./$TPATH"
    [[ -f $path && ! -L $path ]] || return 1
    line=$(resolve "$1" "$path") || { WORD=$line; return 1; }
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

P=0 FAILN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
check() { [[ $2 == "$3" ]] && pass "$1" || bad "$1 (got: $2 | want: $3)"; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) bad "$1 (missing: $3 | in: $2)" ;; esac; }

tree() {
    local name=$1 header=$2 t
    shift 2
    t="$scratch/$name"
    mkdir -p "$t/scripts/evidence/drivers/x" || return 1
    printf '#!/usr/bin/env bash\n# evidence: x\n# verify: fix\n# mutate: %s\n' "$header" > "$t/scripts/evidence/drivers/x/1.sh"
    printf '%s\n' "$@" > "$t/src.sh"
    printf '%s' "$t"
}
run_tree() { MUTATE_TARGETS_ROOT="$1" bash "$SELF" 2>&1; }
self_tests() {
    local T out rc value expect want got rows fixture
    T=$(tree shifted 'src.sh::echo target' 'a=1' '' 'echo target' 'b=2')
    out=$(run_tree "$T"); rc=$?
    check "text survives a blank line inserted above" "$rc" 0
    T=$(tree shifted2 'src.sh::echo target' 'a=1' '' '' 'echo target' 'b=2')
    out=$(run_tree "$T"); rc=$?
    check "text survives two lines inserted above" "$rc" 0
    T=$(tree shiftline 'src.sh:3' 'a=1' 'x=0' '' 'echo target' 'b=2')
    out=$(run_tree "$T"); rc=$?
    check "line form on a shifted copy fails" "$rc" 1
    has "line form shifted onto a blank line names the driver and value" "$out" "FAIL scripts/evidence/drivers/x/1.sh -> src.sh:3"
    T=$(tree lineok 'src.sh:4' 'a=1' 'x=0' '' 'echo target' 'b=2')
    out=$(run_tree "$T"); rc=$?
    check "line form unchanged" "$rc" 0
    T=$(tree amb 'src.sh::echo twice' 'echo twice' 'x=1' 'echo twice')
    out=$(run_tree "$T"); rc=$?
    check "ambiguous text fails" "$rc" 1
    has "ambiguous text fails: names the count" "$out" "(ambiguous 2)"
    T=$(tree miss 'src.sh::echo nowhere' 'echo here' 'x=1')
    out=$(run_tree "$T"); rc=$?
    check "missing text fails" "$rc" 1
    has "missing text fails: names no-match" "$out" "(no-match)"
    T=$(tree empty 'src.sh::' 'echo here' 'x=1')
    out=$(run_tree "$T"); rc=$?
    check "empty text fails" "$rc" 1
    T=$(tree past 'src.sh::x=1::+1' 'echo here' 'x=1')
    out=$(run_tree "$T"); rc=$?
    check "offset past end fails" "$rc" 1
    has "offset past end fails: names past-end" "$out" "(past-end)"
    T=$(tree offok 'src.sh::a=1::+2' 'a=1' 'x=0' 'echo target' 'b=2')
    out=$(run_tree "$T"); rc=$?
    check "text with an offset resolves" "$rc" 0
    T=$(tree rx 'src.sh::echo "$(a) [b] \d.*" | tr -d "x"' 'a=1' 'echo "$(a) [b] \d.*" | tr -d "x"' 'b=2')
    out=$(run_tree "$T"); rc=$?
    check "text with regex characters" "$rc" 0
    T=$(tree rxno 'src.sh::echo .*' 'echo here' 'echo there')
    out=$(run_tree "$T"); rc=$?
    check "text is never a pattern" "$rc" 1
    T=$(tree structural 'src.sh::fi' 'if true; then' 'echo x' 'fi')
    out=$(run_tree "$T"); rc=$?
    check "text on a block keyword still fails" "$rc" 1

    fixture=$HERE/fixtures/mutate-grammar.txt
    rows=0
    while IFS=$'\t' read -r value expect want; do
        case "$value" in ''|'#'*) continue ;; esac
        rows=$((rows + 1))
        value=${value//<TAB>/$'\t'}
        cut_value "$value"
        case "$FORM" in
            line) got="line $TPATH $TARG" ;;
            text) got="text $TPATH" ;;
            *) got=invalid ;;
        esac
        check "grammar table: cut of '$value'" "$got" "$expect"
        check "grammar table: resolve of '$value'" "$(resolve "$value" "$fixture")" "$want"
    done < "$HERE/fixtures/mutate-grammar.tsv"
    [[ $rows -ge 20 ]] && pass "grammar table: rows read" || bad "grammar table: only $rows rows"

    T=$(tree two 'src.sh::echo one' 'echo one' 'echo two')
    printf '#!/usr/bin/env bash\n# mutate: src.sh::echo one\n# verify: refactor\n# mutate: src.sh::echo two\n' > "$T/scripts/evidence/drivers/x/1.sh"
    out=$(run_tree "$T"); rc=$?
    check "M1 two targets are accepted for class refactor" "$rc" 0
    printf '# verify: refactor\n# mutate: src.sh::echo one\n# mutate: src.sh::echo gone\n' > "$T/scripts/evidence/drivers/x/1.sh"
    out=$(run_tree "$T"); rc=$?
    check "M2 a second target that is not there fails for class refactor" "$rc" 1
    has "M2 the second target is named" "$out" "1.sh -> src.sh::echo gone (no-match)"
    printf '# verify: fix\n# mutate: src.sh::echo one\n# mutate: src.sh::echo two\n' > "$T/scripts/evidence/drivers/x/1.sh"
    out=$(run_tree "$T"); rc=$?
    check "M3 two targets stay refused for class fix" "$rc" 1
    printf '# verify: refactor\n# mutate: src.sh::echo one\necho x\n# mutate: src.sh::echo two\n' > "$T/scripts/evidence/drivers/x/1.sh"
    out=$(run_tree "$T"); rc=$?
    check "M4 a target below the header stays refused for class refactor" "$rc" 1
}
[[ -n ${MUTATE_TARGETS_ROOT:-} ]] || self_tests

total=0
failed=0
for driver in scripts/evidence/drivers/*/*.sh; do
    header=$(awk '
        !/^#/ { past = 1 }
        /^# verify:/ && !past { classes++; if ($0 ~ /^# verify:[ \t]*refactor[ \t\r]*$/) several = 1 }
        /^# mutate:/ { if (past) late = 1; sub(/^# mutate:[ \t]*/, ""); sub(/[ \t\r]+$/, ""); value[++n] = $0 }
        END { if (late || (n > 1 && !(several && classes == 1))) print "header-invalid"; for (i = 1; i <= n; i++) print value[i] }' "$driver") || exit 1
    [[ -n $header ]] || continue
    total=$((total + 1))
    good=1
    if [[ $header == header-invalid$'\n'* ]]; then
        echo "FAIL $driver -> $header" >&2
        good=0
    else
        while IFS= read -r value; do
            check_target "$value" && continue
            echo "FAIL $driver -> $value${WORD:+ ($WORD)}" >&2
            good=0
        done <<<"$header"
    fi
    [[ $good -eq 1 ]] || failed=$((failed + 1))
done
echo "Mutation targets: $((total - failed))/$total passed, $failed failed"
[[ $total -gt 0 && $failed -eq 0 && $FAILN -eq 0 ]]
