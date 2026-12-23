#!/usr/bin/env bash
# Runs a suite's canned engine (HERMES_PY) through the codex dispatcher seam: an unknown or
# missing provider becomes openai-codex, and a run with no registry gets a codex row.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
real="${CFP_ADAPT_REAL:-$here/../critic-first-pass.sh}"
args=("$@")
prov=""; model=""; slug=""; skip=0; pi=-1; i=0
while [ "$i" -lt "${#args[@]}" ]; do
    case "${args[$i]}" in
        --provider) prov="${args[$((i + 1))]:-}"; pi=$i ;;
        --model) model="${args[$((i + 1))]:-}" ;;
        --slug) slug="${args[$((i + 1))]:-}" ;;
        --print-prompt|--print-launch|--verify-file|--dispatch-file) skip=1 ;;
    esac
    i=$((i + 1))
done
if [ "$skip" -eq 0 ]; then
    case "$prov" in
        claude-api|api|claude-subscription|subscription|gemini-api|openai-codex) ;;
        '') if [ "$pi" -ge 0 ]; then args[pi + 1]=openai-codex; else args+=(--provider openai-codex); fi ;;
        *) args[pi + 1]=openai-codex ;;
    esac
    if [ -z "${CRITICS_JSON:-}" ] && [ -z "${CRITICS_BASE_JSON:-}" ]; then
        reg="$(mktemp -t cfp-adapt-reg.XXXXXX)" || exit 2
        trap 'rm -f "$reg"' EXIT
        row_slug="${slug:-$(printf '%s' "$model" | awk -F/ '{print $NF}' | tr '[:upper:]' '[:lower:]' | tr -cd '[:alnum:]' | cut -c1-16)}"
        printf '{"panel":[{"slug":"%s","model":"%s","provider":"openai-codex","effort":"medium"}]}' "$row_slug" "$model" > "$reg"
        export CRITICS_BASE_JSON="$reg" CFP_SHIPPED_REGISTRY="$reg"
    fi
    if [ -n "${HERMES_PY:-}" ]; then
        export CFP_CODEX_DISPATCH="$here/cfp-engine-shim.sh"
    fi
fi
[ -z "${reg:-}" ] && exec bash "$real" "${args[@]}"
bash "$real" "${args[@]}"
