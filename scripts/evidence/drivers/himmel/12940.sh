#!/usr/bin/env bash
# evidence: the Status Page soak feed classifies a soak running, errored, ready-to-flip or promoted from read-only sources, counts the alerts, and degrades when the state database is absent (rows of the bun suite, https://bun.sh/docs/cli/test)
# not-shown: a live himmel-state database and a rendered browser page; the rows read the feed through a stub state CLI and the pure renderer (https://bun.sh/docs/cli/test)
# mutate: scripts/config-ui/soaks.ts::if (errors > 0) return "errored";
# tools: bun
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

want=14
echo "soak feed rows: the soaks suite of the config UI ($want rows)"
[ -f scripts/config-ui/tests/soaks.test.ts ] || fail "the soaks suite is absent"
out="$(bun test scripts/config-ui/tests/soaks.test.ts 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^\(fail\)|^ *[0-9]+ (pass|fail)$'
pass="$(printf '%s\n' "$out" | sed -n 's/^ *\([0-9][0-9]*\) pass$/\1/p' | tail -n 1)"
bad="$(printf '%s\n' "$out" | sed -n 's/^ *\([0-9][0-9]*\) fail$/\1/p' | tail -n 1)"
[ "${pass:-0}" = "$want" ] || fail "$want rows were expected to pass, ${pass:-0} did"
[ "${bad:-1}" = 0 ] || fail "${bad:-?} rows failed"
[ "$rc" -eq 0 ] || fail "bun test exited $rc"
echo "EVIDENCE-CLAIM holds"
exit 0
