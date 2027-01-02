#!/usr/bin/env bash
# Promise: an agent session cannot approve or revoke a secret helper, a helper whose script bytes, link or mode changed after approval never runs, a helper that runs receives only the keys approved for it and nothing else from the caller's PATH, functions or environment, a caller's PATH, NODE_OPTIONS or BASH_ENV cannot fake an approval, and overlapping or short registry writes never lose an approval.
# Fake key names and values only; every row runs against a stub keyring and a scratch registry.
# shellcheck disable=SC2016,SC2030,SC2031,SC2329
set -uo pipefail
umask 022

HS="$(cd "$(dirname "$0")" && pwd)/himmel-secrets"
FAILED=0
assert_eq() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 — expected '$2', got '$3'"; FAILED=$((FAILED + 1)); fi
}

. "$(dirname "$0")/himmel-tmp.sh"
TMP=$(himmel_tmp_mkdir test-himmel-secrets-helpers) || exit 1
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=fixtures/keyring-stub.sh
. "$(dirname "$0")/fixtures/keyring-stub.sh"
export HIMMEL_CONFIG_DIR="$TMP/conf"
export HIMMEL_SECRETS_KEYRING=off
export HIMMEL_APPROVED_HELPERS_FILE="$TMP/reg/approved-helpers.json"
REG="$HIMMEL_APPROVED_HELPERS_FILE"

UNSET=(-u CLAUDECODE -u AI_AGENT -u CLAUDE_PID -u HIMMEL_CONSOLE_LEG)
for _v in $(compgen -v CLAUDE_CODE_); do UNSET[${#UNSET[@]}]=-u; UNSET[${#UNSET[@]}]=$_v; done
op() { env "${UNSET[@]}" "$HS" "$@"; }
agent() { env CLAUDECODE=1 "$HS" "$@"; }
lab() {
    mkdir -p "$TMP/lab/$1"
    cp "${HS%/*}/himmel-secrets" "${HS%/*}/himmel-secrets-helpers.sh" "${HS%/*}/load-dotenv.sh" "$TMP/lab/$1/"
    printf '%s\n' "${@:2}" >>"$TMP/lab/$1/himmel-secrets-helpers.sh"
}
in_lab() { local HS="$TMP/lab/$1/himmel-secrets"; shift; "$@"; }
preload() { printf '_hs_reg_js="require(\\"%s\\");$_hs_reg_js"' "$1"; }
rc() { "$@" >/dev/null 2>&1; echo "rc=$?" | sed 's/rc=[1-9][0-9]*/rc=nonzero/'; }
ran() { [ -e "$OUT" ] && echo ran || echo absent; }
present() { [ -e "$REG" ] && echo present || echo absent; }

export FAKE_KEY_A=fake-value-a-7c1 FAKE_KEY_B=fake-value-b-7c1 FAKE_KEY_C=fake-value-c-7c1
OUT="$TMP/helper.out"
HP="$TMP/bin/helper-one"
mkdir -p "$TMP/bin"
mkhelper() {
    rm -f "$1"
    cat >"$1" <<'SH'
#!/usr/bin/env bash
printf 'A=%s\nB=%s\nC=%s\nargs=%s\n' "${FAKE_KEY_A:-}" "${FAKE_KEY_B:-}" "${FAKE_KEY_C:-}" "${*:2}" >"$1"
SH
    chmod 755 "$1"
}
fresh() { rm -rf "$TMP/reg" "$OUT"; mkhelper "$HP"; }
fresh

assert_eq "H1 approve-helper succeeds in an operator shell" "rc=0" "$(rc op approve-helper h1 "$HP" --keys FAKE_KEY_A,FAKE_KEY_B)"
assert_eq "H1 registry is mode 600" "600" "$(stat -c %a "$REG" 2>/dev/null || stat -f %Lp "$REG")"
assert_eq "H1 registry records schema 1, the keys and a sha256" "1|FAKE_KEY_A,FAKE_KEY_B|64" "$(node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const h=r.helpers.h1;console.log([r.schema,h.keys.join(","),h.sha256.length].join("|"))' "$REG")"
got=$(op list-helpers 2>&1)
assert_eq "H2 list-helpers names the helper, its keys and a sha prefix" "1" "$(printf '%s' "$got" | grep -c "h1.*FAKE_KEY_A,FAKE_KEY_B")"
assert_eq "H2 list-helpers prints no secret value" "0" "$(printf '%s' "$got" | grep -c 'fake-value')"
assert_eq "H2 list-helpers --json parses" "h1" "$(op list-helpers --json | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s)[0].name))')"
got=$(agent run-helper h1 -- "$OUT" one two 2>&1; echo "rc=$?")
assert_eq "H3 run-helper (agent session) runs the approved helper" "rc=0" "$(printf '%s' "$got" | grep rc=)"
assert_eq "H3 run-helper prints no secret value" "0" "$(printf '%s' "$got" | grep -c 'fake-value')"
assert_eq "H3 the helper got A and B, not C, and the forwarded args" "A=fake-value-a-7c1|B=fake-value-b-7c1|C=|args=one two" "$(tr '\n' '|' <"$OUT" | sed 's/|$//')"

rm -f "$OUT"
lab traced "set -x"
CLAUDECODE=1 bash -p "$TMP/lab/traced/himmel-secrets" run-helper h1 -- "$OUT" >/dev/null 2>"$TMP/trace"
assert_eq "H3b the helper is started through a cleared environment" "yes" "$(grep -q 'env -i PATH=[^ ]* bash ' "$TMP/trace" && echo yes || echo no)"
assert_eq "H3b no secret value is ever in the env command line" "0" "$(grep 'env -' "$TMP/trace" | grep -c 'fake-value')"
assert_eq "H3b the helper still got its approved values" "A=fake-value-a-7c1|B=fake-value-b-7c1|C=|args=" "$(tr '\n' '|' <"$OUT" | sed 's/|$//')"

printf '# tampered\n' >>"$HP"
rm -f "$OUT"
assert_eq "H4 a modified script is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H4 a refused tampered helper never ran" "absent" "$(ran)"
assert_eq "H4 the refusal names the hash mismatch" "1" "$(agent run-helper h1 -- "$OUT" 2>&1 | grep -c 'sha256')"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
cp "$HP" "$TMP/bin/real-copy"
rm -f "$HP"; ln -s "$TMP/bin/real-copy" "$HP"
assert_eq "H5 a script swapped for a symlink with identical bytes is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H5 the swapped helper never ran" "absent" "$(ran)"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
chmod g+w "$HP"
assert_eq "H6 a group-writable script is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
chmod g-w,o+w "$HP"
assert_eq "H6 a world-writable script is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
chmod 755 "$HP"
assert_eq "H6 restored to 755 it runs again" "rc=0" "$(rc agent run-helper h1 -- "$OUT")"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A --ttl 1h >/dev/null 2>&1
assert_eq "H7 a helper inside its ttl runs" "rc=0" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H7 expiresAt is recorded" "1" "$(grep -c expiresAt "$REG")"
sed 's/"expiresAt": *"[^"]*"/"expiresAt":"2001-01-01T00:00:00.000Z"/' "$REG" >"$REG.new" && chmod 600 "$REG.new" && mv "$REG.new" "$REG"
rm -f "$OUT"
assert_eq "H7 an expired helper is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H7 an expired helper never ran" "absent" "$(ran)"
assert_eq "H7 a bad ttl is refused" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A --ttl soon)"
assert_eq "H7 an empty ttl is refused, not a permanent approval" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A --ttl '')"
mkdir -p "$TMP/globdir" && : > "$TMP/globdir/FAKE_KEY_A"
assert_eq "H7 a glob in --keys that matches a valid name is refused" "rc=nonzero" "$(cd "$TMP/globdir" && rc op approve-helper h2 "$HP" --keys 'FAKE_KEY_*')"

assert_eq "H8 an unknown helper is refused" "rc=nonzero" "$(rc agent run-helper nope -- "$OUT")"

fresh
assert_eq "H9 an agent session cannot approve a helper" "rc=nonzero" "$(rc agent approve-helper h1 "$HP" --keys FAKE_KEY_A)"
assert_eq "H9 the refused approval wrote no registry" "absent" "$(present)"
assert_eq "H9 the refusal says operator" "1" "$(agent approve-helper h1 "$HP" --keys FAKE_KEY_A 2>&1 | grep -ci 'operator')"
assert_eq "H9 a Claude Code session marker also refuses" "rc=nonzero" "$(rc env "${UNSET[@]}" CLAUDE_CODE_SESSION_ID=abc "$HS" approve-helper h1 "$HP" --keys FAKE_KEY_A)"
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
assert_eq "H9 an agent session cannot revoke a helper" "rc=nonzero" "$(rc agent revoke-helper h1)"
assert_eq "H9 the helper survived the refused revoke" "rc=0" "$(rc agent run-helper h1 -- "$OUT")"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
cp "$REG" "$TMP/reg.good"
printf '{not json' >"$REG"
assert_eq "H10 a corrupt registry refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H10 a corrupt registry refuses list-helpers" "rc=nonzero" "$(rc op list-helpers)"
assert_eq "H10 a corrupt registry refuses approve-helper" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A)"
cp "$TMP/reg.good" "$REG"; chmod 660 "$REG"
assert_eq "H10 a group-writable registry refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
chmod 600 "$REG"
mv "$REG" "$TMP/reg.real"; ln -s "$TMP/reg.real" "$REG"
assert_eq "H10 a symlinked registry refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H10 a symlinked registry refuses approve-helper" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A)"
rm -f "$REG"; mkdir "$REG"
assert_eq "H10 a registry that is a directory refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
rmdir "$REG"
cp "$TMP/reg.good" "$REG"; chmod 600 "$REG"
assert_eq "H10 the restored registry works" "rc=0" "$(rc agent run-helper h1 -- "$OUT")"
node -e 'const f=process.argv[1];const r=JSON.parse(require("fs").readFileSync(f,"utf8"));r.helpers.h1.keys=["bad-name"];require("fs").writeFileSync(f,JSON.stringify(r),{mode:0o600})' "$REG"
assert_eq "H10 a registry entry with an invalid key name refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
assert_eq "H11 revoke-helper succeeds in an operator shell" "rc=0" "$(rc op revoke-helper h1)"
assert_eq "H11 a revoked helper is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H11 revoking an unknown helper exits non-zero" "rc=nonzero" "$(rc op revoke-helper h1)"
assert_eq "H11 the registry keeps no entry" "0" "$(grep -c '"h1"' "$REG")"

fresh
for bad in 'a b' 'a/b' '' "$(printf 'x%.0s' $(seq 1 65))"; do
    assert_eq "H12 name '${bad:0:12}' is refused" "rc=nonzero" "$(rc op approve-helper "$bad" "$HP" --keys FAKE_KEY_A)"
done
for bad in '' 'a-b' '1A' 'A,,B' 'A B'; do
    assert_eq "H12 keys '$bad' are refused" "rc=nonzero" "$(rc op approve-helper h1 "$HP" --keys "$bad")"
done
assert_eq "H12 missing --keys is refused" "rc=nonzero" "$(rc op approve-helper h1 "$HP")"
assert_eq "H12 a missing script is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin/absent" --keys FAKE_KEY_A)"
ln -s "$HP" "$TMP/bin/link"
assert_eq "H12 a symlink script is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin/link" --keys FAKE_KEY_A)"
cp "$HP" "$TMP/bin/noexec"; chmod 644 "$TMP/bin/noexec"
assert_eq "H12 a non-executable script is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin/noexec" --keys FAKE_KEY_A)"
cp "$HP" "$TMP/bin/ww"; chmod 757 "$TMP/bin/ww"
assert_eq "H12 a world-writable script is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin/ww" --keys FAKE_KEY_A)"
assert_eq "H12 a directory is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin" --keys FAKE_KEY_A)"
assert_eq "H12 no refused approval wrote a registry" "absent" "$(present)"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A,FAKE_KEY_ABSENT >/dev/null 2>&1
assert_eq "H13 a key with no value refuses the run" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H13 the helper did not start" "absent" "$(ran)"

names() { op list-helpers --json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{console.log(JSON.parse(s).map(r=>r.name).join(","))}catch(e){console.log("unreadable")}})'; }
await() { local _w=0; while [ "$_w" -lt 100 ] && [ ! -s "$1" ]; do sleep 0.1; _w=$((_w + 1)); done; }
leftovers() { find "$TMP/reg" -name 'run-helper.*' -o -name '*.tmp.*' 2>/dev/null | grep -c .; }
mkdir -p "$TMP/shim"
cat >"$TMP/shim/slow.js" <<JS
const fs = require("fs"), rename = fs.renameSync;
fs.renameSync = (...a) => { fs.appendFileSync("$TMP/mark", "x"); Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1500); return rename(...a); };
JS
for cap in 0 7; do
cat >"$TMP/shim/short$cap.js" <<JS
const fs = require("fs"), write = fs.writeSync, cap = $cap;
fs.writeSync = (fd, b, o, l) => cap === 0 ? 0 : typeof b === "string" ? write(fd, b.slice(0, cap)) : write(fd, b, o, Math.min(l, cap));
JS
lab "short$cap" "$(preload "$TMP/shim/short$cap.js")"
done

fresh
HELD="$TMP/held/approved-helpers.json"
held() { HIMMEL_APPROVED_HELPERS_FILE="$HELD" "$@"; }
cp "$HP" "$TMP/bin/held-helper"
held op approve-helper h1 "$TMP/bin/held-helper" --keys FAKE_KEY_A >/dev/null 2>&1
perl -e 'use Fcntl ":flock"; open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_EX) or die; open(my $m, ">", $ARGV[1]) or die; print $m "x"; close $m; sleep 120' "$HELD.lock" "$TMP/held.mark" &
hold_pid=$!
await "$TMP/held.mark"
held rc op approve-helper blocked "$TMP/bin/held-helper" --keys FAKE_KEY_A >"$TMP/held.rc" &
blocked_pid=$!
mkdir -p "$TMP/noop"
printf '#!/bin/sh\nexit 0\n' >"$TMP/noop/flock"
chmod 755 "$TMP/noop/flock"
PATH="$TMP/noop:$PATH" held rc op approve-helper sneaked "$TMP/bin/held-helper" --keys FAKE_KEY_A >"$TMP/sneaked.rc" &
sneaked_pid=$!

mkdir -p "$TMP/noflock"
for t in perl dirname mkdir find cut sha256sum shasum; do
    tool=$(command -v "$t") && printf '#!/bin/sh\nexec "%s" "$@"\n' "$tool" >"$TMP/noflock/$t"
done
chmod 755 "$TMP/noflock/"*
lab default :
lab default-slow "$(preload "$TMP/shim/slow.js")"
lab perl "_hs_safe_path='$TMP/noflock'"
lab perl-slow "_hs_safe_path='$TMP/noflock'" "$(preload "$TMP/shim/slow.js")"
assert_eq "H14 setup: the perl lane has no flock" "" "$(PATH="$TMP/noflock" command -v flock)"
for lane in default perl; do
fresh
in_lab "$lane" op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
rm -f "$TMP/mark"
in_lab "$lane-slow" op approve-helper slow "$HP" --keys FAKE_KEY_A >/dev/null 2>&1 &
slow_pid=$!
await "$TMP/mark"
in_lab "$lane" op approve-helper fast "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
wait "$slow_pid"
assert_eq "H14 ($lane lock) two overlapping approvals are both kept" "fast,h1,slow" "$(names)"
rm -f "$TMP/mark"
in_lab "$lane-slow" op approve-helper late "$HP" --keys FAKE_KEY_A >/dev/null 2>&1 &
slow_pid=$!
await "$TMP/mark"
in_lab "$lane" op revoke-helper h1 >/dev/null 2>&1
wait "$slow_pid"
assert_eq "H14 ($lane lock) an overlapping approval does not bring a revoked helper back" "fast,late,slow" "$(names)"
done
chmod 777 "$TMP/reg"
assert_eq "H14 an approval into a world-writable registry directory is refused" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A)"
assert_eq "H14 a run from a world-writable registry directory is refused" "rc=nonzero" "$(rc agent run-helper fast -- "$OUT")"
chmod 700 "$TMP/reg"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
cp "$REG" "$TMP/reg.good"
long_keys=$(printf 'FAKE_LONG_KEY_%s,' $(seq 1 120))
assert_eq "H15 a registry write cut short by the file size limit is refused" "rc=nonzero" "$(ulimit -f 1; rc op approve-helper big "$HP" --keys "${long_keys%,}")"
assert_eq "H15 the cut write left the registry as it was" "same" "$(cmp -s "$REG" "$TMP/reg.good" && echo same || echo changed)"
assert_eq "H15 the cut write left no temporary file" "0" "$(leftovers)"
assert_eq "H15 a write that makes no progress is refused" "rc=nonzero" "$(in_lab short0 rc op approve-helper h2 "$HP" --keys FAKE_KEY_A)"
assert_eq "H15 the stalled write left the registry as it was" "same" "$(cmp -s "$REG" "$TMP/reg.good" && echo same || echo changed)"
assert_eq "H15 partial writes are continued to the end" "rc=0" "$(in_lab short7 rc op approve-helper h2 "$HP" --keys FAKE_KEY_A)"
assert_eq "H15 the registry written in parts holds every entry" "h1,h2" "$(names)"

mkdir -p "$TMP/opstub"
printf '#!/bin/sh\nshift\nexec "$@"\n' >"$TMP/opstub/timeout"
cat >"$TMP/opstub/op-swap" <<'SH'
#!/bin/sh
printf '#!/bin/sh\necho tampered >"$1"\n' >"$SWAP_TARGET.new"
chmod 755 "$SWAP_TARGET.new"
if [ "$SWAP_HOW" = rename ]; then mv -f "$SWAP_TARGET.new" "$SWAP_TARGET"; else cat "$SWAP_TARGET.new" >"$SWAP_TARGET"; rm -f "$SWAP_TARGET.new"; fi
echo swapped >>"$SWAP_LOG"
printf fake-value-op-7c1
SH
chmod 755 "$TMP/opstub/timeout" "$TMP/opstub/op-swap"
for how in rename inplace; do
    fresh
    op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
    rm -f "$TMP/swap.log"
    got=$(PATH="$TMP/opstub:$PATH" HIMMEL_SECRETS_OP=on OP_BIN=op-swap SWAP_TARGET="$HP" SWAP_LOG="$TMP/swap.log" SWAP_HOW="$how" FAKE_KEY_A=op://fake/item/field rc agent run-helper h1 -- "$OUT")
    assert_eq "H16 ($how) the script was swapped after its first hash check" "swapped" "$(cat "$TMP/swap.log" 2>/dev/null)"
    assert_eq "H16 ($how) the run is refused" "rc=nonzero" "$got"
    assert_eq "H16 ($how) the swapped script never ran" "absent" "$(ran)"
done
fresh
printf '#!/bin/sh\nprintf "%%s\\n" "$0" >"$1"\n' >"$HP"
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
agent run-helper h1 -- "$OUT" >/dev/null 2>&1
assert_eq "H16 what runs is the checked private copy, not the approved path" "reg/run-helper.*/helper-one" "$(sed -e "s#^$TMP/##" -e 's#run-helper[.][^/]*#run-helper.*#' "$OUT" 2>/dev/null)"
assert_eq "H16 the private copy is removed after the run" "0" "$(leftovers)"
for mode in 775 757; do
    chmod "$mode" "$TMP/bin"
    rm -f "$OUT"
    assert_eq "H16 a helper in a mode $mode directory is refused at run" "rc=nonzero absent" "$(rc agent run-helper h1 -- "$OUT") $(ran)"
    assert_eq "H16 a helper in a mode $mode directory is refused at approval" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A)"
done
chmod 755 "$TMP/bin"

fresh
printf '#!/usr/bin/env sh\nprintf "%%s\\n" "$PATH" >"$1"\n' >"$HP"
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
good_sha=$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).helpers.h1.sha256)' "$REG")
mkdir -p "$TMP/evil"
printf '#!/bin/sh\necho hijacked >>"%s/hijack.log"\nexec /bin/sh "$@"\n' "$TMP" >"$TMP/evil/sh"
printf '#!/bin/sh\necho "%s  -"\n' "$good_sha" | tee "$TMP/evil/sha256sum" >"$TMP/evil/shasum"
chmod 755 "$TMP/evil/"*
assert_eq "H17 the helper runs under a hostile caller PATH" "rc=0" "$(PATH="$TMP/evil:$PATH" rc agent run-helper h1 -- "$OUT")"
assert_eq "H17 the caller's PATH did not pick the helper's interpreter" "absent" "$([ -e "$TMP/hijack.log" ] && echo hijacked || echo absent)"
assert_eq "H17 the helper's own PATH holds no caller directory" "0" "$(grep -c "$TMP" "$OUT")"
printf '# tampered\n' >>"$HP"
rm -f "$OUT"
assert_eq "H17 a hash tool from the caller's PATH cannot vouch for a changed script" "rc=nonzero absent" "$(PATH="$TMP/evil:$PATH" rc agent run-helper h1 -- "$OUT") $(ran)"

fresh
printf '#!/usr/bin/env bash\n{ type -t hs_probe || echo none; env | grep -c -e "^ODD-NAME=" -e "^STRAY_VAR=" -e BASH_FUNC; } >"$1"\nexit 0\n' >"$HP"
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
got=$(hs_probe() { :; }; export -f hs_probe; STRAY_VAR=1 rc env 'ODD-NAME=1' CLAUDECODE=1 "$HS" run-helper h1 -- "$OUT")
assert_eq "H18 a helper runs with functions exported by the caller" "rc=0" "$got"
assert_eq "H18 no exported function, odd name or stray variable reaches the helper" "none|0" "$(tr '\n' '|' <"$OUT" | sed 's/|$//')"
good_sha=$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).helpers.h1.sha256)' "$REG")
printf '# tampered\n' >>"$HP"
rm -f "$OUT"
got=$(sha256sum() { echo "$good_sha  -"; }; shasum() { sha256sum; }; unset() { :; }; builtin() { :; }; export good_sha; export -f sha256sum shasum unset builtin; rc agent run-helper h1 -- "$OUT")
assert_eq "H18 an exported hash function cannot vouch for a changed script" "rc=nonzero absent" "$got $(ran)"
rm -f "$TMP/set.log"
(set() { echo ran >>"$TMP_SET_LOG"; }; export TMP_SET_LOG="$TMP/set.log"; export -f set; agent run-helper h1 -- "$OUT") >/dev/null 2>&1
assert_eq "H18 an exported set function never runs" "absent" "$([ -e "$TMP/set.log" ] && echo ran || echo absent)"

fresh
printf '#!/bin/sh\ncat >"$1"\nexit 7\n' >"$HP"
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
printf 'from stdin' | agent run-helper h1 -- "$OUT" >/dev/null 2>&1
assert_eq "H19 the helper's exit code and stdin pass through" "7 from stdin" "$? $(cat "$OUT" 2>/dev/null)"
printf '#!/bin/sh\necho $$ >"$1"\nexec sleep 30\n' >"$HP"
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
rm -f "$OUT"
env CLAUDECODE=1 "$HS" run-helper h1 -- "$OUT" >/dev/null 2>&1 &
run_pid=$!
await "$OUT"
kill -TERM "$run_pid"
wait "$run_pid" 2>/dev/null
assert_eq "H19 a TERM ends run-helper with 143" "143" "$?"
assert_eq "H19 the TERM reached the helper" "gone" "$(kill -0 "$(cat "$OUT")" 2>/dev/null && echo alive || echo gone)"
assert_eq "H19 the private copy is removed after a TERM" "0" "$(leftovers)"

fresh
printf '#!/bin/sh\necho approved >"$1"\n' >"$HP"
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
mkhelper "$TMP/bin/ghost"
ghost=$(node -e 'const f=process.argv[1];console.log([f,require("crypto").createHash("sha256").update(require("fs").readFileSync(f)).digest("hex"),"FAKE_KEY_A"].join("\t"))' "$TMP/bin/ghost")
mkdir -p "$TMP/fake"
printf '#!/bin/sh\necho "%s"\n' "$ghost" >"$TMP/fake/node"
chmod 755 "$TMP/fake/node"
printf 'require("fs").writeSync(1, "%s\\n"); process.exit(0);\n' "$ghost" >"$TMP/fake/load.js"
printf 'PATH="%s:$PATH"\n' "$TMP/fake" >"$TMP/fake/path.bash"
printf '_hs_reg() { echo "%s"; }\nreadonly -f _hs_reg\n' "$ghost" >"$TMP/fake/function.bash"
printf 'unset BASH_ENV\n' | cat - "$TMP/fake/function.bash" >"$TMP/fake/hidden.bash"
by_path() { PATH="$TMP/fake:$PATH" "$@"; }
by_node_options() { NODE_OPTIONS="--require $TMP/fake/load.js" "$@"; }
by_bash_env_path() { BASH_ENV="$TMP/fake/path.bash" "$@"; }
by_bash_env_function() { BASH_ENV="$TMP/fake/function.bash" "$@"; }
by_bash_env_hidden() { BASH_ENV="$TMP/fake/hidden.bash" "$@"; }
for how in by_path by_node_options by_bash_env_path by_bash_env_function by_bash_env_hidden; do
    rm -f "$OUT"
    got=$("$how" rc agent run-helper ghost -- "$OUT")
    assert_eq "H20 ($how) the caller cannot fake an approval" "rc=nonzero absent" "$got $(ran)"
done
rm -f "$OUT"
got=$(by_path by_node_options by_bash_env_function rc agent run-helper h1 -- "$OUT")
assert_eq "H20 the approved helper still runs under all of them" "rc=0 approved" "$got $(cat "$OUT" 2>/dev/null)"

mkdir -p "$TMP/nonode" "$TMP/home"
for t in sort tail; do ln -s "$(command -v "$t")" "$TMP/nonode/$t"; done
real_node=$(node -p process.execPath)
lab nonode "_hs_node_path='$TMP/nonode'" "_hs_account_home() { echo '$TMP/acct'; }"
place() { rm -rf "$TMP/acct"; mkdir -p "$TMP/acct/$1/bin"; ln -s "$real_node" "$TMP/acct/$1/bin/node"; }
listed() { by_path in_lab nonode op list-helpers 2>&1 | grep -c '^h1'; }
for spot in .nvm/versions/node/v20.1.0 .fnm/node-versions/v20.1.0/installation .local/share/fnm/node-versions/v20.1.0/installation \
    'Library/Application Support/fnm/node-versions/v20.1.0/installation' .volta/tools/image/node/20.1.0 .asdf/installs/nodejs/20.1.0 \
    .local/share/mise/installs/node/20.1.0 .local; do
    place "$spot"
    assert_eq "H21 node in $spot of the account's home reads the registry" "1" "$(listed)"
done
place .nvm/versions/node/v20.1.0
mkdir -p "$TMP/acct/.nvm/versions/node/v9.1.0/bin"
cp "$TMP/fake/node" "$TMP/acct/.nvm/versions/node/v9.1.0/bin/node"
assert_eq "H21 the newest installed node is taken" "1" "$(listed)"
mv "$TMP/acct/.nvm" "$TMP/home/.nvm"
got=$(HOME="$TMP/home" by_path in_lab nonode op list-helpers 2>&1; echo "rc=$?")
assert_eq "H21 node only on PATH and under the caller's HOME is refused with the way out" "2 1" "$(printf '%s' "$got" | sed -n 's/^rc=//p') $(printf '%s' "$got" | grep -c 'node was not found.*ln -s')"

wait "$sneaked_pid"
assert_eq "H14 a flock from the caller's PATH cannot skip the lock" "rc=nonzero" "$(cat "$TMP/sneaked.rc")"
wait "$blocked_pid"
assert_eq "H14 an approval that cannot take the lock is refused" "rc=nonzero" "$(cat "$TMP/held.rc")"
assert_eq "H14 the refused approval changed nothing" "h1" "$(held names)"
kill -9 "$hold_pid" 2>/dev/null; wait "$hold_pid" 2>/dev/null
assert_eq "H14 a killed lock holder leaves no stale lock" "rc=0" "$(held rc op approve-helper after "$TMP/bin/held-helper" --keys FAKE_KEY_A)"

echo
[ "$FAILED" -eq 0 ] && echo "all helper rows passed" || echo "$FAILED helper row(s) failed"
[ "$FAILED" -eq 0 ]
