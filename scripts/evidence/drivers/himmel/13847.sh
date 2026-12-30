#!/usr/bin/env bash
# evidence: the orphan process report and the vault archive helper are gone, and no tracked file outside recorded fixtures names them.
# verify: fix
# mutate: scripts/ci/suite-tiers.tsv::scripts/cleanup/test-batch-runners.sh
# not-shown: the other programs for leftover processes and the two vault folders, which this change does not touch (https://github.com/yotamleo-org/Himmel)
set -u

[ -f scripts/ci/suite-tiers.tsv ] || { echo "setup: scripts/ci/suite-tiers.tsv is absent"; exit 2; }
bad=""

echo "== the suite list"
rows=0
while IFS= read -r line; do
    case "$line" in *reap-mcp-orphans*) rows=$((rows + 1)) ;; esac
done < scripts/ci/suite-tiers.tsv
echo "   rows for the orphan report: $rows"
[ "$rows" -eq 0 ] || bad="$bad suite-row"
grep -q "^scripts/cleanup/test-batch-runners.sh[[:space:]]" scripts/ci/suite-tiers.tsv || bad="$bad neighbour-row"

echo "== the files"
for f in scripts/cleanup/reap-mcp-orphans.sh scripts/luna/vault-archive.sh; do
    if [ -e "$f" ]; then bad="$bad present:$f"; else echo "   gone: $f"; fi
done

echo "== the names"
named="$(git grep --no-index -l -F -e reap-mcp-orphans -e vault-archive.sh -- . ':!*/fixtures/*' ':!scripts/evidence/drivers/himmel/13847.sh')"
rc=$?
[ "$rc" -le 1 ] || { echo "setup: git grep failed (rc $rc)"; exit 2; }
if [ -n "$named" ]; then bad="$bad still-named"; else echo "   no tracked file names them"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
