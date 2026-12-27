#!/usr/bin/env bash
# evidence: ledger-drift.sh --renew gives a row three times too low the median of five logs and leaves a row that is off by less than both bounds as it is.
# verify: fix
# not-shown: a finished GitHub run of the ledger-drift workflow and its artifact (https://github.com/yotamleo-org/Himmel)
# mutate: scripts/ci/ledger-drift.sh::change = (d * 4 > old[s] && d > 15 && target != old[s])
set -u

. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: cannot load scripts/lib/prim.sh"; exit 1; }
work=$(tmpdir) || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$work"' EXIT

printf 'scripts/x/test-low.sh\t100\nscripts/x/test-near.sh\t20\n' >"$work/ledger.tsv" || exit 2
for seconds in 400 290 300 310 280; do
    printf 'shell-unit-shard (ubuntu-latest, 1)\trun\t[PASS] scripts/x/test-low.sh (%ss)\nshell-unit-shard (ubuntu-latest, 2)\trun\t[PASS] scripts/x/test-near.sh (21s)\n' "$seconds" >"$work/run-$seconds.log" || exit 2
done
bash scripts/ci/ledger-drift.sh --renew "$work/new.tsv" --logs "$work" --ledger "$work/ledger.tsv"
rc=$?
low="$(awk -F'\t' '$1 == "scripts/x/test-low.sh" { print $2 }' "$work/new.tsv" 2>/dev/null)"
near="$(awk -F'\t' '$1 == "scripts/x/test-near.sh" { print $2 }' "$work/new.tsv" 2>/dev/null)"
echo "exit $rc, row three times too low: 100 -> ${low:-none}, row inside the bounds: 20 -> ${near:-none}"

if [ "$rc" -eq 0 ] && [ "$low" = 300 ] && [ "$near" = 20 ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: renewal did not produce the expected median and unchanged row"
    exit 1
fi
