#!/usr/bin/env bash
# Claude Code PostToolUse hook (Bash matcher): after a `git push` that
# advances an OPEN PR's head, post an `@coderabbitai review` trigger comment
#
# CodeRabbit's `auto_review` is OFF (.coderabbit.yaml), so the
# App reviews a PR ONLY on an explicit `@coderabbitai review` comment.
# trigger-cr-on-pr-create.sh posts that comment on PR CREATE, but its dedup
# used to be keyed per PR (any existing trigger comment silenced it forever).
# That blackholed every fix round: push a follow-up commit, the new head gets
# CodeRabbit's "Review skipped: automatic reviews are disabled" status (NOT a
# real review), it merges with no review, and nothing re-triggers
# because a trigger comment from the FIRST head already exists on the PR
# (PRs #1717/#1718). This sibling hook + the shared per-head-SHA ledger in
# scripts/lib/coderabbit-trigger-ledger.sh close that gap: trigger AT MOST ONCE per
# head SHA, on push as well as on create.
#
# Sibling, not a merge into trigger-cr-on-pr-create.sh: the two fire on
# different command shapes (`gh pr create` vs `git push`) and need different
# fast-path tokens; the two files dedup each other because BOTH read and
# write the SAME ledger (scripts/lib/coderabbit-trigger-ledger.sh) — whichever hook
# runs first for a given head SHA wins, the other becomes a no-op. Hooks
# under one PostToolUse matcher may run in parallel, so a `git push && gh pr
# create` compound can hit both at once; the shared per-head ledger keeps
# that race to at most one extra review comment.
#
# GitHub is the source of truth for "did the push land", not tool_response
# exit-code sniffing: this hook always asks `gh pr view` what the PR's
# CURRENT head SHA is, and only acts if it differs from what the ledger has
# already triggered. A failed/partial push leaves the PR's head unchanged,
# so this is naturally a no-op — no need to parse `git push`'s output.
#
# Exit semantics — ADVISORY / non-blocking, exit 0 in EVERY case, mirroring
# trigger-cr-on-pr-create.sh: a PostToolUse hook cannot un-push, and a failure
# here must never strand a successful push.
#
#
# Input: PostToolUse JSON on stdin. Bash shape:
#   { "tool_name": "Bash",
#     "tool_input": { "command": "git push ..." },
#     "tool_response": { ... } }
# A transcript sweep and a replay show that `tool_input.command` can
# arrive as rewritten by rtk's PreToolUse hook (`rtk git push`), so this
# hook strips that wrapper before matching.
#
# Fail-open policy: on this script's own bugs (missing jq/gh, malformed JSON,
# no PR for the branch, ledger unreadable) we exit 0, optionally with a
# stderr warning — never strand a successful push.
#
# FOREIGN REPOS: a push can advance a PR on an upstream or on
# someone else's fork, and CodeRabbit is not ours to summon there. The guard
# lives in cr_trigger_post_review (scripts/lib/coderabbit-trigger-ledger.sh) rather
# than here — that one function is the single seam every trigger post in this
# repo goes through, so scoping it there covers this hook, the `gh pr create`
# hook, and the forge seam at once.
set -euo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "trigger-cr-on-push.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

warn() { echo "trigger-cr-on-push: $*" >&2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/coderabbit-trigger-ledger.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/coderabbit-trigger-ledger.sh" ] && . "$SCRIPT_DIR/../lib/coderabbit-trigger-ledger.sh"; } 2>/dev/null; then
    warn "WARNING: could not load coderabbit-trigger-ledger.sh — cannot dedup safely; skipping this run"
    exit 0
fi

payload=""
if ! payload=$(cat); then
    warn "WARNING: could not read stdin; fail-open"
    exit 0
fi

case "$payload" in
    *push*) ;;
    *) exit 0 ;;
esac

if ! command -v jq >/dev/null 2>&1; then
    warn "WARNING: jq not in PATH — cannot safely parse this event; if this pushed to an open PR, post '@coderabbitai review' on it manually"
    exit 0
fi

cmd=$(jq -r '.tool_input.command // ""' <<<"$payload" 2>/dev/null || true)
if [ -z "$cmd" ]; then
    exit 0
fi

cmd=${cmd//$'\r'/}

cmd=${cmd//\\$'\n'/ }
# shellcheck disable=SC2016  # literal $ inside the character class
if _rtk_out=$(printf '%s\n' "$cmd" | sed -E 's/(^|[;&|`$(])([[:space:]]*)rtk[[:space:]]+(proxy[[:space:]]+)?/\1\2/g'); then cmd=$_rtk_out; fi

# shellcheck disable=SC2016  # literal $ inside the character class — intentional
if ! echo "$cmd" | grep -qE '(^|[;&|`$(])[[:space:]]*git[[:space:]]+push([[:space:]]|$)'; then
    exit 0
fi

if ! command -v gh >/dev/null 2>&1; then
    warn "WARNING: gh not in PATH; could not check for an open PR to trigger CodeRabbit on"
    exit 0
fi

pr_json=$(gh pr view --json number,url,headRefOid,state 2>/dev/null || true)
if [ -z "$pr_json" ]; then
    exit 0
fi

state=$(jq -r '.state // ""' <<<"$pr_json" 2>/dev/null || true)
if [ "$state" != "OPEN" ]; then
    exit 0
fi

head_sha=$(jq -r '.headRefOid // ""' <<<"$pr_json" 2>/dev/null || true)
num=$(jq -r '.number // ""' <<<"$pr_json" 2>/dev/null || true)
pr_url=$(jq -r '.url // ""' <<<"$pr_json" 2>/dev/null || true)
if [ -z "$head_sha" ] || [ -z "$num" ] || [ -z "$pr_url" ]; then
    warn "WARNING: could not parse the open PR's number/head/url from gh pr view — trigger the review manually if this push needs one"
    exit 0
fi

repo_path=${pr_url#*github.com/}
repo_path=${repo_path%%/pull/*}
if [ -z "$repo_path" ] || [ "$repo_path" = "$pr_url" ]; then
    warn "WARNING: could not parse owner/repo from '$pr_url'; trigger the review manually"
    exit 0
fi

cr_trigger_post_review "$head_sha" "$num" "$repo_path" 0

exit 0
