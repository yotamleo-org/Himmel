#!/usr/bin/env bash
# merge-public-on-green.sh: SHA-bound merge of a PUBLIC repo PR, run only by the Telegram bridge (--help).
set -uo pipefail

if [ -n "${CLAUDECODE:-}" ]; then
    echo "merge-public-on-green: refusing — invoked from inside a Claude Code session (CLAUDECODE set). This chokepoint is bridge-only; the public merge stays operator-authorized via Telegram /mergepub, never agent-invoked." >&2
    exit 19
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH="gh"
CHECK_CI="$SCRIPT_DIR/check-ci.sh"
REPO="${CR_PUBLIC_REPO:-yotamleo-org/Himmel}" # env-literal-ok: the pinned public repo's canonical slug is the default

pr=""
sha=""
DRY_RUN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help)
            cat <<'EOF'
merge-public-on-green.sh: the sanctioned auto-merge for the PUBLIC repo, run only by
the Telegram bridge's /mergepub command. It refuses inside a Claude Code session.

Usage: merge-public-on-green.sh <pr> <sha> [--dry-run]
  pr         PR number (required)
  sha        operator-approved head SHA, >=12 hex chars (required)
  --dry-run  run every gate, print the intended merge, then stop (no merge)

Exit codes:
  0   help printed, merged, or --dry-run passed every gate
  1   bad usage (missing/malformed args)
  10  cannot resolve the PR's repo, or it is not the pinned public repo
  11  required tool missing (gh / git)
  12  PR is not OPEN (closed/merged/not found), incl. at the pre-merge re-verify
  13  cannot resolve PR metadata (auth/network)
  14  PR base is not the repo's default branch, at the first or pre-merge check
  15  head SHA mismatch ("head moved"), at the first or pre-merge check
  16  check-ci gate not green (only its exit 0 passes)
  17  audit sink not writable, or the MERGING record could not be written
  18  merge failed, or an accepted merge never confirmed MERGED
  19  refused: invoked from inside a Claude Code session (CLAUDECODE set)

GATE INTEGRITY: `gh` and `check-ci.sh` are not environment-overridable.
`gh` still resolves from PATH.

Environment:
  CR_PUBLIC_REPO             The bridge sets the trusted owner/name for every merge
                             check. Changing it changes the repository that can be
                             merged. Defaults to the Himmel public repository.
  MERGE_PUBLIC_ON_GREEN_LOG  audit-log path (default:
                             <git dir>/merge-public-on-green.log)
EOF
            printf '\nPinned repo for this run: %s\n' "$REPO"
            exit 0 ;;
        -*) echo "merge-public-on-green: unknown option: $1" >&2; exit 1 ;;
        *)
            if [ -z "$pr" ]; then pr="$1"
            elif [ -z "$sha" ]; then sha="$1"
            else echo "merge-public-on-green: too many arguments (unexpected '$1')" >&2; exit 1
            fi
            shift ;;
    esac
done

if [ -z "$pr" ] || [ -z "$sha" ]; then
    echo "merge-public-on-green: usage: merge-public-on-green.sh <pr> <sha> [--dry-run]" >&2
    exit 1
fi
case "$pr" in
    ''|*[!0-9]*) echo "merge-public-on-green: bad PR number: '$pr'" >&2; exit 1 ;;
esac
case "$sha" in
    *[!0-9a-f]*) echo "merge-public-on-green: bad SHA (non-hex or multi-line): '$sha'" >&2; exit 1 ;;
esac
if [ "${#sha}" -lt 12 ] || [ "${#sha}" -gt 40 ]; then
    echo "merge-public-on-green: bad SHA (expected 12-40 lowercase hex chars): '$sha'" >&2
    exit 1
fi

command -v git >/dev/null 2>&1 || { echo "merge-public-on-green: required tool 'git' not on PATH" >&2; exit 11; }
command -v "$GH" >/dev/null 2>&1 || { echo "merge-public-on-green: required tool 'gh' not on PATH" >&2; exit 11; }

_audit_sink() {
    if [ -n "${MERGE_PUBLIC_ON_GREEN_LOG:-}" ]; then printf '%s' "$MERGE_PUBLIC_ON_GREEN_LOG"; return; fi
    local gd; gd=$(git rev-parse --git-dir 2>/dev/null || true)
    [ -n "$gd" ] && printf '%s' "$gd/merge-public-on-green.log"
}
audit() {
    local line ts logf rc=0
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo '?')
    line="$ts merge-public-on-green $*"
    echo "$line"
    logf=$(_audit_sink)
    if [ -n "$logf" ]; then
        printf '%s\n' "$line" >>"$logf" 2>/dev/null || {
            echo "merge-public-on-green: WARNING — could not write the audit log at $logf" >&2
            rc=1
        }
    fi
    return "$rc"
}
audit_preflight() {
    local logf; logf=$(_audit_sink)
    [ -z "$logf" ] && return 1
    ( printf '' >>"$logf" ) 2>/dev/null && return 0
    return 1
}

gh_pr_view() { "$GH" pr view "$pr" --repo "$REPO" "$@"; }

meta=""
meta_rc=0
meta=$(gh_pr_view --json state,url,number,headRefOid,baseRefName \
        --jq '"\(.state)|\(.url)|\(.number)|\(.headRefOid)|\(.baseRefName)"' 2>&1) || meta_rc=$?
if [ "$meta_rc" -ne 0 ]; then
    if printf '%s' "$meta" | grep -qi 'no pull requests found\|could not resolve to a PullRequest'; then
        echo "merge-public-on-green: PR #$pr not found in $REPO — refusing (nothing to merge)." >&2
        audit "REFUSED reason=no-open-pr repo=$REPO pr=#$pr"
        exit 12
    fi
    echo "merge-public-on-green: could not query PR #$pr in $REPO (auth/network?): ${meta:-<no output>} — refusing. Re-run." >&2
    audit "REFUSED reason=pr-query-failed repo=$REPO pr=#$pr"
    exit 13
fi
pr_state=${meta%%|*}; _rest=${meta#*|}
pr_url=${_rest%%|*}; _rest=${_rest#*|}
pr_num=${_rest%%|*}; _rest=${_rest#*|}
head_sha=${_rest%%|*}; pr_base=${_rest#*|}

if [ "$pr_num" != "$pr" ]; then
    echo "merge-public-on-green: gh answered for PR #$pr_num, not the requested #$pr — refusing." >&2
    audit "REFUSED reason=pr-number-mismatch requested=#$pr got=#$pr_num repo=$REPO"
    exit 13
fi

case "$pr_url" in
    https://github.com/*/pull/*) ;;
    *)
        echo "merge-public-on-green: cannot resolve PR #$pr's repo from its URL ('${pr_url:-<empty>}') — refusing." >&2
        audit "REFUSED reason=bad-pr-url url=${pr_url:-empty} pr=#$pr"
        exit 10 ;;
esac
owner=$(printf '%s' "$pr_url" | sed -n 's|^https://[^/]*/\([^/]*\)/.*|\1|p')
name=$(printf '%s' "$pr_url"  | sed -n 's|^https://[^/]*/[^/]*/\([^/]*\)/.*|\1|p')
nwo="$owner/$name"
if [ -z "$owner" ] || [ -z "$name" ]; then
    echo "merge-public-on-green: cannot parse owner/repo from '$pr_url' — refusing." >&2
    audit "REFUSED reason=bad-pr-url url=$pr_url pr=#$pr"
    exit 10
fi
if [ "$nwo" != "$REPO" ]; then
    echo "merge-public-on-green: PR #$pr resolves to $nwo, not the pinned repo $REPO — refusing. This lever only merges PRs in $REPO." >&2
    audit "REFUSED reason=wrong-repo pr_repo=$nwo pinned_repo=$REPO pr=#$pr"
    exit 10
fi
if [ -z "$head_sha" ]; then
    echo "merge-public-on-green: cannot read PR #$pr's head SHA — cannot certify a merge target. Re-run." >&2
    audit "REFUSED reason=no-head-sha repo=$REPO pr=#$pr"
    exit 13
fi

case "$pr_state" in
    OPEN) ;;
    *)
        echo "merge-public-on-green: PR #$pr is ${pr_state:-<unknown>} (not OPEN) — nothing to merge." >&2
        audit "REFUSED reason=no-open-pr state=${pr_state:-unknown} repo=$REPO pr=#$pr"
        exit 12 ;;
esac

default_branch=$("$GH" repo view "$REPO" --json defaultBranchRef --jq '.defaultBranchRef.name // ""' 2>/dev/null || true)
if [ -z "$pr_base" ] || [ -z "$default_branch" ]; then
    echo "merge-public-on-green: cannot determine PR #$pr's base ('${pr_base:-<empty>}') or $REPO's default branch ('${default_branch:-<empty>}') — refusing. Re-run." >&2
    audit "REFUSED reason=base-branch-undeterminable pr_base=${pr_base:-empty} default_branch=${default_branch:-empty} repo=$REPO pr=#$pr"
    exit 14
fi
if [ "$pr_base" != "$default_branch" ]; then
    echo "merge-public-on-green: PR #$pr targets '$pr_base', not $REPO's default branch '$default_branch' — refusing." >&2
    audit "REFUSED reason=wrong-base-branch pr_base=$pr_base authorized_branch=$default_branch repo=$REPO pr=#$pr"
    exit 14
fi

case "$head_sha" in
    "$sha"*) ;;
    *)
        echo "merge-public-on-green: PR #$pr's head is $head_sha, which does not match the operator-approved SHA $sha — head moved. Refusing; request a fresh ready report." >&2
        audit "REFUSED reason=head-moved approved_sha=$sha actual_head=$head_sha repo=$REPO pr=#$pr"
        exit 15 ;;
esac

if [ ! -f "$CHECK_CI" ]; then
    echo "merge-public-on-green: check-ci.sh not found at $CHECK_CI — cannot certify green. Refusing." >&2
    audit "REFUSED reason=no-check-ci repo=$REPO pr=#$pr"
    exit 16
fi
ci_rc=0
bash "$CHECK_CI" "$pr_url" || ci_rc=$?
if [ "$ci_rc" -ne 0 ]; then
    echo "merge-public-on-green: check-ci gate did not pass (exit $ci_rc) — not merging. Address the gate, then re-send /mergepub." >&2
    audit "REFUSED reason=gate-not-green gate=check-ci:$ci_rc repo=$REPO pr=#$pr sha=$sha"
    exit 16
fi

fresh=$(gh_pr_view --json state,baseRefName,headRefOid \
        --jq '"\(.state)|\(.baseRefName)|\(.headRefOid)"' 2>/dev/null || true)
fresh_state=${fresh%%|*}; _rest=${fresh#*|}
fresh_base=${_rest%%|*}; fresh_head=${_rest#*|}
if [ "$fresh_state" != "OPEN" ]; then
    echo "merge-public-on-green: PR #$pr is no longer OPEN ('${fresh_state:-<unknown>}') right before merging — refusing." >&2
    audit "REFUSED reason=no-open-pr-premerge state=${fresh_state:-unknown} repo=$REPO pr=#$pr"
    exit 12
fi
if [ -z "$fresh_base" ] || [ "$fresh_base" != "$default_branch" ]; then
    echo "merge-public-on-green: PR #$pr's base changed since the gate (was '$pr_base', now '${fresh_base:-<empty>}', default '$default_branch') — refusing." >&2
    audit "REFUSED reason=base-branch-changed pr_base_at_gate=$pr_base pr_base_now=${fresh_base:-empty} default_branch=$default_branch repo=$REPO pr=#$pr"
    exit 14
fi
case "$fresh_head" in
    "$sha"*) ;;
    *)
        echo "merge-public-on-green: PR #$pr's head changed since the gate (was $head_sha, now ${fresh_head:-<empty>}) — refusing. Head moved during the CI wait; request a fresh ready report." >&2
        audit "REFUSED reason=head-moved-premerge approved_sha=$sha actual_head=${fresh_head:-empty} repo=$REPO pr=#$pr"
        exit 15 ;;
esac

threads_rc=0
bash "$CHECK_CI" "$pr_url" --threads-only || threads_rc=$?
if [ "$threads_rc" -ne 0 ]; then
    echo "merge-public-on-green: review state changed since the gate (check-ci --threads-only exit $threads_rc: unresolved thread / changes-requested) — refusing. Re-send /mergepub after it clears." >&2
    audit "REFUSED reason=review-blocked-premerge gate=threads-only:$threads_rc repo=$REPO pr=#$pr sha=$sha"
    exit 16
fi

if ! audit_preflight; then
    logf=$(_audit_sink)
    if [ -z "$logf" ]; then
        echo "merge-public-on-green: no durable audit sink resolvable (not in a git repo and MERGE_PUBLIC_ON_GREEN_LOG unset) — refusing (an unauditable merge must not proceed). Set MERGE_PUBLIC_ON_GREEN_LOG to a writable path." >&2
        audit "REFUSED reason=audit-sink-unresolvable repo=$REPO pr=#$pr sha=$sha"
    else
        echo "merge-public-on-green: audit sink '$logf' is not writable — refusing (an unauditable merge must not proceed). Set MERGE_PUBLIC_ON_GREEN_LOG to a writable path." >&2
        audit "REFUSED reason=audit-sink-unwritable sink=$logf repo=$REPO pr=#$pr sha=$sha"
    fi
    exit 17
fi

if [ "$DRY_RUN" -eq 1 ]; then
    audit "DRYRUN would-merge repo=$REPO pr=#$pr sha=$sha gate=check-ci:0"
    echo "merge-public-on-green: [dry-run] gates passed — would squash-merge PR #$pr @ $fresh_head (repo $REPO). Not merging."
    exit 0
fi

if ! audit "MERGING repo=$REPO pr=#$pr sha=$sha gate=check-ci:0"; then
    echo "merge-public-on-green: could not record the MERGING audit record at $(_audit_sink) — refusing (an unauditable merge must not proceed)." >&2
    exit 17
fi

pr_state_now() { "$GH" pr view "$pr" --repo "$REPO" --json state --jq .state 2>/dev/null || true; }

merge_rc=0
merge_out=$("$GH" pr merge "$pr" --repo "$REPO" --squash --admin --match-head-commit "$fresh_head" 2>&1) || merge_rc=$?
if [ "$merge_rc" -eq 0 ]; then
    final_state=""
    tries=0
    while [ "$tries" -lt 30 ]; do
        final_state=$(pr_state_now)
        case "$final_state" in
            MERGED) break ;;
            OPEN|'') ;;
            *) break ;;
        esac
        tries=$((tries + 1))
        [ "$tries" -lt 30 ] && sleep 2
    done
    if [ "$final_state" = "MERGED" ]; then
        audit "MERGED repo=$REPO pr=#$pr sha=$sha gate=check-ci:0"
        echo "merge-public-on-green: merged PR #$pr @ $fresh_head (repo $REPO, squash). ${merge_out:-}"
        exit 0
    fi
    echo "merge-public-on-green: gh accepted the merge but PR #$pr is '${final_state:-<unreadable>}' (not MERGED) after polling — refusing to report an unconfirmed merge. Check the PR; do NOT retry via a different command path." >&2
    audit "REFUSED reason=merge-unconfirmed state=${final_state:-unreadable} repo=$REPO pr=#$pr sha=$sha"
    exit 18
fi

echo "merge-public-on-green: merge failed (gh rc=$merge_rc): ${merge_out:-<no output>}" >&2
echo "merge-public-on-green: if the head moved since the gate, this is the --match-head-commit safeguard — request a fresh ready report; do NOT retry via a different command path." >&2
audit "REFUSED reason=merge-failed gh_rc=$merge_rc repo=$REPO pr=#$pr sha=$sha"
exit 18
