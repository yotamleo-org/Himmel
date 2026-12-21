#!/usr/bin/env bash
# evidence: Cursor's superpowers entry pins the native version 7.0.2, check-plugin-drift.sh --harness-plugins reports it DRIFT against an installed 6.1.1 and CURRENT against 7.0.2, and the registry loader refuses an unknown plugins value.
# verify: feature
# mutate: scripts/check-plugin-drift.sh::value.startswith('native @ ')
# not-shown: a live Cursor install and a real installed-versions record, which has no writer yet (https://cursor.com/docs)
# billed-exempt: hermetic Check 25 driver; reads descriptor data and a scratch record with no network and no model call
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/check-plugin-drift.sh ] || fail "no check-plugin-drift.sh at this ref"
[ -f scripts/harnesses/registry.jq ] || fail "no registry.jq at this ref"

scratch="$(mktemp -d "${TMPDIR:?}/ev-11092.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$scratch"' EXIT

echo "1. the shipped cursor descriptor pins superpowers at the native version 7.0.2"
pin="$(jq -r '.plugins.superpowers' scripts/harnesses/cursor.json)" || fail "cannot read cursor.json"
echo "superpowers: ${pin/ @ / pin }"
want=7.0.2
[ "$pin" = "native @ $want" ] || fail "cursor superpowers pin is not the native version 7.0.2"

drift() {
    printf '{"cursor":{"superpowers":"%s"}}\n' "$1" > "$scratch/installed.json"
    DRIFT_HARNESS_INSTALLED="$scratch/installed.json" bash scripts/check-plugin-drift.sh --harness-plugins > "$scratch/out.txt" 2>&1
    rc=$?
    grep 'cursor/superpowers' "$scratch/out.txt" | sed 's/ @ / pin /'
    echo "rc=$rc"
}

echo "2. installed 6.1.1 reports DRIFT (exit 2)"
drift 6.1.1
[ "$rc" = 2 ] || fail "installed 6.1.1 exited $rc, not 2"
grep -q 'cursor/superpowers: DRIFT.*7\.0\.2.*6\.1\.1' "$scratch/out.txt" || fail "no DRIFT line naming 7.0.2 and 6.1.1"

echo "3. installed 7.0.2 reports CURRENT and no drift"
drift 7.0.2
grep -q 'cursor/superpowers: CURRENT' "$scratch/out.txt" || fail "no CURRENT line for 7.0.2"
if grep -q 'cursor/superpowers: DRIFT' "$scratch/out.txt"; then fail "7.0.2 reported as drift"; fi

echo "4. the registry loader refuses an unknown plugins value"
mkdir "$scratch/h" || fail "no scratch descriptor directory"
for f in scripts/harnesses/*.json; do
    cp "$f" "$scratch/h/" || fail "cannot copy $f"
done
load() {
    local args=() f
    for f in "$scratch"/h/*.json; do args+=(--rawfile "${f##*/}" "$f"); done
    { jq -nc "${args[@]}" --arg out registry -f scripts/harnesses/registry.jq >/dev/null; } 2>&1
}
load > /dev/null || fail "the shipped descriptors do not load"
echo "shipped descriptors load"
jq '.plugins.superpowers = "mystery value"' "$scratch/h/cursor.json" > "$scratch/cursor.bad" || fail "cannot build the bad descriptor"
mv "$scratch/cursor.bad" "$scratch/h/cursor.json"
msg="$(load)"; rc=$?
echo "rc=$rc $(printf '%s' "$msg" | head -c 200)"
[ "$rc" != 0 ] || fail "registry.jq accepted the unknown plugins value"

echo "EVIDENCE-CLAIM holds"
