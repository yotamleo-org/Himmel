#!/usr/bin/env bash
# verify: fix
# tools: bun
# mutate: scripts/jira/vitest.setup.ts::      for (const e of task.result?.errors ?? []) writeSync(2, `\nFAILED NOW ${task.fullTestName}\n${e.stack ?? e.message}\n`);
# evidence: a failed Jira test writes its name and reason the moment it fails, before the run ends (https://vitest.dev/api/)
# not-shown: the vitest run itself and a real cut-off CI job; CI runs this package (https://vitest.dev/api/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${HOME:?}/ev-13740.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

cat > "$w/run.js" <<'JS'
const fs = require('node:fs');
const src = fs.readFileSync('scripts/jira/vitest.setup.ts', 'utf8');
const open = 'if (!process.versions.bun) {\n  beforeEach(';
const from = src.indexOf(open);
const to = src.indexOf('\n}\n', from);
if (from < 0 || to < from) { console.log('the setup file has no hook for a failed test'); process.exit(2); }
const js = new Bun.Transpiler({ loader: 'ts' }).transformSync(src.slice(from + open.indexOf('  beforeEach('), to));
const task = { fullTestName: 'a made-up test', result: { errors: [{ message: 'the made-up reason' }] } };
const onTestFailed = (f) => f({ task });
const beforeEach = (f) => f({ onTestFailed });
new Function('beforeEach', 'writeSync', js)(beforeEach, fs.writeSync);
JS

rc=0
bun "$w/run.js" > "$w/out" 2>&1 || rc=$?
cat "$w/out"
{ [ "$rc" -eq 0 ] && grep -q 'FAILED NOW a made-up test' "$w/out" && grep -q 'the made-up reason' "$w/out"; } || fail "the reason was not written at once (exit $rc)"
echo "EVIDENCE-CLAIM holds"
exit 0
