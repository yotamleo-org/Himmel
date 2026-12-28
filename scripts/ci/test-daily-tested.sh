#!/usr/bin/env bash
# selector: names tick.sh chief-wait.sh remote-setup.sh daily-tested.tsv suite-tiers.tsv tests-github.sh
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
HERE="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$HERE/../.." && pwd)"
table=$HERE/daily-tested.tsv
tiers=$HERE/suite-tiers.tsv
W="$(mktemp -d "$(cd "${TMPDIR:-$HOME/himmel_tmp}" && pwd -P)/daily-tested.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }

refs() {
    local dir=${1%/*} ref path
    grep -ohE '(\$\{?[A-Za-z_]+\}?"?|scripts)(/\.\.)*/[A-Za-z0-9_./-]+\.(sh|py|js|mjs|cjs|ts)' "$root/$1" | while IFS= read -r ref; do
        case "$ref" in
            */scripts/* | scripts/*) path=scripts/${ref##*scripts/} ;;
            *) path=$(printf '%s\n' "$dir/${ref#*/}" | sed -E -e ':a' -e 's#[^/]+/\.\./##' -e 'ta') ;;
        esac
        [ ! -f "$root/$path" ] || printf '%s\n' "$path"
    done | LC_ALL=C sort -u
}
misses() {
    local out rc=0
    out=$(grep -vE -e "$1" "$2") || rc=$?
    [ "$rc" -le 1 ] || return 1
    printf '%s' "${out//$'\n'/ }"
}
refs scripts/handover/chief-kit/chief-wait.sh > "$W/chief" || fail "chief-wait.sh is not read"
refs scripts/handover/chief-kit/tick.sh >> "$W/chief" || fail "tick.sh is not read"
refs scripts/remote-setup/remote-setup.sh > "$W/remote" || fail "remote-setup.sh is not read"
if grep -Fxq scripts/lib/gh-read.sh "$W/chief" && [ -s "$W/remote" ]; then pass "the calls of the tested programs are read"; else fail "the calls of the tested programs are not read"; fi

mkdir -p "$W/calls/scripts/a" && printf '%s\n' "bash \"\$d\"/check.sh" > "$W/calls/scripts/a/p.sh" && : > "$W/calls/scripts/a/check.sh" || exit 1
if [ "$(root=$W/calls refs scripts/a/p.sh)" = scripts/a/check.sh ]; then pass "a call with a quoted folder is read"; else fail "a call with a quoted folder is not read"; fi

awk -F '\t' '$2 == "daily" {print $1}' "$tiers" > "$W/daily"
[ -s "$W/daily" ] || fail "no daily suite was read from the tier file"
while IFS= read -r suite; do
    ere=$(awk -F '\t' -v s="$suite" '$1 == s {print $2; exit}' "$table")
    if [ -z "$ere" ]; then fail "no row for the daily suite $suite"; continue; fi
    case "$suite" in
        scripts/remote-setup/*) calls=$W/remote ;;
        scripts/handover/chief-kit/*) calls=$W/chief ;;
        *) fail "name the program of $suite in this lint"; continue ;;
    esac
    if ! missed=$(misses "$ere" "$calls"); then fail "$suite: grep refuses its expression"
    elif [ -z "$missed" ]; then pass "$suite: its row matches every file its program calls"
    else fail "$suite: its row misses $missed"; fi
done < "$W/daily"
if misses '(' "$W/chief" > /dev/null 2>&1; then fail "a refused expression reads as a full match"; else pass "a refused expression fails the lint"; fi
twice=$(awk -F '\t' '!/^#/ && $2 != "" {print $1}' "$table" | LC_ALL=C sort | uniq -d)
if [ -z "$twice" ]; then pass "no daily suite has two rows"; else fail "two rows for $twice"; fi

# shellcheck source=../lib/tests-github.sh
. "$root/scripts/lib/tests-github.sh" || exit 1
repo=$W/repo
git init -q -b main "$repo" && mkdir -p "$repo/scripts/"{ci,t,prog,other} "$repo/.github/workflows" "$W/scratch" || exit 1
put() { printf '%s\n' "$2" >> "$repo/$1"; }
save() { git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@localhost commit -qm "$1"; }
put scripts/ci/suite-tiers.tsv $'scripts/t/test-d.sh\tdaily\tfixture'
put scripts/ci/daily-tested.tsv $'scripts/t/test-d.sh\t^scripts/prog/'
for f in scripts/t/test-d.sh scripts/prog/p scripts/other/o; do put "$f" base; done
save base || exit 1
left() {
    local base mb
    base=$(git -C "$repo" rev-parse main) || return 1
    git -C "$repo" checkout -q -B topic main && "$@" && save change || return 1
    mb=$(git -C "$repo" merge-base main topic) || return 1
    (cd "$repo" && tests_github_daily "$base" "$mb" "$(git rev-parse HEAD)" "$W/scratch")
}
is() {
    local label=$1 want=$2 got
    shift 2
    if got=$(left "$@") && [ "$got" = "$want" ]; then pass "$label"; else fail "$label (left: ${got:-none})"; fi
    git -C "$repo" checkout -q main
}
is "a change elsewhere leaves the daily suite" scripts/t/test-d.sh put scripts/other/o x
is "a change of the tested program does not" '' put scripts/prog/p x
is "a change of the suite does not" '' put scripts/t/test-d.sh x
is "a program file moved away does not" '' git -C "$repo" mv scripts/prog/p scripts/other/p
is "a change of the tier file leaves nothing" '' put scripts/ci/suite-tiers.tsv '#'
is "a change of the table leaves nothing" '' put scripts/ci/daily-tested.tsv '#'
is "a change of a workflow leaves nothing" '' put .github/workflows/w.yml x
is "a change of the daily runner leaves nothing" '' put scripts/ci/timing-daily.sh x
printf 'scripts/t/test-d.sh\t(\n' > "$repo/scripts/ci/daily-tested.tsv" && save broken || exit 1
is "an expression grep refuses leaves nothing" '' put scripts/other/o x
git -C "$repo" rm -q scripts/ci/daily-tested.tsv && save no-table || exit 1
is "without a table on main nothing is left" '' put scripts/other/o x

moved() {
    local mb
    printf 'scripts/t/test-d.sh\t^scripts/prog/\n' > "$repo/scripts/ci/daily-tested.tsv" && save table &&
        git -C "$repo" checkout -q -B topic main && put scripts/other/o x && save change && git -C "$repo" checkout -q main &&
        printf '%b' "$1" > "$repo/scripts/ci/daily-tested.tsv" && save moved || return 1
    mb=$(git -C "$repo" merge-base main topic) || return 1
    (cd "$repo" && tests_github_daily "$(git rev-parse main)" "$mb" "$(git rev-parse topic)" "$W/scratch")
}
if got=$(moved 'scripts/t/test-d.sh\t^scripts/(prog|other)/\n') && [ -z "$got" ]; then pass "a row main widened after the fork leaves nothing"; else fail "a row main widened after the fork is not read (left: ${got:-none})"; fi
if got=$(moved 'scripts/t/test-e.sh\t^scripts/prog/\n') && [ -z "$got" ]; then pass "a daily suite without a row on main is not left"; else fail "a daily suite without a row on main is left (left: ${got:-none})"; fi

if [ "$(uname -s)" = Linux ]; then
    if listed=$(SUITE_TIER_MODE=daily bash "$root/scripts/ci/run-shell-tests.sh" --list "$root/scripts" 2> "$W/list-err"); then
        unlisted=""
        while IFS= read -r suite; do
            awk -v s="$suite" '$1 == "[RUN" && ($3 == s || substr($3, length($3) - length(s)) == "/" s) {hit = 1} END {exit !hit}' <<< "$listed" || unlisted="$unlisted $suite"
        done < "$W/daily"
        if [ -z "$unlisted" ]; then pass "the daily mode runs every daily suite"; else fail "the daily mode does not run$unlisted"; fi
    else
        fail "the daily mode gives no list: $(tail -n 3 "$W/list-err")"
    fi
fi

[ "$fails" = 0 ] || { echo "daily-tested: $fails failed"; exit 1; }
echo "daily-tested: all passed"
