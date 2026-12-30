#!/usr/bin/env bash
# coderabbit-signal.sh — the ONE reader for "what did CodeRabbit say about this SHA?"
#
# WHY THIS EXISTS — the shape nobody checked:
# CodeRabbit publishes its verdict as a COMMIT STATUS, not a check-run.
# Verified live on 5 consecutive PRs (#1249/#1247/#1246/#1238/#1243):
#
#   gh api repos/OWNER/NAME/commits/<sha>/check-runs -> CodeRabbit count = 0
#   gh api repos/OWNER/NAME/commits/<sha>/statuses   -> CodeRabbit count = 3..5
#
# Every `select(.name=="CodeRabbit")` over `.check_runs[]` therefore matched
# NOTHING: cr-merge-gate's in-flight block and check-ci's zombie override were
# dead code that had never once fired. The test fixtures mocked CodeRabbit as a
# check-run, so the suite stayed green against a shape production never emits.
# `statusCheckRollup` (what `gh pr checks` reads) merges check-runs AND statuses,
# which is why the rollup showed CodeRabbit while the check-runs API did not.
#
# ENDPOINT CHOICE (this is the load-bearing detail):
# The bot is matched by IDENTITY, not display name. Only the
# /statuses LIST endpoint carries one:
#   /commits/<sha>/status   (combined) -> creator is NULL. No identity. Unusable.
#   /commits/<sha>/statuses (list)     -> creator{id,login,type}. Usable.
#   statusCheckRollup                  -> StatusContext{context,state}. No identity.
# A commit status has no .app.id/.app.slug (only check-runs do), so the identity
# is the CREATOR: id 136622811 = coderabbitai[bot]. Match on the ID — logins are
# mutable, display names are spoofable.
#
# ORDERING: GitHub returns statuses in reverse-chronological order and CodeRabbit
# posts several per head (queued -> in progress -> completed), so the FIRST match
# is the current verdict — the same one the combined endpoint dedupes to.
#
# SKIPPED IS NOT SUCCESS — the second shape nobody checked:
# when a repo disables automatic reviews (the standing posture since
# the App became the reviewer, and permanent since the CLI was deleted),
# CodeRabbit still posts a status on every untriggered PR — and posts it as
#   state=success  description="Review skipped: automatic reviews are disabled"
# This reader used to project ONLY .state, so a refusal to review and a clean
# review were the same byte to every caller. check-ci then certified exit 0 on a
# PR nobody had reviewed, and merge-on-green (which gates solely on check-ci:0)
# would squash-merge it. Reproduced on PR #1429, 2026-07-27.
# The fix is to read the field that carries the meaning: a `success` whose
# description says it skipped becomes its own state, which callers fail CLOSED on
# exactly like `absent`.
#
# WHY WE MATCH "skipped" AND DO NOT REQUIRE "completed": requiring a known-good
# description makes the gate an enumeration of CodeRabbit's wording, and an
# enumeration rots — the day the App renames "Review completed" every PR in the
# repo goes uncertifiable at once (rot-to-RED, a self-inflicted outage). Matching
# the skip vocabulary degrades the other way: an unrecognised NEW skip phrasing
# reads as success, i.e. exactly today's behaviour, no worse. Asymmetric on
# purpose. If CodeRabbit adds a skip phrasing, extend _CRS_SKIP_RE.
#
# cr_signal_state <owner> <name> <sha>
#   stdout: success | pending | failure | error | absent | paged | skipped
#           "absent" = CodeRabbit has posted NOTHING for this SHA. It is NOT a
# pass. Callers gate on it (absent must never read green).
#           "paged" = page one was FULL and held no CodeRabbit status, so its
#           verdict may sit on an unread page — indeterminate, never "absent".
#           Callers must fail CLOSED on it (coderabbit-2).
#           "skipped" = CodeRabbit posted success but SAID it did not review
#           (auto-reviews disabled). A declined review, never a pass — callers
# fail CLOSED on it. Clear it with `@coderabbitai review`.
#   rc 0 = state determined (incl. "absent"); rc 1 = cannot evaluate (query or
#           parse failure) — the caller decides open/closed, this reader does not.
#
# cr_signal_probe <owner> <name> <sha>
#   Same query, but stdout is "<state> <created_at>" (created_at empty when
#   absent) so a caller can age a stuck `pending` without a second API call.
#   Both values ride stdout on purpose: every caller reads this via `$(...)`,
#   which forks a subshell — a global set inside could never reach them.
#   cr_signal_state is the thin wrapper for callers that only need the state.
#
# cr_signal_description <owner> <name> <sha>
#   stdout: the CodeRabbit status DESCRIPTION on this SHA (empty when it carries
#           none, or no CodeRabbit status exists). rc 0 = read ok (incl. empty);
#           rc 1 = cannot evaluate. Same identity-matched query as the probe, so
#           the description belongs to the status cr_signal_state classified.
# It exists for the case where only a rate-limited skip was panel-
#           carriable and the gates needed the description to tell it from an
#           auto-reviews-disabled one (both project to `skipped`). Since
# BOTH gates carry every skip wording on a clean
#           exact-head panel, so the description now only labels the audit line.
#
# cr_signal_rate_limit <owner> <name> <pr> <sha>
#   stdout: "rate_limited" when CodeRabbit declined THIS head for its rate
#           limit, else empty. rc 0 = read ok; rc 1 = cannot evaluate.
#   Two shapes, both seen live: the status description ("Review rate limited",
#   #2214), and, when no status is posted, the bot's "Rate Limit Exceeded"
#   reply comment (#3215). A reply counts for this head only when it is newer
#   than both the head's commit and the first `@coderabbitai review` trigger
#   posted after it, so an older head's refusal never names this one.
#
#   A SHA that does not exist returns `[]` with HTTP 200 on this endpoint, so it
#   is indistinguishable from "no CodeRabbit status" and reports "absent". That
#   conflation is safe in one direction only — every caller fails CLOSED on
#   absent — and callers pass a headRefOid that by construction exists.
#
# Env:
#   CR_BOT_USER_ID     creator.id to trust (default 136622811 = coderabbitai[bot])
#   CR_STATUS_CONTEXT  status context to read (default "CodeRabbit")
#   GH_CMD             gh override (test seam, matches the forge backends)
#
# Sourceable from hooks and scripts: uses only `return`, never `exit`; does not
# toggle set -e. bash 3.2-safe.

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
    if printf '%s' "$desc" | grep -qiE 'rate.?limit'; then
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
