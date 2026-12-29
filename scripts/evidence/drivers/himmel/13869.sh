#!/usr/bin/env bash
# evidence: one run of the ready check asks GitHub for the pull request's list of changed files once for its own checks, and the check that needs the list still passes.
# verify: fix
# mutate: scripts/lib/gh-pr-snapshot.sh::files_of "$2" "$3" "$4"
# not-shown: a list that comes back short or a head that moves during the reading, covered by scripts/handover/chief-kit/test-ready-check-i.sh (https://github.com/yotamleo-org/Himmel)
# not-shown: the trust check's own reading of the list, which this change leaves as it was (https://github.com/yotamleo-org/Himmel)
set -u

kit="scripts/handover/chief-kit"
[ -f "$kit/tests/testlib-ready-check.sh" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

bash -c '
. "$(dirname "$0")/tests/testlib-ready-check.sh"
reset_stubs
: > "$GH_LOG"
rc=0; out="$(run)" || rc=$?
reads=$(grep -c "^api --paginate repos/[^ ]*/pulls/77/files " "$GH_LOG")
line=$(printf "%s\n" "$out" | grep -m1 -F "] 5.")
echo "ready check exit $rc"
echo "file-list readings by its own checks: $reads"
echo "check 5: ${line%%]*}]"
[ "$rc" -eq 0 ] && [ "$reads" -eq 1 ] && [[ $line == "[PASS] 5."* ]] || { echo "EVIDENCE-CLAIM fails: exit $rc, readings $reads"; exit 1; }
echo "EVIDENCE-CLAIM holds"
' "$PWD/$kit/evidence-13869"
