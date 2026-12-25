#!/usr/bin/env bash
# evidence: The adopt smoke tests no longer run as one alone-only suite: no scripts/test-adopt*.sh suite matches the parallel-deny list, so plan-shards.sh 32 plans more than the 19 shards the monolith pinned it to, while the suites that bind a fixed port stay alone-only and each split-off suite sources the shared fixture that gives it its own temp root.
# not-shown: a full CI sweep at 32 shards, which needs the workflow bump and the duration rows that land after this change
# mutate: scripts/test-adopt-qmd-jira.sh::. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
deny=scripts/ci/parallel-deny.txt
[ -f "$deny" ] || fail "no parallel-deny list at this ref"
[ -f scripts/ci/plan-shards.sh ] || fail "no plan-shards.sh at this ref"

echo "1. no adopt suite matches a parallel-deny glob"
globs=()
while read -r g _ || [ -n "$g" ]; do
  case "$g" in ''|'#'*) continue ;; esac
  globs+=("$g")
done < "$deny"
n=0
for f in scripts/test-adopt*.sh; do
  [ -f "$f" ] || continue
  n=$((n + 1))
  for g in "${globs[@]}"; do
    # shellcheck disable=SC2254  # the list entries are patterns
    case "/$f" in $g) fail "$f is still denied by: $g" ;; esac
  done
done
echo "   $n adopt suites, none denied"
[ "$n" -ge 5 ] || fail "the adopt suites are not split (only $n at this ref)"

echo "2. the fixed-port suites stay alone-only"
grep -q 'test-serve.sh' "$deny" || fail "the fixed-port docs-site suite left the deny list"

echo "3. each split-off suite sources the shared fixture"
for s in adopted-cmds native-gates qmd-jira user-luna; do
  grep -q '^\. .*lib/adopt-test-fixture\.sh"$' "scripts/test-adopt-$s.sh" 2>/dev/null \
    || fail "scripts/test-adopt-$s.sh does not source the shared fixture"
done
echo "   all four source it"

echo "4. bash scripts/ci/plan-shards.sh 32 ."
out="$(bash scripts/ci/plan-shards.sh 32 . 2>/dev/null)"
total="$(printf '%s\n' "$out" | sed -n 's/^shard_total=//p')"
echo "   the plan has $total shards"
case "$total" in ''|*[!0-9]*) fail "plan-shards.sh printed no shard_total" ;; esac
[ "$total" -gt 19 ] || fail "the plan is still capped at $total shards"

echo "EVIDENCE-CLAIM holds"
