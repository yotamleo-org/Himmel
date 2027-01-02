#!/usr/bin/env bash
set -uo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
# shellcheck source=../lib/git-clean.sh
. "$here/../lib/git-clean.sh" && git_env_scrub || exit 2
usage() {
  cat >&2 <<'EOF'
usage: code-review.sh settings
       code-review.sh set review cross-family|cross-family-only|off|<model>
       code-review.sh set judge auto|always|never
       code-review.sh set coderabbit show|hold|hold-and-wait|off
       code-review.sh coderabbit-state <pull request>
       code-review.sh setting
       code-review.sh next <model that wrote the change> [<model tried already>...]
       code-review.sh record <branch> <full commit> <model that read it> <model that wrote it>

settings  all settings as one JSON line; "from" is default, project or computer (an older setting of this computer that counts over the project)
set       writes into the project's git config as himmel.*; not set means cross-family, auto and show
coderabbit  show: its findings are shown and no merge waits. hold: an open finding holds the merge; without an answer (limit used up, not reachable) it goes on.
          hold-and-wait: without an answer it waits. off: CodeRabbit is not read
coderabbit-state  what CodeRabbit says about the pull request now, as one JSON line
setting   the review setting in one word
next      "off", or "<model> <other family|same family>"
record    notes for the merge check that the reader left no open finding
EOF
  exit 2
}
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
  { root="$(_load_dotenv_primary_for "$here/../..")" && load_dotenv --root "$root" CR_PROFILE; } 2>/dev/null || { echo "code-review: the older settings cannot be read" >&2; exit 2; }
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

rabbit_setting() {
  local mode row
  # shellcheck source=../lib/coderabbit-available.sh
  . "$here/../lib/coderabbit-available.sh" || return 2
  mode="$(cr_hold_mode "$PWD")"
  if [ "$mode" = broken ]; then echo "code-review: himmel.coderabbit is neither show, hold, hold-and-wait nor off" >&2; return 2; fi
  # shellcheck source=../lib/critics-config.sh
  . "$here/../lib/critics-config.sh" || return 2
  row="$(critics_config_resolve "$here/../cr" | jq -r '[.panel[] | select(.slug == "coderabbit") | .mode][0] // "none"')" || row=unknown
  case "$mode:$row" in
    off:*|unset:none|hold:none) mode=off ;;
    unset:*) mode=show ;;
    hold:hard) mode=hold-and-wait ;;
  esac
  printf '%s\n' "$mode"
}

rabbit_state() {
  local url owner name num head answer rest
  case "$1" in ''|*[!0-9]*) usage ;; esac
  # shellcheck source=../lib/coderabbit-signal.sh
  . "$here/../lib/coderabbit-signal.sh" || return 2
  url="$(gh pr view "$1" --json url,headRefOid --jq '"\(.url) \(.headRefOid)"')" || { echo "code-review: pull request $1 cannot be read" >&2; return 2; }
  head="${url#* }"; url="${url%% *}"; num="${url##*/}"; rest="${url%/pull/*}"; name="${rest##*/}"; rest="${rest%/*}"; owner="${rest##*/}"
  answer="$(cr_answer "$owner" "$name" "$num" "$head")" || answer='unreadable|||GitHub reads are paused to save quota'
  jq -cn --arg a "$answer" '($a | split("|")) as $p | {state: $p[0], reason: ($p[3:] | join("|")), until: (if $p[1] == "" then null else $p[1] end)}'
}

settings() {
  local own old review from=default judge rc=0 rabbit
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
  rabbit="$(rabbit_setting)" || return 2
  printf '{"review":"%s","from":"%s","judge":"%s","coderabbit":"%s"}\n' "$review" "$from" "$judge" "$rabbit"
}

set_one() {
  case "$1:$2" in
    review:*) model_ok "$2" || usage; git config --local himmel.codeReview "$2" || return 2 ;;
    judge:auto|judge:always|judge:never) git config --local himmel.codeReviewJudge "$2" || return 2 ;;
    coderabbit:show|coderabbit:hold|coderabbit:hold-and-wait|coderabbit:off)
      git config --local himmel.coderabbit "$2" || return 2
      git config --local --unset himmel.coderabbitRequired || [ "$?" -eq 5 ] || return 2 ;;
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
  [ "$(git rev-parse --verify -q "$2^{commit}")" = "$2" ] || { echo "code-review: $2 is not a full commit of this project" >&2; return 2; }
  bash "$here/record-review.sh" reader "$@"
}

case "${1:-}" in
  settings) [ "$#" -eq 1 ] || usage; settings ;;
  set) [ "$#" -eq 3 ] || usage; set_one "$2" "$3" ;;
  coderabbit-state) [ "$#" -eq 2 ] || usage; rabbit_state "$2" ;;
  setting) [ "$#" -eq 1 ] || usage; setting ;;
  next) [ "$#" -ge 2 ] || usage; shift; next_model "$@" ;;
  record) [ "$#" -eq 5 ] || usage; shift; record "$@" ;;
  *) usage ;;
esac
