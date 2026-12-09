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

WORK="$(mktemp -d "${TMPDIR:-.}/test-prefilter-rerank.XXXXXX")" || exit 1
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
assert rows["codex-4"]["shadow_action"] == "shadow_suppress_reraise", rows["codex-4"]["shadow_action"]
assert rows["codex-5"]["shadow_action"] == "keep_sug"
PY
then
    ok "crit, imp, and escape-class findings are never suppressed while noisy sug is shadow-flagged"
else
    fail "crit, imp, and escape-class findings protection invariant failed"
fi

if python3 - "$WORK/scored_out.jsonl" "$WORK/noop_out.jsonl" <<'PY'
import json, sys
for path in sys.argv[1:]:
    rows = [json.loads(ln) for ln in open(path, encoding="utf-8") if ln.strip()]
    assert rows and all("shadow_scope_creep" in r and r["shadow_scope_creep"] is None for r in rows), path
PY
then
    ok "every row has shadow_scope_creep, null when scope_creep.json is absent"
else
    fail "every row has shadow_scope_creep, null when scope_creep.json is absent"
fi

SC_MODEL_DIR="$WORK/scope-model"
mkdir -p "$SC_MODEL_DIR"
cp "$STUB_MODEL_DIR/stub_weights.json" "$SC_MODEL_DIR/stub_weights.json"
cat > "$SC_MODEL_DIR/scope_creep.json" <<'EOF'
{"bias": 0.0, "positive_terms": ["style preference"], "negative_terms": []}
EOF
rc=0
HIMMEL_CR_PREFILTER_DIR="$SC_MODEL_DIR" python3 "$SCORER" --backend stub \
    --input-jsonl "$WORK/findings.jsonl" --output-jsonl "$WORK/sc_out.jsonl" > /dev/null 2>&1 || rc=$?
if [ "$rc" -eq 0 ] && python3 - "$WORK/sc_out.jsonl" <<'PY'
import json, sys
rows = {r["finding_id"]: r for r in (json.loads(ln) for ln in open(sys.argv[1], encoding="utf-8") if ln.strip())}
assert all(isinstance(r["shadow_scope_creep"], float) for r in rows.values())
assert rows["codex-4"]["shadow_scope_creep"] > rows["codex-5"]["shadow_scope_creep"]
PY
then
    ok "shadow_scope_creep is the head score when scope_creep.json exists"
else
    fail "shadow_scope_creep is the head score when scope_creep.json exists (rc=$rc)"
fi

HIMMEL_CR_PREFILTER_DIR="$STUB_MODEL_DIR" python3 "$SCORER" --backend stub \
    --input-jsonl "$WORK/findings.jsonl" --output-jsonl "$WORK/nohead_out.jsonl" > /dev/null 2>&1
if python3 - "$WORK/nohead_out.jsonl" "$WORK/sc_out.jsonl" <<'PY'
import json, sys
def load(p):
    return [json.loads(ln) for ln in open(p, encoding="utf-8") if ln.strip()]
base, with_head = load(sys.argv[1]), load(sys.argv[2])
assert len(base) == len(with_head) == 5, (len(base), len(with_head))
for a, b in zip(base, with_head):
    for k in ("shadow_action", "confidence_score", "severity", "protected_reason"):
        assert a[k] == b[k], (k, a[k], b[k])
assert all(r["shadow_action"] == "keep_blocking" for r in with_head if r["severity"] in ("crit", "imp"))
PY
then
    ok "scope_creep head leaves shadow_action and crit/imp keep_blocking unchanged"
else
    fail "scope_creep head leaves shadow_action and crit/imp keep_blocking unchanged"
fi

BAD_MODEL_DIR="$WORK/bad-scope-model"
mkdir -p "$BAD_MODEL_DIR"
cp "$STUB_MODEL_DIR/stub_weights.json" "$BAD_MODEL_DIR/stub_weights.json"
for bad_body in '{not json' '[1]' '{"positive_terms": [7]}'; do
    printf '%s' "$bad_body" > "$BAD_MODEL_DIR/scope_creep.json"
    rc=0
    HIMMEL_CR_PREFILTER_DIR="$BAD_MODEL_DIR" python3 "$SCORER" --backend stub \
        --input-jsonl "$WORK/findings.jsonl" --output-jsonl "$WORK/bad_out.jsonl" > /dev/null 2>&1 || rc=$?
    if [ "$rc" -eq 0 ] && python3 - "$WORK/bad_out.jsonl" <<'PY'
import json, sys
rows = [json.loads(ln) for ln in open(sys.argv[1], encoding="utf-8") if ln.strip()]
assert len(rows) == 5 and all(r["shadow_scope_creep"] is None for r in rows)
PY
    then
        ok "scope_creep.json '$bad_body' leaves shadow_scope_creep null and the run intact"
    else
        fail "scope_creep.json '$bad_body' leaves shadow_scope_creep null and the run intact (rc=$rc)"
    fi
done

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

UNCAL_MODEL_DIR="$WORK/stub-uncalibrated"
mkdir -p "$UNCAL_MODEL_DIR"
cat > "$UNCAL_MODEL_DIR/stub_weights.json" <<'EOF'
{
  "backend": "linear_stub",
  "positive_terms": ["unquoted", "spaces"],
  "negative_terms": ["style preference"]
}
EOF

rc=0
HIMMEL_CR_PREFILTER_DIR="$UNCAL_MODEL_DIR" python3 "$SCORER" \
    --backend stub \
    --input-jsonl "$WORK/findings.jsonl" \
    --output-jsonl "$WORK/uncal_out.jsonl" > "$WORK/uncal_summary.json" 2> "$WORK/uncal.err" || rc=$?

if [ "$rc" -eq 0 ] && python3 - "$WORK/uncal_out.jsonl" "$WORK/uncal_summary.json" "$WORK/scored_out.jsonl" "$WORK/scored_summary.json" "$WORK/noop_out.jsonl" <<'PY'
import json, sys
def load(path):
    return [json.loads(ln) for ln in open(path, encoding="utf-8") if ln.strip()]
uncal, scored, noop = load(sys.argv[1]), load(sys.argv[3]), load(sys.argv[5])
assert len(uncal) == len(scored) == len(noop) == 5
assert all(r["calibration_status"] == "uncalibrated" for r in uncal)
assert json.load(open(sys.argv[2]))["calibration_status"] == "uncalibrated"
assert all(r["calibration_status"] == "calibrated" for r in scored)
assert json.load(open(sys.argv[4]))["calibration_status"] == "calibrated"
assert all(r["calibration_status"] == "not_scored" for r in noop)
PY
then
    ok "missing calibration is reported as an explicit uncalibrated status"
else
    fail "missing calibration is reported as an explicit uncalibrated status (rc=$rc)"
fi

if python3 - "$SCORER" "$WORK" <<'PY'
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("prefilter_rerank", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
bare = os.path.join(sys.argv[2], "no-calibration")
os.makedirs(bare)
cal, status = mod.load_calibration(bare)
assert status == "uncalibrated" and cal == {}
done = os.path.join(sys.argv[2], "with-calibration")
os.makedirs(done)
with open(os.path.join(done, "calibration.json"), "w", encoding="utf-8") as fh:
    json.dump({"model_id": "m", "threshold": 0.5}, fh)
cal, status = mod.load_calibration(done)
assert status == "calibrated" and cal["threshold"] == 0.5
PY
then
    ok "onnx calibration loader distinguishes a missing calibration.json"
else
    fail "onnx calibration loader distinguishes a missing calibration.json"
fi

cat > "$WORK/severity.jsonl" <<'EOF'
{"finding_id":"sev-1","severity":"blocker","file_path":"scripts/tools/fmt.sh","line":5,"claim_text":"Consider renaming helper variable tmp_count to line_total for style preference.","diff_hunk":"+tmp_count=0"}
{"finding_id":"sev-2","file_path":"scripts/tools/fmt.sh","line":5,"claim_text":"Consider renaming helper variable tmp_count to line_total for style preference.","diff_hunk":"+tmp_count=0"}
{"finding_id":"sev-3","severity":"SUG","file_path":"scripts/tools/fmt.sh","line":5,"claim_text":"Consider renaming helper variable tmp_count to line_total for style preference.","diff_hunk":"+tmp_count=0"}
EOF

rc=0
HIMMEL_CR_PREFILTER_DIR="$STUB_MODEL_DIR" python3 "$SCORER" \
    --backend stub \
    --input-jsonl "$WORK/severity.jsonl" \
    --output-jsonl "$WORK/severity_out.jsonl" > "$WORK/severity_summary.json" 2> "$WORK/severity.err" || rc=$?

head -n 1 "$WORK/severity.jsonl" > "$WORK/unknown_only.jsonl"
HIMMEL_CR_PREFILTER_DIR="$STUB_MODEL_DIR" python3 "$SCORER" \
    --backend stub \
    --input-jsonl "$WORK/unknown_only.jsonl" \
    --output-jsonl "$WORK/unknown_only_out.jsonl" > "$WORK/unknown_only_summary.json" 2> "$WORK/unknown_only.err" || rc=$?

if [ "$rc" -eq 0 ] && python3 -c 'import json, sys; assert json.load(open(sys.argv[1]))["calibration_status"] == "not_scored"; rows = [json.loads(ln) for ln in open(sys.argv[2], encoding="utf-8") if ln.strip()]; assert [r["finding_id"] for r in rows] == ["sev-1"]' "$WORK/unknown_only_summary.json" "$WORK/unknown_only_out.jsonl" && python3 - "$WORK/severity_out.jsonl" <<'PY'
import json, sys
rows = {r["finding_id"]: r for r in (json.loads(ln) for ln in open(sys.argv[1], encoding="utf-8") if ln.strip())}
assert rows["sev-1"]["shadow_action"] == "keep_unscored" and rows["sev-1"]["severity"] == "blocker"
assert rows["sev-1"]["confidence_score"] is None and rows["sev-1"]["protected_reason"] == "unknown_severity"
assert rows["sev-1"]["calibration_status"] == "not_scored" and rows["sev-3"]["calibration_status"] == "calibrated"
assert rows["sev-2"]["shadow_action"] == "keep_unscored" and rows["sev-2"]["confidence_score"] is None
assert rows["sev-3"]["shadow_action"] == "shadow_demote_sug" and rows["sev-3"]["severity"] == "sug"
PY
then
    ok "unknown or missing severity stays unscored while a known sug is still annotated"
else
    fail "unknown or missing severity stays unscored while a known sug is still annotated (rc=$rc)"
fi

if python3 - "$SCORER" <<'PY'
import importlib.util, socket, sys
spec = importlib.util.spec_from_file_location("prefilter_rerank", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
doc = mod.block_outbound_network.__doc__
assert "create_connection" in doc and "not a sandbox" in doc
original = socket.create_connection
try:
    mod.block_outbound_network()
    try:
        socket.create_connection(("127.0.0.1", 9))
    except OSError as exc:
        assert "forbidden" in str(exc)
    else:
        raise AssertionError("create_connection was not blocked")
finally:
    socket.create_connection = original
PY
then
    ok "network guard states its real scope and blocks socket.create_connection"
else
    fail "network guard states its real scope and blocks socket.create_connection"
fi

PAD_DIR="$WORK/pad-model"
mkdir -p "$PAD_DIR"
printf '%s\n' '{"padding": {"strategy": {"Fixed": 8000}}, "truncation": null}' > "$PAD_DIR/tokenizer.json"
printf '%s\n' '{"model_id": "stub", "max_length": 768, "threshold": 0.35}' > "$PAD_DIR/calibration.json"
if python3 - "$SCORER" "$PAD_DIR" <<'PY'
import importlib.util, json, os, sys, types

scorer, model_dir = sys.argv[1], sys.argv[2]
runs = []


class Arr:
    def __init__(self, rows):
        self.rows = rows
        self.shape = (len(rows), len(rows[0]) if rows else 0)


np_stub = types.ModuleType("numpy")
np_stub.int64 = "int64"
np_stub.float64 = "float64"
np_stub.array = lambda rows, dtype=None: Arr(rows)
np_stub.zeros_like = lambda a: Arr([[0] * len(a.rows[0])])


class Flat:
    size = 1

    def reshape(self, _n):
        return self

    def __getitem__(self, _i):
        return 0.0


np_stub.asarray = lambda x, dtype=None: Flat()

ort_stub = types.ModuleType("onnxruntime")


class SessionOptions:
    pass


class GraphOptimizationLevel:
    ORT_ENABLE_ALL = 99


class InferenceSession:
    def __init__(self, *_a, **_k):
        pass

    def get_inputs(self):
        return [types.SimpleNamespace(name="input_ids"), types.SimpleNamespace(name="attention_mask")]

    def run(self, _outputs, feed):
        runs.append({k: v.shape for k, v in feed.items()})
        return [object()]


ort_stub.SessionOptions = SessionOptions
ort_stub.GraphOptimizationLevel = GraphOptimizationLevel
ort_stub.InferenceSession = InferenceSession

state = {"misbehave": False, "no_padding_calls": 0}


class Encoding:
    def __init__(self, n_real, n_total):
        self.ids = [7] * n_total
        self.attention_mask = [1] * n_real + [0] * (n_total - n_real)


class Tokenizer:
    @classmethod
    def from_file(cls, path):
        tok = cls()
        with open(path, encoding="utf-8") as fh:
            strategy = (json.load(fh).get("padding") or {}).get("strategy") or {}
        tok.pad_to = strategy.get("Fixed")
        tok.max_length = None
        return tok

    def no_padding(self):
        state["no_padding_calls"] += 1
        self.pad_to = None

    def enable_truncation(self, max_length):
        self.max_length = max_length

    def encode(self, q, d):
        raw = 1000
        if state["misbehave"]:
            return Encoding(self.max_length + 1, self.max_length + 1)
        n = min(raw, self.max_length) if self.max_length else raw
        return Encoding(n, self.pad_to or n)


tok_stub = types.ModuleType("tokenizers")
tok_stub.Tokenizer = Tokenizer
sys.modules.update({"numpy": np_stub, "onnxruntime": ort_stub, "tokenizers": tok_stub})

spec = importlib.util.spec_from_file_location("prefilter_rerank", scorer)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

row = {"file_path": "a.sh", "line": 1, "claim_text": "x", "diff_hunk": "+y"}

backend = mod.OnnxCrossEncoderBackend(model_dir)
backend.score_one(row)
assert len(runs) == 1, runs
for name, shape in runs[0].items():
    assert shape[1] <= 768, f"{name} reached ONNX padded to {shape[1]} tokens (max_length 768)"
assert state["no_padding_calls"] == 1, "no_padding() was not called on the loaded tokenizer"

state["misbehave"] = True
runs.clear()
try:
    backend.score_one(row)
except RuntimeError as exc:
    assert "max_length" in str(exc), exc
else:
    raise AssertionError("oversized encoding did not raise RuntimeError")
assert runs == [], "InferenceSession.run was invoked for an oversized encoding"

with open(os.path.join(model_dir, "calibration.json"), "w", encoding="utf-8") as fh:
    fh.write('{"max_length": 0}')
try:
    mod.OnnxCrossEncoderBackend(model_dir)
except (RuntimeError, ValueError) as exc:
    assert "max_length" in str(exc), exc
else:
    raise AssertionError("max_length 0 was accepted")
PY
then
    ok "fixed-padding tokenizer.json is unpadded before ONNX and oversized encodings fail closed"
else
    fail "fixed-padding tokenizer.json is unpadded before ONNX and oversized encodings fail closed"
fi

if (cd "$REPO_ROOT" && python3 -m unittest scripts/colab/test-colab-mcp-stdio.py >/dev/null 2>&1); then
    ok "companion suite scripts/colab/test-colab-mcp-stdio.py passes"
else
    fail "companion suite scripts/colab/test-colab-mcp-stdio.py failed"
fi

if (cd "$REPO_ROOT" && python3 -I scripts/cr/test-export-cr-training-data.py >/dev/null 2>&1); then
    ok "companion suite scripts/cr/test-export-cr-training-data.py passes"
else
    fail "companion suite scripts/cr/test-export-cr-training-data.py failed"
fi

printf 'summary: %d passed, %d failed\n' "$pass_cnt" "$fail_cnt"
[ "$fail_cnt" -eq 0 ]
