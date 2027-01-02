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

_CRS_OK_RE="${CR_OK_DESC_RE:-^(review completed|review approved|finished|no review changes requested)$}"
_CRS_APP_ID=347564
_CRS_LIMIT_RE='rate limited by coderabbit[.]ai|Review limit reached|Rate Limit Exceeded'
_CRS_FIRST_SIGN_S=300
_CRS_LONGEST_S=1500

cr_signal_state() {
    local probe
    probe=$(cr_signal_probe "$@") || return $?
    printf '%s\n' "${probe%% *}"
}

_crs_rows() {
    local owner="$1" name="$2" sha="$3" uid ctx json rows
    uid=$(cr_signal_bot_id)
    ctx=$(cr_signal_context)

    if [ -z "$owner" ] || [ -z "$name" ] || [ -z "$sha" ]; then return 1; fi
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac

    json=$(_crs_gh api "repos/$owner/$name/commits/$sha/statuses?per_page=100" 2>/dev/null) || { [ $? -ne 75 ] || return 75; return 1; }
    rows=$(printf '%s' "$json" | jq -ce --arg ctx "$ctx" --argjson uid "$uid" '
        if type != "array" then error("not an array") else . end
        | length as $n
        | [ .[]?
            | select(.creator.id == $uid)
            | select(.creator.type == "Bot")
            | select(.context == $ctx)
            | {state, description: (.description // ""), created_at: (.created_at // "")} ]
        | if length == 0 and $n >= 100 then [{state: "paged", description: "", created_at: ""}] else . end' 2>/dev/null) || return 1
    if [ "$rows" = "[]" ]; then
        json=$(_crs_gh api "repos/$owner/$name/commits/$sha/check-runs?check_name=$ctx&filter=latest&per_page=100" 2>/dev/null) || { [ $? -ne 75 ] || return 75; return 1; }
        rows=$(printf '%s' "$json" | jq -ce --arg ctx "$ctx" --argjson app "$_CRS_APP_ID" --arg ok "$_CRS_OK_RE" '
            [ .check_runs[]
              | select(.app.id == $app and .name == $ctx)
              | (.output.title // "") as $title
              | {created_at: (.started_at // ""), description: $title}
                + (if .status != "completed" then {state: "pending"}
                   elif .conclusion == "success" then {state: "success"}
                   elif .conclusion == "skipped" or .conclusion == "neutral" then
                     {state: "success"} + (if $title | test($ok; "i") then {description: "Review skipped"} else {} end)
                   elif .conclusion == "cancelled" then {state: "error"}
                   else {state: "failure"} end) ]
            | sort_by(.created_at) | reverse' 2>/dev/null) || return 1
    fi
    printf '%s\n' "$rows"
}

cr_signal_description() {
    local rows
    rows=$(_crs_rows "$1" "$2" "$3") || return 1
    printf '%s' "$rows" | jq -r 'first | .description // ""' 2>/dev/null
}

cr_signal_probe() {
    local rows pair state rc=0
    rows=$(_crs_rows "$1" "$2" "$3") || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
    pair=$(printf '%s' "$rows" | jq -r --arg skip "$_CRS_SKIP_RE" --arg ok "$_CRS_OK_RE" '
        first
        | if . == null then "absent "
          else
            ( if .state == "success"
                 and ((.description | test($skip; "i")) or (.description | test($ok; "i") | not))
              then "skipped" else .state end ) as $s
            | "\($s) \(.created_at)"
          end' 2>/dev/null || true)
    state=${pair%% *}
    case "$state" in
        success|pending|failure|error|absent|paged|skipped)
            printf '%s\n' "$pair"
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
    printf '%s' "$comments" | jq -r --arg d "$since" --argjson uid "$uid" --arg limit "$_CRS_LIMIT_RE" '
        if type != "array" then error("not an array") else . end
        | ([ .[] | select(.created_at >= $d)
                 | select((.body // "") | test("@coderabbitai\\s+review"; "i")) ]
           | sort_by(.created_at) | first | .created_at // $d) as $t
        | [ .[] | select(.user.id == $uid and (.updated_at // .created_at) >= $t
                        and ((.body // "") | test($limit; "i"))) ]
        | if length > 0 then "rate_limited" else empty end' 2>/dev/null || return 1
    return 0
}

_crs_bot_comments() {
    _crs_gh api "repos/$1/$2/issues/$3/comments?per_page=100" 2>/dev/null \
        | jq -c --argjson uid "$(cr_signal_bot_id)" '[.[] | select(.user.id == $uid)] | sort_by(.updated_at // .created_at) | reverse' 2>/dev/null
}

_crs_limit_until() {
    printf '%s' "$1" | jq -r --arg limit "$_CRS_LIMIT_RE" '
        [ .[] | select((.body // "") | test($limit; "i")) ] | first // empty
        | (.updated_at // .created_at | fromdateiso8601) as $at
        | (.body | capture("(?:available in|wait)[* ]+(?<t>[0-9]+ (?:hour|minute|second)s?(?:,? (?:and )?[0-9]+ (?:hour|minute|second)s?)*)"; "i").t)
        | [ scan("([0-9]+) (hour|minute|second)")
            | (.[0] | tonumber) * ({hour: 3600, minute: 60, second: 1}[.[1]]) ] | add
        | $at + . | strftime("%Y-%m-%dT%H:%MZ")' 2>/dev/null || true
}

_crs_suites() { _crs_gh api "repos/$1/$2/commits/$3/check-suites?per_page=100" 2>/dev/null; }

_crs_installed() { printf '%s' "$1" | jq -e --argjson app "$_CRS_APP_ID" 'any(.check_suites[]?; .app.id == $app)' >/dev/null 2>&1; }

cr_here() {
    local rows
    rows=$(_crs_rows "$1" "$2" "$3") || return 0
    [ "$rows" = "[]" ] || return 0
    _crs_installed "$(_crs_suites "$1" "$2" "$3")"
}

_crs_silent_for() {
    local suites="$4" pr
    pr=$(_crs_gh api "repos/$1/$2/pulls/$3" 2>/dev/null) || return 1
    printf '%s\n%s' "$suites" "$pr" | jq -rs '
        ([.[0].check_suites[]?.created_at] | min) as $push
        | [$push // .[1].created_at, .[1].created_at] | max | fromdateiso8601 | now - . | floor' 2>/dev/null
}

_crs_commented_lately() {
    _crs_gh api "search/issues?q=repo:$1/$2+type:pr+commenter:app/coderabbitai+updated:%3E$(jq -rn 'now - 2592000 | strftime("%Y-%m-%d")')&per_page=1" --jq .total_count 2>/dev/null
}

_crs_last_heads() {
    _crs_gh api "repos/$1/$2/pulls?state=all&sort=updated&direction=desc&per_page=3" --jq '.[].head.sha' 2>/dev/null
}

_crs_seen_lately() {
    local heads head rows
    [ "$(_crs_commented_lately "$1" "$2")" = 0 ] || return 0
    heads=$(_crs_last_heads "$1" "$2") || return 0
    while IFS= read -r head; do
        [ -n "$head" ] || continue
        rows=$(_crs_rows "$1" "$2" "$head" </dev/null) || return 0
        [ "$rows" = "[]" ] || return 0
    done <<<"$heads"
    return 1
}

cr_answer() {
    local owner="$1" name="$2" pr="$3" sha="$4" rows rc=0 state at desc age comments body word suites
    rows=$(_crs_rows "$owner" "$name" "$sha") || rc=$?
    [ "$rc" -ne 75 ] || return 75
    if [ "$rc" -ne 0 ]; then printf 'unreadable|||its answer could not be read from GitHub\n'; return 0; fi
    IFS='|' read -r state at desc <<<"$(printf '%s' "$rows" | jq -r 'first // {state: "absent"} | "\(.state)|\(.created_at // "")|\(.description // "" | gsub("[|[:cntrl:]]"; " "))"')"
    word=$(printf '%s' "$desc" | tr '[:upper:]' '[:lower:]')
    case "$state" in
        success)
            if jq -en --arg d "$desc" --arg ok "$_CRS_OK_RE" '$d | test($ok; "i")' >/dev/null; then printf 'reviewed|||it has reviewed this commit\n'; return 0; fi
            case "$word" in
                *'github rate limit'*|*fail*|*error*|*incomplete*|*'could not'*|*'not published'*|*'github unavailable'*)
                    printf 'failed||yes|its review ended with an error (%s)\n' "$desc"; return 0 ;;
                *rate?limit*|*ratelimit*|*'limit reached'*) state=limit ;;
                *exceed*limit*|*'too many files'*)
                    printf 'skipped|||it skipped this change: too many files\n'; return 0 ;;
                *'no files'*|*'no reviewable'*)
                    printf 'skipped|||it skipped this change: no files for it to review\n'; return 0 ;;
                *paused*) printf 'skipped||yes|it skipped this change: its reviews are paused on this pull request\n'; return 0 ;;
                *disabled*) printf 'skipped||yes|it skipped this change: its automatic reviews are off\n'; return 0 ;;
                *) state=skipped ;;
            esac ;;
        pending)
            age=$(jq -rn --arg at "$at" '$at | try (fromdateiso8601 | now - . | floor) catch ""')
            case "$age" in ''|*[!0-9]*) age=0 ;; esac
            if [ "$age" -gt "$_CRS_LONGEST_S" ]; then
                printf 'down||yes|it does not answer: its review started %s minutes ago and never ended\n' "$((age / 60))"
            else
                printf 'working|||it is still reviewing (started %s minutes ago)\n' "$((age / 60))"
            fi
            return 0 ;;
        failure|error)
            printf 'failed||yes|its review ended with an error%s\n' "${desc:+ ($desc)}"; return 0 ;;
    esac

    if [ "$state" != limit ] && [ "$(cr_signal_rate_limit "$owner" "$name" "$pr" "$sha")" = rate_limited ]; then state=limit; fi
    if [ "$state" = limit ] || [ "$state" = skipped ]; then comments=$(_crs_bot_comments "$owner" "$name" "$pr") || comments='[]'; fi
    case "$state" in
        paged)
            printf 'unreadable|||the commit has more than 100 status rows, and none of the newest 100 is from it\n'
            return 0 ;;
        limit)
            at=$(_crs_limit_until "$comments")
            printf 'limit|%s|yes|its review limit is used up%s\n' "$at" "${at:+, by its own words until about ${at/T/ }}"
            return 0 ;;
        skipped)
            body=$(printf '%s' "$comments" | jq -r 'first | .body // ""')
            case "$body" in
                *'Too many files'*|*'exceed the limit of'*) printf 'skipped||yes|it skipped this change: too many files\n' ;;
                *'skipped due to path filters'*|*'No files to review'*) printf 'skipped||yes|it skipped this change: no files for it to review\n' ;;
                *'Draft detected'*) printf 'skipped||yes|it skipped this change: the pull request is a draft\n' ;;
                *) printf 'skipped||yes|it skipped this change%s\n' "${desc:+ ($desc)}" ;;
            esac
            return 0 ;;
    esac

    age=""
    suites=$(_crs_suites "$owner" "$name" "$sha") && age=$(_crs_silent_for "$owner" "$name" "$pr" "$suites")
    case "$age" in
        ''|*[!0-9]*) printf 'unreadable|||its answer could not be read from GitHub\n'; return 0 ;;
    esac
    if [ "$age" -le "$_CRS_FIRST_SIGN_S" ]; then printf 'working|||it has not started yet (the commit is %s minutes old on GitHub)\n' "$((age / 60))"; return 0; fi
    if ! _crs_installed "$suites" && ! _crs_seen_lately "$owner" "$name"; then
        printf 'not-installed|||the CodeRabbit app is not installed on this repository, as far as can be seen: nothing from it on any pull request of the last 30 days\n'
    else
        printf 'down||yes|it does not answer: no sign of it %s minutes after the commit came to GitHub\n' "$((age / 60))"
    fi
}
