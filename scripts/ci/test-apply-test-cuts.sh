#!/usr/bin/env bash
# Promise: the cut tool deletes only what a cut list names, refuses everything it cannot prove safe, and its dry run is the diff it then applies.
# Layer: static scan and table test on the tool's own fixtures (no product code, no network).
# Nearest existing test: scripts/ci/test-suite-tiers.sh lints the suite tables a cut edits; it never runs a cut, so it cannot hold the tool's refusals.
# Seen failing: each refusal row goes red when its check is removed from apply-test-cuts.py (mutation run recorded in the PR).
# Deterministic: a scratch tree per case, no fixed wait, no network, same result from the main checkout and a worktree; a missing JS parser is reported as SKIP.
#
# scripts/ci/test-apply-test-cuts.sh — apply-test-cuts.py on synthetic trees:
#   CT1  dry run writes nothing; its plan equals the applied change exactly
#   CT2  whole-file cut: file and its table rows go, shared helper data stays and is listed
#   CT3  whole-file refusals: trust-path suite, wired-hook pair, non-test file, dangling reference
#   CT4  shell rows: a compare-only row is cut; non-unique, command, subshell, unknown-helper rows are refused
#   CT5  --verify-suite: green both times and count drops by the rows cut; a different drop refuses
#   CT6  Python and JS/TS tests by parser: exact title and occurrence, ambiguity and unparseable refused
#   CT7  shortcut counts lowered; a refusal leaves the whole tree untouched
#
# Usage: bash scripts/ci/test-apply-test-cuts.sh
# Exit codes: 0 — all cases passed; 1 — at least one failed.
# shellcheck disable=SC2015,SC2016  # pass/skip never fail, so A && pass || fail is an if/else; fixture bodies are single-quoted so their $vars stay literal
set -uo pipefail

SRC_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
TOOL="$SRC_ROOT/scripts/ci/apply-test-cuts.py"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SRC_ROOT/scripts/lib/fixture-tempdir.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
skip() { printf '  SKIP  %s\n' "$1"; }

TMP="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found"; exit 0; }

JS_OK=0
if [ -f "$SRC_ROOT/scripts/lint/landmines/node_modules/@babel/parser/package.json" ] && command -v node >/dev/null 2>&1; then
  export CUT_TOOL_PARSER_DIR="$SRC_ROOT/scripts/lint/landmines"
  JS_OK=1
fi

git_fx() { git -C "$1" -c user.name=t -c user.email=t@e -c commit.gpgsign=false "${@:2}"; }

mkfix() {
  local fx="$1"
  mkdir -p "$fx/scripts/ci" "$fx/scripts/hooks" "$fx/scripts/foo/fixtures" "$fx/scripts/trusted" "$fx/scripts/core" "$fx/.github/workflows"
  printf '# trust\n^scripts/trusted/\n' > "$fx/scripts/ci/ci-trust-paths.txt"
  printf '# core\n^scripts/core/\n' > "$fx/scripts/ci/ci-trust-paths-core.txt"
  printf 'scripts/foo/test-lone.sh\tlocal\tbehaviour suite\nscripts/foo/test-whole.sh\tpr\tguard\nscripts/foo/test-rows.sh\tpr\tguard\nscripts/foo/test-tp.sh\tpr\ttrust-path\n' > "$fx/scripts/ci/suite-tiers.tsv"
  printf '# suite\tseconds\nscripts/foo/test-lone.sh\t3\nscripts/foo/test-whole.sh\t4\nscripts/foo/test-rows.sh\t5\n' > "$fx/scripts/ci/suite-durations.tsv"
  mkdir -p "$fx/scripts/lint"
  printf 'scripts/foo/test-lone.sh\tkill-after\t2\nscripts/foo/test-rows.sh\tkill-after\t2\n' > "$fx/scripts/lint/shell-lint-baseline.tsv"
  printf "export const EXPECTED_SCRIPT_ORDER = Object.freeze(['block-x.sh']);\n" > "$fx/scripts/hooks/wire-hook-bash.mjs"
  printf '#!/usr/bin/env bash\necho "1 passed"\n' > "$fx/scripts/hooks/test-block-x.sh"
  printf '#!/usr/bin/env bash\necho "1 passed"\n' > "$fx/scripts/trusted/test-guard.sh"
  printf '#!/usr/bin/env bash\necho "1 passed"\n' > "$fx/scripts/core/test-core.sh"
  printf '#!/usr/bin/env bash\n. "$(dirname "$0")/fixtures/data.txt"\necho "1 passed"\n' > "$fx/scripts/foo/test-lone.sh"
  printf 'DATA=1\n' > "$fx/scripts/foo/fixtures/data.txt"
  printf '#!/usr/bin/env bash\necho "1 passed"\n' > "$fx/scripts/foo/test-whole.sh"
  printf 'run test-whole.sh to see it\n' > "$fx/scripts/foo/README.md"
  printf 'x=1\n' > "$fx/scripts/foo/helper.sh"
  printf '#!/usr/bin/env bash\necho "1 passed"\n' > "$fx/scripts/foo/test-tp.sh"
  printf 'mystery() { echo "PASS: $1"; pass=$((pass + 1)); }\n' > "$fx/scripts/foo/lib.sh"
  cat > "$fx/scripts/foo/test-rows.sh" <<'EOS'
#!/usr/bin/env bash
set -u
pass=0
fail=0
check() { # label expected actual
  if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass + 1)); else echo "FAIL: $1"; fail=$((fail + 1)); fi
}
check2() { # label expected actual — counts twice
  if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass + 2)); else echo "FAIL: $1"; fail=$((fail + 1)); fi
}
run_it() { # label command... — runs the command under test
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then echo "PASS: $label"; pass=$((pass + 1)); else echo "FAIL: $label"; fail=$((fail + 1)); fi
}
. "$(dirname "$0")/lib.sh"
check "adds one and one" 2 2
check "adds two and two" 4 4
check "adds three and three" 6 6
check "dup label here" 1 1
check "dup label here" 1 1
check "uses a subshell" 3 "$(echo 3)"
check "pipes something" 4 4 | cat
check "unquoted substitution" 3 $(echo 3)
check "backtick substitution" 3 `echo 3`
check2 "double counted row" 5 5
run_it "runs a program" true
mystery "unknown helper row" 1 1
check "a continued row" \
  7 7
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
EOS
  cat > "$fx/scripts/foo/test_py.py" <<'EOS'
import unittest


class TestMath(unittest.TestCase):
    def test_add(self):
        self.assertEqual(1 + 1, 2)

    def test_sub(self):
        self.assertEqual(2 - 1, 1)

    def test_dup(self):
        self.assertEqual(1, 1)

    def test_dup(self):
        self.assertEqual(2, 2)


if __name__ == "__main__":
    unittest.main()
EOS
  cat > "$fx/scripts/foo/js.test.mjs" <<'EOS'
import { describe, test } from 'node:test';
import assert from 'node:assert/strict';

test('keeps this one', () => { assert.equal(1, 1); });
describe('group', () => {
  test('cut me', () => { assert.equal(2, 2); });
  test('twin', () => {});
  test('twin', () => {});
});
EOS
  printf 'test(\n' > "$fx/scripts/foo/broken.test.mjs"
  git_fx "$fx" init -q
  git_fx "$fx" add -A
  git_fx "$fx" commit -q -m fixture
}

newfx() { local d="$TMP/$1"; mkdir -p "$d"; mkfix "$d" >/dev/null 2>&1 || { fail "fixture $1 did not build"; }; printf '%s' "$d"; }

OUT=""
RC=0
tool() {
  local root="$1" list="$2"
  shift 2
  OUT="$(python3 -I "$TOOL" --root "$root" --cut-list "$list" "$@" 2>&1)"
  RC=$?
}
cuts() { local f="$TMP/cuts.$RANDOM$RANDOM"; printf '%b' "$1" > "$f"; printf '%s' "$f"; }
clean() { [ -z "$(git_fx "$1" status --porcelain)" ]; }

expect_refusal() {
  local name="$1" root="$2" list needle="$4"
  list="$(cuts "$3")"
  tool "$root" "$list" --apply
  if [ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -qF -- "$needle"; then pass "$name"; else fail "$name -> rc=$RC, output lacks '$needle': $OUT"; fi
  if clean "$root"; then pass "$name: the tree is untouched"; else fail "$name: the tree changed"; fi
}

echo "== CT1 dry run writes nothing; the plan equals the applied change"
fx="$(newfx ct1)"
list="$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\nscripts/foo/test-rows.sh\tadds one and one\nscripts/foo/test-rows.sh\tadds two and two\nscripts/foo/test_py.py\tTestMath.test_sub\n')"
tool "$fx" "$list" --plan-json "$TMP/plan1.json"
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -qF 'DRY RUN' && printf '%s' "$OUT" | grep -qF 'DELETE FILE   scripts/foo/test-lone.sh'; then pass "dry run exits 0 and names the file to delete"; else fail "dry run rc=$RC: $OUT"; fi
printf '%s' "$OUT" | grep -qF 'REMOVE        scripts/foo/test-rows.sh :: adds one and one' && pass "dry run names the row" || fail "dry run lacks the row line"
printf '%s' "$OUT" | grep -qF 'TABLE EDIT    scripts/ci/suite-tiers.tsv: remove scripts/foo/test-lone.sh' && pass "dry run names the table entry" || fail "dry run lacks the table entry"
if clean "$fx"; then pass "dry run left the tree untouched"; else fail "dry run changed the tree"; fi
tool "$fx" "$list" --apply
[ "$RC" -eq 0 ] && pass "apply exits 0" || fail "apply rc=$RC: $OUT"
cmp=$(python3 -I - "$fx" "$TMP/plan1.json" <<'EOS'
import hashlib, json, os, subprocess, sys
root, plan = sys.argv[1], json.load(open(sys.argv[2]))["changes"]
dirty = subprocess.run(["git", "-C", root, "status", "--porcelain", "-uall"], capture_output=True, text=True).stdout.split("\n")
dirty = sorted(l[3:] for l in dirty if l.strip())
bad = []
if dirty != sorted(plan):
    bad.append(f"changed files {dirty} != planned {sorted(plan)}")
for rel, c in plan.items():
    p = os.path.join(root, rel)
    if c["action"] == "delete":
        if os.path.exists(p):
            bad.append(f"{rel} was planned for deletion but exists")
    elif hashlib.sha256(open(p, "rb").read()).hexdigest() != c["sha256"]:
        bad.append(f"{rel} differs from the plan")
print("; ".join(bad) or "same")
EOS
)
[ "$cmp" = same ] && pass "the applied change equals the dry-run plan, file by file" || fail "applied != plan: $cmp"

echo "== CT2 whole-file cut: tables cleaned, shared data kept and listed"
fx="$(newfx ct2)"
tool "$fx" "$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\n')" --apply --count-list scripts/lint/shell-lint-baseline.tsv
[ "$RC" -eq 0 ] && pass "a clean whole-file cut applies" || fail "whole-file cut rc=$RC: $OUT"
[ ! -e "$fx/scripts/foo/test-lone.sh" ] && pass "the suite is deleted" || fail "the suite still exists"
! grep -q 'test-lone' "$fx/scripts/ci/suite-tiers.tsv" "$fx/scripts/ci/suite-durations.tsv" "$fx/scripts/lint/shell-lint-baseline.tsv" && pass "its rows are gone from the tier, duration and baseline lists" || fail "a list still names the deleted suite"
grep -q 'test-rows.sh' "$fx/scripts/ci/suite-tiers.tsv" && grep -q 'test-rows.sh' "$fx/scripts/ci/suite-durations.tsv" && pass "other suites' rows stay" || fail "another suite's row was removed"
[ -f "$fx/scripts/foo/fixtures/data.txt" ] && pass "the shared test data is not deleted" || fail "shared test data was deleted"
printf '%s' "$OUT" | grep -qF 'scripts/foo/fixtures/data.txt' && pass "the data file is listed as an unused-helper candidate" || fail "no candidate listed: $OUT"
printf '%s' "$OUT" | grep -qF 'scripts/foo/helper.sh' && fail "an unrelated file was listed as a candidate" || pass "an unrelated file is not listed"

echo "== CT3 whole-file refusals"
fx="$(newfx ct3)"
expect_refusal "a trust-path suite is refused" "$fx" 'scripts/trusted/test-guard.sh\tWHOLE-FILE\n' 'a trust-path suite is never deleted'
expect_refusal "a core trust-path suite is refused" "$fx" 'scripts/core/test-core.sh\tWHOLE-FILE\n' 'a trust-path suite is never deleted'
expect_refusal "a suite the tier table marks trust-path is refused" "$fx" 'scripts/foo/test-tp.sh\tWHOLE-FILE\n' 'marks it trust-path'
expect_refusal "the pair of a wired hook is refused" "$fx" 'scripts/hooks/test-block-x.sh\tWHOLE-FILE\n' 'paired suite of the wired hook block-x.sh'
expect_refusal "a file not named like a test is refused" "$fx" 'scripts/foo/helper.sh\tWHOLE-FILE\n' 'not named like a test'
expect_refusal "a suite still named by a surviving file is refused" "$fx" 'scripts/foo/test-whole.sh\tWHOLE-FILE\n' 'still name the deleted suite'
printf '%s' "$OUT" | grep -qF 'scripts/foo/README.md:1' && pass "the dangling reference is named by file and line" || fail "dangling reference not located: $OUT"
expect_refusal "a missing suite is refused" "$fx" 'scripts/foo/test-nope.sh\tWHOLE-FILE\n' 'no such file'
expect_refusal "a line number is never a target" "$fx" 'scripts/foo/test-rows.sh\t12\n' 'a line number is never a target'

echo "== CT4 shell rows: only compare-only rows are cut"
fx="$(newfx ct4)"
expect_refusal "a label on two lines is refused" "$fx" 'scripts/foo/test-rows.sh\tdup label here\n' 'appears on 2 lines'
expect_refusal "a row with a subshell is refused" "$fx" 'scripts/foo/test-rows.sh\tuses a subshell\n' 'command substitution'
expect_refusal "a row with an unquoted substitution is refused" "$fx" 'scripts/foo/test-rows.sh\tunquoted substitution\n' "shell operator '('"
expect_refusal "a row with a backtick substitution is refused" "$fx" 'scripts/foo/test-rows.sh\tbacktick substitution\n' 'command substitution'
expect_refusal "a row with a pipe is refused" "$fx" 'scripts/foo/test-rows.sh\tpipes something\n' "shell operator '|'"
expect_refusal "a row whose helper runs its arguments is refused" "$fx" 'scripts/foo/test-rows.sh\truns a program\n' 'does not only compare'
expect_refusal "a row of a helper the suite does not define is refused" "$fx" 'scripts/foo/test-rows.sh\tunknown helper row\n' 'not defined exactly once'
expect_refusal "a row that continues on the next line is refused" "$fx" 'scripts/foo/test-rows.sh\ta continued row\n' 'continues on the next'
expect_refusal "a label that is not in the file is refused" "$fx" 'scripts/foo/test-rows.sh\tno such row\n' 'appears on 0 lines'
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\nscripts/foo/test-rows.sh\tadds three and three\n')" --apply
if [ "$RC" -eq 0 ] && ! grep -q 'adds one and one' "$fx/scripts/foo/test-rows.sh" && ! grep -q 'adds three' "$fx/scripts/foo/test-rows.sh" && grep -q 'adds two and two' "$fx/scripts/foo/test-rows.sh"; then pass "two compare-only rows are cut and the row between them stays"; else fail "compare-only cut rc=$RC: $OUT"; fi
[ "$(git_fx "$fx" diff --numstat | awk '{print $1 "/" $2}')" = "0/2" ] && pass "the diff is exactly the two removed lines" || fail "unexpected diff: $(git_fx "$fx" diff --numstat)"
bash -n "$fx/scripts/foo/test-rows.sh" && pass "the trimmed suite still parses" || fail "trimmed suite has a syntax error"

echo "== CT5 --verify-suite"
fx="$(newfx ct5)"
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --verify-suite --pass-regex '(\d+) passed'
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -qF 'verified green before and after, pass count'; then pass "a one-row cut verifies green both times with the count down by one"; else fail "verify rc=$RC: $OUT"; fi
clean "$fx" && pass "verification alone writes nothing" || fail "verification changed the tree"
list="$(cuts 'scripts/foo/test-rows.sh\tdouble counted row\n')"
tool "$fx" "$list" --apply --verify-suite --pass-regex '(\d+) passed'
if [ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -qF 'fell by 2, not by the 1 row(s) cut' && clean "$fx"; then pass "a count mismatch refuses with --apply and leaves the file as it was"; else fail "mismatch rc=$RC: $OUT"; fi

echo "== CT6 Python and JS/TS tests by parser"
fx="$(newfx ct6)"
expect_refusal "a Python title shared by two tests is refused without an occurrence" "$fx" 'scripts/foo/test_py.py\tTestMath.test_dup\n' 'ambiguous'
expect_refusal "a Python test that does not exist is refused" "$fx" 'scripts/foo/test_py.py\tTestMath.test_nope\n' 'no test of that exact name'
expect_refusal "a Python occurrence past the last twin is refused" "$fx" 'scripts/foo/test_py.py\tTestMath.test_dup\t3\n' 'only 2 exist'
tool "$fx" "$(cuts 'scripts/foo/test_py.py\tTestMath.test_sub\n')" --apply --verify-suite
if [ "$RC" -eq 0 ] && ! grep -q 'test_sub' "$fx/scripts/foo/test_py.py" && grep -q 'def test_add' "$fx/scripts/foo/test_py.py"; then pass "a Python test is cut by name, verified green with the count down by one"; else fail "python cut rc=$RC: $OUT"; fi
tool "$fx" "$(cuts 'scripts/foo/test_py.py\tTestMath.test_dup\t2\n')" --apply
if [ "$RC" -eq 0 ] && [ "$(grep -c 'def test_dup' "$fx/scripts/foo/test_py.py")" = 1 ] && grep -q 'assertEqual(1, 1)' "$fx/scripts/foo/test_py.py" && ! grep -q 'assertEqual(2, 2)' "$fx/scripts/foo/test_py.py"; then pass "the second of two twins is cut by occurrence and the first stays"; else fail "python occurrence cut rc=$RC: $OUT"; fi
python3 -I -m py_compile "$fx/scripts/foo/test_py.py" && pass "the trimmed Python suite compiles" || fail "trimmed Python suite does not compile"
if [ "$JS_OK" = 1 ]; then
  fx="$(newfx ct6js)"
  expect_refusal "a JS title shared by two tests is refused without an occurrence" "$fx" 'scripts/foo/js.test.mjs\tgroup > twin\n' 'ambiguous'
  expect_refusal "an unparseable JS file is refused" "$fx" 'scripts/foo/broken.test.mjs\tanything\n' 'unparseable'
  expect_refusal "a JS title with the wrong describe path is refused" "$fx" 'scripts/foo/js.test.mjs\tcut me\n' 'no test of that exact title'
  tool "$fx" "$(cuts 'scripts/foo/js.test.mjs\tgroup > cut me\n')" --apply --verify-suite
  if [ "$RC" -eq 0 ] && ! grep -q 'cut me' "$fx/scripts/foo/js.test.mjs" && grep -q "keeps this one" "$fx/scripts/foo/js.test.mjs" && [ "$(git_fx "$fx" diff --numstat | awk '{print $1 "/" $2}')" = "0/1" ]; then pass "a JS test is cut by its describe-path title, diff exactly one line, verified"; else fail "js cut rc=$RC: $OUT"; fi
  node --check "$fx/scripts/foo/js.test.mjs" && pass "the trimmed JS suite parses" || fail "trimmed JS suite does not parse"
else
  skip "JS/TS cases: no @babel/parser install in scripts/lint/landmines (bun install --frozen-lockfile there makes it)"
fi
fx="$(newfx ct6x)"
tool "$fx" "$(cuts 'scripts/foo/js.test.mjs\tgroup > cut me\n')" --apply
if [ "$JS_OK" = 0 ] && [ "$RC" -eq 1 ] && printf '%s' "$OUT" | grep -qF 'no @babel/parser'; then pass "with no parser a JS cut is refused, never guessed"; elif [ "$JS_OK" = 1 ]; then pass "parser present: the no-parser refusal is not reachable here"; else fail "no-parser rc=$RC: $OUT"; fi

echo "== CT7 shortcut counts, and a refusal applies nothing"
fx="$(newfx ct7)"
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\t\tkill-after\n')" --apply --count-list scripts/lint/shell-lint-baseline.tsv
if [ "$RC" -eq 0 ] && grep -qF 'scripts/foo/test-rows.sh	kill-after	1' "$fx/scripts/lint/shell-lint-baseline.tsv"; then pass "the (suite, tag) count drops by one"; else fail "count list rc=$RC: $OUT; $(cat "$fx/scripts/lint/shell-lint-baseline.tsv")"; fi
fx="$(newfx ct7b)"
expect_refusal "a tag with no count list is refused" "$fx" 'scripts/foo/test-rows.sh\tadds one and one\t\tkill-after\n' 'no --count-list was given'
fx="$(newfx ct7c)"
expect_refusal "one refused cut stops the valid cuts beside it" "$fx" 'scripts/foo/test-lone.sh\tWHOLE-FILE\nscripts/foo/test-rows.sh\tadds one and one\nscripts/trusted/test-guard.sh\tWHOLE-FILE\n' 'a trust-path suite is never deleted'

echo "== $failures failure(s)"
[ "$failures" -eq 0 ]
