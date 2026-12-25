#!/usr/bin/env bash
# evidence: At the first red part of a run one message names the part, the test and the line; a later red waits for the end, and a cancelled part brings nothing.
# verify: fix
# mutate: scripts/handover/chief-kit/red-signature.sh::            if not end:
# not-shown: the wake itself, which is T3 Code's watch of the pull request, and a fetch from the service; the logs are saved parts (https://docs.github.com/en/rest)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/scripts/handover/chief-kit/red-signature.sh"
fix="$PWD/scripts/handover/chief-kit/fixtures/red-signature"
[ -f "$tool" ] || fail "the command is absent at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/signature-14159.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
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
cp "$fix/job-158797219951.log" "$tmp/jobs/2.log" || fail "no saved log"

first="https://github.com/o/r/actions/runs/7/job/1"
later="https://github.com/o/r/actions/runs/7/job/2"

tell() {
  label=$1
  shift
  out="$(PATH="$tmp/bin:$PATH" RS_JOBS="$tmp/jobs" RED_PART_STATE="$tmp/told" bash "$tool" --tell "$@" 2>&1)"
  rc=$?
  echo "$label: exit $rc"
  printf '%s\n' "$out" | cut -c1-160 | sed 's/^/   /'
}

tell "the first red part" 'shell-unit (3)' "$first"
[ "$rc" -eq 0 ] || fail "the first red part brings no message"
printf '%s\n' "$out" | grep -qF 'shell-unit (3)' || fail "the part is not named"
printf '%s\n' "$out" | grep -qF 'scripts/ci/test-run-shell-tests.sh: 40a(b): queued=1' || fail "the test and line are not named"

tell "a second red part" 'shell-unit (5)' "$later"
[ "$rc" -eq 3 ] && [ -z "$out" ] || fail "a second message goes out before the end"

tell "the end of the run" --end 'shell-unit (3)' "$first" 'shell-unit (5)' "$later"
[ "$rc" -eq 0 ] || fail "the later red is never told"
printf '%s\n' "$out" | grep -qF 'shell-unit (5)' || fail "the later part is not named"

tell "a cancelled part" 'lint (cancelled)' "https://github.com/o/r/actions/runs/8/job/1"
[ "$rc" -eq 3 ] && [ -z "$out" ] || fail "a cancelled part brings a message"
echo "EVIDENCE-CLAIM holds"
