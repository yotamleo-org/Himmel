#!/usr/bin/env bash
set -uo pipefail
unset HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC GH_REPO GH_HOST

HOOKS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HOOKS/../.." && pwd)"
ADAPTER="$REPO/.codex/codex-hook-adapter.sh"
[ -f "$ADAPTER" ] || { echo "adapter not found: $ADAPTER" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

unset CODEX_EXTERNAL_WRITES_OK T3_THREAD_TOOLS_OK T3CODE_UNWATCH_OK 2>/dev/null || true

TMP="$(mktemp -d "${TMPDIR:-/tmp}/codex-adapter-e2e.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home/.himmel" "$TMP/home/.t3/userdata" "$TMP/bin"
chmod 700 "$TMP/home/.himmel"
export HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" GIT_CONFIG_NOSYSTEM=1 HIMMEL_POLICY_FOLLOWS_HOME=1
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE 2>/dev/null || true
export T3CODE_HOME="$TMP/home/.t3"
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl" HIMMEL_ROUTE_CLASS=himmel-code
printf '{"providerInstances":{"claudeBypass":{"driver":"claudeAgent","environment":[{"name":"AGENTS_MD_OK","value":"1"}]}}}\n' > "$T3CODE_HOME/userdata/settings.json"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '{"state":"%s","mergeStateStatus":"BLOCKED","reviewDecision":""}\n' "${GH_STUB_STATE:-OPEN}"
EOF
chmod +x "$TMP/bin/gh"

run() {
    local script="$1" json="$2"
    CLAUDE_PROJECT_DIR="$REPO" bash "$ADAPTER" "$script" <<EOF
$json
EOF
}

echo "== (a) secret-read through block-read-secrets.sh =="
out="$(run block-read-secrets.sh '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/x/.env"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "adapter exits 0 (decision is in the JSON)"; else bad "adapter exits 0 (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*) ok "secret read -> JSON deny";;
  *) bad "secret read -> JSON deny ($out)";;
esac
case "$out" in
  *'"hookEventName":"PreToolUse"'*) ok "secret read -> hookEventName PreToolUse";;
  *) bad "secret read -> hookEventName PreToolUse ($out)";;
esac

echo "== (b) external-write through block-terminal-write-fence.sh =="
out="$(run block-terminal-write-fence.sh '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git push origin main"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "adapter exits 0 (decision is in the JSON)"; else bad "adapter exits 0 (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*) ok "git push -> JSON deny";;
  *) bad "git push -> JSON deny ($out)";;
esac
case "$out" in
  *"external-write"*) ok "git push -> reason names the external-write class";;
  *) bad "git push -> reason names the external-write class ($out)";;
esac

echo "== (b') benign command through block-terminal-write-fence.sh -> ALLOW =="
out="$(run block-terminal-write-fence.sh '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git status"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "benign command -> adapter exits 0"; else bad "benign command -> adapter exits 0 (got $rc)"; fi
case "$out" in
  *permissionDecision*) bad "benign command -> must NOT emit a deny ($out)";;
  *) ok "benign command -> no permissionDecision (passthrough allow)";;
esac

echo "== (c) destructive command through block-destructive-commands.sh =="
out="$(run block-destructive-commands.sh '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"rm -rf /tmp/x"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "adapter exits 0 for destructive deny"; else bad "adapter exits 0 for destructive deny (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*) ok "rm -rf -> JSON deny";;
  *) bad "rm -rf -> JSON deny ($out)";;
esac
case "$out" in
  *"block-destructive-commands"*) ok "rm -rf -> reason names destructive guard";;
  *) bad "rm -rf -> reason names destructive guard ($out)";;
esac

echo "== (d) T3 thread tools guard through guard-t3-thread-tools.sh =="
out="$(HOME="$TMP/home" run guard-t3-thread-tools.sh '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__t3_thread_launch","tool_input":{"title":"Work","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "bypass instance -> adapter exits 0"; else bad "bypass instance -> adapter exits 0 (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*'carries a himmel bypass flag'*) ok "bypass instance -> JSON deny";;
  *) bad "bypass instance -> JSON deny ($out)";;
esac

out="$(HOME="$TMP/home" run guard-t3-thread-tools.sh '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__t3_thread_update","tool_input":{"action":"rename","title":"ops-chief"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "-chief title -> adapter exits 0"; else bad "-chief title -> adapter exits 0 (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*) ok "-chief title -> JSON deny";;
  *) bad "-chief title -> JSON deny ($out)";;
esac

out="$(HOME="$TMP/home" run guard-t3-thread-tools.sh '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__t3_environment_read","tool_input":{"toolSummary":"Read env"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "benign T3 read -> adapter exits 0"; else bad "benign T3 read -> adapter exits 0 (got $rc)"; fi
case "$out" in
  *permissionDecision*) bad "benign T3 read -> must NOT emit deny ($out)";;
  *) ok "benign T3 read -> passthrough allow";;
esac

echo "== (e) T3 unwatch open PR guard through block-t3code-unwatch-open-pr.sh =="
out="$(HOME="$TMP/home" PATH="$TMP/bin:$PATH" GH_STUB_STATE=OPEN run block-t3code-unwatch-open-pr.sh '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__unwatch_pull_request","tool_input":{"url":"https://github.com/o/r/pull/123"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "unwatch OPEN PR -> adapter exits 0"; else bad "unwatch OPEN PR -> adapter exits 0 (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*) ok "unwatch OPEN PR -> JSON deny";;
  *) bad "unwatch OPEN PR -> JSON deny ($out)";;
esac

out="$(HOME="$TMP/home" PATH="$TMP/bin:$PATH" GH_STUB_STATE=MERGED run block-t3code-unwatch-open-pr.sh '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__unwatch_pull_request","tool_input":{"url":"https://github.com/o/r/pull/123"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "unwatch MERGED PR -> adapter exits 0"; else bad "unwatch MERGED PR -> adapter exits 0 (got $rc)"; fi
case "$out" in
  *permissionDecision*) bad "unwatch MERGED PR -> must NOT emit deny ($out)";;
  *) ok "unwatch MERGED PR -> passthrough allow";;
esac

echo "== (f) wired .codex/hooks.json MCP chain denies both T3 guards =="
MCP_CHAIN="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .hooks[0].command' "$REPO/.codex/hooks.json" | sed -n 's/.*run-hook\.sh --sandbox \([^ ]*\).*/\1/p')"
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__t3_thread_launch","tool_input":{"title":"Work","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}}')"; rc=$?
case "$out" in
  *'"permissionDecision":"deny"'*'carries a himmel bypass flag'*) ok "wired MCP chain denies a bypass instance";;
  *) bad "wired MCP chain denies a bypass instance (rc=$rc out=$out)";;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__t3_thread_update","tool_input":{"action":"rename","title":"ops-chief"}}')"; rc=$?
case "$out" in
  *'"permissionDecision":"deny"'*) ok "wired MCP chain denies -chief title";;
  *) bad "wired MCP chain denies -chief title (rc=$rc out=$out)";;
esac
out="$(HOME="$TMP/home" PATH="$TMP/bin:$PATH" GH_STUB_STATE=OPEN run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__unwatch_pull_request","tool_input":{"url":"https://github.com/o/r/pull/123"}}')"; rc=$?
case "$out" in
  *'"permissionDecision":"deny"'*) ok "wired MCP chain denies unwatch on OPEN PR";;
  *) bad "wired MCP chain denies unwatch on OPEN PR (rc=$rc out=$out)";;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3-code__t3_environment_read","tool_input":{"toolSummary":"Read env"}}')"; rc=$?
case "$out" in
  *permissionDecision*) bad "wired MCP chain allows benign T3 read (rc=$rc out=$out)";;
  *) if [ "$rc" -eq 0 ]; then ok "wired MCP chain allows benign T3 read"; else bad "wired MCP chain allows benign T3 read (rc=$rc)"; fi;;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"title":"Work","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}}')"; rc=$?
case "$out" in
  *'"permissionDecision":"deny"'*'carries a himmel bypass flag'*) ok "R8: wired MCP chain denies a Codex-spelled bypass launch";;
  *) bad "R8: wired MCP chain denies a Codex-spelled bypass launch (rc=$rc out=$out)";;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3_code_direct__delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"claudeBypass"}}}')"; rc=$?
case "$out" in
  *'"permissionDecision":"deny"'*'carries a himmel bypass flag'*) ok "R8: wired MCP chain denies a direct-server bypass delegate_task";;
  *) bad "R8: wired MCP chain denies a direct-server bypass delegate_task (rc=$rc out=$out)";;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3_code__t3_thread_update","tool_input":{"action":"rename","title":"ops-chief"}}')"; rc=$?
case "$out" in
  *'"permissionDecision":"deny"'*'chief-shaped'*) ok "R8: wired MCP chain denies a Codex-spelled -chief title";;
  *) bad "R8: wired MCP chain denies a Codex-spelled -chief title (rc=$rc out=$out)";;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3_code_direct__t3_thread_wait","tool_input":{"threadId":"t"}}')"; rc=$?
case "$out" in
  *permissionDecision*) bad "R8 control: wired MCP chain allows a direct-server t3_thread_wait (rc=$rc out=$out)";;
  *) if [ "$rc" -eq 0 ]; then ok "R8 control: wired MCP chain allows a direct-server t3_thread_wait"; else bad "R8 control: wired MCP chain allows a direct-server t3_thread_wait (rc=$rc)"; fi;;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","tool_name":"mcp__t3_code__t3_environment_read","tool_input":{"toolSummary":"Read env"}}')"; rc=$?
case "$out" in
  *permissionDecision*) bad "R8 control: wired MCP chain allows a Codex-spelled benign T3 read (rc=$rc out=$out)";;
  *) if [ "$rc" -eq 0 ]; then ok "R8 control: wired MCP chain allows a Codex-spelled benign T3 read"; else bad "R8 control: wired MCP chain allows a Codex-spelled benign T3 read (rc=$rc)"; fi;;
esac
SPAWN_CHAIN="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Agent|spawn_agent") | .hooks[0].command' "$REPO/.codex/hooks.json" | sed -n 's/.*run-hook\.sh --sandbox \([^ ]*\).*/\1/p')"
out="$(HOME="$TMP/home" run "$SPAWN_CHAIN" '{"hook_event_name":"PreToolUse","model":"gpt-6-luna","tool_name":"spawn_agent","tool_input":{"message":"subtask"}}')"; rc=$?
case "$out" in
  *permissionDecision*) bad "R9: wired Agent|spawn_agent chain allows spawn_agent from gpt-6-luna (rc=$rc out=$out)";;
  *) if [ "$rc" -eq 0 ]; then ok "R9: wired Agent|spawn_agent chain allows spawn_agent from gpt-6-luna"; else bad "R9: spawn_agent from gpt-6-luna (rc=$rc)"; fi;;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","model":"gpt-6-luna","tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"title":"Work","message":"ROUTE: research","modelSelection":{"instanceId":"codex","model":"gpt-6.2-sol","options":[{"id":"reasoningEffort","value":"medium"}]}}}')"; rc=$?
case "$out" in
  *permissionDecision*) bad "R9: wired MCP chain allows a T3 launch from gpt-6-luna ($out)";;
  *) if [ "$rc" -eq 0 ]; then ok "R9: wired MCP chain allows a T3 launch from gpt-6-luna"; else bad "R9: T3 launch from gpt-6-luna (rc=$rc)"; fi;;
esac
reasoned='{"hook_event_name":"PreToolUse","tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"title":"Work","message":"ROUTE: implement\nREASON: the diff touches the CR scorer and needs the deeper model","modelSelection":{"instanceId":"codex","model":"gpt-6.3-astra","options":[{"id":"reasoningEffort","value":"xhigh"}]}}}'
out="$(HOME="$TMP/home" run "$MCP_CHAIN" "$reasoned")"; rc=$?
case "$out" in
  *permissionDecision*) bad "R10: wired MCP chain allows an off-route launch with a REASON ($out)";;
  *) if [ "$rc" -eq 0 ]; then ok "R10: wired MCP chain allows an off-route launch with a REASON"; else bad "R10: reasoned launch (rc=$rc)"; fi;;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" "$(jq -c '.tool_input.message = "ROUTE: implement"' <<<"$reasoned")")"
case "$out" in
  *'"permissionDecision":"deny"'*'add a line REASON'*) ok "R10: wired MCP chain denies the same launch without a REASON";;
  *) bad "R10: wired MCP chain denies the same launch without a REASON ($out)";;
esac
out="$(HOME="$TMP/home" run "$MCP_CHAIN" '{"hook_event_name":"PreToolUse","model":"gpt-6.2-sol","tool_name":"mcp__t3_code__t3_thread_launch","tool_input":{"title":"Work","message":"ROUTE: design","modelSelection":{"instanceId":"grok","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}}')"
case "$out" in
  *'"permissionDecision":"deny"'*'Grok provider uses Grok models (grok-*) only'*) ok "R9: wired MCP chain denies Carbon on Grok";;
  *) bad "R9: wired MCP chain denies Carbon on Grok ($out)";;
esac

echo "== (g) lane grants through the adapter =="
FIX="$(cd "$TMP" && pwd -P)/fix"; FIXWT="$FIX-wt"
mkdir -p "$FIX/scripts"
cp -R "$REPO/.codex" "$FIX/.codex"
cp -R "$REPO/scripts/hooks" "$REPO/scripts/guardrails" "$REPO/scripts/lib" "$REPO/scripts/harnesses" "$FIX/scripts/"
git init -q -b main "$FIX"
git -C "$FIX" add -A >/dev/null 2>&1
git -C "$FIX" -c user.name=t -c user.email=t@example.invalid commit -q --no-verify -m fixture
git -C "$FIX" remote add origin 'https://github.com/acme/fixture.git'
git -C "$FIX" worktree add -q -b feat/x "$FIXWT"
PR_FIXTURE_GIT=$(command -v git) || exit 1
export PR_FIXTURE_GIT
export PR_FIXTURE_REMOTE="$TMP/published.git"
export PATH="$REPO/scripts/tests/pr-origin-bin:$PATH"
git clone -q --bare "$FIX" "$PR_FIXTURE_REMOTE" || exit 1
GRANT_CFG="$TMP/home/.himmel/config.json"
grant() {
    printf '{"lane_grants":{"%s":["%s"]},"lane_grants_origin":"github.com/acme/fixture"}\n' "$1" "$2" > "$GRANT_CFG"
    chmod 600 "$GRANT_CFG"
}
run_fix() {
    jq -cn --arg c "$2" --arg d "$FIXWT" \
        '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:"lane-grant-e2e"}' |
        jq -c "${3:-.}" |
        ( cd "$FIXWT" && PATH="$TMP/bin:$PATH" CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.codex/codex-hook-adapter.sh" "$1" 2>/dev/null )
}
allowed() {
    if [ "$3" != 0 ]; then bad "$1 (adapter exit $3)"; return; fi
    if [ -z "$2" ]; then ok "$1"; else bad "$1 ($2)"; fi
}
denied_by() { case "$2" in *'"permissionDecision":"deny"'*"$3"*) ok "$1";; *) bad "$1 ($2)";; esac; }

grant codex git-push-branch
out="$(run_fix block-terminal-write-fence.sh 'git push -u origin feat/x')"; rc=$?
allowed "T11a granted branch push -> allow" "$out" "$rc"
grant antigravity git-push-branch
out="$(run_fix block-terminal-write-fence.sh 'git push -u origin feat/x' '. + {himmel_lane:"antigravity"}')"
denied_by "T11b a payload's own himmel_lane is overwritten" "$out" 'git push is refused'
FIX_CHAIN="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].command' "$FIX/.codex/hooks.json" | sed -n 's/.*run-hook\.sh --sandbox \([^ ]*\).*/\1/p')"
grant codex gh-pr-create
mkdir -p "$FIX/.git/cr-pending/feat"
git -C "$FIXWT" rev-parse HEAD > "$FIX/.git/cr-pending/feat/x"
out="$(run_fix "$FIX_CHAIN" 'gh pr create -H feat/x -t a -b b --base main')"
denied_by "T11c full chain: a review marker refuses a granted pr create" "$out" 'Automated review pending for feat/x'
rm -rf "$FIX/.git/cr-pending"
out="$(run_fix "$FIX_CHAIN" 'gh pr create -H feat/x -t a -b b --base main')"
denied_by "T11d direct create needs proof at the current head" "$out" 'completed /pr-check'
printf '{"kind":"avail","head":"%s","status":"ok"}\n' "$(git -C "$FIXWT" rev-parse HEAD)" > "$FIX/.git/cr-critic-scores.jsonl"
git -C "$FIXWT" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m 'next revision'
out="$(run_fix "$FIX_CHAIN" 'gh pr create -H feat/x -t a -b b --base main')"
denied_by "T11d an earlier head's review does not authorize the new head" "$out" 'completed /pr-check'
printf '{"kind":"avail","head":"%s","status":"ok"}\n' "$(git -C "$FIXWT" rev-parse HEAD)" > "$FIX/.git/cr-critic-scores.jsonl"
out="$(run_fix "$FIX_CHAIN" 'gh pr create -H feat/x -t a -b b --base main')"
denied_by "T11d remote tip must equal the reviewed local head" "$out" 'Cannot confirm origin'
git -C "$FIXWT" push -q "$PR_FIXTURE_REMOTE" refs/heads/feat/x || exit 1
out="$(run_fix "$FIX_CHAIN" 'gh pr create -H feat/x -t a -b b --base main')"; rc=$?
allowed "T11d full chain: reviewed head -> granted pr create allowed" "$out" "$rc"
out="$(GH_REPO=acme/other run_fix "$FIX_CHAIN" 'gh pr create -H feat/x -t a -b b --base main')"
denied_by "T11e foreign inherited repository refuses the direct PR" "$out" 'gh is limited'
out="$(HIMMEL_HOLD_KEY=TASK-1 HIMMEL_HOLD_DOC=brief.md run_fix "$FIX_CHAIN" 'gh pr create -H feat/x -t a -b b --base main')"
denied_by "T11f hold-tracked session is directed to the wrapper" "$out" 'worker-pr-open.sh'
rm -f "$GRANT_CFG"
out="$(run_fix "$FIX_CHAIN" 'gh pr create -H feat/x -t a -b b --base main')"
denied_by "T11 no config: the full chain refuses pr create" "$out" 'external-write'

echo "== (h) the language a check sees =="
LANGPROJ="$TMP/langproj"
mkdir -p "$LANGPROJ/scripts/hooks"
cat > "$LANGPROJ/scripts/hooks/lang-probe.sh" <<'EOF'
#!/usr/bin/env bash
echo "LANG=[${LANG-}] LC_ALL=[${LC_ALL-}]" >&2
exit 2
EOF
seen() {
    local ev="$1"
    shift
    printf '{"hook_event_name":"%s","tool_name":"Bash","tool_input":{"command":"ls"}}' "$ev" |
        env -u LC_ALL -u LANG "$@" CLAUDE_PROJECT_DIR="$LANGPROJ" bash "$ADAPTER" lang-probe.sh 2>&1
}
sees() {
    local label="$1" want="$2" ev
    shift 2
    for ev in PreToolUse SessionStart Stop; do
        out="$(seen "$ev" "$@")"
        case "$out" in
          *"$want"*) ok "$label ($ev)";;
          *) bad "$label ($ev: $out)";;
        esac
    done
}
sees "13979 no language: the check sees C" 'LANG=[C] LC_ALL=[]'
sees "13979 LANG empty: the check sees C" 'LANG=[C] LC_ALL=[]' LANG=
sees "13979 LANG set stays" 'LANG=[C.UTF-8] LC_ALL=[]' LANG=C.UTF-8
sees "13979 LC_ALL alone stays" 'LANG=[] LC_ALL=[C.UTF-8]' LC_ALL=C.UTF-8

words() {
    jq -cn --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' |
        env -u LC_ALL -u LANG -u LC_CTYPE -u LC_COLLATE ${2:+"$2"} CLAUDE_PROJECT_DIR="$REPO" bash "$ADAPTER" block-destructive-commands.sh 2>/dev/null
}
for l in "" LANG=C LANG=C.UTF-8; do
    out="$(words 'rm -rf "/srv/ümläut x"' "$l")"
    case "$out" in
      *'"permissionDecision":"deny"'*) ok "13979 umlaut control: still denied (${l:-no language})";;
      *) bad "13979 umlaut control: still denied (${l:-no language}: $out)";;
    esac
    out="$(words 'ls "/srv/ümläut x"' "$l")"; rc=$?
    allowed "13979 umlaut control: still allowed (${l:-no language})" "$out" "$rc"
done

echo "== (i) 11096: the second shell chain runs the checks Claude runs =="
unset HIMMEL_WORKER HIMMEL_CONSOLE_LEG HIMMEL_SIGNER HIMMEL_RELEASE_MANAGER
SECOND_CHAIN="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[1].command' "$REPO/.codex/hooks.json" | sed -n 's/.*run-hook\.sh --sandbox \([^ ]*\).*/\1/p')"
mkdir -p "$TMP/salusvault"
: > "$TMP/salusvault/.salus"
: > "$TMP/salusvault/note.md"
refuses() {
    case "+$SECOND_CHAIN+" in
        *"+$1+"*) ok "11096 $1 is wired";;
        *) bad "11096 $1 is wired ($SECOND_CHAIN)";;
    esac
    own_verdict "11096 $1 refuses through the adapter" "$(run_fix "$1" "$2")"
}
own_verdict() {
    case "$2" in
        *'no verdict'*) bad "$1 (it crashed: $2)";;
        *) denied_by "$1" "$2" '';;
    esac
}
cp "$REPO/scripts/chokepoints.json" "$FIX/scripts/"
refuses guard-merge-compound.sh 'git status; bash scripts/handover/merge-on-green.sh 1 --go /x/go.md'
refuses block-jira-compound-write.sh $'cat > b.md <<\'EOF\'\nbody\nEOF\nnode scripts/jira/dist/index.js create --type Task --title x --desc-file b.md'
refuses block-tail-pipe-on-gates.sh 'bash scripts/check-ci.sh | tail'
refuses block-chokepoint-env-prefix.sh 'HIMMEL_FLEET_CAP=99 bash scripts/lib/usage-preflight.sh'
refuses block-write-into-main-checkout.sh "echo x > $FIX/stray.txt"
refuses guard-bus-store.sh 'bus register x --role chief'
HIMMEL_CONSOLE_LEG=t3 refuses block-station-load-test.sh 'seq 9 | xargs -P 8 -n1 echo'
refuses block-unbounded-tmp-walk.sh "python3 -c \"import os; os.walk(os.path.expanduser('~/himmel_tmp'))\""
refuses guard-chief-ctl-role.sh 'chief-ctl ship 1'
HIMMEL_SIGNER=1 refuses guard-rm-writes.sh 'git commit -m x'
HIMMEL_WORKER=1 refuses block-worker-write-fence.sh 'git config url.https://github.com/.pushInsteadOf git@github.com:'
refuses block-unresolved-cr-merge.sh 'gh pr merge 1 --squash'
refuses block-rogue-codex-exec.sh 'codex exec --sandbox workspace-write "do the thing"'
refuses block-graphify-egress.sh "graphify update $TMP/salusvault/note.md --backend claude"
out="$(run_fix "$SECOND_CHAIN" 'git status')"; rc=$?
allowed "11096 control: the second chain allows an ordinary command" "$out" "$rc"
out="$(run_fix "$SECOND_CHAIN" 'bash scripts/check-ci.sh | tail')"
own_verdict "11096 the second chain as wired refuses" "$out"
printf '#!/usr/bin/env bash\nexit 1\n' > "$LANGPROJ/scripts/hooks/crash-probe.sh"
out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}' | CLAUDE_PROJECT_DIR="$LANGPROJ" bash "$ADAPTER" crash-probe.sh 2>/dev/null)"
denied_by "11096 a check that crashes refuses the call" "$out" 'no verdict'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
