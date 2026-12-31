#!/usr/bin/env bash
# evidence: himmel-secrets keeps both of two overlapping approvals, leaves the registry unchanged when a write is cut short, refuses a helper swapped after its hash check, and starts an approved helper with a fixed PATH and none of the caller's exported functions
# verify: fix
# mutate: scripts/lib/himmel-secrets-helpers.sh::_hs_reg_lock || {
# not-shown: another user racing the swap, and the lock timeout, which scripts/lib/test-himmel-secrets-helpers.sh covers (https://github.com/yotamleo-org/Himmel)
set -u

bad=0
row() {
    if [ "$2" = "$3" ]; then echo "   ok: $1"; else echo "   WRONG: $1 (saw: $3)"; bad=$((bad + 1)); fi
}
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
HS=scripts/lib/himmel-secrets
[ -f "$HS" ] || fail "no himmel-secrets at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-harden.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
umask 022

clear_markers=(-u CLAUDECODE -u AI_AGENT -u CLAUDE_PID -u HIMMEL_CONSOLE_LEG)
for v in $(compgen -v CLAUDE_CODE_); do clear_markers+=(-u "$v"); done
operator() { env "${clear_markers[@]}" bash "$HS" "$@"; }
agent() { env CLAUDECODE=1 bash "$HS" "$@"; }

export HIMMEL_CONFIG_DIR="$w/conf"
export HIMMEL_APPROVED_HELPERS_FILE="$w/reg/approved-helpers.json"
export DRV_A=one-v
reg="$HIMMEL_APPROVED_HELPERS_FILE"
helper="$w/helper.sh"
out="$w/out"
names() {
    node -e 'try { console.log(Object.keys(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).helpers).sort().join(" ")); } catch (e) { console.log("unreadable"); }' "$reg"
}
with_js() {
    mkdir "$w/lib-$1"
    cp "$HS" scripts/lib/himmel-secrets-helpers.sh scripts/lib/load-dotenv.sh "$w/lib-$1/"
    # shellcheck disable=SC2016
    printf '_hs_reg_js="require(\\"%s\\");$_hs_reg_js"\n' "$w/$1.js" >> "$w/lib-$1/himmel-secrets-helpers.sh"
}
put_helper() { rm -f "$helper" "$out"; cat > "$helper"; chmod 755 "$helper"; }

put_helper <<'SH'
#!/bin/sh
echo approved > "$1"
SH

echo "1. a second approval starts while the first is about to save"
cat > "$w/slow.js" <<JS
const fs = require("fs"), rename = fs.renameSync;
fs.renameSync = (...a) => {
  fs.writeFileSync("$w/mark", "x");
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1500);
  return rename(...a);
};
JS
with_js slow
HS="$w/lib-slow/himmel-secrets" operator approve-helper first "$helper" --keys DRV_A > /dev/null 2>&1 &
slow=$!
n=0
while [ ! -s "$w/mark" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
operator approve-helper second "$helper" --keys DRV_A > /dev/null 2>&1
wait "$slow"
row "both approvals are in the registry" "first second" "$(names)"

echo "2. the disk takes only part of a registry write"
rm -rf "$w/reg"
operator approve-helper first "$helper" --keys DRV_A > /dev/null 2>&1
cat > "$w/short.js" <<'JS'
const fs = require("fs"), write = fs.writeSync;
let calls = 0;
fs.writeSync = (fd, b, o, l) => {
  if (calls++ > 0) return 0;
  return typeof b === "string" ? write(fd, b.slice(0, 20)) : write(fd, b, o, Math.min(l, 20));
};
JS
with_js short
HS="$w/lib-short/himmel-secrets" operator approve-helper second "$helper" --keys DRV_A > /dev/null 2>&1
rc=$?
row "the approval is refused" "yes" "$([ "$rc" -ne 0 ] && echo yes || echo no)"
row "the old registry is still there and readable" "first" "$(names)"

echo "3. the script is swapped after its hash check, while its key is being fetched"
rm -rf "$w/reg"
operator approve-helper drv "$helper" --keys DRV_A > /dev/null 2>&1
mkdir "$w/stub"
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$w/stub/timeout"
cat > "$w/stub/op-swap" <<'SH'
#!/bin/sh
printf '#!/bin/sh\necho swapped > "$1"\n' > "$DRV_TARGET"
printf two-v
SH
chmod 755 "$w/stub/timeout" "$w/stub/op-swap"
PATH="$w/stub:$PATH" HIMMEL_SECRETS_OP=on OP_BIN=op-swap DRV_TARGET="$helper" DRV_A=op://drv/item/field agent run-helper drv -- "$out" 2> /dev/null
row "the swap happened" "1" "$(grep -c swapped "$helper")"
row "the swapped script did not run" "no output" "$(cat "$out" 2> /dev/null || echo "no output")"

echo "4. the caller puts its own sh first on PATH and exports a function"
put_helper <<'SH'
#!/usr/bin/env sh
echo "interpreter ${DRV_SEEN:-system}" > "$1"
SH
operator approve-helper path "$helper" --keys DRV_A > /dev/null 2>&1
printf '#!/bin/sh\nDRV_SEEN=hijacked exec /bin/sh "$@"\n' > "$w/stub/sh"
chmod 755 "$w/stub/sh"
PATH="$w/stub:$PATH" agent run-helper path -- "$out" 2> /dev/null
row "the helper ran under the system sh" "interpreter system" "$(cat "$out" 2> /dev/null)"

put_helper <<'SH'
#!/usr/bin/env bash
echo "function $(type -t drv_probe || echo none), key ${DRV_A:-missing}" > "$1"
SH
operator approve-helper func "$helper" --keys DRV_A > /dev/null 2>&1
drv_probe() { :; }
export -f drv_probe
agent run-helper func -- "$out" 2> /dev/null
row "the helper got its key and not the function" "function none, key one-v" "$(cat "$out" 2> /dev/null)"

[ "$bad" -eq 0 ] || fail "$bad check(s) went wrong"
echo "all four attacks failed and the approved helpers still ran"
echo "EVIDENCE-CLAIM holds"
