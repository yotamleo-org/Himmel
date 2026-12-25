#!/usr/bin/env bash
# evidence: The chief's bridge-words verb records the operator's checked Telegram words on a ticket the bridge filed and comments them there; a forwarded, stale or unproven line records nothing, proven under bun test (https://bun.sh/docs/cli/test).
# verify: feature
# mutate: scripts/jira/src/release/bridge-words.ts::if (c.bridge_chat !== line.chat_id)
# not-shown: a real Telegram reply on the live bridge and the tick showing it (https://github.com/yotamleo-org/Himmel)
# tools: bun
# billed-exempt: runs the local bridge-words suite; no model call is made
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/jira/src/release/bridge-words.test.ts
[ -f "$suite" ] || fail "no bridge-words suite at this ref"

echo "1. bun test $suite"
out="$(bun test "$suite" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^ *[0-9]+ (pass|fail)$'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the bridge-words suite failed"
echo "EVIDENCE-CLAIM holds"
