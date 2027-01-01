#!/usr/bin/env bash
# Usage: second-reviewer.sh next <model that wrote the change> [<model tried already>...] | record <branch> <full commit> <model that read it>
# next prints "off", or "<model> <other family|same family>"; record notes that the reader left no open finding. The setting: git config --local himmel.secondReviewer.
set -uo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
usage() { sed -n '2,3s/^# //p' "${BASH_SOURCE[0]}" >&2; exit 2; }
model_ok() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/:-]*$ ]]; }

next_model() {
  local writer="$1" setting rc=0 family row="" key models m kind
  shift
  setting="$(git config --local --get himmel.secondReviewer)" || rc=$?
  [ "$rc" -le 1 ] || { echo "second-reviewer: the setting himmel.secondReviewer cannot be read" >&2; return 2; }
  if [ -z "$setting" ]; then echo off; return 0; fi
  family="${writer%%-*}"
  while IFS=$'\t' read -r key models; do
    if [ "$key" = "$family" ] || { [ "$key" = '*' ] && [ -z "$row" ]; }; then row="$models"; fi
  done < "$here/reader-models.tsv"
  [ -n "$row" ] || { echo "second-reviewer: no list of models in $here/reader-models.tsv" >&2; return 2; }
  if [ "$setting" != himmel ]; then
    model_ok "$setting" || { echo "second-reviewer: himmel.secondReviewer is neither himmel nor a model name" >&2; return 2; }
    row="$setting $row"
  fi
  for m in $row; do
    case " $* " in *" $m "*) continue ;; esac
    kind="other family"
    [ "${m%%-*}" != "$family" ] || kind="same family"
    echo "$m $kind"
    return 0
  done
  echo "second-reviewer: every model was tried, so nobody has read this change" >&2
  return 1
}

record() {
  local branch="$1" commit="$2" model="$3" common
  model_ok "$model" || usage
  case "$branch" in *'"'*) usage ;; esac
  git check-ref-format "refs/heads/$branch" || usage
  [ "$(git rev-parse --verify -q "$commit^{commit}")" = "$commit" ] || { echo "second-reviewer: $commit is not a full commit of this project" >&2; return 2; }
  common="$(git rev-parse --path-format=absolute --git-common-dir)" || return 2
  printf '{"kind":"avail","ts":"%s","branch":"%s","head":"%s","model":"reader","status":"ok","artifact":"diff","perspective":"off","responding_model":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$branch" "$commit" "$model" >> "$common/cr-critic-scores.jsonl" || return 2
  echo "recorded: $model read $commit and left no open finding"
}

case "${1:-}" in
  next) [ "$#" -ge 2 ] || usage; shift; next_model "$@" ;;
  record) [ "$#" -eq 4 ] || usage; shift; record "$@" ;;
  *) usage ;;
esac
