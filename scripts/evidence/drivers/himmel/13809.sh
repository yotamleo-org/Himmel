#!/usr/bin/env bash
# evidence: The suites of the PyPI-name check and the removed-features check, with their bad cases, pass on these sources.
# verify: refactor
# mutate: scripts/ci/check-removal-ratchets.sh::scanned="$(grep -lx
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
[ -f "$root/scripts/ci/check-removal-ratchets.sh" ] || fail "no repo root"

if ! git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$root" init -q || fail "cannot make the tree a repository"
    git -C "$root" add -A || fail "cannot index the tree"
fi

for suite in scripts/lint/test-check-skillspector-source.sh scripts/ci/test-check-removal-ratchets.sh; do
    out="$(bash "$root/$suite" 2>&1)"; rc=$?
    printf '== %s rc=%s\n  %s\n' "$suite" "$rc" "$(tail -n 1 <<< "$out")"
    [ "$rc" -eq 0 ] || fail "a suite failed: $suite"
done

echo "EVIDENCE-CLAIM holds"
