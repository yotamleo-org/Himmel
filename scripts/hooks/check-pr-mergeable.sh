#!/usr/bin/env bash
# Pre-push hook: refuse to push when the open PR for the current branch
# has mergeable: CONFLICTING.
#
# Pre-commit framework wires this into the pre-push stage. Stdin
# contract: "local_ref local_sha remote_ref remote_sha" per line — same
# as check-push-target.sh.
#
# Behavior:
# - Drains stdin so the pre-commit framework doesn't deadlock when the
#   push contains many refs.
# - Resolves the current branch via `git symbolic-ref HEAD`.
# - Skips on a protected default (main OR master) / detached
#   HEAD (no PR ever opens for the default branch; detached pushes have no
#   head ref to query).
# - Asks forge_pr_mergeable for the branch's open PR. On GitHub that now
#   computes the conflict LOCALLY via `git merge-tree` rather
#   than reading GitHub's flaky async `mergeable` field. When no PR exists,
#   exits 0 (nothing to gate on).
# - Refuses (exit 1) when the verdict is `CONFLICTING`, UNLESS it is provably
#   stale: the pushed head (PRE_COMMIT_TO_REF, else HEAD) passes
#   `git merge-tree --write-tree` against the fetched base AND the pushed
#   change has no conflict markers. If the merge test itself cannot run, the
#   base must be an ancestor of that head instead.
# - WARNS (never blocks) when this branch's PR CI started under
#   PUSH_WARN_MINUTES (default 15) ago and has checks IN PROGRESS — a re-push
#   cancels them and loses their minutes. Queued-only runs do not warn: ci.yml's
#   concurrency group replaces them for free. Batch a review round's fixes into
#   ONE push. Fails open on any gh/date error.
# - Falls back to exit 0 (best-effort) when gh CLI is missing or
#   unauthenticated — a hard refuse would block pushes whenever the
#   operator works offline.
#
# Bypass: SKIP_PR_MERGEABLE=1 git push ... (logs WARNING).
#
# routes through the forge seam (scripts/lib/forge.sh), so it gates
# GitHub and Bitbucket Cloud. On Bitbucket forge_pr_mergeable always returns
# UNKNOWN (no pre-merge mergeable signal — spec §5.1), so this hook never blocks
# a Bitbucket push; the conflict surfaces at merge time instead.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "check-pr-mergeable.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/forge.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/forge.sh"

while read -r _line; do :; done

if [ "${SKIP_PR_MERGEABLE:-0}" = "1" ]; then
    echo "→ pr-mergeable: SKIP_PR_MERGEABLE=1 — skipping (WARNING: confirm gh pr view --json mergeable is not CONFLICTING before merging)" >&2
    exit 0
fi

branch=$(git symbolic-ref --short HEAD 2>/dev/null || echo "")
if [ -z "$branch" ] || [ "$branch" = "main" ] || [ "$branch" = "master" ]; then
    exit 0
fi

if ! forge_detect >/dev/null 2>&1; then
    echo "→ pr-mergeable: cannot determine forge (no github/bitbucket origin) — skipping (best-effort)" >&2
    exit 0
fi

if ! forge_auth_status 2>/dev/null; then
    echo "→ pr-mergeable: forge CLI missing or unauthenticated — skipping (best-effort)" >&2
    exit 0
fi

mergeable=$(forge_pr_mergeable "$branch" 2>/dev/null || true)

if [ -z "$mergeable" ] || [ "$mergeable" = "null" ]; then
    exit 0
fi

# shellcheck disable=SC2016  # $r/$s are jq variables, not shell
rollup=$(_gh pr view "$branch" --json statusCheckRollup --jq \
    '[.statusCheckRollup[]? | select(.status == "IN_PROGRESS")] as $r
     | ([$r[] | .startedAt // empty] | max // "") as $s
     | "\($r | length)|\($s)"' 2>/dev/null || true)
IFS='|' read -r unfinished started <<< "$rollup"
warn_min="${PUSH_WARN_MINUTES:-15}"
case "$warn_min" in ''|*[!0-9]*) warn_min=15 ;; esac
case "${unfinished:-x}" in
    ''|*[!0-9]*) ;;
    *)
        if [ "$unfinished" -gt 0 ] && [ -n "${started:-}" ]; then
            started_ep=$(date -u -d "$started" +%s 2>/dev/null \
                || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$started" +%s 2>/dev/null || true)
            case "${started_ep:-x}" in
                ''|*[!0-9]*) ;;
                *)
                    age=$(( $(date +%s) - started_ep ))
                    if [ "$age" -lt $(( 10#$warn_min * 60 )) ]; then
                        echo "WARN: pr-mergeable: '$branch' CI started $((age / 60))m ago and $unfinished check(s) are running. A push now cancels them and the minutes spent are lost — batch this round's fixes (and PR body/title edits) into ONE push. Warning only." >&2
                    fi
                    ;;
            esac
        fi
        ;;
esac

case "$mergeable" in
    CONFLICTING)
        base=$(_gh pr view "$branch" --json baseRefName \
                 --jq '.baseRefName' 2>/dev/null || true)
        stale_ok=0
        head="${PRE_COMMIT_TO_REF:-HEAD}"
        if [ -n "$base" ]; then
            git fetch origin "+refs/heads/$base:refs/remotes/origin/$base" >/dev/null 2>&1 || base=""
        fi
        mergeable_rc=1
        if [ -n "$base" ]; then
            mergeable_rc=0
            git merge-tree --write-tree "origin/$base" "$head" >/dev/null 2>&1 || mergeable_rc=$?
            if [ "$mergeable_rc" -gt 1 ]; then
                mergeable_rc=0
                git merge-base --is-ancestor "origin/$base" "$head" >/dev/null 2>&1 || mergeable_rc=1
            fi
        fi
        if [ "$mergeable_rc" -eq 0 ]; then
            diff_rc=0
            push_diff=$(git diff "origin/$base...$head" --no-color --no-ext-diff --no-textconv 2>/dev/null) || diff_rc=$?
            if [ "$diff_rc" -eq 0 ] \
               && ! { grep -qE '^\+<{7,} ' <<< "$push_diff" \
                      && grep -qE '^\+>{7,} ' <<< "$push_diff"; }; then
                stale_ok=1
            fi
        fi

        if [ "$stale_ok" = "1" ]; then
            echo "→ pr-mergeable: PR for '$branch' reads CONFLICTING, but the verdict is provably stale — $head merges into origin/$base without conflicts and the pushed change has no conflict markers. Allowing the push." >&2
            exit 0
        fi

        cat >&2 <<EOF
ERROR: the open PR for branch '$branch' is in CONFLICTING state.

       The verdict is computed against the remote head already on the server,
       so the ONLY way to clear a genuine conflict is to resolve it locally and
       push the resolution — this gate runs on exactly that push.

       Sanctioned recovery (clears a genuine conflict; also unblocks a stale one):
         git fetch origin
         git merge origin/${base:-main}   # or rebase onto it; resolve conflicts
         git push

       The push is allowed once this passes and the change has no conflict markers:
         git merge-tree --write-tree origin/${base:-main} $head

       Inspect:  gh pr view $branch --json mergeable,mergeStateStatus
       Bypass:   SKIP_PR_MERGEABLE=1 git push ...   (operator-set; denied in auto-mode)
EOF
        exit 1
        ;;
    MERGEABLE|UNKNOWN|*)
        exit 0
        ;;
esac
