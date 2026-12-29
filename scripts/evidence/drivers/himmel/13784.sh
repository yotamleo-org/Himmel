#!/usr/bin/env bash
# evidence: The failure review counts a worker per session, so failure rows from sessions that carry no worker label are counted.
# verify: fix
# not-shown: the live Jira REST API (https://developer.atlassian.com/cloud/jira/platform/rest/v3/intro/), a stub with no tickets stands in; the closable list, the go file and the other rules for refused calls, which the suites cover
# mutate: scripts/eval/worker-digest/failure_router.py::return row, sessions(own), own
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13784.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
printf '#!/bin/sh\nexit 0\n' > "$w/jira"
chmod +x "$w/jira"

for n in 1 2 3; do
    printf '{"v":1,"ts":"2026-10-06T10:00:00Z","host":"h","source":"scripts/eval/worker-digest/worker_ledger.py","kind":"leg-failure","session":"4670c1a5-0000-4000-8000-00000000000%s","leg":null,"console":"c","ticket":"ACME-1","pr":1,"agent":{"id":"main","role":"worker","kind":"c","model":"claude-opus-5-5"},"class":"error/Bash:zsh-nomatch","failure":"error","count":1,"identical_retry":0,"recovered":false,"first_ts":1,"last_ts":2,"tool_call_ids":["c"]}\n' "$n"
    printf '{"v":1,"ts":"2026-10-06T10:00:00Z","host":"h","source":"scripts/eval/worker-digest/worker_ledger.py","kind":"leg-failure","session":"4670c1a5-0000-4000-8000-00000000001%s","leg":null,"console":"c","ticket":"ACME-1","pr":1,"agent":{"id":"main","role":"worker","kind":"c","model":"claude-opus-5-5"},"class":"denied/block-example","failure":"denied","count":1,"identical_retry":0,"recovered":false,"stopped":true,"first_ts":1,"last_ts":2,"tool_call_ids":["c"]}\n' "$n"
done > "$w/ledger.jsonl"

echo "1. three made-up sessions without a worker label hit the same failure, three more are stopped by the same refusal; route them, sending nothing"
export JIRA_PROJECT_KEY="ACME"
out="$(HOME="$w" python3 "$repo/scripts/eval/worker-digest/failure_router.py" route --dry-run \
    --ledger "$w/ledger.jsonl" --state "$w/state.json" --log "$w/log.jsonl" --inbox "$w/inbox.md" \
    --now 2026-10-07T12:00:00Z --jira-bin "$w/jira" 2>&1)" || fail "the router did not run"
echo "   ${out:-no kind of failure reached the bar}"
grep -Fq '"class":"error/Bash:zsh-nomatch","workers":3,' <<< "$out" || fail "the three sessions were not counted as three workers"
grep -Fq '"class":"denied/block-example","workers":3,' <<< "$out" || fail "the three stopped sessions were not counted as three workers"
echo "EVIDENCE-CLAIM holds"
