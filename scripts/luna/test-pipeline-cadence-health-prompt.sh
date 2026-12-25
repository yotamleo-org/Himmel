#!/usr/bin/env bash
# Tests: scripts/luna/pipeline-cadence.sh
# Promise: weekly health cadence prompt omits daily wording on arm --dry-run.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/pipeline-cadence.sh"
TMP="$(mktemp -d "${TMPDIR:?}/pipeline-cadence-health-prompt.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/vault" "$TMP/runners"
FAKE_CRONTAB="$TMP/crontab-fake.sh"
cat >"$FAKE_CRONTAB" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -l) echo "no crontab for fakeuser" >&2; exit 1 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$FAKE_CRONTAB"

out="$(env OSTYPE=linux-gnu PIPELINE_CRONTAB="$FAKE_CRONTAB" PIPELINE_BAT_DIR="$TMP/runners" bash "$SCRIPT" arm --vault "$TMP/vault" --dry-run 2>&1)"
rc=$?
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; PASS=$((PASS + 1)); else echo "FAIL $1: got [$2] want [$3]"; FAIL=$((FAIL + 1)); fi; }

check "arm --dry-run exits 0" "$rc" "0"
health_line="$(grep -F 'obsidian-triage:vault-lint' <<<"$out" | grep -F 'pipeline cadence run' | head -n 1)"
check "health prompt is present in dry-run output" "$([ -n "$health_line" ] && echo yes || echo no)" "yes"
check "health prompt does not say daily for weekly job" "$(grep -cF 'scheduled daily pipeline cadence' <<<"$health_line")" "0"
check "synth prompt still says daily (control)" "$(grep -F '/synthesize-clips' <<<"$out" | grep -cF 'scheduled daily pipeline cadence')" "1"

echo "test-pipeline-cadence-health-prompt: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
