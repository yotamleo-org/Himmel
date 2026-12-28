#!/usr/bin/env bash
# billed-exempt: hermetic hook-probe driver; feeds literal hook JSON to guard scripts and never starts claude, codex or a model
# evidence: In a T3 child thread a question window and a secret card are refused and the refusal names the parent thread; a top-level thread and a fork may still ask.
# verify: fix
# not-shown: a live T3 window in any harness; Codex, whose hooks get no thread id from T3, so neither refusal works there yet; plan approval
# mutate: scripts/hooks/t3-maintainer-lib.sh::elif .relationshipToParent == "subagent"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'child-question fixture setup failed' >&2; exit 2; }

command -v jq >/dev/null 2>&1 || setup_error
command -v python3 >/dev/null 2>&1 || setup_error
repo=$(pwd -P)
work=$(mktemp -d "${TMPDIR:?}/ev-13391.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home" "$work/t3home/userdata" || setup_error
python3 -I -c '
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT)")
for t, rel, parent in (("child", "subagent", "T-parent"), ("fork", "fork", "T-parent"), ("top", None, None)):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?)", (t, "i", json.dumps({"lineage": {"relationshipToParent": rel, "parentThreadId": parent}})))
con.commit()
' "$work/t3home/userdata/statev2.sqlite" || setup_error

probe() {
    local label="$1" hook="$2" tool="$3" thread="$4" want="$5" rc
    printf '{"tool_name":"%s","tool_input":{}}' "$tool" |
        env -i PATH="$PATH" HOME="$work/home" TMPDIR="$work" T3CODE_HOME="$work/t3home" T3CODE_THREAD_ID="$thread" \
            HIMMEL_GUARD_REFUSALS_LOG="$work/refusals.jsonl" bash "$repo/scripts/hooks/$hook" > "$work/out" 2>&1
    rc=$?
    echo "$label: rc=$rc want=$want"
    [ "$rc" = "$want" ] || fail "$label"
    [ "$want" = 0 ] || grep -q 'parent thread T-parent' "$work/out" || fail "$label: the refusal does not name the parent"
}

probe "question in a child" block-worker-askuserquestion.sh AskUserQuestion child 2
probe "question in a top-level thread" block-worker-askuserquestion.sh AskUserQuestion top 0
probe "question in a fork" block-worker-askuserquestion.sh AskUserQuestion fork 0
probe "secret card in a child" guard-t3-thread-tools.sh mcp__t3-code__request_secret child 2
probe "secret card in a top-level thread" guard-t3-thread-tools.sh mcp__t3-code__request_secret top 0

echo "EVIDENCE-CLAIM holds"
