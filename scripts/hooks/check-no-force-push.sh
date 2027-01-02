#!/usr/bin/env bash
# Pre-push hook: refuse force-push to protected refs.
#
# Pre-commit framework wires this into the pre-push stage. Stdin
# contract (per git): "local_ref local_sha remote_ref remote_sha" per
# line, where:
# - remote_sha = 0000... if the remote ref does not exist (new branch).
# - Otherwise: remote_sha is the tip of the remote ref. A force-push is
#   detected when remote_sha is NOT reachable from local_sha
#   (i.e., the push would overwrite history on the remote).
#
# Behavior:
# - Force-push to main / refs/heads/main → hard refuse (exit 1).
# - Force-push to any other ref → warn (rc=0). Defense-in-depth; the
#   no-push-to-main hook already blocks any push to main, force or
#   otherwise. This hook adds explicit force-push framing + catches the
#   theoretical case where no-push-to-main is bypassed.
#
# Two-layer relationship: this pre-push hook is the ref-level
# backstop — it sees only the remote/local SHAs (git's stdin contract), NOT the
# command flags, so it CANNOT tell `--force` from `--force-with-lease`. The
# lease-vs-bare distinction is enforced one layer up at PreToolUse: the
# `.claude/settings.json` deny-list blocks bare `git push --force` / `-f`, while
# `auto-approve-safe-bash.sh` grants a `--force-with-lease` push only on a
# non-main branch. The two layers AGREE: force-to-main is refused here and never
# granted there; a safe non-main lease push flows (granted upstream, warned here).
#
# Bypass: SKIP_FORCE_PUSH_GATE=1 git push --force-with-lease ...
#         (logs WARNING; only honored for non-main refs).
set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../guardrails/lib.sh"

z40="0000000000000000000000000000000000000000"
saw_force_main=0
saw_force_other=0
warn_lines=""

judge_update() {
    local local_sha="$1" remote_ref="$2" remote_sha="$3"
    if [ "$remote_sha" = "$z40" ] || [ -z "$remote_sha" ]; then
        return 0
    fi
    if [ "$local_sha" = "$z40" ] || [ -z "$local_sha" ]; then
        return 0
    fi
    if git merge-base --is-ancestor "$remote_sha" "$local_sha" 2>/dev/null; then
        return 0
    fi
    if is_protected_ref "$remote_ref"; then
        local name="${remote_ref#refs/heads/}" msg="ERROR: Force-push to 'main' is not allowed."
        cat >&2 <<EOF
${msg/main/$name}
       Local SHA: $local_sha
       Remote SHA: $remote_sha (would be overwritten)

       No bypass available for $name. Resolve via PR + merge instead.
EOF
        saw_force_main=1
    else
        warn_lines="${warn_lines}WARN: force-push detected on $remote_ref (local $local_sha vs remote $remote_sha)
"
        saw_force_other=1
    fi
}

remote_tip() {
    local remote="$1" ref="$2" out="" rc=0
    [ -n "$remote" ] || return 1
    if command -v timeout >/dev/null 2>&1; then
        out=$(timeout 20 git ls-remote --exit-code -- "$remote" "$ref") || rc=$?
    else
        out=$(git ls-remote --exit-code -- "$remote" "$ref") || rc=$?
    fi
    [ "$rc" -eq 2 ] && return 2
    [ "$rc" -eq 0 ] || return 1
    awk -v r="$ref" '$2 == r { print $1; exit }' <<<"$out"
}

push_lines=""
if [ ! -t 0 ]; then
    push_lines=$(cat)
fi

if [ -n "$push_lines" ]; then
    while read -r _local_ref local_sha remote_ref remote_sha; do
        judge_update "$local_sha" "$remote_ref" "$remote_sha"
    done <<PUSH_LINES
$push_lines
PUSH_LINES
elif [ "${PRE_COMMIT:-}" = "1" ]; then
    pc_remote_ref="${PRE_COMMIT_REMOTE_BRANCH:-}"
    pc_local_sha="${PRE_COMMIT_TO_REF:-}"
    if [ -z "$pc_local_sha" ] && [ -n "${PRE_COMMIT_LOCAL_BRANCH:-}" ]; then
        pc_local_sha=$(git rev-parse --verify --quiet "${PRE_COMMIT_LOCAL_BRANCH}^{commit}") || pc_local_sha=""
    fi
    if [ -z "$pc_remote_ref" ] || [ -z "$pc_local_sha" ]; then
        echo "ERROR: no-force-push: pre-commit reports a pre-push hook run (PRE_COMMIT=1) but gave no pushed ref (PRE_COMMIT_REMOTE_BRANCH / PRE_COMMIT_TO_REF) — refusing the push (cannot tell whether it rewrites history)." >&2
        exit 1
    fi
    judge_update "$pc_local_sha" "$pc_remote_ref" "${PRE_COMMIT_FROM_REF:-}"
    pc_tip=$(remote_tip "${PRE_COMMIT_REMOTE_URL:-${PRE_COMMIT_REMOTE_NAME:-}}" "$pc_remote_ref")
    pc_tip_rc=$?
    case "$pc_tip_rc" in
        0)
            if [ "$pc_tip" != "${PRE_COMMIT_FROM_REF:-}" ]; then
                judge_update "$pc_local_sha" "$pc_remote_ref" "$pc_tip"
            fi
            ;;
        2) ;;
        *)
            if is_protected_ref "$pc_remote_ref" && [ "$saw_force_main" -eq 0 ]; then
                echo "ERROR: no-force-push: could not read the remote tip of '$pc_remote_ref' — refusing the push (cannot tell whether it rewrites history)." >&2
                exit 1
            fi
            ;;
    esac
fi

if [ "$saw_force_main" -eq 1 ]; then
    exit 1
fi

if [ "$saw_force_other" -eq 1 ]; then
    if [ "${SKIP_FORCE_PUSH_GATE:-0}" = "1" ]; then
        printf '%s' "$warn_lines" >&2
        echo "→ no-force-push: SKIP_FORCE_PUSH_GATE=1 — warnings only, proceeding" >&2
        exit 0
    fi
    printf '%s' "$warn_lines" >&2
    echo "→ no-force-push: proceeding with force-push warnings (set SKIP_FORCE_PUSH_GATE=1 to silence)" >&2
    exit 0
fi

exit 0
