#!/usr/bin/env bash
# Promise: a retired or unlisted model id reaches a paid call because the gate lets it through, or a current id is refused.
# model-gate.sh <model>: exit 0 when <model> is a current id of scripts/models/supported-models.json or a bare
# alias that resolves to one. Otherwise exit 2 and print the refusal on stdout, naming the current model of its family.
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SM="$REPO/scripts/lib/supported-models.sh"
model="${1:-}"
case "$model" in claude-*) fam="${model#claude-}"; fam="${fam%%-*}" ;; *) fam="$model" ;; esac

current="$(bash "$SM" list --current 2>/dev/null)" && [ -n "$current" ] || {
  echo "cannot verify --model $model: the supported-model list cannot be read or names no current model"
  exit 2
}
resolved="$(bash "$SM" resolve --model "$model" 2>/dev/null)" || resolved=""
if [ -n "$resolved" ] && printf '%s\n' "$current" | grep -qxF -- "$resolved" &&
  { [ "$model" = "$resolved" ] || [[ $model =~ ^[a-z]+$ ]]; }; then
  exit 0
fi
named="$(bash "$SM" list --current --family "$fam" 2>/dev/null)"
if [ -n "$named" ]; then
  echo "refusing --model $model: it is not a current model of the supported-model list. The current $fam model is ${named%%$'\n'*}"
else
  echo "refusing --model $model: it is not a current model of the supported-model list. The current models are: $(printf '%s' "$current" | tr '\n' ' ')"
fi
exit 2
