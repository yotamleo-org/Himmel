#!/usr/bin/env bash

_prc_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=prim.sh
. "$_prc_dir/prim.sh"
if ! { [ -r "$_prc_dir/../hooks/lib/hook-jq.sh" ] && . "$_prc_dir/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "pr-poll-own-comment.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

_prc_append() { printf '%s' "$2" >> "$1"; }

_prc_ids() {
  local input="$1" trimmed
  trimmed=$(printf '%s' "$input" | tr -d '[:space:]')
  case "$trimmed" in
    '') return 0 ;;
    '{'*|'['*)
      if command -v jq >/dev/null 2>&1; then
        printf '%s' "$input" | jq -r '(if type=="array" then .[] else . end) | select(type=="object") | (.id, .node_id) | select(. != null) | tostring' 2>/dev/null
      fi
      return 0
      ;;
  esac
  if grep -Eq '^[0-9]+$|^(IC|PRR|PRRC|PRRT|MDEy|MDI0|MDE3)[A-Za-z0-9_=-]{4,}$' <<<"$trimmed"; then
    printf '%s\n' "$trimmed"
    return 0
  fi
  printf '%s\n' "$input" | grep -Eo '#issuecomment-[0-9]+|#pullrequestreview-[0-9]+|#discussion_r[0-9]+|/issues/comments/[0-9]+|/pulls/comments/[0-9]+' | grep -Eo '[0-9]+$'
}

pr_poll_record_own_comment() {
  local input="${1:-}" source="${2:-}" pr="${3:-}" dir ledger lock ids id now rows="" tab
  tab=$(printf '\t')
  source=$(printf '%s' "$source" | tr -d '\t\r\n')
  pr=$(printf '%s' "$pr" | tr -d '\t\r\n')
  if [ -n "${PR_POLL_STATE_DIR:-}" ]; then
    dir="$PR_POLL_STATE_DIR"
  elif [ -n "${HOME:-}" ]; then
    dir="$HOME/.himmel/state/pr-poll"
  else
    echo "pr-poll-own-comment: neither PR_POLL_STATE_DIR nor HOME is set" >&2
    return 1
  fi
  ids=$(_prc_ids "$input" | grep -E '^([0-9]+|[A-Za-z0-9_=-]{8,})$' | awk '!s[$0]++')
  if [ -z "$ids" ]; then
    echo "pr-poll-own-comment: no comment id found in input" >&2
    return 1
  fi
  ledger="$dir/own-comments.tsv"
  lock="$dir/own-comments.lock"
  if [ -L "$dir" ]; then
    echo "pr-poll-own-comment: refusing symlinked state dir $dir" >&2
    return 1
  fi
  (umask 077 && mkdir -p "$dir") || return 1
  if [ -L "$ledger" ] || [ -L "$lock" ]; then
    echo "pr-poll-own-comment: refusing symlinked ledger or lock in $dir" >&2
    return 1
  fi
  chmod 700 "$dir" || return 1
  if [ -e "$ledger" ]; then chmod 600 "$ledger" || return 1; fi
  now=$(date +%s)
  while IFS= read -r id; do
    rows="${rows}${id}${tab}${now}${tab}${source}${tab}${pr}
"
  done <<EOF_IDS
$ids
EOF_IDS
  (umask 077 && with_lock "$lock" _prc_append "$ledger" "$rows") || {
    echo "pr-poll-own-comment: could not append to $ledger" >&2
    return 1
  }
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -u
  case "${1:-}" in
    record)
      shift
      [ "${1:-}" = "--json" ] && shift
      pr_poll_record_own_comment "${1:-}" "${2:-}" "${3:-}"
      exit $?
      ;;
    *)
      echo "usage: pr-poll-own-comment.sh record [--json] <input> [source] [pr]" >&2
      exit 2
      ;;
  esac
fi
