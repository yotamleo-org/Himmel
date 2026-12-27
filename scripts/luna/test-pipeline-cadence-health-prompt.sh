#!/usr/bin/env bash
# Tests: scripts/luna/pipeline-cadence.sh
# Promise: weekly health cadence prompt omits daily wording on arm --dry-run.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/pipeline-cadence.sh"
TMP="$(mktemp -d "${TMPDIR:?}/pipeline-cadence-health-prompt.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/home" "$TMP/vault" "$TMP/runners" "$TMP/bin" "$TMP/tmp"
FAKE_CRONTAB="$TMP/crontab-fake.sh"
cat >"$FAKE_CRONTAB" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -l) echo "no crontab for fakeuser" >&2; exit 1 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$FAKE_CRONTAB"

FAKE_CLAUDE="$TMP/bin/claude"
cat >"$FAKE_CLAUDE" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$FAKE_CLAUDE"

out="$(env -u USERPROFILE \
  OSTYPE=linux-gnu \
  HOME="$TMP/home" \
  TMPDIR="$TMP/tmp" \
  HIMMEL_TMP="$TMP/tmp" \
  LUNA_VAULT_PATH="$TMP/vault" \
  PIPELINE_CRONTAB="$FAKE_CRONTAB" \
  PIPELINE_BAT_DIR="$TMP/runners" \
  HIMMEL_PROVENANCE_DIR="$TMP/provenance" \
  HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl" \
  WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json" \
  PATH="$TMP/bin:$PATH" \
  bash "$SCRIPT" arm \
    --vault "$TMP/vault" \
    --harvest-model sonnet \
    --synth-model sonnet \
    --health-model haiku \
    --dry-run 2>&1)"
rc=$?
plain=${out//\\/}
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; PASS=$((PASS + 1)); else echo "FAIL $1: got [$2] want [$3]"; FAIL=$((FAIL + 1)); fi; }

check "arm --dry-run exits 0" "$rc" "0"
health_line="$(printf '%s\n' "$plain" | grep -F 'obsidian-triage:vault-lint' | grep -F 'pipeline cadence run' | head -n 1 || true)"
check "health prompt is present in dry-run output" "$([ -n "$health_line" ] && echo yes || echo no)" "yes"
check "health prompt does not say daily for weekly job" "$(printf '%s\n' "$health_line" | grep -cF 'scheduled daily pipeline cadence' || true)" "0"
check "synth prompt still says daily (control)" "$(printf '%s\n' "$plain" | grep -F '/synthesize-clips' | grep -cF 'scheduled daily pipeline cadence' || true)" "1"

echo "test-pipeline-cadence-health-prompt: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
