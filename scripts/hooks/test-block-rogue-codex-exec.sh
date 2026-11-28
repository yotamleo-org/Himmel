#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2181,SC2016 # compact status assertions; SC2016: raw-shape command strings are intentionally single-quoted literals.
# Tests for block-rogue-codex-exec.sh.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/block-rogue-codex-exec.sh"

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }

ERR="$(mktemp)"
trap 'rm -f "$ERR"' EXIT

run_hook() {
  printf '{"tool_name":"%s","tool_input":{"command":%s}}' "$1" "$(printf '%s' "$2" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>console.log(JSON.stringify(d)))' 2>/dev/null || printf '%s' "$2" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')" | bash "$HOOK" >/dev/null 2>"$ERR"
  RC=$?
}

run_hook Bash 'codex exec --sandbox workspace-write "do the thing"'
[ "$RC" -eq 2 ] && pass "raw codex exec blocked" || fail "raw shape allowed (rc=$RC)"
grep -q "dispatch-codex-exec.sh" "$ERR" || fail "refusal does not name the chokepoint"
grep -q "CODEX_EXEC_RAW_OK=1" "$ERR" || fail "refusal does not name the bypass"

run_hook Bash 'bash scripts/codex/dispatch-codex-exec.sh --worktree .claude/worktrees/wt do-it'
[ "$RC" -eq 0 ] && pass "chokepoint invocation allowed" || fail "chokepoint blocked (rc=$RC)"
run_hook Bash 'bash /c/Users/y/Documents/github/himmel/scripts/codex/dispatch-codex-exec.sh --worktree wt exec-something'
[ "$RC" -eq 0 ] && pass "absolute-path chokepoint invocation allowed" || fail "absolute chokepoint blocked (rc=$RC)"

run_hook Bash 'codex exec do-it # dispatch-codex-exec.sh'
[ "$RC" -eq 2 ] && pass "comment-spoofed chokepoint name still blocked" || fail "comment spoof bypassed the guard (rc=$RC)"

run_hook Bash 'codex --version'
[ "$RC" -eq 0 ] && pass "codex without exec allowed" || fail "diagnostics blocked (rc=$RC)"

run_hook Bash 'codex login status'
[ "$RC" -eq 0 ] && pass "codex login allowed" || fail "codex login blocked (rc=$RC)"

run_hook Bash 'git commit -m "feat: block rogue codex exec dispatch"'
[ "$RC" -eq 0 ] && pass "tokens in quoted commit message allowed" || fail "commit message false positive (rc=$RC)"

run_hook Bash 'grep -rn "codex exec" scripts/hooks/'
[ "$RC" -eq 0 ] && pass "tokens in grep pattern allowed" || fail "grep pattern false positive (rc=$RC)"

run_hook Bash 'echo hello'
[ "$RC" -eq 0 ] && pass "token-free command allowed" || fail "token-free blocked (rc=$RC)"

run_hook Bash 'echo codex exec'
[ "$RC" -eq 0 ] && pass "benign echo with codex/exec args allowed" || fail "echo codex exec false-positive blocked (rc=$RC)"

run_hook Bash 'true && codex exec do it'
[ "$RC" -eq 2 ] && pass "codex after && separator still blocked" || fail "codex after && bypassed (rc=$RC)"
run_hook Bash 'echo hi | codex exec do it'
[ "$RC" -eq 2 ] && pass "codex after a pipe still blocked" || fail "codex after pipe bypassed (rc=$RC)"

run_hook PowerShell 'codex exec do it'
[ "$RC" -eq 2 ] && pass "PowerShell raw shape blocked" || fail "PowerShell raw shape allowed (rc=$RC)"

run_hook Bash 'CODEX.exe exec do it'
[ "$RC" -eq 2 ] && pass "uppercase CODEX.exe raw shape blocked" || fail "uppercase CODEX bypassed the guard (rc=$RC)"

run_hook Bash '(codex exec do it)'
[ "$RC" -eq 2 ] && pass "subshell-grouped raw shape blocked" || fail "subshell (codex bypassed (rc=$RC)"
run_hook Bash 'out=$(codex exec do it)'
[ "$RC" -eq 2 ] && pass "command-substituted raw shape blocked" || fail "command-subst codex bypassed (rc=$RC)"
run_hook Bash '/c/Users/y/AppData/Local/codex/codex.exe exec do it'
[ "$RC" -eq 2 ] && pass "path-qualified codex.exe raw shape blocked" || fail "path-qualified codex bypassed (rc=$RC)"

run_hook Bash 'CODEX_HOME=/tmp/x codex exec do it'
[ "$RC" -eq 2 ] && pass "env-assignment prefix still blocked" || fail "VAR=v codex exec bypassed (rc=$RC)"
run_hook Bash 'A=1 B=2 codex exec do it'
[ "$RC" -eq 2 ] && pass "multiple env assignments still blocked" || fail "A=1 B=2 codex exec bypassed (rc=$RC)"
run_hook Bash 'true && FOO=bar codex exec do it'
[ "$RC" -eq 2 ] && pass "env prefix after a separator still blocked" || fail "&& FOO=bar codex exec bypassed (rc=$RC)"
run_hook Bash 'echo FOO=1 codex exec'
[ "$RC" -eq 0 ] && pass "env-looking ARGS to a benign command still allowed" || fail "echo FOO=1 codex exec false-positive blocked (rc=$RC)"

run_hook Bash 'codex exec;'
[ "$RC" -eq 2 ] && pass "codex exec; (semicolon-terminated verb) blocked" || fail "codex exec; bypassed (rc=$RC)"
run_hook Bash 'codex exec|cat'
[ "$RC" -eq 2 ] && pass "codex exec|cat (pipe-terminated verb) blocked" || fail "codex exec|cat bypassed (rc=$RC)"
run_hook Bash 'codex exec>out.txt'
[ "$RC" -eq 2 ] && pass "codex exec>out (redirect-terminated verb) blocked" || fail "codex exec>out bypassed (rc=$RC)"
run_hook Bash '(codex exec)'
[ "$RC" -eq 2 ] && pass "codex exec) (subshell-close-terminated verb) blocked" || fail "(codex exec) bypassed (rc=$RC)"
run_hook Bash 'bash scripts/codex/dispatch-codex-exec.sh --worktree wt; echo done'
[ "$RC" -eq 0 ] && pass "chokepoint followed by ; still allowed" || fail "chokepoint with a trailing ; blocked (rc=$RC)"

run_hook Bash 'codex --version && echo exec'
[ "$RC" -eq 0 ] && pass "codex diagnostics followed by an unrelated exec word allowed" || fail "codex --version && echo exec false-positive blocked (rc=$RC)"
run_hook Bash 'codex login; bash scripts/foo.sh exec'
[ "$RC" -eq 0 ] && pass "codex verb-less command followed by an unrelated exec arg allowed" || fail "codex login; ... exec false-positive blocked (rc=$RC)"
run_hook Bash 'codex --sandbox workspace-write exec do it'
[ "$RC" -eq 2 ] && pass "flags between codex and exec still blocked" || fail "codex <flags> exec bypassed (rc=$RC)"

run_hook Bash "'codex' exec do it"
[ "$RC" -eq 2 ] && pass "single-quoted command name still blocked" || fail "'codex' exec bypassed (rc=$RC)"
run_hook Bash '"codex.exe" exec do it'
[ "$RC" -eq 2 ] && pass "double-quoted codex.exe command name still blocked" || fail '"codex.exe" exec bypassed (rc='"$RC"')'
run_hook Bash 'git commit -m "codex exec is now guarded"'
[ "$RC" -eq 0 ] && pass "quoted data containing the codex/exec pair allowed" || fail "quoted data false-positive blocked (rc=$RC)"

run_hook Bash 'codex --version && echo codex exec'
[ "$RC" -eq 0 ] && pass "later benign codex/exec text does not block a diagnostics run" || fail "codex --version && echo codex exec false-positive blocked (rc=$RC)"

CODEX_EXEC_RAW_OK=1 run_hook Bash 'codex exec do it'
[ "$RC" -eq 0 ] && pass "CODEX_EXEC_RAW_OK=1 bypasses the guard" || fail "bypass env ignored (rc=$RC)"

printf '{"tool_name":"Read","tool_input":{"file_path":"scripts/codex/dispatch-codex-exec.sh"}}' | bash "$HOOK" >/dev/null 2>"$ERR"
[ "$?" -eq 0 ] && pass "payload without a command field allowed" || fail "command-less payload blocked"

echo
if [ "$fails" -ne 0 ]; then
  echo "FAILED: $fails test(s)"; exit 1
fi
echo "ALL PASS"
