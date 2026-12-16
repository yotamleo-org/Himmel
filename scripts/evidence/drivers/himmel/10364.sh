#!/usr/bin/env bash
# evidence: a capped review round proves only what its ledger records: a round above the cap needs its opening row, a seal row belongs to its epoch, a repeated finding id is refused, a CRLF plan is read as its LF twin, a symlinked ledger is refused, and a reset keeps open operator-critical findings (rows of the bun suite, https://bun.sh/docs/cli/test)
# not-shown: a live signing run against the operator's real ledgers; the rows build their ledgers in a scratch specs tree (https://bun.sh/docs/cli/test)
# mutate: scripts/telegram/chief-route.ts:1155
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

want=17
echo "capped-signing rows: the S1h group of the chief-route suite ($want rows)"
out="$(bun test scripts/telegram/chief-route.test.ts -t 'S1h-' 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^\(fail\)|^ *[0-9]+ (pass|fail)$'
pass="$(printf '%s\n' "$out" | sed -n 's/^ *\([0-9][0-9]*\) pass$/\1/p' | tail -n 1)"
bad="$(printf '%s\n' "$out" | sed -n 's/^ *\([0-9][0-9]*\) fail$/\1/p' | tail -n 1)"
[ "${pass:-0}" = "$want" ] || fail "$want rows were expected to pass, ${pass:-0} did"
[ "${bad:-1}" = 0 ] || fail "${bad:-?} rows failed"
[ "$rc" -eq 0 ] || fail "bun test exited $rc"
echo "EVIDENCE-CLAIM holds"
exit 0
