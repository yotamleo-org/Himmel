#!/usr/bin/env bash
# evidence: the shadow ledger suite's three made-up-day tests pass at 00:00, 00:05, 00:06, 00:09, 12:00 and 23:59 UTC
# verify: fix
# mutate: scripts/trust/tests/shadow-ledger.test.mjs::if (ts > now) return now;
# not-shown: one test that runs exactly at midnight UTC can still fail, and the machine clock is never set: a Node preload shifts Date and file times (https://nodejs.org/api/cli.html#--importmodule)
set -u

setup() { echo "EVIDENCE-SETUP $1"; exit 2; }
tmp="${TMPDIR:?}/ev14209.$$"
mkdir "$tmp" "$tmp/scratch" || setup 'the scratch folder could not be made'
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/clock.mjs" <<'EOF' || setup 'the clock preload could not be written'
import fs from 'node:fs';

const Real = Date;
if (!process.env.FAKE_OFFSET_MS) {
  const day = new Real().toISOString().slice(0, 10);
  process.env.FAKE_OFFSET_MS = String(Real.parse(day + 'T' + process.env.FAKE_UTC + ':00.000Z') - Real.now());
}
const offset = Number(process.env.FAKE_OFFSET_MS);
globalThis.Date = class extends Real {
  constructor(...a) { if (a.length) super(...a); else super(Real.now() + offset); }
  static now() { return Real.now() + offset; }
};
for (const name of ['statSync', 'lstatSync', 'fstatSync']) {
  const real = fs[name];
  fs[name] = (...a) => {
    const s = real(...a);
    if (s) {
      const ms = s.mtimeMs + offset;
      Object.defineProperties(s, { mtimeMs: { value: ms }, mtime: { value: new Real(ms) } });
    }
    return s;
  };
}
const realUtimes = fs.utimesSync;
const unshift = (t) => (t instanceof Real ? t.getTime() / 1000 : Number(t)) - offset / 1000;
fs.utimesSync = (p, a, m) => realUtimes(p, unshift(a), unshift(m));
EOF

[ -s "$tmp/clock.mjs" ] || setup 'the clock preload is empty'

bad=0
for at in 00:00 00:05 00:06 00:09 12:00 23:59; do
    TMPDIR="$tmp/scratch" FAKE_UTC="$at" FAKE_OFFSET_MS='' NODE_OPTIONS="--import=\"$tmp/clock.mjs\"" \
        node --test --test-reporter=tap --test-name-pattern='an edited row is damage|rows exits 1 when it cannot vouch|--session counts only the named sessions' \
        scripts/trust/tests/shadow-ledger.test.mjs >"$tmp/out" 2>&1
    rc=$?
    pass="$(sed -n 's/^# pass //p' "$tmp/out")"
    failed="$(sed -n 's/^# fail //p' "$tmp/out")"
    echo "$at UTC: pass ${pass:-none}, fail ${failed:-none}"
    grep -E '^ *not ok ' "$tmp/out" | sed -E 's/^ *not ok [0-9]+ - /  failed: /'
    [ "$rc" -eq 0 ] && [ "${failed:-1}" -eq 0 ] && [ "${pass:-0}" -eq 3 ] || bad=1
done

[ "$bad" -eq 0 ] || { echo "EVIDENCE-CLAIM fails: a test fails at one of these times of day"; exit 1; }
echo "EVIDENCE-CLAIM holds"
