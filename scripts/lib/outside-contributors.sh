# shellcheck shell=bash
# scripts/lib/outside-contributors.sh — sourced by ready-check item 16.
#
# outside_contributor_allowed <login> <node-id>

_oc_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi 2>/dev/null | cut -d' ' -f1
}

outside_origin_matches() {
  local LC_ALL=C url slug host='[A-Za-z0-9._-]+' user='([A-Za-z0-9._-]+@)?' prefix
  local value count=0
  url=""
  while IFS= read -r -d '' value; do
    count=$((count + 1))
    url="$value"
  done < <(git config -z --get-all remote.origin.url)
  if [ "$count" -gt 1 ]; then
    echo "the target's origin has $count URLs; exactly one is required" >&2
    return 1
  fi
  prefix="(https://$host/|ssh://$user$host(:[0-9]+)?/|$user$host:)"
  if [[ "$url" =~ ^${prefix}[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    slug="${url#"${BASH_REMATCH[1]}"}"
    slug="${slug%.git}"
    if [[ "$1" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] && LC_ALL=C grep -Fxi -- "$1" <<< "$slug" >/dev/null; then
      return 0
    fi
  elif [[ "$url" == *@* || "$url" == *[[:cntrl:]]* ]]; then
    url="invalid URL"
  fi
  echo "the target's origin ($url) is not $1, the repository gh resolves" >&2
  return 1
}

outside_approvals_apply() {
  local target_dir anchor_dir
  target_dir=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  anchor_dir=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [ -n "$target_dir" ] && [ "$target_dir" = "$anchor_dir" ]
}

outside_contributor_allowed() {
  local login="${1:-}" id="${2:-}" list="$HOME/.himmel/outside-contributors.json"
  [ -n "$login" ] && [ -n "$id" ] && [ -r "$list" ] || return 1
  jq -e --arg l "$login" --arg i "$id" \
    'type == "array" and any(.[]; type == "object" and .login == $l and .id == $i)' "$list" >/dev/null 2>&1 || return 1
}

outside_audit_passed() {
  local pr="${1:-}" head="${2:-}" branch="${3:-}" anchor persp psha gcd ledger row report rsha
  [[ "$pr" =~ ^[1-9][0-9]*$ ]] && [[ "$head" =~ ^[0-9a-f]{40}$ ]] && [ -n "$branch" ] || return 1
  anchor=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd) || return 1
  persp="$anchor/scripts/handover/perspectives/outside-security.md"
  [ -f "$persp" ] && [ -r "$persp" ] || return 1
  psha=$(_oc_sha256 "$persp")
  [[ "$psha" =~ ^[0-9a-f]{64}$ ]] || return 1
  gcd=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  ledger="$gcd/cr-critic-scores.jsonl"
  [ -r "$ledger" ] || return 1
  row=$(jq -nRr --argjson pr "$pr" --arg h "$head" --arg b "$branch" --arg ps "$psha" '
      [inputs | fromjson? | select(type == "object" and .kind == "security-audit")] as $r
      | if any($r[]; .pr == $pr and .head == $h and .verdict == "fail") then empty
        else ([$r[] | select(.pr == $pr and .head == $h and .branch == $b and .status == "ok")] | last)
          | select(. != null and .perspective_sha256 == $ps and (.verdict == "pass" or .verdict == "flagged")
                   and (.report | type == "string") and (.report_sha256 | type == "string"))
          | [.report, .report_sha256] | @tsv
        end' "$ledger" 2>/dev/null) || return 1
  [ -n "$row" ] || return 1
  report="${row%%$'\t'*}"; rsha="${row#*$'\t'}"
  [ -f "$report" ] && [ -r "$report" ] || return 1
  [ "$(_oc_sha256 "$report")" = "$rsha" ]
}

outside_pr_authorize() {
  local pr="${1:-}" head="${2:-}" used="${3:-}" anchor f login id branch oid mid ap="$HOME/.himmel/outside-pr-approvals.jsonl"
  local -a ghc
  [[ "$pr" =~ ^[1-9][0-9]*$ ]] && [[ "$head" =~ ^[0-9a-f]{40}$ ]] && [[ "$used" =~ ^[0-9]+$ ]] || return 1
  anchor=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd) || return 1
  # shellcheck source=timeout-bin.sh
  . "$anchor/scripts/lib/timeout-bin.sh" 2>/dev/null || return 1
  [ -n "${_TIMEOUT_BIN:-}" ] || return 1
  if [ -f "$anchor/scripts/lib/gh-read.sh" ]; then ghc=(bash "$anchor/scripts/lib/gh-read.sh"); else ghc=(gh); fi
  f=$("$_TIMEOUT_BIN" -k 5 20 "${ghc[@]}" pr view "$pr" --json author,headRefName,headRefOid 2>/dev/null \
    | jq -er 'select(type == "object") | [.author.login, .author.id, .headRefName, .headRefOid]
        | select(all(.[]; type == "string" and length > 0 and (test("[\t\n]") | not))) | @tsv' 2>/dev/null) || return 1
  IFS=$'\t' read -r login id branch oid <<< "$f"
  [ -n "$login" ] && [ -n "$id" ] && [ -n "$branch" ] && [ "$oid" = "$head" ] || return 1
  if [ "$used" -lt 3 ] && outside_contributor_allowed "$login" "$id"; then
    echo allowlist
    return 0
  fi
  outside_approvals_apply "$anchor" || return 1
  [ -r "$ap" ] || return 1
  mid=$(jq -nRr --argjson pr "$pr" --arg h "$head" '
      [inputs | fromjson? | select(type == "object" and .pr == $pr and .head == $h and .stage == "review")]
      | last | select(. != null and .message_id != null) | (.message_id | tostring)' "$ap" 2>/dev/null) || return 1
  [ -n "$mid" ] || return 1
  outside_contributor_allowed "$login" "$id" || outside_audit_passed "$pr" "$head" "$branch" || return 1
  echo "approval:$mid"
}

outside_pr_merge_base() {
  local pr="${1:-}" base="${2:-}" mb anchor
  [[ "$pr" =~ ^[1-9][0-9]*$ ]] && [ -n "$base" ] && git check-ref-format "refs/heads/$base" >/dev/null 2>&1 || return 1
  case "$base" in -*|*..*) return 1 ;; esac
  anchor=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd) || return 1
  # shellcheck source=timeout-bin.sh
  . "$anchor/scripts/lib/timeout-bin.sh" 2>/dev/null || return 1
  [ -n "${_TIMEOUT_BIN:-}" ] || return 1
  "$_TIMEOUT_BIN" -k 5 60 git fetch -q --no-write-fetch-head origin "+refs/heads/$base:refs/remotes/origin/$base" >/dev/null 2>&1 || return 1
  mb=$(git merge-base "refs/remotes/origin/$base" "refs/himmel/outside/$pr" 2>/dev/null) || return 1
  [[ "$mb" =~ ^[0-9a-f]{40}$ ]] || return 1
  printf '%s\n' "$mb"
}

# shellcheck disable=SC2018,SC2019  # ASCII folding on purpose, never by locale: the same bytes fold the same on every station
outside_branch_collides() {
  local want heads h
  want=$(printf '%s' "${1:-}" | LC_ALL=C tr 'A-Z' 'a-z')
  heads=$(git for-each-ref --format='%(refname:lstrip=2)' refs/heads/ 2>/dev/null) || return 2
  heads=$(printf '%s\n' "$heads" | LC_ALL=C tr 'A-Z' 'a-z')
  while IFS= read -r h; do
    [ "$h" = "$want" ] && return 0
  done <<< "$heads"
  return 1
}

author_class() {
    (
        unset TICKET_ID_INTERNAL_AUTHORS_FILE
        # shellcheck source=ticket-id-internal.sh
        . "$(dirname "${BASH_SOURCE[0]}")/ticket-id-internal.sh" 2>/dev/null || exit 2
        ticket_id_author_class "$1"
    ) >/dev/null 2>&1
    echo "$?"
}

outside_pr_of() {
    local f fork bot login
    f=$(printf '%s' "$1" | jq -er '.[0] | select((.isCrossRepository | type) == "boolean" and (.authorIsBot | type) == "boolean")
        | "\(.isCrossRepository) \(.authorIsBot) \(.author // "")"' 2>/dev/null) || return 2
    read -r fork bot login <<< "$f"
    if [ "$fork" = true ] || [ -z "$login" ]; then echo yes
    elif [ "$bot" = true ]; then echo no
    elif printf '%s' "$login" | grep -qixE 'dependabot(\[bot\])?'; then echo yes
    elif [ "$(author_class "$login")" = 1 ]; then echo no
    else echo yes
    fi
}
