#!/usr/bin/env bash
# evidence: answer-ab.py table() includes the per-arm route_failed column with 0 for a clean arm and the summed failure count for a failing arm.
# verify: fix
# mutate: scripts/eval/retrieval-eval/answer-ab.py::cols.append("route_failed")
# not-shown: live Claude CLI execution (https://docs.anthropic.com); synthetic arm rows are passed to table(), stubbed end-to-end runs are in test-answer-ab.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/eval/retrieval-eval/answer-ab.py ] || fail "answer-ab.py missing"

out="$(python3 -I - 2>&1 <<'PY'
import importlib.util, os, sys
p = os.path.abspath("scripts/eval/retrieval-eval/answer-ab.py")
spec = importlib.util.spec_from_file_location("answer_ab", p)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
base = dict(file_hit=True, tokens=100, weighted=100, cost_usd=0.01, priced_usd=0.01, priced=True,
            input=50, output=10, cache_read=40, cache_creation=0, turns=1, retr_tokens=0,
            error=None, prime=False, ms=100)
rows = [
    dict(base, arm="vanilla", route_failed=0),
    dict(base, arm="bm25-rerank", route_failed=1),
    dict(base, arm="bm25-rerank", route_failed=2),
]
lines = mod.table(rows, ["vanilla", "bm25-rerank"])
hdr = lines[0].split("\t")
if "route_failed" not in hdr:
    sys.exit("missing route_failed column")
idx = hdr.index("route_failed")
got = {l.split("\t")[0]: l.split("\t")[idx] for l in lines[1:]}
print("header_last=%s vanilla=%s bm25-rerank=%s" % (hdr[-1], got.get("vanilla"), got.get("bm25-rerank")))
if got != {"vanilla": "0", "bm25-rerank": "3"}:
    sys.exit("unexpected counts: %r" % (got,))
PY
)" || fail "$out"

echo "$out"
echo "EVIDENCE-CLAIM holds"
