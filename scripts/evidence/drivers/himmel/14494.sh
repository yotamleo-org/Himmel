#!/usr/bin/env bash
# evidence: the documented-commands test passes its queue-status rows when a parent folder of its scratch space has a name that ends in cr.
# verify: fix
# mutate: scripts/testing/documented-commands.tsv::queue-lock.sh" status --sweep
# not-shown: the other rows of the table
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/testing/test-documented-commands.sh ] || fail "no documented-commands test at this ref"

w="$(mktemp -d "${TMPDIR:?}/folder-name.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/run.abcr" || fail "no parent folder"

echo "run the rows L68 and L73 under a parent folder named run.abcr"
out=$(TMPDIR="$w/run.abcr" DOCCMD_ONLY='^(L68|L73)$' bash scripts/testing/test-documented-commands.sh 2>&1)
rc=$?
printf '%s\n' "$out" | cut -c1-120
[ "$rc" -eq 0 ] || fail "the rows are refused under that folder name"
grep -q '^PASS L68:' <<<"$out" || fail "row L68 did not run"
grep -q '^PASS L73:' <<<"$out" || fail "row L73 did not run"

echo "EVIDENCE-CLAIM holds"
