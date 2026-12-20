#!/usr/bin/env bash
# evidence: A suite that printed [PASS] with a live-state WARN is absent from the macOS failed-suite list even when an earlier run left its log in FAIL_LOG_DIR, while a suite that printed [FAIL] stays listed.
# not-shown: a real macos-cadence run on the self-hosted runner, and the breakage record the workflow uploads
# mutate: scripts/ci/run-shell-tests.sh:3105
# not-shown: a real macos-cadence run on the self-hosted runner, and the breakage record the workflow uploads (https://github.com/actions/upload-artifact)
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
[ -f "$root/scripts/ci/run-shell-tests.sh" ] || fail "no repo root"
w="$(mktemp -d "${TMPDIR:?}/ev-10680.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

sb="$w/sb"
logs="$w/logs"
mkdir -p "$sb/scripts/ci" "$logs" "$w/realbin"
printf '#!/usr/bin/env bash\ncrontab -l >/dev/null 2>&1\nexit 0\n' > "$sb/scripts/ci/test-macos-breakage.sh"
printf '#!/usr/bin/env bash\necho "not ok boom"\nexit 1\n' > "$sb/scripts/ci/test-run-shell-tests.sh"
chmod +x "$sb/scripts/ci/"*.sh
printf '#!/usr/bin/env bash\necho "0 3 * * * fake-job"\n' > "$w/realbin/crontab"
chmod +x "$w/realbin/crontab"

echo "== an earlier run left the passing suite's log behind"
printf 'old failure\n[LIVE-STATE] scheduler call: crontab -l\n' > "$logs/scripts_sci_stest-macos-breakage.sh.log" || fail "cannot seed stale log"

echo "== run: the first suite passes with a live-state WARN, the second fails"
out="$(cd "$w" && PATH="$w/realbin:$PATH" FAIL_LOG_DIR="$logs" SUITE_TIMEOUT=60 SUITE_JOBS=1 SUITE_LIVE_HARD="" \
    HIMMEL_TMP_ROOT="$w/tmp-root" env -u SUITE_TIER_MODE bash "$root/scripts/ci/run-shell-tests.sh" "$sb" 2>&1)"
grep -E '^\[(PASS|FAIL|LIVE-STATE)' <<< "${out//$w/W}" | sed 's/^/  /' || tail -15 <<< "${out//$w/W}"
grep -qE '^\[LIVE-STATE\].*test-macos-breakage\.sh' <<< "$out" || fail "missing live-state warning"
grep -qE '^\[PASS\] .*test-macos-breakage\.sh' <<< "$out" || fail "the leaking suite did not print [PASS]"
grep -qE '^\[FAIL\] .*test-run-shell-tests\.sh' <<< "$out" || fail "the failing suite did not print [FAIL]"

echo "== failed-suite list"
mkdir -p "$sb/scripts/lib" || fail "no lib directory"
cp "$root/scripts/ci/macos-breakage.sh" "$sb/scripts/ci/" || fail "cannot copy macos-breakage.sh"
cp "$root/scripts/lib/prim.sh" "$sb/scripts/lib/" || fail "cannot copy prim.sh"
git -C "$sb" init -q || fail "no scratch repository"
git -C "$sb" add scripts || fail "cannot index the scratch repository"
list="$(bash "$sb/scripts/ci/macos-breakage.sh" suites-from-logs "$logs" 2>/dev/null)" || fail "suites-from-logs failed"
while IFS= read -r s; do printf '  [LISTED] W/sb/%s (failed)\n' "$s"; done <<< "$list"
grep -qx 'scripts/ci/test-run-shell-tests.sh' <<< "$list" || fail "the [FAIL] suite is missing from the list"
! grep -qx 'scripts/ci/test-macos-breakage.sh' <<< "$list" || fail "the [PASS] suite is listed as failed"
echo "EVIDENCE-CLAIM holds"
