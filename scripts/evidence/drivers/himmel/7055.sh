#!/usr/bin/env bash
# evidence: the weekly CI escape report credits a catch only when the next push passes the exact failed matrix variant, never when that variant was skipped.
# verify: fix
# mutate: scripts/ci/escape-report.sh::and ($f.failed_jobs | all(. as $x | ($n.passed_jobs | index($x)) != null and ($n.failed_jobs | index($x)) == null));
# not-shown: a live gh and Jira read, only recorded-shape job lists are served (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src=$PWD
[ -f "$src/scripts/ci/escape-report.sh" ] || fail "setup: no escape-report.sh"
F=$(mktemp -d "${TMPDIR:?}/ev7055.XXXXXX") || fail "no scratch" # prim-ok: the driver runs alone and sources nothing
trap 'rm -rf "$F"' EXIT

mkdir -p "$F/bin" "$F/fx"
if ! date -u -d 1970-01-02 +%s >/dev/null 2>&1 && command -v gdate >/dev/null 2>&1; then
    ln -s "$(command -v gdate)" "$F/bin/date"
fi
cat > "$F/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "run list")  cat "$FX/runs.json" ;;
  "run view")  cat "$FX/jobs-$3.json" ;;
  *) echo '[]' ;;
esac
EOF
cat > "$F/bin/jira" <<'EOF'
#!/usr/bin/env bash
cat "$FX/jira.tsv"
EOF
chmod +x "$F/bin/gh" "$F/bin/jira"
: > "$F/fx/jira.tsv"

job() { printf '{"name":"%s","status":"completed","conclusion":"%s","startedAt":"2026-10-20T%s:30Z","completedAt":"2026-10-20T%s:30Z"}' "$1" "$2" "$3" "$4"; }
run() { printf '{"databaseId":%s,"event":"pull_request","status":"completed","conclusion":"%s","createdAt":"2026-10-20T%s:00Z","startedAt":"2026-10-20T%s:05Z","updatedAt":"2026-10-20T%s:20Z","headBranch":"%s","headSha":"%s"}' "$1" "$2" "$3" "$3" "$3" "$4" "$5"; }
{
    echo "["
    run 9501 failure 10:00 feat/m m1; echo ","
    run 9502 success 11:00 feat/m m2
    echo "]"
} > "$F/fx/runs.json"
echo "{\"jobs\":[$(job 'shard (linux, 1)' failure 10:00 10:05),$(job 'shard (linux, 2)' success 10:00 10:05)]}" > "$F/fx/jobs-9501.json"
echo "{\"jobs\":[$(job 'shard (linux, 1)' skipped 11:00 11:00),$(job 'shard (linux, 2)' success 11:00 11:05)]}" > "$F/fx/jobs-9502.json"

echo "== the failed variant shard (linux, 1) is skipped on the next push; only shard (linux, 2) passes"
out="$F/report.md"
FX="$F/fx" PATH="$F/bin:$PATH" ESCAPE_JIRA_CMD="$F/bin/jira" ESCAPE_REPORT_DATE=2026-10-22 \
    bash "$src/scripts/ci/escape-report.sh" --since 2026-10-15 --out "$out" >/dev/null 2>"$F/err" || true
[ -s "$out" ] || fail "no report written: $(head -c 200 "$F/err")"
grep -E '^(Catches|Failed without a fixing next push):' "$out"
! grep -q "^UNAVAILABLE" "$out" || fail "the fixture job lookup failed: $(grep -m1 "^UNAVAILABLE" "$out")"
grep -qxF 'Catches: 0 (of 1 failed PR runs)' "$out" || fail "a skipped matrix variant was credited as fixed"
echo "EVIDENCE-CLAIM holds"
