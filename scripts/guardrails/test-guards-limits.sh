#!/usr/bin/env bash
# scripts/guardrails/test-guards-limits.sh [guards.json] - every limits key names a knob its knobReader reads; retired budget keys stay absent
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
FAILS=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2' want '$3'"; FAILS=$((FAILS + 1)); fi
}

ghosts() {
  node - "$ROOT" "$1" <<'JS'
const { existsSync, readFileSync } = require('node:fs');
const { join } = require('node:path');
const [root, file] = process.argv.slice(2);
const limits = JSON.parse(readFileSync(file, 'utf8')).limits;
const retired = ['usageCapThreshold', 'apiMaxConcurrent'].filter(key => Object.hasOwn(limits, key));
const bad = retired.map(key => key + ' (retired)');
for (const [key, spec] of Object.entries(limits)) {
  if (retired.includes(key)) continue;
  const reader = typeof spec.knobReader === 'string' ? join(root, spec.knobReader) : '';
  if (typeof spec.knob !== 'string' || !reader || !existsSync(reader) || !readFileSync(reader, 'utf8').includes(spec.knob)) bad.push(key);
}
console.log(bad.join(' '));
JS
}

mutate() {
  node -e 'const fs = require("fs"); const [s, d, f] = process.argv.slice(1); const j = JSON.parse(fs.readFileSync(s, "utf8")); new Function("j", f)(j); fs.writeFileSync(d, JSON.stringify(j));' "$GUARDS" "$TMP/$1.json" "$2"
}

GUARDS="${1:-$ROOT/scripts/guardrails/guards.json}"
check "every limits key names a knob its reader reads, no retired key" "$(ghosts "$GUARDS")" ""

if [ $# -eq 0 ]; then
  mutate unread 'j.limits.ghostKey = { type: "integer", default: 1, zeroDisables: false };'
  check "a copy with an unread key fails" "$(ghosts "$TMP/unread.json")" "ghostKey"
  mutate stale 'j.limits.fleetCap.knob = "HIMMEL_NO_SUCH_KNOB";'
  check "a copy whose reader no longer names the knob fails" "$(ghosts "$TMP/stale.json")" "fleetCap"
  mutate retired 'j.limits.usageCapThreshold = { type: "integer", default: 90, zeroDisables: false, max: 100, knob: "AFK_LIMIT", knobReader: "scripts/afk/build-plan.sh" }; j.limits.apiMaxConcurrent = { type: "integer", default: 10, zeroDisables: false };'
  check "a copy holding the retired budget keys fails" "$(ghosts "$TMP/retired.json")" "usageCapThreshold (retired) apiMaxConcurrent (retired)"
fi

[ "$FAILS" -eq 0 ] || { echo "$FAILS FAILED"; exit 1; }
echo "PASS"
