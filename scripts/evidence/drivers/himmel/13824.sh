#!/usr/bin/env bash
# evidence: The reader of what is owed, run by Bun (https://bun.com/docs/runtime), reads a round answer of 1.2 MB and shows the findings and unsigned specs of an open ticket only, and the memory sampler asks the page service at /api/mode whether it answers
# verify: fix
# mutate: scripts/config-ui/board.ts::, maxBuffer: 16 * 1024 * 1024 }));
# tools: bun
# not-shown: the running station services and their processor time, which only the measurement after the merge shows; the tests run under Bun (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || fail "bun is not installed"

bun test ./scripts/config-ui/tests/board.test.ts -t "13824" || fail "a large round answer is not read, or a closed ticket's row is shown"
bun test ./scripts/config-ui/tests/cgroup-sampler.test.ts -t "fleetAnswers" || fail "the sampler does not ask /api/mode"
echo "EVIDENCE-CLAIM holds"
