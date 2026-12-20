#!/usr/bin/env bash
# scripts/cr/test-ledger-amend-auth.sh - suite for ledger-amend-auth.js, the
# rule every CR gate reader applies before it merges amend rows:
#   1. no signed row yet: every amend is honoured (the cutover is unset).
#   2. a signed row sets the cutover: rows above it are honoured unsigned,
#      a lowering amend below it counts only with a valid mac.
#   3. a tampered set, a mac moved to another finding or branch, a forged mac.
#   4. a non-lowering amend (verdict agreed, severity crit, reason) is kept.
#   5. no GO key: nothing to verify against, every row is honoured.
#   6. ledger-append.sh writes amends the reader verifies.
#
# Platform guard: POSIX bash 3.2+.
set -uo pipefail
_TK='ACME-'

HERE="$(cd "$(dirname "$0")" && pwd)"
AUTH="$HERE/ledger-amend-auth.js"
LA="$HERE/ledger-append.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/amend-auth-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"; mkdir -p "$HOME/.config/himmel"
KEYF="$HOME/.config/himmel/go-hmac.key"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$KEYF"

fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }

kept() {
  AUTH="$AUTH" LEDGER="$1" node -e '
const fs = require("fs"), e = process.env;
const lines = fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean);
const out = [];
for (const l of require(e.AUTH).filterLines(lines)) {
  const o = JSON.parse(l);
  if (o.kind === "amend") out.push(o.finding_id + ":" + o.reason);
}
process.stdout.write(out.join(" "));
'
}
signed() { AUTH="$AUTH" ROW="$1" node -e 'process.stdout.write(JSON.stringify(require(process.env.AUTH).sign(JSON.parse(process.env.ROW))))'; }
amend() { printf '{"kind":"amend","branch":"%s","target_head":"aaaaaaa","finding_id":"%s","artifact":"diff","perspective":"off","set":%s,"reason":"%s"}' "$1" "$2" "$3" "$4"; }

L="$tmp/ledger.jsonl"
{ amend b f1 '{"verdict":"disproved"}' old1; echo; amend b f2 '{"severity":"sug"}' old2; echo; } > "$L"
check "1: no signed row honours every amend" "$(kept "$L")" "f1:old1 f2:old2"

{ signed "$(amend b f3 '{"reason":"x"}' cut)"; echo
  amend b f4 '{"verdict":"disproved"}' late-v; echo
  amend b f5 '{"severity":"imp"}' late-s; echo
  amend b f6 '{"deferred_to":"ACME-1"}' late-d; echo
  amend b f7 '{"head":"bbbbbbb"}' late-h; echo
  amend b f8 '{"verdict":" Fixed "}' late-f; echo
  signed "$(amend b f9 '{"verdict":"disproved"}' good)"; echo; } >> "$L"
check "2: rows above the cutover stay, unsigned lowering below it drop" "$(kept "$L")" "f1:old1 f2:old2 f3:cut f9:good"

good="$(signed "$(amend b f9 '{"verdict":"disproved"}' good)")"
{ printf '%s\n' "${good/\"disproved\"/\"fixed\"}"
  printf '%s\n' "${good/\"f9\"/\"f10\"}"
  printf '%s\n' "${good/\"branch\":\"b\"/\"branch\":\"c\"}"
  amend b f11 '{"verdict":"disproved"}' forged | sed 's/}$/,"src":"ledger-append","amend_mac":"00"}/'; echo; } >> "$L"
check "3: a tampered, moved or forged mac is dropped" "$(kept "$L")" "f1:old1 f2:old2 f3:cut f9:good"

{ amend b f12 '{"verdict":"agreed"}' agree; echo; amend b f13 '{"severity":"crit"}' raise; echo
  amend b f14 '{"reason":"note"}' note; echo; } >> "$L"
check "4: non-lowering amends are kept unsigned" "$(kept "$L")" "f1:old1 f2:old2 f3:cut f9:good f12:agree f13:raise f14:note"

mv "$KEYF" "$KEYF.off"
check "5: no key honours every amend" "$(kept "$L" | wc -w | tr -d ' ')" "$(grep -c '"kind":"amend"' "$L")"
mv "$KEYF.off" "$KEYF"

REPO="$tmp/repo"; git init -q "$REPO"
LA_LEDGER="$tmp/la.jsonl"
(cd "$REPO" && CR_LEDGER="$LA_LEDGER" bash "$LA" finding --branch b --head 1111111111111111111111111111111111111111 --model codex --id la-1 \
  --severity imp --file a.sh --line 1 --verdict agreed --text "a finding" >/dev/null 2>&1) || { echo "FAIL: fixture finding not written"; fails=$((fails+1)); }
{ signed "$(amend b first '{"reason":"x"}' first)"; echo; } >> "$LA_LEDGER"
(cd "$REPO" && CR_LEDGER="$LA_LEDGER" bash "$LA" amend --branch b --head 1111111111111111111111111111111111111111 --id la-1 --set verdict=disproved --set reason_code=wrong \
  --reason "signed by the writer" >/dev/null 2>&1) || { echo "FAIL: fixture amend not written"; fails=$((fails+1)); }
check "6: a ledger-append.sh amend verifies" "$(kept "$LA_LEDGER")" "first:first la-1:signed by the writer"

SCRATCH_HOME="$tmp/relay-home"; mkdir -p "$SCRATCH_HOME"
L7="$tmp/l7.jsonl"
(cd "$REPO" && CR_LEDGER="$L7" bash "$LA" finding --branch b --head 2222222222222222222222222222222222222222 --model codex --id cx-1 \
  --severity sug --file a.sh --line 1 --verdict agreed --text "a finding" >/dev/null 2>&1) || { echo "FAIL: fixture finding cx-1 not written"; fails=$((fails+1)); }
{ signed "$(amend b first '{"reason":"x"}' first)"; echo; } >> "$L7"
(cd "$REPO" && HOME="$SCRATCH_HOME" CR_LEDGER="$L7" bash "$LA" amend --branch b --head 2222222222222222222222222222222222222222 --id cx-1 \
  --set verdict=deferred --set reason_code=polish --set deferred_to=ACME-7 --set fu_class=polish --set class=new:relay-lane \
  --reason "relay deferral" >"$tmp/l7.out" 2>"$tmp/l7.err") || { echo "FAIL: keyless amend refused: $(cat "$tmp/l7.err")"; fails=$((fails+1)); }
check "7a: a keyless writer's lowering amend lands with no mac" "$(grep '"kind":"amend"' "$L7" | grep '"finding_id":"cx-1"' | grep -vc amend_mac)" "1"
check "7b: a keyed reader drops it" "$(kept "$L7")" "first:first"
check "7c: a keyless reader honours it" "$(HOME="$SCRATCH_HOME" kept "$L7")" "first:first cx-1:relay deferral"
check "7d: the amend carries the verdict, ticket and class" "$(grep '"kind":"amend"' "$L7" | grep '"finding_id":"cx-1"' | grep '"verdict":"deferred"' | grep "\"deferred_to\":\"${_TK}7\"" | grep -c '"fu_class":"polish"')" "1"

L8="$tmp/ledger8.jsonl"
{ signed "$(amend b g1 '{"reason":"x"}' cut)"; echo
  amend b g2 '{"pre_existing":true}' unsigned-pre; echo
  signed "$(amend b g3 '{"pre_existing":true}' signed-pre)"; echo
  amend b g4 '{"pre_existing":false}' false-pre; echo; } > "$L8"
check "8a: an unsigned pre_existing=true amend is dropped, a signed one kept" "$(kept "$L8")" "g1:cut g3:signed-pre g4:false-pre"
LA8="$tmp/la8.jsonl"
(cd "$REPO" && CR_LEDGER="$LA8" bash "$LA" finding --branch b --head 2222222222222222222222222222222222222222 --model codex --id la-8 \
  --severity imp --file a.sh --line 1 --verdict "" --text "a finding" >/dev/null 2>&1) || { echo "FAIL: fixture finding not written"; fails=$((fails+1)); }
{ signed "$(amend b first8 '{"reason":"x"}' first)"; echo; } >> "$LA8"
(cd "$REPO" && CR_LEDGER="$LA8" bash "$LA" amend --branch b --head 2222222222222222222222222222222222222222 --id la-8 --set pre_existing=true \
  --reason "signed by the writer" >/dev/null 2>&1) || { echo "FAIL: fixture amend not written"; fails=$((fails+1)); }
check "8b: a ledger-append.sh pre_existing amend verifies" "$(kept "$LA8")" "first8:first la-8:signed by the writer"

probe() {
  AUTH="$AUTH" LEDGER="$L" node -e '
const fs = require("fs"), e = process.env, a = require(e.AUTH);
const lines = fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean);
const run = (f) => { try { f(); return "honoured"; } catch { return "refused"; } };
process.stdout.write("filter=" + run(() => a.filterLines(lines)) + " sign=" + run(() => a.sign(JSON.parse(lines[0]))));
'
}
mv "$KEYF" "$KEYF.off"
mkdir "$KEYF"
check "A1a: a key path that is a directory refuses" "$(probe)" "filter=refused sign=refused"
rmdir "$KEYF"
printf '%s\n' "not a hex key" > "$KEYF"
check "A1b: a key file with unparsable content refuses" "$(probe)" "filter=refused sign=refused"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcde > "$KEYF"
check "A1c: a key file with truncated content refuses" "$(probe)" "filter=refused sign=refused"
: > "$KEYF"
check "A1d: an empty key file refuses" "$(probe)" "filter=refused sign=refused"
rm -f "$KEYF"
ln -s "$tmp/no-such-key" "$KEYF"
check "A1g: a dangling key symlink refuses" "$(probe)" "filter=refused sign=refused"
rm -f "$KEYF"
check "A1e: a missing key file keeps the adopter behaviour" "$(probe)" "filter=honoured sign=honoured"
mv "$KEYF.off" "$KEYF"
check "A1f: the intact key still verifies" "$(kept "$L")" "f1:old1 f2:old2 f3:cut f9:good f12:agree f13:raise f14:note"

export HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.himmel"
CFG="$HOME/.himmel/config.json"
SID="$HERE/../lib/station-id.cjs"
cfg() { printf '{"station":%s}' "$1" > "$CFG"; }
cfg '{"id":"overlord"}'
T3E="$tmp/t3-empty"; mkdir -p "$T3E"
U1=11111111-1111-4111-8111-111111111111
U2=22222222-2222-4222-8222-222222222222
U3=33333333-3333-4333-8333-333333333333
t3home() { mkdir -p "$tmp/$1/userdata"; printf '%s\n' "$2" > "$tmp/$1/userdata/environment-id"; }
src() { T3CODE_HOME="$1" node "$SID" id --source 2>/dev/null; }
idrc() { T3CODE_HOME="$1" node "$SID" "${@:2}" >/dev/null 2>"$tmp/id.err"; printf '%s' $?; }

check "S1a: normalizeHost keeps the first label" "$(SID="$SID" node -e 'const s=require(process.env.SID);process.stdout.write(s.normalizeHost("Mac-mini.local")+" "+s.normalizeHost("OVERLORD8"))')" "mac-mini overlord8"
check "S1b: normalizeHost refuses an empty slug" "$(SID="$SID" node -e 'try{require(process.env.SID).normalizeHost("--");process.stdout.write("ok")}catch{process.stdout.write("threw")}')" "threw"
check "S1c: the configured id is the bare id" "$(T3CODE_HOME="$T3E" node "$SID" id)" "overlord"
check "S9a: id --source names config.json" "$(src "$T3E")" "overlord (config.json; t3 absent)"
cfg '{}'
check "S9b: id --source names hostname" "$(src "$T3E" | sed 's/^[^ ]* //')" "(hostname; t3 absent)"

t3home t3b "$U1"
cfg "{\"id\":\"mac-mini\",\"t3_environment_id\":\"$U1\"}"
check "S10a: bound" "$(src "$tmp/t3b")" "mac-mini (config.json; t3 11111111 bound)"
cfg '{"id":"mac-mini"}'
check "S10b: unbound" "$(src "$tmp/t3b")" "mac-mini (config.json; t3 11111111 unbound)"
cfg "{\"id\":\"mac-mini\",\"t3_environment_id\":\"$U2\"}"
check "S10c: mismatch" "$(src "$tmp/t3b")" "mac-mini (config.json; t3 MISMATCH: config 22222222, T3 11111111)"
T3CODE_HOME="$tmp/t3b" node "$SID" id --source >/dev/null 2>"$tmp/id.err"
check "S10d: mismatch bind hint" "$(cat "$tmp/id.err")" "bind with: set .station.t3_environment_id in ~/.himmel/config.json on mac-mini to the content of ~/.t3/userdata/environment-id"
check "S10e: absent with a configured id" "$(src "$T3E")" "mac-mini (config.json; t3 absent, config 22222222 set)"
check "S10f: absent state" "$(SID="$SID" T3CODE_HOME="$T3E" node -e 'process.stdout.write(require(process.env.SID).t3Binding().state)')" "absent"
cfg '{"id":"mac-mini","t3_environment_id":"nope"}'
check "S10g: a non-UUID configured value exits 2" "$(idrc "$tmp/t3b" id --source)" "2"
check "S10h: the bare id never reads it" "$(T3CODE_HOME="$tmp/t3b" node "$SID" id)" "mac-mini"
cfg '{"id":"mac-mini"}'
t3home t3two "$U1
$U2"
check "S10i: a two-line file exits 2" "$(idrc "$tmp/t3two" id --source)" "2"
check "S10j: malformed message" "$(cat "$tmp/id.err")" "T3 environment-id malformed: $tmp/t3two/userdata/environment-id"
t3home t3bad junk
check "S10k: a non-UUID file exits 2" "$(idrc "$tmp/t3bad" id --source)" "2"
if [ "$(id -u)" -ne 0 ]; then
  t3home t3nr "$U1"; chmod 000 "$tmp/t3nr/userdata/environment-id"
  check "S10l: an unreadable file exits 2" "$(idrc "$tmp/t3nr" id --source)" "2"
  check "S10m: unreadable message" "$(cat "$tmp/id.err")" "T3 environment-id unreadable: $tmp/t3nr/userdata/environment-id"
  chmod 600 "$tmp/t3nr/userdata/environment-id"
fi
peerp() { SID="$SID" node -e 'try{process.stdout.write(JSON.stringify(require(process.env.SID).peer()))}catch{process.stdout.write("threw")}'; }
cfg "{\"id\":\"overlord\",\"peer\":{\"id\":\"mac-mini\",\"t3_environment_id\":\"$U2\"}}"
check "S10n: a valid peer pair" "$(peerp)" "{\"id\":\"mac-mini\",\"t3_environment_id\":\"$U2\"}"
for bad in "{\"id\":\"Bad_ID\",\"t3_environment_id\":\"$U2\"}" '{"id":"mac-mini","t3_environment_id":"x"}' "{\"id\":\"overlord\",\"t3_environment_id\":\"$U2\"}"; do
  cfg "{\"id\":\"overlord\",\"peer\":$bad}"
  check "S10o: peer refuses $bad" "$(peerp)" "threw"
done

ledger_for() {
  cfg "$2"
  (cd "$REPO" && T3CODE_HOME="$3" CR_LEDGER="$tmp/$1.jsonl" bash "$LA" finding --branch b --head 1111111111111111111111111111111111111111 --model codex --id la-1 \
    --severity imp --file a.sh --line 1 --verdict agreed --text "a finding" >/dev/null 2>&1) || return 1
  (cd "$REPO" && T3CODE_HOME="$3" CR_LEDGER="$tmp/$1.jsonl" bash "$LA" amend --branch b --head 1111111111111111111111111111111111111111 --id la-1 --set verdict=disproved --set reason_code=wrong \
    --reason "signed by the writer" >/dev/null 2>&1)
}
t3home t3m "$U2"; t3home t3x junk
ledger_for L1 "{\"id\":\"mac-mini\",\"t3_environment_id\":\"$U1\"}" "$tmp/t3b" || fails=$((fails+1))
ledger_for L2 "{\"id\":\"mac-mini\",\"t3_environment_id\":\"$U3\"}" "$tmp/t3m" || fails=$((fails+1))
ledger_for L3 '{"id":"mac-mini","t3_environment_id":"nope"}' "$tmp/t3x" || fails=$((fails+1))
strip() { sed 's/"ts":"[^"]*"//g; s/"amend_mac":"[0-9a-f]*"//g' "$tmp/$1.jsonl"; }
check "S10p: binding state never reaches the ledger (L1=L2)" "$(strip L1)" "$(strip L2)"
check "S10q: binding state never reaches the ledger (L1=L3)" "$(strip L1)" "$(strip L3)"
cfg '{"id":"mac-mini"}'
check "S1d: every created row carries the station" "$(grep -c '"station_id":"mac-mini"' "$tmp/L1.jsonl")" "2"
check "S1e: the v2 amend verifies" "$(kept "$tmp/L1.jsonl")" "la-1:signed by the writer"

v1() { ROW="$1" KF="$KEYF" node -e '
const fs=require("fs"), c=require("crypto"), o=JSON.parse(process.env.ROW);
const key=Buffer.from(fs.readFileSync(process.env.KF,"utf8").split("\n")[0],"hex");
o.src="ledger-append";
const set=Object.keys(o.set).sort().map(k=>[k,o.set[k]]);
o.amend_mac=c.createHmac("sha256",key).update("himmel-amend-v1|"+JSON.stringify([o.branch||"",o.target_head||"",o.finding_id||"",o.artifact||"diff",o.perspective||"off",set,o.src])).digest("hex");
process.stdout.write(JSON.stringify(o));'; }
stamped() { amend b "$1" "$2" "$3" | sed "s/}\$/,\"station_id\":\"$4\"}/"; }
cfg '{"id":"overlord"}'
A="$(v1 "$(amend b v1a '{"verdict":"disproved"}' A)")"
V2="$(signed "$(stamped v2a '{"verdict":"disproved"}' V2 overlord)")"
F="$tmp/five.jsonl"
{ printf '%s\n' "${V2/\"disproved\"/\"fixed\"}" | sed 's/"reason":"V2"/"reason":"bad2"/'
  printf '%s\n' "$A"; printf '%s\n' "$V2"; printf '%s\n' "$A" | sed 's/"reason":"A"/"reason":"A-again"/'
  printf '%s\n' "${V2/\"station_id\":\"overlord\"/\"station_id\":\"other\"}" | sed 's/"reason":"V2"/"reason":"edited"/'; } > "$F"
check "S2a: below the first verified v2 amend a v1 lowering amend is dropped" "$(kept "$F")" "v1a:A v2a:V2"
signedp() { AUTH="$AUTH" LEDGER="$F" node -e 'const fs=require("fs"),a=require(process.env.AUTH);process.stdout.write(fs.readFileSync(process.env.LEDGER,"utf8").split("\n").filter(Boolean).map(l=>a.isSignedAmend(JSON.parse(l))?1:0).join(""))'; }
check "S2b: isSignedAmend stays per-row" "$(signedp)" "01110"
mv "$KEYF" "$KEYF.off"
check "S2c: a keyless reader keeps all five" "$(kept "$F" | wc -w | tr -d ' ')" "5"
mv "$KEYF.off" "$KEYF"

FS="$(signed "$(stamped fr '{"verdict":"disproved"}' foreign mac-mini)")"
printf '%s\n' "$FS" > "$tmp/fr.jsonl"
check "S2d: equal GO keys keep a foreign amend" "$(kept "$tmp/fr.jsonl")" "fr:foreign"
cp "$KEYF" "$KEYF.good"; printf '%064d\n' 7 > "$KEYF"
check "S2e: different GO keys drop it" "$(kept "$tmp/fr.jsonl")" ""
cp "$KEYF.good" "$KEYF"
{ stamped fu '{"verdict":"disproved"}' unsigned-foreign mac-mini; echo
  amend b lu '{"verdict":"disproved"}' local-unsigned; echo
  signed "$(amend b z '{"reason":"x"}' cut)"; echo; } > "$tmp/fu.jsonl"
check "S2f: an unsigned foreign amend drops even above the first MAC row" "$(kept "$tmp/fu.jsonl")" "lu:local-unsigned z:cut"
mv "$KEYF" "$KEYF.off"
check "S2g: a keyless reader keeps it" "$(kept "$tmp/fu.jsonl" | wc -w | tr -d ' ')" "3"
mv "$KEYF.off" "$KEYF"

lin() { AUTH="$AUTH" ROW="$1" KF="$KEYF" MODE="$2" node -e '
const fs=require("fs"), c=require("crypto"), a=require(process.env.AUTH);
let o=JSON.parse(process.env.ROW);
const key=Buffer.from(fs.readFileSync(process.env.KF,"utf8").split("\n")[0],"hex");
const mac=(r)=>c.createHmac("sha256",key).update("himmel-lineage-v1|"+JSON.stringify(Object.keys(r).filter(n=>n!=="lineage_mac").sort().map(n=>[n,r[n]]))).digest("hex");
const m=process.env.MODE;
if(m==="legacy"){o.lineage_id="0".repeat(32); o.lineage_mac=mac(o);}
if(m==="edit"){o=a.signLineage(o); o.station_id="other";}
if(m==="badsig"){o.lineage_id="0".repeat(32); o.station_id="Bad_ID"; o.lineage_mac=mac(o);}
process.stdout.write(String(a.verifyLineage(o)));'; }
LR='{"kind":"lineage","branch":"b","model":"m"}'
check "S3a: a legacy lineage row verifies" "$(lin "$LR" legacy)" "true"
check "S3b: an edited station_id fails" "$(lin "$LR" edit)" "false"
check "S3c: a MAC over a malformed station_id fails" "$(lin "$LR" badsig)" "false"

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-ledger-amend-auth.sh"
  exit 0
else
  echo "FAIL - test-ledger-amend-auth.sh ($fails failure(s))"
  exit 1
fi
