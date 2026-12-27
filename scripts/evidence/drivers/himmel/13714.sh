#!/usr/bin/env bash
# evidence: ledger-drift.sh --renew gives a row three times too low the median of five logs and leaves a row that is off by less than both bounds as it is.
# verify: fix
# not-shown: a finished GitHub run of the ledger-drift workflow and its artifact (https://github.com/yotamleo-org/Himmel)
# mutate: scripts/ci/ledger-drift.sh::change = (d * 4 > old[s] && d > 15 && target != old[s])
set -u

script="scripts/ci/ledger-drift.sh"
fx="scripts/ci/fixtures/ledger-drift-renew"
[ -f "$script" ] && [ -f "$fx/ledger.tsv" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: cannot load scripts/lib/prim.sh"; exit 1; }
work=$(tmpdir) || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$work"' EXIT

bash "$script" --renew "$work/new.tsv" --logs "$fx" --ledger "$fx/ledger.tsv"
rc=$?
low="$(awk -F'\t' '$1 == "scripts/x/test-low.sh" { print $2 }' "$work/new.tsv" 2>/dev/null)"
near="$(awk -F'\t' '$1 == "scripts/x/test-pct-only.sh" { print $2 }' "$work/new.tsv" 2>/dev/null)"
echo "exit $rc, row three times too low: 100 -> ${low:-none}, row inside the bounds: 20 -> ${near:-none}"

if [ "$rc" -eq 0 ] && [ "$low" = 300 ] && [ "$near" = 20 ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails"
    exit 1
fi
