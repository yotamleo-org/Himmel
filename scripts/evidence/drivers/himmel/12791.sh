#!/usr/bin/env bash
# evidence: the design-imagegen add-on carries the higgsfield-prompting plugin, and the model catalog check passes on the shipped catalog and names a newly shipped Higgsfield model.
# not-shown: a live Higgsfield generation or a live model list (needs an account and a network), and the Antigravity and Codex sessions
# not-shown: macOS
# billed-exempt: the check reads a local JSON snapshot; no model or Higgsfield call is made
set -u

if [ ! -f scripts/models/check-higgsfield-models.sh ] || [ ! -f scripts/models/higgsfield-models.json ]; then
    echo "EVIDENCE-CLAIM fails: the Higgsfield model catalog or its check is absent at this commit"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-higgsfield.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""
check="$PWD/scripts/models/check-higgsfield-models.sh"
catalog="$PWD/scripts/models/higgsfield-models.json"

echo "1. design-imagegen add-on entry"
wired="$(jq '[.profiles["design-imagegen"].enable[] | select(. == "higgsfield-prompting@himmel")] | length' scripts/lanes/plugin-profiles.json)"
echo "   references to higgsfield-prompting in the design-imagegen enable list: ${wired:-none}"
[ "${wired:-0}" -gt 0 ] || bad="$bad plugin-not-wired"

echo "2. the check on the shipped catalog"
out="$(bash "$check" --catalog "$catalog" 2>&1)"
rc=$?
printf '   %s\n' "$out"
echo "   exit code: $rc"
[ "$rc" -eq 0 ] || bad="$bad shipped-catalog-exit-$rc"

echo "3. the check against a live list that has one more model"
jq '[.models[] | {job_type, display_name, type}] + [{"job_type":"zz_evidence_model","display_name":"Evidence model","type":"video"}]' "$catalog" > "$w/live.json"
out="$(bash "$check" --catalog "$catalog" --live-json "$w/live.json" 2>&1)"
rc=$?
echo "   drift line: $(printf '%s\n' "$out" | grep -m1 NEW_MODEL | tr '\t' ' ')"
echo "   exit code: $rc"
[ "$rc" -eq 1 ] || bad="$bad drift-exit-$rc-not-1"
printf '%s\n' "$out" | grep -q "^NEW_MODEL[[:space:]]video[[:space:]]zz_evidence_model[[:space:]]" || bad="$bad new-model-not-named"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
