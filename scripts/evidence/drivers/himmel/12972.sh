#!/usr/bin/env bash
# evidence: an API account that expires in 9 days with 40 percent unspent is flagged in the credit summary and on the Cost page, a fully spent one is not, and an unreadable credit file reads unknown (https://bun.sh/docs/cli/test)
# not-shown: a live chief tick on the station and a rendered browser page; the rows read fixture files through the module, the route and the pure renderer (https://bun.sh/docs/cli/test)
# mutate: scripts/lib/api-credit-state.mjs:775
# tools: bun, node
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

echo "credit summary rows: the expiry tests of api-credit-state.test.mjs"
out="$(node --test --test-reporter=tap --test-name-pattern='^expiry:' scripts/lib/api-credit-state.test.mjs 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(not ok|# (pass|fail) )'
[ "$rc" -eq 0 ] || fail "the expiry unit rows exited $rc"
grep -qx '# pass 7' <<<"$out" || fail "the seven expiry unit rows did not all pass"

echo "Cost page rows: the cost-credit suite of the config UI"
out="$(bun test scripts/config-ui/tests/cost-credit.test.ts 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^\(fail\)|^ *[0-9]+ (pass|fail)$'
[ "$rc" -eq 0 ] || fail "bun test exited $rc"
grep -qE '^ *2 pass$' <<<"$out" || fail "the two Cost page rows did not both pass"
echo "EVIDENCE-CLAIM holds"
