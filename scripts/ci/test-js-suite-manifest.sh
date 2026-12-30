#!/usr/bin/env bash
# selector: tree-scan
# shellcheck disable=SC2016  # single-quoted needles are literal ci.yml text
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WRITER="$ROOT/scripts/ci/js-suite-manifest.mjs"
REPORTER="$ROOT/scripts/ci/node-suite-reporter.mjs"
CAPTURE="$ROOT/scripts/ci/fixtures/js-suite-manifest/vitest-5.1.0-report.json"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
fails=0
ok()   { echo "ok - $1"; }
bad()  { echo "FAIL - $1" >&2; fails=$((fails + 1)); }
skip() { echo "SKIP - $1"; }

unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS

T=$(mktemp -d "${TMPDIR:-/tmp}/js-suite-manifest.XXXXXX") || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
REPO="$T/repo"
if ! { mkdir -p "$REPO" && git -C "$REPO" init -q && git -C "$REPO" config user.email t@t && git -C "$REPO" config user.name t; }; then
  echo "cannot create the fixture repo" >&2; exit 1
fi

put() { mkdir -p "$REPO/$(dirname "$1")" && printf '%s\n' "$2" > "$REPO/$1"; }
commit_all() { git -C "$REPO" add -A && git -C "$REPO" commit -qm fixtures; }

write_manifest() {
  local out="$1"; shift
  wrc=0
  (cd "$REPO" && node "$WRITER" --out "$out" "$@") > "$out.stdout" 2>&1 || wrc=$?
}

same_lines() {
  local name="$1" file="$2"; shift 2
  local want got
  want=$(printf '%s\n' "$@" | sed '/^$/d' | LC_ALL=C sort)
  got=$( { [ -f "$file" ] && cat "$file"; } | sed '/^$/d' | LC_ALL=C sort)
  if [ "$want" = "$got" ]; then ok "$name"
  else bad "$name: want [$(printf '%s' "$want" | tr '\n' ';')] got [$(printf '%s' "$got" | tr '\n' ';')]"; fi
}

one_notice() {
  local n
  n=$(grep -c '^::notice title=js-suite-mixed::' "$2" 2>/dev/null) || n=0
  if [ "$n" = 1 ] && grep -qxF "::notice title=js-suite-mixed::$3" "$2"; then ok "$1"
  else bad "$1: want one js-suite-mixed notice for $3, got $n"; fi
}

suite_re=$(sed -n "s/^suite_re='\(.*\)'$/\1/p" "$ROOT/scripts/cr/impacted-suites.sh")
if [ -z "$suite_re" ]; then
  bad "M0: cannot read suite_re from scripts/cr/impacted-suites.sh"
else
  hits=$(git -C "$ROOT" ls-files scripts/ci/fixtures | grep -E "$suite_re")
  if [ -z "$hits" ]; then ok "M0: no tracked file under scripts/ci/fixtures matches suite_re"
  else bad "M0: tracked fixture matches suite_re: $hits"; fi
fi

put node/pass.test.mjs "import test from 'node:test'; test('a', () => {});"
put node/fail.test.mjs "import test from 'node:test'; test('a', () => { throw new Error('x'); });"
put node/allskip.test.mjs "import test from 'node:test'; test.skip('a', () => {}); test('b', { skip: true }, () => {});"
put node/crash.test.mjs "throw new Error('boom at load');"
put node/empty.test.mjs "// no tests"
put node/describe-skip.test.mjs "import { describe, it } from 'node:test'; describe('d', () => { it.skip('x', () => {}); it('y', { skip: true }, () => {}); });"
put node/todo.test.mjs "import test from 'node:test'; test.todo('a'); test('b', { todo: true }, () => { throw new Error('x'); });"
put node/parent.test.mjs "import test from 'node:test'; test('p', async (t) => { await t.test('c', { skip: true }, () => {}); });"
put node/mixed.test.mjs "import test from 'node:test'; test('a', () => {}); test.skip('b', () => {});"
put wrapped/helper.mjs "import test from 'node:test'; export default (...args) => test(...args);"
put wrapped/pass.test.mjs "import test from './helper.mjs'; test('same', () => {});"
put wrapped/fail.test.mjs "import test from './helper.mjs'; test('same', () => { throw new Error('x'); });"
put wrapped/skip.test.mjs "import test from './helper.mjs'; test('same', { skip: true }, () => {});"
put wrapped/parent.test.mjs "import test from './helper.mjs'; test('same', async t => { await t.test('c', { skip: true }, () => {}); });"
put bun/pass.test.ts "import { test, expect } from 'bun:test'; test('a', () => { expect(1).toBe(1); });"
put bun/fail.test.ts "import { test, expect, describe } from 'bun:test'; test('ok', () => {}); describe('d', () => { test('bad', () => { expect(1).toBe(2); }); });"
put bun/allskip.test.ts "import { test } from 'bun:test'; test.skip('a', () => {}); test.skip('b', () => {});"
put bun/crash.test.ts "throw new Error('boom at load');"
put bun/empty.test.ts "export {};"
put bun/describe-skip.test.ts "import { describe, test } from 'bun:test'; describe('o', () => { describe('i', () => { test.skip('a', () => {}); }); });"
put bun/todo.test.ts "import { test } from 'bun:test'; test.todo('a');"
put bun/mixed.test.ts "import { describe, test } from 'bun:test'; describe('o', () => { describe('i', () => { test('a', () => {}); test.skip('b', () => {}); }); });"
put bunflaky/flaky.test.ts "import { test } from 'bun:test'; import { existsSync, writeFileSync } from 'node:fs'; test('flaky', () => { const m = process.env.FLAKY_MARKER as string; if (!existsSync(m)) { writeFileSync(m, '1'); throw new Error('first attempt'); } });"
put bunflaky/always.test.ts "import { test, expect } from 'bun:test'; test('always', () => { expect(1).toBe(2); });"
for f in passed failed skipped crash mixed skipif-todo; do put "vitest-capture/$f.test.ts" "// fixture named by the captured report"; done
put pkg/tests/a.test.ts "// tracked source a"
put pkg/tests/b.test.ts "// tracked source b"
put other/z.test.ts "// tracked source outside the report cwd"
commit_all || bad "fixture repo commit failed"

node_major=$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null) || node_major=0
if [ "${node_major:-0}" -lt 22 ]; then
  bad "M1: node ${node_major} is below 22, the lowest version CI runs the reporter on"
else
  (cd "$REPO" && node --test --test-reporter="$REPORTER" --test-reporter-destination="$T/node.jsonl" \
     --test-reporter=spec --test-reporter-destination=stdout "node/*.test.mjs") > "$T/node.log" 2>&1
  if grep -q '"name":"node/empty.test.mjs"\|"name":"empty.test.mjs"' "$T/node.jsonl" 2>/dev/null; then
    ok "M1: the empty file's event carries name equal to its file"
  else bad "M1: no event names the empty file by its file name"; fi
  write_manifest "$T/m1.txt" --report node "$T/node.jsonl" .
  if [ "$wrc" = 0 ]; then ok "M1: writer exit 0"; else bad "M1: writer exit $wrc: $(head -3 "$T/m1.txt.stdout")"; fi
  same_lines "M1: node pass/fail/all-skipped/crash/empty, describe-all-skipped, todo-only, all-skipped parent, mixed" "$T/m1.txt" \
    "partial" "ran 0 node/pass.test.mjs" "ran 1 node/fail.test.mjs" "skip node/allskip.test.mjs" "ran 1 node/crash.test.mjs" \
    "skip node/describe-skip.test.mjs" "skip node/todo.test.mjs" "skip node/parent.test.mjs" "ran 0 node/mixed.test.mjs"
  one_notice "M9 (node): mixed file reads ran 0 with one js-suite-mixed notice" "$T/m1.txt.stdout" node/mixed.test.mjs

  (cd "$REPO" && node --test --test-concurrency=2 --test-reporter="$REPORTER" \
     --test-reporter-destination="$T/wrapped.jsonl" wrapped/*.test.mjs) > "$T/wrapped.log" 2>&1
  write_manifest "$T/wrapped.txt" --report node "$T/wrapped.jsonl" .
  same_lines "M1: parallel tests declared by one helper count for their entry files" "$T/wrapped.txt" \
    "ran 0 wrapped/pass.test.mjs" "ran 1 wrapped/fail.test.mjs" "skip wrapped/skip.test.mjs" "skip wrapped/parent.test.mjs"
  if [ "$(tail -1 "$T/wrapped.jsonl")" = '{"complete":true}' ]; then
    ok "M1: a failing assertion still ends the report"
  else bad "M1: missing end record after a failing assertion"; fi
  sed '$d' "$T/wrapped.jsonl" > "$T/cut.jsonl"
  write_manifest "$T/cut.txt" --report node "$T/cut.jsonl" . --report node "$T/wrapped.jsonl" .
  same_lines "M1: a later complete report cannot hide a cut stream" "$T/cut.txt" \
    "partial" "ran 0 wrapped/pass.test.mjs" "ran 1 wrapped/fail.test.mjs" "skip wrapped/skip.test.mjs" "skip wrapped/parent.test.mjs"
fi

if command -v bun >/dev/null 2>&1; then
  (cd "$REPO/bun" && bun test --reporter=junit --reporter-outfile="$T/bun.xml" .) > "$T/bun.log" 2>&1
  write_manifest "$T/m2.txt" --report bun "$T/bun.xml" bun
  if [ "$wrc" = 0 ]; then ok "M2: writer exit 0"; else bad "M2: writer exit $wrc"; fi
  crash=()
  case "$(bun --version)" in 1.[0-4].*) ;; *) crash=("ran 1 bun/crash.test.ts") ;; esac
  same_lines "M2: bun pass/fail/all-skipped, nested describe, load crash (1.5.0 on) and empty, describe-all-skipped, todo-only, mixed" "$T/m2.txt" \
    "ran 0 bun/pass.test.ts" "ran 1 bun/fail.test.ts" ${crash[@]+"${crash[@]}"} "skip bun/allskip.test.ts" \
    "skip bun/describe-skip.test.ts" "skip bun/todo.test.ts" "ran 0 bun/mixed.test.ts"
  one_notice "M9 (bun): mixed file reads ran 0 with one js-suite-mixed notice" "$T/m2.txt.stdout" bun/mixed.test.ts
elif [ "${HIMMEL_REQUIRE_BUN_TEST:-}" = 1 ]; then
  bad "M2: bun is missing and HIMMEL_REQUIRE_BUN_TEST=1"
else
  skip "M2: bun not installed"
fi

if [ -r "$CAPTURE" ]; then
  sed "s|/CAPTURE_ROOT/vitest-capture|$REPO/vitest-capture|g" "$CAPTURE" > "$T/vitest.json"
  write_manifest "$T/m3.txt" --report vitest "$T/vitest.json" vitest-capture
  if [ "$wrc" = 0 ]; then ok "M3: writer exit 0"; else bad "M3: writer exit $wrc"; fi
  same_lines "M3: vitest passed/failed/all-skipped/load-crash, skipIf+todo, mixed" "$T/m3.txt" \
    "ran 0 vitest-capture/passed.test.ts" "ran 1 vitest-capture/failed.test.ts" "skip vitest-capture/skipped.test.ts" \
    "ran 1 vitest-capture/crash.test.ts" "skip vitest-capture/skipif-todo.test.ts" "ran 0 vitest-capture/mixed.test.ts"
  one_notice "M9 (vitest): mixed file reads ran 0 with one js-suite-mixed notice" "$T/m3.txt.stdout" vitest-capture/mixed.test.ts
  write_manifest "$T/m3b.txt" --report vitest "$CAPTURE" vitest-capture
  same_lines "M3: the placeholder report names no tracked path, so no line" "$T/m3b.txt"
  if bash "$ROOT/scripts/guardrails/leak-classes.sh" --files scripts/ci/fixtures/js-suite-manifest/vitest-5.1.0-report.json > "$T/leak.log" 2>&1; then
    ok "M3: leak-classes.sh passes on the tracked capture"
  else bad "M3: leak-classes.sh refuses the capture: $(head -3 "$T/leak.log")"; fi
else
  bad "M3: the vitest capture is missing: $CAPTURE"
fi

cat > "$T/m4.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<testsuites name="bun test" tests="3" failures="0" skipped="0">
  <testsuite name="pass.test.ts" file="pass.test.ts" tests="1" failures="0" skipped="0" />
  <testsuite name="untracked.test.ts" file="untracked.test.ts" tests="1" failures="0" skipped="0" />
  <testsuite name="outside.test.ts" file="../../outside.test.ts" tests="1" failures="0" skipped="0" />
</testsuites>
EOF
printf '{"testResults":[{"name":"%s","status":"passed","assertionResults":[{"status":"passed"}]},{"name":"%s","status":"passed","assertionResults":[{"status":"passed"}]}]}\n' \
  "$REPO/vitest-capture/passed.test.ts" "$REPO/vitest-capture/not-tracked.test.ts" > "$T/m4.json"
write_manifest "$T/m4.txt" --report bun "$T/m4.xml" bun --report vitest "$T/m4.json" .
same_lines "M4: a relative path under its cwd and an absolute path become repo-relative; untracked and outside paths drop" "$T/m4.txt" \
  "ran 0 bun/pass.test.ts" "ran 0 vitest-capture/passed.test.ts"

write_manifest "$T/m5.txt" --report node "$T/no-such-report.jsonl" .
if [ "$wrc" = 0 ] && grep -q '^::warning' "$T/m5.txt.stdout"; then ok "M5: a missing report exits 0 with a ::warning"
else bad "M5: missing report gave rc=$wrc, output: $(head -2 "$T/m5.txt.stdout")"; fi
same_lines "M5: a missing report marks the list partial and credits no files" "$T/m5.txt" "partial"

printf '{"file":"%s","name":"a","nesting":0,"fail":false,"kind":"test"}\n' "$REPO/node/pass.test.mjs" > "$T/m6a.jsonl"
printf '{"file":"%s","name":"a","nesting":0,"fail":true,"kind":"test"}\n' "$REPO/node/pass.test.mjs" > "$T/m6b.jsonl"
write_manifest "$T/m6.txt" --report node "$T/m6a.jsonl" . --report node "$T/m6b.jsonl" .
same_lines "M6: unfinished reports retain the failure and mark the list partial" "$T/m6.txt" "partial" "ran 1 node/pass.test.mjs"

if command -v bun >/dev/null 2>&1; then
  m7() {
    (cd "$REPO" && env -u GITHUB_ACTIONS -u GITHUB_STEP_SUMMARY \
      SUITE_FLAKE_LEDGER="$T/flake-ledger.jsonl" SUITE_FLAKE_REPO_ID=js-suite-manifest-fixture FLAKY_MARKER="$T/flaky.marker" \
      bash "$ROOT/scripts/ci/run-bun-tests.sh" "$1" "$1" --reporter=junit --reporter-outfile="$2") > "$T/m7.log" 2>&1
  }
  rc=0; m7 bunflaky/flaky.test.ts "$T/m7a.xml" || rc=$?
  if [ "$rc" = 0 ]; then ok "M7: a file that fails then passes on the retry: wrapper exits 0"; else bad "M7: flaky wrapper exit $rc: $(tail -3 "$T/m7.log")"; fi
  write_manifest "$T/m7a.txt" --report bun "$T/m7a.xml" .
  same_lines "M7: the retry's report replaces the first, so the flaky file reads ran 0" "$T/m7a.txt" "ran 0 bunflaky/flaky.test.ts"
  rc=0; m7 bunflaky/always.test.ts "$T/m7b.xml" || rc=$?
  if [ "$rc" != 0 ]; then ok "M7: an always-failing file: wrapper exits nonzero"; else bad "M7: always-failing wrapper exit 0"; fi
  write_manifest "$T/m7b.txt" --report bun "$T/m7b.xml" .
  same_lines "M7: an always-failing file reads ran 1" "$T/m7b.txt" "ran 1 bunflaky/always.test.ts"
elif [ "${HIMMEL_REQUIRE_BUN_TEST:-}" = 1 ]; then
  bad "M7: bun is missing and HIMMEL_REQUIRE_BUN_TEST=1"
else
  skip "M7: bun not installed"
fi

cat > "$T/m8.mjs" <<EOF
import reporter from '$REPORTER';
async function* source() {
  yield { type: 'test:enqueue', data: { file: '/x/a.test.mjs', name: '/x/a.test.mjs', nesting: 0 } };
  yield { type: 'test:summary', data: { file: '/x/a.test.mjs' } };
  yield { type: 'test:pass', data: null };
  yield { type: 'test:unknown-kind', data: {} };
  yield 'not an event';
  yield { type: 'test:pass', data: { file: '/x/a.test.mjs', name: 't', nesting: 0, details: { type: 'test' } } };
}
let out = '';
for await (const chunk of reporter(source())) out += chunk;
process.stdout.write(out);
EOF
rc=0; node "$T/m8.mjs" > "$T/m8.out" 2>&1 || rc=$?
if [ "$rc" = 0 ] && [ "$(grep -c . "$T/m8.out")" = 2 ] && grep -q '"file":"/x/a.test.mjs"' "$T/m8.out" && [ "$(tail -1 "$T/m8.out")" = '{"complete":true}' ]; then
  ok "M8: malformed and unknown events write nothing, never throw, and the readable event keeps its line"
else bad "M8: rc=$rc output: $(head -3 "$T/m8.out")"; fi
sed "s/yield 'not an event';/yield { type: 'test:fail', get data() { throw new Error('unreadable'); } };/" "$T/m8.mjs" > "$T/m8b.mjs"
rc=0; node "$T/m8b.mjs" > "$T/m8b.out" 2>&1 || rc=$?
if [ "$rc" != 0 ] && grep -q 'Error: unreadable' "$T/m8b.out"; then ok "M8: an event the reporter cannot read fails the run"
else bad "M8: an unreadable event: rc=$rc output: $(head -3 "$T/m8b.out")"; fi
grep -v 'test:enqueue' "$T/m8.mjs" > "$T/m8c.mjs"
rc=0; node "$T/m8c.mjs" > "$T/m8c.out" 2>&1 || rc=$?
if [ "$rc" = 1 ] && grep -qx 'node-suite-reporter: no test file reported its start' "$T/m8c.out"; then ok "M8: a run in which no file reported its start fails"
else bad "M8: no file reported its start: rc=$rc output: $(head -3 "$T/m8c.out")"; fi

cat > "$T/legacy.mjs" <<EOF
import reporter from '$REPORTER';
const file = 'wrapped/pass.test.mjs';
const events = [
  { type: 'test:enqueue', data: { file, name: file, nesting: 0 } },
  { type: 'test:fail', data: { file: 'node/crash.test.mjs', name: 'node/crash.test.mjs' } },
  { type: 'test:pass', data: { file: 'wrapped/helper.mjs', name: 'same', details: { type: 'test' } } },
  { type: 'test:summary', data: { file, counts: { tests: 1, suites: 0 } } },
];
for await (const chunk of reporter(events)) process.stdout.write(chunk);
EOF
(cd "$REPO" && node "$T/legacy.mjs") > "$T/legacy.jsonl" || bad "M8: legacy reporter failed"
write_manifest "$T/legacy.txt" --report node "$T/legacy.jsonl" .
same_lines "M8: without entryFile the summary excludes a preceding file failure" "$T/legacy.txt" \
  "ran 1 node/crash.test.mjs" "ran 0 wrapped/pass.test.mjs"

put ends/whole.test.mjs "import test from 'node:test'; test('a', () => {}); test.skip('b', () => {});"
put ends/skipped.test.mjs "import test from 'node:test'; test.skip('a', () => {});"
put ends/top.test.mjs "import test from 'node:test'; test('a', () => {}); process.exit(0);"
put ends/inside.test.mjs "import test from 'node:test'; test('a', () => {}); test('b', () => { process.exit(0); });"
put ends/hook.test.mjs "import test, { after } from 'node:test'; after(() => { process.exit(0); }); test('a', () => {});"
m13() {
  local want="$1" name="$2" f rc=0 got files=()
  shift 2
  for f in "$@"; do files+=("ends/$f.test.mjs"); done
  (cd "$REPO" && node --test --test-reporter="$REPORTER" --test-reporter-destination="$T/m13.jsonl" \
     --test-reporter=spec --test-reporter-destination=stdout "${files[@]}") > "$T/m13.log" 2>&1 || rc=$?
  got="$rc:$(sed -n 's#^node-suite-reporter: .*/ends/\([a-z]*\)\.test\.mjs did not report the end of its run$#\1#p' "$T/m13.log")"
  if [ "$got" = "$want" ]; then ok "M13: $name"
  else bad "M13: $name: exit code and files named: [$got], want [$want]"; fi
}
m13 '0:' "a file that reports its end passes" whole
m13 '0:' "a file with only skipped tests passes" skipped
m13 '0:' "several files that report their end pass" whole skipped
m13 '1:top' "a file without its end record fails the run (1)" top
m13 '1:inside' "a file without its end record fails the run (2)" inside
m13 '1:hook' "a file without its end record fails the run (3)" hook
m13 '1:inside' "one of several files without its end record fails the run and is the one named" whole inside skipped
write_manifest "$T/early.txt" --report node "$T/m13.jsonl" .
same_lines "M13: a file that never finished leaves the report partial" "$T/early.txt" "partial"

put ends/plain.test.mjs "console.log('ok');"
m14() {
  local actions="$1"
  (cd "$REPO" && GITHUB_ACTIONS="$actions" node --test --test-reporter="$REPORTER" --test-reporter-destination="$T/m14.jsonl" \
     --test-reporter=spec --test-reporter-destination=stdout ends/whole.test.mjs ends/plain.test.mjs) > "$T/m14.log" 2>&1
}
want='::error title=node-suite-reporter::ends/plain.test.mjs did not report the end of its run: it ran no node:test test, or its process ended early'
rc=0; m14 true || rc=$?
if [ "$rc" = 1 ] && [ "$(tail -n 1 "$T/m14.log")" = "$want" ]; then ok "M14: on GitHub the last line names the file and why the run is red"
else bad "M14: on GitHub: rc=$rc last line: $(tail -n 1 "$T/m14.log")"; fi
rc=0; m14 '' || rc=$?
grc=0; grep -q '^::error' "$T/m14.log" || grc=$?
if [ "$rc" = 1 ] && [ "$grc" = 1 ]; then ok "M14: outside GitHub no annotation line is printed"
else bad "M14: outside GitHub: rc=$rc grep=$grc"; fi

cat > "$T/m15.mjs" <<EOF
import reporter from '$REPORTER';
const files = process.argv[2] === 'odd' ? ['a%\r\nb.test.mjs'] : Array.from({ length: 2000 }, (_, i) => 'many/file-' + i + '.test.mjs');
const events = files.map((file) => ({ type: 'test:enqueue', data: { file, name: file, nesting: 0 } }));
process.stdout.write('');
for await (const chunk of reporter(events)) process.stdout.write(chunk);
process.on('exit', () => {
  const { user, system } = process.cpuUsage();
  process.stderr.write('cpu-ms ' + Math.round((user + system) / 1000) + '\\n');
});
EOF
want='::error title=node-suite-reporter::a%25%0D%0Ab.test.mjs did not report the end of its run: it ran no node:test test, or its process ended early'
rc=0; (cd "$REPO" && GITHUB_ACTIONS=true node "$T/m15.mjs" odd) > "$T/m15.out" 2> /dev/null || rc=$?
if [ "$rc" = 1 ] && [ "$(cat "$T/m15.out")" = "$want" ]; then ok "M15: a percent sign and a line break in a file name stay inside the one annotation"
else bad "M15: an odd file name: rc=$rc output: $(head -3 "$T/m15.out")"; fi
(cd "$REPO" && GITHUB_ACTIONS=true node "$T/m15.mjs" many 2> "$T/m16.err") | { sleep 3; cat; } > "$T/m16.out"
got=$(grep -c '^::error title=node-suite-reporter::many/file-[0-9]*\.test\.mjs did not report the end of its run: it ran no node:test test, or its process ended early$' "$T/m16.out")
if [ "$got" = 2000 ]; then ok "M15: a slow reader of a full pipe still gets every annotation"
else bad "M15: a slow reader got $got of 2000 annotations"; fi
cpu=$(sed -n 's/^cpu-ms \([0-9]*\)$/\1/p' "$T/m16.err")
if [ -n "$cpu" ] && [ "$cpu" -lt 1500 ]; then ok "M15: waiting for the slow reader takes little processor time"
else bad "M15: waiting for the slow reader took [$cpu] ms of processor time"; fi

m10_event() { printf '{"file":"%s","name":"t","nesting":0,"fail":%s,"kind":"test"}\n' "$REPO/pkg/dist/tests/$1" "$2"; }
m10_good_map() { put "pkg/dist/tests/$1.test.js.map" "{\"version\":3,\"sourceRoot\":\"\",\"sources\":[\"../../tests/$1.test.ts\"]}"; }
m10_rc0() {
  if [ "$wrc" = 0 ]; then ok "$1: writer exit 0"; return; fi
  case "$2" in
    "$T"/*) bad "$1: writer exit $wrc: $(head -3 "$2")" ;;
    *) bad "$1: writer exit $wrc" ;;
  esac
}
m10_good_map a
m10_good_map b
m10_event a.test.js false > "$T/m10a.jsonl"
echo '{"complete":true}' >> "$T/m10a.jsonl"
write_manifest "$T/m10a.txt" --report node "$T/m10a.jsonl" pkg
m10_rc0 M10a "$T/m10a.txt.stdout"
same_lines "M10a: a passing compiled test maps through its single-source map to the tracked source" "$T/m10a.txt" "ran 0 pkg/tests/a.test.ts"
m10_event a.test.js true > "$T/m10b.jsonl"
echo '{"complete":true}' >> "$T/m10b.jsonl"
write_manifest "$T/m10b.txt" --report node "$T/m10b.jsonl" pkg
m10_rc0 M10b "$T/m10b.txt.stdout"
same_lines "M10b: a failing compiled test reads ran 1 on the tracked source" "$T/m10b.txt" "ran 1 pkg/tests/a.test.ts"

m10_event nomap.test.js false > "$T/m11a.jsonl"
echo '{"complete":true}' >> "$T/m11a.jsonl"
write_manifest "$T/m11a.txt" --report node "$T/m11a.jsonl" pkg
m10_rc0 M11a "$T/m11a.txt.stdout"
same_lines "M11a: a compiled test with no map gives no line" "$T/m11a.txt"

put pkg/dist/tests/a.test.js.map '{"version":3,"sourceRoot":"","sources":["../../tests/a.test.ts","../../tests/b.test.ts"]}'
write_manifest "$T/m11b.txt" --report node "$T/m10a.jsonl" pkg
m10_rc0 M11b "$T/m11b.txt.stdout"
same_lines "M11b: a map naming two tracked sources gives no line" "$T/m11b.txt"

put pkg/tests/untracked.test.ts "// an existing source that git does not list"
put pkg/dist/tests/a.test.js.map '{"version":3,"sourceRoot":"","sources":["../../tests/untracked.test.ts"]}'
write_manifest "$T/m11c.txt" --report node "$T/m10a.jsonl" pkg
m10_rc0 M11c "$T/m11c.txt.stdout"
same_lines "M11c: a map whose single source is untracked gives no line" "$T/m11c.txt"

put pkg/dist/tests/a.test.js.map 'this is not json'
write_manifest "$T/m11d.txt" --report node "$T/m10a.jsonl" pkg
m10_rc0 M11d "$T/m11d.txt.stdout"
same_lines "M11d: a map that is not JSON gives no line" "$T/m11d.txt"
grep -q '^::warning' "$T/m11d.txt.stdout"; m11d_rc=$?
case "$m11d_rc" in
  1) ok "M11d: a bad map raises no ::warning" ;;
  0) bad "M11d: a bad map raised a ::warning" ;;
  *) bad "M11d: could not read the writer's stdout (grep rc $m11d_rc)" ;;
esac

put pkg/dist/tests/a.test.js.map '{"version":3,"sourceRoot":"","sources":["../../../other/z.test.ts"]}'
write_manifest "$T/m11e.txt" --report node "$T/m10a.jsonl" pkg
m10_rc0 M11e "$T/m11e.txt.stdout"
same_lines "M11e: a map whose single source is tracked but outside the report's cwd gives no line" "$T/m11e.txt"

{ m10_event a.test.js false; m10_event b.test.js false; echo '{"complete":true}'; } > "$T/m11f.jsonl"
for badmap in 'null' '{"sources":"x"}' '{"sources":null}'; do
  put pkg/dist/tests/a.test.js.map "$badmap"
  write_manifest "$T/m11f.txt" --report node "$T/m11f.jsonl" pkg
  m10_rc0 "M11f ($badmap)" "$T/m11f.txt.stdout"
  same_lines "M11f ($badmap): one file's wrong-shape map never removes another file's line" "$T/m11f.txt" "ran 0 pkg/tests/b.test.ts"
done

m10_good_map a
ln -s "$REPO/pkg" "$T/pkglink"
write_manifest "$T/m11g.txt" --report node "$T/m10a.jsonl" "$T/pkglink"
m10_rc0 M11g "$T/m11g.txt.stdout"
same_lines "M11g: a report cwd reached through a symlink still contains the mapped source" "$T/m11g.txt" "ran 0 pkg/tests/a.test.ts"

stripped="$(sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]][[:space:]]*#.*$//' "$CI_YML")"
job_block() { awk -v j="$1" '$0 == "  " j ":" {f=1; next} f && /^  [a-zA-Z_-]+:/ {f=0} f' <<< "$stripped"; }
step_of() {
  job_block "$1" | awk -v s="$2" '
    /^      - / { if (hit) exit; buf = "" }
    { buf = buf $0 "\n"; if (index($0, s)) hit = 1 }
    END { if (hit) printf "%s", buf }'
}
unquote() { sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//"; }
nodecond="!(needs.plan.result == 'success' && needs.plan.outputs.run_node_suites == 'false')"
other=$(job_block other-js-suites)
parts=$(sed -n 's/^        pkg: \[\(.*\)\]$/\1/p' <<< "$other" | tr ',' ' ')
for pair in api:api bun:api judge:judge claude-hud:plugins statechart:plugins; do
  part=${pair#*:}
  step=$(step_of other-js-suites "--label other-js-suites/${pair%:*} --")
  if [[ " $parts " == *" $part "* ]] && grep -qF "matrix.pkg == '$part'" <<< "$step"; then
    ok "W1 other-js-suites: ${pair%:*} runs in the $part matrix entry"
  else bad "W1 other-js-suites: ${pair%:*} needs the $part matrix entry and condition"; fi
done
for job in lanes-and-trust-suites hook-lib-suites observability-and-himmelctl-suites bun-suites node-suites other-js-suites; do
  blk=$(job_block "$job")
  if grep -qF 'mkdir -p "$RUNNER_TEMP/js-suite-report"' <<< "$blk"; then ok "W1 $job: has the report-dir mkdir step"
  else bad "W1 $job: no mkdir -p \"\$RUNNER_TEMP/js-suite-report\" step"; fi
  wstep=$(step_of "$job" 'scripts/ci/js-suite-manifest.mjs')
  if grep -qF '|| echo "::warning title=js-suite-manifest::' <<< "$wstep" && grep -qF '!cancelled()' <<< "$wstep"; then
    ok "W1 $job: writer step runs if !cancelled() and ends in || echo ::warning"
  else bad "W1 $job: writer step missing, or lacks !cancelled() / || echo ::warning"; fi
  ustep=$(step_of "$job" 'name: js-suite-manifest-')
  if grep -q 'actions/upload-artifact@' <<< "$ustep" && grep -qE '^[[:space:]]+overwrite: true$' <<< "$ustep" && grep -qF '!cancelled()' <<< "$ustep"; then
    ok "W1 $job: upload step with overwrite: true, if !cancelled()"
  else bad "W1 $job: no js-suite-manifest upload with overwrite: true and !cancelled()"; fi
  grep -q 'continue-on-error' <<< "$wstep$ustep" && bad "W1 $job: a manifest step carries continue-on-error"
  dests=$(grep -oE -- '(--test-reporter-destination=|--reporter-outfile=|--outputFile\.json=)("[^"]*"|[^ ]+)' <<< "$blk" | sed -E 's/^[^=]*=//' | unquote)
  hookdir=$(grep -oE 'HOOK_LIB_TEST_REPORT_DIR=("[^"]*"|[^ ]+)' <<< "$blk" | head -1 | sed 's/^[^=]*=//' | unquote)
  if [ -n "$hookdir" ]; then dests=$(printf '%s\n%s/hooks.jsonl\n%s/lib.jsonl\n' "$dests" "$hookdir" "$hookdir"); fi
  reports=$(grep -oE -- '--report [a-z]+ ("[^"]*"|[^ ]+)' <<< "$wstep" | awk '{ $1 = ""; $2 = ""; sub(/^  /, ""); print }' | unquote)
  if [ -z "$reports" ]; then bad "W1 $job: the writer names no --report"; fi
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    if grep -qxF -- "$r" <<< "$dests"; then ok "W1 $job: --report $r is written by a test step"
    else bad "W1 $job: --report $r is not a destination of any test step in the job"; fi
  done <<< "$reports"
done
for job in lanes-and-trust-suites observability-and-himmelctl-suites; do
  ldests=$(job_block "$job" | grep -oE -- '--test-reporter-destination=("[^"]*"|[^ ]+)' | sed 's/^[^=]*=//' | unquote | grep -vx stdout)
  if [ -n "$ldests" ] && [ -z "$(sort <<< "$ldests" | uniq -d)" ]; then ok "W1 $job: node --test destinations are pairwise distinct"
  else bad "W1 $job: node --test destinations missing or shared: $(sort <<< "$ldests" | uniq -d | tr '\n' ' ')"; fi
done
for s in 'mkdir -p "$RUNNER_TEMP/js-suite-report"' 'scripts/ci/js-suite-manifest.mjs'; do
  st=$(step_of node-suites "$s")
  if grep -qF "matrix.pkg != 'himmel-bus'" <<< "$st" && grep -qF "$nodecond" <<< "$st"; then
    ok "W1 node-suites: the step holding '$s' carries the himmel-bus and run_node_suites conditions"
  else bad "W1 node-suites: the step holding '$s' lacks matrix.pkg != 'himmel-bus' or the run_node_suites condition"; fi
done
tstep=$(step_of node-suites 'outputFile.json=')
if grep -qF "matrix.pkg != 'himmel-bus'" <<< "$tstep" && grep -qF 'npm test -- ' <<< "$tstep"; then ok "W1 node-suites: the reporting npm test step excludes himmel-bus"
else bad "W1 node-suites: no npm test step with --outputFile.json= gated on matrix.pkg != 'himmel-bus'"; fi
shard=$(job_block shell-unit-shard)
if grep -qF 'echo "HIMMEL_REQUIRE_BUN_TEST=1" >> "$GITHUB_ENV"' <<< "$shard"; then ok "W1 shell-unit-shard: exports HIMMEL_REQUIRE_BUN_TEST=1 through GITHUB_ENV"
else bad "W1 shell-unit-shard: does not export HIMMEL_REQUIRE_BUN_TEST=1 through GITHUB_ENV"; fi
nstep=$(step_of shell-unit-shard 'actions/setup-node@')
ncond=$(sed -n 's/^[[:space:]]*if:[[:space:]]*//p' <<< "$nstep")
if grep -qE "node-version: '26\.15\.1'" <<< "$nstep" && [ "$ncond" = '${{ !job.container.id }}' ]; then
  ok "W1 shell-unit-shard: setup-node 26.15.1 whose only condition is !job.container.id"
else bad "W1 shell-unit-shard: no setup-node 26.15.1 step gated only on !job.container.id (if: '$ncond')"; fi

w2_glob() {
  grep -oE "'$2[^']*'" "$1" | tr -d "'" | LC_ALL=C sort -u
}
rc_f="$ROOT/scripts/handover/chief-kit/ready-check.sh"
fr_f="$ROOT/scripts/cr/ci-fail-record.sh"
pa=$(w2_glob "$rc_f" js-suite-manifest-); pc=$(w2_glob "$fr_f" js-suite-manifest-)
na=$(w2_glob "$rc_f" manifest-js-); nc=$(w2_glob "$fr_f" manifest-js-)
if [ "$(grep -c . <<< "$pa")" = 1 ] && [ "$pa" = "$pc" ] && [ "$(grep -c . <<< "$na")" = 1 ] && [ "$na" = "$nc" ]; then
  ok "W2: ready-check.sh and ci-fail-record.sh read one artifact glob ($pa) and one file glob ($na)"
else bad "W2: the readers' JS globs differ or are not one each: ready-check [$pa] [$na], ci-fail-record [$pc] [$nc]"; fi
if grep -E 's17_download_settled_manifests .* ' "$rc_f" | grep -qF -- "'$pa' '$na'"; then
  ok 'W2 ready-check.sh passes the JS artifact and filename patterns to the settled-run reader'
else bad 'W2 ready-check.sh does not pass the JS artifact and filename patterns to the settled-run reader'; fi
for kv in "-p:$pc" "-name:$nc"; do
  v=$(grep -F -- "='${kv#*:}'" "$fr_f" | sed -nE 's/^[[:space:]]*([A-Za-z0-9_]+)=.*/\1/p' | head -n 1)
  if [ -n "$v" ] && grep -qF -- "${kv%%:*} \"\$$v\"" "$fr_f"; then ok "W2 ${fr_f##*/}: ${kv%%:*} reads \$$v"
  else bad "W2 ${fr_f##*/}: no ${kv%%:*} \"\$<var>\" read of the glob ${kv#*:}"; fi
done
w2_n=0
for job in lanes-and-trust-suites hook-lib-suites observability-and-himmelctl-suites bun-suites node-suites other-js-suites; do
  ustep=$(step_of "$job" 'name: js-suite-manifest-' | sed 's/\${{ matrix\.pkg }}/x/g')
  art_x=$(sed -nE 's/^[[:space:]]+name: (js-suite-manifest-[^[:space:]]+)$/\1/p' <<< "$ustep" | head -n 1)
  out=$(step_of "$job" 'scripts/ci/js-suite-manifest.mjs' | sed 's/\${{ matrix\.pkg }}/x/g' | grep -oE -- '--out [^ ]+' | head -n 1 | sed 's/^--out //')
  art=$art_x; out_x=$out
  suffix=${art_x#js-suite-manifest-}
  # shellcheck disable=SC2254
  case "$art_x" in $pa) a_ok=1 ;; *) a_ok=0 ;; esac
  # shellcheck disable=SC2254
  case "${out_x##*/}" in $na) n_ok=1 ;; *) n_ok=0 ;; esac
  if [ -n "$art" ] && [ "$a_ok" = 1 ] && [ "$n_ok" = 1 ] && [ "${out_x##*/}" = "manifest-js-$suffix.txt" ] && [ "$(dirname "$out")/" = "$(sed -nE 's/^[[:space:]]+path: //p' <<< "$ustep" | head -n 1)" ]; then
    case "$suffix" in "$job"|"$job"-x) ok "W2 $job: artifact $art and --out $out match the readers' globs and name the job"; w2_n=$((w2_n + 1)) ;;
      *) bad "W2 $job: artifact $art does not name its job as js-suite-manifest-${job}[-\${{ matrix.pkg }}]" ;; esac
  else bad "W2 $job: artifact [$art] / --out [$out] do not match the readers' globs [$pa] [$na] or each other"; fi
done
[ "$w2_n" = 6 ] || bad "W2: $w2_n of 6 JS jobs checked"

if python3 -I - "$CI_YML" "$T" "$ROOT/scripts/ci/fixtures/js-suite-manifest/expected-suites.json" <<'PY'
import collections, json, os, re, subprocess, sys
from pathlib import Path
from types import SimpleNamespace
import yaml

text = Path(sys.argv[1]).read_text()
steps = yaml.safe_load(text)["jobs"]["bun-suites"]["steps"]
expected = {part: set(suites) for part, suites in json.loads(Path(sys.argv[3]).read_text()).items()}
witness = "scripts/ci/test-root-vitest-sandbox.sh"
PARTITION_IFS = (
    "${{ matrix.pkg == 'telegram' }}",
    "${{ matrix.pkg == 'config-ui' }}",
    "${{ matrix.pkg == 'config-ui' && matrix.os == 'ubuntu-latest' }}",
)
errors = []
def check(condition, message):
    if not condition: errors.append(message)

def enabled(step, part, prior_success=True):
    cond = step.get("if")
    if cond is None: return prior_success
    if isinstance(cond, bool): return prior_success and cond
    expr = cond.removeprefix("${{").removesuffix("}}").strip()
    if not prior_success and not re.search(r"\b(always|cancelled|failure|success)\s*\(", expr):
        return False
    expr = re.sub(r"!(?!=)", " not ", expr.replace("&&", " and ").replace("||", " or "))
    return bool(eval(expr, {"__builtins__": {}}, {
        "matrix": SimpleNamespace(pkg=part, os="ubuntu-latest"), "cancelled": lambda: False,
        "always": lambda: True, "success": lambda: prior_success, "failure": lambda: not prior_success,
        "job": SimpleNamespace(container=SimpleNamespace(id="")),
    }))

def command(step):
    return str(step.get("run", "")).strip()

def runner_suites(step):
    return re.findall(r"run-bun-tests\.sh (\S+)", command(step))

def functional_condition_safe(step):
    return "if" not in step or step["if"] in PARTITION_IFS

def functional_step_errors(step, witnesses):
    issues = []
    if not functional_condition_safe(step):
        issues.append("functional condition is not an approved success-gated partition")
    if witnesses != 1:
        issues.append("functional step needs exactly one preceding sandbox witness")
    if len(runner_suites(step)) != 1:
        issues.append("functional step must have exactly one recognized runner command")
    return issues

functional_fixture = next(step for step in steps if runner_suites(step))
check(not functional_step_errors(functional_fixture, 1), "the real functional step is rejected")
for cond in ("${{ always() }}", "${{ failure() }}", "${{ !cancelled() }}",
             "${{ always() && matrix.pkg == 'config-ui' }}", "${{ true }}"):
    check(bool(functional_step_errors({**functional_fixture, "if": cond}, 1)),
          f"functional condition {cond} is not rejected")
duplicate = {**functional_fixture, "run": command(functional_fixture) + " && " + command(functional_fixture)}
check(bool(functional_step_errors(duplicate, 1)), "two recognized runners in one step are not rejected")
check(bool(functional_step_errors({**functional_fixture, "run": "true"}, 1)),
      "zero recognized runners in a functional step are not rejected")
check(bool(functional_step_errors(functional_fixture, 0)), "a functional step before the witness is not rejected")
check(enabled({"if": "${{ always() }}"}, "telegram", prior_success=False),
      "failure-model control: always() must stay true so the condition guard detects its bypass")

def is_witness(step):
    expected_command = ('bash "$GITHUB_WORKSPACE/scripts/ci/live-witness.sh" run '
                        '--label bun-suites/root-vitest-sandbox -- bash ' + witness)
    env = step.get("env") or {}
    return (command(step) == expected_command and str(env.get("HIMMEL_REQUIRE_BUN_TEST")) == "1"
            and step.get("continue-on-error", False) is False)

def find_witness(step_list):
    return next((step for step in step_list if witness in command(step)), None)

try:
    check(find_witness([]) is None, "missing witness must return a value for an explicit failure diagnostic")
except StopIteration:
    check(False, "missing witness raises StopIteration instead of reporting the missing guard")

witness_step = find_witness(steps)
check(witness_step is not None, "missing sandbox safety witness")
if witness_step is not None:
    check(is_witness(witness_step), "the real sandbox witness is not recognized")
    check(not is_witness({**witness_step, "run": "echo " + command(witness_step)}),
          "an echo of the witness command counts as a safety witness")
    for key in ("continue-on-error", '"continue-on-error"', "'continue-on-error'"):
        check(not is_witness({**witness_step, **yaml.safe_load(key + ": true")}),
              f"a {key} field that ignores failure counts as a safety witness")
    commented_env = yaml.safe_load('env:\n  # HIMMEL_REQUIRE_BUN_TEST: "1"\n')
    check(not is_witness({**witness_step, **commented_env}),
          "a commented require-Bun flag counts as a real environment field")

def manifest_reports(args):
    return [(args[i + 1], args[i + 2], args[i + 3]) for i, a in enumerate(args) if a == "--report"]

check(manifest_reports(["--report", "bun", "report.xml", "."]) !=
      manifest_reports(["--report", "vitest", "report.xml", "."]),
      "manifest report comparison ignores the reporter type")
startup = Path(sys.argv[2]) / "probe-bash-env.sh"
startup.write_text("exit 79\n")
os.environ["BASH_ENV"] = str(startup)

seen = collections.Counter()
for part, suites in expected.items():
    active, after_failure = [], []
    for step in steps:
        functional = "run-bun-tests.sh" in command(step)
        if functional and not functional_condition_safe(step):
            check(False, f"{part}: functional condition is not an approved success-gated partition")
            continue
        if enabled(step, part): active.append(step)
        if functional and enabled(step, part, prior_success=False): after_failure.append(step)
    check(not after_failure, f"{part}: functional steps can run after a failed sandbox witness")
    ran, destinations, writers = [], [], []
    witnesses = 0
    for step in active:
        cmd = command(step)
        matches = runner_suites(step)
        if "run-bun-tests.sh" in cmd:
            for issue in functional_step_errors(step, witnesses):
                check(False, f"{part}: {issue}")
            ran.extend(matches)
            if len(matches) != 1: continue
            report = re.search(r'--reporter-outfile="([^"]+)"', cmd)
            check(report is not None, f"{part}: suite has no report destination")
            if report:
                cwd = re.match(r"cd (\S+) &&", cmd)
                destinations.append((report.group(1), cwd.group(1) if cwd else "."))
        if is_witness(step):
            witnesses += 1
        if "scripts/ci/js-suite-manifest.mjs" in cmd: writers.append(cmd)
    check(witnesses == 1, f"{part}: expected one sandbox safety witness before the functional suites")
    check(collections.Counter(ran) == collections.Counter(suites), f"{part}: suite partition differs: {ran}")
    seen.update(ran)
    check(len(writers) == 1, f"{part}: expected one manifest writer")
    if len(writers) != 1: continue
    args_file = Path(sys.argv[2]) / f"{part}.args"
    env = {"PATH": os.defpath, "RUNNER_TEMP": sys.argv[2], "MANIFEST_ARGS": str(args_file)}
    rendered = writers[0].replace("${{ matrix.pkg }}", part)
    stub = 'bun() { printf "%s\\0" "$@" > "$MANIFEST_ARGS"; };\n'
    result = subprocess.run(["bash", "-e", "-c", stub + rendered], env=env, capture_output=True, text=True)
    check(result.returncode == 0 and args_file.exists(), f"{part}: manifest shell failed: {result.stderr}")
    if not args_file.exists(): continue
    args = args_file.read_bytes().decode().rstrip("\0").split("\0")
    reports = manifest_reports(args)
    want = [("bun", p.replace("$RUNNER_TEMP", sys.argv[2]), cwd) for p, cwd in destinations]
    check(collections.Counter(reports) == collections.Counter(want), f"{part}: manifest reports differ from executed suites")
    out = args[args.index("--out") + 1] if "--out" in args else ""
    check(out == f"js-suite-manifest/manifest-js-bun-suites-{part}.txt", f"{part}: manifest does not name its producing matrix part")

check(seen == collections.Counter(set.union(*expected.values())),
      f"functional suite coverage is not exactly once across both parts: {dict(seen)}")
for error in errors: print("FAIL - W4 " + error, file=sys.stderr)
if errors: sys.exit(1)
print(f"ok - W4 eight functional suites run exactly once; only {witness} repeats, once before each part; manifests match")
PY
then ok "W4 Bun split coverage and manifest execution"
else bad "W4 Bun split coverage or manifest execution failed"; fi

m12_if() { sed -n 's/^[[:space:]]*\(- \)\{0,1\}if:[[:space:]]*//p' <<< "$1" | head -n 1; }
m12_lines() { job_block node-suites | grep -F -- "$1" | grep -F -- "$2"; }
m12_gate() { printf "\${{ matrix.pkg == '%s' && !(needs.plan.result == 'success' && needs.plan.outputs.run_node_suites == 'false') }}" "$1"; }
m12_step_exact() {
  job_block node-suites | awk -v want="$1" '
    /^      - / { if (hit) exit; buf = "" }
    { buf = buf $0 "\n"; t = $0; sub(/^[[:space:]]+/, "", t); sub(/^- /, "", t); if (t == want) hit = 1 }
    END { if (hit) printf "%s", buf }'
}
lm_pkg="$ROOT/marketplace/plugins/luna-mcp/package.json"
lm_test=$(node -p "require('$lm_pkg').scripts.test" 2>/dev/null) || lm_test=""
if [ "$lm_test" = 'node --test dist/tests/*.test.js && bash tests/test-luna-mcp.sh' ]; then ok "M12a: the luna-mcp test script is the one the job mirrors"
else bad "M12a: the luna-mcp test script changed: $lm_test"; fi
b_line=$(m12_lines 'node-luna-mcp.jsonl' "'dist/tests/*.test.js'" | grep -F 'run:')
if [ "$(grep -c . <<< "$b_line")" = 1 ]; then ok "M12b: one run line runs node --test on dist/tests/*.test.js with the luna-mcp report"
else bad "M12b: want one run line holding node-luna-mcp.jsonl and 'dist/tests/*.test.js', got [$b_line]"; fi
c_line=$(m12_lines '--label node-suites/luna-mcp-shell -- bash tests/test-luna-mcp.sh' 'run:')
if [ "$(grep -c . <<< "$c_line")" = 1 ]; then ok "M12c: one run line still runs tests/test-luna-mcp.sh"
else bad "M12c: want one run line for tests/test-luna-mcp.sh, got [$c_line]"; fi
d_line=$(m12_lines 'manifest-js-node-suites-luna-mcp.txt --report node' 'run:')
if [ "$(grep -c . <<< "$d_line")" = 1 ]; then ok "M12d: one run line writes the luna-mcp manifest from a node report"
else bad "M12d: want one run line writing manifest-js-node-suites-luna-mcp.txt, got [$d_line]"; fi
want_lm=$(m12_gate luna-mcp)
for needle in 'node_modules/.bin/tsc --sourceMap' '--label node-suites/luna-mcp -- node --test' '--label node-suites/luna-mcp-shell'; do
  got=$(m12_if "$(step_of node-suites "$needle")")
  if [ "$got" = "$want_lm" ]; then ok "M12e: the step holding '$needle' runs only for luna-mcp when run_node_suites is not false"
  else bad "M12e: the step holding '$needle' has if [$got], want [$want_lm]"; fi
done
dstep=$(step_of node-suites 'manifest-js-node-suites-luna-mcp.txt')
if grep -qF '!cancelled()' <<< "$(m12_if "$dstep")" && grep -qF "matrix.pkg == 'luna-mcp'" <<< "$(m12_if "$dstep")" && grep -qF "$nodecond" <<< "$(m12_if "$dstep")" \
   && grep -qF '|| echo "::warning title=js-suite-manifest::the writer failed, so these suites go local"' <<< "$dstep"; then
  ok "M12f: the luna-mcp manifest step runs for luna-mcp under !cancelled() and the gate, and ends in || echo ::warning"
else bad "M12f: the luna-mcp manifest step lacks its guard or its || echo ::warning tail: [$dstep]"; fi
rep_dest=$(grep -oE -- '--test-reporter-destination="[^"]*node-luna-mcp\.jsonl"' <<< "$b_line" | head -n 1 | sed 's/^[^=]*=//' | unquote)
rep_read=$(grep -oE -- '--report node ("[^"]*"|[^ ]+)' <<< "$d_line" | sed 's/^--report node //' | unquote)
if [ -n "$rep_dest" ] && [ "$rep_dest" = "$rep_read" ]; then ok "M12g: the manifest reads the report path the node --test step writes"
else bad "M12g: report destination [$rep_dest] differs from the manifest's --report path [$rep_read]"; fi
ustep=$(step_of node-suites 'name: js-suite-manifest-node-suites-${{ matrix.pkg }}')
want_up="\${{ !cancelled() && $nodecond }}"
if [ "$(m12_if "$ustep")" = "$want_up" ] && grep -qxF '          path: js-suite-manifest/' <<< "$ustep"; then
  ok "M12i: the manifest upload step runs for every package of the matrix"
else bad "M12i: the manifest upload step has if [$(m12_if "$ustep")] or lost its path: [$ustep]"; fi
bus_run='run: bash "$GITHUB_WORKSPACE/scripts/ci/live-witness.sh" run --label node-suites/${{ matrix.pkg }} -- npm test'
bus_lines=$(job_block node-suites | sed 's/^[[:space:]]*//' | grep -cxF "$bus_run")
bus_if=$(m12_if "$(m12_step_exact "$bus_run")")
if [ "$bus_lines" = 1 ] && [ "$bus_if" = "$(m12_gate himmel-bus)" ]; then ok "M12h: himmel-bus keeps its own bare npm test step, gated on himmel-bus alone"
else bad "M12h: himmel-bus npm test step: $bus_lines line(s), if [$bus_if]"; fi
hb=$(step_of node-suites 'manifest-js-node-suites-himmel-bus.txt')
if grep -qF -- '--report node "$RUNNER_TEMP/node-himmel-bus.jsonl" marketplace/plugins/himmel-bus' <<< "$hb" \
   && [ "$(m12_if "$hb")" = "\${{ !cancelled() && matrix.pkg == 'himmel-bus' && $nodecond }}" ]; then
  ok "M12j: himmel-bus keeps the list of what its test step reported"
else bad "M12j: no manifest step reads the himmel-bus report: [$hb]"; fi
for row in "node-suites|readiness-adapter|!cancelled() && matrix.pkg == 'jira' && $nodecond" \
    'lanes-and-trust-suites|trust|!cancelled()' 'lanes-and-trust-suites|where-are-we|!cancelled()' \
    'lanes-and-trust-suites|lessons|!cancelled()' 'observability-and-himmelctl-suites|himmelctl|!cancelled()'; do
  IFS='|' read -r job label cond <<< "$row"
  got=$(m12_if "$(step_of "$job" "/$label -- ")")
  if [ "$got" = "\${{ $cond }}" ]; then ok "M14: the $label step runs after a red step before it"
  else bad "M14: a red step before $label cuts its list: if [$got]"; fi
done
want_opts='NODE_OPTIONS: --test-reporter=${{ github.workspace }}/scripts/ci/node-suite-reporter.mjs --test-reporter-destination=${{ runner.temp }}/node-himmel-bus.jsonl --test-reporter=spec --test-reporter-destination=stdout'
if [ "$(m12_step_exact "$bus_run" | sed 's/^[[:space:]]*//' | grep -cxF -- "$want_opts")" = 1 ]; then ok "W5: the himmel-bus test step runs with the node suite reporter"
else bad "W5: the himmel-bus test step lacks the node suite reporter"; fi
direct=$(grep -E '^[^#]* node --test( |$)' "$CI_YML")
if [ -n "$direct" ] && ! grep -vq -- '--test-reporter=[^ ]*scripts/ci/node-suite-reporter\.mjs' <<< "$direct"; then ok "W5: every node --test line of ci.yml runs with the node suite reporter"
else bad "W5: a node --test line of ci.yml runs without the node suite reporter"; fi

trust_re=$(grep -vE '^[[:space:]]*(#|$)' "$ROOT/scripts/ci/ci-trust-paths.txt")
if grep -qE -f <(printf '%s\n' "$trust_re") <<< "scripts/hooks/check-hook-lib-suites.sh"; then
  ok "W3: scripts/hooks/check-hook-lib-suites.sh matches scripts/ci/ci-trust-paths.txt"
else bad "W3: scripts/hooks/check-hook-lib-suites.sh matches no pattern of scripts/ci/ci-trust-paths.txt"; fi

unrun="$(
    eval "$(sed -n '/^runner_for() {$/,/^}$/p' "$ROOT/scripts/cr/impacted-suites.sh")"
    git -C "$ROOT" ls-files -z '*.test.ts' '*.test.js' '*.test.mjs' '*.test.cjs' '*.test.tsx' '*.test.jsx' '*.test.mts' '*.test.cts' '*.spec.ts' '*.spec.js' '*.spec.mjs' '*.spec.cjs' '*.spec.tsx' '*.spec.jsx' '*.spec.mts' '*.spec.cts' > "$T/js-tests" && [ -s "$T/js-tests" ] || echo "the file list is empty"
    while IFS= read -r -d '' f; do
        if [[ "$f" == scripts/telemetry/tests/*.test.mjs && "$f" != scripts/telemetry/tests/*/* ]]; then
            continue
        fi
        runner_for "$f" >/dev/null 2>&1 || printf ' %s' "$f"
    done < "$T/js-tests"
)"
if [ -z "$unrun" ]; then ok "W4: every tracked JS/TS test file has a CI runner"; else bad "W4: JS/TS test files no CI job runs (add a job and its runner_for arm):$unrun"; fi

if [ "$fails" -eq 0 ]; then echo "test-js-suite-manifest: all rows passed"; exit 0; fi
echo "test-js-suite-manifest: $fails row(s) FAILED" >&2
exit 1
