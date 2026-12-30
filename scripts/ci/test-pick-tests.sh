#!/usr/bin/env bash
# selector: tree-scan
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
pick="$here/pick-tests.sh"
fx=$(mktemp -d -t pick-tests.XXXXXX) || exit 1
trap 'rm -rf "$fx"' EXIT
failures=0
unset PICK_TREE PICK_TABLE
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
mk() { mkdir -p "$fx/$(dirname "$1")"; : > "$fx/$1"; }

git -C "$fx" init -q
for f in scripts/a/run.sh scripts/a/test-run.sh scripts/a/tests/test-run-extra.sh scripts/a/test-runner.sh \
    scripts/b/test-run.sh scripts/pkg/package.json scripts/pkg/src/x.ts scripts/pkg/src/x.test.ts \
    core/go.mod core/main.go root.sh test-root.sh sync.v2.sh test-sync-v2.sh test-café.sh scripts/lib/shared.sh scripts/h/test-shared-user.sh docs/note.md; do mk "$f"; done
printf '^scripts/lib/shared\\.sh$\tscripts/h/test-shared*.sh\n' > "$fx/table.tsv"
git -C "$fx" add -A

run() { ( cd "$fx" && PICK_TABLE="$fx/table.tsv" bash "$pick" "$@" 2>"$fx/err" | cut -f 1 | LC_ALL=C sort | tr '\n' ' ' ); }
is() {
    local label="$1" want="$2" got
    shift 2
    if got=$(run "$@") && [ "$got" = "$want" ]; then pass "$label"; else fail "$label: want '$want' got '$got'"; fi
}

is "a script picks the tests that hold its name, in its folder and tests/" \
    "scripts/a/test-run.sh scripts/a/tests/test-run-extra.sh " scripts/a/run.sh
is "a script at the root picks the test beside it" "test-root.sh " root.sh
is "a dot in a script name is no wildcard" "" sync.v2.sh
is "a test with a non-ASCII name picks itself" "test-café.sh " test-café.sh
is "a changed test picks itself" "scripts/a/test-runner.sh " scripts/a/test-runner.sh
is "a deleted test picks nothing" "" scripts/a/test-gone.sh
is "a package file picks the package once, its JS test not apart" \
    "package:scripts/pkg " scripts/pkg/src/x.ts scripts/pkg/src/x.test.ts
is "go code picks go test for its module" "go:core " core/main.go
is "the table reaches what a name does not" "scripts/h/test-shared-user.sh " scripts/lib/shared.sh
is "a file no rule reaches picks nothing" "" docs/note.md
if grep -qxF 'no test of its own: docs/note.md' "$fx/err"; then pass "and is named"; else fail "unreached file not named"; fi

mk scripts/a/fixtures/test-made-up.mjs; mkdir -p "$fx/scripts/ci"; git -C "$fx" add -A
is "a file named like a test is picked" "scripts/a/fixtures/test-made-up.mjs " scripts/a/fixtures/test-made-up.mjs
printf 'scripts/a/fixtures/test-made-up.mjs\tfixture\nscripts/a/test-run.sh\thelper\n' > "$fx/scripts/ci/non-test-files.txt"
git -C "$fx" add -A
is "a name on the list of non-tests is never picked" "" scripts/a/fixtures/test-made-up.mjs
is "not beside a changed script either" "scripts/a/tests/test-run-extra.sh " scripts/a/run.sh
tree=$(git -C "$fx" write-tree)
if got=$(cd "$fx" && PICK_TREE="$tree" PICK_TABLE="$fx/table.tsv" bash "$pick" scripts/a/fixtures/test-made-up.mjs 2>/dev/null) && [ -z "$got" ]; then pass "nor in a named tree"; else fail "a named tree picked '$got'"; fi

printf '^scripts/.*\\.sh$\tscripts/h/test-shared-user.sh\twide\n^scripts/pkg$\tno-test-command\n' > "$fx/table.tsv"
is "a wide row still adds its suite" "scripts/h/test-shared-user.sh " scripts/lib/shared.sh
if grep -qxF 'no test of its own: scripts/lib/shared.sh' "$fx/err"; then pass "and does not count as a test of the file"; else fail "a wide row hid an unreached file"; fi
is "a package without a test command is no package" "scripts/h/test-shared-user.sh scripts/pkg/src/x.test.ts " scripts/pkg/src/x.sh scripts/pkg/src/x.ts

( cd "$repo/scripts" && bash "$pick" scripts/lib/zz-no-such-program.sh > /dev/null 2> "$fx/err" )
if grep -qxF 'no test of its own: scripts/lib/zz-no-such-program.sh' "$fx/err"; then pass "the shipped table names a script with no test, from a subfolder too"; else fail "shipped table hides an unreached script"; fi
( cd "$repo/scripts" && bash "$pick" scripts/ci/run-shell-tests.sh 2> "$fx/err" ) > "$fx/out"
if grep -q '^scripts/ci/test-run-shell-tests\.sh' "$fx/out"; then pass "picks from a subfolder"; else fail "nothing picked from a subfolder"; fi

printf '^docs/note\\.md$\tscripts/h/test-gone.sh\n' > "$fx/table.tsv"
is "a row whose suite is gone picks nothing" "" docs/note.md
if grep -qxF 'no test of its own: docs/note.md' "$fx/err"; then pass "and the file is named"; else fail "a row with no suite hid an unreached file"; fi

missing=""
tree=$'\n'$(git -C "$repo" ls-files)$'\n'
while IFS=$'\t' read -r pattern targets _; do
    case "$pattern" in '' | '#'*) continue ;; esac
    read -r -a want <<< "$targets"
    for t in "${want[@]}"; do
        case "$t" in no-test-command | package:* | go:* | *'*'*) continue ;; esac
        case "$tree" in *$'\n'"$t"$'\n'*) ;; *) missing="$missing $t" ;; esac
    done
done < "$here/pick-tests.tsv"
if [ -z "$missing" ]; then pass "every suite the table names exists"; else fail "table names missing suites:$missing"; fi

if awk '/^  [a-z-]+:$/ { job = $1 } job != "pick:" && /go test/ { found = 1 } END { exit !found }' "$repo/.github/workflows/pr.yml"; then
    fail "pr.yml runs Go tests in the CI image, which has no en_US.UTF-8"
else
    pass "pr.yml leaves the Go tests to their own workflow"
fi
for module in core controlplane; do
    if awk '/^[a-z]/ { on = 0 } /^on:/ { on = 1 } on && /^  [a-z_]+:/ { pr = ($1 == "pull_request:") } on && pr && $0 == "      - \047" m "/**\047" { found = 1 } END { exit !found }' m="$module" "$repo/.github/workflows/$module.yml" \
        && grep -q 'go test' "$repo/.github/workflows/$module.yml"; then
        pass "$module.yml runs go test for a pull request that changes $module/"
    else
        fail "nothing runs go test for a pull request that changes $module/"
    fi
done

[ "$failures" -eq 0 ] || { echo "FAIL: $failures case(s) failed"; exit 1; }
