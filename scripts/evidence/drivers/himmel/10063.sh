#!/usr/bin/env bash
# evidence: A command that fails with 100 KB of output through quiet-run.sh prints its failure line, its exit code and the saved log path inside the byte cap, and --uncut prints every line (https://github.com/yotamleo-org/Himmel).
# verify: feature
# mutate: scripts/quiet-run.sh:338
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/quiet-run.sh ] || fail "no quiet-run.sh at this ref"

. scripts/lib/prim.sh || fail "no prim.sh"
work="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$work"' EXIT
cat > "$work/noisy.sh" <<'NOISY'
#!/usr/bin/env bash
i=0
while [ "$i" -lt 1200 ]; do
    printf 'noise line %05d padding padding padding padding padding padding padding padding padding\n' "$i"
    i=$((i + 1))
    [ "$i" -eq 600 ] && echo "FAIL: widget frobnicate broke at step 600"
done
exit 7
NOISY

run() { env -u QUIET_RUN_UNCUT -u QUIET_RUN_MAX_BYTES HIMMEL_TMP_ROOT="$work" TMPDIR="$work" bash scripts/quiet-run.sh "$@" 2>&1; }

echo "1. a 100 KB failing command, capped at 4096 bytes"
out="$(run --max-bytes 4096 noisy -- bash "$work/noisy.sh")"
rc=$?
bytes="$(printf '%s' "$out" | wc -c | tr -d ' ')"
echo "   exit $rc, $bytes bytes"
printf '%s\n' "$out" | grep -E 'FAIL: widget|^ERR quiet-run' | sed 's/log: .*/log: <path>)/'
[ "$rc" -eq 7 ] || fail "the exit code was not preserved (got $rc)"
[ "$bytes" -le 4096 ] || fail "the output was $bytes bytes, over the 4096 cap"
case "$out" in *"FAIL: widget frobnicate broke at step 600"*) ;; *) fail "the failure line was lost" ;; esac
case "$out" in *"log: "*) ;; *) fail "the log path was not named" ;; esac

echo "2. --uncut prints every line"
full="$(run --uncut noisy -- bash "$work/noisy.sh")"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 7 ] || fail "--uncut lost the exit code (got $rc)"
case "$full" in *"noise line 00000"*"noise line 01199"*) ;; *) fail "--uncut cut the output" ;; esac

echo "3. a bad cap is refused"
run --max-bytes abc noisy -- true >/dev/null
rc=$?
echo "   exit $rc"
[ "$rc" -eq 2 ] || fail "a non-numeric cap was accepted (got $rc)"
echo "EVIDENCE-CLAIM holds"
