#!/usr/bin/env bash
set -uo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
# shellcheck source=../lib/git-clean.sh
. "$here/../lib/git-clean.sh" && git_env_scrub || exit 2
usage() {
  cat >&2 <<'EOF'
usage: code-review.sh settings
       code-review.sh set review cross-family|cross-family-only|off|<measured model>
       code-review.sh own <file> <model, or - for the one in the file> reader|judge
       code-review.sh own off
       code-review.sh models
       code-review.sh set judge auto|always|never
       code-review.sh set coderabbit off|best-effort|required
       code-review.sh setting
       code-review.sh next <model that wrote the change> [<model tried already>...]
       code-review.sh record <branch> <full commit> <model that read it> <model that wrote it>

settings  all settings as one JSON line; "from" is default, project or computer (an older setting of this computer that counts over the project)
set       writes into the project's git config as himmel.*; not set means cross-family, auto and off
own       a reviewer of your own, for this project: an agent file of Claude Code or Codex, or a skill
models    one JSON line: the order that is used here for each family that writes, the measured models, and those T3 Code offers here
setting   the review setting in one word
next      "off", "<model> <other family|same family>", or "own <model> <other family|same family>"
record    notes for the merge check that the reader left no open finding
EOF
  exit 2
}
model_ok() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/:-]*$ ]]; }

measured() { awk -F'\t' -v m="$1" '!/^#/ && $1 == m { f = 1 } END { exit !f }' "$here/measured-models.tsv"; }
review_ok() { case "$1" in cross-family|cross-family-only|off) ;; *) model_ok "$1" && measured "$1" ;; esac; }
unmeasured() { echo "code-review: Himmel has not measured the model $1 as a reviewer. Measured ones: code-review.sh models. For any other model, name a reviewer file of your own: code-review.sh own <file> $1 reader" >&2; }

own_setting() {
  local value rc=0
  value="$(git config --local --get himmel.codeReview)" || rc=$?
  [ "$rc" -le 1 ] || { echo "code-review: the setting himmel.codeReview cannot be read" >&2; return 2; }
  [ -z "$value" ] || model_ok "$value" || { echo "code-review: himmel.codeReview is neither cross-family, cross-family-only, off nor a model name" >&2; return 2; }
  [ -z "$value" ] || review_ok "$value" || { unmeasured "$value"; return 2; }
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

flag_on() {
  local value rc=0
  value="$(git config --local --bool --get "$1")" || rc=$?
  [ "$rc" -le 1 ] || { echo "code-review: the setting $1 cannot be read" >&2; return 2; }
  [ "$value" = true ] && echo yes
  return 0
}

own_part() {
  local key rc
  for key in File Model For; do
    rc=0
    git config --local --get "himmel.reviewer$key" || rc=$?
    [ "$rc" -ne 1 ] || echo
    [ "$rc" -le 1 ] || { echo "code-review: the setting himmel.reviewer$key cannot be read" >&2; return 2; }
  done
}

set_own() {
  local key found model="${2:-}"
  if [ "$1" = off ]; then
    for key in File Model For; do
      git config --local --unset-all "himmel.reviewer$key"; [ "$?" -le 5 ] || return 2
    done
  else
    case "${3:-}" in reader|judge) ;; *) usage ;; esac
    case "$1$model" in *[\"\\]*|*$'\n'*) echo "code-review: a quote, a backslash or a line break in the path is not possible" >&2; return 2 ;; esac
    [ "$model" != - ] || model=""
    found="$(python3 "$here/own-review.py" check "$1" ${model:+"$model"})" || return 2
    git config --local himmel.reviewerFile "$1" && git config --local himmel.reviewerModel "$found" && git config --local himmel.reviewerFor "$3" || return 2
  fi
  settings
}

settings() {
  local own old review from=default judge rc=0 rabbit=off on must part mine=null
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
  part="$(own_part)" || return 2
  { read -r own; read -r on; read -r must; } <<< "$part"
  [ -z "$own" ] || mine="{\"file\":\"$own\",\"model\":\"$on\",\"for\":\"$must\"}"
  printf '{"review":"%s","from":"%s","judge":"%s","coderabbit":"%s","own":%s}\n' "$review" "$from" "$judge" "$rabbit" "$mine"
}

set_one() {
  local rabbit=true must=false
  case "$1:$2" in
    review:*) model_ok "$2" || usage; review_ok "$2" || { unmeasured "$2"; return 2; }; git config --local himmel.codeReview "$2" || return 2 ;;
    judge:auto|judge:always|judge:never) git config --local himmel.codeReviewJudge "$2" || return 2 ;;
    coderabbit:off|coderabbit:best-effort|coderabbit:required)
      [ "$2" != off ] || rabbit=false
      [ "$2" != required ] || must=true
      git config --local himmel.coderabbit "$rabbit" && git config --local himmel.coderabbitRequired "$must" || return 2 ;;
    *) usage ;;
  esac
  settings
}

families() {
  node -e 'const { familyOf } = require(process.argv[1]); for (const m of process.argv.slice(2)) { const id = m.replace(/^own:/, ""), f = familyOf(id); console.log(m, f || id.split("-")[0], f ? "known" : "unknown"); }' "$here/../lib/model-family.cjs" "$@"
}

order() {
  local writer="$1" setting="$2" own row="" key models m list wrote="" sure=known family known kind names
  own="$(own_setting)" || return 2
  while IFS=$'\t' read -r key models; do
    if [ "$key" = "${writer%%-*}" ] || { [ "$key" = '*' ] && [ -z "$row" ]; }; then row="$models"; fi
  done < "$here/reader-models.tsv"
  [ -n "$row" ] || { echo "code-review: no list of models in $here/reader-models.tsv" >&2; return 2; }
  case "$own" in ''|cross-family|cross-family-only|off) ;; *) row=" $row "; row="$own ${row/ $own / }" ;; esac
  m="$(git config --local --get himmel.reviewerModel)"
  if [ -n "$m" ] && [ "$(git config --local --get himmel.reviewerFor)" = reader ]; then row="own:$m $row"; fi
  read -r -a names <<< "$row"
  list="$(families "$writer" "${names[@]}")" || return 2
  while read -r m family known; do
    if [ -z "$wrote" ]; then wrote="$family" sure="$known"; continue; fi
    kind="other family"
    [ "$family" != "$wrote" ] || kind="same family"
    [ "$setting" != cross-family-only ] || [ "$kind $known $sure" = "other family known known" ] || continue
    case "$m" in own:*) echo "own ${m#own:} $kind" ;; *) echo "$m $kind" ;; esac
  done <<< "$list"
}

next_model() {
  local writer="$1" setting list line
  shift
  setting="$(setting)" || return 2
  if [ "$setting" = off ]; then echo off; return 0; fi
  list="$(order "$writer" "$setting")" || return 2
  while read -r line; do
    [ -n "$line" ] || continue
    case " $* " in *" ${line%% *} "*) continue ;; esac
    echo "$line"
    return 0
  done <<< "$list"
  if [ "$setting" = cross-family-only ]; then
    echo "code-review: himmel.codeReview is cross-family-only, and no model of another family than ${writer%%-*} could review this change. Do not wait: tell the user to add an agent of another family or to change the setting." >&2
  else
    echo "code-review: every model was tried, so nobody has reviewed this change. Do not wait: tell the user." >&2
  fi
  return 1
}

models() {
  local setting family list line rest all=""
  setting="$(setting)" || return 2
  if [ "$setting" != off ]; then
    while IFS=$'\t' read -r family rest; do
      case "$family" in '#'*|'*'|'') continue ;; esac
      list="$(order "$family" "$setting")" || return 2
      while read -r line; do all+="$family $line"$'\n'; done <<< "$list"
    done < "$here/reader-models.tsv"
  fi
  python3 "$here/own-review.py" models <<< "$all"
}

record() {
  [ "$(git rev-parse --verify -q "$2^{commit}")" = "$2" ] || { echo "code-review: $2 is not a full commit of this project" >&2; return 2; }
  bash "$here/record-review.sh" reader "$@"
}

case "${1:-}" in
  settings) [ "$#" -eq 1 ] || usage; settings ;;
  set) [ "$#" -eq 3 ] || usage; set_one "$2" "$3" ;;
  own) [ "$#" -eq 4 ] || [ "$*" = "own off" ] || usage; shift; set_own "$@" ;;
  models) [ "$#" -eq 1 ] || usage; models ;;
  setting) [ "$#" -eq 1 ] || usage; setting ;;
  next) [ "$#" -ge 2 ] || usage; shift; next_model "$@" ;;
  record) [ "$#" -eq 5 ] || usage; shift; record "$@" ;;
  *) usage ;;
esac
