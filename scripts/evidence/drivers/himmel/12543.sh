#!/usr/bin/env bash
# evidence: An openai-codex critic row runs the confined codex CLI launcher in review mode and never hermes, so /pr-check's cross-model review does not depend on the hermes gateway; a refused launch is its own class and never counts as exhaustion.
# not-shown: a live review on the station's codex login (the wrapper's own live proof is in PR 7254; the route's live call is recorded in this PR)
# mutate: scripts/cr/critic-first-pass.sh:271
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

[ -e .git ] || { git init -q && git add -A && git -c user.name=evidence -c user.email=evidence@invalid commit -qm tree --no-verify; } || fail "cannot make a throwaway repo"

echo "1. bash scripts/cr/test-critic-first-pass.sh (codex-route rows)"
out="$(bash scripts/cr/test-critic-first-pass.sh 2>&1)"
printf '%s\n' "$out" | grep -E '^(ok|FAIL) - (T[0-9]+ |no codex-path row |no row outside )'

printf '%s\n' "$out" | grep -q '^ok - T1 hermes is never called$' || fail "the codex row does not take the codex route at this ref"
if printf '%s\n' "$out" | grep -qE '^FAIL - (T[0-9]+ |no codex-path row |no row outside )'; then fail "a codex-route row failed"; fi
printf '%s\n' "$out" | grep -q '^ok - no codex-path row called hermes$' || fail "the suite did not reach its end"
echo "EVIDENCE-CLAIM holds"
