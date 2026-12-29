#!/usr/bin/env bash
# evidence: A Node report cut short gives a list that ends in "partial", and a whole report gives none.
# verify: fix
# mutate: scripts/ci/node-suite-reporter.mjs::if (complete) yield '{"complete":true}\n';
# not-shown: the Go, browser and daily lists and the GitHub Actions upload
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
diff -u <(echo 'ran 0 pass.test.mjs') whole.txt || fail "a whole report did not give a whole list"
echo "Cutting the last line off the report"
sed '$d' report.jsonl > cut.jsonl || exit 2
node "$ci/js-suite-manifest.mjs" --out cut.txt --report node cut.jsonl . || fail "writer failed"
cat cut.txt || fail "missing list"
diff -u <(printf '%s\n' 'ran 0 pass.test.mjs' partial) cut.txt || fail "a cut report reads as whole"
echo "EVIDENCE-CLAIM holds"
