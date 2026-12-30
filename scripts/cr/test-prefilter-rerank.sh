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

if python3 - "$SCORER" "$REPO_ROOT/docs/internals/colab-gpu-lane.md" <<'PY'
import importlib.util, socket, sys
spec = importlib.util.spec_from_file_location("prefilter_rerank", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
doc = open(sys.argv[2], encoding="utf-8").read()
assert "socket.create_connection" in doc and "not a sandbox" in doc and "connect_ex" in doc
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

if python3 - "$SCORER" <<'PY'
import importlib.util, socket, sys
spec = importlib.util.spec_from_file_location("prefilter_rerank", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
orig = (socket.create_connection, socket.socket.connect, socket.socket.connect_ex)
try:
    mod.block_outbound_network()
    s = socket.socket()
    for call in (lambda: s.connect(("127.0.0.1", 9)), lambda: s.connect_ex(("127.0.0.1", 9))):
        try:
            call()
        except OSError as exc:
            assert "forbidden" in str(exc)
        else:
            raise AssertionError("socket connect was not blocked")
    s.close()
finally:
    socket.create_connection, socket.socket.connect, socket.socket.connect_ex = orig
PY
then
    ok "network guard also blocks socket.socket.connect and connect_ex"
else
    fail "network guard also blocks socket.socket.connect and connect_ex"
fi

HEAD_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
cat > "$WORK/shadow_in.jsonl" <<'EOF'
{"finding_id":"codex-1","severity":"crit","file_path":"scripts/hooks/guard.sh","line":12,"claim_text":"Guard fails open SECRET_TOKEN_xyz when policy is unreadable.","diff_hunk":"+password=hunter2-SECRET_TOKEN_xyz"}
{"finding_id":"codex-2","severity":"sug","file_path":"scripts/tools/fmt.sh","line":5,"claim_text":"Consider renaming helper for style preference.","diff_hunk":"+tmp_count=0"}
{"finding_id":"codex-3","severity":"sug","file_path":"scripts/tools/fmt.sh","line":9,"claim_text":"Unquoted path breaks filenames with spaces.","diff_hunk":"+wc -l $f"}
{"finding_id":"codex-4","severity":"blocker","file_path":"scripts/tools/fmt.sh","line":9,"claim_text":"Unknown severity word.","diff_hunk":"+x"}
EOF
rc=0
HIMMEL_CR_PREFILTER_DIR="$STUB_MODEL_DIR" python3 "$SCORER" --backend stub \
    --input-jsonl "$WORK/shadow_in.jsonl" --output-jsonl "$WORK/shadow_out.jsonl" \
    --shadow-log "$WORK/state/shadow.jsonl" --pr 4242 --head "$HEAD_A" > /dev/null 2>&1 || rc=$?
if [ "$rc" -eq 0 ] && python3 - "$WORK/state/shadow.jsonl" <<'PY'
import hashlib, json, re, sys
raw = open(sys.argv[1], encoding="utf-8").read()
rows = [json.loads(ln) for ln in raw.splitlines() if ln.strip()]
assert len(rows) == 4, len(rows)
want = {"v", "ts", "host", "source", "kind", "pr", "head", "finding_id", "model_sha256",
        "threshold", "raw_score", "predicted_action", "severity", "calibration_status", "mode",
        "action", "protected_reason", "annotation"}
for r in rows:
    assert set(r) == want, set(r) ^ want
    assert r["source"] == "prefilter-rerank" and r["kind"] == "prefilter-shadow" and r["v"] == 1
    assert str(r["pr"]) == "4242" and r["head"] == "a" * 40
    assert re.fullmatch(r"[0-9a-f]{64}", r["model_sha256"])
for leak in ("SECRET_TOKEN_xyz", "hunter2", "Guard fails", "fmt.sh", "style preference"):
    assert leak not in raw, leak
by = {r["finding_id"]: r for r in rows}
assert by["codex-1"]["severity"] == "crit" and by["codex-1"]["predicted_action"] == "keep"
assert by["codex-2"]["predicted_action"] == "demote" and by["codex-2"]["raw_score"] < by["codex-2"]["threshold"]
assert by["codex-3"]["predicted_action"] == "keep" and by["codex-3"]["calibration_status"] == "calibrated"
assert by["codex-4"]["predicted_action"] == "unscored" and by["codex-4"]["raw_score"] is None
assert by["codex-4"]["severity"] is None
PY
then
    ok "shadow log writes exact content-free rows with raw score and predicted action"
else
    fail "shadow log writes exact content-free rows with raw score and predicted action (rc=$rc)"
fi

HIMMEL_CR_PREFILTER_DIR="$UNCAL_MODEL_DIR" python3 "$SCORER" --backend stub \
    --input-jsonl "$WORK/shadow_in.jsonl" --output-jsonl "$WORK/shadow_uncal_out.jsonl" \
    --shadow-log "$WORK/state/shadow_uncal.jsonl" --pr 4242 --head "$HEAD_A" > /dev/null 2>&1 || fail "uncalibrated shadow run exits 0"
HIMMEL_CR_PREFILTER_DIR="$WORK/missing-model-dir" python3 "$SCORER" \
    --input-jsonl "$WORK/shadow_in.jsonl" --output-jsonl "$WORK/shadow_noop_out.jsonl" \
    --shadow-log "$WORK/state/shadow_noop.jsonl" --head "$HEAD_A" > /dev/null 2>&1 || fail "no-backend shadow run exits 0"
if python3 - "$WORK/state/shadow_uncal.jsonl" "$WORK/state/shadow_noop.jsonl" <<'PY'
import json, sys
def load(p):
    return [json.loads(ln) for ln in open(p, encoding="utf-8") if ln.strip()]
uncal, noop = load(sys.argv[1]), load(sys.argv[2])
assert len(uncal) == 4 and all(r["calibration_status"] == "uncalibrated" for r in uncal)
assert len(noop) == 4 and all(r["calibration_status"] == "uncalibrated" for r in noop)
assert all(r["predicted_action"] == "unscored" and r["raw_score"] is None and r["model_sha256"] is None for r in noop)
PY
then
    ok "shadow log marks rows uncalibrated without calibration and unscored without a backend"
else
    fail "shadow log marks rows uncalibrated without calibration and unscored without a backend"
fi

cat > "$WORK/eval_shadow.jsonl" <<'EOF'
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-tp","predicted_action":"keep","severity":"sug","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-fp","predicted_action":"keep","severity":"sug","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-tn","predicted_action":"demote","severity":"sug","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-tn2","predicted_action":"demote","severity":"sug","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-fn","predicted_action":"demote","severity":"imp","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"c-keep","predicted_action":"keep","severity":"crit","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"c-miss","predicted_action":"demote","severity":"crit","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-def","predicted_action":"keep","severity":"sug","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-open","predicted_action":"keep","severity":"sug","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-unc","predicted_action":"keep","severity":"sug","calibration_status":"uncalibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-uns","predicted_action":"unscored","severity":null,"calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:09Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-tp","predicted_action":"unscored","severity":"sug","calibration_status":"uncalibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","finding_id":"no-head","predicted_action":"keep","severity":"sug","calibration_status":"calibrated"}
{"v":1,"ts":"2026-12-09T00:00:01Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-gone","predicted_action":"keep","severity":"sug","calibration_status":"calibrated"}
EOF
cat > "$WORK/eval_ledger.jsonl" <<'EOF'
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-tp","severity":"sug","verdict":"agreed"}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-fp","severity":"sug","verdict":""}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-tn","severity":"sug","verdict":"disproved"}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-tn2","severity":"sug","verdict":"disproved"}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-fn","severity":"imp","verdict":"fixed"}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"c-keep","severity":"crit","verdict":"fixed"}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"c-miss","severity":"crit","verdict":"agreed"}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-def","severity":"sug","verdict":"deferred"}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-open","severity":"sug","verdict":"unaddressed"}
{"kind":"finding","ts":"2026-12-09T01:00:00Z","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-unc","severity":"sug","verdict":"agreed"}
{"kind":"amend","ts":"2026-12-09T02:00:00Z","target_head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","finding_id":"f-fp","set":{"verdict":"disproved"},"reason":"adjudicated"}
EOF
rc=0
python3 "$SCORER" --eval-shadow "$WORK/eval_shadow.jsonl" --ledger "$WORK/eval_ledger.jsonl" > "$WORK/eval_report.json" 2> "$WORK/eval.err" || rc=$?
if [ "$rc" -eq 0 ] && python3 - "$WORK/eval_report.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
c = r["counts"]
assert (c["tp"], c["fp"], c["fn"], c["tn"]) == (3, 1, 2, 2), c
assert r["precision"] == 0.75 and r["recall"] == 0.6 and r["fp_cut_pct"] == 66.67, r
assert r["critical_defect_recall"] == 0.5 and r["critical_defects_joined"] == 2, r
assert c["excluded_uncalibrated"] == 1 and c["excluded_unscored"] == 1
assert c["unresolved_verdict"] == 1 and c["unmatched_in_ledger"] == 1 and c["joined"] == 8
assert c["excluded_unkeyed"] == 1, c
PY
then
    ok "--eval-shadow joins verdicts (with amends) and reports precision, recall, FP cut and critical recall"
else
    fail "--eval-shadow joins verdicts (with amends) and reports precision, recall, FP cut and critical recall (rc=$rc)"
fi

python3 "$SCORER" --eval-shadow "$WORK/eval_shadow.jsonl" > /dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then
    ok "--eval-shadow without --ledger exits 2"
else
    fail "--eval-shadow without --ledger exits 2 (rc=$rc)"
fi

if python3 - "$SCORER" "$WORK" <<'PY'
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("prefilter_rerank", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
assert mod.is_escape_protected({"tags": ["style"], "labels": ["class-fail-open"]}), "labels ignored when tags is non-empty"
assert mod.is_escape_protected({"tags": [], "labels": ["escape"]})
assert mod.is_escape_protected({"tags": ["escape-hatch"]})
assert not mod.is_escape_protected({"tags": ["style"], "labels": ["nit"]})
work = sys.argv[2]
for name, body, want in (
    ("no-threshold", {"model_id": "m"}, "uncalibrated"),
    ("bad-threshold", {"threshold": "high"}, "uncalibrated"),
    ("good-threshold", {"threshold": 0.4}, "calibrated"),
):
    d = os.path.join(work, "cal-" + name)
    os.makedirs(d)
    with open(os.path.join(d, "calibration.json"), "w", encoding="utf-8") as fh:
        json.dump(body, fh)
    got = mod.load_calibration(d)[1]
    assert got == want, (name, got)
d = os.path.join(work, "cal-stub")
os.makedirs(d)
with open(os.path.join(d, "stub_weights.json"), "w", encoding="utf-8") as fh:
    json.dump({"threshold": 0.4}, fh)
assert mod.StubBackend(d).calibration_status == "calibrated"
assert mod.StubBackend(d, threshold_override=0.9).calibration_status == "uncalibrated"
d = os.path.join(work, "cal-array")
os.makedirs(d)
with open(os.path.join(d, "calibration.json"), "w", encoding="utf-8") as fh:
    fh.write("[]")
assert mod.load_calibration(d) == ({}, "uncalibrated")
d = os.path.join(work, "cal-stub-bool")
os.makedirs(d)
with open(os.path.join(d, "stub_weights.json"), "w", encoding="utf-8") as fh:
    json.dump({"threshold": True}, fh)
assert mod.StubBackend(d).calibration_status == "uncalibrated"
PY
then
    ok "escape protection reads tags and labels; calibration status needs a valid threshold and no override"
else
    fail "escape protection reads tags and labels; calibration status needs a valid threshold and no override"
fi

mkdir -p "$WORK/active-model" "$WORK/active-uncal"
printf '{"threshold": 0.99}\n' > "$WORK/active-model/stub_weights.json"
printf '{}\n' > "$WORK/active-uncal/stub_weights.json"
cat > "$WORK/active-in.md" <<'EOF'
## Critical Issues (1 found)
- [codex-1]: a critical one [f.sh:1]

## Important Issues (1 found)
- [codex-2]: an important one [f.sh:2]

## Suggestions (1 found)
- [codex-3]: a nit [f.sh:3]
EOF
sed 's/a nit \[f.sh:3\]/a nit [prefilter-demoted] [f.sh:3]/' "$WORK/active-in.md" > "$WORK/active-want.md"
active_run() {
    am_dir="$1" am_mode="$2"; shift 2
    cp "$WORK/active-in.md" "$WORK/active.md"; rm -f "$WORK/active-shadow.jsonl"
    am_env=(env "HIMMEL_CR_PREFILTER_MODE=$am_mode")
    [ "$am_mode" != unset ] || am_env=(env -u HIMMEL_CR_PREFILTER_MODE)
    "${am_env[@]}" python3 "$SCORER" --backend stub --model-dir "$am_dir" \
        --panel-markdown "$WORK/active.md" --output-jsonl "$WORK/active-out.jsonl" \
        --shadow-log "$WORK/active-shadow.jsonl" --head abc123 "$@" >/dev/null 2>&1
}
for am_m in active unset; do
    if active_run "$WORK/active-model" "$am_m" --tag-in-place && cmp -s "$WORK/active.md" "$WORK/active-want.md" \
        && [ "$(grep -c '"mode": "active"' "$WORK/active-shadow.jsonl")" = 3 ]; then
        ok "$am_m mode tags the demoted sug only (never crit or imp) and records mode=active"
    else
        fail "$am_m mode tags the demoted sug only (never crit or imp) and records mode=active"
    fi
done
for am_case in "shadow:active-model:shadow" "junk:active-model:shadow" "active :active-model:shadow" ":active-model:shadow" "active:active-uncal:active"; do
    IFS=: read -r am_m am_d am_want <<<"$am_case"
    am_label="'$am_m' mode with $am_d"
    if active_run "$WORK/$am_d" "$am_m" --tag-in-place && cmp -s "$WORK/active.md" "$WORK/active-in.md" \
        && [ "$(grep -c "\"mode\": \"$am_want\"" "$WORK/active-shadow.jsonl")" = 3 ]; then
        ok "no tag for $am_label"
    else
        fail "no tag for $am_label"
    fi
done
am_rc=0
am_warn="$(HIMMEL_CR_PREFILTER_MODE=junk python3 "$SCORER" --backend stub --model-dir "$WORK/active-model" \
    --panel-markdown "$WORK/active-in.md" --output-jsonl /dev/null 2>&1 >/dev/null)" || am_rc=$?
if [ "$am_rc" -eq 0 ] && [ "$(printf '%s\n' "$am_warn" | grep -c 'unknown HIMMEL_CR_PREFILTER_MODE')" = 1 ]; then
    ok "unknown mode warns once on stderr"
else
    fail "unknown mode warns once on stderr (rc=$am_rc): $am_warn"
fi

P_DIR="$WORK/protect"
mkdir -p "$P_DIR/model"
printf '{"threshold": 0.99}\n' > "$P_DIR/model/stub_weights.json"
cat > "$P_DIR/in.jsonl" <<'EOF'
{"finding_id":"p-1","severity":"imp","claim_text":"blocking with a low score","file_path":"f.sh"}
{"finding_id":"p-2","severity":"sug","escape_class":"class-x","claim_text":"protected suggestion","file_path":"f.sh"}
{"finding_id":"p-3","severity":"sug","claim_text":"plain nit","file_path":"f.sh"}
EOF
printf '## Important Issues (1 found)\n- [p-1]: blocking with a low score [f.sh:1]\n\n## Suggestions (1 found)\n- [p-3]: plain nit [f.sh:2]\n' > "$P_DIR/panel.md"
p_run() {
    python3 "$SCORER" --backend stub --model-dir "$P_DIR/model" --head "$HEAD_A" --output-jsonl "$P_DIR/out.jsonl" "$@" >/dev/null 2>&1
}
if p_run --input-jsonl "$P_DIR/in.jsonl" --shadow-log "$P_DIR/json.jsonl" \
    && cp "$P_DIR/out.jsonl" "$P_DIR/json_out.jsonl" \
    && p_run --panel-markdown "$P_DIR/panel.md" --shadow-log "$P_DIR/md.jsonl" --tag-in-place \
    && python3 - "$P_DIR" <<'PY'
import json, sys
d = sys.argv[1]
def load(n):
    return {r["finding_id"]: r for r in map(json.loads, open(d + "/" + n, encoding="utf-8"))}
j, out, md = load("json.jsonl"), load("json_out.jsonl"), load("md.jsonl")
assert sorted(out) == ["p-1", "p-2", "p-3"], "a finding was dropped"
assert all(j[k]["predicted_action"] == "demote" for k in j), j
assert (j["p-1"]["action"], j["p-1"]["protected_reason"]) == ("keep_blocking", "blocking_severity")
assert (j["p-2"]["action"], j["p-2"]["protected_reason"]) == ("keep_protected", "escape_class")
assert (j["p-3"]["action"], j["p-3"]["protected_reason"]) == ("shadow_demote_sug", None)
assert j["p-1"]["annotation"] == "none" and j["p-2"]["annotation"] == "none"
assert j["p-3"]["annotation"] == "not_written", "no markdown file was written, so no tag"
assert md["p-3"]["annotation"] == "written" and md["p-1"]["annotation"] == "none"
panel = open(d + "/panel.md", encoding="utf-8").read()
assert "[p-1]: blocking with a low score [f.sh:1]" in panel, panel
assert "plain nit [prefilter-demoted]" in panel, panel
PY
then
    ok "a protected low score stays visible; prediction, action and annotation are recorded apart"
else
    fail "a protected low score stays visible; prediction, action and annotation are recorded apart"
fi

python3 - "$P_DIR" <<'PY' || { fail "create historical evaluation fixtures"; exit 1; }
import json, sys
d = sys.argv[1]
A, B = "a" * 40, "a" * 12 + "b" * 28
shadow, ledger = [], []
def s(fid, pred, sev="sug", head=A, **extra):
    row = {"ts": "2026-12-09T00:00:01Z", "head": head, "finding_id": fid, "predicted_action": pred,
           "severity": sev, "calibration_status": "calibrated"}
    row.update(extra)
    shadow.append(row)
def f(fid, verdict, sev="sug", head=A, **extra):
    row = {"kind": "finding", "head": head, "finding_id": fid, "severity": sev, "verdict": verdict,
           "file": "x.sh", "branch": "feat/x"}
    row.update(extra)
    ledger.append(row)
def amend(fid, ts, **extra):
    row = {"kind": "amend", "ts": ts, "target_head": A, "finding_id": fid, "branch": "feat/x"}
    row.update(extra)
    ledger.append(row)
demoted = {"action": "shadow_demote_sug", "annotation": "written"}
s("acc", "keep"); f("acc", "agreed")
s("fix", "demote", **demoted); f("fix", "fixed")
s("dis", "demote"); f("dis", "disproved")
s("def", "demote"); f("def", "deferred")
s("blank", "keep"); f("blank", "")
s("unad", "keep"); f("unad", "unaddressed")
s("conf", "keep"); f("conf", "conflict")
s("gone", "keep")
s("esc", "demote", action="keep_protected", annotation="none"); f("esc", "disproved")
s("imp", "demote", "imp", action="keep_blocking", annotation="none"); f("imp", "fixed", "imp")
s("coll", "keep"); f("coll", "agreed"); f("coll", "disproved", file="y.sh")
s("scoll", "keep"); s("scoll", "demote", ts="2026-12-09T00:00:02Z"); f("scoll", "agreed")
s("corr", "keep"); f("corr", "agreed")
amend("corr", "2026-12-09T03:00:00Z", set={"verdict": "disproved"})
amend("corr", "2026-12-09T04:00:00Z", set={"verdict": "agreed"}, branch="feat/other")
s("pfx", "keep"); f("pfx", "disproved", head=B)
s("uncal", "keep", calibration_status="uncalibrated"); f("uncal", "agreed")
s("nohead", "keep", head="")
for name, rows in (("eval_shadow.jsonl", shadow), ("ledger.jsonl", ledger)):
    with open(d + "/" + name, "w", encoding="utf-8") as fh:
        fh.writelines(json.dumps(r) + "\n" for r in rows)
open(d + "/empty.jsonl", "w").close()
PY
if python3 "$SCORER" --eval-shadow "$P_DIR/eval_shadow.jsonl" --ledger "$P_DIR/ledger.jsonl" > "$P_DIR/report.json" \
    && python3 "$SCORER" --eval-shadow "$P_DIR/empty.jsonl" --ledger "$P_DIR/empty.jsonl" > "$P_DIR/empty.json" \
    && python3 - "$P_DIR/report.json" "$P_DIR/empty.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
c = r["counts"]
assert c["input_rows"] == 17 and c["excluded_unkeyed"] == 1 and c["superseded_rows"] == 1, c
assert c["input_rows"] == c["excluded_unkeyed"] + c["superseded_rows"] + c["shadow_rows"], c
parts = ("excluded_uncalibrated", "excluded_unscored", "unmatched_in_ledger", "unresolved_verdict", "ambiguous", "joined")
assert c["shadow_rows"] == sum(c.get(k, 0) for k in parts), c
assert c["ambiguous"] == 2 and c["unmatched_in_ledger"] == 2, c
assert "not a verified defect" in r["proxy_definition"]
t = r["suggestions"]["by_prediction"]
k, d = t["keep"], t["demote"]
assert (k["total"], k["agreed"], k["fixed"], k["disproved"], k["resolved"]) == (8, 1, 0, 1, 2), k
assert (k["unresolved"], k["missing"], k["ambiguous"]) == (3, 2, 1) and k["disproved_rate"] == 0.5, k
assert (d["total"], d["fixed"], d["disproved"], d["deferred"], d["resolved"]) == (4, 1, 2, 1, 3), d
assert d["disproved_rate"] == 0.6667, d
assert t["ambiguous"]["total"] == 1 and t["uncalibrated"]["total"] == 1, t
assert k["total"] + d["total"] + 2 == r["suggestions"]["total"] == sum(v["total"] for v in t.values()), r["suggestions"]
assert r["suggestions"]["not_suggestion"] == 1 and r["suggestions"]["severity_unknown"] == 0
base = r["suggestions"]["severity_only_baseline"]
assert (base["disproved"], base["resolved"], base["disproved_rate"]) == (3, 5, 0.6), base
a = r["actions_by_prediction"]["demote"]
assert a["action"] == {"keep_blocking": 1, "keep_protected": 1, "shadow_demote_sug": 1, "unknown": 2}, a
assert a["annotation"] == {"none": 2, "unknown": 2, "written": 1}, a
e = json.load(open(sys.argv[2]))
assert e["precision"] is None and e["suggestions"]["total"] == 0
assert all(v["disproved_rate"] is None for v in e["suggestions"]["by_prediction"].values())
assert e["suggestions"]["severity_only_baseline"]["disproved_rate"] is None
PY
then
    ok "eval reconciles exclusions, isolates suggestions and never guesses on collisions"
else
    fail "eval reconciles exclusions, isolates suggestions and never guesses on collisions"
fi

if python3 - "$SCORER" "$P_DIR" <<'PY'
import importlib.util, json, pathlib, sys
spec = importlib.util.spec_from_file_location("offline_eval", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
folder = pathlib.Path(sys.argv[2])
A, B = "a" * 40, "a" * 12 + "b" * 28
def report(shadow, ledger):
    paths = [folder / "legacy.jsonl", folder / "history.jsonl"]
    for path, rows in zip(paths, (shadow, ledger)):
        path.write_text("".join(json.dumps(row) + "\n" for row in rows))
    return mod.eval_shadow(*paths)
s = dict(head=A, finding_id="one", severity="sug", predicted_action="keep", calibration_status="calibrated")
f = dict(kind="finding", head=A, finding_id="one", file="x", branch="work", severity="sug", verdict="agreed")
a = dict(kind="amend", target_head=A, finding_id="one", ts="01", branch="work", set={"verdict":"fixed"})
later = dict(a, ts="02", branch="", set={"verdict":"disproved"})
r = report([dict(s, head=A[:12])], [f, later, a])
assert r["counts"]["fp"] == 1, r
r = report([dict(s, head=A[:12])], [f, dict(f, head=B)])
assert r["counts"]["ambiguous"] == 1 and not r["counts"]["joined"], r
r = report([s], [f, dict(f, file="y", verdict="disproved"), a])
assert r["counts"]["ambiguous"] == 1, r
crit = dict(f, severity="crit")
r = report([dict(s, predicted_action="demote"), dict(s, finding_id="two", severity="crit")],
           [crit, dict(f, file="y"), dict(crit, finding_id="two")])
assert r["counts"]["ambiguous"] == 1 and r["critical_defect_recall"] is None, r
r = report([dict(s, calibration_status="uncalibrated", action="keep_blocking"),
            dict(s, ts="02", predicted_action="unscored", action="keep_unscored")], [f])
assert r["actions_by_prediction"]["unscored"]["action"] == {"keep_unscored": 1}, r
for duplicate in (dict(f, verdict="disproved"), dict(f, severity="crit")):
    for rows in ([f, duplicate], [duplicate, f]):
        r = report([s], rows)
        assert r["counts"]["ambiguous"] == 1 and r["counts"]["joined"] == 0, r
r = report([dict(s, predicted_action="demote"), dict(s, finding_id="two", severity="crit")],
           [crit, dict(f, file="y"), dict(crit, finding_id="two"), dict(a, set={"severity":"sug"})])
assert r["critical_defect_recall"] is None and r["suggestions"]["severity_unknown"] == 1, r
short = dict(later, target_head=A[:12])
r = report([s], [f, short])
assert r["counts"]["fp"] == 1, r
r = report([s], [f, dict(f, head=B), short])
assert r["counts"]["ambiguous"] == 1 and r["counts"]["joined"] == 0, r
r = report([s, dict(s, action="keep", annotation="none")], [f, f])
assert r["counts"]["tp"] == 1 and r["actions_by_prediction"]["keep"] == {
    "action":{"keep":1}, "annotation":{"none":1}}, r
r = report([dict(s, calibration_status="uncalibrated")], [f, dict(f, verdict="disproved")])
assert r["counts"]["excluded_uncalibrated"] == 1 and r["counts"]["ambiguous"] == 0, r
r = report([s], [f, dict(f, branch="other", file="y", verdict="disproved"), later])
assert r["counts"]["ambiguous"] == 1 and r["counts"]["joined"] == 0, r
r = report([dict(s, severity="crit", predicted_action="demote"), dict(s, finding_id="two", severity="crit")],
           [f, dict(f, file="y", severity=None), dict(crit, finding_id="two")])
assert r["critical_defect_recall"] is None and r["counts"]["ambiguous"] == 1, r
r = report([s], [dict(f, head=A[:12])])
assert r["counts"]["tp"] == 1, r
r = report([s, dict(s, head=B)], [dict(f, head=A[:12])])
assert r["counts"]["ambiguous"] == 2 and r["counts"]["joined"] == 0, r
c = report([], [])["counts"]
assert all(c[k] == 0 for k in ("input_rows", "shadow_rows", "excluded_unkeyed", "superseded_rows",
           "excluded_unscored", "excluded_uncalibrated", "unmatched_in_ledger", "unresolved_verdict",
           "ambiguous", "joined", "tp", "fp", "tn", "fn")), c
PY
then
    ok "historical corrections, short heads and ambiguous critical predictions reconcile"
else
    fail "historical corrections, short heads and ambiguous critical predictions reconcile"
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
