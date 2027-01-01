#!/usr/bin/env bash
# Usage: second-reviewer.sh setting | next <model that wrote the change> [<model tried already>...] | record <branch> <full commit> <model that read it> <model that wrote it>
# setting prints off, himmel, other-family or a model name; next prints "off", or "<model> <other family|same family>"; record notes that the reader left no open finding.
# The setting: git config --local himmel.secondReviewer. Not set means on, unless an older setting says otherwise.
set -uo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
usage() { sed -n '2,4s/^# //p' "${BASH_SOURCE[0]}" >&2; exit 2; }
model_ok() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/:-]*$ ]]; }

own_setting() {
  local value rc=0
  value="$(git config --local --get himmel.secondReviewer)" || rc=$?
  [ "$rc" -le 1 ] || { echo "second-reviewer: the setting himmel.secondReviewer cannot be read" >&2; return 2; }
  [ -z "$value" ] || model_ok "$value" || { echo "second-reviewer: himmel.secondReviewer is neither himmel, other-family, off nor a model name" >&2; return 2; }
  printf '%s' "$value"
}

older_settings() (
  lib="$here/../lib"
  # shellcheck source=../lib/load-dotenv.sh
  . "$lib/load-dotenv.sh" || exit 2
  # shellcheck source=../lib/critics-config.sh
  . "$lib/critics-config.sh" || exit 2
  root="$(_load_dotenv_primary_for "$here/../.." 2>/dev/null)"
  load_dotenv --root "$root" CR_PROFILE 2>/dev/null
  load_policy --root "$root" CR_REQUIRE_CROSS_MODEL 2>/dev/null || { echo "second-reviewer: CR_REQUIRE_CROSS_MODEL in ~/.himmel/config.json cannot be read" >&2; exit 2; }
  rc=0
  list="$(critics_config_resolve "$here/../cr")" || rc=$?
  case "$rc" in
    0) case "$list" in *'"review":"no_code_review"'*) echo off; exit 0 ;; esac ;;
    3) ;;
    *) exit 2 ;;
  esac
  case "$(printf '%s' "${CR_REQUIRE_CROSS_MODEL:-}" | tr '[:upper:]' '[:lower:]')" in 1|true|on|yes) echo other-family ;; esac
)

setting() {
  local own old
  own="$(own_setting)" || return 2
  old="$(older_settings)" || return 2
  if [ "$old" = other-family ]; then echo other-family
  elif [ -n "$own" ]; then echo "$own"
  else echo "${old:-himmel}"
  fi
}

next_model() {
  local writer="$1" setting own family row="" key models m kind
  shift
  setting="$(setting)" || return 2
  if [ "$setting" = off ]; then echo off; return 0; fi
  own="$(own_setting)" || return 2
  family="${writer%%-*}"
  while IFS=$'\t' read -r key models; do
    if [ "$key" = "$family" ] || { [ "$key" = '*' ] && [ -z "$row" ]; }; then row="$models"; fi
  done < "$here/reader-models.tsv"
  [ -n "$row" ] || { echo "second-reviewer: no list of models in $here/reader-models.tsv" >&2; return 2; }
  case "$own" in ''|himmel|other-family|off) ;; *) row="$own $row" ;; esac
  for m in $row; do
    case " $* " in *" $m "*) continue ;; esac
    kind="other family"
    [ "${m%%-*}" != "$family" ] || kind="same family"
    [ "$setting $kind" != "other-family same family" ] || continue
    echo "$m $kind"
    return 0
  done
  if [ "$setting" = other-family ]; then
    echo "second-reviewer: this project lets only a model of another family than $family read the change, and none could. Do not wait: tell the user to add an agent of another family or to choose again who reads (himmel.secondReviewer)." >&2
  else
    echo "second-reviewer: every model was tried, so nobody has read this change. Do not wait: tell the user." >&2
  fi
  return 1
}

record() {
  local branch="$1" commit="$2" model="$3" writer="$4" common
  model_ok "$model" || usage
  model_ok "$writer" || usage
  case "$branch" in *'"'*) usage ;; esac
  git check-ref-format "refs/heads/$branch" || usage
  [ "$(git rev-parse --verify -q "$commit^{commit}")" = "$commit" ] || { echo "second-reviewer: $commit is not a full commit of this project" >&2; return 2; }
  common="$(git rev-parse --path-format=absolute --git-common-dir)" || return 2
  printf '{"kind":"avail","ts":"%s","branch":"%s","head":"%s","model":"reader","status":"ok","artifact":"diff","perspective":"off","responding_model":"%s","writer_model":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$branch" "$commit" "$model" "$writer" >> "$common/cr-critic-scores.jsonl" || return 2
  echo "recorded: $model read $commit and left no open finding"
}

case "${1:-}" in
  setting) [ "$#" -eq 1 ] || usage; setting ;;
  next) [ "$#" -ge 2 ] || usage; shift; next_model "$@" ;;
  record) [ "$#" -eq 5 ] || usage; shift; record "$@" ;;
  *) usage ;;
esac
