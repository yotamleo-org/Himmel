#!/usr/bin/env bash
# evidence: the rule replay prices a session that opens with a <synthetic> assistant row at the model of its first real row, instead of skipping it as an unknown model (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/eval/compaction-handoff/compaction-defects.py::and t["model"] != "<synthetic>"
# not-shown: a replay over real station transcripts and launch logs, which are private; the fixture is synthetic (https://github.com/yotamleo-org/Himmel)
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-10978.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/logs" "$w/projects/p" || fail "no scratch directory"
sid=aaaaaaaa-0000-4000-8000-000000000001

python3 -I - "$w/projects/p/$sid.jsonl" <<'PY' || fail "no fixture"
import json, sys
with open(sys.argv[1], "w") as f:
    for k, model in enumerate(("<synthetic>", "claude-opus-5-5", "claude-opus-5-5"), 1):
        f.write(json.dumps({"type": "assistant", "timestamp": "2026-11-07T10:0%d:00Z" % k, "message": {
            "id": "m%d" % k, "model": model, "content": [{"type": "text", "text": "ok"}],
            "usage": {"input_tokens": 0, "cache_read_input_tokens": 1000 * k, "cache_creation_input_tokens": 1000,
                      "output_tokens": 100}}}) + "\n")
PY
printf 'headed-arm-worker: profile=worker-impl lane=native model=opus role=worker session=w session_id=%s launched=2026-11-07T10:00:00Z\n' "$sid" > "$w/logs/w.log"

echo "1. replay a session whose first assistant row is <synthetic>"
out="$(python3 -I scripts/eval/compaction-handoff/compaction-defects.py --projects "$w/projects" --launch-logs "$w/logs" \
    --since-days 0 --simulate-rule predictor=oracle,points=proxy --json)" || fail "the replay did not run"
got="$(jq -r '.simulate_rule | "priced: \(.sessions), skipped as unknown model: \(.skipped.unknown_model), model: \(.workers[0].model // "none")"' <<<"$out")" || fail "no replay report"
echo "   $got"
[ "$got" = "priced: 1, skipped as unknown model: 0, model: claude-opus-5-5" ] || fail "the session was not priced at its first real model"
echo "EVIDENCE-CLAIM holds"
