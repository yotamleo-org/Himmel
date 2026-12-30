#!/usr/bin/env bash
# evidence: The daily timing report passes over a main run with no job only when a newer run was read, and stays red on a newest run with no job.
# verify: fix
# mutate: scripts/ci/timing-daily.sh::elif [ "$newer_ran" -eq 1 ]; then
# not-shown: the real GitHub answers and the daily suites
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || exit 2
root="${TMPDIR:?}/jobless-$$"
mkdir -p "$root/bin" || exit 2
cat > "$root/bin/gh" <<'STUB' || exit 2
#!/usr/bin/env bash
case "$1 $2 $3 $4" in
  "run list "*) printf '%s\n' $IDS ;;
  "run view 223 --log") echo "shell-unit [PASS] test-fine.sh" ;;
  "run view 222 --json") echo 0 ;;
  *) echo "log not found" >&2; exit 1 ;;
esac
STUB
chmod +x "$root/bin/gh" || exit 2
report() { IDS="$1" PATH="$root/bin:$PATH" bash scripts/ci/timing-daily.sh --no-run --ci-hours 1 2>&1; }
echo "A run with no job, older than a run whose log is read"
out=$(report '223 222')
rc=$?
printf '%s\n' "$out"
echo "Report exit $rc"
[ "$rc" = 0 ] || fail "an outage that was repaired turned the report red"
echo "The newest run has no job, as when GitHub refuses the CI file"
out=$(report '222 223')
rc=$?
printf '%s\n' "$out"
echo "Report exit $rc"
[ "$rc" = 1 ] || fail "a CI file that may still be refused passed"
echo "EVIDENCE-CLAIM holds"
