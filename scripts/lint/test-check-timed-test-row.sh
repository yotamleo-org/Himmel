#!/usr/bin/env bash
# Promise: a new test row that holds measured time against a small limit is refused, and a row that waits for an event is not; a shell test that starts JavaScript tests asks for their end.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$here/../lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2
mkdir -p "$t/repo/scripts/ci" && cd "$t/repo" && git init -q || exit 2
cat > test-old.sh <<'EOF'
t0=$SECONDS
[ $((SECONDS - t0)) -lt 5 ]
EOF
printf 'test-speed.sh\tdaily\ttiming\ntest-plain.sh\tpr\tguard\n' > scripts/ci/suite-tiers.tsv
git add -A && git commit -qm base && git branch base || exit 2
bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; sed 's/^/    /' "$t/out"; bad=1; fi; }
judge() { git add -A && git commit -qm change && python3 -I "$here/check-timed-test-row.py" --range base > "$t/out" 2>&1; }
named() { sed -n "s/^$1:\([0-9]*\):.*/\1/p" "$t/out" | tr '\n' ' '; }

cat > test-old.sh <<'EOF'
t0=$SECONDS
[ $((SECONDS - t0)) -lt 5 ]
if [ $((SECONDS - t0)) -lt 15 ]; then ok; else no; fi
took=$((SECONDS - t0))
check "soon" "$([ "$took" -le 4 ] && echo 1 || echo 0)" 1
check "soon" "$((took < 50))" 1
[ "$took" -ge 20 ] && fail "slow"
start=$(date +%s)
if [ $(($(date +%s) - start)) -lt 12 ]; then ok; fi
by=10; [ "$took" -le "$by" ] || exit 1
if [ "$took" -gt 5 ]; then
    echo "slow"; exit 1
fi
[ $((SECONDS - t0)) -gt 5 ] && { echo FAIL; exit 1; }
while read -r n; do
    echo "$n"
done < <(jq -r '.[] | select(.a)' "$file")
[ $((SECONDS - t0)) -gt 5 ] && fail "slow"
EOF
cat > test-plain.sh <<'EOF'
SECONDS=0
program
took=$SECONDS
[ "$took" -le 10 ] || exit 1
[ "$SECONDS" -lt 9 ] || exit 1
t0=$(date +%s%N)
t1=$(date +%s%N)
ms=$(((t1 - t0) / 1000000))
[ "$ms" -lt 5000 ] || exit 1
[ $((($(date +%s%N) - t0) / 1000000)) -lt 2000 ] || exit 1
EOF
cat > a.test.ts <<'EOF'
const bit = 1 << size;
const from = performance.now(), found = read(), took = performance.now() - from;
expect(took).toBeLessThan(1_000);
expect(Date.now() - t0).toBeLessThan(8_000);
assert.ok(Date.now() - t0 < 1600, `late`);
EOF
judge; [ "$?" = 1 ] && [ "$(named test-old.sh)" = '3 5 6 7 9 10 11 14 18 ' ] && [ "$(named test-plain.sh)" = '4 5 9 10 ' ] && [ "$(named a.test.ts)" = '3 4 5 ' ]
say $? "each new row that measures is named with its line, the old one is not"
grep -qF 'Wait for the event' "$t/out" && grep -qF 'suite-tiers.tsv' "$t/out"; say $? "the answer says what to do"

git checkout -q -b fine base || exit 2
cat > test-old.sh <<'EOF'
t0=$SECONDS
[ $((SECONDS - t0)) -lt 5 ]
while kill -0 "$pid" && [ $((SECONDS - t0)) -lt 60 ]; do sleep 0.1; done
until [ -s "$file" ] || [ $((SECONDS - t0)) -ge 60 ]; do sleep 0.1; done
sleep "$((until - SECONDS < 60 ? until - SECONDS : 60))"
for n in 1 2; do SECONDS=0; while [ "$SECONDS" -lt 20 ]; do sleep 0.1; done; done
while :; do
    if [ $((SECONDS - t0)) -ge 30 ]; then echo FAIL; exit 1; fi
done
[ $((SECONDS - t0)) -lt 300 ] || exit 1
[ $((SECONDS - t0)) -lt $((5 * 60)) ] || exit 1
if [ $((SECONDS - t0)) -ge 8 ]; then echo ok; else echo FAIL; fi
[ $((SECONDS - t0)) -ge 2 ] && pass "no early return"
if [ $((SECONDS - t0)) -ge 2 ]; then ok "it did not fail early"; fi
if [ -n "$pid" ]; then
    while kill -0 "$pid" && [ $((SECONDS - t0)) -lt 60 ]; do sleep 0.1; done
fi
[ $((SECONDS - t0)) -ge 8 ] || exit 1
[ "$count" -lt 5 ] || exit 1
# [ $((SECONDS - t0)) -lt 5 ]
cat > stub <<'STUB'
[ $((SECONDS - t0)) -lt 5 ]
STUB
EOF
cat > test-speed.sh <<'EOF'
t0=$SECONDS
[ $((SECONDS - t0)) -lt 5 ]
EOF
cp test-speed.sh program.sh
printf 'const t0 = Date.now();\nexpect(Date.now() - t0).toBeLessThan(5 * 60_000);\nexpect(items.length).toBeLessThan(5);\n' > a.test.ts
judge; say $? "wait loops, wide and lower limits, counts, comments, other programs' text, programs and timing tests are fine"

git checkout -q -b above base || exit 2
cat > test-old.sh <<'EOF'
t0=$SECONDS
late() {
[ $((SECONDS - t0)) -lt 5 ]
}
EOF
judge; say $? "a new line above an old row does not name the old row"

git checkout -q -b moved base && git mv test-old.sh test-moved.sh || exit 2
judge; say $? "a test that only moves has no new line"

git checkout -q -b starts base || exit 2
mkdir -p scripts/lib
cat > test-new.sh <<'EOF'
node --test a.test.mjs
bun test ./a.test.ts >"$t/log" 2>&1 || rc=1
[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || node --test "$here/a.test.mjs"
if node --test a.test.mjs; then ok; fi
if ok; then ok; elif bun test a.test.ts; then ok; fi
(cd "$d" && TMPDIR="$t" bun test a.test.ts)
out="$(cd "$d" && node --max-old-space-size=256 --test a.test.mjs)"
exec node --import tsx --test a.test.ts
time -p timeout -k 5 60 node --test a.test.mjs
cd "$(dirname "$0")" && node --test "$f"
HOME="$(fresh home)" command node --test a.test.mjs
/usr/bin/env -u CI HOME="$t" node --test a.test.mjs
case "$tool" in node) node --test a.test.mjs ;; esac
"$BUN_BIN" test a.test.ts
"${NODE_BIN:-node}" --test a.test.mjs
bash -euo pipefail -c "cd x && node --test a.test.mjs"
out="$(n=$((a + b)); node --test a.test.mjs)"
bash -ce "node \
    --test a.test.mjs"
node \
    --test a.test.mjs
EOF
cat > test-fine.sh <<'EOF'
bash "$here/../lib/js-tests-end.sh" -- node --test a.test.mjs # node --test alone is not enough
[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || exec bash js-tests-end.sh -- bun test ./a.test.ts
bash "$here/../lib/js-tests-end.sh" -- \
    node --test a.test.mjs
bash -c 'bash js-tests-end.sh -- node --test a.test.mjs'
bash -c "bash js-tests-end.sh -- \
    node --test a.test.mjs"
bash "$here/hook.sh" -c 'node --test a.test.mjs'
out="$( (echo ok); echo "cd x && bun test" )"
# node --test a.test.mjs
rc=0 # if bun test fails
check "it's (node --test a.test.mjs)" "cd x && bun test"
if [ "$(rc)" = 0 ]; then echo "cd x && bun test"; fi
fail "got $(canary); bun test failed"
run ${args[@]+"${args[@]}"} && echo "cd x && bun test"
printf '{"test":"npm run build && node --test"}' > package.json
node build.mjs --test
node --test-only a.mjs
cat > stub <<'STUB'
node --test a.test.mjs
STUB
EOF
cp test-new.sh program.sh
printf 'node --test a.test.mjs\n' > test-speed.sh
printf 'node --test a.test.mjs\n' > scripts/lib/test-js-tests-end.sh
judge; [ "$?" = 1 ] && [ "$(named test-new.sh)" = '1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 20 ' ] && [ "$(named test-speed.sh)" = '1 ' ] && ! grep -qE '^(program|test-fine|scripts/lib/test-js-tests-end)[.]sh:' "$t/out" &&
    grep -qF 'js-tests-end.sh --' "$t/out" && ! grep -qF 'Wait for the event' "$t/out"
say $? "a new start of JavaScript tests that nobody asks for their end is named, the same words in a text are not"
git checkout -q -b beside starts && echo true >> test-new.sh || exit 2
git branch -qf base starts && judge; say $? "an old start does not hold a change beside it"
exit "$bad"
