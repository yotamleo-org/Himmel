#!/usr/bin/env bash
# evidence: A T3 tool name of at most 64 characters, made of plain words and at most two short ids, stays readable after redaction when its tool part is 32 characters or longer, and the random and key-shaped parts listed below stay masked behind an mcp__ prefix.
# verify: fix
# mutate: scripts/himmelctl/lib/redact.js::isPlainToolSegment(m[2])
set -u
# not-shown: the live Tool Health answer of a running config UI; see https://github.com/yotamleo-org/Himmel

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/himmelctl/lib/redact.js ] || fail "no redaction library at this ref"

node - <<'EOF' || fail "see the FAIL lines above"
const path = require('path');
const { redact, REDACTED } = require(path.resolve('scripts/himmelctl/lib/redact.js'));
let bad = 0;
const check = (what, ok) => { console.log((ok ? 'ok   ' : 'FAIL ') + what); if (!ok) bad++; };
const long = ['mcp', 't3-code', ['t3', 'environment', 'preferences', 'update'].join('_')].join('__');
check('the long T3 tool name stays readable', redact(long) === long);
check('the long T3 tool name stays readable inside a sentence', redact('denied ' + long + ' twice') === 'denied ' + long + ' twice');
const mixed = 'aB3dE5fG7h'.repeat(4);
const misses = {
  'a random 40-character part': mixed,
  'a long hex part': 'get_' + '0123456789abcdef'.repeat(2),
  'a random part with one underscore': mixed.slice(0, 20) + '_' + mixed.slice(20),
  'a key prefix with a random part': ['sk', 'live', mixed.slice(0, 24)].join('_'),
  'words with digits mixed in': ['list', 'all', 'abc123def456', 'environment', 'values'].join('_'),
  'a random key cut into short chunks': Array(8).fill('a1B2c').join('_'),
};
for (const [what, tool] of Object.entries(misses)) check('masked: ' + what, redact('mcp__srv__' + tool) === REDACTED);
check('masked: a random server part before plain words', redact('mcp__' + mixed.slice(0, 20) + '__list_environment_preference_vals') === REDACTED);
process.exit(bad ? 1 : 0);
EOF
echo "EVIDENCE-CLAIM holds"
