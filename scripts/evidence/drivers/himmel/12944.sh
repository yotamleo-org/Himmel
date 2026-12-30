#!/usr/bin/env bash
# evidence: the nightly model checks run 24 cases from the job's script, are red without a key and refuse a pull request trigger
# verify: feature
# mutate: scripts/ci/model-nightly.sh::openrouter-slim-runner.sh
set -u
# not-shown: a real model call; the model server is a stand-in here

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/ci/test-model-nightly-workflow.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-12944.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

echo "nightly model checks against a stand-in server"
rc=0
bash "$tree/scripts/ci/test-model-nightly-workflow.sh" > "$w/nightly" 2>&1 || rc=$?
for row in "24 checks pass" "no key: red, says so, nothing called" "no amount is printed from a failed case's detail" "caught: a pull_request trigger" "caught: the environment dropped"; do
    grep -qxF "ok - $row" "$w/nightly" || fail "nightly-row-missing: $row"
    echo "ok - $row"
done
[ "$rc" = 0 ] || fail "nightly-exit-$rc"
echo "EVIDENCE-CLAIM holds"
