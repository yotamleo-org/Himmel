#!/usr/bin/env bash
# evidence: with HIMMEL_UI_READ_MODEL left set to the removed store, Cost, Tool health and the T3 tool rows give the same figures as without it.
# not-shown: the browser pages themselves, a real station's ledgers, the lint rule's removal
# billed-exempt: local fixtures only.
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || exit 1
bail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
for f in cost tool-health-t3 tool-health; do
    bun test "./scripts/config-ui/tests/$f.test.ts" -t "leftover HIMMEL_UI_READ_MODEL" || bail "$f: the leftover variable changes the figures"
done
echo "EVIDENCE-CLAIM holds"
