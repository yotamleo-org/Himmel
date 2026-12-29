#!/usr/bin/env bash
# evidence: the scan of a proof script accepts a refused name in a quoted path under the script's own new scratch folder, and still refuses it for the real home, for another variable, outside a path, out of the folder and once the folder's variable is set again
# verify: fix
# mutate: scripts/evidence/secret-scan.mjs::if (own) made.push(i);
# not-shown: the other checks that look for names, the rewrite of the listed scripts, and a link inside the scratch folder that points outside it
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
suite=scripts/evidence/test-secret-scan.sh
[ -f "$suite" ] || { echo "setup: no suite at this ref"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is required"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14296.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bash "$suite" >"$w/out" 2>&1
rc=$?
grep -E '^(ok|FAIL) - \(14296\)' "$w/out" | sed 's/^/   /'
echo "== suite exit $rc"
missing=""
for row in 'the real home' 'another variable' 'a name without a path' 'a path that leaves the folder'; do
    grep -qxF "ok - (14296) still refused, $row" "$w/out" || missing="$missing [$row]"
done
grep -q '^ok - (14296) the name is set again, refused' "$w/out" || missing="$missing [set again]"
grep -qxF "ok - (14296) a name in a path under the script's own scratch folder is accepted" "$w/out" || missing="$missing [accepted]"
if [ "$rc" = 0 ] && [ -z "$missing" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: suite exit $rc, rows absent or red:$missing"
exit 1
