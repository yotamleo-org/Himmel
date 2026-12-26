#!/usr/bin/env bash
# evidence: ci-minutes.sh write distinguishes refreshed runs from newly appended runs in its summary line
# verify: fix
# mutate: scripts/usage/ci-minutes.sh::refreshed=$((refreshed + 1))
# not-shown: live GitHub Actions billing API (https://docs.github.com/en/rest/actions/workflow-runs); gh is a local stub returning attempt 2 for an already stored run
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut="$PWD/scripts/usage/ci-minutes.sh"
[ -f "$sut" ] || fail "ci-minutes.sh missing"

w=$(mktemp -d "${TMPDIR:?}/ev-9400.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/store" || fail "no store"
printf '{"schema":1,"repo":"o/r","run_id":8001,"workflow":"CI","created_at":"2026-11-01T10:00:00Z","run_attempt":1,"wall_min":4,"billed_min":7}\n' > "$w/store/ci-minutes.jsonl"

cat > "$w/gh" <<'FAKE'
#!/bin/sh
case "$2" in
  repos/o/r/actions/runs/*/timing)
    printf '{"billable":{"UBUNTU":{"total_ms":900000}}}\n' ;;
  repos/o/r/actions/runs\?*)
    printf '{"total_count":1,"workflow_runs":[{"id":8001,"name":"CI","run_attempt":2,"created_at":"2026-11-01T10:00:00Z","run_started_at":"2026-11-01T11:00:00Z","updated_at":"2026-11-01T11:06:00Z"}]}\n' ;;
  *) exit 2 ;;
esac
FAKE
chmod +x "$w/gh"

out=$(bash "$sut" write --repo o/r --days 7 --until 2026-11-05T12:00:00Z --store "$w/store" --gh "$w/gh" 2>&1); rc=$?
out=${out//"$w"/scratch}
[ "$rc" -eq 0 ] || fail "ci-minutes.sh write failed: $out"
echo "$out"
grep -qF 'appended 0 run(s), refreshed 1 run(s)' <<< "$out" || fail "summary did not distinguish refreshed from appended: $out"
echo "EVIDENCE-CLAIM holds"
