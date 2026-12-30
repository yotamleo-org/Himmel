#!/usr/bin/env bash
# evidence: A Node report cut short gives a list that ends in "partial", and a whole report gives none.
# verify: fix
# mutate: scripts/ci/node-suite-reporter.mjs::if (complete) yield '{"complete":true}\n';
# not-shown: a real go test run, the browser and daily lists and the GitHub Actions upload
set -uo pipefail
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
ci="${EVIDENCE_REPO:-$PWD}/scripts/ci"
repo="${TMPDIR:?}/cut-$$"
mkdir "$repo" && cd "$repo" && git init -q || exit 2
echo "import test from 'node:test'; test('one', () => {});" > pass.test.mjs
git add pass.test.mjs || exit 2
node --test --test-reporter="$ci/node-suite-reporter.mjs" --test-reporter-destination=report.jsonl pass.test.mjs ||
  fail "reporter failed"
node "$ci/js-suite-manifest.mjs" --out whole.txt --report node report.jsonl . || fail "writer failed"
echo "Whole report:"; cat whole.txt
diff <(echo 'ran 0 pass.test.mjs') whole.txt || fail "a whole report did not give a whole list"
echo "Cutting the last line off the report"
sed '$d' report.jsonl > cut.jsonl || exit 2
node "$ci/js-suite-manifest.mjs" --out cut.txt --report node cut.jsonl . || fail "writer failed"
cat cut.txt || fail "missing list"
diff <(printf '%s\n' 'ran 0 pass.test.mjs' partial) cut.txt || fail "a cut report reads as whole"
mkdir gopkg || exit 2
printf 'package p\nfunc TestCase() {}\n' > gopkg/a_test.go || exit 2
git add gopkg || exit 2
printf '{"Dir":"%s","ImportPath":"p","TestGoFiles":["a_test.go"]}\n' "$repo/gopkg" > packages.json || exit 2
printf '{"Package":"p","Test":"TestCase","Action":"%s"}\n' run pass > events.jsonl || exit 2
echo '{"Package":"p","Action":"pass"}' >> events.jsonl || exit 2
python3 "$ci/go-suite-manifest.py" --packages packages.json --report events.jsonl --out go.txt 2> go.err || fail "Go writer failed: $(tail -n 1 go.err | sed 's#/[^ ]*/#./#g')"
echo "Go list:"; cat go.txt
diff <(echo 'ran 0 gopkg/a_test.go') go.txt || fail "a whole Go report did not give a whole list"
echo "end of the Go list"
echo "EVIDENCE-CLAIM holds"
