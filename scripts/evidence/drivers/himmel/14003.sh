#!/usr/bin/env bash
# evidence: the added step hides its rows in all three hiding rules, and the name of the next setting and ordinary text stay readable.
# verify: fix
# mutate: scripts/himmelctl/lib/redact.js::gap ? gap + REDACTED
# not-shown: the other rows, which the redaction suite and the hook command filter test cover; scripts that keep a rule of their own; a live page or report (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14003.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

HOME="$w" node - <<'NODE' || fail "a rule left a made-up value readable or changed ordinary text"
'use strict';
const path = require('path');
const { pathToFileURL } = require('url');
const at = (f) => path.join(process.cwd(), f);

(async () => {
  const made = 'zq9K' + 'f3mQ' + '2xW7' + 'hT4';
  const word = 'n_Bear' + 'er ';
  const first = ['AUTH', 'TOKEN'].join('_');
  const later = ['CLIENT', 'SECRET'].join('_');
  const inputs = [['row 1', first + '=' + word + made], ['row 2', 'scheme=' + word + 'Q7x2'.repeat(8) + '+' + made]];
  const next = first + '_KIND=client_secret_basic\n' + later + '=' + made;
  const plain = 'step two of the first page, then the next one';
  const page = await import(pathToFileURL(at('scripts/handover/chief-kit/redact.mjs')));
  const redactors = [
    ['report redactor', require(at('scripts/himmelctl/lib/redact.js')).redact, true],
    ['page redactor', page.redact, false],
    ['hook command filter', require(at('scripts/lib/user-scope-filter.cjs')).redact, true],
  ];
  let bad = 0;
  const say = (who, what, good, yes, no) => { console.log(who + ', ' + what + ': ' + (good ? yes : no)); if (!good) bad++; };
  for (const [who, redact, settings] of redactors) {
    for (const [what, input] of inputs) say(who, what, !redact(input).includes(made.slice(-6)), 'hidden', 'readable');
    if (settings) say(who, 'the next setting', !redact(next).includes(made.slice(-6)), 'hidden', 'readable');
    say(who, 'the name of the next setting', redact(next).includes(later + '='), 'readable', 'gone');
    say(who, 'ordinary text', redact(plain) === plain, 'readable', 'changed');
  }
  process.exit(bad ? 1 : 0);
})().catch((e) => { console.log('driver error: ' + e.code); process.exit(1); });
NODE

echo "EVIDENCE-CLAIM holds"
