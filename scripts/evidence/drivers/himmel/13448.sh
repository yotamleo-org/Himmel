#!/usr/bin/env bash
# evidence: Two failed CI jobs that differ in a passing line of the failure block are reported as different, and two that differ only in the name of a temporary folder at the end of a line are reported as same.
# verify: fix
# mutate: scripts/handover/chief-kit/red-signature.sh::text = re.sub(r'(?<=/)(run|stmp|prim)\.(?:
# not-shown: logs fetched from the service (https://docs.github.com/en/rest); the two pairs of job logs here are short and written by hand
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/scripts/handover/chief-kit/red-signature.sh"
[ -f "$tool" ] || fail "the command is absent at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/signature-13448.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/jobs"
cat > "$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do url="$a"; done
id="${url%/logs}"
cat "$RS_JOBS/${id##*/}.log"
EOF
chmod +x "$tmp/bin/gh" || fail "no stand-in for gh"

joblog() {
  local job=$1
  shift
  {
    printf '[FAIL] scripts/a/test-a.sh (rc=1, 9s)\n----- last 100 lines -----\n'
    printf '    %s\n' "$@" 'FAIL: 1 case(s) failed'
    printf '%s\n' '--------------------------' '== Summary ==' 'Failed suites:' '  scripts/a/test-a.sh (rc=1)'
  } > "$tmp/jobs/$job.log"
}
joblog 1 'PASS one' '  FAIL  9: x'
joblog 2 'PASS two' '  FAIL  9: x'
joblog 3 '  FAIL  9: left /ci/run.Abdefg'
joblog 4 '  FAIL  9: left /ci/run.aBdefg'

compare() {
  out="$(PATH="$tmp/bin:$PATH" RS_JOBS="$tmp/jobs" bash "$tool" "$1" --against "$2" 2>&1)"
  rc=$?
  verdict="$(printf '%s\n' "$out" | head -n 1)"
  echo "$3: exit $rc, $verdict"
}

compare 1 2 "another passing line in the failure block"
[ "$rc" -eq 1 ] && [ "$verdict" = DIFFERENT ] || fail "a different passing line is not reported as different"
compare 3 4 "only the temporary folder name differs"
[ "$rc" -eq 0 ] && [ "$verdict" = SAME ] || fail "a temporary folder name at the end of a line is not reported as same"
echo "EVIDENCE-CLAIM holds"
