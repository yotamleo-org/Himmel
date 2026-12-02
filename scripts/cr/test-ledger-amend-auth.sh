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
_TK='HIMMEL-'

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

# kept <ledger> - the finding_id:reason of every amend row the filter keeps.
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
# signed <json> - the row signed as ledger-append.sh signs it.
signed() { AUTH="$AUTH" ROW="$1" node -e 'process.stdout.write(JSON.stringify(require(process.env.AUTH).sign(JSON.parse(process.env.ROW))))'; }
amend() { printf '{"kind":"amend","branch":"%s","target_head":"aaaaaaa","finding_id":"%s","artifact":"diff","perspective":"off","set":%s,"reason":"%s"}' "$1" "$2" "$3" "$4"; }

L="$tmp/ledger.jsonl"
# --- 1. no signed row: every amend counts ---------------------------------
{ amend b f1 '{"verdict":"disproved"}' old1; echo; amend b f2 '{"severity":"sug"}' old2; echo; } > "$L"
check "1: no signed row honours every amend" "$(kept "$L")" "f1:old1 f2:old2"

# --- 2. the first signed row is the cutover -------------------------------
{ signed "$(amend b f3 '{"reason":"x"}' cut)"; echo
  amend b f4 '{"verdict":"disproved"}' late-v; echo
  amend b f5 '{"severity":"imp"}' late-s; echo
  amend b f6 '{"deferred_to":"HIMMEL-1"}' late-d; echo
  amend b f7 '{"head":"bbbbbbb"}' late-h; echo
  amend b f8 '{"verdict":" Fixed "}' late-f; echo
  signed "$(amend b f9 '{"verdict":"disproved"}' good)"; echo; } >> "$L"
check "2: rows above the cutover stay, unsigned lowering below it drop" "$(kept "$L")" "f1:old1 f2:old2 f3:cut f9:good"

# --- 3. a mac only vouches for its own row --------------------------------
good="$(signed "$(amend b f9 '{"verdict":"disproved"}' good)")"
{ printf '%s\n' "${good/\"disproved\"/\"fixed\"}"
  printf '%s\n' "${good/\"f9\"/\"f10\"}"
  printf '%s\n' "${good/\"branch\":\"b\"/\"branch\":\"c\"}"
  amend b f11 '{"verdict":"disproved"}' forged | sed 's/}$/,"src":"ledger-append","amend_mac":"00"}/'; echo; } >> "$L"
check "3: a tampered, moved or forged mac is dropped" "$(kept "$L")" "f1:old1 f2:old2 f3:cut f9:good"

# --- 4. an amend that cannot lower a finding needs no mac -----------------
{ amend b f12 '{"verdict":"agreed"}' agree; echo; amend b f13 '{"severity":"crit"}' raise; echo
  amend b f14 '{"reason":"note"}' note; echo; } >> "$L"
check "4: non-lowering amends are kept unsigned" "$(kept "$L")" "f1:old1 f2:old2 f3:cut f9:good f12:agree f13:raise f14:note"

# --- 5. no GO key: every row is honoured ----------------------------------
mv "$KEYF" "$KEYF.off"
check "5: no key honours every amend" "$(kept "$L" | wc -w | tr -d ' ')" "$(grep -c '"kind":"amend"' "$L")"
mv "$KEYF.off" "$KEYF"

# --- 6. ledger-append.sh signs what it writes -----------------------------
REPO="$tmp/repo"; git init -q "$REPO"
LA_LEDGER="$tmp/la.jsonl"
(cd "$REPO" && CR_LEDGER="$LA_LEDGER" bash "$LA" finding --branch b --head 1111111111111111111111111111111111111111 --model codex --id la-1 \
  --severity imp --file a.sh --line 1 --verdict agreed --text "a finding" >/dev/null 2>&1) || { echo "FAIL: fixture finding not written"; fails=$((fails+1)); }
{ signed "$(amend b first '{"reason":"x"}' first)"; echo; } >> "$LA_LEDGER"
(cd "$REPO" && CR_LEDGER="$LA_LEDGER" bash "$LA" amend --branch b --head 1111111111111111111111111111111111111111 --id la-1 --set verdict=disproved \
  --reason "signed by the writer" >/dev/null 2>&1) || { echo "FAIL: fixture amend not written"; fails=$((fails+1)); }
check "6: a ledger-append.sh amend verifies" "$(kept "$LA_LEDGER")" "first:first la-1:signed by the writer"

# --- 7. a keyless writer: the claudex lane's scratch HOME ------------------
# claude-codex swaps HOME for a scratch dir, so the GO key at
# $HOME/.config/himmel/go-hmac.key is not found there. The amend such a worker
# writes lands unsigned, and a keyed reader drops it.
SCRATCH_HOME="$tmp/claudex-home"; mkdir -p "$SCRATCH_HOME"
L7="$tmp/l7.jsonl"
(cd "$REPO" && CR_LEDGER="$L7" bash "$LA" finding --branch b --head 2222222222222222222222222222222222222222 --model codex --id cx-1 \
  --severity sug --file a.sh --line 1 --verdict agreed --text "a finding" >/dev/null 2>&1) || { echo "FAIL: fixture finding cx-1 not written"; fails=$((fails+1)); }
{ signed "$(amend b first '{"reason":"x"}' first)"; echo; } >> "$L7"
(cd "$REPO" && HOME="$SCRATCH_HOME" CR_LEDGER="$L7" bash "$LA" amend --branch b --head 2222222222222222222222222222222222222222 --id cx-1 \
  --set verdict=deferred --set deferred_to=HIMMEL-7 --set fu_class=polish --set class=new:claudex-lane \
  --reason "claudex deferral" >"$tmp/l7.out" 2>"$tmp/l7.err") || { echo "FAIL: keyless amend refused: $(cat "$tmp/l7.err")"; fails=$((fails+1)); }
check "7a: a keyless writer's lowering amend lands with no mac" "$(grep '"kind":"amend"' "$L7" | grep '"finding_id":"cx-1"' | grep -vc amend_mac)" "1"
check "7b: a keyed reader drops it" "$(kept "$L7")" "first:first"
check "7c: a keyless reader honours it" "$(HOME="$SCRATCH_HOME" kept "$L7")" "first:first cx-1:claudex deferral"
check "7d: the amend carries the verdict, ticket and class" "$(grep '"kind":"amend"' "$L7" | grep '"finding_id":"cx-1"' | grep '"verdict":"deferred"' | grep "\"deferred_to\":\"${_TK}7\"" | grep -c '"fu_class":"polish"')" "1"

# --- 8. pre_existing=true lowers: `review-round.sh defer` defers an Important on it
# With a GO key present, an unsigned amend setting the field is dropped like any
# other lowering amend; a signed one is kept; a false value cannot defer anything.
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

echo "---"
if [ "$fails" -eq 0 ]; then
  echo "PASS - test-ledger-amend-auth.sh"
  exit 0
else
  echo "FAIL - test-ledger-amend-auth.sh ($fails failure(s))"
  exit 1
fi
