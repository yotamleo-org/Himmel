#!/usr/bin/env bash
# Usage: code-review.sh settings | set review|judge|coderabbit <value> | setting | next <model that wrote the change> [<model tried already>...] | record <branch> <full commit> <model that read it> <model that wrote it>
# setting prints cross-family, cross-family-only, off or a model name; next prints "off", or "<model> <other family|same family>"; record notes that the reader left no open finding.
# settings prints all of them as one JSON line; from says where the review setting comes from: default, project or computer (an older setting of this computer that counts over the project).
# set review cross-family|cross-family-only|off|<model>, set judge auto|always|never, set coderabbit off|best-effort|required. They stand in the project's git config as himmel.*; not set means cross-family, auto and off.
set -uo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
usage() { sed -n '2,5s/^# //p' "${BASH_SOURCE[0]}" >&2; exit 2; }
model_ok() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/:-]*$ ]]; }

own_setting() {
  local value rc=0
  value="$(git config --local --get himmel.codeReview)" || rc=$?
  [ "$rc" -le 1 ] || { echo "code-review: the setting himmel.codeReview cannot be read" >&2; return 2; }
  [ -z "$value" ] || model_ok "$value" || { echo "code-review: himmel.codeReview is neither cross-family, cross-family-only, off nor a model name" >&2; return 2; }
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
  load_policy --root "$root" CR_REQUIRE_CROSS_MODEL 2>/dev/null || { echo "code-review: CR_REQUIRE_CROSS_MODEL in ~/.himmel/config.json cannot be read" >&2; exit 2; }
  rc=0
  list="$(critics_config_resolve "$here/../cr")" || rc=$?
  case "$rc" in
    0) case "$list" in *'"review":"no_code_review"'*) echo off; exit 0 ;; esac ;;
    3) ;;
    *) exit 2 ;;
  esac
  case "$(printf '%s' "${CR_REQUIRE_CROSS_MODEL:-}" | tr '[:upper:]' '[:lower:]')" in 1|true|on|yes) echo cross-family-only ;; esac
)

setting() {
  local own old
  own="$(own_setting)" || return 2
  old="$(older_settings)" || return 2
  if [ "$old" = cross-family-only ]; then echo cross-family-only
  elif [ -n "$own" ]; then echo "$own"
  else echo "${old:-cross-family}"
  fi
}

flag_on() {
  local value rc=0
  value="$(git config --local --bool --get "$1")" || rc=$?
  [ "$rc" -le 1 ] || { echo "code-review: the setting $1 cannot be read" >&2; return 2; }
  [ "$value" = true ] && echo yes
  return 0
}

settings() {
  local own old review from=default judge rc=0 rabbit=off on must
  own="$(own_setting)" || return 2
  old="$(older_settings)" || return 2
  review="$(setting)" || return 2
  if [ "$old" = cross-family-only ]; then from=computer
  elif [ -n "$own" ]; then from=project
  elif [ -n "$old" ]; then from=computer
  fi
  judge="$(git config --local --get himmel.codeReviewJudge)" || rc=$?
  [ "$rc" -le 1 ] || { echo "code-review: the setting himmel.codeReviewJudge cannot be read" >&2; return 2; }
  case "${judge:=auto}" in auto|always|never) ;; *) echo "code-review: himmel.codeReviewJudge is neither auto, always nor never" >&2; return 2 ;; esac
  on="$(flag_on himmel.coderabbit)" || return 2
  must="$(flag_on himmel.coderabbitRequired)" || return 2
  if [ -n "$on" ]; then rabbit=best-effort; [ -z "$must" ] || rabbit=required; fi
  printf '{"review":"%s","from":"%s","judge":"%s","coderabbit":"%s"}\n' "$review" "$from" "$judge" "$rabbit"
}

set_one() {
  local rabbit=true must=false
  case "$1:$2" in
    review:*) model_ok "$2" || usage; git config --local himmel.codeReview "$2" || return 2 ;;
    judge:auto|judge:always|judge:never) git config --local himmel.codeReviewJudge "$2" || return 2 ;;
    coderabbit:off|coderabbit:best-effort|coderabbit:required)
      [ "$2" != off ] || rabbit=false
      [ "$2" != required ] || must=true
      git config --local himmel.coderabbit "$rabbit" && git config --local himmel.coderabbitRequired "$must" || return 2 ;;
    *) usage ;;
  esac
  settings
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
  [ -n "$row" ] || { echo "code-review: no list of models in $here/reader-models.tsv" >&2; return 2; }
  case "$own" in ''|cross-family|cross-family-only|off) ;; *) row="$own $row" ;; esac
  for m in $row; do
    case " $* " in *" $m "*) continue ;; esac
    kind="other family"
    [ "${m%%-*}" != "$family" ] || kind="same family"
    [ "$setting $kind" != "cross-family-only same family" ] || continue
    echo "$m $kind"
    return 0
  done
  if [ "$setting" = cross-family-only ]; then
    echo "code-review: himmel.codeReview is cross-family-only, and no model of another family than $family could review this change. Do not wait: tell the user to add an agent of another family or to change the setting." >&2
  else
    echo "code-review: every model was tried, so nobody has reviewed this change. Do not wait: tell the user." >&2
  fi
  return 1
}

record() {
  local branch="$1" commit="$2" model="$3" writer="$4" common
  model_ok "$model" || usage
  model_ok "$writer" || usage
  case "$branch" in *'"'*) usage ;; esac
  git check-ref-format "refs/heads/$branch" || usage
  [ "$(git rev-parse --verify -q "$commit^{commit}")" = "$commit" ] || { echo "code-review: $commit is not a full commit of this project" >&2; return 2; }
  common="$(git rev-parse --path-format=absolute --git-common-dir)" || return 2
  printf '{"kind":"avail","ts":"%s","branch":"%s","head":"%s","model":"reader","status":"ok","artifact":"diff","perspective":"off","responding_model":"%s","writer_model":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$branch" "$commit" "$model" "$writer" >> "$common/cr-critic-scores.jsonl" || return 2
  echo "recorded: $model read $commit and left no open finding"
}

case "${1:-}" in
  settings) [ "$#" -eq 1 ] || usage; settings ;;
  set) [ "$#" -eq 3 ] || usage; set_one "$2" "$3" ;;
  setting) [ "$#" -eq 1 ] || usage; setting ;;
  next) [ "$#" -ge 2 ] || usage; shift; next_model "$@" ;;
  record) [ "$#" -eq 5 ] || usage; shift; record "$@" ;;
  *) usage ;;
esac
