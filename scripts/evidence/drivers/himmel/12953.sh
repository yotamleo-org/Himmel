#!/usr/bin/env bash
# evidence: `jira get <KEY>` prints the ticket's recent comments (the last 10, with the omitted count) by default, `--no-comments` restores the comment-free output and `--all-comments` prints every one.
# not-shown: a live Jira read (the rows feed the command a mocked issue payload), the batch framing with comments, and the build of dist/.
# mutate: scripts/jira/src/commands/get.ts:115
# billed-exempt: hermetic Check 25 driver; runs the jira get unit rows with no model call and no network
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}/scripts/jira" || setup_error "no scripts/jira checkout"
[ -e node_modules ] || setup_error "scripts/jira has no node_modules"

echo "1. vitest run src/commands/get.test.ts -t 'get comments'"
out="$(npx vitest run src/commands/get.test.ts -t 'get comments' 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E 'Tests |FAIL' | head -n 8
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "a get-comments row failed"
printf '%s\n' "$out" | grep -qE 'Tests +10 passed' || fail "the ten get-comments rows did not all run and pass"

echo "EVIDENCE-CLAIM holds"
