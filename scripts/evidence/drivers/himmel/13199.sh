#!/usr/bin/env bash
# evidence: A test that starts the shell test runner itself no longer writes its practice failure logs into the outer run's failure-log folder, while a run given its own folder still writes there.
# verify: fix
# mutate: scripts/ci/run-shell-tests-fixture.sh::unset FAIL_LOG_DIR
# not-shown: a real pull request shard, the three lock suites that clear the folder themselves, and the outer run saving a really failed suite's log; the driver runs the runner on a throwaway failing suite behind the shared test preamble. See https://github.com/yotamleo-org/Himmel
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP: $1"; exit 2; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
fixture="$root/scripts/ci/run-shell-tests-fixture.sh"
[ -f "$fixture" ] || setup "no repo root"
w="$(mktemp -d "${TMPDIR:?}/ev-13199.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/red" "$w/outer" "$w/own" || setup "no fixture directories"
printf '#!/usr/bin/env bash\nexit 1\n' > "$w/red/test-red.sh" || setup "cannot write the failing suite"
chmod +x "$w/red/test-red.sh" || setup "cannot mark the failing suite executable"
export HIMMEL_TMP_ROOT="$w/tmp-root" HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" HIMMEL_SUITE_LEDGER="$w/ledger.jsonl" SUITE_TIMEOUT=120 SUITE_JOBS=1

nested() (
  export FAIL_LOG_DIR="$w/outer"
  # shellcheck disable=SC1090
  . "$fixture" >/dev/null || exit 3
  [ -z "$1" ] || export FAIL_LOG_DIR="$1"
  cd "$w" && bash "$RUNNER" "$w/red" >/dev/null 2>&1
)

echo "== a test starts the runner while the outer run's folder is set"
nested ""
rc=$?
[ "$rc" -eq 1 ] || setup "the nested run of one failing suite exited $rc, not 1"
left="$(find "$w/outer" -type f -name '*.log' | wc -l)"
echo "  failure logs in the outer folder: $left"
[ "$left" -eq 0 ] || fail "the nested run wrote into the outer folder"

echo "== the test gives the nested run its own folder"
nested "$w/own"
own="$(find "$w/own" -type f -name '*.log' | wc -l)"
echo "  failure logs in its own folder: $own"
[ "$own" -gt 0 ] || fail "the nested run's own folder got no log"
echo "EVIDENCE-CLAIM holds"
