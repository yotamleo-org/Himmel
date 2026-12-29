#!/usr/bin/env bash
# evidence: the route engine sources are present, embed their rules table, and that table names exactly the four existing stdout words and launches only on an admit verdict.
# not-shown: Go execution. go vet, the race tests, the lifecycle, delegation and cross-family behaviour run in scripts/himmel/test-route-engine.sh and the Control plane workflow. The engine has no live caller.
# mutate: controlplane/internal/route/policy.json::"stdout_words": [::+2
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
dir=controlplane/internal/route
for f in policy.json policy.go seams.go engine.go lifecycle.go delegate.go review.go; do
    [[ -f "$dir/$f" ]] || fail "engine source $f absent"
done
grep -qx '//go:embed policy.json' "$dir/policy.go" || fail "the rules table is not embedded"
python3 -I - "$dir/policy.json" <<'PY' || fail "stdout word contract broken"
import json, sys

with open(sys.argv[1], encoding="utf-8") as f:
    table = json.load(f)
words, verdicts = table["stdout_words"], table["verdict_words"]
launching = sorted(v for v, w in verdicts.items() if w == "PROCEED")
print("stdout words:", words)
print("verdicts that launch:", launching)
sys.exit(not (words == ["PROCEED", "SKIPPED-BANK", "SKIPPED-FLEET", "NO-LAUNCH"]
              and set(verdicts.values()) <= set(words)
              and launching == ["ADMIT", "ADMIT-WARN"]))
PY
echo "EVIDENCE-CLAIM holds"
