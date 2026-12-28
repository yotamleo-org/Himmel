#!/usr/bin/env bash
# evidence: the further steps hide their rows in the hiding rules they belong to, and ordinary text and the name of a next setting stay readable.
# verify: fix
# mutate: scripts/himmelctl/lib/redact.js::spans.push(
# not-shown: the other rows, which the redaction suite and the hook command filter test cover; scripts that keep a rule of their own; a live page or report (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14241.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

HOME="$w" node - <<'NODE' || fail "a rule left a made-up value readable or changed ordinary text"
'use strict';
const path = require('path');
const { pathToFileURL } = require('url');
const at = (f) => path.join(process.cwd(), f);

(async () => {
  const made = 'zq9K'.repeat(4);
  const phrase = 'correct horse battery';
  const small = 'abcdefgh';
  const nested = (value, times) => { let text = value; for (let i = 0; i < times; i++) text = JSON.stringify(text); return text; };
  const first = 'AUTH_TOKEN';
  const other = 'DB_PASSWORD';
  const rows = {
    'row 1': [nested({ [other]: phrase }, 1), phrase.slice(-6)],
    'row 2': [nested({ [first]: 'Bearer ' + small }, 1), small.slice(-6)],
    'row 3': [other + '=' + made.slice(0, 5) + ',' + made, made.slice(-6)],
    'row 4': [other + '=' + '"' + phrase + String.fromCharCode(10) + phrase + '"', phrase.slice(-6)],
    'row 5': [nested({ [other]: phrase }, 2), phrase.slice(-6)],
    'row 6': [first + '=' + 'n_Bearer abc=' + small, small.slice(-6)],
    'row 7': [first + '=' + 'Bearer "' + made + '" end', made.slice(-6)],
  };
  const plain = [first + '_KIND=client_secret_basic is not supported here', first + '_KIND=client_secret_basic HOSTNAME: seven', 'http_bearer token is missing'];
  const tails = [' is not supported here', ' HOSTNAME: seven', ' token is missing'];
  const page = await import(pathToFileURL(at('scripts/handover/chief-kit/redact.mjs')));
  const redactors = [
    ['report redactor', require(at('scripts/himmelctl/lib/redact.js')).redact, ['row 1', 'row 2', 'row 3', 'row 4', 'row 5', 'row 6', 'row 7']],
    ['page redactor', page.redact, ['row 2', 'row 6', 'row 7']],
    ['hook command filter', require(at('scripts/lib/user-scope-filter.cjs')).redact, ['row 1', 'row 2', 'row 6', 'row 7']],
  ];
  let bad = 0;
  const say = (who, what, good, yes, no) => { console.log(who + ', ' + what + ': ' + (good ? yes : no)); if (!good) bad++; };
  for (const [who, redact, own] of redactors) {
    for (const name of own) say(who, name, !redact(rows[name][0]).includes(rows[name][1]), 'hidden', 'readable');
    say(who, 'ordinary text and the next name', plain.every((text, i) => redact(text).endsWith(tails[i])), 'readable', 'changed');
  }
  process.exit(bad ? 1 : 0);
})().catch((e) => { console.log('driver error: ' + e.code); process.exit(1); });
NODE

echo "EVIDENCE-CLAIM holds"
