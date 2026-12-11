#!/usr/bin/env bash
# evidence: judge-call.sh refuses a retired Anthropic model id with exit 2, names the current Opus model from the supported-model list, and makes no call.
# not-shown: a live judge call on the current model (no credentials, no network), and the Gemini and OpenAI judge paths
# not-shown: macOS
set -u

if [ ! -f scripts/api-lane/judge-call.sh ] || [ ! -f scripts/models/supported-models.json ]; then
    echo "EVIDENCE-CLAIM fails: judge-call.sh or the supported-model list is absent at this commit"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-judge.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/tmp" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
printf 'Is the change sound?\n' > "$w/question.md"
printf '#!/bin/bash\necho called >> "%s/claude-calls"\nexit 1\n' "$w" > "$w/claude-stub"
chmod +x "$w/claude-stub"

current="$(bash scripts/lib/supported-models.sh list --current --family opus | head -n 1)"
retired=claude-opus-4-6
head="$(printf '%040d' 0)"
bad=""

echo "1. the current Opus model of the supported-model list: $current"
echo "2. judge-call.sh --model $retired, with a stub in place of the Anthropic client"
out="$(HOME="$w/home" HIMMEL_TMP_ROOT="$w/tmp" HIMMEL_API_CLAUDE_BIN="$w/claude-stub" bash scripts/api-lane/judge-call.sh \
    --qid ev1 --pr 1 --head "$head" --question-file "$w/question.md" --model "$retired" --max-budget-usd 0.10 2>&1)"
rc=$?
printf '%s\n' "${out//"$w"/<scratch>}" | head -n 3 | cut -c1-200
echo "   exit code: $rc"
if [ -e "$w/claude-calls" ]; then calls=yes; else calls=no; fi
echo "   the Anthropic client was called: $calls"
[ "$rc" -eq 2 ] || bad="$bad exit-$rc-not-2"
case "$out" in *"$current"*) ;; *) bad="$bad current-model-not-named" ;; esac
[ "$calls" = no ] || bad="$bad client-called"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
