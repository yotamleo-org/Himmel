#!/usr/bin/env bash
# t3-update-compare.sh --clone <dir> <old tag> <new tag>: what two T3 Code builds differ in, where himmel depends on them.
# Exit 0 nothing we depend on is gone, 1 something is, 2 could not compare. Reads only. Page: docs/internals/t3-updates.md.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE

FILES=(
    packages/contracts/src/orchestratorMcp.ts
    packages/contracts/src/providerInstance.ts
    packages/contracts/src/managedPolicy.ts
    apps/server/src/provider/ProviderInstanceRegistry.ts
    apps/server/src/provider/Drivers/ClaudeSkills.ts
)
SHOWN=("${FILES[@]}" apps/server/src/mcp/toolkits)
SEARCHED=(apps/server/src packages/contracts/src)
NO_TESTS=':(exclude,glob)**/*.test.ts'
NAMES=(
    t3_thread_launch create_threads delegate_task schedule_task run_scheduled_task_now t3_worktree_handoff
    t3_queue t3_pending_request t3_thread_configure t3_thread_transfer t3_thread_update t3_thread_send
    t3_thread_send_attachments t3_thread_organize t3_thread_read t3_thread_wait t3_thread_list t3_thread_search
    t3_thread_interrupt t3_worktree_status t3_worktree_list task_status task_cancel list_thread_pull_requests
    list_thread_issues pull_request_create pull_request_review pull_request_merge unwatch_pull_request tool_call
    instanceId providerInstanceId delegatedFrom title threadId targetThreadId target modelSelection threads
    message task workspaceStrategy environmentId isolation scheduledTaskId taskId schedule bindToCurrentThread
    freshSession freshContext notifyOnCompletion role options model launchArgs providerInstances runtimeEqual readClaudeLaunchArgSettings
)

die() { echo "t3-update-compare: $1" >&2; exit 2; }

[ "$#" = 4 ] && [ "$1" = --clone ] || die "usage: t3-update-compare.sh --clone <dir> <old tag> <new tag>"
clone=$2 old=$3 new=$4
for t in "$old" "$new"; do
    { git -C "$clone" show-ref -q --verify "refs/tags/$t" &&
        git -C "$clone" rev-parse -q --verify "refs/tags/$t^{commit}" >/dev/null; } || die "no tag $t in $clone (git -C <dir> fetch origin tag <tag>)"
done

git -C "$clone" --no-pager diff --no-color "refs/tags/$old" "refs/tags/$new" -- "${SHOWN[@]}" "$NO_TESTS" || die "the difference cannot be read"

stands() {
    local out rc
    out=$(git -C "$clone" grep -h --no-line-number --no-column --no-color -w -F -e "$1" "refs/tags/$2" -- "${SEARCHED[@]}" "$NO_TESTS"); rc=$?
    [ "$rc" -le 1 ] || die "the tree of $2 cannot be searched"
    [ -n "$out" ] || return 1
    grep -qvE '^[[:space:]]*(//|/\*|\*)' <<<"$out"; rc=$?
    [ "$rc" -le 1 ] || die "the lines found in $2 cannot be read"
    return "$rc"
}

gone=0
for f in "${FILES[@]}"; do
    found=$(git -C "$clone" ls-tree --name-only "refs/tags/$new" -- "$f") || die "the tree of $new cannot be read"
    [ -n "$found" ] && continue
    echo "GONE file: $f is not in $new"
    gone=1
done
for n in "${NAMES[@]}"; do
    if stands "$n" "$old" && ! stands "$n" "$new"; then
        echo "GONE name: $n stands in $old and not in $new"
        gone=1
    fi
done
[ "$gone" = 0 ] || exit 1
echo "t3-update-compare: every listed file and name of $old is in $new"
