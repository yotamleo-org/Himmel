#!/usr/bin/env bash
# evidence: the launcher answers clearly when Node can't run: a tool call is not run and says why, a Stop shows the same reason and goes on, and with a stand-in that answers the call goes through.
# verify: fix
# mutate: scripts/lib/run-node.sh::[ -n "$_node" ] || _end node
# not-shown: a real computer without Node, and real Claude Code and Codex sessions there (https://code.claude.com/docs/en/hooks)
# not-shown: the other ways Node can fail to start and the real version managers, which the launcher suites cover (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lib/run-node.sh ] || fail no-launcher

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14007.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
mkdir -p "$case_dir/hooks" "$case_dir/claude" || fail setup-dirs
cp scripts/lib/run-node.sh "$case_dir/hooks/run-node.sh" || fail setup-launcher
: >"$case_dir/hooks/run-hook-with-bash.js" || fail setup-runner

ask() {
    printf '{"hook_event_name":"%s"}' "$1" | env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PROJECT_DIR CLAUDE_DIR="$case_dir/claude" \
        sh "$case_dir/hooks/run-node.sh" "$case_dir/hooks/run-hook-with-bash.js" guard.sh >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
    said=$(cat "$case_dir/err")
    echo "$2, $1: exit $rc: ${said//"$case_dir"/<scratch>}"
}

echo 'resolve_node() { return 1; }' >"$case_dir/hooks/resolve-node.sh" || fail setup-resolver
ask PreToolUse "without Node"
[ "$rc" = 2 ] || fail tool-call-went-through
grep -q '^himmel: Node was not found, .*this call was not run' "$case_dir/err" || fail no-clear-answer
ask Stop "without Node"
[ "$rc" = 1 ] || fail stop-wrong-code
grep -q '^himmel: Node was not found, so this hook did not run' "$case_dir/err" || fail stop-no-clear-answer

printf '#!/bin/sh\nexit 90\n' >"$case_dir/node" || fail setup-node
chmod +x "$case_dir/node" || fail setup-node
printf "resolve_node() { printf '%%s\\\\n' '%s'; }\n" "$case_dir/node" >"$case_dir/hooks/resolve-node.sh" || fail setup-resolver
ask PreToolUse "with a stand-in that answers"
[ "$rc" = 0 ] || fail working-node-refused

echo "EVIDENCE-CLAIM holds"
