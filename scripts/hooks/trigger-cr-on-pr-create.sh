#!/usr/bin/env bash
# Claude Code PostToolUse hook (Bash matcher): after a SUCCESSFUL `gh pr create`,
# post an `@coderabbitai review` trigger comment on the new PR.
#
# CodeRabbit's `auto_review` is OFF on this repo by design (.coderabbit.yaml),
# so the App reviews a PR ONLY when someone posts an explicit `@coderabbitai
# review` comment. On 2026-07-29 an autonomous chain left triggering to agent
# discretion: every open PR ended up with NO CodeRabbit review at its head, and
# — worse — CodeRabbit's "Review skipped: automatic reviews are disabled"
# success check-run is indistinguishable from a clean review to any gate that
# reads only the status. This hook makes the trigger STRUCTURAL rather than
# discretionary: a `gh pr create` that opens a PR is ALWAYS followed by the
# trigger comment.
#
# A hook (not a tweak to scripts/lib/forge-github.sh) so it also catches the
# DIRECT `gh pr create` invocations that bypass the lib — exactly the
# agent-discretion path that failed tonight.
#
# Pairs with:
#   - PreToolUse  check-cr-marker-on-pr-create.sh  (gates the create).
#
# ONE REVIEW PER HEAD SHA: dedup used to be keyed per PR (scan
# for ANY existing `@coderabbitai review` comment) — that made sense when this
# hook only fired at PR creation, but it silently blackholed every later fix
# round: a push after the first review left the PR's comment list non-empty,
# so the per-PR scan always short-circuited, the "Review skipped" head got no
# review, and nothing ever re-triggered (PRs #1717/#1718).
# Dedup is now keyed by head SHA via the shared ledger in
# scripts/lib/coderabbit-trigger-ledger.sh — the SAME ledger a sibling hook,
# trigger-cr-on-push.sh, uses to trigger a review on a PUSH that advances an
# open PR's head. The per-PR comment scan is kept here ONLY as a secondary
# guard (a reused/reopened PR number can carry a stale trigger comment); it no
# longer gates the push path, where it would reintroduce the same bug.
#
# Input: PostToolUse JSON on stdin. Bash shape:
#   { "tool_name": "Bash",
#     "tool_input": { "command": "gh pr create ..." },
#     "tool_response": { ...carrying the new PR URL gh printed to stdout... } }
# A transcript sweep and a replay show that `tool_input.command` can
# arrive as rewritten by rtk's PreToolUse hook (`rtk gh pr create`), so this
# hook strips that wrapper before matching.
#
# Exit semantics — ADVISORY / non-blocking, exit 0 in EVERY case. The PR is
# already created by the time a PostToolUse hook runs; a hard block here could
# not un-create it and would only confuse the model. A failed post (no auth, no
# network, API error) WARNS to stderr and exits 0.
#
# Fail-open policy: on THIS script's own bugs (missing jq, malformed JSON) we
# exit 0 with a stderr warning — never strand a successful PR-create.
set -euo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "trigger-cr-on-pr-create.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

warn() { echo "trigger-cr-on-pr-create: $*" >&2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/coderabbit-trigger-ledger.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/coderabbit-trigger-ledger.sh" ] && . "$SCRIPT_DIR/../lib/coderabbit-trigger-ledger.sh"; } 2>/dev/null; then
    warn "WARNING: could not load coderabbit-trigger-ledger.sh — cannot verify this PR's repo is ours; not triggering CodeRabbit. Post '@coderabbitai review' manually if this PR is on one of our repos"
    exit 0
fi

payload=""
if ! payload=$(cat); then
    warn "WARNING: could not read stdin; fail-open"
    exit 0
fi

case "$payload" in
    *create* | *new*) ;;
    *) exit 0 ;;
esac

if ! command -v jq >/dev/null 2>&1; then
    warn "WARNING: jq not in PATH — cannot safely isolate the new PR URL from tool_response; if this created a PR, post '@coderabbitai review' on it manually (CodeRabbit is best effort, so nothing is held)"
    exit 0
fi

extract_command() {
    local input="$1"
    jq -r '.tool_input.command // ""' <<<"$input" 2>/dev/null
}

cmd=$(extract_command "$payload" || true)
if [ -z "$cmd" ]; then
    exit 0
fi

# shellcheck disable=SC1003,SC2016  # literal \ and $( in case patterns
strip_quoted_spans() {
    local s="$1" out="" span="" q="" c
    local i=0 n=${#1}
    case "$s" in
        *'#'* | *'<<'* | *'$'"'"*) printf '%s' "$s"; return ;;
    esac
    local t="${s//[\"\'\\]/}" re_c='(^| )-[a-zA-Z]*c' re_e='(^|[^[:alnum:]_])eval( |$)'
    t="${t//[[:space:]]/ }"
    if [[ $t =~ $re_c ]] || [[ $t =~ $re_e ]]; then printf '%s' "$s"; return; fi
    while [ "$i" -lt "$n" ]; do
        c="${s:$i:1}"
        if [ -z "$q" ]; then
            case "$c" in
                '\') out="$out${s:$i:2}"; i=$((i + 2)); continue ;;
                "'") q="'"; span="" ;;
                '"') q='"'; span="" ;;
                *) out="$out$c" ;;
            esac
        elif [ "$q" = "'" ]; then
            if [ "$c" = "'" ]; then
                q=""
                case "$span" in
                    *[';&|`$({!']* | *$'\n'*) out="${out}_" ;;
                    *) out="$out$span" ;;
                esac
            else
                span="$span$c"
            fi
        else
            case "$c" in
                '\') span="$span${s:$i:2}"; i=$((i + 2)); continue ;;
                '"')
                    case "$span" in
                        *'$('* | *'`'*) printf '%s' "$s"; return ;;
                    esac
                    case "$span" in
                        *[';&|{!']* | *$'\n'*) out="${out}_" ;;
                        *) out="$out$span" ;;
                    esac
                    q=""
                    ;;
                *) span="$span$c" ;;
            esac
        fi
        i=$((i + 1))
    done
    if [ -n "$q" ]; then printf '%s' "$s"; else printf '%s' "$out"; fi
}

# shellcheck disable=SC2016  # literal $ inside the character class — intentional
stripped=$(strip_quoted_spans "$cmd")
# shellcheck disable=SC2016  # literal $ inside the character class
if _rtk_out=$(printf '%s\n' "$stripped" | sed -E 's/(^|[;&|`$({!])([[:space:]]*)((if|then|else|elif|while|until|do|time|sudo|nohup|command|exec)[[:space:]]+)?rtk[[:space:]]+(proxy[[:space:]]+)?/\1\2\3/g'); then stripped=$_rtk_out; fi
# shellcheck disable=SC2016  # literal $ inside the character class — intentional
if ! grep -qE '(^|[;&|`$({!])[[:space:]]*((if|then|else|elif|while|until|do|time|sudo|nohup|command|exec)[[:space:]]+)?((env|timeout|xargs)[[:space:]]+[^|;&]*)?gh([[:space:]]+-[^[:space:];&|()<>`]+([[:space:]]+[^[:space:];&|()<>`-][^[:space:];&|()<>`]*)?)*[[:space:]]+pr[[:space:]]+(create|new)([^[:alnum:]_-]|$)' <<< "$stripped"; then
    exit 0
fi

extract_pr_url() {
    local input="$1"
    printf '%s' "$input" \
        | jq -r '(.tool_response // {}) | .. | select(type=="string")' 2>/dev/null \
        | grep -oE 'https://github\.com/[^/" ]+/[^/" ]+/pull/[0-9]+' | head -1 || true
}

pr_url=$(extract_pr_url "$payload" || true)
if [ -z "$pr_url" ]; then
    exit 0
fi

num=${pr_url##*/}
rest=${pr_url%/pull/*}          # https://github.com/owner/repo
repo_path=${rest#*github.com/}
if [ -z "$num" ] || [ -z "$repo_path" ] || [ "$repo_path" = "$rest" ]; then
    warn "WARNING: could not parse owner/repo/number from '$pr_url'; trigger the review manually"
    exit 0
fi

if ! cr_trigger_repo_armed "$repo_path"; then
    warn "$repo_path: $CR_TRIGGER_FOREIGN_ADVISORY"
    exit 0
fi

if ! command -v gh >/dev/null 2>&1; then
    warn "WARNING: gh not in PATH; could not trigger CodeRabbit on PR #$num — post '@coderabbitai review' manually"
    exit 0
fi

head_sha=$(gh pr view "$num" --repo "$repo_path" --json headRefOid --jq '.headRefOid' 2>/dev/null || true)
if [ -n "$head_sha" ]; then
    cr_trigger_post_review "$head_sha" "$num" "$repo_path" 1
    exit 0
fi
warn "WARNING: could not resolve the head SHA for PR #$num — falling back to the per-PR comment scan"

if cr_trigger_internal_pr "$repo_path" "$num"; then
    warn "PR #$num ($repo_path): $CR_TRIGGER_INTERNAL_ADVISORY"
    exit 0
fi

existing=$(gh api "repos/$repo_path/issues/$num/comments" --paginate --jq '.[].body' 2>/dev/null || true)
if printf '%s\n' "$existing" | grep -qiE '@coderabbitai[[:space:]]+(full[[:space:]]+)?review'; then
    exit 0
fi

if posted=$(gh pr comment "$num" --repo "$repo_path" --body "@coderabbitai review" 2>/dev/null); then  # swallow-ok: a failed post takes the else branch below
    own_helper="$SCRIPT_DIR/../lib/pr-poll-own-comment.sh"
    if [ -n "$posted" ] && [ -r "$own_helper" ]; then
        bash "$own_helper" record "$posted" cr-trigger "$num" >/dev/null || true
    fi
    echo "trigger-cr-on-pr-create: posted @coderabbitai review on PR #$num ($repo_path)" >&2
else
    warn "WARNING: failed to post @coderabbitai review on PR #$num — post it manually for a review; CodeRabbit is best effort, so nothing is held"
fi

exit 0
