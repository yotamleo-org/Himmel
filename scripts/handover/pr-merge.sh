#!/usr/bin/env bash
# handover/pr-merge — squash-merge the PR for the current handover branch.
#
# Merge mode locked to squash per
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_READ_BIN="$SCRIPT_DIR/../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
# shellcheck source=../lib/forge.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/forge.sh"
# shellcheck source=../lib/ticket-status.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/ticket-status.sh" 2>/dev/null || true
# shellcheck source=../lib/merge-block-alert.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/merge-block-alert.sh" 2>/dev/null || merge_block_alert() { echo "MERGE-BLOCKED ${1:-?}#${2:-?}: ${*:4}" >&2; return 0; }
_pm_alert() {
    local nwo
    nwo=$(git remote get-url origin 2>/dev/null | sed -E 's#^(https?://[^/]+/|git@[^:]+:|ssh://[^/]+/)##; s#\.git$##') || nwo=""
    merge_block_alert "${nwo:-?}" "${pr_num:-?}" "${vetted_head:-}" "$@"
}

_pm_require_gate() {
    # shellcheck disable=SC1090
    if ! ( [ -r "$SCRIPT_DIR/../lib/$1" ] && . "$SCRIPT_DIR/../lib/$1" && declare -F "$2" >/dev/null ) >/dev/null 2>&1; then
        echo "ERR pr-merge: the $3 gate library $1 cannot load — refusing to merge without the $3 check." >&2
        _pm_alert "$3 gate library $1 cannot load"
        exit 8
    fi
    # shellcheck disable=SC1090
    . "$SCRIPT_DIR/../lib/$1"
}

_PM_GATE_VERDICT="" _PM_GATE_REASON=""
_pm_run_gate() {
    local label="$1" fn="$2" pr="$3" bypass="$4" errf rc=0 note unknown=""
    errf=$(mktemp "${TMPDIR:-/tmp}/pr-merge-gate.XXXXXX") || exit 1
    _PM_GATE_REASON=$("$fn" "$pr" 2>"$errf") || rc=$?
    note=$(cat "$errf")
    rm -f "$errf"
    [ -z "$note" ] || printf '%s\n' "$note" >&2
    if [ "$rc" = "2" ]; then _PM_GATE_VERDICT=refuse; return 0; fi
    if [ "$rc" != "0" ]; then
        unknown="gate returned $rc (the PR selector did not resolve or the gate failed)"
    else
        unknown=$(printf '%s\n' "$note" | awk '/degraded \(/ && !/\(checkless PR\?\)/ { print; exit }')
    fi
    if [ -n "$unknown" ]; then
        echo "pr-merge: $label gate verdict unknown — $unknown. Refusing to merge on an unknown $label state; verify by hand, then set $bypass=1 in the launching shell for one run." >&2
        _pm_alert "$label gate verdict unknown: $unknown"
        exit 9
    fi
    _PM_GATE_VERDICT=pass
}

DRY_RUN=0
JIRA_TRANSITION_OPT_IN=0

usage() {
    cat <<'EOF'
Usage: pr-merge.sh [--dry-run] [--jira-transition]

Squash-merges the PR associated with the current handover branch
(--squash --delete-branch). Repo settings forbid merge-commits, so
squash is the only allowed mode. Defaults to a plain merge; escalates to
--admin only on a non-cosmetic failure when GH_ADMIN_MERGE_OK=1.

Exits 10 when the current-base interaction gate refuses the merge, or when the
--admin retry finds that the base changed or cannot be read.

Refuses (rc=3) if HEAD is not on a `handover/*` branch.

Optional:
  --dry-run          Print intended gh call; don't invoke.
  --jira-transition  Opt IN to auto-transitioning the ticket on this merge.
                     Default: report what would have happened,
                     do not touch Jira. See jira_auto_transition_on_merge
                     below for why this is opt-in rather than an open-PR
                     heuristic.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)  DRY_RUN=1; shift ;;
        --jira-transition) JIRA_TRANSITION_OPT_IN=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *)          echo "ERR pr-merge: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if ! command -v git >/dev/null 2>&1; then
    echo "ERR pr-merge: required tool 'git' not on PATH" >&2
    exit 2
fi

repo_root=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [ -z "$repo_root" ]; then
    echo "ERR pr-merge: not inside a git repo" >&2
    exit 2
fi

current_branch=$(git -C "$repo_root" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
case "$current_branch" in
    handover/*) ;;
    *)
        echo "ERR pr-merge: not on a handover/* branch (current: $current_branch). Refusing." >&2
        exit 3
        ;;
esac

if ! forge=$(forge_detect); then
    exit 2
fi

pr_num=""
if ! pr_num=$(forge_pr_find_open "$current_branch"); then
    echo "ERR pr-merge: open-PR lookup failed for $current_branch (auth/network?). Cannot determine PR state — refusing to report success." >&2
    exit 4
fi
if [ -z "$pr_num" ]; then
    echo "pr-merge: no open PR found for $current_branch — nothing to merge."
    exit 0
fi

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY pr-merge: would squash-merge PR #$pr_num on $forge (delete source branch)"
    exit 0
fi

_cr_marker_common=$(git rev-parse --git-common-dir 2>/dev/null || true)
_cr_clearer="$SCRIPT_DIR/../cr/clear-review-marker.sh"
if [ -n "$_cr_marker_common" ] && [ -f "$_cr_marker_common/cr-pending/$current_branch" ]; then
    if [ ! -f "$_cr_clearer" ]; then
        echo "pr-merge: clear-review-marker.sh not found at $_cr_clearer — the CR marker for '$current_branch' stays pending. Merging anyway." >&2
    else
        _cr_clear_rc=0
        bash "$_cr_clearer" "$current_branch" || _cr_clear_rc=$?
        if [ "$_cr_clear_rc" -ne 0 ]; then
            echo "pr-merge: could not clear the CR marker for '$current_branch' (clear-cr-marker exit $_cr_clear_rc) — it stays pending and will block \`gh pr create\` for branches resolved from a session cwd in this checkout. Merging anyway." >&2
        fi
    fi
fi

vetted_head=""
if [ "$forge" = "github" ]; then
    vetted_head=$("${GH_CMD:-$GH_READ_BIN}" pr view "$pr_num" --json headRefOid --jq '.headRefOid' 2>/dev/null) || vetted_head=""
    if [ -z "$vetted_head" ]; then
        echo "ERR pr-merge: cannot read the head SHA of PR #$pr_num — refusing to merge unbound." >&2
        exit 7
    fi

    _pm_require_gate review-merge-gate.sh cr_merge_gate CR
    _pm_require_gate ci-green-gate.sh ci_green_gate CI

    _pm_run_gate CR cr_merge_gate "$pr_num" CR_MERGE_GATE_OK
    if [ "$_PM_GATE_VERDICT" = "refuse" ]; then
        echo "pr-merge: CR gate: $_PM_GATE_REASON" >&2
        exit 5
    fi
    _pm_run_gate CI ci_green_gate "$pr_num" CI_MERGE_GATE_OK
    if [ "$_PM_GATE_VERDICT" = "refuse" ]; then
        echo "pr-merge: CI gate: $_PM_GATE_REASON" >&2
        _pm_alert "CI gate blocks the merge: $_PM_GATE_REASON"
        exit 6
    fi
elif [ "$forge" = "bitbucket" ]; then
    vetted_head=$(forge_change_view "$pr_num" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{process.stdout.write(String(JSON.parse(s).head||""))})') || vetted_head=""
    if [ -z "$vetted_head" ]; then
        echo "ERR pr-merge: cannot read the head of PR #$pr_num — refusing to merge unbound." >&2
        exit 7
    fi
    _gate_reason=""
    _gate_rc=0
    _gate_reason=$(bb_forge_cr_gate "$pr_num" "$vetted_head") || _gate_rc=$?
    if [ "$_gate_rc" = "2" ]; then
        echo "pr-merge: CR gate: $_gate_reason" >&2
        exit 5
    fi
    _ci_reason=""
    _ci_rc=0
    _ci_reason=$(bb_forge_ci_gate "$pr_num") || _ci_rc=$?
    if [ "$_ci_rc" = "2" ]; then
        echo "pr-merge: CI gate: $_ci_reason" >&2
        _pm_alert "CI gate blocks the merge: $_ci_reason"
        exit 6
    fi
fi

if [ "$forge" = "github" ]; then
    mergeable=$(forge_pr_mergeable "$pr_num")
    if [ "$mergeable" = "CONFLICTING" ]; then
        echo "ERR pr-merge: PR #$pr_num is CONFLICTING — resolve conflicts before merging. Refusing." >&2
        exit 4
    fi
fi

jira_auto_transition_on_merge() {
    [ "$forge" = "github" ] || return 0
    PM_TICKET="" PM_ROW_RESULT=skip PM_ROW_STAGE=""
    _pm_jira_close "$@"
    _pm_merge_row "$1"
    return 0
}

_pm_merge_row() {
    local contract=no
    [ -n "$PM_TICKET" ] || return 0
    declare -F status_event >/dev/null || return 0
    [ "$JIRA_TRANSITION_OPT_IN" != "1" ] || contract=yes
    status_event event=merge key="$PM_TICKET" pr="$1" head="$vetted_head" contract="$contract" \
        result="$PM_ROW_RESULT" ${PM_ROW_STAGE:+stage="$PM_ROW_STAGE"} || true
}

_pm_jira_close() {
    local pr="$1" title key project config_path target_status comment_tmp transition_out transition_rc=0
    local jira_common jira_repo_root issue_type_json issue_type comment_rc=0

    title=$("${GH_CMD:-$GH_READ_BIN}" pr view "$pr" --json title -q .title 2>/dev/null) || return 0
    key=$(printf '%s' "$title" | grep -oE '\[[A-Za-z]+-[0-9]+\]' | head -1 | tr -d '[]') || true
    [ -n "$key" ] || return 0
    PM_TICKET=$key

    jira_common=$(git rev-parse --git-common-dir 2>/dev/null) || return 0
    jira_repo_root=$(cd "$(dirname "$jira_common")" 2>/dev/null && pwd) || return 0

    [ -f "$jira_repo_root/scripts/jira/dist/index.js" ] || {
        echo "pr-merge: PR #$pr merged but Jira CLI is not built — not auto-transitioning $key." >&2
        PM_ROW_RESULT=miss PM_ROW_STAGE=cli
        return 0
    }

    project="${key%-*}"
    config_path="$jira_repo_root/scripts/jira/reconcile-config.json"
    [ -f "$config_path" ] || return 0
    target_status=$(node -e '
        try {
            const c = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
            const t = c[process.argv[2]] && c[process.argv[2]].targetStatus;
            if (t) process.stdout.write(t);
        } catch {}
    ' "$config_path" "$project" 2>/dev/null)
    [ -n "$target_status" ] || return 0

    issue_type_json=$(cd "$jira_repo_root" && node scripts/jira/dist/index.js get "$key" --json 2>/dev/null)
    issue_type=$(printf '%s' "$issue_type_json" | node -e '
        try {
            const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
            const t = d.fields && d.fields.issuetype && d.fields.issuetype.name;
            if (t) process.stdout.write(t);
        } catch {}
    ' 2>/dev/null)
    case "$issue_type" in
        Epic)
            echo "pr-merge: PR #$pr merged but $key is a $issue_type — never auto-transitioning." >&2
            return 0
            ;;
        "")
            echo "pr-merge: PR #$pr merged but $key's issue type could not be verified — not auto-transitioning." >&2
            PM_ROW_RESULT=miss PM_ROW_STAGE=get
            return 0
            ;;
    esac

    if [ "$JIRA_TRANSITION_OPT_IN" != "1" ]; then
        echo "pr-merge: PR #$pr merged; skip=partial key=$key status-unchanged (pass --jira-transition to transition it — opt-in)." >&2
        PM_ROW_RESULT=noop
        return 0
    fi

    comment_tmp=$(mktemp "${TMPDIR:-/tmp}/pr-merge-jira-comment.XXXXXX") || return 0
    printf 'PR #%s merged. scripts/handover/pr-merge.sh is attempting to auto-transition this ticket to '"'"'%s'"'"'.\n' \
        "$pr" "$target_status" >"$comment_tmp"
    ( cd "$jira_repo_root" && node scripts/jira/dist/index.js comment "$key" --comment-file "$comment_tmp" ) \
        >/dev/null 2>&1 || comment_rc=$?
    rm -f "$comment_tmp"
    if [ "$comment_rc" -ne 0 ]; then
        echo "pr-merge: PR #$pr merged but the Jira evidence comment on $key failed (rc=$comment_rc) — not auto-transitioning." >&2
        PM_ROW_RESULT=miss PM_ROW_STAGE=comment
        return 0
    fi

    transition_out=$(cd "$jira_repo_root" && node scripts/jira/dist/index.js transition "$key" "$target_status" 2>&1) \
        || transition_rc=$?
    if [ "$transition_rc" -ne 0 ]; then
        echo "pr-merge: PR #$pr merged but Jira transition of $key to '$target_status' failed (rc=$transition_rc): ${transition_out//$'\n'/ }" >&2
        PM_ROW_RESULT=miss PM_ROW_STAGE=transition
    else
        PM_ROW_RESULT=moved
    fi
    return 0
}

PM_IC=off PM_NWO="" PM_BASE="" PM_A1="" PM_TIP="" PM_VERDICTS="" PM_CMD_T=0 PM_MOVED=""
PM_RUN="$(date +%s).$$"
_pm_url_nwo() {
    local u="${1%/}"
    u=${u%.git}
    case "$u" in
        https://github.com/*) u=${u#https://github.com/} ;;
        ssh://git@github.com/*) u=${u#ssh://git@github.com/} ;;
        git@github.com:*) u=${u#git@github.com:} ;;
        *) return 1 ;;
    esac
    printf '%s' "$u"
}
_pm_in_scope() {
    local aurl anwo
    [ -e "$_pm_anchor/scripts/handover/chief-kit/go.sh" ] || return 1
    aurl=$(git -C "$_pm_anchor" config --local --get remote.origin.url 2>/dev/null) || aurl=""  # swallow-ok: an unreadable origin means not positively another repo
    anwo=$(_pm_url_nwo "$aurl") || anwo=""
    [ -z "$anwo" ] || [ -z "$PM_NWO" ] || [ "$(printf '%s' "$anwo" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$PM_NWO" | tr '[:upper:]' '[:lower:]')" ]
}
# shellcheck disable=SC2329
_pm_base_check() {
    local now
    now=$("${GH_CMD:-$GH_READ_BIN}" pr view "$1" --json baseRefName --jq .baseRefName 2>/dev/null) || now=""  # swallow-ok: an empty base refuses below
    now=${now%% *}
    if [ -z "$PM_BASE" ] || [ -z "$now" ]; then
        echo "PR #$1: the base could not be read; the admin retry did not run. Look at the pull request, then run the merge again if it is still open." >&2
    elif [ "$PM_BASE" != "$now" ]; then
        echo "PR #$1: the base changed from $PM_BASE to $now after the interaction gate looked; the admin retry did not run. Look at the pull request, then run the merge again if it is still open." >&2
    else
        return 0
    fi
    PM_MOVED=1
    return 1
}
if [ "$forge" = "github" ]; then
    _pm_anchor=$(cd "$SCRIPT_DIR/../.." && pwd -P)
    _pm_url=$(git remote get-url origin 2>/dev/null) || _pm_url=""  # swallow-ok: an unreadable origin leaves the nwo empty and refuses on a harness anchor
    PM_NWO=$(_pm_url_nwo "$_pm_url") || PM_NWO=""
    # shellcheck source=../lib/interaction-call.sh
    # shellcheck disable=SC1091
    if [ -r "$SCRIPT_DIR/../lib/interaction-call.sh" ] && . "$SCRIPT_DIR/../lib/interaction-call.sh" 2>/dev/null && declare -F interaction_call >/dev/null 2>&1; then
        PM_IC=on
    elif _pm_in_scope; then
        echo "ERR pr-merge: the interaction gate library cannot load from $_pm_anchor — refusing to merge without the interaction check." >&2
        exit 10
    fi
fi
# shellcheck disable=SC2329
forge_pre_merge_attempt() {
    local num="$1" head="$2" att="$3" rc=0 what=""
    [ "$PM_IC" = on ] || return 0
    if [ "$att" = 1 ]; then
        what=call
        PM_BASE=$("${GH_CMD:-$GH_READ_BIN}" pr view "$num" --json baseRefName --jq .baseRefName 2>/dev/null) || PM_BASE=""  # swallow-ok: an empty base reads as unknown in the gate
        PM_BASE=${PM_BASE%% *}
        interaction_call pr-merge "$PM_RUN" call "$PM_NWO" "$num" "$head" "$PM_BASE" 300 || rc=$?
        PM_A1=$IC_RESULT PM_TIP=$IC_LIVE
    else
        if _pm_in_scope; then _pm_base_check "$num" || return 1; fi
        [ "$PM_A1" != skip ] || return 0
        what=retry-late
        if [ "$PM_A1" = pass ]; then
            what=retry-late-tip
            interaction_tip_check pr-merge "$PM_RUN" retry-late-tip "$num" "$head" "$PM_TIP" 10 || rc=$?
            if [ "$rc" -eq 1 ]; then rc=0; what=retry-late; fi
        fi
        if [ "$what" = retry-late ]; then
            interaction_call pr-merge "$PM_RUN" retry-late "$PM_NWO" "$num" "$head" "$PM_BASE" 300 || rc=$?
        fi
    fi
    case "$IC_RESULT" in would-refuse|refuse) [ -z "$IC_AUDIT" ] || echo "$IC_AUDIT" >&2 ;; esac
    if [ "$rc" -ne 0 ]; then
        echo "pr-merge: the interaction gate refused PR #$num at $what (${IC_REASON:-refused}) — not merging." >&2
        return 1
    fi
    PM_CMD_T=$(date +%s)
    return 0
}
# shellcheck disable=SC2329
forge_post_merge_attempt() {
    local v
    [ "$PM_IC" = on ] || return 0
    v=$(interaction_cmd_verdict "$4" "$5")
    PM_VERDICTS="${PM_VERDICTS:+$PM_VERDICTS,}$v@$PM_CMD_T"
}

merge_rc=0
merge_err=$(mktemp "${TMPDIR:-/tmp}/pr-merge-err.XXXXXX") || exit 1
forge_pr_merge "$pr_num" "$vetted_head" 2>"$merge_err" || merge_rc=$?
cat "$merge_err" >&2
if [ "$PM_IC" = on ] && [ -n "$PM_A1" ] && [ "$PM_A1" != skip ]; then
    if [ -n "$PM_VERDICTS" ]; then
        interaction_confirm "$PM_NWO" "$pr_num" "$vetted_head" "$PM_BASE" "$PM_VERDICTS" || true
    else
        interaction_receipt pr-merge "$PM_RUN" "$pr_num" "$vetted_head" - not-merged interaction-refused || true
    fi
fi
if [ "$merge_rc" -eq 10 ] && [ "$PM_IC" = on ]; then
    rm -f "$merge_err"
    [ -n "$PM_MOVED" ] || echo "pr-merge: the interaction gate refused the merge. Run scripts/handover/merge-on-green.sh, or prove the interaction first (see the INTERACTION line above)." >&2
    exit 10
fi
if [ "$merge_rc" -eq 0 ]; then
    rm -f "$merge_err"
    jira_auto_transition_on_merge "$pr_num"
    exit 0
fi
if [ "$forge" = "github" ]; then
    _pm_alert "gh pr merge refused (exit $merge_rc): $(tail -n 1 "$merge_err" | cut -c1-200)"
fi
rm -f "$merge_err"

cat >&2 <<'EOF'
pr-merge: merge refused. Do NOT retry via another command path — the auto-mode
classifier flags that as evasion. On GitHub this is usually a branch-protection
/ approval gate: set GH_ADMIN_MERGE_OK=1 in the LAUNCHING shell only if real
branch protection is in play, else defer the merge to the operator. On Bitbucket
a conflict (CLI exit 2) means rebase-and-retry. See
docs/internals/stuck-playbook.md § "a PR merge was blocked".
EOF
exit "$merge_rc"
