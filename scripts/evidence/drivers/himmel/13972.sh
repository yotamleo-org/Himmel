#!/usr/bin/env bash
# evidence: a script that runs under its own home folder is no longer given the account's settings path to write to; reading and the account's own home folder work as before
# verify: fix
# mutate: scripts/himmelctl/lib/luna-config.js::realDir(home) === realDir(
set -u
# not-shown: a real account's settings file (https://github.com/yotamleo-org/Himmel); the suite makes up the account

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

suite=scripts/himmelctl/test/test-config-write-home.sh
[ -f "$suite" ] || fail "the suite for this change is absent at this commit"
bash "$suite" || fail "the suite for this change is red"
echo "EVIDENCE-CLAIM holds"
exit 0
