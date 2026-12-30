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

dupCheck=$("$node_bin" -e "
const reg = require('$registry');
const ids = reg.cadences.map((r) => r.id);
const seen = new Set();
const dups = [];
for (const id of ids) { if (seen.has(id)) dups.push(id); seen.add(id); }
console.log(dups.join(','));
")
[ -z "$dupCheck" ] || fail "case c: duplicate cadence registry id(s): $dupCheck"
echo "ok: case c — every cadence-registry.json id is unique"

graphDesc=$("$node_bin" -e "
const reg = require('$registry');
const row = reg.cadences.find((r) => r.id === 'graphmap');
process.stdout.write(row ? row.description : '');
")
[ -n "$graphDesc" ] || fail "case d: no graphmap row in the registry"
case "$graphDesc" in *weekly*|*Weekly*) fail "case d: the graphmap description still says weekly: $graphDesc" ;; esac
case "$graphDesc" in *"luna/himmel"*) fail "case d: the graphmap description still says the luna and himmel graphs are both refreshed: $graphDesc" ;; esac
for want in 'hourly free structural (AST)' 'daily semantic refresh of himmel' 'luna graph is off unless opted in'; do
  grepq "$graphDesc" -F -- "$want" || fail "case d: the graphmap description does not say: $want: $graphDesc"
done
guideRow=$(grep -F -- "id: 'graphmap', req: 'vault', d:" "$repo_root/docs/guide/installer-journey.html" || true)
[ -n "$guideRow" ] || fail "case d: the installer journey page has no graphmap row"
case "$guideRow" in *[Ww]eekly*) fail "case d: the installer journey graphmap row says weekly: $guideRow" ;; esac
case "$guideRow" in *"luna/himmel"*) fail "case d: the installer journey graphmap row still says the luna and himmel graphs are both refreshed: $guideRow" ;; esac
for want in 'hourly free structural (AST)' 'daily semantic refresh' 'luna graph is opt-in'; do
  grepq "$guideRow" -F -- "$want" || fail "case d: the installer journey graphmap row does not say: $want: $guideRow"
done
echo "ok: case d — the graphmap description says hourly structural, daily semantic and Luna opt-in, with no weekly wording (registry and installer page)"

offered=$("$node_bin" -e "
const { offeredCadenceRows } = require('$repo_root/scripts/himmelctl/bin.js');
const has = () => offeredCadenceRows('none').some((r) => r.id === 'himmel-update');
process.env.HIMMELCTL_REPO_ROOT = '$repo_root';
const inCheckout = has();
process.env.HIMMELCTL_REPO_ROOT = '$repo_root/scripts';
console.log(inCheckout + ',' + has());
")
[ "$offered" = "true,false" ] || fail "case e: himmel-update is offered only from a git checkout (got: $offered)"
echo "ok: case e — himmel-update is offered only from a git checkout"

echo "PASS"
