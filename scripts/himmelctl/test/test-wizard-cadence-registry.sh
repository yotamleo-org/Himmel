#!/usr/bin/env bash
# test-wizard-cadence-registry.sh: CI staleness lint for scripts/himmelctl/lib/cadence-registry.json.

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
registry="$repo_root/scripts/himmelctl/lib/cadence-registry.json"
[ -f "$registry" ] || { echo "FAIL: $registry not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

node_bin=$(command -v node)

work=$(mktemp -d "${TMPDIR:-/tmp}/cadence-registry-lint.XXXXXX")
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

lint_registry() {
  local _root="$1" _reg="$2"
  "$node_bin" -e "
const fs = require('fs');
const path = require('path');
const root = process.argv[1];
const reg = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
let bad = 0;
for (const row of reg.cadences) {
  const p = path.join(root, row.script);
  if (!fs.existsSync(p)) {
    console.log('FAIL ' + row.id + ': script not found: ' + row.script);
    bad++;
    continue;
  }
  const src = fs.readFileSync(p, 'utf8');
  for (const fn of ['cmd_arm', 'cmd_status', 'cmd_disarm']) {
    if (!new RegExp('^' + fn + '\\\\(\\\\)', 'm').test(src)) {
      console.log('FAIL ' + row.id + ': ' + row.script + ' has no ' + fn + '()');
      bad++;
    }
  }
}
if (bad === 0) console.log('PASS');
process.exit(bad === 0 ? 0 : 1);
" "$_root" "$_reg"
}

set +e
outA=$(lint_registry "$repo_root" "$registry"); rcA=$?
set -e
[ "$rcA" -eq 0 ] || fail "case a: the real cadence-registry.json should lint clean (got rc=$rcA): $outA"
grepq "$outA" '^PASS$' || fail "case a: expected a PASS line (got: $outA)"
echo "ok: case a — the real cadence-registry.json lints clean (every row's script exists and defines cmd_arm/cmd_status/cmd_disarm)"

brokenScript="$work/broken-cadence.sh"
cat > "$brokenScript" <<'SH'
#!/usr/bin/env bash
cmd_arm() { :; }
cmd_status() { :; }
SH
brokenRegistry="$work/broken-registry.json"
cat > "$brokenRegistry" <<JSON
{"cadences":[{"id":"broken-unit","script":"$(basename "$brokenScript")","description":"x","requires":"none","recommended":false}]}
JSON
set +e
outB=$(lint_registry "$work" "$brokenRegistry"); rcB=$?
set -e
[ "$rcB" -ne 0 ] || fail "case b: a script missing cmd_disarm() should fail the lint (got rc=$rcB): $outB"
grepq "$outB" -F -- 'broken-unit' \
  || fail "case b: the failure should name the offending row id (got: $outB)"
grepq "$outB" -F -- 'cmd_disarm' \
  || fail "case b: the failure should name the missing function (got: $outB)"
echo "ok: case b — a script missing cmd_disarm() fails the SAME lint logic, naming the row and the missing function — proves the lint actually discriminates"

lint_fields() {
  "$node_bin" -e "
const fs = require('fs');
const path = require('path');
const [root, file] = process.argv.slice(1);
const reg = JSON.parse(fs.readFileSync(file, 'utf8'));
const rows = [...reg.cadences, ...(reg.ownJobs || [])];
const ids = new Set(rows.map((r) => r.id));
const bad = [];
const seen = new Set();
if (!(reg.ownJobs || []).length) bad.push('ownJobs: no rows');
for (const r of reg.ownJobs || []) if (r.script) bad.push(r.id + ': an own job names its file as runs, not script');
for (const r of rows) {
  if (seen.has(r.id)) bad.push(r.id + ': the id stands twice');
  seen.add(r.id);
  for (const f of ['startedBy', 'every', 'reads', 'writes', 'nearest', 'endsWhen'])
    if (typeof r[f] !== 'string' || !r[f].trim()) bad.push(r.id + ': ' + f + ' is empty');
  if (r.nearest !== 'none' && (r.nearest === r.id || !ids.has(r.nearest))) bad.push(r.id + ': nearest names no other row: ' + r.nearest);
  for (const f of [r.script || r.runs, ...(r.units || [])])
    if (!f || !fs.existsSync(path.join(root, f))) bad.push(r.id + ': file not found: ' + f);
}
console.log(bad.join('\n') || 'PASS');
process.exit(bad.length ? 1 : 0);
" "$1" "$2"
}

outC=$(lint_fields "$repo_root" "$registry") || fail "case c: $outC"
echo "ok: case c — every row of both lists is filled, its files exist, its id stands once and nearest names another row"

refuses() {
  local want="$1" edit="$2" out rc=0
  "$node_bin" -e "
const fs = require('fs');
const reg = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
const row = reg.ownJobs[0];
$edit
fs.writeFileSync(process.argv[2], JSON.stringify(reg));
" "$registry" "$work/fault.json"
  out=$(lint_fields "$repo_root" "$work/fault.json") || rc=$?
  if [ "$rc" -ne 1 ] || ! grepq "$out" -F -- "$want"; then fail "case c: a list with this fault should be refused ($want), got rc=$rc: $out"; fi
}
refuses 'reads is empty' "row.reads = ' ';"
refuses 'the id stands twice' "row.id = reg.cadences[0].id;"
refuses 'nearest names no other row' "row.nearest = 'nothing-like-it';"
refuses 'file not found' "row.runs = 'scripts/no-such-job.sh';"
refuses 'names its file as runs, not script' "row.script = row.runs;"
echo "ok: case c — an empty field, a doubled id, an unknown nearest, a missing file and a file named as script are each refused"

offered=$("$node_bin" -e "
const { offeredCadenceRows } = require('$repo_root/scripts/himmelctl/bin.js');
const has = () => offeredCadenceRows('none').some((r) => r.id === 'himmel-update');
process.env.HIMMELCTL_REPO_ROOT = '$repo_root';
const inCheckout = has();
process.env.HIMMELCTL_REPO_ROOT = '$repo_root/scripts';
console.log(inCheckout + ',' + has());
")
[ "$offered" = "true,false" ] || fail "case d: himmel-update is offered only from a git checkout (got: $offered)"
echo "ok: case d — himmel-update is offered only from a git checkout"

echo "PASS"
