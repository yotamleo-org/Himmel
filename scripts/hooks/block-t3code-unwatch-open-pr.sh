#!/usr/bin/env bash
# PreToolUse hook (mcp__t3-code__unwatch_pull_request): deny while the PR is OPEN.
# Fails OPEN with a stderr WARNING when the PR cannot be resolved or read: a
# nudge must never trap the agent in a watch it cannot leave.
# Override: T3CODE_UNWATCH_OK=1 in the launching shell (a per-call prefix does
# not reach the hook); the allow is printed to stderr.
set -uo pipefail

warn() { echo "block-t3code-unwatch-open-pr: WARNING: $* - allowing the unwatch (fail open)" >&2; }

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-t3code-unwatch-open-pr.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || { warn "jq missing"; exit 0; }

input=""
IFS= read -r -d '' input 2>/dev/null || true  # swallow-ok: read -d '' returns 1 at EOF by design

tool=$(jq -r '.tool_name // ""' <<<"$input") || { warn "hook input is not JSON"; exit 0; }
case "$tool" in
    *unwatch_pull_request) ;;
    mcp__t3-code__tool_call | mcp__t3_code__tool_call | mcp__t3_code_direct__tool_call)
        if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/t3-tool-call.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/t3-tool-call.sh"; } 2>/dev/null; then
            warn "lib/t3-tool-call.sh missing; guard-t3-thread-tools judges the wrapped call"; exit 0
        fi
        t3_tool_call_unwrap "${tool%tool_call}" || { warn "the tool_call wrapper is unreadable ($T3_UNWRAP_WHY); guard-t3-thread-tools refuses it"; exit 0; }
        case "$tool" in *__unwatch_pull_request) ;; *) exit 0 ;; esac
        ;;
    *) exit 0 ;;
esac

pr_in=$(jq -c --arg w "${T3_WRAPPED:-0}" '
    .tool_input | objects | del(.toolSummary)
    | if $w == "1" then del(._wrapper) else . end
' <<<"$input") || pr_in=""
[ -n "$pr_in" ] || pr_in='{}'

target=$(jq -r '
    def pr_url: strings | match("github[.]com/[^/[:space:]]+/[^/[:space:]]+/pull/[0-9]+").string;
    first(
        ((.url, .pullRequest, .pr, .pullRequestUrl) | pr_url),
        ((.number // .prNumber // .pullRequestNumber // .pr // .pullRequest) | tostring | select(test("^[0-9]+$"))),
        (.. | pr_url)
    )
' <<<"$pr_in") || target=""
if [[ "$target" == github.com/* ]]; then
    repo=${target%%/pull/*}
    num=${target##*/}
else
    num=$target
    repo=$(jq -r '(.repository // .repo // "") | tostring' <<<"$pr_in")
    owner=$(jq -r '(.owner // "") | tostring' <<<"$pr_in")
    case "$repo" in
        */*) ;;
        '') ;;
        *) if [ -n "$owner" ]; then repo="$owner/$repo"; else repo=""; fi ;;
    esac
fi
case "$num" in
    ''|*[!0-9]*) warn "no PR number in tool_input"; exit 0 ;;
esac

gh_cmd=${GH_CMD:-gh}
if [ -n "$repo" ]; then
    view=$("$gh_cmd" pr view "$num" --repo "$repo" --json state,mergeStateStatus,reviewDecision 2>/dev/null)  # swallow-ok: rc is checked right below and warns
else
    view=$("$gh_cmd" pr view "$num" --json state,mergeStateStatus,reviewDecision 2>/dev/null)  # swallow-ok: rc is checked right below and warns
fi
rc=$?
if [ "$rc" != 0 ]; then warn "gh pr view $num failed (rc=$rc)"; exit 0; fi

state=$(jq -r '.state // ""' <<<"$view") || state=""
if [ -z "$state" ]; then warn "gh pr view $num gave no state"; exit 0; fi
merge_state=$(jq -r '.mergeStateStatus // ""' <<<"$view")
review=$(jq -r '.reviewDecision // ""' <<<"$view")
label="PR ${repo}#$num"

case "$state" in
    OPEN) ;;
    MERGED|CLOSED) exit 0 ;;
    *) warn "gh pr view $num gave an unexpected state '$state'"; exit 0 ;;
esac

if [ "${T3CODE_UNWATCH_OK:-0}" = "1" ]; then
    msg="$label unwatched while state=OPEN mergeStateStatus=$merge_state reviewDecision=${review:-none} (T3CODE_UNWATCH_OK=1)"
    echo "block-t3code-unwatch-open-pr: override: $msg" >&2
    exit 0
fi

cat >&2 <<EOF
BLOCKED: unwatch_pull_request refused - $label is still open (state=OPEN).
  state=OPEN mergeStateStatus=$merge_state reviewDecision=${review:-none}
"All required checks passed" is not "merged": nothing watches the PR once it is unwatched.
Keep the watch until the PR is MERGED or CLOSED.
Operator-directed stop only: relaunch the agent from a shell with T3CODE_UNWATCH_OK=1 (the allow is printed to stderr).
EOF
exit 2
