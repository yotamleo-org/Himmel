#!/usr/bin/env bash
# verify: feature
# evidence: the ledger registry renders from its registry.d fragments and fails its drift check once a fragment changes without a re-render.
# mutate: scripts/observability/render-ledgers.mjs::if (current !== rendered) die(
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/observability/render-ledgers.mjs ] || fail "no render-ledgers.mjs at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13038.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo "ledgers.json matches registry.d and a stale render is refused"
node scripts/observability/render-ledgers.mjs --check || fail "ledgers.json drifted from registry.d"
cp -R scripts/observability/registry.d "$w/registry.d"
cp scripts/observability/ledgers.json "$w/ledgers.json"
sed 's/"unbounded"/"max_bytes:5"/' "$w/registry.d/20-audit.json" > "$w/edit" && mv "$w/edit" "$w/registry.d/20-audit.json"
node scripts/observability/render-ledgers.mjs --check --dir "$w/registry.d" --out "$w/ledgers.json" > "$w/drift.out" 2>&1
rc=$?
[ "$rc" -ne 0 ] || fail "a fragment edited without re-rendering passed --check"
grep -q 'has drifted' "$w/drift.out" || fail "--check failed for a reason other than drift: $(cat "$w/drift.out")"
echo "   drift refused"

echo "EVIDENCE-CLAIM holds"
