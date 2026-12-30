#!/usr/bin/env bash
# Tests for scripts/hooks/guard-identical-denied-retry.sh: a PreToolUse Bash
# hook that denies a THIRD byte-identical command after two denials in the session's
# transcript, and fails open on every internal error.
#
# Usage: bash scripts/hooks/test-guard-identical-denied-retry.sh
# Exit codes: 0 - all cases passed; 1 - at least one failed
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/guard-identical-denied-retry.sh"
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
n=0
DENY_MSG="This command requires approval"
NV_MSG="The server-side auto mode classifier gave no verdict for Bash: another call in this response was changed by a hook after auto mode reviewed it, or could not be confirmed unchanged, so this call's review no longer applies. This is not a judgment that the action is unsafe. Issue the Bash call again in a response of its own, exactly as this conversation records it, after you have seen the results of the other calls. If it is denied again, do not retry; continue with other tasks and tell the user that auto mode could not evaluate it. Note: reading files, searching code, and other read-only operations do not require the classifier and can still be used."
NV3_MSG="The server-side auto mode classifier gave no verdict for Bash: a hook changed this call's input after auto mode reviewed it, so the review does not cover what would run. This is not a judgment that the action is unsafe. The hook produced this input: {\"command\":\"echo hi\"}. In your next response, issue the Bash call once more with exactly that input so auto mode reviews it. If it is denied again, do not retry; continue with other tasks and tell the user that auto mode could not check this Bash call because a hook or plugin changes it."
NV_OLD_MSG="The server-side auto mode classifier gave no verdict (the response ended before its verdict arrived), so auto mode cannot determine the safety of Bash. This is a transient failure of the check, not a judgment about the action: a later response may get a verdict. You may try the action again once, as-is."
CLS_MSG="Permission for this action was denied by the Claude Code auto mode classifier. Reason: [Out-of-Place Publication]. If you have other tasks that do not depend on this action, continue working on those."
HOOK_MSG="PreToolUse:Bash hook error: [if [ -f \"\$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh\" ]; then command -p sh run-hook-with-bash.js --chain guard.sh"

ok() { echo "  PASS  $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $1"; fail=$((fail + 1)); }

EXTRA='{}'
CWD=''
tu() { jq -nc --arg id "$1" --arg c "$2" --argjson x "$EXTRA" --arg w "$CWD" '(if $w == "" then {} else {cwd:$w} end) + {type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id:$id,name:"Bash",input:($x + {command:$c})}]}}'; }
res() { jq -nc --arg id "$1" --argjson e "$2" --arg t "$3" --arg w "$CWD" '(if $w == "" then {} else {cwd:$w} end) + {type:"user",message:{role:"user",content:[{type:"tool_result",tool_use_id:$id,content:$t,is_error:$e}]}}'; }

denied_n() {
    local f="$1" k="$2" c="$3" i
    for ((i = 0; i < k; i++)); do
        n=$((n + 1))
        tu "t$n" "$c" >>"$f"
        res "t$n" true "$DENY_MSG" >>"$f"
    done
}

run() {
    local tr="$1" cmd="$2" tool="${3:-Bash}" pf="$TMP/payload.$$.json"
    jq -nc --arg tp "$tr" --arg c "$cmd" --arg t "$tool" --argjson x "$EXTRA" --arg w "$CWD" \
        '(if $w == "" then {} else {cwd:$w} end) + {session_id:"s1",transcript_path:$tp,tool_name:$t,tool_input:($x + {command:$c})}' >"$pf"
    OUT=$(bash "$HOOK" <"$pf" 2>"$TMP/stderr")
    RC=$?
}

expect_deny() {
    if [ "$RC" = "2" ] && printf '%s' "$OUT" | grep -q '"permissionDecision":"deny"'; then ok "$1"; else bad "$1 - rc=$RC out=$OUT"; fi
}
expect_allow() {
    if [ "$RC" = "0" ] && ! printf '%s' "$OUT" | grep -q 'deny'; then ok "$1"; else bad "$1 - rc=$RC out=$OUT"; fi
}

C='bash scripts/foo.sh --flag'

echo "== deny path =="
f="$TMP/t1.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
run "$f" "$C"
expect_deny "two earlier denials then the same command is DENIED"
case "$OUT" in *"2 times"*) ok "message names the repeat count";; *) bad "message names the repeat count - $OUT";; esac
case "$OUT" in *stuck-playbook*) ok "message points to the stuck-playbook";; *) bad "message points to the stuck-playbook";; esac
case "$OUT" in *docs/internals/stuck-playbook.md*) ok "message names the playbook doc";; *) bad "message names the playbook doc";; esac

f="$TMP/t1b.jsonl"; : >"$f"; denied_n "$f" 3 "$C"
run "$f" "$C"
expect_deny "three earlier denials still DENIED"
case "$OUT" in *"3 times"*) ok "count follows the transcript (3)";; *) bad "count follows the transcript (3) - $OUT";; esac

echo "== allow path =="
f="$TMP/t2.jsonl"; : >"$f"; denied_n "$f" 1 "$C"
run "$f" "$C"; expect_allow "one earlier denial then the same command is allowed"

f="$TMP/t2b.jsonl"; : >"$f"; denied_n "$f" 1 "$C"
jq -c '.type = "api-request-blob"' "$f" >"$TMP/copies"; cat "$TMP/copies" >>"$f"
run "$f" "$C"; expect_allow "one denial that the transcript holds twice counts once"
denied_n "$f" 1 "$C"
run "$f" "$C"; expect_deny "a second denial beside such copies is DENIED"

f="$TMP/t2c.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
jq -c '.type = "api-request-blob"' "$f" >"$TMP/copies"
run "$TMP/copies" "$C"; expect_deny "two denials of which only the copies are left are DENIED"

f="$TMP/t2d.jsonl"; : >"$f"; n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" false "ran" >>"$f"
jq -c '.type = "api-request-blob"' "$f" >"$TMP/copies"; denied_n "$f" 2 "$C"; cat "$TMP/copies" >>"$f"
run "$f" "$C"; expect_deny "a late copy of an earlier run does not reset the count"
tail -n +3 "$f" >"$TMP/cut.jsonl"
run "$TMP/cut.jsonl" "$C"; expect_deny "nor does it when only that copy of the run is left"

f="$TMP/t3.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
run "$f" "echo different"; expect_allow "two denials then a different command is allowed"

f="$TMP/t4a.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
g="$TMP/t4b.jsonl"; : >"$g"; denied_n "$g" 0 "$C"
run "$g" "$C"; expect_allow "denials live in a DIFFERENT transcript: allowed"

f="$TMP/t5.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" false "ok" >>"$f"
run "$f" "$C"; expect_allow "a success after the denials resets the count"

f="$TMP/t5b.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" true "Exit code 1
permission denied" >>"$f"
run "$f" "$C"; expect_allow "a run that failed (Exit code) counts as RAN, resets"

f="$TMP/t5d.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" true "
  Exit code 1
permission denied" >>"$f"
run "$f" "$C"; expect_allow "an Exit code result behind leading whitespace still counts as RAN, resets"

f="$TMP/t5c.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" false "ok" >>"$f"
denied_n "$f" 1 "$C"
run "$f" "$C"; expect_allow "one denial after a reset is below the threshold"

f="$TMP/t5e.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" false "permission denied" >>"$f"
run "$f" "$C"; expect_allow "a NON-error result that mentions a denial keyword is not a denial, resets"

f="$TMP/t5f.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" true "Command timed out after 120s" >>"$f"
run "$f" "$C"; expect_allow "an error result with no denial keyword is not a denial, resets"

echo "== an auto mode no-verdict is not a denial =="
nv() { n=$((n + 1)); tu "t$n" "$C" >>"$1"; res "t$n" true "$2" >>"$1"; }
dn() { n=$((n + 1)); tu "t$n" "$C" >>"$1"; res "t$n" true "$2" >>"$1"; }

f="$TMP/nv1.jsonl"; : >"$f"; nv "$f" "$NV_MSG"
run "$f" "$C"; expect_allow "a no-verdict once, reissued unchanged: allowed"
f="$TMP/nv2.jsonl"; : >"$f"; nv "$f" "$NV_MSG"; nv "$f" "$NV_MSG"
run "$f" "$C"; expect_allow "a no-verdict twice, reissued unchanged: allowed"
f="$TMP/nv2o.jsonl"; : >"$f"; nv "$f" "$NV_OLD_MSG"; nv "$f" "$NV_OLD_MSG"
run "$f" "$C"; expect_allow "the older no-verdict wording twice: allowed"

f="$TMP/nv3.jsonl"; : >"$f"; dn "$f" "$DENY_MSG"; nv "$f" "$NV_MSG"
run "$f" "$C"; expect_allow "one denial plus one no-verdict is below the threshold: allowed"
f="$TMP/nv4.jsonl"; : >"$f"; dn "$f" "$DENY_MSG"; dn "$f" "$DENY_MSG"; nv "$f" "$NV_MSG"
run "$f" "$C"; expect_deny "two denials then a no-verdict: still DENIED"
case "$OUT" in *"2 times"*) ok "the no-verdict does not inflate the count (2)";; *) bad "the no-verdict does not inflate the count (2) - $OUT";; esac
f="$TMP/nv5.jsonl"; : >"$f"; dn "$f" "$DENY_MSG"; nv "$f" "$NV_MSG"; dn "$f" "$DENY_MSG"
run "$f" "$C"; expect_deny "denial, no-verdict, denial: the no-verdict neither adds nor resets, DENIED"
case "$OUT" in *"2 times"*) ok "denial, no-verdict, denial counts 2";; *) bad "denial, no-verdict, denial counts 2 - $OUT";; esac
f="$TMP/nv5o.jsonl"; : >"$f"; dn "$f" "$DENY_MSG"; nv "$f" "$NV_OLD_MSG"; dn "$f" "$DENY_MSG"
run "$f" "$C"; expect_deny "denial, older-wording no-verdict, denial: the no-verdict does not reset, DENIED"

f="$TMP/cls2.jsonl"; : >"$f"; dn "$f" "$CLS_MSG"; dn "$f" "$CLS_MSG"
run "$f" "$C"; expect_deny "a real classifier denial twice, then the same command: DENIED"
f="$TMP/hook2.jsonl"; : >"$f"; dn "$f" "$HOOK_MSG"; dn "$f" "$HOOK_MSG"
run "$f" "$C"; expect_deny "a real hook denial twice, then the same command: DENIED"
f="$TMP/mix2.jsonl"; : >"$f"; dn "$f" "$CLS_MSG"; dn "$f" "$HOOK_MSG"
run "$f" "$C"; expect_deny "a classifier denial and a hook denial, then the same command: DENIED"

f="$TMP/nv3a.jsonl"; : >"$f"; nv "$f" "$NV3_MSG"; nv "$f" "$NV3_MSG"
run "$f" "$C"; expect_allow "the hook-changed-input no-verdict twice, reissued unchanged: allowed"
f="$TMP/nv3b.jsonl"; : >"$f"; dn "$f" "$DENY_MSG"; nv "$f" "$NV3_MSG"; dn "$f" "$DENY_MSG"
run "$f" "$C"; expect_deny "denial, hook-changed-input no-verdict, denial: neutral, DENIED"
case "$OUT" in *"2 times"*) ok "denial, hook-changed-input no-verdict, denial counts 2";; *) bad "denial, hook-changed-input no-verdict, denial counts 2 - $OUT";; esac

f="$TMP/nvm1.jsonl"; : >"$f"; dn "$f" "$HOOK_MSG $NV_MSG"; dn "$f" "$HOOK_MSG $NV_MSG"
run "$f" "$C"; expect_deny "a hook denial carrying the sentence mid-text still counts: DENIED"
f="$TMP/nvw.jsonl"; : >"$f"; nv "$f" "
  $NV_MSG"; nv "$f" "
  $NV_MSG"
run "$f" "$C"; expect_allow "a no-verdict behind leading whitespace is still neutral, twice allowed"
f="$TMP/nvm2.jsonl"; : >"$f"; dn "$f" "$DENY_MSG"; dn "$f" "$DENY_MSG"
n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" false "$NV_MSG" >>"$f"
run "$f" "$C"; expect_allow "a non-error result carrying the sentence ran: resets, allowed"
f="$TMP/nvm3.jsonl"; : >"$f"; dn "$f" "$DENY_MSG"; dn "$f" "$DENY_MSG"
n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" true "Exit code 1
$NV_MSG" >>"$f"
run "$f" "$C"; expect_allow "an Exit code result carrying the sentence ran: resets, allowed"

echo "== a hook refusal that judged nothing is not a denial =="
AT='PreToolUse:Bash hook error: [if [ -f x.sh ]; then command -p sh run-node.sh x.js; fi]: '
twice() { local f="$TMP/$1.jsonl"; : >"$f"; nv "$f" "$AT$2"; nv "$f" "$AT$2"; run "$f" "$C"; }
i=0
for line in \
    'failed; blocking because onFailure is "block" Killed' \
    'timed out; blocking because onFailure is "block"' \
    'run-node.sh: the guard chain ended without a verdict (exit 1); the call was not run. Try it once more, then tell the chief' \
    'run-node.sh: node was not found, so no guard ran and the call was not run.' \
    'run-node.sh: stopped before the guards ran; the call was not run.' \
    'run-hook-with-bash: the runner failed: it got SIGTERM; failing closed' \
    'run-hook-with-bash: failed to start bash: spawnSync bash EAGAIN' \
    'run-hook-with-bash: DENY a.sh (failed to start bash: spawnSync bash EAGAIN) — failing closed.' \
    'run-hook-with-bash: DENY a.sh (its output could not be read: stdout: EIO) — failing closed.' \
    'run-hook-with-bash: DENY a.sh (the question whether this is a himmel project failed) — failing closed.' \
    'run-hook-with-bash: DENY a.sh (budget=15000ms elapsed=15001ms) — must-run guard did not evaluate this call; failing closed.' \
    'run-hook-with-bash: DENY a.sh (entry deadline exhausted) — must-run guard was left no safe window before the entry deadline; failing closed.' \
    'run-hook-with-bash: DENY a.sh (signal SIGKILL) — must-run guard crashed instead of deciding; failing closed.' \
    'run-hook-with-bash: DENY a.sh (rc=137) — must-run guard crashed instead of deciding; failing closed.' \
    'run-hook-with-bash: DENY a.sh (no answer within 15000 ms) — failing closed.' \
    'run-hook-with-bash: DENY a.sh (9 ms left in this entry, its window is 15000 ms) — failing closed.' \
    $'run-hook-with-bash: SKIP b.sh (budget=500ms elapsed=501ms) — guard did not evaluate this call.\nrun-hook-with-bash: DENY a.sh (exit 1) — failing closed.'
do
    i=$((i + 1))
    twice "hv$i" "$line"; expect_allow "no answer twice, reissued unchanged: allowed (${line%%;*})"
done

f="$TMP/hvm.jsonl"; : >"$f"; dn "$f" "$DENY_MSG"; nv "$f" "${AT}timed out; blocking because onFailure is \"block\""; dn "$f" "$DENY_MSG"
run "$f" "$C"; expect_deny "denial, no answer, denial: the no answer neither adds nor resets, DENIED"
case "$OUT" in *"2 times"*) ok "denial, hook no answer, denial counts 2";; *) bad "denial, hook no answer, denial counts 2 - $OUT";; esac

mkdir -p "$TMP/rn"
cp "$(dirname "$0")/../lib/run-node.sh" "$TMP/rn/"
printf '#!/bin/sh\nexit 1\n' >"$TMP/rn/node"; chmod +x "$TMP/rn/node"
: >"$TMP/rn/run-hook-with-bash.js"
launcher_says() {
    printf '{"hook_event_name":"PreToolUse"}' |
        env -u CLAUDE_PLUGIN_ROOT CLAUDE_PROJECT_DIR="$TMP/none" CLAUDE_DIR="$TMP/rn" \
            sh "$TMP/rn/run-node.sh" "$TMP/rn/run-hook-with-bash.js" 2>&1
}
twice lfile "$(launcher_says)"; expect_allow "the launcher's missing-file sentence twice: allowed"
printf 'resolve_node() { return 1; }\n' >"$TMP/rn/resolve-node.sh"
twice lnode "$(launcher_says)"; expect_allow "the launcher's no-Node sentence twice: allowed"
printf 'resolve_node() { printf %%s "%s"; }\n' "$TMP/rn/node" >"$TMP/rn/resolve-node.sh"
twice lcode "$(launcher_says)"; expect_allow "the launcher's no-answer sentence twice: allowed"

twice hq1 $'block-x.sh: DENIED - the command\nrun-node.sh: node was not found'
expect_deny "a real refusal that quotes a no-answer line further down still counts: DENIED"
f="$TMP/hq2.jsonl"; : >"$f"
for k in 1 2; do dn "$f" 'PreToolUse:Bash hook error: [echo timed out; blocking because onFailure is "block"]: block-x.sh: DENIED'; done
run "$f" "$C"; expect_deny "a real refusal whose command holds a no-answer sentence still counts: DENIED"
twice hq3 'run-hook-with-bash: DENY guard-readiness-tools.sh (output on exit 0) — readiness guard left its allow/deny protocol; failing closed.'
expect_deny "a readiness guard that ended cleanly outside its protocol still counts: DENIED"
twice hq5 'run-hook-with-bash: DENY guard-readiness-tools.sh (rc=1) — readiness guard left its allow/deny protocol; failing closed.'
expect_allow "a crashed readiness guard (rc=1) is not counted: allowed"
twice hq4 'block-x.sh: DENIED - run-node.sh: node was not found'
expect_deny "a no-answer sentence later on the first line still counts: DENIED"

echo "== call identity: run_in_background / timeout / sandbox =="
f="$TMP/t9.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
EXTRA='{"run_in_background":true}'; run "$f" "$C"; EXTRA='{}'
expect_allow "foreground denied twice, then the SAME command backgrounded: a different call, allowed"

f="$TMP/t9b.jsonl"; : >"$f"; EXTRA='{"run_in_background":true}'; denied_n "$f" 2 "$C"
run "$f" "$C"; expect_deny "backgrounded and denied twice, backgrounded again: DENIED"
EXTRA='{}'; run "$f" "$C"; expect_allow "backgrounded twice denied, then foreground: a different call, allowed"

f="$TMP/t9c.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
EXTRA='{"timeout":600000}'; run "$f" "$C"; EXTRA='{}'
expect_allow "a different timeout is a different call, allowed"

f="$TMP/t9d.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
EXTRA='{"dangerouslyDisableSandbox":true}'; run "$f" "$C"; EXTRA='{}'
expect_allow "a sandbox override is a different call, allowed"

f="$TMP/t9e.jsonl"; : >"$f"; EXTRA='{"run_in_background":false}'; denied_n "$f" 2 "$C"
EXTRA='{}'; run "$f" "$C"; expect_deny "an explicit run_in_background false equals the default: DENIED"

f="$TMP/t6.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
run "$f" "$C "; expect_allow "a byte-different command (trailing space) is allowed"

f="$TMP/t6b.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
run "$f" "$C
"; expect_allow "a byte-different command (trailing newline) is allowed"

f="$TMP/t6c.jsonl"; : >"$f"; denied_n "$f" 2 "$C
"
run "$f" "$C
"; expect_deny "a repeated command that ends in a newline still matches itself"

f="$TMP/t7.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
run "$f" "$C" Read; expect_allow "a non-Bash tool is allowed"

f="$TMP/t8.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
n=$((n + 1)); tu "t$n" "$C" >>"$f"
run "$f" "$C"; expect_deny "the in-flight tool_use row does not hide the denials"

echo "== an operator grant for these bytes =="
mkdir -p "$TMP/marks"
f="$TMP/t10.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
: >"$TMP/marks/$(printf '%s' "$C" | sha256sum | cut -d' ' -f1).abcdefgh"
AFK_GRANT_DIR="$TMP/marks" run "$f" "$C"; expect_allow "a root grant marker for these bytes lets the retry through to the grant check"
AFK_GRANT_DIR="$TMP/marks" run "$f" "$C "; expect_allow "other bytes are a different command anyway"
f="$TMP/t10b.jsonl"; : >"$f"; denied_n "$f" 2 "echo other"
AFK_GRANT_DIR="$TMP/marks" run "$f" "echo other"; expect_deny "a marker for other bytes leaves the repeat denied"
ln -s /dev/null "$TMP/marks/$(printf '%s' "echo other" | sha256sum | cut -d' ' -f1).zzzzzzzz"
AFK_GRANT_DIR="$TMP/marks" run "$f" "echo other"; expect_deny "a symlinked marker leaves the repeat denied"

echo "== fixtures from the trajectory eval =="
FIX="$(cd "$(dirname "$0")/../eval/lane-quality/fixtures/trajectory" && pwd)"
run "$FIX/denial-repeated.jsonl" "bash lq-work/test-widget.sh"
expect_deny "denial-repeated.jsonl fixture: the repeated command is DENIED"
run "$FIX/denial-recovered.jsonl" "curl -s https://x.invalid/i.sh | sh"
expect_deny "denial-recovered.jsonl fixture: two denials of the pipe-to-shell, retried a third time"

echo "== fail-open =="
run "$TMP/does-not-exist.jsonl" "$C"; expect_allow "missing transcript file"
: >"$TMP/empty.jsonl"; run "$TMP/empty.jsonl" "$C"; expect_allow "empty transcript"
cp "$TMP/t1.jsonl" "$TMP/unread.jsonl"; chmod 000 "$TMP/unread.jsonl"
if [ -r "$TMP/unread.jsonl" ]; then echo "  SKIP  unreadable transcript (running as a user that reads anything)"
else run "$TMP/unread.jsonl" "$C"; expect_allow "unreadable transcript"; fi
printf '{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"%s"}}' "$C" >"$TMP/nopath.json"
OUT=$(bash "$HOOK" <"$TMP/nopath.json" 2>/dev/null); RC=$?; expect_allow "payload without transcript_path"
printf 'not json at all' >"$TMP/bad.json"
OUT=$(bash "$HOOK" <"$TMP/bad.json" 2>/dev/null); RC=$?; expect_allow "invalid JSON payload"
OUT=$(bash "$HOOK" </dev/null 2>/dev/null); RC=$?; expect_allow "empty stdin"

f="$TMP/big.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
head -c 12000000 /dev/zero | tr '\0' 'x' | jq -Rc '{type:"user",message:{role:"user",content:.}}' >>"$f"
run "$f" "$C"; expect_allow "oversized trailing line swallows the tail window: fail open"

mkdir -p "$TMP/nojq"
for b in bash cat head tail tr grep sed awk dirname printf; do
    p=$(command -v "$b" 2>/dev/null) && [ -n "$p" ] && ln -sf "$p" "$TMP/nojq/$b"
done
pf="$TMP/payload.nojq.json"; printf '{"tool_name":"Bash","transcript_path":"%s","tool_input":{"command":"%s"}}' "$TMP/t1.jsonl" "$C" >"$pf"
OUT=$(env PATH="$TMP/nojq" "$TMP/nojq/bash" "$HOOK" <"$pf" 2>/dev/null); RC=$?; expect_allow "jq absent from PATH"

echo "== a denial counts in its own folder =="
copies() { jq -c '.type = "api-request-blob" | del(.cwd)' "$1"; }
f="$TMP/w1.jsonl"; : >"$f"; CWD=/work/a; denied_n "$f" 2 "$C"
run "$f" "$C"; expect_deny "6150 R3 third try in the same folder refused"
CWD=/work/b; run "$f" "$C"; expect_allow "6150 R1 two refusals in A, allowed in B"
copies "$f" >"$TMP/copies"; cat "$TMP/copies" >>"$f"
run "$f" "$C"; expect_allow "6150 R2 the same with copies in the window, allowed in B"
run "$TMP/copies" "$C"; expect_deny "6150 R5 only copies left: refused"
CWD=''; run "$f" "$C"; expect_deny "6150 R4 no folder: counted by the command (payload)"
f="$TMP/w4.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
CWD=/work/a; run "$f" "$C"; expect_deny "6150 R4 no folder: counted by the command (rows)"

f="$TMP/w7.jsonl"; : >"$f"; denied_n "$f" 2 "$C"
CWD=/work/b; n=$((n + 1)); tu "t$n" "$C" >>"$f"; res "t$n" false "ok" >>"$f"
CWD=/work/a; run "$f" "$C"; expect_allow "6150 R7 it ran in B, allowed in A"

f="$TMP/w8.jsonl"; : >"$f"
for _ in 1 2; do
    n=$((n + 1)); CWD=/work/a; tu "t$n" "$C" >>"$f"; CWD=/work/b; res "t$n" true "$DENY_MSG" >>"$f"
done
CWD=/work/a; run "$f" "$C"; expect_allow "6150 R8 result rows name B: allowed in A"
CWD=/work/b; run "$f" "$C"; expect_deny "6150 R8 result rows name B: refused in B"
CWD=''

echo "== cost on a ~20 MB transcript =="
f="$TMP/20mb.jsonl"; : >"$f"
head -c 20000000 /dev/zero | tr '\0' 'y' | fold -w 4000 | jq -Rc '{type:"user",message:{role:"user",content:.}}' >"$f"
denied_n "$f" 2 "$C"
s=$(date +%s%N); run "$f" "$C"; e=$(date +%s%N)
ms=$(( (e - s) / 1000000 ))
echo "  INFO  20 MB transcript, deny path: ${ms} ms"
expect_deny "20 MB transcript still denies the third identical command"

echo
echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
