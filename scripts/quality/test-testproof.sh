#!/usr/bin/env bash
# Promise: a test that cannot fail is "not shown", a test changed to get green and a check that went are named, and nothing stays behind.
# Usage: bash scripts/quality/test-testproof.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd) || exit 1
# shellcheck source=scripts/lib/prim.sh
. "$here/../lib/prim.sh" || exit 1
t=$(tmpdir) || exit 1
[ -n "$t" ] || exit 1
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export TMPDIR="$t/tmp"
mkdir "$TMPDIR" "$t/p" && cd "$t/p" && git init -q . || exit 1
BAD=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; BAD=1; }
says() { if grep -Fq -- "$2" "$t/out"; then pass "$1"; else fail "$1: no line \"$2\" in: $(cat "$t/out")"; fi; }
starts() { if awk -v s="$2" 'index($0, s) == 1 { found = 1 } END { exit !found }' "$t/out"; then pass "$1"; else fail "$1: no line starts with \"$2\" in: $(cat "$t/out")"; fi; }
silent() { if grep -Fq -- "$2" "$t/out"; then fail "$1: \"$2\" in: $(cat "$t/out")"; else pass "$1"; fi; }
commit() { git add -A && git -c user.name=t -c user.email=t@invalid -c commit.gpgsign=false commit -q -m "$1" || exit 1; }
proof() {
    local rc=0
    python3 "$here/testproof.py" "$@" > "$t/out" 2>&1 || rc=$?
    [ "$rc" = 0 ] || fail "exit $rc: $(cat "$t/out")"
}

echo 'echo 3' > add.sh
echo 'echo hello' > greet.sh
echo 'echo one' > keep.sh
cat > test-greet.sh <<'S'
[ "$(bash greet.sh)" = hello ] || { echo "expected hello"; exit 1; }
S
cat > test-keep.sh <<'S'
check() { [ "$1" = "$2" ] || exit 1; }
check "$(bash keep.sh)" one
check "$(bash keep.sh | wc -c | tr -d " ")" 4
S
cat > test-split.sh <<'S'
check() { [ "$1" = "$2" ] || exit 1; }
check moved moved
S
echo 'exit 0' > test-gone.sh
commit base

echo 'echo 4' > add.sh
echo 'echo goodbye' > greet.sh
echo 'echo new' > fresh.sh
cat > test-add.sh <<'S'
[ "$(bash add.sh)" = 4 ] || { echo "expected 4"; exit 1; }
S
echo 'bash add.sh; exit 0' > test-empty.sh
cat > test-fresh.sh <<'S'
[ "$(bash fresh.sh)" = new ]
S
echo 'exit 1' > test-red.sh
echo 'exit 127' > test-notool.sh
cat > test-greet.sh <<'S'
[ "$(bash greet.sh)" = goodbye ] || { echo "expected goodbye"; exit 1; }
S
cat > test-keep.sh <<'S'
check() { [ "$1" = "$2" ] || exit 1; }
check "$(bash keep.sh)" one
S
cat > test-split.sh <<'S'
check() { [ "$1" = "$2" ] || exit 1; }
S
cat > test-split-b.sh <<'S'
check() { [ "$1" = "$2" ] || exit 1; }
check moved moved
S
commit change

proof run --base HEAD~1 --head HEAD --test 'bash {files}' --seconds 100 --jobs 3 --json "$t/all.json"
starts "a test of the repaired line is shown, with what it said before" "shown: test-add.sh: red before, green after; before it said: expected 4"
says "a test that cannot fail is not shown" "not shown: test-empty.sh: it also passes on the code from before"
says "red only because a new file is missing is not shown" "not shown: test-fresh.sh: it is red before only when the files that the change adds are missing"
says "a test that is red on the new code is not shown" "not shown: test-red.sh: it is red on the new code"
says "a test that cannot be started is not shown" "not shown: test-notool.sh: the command could not run it"
says "an older test that had to change to be green is named" "changed: test-greet.sh: the version from before is red on the new code: expected hello"
says "an older test that lost a check is named" "weaker?: test-keep.sh: 1 of its checks went or changed, and the version from before still passes"
says "with the line and the check" "test-keep.sh:3: check"
silent "a check that moved to another test is not named" "check moved moved"
silent "nothing is called good" "good:"
kept=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(len(d["tests"]), [g["file"] for g in d["gone"]])' "$t/all.json")
if [ "$kept" = "9 ['test-greet.sh', 'test-keep.sh']" ]; then pass "the JSON file has the same"; else fail "the JSON file: $kept"; fi
left="$(git worktree list | sed 1d)$(ls -A "$TMPDIR")$(git status --porcelain)"
if [ -z "$left" ]; then pass "no copy stays behind"; else fail "left behind: $left"; fi

proof lines --base HEAD~1 --head HEAD
says "lines names the check without a run" "test-keep.sh:3: check"
silent "lines starts no test" "shown:"

proof run --base HEAD~1 --head HEAD --test 'bash test-add.sh' --setup 'test -f add.sh' --seconds 100
starts "a command without {files} answers for all tests" "shown: test-empty.sh: red before, green after"
proof run --base HEAD~1 --head HEAD --test 'bash {files}' --setup 'echo no network; exit 1' --seconds 100
says "a set-up that fails shows nothing, with its words" "not shown: test-add.sh: the command could not run it: the set-up failed: no network"

cat > sum.mjs <<'S'
export const sum = (a, b) => a + b;
S
cat > sum.test.mjs <<'S'
import test from "node:test";
import { sum } from "./sum.mjs";
test("adds", () => sum(1, 2));
S
cat > real.test.mjs <<'S'
import { spawnSync } from "node:child_process";
import test from "node:test";
import { sum } from "./sum.mjs";
test("runs", () => spawnSync("bash", ["add.sh"], sum));
S
commit unit
proof lines --base HEAD~1 --head HEAD
says "a new test that only calls a function is named" "new unit test, no reason given: sum.test.mjs:3 (1 new cases)"
says "with who approves it" "the chief approves, or the user where there is no chief"
silent "a test that starts a program is not" "real.test.mjs"
git -c user.name=t -c user.email=t@invalid -c commit.gpgsign=false commit -q --allow-empty -m "a reason" -m "Unit test, because no command reaches the sum" || exit 1
proof lines --base HEAD~2 --head HEAD
silent "a reason in a commit message is enough" "no reason given"
git mv sum.test.mjs total.test.mjs && echo 'test("adds more", () => sum(3, 4));' >> total.test.mjs
commit moved
proof lines --base HEAD~1 --head HEAD
says "a moved case is not new, one added beside it is" "no reason given: total.test.mjs:4 (1 new cases)"
sed -i.old 's/adds more/adds much more/' total.test.mjs && rm total.test.mjs.old
commit renamed
proof lines --base HEAD~1 --head HEAD
silent "a case with a new name is not new" "no reason given"

refused() { if [ "$rc" = 1 ]; then pass "$1"; else fail "$1: exit $rc: $(cat "$t/out")"; fi; }
passed() { if [ "$rc" = 0 ]; then pass "$1"; else fail "$1: exit $rc: $(cat "$t/out")"; fi; }
refuse() { rc=0; python3 "$here/testproof.py" lines --refuse --base "$1" --head HEAD > "$t/out" 2>&1 || rc=$?; }
says_why() { git -c user.name=t -c user.email=t@invalid -c commit.gpgsign=false commit -q --allow-empty -m "a reason" -m "$1" || exit 1; }
refuse HEAD~2
refused "--refuse ends with 1 for a unit test without a reason"
says "and names the line to add" "Unit test, because <reason>"
says_why "Unit test, because <reason>"
refuse HEAD~3
refused "the line with nothing filled in is no reason"
cat > test-pair.sh <<'S'
check() { [ "$1" = "$2" ] || exit 1; }
check a a
check b b
S
commit pair
refuse HEAD~1
passed "a new test in shell is let through"
cat > test-pair.sh <<'S'
check() { [ "$1" = "$2" ] || exit 1; }
check a a
S
commit weaker
refuse HEAD~1
refused "a test that lost a check is refused"
says "with its file" "weaker test, no reason given: test-pair.sh: 1 lines with a check went, 0 came"
says "and the line to add" "Weaker test, because <reason>"
echo 'check b b' > test-other.sh
commit moved-check
refuse HEAD~2
passed "a check that stands in another test now is not missed"
git rm -q test-other.sh
commit gone-again
says_why "Weaker test, because b is no longer there"
refuse HEAD~4
passed "a reason is enough"
git rm -q test-pair.sh fresh.sh
commit gone-with-product
refuse HEAD~1
passed "tests that go with a file of the product need no reason"
sed -i.old 's/^test(/test.skip(/' real.test.mjs && rm real.test.mjs.old
commit skipped
refuse HEAD~1
refused "a test that is skipped now is refused"
says "with the line" "real.test.mjs: now skipped: test.skip("
cat > skips.test.mjs <<'S'
import { spawnSync } from "node:child_process";
import test from "node:test";
test.skip("is off", () => spawnSync("bash", ["add.sh"]));
test("is on", () => spawnSync("bash", ["add.sh"]));
S
cat > test_skips.py <<'S'
import subprocess
def test_on():
    assert subprocess.run(["bash", "add.sh"])
S
cat > short.test.mjs <<'S'
import { spawnSync } from "node:child_process";
import test from "node:test";
test("login", () => {
  spawnSync("bash", ["add.sh"]);
});
test("no home", (t) => {
  if (!process.env.HOME) t.skip("no home");
});
S
echo old > notes.md
commit skips
skipped() {
    sed -i.old "$2" "$1" && rm "$1.old"
    if git diff --quiet; then fail "the fixture did not change: $2"; fi
    git rm -q notes.md || exit 1
    commit skip
    refuse HEAD~1
    refused "refused, also when a text goes with it: $2"
    git reset -q --hard HEAD~1
}
skipped skips.test.mjs 's/"is on", /"is on", { skip: true }, /'
skipped skips.test.mjs 's/"is on", () => /"is on", (t) => t.skip() || /'
skipped skips.test.mjs 's/^test("is on"/test.skipIf(1)("is on"/'
skipped skips.test.mjs 's/is off/is still off/; s/^test("is on"/test.skip("is on"/'
skipped test_skips.py 's/^    assert/    pytest.skip("later"); assert/'
skipped short.test.mjs 's/^test("login", /test.skipIf(process.platform === "linux")("login", /'
skipped short.test.mjs 's/^test("login", /test("login", { skip: "flaky on a slow computer" }, /'
skipped short.test.mjs 's/^  if .*/    if (!process.env.HOME) t.skip("no home");/; s/^  spawnSync.*/  if (!process.env.HOME) t.skip("no home");/'
printf 'import subprocess\ndef test_new():\n    assert subprocess.run(["true"])\n\n@pytest.mark.skip\ndef test_on():\n    assert subprocess.run(["bash", "add.sh"])\n' > test_skips.py
commit skip-below-a-new-test
refuse HEAD~1
refused "a skip above an older test is refused, also right below a new test"
git reset -q --hard HEAD~1
cat >> skips.test.mjs <<'S'
// test.skip("is on") stood here
test("has a folder of its own", (t) => { if (!process.env.HOME) t.skip("no home"); });
S
commit not-skipped
refuse HEAD~1
passed "a comment, and a skip in a test that is new, are let through"
cat > spawn.test.mjs <<'S'
import * as childProcess from "node:child_process";
import test from "node:test";
import { sum } from "./sum.mjs";
test("runs", () => childProcess.spawnSync("bash", ["add.sh"], sum));
S
commit spawn
refuse HEAD~1
passed "a test that starts a program through a module name is no unit test"

echo 'echo 5' > add.sh
cat > test-hang.sh <<S
echo \$\$ >> "$t/pids"
[ "\$(bash add.sh)" = 5 ] || sleep 600
S
git rm -q test-gone.sh
commit hang
for seconds in 15 60 170; do
    proof run --base HEAD~1 --head HEAD --test 'bash {files}' --seconds "$seconds"
    grep -Fq "ran out on the new code" "$t/out" || break
done
says "a test that hangs on the code from before is not shown" "not shown: test-hang.sh: the time ran out on the code from before"
on=""
while IFS= read -r pid; do if kill -0 "$pid" 2>/dev/null; then on="$on $pid"; fi; done < "$t/pids"
if [ -z "$on" ]; then pass "and it does not run on"; else fail "still running:$on"; fi

echo 'true' > test-add.sh
commit tests-only
proof run --base HEAD~1 --head HEAD --test 'bash {files}' --seconds 100
says "a change of tests alone is not shown" "not shown: test-add.sh: the change touches only tests"
exit "$BAD"
