#!/usr/bin/env bash
# coderabbit-signal.sh — the ONE reader for "what did CodeRabbit say about this SHA?"

if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
_crs_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_crs_gh() {
    if [ -n "${GH_CMD:-}" ]; then "$GH_CMD" "$@"; return $?; fi
    if declare -F gh >/dev/null 2>&1; then gh "$@"; return $?; fi
    if ! declare -F gh_read >/dev/null 2>&1; then
        # shellcheck source=scripts/lib/gh-read.sh
        # shellcheck disable=SC1091
        . "$_crs_dir/gh-read.sh" 2>/dev/null || { gh "$@"; return $?; }
    fi
    gh_read "$@"
}

cr_signal_bot_id()  { printf '%s\n' "${CR_BOT_USER_ID:-136622811}"; }
cr_signal_context() { printf '%s\n' "${CR_STATUS_CONTEXT:-CodeRabbit}"; }

_CRS_SKIP_RE="${CR_SKIP_DESC_RE:-skipped|reviews? (are|is) disabled|review disabled|rate.?limit}"

_CRS_OK_RE="${CR_OK_DESC_RE:-^(review completed|no review changes requested)$}"

cr_signal_state() {
    local probe
    probe=$(cr_signal_probe "$@") || return $?
    printf '%s\n' "${probe%% *}"
}

cr_signal_description() {
    local owner="$1" name="$2" sha="$3"
    local uid ctx
    uid=$(cr_signal_bot_id)
    ctx=$(cr_signal_context)

    if [ -z "$owner" ] || [ -z "$name" ] || [ -z "$sha" ]; then return 1; fi
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac

    local json
    json=$(_crs_gh api "repos/$owner/$name/commits/$sha/statuses?per_page=100" 2>/dev/null) || return 1

    local kind
    kind=$(printf '%s' "$json" | jq -r 'if type=="array" then "array" else empty end' 2>/dev/null || true)
    [ "$kind" = "array" ] || return 1

    printf '%s\n' "$(printf '%s' "$json" | jq -r --arg ctx "$ctx" --argjson uid "$uid" '
        [ .[]?
          | select(.creator.id == $uid)
          | select(.creator.type == "Bot")
          | select(.context == $ctx)
        ] | first | (.description // "")' 2>/dev/null || true)"
    return 0
}

cr_signal_probe() {
    local owner="$1" name="$2" sha="$3"
    local uid ctx
    uid=$(cr_signal_bot_id)
    ctx=$(cr_signal_context)

    if [ -z "$owner" ] || [ -z "$name" ] || [ -z "$sha" ]; then return 1; fi
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac

    local json
    json=$(_crs_gh api "repos/$owner/$name/commits/$sha/statuses?per_page=100" 2>/dev/null) || { [ $? -ne 75 ] || return 75; return 1; }

    local kind
    kind=$(printf '%s' "$json" | jq -r 'if type=="array" then "array" else empty end' 2>/dev/null || true)
    [ "$kind" = "array" ] || return 1

    local pair state created
    pair=$(printf '%s' "$json" | jq -r --arg ctx "$ctx" --argjson uid "$uid" --arg skip "$_CRS_SKIP_RE" --arg ok "$_CRS_OK_RE" '
        [ .[]?
          | select(.creator.id == $uid)
          | select(.creator.type == "Bot")
          | select(.context == $ctx)
        ] | first
          | if . == null then "absent "
            else
              ( if (.state == "success")
                   and ( (((.description // "") | test($skip; "i")))
                         or ((((.description // "") | test($ok; "i"))) | not) )
                then "skipped" else .state end ) as $s
              | "\($s) \(.created_at // "")"
            end' 2>/dev/null || true)

    state=${pair%% *}
    created=${pair#* }

    if [ "$state" = "absent" ]; then
        local count
        count=$(printf '%s' "$json" | jq -r 'length' 2>/dev/null || true)
        case "$count" in
            ''|*[!0-9]*) return 1 ;;
        esac
        if [ "$count" -ge 100 ] 2>/dev/null; then
            printf 'paged \n'
            return 0
        fi
    fi

    case "$state" in
        success|pending|failure|error|absent|skipped)
            printf '%s %s\n' "$state" "$created"
            return 0 ;;
        *) return 1 ;;
    esac
}

cr_signal_rate_limit() {
    local owner="$1" name="$2" pr="$3" sha="$4"
    local uid desc commit since comments
    uid=$(cr_signal_bot_id)
    if [ -z "$owner" ] || [ -z "$name" ] || [ -z "$pr" ] || [ -z "$sha" ]; then return 1; fi
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac
    case "$pr" in *[!0-9]*) return 1 ;; esac

    desc=$(cr_signal_description "$owner" "$name" "$sha") || return 1
    if grep -qiE 'rate.?limit' < <(printf '%s' "$desc"); then
        printf 'rate_limited\n'; return 0
    fi

    commit=$(_crs_gh api "repos/$owner/$name/commits/$sha" 2>/dev/null) || return 1
    since=$(printf '%s' "$commit" | jq -r '.commit.committer.date // empty' 2>/dev/null) || return 1
    [ -n "$since" ] || return 1
    comments=$(_crs_gh api "repos/$owner/$name/issues/$pr/comments?per_page=100&since=$since" 2>/dev/null) || return 1
    printf '%s' "$comments" | jq -r --arg d "$since" --argjson uid "$uid" '
        if type != "array" then error("not an array") else . end
        | ([ .[] | select(.created_at >= $d)
                 | select((.body // "") | test("@coderabbitai\\s+review"; "i")) ]
           | sort_by(.created_at) | first | .created_at // $d) as $t
        | if any(.[]; .user.id == $uid and .created_at >= $t
                      and ((.body // "") | test("Rate Limit Exceeded"; "i")))
          then "rate_limited" else empty end' 2>/dev/null || return 1
    return 0
}
