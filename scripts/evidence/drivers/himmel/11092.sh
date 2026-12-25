#!/usr/bin/env bash
# evidence: in artifact mode without a charter, every reviewer family's prompt says it reads an artifact and none says it reads a unified diff (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/cr/critic-first-pass.sh::gemini_intro="$claude_intro"
# not-shown: a live review of a document by any of these models, which needs the model services (https://docs.claude.com/en/docs/claude-code)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
cfp="$PWD/scripts/cr/critic-first-pass.sh"
[ -f "$cfp" ] || fail "no first-pass reviewer at this ref"

for model in gemini-4-neon claude-opus-4-8 gpt-5.5 grok-4.7 some/unknown-model; do
    prompt="$(printf '# Plan\n\nOne step.\n' | bash "$cfp" --artifact-mode --model "$model" --slug s --print-prompt 2>/dev/null)" ||
        fail "no prompt for $model"
    case "$prompt" in *"Review ONLY the unified diff"*) fail "$model is told it reads a diff" ;; esac
    case "$prompt" in
        *"Review ONLY the artifact"*) echo "$model: told it reads an artifact" ;;
        *) fail "$model is not told it reads an artifact" ;;
    esac
done
echo "EVIDENCE-CLAIM holds"
