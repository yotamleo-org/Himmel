#!/usr/bin/env bash
# evidence: the model-name check behind the health check warns when a timed job or the first judge of a model policy names a model that is not current, stays quiet when both are current, and says "not checked" when the policy is missing or broken.
# verify: feature
# mutate: scripts/models/named-models.cjs::res.entry.status !== 'current'
# not-shown: the health check's C8 line and the operator's own live policy and timed jobs (https://platform.claude.com/docs/en/about-claude/models/overview; the script hands the check made-up files; scripts/test-himmel-doctor.sh covers the line)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tmp="$(mktemp -d "${TMPDIR:?}/ev-13931.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/jobs/x-cadence" || fail "no made-up job folder"
printf '%s\n' '{"version":1,"updated":"2026-12-01","family_defaults":{"gpt":"gpt-6.2-sol"},"models":[{"id":"gpt-6.2-sol","family":"gpt","line":"gpt:sol","version":"6.2","status":"current"},{"id":"gpt-6.1-sol","family":"gpt","line":"gpt:sol","version":"6.1","status":"selectable"}]}' > "$tmp/sm.json"
[ -f scripts/models/named-models.cjs ] || fail "there is no model-name check"
repo="$PWD"
cd "$tmp" || fail "no scratch directory"
policy=policy.json

line() {
    printf '#!/bin/sh\nclaude --model %s\n' "$1" > "$tmp/jobs/x-cadence/x.sh"
    SUPPORTED_MODELS_FILE="sm.json" node "$repo/scripts/models/named-models.cjs" "$policy" jobs 2>&1
}
want() {
    echo "$1: $2"
    case "$2" in *"$3"*) ;; *) fail "$1: the line lacks '$3'" ;; esac
}

printf '{"judge_fallback":{"order":[{"provider":"openai","model":"gpt-6.2-sol"}]}}\n' > "$policy"
want "both current" "$(line gpt-6.2-sol)" "OK"
want "old timed job" "$(line gpt-6.1-sol)" "x-cadence/x.sh names gpt-6.1-sol"
printf '{"judge_fallback":{"order":[{"provider":"openai","model":"gpt-6.1-sol"}]}}\n' > "$policy"
want "old first judge" "$(line gpt-6.2-sol)" "the first judge names gpt-6.1-sol"
printf '%s\n' '{' > "$policy"
want "broken policy" "$(line gpt-6.2-sol)" "model names not checked"
rm -f "$policy"
want "missing policy" "$(line gpt-6.2-sol)" "model names not checked"

echo "EVIDENCE-CLAIM holds"
