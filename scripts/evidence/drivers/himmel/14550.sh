#!/usr/bin/env bash
# evidence: The daily timing report passes over a main run that never started a job, and still fails on a run with jobs whose log cannot be read.
# verify: fix
# mutate: scripts/ci/timing-daily.sh::elif [ "$(gh run view "$id" --json jobs --jq '.jobs | length')" = 0 ]; then
# not-shown: the real GitHub answers and the daily suites
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || exit 2
root="${TMPDIR:?}/jobless-$$"
mkdir -p "$root/bin" || exit 2
cat > "$root/bin/gh" <<'STUB' || exit 2
#!/usr/bin/env bash
case "$1 $2 $4" in
  "run list "*) echo 222 ;;
  "run view --json") echo "$JOBS" ;;
  *) echo "log not found" >&2; exit 1 ;;
esac
STUB
chmod +x "$root/bin/gh" || exit 2
report() { JOBS="$1" PATH="$root/bin:$PATH" bash scripts/ci/timing-daily.sh --no-run --ci-hours 1 2>&1; }
echo "A main run that never started a job"
out=$(report 0)
rc=$?
printf '%s\n' "$out"
echo "Report exit $rc"
[ "$rc" = 0 ] || fail "a run with no jobs turned the report red"
echo "A main run with three jobs whose log cannot be read"
out=$(report 3)
rc=$?
printf '%s\n' "$out"
echo "Report exit $rc"
[ "$rc" = 1 ] || fail "an unreadable run with jobs passed"
echo "EVIDENCE-CLAIM holds"
