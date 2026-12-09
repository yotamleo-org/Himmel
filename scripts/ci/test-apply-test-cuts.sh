#!/usr/bin/env bash
# Promise: the cut tool deletes only what a cut list names, refuses everything it cannot prove safe, and its dry run is the diff it then applies.
# Layer: static scan and table test on the tool's own fixtures (no product code, no network).
# Nearest existing test: scripts/ci/test-suite-tiers.sh lints the suite tables a cut edits; it never runs a cut, so it cannot hold the tool's refusals.
# Seen failing: each refusal row goes red when its check is removed from apply-test-cuts.py (mutation run recorded in the PR).
# Deterministic: a scratch tree per case, no fixed wait, no network, same result from the main checkout and a worktree; a missing JS parser is reported as SKIP.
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

unset CUT_TOOL_PARSER_DIR CUT_TOOL_MAX_SCAN_BYTES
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
  printf "export const WIRED = [{ script: 'p.sh', source: 'plugin' }];\n" > "$fx/scripts/hooks/wire-plugin-hook-bash.mjs"
  mkdir -p "$fx/scripts/sib" "$fx/scripts/bar" "$TMP/outside"
  printf '^scripts/sib/guard\\.sh$\n' >> "$fx/scripts/ci/ci-trust-paths.txt"
  printf 'x=1\n' > "$fx/scripts/sib/guard.sh"
  printf 'process.exit(0);\n' > "$fx/scripts/sib/guard.test.mjs"
  printf '#!/usr/bin/env bash\necho "1 passed"\n' > "$fx/scripts/foo/test-same.sh"
  printf '#!/usr/bin/env bash\necho "1 passed"\n' > "$fx/scripts/bar/test-same.sh"
  printf 'see test-same.sh for the check\n' > "$fx/scripts/foo/NOTES.md"
  printf '#!/usr/bin/env bash\necho "1 passed"\n' > "$TMP/outside/test-out.sh"
  ln -s "$TMP/outside" "$fx/scripts/out"
  ln -s trusted "$fx/scripts/alias"
  cat > "$fx/scripts/foo/test-state.sh" <<'EOS'
#!/usr/bin/env bash
dir="$(cd "$(dirname "$0")" && pwd)"
if [ -e "$dir/.ran" ]; then echo "dirty: an earlier run left state"; exit 1; fi
: > "$dir/.ran"
pass=0
check() {
  if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass + 1)); else echo "FAIL: $1"; fail=$((fail + 1)); fi
}
check "state row one" 1 1
check "state row two" 2 2
echo "$pass passed"
[ "${fail:-0}" -eq 0 ]
EOS
  sed 's/state row/second state row/' "$fx/scripts/foo/test-state.sh" > "$fx/scripts/foo/test-state2.sh"
  cat > "$fx/scripts/foo/test-tmpdir.sh" <<'EOS'
#!/usr/bin/env bash
case "${TMPDIR:-/tmp}" in */himmel_tmp/run.*) ;; *) echo "FAIL: TMPDIR=${TMPDIR:-unset} is outside himmel_tmp/run.*"; exit 1 ;; esac
pass=0
check() { if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass + 1)); fi; }
check "tmpdir row one" 1 1
check "tmpdir row two" 2 2
echo "$pass passed"
EOS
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
unset zz
check "assigning expansion" 1 "${zz:=1}"
for n in 1 2; do
  check "inner loop case" 1 1
  check "its neighbour" 1 1
done
true && for n in 1 2; do
  check "compound loop case" 1 1
  check "its other neighbour" 1 1
done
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
  cat > "$fx/scripts/foo/test-assign.sh" <<'EOS'
#!/usr/bin/env bash
setx() { : "${LEAK:=1}"; if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1"; fi; }
arith() { if [ "$2" = "$3" ]; then echo "PASS: $1 $(( leak = 5 ))"; else echo "FAIL: $1"; fi; }
setx "assigns by default" 1 1
arith "assigns in arithmetic" 1 1
EOS
  cat > "$fx/scripts/foo/test-arr.sh" <<'EOS'
#!/usr/bin/env bash
values=()
arrset() { : "${values[0]:=ready}"; if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1"; fi; }
cmpx() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1"; fi; }
i=0
arrset "array assign helper" 1 1
cmpx "subscript side effect" 1 "${values[i++]}"
cmpx "first label" "second label" 1
EOS
  cat > "$fx/scripts/foo/test-loopcall.sh" <<'EOS'
#!/usr/bin/env bash
cmpx() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1"; fi; }
run_row() {
  cmpx "looped row" 1 1
}
for n in 1 2; do run_row; done
EOS
  cat > "$fx/scripts/foo/test-tap.sh" <<'EOS'
#!/usr/bin/env bash
tapok() { echo "ok - $1"; }
tapskip() { echo "ok - $1 # SKIP unavailable"; }
tapok "active"
tapskip "deferred"
EOS
  cat > "$fx/scripts/foo/test-link.sh" <<'EOS'
#!/usr/bin/env bash
d="$(cd "$(dirname "$0")" && pwd)"
if [ -e "$d/data/.marker" ]; then echo "FAIL: dirty, an earlier run left a marker"; exit 1; fi
: > "$d/data/.marker"
check() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1"; fi; }
check "link row" 1 1
check "other row" 1 1
EOS
  ln -s "$fx/scripts/foo/fixtures" "$fx/scripts/foo/data"
  cat > "$fx/scripts/foo/bind.test.mjs" <<'EOS'
function test(name) { globalThis.ready = name; }
test('initialize state');
EOS
  cat > "$fx/scripts/foo/unk.test.mjs" <<'EOS'
import { describe, test } from 'node:test';
const group = 'math';
describe(group, () => { test('adds', () => {}); });
describe('math', () => { test('adds', () => {}); });
EOS
  cat > "$fx/scripts/foo/expr.test.mjs" <<'EOS'
import { describe, test } from 'node:test';
describe('group', () => test('same', () => {}));
describe('group', () => { test('same', () => {}); });
EOS
  cat > "$fx/scripts/foo/assert.test.ts" <<'EOS'
import { test } from 'node:test';

const n = <number>3;
test('typed', () => { void n; });
test('typed twin', () => {});
EOS
  cat > "$fx/scripts/foo/asi.test.mjs" <<'EOS'
import { test } from 'node:test';
console.log('setup')
test('mid', () => {});
[1].forEach(() => {});
EOS
  cat > "$fx/scripts/foo/test_py.py" <<'EOS'
import sys
import unittest


class TestMath(unittest.TestCase):
    def test_add(self):
        self.assertEqual(1 + 1, 2)

    def test_sub(self):
        print("diagnostic: skipped=5", file=sys.stderr)
        self.assertEqual(2 - 1, 1)

    def test_dup(self):
        self.assertEqual(1, 1)

    def test_dup(self):
        self.assertEqual(2, 2)


class TestSkip(unittest.TestCase):
    @unittest.skip("never runs")
    def test_skipped(self):
        self.assertTrue(False)

    def test_other(self):
        self.assertTrue(True)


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

FX=""
newfx() {
  FX="$TMP/$1"
  mkdir -p "$FX"
  mkfix "$FX" >/dev/null 2>&1 || fail "fixture $1 did not build"
}

OUT=""
RC=0
tool() {
  local root="$1" list="$2"
  shift 2
  OUT="$(python3 -I "$TOOL" --root "$root" --cut-list "$list" "$@" 2>&1)"
  RC=$?
}
cuts() { local f="$TMP/cuts.$RANDOM$RANDOM"; printf '%b' "$1" > "$f"; printf '%s' "$f"; }
clean() {
  local st
  st="$(git_fx "$1" status --porcelain)" || return 1
  [ -z "$st" ]
}

expect_refusal() {
  local name="$1" root="$2" list needle="$4"
  list="$(cuts "$3")"
  tool "$root" "$list" --apply
  if [ "$RC" -eq 1 ] && grep -qF -- "$needle" <<<"$OUT"; then pass "$name"; else fail "$name -> rc=$RC, output lacks '$needle': $OUT"; fi
  if clean "$root"; then pass "$name: the tree is untouched"; else fail "$name: the tree changed"; fi
}

echo "== CT1 dry run writes nothing; the plan equals the applied change"
newfx ct1; fx="$FX"
list="$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\nscripts/foo/test-rows.sh\tadds one and one\nscripts/foo/test-rows.sh\tadds two and two\nscripts/foo/test_py.py\tTestMath.test_sub\n')"
tool "$fx" "$list" --plan-json "$TMP/plan1.json"
if [ "$RC" -eq 0 ] && grep -qF 'DRY RUN' <<<"$OUT" && grep -qF 'DELETE FILE   scripts/foo/test-lone.sh' <<<"$OUT"; then pass "dry run exits 0 and names the file to delete"; else fail "dry run rc=$RC: $OUT"; fi
grep -qF 'REMOVE        scripts/foo/test-rows.sh :: adds one and one' <<<"$OUT" && pass "dry run names the row" || fail "dry run lacks the row line"
grep -qF 'TABLE EDIT    scripts/ci/suite-tiers.tsv: remove scripts/foo/test-lone.sh' <<<"$OUT" && pass "dry run names the table entry" || fail "dry run lacks the table entry"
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
newfx ct2; fx="$FX"
tool "$fx" "$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\n')" --apply --count-list scripts/lint/shell-lint-baseline.tsv
[ "$RC" -eq 0 ] && pass "a clean whole-file cut applies" || fail "whole-file cut rc=$RC: $OUT"
[ ! -e "$fx/scripts/foo/test-lone.sh" ] && pass "the suite is deleted" || fail "the suite still exists"
! grep -q 'test-lone' "$fx/scripts/ci/suite-tiers.tsv" "$fx/scripts/ci/suite-durations.tsv" "$fx/scripts/lint/shell-lint-baseline.tsv" && pass "its rows are gone from the tier, duration and baseline lists" || fail "a list still names the deleted suite"
grep -q 'test-rows.sh' "$fx/scripts/ci/suite-tiers.tsv" && grep -q 'test-rows.sh' "$fx/scripts/ci/suite-durations.tsv" && grep -q 'test-rows.sh' "$fx/scripts/lint/shell-lint-baseline.tsv" && pass "other suites' rows stay" || fail "another suite's row was removed"
[ -f "$fx/scripts/foo/fixtures/data.txt" ] && pass "the shared test data is not deleted" || fail "shared test data was deleted"
grep -qF 'scripts/foo/fixtures/data.txt' <<<"$OUT" && pass "the data file is listed as an unused-helper candidate" || fail "no candidate listed: $OUT"
grep -qF 'scripts/foo/helper.sh' <<<"$OUT" && fail "an unrelated file was listed as a candidate" || pass "an unrelated file is not listed"

echo "== CT3 whole-file refusals"
newfx ct3; fx="$FX"
expect_refusal "a trust-path suite is refused" "$fx" 'scripts/trusted/test-guard.sh\tWHOLE-FILE\n' 'a trust-path suite is never deleted'
expect_refusal "a core trust-path suite is refused" "$fx" 'scripts/core/test-core.sh\tWHOLE-FILE\n' 'a trust-path suite is never deleted'
expect_refusal "a suite the tier table marks trust-path is refused" "$fx" 'scripts/foo/test-tp.sh\tWHOLE-FILE\n' 'marks it trust-path'
expect_refusal "the pair of a wired hook is refused" "$fx" 'scripts/hooks/test-block-x.sh\tWHOLE-FILE\n' 'paired suite of the wired hook block-x.sh'
expect_refusal "a file not named like a test is refused" "$fx" 'scripts/foo/helper.sh\tWHOLE-FILE\n' 'not named like a test'
expect_refusal "a suite still named by a surviving file is refused" "$fx" 'scripts/foo/test-whole.sh\tWHOLE-FILE\n' 'still name the deleted suite'
grep -qF 'scripts/foo/README.md:1' <<<"$OUT" && pass "the dangling reference is named by file and line" || fail "dangling reference not located: $OUT"
expect_refusal "a missing suite is refused" "$fx" 'scripts/foo/test-nope.sh\tWHOLE-FILE\n' 'no such file'
expect_refusal "a line number is never a target" "$fx" 'scripts/foo/test-rows.sh\t12\n' 'a line number is never a target'

echo "== CT4 shell rows: only compare-only rows are cut"
newfx ct4; fx="$FX"
expect_refusal "a label on two lines is refused" "$fx" 'scripts/foo/test-rows.sh\tdup label here\n' 'appears on 2 lines'
expect_refusal "a row with a subshell is refused" "$fx" 'scripts/foo/test-rows.sh\tuses a subshell\n' 'command substitution'
expect_refusal "a row with an unquoted substitution is refused" "$fx" 'scripts/foo/test-rows.sh\tunquoted substitution\n' "shell operator '('"
expect_refusal "a row with a backtick substitution is refused" "$fx" 'scripts/foo/test-rows.sh\tbacktick substitution\n' 'command substitution'
expect_refusal "a row with a pipe is refused" "$fx" 'scripts/foo/test-rows.sh\tpipes something\n' "shell operator '|'"
expect_refusal "a row whose helper runs its arguments is refused" "$fx" 'scripts/foo/test-rows.sh\truns a program\n' 'does not only compare'
expect_refusal "a row of a helper the suite does not define is refused" "$fx" 'scripts/foo/test-rows.sh\tunknown helper row\n' 'not defined exactly once'
expect_refusal "a row that continues on the next line is refused" "$fx" 'scripts/foo/test-rows.sh\ta continued row\n' 'continues on the next'
expect_refusal "a label that is not in the file is refused" "$fx" 'scripts/foo/test-rows.sh\tno such row\n' 'appears on 0 lines'
expect_refusal "a helper that assigns through a default expansion is refused" "$fx" 'scripts/foo/test-assign.sh\tassigns by default\n' 'assigns a variable or an array element'
expect_refusal "a helper that assigns inside arithmetic expansion is refused" "$fx" 'scripts/foo/test-assign.sh\tassigns in arithmetic\n' 'inside $(( ))'
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\nscripts/foo/test-rows.sh\tadds three and three\n')" --apply
if [ "$RC" -eq 0 ] && ! grep -q 'adds one and one' "$fx/scripts/foo/test-rows.sh" && ! grep -q 'adds three' "$fx/scripts/foo/test-rows.sh" && grep -q 'adds two and two' "$fx/scripts/foo/test-rows.sh"; then pass "two compare-only rows are cut and the row between them stays"; else fail "compare-only cut rc=$RC: $OUT"; fi
[ "$(git_fx "$fx" diff --numstat | awk '{print $1 "/" $2}')" = "0/2" ] && pass "the diff is exactly the two removed lines" || fail "unexpected diff: $(git_fx "$fx" diff --numstat)"
bash -n "$fx/scripts/foo/test-rows.sh" && pass "the trimmed suite still parses" || fail "trimmed suite has a syntax error"

echo "== CT4b row and test cuts never touch a trust-path suite"
newfx ct4b; fx="$FX"
expect_refusal "a row of a pattern-matched trust-path suite is refused" "$fx" 'scripts/trusted/test-guard.sh\tany row\n' 'a trust-path suite is never trimmed'
expect_refusal "a row of a core trust-path suite is refused" "$fx" 'scripts/core/test-core.sh\tany row\n' 'a trust-path suite is never trimmed'
expect_refusal "a test of a sibling of a trust-path file is refused" "$fx" 'scripts/sib/guard.test.mjs\tany test\n' 'a trust-path suite is never trimmed'
expect_refusal "a row of a suite the tier table marks trust-path is refused" "$fx" 'scripts/foo/test-tp.sh\tany row\n' 'never trims it'

echo "== CT4c an unreadable suite is a refusal, not a crash"
newfx ct4c; fx="$FX"
chmod 000 "$fx/scripts/foo/test-rows.sh"
if [ -r "$fx/scripts/foo/test-rows.sh" ]; then
  skip "an unreadable suite is refused (this user reads mode-000 files)"
else
  tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --apply
  if [ "$RC" -eq 1 ] && grep -qF 'REFUSED' <<<"$OUT" && ! grep -qF 'Traceback' <<<"$OUT"; then pass "an unreadable suite is refused with a REFUSED line and no crash"; else fail "unreadable suite rc=$RC: $OUT"; fi
fi
chmod 644 "$fx/scripts/foo/test-rows.sh"

echo "== CT9 findings of the CodeRabbit review"
newfx ct9; fx="$FX"
expect_refusal "a helper that assigns an array element through a default expansion is refused" "$fx" 'scripts/foo/test-arr.sh\tarray assign helper\n' 'assigns a variable or an array element'
expect_refusal "a row argument whose array subscript has a side effect is refused" "$fx" 'scripts/foo/test-arr.sh\tsubscript side effect\n' 'array subscript with a side effect'
expect_refusal "two cuts that resolve to the same row are refused" "$fx" 'scripts/foo/test-arr.sh\tfirst label\nscripts/foo/test-arr.sh\tsecond label\n' 'already selected'
expect_refusal "a row whose function is called from a loop on one line is refused" "$fx" 'scripts/foo/test-loopcall.sh\tlooped row\n' 'called more than once'
if [ "$JS_OK" = 1 ]; then
  expect_refusal "a local helper that happens to be called test is not a test" "$fx" 'scripts/foo/bind.test.mjs\tinitialize state\n' 'no test of that exact title'
  expect_refusal "a suite whose title is not a plain string may hold the cut title" "$fx" 'scripts/foo/unk.test.mjs\tmath > adds\n' 'not a plain string'
  expect_refusal "a test in an expression-bodied suite callback counts toward ambiguity" "$fx" 'scripts/foo/expr.test.mjs\tgroup > same\n' 'ambiguous'
  expect_refusal "an expression-bodied test cannot be removed" "$fx" 'scripts/foo/expr.test.mjs\tgroup > same\t1\n' 'cannot be removed safely'
  expect_refusal "a JS cut that would join the statements around it is refused" "$fx" 'scripts/foo/asi.test.mjs\tmid\n' 'join the statement before it'
  newfx ct9ts; fx="$FX"
  tool "$fx" "$(cuts 'scripts/foo/assert.test.ts\ttyped twin\n')" --apply
  if [ "$RC" -eq 0 ] && ! grep -q 'typed twin' "$fx/scripts/foo/assert.test.ts" && grep -q "test('typed'" "$fx/scripts/foo/assert.test.ts"; then pass "a .ts suite with an angle-bracket type assertion parses and its test is cut"; else fail "ts cut rc=$RC: $OUT"; fi
  newfx ct9e; fx="$FX"
  tool "$fx" "$(cuts 'scripts/foo/expr.test.mjs\tgroup > same\t2\n')" --apply
  if [ "$RC" -eq 0 ] && [ "$(grep -c "test('same'" "$fx/scripts/foo/expr.test.mjs")" = 1 ] && grep -q "=> test('same'" "$fx/scripts/foo/expr.test.mjs"; then pass "the block-bodied test is occurrence 2 and is cut, the expression-bodied one stays"; else fail "occurrence 2 cut rc=$RC: $OUT"; fi
else
  skip "JS cases of the review group: no @babel/parser install"
fi

newfx ct9t; fx="$FX"
printf 'scripts/foo/test-user.sh\tlocal\tcovered by scripts/foo/test-lone.sh\n' >> "$fx/scripts/ci/suite-tiers.tsv"
git_fx "$fx" commit -q -am tier-mention
expect_refusal "a table row that only mentions the cut suite in its reason is kept and the mention reported" "$fx" 'scripts/foo/test-lone.sh\tWHOLE-FILE\n' 'suite-tiers.tsv:'

newfx ct9r; fx="$FX"
mkdir -p "$fx/scripts/run"
printf 'cd scripts/foo && bash test-same.sh\n' > "$fx/scripts/run/runner.sh"
git_fx "$fx" add -A
git_fx "$fx" commit -q -m runner
expect_refusal "a bare reference from a distant runner to a twin-named suite is reported" "$fx" 'scripts/foo/test-same.sh\tWHOLE-FILE\n' 'scripts/run/runner.sh:1'

newfx ct9p; fx="$FX"
tool "$fx" "$(cuts 'scripts/foo/test-tap.sh\tdeferred\n')" --verify-suite
if [ "$RC" -eq 1 ] && grep -qF 'fell by 0' <<<"$OUT"; then pass "a skipped TAP line is not a pass, so cutting it is caught by the count"; else fail "tap skip rc=$RC: $OUT"; fi

newfx ct9l; fx="$FX"
tool "$fx" "$(cuts 'scripts/foo/test-link.sh\tlink row\n')" --verify-suite
if [ "$RC" -eq 0 ] && grep -qF 'verified green' <<<"$OUT" && [ ! -e "$fx/scripts/foo/fixtures/.marker" ] && clean "$fx"; then pass "a tracked link into the checkout is remapped into the scratch copy, so no run leaves state in the checkout"; else fail "link remap rc=$RC: $OUT"; fi

newfx ct9g; fx="$FX"
head_before="$(git_fx "$fx" rev-parse HEAD)"
list="$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')"
OUT="$(GIT_DIR="$fx/.git" GIT_WORK_TREE="$fx" python3 -I "$TOOL" --root "$fx" --cut-list "$list" --verify-suite --pass-regex '(\d+) passed' 2>&1)"
RC=$?
if [ "$RC" -eq 0 ] && [ "$head_before" = "$(git_fx "$fx" rev-parse HEAD)" ] && clean "$fx"; then pass "caller GIT_DIR and GIT_WORK_TREE never reach the checkout through scratch verification"; else fail "git env rc=$RC: $OUT"; fi

newfx ct9w; fx="$FX"
chmod 444 "$fx/scripts/foo/test-state2.sh"
if [ -w "$fx/scripts/foo/test-state2.sh" ]; then
  skip "partial apply: this user writes read-only files"
else
  tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\nscripts/foo/test-state2.sh\tsecond state row one\n')" --apply
  if [ "$RC" -eq 1 ] && grep -qF 'not writable' <<<"$OUT" && clean "$fx"; then pass "a target that cannot be written stops the apply before any file changes"; else fail "partial apply rc=$RC: $OUT"; fi
fi
chmod 644 "$fx/scripts/foo/test-state2.sh"

newfx ct9j; fx="$FX"
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --plan-json "$fx/scripts/foo/test-rows.sh"
if [ "$RC" -eq 1 ] && grep -qF 'never written over it' <<<"$OUT" && clean "$fx"; then pass "a plan report is never written over a checkout file"; else fail "plan-json alias rc=$RC: $OUT"; fi

newfx ct9c; fx="$FX"
OUT="$(python3 -I - "$TOOL" "$fx" <<'PYEOF' 2>&1
import importlib.util, sys
spec = importlib.util.spec_from_file_location("cuts", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
tree, report, _ = m.build_plan(sys.argv[2], m.parse_cut_list("scripts/foo/test-rows.sh\tadds one and one\n"), [], [])
with open(sys.argv[2] + "/scripts/foo/test-rows.sh", "a") as f:
    f.write("# edited meanwhile\n")
try:
    m.apply_plan(tree)
    print("APPLIED")
except m.Refusal as e:
    print("REFUSED", e)
PYEOF
)"
if grep -qF 'changed on disk after the plan read it' <<<"$OUT" && grep -q 'edited meanwhile' "$fx/scripts/foo/test-rows.sh" && grep -q 'adds one and one' "$fx/scripts/foo/test-rows.sh"; then pass "a file edited between the plan and the apply is never overwritten"; else fail "concurrent edit: $OUT"; fi

echo "== CT5 --verify-suite"
newfx ct5; fx="$FX"
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --verify-suite --pass-regex '(\d+) passed'
if [ "$RC" -eq 0 ] && grep -qF 'verified green before and after, pass count' <<<"$OUT"; then pass "a one-row cut verifies green both times with the count down by one"; else fail "verify rc=$RC: $OUT"; fi
clean "$fx" && pass "verification alone writes nothing" || fail "verification changed the tree"
list="$(cuts 'scripts/foo/test-rows.sh\tdouble counted row\n')"
tool "$fx" "$list" --apply --verify-suite --pass-regex '(\d+) passed'
if [ "$RC" -eq 1 ] && grep -qF 'fell by 2, not by the 1 row(s) cut' <<<"$OUT" && clean "$fx"; then pass "a count mismatch refuses with --apply and leaves the file as it was"; else fail "mismatch rc=$RC: $OUT"; fi

echo "== CT6 Python and JS/TS tests by parser"
newfx ct6; fx="$FX"
expect_refusal "a Python title shared by two tests is refused without an occurrence" "$fx" 'scripts/foo/test_py.py\tTestMath.test_dup\n' 'ambiguous'
expect_refusal "a Python test that does not exist is refused" "$fx" 'scripts/foo/test_py.py\tTestMath.test_nope\n' 'no test of that exact name'
expect_refusal "a Python occurrence past the last twin is refused" "$fx" 'scripts/foo/test_py.py\tTestMath.test_dup\t3\n' 'only 2 exist'
tool "$fx" "$(cuts 'scripts/foo/test_py.py\tTestMath.test_sub\n')" --apply --verify-suite
if [ "$RC" -eq 0 ] && ! grep -q 'test_sub' "$fx/scripts/foo/test_py.py" && grep -q 'def test_add' "$fx/scripts/foo/test_py.py"; then pass "a Python test is cut by name, verified green with the count down by one"; else fail "python cut rc=$RC: $OUT"; fi
tool "$fx" "$(cuts 'scripts/foo/test_py.py\tTestMath.test_dup\t2\n')" --apply
if [ "$RC" -eq 1 ] && grep -qF 'share the name' <<<"$OUT" && [ "$(grep -c 'def test_dup' "$fx/scripts/foo/test_py.py")" = 2 ]; then pass "cutting only the last of two same-name Python tests is refused, since it would expose the shadowed one"; else fail "python shadow cut rc=$RC: $OUT"; fi
tool "$fx" "$(cuts 'scripts/foo/test_py.py\tTestMath.test_dup\t1\nscripts/foo/test_py.py\tTestMath.test_dup\t2\n')" --apply
if [ "$RC" -eq 0 ] && ! grep -q 'def test_dup' "$fx/scripts/foo/test_py.py"; then pass "cutting every same-name Python definition together is accepted"; else fail "python twin cut rc=$RC: $OUT"; fi
python3 -I -m py_compile "$fx/scripts/foo/test_py.py" && pass "the trimmed Python suite compiles" || fail "trimmed Python suite does not compile"
if [ "$JS_OK" = 1 ]; then
  newfx ct6js; fx="$FX"
  expect_refusal "a JS title shared by two tests is refused without an occurrence" "$fx" 'scripts/foo/js.test.mjs\tgroup > twin\n' 'ambiguous'
  expect_refusal "an unparseable JS file is refused" "$fx" 'scripts/foo/broken.test.mjs\tanything\n' 'unparseable'
  expect_refusal "a JS title with the wrong describe path is refused" "$fx" 'scripts/foo/js.test.mjs\tcut me\n' 'no test of that exact title'
  tool "$fx" "$(cuts 'scripts/foo/js.test.mjs\tgroup > cut me\n')" --apply --verify-suite
  if [ "$RC" -eq 0 ] && ! grep -q 'cut me' "$fx/scripts/foo/js.test.mjs" && grep -q "keeps this one" "$fx/scripts/foo/js.test.mjs" && [ "$(git_fx "$fx" diff --numstat | awk '{print $1 "/" $2}')" = "0/1" ]; then pass "a JS test is cut by its describe-path title, diff exactly one line, verified"; else fail "js cut rc=$RC: $OUT"; fi
  node --check "$fx/scripts/foo/js.test.mjs" && pass "the trimmed JS suite parses" || fail "trimmed JS suite does not parse"
else
  skip "JS/TS cases: no @babel/parser install in scripts/lint/landmines (bun install --frozen-lockfile there makes it)"
fi
newfx ct6x; fx="$FX"
mkdir -p "$TMP/noparser"
CUT_TOOL_PARSER_DIR="$TMP/noparser" tool "$fx" "$(cuts 'scripts/foo/js.test.mjs\tgroup > cut me\n')" --apply
if [ "$RC" -eq 1 ] && grep -qF 'no @babel/parser' <<<"$OUT" && clean "$fx"; then pass "with no parser a JS cut is refused, never guessed"; else fail "no-parser rc=$RC: $OUT"; fi

echo "== CT8 path canonicalisation, symlinks, loops and scan limits"
newfx ct8; fx="$FX"
expect_refusal "the same test listed with and without occurrence 1 is refused" "$fx" 'scripts/foo/test_py.py\tTestMath.test_sub\nscripts/foo/test_py.py\tTestMath.test_sub\t1\n' 'listed twice'
expect_refusal "a suite reached through an in-tree symlink is refused, whatever its spelling" "$fx" 'scripts/alias/test-guard.sh\tWHOLE-FILE\n' 'through a symlink'
expect_refusal "a suite behind a symlinked directory is refused" "$fx" 'scripts/out/test-out.sh\tWHOLE-FILE\n' 'outside the checkout'
expect_refusal "a noncanonical spelling of a trust-path suite is refused" "$fx" './scripts/trusted/test-guard.sh\tWHOLE-FILE\n' 'clean repo-relative path'
tool "$fx" "$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\n')" --apply --list ./scripts/ci/suite-tiers.tsv
if [ "$RC" -eq 1 ] && grep -qF 'clean repo-relative path' <<<"$OUT" && clean "$fx"; then pass "a list path spelled with ./ is refused"; else fail "dot-slash list rc=$RC: $OUT"; fi
expect_refusal "a doubled slash in a suite path is refused" "$fx" 'scripts//trusted/test-guard.sh\tWHOLE-FILE\n' 'clean repo-relative path'
newfx ct8c; fy="$FX"
printf 'run scripts/bar/test-same.sh, not the other one\n' > "$fy/scripts/foo/NOTES.md"
git_fx "$fy" commit -q -am notes
tool "$fy" "$(cuts 'scripts/foo/test-same.sh\tWHOLE-FILE\n')" --apply
if [ "$RC" -eq 0 ] && [ ! -e "$fy/scripts/foo/test-same.sh" ] && [ -e "$fy/scripts/bar/test-same.sh" ]; then pass "a full path to the surviving twin is not a reference to the deleted suite"; else fail "twin path rc=$RC: $OUT"; fi
newfx ct8d; fz="$FX"
cp "$fz/scripts/ci/suite-durations.tsv" "$TMP/outside/durations.tsv"
rm "$fz/scripts/ci/suite-durations.tsv"
ln -s "$TMP/outside/durations.tsv" "$fz/scripts/ci/suite-durations.tsv"
git_fx "$fz" add -A
git_fx "$fz" commit -q -m symlinked-list
digest() { python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1"; }
before_sha="$(digest "$TMP/outside/durations.tsv")" || fail "hashing the external file failed"
after_sha=""
tool "$fz" "$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\n')" --apply
if [ "$RC" -eq 1 ] && grep -qF 'resolves outside the checkout' <<<"$OUT" && after_sha="$(digest "$TMP/outside/durations.tsv")" && [ -n "$before_sha" ] && [ "$after_sha" = "$before_sha" ] && [ -e "$fz/scripts/foo/test-lone.sh" ]; then pass "a suite list that is a symlink out of the checkout is refused and left alone"; else fail "symlinked list rc=$RC: $OUT"; fi
tool "$fx" "$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\n')" --apply --list ../elsewhere.txt
if [ "$RC" -eq 1 ] && grep -qF 'not a clean repo-relative path' <<<"$OUT" && clean "$fx"; then pass "a list path that leaves the checkout is refused"; else fail "outside list rc=$RC: $OUT"; fi
expect_refusal "a .test.mjs sibling of a trust-path file is refused" "$fx" 'scripts/sib/guard.test.mjs\tWHOLE-FILE\n' 'sibling of the trust-path file'
expect_refusal "a row with an assigning expansion is refused" "$fx" 'scripts/foo/test-rows.sh\tassigning expansion\n' 'assigning parameter expansion'
expect_refusal "a row inside a loop is refused" "$fx" 'scripts/foo/test-rows.sh\tinner loop case\n' 'inside a loop'
expect_refusal "a row inside a loop opened after && is refused" "$fx" 'scripts/foo/test-rows.sh\tcompound loop case\n' 'inside a loop'
expect_refusal "a basename shared with a surviving suite still finds a sibling-file reference" "$fx" 'scripts/foo/test-same.sh\tWHOLE-FILE\n' 'scripts/foo/NOTES.md:1'
tool "$fx" "$(cuts 'scripts/foo/test_py.py\tTestSkip.test_skipped\n')" --apply --verify-suite
if [ "$RC" -eq 1 ] && grep -qF 'fell by 0' <<<"$OUT" && clean "$fx"; then pass "a skipped Python test is not a pass: cutting it fails the count and writes nothing"; else fail "skipped test rc=$RC: $OUT"; fi
newfx ct8b; fx="$FX"
tool "$fx" "$(cuts 'scripts/foo/test-state.sh\tstate row one\nscripts/foo/test-state2.sh\tsecond state row one\n')" --verify-suite
if [ "$RC" -eq 0 ] && [ "$(grep -cF 'verified green before and after' <<<"$OUT")" = 2 ]; then pass "two suites that leave the same state behind both verify, each run on its own scratch copy"; else fail "state suite rc=$RC: $OUT"; fi
if bash -c '. "$1" && himmel_tmp_root' _ "$SRC_ROOT/scripts/lib/himmel-tmp.sh" >/dev/null 2>&1; then
  tl="$(cuts 'scripts/foo/test-tmpdir.sh\ttmpdir row one\n')"
  OUT="$(env -u TMPDIR -u HIMMEL_TMP_ROOT python3 -I "$TOOL" --root "$fx" --cut-list "$tl" --verify-suite 2>&1)"; RC=$?
  if [ "$RC" -eq 0 ] && grep -qF 'verified green before and after' <<<"$OUT"; then pass "a suite that needs a disk run dir verifies green when the caller has no TMPDIR"; else fail "no TMPDIR rc=$RC: $OUT"; fi
  OUT="$(env -u HIMMEL_TMP_ROOT TMPDIR=/tmp python3 -I "$TOOL" --root "$fx" --cut-list "$tl" --verify-suite 2>&1)"; RC=$?
  if [ "$RC" -eq 0 ] && grep -qF 'verified green before and after' <<<"$OUT"; then pass "a suite that needs a disk run dir verifies green when the caller's TMPDIR is outside one"; else fail "outside TMPDIR rc=$RC: $OUT"; fi
else
  skip "no disk temp root on this machine, so the run-dir rows are not run"
fi
CUT_TOOL_MAX_SCAN_BYTES=10 tool "$fx" "$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\n')"
if [ "$RC" -eq 1 ] && grep -qF 'could not read' <<<"$OUT"; then pass "a file the reference scan cannot read refuses the deletion"; else fail "unscannable rc=$RC: $OUT"; fi
rm -f "$fx/scripts/ci/suite-tiers.tsv"
tool "$fx" "$(cuts 'scripts/foo/test-lone.sh\tWHOLE-FILE\n')"
if [ "$RC" -eq 1 ] && grep -qF 'suite-tiers.tsv is unreadable' <<<"$OUT"; then pass "an unreadable tier table refuses a whole-file cut"; else fail "no tier table rc=$RC: $OUT"; fi
git_fx "$fx" checkout -q -- scripts/ci/suite-tiers.tsv
rm -f "$fx/scripts/hooks/wire-plugin-hook-bash.mjs"
tool "$fx" "$(cuts 'scripts/hooks/test-block-x.sh\tWHOLE-FILE\n')"
if [ "$RC" -eq 1 ] && grep -qF 'wire-plugin-hook-bash.mjs is unreadable' <<<"$OUT"; then pass "an unreadable hook wiring file refuses a hook-suite deletion"; else fail "no wiring rc=$RC: $OUT"; fi

echo "== CT7 shortcut counts, and a refusal applies nothing"
newfx ct7; fx="$FX"
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\t\tkill-after\n')" --apply --count-list scripts/lint/shell-lint-baseline.tsv
if [ "$RC" -eq 0 ] && grep -qF 'scripts/foo/test-rows.sh	kill-after	1' "$fx/scripts/lint/shell-lint-baseline.tsv"; then pass "the (suite, tag) count drops by one"; else fail "count list rc=$RC: $OUT; $(cat "$fx/scripts/lint/shell-lint-baseline.tsv")"; fi
newfx ct7b; fx="$FX"
expect_refusal "a tag with no count list is refused" "$fx" 'scripts/foo/test-rows.sh\tadds one and one\t\tkill-after\n' 'no --count-list was given'
newfx ct7c; fx="$FX"
expect_refusal "one refused cut stops the valid cuts beside it" "$fx" 'scripts/foo/test-lone.sh\tWHOLE-FILE\nscripts/foo/test-rows.sh\tadds one and one\nscripts/trusted/test-guard.sh\tWHOLE-FILE\n' 'a trust-path suite is never deleted'

echo "== CT9 --regret-manifest writes the cuts file standing-table.py regret reads"
ST="$SRC_ROOT/scripts/measurements/standing-table.py"
newfx ct9; fx="$FX"
printf '#!/usr/bin/env bash\n# covers scripts/foo/helper.sh\necho "1 passed"\n' > "$fx/scripts/foo/test-names.sh"
git_fx "$fx" add -A
git_fx "$fx" commit -q -m names
M="$TMP/regret.tsv"
list="$(cuts 'scripts/foo/test-names.sh\tWHOLE-FILE\nscripts/foo/test-rows.sh\tadds one and one\nscripts/foo/test-rows.sh\tadds two and two\n')"
tool "$fx" "$list" --regret-manifest "$M" --batch B9
want="$(printf 'B9\tscripts/foo/test-names.sh\tPENDING\tPENDING\tscripts/foo/helper.sh\nB9\tscripts/foo/test-rows.sh\tPENDING\tPENDING\tscripts/foo/lib.sh\n')"
if [ "$RC" -eq 0 ] && [ "$(cat "$M")" = "$want" ] && clean "$fx"; then pass "a dry run writes one row per cut suite, PENDING commit and date, product files from the suite text"; else fail "manifest rc=$RC: $OUT; $(cat "$M" 2>&1)"; fi
printf '[]\n' > "$TMP/nofixes.jsonl"
out="$(python3 -I "$ST" regret --cuts "$M" --fixes "$TMP/nofixes.jsonl" --repo-dir "$fx" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && grep -qF 'PENDING' <<<"$out"; then pass "regret refuses a manifest whose commit and date are still PENDING"; else fail "PENDING regret rc=$rc: $out"; fi
tool "$fx" "$list" --apply --regret-manifest "$M" --batch B9 --cut-commit abc1234 --cut-date 2026-12-09
want="$(printf 'B9\tscripts/foo/test-names.sh\tabc1234\t2026-12-09\tscripts/foo/helper.sh\nB9\tscripts/foo/test-rows.sh\tabc1234\t2026-12-09\tscripts/foo/lib.sh\n')"
if [ "$RC" -eq 0 ] && [ "$(cat "$M")" = "$want" ] && [ ! -e "$fx/scripts/foo/test-names.sh" ]; then pass "an applied whole-file cut still names the files its deleted suite named"; else fail "applied manifest rc=$RC: $OUT; $(cat "$M" 2>&1)"; fi
printf '{"pr":300,"title":"fix(foo): helper.sh crashes","merged_at":"2026-12-12T08:00:00Z","files":["scripts/foo/helper.sh"]}\n{"pr":301,"title":"fix(bar): unrelated","merged_at":"2026-12-12T09:00:00Z","files":["scripts/bar/other.sh"]}\n' > "$TMP/fixes9.jsonl"
out="$(python3 -I "$ST" regret --cuts "$M" --fixes "$TMP/fixes9.jsonl" --repo-dir "$fx" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -qE '^B9	scripts/foo/test-names.sh	300	' <<<"$out" && ! grep -qF '	301	' <<<"$out" && grep -qF '# batch B9: 2 cuts, 1 with a later fix PR' <<<"$out"; then pass "regret accepts the filled manifest and lists the later fix of the named file"; else fail "filled regret rc=$rc: $out"; fi

newfx ct9b; fx="$FX"
list="$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')"
for case in "no batch|--regret-manifest $TMP/m1.tsv|--batch" \
            "a bad batch|--regret-manifest $TMP/m1.tsv --batch a/b|--batch" \
            "a bad commit|--regret-manifest $TMP/m1.tsv --batch B1 --cut-commit xyz|--cut-commit" \
            "a bad date|--regret-manifest $TMP/m1.tsv --batch B1 --cut-date 12-09-2026|--cut-date" \
            "a batch without a manifest|--batch B1|need --regret-manifest"; do
  IFS='|' read -r name args needle <<<"$case"
  read -r -a argv <<<"$args"
  tool "$fx" "$list" "${argv[@]}"
  if [ "$RC" -eq 2 ] && grep -qF -- "$needle" <<<"$OUT" && [ ! -e "$TMP/m1.tsv" ] && clean "$fx"; then pass "$name is a usage error and writes nothing"; else fail "$name rc=$RC: $OUT"; fi
done
tool "$fx" "$list" --regret-manifest "$fx/scripts/foo/test-rows.sh" --batch B1
if [ "$RC" -eq 1 ] && grep -qF -- '--regret-manifest' <<<"$OUT" && grep -qF 'never written over it' <<<"$OUT" && clean "$fx"; then pass "a manifest is never written over a checkout file"; else fail "manifest alias rc=$RC: $OUT"; fi
rm -f "$TMP/m2.tsv"
tool "$fx" "$(cuts 'scripts/trusted/test-guard.sh\tWHOLE-FILE\n')" --regret-manifest "$TMP/m2.tsv" --batch B1
if [ "$RC" -eq 1 ] && [ ! -e "$TMP/m2.tsv" ]; then pass "a refused cut list writes no manifest"; else fail "refused manifest rc=$RC: $OUT"; fi

tool "$fx" "$list" --plan-json "$TMP/same.json" --regret-manifest "$TMP/same.json" --batch B1
if [ "$RC" -eq 2 ] && grep -qF 'the same file' <<<"$OUT" && [ ! -e "$TMP/same.json" ]; then pass "--plan-json and --regret-manifest naming one file is a usage error"; else fail "same file rc=$RC: $OUT"; fi
rm -f "$TMP/m3.tsv"
chmod 444 "$fx/scripts/foo/test-rows.sh"
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --apply --regret-manifest "$TMP/m3.tsv" --batch B1
chmod 644 "$fx/scripts/foo/test-rows.sh"
if [ "$RC" -eq 1 ] && grep -qF 'not writable' <<<"$OUT" && [ ! -e "$TMP/m3.tsv" ]; then pass "an apply that fails leaves no manifest for cuts that never happened"; else fail "failed apply rc=$RC: $OUT"; fi

tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --apply --regret-manifest "$TMP/no-such-dir/m4.tsv" --batch B1
if [ "$RC" -eq 2 ] && grep -qF 'nothing was applied' <<<"$OUT" && clean "$fx"; then pass "an unwritable manifest destination stops the run before any cut is applied"; else fail "unwritable manifest rc=$RC: $OUT"; fi

mkdir -p "$TMP/mdir"
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --apply --regret-manifest "$TMP/mdir" --batch B1
if [ "$RC" -eq 2 ] && grep -qF 'nothing was applied' <<<"$OUT" && clean "$fx"; then pass "a manifest destination that is a directory stops the run before any cut is applied"; else fail "directory manifest rc=$RC: $OUT"; fi
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --apply --regret-manifest "$TMP/m5.tsv" --batch B1
if [ "$RC" -eq 0 ] && [ -s "$TMP/m5.tsv" ] && ! compgen -G "$TMP/m5.tsv.*" >/dev/null; then pass "a published manifest leaves no staging file"; else fail "staging file rc=$RC: $OUT"; fi

newfx ct9c; fx="$FX"
printf 'keep me\n' > "$fx/scripts/foo/out.tsv.tmp"
git_fx "$fx" add -A
git_fx "$fx" commit -q -m tmpfile
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --regret-manifest "$fx/scripts/foo/out.tsv" --batch B1
if [ "$RC" -eq 0 ] && [ "$(cat "$fx/scripts/foo/out.tsv.tmp")" = 'keep me' ] && [ -s "$fx/scripts/foo/out.tsv" ]; then pass "a tracked file beside the manifest is never used as its staging file"; else fail "tmp clobber rc=$RC: $OUT"; fi
rm -f "$fx/scripts/foo/out.tsv"
( umask 077; tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds one and one\n')" --regret-manifest "$TMP/um.tsv" --batch B1; [ "$RC" -eq 0 ] ) || fail "umask manifest run failed"
if [ -n "$(find "$TMP/um.tsv" -perm 600)" ]; then pass "a manifest written under umask 077 is mode 600, not widened"; else fail "manifest mode is not 600 under umask 077"; fi
printf 'old\n' > "$TMP/ro.tsv"
chmod 444 "$TMP/ro.tsv"
tool "$fx" "$(cuts 'scripts/foo/test-rows.sh\tadds two and two\n')" --apply --regret-manifest "$TMP/ro.tsv" --batch B1
chmod 644 "$TMP/ro.tsv"
if [ "$RC" -eq 2 ] && grep -qF 'nothing was applied' <<<"$OUT" && clean "$fx"; then pass "an existing read-only manifest stops the run before any cut is applied"; else fail "read-only manifest rc=$RC: $OUT"; fi

echo "== $failures failure(s)"
[ "$failures" -eq 0 ]
