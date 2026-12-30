#!/usr/bin/env bash
# evidence: the embedded GitHub pattern detects a synthetic 36-character token on line two and ignores a 35-character near miss.
# not-shown: Go execution, other patterns, prompt rendering and ticket refusal are covered by the guardprompt suite.
# mutate: controlplane/internal/memory/guardprompt/secretscan/patterns.json::{"name":"github","match":"gh[opusr]_[0-9A-Za-z]{36}"},
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
table=controlplane/internal/memory/guardprompt/secretscan/patterns.json
[[ -f "$table" ]] || fail "no embedded pattern table"
python3 -I - "$table" <<'PY' || fail "GitHub token boundary"
import json, re, sys

with open(sys.argv[1], encoding="utf-8") as source:
    rules = json.load(source)
token = "ghp_" + "a" * 36
lines = [token[:-1], "note " + token]
hits = [number for rule in rules if rule["name"] == "github"
        for number, line in enumerate(lines, 1) if re.search(rule["match"], line)]
print("GitHub match lines:", hits)
sys.exit(hits != [2])
PY
echo "EVIDENCE-CLAIM holds"
