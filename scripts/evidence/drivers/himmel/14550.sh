#!/usr/bin/env bash
# evidence: The daily timing report passes over a main run with no job only when a newer run was read, and stays red on a newest run with no job or an unread run that had jobs.
# verify: fix
# mutate: scripts/ci/timing-daily.sh::elif [ "$newer_ran" -eq 1 ]; then
# not-shown: the real GitHub answers and the daily suites
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || exit 2
. scripts/lib/prim.sh || exit 2
root=$(tmpdir) || exit 2
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/bin" || exit 2
cat > "$root/bin/gh" <<'STUB' || exit 2
#!/usr/bin/env bash
case "$1 $2 $3 $4" in
  "run list "*) printf '%s\n' $IDS ;;
  "run view 223 --log") echo "shell-unit [PASS] test-fine.sh" ;;
  "run view 222 --json") echo "$JOBS" ;;
  *) echo "log not found" >&2; exit 1 ;;
esac
STUB
chmod +x "$root/bin/gh" || exit 2
report() {
  out=$(IDS="$1" JOBS="$2" PATH="$root/bin:$PATH" bash scripts/ci/timing-daily.sh --no-run --ci-hours 1 2>&1)
  rc=$?
  printf '%s\nReport exit %s\n' "$out" "$rc"
}
echo "A run with no job, older than a run whose log is read"
report '223 222' 0
[ "$rc" = 0 ] || fail "an outage that was repaired turned the report red"
echo "The newest run has no job, as when GitHub refuses the CI file"
report '222 223' 0
[ "$rc" = 1 ] && [[ $out == *"may be refusing ci.yml"* ]] || fail "a CI file that may still be refused passed"
echo "An older run that had jobs, and its log cannot be read"
report '223 222' 3
[ "$rc" = 1 ] && [[ $out == *"gh run view 222 failed"* ]] || fail "a run with jobs was passed over unread"
echo "EVIDENCE-CLAIM holds"
