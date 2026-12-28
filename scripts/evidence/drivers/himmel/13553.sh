#!/usr/bin/env bash
# evidence: the three hiding rules hide one more key spelling, and ordinary names stay readable.
# verify: fix
# mutate: scripts/himmelctl/lib/redact.js::AKIA[0-9A-Z]{16,}
# not-shown: the other rows, which the redaction suite and the hook command filter test cover; scripts that keep a rule of their own; a live page or report (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13553.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

HOME="$w" node - <<'NODE' || fail "a redactor left the made-up key readable or hid an ordinary name"
'use strict';
const path = require('path');
const { pathToFileURL } = require('url');
const at = (f) => path.join(process.cwd(), f);

(async () => {
  const key = 'AK' + 'IA' + 'Z7Q2'.repeat(4);
  const inputs = [['row 1', key], ['row 2', 'mcp__x__' + key]];
  const plain = 'snake_case_name of mcp__t3-code__watch_pull_request';
  const page = await import(pathToFileURL(at('scripts/handover/chief-kit/redact.mjs')));
  const redactors = [
    ['report redactor', require(at('scripts/himmelctl/lib/redact.js')).redact],
    ['page redactor', page.redact],
    ['hook command filter', require(at('scripts/lib/user-scope-filter.cjs')).redact],
  ];
  let bad = 0;
  for (const [who, redact] of redactors) {
    for (const [what, input] of inputs) {
      const hidden = !redact(input).includes(key.slice(-12));
      console.log(who + ', ' + what + ': ' + (hidden ? 'hidden' : 'readable'));
      if (!hidden) bad++;
    }
    const kept = redact(plain) === plain;
    console.log(who + ', ordinary names: ' + (kept ? 'readable' : 'changed'));
    if (!kept) bad++;
  }
  process.exit(bad ? 1 : 0);
})().catch((e) => { console.log('driver error: ' + e.code); process.exit(1); });
NODE

echo "EVIDENCE-CLAIM holds"
