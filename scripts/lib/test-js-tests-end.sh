#!/usr/bin/env bash
# Promise: a JavaScript test file that ends its process before its tests are done is red, although node and bun end with 0.
# Usage: bash scripts/lib/test-js-tests-end.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$here/prim.sh" || exit 1
t=$(tmpdir) || exit 1
trap 'rm -rf "$t"' EXIT
cd "$t" || exit 1
unset NODE_OPTIONS NODE_TEST_CONTEXT
bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; sed 's/^/    /' "$t/out"; bad=1; fi; }
ends() { bash "$here/js-tests-end.sh" "$@" > "$t/out" 2>&1; }

for tool in node bun; do
    if ! command -v "$tool" > /dev/null; then echo "FAIL $tool is missing" >&2; bad=1; continue; fi
    if [ "$tool" = node ]; then module=node:test run=(node --test) p=; else module=bun:test run=(bun test) p=./; fi
    printf "import { test } from '%s';\ntest('one', () => {});\ntest('two', () => {});\n" "$module" > "$tool-whole.test.mjs"
    printf "import { test } from '%s';\ntest('one', () => {});\ntest('two', () => { process.exit(0); });\ntest('three', () => { throw new Error('never seen'); });\n" "$module" > "$tool-early.test.mjs"
    printf "import { test } from '%s';\ntest('one', () => { throw new Error('seen'); });\n" "$module" > "$tool-red.test.mjs"
    printf "import { test } from '%s';\nimport { spawnSync } from 'node:child_process';\ntest('outer', () => { delete process.env.NODE_TEST_CONTEXT; process.exit(spawnSync(process.execPath, ['%s', '%s'], { stdio: 'inherit' }).status); });\n" "$module" "${run[1]}" "$p$tool-whole.test.mjs" > "$tool-nested.test.mjs"
    "${run[@]}" "$p$tool-early.test.mjs" > "$t/out" 2>&1; echo "note: $tool alone ends with $? on the early file"
    ends -- "${run[@]}" "$p$tool-whole.test.mjs"; say $? "$tool: a whole file is green"
    grep -q two "$t/out" || [ "$tool" = bun ]; say $? "$tool: the usual report is still printed"
    ! ends -- "${run[@]}" "$p$tool-early.test.mjs" && grep -q 'did not report the end of its run' "$t/out"; say $? "$tool: a file that ends early is red and says so"
    ! ends -- "${run[@]}" "$p$tool-nested.test.mjs" && grep -q 'did not report the end of its run' "$t/out"; say $? "$tool: a file that ends early after a whole run inside it is red and says so"
    ! ends -- "${run[@]}" "$p$tool-whole.test.mjs" "$p$tool-early.test.mjs"; say $? "$tool: an early file beside a whole one is red"
    ! ends -- "${run[@]}" "$p$tool-red.test.mjs" && grep -q seen "$t/out"; say $? "$tool: a failing test stays red"
done
package() { mkdir -p "$1" && jq -n --arg test "$2" '{scripts: {test: $test}}' > "$1/package.json"; }
in_package() { ( cd "$1" && bash "$here/js-tests-end.sh" -- npm test ) > "$t/out" 2>&1; }
package whole 'node --test ../node-whole.test.mjs && echo second command'; in_package whole && grep -q two "$t/out" && grep -q 'second command' "$t/out"; say $? "npm: a package of whole files is green and runs its whole command"
package early 'node --no-warnings --test ../node-early.test.mjs'; ( cd early && npm test ) > "$t/out" 2>&1; echo "note: npm test alone ends with $? on the early file"
! in_package early && grep -q 'did not report the end of its run' "$t/out"; say $? "npm: a package with a file that ends early is red and says so"
mkdir indirect && jq -n '{scripts: {test: "npm run unit", unit: "\"node\"\t--test ../node-early.test.mjs"}}' > indirect/package.json
! in_package indirect && grep -q 'did not report the end of its run' "$t/out"; say $? "npm: so is one that starts node in another script, in quotes and with a tab"
package own-options 'node --test ../node-whole.test.mjs && NODE_OPTIONS=--no-warnings node --test ../node-early.test.mjs'; ! in_package own-options && grep -q 'set NODE_OPTIONS' "$t/out"; say $? "npm: so is one that sets its own options for node, also behind a whole run"
mkdir hidden && printf 'unset NODE_OPTIONS\nnode --test ../node-early.test.mjs\n' > hidden/run.sh && jq -n '{scripts: {test: "sh run.sh", unit: "node --test"}}' > hidden/package.json
! in_package hidden && grep -q 'no run of it reported its end' "$t/out"; say $? "npm: so is one whose run never reports its end"
package timeout 'echo --testTimeout=5'; in_package timeout; say $? "npm: an option that only begins like --test asks for nothing"
package red 'node --test ../node-red.test.mjs'; ! in_package red && grep -q seen "$t/out"; say $? "npm: a failing test stays red"
# shellcheck disable=SC2016
package other 'echo "options <$NODE_OPTIONS>"'; in_package other && grep -qF 'options <>' "$t/out"; say $? "npm: a package with another test program is started as before"
printf "import { test } from 'node:test';\nimport { writeFileSync } from 'node:fs';\nwriteFileSync('pid', String(process.ppid));\ntest('long', () => new Promise((end) => setTimeout(end, 60000)));\n" > long.test.mjs
bash "$here/js-tests-end.sh" -- node --test long.test.mjs > "$t/out" 2>&1 &
starter=$!
until [ -s pid ] || ! kill -0 "$starter" 2> /dev/null; do sleep 0.1; done
kill "$starter"; wait "$starter"
[ -s pid ] && ! kill -0 "$(cat pid)" 2> /dev/null; say $? "node: ending the starter ends node too"
NODE_TEST_CONTEXT=child-v8 ends -- node --test node-early.test.mjs; [ "$?" = 1 ]; say $? "node: an early file is red inside another test run"
FORCE_COLOR=1 ends -- bun test ./bun-whole.test.mjs; say $? "bun: a whole file is green with colours asked for"
ends -- node x.mjs; [ "$?" = 2 ]; say $? "a call that runs no tests is refused"
exit "$bad"
