#!/usr/bin/env bash
# Promise: the live-target router names every machine a change needs from its changed paths and the ticket's recorded target, never weaker than the path floor, and an input or table it cannot read exits 4 or 5 and never prints an empty set.
# Layer: the committed router and table run from a scratch copy of the tree with a fake state command, a fake machine picker and a scratch HOME; four rows run the real himmel-state.mjs against a scratch database. No VM, cloud or network.
# Nearest test: scripts/evidence/test-mutate-targets.sh checks the declared mutation of the evidence driver that runs this router.
set -uo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$REPO/scripts/lib/prim.sh" || exit 1
ROOT="$(tmpdir)" || exit 1
trap 'rm -rf "$ROOT"' EXIT

P=0
F=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
fail() { F=$((F + 1)); printf 'FAIL - %s\n' "$1" >&2; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got: [$2] want: [$3])"; fi; }

N=0
T=""
new_tree() {
    N=$((N + 1))
    T="$ROOT/t$N"
    mkdir -p "$T/scripts/verify" "$T/scripts/evidence" "$T/scripts/state" "$T/scripts/lanes" "$T/home"
    cp "$REPO/scripts/verify/live-target.mjs" "$REPO/scripts/verify/live-targets.json" "$REPO/scripts/verify/paths.tsv" "$T/scripts/verify/" 2>/dev/null
    cp "$REPO/scripts/evidence/required.sh" "$T/scripts/evidence/" 2>/dev/null
    cat >"$T/scripts/state/himmel-state.mjs" <<'JS'
import fs from 'node:fs';
const [, , proof, list, key] = process.argv;
if (process.env.FAKE_STATE_LOG) fs.appendFileSync(process.env.FAKE_STATE_LOG, `${proof} ${list} ${key}\n`);
const own = process.env[`FAKE_PROOF_${String(key).replace(/-/g, '_')}`];
const out = own !== undefined ? own : process.env.FAKE_PROOF_OUT;
if (out !== undefined) process.stdout.write(`${out}\n`);
else process.stderr.write('himmel-state: no database; nothing to do\n');
process.exit(Number(process.env.FAKE_PROOF_RC || 0));
JS
    cat >"$T/scripts/lanes/balance-machines.mjs" <<'JS'
import fs from 'node:fs';
if (process.env.FAKE_PICK_LOG) fs.appendFileSync(process.env.FAKE_PICK_LOG, `${process.argv.slice(2).join(' ')}\n`);
if (process.env.FAKE_PICK_RC && process.env.FAKE_PICK_RC !== '0') { process.stderr.write('no machine\n'); process.exit(Number(process.env.FAKE_PICK_RC)); }
process.stdout.write(process.env.FAKE_PICK_EMPTY_ID ? '{"id":""}\n' : '{"id":"mac-mini-1","os":"macos"}\n');
JS
}

OUT="" RC=0
route() {
    OUT="$(env -u HIMMEL_MACHINES_CONFIG HOME="$T/home" "$@" 2>"$T/err")"
    RC=$?
}
run_router() { route node "$T/scripts/verify/live-target.mjs" "$@"; }

js() { printf '%s' "$OUT" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const j=JSON.parse(s);const r=(function(){return eval(process.argv[1])})();process.stdout.write(String(r))})' "$1" 2>/dev/null; }
targets() { js 'j.required.map(r=>r.target).join(",")'; }

edit_table() {
    node -e 'const f=process.argv[1],fs=require("fs");const t=JSON.parse(fs.readFileSync(f,"utf8"));(function(){eval(process.argv[2])})();fs.writeFileSync(f,JSON.stringify(t))' "$T/scripts/verify/live-targets.json" "$1"
}

floor_row() {
    new_tree
    run_router route --key DEMO-1 --recorded sandbox --changed-file "$3" --json
    check "floor: $1" "$RC $(targets) $(js 'j.kept.join(",")')" "0 $2 $3"
}

table_modes() { node -e 'const t=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(Object.entries(t.targets).map(([k,v])=>k+"="+(v.gate||"-")+"/"+(v.loop===undefined?"-":v.loop)).join(" "))' "$REPO/scripts/verify/live-targets.json" 2>/dev/null; }
check "table: every committed gate is observe" "$(table_modes)" "sandbox=-/- container=observe/true full_vm=observe/true tart=observe/false microvm=observe/false boat=observe/false"

floor_row "microvm path" microvm scripts/vm/microvm/poc.sh
floor_row "gcp-worker path" microvm scripts/station-ops/gcp-worker.sh
floor_row "boat path" boat scripts/vm/boat/boat-run.sh
floor_row "darwin path" tart scripts/machine-setup/macos.sh
floor_row "vm path" full_vm scripts/vm/launch-guest.sh
floor_row "vmsdk path" full_vm scripts/lib/vmsdk.py
floor_row "vbox path" full_vm scripts/lib/vbox.py
floor_row "vms.json path" full_vm scripts/lib/vms.json
floor_row "vm-guest-excludes path" full_vm scripts/lib/vm-guest-excludes.sh
floor_row "destination-policy txt file is kept" microvm scripts/vm/microvm/destination-policy.txt
floor_row "egress-hosts txt file is kept" microvm scripts/vm/microvm/egress-hosts.txt
floor_row "host-exec-paths txt file is kept" microvm scripts/vm/microvm/host-exec-paths.txt
floor_row "poc-suites txt file is kept" boat scripts/vm/boat/poc-suites.txt

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/microvm/notes.txt --json
check "floor: another txt file is not kept" "$RC $(js 'j.required.length') $(js 'j.kept.length')" "0 0 0"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --json
check "recorded sandbox, scripts/vm path needs full_vm" "$RC $(targets)" "0 full_vm"

new_tree
run_router route --key DEMO-1 --recorded microvm --changed-file scripts/vm/launch-guest.sh --json
check "recorded microvm, vm path needs both" "$RC $(targets)" "0 full_vm,microvm"

new_tree
run_router route --key DEMO-1 --recorded full_vm --changed-file scripts/machine-setup/macos.sh --json
check "recorded full_vm, darwin path needs tart only" "$RC $(targets)" "0 tart"

for rec in sandbox full_vm microvm; do
    new_tree
    run_router route --key DEMO-1 --recorded "$rec" --changed-file docs/guide.md --changed-file scripts/vm/test-x.sh --changed-file scripts/evidence/drivers/himmel/1.sh --json
    check "recorded $rec, docs-only change needs nothing" "$RC $(js 'j.required.length') $(js 'j.kept.length')" "0 0 0"
done

new_tree
run_router route --key DEMO-1 --recorded full_vm --json
check "recorded full_vm, empty changed list needs nothing" "$RC $(js 'j.required.length')" "0 0"

new_tree
FAKE_STATE_LOG="$T/state.log" FAKE_PROOF_RC=1 route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file docs/guide.md --json
check "docs-only change does not read the record" "$RC $(js 'j.required.length') [$(cat "$T/state.log" 2>/dev/null)]" "0 0 []"

new_tree
run_router route --key DEMO-1 --recorded full_vm --changed-file scripts/foo/bar.sh --json
check "recorded full_vm, runtime path outside the floor needs full_vm" "$RC $(targets)" "0 full_vm"

new_tree
FAKE_PROOF_DEMO_1='[{"ticket":"DEMO-1","needs_model_call":0,"proof_target":"sandbox","updated_at":"2026-12-01T10:00:00.000Z","event_id":3}]' \
FAKE_PROOF_DEMO_2='[{"ticket":"DEMO-2","needs_model_call":1,"proof_target":"container","updated_at":"2026-12-01T10:00:00.000Z","event_id":4}]' \
    route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --key DEMO-2 --changed-file scripts/foo/bar.sh --json
check "two keys: the higher record counts" "$RC $(targets) $(js 'j.keys.join(",")')" "0 container DEMO-1,DEMO-2"

new_tree
FAKE_PROOF_OUT='[]' route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "proof list prints [] is sandbox" "$RC $(js 'j.required.length') $(js 'j.kept.join(",")')" "0 0 scripts/foo/bar.sh"

new_tree
FAKE_PROOF_OUT='[]' route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file scripts/vm/launch-guest.sh --json
check "proof list prints [] with a vm path needs full_vm" "$RC $(targets)" "0 full_vm"

new_tree
FAKE_PROOF_OUT='[{"ticket":"DEMO-1","needs_model_call":1,"proof_target":"container","updated_at":"2026-12-01T10:00:00.000Z","event_id":4}]' \
    route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "proof list prints a container row: container" "$RC $(targets)" "0 container"

new_tree
route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "no state database exits 4" "$RC [$OUT]" "4 []"

new_tree
FAKE_PROOF_OUT='not json at all' route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "proof list prints no JSON exits 4" "$RC [$OUT]" "4 []"

new_tree
FAKE_PROOF_OUT='{"ticket":"DEMO-1"}' route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "proof list prints an object, not a list, exits 4" "$RC [$OUT]" "4 []"

new_tree
FAKE_PROOF_OUT='[]' FAKE_PROOF_RC=1 route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "proof list fails exits 4" "$RC [$OUT]" "4 []"

new_tree
FAKE_PROOF_OUT='[{"ticket":"DEMO-1","needs_model_call":0,"proof_target":"bogus","updated_at":"x","event_id":3}]' \
    route node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "unknown recorded target exits 4" "$RC [$OUT]" "4 []"

new_tree
run_router route --key DEMO-1 --recorded bogus --changed-file scripts/foo/bar.sh --json
check "unknown --recorded target exits 4" "$RC [$OUT]" "4 []"

new_tree
rm -f "$T/scripts/verify/paths.tsv"
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --json
check "paths.tsv missing exits 4" "$RC [$OUT]" "4 []"

new_tree
rm -f "$T/scripts/evidence/required.sh"
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --json
check "required.sh missing exits 4" "$RC [$OUT]" "4 []"

new_tree
rm -f "$T/scripts/verify/live-targets.json"
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/guide.md --json
check "missing table exits 5" "$RC [$OUT]" "5 []"

new_tree
printf '{"schema":1,"targets":' >"$T/scripts/verify/live-targets.json"
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/guide.md --json
check "broken table exits 5" "$RC [$OUT]" "5 []"

new_tree
edit_table 'delete t.floor'
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/guide.md --json
check "incomplete table exits 5 (no floor)" "$RC [$OUT]" "5 []"

new_tree
edit_table 'delete t.targets.boat'
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/guide.md --json
check "incomplete table exits 5 (no boat target)" "$RC [$OUT]" "5 []"

new_tree
edit_table 't.targets.full_vm.gate="maybe"'
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/guide.md --json
check "incomplete table exits 5 (unknown gate)" "$RC [$OUT]" "5 []"

new_tree
edit_table 't.floor[0].target="nowhere"'
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/guide.md --json
check "incomplete table exits 5 (floor row names no target)" "$RC [$OUT]" "5 []"

new_tree
edit_table 't.targets.tart.gate="enforce"'
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/guide.md --json
check "table: a target with loop false on enforce exits 5" "$RC [$OUT]" "5 []"

new_tree
edit_table 't.targets.full_vm.gate="enforce"'
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --json
check "table: a loop target on enforce routes with its gate" "$RC $(js 'j.required[0].gate')" "0 enforce"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --changed-file docs/x.md --changed-file scripts/vm/launch-guest.sh --json
check "json: one required row with every field" "$RC $(js 'Object.keys(j.required[0]).join(",")') $(js 'JSON.stringify([j.required[0].backend,j.required[0].capability,j.required[0].profile,j.required[0].gate,j.required[0].loop,j.required[0].machine])') $(js 'j.kept.join(",")')" '0 target,backend,capability,profile,gate,loop,reason,machine ["vbox","vbox-vm","worker-vm","observe",true,null] scripts/vm/launch-guest.sh'

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --json
check "json: tart has a null profile" "$RC $(js 'JSON.stringify(j.required[0].profile)') $(js 'j.required[0].loop')" "0 null false"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --changed-file scripts/machine-setup/macos.sh --changed-file scripts/vm/microvm/poc.sh --json
check "several floor targets are all required, once each" "$RC $(targets)" "0 full_vm,tart,microvm"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh
check "text output names the target and exits 0" "$RC $(printf '%s' "$OUT" | grep -c '^full_vm')" "0 1"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/x.md
check "text output for an empty set says none" "$RC $OUT" "0 none"

new_tree
run_router route --recorded sandbox --changed-file docs/x.md
check "usage: no key exits 2" "$RC [$OUT]" "2 []"

new_tree
run_router --key DEMO-1
check "usage: no verb exits 2" "$RC [$OUT]" "2 []"

new_tree
run_router route --key DEMO-1 --bogus
check "usage: unknown flag exits 2" "$RC [$OUT]" "2 []"

new_tree
run_router route --key not-a-key --changed-file docs/x.md
check "usage: a malformed key exits 2" "$RC [$OUT]" "2 []"

new_tree
run_router route --key DEMO-1 --changed-file "$(printf 'a\nb')"
check "usage: a newline in a path exits 2" "$RC [$OUT]" "2 []"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --pick --json
check "pick: no registry, vbox is local" "$RC $(js 'j.required[0].machine')" "0 local"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/microvm/poc.sh --pick --json
check "pick: no registry, gcp exits 3" "$RC $(targets) $(js 'j.required[0].machine')" "3 microvm null"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file docs/x.md --pick --json
check "pick: an empty set picks nothing and exits 0" "$RC $(js 'j.required.length')" "0 0"

new_tree
printf '[]\n' >"$T/home/machines.json"
FAKE_PICK_LOG="$T/pick.log" route env HIMMEL_MACHINES_CONFIG="$T/home/machines.json" node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --pick --json
check "pick: a registry hands the capability to the picker" "$RC $(js 'j.required[0].machine') [$(cat "$T/pick.log" 2>/dev/null)]" "0 mac-mini-1 [pick --capability macos-tart --occupancy-json - --json]"

new_tree
cp "$REPO/scripts/lanes/balance-machines.mjs" "$T/scripts/lanes/balance-machines.mjs"
printf '%s\n' '[{"id":"real-mac","environmentId":"e","os":"macos","arch":"arm64","maxSlots":1,"capabilities":["macos-tart"],"quotaPool":"q","enabled":true}]' >"$T/home/machines.json"
route env HIMMEL_MACHINES_CONFIG="$T/home/machines.json" node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --pick --json
check "pick: the real picker takes the call and names the machine" "$RC $(js 'j.required[0].machine')" "0 real-mac"

new_tree
printf '[]\n' >"$T/home/machines.json"
FAKE_PICK_RC=3 route env HIMMEL_MACHINES_CONFIG="$T/home/machines.json" node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --pick --json
check "pick: a registry with no machine exits 3" "$RC $(js 'j.required[0].machine')" "3 null"

new_tree
printf '[]\n' >"$T/home/machines.json"
FAKE_PICK_RC=2 route env HIMMEL_MACHINES_CONFIG="$T/home/machines.json" node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --pick --json
check "pick: a picker that fails on its input exits 4" "$RC [$OUT]" "4 []"

new_tree
run_router route --key DEMO-1 --recorded sandbox --changed-file ./scripts/vm/launch-guest.sh --json
check "usage: a ./ path exits 2" "$RC [$OUT]" "2 []"
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/foo/../vm/launch-guest.sh --json
check "usage: a .. path exits 2" "$RC [$OUT]" "2 []"
run_router route --key DEMO-1 --recorded sandbox --changed-file /scripts/vm/launch-guest.sh --json
check "usage: an absolute path exits 2" "$RC [$OUT]" "2 []"

new_tree
sed 's/^darwin	/darwin    /' "$REPO/scripts/verify/paths.tsv" >"$T/scripts/verify/paths.tsv"
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --json
check "paths.tsv: a darwin row without its tab exits 4" "$RC [$OUT]" "4 []"
check "paths.tsv: that refusal names the field and the row" "$(grep -c 'first field of a darwin row must be exactly darwin: darwin    ' "$T/err")" "1"

new_tree
sed 's/^darwin	/Darwin	/' "$REPO/scripts/verify/paths.tsv" >"$T/scripts/verify/paths.tsv"
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --json
check "paths.tsv: a Darwin row exits 4" "$RC [$OUT]" "4 []"

new_tree
run_router route --key DEMO-1 --recorded --json --changed-file docs/x.md
check "usage: a flag as the value of --recorded exits 2" "$RC [$OUT]" "2 []"

new_tree
printf '[]\n' >"$T/home/machines.json"
FAKE_PICK_EMPTY_ID=1 route env HIMMEL_MACHINES_CONFIG="$T/home/machines.json" node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --pick --json
check "pick: an empty machine id exits 4" "$RC [$OUT]" "4 []"

new_tree
sed 's/^darwin	/ darwin	/' "$REPO/scripts/verify/paths.tsv" >"$T/scripts/verify/paths.tsv"
run_router route --key DEMO-1 --recorded sandbox --changed-file scripts/machine-setup/macos.sh --json
check "paths.tsv: a darwin row with a leading space exits 4" "$RC [$OUT]" "4 []"

if [ "$(id -u)" != 0 ]; then
    new_tree
    mkdir -p "$T/home/locked"
    printf '[]\n' >"$T/home/locked/machines.json"
    chmod 000 "$T/home/locked"
    route env HIMMEL_MACHINES_CONFIG="$T/home/locked/machines.json" node "$T/scripts/verify/live-target.mjs" route --key DEMO-1 --recorded sandbox --changed-file scripts/vm/launch-guest.sh --pick --json
    chmod 700 "$T/home/locked"
    check "pick: an unreadable registry directory exits 4" "$RC [$OUT]" "4 []"
fi

mkdir -p "$ROOT/real/home"
chmod 700 "$ROOT/real/home"
real_env() { env HOME="$ROOT/real/home" HIMMEL_TMP_ROOT="$ROOT" HIMMEL_STATE_DB_DIR="$ROOT/real/db" HIMMEL_STATE_NOW=2026-12-01T10:00:00.000Z "$@"; }
real_route() {
    OUT="$(real_env node "$REPO/scripts/verify/live-target.mjs" route "$@" 2>"$ROOT/real.err")"
    RC=$?
}
real_state() { real_env node "$REPO/scripts/state/himmel-state.mjs" "$@" >"$ROOT/real.out" 2>&1; }

real_route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "real state: a scratch HOME with no database exits 4" "$RC [$OUT]" "4 []"

real_state enable
real_route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "real state: [] is sandbox" "$RC $(js 'j.required.length')" "0 0"

real_state proof set DEMO-1 true container
real_route --key DEMO-1 --changed-file scripts/foo/bar.sh --json
check "real state: a recorded container routes container" "$RC $(targets)" "0 container"

real_state proof set DEMO-1 true full_vm
check "real state: proof set full_vm succeeds" "$?" "0"
real_route --key DEMO-1 --changed-file docs/x.md --json
check "real state: a recorded full_vm and a docs-only change needs nothing" "$RC $(js 'j.required.length')" "0 0"

printf '%s passed, %s failed\n' "$P" "$F"
[ "$F" -eq 0 ]
