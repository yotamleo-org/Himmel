#!/usr/bin/env bash
# evidence: the further steps hide their rows in the hiding rules they belong to, and ordinary text stays readable.
# verify: fix
# mutate: scripts/himmelctl/lib/redact.js::if (!harmless(name, value))
# not-shown: the other rows, which the redaction suite and the hook command filter test cover; scripts that keep a rule of their own; a live page or report (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
: "${TMPDIR:?}"
# shellcheck source=/dev/null
. scripts/lib/prim.sh || fail "no shared library"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT

HOME="$w" node - <<'NODE' || fail "a rule left a made-up value readable or changed ordinary text"
'use strict';
const path = require('path');
const { pathToFileURL } = require('url');
const at = (f) => path.join(process.cwd(), f);

(async () => {
  const made = 'zq9K'.repeat(4);
  const first = 'AUTH_TOKEN';
  const other = 'DB_PASSWORD';
  const end = 'secret';
  const rows = {
    'row 1': [end + '-key: abcdefgh=', 'cdefgh'],
    'row 2': ['{"' + end + 's": ["' + made + '", "two"]}', made.slice(-6)],
    'row 3': [other + ' => "' + made + '"', made.slice(-6)],
    'row 4': [first + '=n_basic 7basic ' + made, made.slice(-6)],
    'row 5': [first + '=n_basic ' + end + '-key="zq9Kf3" end', 'zq9Kf3'],
    'row 6': [first + '=n_Bearer "' + made + '": done', made.slice(-6)],
    'row 7': ['use Bearer "' + made + '" now', made.slice(-6)],
    'row 8': ['{"' + first + '": 73918264}', '918264'],
    'row 9': [other + ' => sunshine end', 'sunshine'],
  };
  const plain = ['secret-scan: clean', 'token-count: 12345', '{"input_tokens": 73918264, "model": 7}', 'the bearer "token" header'];
  const commands = ['run the check => done', 'the bearer "token" header', 'the standardbearer communications team'];
  const page = await import(pathToFileURL(at('scripts/handover/chief-kit/redact.mjs')));
  const redactors = [
    ['report redactor', require(at('scripts/himmelctl/lib/redact.js')).redact, Object.keys(rows), plain],
    ['page redactor', page.redact, ['row 4', 'row 6', 'row 7'], plain],
    ['hook command filter', require(at('scripts/lib/user-scope-filter.cjs')).redact, ['row 2', 'row 3', 'row 4', 'row 7', 'row 9'], commands],
  ];
  let bad = 0;
  const say = (who, what, good, yes, no) => { console.log(who + ', ' + what + ': ' + (good ? yes : no)); if (!good) bad++; };
  for (const [who, redact, own, ordinary] of redactors) {
    for (const name of own) say(who, name, !redact(rows[name][0]).includes(rows[name][1]), 'hidden', 'readable');
    say(who, 'ordinary text', ordinary.every((text) => redact(text) === text), 'readable', 'changed');
  }
  process.exit(bad ? 1 : 0);
})().catch((e) => { console.log('driver error: ' + e.code); process.exit(1); });
NODE

echo "EVIDENCE-CLAIM holds"
