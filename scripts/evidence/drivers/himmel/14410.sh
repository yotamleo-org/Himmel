#!/usr/bin/env bash
# evidence: Two files declaring tests through one helper receive their own pass and skip lines in the Node manifest.
# verify: fix
# mutate: scripts/ci/node-suite-reporter.mjs::file: entryFile ?? d.file,
# not-shown: the GitHub Actions upload and runners other than Node
set -uo pipefail
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
ci="${EVIDENCE_REPO:-$PWD}/scripts/ci"
repo="${TMPDIR:?}/wrapped-$$"
mkdir "$repo" && cd "$repo" && git init -q || exit 2
echo "import test from 'node:test'; export default (...args) => test(...args);" > helper.mjs
echo "import test from './helper.mjs'; test('one', () => {});" > pass.test.mjs
echo "import test from './helper.mjs'; test('one', { skip: true }, () => {});" > skip.test.mjs
git add helper.mjs pass.test.mjs skip.test.mjs || exit 2
echo "Running pass.test.mjs and skip.test.mjs through helper.mjs"
node --test --test-concurrency=2 --test-reporter="$ci/node-suite-reporter.mjs" \
  --test-reporter-destination=report.jsonl pass.test.mjs skip.test.mjs || fail "reporter failed"
node "$ci/js-suite-manifest.mjs" --out manifest.txt --report node report.jsonl . || fail "writer failed"
cat manifest.txt || fail "missing manifest"
diff -u <(printf '%s\n' 'ran 0 pass.test.mjs' 'skip skip.test.mjs') manifest.txt || fail "wrong entry files or results"
echo "EVIDENCE-CLAIM holds"
