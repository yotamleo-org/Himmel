#!/usr/bin/env bash
# evidence: the nightly test history is written when GitHub answers 502 to a page of 100 jobs, and a run it still cannot fetch leaves a saved table that says so, with exit 4.
# not-shown: GitHub itself, stood in for by a gh stub; the call cap, the rate limit and the workflow steps.
# verify: fix
# mutate: scripts/measurements/standing-table.py::per_page=50&filter=all
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/scripts/measurements/standing-table.py"
w=$(mktemp -d "${TMPDIR:-.}/history.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/repo" || fail "cannot make folders"
git init -q "$w/repo" || fail "git init"

cat > "$w/bin/gh" <<'SH'
#!/usr/bin/env bash
ep="${*: -1}"
case "$ep" in
  */runs\?*event=pull_request*)
    r='"run_attempt":1,"head_branch":"b","status":"completed","conclusion":"failure","updated_at":"2026-12-01T11:00:00Z","event":"pull_request"'
    printf '{"total_count":2,"workflow_runs":[{"id":11,"head_sha":"A","pull_requests":[{"number":1}],"created_at":"2026-12-01T10:00:00Z",%s},{"id":12,"head_sha":"B","pull_requests":[{"number":2}],"created_at":"2026-12-01T10:30:00Z",%s}]}' "$r" "$r" ;;
  */runs\?*) printf '{"total_count":0,"workflow_runs":[]}' ;;
  */jobs\?*)
    size=${ep#*per_page=}; size=${size%%&*}
    if [ "$size" -gt 50 ] || { [ -e "$BROKEN" ] && [[ $ep == */runs/12/* ]]; }; then
      echo 'gh: Server Error (HTTP 502)' >&2
      exit 1
    fi
    printf '{"total_count":1,"jobs":[{"id":7,"name":"shell-unit-shard (ubuntu-latest, 1)","conclusion":"failure","run_attempt":1}]}' ;;
  */logs) printf 'Failed suites:\n  scripts/x/test-a.sh (rc=1)\n' ;;
  */files*) printf '[]' ;;
  *) printf '{"merged":false}' ;;
esac
SH
chmod +x "$w/bin/gh"

collect() {
    PATH="$w/bin:$PATH" BROKEN="$w/broken" STANDING_TABLE_RETRY_WAIT=0 \
        python3 "$tool" collect --state "$1" --since 2026-12-01 --until 2026-12-01 --repo-dir "$w/repo" --repo o/r > "$w/out" 2>&1
}

echo "1. every page of 100 jobs is answered 502"
collect "$w/whole"; rc=$?
echo "   exit $rc"
[ "$rc" = 0 ] || fail "nothing was collected"

echo "2. one run stays unanswered"
: > "$w/broken"
collect "$w/part"; rc=$?
echo "   exit $rc"
[ "$rc" = 4 ] || fail "a partial night did not exit 4"
python3 "$tool" table --state "$w/part" --repo-dir "$w/repo" --out "$w/table" > /dev/null 2>&1 || fail "no table from a partial night"
head -n 1 "$w/table" | grep -o 'INCOMPLETE: 1 runs' || fail "the table does not say what is missing"

echo "3. the next night reads it"
rm -f "$w/broken"
collect "$w/part"; rc=$?
echo "   exit $rc"
[ "$rc" = 0 ] || fail "the run left over was not collected"
echo "EVIDENCE-CLAIM holds"
