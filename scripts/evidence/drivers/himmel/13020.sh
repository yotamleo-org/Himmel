#!/usr/bin/env bash
# verify: feature
# evidence: the Jira CLI output table counts a missing token and a CLI refusal as nothing sent, and never a server error.
# mutate: controlplane/internal/ticket/cli.json::"JIRA_(?:BASE_URL|PROJECT_KEY|EMAIL|API_TOKEN) is not set",
# not-shown: Go execution, the send record and reconciliation, which the ticket suite runs under https://go.dev/doc/articles/race_detector; no live Jira call.
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
table=controlplane/internal/ticket/cli.json
[[ -f "$table" ]] || fail "no embedded CLI table"
python3 -I - "$table" <<'PY' || fail "pre-send classification"
import json, re, sys

with open(sys.argv[1], encoding="utf-8") as source:
    alternatives = json.load(source)["pre_send"]
pattern = re.compile(r"^(?:jira: warning[^\n]*\n)*(?:" + "|".join(alternatives) + ")")
cases = {
    "JIRA_API_TOKEN is not set. Add it.": True,
    "jira: warning: x\nJIRA_EMAIL is not set": True,
    "error: unknown option '--labels'": True,
    "error: socket hang up": False,
    "jira create refused, nothing was filed: an open ticket holds this": True,
    "HTTP 500: upstream\nerror: gateway": False,
    "jira: OUTCOME UNKNOWN: the create request failed after it was sent": False,
}
wrong = [text for text, want in cases.items() if bool(pattern.match(text)) != want]
print("misclassified:", wrong)
sys.exit(bool(wrong))
PY
echo "EVIDENCE-CLAIM holds"
