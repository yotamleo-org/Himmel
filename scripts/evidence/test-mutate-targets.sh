#!/usr/bin/env bash
# Promise: a driver declares one mutation, or several for class refactor, and every declared mutation selects exactly one non-structural line, named by number or by text, leaves parseable source, and a numbered target still selects the merge base's line text.
# Layer: static replay over the current tree, or over the tree named by MUTATE_TARGETS_ROOT. PR eligibility and driver outcomes require record.sh.
# Nearest test: test-record.sh checks apply_mutant on synthetic base/head pairs.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
export LC_ALL=C
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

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
        *.go) if command -v gofmt >/dev/null 2>&1; then HOME="$scratch/gofmt-home" XDG_CONFIG_HOME="$scratch/gofmt-home" gofmt -e "$mutant" >/dev/null; else echo "not parse-checked here (no gofmt): $1"; fi ;;
        *.css|*.html|*.tsv) true ;;
        *) return 1 ;;
    esac
}

header_of() { awk '!/^#/ { past = 1 } /^# mutate:/ { if (past || seen++) print "header-invalid"; sub(/^# mutate:[ \t]*/, ""); sub(/[ \t\r]+$/, ""); print }'; }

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
run_tree() { MUTATE_TARGETS_ROOT="${1:?fixture was not created}" bash "$SELF" 2>&1; }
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

    ranged() {
        local t="$scratch/$1" dir=himmel
        if [ "$1" = outside ]; then dir=live; fi
        mkdir -p "$t/scripts/evidence/drivers/$dir" "$t/scripts/ci" "$t/scripts/hooks" "$t/tools" || return 1
        printf '^scripts/hooks/\n^tools/\n' > "$t/scripts/ci/ci-trust-paths.txt"
        if [ "$1" != legacy ]; then cp "$HERE/driver-class.py" "$t/scripts/evidence/" || return 1; fi
        printf '#!/usr/bin/env bash\n# evidence: fixture\n# mutate: %s::echo target\n' "$2" > "$t/scripts/evidence/drivers/$dir/1.sh"
        if [ "$1" = skipped ]; then printf '# mutate: src.sh::echo target\n' > "$t/scripts/evidence/drivers/$dir/1.sh"; fi
        printf 'echo target\n' > "$t/$2"
        git -C "$t" init -q && git -C "$t" add -A &&
            git -C "$t" -c user.name=t -c user.email=t@invalid commit -qm base &&
            git -C "$t" update-ref refs/remotes/origin/main HEAD || return 1
        printf 'echo moved\n' > "$t/$2" || return 1
        printf '%s' "$t"
    }
    T=$(ranged legacy src.sh) || exit 1
    out=$(run_tree "$T"); rc=$?
    check "a base without the classifier checks every driver" "$rc" 1
    T=$(ranged plain src.sh) || exit 1
    out=$(run_tree "$T"); rc=$?
    check "an unchanged ordinary driver with a moved line waits for the nightly run" "$rc" 0
    T=$(ranged outside src.sh) || exit 1
    out=$(run_tree "$T"); rc=$?
    check "a driver outside the nightly directory stays blocking" "$rc" 1
    has "the uncovered target is named" "$out" "drivers/live/1.sh -> src.sh::echo target (no-match)"
    T=$(ranged skipped src.sh) || exit 1
    out=$(run_tree "$T"); rc=$?
    check "a driver skipped by nightly for missing evidence stays blocking" "$rc" 1
    T=$(ranged mixed src.sh)
    printf '# verify: refactor\n# mutate: scripts/hooks/h.sh::echo safe\n' >> "$T/scripts/evidence/drivers/himmel/1.sh"
    printf 'echo safe\n' > "$T/scripts/hooks/h.sh"
    git -C "$T" add scripts && git -C "$T" -c user.name=t -c user.email=fixture commit -qm mixed || exit 1
    git -C "$T" update-ref refs/remotes/origin/main HEAD || exit 1
    out=$(run_tree "$T"); rc=$?
    check "a safety target anywhere in a refactor keeps every target blocking" "$rc" 1
    T=$(ranged safe scripts/hooks/h.sh)
    out=$(run_tree "$T"); rc=$?
    check "an unchanged safety driver with a moved line fails" "$rc" 1
    T=$(ranged touched src.sh)
    printf ': edited\n' >> "$T/scripts/evidence/drivers/himmel/1.sh"
    out=$(run_tree "$T"); rc=$?
    check "a changed plain driver with a moved line fails" "$rc" 1
    T=$(ranged nobase src.sh)
    git -C "$T" update-ref -d refs/remotes/origin/main
    out=$(run_tree "$T"); rc=$?
    check "no readable base checks every driver" "$rc" 1
    T=$(ranged emptied src.sh)
    : > "$T/scripts/ci/ci-trust-paths.txt"
    out=$(run_tree "$T"); rc=$?
    check "an empty trust list checks every driver" "$rc" 1
    T=$(ranged invalid src.sh)
    printf '(\n' > "$T/scripts/ci/ci-trust-paths.txt"
    out=$(run_tree "$T"); rc=$?
    check "an invalid pattern checks every driver" "$rc" 1
    T=$(ranged narrowed tools/t.sh)
    printf '^nothing/\n' > "$T/scripts/ci/ci-trust-paths.txt"
    out=$(run_tree "$T"); rc=$?
    check "narrowing the list does not free a safety driver" "$rc" 1
    T=$(ranged baseprog tools/t.sh)
    mkdir -p "$T/scripts/lib"
    cp "$REPO/scripts/lib/prim.sh" "$T/scripts/lib/"
    cp "$SELF" "$RESOLVER" "$HERE/driver-class.py" "$T/scripts/evidence/"
    git -C "$T" add scripts/evidence scripts/lib
    git -C "$T" -c user.name=t -c user.email=fixture commit -qm programs
    git -C "$T" update-ref refs/remotes/origin/main HEAD
    printf 'print("plain\\tscripts/evidence/drivers/himmel/1.sh\\tstub")\n' > "$T/scripts/evidence/driver-class.py" || exit 1
    out=$(MUTATE_TARGETS_ROOT="$T" bash "$T/scripts/evidence/test-mutate-targets.sh" 2>&1); rc=$?
    check "a head program that calls everything plain frees no safety driver" "$rc" 1
    T=$(ranged spelled ./scripts/hooks/h.sh)
    out=$(run_tree "$T"); rc=$?
    check "a dotted spelling of a safety path stays safety" "$rc" 1
    T=$(ranged gone scripts/hooks/h.sh)
    mv "$T/scripts/hooks/h.sh" "$T/scripts/hooks/renamed.sh"
    out=$(run_tree "$T"); rc=$?
    check "a safety file renamed away fails" "$rc" 1
    T=$(ranged dotdot tools/../src.sh)
    check "a path that cannot be normalised is safety" \
        "$(python3 -I "$HERE/driver-class.py" "$T" | cut -f1)" safety
    T=$(ranged noline src.sh)
    printf '#!/usr/bin/env bash\n' > "$T/scripts/evidence/drivers/himmel/1.sh"
    check "a driver without a broken line is safety" \
        "$(python3 -I "$HERE/driver-class.py" "$T" | cut -f1)" safety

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

    T=$(tree gook 'mod.go::"go-row",' 'a=1')
    printf 'package mod\n\nvar added = []string{\n\t"go-row",\n}\n' > "$T/mod.go"
    out=$(run_tree "$T"); rc=$?
    check "a Go line whose removal parses is accepted" "$rc" 0
    if command -v gofmt >/dev/null 2>&1; then
        T=$(tree gobad 'mod.go::var added' 'a=1')
        printf 'package mod\n\nvar added = []string{\n\t"go-row",\n}\n' > "$T/mod.go"
        out=$(run_tree "$T"); rc=$?
        check "a Go line whose removal does not parse is refused" "$rc" 1
    else
        echo "SKIP a Go line whose removal does not parse is refused: no gofmt"
    fi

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
fixture_git() { HOME="$scratch" XDG_CONFIG_HOME="$scratch" GIT_CONFIG_NOSYSTEM=1 git -C "$1" -c user.name=Fixture -c user.email=fixture "${@:2}"; }
commit_as_base() { fixture_git "$1" add -A && fixture_git "$1" commit -q -m base && fixture_git "$1" update-ref refs/remotes/origin/main HEAD; }
based_tree() {
    local t
    t=$(tree "$@") || { printf '%s' "$scratch/no-tree"; return 1; }
    fixture_git "$t" init -q && commit_as_base "$t" || { printf '%s' "$scratch/no-tree"; return 1; }
    printf '%s' "$t"
}
drift_tests() {
    local T out rc seven
    seven=$(printf 'x%s=1\n' 1 2 3 4 5 6 7)
    T=$(based_tree above 'src.sh:2' 'a=1' 'echo target')
    printf '%s\n' "$seven" 'a=1' 'echo target' > "$T/src.sh"
    out=$(run_tree "$T"); rc=$?
    check "seven lines added above a numbered target fail" "$rc" 1
    has "a moved line is named: driver, old text, new line" "$out" 'FAIL scripts/evidence/drivers/x/1.sh -> src.sh:2 (drifted: was "echo target", now at line 9)'
    T=$(based_tree below 'src.sh:2' 'a=1' 'echo target')
    printf '%s\n' 'a=1' 'echo target' "$seven" > "$T/src.sh"
    out=$(run_tree "$T"); rc=$?
    check "seven lines added below a numbered target pass" "$rc" 0
    has "the drift check says what it compared against" "$out" "Mutation drift: compared against"
    T=$(based_tree offset 'src.sh::a=1::+1' 'a=1' 'echo target')
    printf '%s\n' 'a=1' 'x=0' 'echo target' > "$T/src.sh"
    out=$(run_tree "$T"); rc=$?
    check "a line added between a text and its offset fails" "$rc" 1
    T=$(based_tree list 'list.tsv:2' 'unused=1')
    printf 'suite-a\t1\nsuite-b\t2\n' > "$T/list.tsv"
    commit_as_base "$T" || bad "fixture: list commit"
    printf 'suite-0\t9\nsuite-a\t1\nsuite-b\t2\n' > "$T/list.tsv"
    out=$(run_tree "$T"); rc=$?
    check "a generated list whose rows move fails" "$rc" 1
    has "a moved row is named with its new line" "$out" "now at line 3"
    T=$(based_tree retarget 'src.sh:2' 'a=1' 'echo target')
    printf '%s\n' "$seven" 'a=1' 'echo target' > "$T/src.sh"
    printf '#!/usr/bin/env bash\n# evidence: x\n# verify: fix\n# mutate: src.sh:9\n' > "$T/scripts/evidence/drivers/x/1.sh"
    out=$(run_tree "$T"); rc=$?
    check "a driver that moved its number with the line passes" "$rc" 0
    T=$(tree nobase 'src.sh:2' 'a=1' 'echo target')
    out=$(run_tree "$T"); rc=$?
    check "no merge base does not fail the targets" "$rc" 0
    has "no merge base is said, not passed silently" "$out" "Mutation drift: NOT CHECKED"
}
[[ -n ${MUTATE_TARGETS_ROOT:-} ]] || { self_tests; drift_tests; }

trim() {
    local v=$1
    v=${v#"${v%%[![:space:]]*}"}
    printf '%s' "${v%"${v##*[![:space:]]}"}"
}

drift_check() {
    local driver=$1 header=$2 line old new="" at
    cut_value "$header" || return 0
    [[ $FORM == line || $header =~ ::\+[0-9]+$ ]] || return 0
    git show "$base:$driver" 2>/dev/null | header_of | grep -xF -- "$header" >/dev/null || return 0
    git show "$base:$TPATH" > "$scratch/base-target" 2>/dev/null || return 0
    line=$(resolve "$header" "$scratch/base-target") || return 0
    old=$(trim "$(sed -n "${line}p" "$scratch/base-target")")
    if line=$(resolve "$header" "./$TPATH"); then new=$(trim "$(sed -n "${line}p" "./$TPATH")"); fi
    [[ $old != "$new" ]] || return 0
    at=$(OLD=$old awk '{ t = $0; sub(/^[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); if (t == ENVIRON["OLD"]) s = s (s == "" ? "" : ",") NR } END { print s }' "./$TPATH" 2>/dev/null)
    printf 'FAIL %s -> %s (drifted: was "%s", now at line %s)\n' "$driver" "$header" "$old" "${at:-nowhere}" >&2
    return 1
}

base=""
[[ ! -e .git ]] || base=$(git merge-base HEAD refs/remotes/origin/main 2>/dev/null) || base=""
if [[ -n $base ]]; then
    echo "Mutation drift: compared against merge base ${base:0:10}"
else
    echo "Mutation drift: NOT CHECKED (no merge base with origin/main here, as in a shallow clone)"
fi

: > "$scratch/free"
classify_twice() {
    local base class="$scratch/base-class.py"
    base=$(git merge-base origin/main HEAD 2>/dev/null) || return 1
    git show "$base:scripts/ci/ci-trust-paths.txt" > "$scratch/base-list" || return 1
    git show "$base:scripts/evidence/driver-class.py" > "$class" 2>/dev/null || return 1
    python3 -I "$class" "$PWD" "$scratch/base-list" > "$scratch/base-classes" &&
        python3 -I "$HERE/driver-class.py" "$PWD" > "$scratch/classes" &&
        git diff --name-only --no-renames "$base" -- scripts/evidence/drivers > "$scratch/changed" &&
        git ls-files --others -- scripts/evidence/drivers >> "$scratch/changed"
}
if classify_twice; then
    awk -F'\t' 'FILENAME == ARGV[1] { changed[$0] = 1; next }
        FILENAME == ARGV[2] { if ($1 == "plain") before[$2] = 1; next }
        $1 == "plain" && ($2 in before) && !($2 in changed) { print $2 }' \
        "$scratch/changed" "$scratch/base-classes" "$scratch/classes" > "$scratch/free"
fi

total=0
failed=0
freed=0
for driver in scripts/evidence/drivers/*/*.sh; do
    if [[ $driver =~ ^scripts/evidence/drivers/himmel/[A-Za-z0-9_.-]+\.sh$ && -f $driver && ! -L $driver ]] &&
        grep -qxF -- "$driver" "$scratch/free" && grep -q '^# evidence:' "$driver"; then
        freed=$((freed + 1)); continue
    fi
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
    [[ -z $base ]] || while IFS= read -r value; do drift_check "$driver" "$value" || good=0; done <<<"$header"
    [[ $good -eq 1 ]] || failed=$((failed + 1))
done
echo "Mutation targets: $((total - failed))/$total passed, $failed failed, $freed left to the nightly run"
[[ $((total + freed)) -gt 0 && $failed -eq 0 && $FAILN -eq 0 ]]
