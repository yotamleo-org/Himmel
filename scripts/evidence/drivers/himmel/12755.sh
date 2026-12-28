#!/usr/bin/env bash
# evidence: the offline report of the first review filter shows the model's guess beside the allowed action and the later verdict, and accounts for every input row
# verify: fix
# mutate: scripts/cr/prefilter-rerank.py::c["superseded_rows"] += len(rows) - 1
# not-shown: the live review step, a real log and a model's own scores; all rows here are made up (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup "no checkout"
command -v python3 >/dev/null 2>&1 || setup "python3 is required"
w="$(mktemp -d "${TMPDIR:?}/ev-12755.XXXXXX")" || setup "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

h=1111111111111111111111111111111111111111
add_row() { printf '{"head":"%s","finding_id":"%s","ts":"%s","severity":"%s","predicted_action":"demote","calibration_status":"calibrated","action":"%s","annotation":"none"}\n' "$h" "$1" "$2" "$3" "$4"; }
{
    add_row s1 2026-01-01T00:00:00Z sug shadow_demote_sug
    add_row s1 2026-01-02T00:00:00Z sug shadow_demote_sug
    add_row c1 2026-01-02T00:00:00Z crit keep_protected
    printf '{"ts":"2026-01-02T00:00:00Z"}\n'
} >"$w/shadow.jsonl" || setup "cannot write the log"
{
    printf '{"kind":"finding","head":"%s","finding_id":"s1","severity":"sug","verdict":"disproved"}\n' "$h"
    printf '{"kind":"finding","head":"%s","finding_id":"c1","severity":"crit","verdict":"fixed"}\n' "$h"
} >"$w/ledger.jsonl" || setup "cannot write the ledger"

python3 scripts/cr/prefilter-rerank.py --eval-shadow "$w/shadow.jsonl" --ledger "$w/ledger.jsonl" >"$w/report.json" \
    || fail "the report cannot be built"

python3 -I - "$w/report.json" <<'PY' || fail "the report does not keep the guess, the action and the verdict apart for every row"
import json, sys
r = json.load(open(sys.argv[1]))
c = r["counts"]
print("1. input rows %s: without a key %s, replaced by a newer one %s, counted %s"
      % (c.get("input_rows"), c.get("excluded_unkeyed"), c.get("superseded_rows"), c.get("shadow_rows")))
ok = c.get("input_rows") == 4 == c.get("excluded_unkeyed", 0) + c.get("superseded_rows", 0) + c.get("shadow_rows", 0)
s = r.get("suggestions", {}).get("by_prediction", {}).get("demote", {})
print("2. suggestions the model would demote: %s disproved of %s resolved" % (s.get("disproved"), s.get("resolved")))
ok = ok and s.get("disproved") == 1 and s.get("resolved") == 1
a = r.get("actions_by_prediction", {}).get("demote", {}).get("action", {})
print("3. of the findings it would demote, kept by protection: %s" % a.get("keep_protected"))
ok = ok and a.get("keep_protected") == 1
sys.exit(0 if ok else 1)
PY

echo "EVIDENCE-CLAIM holds"
