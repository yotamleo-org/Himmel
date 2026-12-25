#!/usr/bin/env bash
# evidence: the prompt a panel reviewer gets for a diff asks whether a new test's fault could come back, and the rule that followed it is still there, for each of three model families.
# verify: fix
# mutate: scripts/cr/critic-first-pass.sh::that is actually in the diff. A fabricated finding
# not-shown: no model is called, so what a reviewer then does with the question is not shown (header form: https://github.com/yotamleo-org/Himmel/blob/main/docs/internals/pr-evidence.md#the-driver-contract)
# not-shown: the builder texts are instruction text and are not run here (header form: https://github.com/yotamleo-org/Himmel/blob/main/docs/internals/pr-evidence.md#the-driver-contract)
# not-shown: the Claude floor reviewer has its own instructions and does not carry the question (header form: https://github.com/yotamleo-org/Himmel/blob/main/docs/internals/pr-evidence.md#the-driver-contract)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13816.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

asked="- Could this new test's fault come back after this PR, and would anything else catch it? If it only confirms the change it came with, it is a one-off: ask for it to be removed and its result named in the PR text."
diff='diff --git a/foo.sh b/foo.sh
--- a/foo.sh
+++ b/foo.sh
@@ -1 +1,2 @@
 line
+another line'

for model in gpt-5.5 claude-opus-4-8 qwen/qwen3-coder-480b; do
    printf '%s' "$diff" | CRITIC_KNOWN_FINDINGS=0 HIMMEL_FLOW_RUNS_LEDGER="$w/flow.jsonl" CR_LEDGER="$w/ledger.jsonl" \
        bash scripts/cr/critic-first-pass.sh --model "$model" --print-prompt > "$w/prompt" 2> "$w/err" || fail "no prompt for $model"
    grep -qxF -- "$asked" "$w/prompt" || fail "the prompt for $model does not ask the one-off question"
    next="$(grep -xF -A1 -- "$asked" "$w/prompt" | tail -n 1)"
    case "$next" in
        "- DO NOT INVENT FINDINGS."*) ;;
        *) fail "the rule after the question is gone from the prompt for $model" ;;
    esac
    echo "$model: the prompt asks the question and keeps the rule after it"
done

echo "EVIDENCE-CLAIM holds"
