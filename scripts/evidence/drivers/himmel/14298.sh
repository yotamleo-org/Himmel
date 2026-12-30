#!/usr/bin/env bash
# evidence: Each of the 17 checks before a shell command, ending with another code or without an answer, refuses the call by its name and says to try again; the lesson fence hook answers 0 or 2 only.
# verify: fix
# mutate: scripts/hooks/run-hook-with-bash.js::'block-busy-loop.sh',
# not-shown: macOS, the time of the whole entry, and a real check that is slow on a loaded machine; the checks here are made-up stand-ins with the real names.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
. "$root/scripts/lib/prim.sh" || fail "no scratch helper"
work="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$work"' EXIT
export HIMMEL_HOOK_INTEGRITY_DIR="$work/pins" HIMMEL_AGENT_FAULTS_FILE="$work/faults" RUN_HOOK_CHAIN_SKIP_LOG="$work/skips" RUN_HOOK_CHAIN_RUN_LOG="$work/runs"
unset HIMMEL_READINESS HIMMEL_WORKER HIMMEL_LESSON_LOOP HIMMEL_CONSOLE

call='{"session_id":"ev","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'
checks="guard-readiness-tools block-docker-privesc block-infra-destroy block-merged-pr-commit block-unresolved-cr-merge
block-worker-write-fence block-graphify-egress block-rogue-codex-exec block-lesson-enforcement-writes guard-chief-foreground
guard-chief-kill block-agent-native-egress guard-judge-writes guard-rm-writes block-busy-loop block-vault-sweep peer-taint-gate"

ask() {
    local name=$1 end=$2 window=$3
    printf 'cat >/dev/null\n%s\n' "$end" >"$work/$name.sh"
    printf '%s' "$call" | node "$root/scripts/hooks/run-hook-with-bash.js" --chain --entry-timeout-s=120 --each "--window-s=$window" "$work/$name.sh" 2>"$work/text" >/dev/null
    rc=$?
}

for name in $checks; do
    for end in 'exit 7:30' 'exec sleep 20:1'; do
        ask "$name" "${end%:*}" "${end##*:}"
        [ "$rc" -eq 2 ] || fail "$name, '${end%:*}': exit $rc, the call was let through"
        grep -q "DENY $name.sh (" "$work/text" || fail "$name, '${end%:*}': the text does not name the check"
        grep -q 'Try the same command again' "$work/text" || fail "$name, '${end%:*}': no next step"
    done
    ask "$name" 'exit 0' 30
    [ "$rc" -eq 0 ] || fail "$name: an ordinary pass is refused (exit $rc)"
done

mkdir -p "$work/tree/hooks/lib" "$work/tree/guardrails"
cp "$root/scripts/hooks/block-lesson-enforcement-writes.sh" "$work/tree/hooks/" || fail "no lesson hook"
cp "$root/scripts/hooks/lib/hook-jq.sh" "$work/tree/hooks/lib/" || fail "no jq helper"
fence() {
    printf 'cat >/dev/null\nexit %s\n' "$1" >"$work/tree/guardrails/lesson-write-fence.sh"
    printf '%s' "$call" | HIMMEL_LESSON_LOOP=1 bash "$work/tree/hooks/block-lesson-enforcement-writes.sh" >/dev/null 2>&1
    rc=$?
}
fence 0
[ "$rc" -eq 0 ] || fail "lesson hook with a passing fence: exit $rc"
fence 7
[ "$rc" -eq 2 ] || fail "lesson hook with a fence ending 7: exit $rc"

echo "17 checks refuse by name, ordinary passes go through, the lesson hook answers 2"
echo "EVIDENCE-CLAIM holds"
