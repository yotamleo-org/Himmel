#!/usr/bin/env bash
# evidence: With SUITE_JOBS=4 the suite runner starts no other suite while scripts/hooks/test-block-read-secrets.sh runs, so its 15000 ms CPU check is no longer measured beside three other suites.
# verify: fix
# not-shown: the real suite and its CPU time, which need a busy CI shard; stand-in suites that only sleep take its place
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
runner="$repo/scripts/ci/run-shell-tests.sh"
[ -f "$runner" ] || fail "no suite runner at this ref"

. "$repo/scripts/lib/prim.sh" || fail "no scripts/lib/prim.sh at this ref"
tmp="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$tmp"' EXIT
log="$tmp/events"
target=scripts/hooks/test-block-read-secrets.sh
for s in scripts/a/test-a.sh scripts/b/test-b.sh "$target" scripts/z/test-z.sh; do
  mkdir -p "$tmp/tree/${s%/*}" || fail "cannot build the stand-in tree"
  printf '#!/usr/bin/env bash\necho "start %s" >> %q\nsleep 2\necho "end %s" >> %q\n' \
    "$s" "$log" "$s" "$log" > "$tmp/tree/$s"
done

echo "1. SUITE_JOBS=4 bash scripts/ci/run-shell-tests.sh <four stand-in suites>"
out="$(env -u SUITE_PARALLEL_DENY HIMMEL_TMP_ROOT="$tmp/htmp" SUITE_JOBS=4 bash "$runner" "$tmp/tree" 2>&1)"
rc=$?
[ "$rc" -eq 0 ] || { printf '%s\n' "$out" | tail -n 15; fail "the runner exited $rc"; }
[ "$(grep -c '^end ' "$log")" -eq 4 ] || fail "not all four stand-in suites ran"

echo "2. how many other suites ran while the secrets-guard suite ran"
beside="$(awk -v t="$target" '
  $1 == "start" { if ($2 == t) { on = 1; for (s in live) seen[s] = 1 } else { if (on) seen[$2] = 1; live[$2] = 1 } }
  $1 == "end"   { if ($2 == t) on = 0; else delete live[$2] }
  END { n = 0; for (s in seen) n++; print n }' "$log")"
echo "   $beside"
[ "$beside" = 0 ] || fail "$beside other suites ran beside it"

echo "EVIDENCE-CLAIM holds"
