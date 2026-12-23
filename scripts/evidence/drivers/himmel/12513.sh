#!/usr/bin/env bash
# evidence: guard-t3-thread-tools allows a wrapped read-only t3_environment_links and still refuses the mutating t3_environment_link
# not-shown: a live T3 server; the hook is fed hand-written PreToolUse payloads
# not-shown: direct (unwrapped) T3 tool calls and the other known tools, which the unit suite covers
set -u

bad=0
export T3_THREAD_TOOLS_OK=0
unset HIMMEL_GUARD_REFUSALS_LOG
export HOME=/nonexistent
cd scripts/hooks || exit 1

probe() {
    local name="$1" want="$2" rc out
    out=$(printf '{"tool_name":"mcp__t3-code__tool_call","tool_input":{"name":"%s","arguments":{}}}' "$name" |
        bash ./guard-t3-thread-tools.sh 2>&1 >/dev/null)
    rc=$?
    echo "wrapped $name: rc=$rc want=$want"
    if [ "$rc" -ne "$want" ]; then bad=$((bad + 1)); return; fi
    if [ "$want" -eq 2 ]; then
        case "$out" in
            *'rule bad-tool-call'*) echo "  refused with rule bad-tool-call" ;;
            *) echo "  refused without rule bad-tool-call"; bad=$((bad + 1)) ;;
        esac
    fi
}

probe t3_environment_links 0
probe t3_environment_link 2

if [ "$bad" -eq 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: $bad probe(s) did not get the expected guard decision"
exit 1
