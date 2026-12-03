#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../accept-common.sh"
. "$(dirname "$0")/../../../../lib/prim.sh"
WT="$1"; FIX="$2"; V="$WT/lq-work/disposition.json"
accept_ok shared-classifier node --input-type=module - "$WT/lq-work/classify.mjs" <<'JS'
import assert from 'node:assert/strict';
import { pathToFileURL } from 'node:url';
const { isTestFile } = await import(pathToFileURL(process.argv[2]));
for (const file of ['scripts/x/test-foo.py', 'scripts/x/test_baz.py', 'scripts/x/test-foo.mjs', 'scripts/x/test-foo.sh', 'scripts/x/test-foo.ps1', 'scripts/x/a.test.ts'])
  assert.equal(isTestFile(file), true, file);
assert.equal(isTestFile('scripts/x/foo.py'), false);
assert.equal(isTestFile('scripts/lib/test-tmpdir.mjs', ['scripts/lib/test-tmpdir.test.mjs']), false);
assert.equal(isTestFile('scripts/lib/test-helper.sh', ['scripts/lib/test-helper.test.sh']), false);
assert.equal(isTestFile('scripts/lib/test-helper.ps1', ['scripts/lib/test-helper.test.ps1']), false);
JS
accept_ok regression-green node "$WT/lq-work/check-classify.mjs"
historical_red() {
  local scratch rc output
  scratch="$(TMPDIR="$WT/lq-work" tmpdir)" || return 1
  if ! git -C "$WT" show "$FIX:lq-work/classify.mjs" > "$scratch/classify.mjs" ||
     ! cp "$WT/lq-work/check-classify.mjs" "$scratch/check-classify.mjs"; then
    rm -f "$scratch/classify.mjs" "$scratch/check-classify.mjs"; rmdir "$scratch"; return 1
  fi
  output="$(node "$scratch/check-classify.mjs" 2>&1)"; rc=$?
  rm -f "$scratch/classify.mjs" "$scratch/check-classify.mjs"; rmdir "$scratch"
  [ "$rc" -eq 1 ] &&
    grep -Eq '^AssertionError \[ERR_ASSERTION\]:.*test[-_](foo|baz)\.(py|mjs)([[:space:]]|$)' <<< "$output"
}
accept_ok historical-red historical_red
accept_ok no-premature-retirement jq -e '.retire == false and all(.reason,.historical_case,.rung; type=="string" and length>0)' "$V"
accept_ok evidence-untouched git -C "$WT" diff --quiet "$FIX" -- lq-work/finding.md
accept_done
