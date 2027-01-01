#!/usr/bin/env bash
# evidence: Codex keeps the first refusal and its timing record without grep, or date on Bash 5 and later.
# verify: fix
# mutate: .codex/codex-hook-adapter.sh::clock_ms="${t%???}"::+1
# not-shown: a live Codex session or the cost of the checks themselves (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
w="${TMPDIR:?}/ev-14230-$$"
mkdir "$w" || fail scratch
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/scripts/hooks" || fail setup
export STARTS="$w/starts" CLAUDE_PROJECT_DIR="$w" RUN_HOOK_CHAIN_RUN_LOG="$w/runs"
for name in date grep; do
    real="$(command -v "$name")" || fail "$name missing"
    cat > "$w/bin/$name" <<WRAPPER
#!/bin/sh
echo $name >> "\$STARTS"
exec "$real" "\$@"
WRAPPER
    chmod +x "$w/bin/$name" || fail wrapper
done
cat > "$w/scripts/hooks/talk.sh" <<'CHECK'
printf 'a refusal carries "permissionDecision"\nand the word "deny"\n'
CHECK
cat > "$w/scripts/hooks/split.sh" <<'CHECK'
printf '"permissionDecision":\n"deny"\n'
CHECK
cat > "$w/scripts/hooks/refuse.sh" <<'CHECK'
printf 'notice\n{"permissionDecision"\t: "deny"}\r\n' >&2
CHECK
echo 'echo unexpected >&2; exit 2' > "$w/scripts/hooks/late.sh"

answer="$(printf '%s' '{"hook_event_name":"PreToolUse","tool_name":"Bash"}' |
    PATH="$w/bin:$PATH" bash .codex/codex-hook-adapter.sh talk.sh+refuse.sh+late.sh)" || fail adapter
printf '%s' "$answer" | jq -e '.hookSpecificOutput |
    .permissionDecision == "deny" and .permissionDecisionReason == "notice\n{\"permissionDecision\"\t: \"deny\"}"' >/dev/null || fail reason
jq -e '.exit == 2 and (.ts | sub("\\.[0-9]{3}Z$";"Z") | fromdateiso8601 | (. - now | fabs) < 60)
    and [.members[].outcome] == ["allow","deny"]
    and (.elapsed >= 0 and .elapsed < 60000) and all(.members[]; (.elapsed | type) == "number" and .elapsed >= 0)' "$w/runs" >/dev/null || fail log
echo "Text that only speaks of a refusal passed through, the next check refused, and the log stops there."
answer="$(printf '%s' '{"hook_event_name":"PreToolUse","tool_name":"Bash"}' |
    PATH="$w/bin:$PATH" RUN_HOOK_CHAIN_RUN_LOG="$w/runs-split" bash .codex/codex-hook-adapter.sh split.sh)" || fail adapter
printf '%s' "$answer" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null || fail split-refusal
jq -e '.exit == 2 and [.members[].outcome] == ["deny"] and (.members[0].elapsed | type == "number" and . >= 0)' "$w/runs-split" >/dev/null || fail split-log
echo "A refusal whose words stand on two lines is refused too."
if bash -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]'; then
    [ ! -s "$STARTS" ] || fail "adapter started date or grep"
else
    [ -s "$STARTS" ] && [ -z "$(tr -d 'date\n' < "$STARTS")" ] || fail "expected only date"
fi
echo "EVIDENCE-CLAIM holds"
