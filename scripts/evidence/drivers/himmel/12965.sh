#!/usr/bin/env bash
# evidence: The cgroup sampler row now records psi.cpu, per-interval PSI total deltas, the largest Btrfs last and max commit time across filesystems, and the tick lateness, each degrading to null when its source is missing.
# not-shown: a live Btrfs filesystem under a real Snapper deletion and a real 60 s timer on the station (https://bun.sh/docs/cli/test)
# mutate: scripts/station-ops/cgroup-sampler.ts::out = { last_commit_ms: Math.max(out?.last_commit_ms ?? 0, Number(kv.last_commit_ms)), max_commit_ms: Math.max(out?.max_commit_ms ?? 0, Number(kv.max_commit_ms)) };
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null 2>&1 || fail "bun is not on PATH"
[ -f scripts/config-ui/tests/cgroup-sampler.test.ts ] || fail "no sampler suite at this ref"

echo "1. bun test scripts/config-ui/tests/cgroup-sampler.test.ts -t 'psi.cpu|PSI total|btrfs|advanceDeadline|lag_ms'"
out="$(bun test scripts/config-ui/tests/cgroup-sampler.test.ts -t 'psi.cpu|PSI total|btrfs|advanceDeadline|lag_ms' 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^ *[0-9]+ (pass|fail)$'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the sampler suite failed"
pass_n="$(grep -E '^ *[0-9]+ pass$' <<<"$out" | grep -Eo '[0-9]+' | head -1)"
[ "${pass_n:-0}" -ge 5 ] || fail "fewer than the five new telemetry tests ran"
echo "EVIDENCE-CLAIM holds"
