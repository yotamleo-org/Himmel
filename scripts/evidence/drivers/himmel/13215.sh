#!/usr/bin/env bash
# verify: feature
# mutate: scripts/handover/chief-kit/model-check-report.sh::replay_model; else replay_note
# evidence: the model-check report takes any registry model id, states the real-code replay verdict, bundle and head, never passes on a model-only or infrastructure result, and the QA ledger records to a private default path
# not-shown: a real TLC run (https://github.com/tlaplus/tlaplus; a stand-in java answers here), the real statechart compiler (https://github.com/cursor/plugins), a live pull request read (https://cli.github.com), and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v node >/dev/null 2>&1 || fail "no node"
w="$(mktemp -d "${TMPDIR:?}/ev-13215.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

report_uses_registry() {
    echo "1. the ledger has a default path"
    said="$(HOME="$w/home" node scripts/qa/qa-scorecard.mjs 2>&1)" || fail "the scorecard needs a ledger argument: $said"
    printf '%s\n' "${said%%$'\n'*}"
    HOME="$w/home" node scripts/qa/qa-ledger.mjs cost --label wave-1 --tokens 1 --source "usage ledger" || fail "a cost row was not recorded at the default path"
    [ -n "$(find "$w/home" -name qa-ledger.jsonl -size +0)" ] || fail "no ledger under the home folder"
    echo "   ok   recorded at the default path in a scratch home"

    echo "2. the report on registry model ids, with the replay on fixture code"
    [ -f scripts/qa/report-registry.test.mjs ] || fail "no report rows at this ref"
    node --test --test-reporter=tap scripts/qa/report-registry.test.mjs >"$w/rows.txt" 2>&1
    rc=$?
    grep -E '^(not )?ok ' "$w/rows.txt"
    [ "$rc" -eq 0 ] || fail "a report row failed"
}

report_uses_registry
echo "EVIDENCE-CLAIM holds"
