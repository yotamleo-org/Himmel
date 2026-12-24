#!/usr/bin/env bash
# evidence: A failing suite with 100 KB of output run through impacted-suites.sh --run prints its failure line, its exit code and the saved log path inside the byte cap, and --uncut prints every line (https://github.com/yotamleo-org/Himmel).
# verify: feature
# mutate: scripts/cr/impacted-suites.sh::head -c "$run_budget" "$run_excerpt"
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
is="$repo/scripts/cr/impacted-suites.sh"
[ -f "$is" ] || fail "no impacted-suites.sh at this ref"

. scripts/lib/prim.sh || fail "no prim.sh"
work="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$work"' EXIT
git init -q "$work/fx" || fail "no fixture repo"
cat > "$work/fx/test-noisy.sh" <<'NOISY'
i=0
while [ "$i" -lt 1200 ]; do
    printf 'noise line %05d padding padding padding padding padding padding padding padding padding\n' "$i"
    i=$((i + 1))
    [ "$i" -eq 600 ] && echo "FAIL: widget frobnicate broke at step 600"
done
exit 7
NOISY

run() { (cd "$work/fx" && env -u QUIET_RUN_UNCUT -u QUIET_RUN_MAX_BYTES HIMMEL_TMP_ROOT="$work" TMPDIR="$work" bash "$is" --run test-noisy.sh "$@" 2>&1); }

echo "1. a 100 KB failing suite, capped at 16384 bytes"
out="$(run)"
rc=$?
echo "   exit $rc"
printf '%s\n' "$out" | grep -E '^FAIL: widget|^impacted-suites: exit=' | sed 's/log: [^;]*;/log: <path>;/'
[ "$rc" -eq 7 ] || fail "the exit code was not preserved (got $rc)"
[ "$(printf '%s\n' "$out" | wc -c | tr -d ' ')" -le 16384 ] || fail "the output was over the 16384 byte cap"
case "$out" in *"FAIL: widget frobnicate broke at step 600"*) ;; *) fail "the failure line was lost" ;; esac
case "$out" in *"log: "*) ;; *) fail "the log path was not named" ;; esac

echo "2. --uncut prints every line"
full="$(run --uncut)"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 7 ] || fail "--uncut lost the exit code (got $rc)"
case "$full" in *"noise line 00000"*"noise line 01199"*) ;; *) fail "--uncut cut the output" ;; esac
echo "EVIDENCE-CLAIM holds"
