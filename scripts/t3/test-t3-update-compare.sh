#!/usr/bin/env bash
# Promise: a build that drops a tool or a source file is flagged before an update.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE

SCRIPT="$(cd "$(dirname "$0")" && pwd)/t3-update-compare.sh"
. "${SCRIPT%/*}/../lib/prim.sh" || exit 1
TMP="$(tmpdir)" || exit 1
trap 'rm -rf "$TMP"' EXIT
FAIL=0

g() { git -C "$TMP/t3" -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
snapshot() { g add -A && g commit -qm "$1" && g tag "$1"; }
row() {
    local name="$1" want="$2" needle="$3" rc out
    shift 3
    out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?
    if [ "$rc" = "$want" ] && { [ -z "$needle" ] || grep -qF -- "$needle" <<<"$out"; }; then
        echo "ok   $name"
    else
        echo "FAIL $name: rc=$rc want=$want out=$out"
        FAIL=$((FAIL + 1))
    fi
}

mkdir -p "$TMP/t3/packages/contracts/src" "$TMP/t3/apps/server/src/provider/Drivers" "$TMP/t3/apps/server/src/mcp/toolkits/orchestrator"
git init -q "$TMP/t3" || exit 1
for f in packages/contracts/src/providerInstance.ts packages/contracts/src/managedPolicy.ts \
    apps/server/src/provider/ProviderInstanceRegistry.ts apps/server/src/provider/Drivers/ClaudeSkills.ts; do
    echo "export const present = true;" > "$TMP/t3/$f"
done
echo "const role = 1; const instanceId = 2;" > "$TMP/t3/packages/contracts/src/orchestratorMcp.ts"
tools="$TMP/t3/apps/server/src/mcp/toolkits/orchestrator/tools.ts"
printf 'make("delegate_task");\nmake("task_status");\n' > "$tools"
snapshot old || exit 1
printf 'make("delegate_work");\nmake("task_status");\n' > "$tools"
echo 'make("delegate_task");' > "$TMP/t3/apps/server/src/mcp/toolkits/orchestrator/tools.test.ts"
snapshot renamed || exit 1
printf 'make("delegate_task");\nmake("task_status");\nmake("extra_tool");\n' > "$tools"
snapshot added || exit 1
rm "$TMP/t3/apps/server/src/provider/Drivers/ClaudeSkills.ts"
snapshot dropped || exit 1
echo "export const present = true;" > "$TMP/t3/apps/server/src/provider/Drivers/ClaudeSkills.ts"
printf '// make("delegate_task");\nmake("task_status");\n' > "$tools"
snapshot commented || exit 1
g branch nowhere || exit 1
g config --local grep.lineNumber true || exit 1

row "U1: one tool renamed: ends with 1 and names it, a test file that still spells it does not count" 1 \
    'GONE name: delegate_task stands in old and not in renamed' --clone "$TMP/t3" old renamed
row "U1: the difference is printed" 1 '+make("delegate_work");' --clone "$TMP/t3" old renamed
row "U2 control: the same tree twice" 0 'every listed file and name of old is in old' --clone "$TMP/t3" old old
row "U2 control: a new tool only" 0 '+make("extra_tool");' --clone "$TMP/t3" old added
row "a listed file that is gone ends with 1" 1 'GONE file: apps/server/src/provider/Drivers/ClaudeSkills.ts is not in dropped' --clone "$TMP/t3" old dropped
row "a name left only in a comment line is gone" 1 'GONE name: delegate_task stands in old and not in commented' \
    --clone "$TMP/t3" old commented
GIT_DIR="$TMP/elsewhere" row "an inherited GIT_DIR does not replace --clone" 0 'every listed file and name of old is in old' \
    --clone "$TMP/t3" old old
row "a branch is no build tag, so an unknown tag cannot be compared" 2 'no tag nowhere' --clone "$TMP/t3" old nowhere
row "a folder that is no clone cannot be compared" 2 'no tag old' --clone "$TMP" old renamed
row "a commit beside a tag is no build tag" 2 'no tag renamed~1' --clone "$TMP/t3" old 'renamed~1'
row "a missing argument cannot be compared" 2 'usage:' --clone "$TMP/t3" old

[ "$FAIL" = 0 ] || { echo "$FAIL row(s) failed"; exit 1; }
echo "all rows pass"
