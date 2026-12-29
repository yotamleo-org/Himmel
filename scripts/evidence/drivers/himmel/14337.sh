#!/usr/bin/env bash
# evidence: A merge log with an unreadable pull request is read to the end: the readable row stays and a warning names the key.
# verify: fix
# mutate: scripts/lib/merge-rows-effective.py::key, pr, head, repo =
# not-shown: the live GitHub read (https://cli.github.com/manual/gh_pr_view): pull request 1 fails and 2 is merged in a stand-in
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14337.XXXXXX")" || { echo "setup: no scratch"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
head=$(printf '%040d' 1)
cat > "$w/gh" <<EOF
[ "\$3" = 2 ] && echo "MERGED $head"
EOF
for n in 1 2; do
    printf '{"event":"merge","key":"ACME-%s","pr":"%s","head":"%s","result":"pending","stage":"pre-merge"}\n' "$n" "$n" "$head"
done > "$w/log"
out=$(MERGE_ROWS_GH="bash $w/gh" python3 -I scripts/lib/merge-rows-effective.py "$w/log" 2> "$w/err"); rc=$?
kept=$(grep -o '"pr":"[0-9]*"' <<< "$out" | grep -o '[0-9][0-9]*' | paste -sd' ')
echo "exit $rc"
echo "kept rows of pull request: ${kept:-none}"
tail -n 1 "$w/err"
[ "$rc" -eq 0 ] || fail "the filter died"
[ "$kept" = 2 ] || fail "not exactly the readable row is kept"
grep -q 'warn: PR 1 unreadable.* key=ACME-1$' "$w/err" || fail "no warning names the key"
echo "EVIDENCE-CLAIM holds"
