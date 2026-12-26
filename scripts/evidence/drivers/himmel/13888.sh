#!/usr/bin/env bash
# evidence: The suites of the merge-log filter and the hold lookup, with their bad cases, pass on these sources.
# verify: refactor
# mutate: scripts/handover/chief-kit/chain-state.mjs::if (!onDemand)
# not-shown: the real merge log, the real ticket mirror and GitHub (https://docs.github.com/rest), stand-ins are used
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
[ -f "$root/scripts/lib/merge-rows-effective.py" ] || fail "no repo root"

if [ ! -e "$root/.git" ]; then
    git -C "$root" init -q || fail "cannot make the tree a repository"
    git -C "$root" add -A || fail "cannot index the tree"
fi

for suite in scripts/handover/chief-kit/test-chain-state.sh scripts/lib/test-ticket-status.sh; do
    bash "$root/$suite" >/dev/null 2>&1; rc=$?
    printf '== %s rc=%s\n' "$suite" "$rc"
    [ "$rc" -eq 0 ] || fail "a suite failed: $suite"
done

echo "EVIDENCE-CLAIM holds"
