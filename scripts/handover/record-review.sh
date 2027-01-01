#!/usr/bin/env bash
set -uo pipefail
# shellcheck source=scripts/lib/git-clean.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/git-clean.sh" || exit 2
git_env_scrub

usage() {
    echo "usage: record-review.sh reader|judge <branch> <full commit> <model that answered none> [<model that wrote the change>]" >&2
    exit 2
}

[ "$#" -eq 4 ] || [ "$#" -eq 5 ] || usage
role="$1" branch="$2" commit="$3" model="$4" writer="${5:-}"
case "$role" in reader|judge) ;; *) usage ;; esac
[[ "$commit" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || usage
model_id='^[A-Za-z0-9][A-Za-z0-9._/:-]*(\[[A-Za-z0-9]+\])?$'
[[ "$model" =~ $model_id ]] || usage
[ "$#" -eq 4 ] || [[ "$writer" =~ $model_id ]] || usage
case "$branch" in *'"'*) usage ;; esac
git check-ref-format "refs/heads/$branch" || usage
common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 2

printf '{"kind":"avail","ts":"%s","branch":"%s","head":"%s","model":"%s","status":"ok","artifact":"diff","perspective":"off","responding_model":"%s"%s}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$branch" "$commit" "$role" "$model" "${writer:+,\"writer_model\":\"$writer\"}" >> "$common/cr-critic-scores.jsonl" || exit 2
echo "recorded: $role $model, none at $commit"
