#!/usr/bin/env bash
# evidence: the fail-open lint scans a tree without scripts/claude-codex clean, and still flags a fail-open shape in it while the file exists
# not-shown: the full repository scan, the pre-commit hook wiring and the CI lint job
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
w="$(mktemp -d "${HOME:?}/ev-12523.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

lint="scripts/guardrails/lint-fail-open.sh"
shape="scripts/guardrails/fixtures/fail-open/instance2-provider-fallback.sh.fxt"
graph="scripts/graphify/refresh-graph-map.sh"
[ -f "$lint" ] || fail "lint missing from the checkout"
[ -f "$shape" ] || fail "fixture missing from the checkout"
for d in guardrails hooks lanes graphify; do
    mkdir -p "$w/scripts/$d" || fail "fixture folders"
done
cp "$graph" "$w/scripts/graphify/" || fail "fixture copy"
cp "$lint" "$w/scripts/guardrails/" || fail "fixture copy"

echo "control: a tree whose scripts/claude-codex holds a fail-open shape"
cp "$shape" "$w/scripts/claude-codex" || fail "control copy"
bash "$lint" --root "$w" > "$w/out" 2>&1
rc=$?
echo "lint exit code: $rc"
[ "$rc" -eq 1 ] || fail "the control was not flagged (exit $rc)"
grep -q 'fail-open(sentinel-not-denied)' "$w/out" || fail "the control did not name the sentinel shape"

echo "the same tree after scripts/claude-codex is removed"
rm -f "$w/scripts/claude-codex"
bash "$lint" --root "$w" > "$w/out" 2>&1
rc=$?
echo "lint exit code: $rc"
[ "$rc" -eq 0 ] || fail "the lint refused a tree without scripts/claude-codex (exit $rc)"
echo "EVIDENCE-CLAIM holds"
exit 0
