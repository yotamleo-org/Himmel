#!/usr/bin/env bash
# Shared ledger + post-once helper for CodeRabbit trigger hooks.
#
# CodeRabbit's `auto_review` is OFF (.coderabbit.yaml), so the
# App reviews a PR ONLY on an explicit `@coderabbitai review` comment. Two
# PostToolUse hooks post that comment structurally:
#   - trigger-cr-on-pr-create.sh  fires on `gh pr create`
#   - trigger-cr-on-push.sh       fires on `git push`
# Both match the BASH COMMAND STRING, so a PR opened or advanced from INSIDE
# a script matches neither. scripts/lib/forge-github.sh is the
# third caller: it triggers from the create/edit seam every such script
# already routes through. scripts/handover/merge-on-green.sh is the fourth:
# before a merge it attempts to post the trigger when the ledger lacks the head. Every
# caller obeys the SAME invariant: trigger at most
# ONCE per (repo, PR, head SHA) — so the seam and the hooks can never
# double-post for one head. This file is the shared, load-bearing dedup —
# sourced by every caller, never run directly.
#
# `gh` is invoked as `${GH_CMD:-gh}` (the forge seam's existing stub hook,
# scripts/lib/forge-github.sh `_gh`) so the forge tests can exercise the post
# path without touching a real PR. The hooks leave GH_CMD unset and get `gh`.
#
# KEY: keyed by repo+PR-number+SHA, not SHA alone. A bare SHA key let
# triggering a review for one PR silently suppress the trigger for a
# DIFFERENT PR that happens to share that head commit — reachable via
# stacked branches, the same commit pushed to two branches, or a branch
# reopened under a new PR number. Both hooks build the key from the SAME
# three fields passed into cr_trigger_post_review, so they still dedup
# against each other for the same (repo, PR, SHA) — the cross-hook no-op a
# compound `git push && gh pr create` relies on is unchanged.
#
#
# Ledger location: `$(git rev-parse --git-common-dir)/cr-triggered-heads`
# (a flat, append-only, greppable audit file) — --git-common-dir (not
# --git-dir) so a worktree checkout shares the ledger with its sibling
# worktrees and the main checkout, matching the existing CR-marker
# precedent (check-cr-before-push.sh's `.git/cr-pending/<branch>`).
# `.git/` is never tracked, so this needs no gitignore entry;
# it survives across sessions and is pruned for free when a merged worktree
# is removed.
#
# Fail-open: any ledger read/write failure (missing git, unwritable .git,
# etc.) must never strand the caller's push/create — a missing/unreadable
# ledger is treated as "not yet triggered" (post proceeds) and a failed
# write after posting only warns.
#
# CR_TRIGGER_SUPPRESS: a chief's opt-out from posting the
# CodeRabbit trigger for one worker (a PR the App will never review, or one
# the chief wants left unreviewed). CodeRabbit is best effort:
# this knob never rations or sequences its reviews, and no
# caller waits on one. Checked ONCE here, in cr_trigger_post_review —
# the single function BOTH hooks (and the forge seam) route every post
# through — rather than in either hook individually: a seam on only one
# hook is half a lever, since either a create or a later push can consume
# the same slot for the same PR. Suppression is NOT backed by a gate:
# check-ci.sh only prints a NOTE for a skipped, absent or rate-limited
# CodeRabbit status, so a suppressed head can merge with no CodeRabbit
# review; only the thread and body-findings gates still apply. Suppression
# must still not record the ledger: the review is deferred, not satisfied,
# so a later un-suppressed call for the same (repo, PR, SHA) must still be
# free to post, and merge-on-green's one backstop post may post it later.
#
# Opt-out ONLY, default ON: an unset/empty CR_TRIGGER_SUPPRESS changes
# nothing. The hook's own header explains why — on 2026-07-29 triggering
# was left to agent discretion and every open PR went unreviewed, because
# CodeRabbit's "Review skipped: automatic reviews are disabled" status is
# indistinguishable from a clean review to a gate reading only the status.
# A default-off seam here would recreate that exact failure; a chief must
# deliberately set it per worker (scripts/handover/chief-kit/headed-arm-worker.sh's
# WORKER_SESSION_SUPPRESS_CR_TRIGGER, folded to this var the same way WORKER_SESSION_REPO folds to
# HEADED_ARM_REPO).
#
# On the refusal note (option 3): a refused trigger attempt
# ("Review limit reached … Next included review available in N minutes")
# still counts toward CodeRabbit's rolling 7-day attempt total that sets
# the allowance. Deriving availability from the rate plus the last
# consumption is arithmetic, not evidence — the printed estimate can have
# already moved by the time you act on it, and arming a trigger on a stale
# estimate costs an attempt AND pushes the real reset further out. Read the
# refusal itself when one is available; do not precompute it.

if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
cr_trigger_ledger_path() {
    if [ -n "${CR_TRIGGER_LEDGER_PATH:-}" ]; then
        printf '%s\n' "$CR_TRIGGER_LEDGER_PATH"
        return 0
    fi
    local git_dir
    git_dir=$(git rev-parse --git-common-dir 2>/dev/null) || return 1
    printf '%s/cr-triggered-heads\n' "$git_dir"
}

cr_trigger_ledger_key() {
    printf '%s %s %s' "$1" "$2" "$3"
}

cr_trigger_ledger_has() {
    local path
    path=$(cr_trigger_ledger_path 2>/dev/null) || return 1
    grep -qxF "$(cr_trigger_ledger_key "$1" "$2" "$3")" "$path" 2>/dev/null
}

cr_trigger_ledger_record() {
    local path
    path=$(cr_trigger_ledger_path 2>/dev/null) || return 1
    printf '%s\n' "$(cr_trigger_ledger_key "$1" "$2" "$3")" >> "$path" 2>/dev/null
}


CR_TRIGGER_FOREIGN_ADVISORY='foreign repo — not triggering CodeRabbit; run the codex critic on the diff instead'

_cr_trigger_allowlisted() {
    local want="$1" entry IFS=', '
    # shellcheck disable=SC2086  # deliberate word-split on the IFS above
    for entry in ${CR_TRIGGER_REPOS:-}; do
        if _cmg_canon_nwo "$entry" && _cmg_nwo_eq "$_CMG_CANON" "$want"; then
            return 0
        fi
    done
    return 1
}

cr_trigger_repo_armed() {
    local repo="${1:-}" repo_canon
    [ -n "$repo" ] || return 1

    if ! declare -f _cmg_canon_nwo >/dev/null 2>&1 || ! declare -f cr_app_configured >/dev/null 2>&1; then
        local _ctl_dir
        _ctl_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || return 1
        # shellcheck source=scripts/lib/nwo.sh
        # shellcheck disable=SC1091
        . "$_ctl_dir/nwo.sh" 2>/dev/null || return 1
        # shellcheck source=scripts/lib/coderabbit-available.sh
        # shellcheck disable=SC1091
        . "$_ctl_dir/coderabbit-available.sh" 2>/dev/null || return 1
    fi

    _cmg_canon_nwo "$repo" || return 1
    repo_canon="$_CMG_CANON"

    _cr_trigger_allowlisted "$repo_canon" && return 0

    # shellcheck disable=SC2119  # no-arg call means "this checkout" (the function defaults $1 to $PWD)
    cr_app_configured || return 1
    _cmg_canon_nwo "$(_cmg_local_nwo || true)" || return 1
    _cmg_nwo_eq "$_CMG_CANON" "$repo_canon"
}

CR_TRIGGER_INTERNAL_REPO='yotamleo-org/Himmel'  # env-literal-ok: the one repo reviewed by the local CLI
CR_TRIGGER_INTERNAL_ADVISORY='internal Himmel PR — no App trigger (operator ruling 2026-12-14; node scripts/cr/coderabbit-local.mjs reviews locally)'

cr_trigger_internal_pr() {
    local repo="$1" num="$2" cross
    declare -f _cmg_canon_nwo >/dev/null 2>&1 || return 1
    _cmg_canon_nwo "$repo" || return 1
    repo="$_CMG_CANON"
    _cmg_canon_nwo "$CR_TRIGGER_INTERNAL_REPO" || return 1
    _cmg_nwo_eq "$_CMG_CANON" "$repo" || return 1
    cross=$("${GH_CMD:-gh}" pr view "$num" --repo "$repo" --json isCrossRepository --jq .isCrossRepository 2>/dev/null) || return 1
    [ "$cross" = "false" ]
}

cr_trigger_rate_limited() {
    local repo_path="${1:-}" path last_line prior_sha owner name desc
    [ -n "$repo_path" ] || return 1

    path=$(cr_trigger_ledger_path 2>/dev/null) || return 1
    last_line=$(awk -v r="$repo_path" '$1==r{line=$0} END{if(line)print line}' "$path" 2>/dev/null) || return 1
    [ -n "$last_line" ] || return 1
    prior_sha=$(printf '%s' "$last_line" | awk '{print $3}')
    [ -n "$prior_sha" ] || return 1

    case "$repo_path" in
        */*) owner="${repo_path%%/*}"; name="${repo_path#*/}" ;;
        *) return 1 ;;
    esac

    if ! declare -f cr_signal_description >/dev/null 2>&1; then
        local _ctl_dir
        _ctl_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || return 1
        # shellcheck source=scripts/lib/coderabbit-signal.sh
        # shellcheck disable=SC1091
        . "$_ctl_dir/coderabbit-signal.sh" 2>/dev/null || return 1
    fi

    desc=$(cr_signal_description "$owner" "$name" "$prior_sha") || return 1
    case "$desc" in
        *[Rr]ate*[Ll]imit*) ;;
        *) return 1 ;;
    esac

    local uid ctx json created_at posted_epoch now_epoch
    uid=$(cr_signal_bot_id)
    ctx=$(cr_signal_context)
    json=$("${GH_CMD:-gh}" api "repos/$owner/$name/commits/$prior_sha/statuses?per_page=100" 2>/dev/null) || return 1
    created_at=$(printf '%s' "$json" | jq -r --arg ctx "$ctx" --argjson uid "$uid" '
        [ .[]?
          | select(.creator.id == $uid)
          | select(.creator.type == "Bot")
          | select(.context == $ctx)
        ] | first | (.created_at // "")' 2>/dev/null) || return 1
    [ -n "$created_at" ] || return 1
    # gnu-ok: GNU -d paired with the BSD -j -f fallback (macOS date has no -d)
    posted_epoch=$(date -u -d "$created_at" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$created_at" +%s 2>/dev/null) || return 1
    now_epoch=$(date -u +%s) || return 1
    [ $(( now_epoch - posted_epoch )) -lt "${CR_TRIGGER_RATE_LIMIT_TTL_SECONDS:-3600}" ] || return 1

    printf '%s %s\n' "$prior_sha" "$desc"
    return 0
}

cr_trigger_record_own_comment() {
    local out="$1" pr="$2" helper
    helper="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pr-poll-own-comment.sh"
    if [ -n "$out" ] && [ -r "$helper" ]; then
        bash "$helper" record "$out" cr-trigger "$pr" >/dev/null || true
    fi
}

cr_trigger_post_review() {
    local sha="$1" num="$2" repo_path="$3" scan_existing="$4" existing

    if [ -n "${CR_TRIGGER_SUPPRESS:-}" ]; then
        warn "CR_TRIGGER_SUPPRESS set — not triggering CodeRabbit for head ${sha} on PR #$num ($repo_path); unset it and re-push to post the trigger; nothing waits on the review"
        return 0
    fi

    if ! cr_trigger_repo_armed "$repo_path"; then
        warn "$repo_path: $CR_TRIGGER_FOREIGN_ADVISORY"
        return 0
    fi

    if cr_trigger_internal_pr "$repo_path" "$num"; then
        warn "PR #$num ($repo_path): $CR_TRIGGER_INTERNAL_ADVISORY"
        return 0
    fi

    if cr_trigger_ledger_has "$repo_path" "$num" "$sha"; then
        warn "already triggered CodeRabbit for head ${sha} on PR #$num ($repo_path) — no-op"
        return 0
    fi

    local rl_evidence
    if rl_evidence=$(cr_trigger_rate_limited "$repo_path"); then
        warn "CodeRabbit reads rate-limited for $repo_path (last seen on ${rl_evidence%% *}: \"${rl_evidence#* }\") — not spending another attempt on head ${sha} for PR #$num; check-ci only prints a NOTE; a later create, push or merge-on-green run retries once the window clears"
        return 0
    fi

    if [ "$scan_existing" = "1" ]; then
        existing=$("${GH_CMD:-gh}" api "repos/$repo_path/issues/$num/comments" --paginate --jq '.[].body' 2>/dev/null || true)
        if grep -qiE '@coderabbitai[[:space:]]+(full[[:space:]]+)?review' < <(printf '%s\n' "$existing"); then
            warn "found an existing @coderabbitai trigger comment on PR #$num ($repo_path) — not posting for head ${sha}, and NOT recording it (the scan is repo-wide, so this match may predate this head; a later push may re-trigger)"
            return 0
        fi
    fi

    local posted
    if posted=$("${GH_CMD:-gh}" pr comment "$num" --repo "$repo_path" --body "@coderabbitai review" 2>/dev/null); then
        cr_trigger_record_own_comment "$posted" "$num"
        cr_trigger_ledger_record "$repo_path" "$num" "$sha" \
            || warn "WARNING: posted the trigger but could not record head ${sha} in the ledger — a later event may re-post it"
        echo "posted @coderabbitai review on PR #$num ($repo_path) for head ${sha}" >&2
    else
        warn "WARNING: failed to post @coderabbitai review on PR #$num — post it manually for a review; CodeRabbit is best effort, so nothing is held"
    fi
    return 0
}
