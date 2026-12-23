#!/usr/bin/env bash
# evidence: The chief's bridge-words verb records the operator's checked Telegram words on a ticket the bridge filed and comments them there; a forwarded or stale line records nothing.
# verify: feature
# mutate: scripts/jira/src/release/bridge-words.ts::if (c.bridge_chat !== line.chat_id)
# not-shown: a real Telegram reply on the live bridge and the tick showing it (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}/scripts/jira" || fail "no jira package at this ref"
[ -f src/release/bridge-words.test.ts ] || fail "no bridge-words suite at this ref"
[ -d node_modules ] || npm ci --silent >/dev/null 2>&1 || fail "npm ci failed"

echo "1. npx vitest run src/release/bridge-words.test.ts"
out="$(NO_COLOR=1 npx vitest run src/release/bridge-words.test.ts 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^ *(Test Files|Tests) '
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the bridge-words suite failed"
echo "EVIDENCE-CLAIM holds"
