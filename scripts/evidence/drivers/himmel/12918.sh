#!/usr/bin/env bash
# evidence: config-ui tails each session journal by byte offset, restarts cleanly on truncation or a new inode, buffers a half-written line, and never respawns fleet.sh for a T3 WAL tick or an idle server
# not-shown: the live 53% to under 2% CPU reading of bun scripts/config-ui/server.ts --service, which needs the operator's station and real T3 traffic (https://bun.sh/docs/cli/test)
# mutate: scripts/config-ui/agui/fleet.ts::st.offset += r.chunk.length;
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/tests/tail-incremental.test.ts ] || fail "no incremental tail suite at this ref"

echo "1. bun test scripts/config-ui/tests/tail-incremental.test.ts"
out="$(bun test scripts/config-ui/tests/tail-incremental.test.ts 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^\(fail\)|^ *[0-9]+ (pass|fail)$'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the incremental tail suite failed"
clean="$(printf '%s\n' "$out" | grep -E '^ *0 fail$')"
[ -n "$clean" ] || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
exit 0
