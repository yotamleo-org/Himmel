#!/usr/bin/env bash
# evidence: A test that starts the shell test runner itself no longer writes its practice failure logs into the outer run's failure-log folder, while a run given its own folder still writes there.
# verify: fix
# mutate: scripts/ci/run-shell-tests-fixture.sh::unset FAIL_LOG_DIR
# not-shown: a real pull request shard, and the outer run saving a really failed suite's log; the driver runs the ledger and flake suites with a throwaway folder. See https://github.com/yotamleo-org/Himmel
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP: $1"; exit 2; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
[ -f "$root/scripts/ci/run-shell-tests.sh" ] || setup "no repo root"
w="$(mktemp -d "${TMPDIR:?}/ev-13199.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

for suite in test-suite-ledger test-run-shell-tests-flake; do
  mkdir -p "$w/$suite" || setup "no fixture directory"
  out="$(cd "$root" && FAIL_LOG_DIR="$w/$suite" HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" \
    bash "scripts/ci/$suite.sh" 2>&1)"
  rc=$?
  left="$(find "$w/$suite" -type f -printf '%f ' 2>/dev/null)"
  echo "== $suite: rc=$rc, files in the outer folder: [$left]"
  [ -z "$left" ] || fail "$suite wrote into the outer folder"
  if [ "$rc" -ne 0 ]; then
    grep 'FAIL' <<< "$out" | cut -c1-200 | head -10
    fail "$suite did not pass"
  fi
done
echo "EVIDENCE-CLAIM holds"
