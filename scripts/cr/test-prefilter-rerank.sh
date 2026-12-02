#!/usr/bin/env bash
# Test suite for scripts/cr/prefilter-rerank.py and companion Python unit suites.
# Exercises fresh-clone graceful no-op fallback, post-critic shadow-mode confidence
# annotation, hard protection of crit/imp/escape-class findings, panel-markdown
# parsing, re-raise suppression on suggestions, and companion unit suites.
# Usage: bash scripts/cr/test-prefilter-rerank.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SCORER="$SCRIPT_DIR/prefilter-rerank.py"

source "$SCRIPT_DIR/../lib/himmel-tmp.sh"
WORK="$(himmel_tmp_mkdir test-prefilter-rerank)" || exit 1
trap 'rm -rf "$WORK"' EXIT

pass_cnt=0
fail_cnt=0

ok() {
    pass_cnt=$((pass_cnt + 1))
    printf 'ok - %s\n' "$1"
}

fail() {
    fail_cnt=$((fail_cnt + 1))
    printf 'not ok - %s\n' "$1" >&2
}

if [ ! -x "$SCORER" ]; then
    fail "prefilter-rerank.py exists and is executable"
else
    ok "prefilter-rerank.py exists and is executable"
fi

cat > "$WORK/findings.jsonl" <<'EOF'
{"finding_id":"codex-1","severity":"crit","file_path":"scripts/hooks/guard.sh","line":12,"claim_text":"Guard fails open when policy JSON is unreadable.","diff_hunk":"+verdict=$(jq -r .allow policy.json)"}
{"finding_id":"codex-2","severity":"imp","file_path":"scripts/hooks/guard.sh","line":18,"claim_text":"Exit code of subshell is ignored before allow return.","diff_hunk":"+check_host || true"}
{"finding_id":"codex-3","severity":"sug","escape_class":"class-fail-open","file_path":"scripts/hooks/guard.sh","line":22,"claim_text":"Escape-tagged suggestion must remain protected.","diff_hunk":"+allow_default=0"}
{"finding_id":"codex-4","severity":"sug","file_path":"scripts/tools/fmt.sh","line":5,"claim_text":"Consider renaming helper variable tmp_count to line_total for style preference.","diff_hunk":"+tmp_count=0"}
{"finding_id":"codex-5","severity":"sug","file_path":"scripts/tools/fmt.sh","line":9,"claim_text":"Unquoted path expansion breaks filenames with spaces when invoking wc.","diff_hunk":"+wc -l $target_file"}
EOF

EMPTY_MODEL_DIR="$WORK/missing-model-dir"
rc=0
HIMMEL_CR_PREFILTER_DIR="$EMPTY_MODEL_DIR" python3 "$SCORER" --input-jsonl "$WORK/findings.jsonl" --output-jsonl "$WORK/noop_out.jsonl" > "$WORK/noop_summary.json" 2> "$WORK/noop.err" || rc=$?
if [ "$rc" -eq 0 ] && [ -s "$WORK/noop_out.jsonl" ]; then
    ok "graceful no-op exit 0 when local weights are absent"
else
    fail "graceful no-op exit 0 when local weights are absent (rc=$rc)"
fi

if python3 - "$WORK/noop_out.jsonl" <<'PY'
import json, sys
rows = [json.loads(ln) for ln in open(sys.argv[1], encoding="utf-8") if ln.strip()]
assert len(rows) == 5, f"expected 5 rows, got {len(rows)}"
assert all(r["backend_status"] == "noop_missing_weights" for r in rows)
assert all(r["shadow_action"] in ("keep_blocking", "keep_protected", "keep_unscored") for r in rows)
PY
then
    ok "no-op fallback preserves all 5 findings without dropping any"
else
    fail "no-op fallback preserves all 5 findings without dropping any"
fi

STUB_MODEL_DIR="$WORK/stub-model"
mkdir -p "$STUB_MODEL_DIR"
cat > "$STUB_MODEL_DIR/stub_weights.json" <<'EOF'
{
  "backend": "linear_stub",
  "threshold": 0.45,
  "bias": 0.0,
  "positive_terms": ["unquoted", "spaces", "fails open", "subshell"],
  "negative_terms": ["style preference", "renaming helper", "nitpick"]
}
EOF

rc=0
HIMMEL_CR_PREFILTER_DIR="$STUB_MODEL_DIR" python3 "$SCORER" \
    --backend stub \
    --input-jsonl "$WORK/findings.jsonl" \
    --prior-disproved-claim "scripts/tools/fmt.sh|Consider renaming helper variable tmp_count to line_total for style preference." \
    --output-jsonl "$WORK/scored_out.jsonl" > "$WORK/scored_summary.json" 2> "$WORK/scored.err" || rc=$?

if [ "$rc" -eq 0 ] && [ -s "$WORK/scored_out.jsonl" ]; then
    ok "shadow scorer runs offline with deterministic stub backend"
else
    fail "shadow scorer runs offline with deterministic stub backend (rc=$rc)"
fi

if python3 - "$WORK/scored_out.jsonl" <<'PY'
import json, sys
rows = {r["finding_id"]: r for r in (json.loads(ln) for ln in open(sys.argv[1], encoding="utf-8") if ln.strip())}
assert rows["codex-1"]["shadow_action"] == "keep_blocking"
assert rows["codex-2"]["shadow_action"] == "keep_blocking"
assert rows["codex-3"]["shadow_action"] == "keep_protected"
assert rows["codex-4"]["shadow_action"] == "shadow_suppress_reraise"
assert rows["codex-5"]["shadow_action"] == "keep_sug"
PY
then
    ok "crit, imp, and escape-class findings are never suppressed while noisy sug is shadow-flagged"
else
    fail "crit, imp, and escape-class findings protection invariant failed"
fi

printf '%s\n' '{"finding_id":"unknown","severity":"Unexpected","claim_text":"style preference"}' \
  '{"finding_id":"protected","severity":"sug","tags":["ordinary"],"labels":["escape-class"],"claim_text":"style preference"}' > "$WORK/unknown.jsonl"
if python3 "$SCORER" --backend stub --model-dir "$STUB_MODEL_DIR" --input-jsonl "$WORK/unknown.jsonl" --output-jsonl "$WORK/unknown-out.jsonl" >/dev/null &&
    python3 - "$WORK/unknown-out.jsonl" <<'PY'
import json, sys
row, protected = [json.loads(line) for line in open(sys.argv[1])]
assert row["shadow_action"] == "keep_unscored"
assert row["confidence_score"] is None
assert row["severity"] == "unknown" and row["severity_raw"] == "Unexpected"
assert protected["shadow_action"] == "keep_protected"
PY
then
    ok "unknown severity remains unscored"
else
    fail "unknown severity remains unscored"
fi

if python3 "$SCORER" --backend stub --model-dir "$STUB_MODEL_DIR" --input-jsonl "$WORK/unknown-out.jsonl" --output-jsonl "$WORK/unknown-reprocessed.jsonl" >/dev/null &&
    python3 - "$WORK/unknown-reprocessed.jsonl" <<'PY'
import json, sys
row = json.loads(open(sys.argv[1]).readline())
assert row["severity"] == "unknown" and row["severity_raw"] == "Unexpected"
assert row["confidence_score"] is None
PY
then
    ok "reprocessing preserves original unknown severity"
else
    fail "reprocessing preserves original unknown severity"
fi

mkdir "$WORK/uncalibrated"
touch "$WORK/uncalibrated/model_int8.onnx" "$WORK/uncalibrated/tokenizer.json"
if python3 "$SCORER" --model-dir "$WORK/uncalibrated" --input-jsonl "$WORK/findings.jsonl" --output-jsonl "$WORK/uncalibrated-out.jsonl" >/dev/null &&
    python3 - "$WORK/uncalibrated-out.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1])]
assert all(row["backend_status"] == "noop_uncalibrated" for row in rows)
assert all(row["confidence_score"] is None for row in rows)
PY
then
    ok "uncalibrated weights remain unscored"
else
    fail "uncalibrated weights remain unscored"
fi

cat > "$WORK/panel.md" <<'EOF'
# Critic Panel Review (1/1 critics responded)

## Critical Issues (1 found)
- [codex-1]: Missing authentication check allows unauthenticated write. [scripts/hooks/auth.sh:14]

## Important Issues (0 found)

## Suggestions (1 found)
- [codex-2]: Consider renaming helper variable tmp_count for style preference. [scripts/tools/fmt.sh:5]
EOF

rc=0
HIMMEL_CR_PREFILTER_DIR="$STUB_MODEL_DIR" python3 "$SCORER" \
    --backend stub \
    --panel-markdown "$WORK/panel.md" \
    --output-jsonl "$WORK/panel_out.jsonl" > "$WORK/panel_summary.json" 2> "$WORK/panel.err" || rc=$?

if [ "$rc" -eq 0 ] && python3 - "$WORK/panel_out.jsonl" <<'PY'
import json, sys
rows = [json.loads(ln) for ln in open(sys.argv[1], encoding="utf-8") if ln.strip()]
assert len(rows) == 2
assert rows[0]["severity"] == "crit" and rows[0]["shadow_action"] == "keep_blocking"
assert rows[1]["severity"] == "sug" and rows[1]["shadow_action"] == "shadow_demote_sug"
PY
then
    ok "panel-markdown parser extracts findings and applies shadow-only sug annotation"
else
    fail "panel-markdown parser test failed (rc=$rc)"
fi

if (cd "$REPO_ROOT" && python3 -m unittest scripts/colab/test-colab-mcp-stdio.py >/dev/null 2>&1); then
    ok "companion suite scripts/colab/test-colab-mcp-stdio.py passes"
else
    fail "companion suite scripts/colab/test-colab-mcp-stdio.py failed"
fi

if (cd "$REPO_ROOT" && python3 -m unittest scripts/cr/test-export-cr-training-data.py >/dev/null 2>&1); then
    ok "companion suite scripts/cr/test-export-cr-training-data.py passes"
else
    fail "companion suite scripts/cr/test-export-cr-training-data.py failed"
fi

printf 'summary: %d passed, %d failed\n' "$pass_cnt" "$fail_cnt"
[ "$fail_cnt" -eq 0 ]
