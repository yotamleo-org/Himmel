#!/usr/bin/env bash
# evidence: Two failed CI jobs with the same test case number but another failure are reported as different, with the line that names the real reason; two jobs with the same failure are reported as same, and a cut-off case as unknown.
# verify: fix
# mutate: scripts/handover/chief-kit/red-signature.sh::elif sa[suite] == sb[suite]:
# not-shown: a comparison against a saved log of an older failure of that same case; none was found, so that row rests on a log written by hand from the test's fail line, and the logs are saved parts, not fetched from the service (https://docs.github.com/en/rest/actions/workflow-jobs#download-job-logs-for-a-workflow-run)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/scripts/handover/chief-kit/red-signature.sh"
fix="$PWD/scripts/handover/chief-kit/fixtures/red-signature"
[ -f "$tool" ] || fail "the command is absent at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/signature-13394.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/jobs"
cat > "$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do url="$a"; done
id="${url%/logs}"
cat "$RS_JOBS/${id##*/}.log"
EOF
chmod +x "$tmp/bin/gh" || fail "no stand-in for gh"
cp "$fix/job-158912563948.log" "$tmp/jobs/1.log" || fail "no saved log"
cp "$fix/job-158919974804.log" "$tmp/jobs/2.log" || fail "no saved log"
cp "$fix/written-40a-lock.log" "$tmp/jobs/3.log" || fail "no written log"
grep -v '  FAIL  ' "$tmp/jobs/1.log" > "$tmp/jobs/4.log"

compare() {
  out="$(PATH="$tmp/bin:$PATH" RS_JOBS="$tmp/jobs" bash "$tool" "$1" --against "$2" 2>&1)"
  rc=$?
  verdict="$(printf '%s\n' "$out" | head -n 1)"
  echo "$3: exit $rc, $verdict"
}

compare 1 3 "same case number, another failure"
[ "$rc" -eq 1 ] && [ "$verdict" = DIFFERENT ] || fail "another failure in the same case is not reported as different"
printf '%s\n' "$out" | grep -qF 'honeytoken .env was read' || fail "the line that names the reason is missing"
echo "   the line that names the reason is shown"

compare 1 2 "the same failure in two jobs"
[ "$rc" -eq 0 ] && [ "$verdict" = SAME ] || fail "the same failure is not reported as same"

compare 4 1 "a job with its case line cut off"
[ "$rc" -eq 2 ] || fail "a cut-off case is not exit 2"
case "$verdict" in unknown:*) ;; *) fail "a cut-off case is not reported as unknown" ;; esac
echo "EVIDENCE-CLAIM holds"
