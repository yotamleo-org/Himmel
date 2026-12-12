#!/usr/bin/env bash
# evidence: judge-call.sh and claude-api.sh refuse a retired Anthropic model id with exit 2, name the current Opus model from the supported-model list, and make no call.
# not-shown: a live call on the current model (needs a paid account and a network), and the Gemini and OpenAI judge paths
# not-shown: macOS
# billed-exempt: both launchers run against a stub client in a scratch dir; no model call is made
set -u

if [ ! -f scripts/api-lane/judge-call.sh ] || [ ! -f scripts/lib/supported-models.sh ]; then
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
if [ -z "$current" ]; then
    echo "EVIDENCE-CLAIM fails: the supported-model list names no current Opus model"
    exit 1
fi
retired=claude-opus-4-6
head="$(printf '%040d' 0)"
bad=""

judge() {
    HOME="$w/home" HIMMEL_TMP_ROOT="$w/tmp" HIMMEL_API_CLAUDE_BIN="$w/claude-stub" bash scripts/api-lane/judge-call.sh \
        --qid ev1 --pr 1 --head "$head" --question-file "$w/question.md" --model "$1" --max-budget-usd 0.10 2>&1
}
launcher() {
    HOME="$w/home" HIMMEL_TMP_ROOT="$w/tmp" HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A HIMMEL_API_CLAUDE_BIN="$w/claude-stub" \
        bash scripts/api-lane/claude-api.sh -p x --model "$1" --permission-mode plan --max-budget-usd 0.10 2>&1
}

echo "1. the current Opus model of the supported-model list: $current"
n=1
for entry in judge launcher; do
    n=$((n + 1))
    echo "$n. $entry, --model $retired, with a stub in place of the Anthropic client"
    rm -f "$w/claude-calls"
    out="$($entry "$retired")"
    rc=$?
    refusal="$(printf '%s\n' "$out" | grep -m1 'refusing --model' | cut -c1-240)"
    echo "   refusal line: ${refusal:-none}"
    echo "   exit code: $rc"
    if [ -e "$w/claude-calls" ]; then calls=yes; else calls=no; fi
    echo "   the Anthropic client was called: $calls"
    [ "$rc" -eq 2 ] || bad="$bad $entry-exit-$rc-not-2"
    case "$out" in *"$current"*) ;; *) bad="$bad $entry-current-model-not-named" ;; esac
    [ "$calls" = no ] || bad="$bad $entry-client-called"
done

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
