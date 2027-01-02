#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2153,SC2154  # A && B || C is intentional in check()/contains(); run, check, SHA ... come from testlib-ready-check.sh
# test-ready-check-short.sh: what the merge check still refuses, and what it no longer asks for.
# Promise: a green pull request passes with a user summary and one proof; red, pending, moved, conflicting, unresolved, unruled, unplanned or unjudged ones are refused.
# Platform guard: POSIX bash 3.2+.
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

PLAIN='## Summary\nthing\n'
SILENT='[{"id":"PRRT_1","isResolved":true,"resolvedBy":{"login":"dev"},"path":"src/a.sh","line":10,"originalLine":10,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]},"lastComments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]'
FINDING='{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"feat/'"$kpl"'-100-thing","head":"'"$SHA"'","model":"codex","finding_id":"codex-1","severity":"crit","verdict":"","artifact":"diff","perspective":"off"}'
fresh() { reset_stubs; STUB_BODY=$PLAIN; STUB_COMMITS='[{"messageHeadline":"add thing","messageBody":""}]'; RUN_FLAGS="--observe"; }
look() { rc=0; out="$(run 2>&1)" || rc=$?; }
passes() { look; check "$1: passes" "$rc|$(printf '%s\n' "$out" | grep '^\[FAIL\]')" "0|"; }
refused() { look; check "$1: refused by item $2 alone" "$rc|$(printf '%s\n' "$out" | grep -oE '^\[FAIL\] [0-9]+[a-z]?' | sort -u | paste -sd ' ' -)" "1|[FAIL] $2"; }

fresh; passes "a green change without a coverage list, trailers or commit numbers"
contains "...and the readings are named" "$out" "NOTE 4. recorded for this head: codex"
fresh; seed_ledger_missing; passes "a green change nobody read"
contains "...and the chief sees it" "$out" "NOTE 4. no reading recorded for this head"
fresh; RUN_FLAGS="--contract no"; passes "a partly done ticket without a word on the rest"
contains "...and the chief sees it" "$out" "NOTE 17. $KP-100 stays open"

fresh; STUB_ROLLUP='[{"name":"build","status":"COMPLETED","conclusion":"FAILURE"}]'; refused "a red test on GitHub" 2
fresh; STUB_ROLLUP='[{"name":"build","status":"IN_PROGRESS","conclusion":null}]'; refused "a test still running on GitHub" 2
fresh; STUB_ROLLUP='[]'; refused "no result on GitHub" 2
test_proof() { printf '{"name":"test-proof","workflowName":"Test proof","status":"%s","conclusion":%s}' "$1" "$2"; }
GREEN='{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"}'
for state in COMPLETED:FAILURE COMPLETED:CANCELLED IN_PROGRESS: QUEUED:; do
    fresh; STUB_MSS=UNSTABLE; STUB_ROLLUP="[$GREEN,$(test_proof "${state%:*}" "\"${state#*:}\"")]"; passes "test-proof alone at $state"
done
fresh; STUB_MSS=UNSTABLE; STUB_ROLLUP="[$GREEN,$(test_proof COMPLETED '"FAILURE"'),{\"name\":\"lint\",\"status\":\"COMPLETED\",\"conclusion\":\"FAILURE\"}]"; look
check "test-proof and another red test: refused" "$rc" 1; contains "...by item 2, which names the other one" "$out" "[FAIL] 2. statusCheckRollup: not-green — lint=COMPLETED/FAILURE"
fresh; STUB_ROLLUP="[$GREEN,$(test_proof COMPLETED '"FAILURE"' | sed 's/"test-proof"/"test-proof-2"/')]"; refused "a red test whose name only begins with test-proof" 2
fresh; STUB_ROLLUP="[$(test_proof COMPLETED '"SUCCESS"')]"; refused "no result but test-proof's" 2
check "merging counts every check but test-proof" "$(. "$HERE/../../lib/non-gating-contexts.sh"; printf '%s\n' $'fail\ttest-proof' $'pending\ttest-proof' $'fail\ttest-proof-2' $'pending\tlint' | ngc_drop_rows | paste -sd ' ' -)" $'fail\ttest-proof-2 pending\tlint'
fresh; STUB_HEAD=0123456789abcdef0123456789abcdef01234567; look
check "another head than the approved one: refused" "$rc" 1
contains "...by item 1" "$out" "[FAIL] 1. head=$STUB_HEAD (want $SHA)"
fresh; STUB_MSS=DIRTY; refused "a change that does not join main cleanly" 1
fresh; STUB_UNRESOLVED=1; refused "an open review thread" 3
fresh; STUB_THREADS_JSON="$SILENT"; refused "a review thread closed without an answer" 3b
fresh; RUN_JIRA_MIRROR="$tmp/nothing"; look; contains "a ticket whose required journeys cannot be read: refused by item 25e" "$out" "[FAIL] 25e. "; unset RUN_JIRA_MIRROR
fresh; printf '%s\n' "$FINDING" >> "$LEDGER"; refused "a critical finding nobody ruled on" 18
fresh; rm -f "$LEDGER"; refused "a review log that is gone" 18
fresh; printf '%s\n' "$FINDING" | jq -c '.station_id = "ffffffffffffffff" | .severity = "minor" | .verdict = "refuted"' >> "$LEDGER"; refused "review rows of another station without its signature" 18
fresh; mkdir "$REPO/.git/cr-station.import.lock"; refused "an import of review rows that is not finished" 18
rmdir "$REPO/.git/cr-station.import.lock"
fresh; STUB_PR_TITLE="chore: no ticket named"; look; contains "a title without a ticket key: refused by item 23" "$out" "[FAIL] 23. "
fresh; STUB_PR_BRANCH="codex/$kpl-100-thing"; refused "a Codex-built change without its judge" 22
fresh; STUB_RED=""; refused "a change of code without a proof" 25
fresh; STUB_RED='\n## Proof\nBefore: the page stayed empty. After: it lists both changes.\n'; passes "before and after under Proof"
fresh; STUB_RED='\n## Proof\nThe update ran to its end without the removed step.\n'; passes "one sentence that names the check that fits"
fresh; STUB_RED='\n## Proof\n<!-- before and after -->\n\n## More\nother text\n'; refused "a Proof part with nothing in it" 25
fresh; STUB_RED='\nGREEN first, then RED\n'; refused "the two words the wrong way round" 25
fresh; STUB_RED=""; STUB_FILES="docs/a.md"; passes "docs alone without a proof"
fresh; STUB_RED=""; STUB_FILES="docs/a.md
AGENTS.md"; refused "a rule text without a proof" 25
fresh; STUB_SUMMARY=""; refused "no user summary" 24
fresh; STUB_FILES="scripts/ci/ci-trust-paths.txt"; passes "a change to the trust list"
contains "...and signing is told that it needs a judge" "$out" "TRUST-PATH: yes"

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "all short merge checks passed"
