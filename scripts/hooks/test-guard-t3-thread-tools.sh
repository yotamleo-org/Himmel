#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2181,SC2030,SC2031,SC1090,SC2088 # rows hand check() single-quoted conditions, read payload variables by indirection, test subshell results with $?, and name ~ in labels
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib-stand-in-program.sh"

HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/guard-t3-thread-tools.sh"

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/override-env.sh"
scrub_override_env
unset HIMMEL_GUARD_REFUSALS_LOG
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/t3threadtools.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=../lib/testlib-config-isolation.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/testlib-config-isolation.sh"
isolate_himmel_config "$TMP" || exit 1
export HOME="$TMP/home"
export T3CODE_HOME="$TMP/t3home"
mkdir -p "$HOME/.himmel" "$T3CODE_HOME/userdata"
T3_SETTINGS="$T3CODE_HOME/userdata/settings.json"
# shellcheck source=../lib/portable-timeout.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/portable-timeout.sh"

CT="$(cd "$TMP" && pwd)"
LP="$CT/lp"
export HIMMEL_PROFILE_SETTINGS_DIR="$LP"
sha12() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -c1-12; else shasum -a 256 | cut -c1-12; fi; }
resolved() {
    local h dir f
    h=$(printf '%s\n' "$2" | sha12)
    if [ "${3:-}" = mcp ]; then dir="$LP/mcp-$h" f="$LP/mcp-$h/$1.mcp.json"; else dir="$LP/$h" f="$LP/$h/$1.json"; fi
    mkdir -p "$dir" && printf '%s\n' "$2" > "$f" && printf '%s\n' "$f"
}
WI=$(resolved worker-impl '{"permissions":{"deny":["Artifact"]}}')
WM=$(resolved worker-impl '{"mcpServers":{}}' mcp)
MH=$(resolved maintainer-hooks '{}')
MC=$(resolved Maintainer-Hooks '{"x":1}')
ED=$(resolved edited '{"env":{"MARKERKEY":"1"}}'); printf 'x' >> "$ED"
EM=$(resolved edm '{"mcpServers":{"a":{}}}' mcp); printf 'x' >> "$EM"
mkdir -p "$LP/bbbbbbbbbbbb"
mkfifo "$LP/bbbbbbbbbbbb/fifo.json" 2>/dev/null
OH=$(printf '%s\n' '{}' | sha12)
mkdir -p "$CT/other/$OH" "$CT/Xlp/$OH" "$CT/.lp/$OH"
printf '%s\n' '{}' > "$CT/other/$OH/x.json"
printf '%s\n' '{}' > "$CT/Xlp/$OH/x.json"
printf '%s\n' '{}' > "$CT/.lp/$OH/x.json"

write_t3_settings() {
    cat > "$T3_SETTINGS" <<EOF
{"providerInstances":{
  "antigravity":{"driver":"antigravity","displayName":"Antigravity","enabled":true},
  "orchestratorNeon":{"driver":"antigravity","displayName":"Orchestrator (Neon)","enabled":true,"config":{}},
  "gemini":{"driver":"gemini","displayName":"Gemini","enabled":true},
  "claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $WI"}},
  "claudeAgent_maintainer-hooks":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $MH"}},
  "claudeMcp":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $WI --mcp-config $WM --strict-mcp-config"}},
  "claudeEmpty":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":""}},
  "claudeNoArgs":{"driver":"claudeAgent","enabled":true},
  "inlineSettings":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings {\"permissions\":{\"allow\":[\"Bash\"]}}"}},
  "inlineEq":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings='{\"env\":{\"X\":\"1\"}}'"}},
  "inlineTwoSpace":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings  {\"env\":{\"X\":\"1\"}}"}},
  "inlineLeadSpace":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings ' {\"env\":{\"X\":\"1\"}}'"}},
  "inlineSecond":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $WI --settings {\"env\":{\"X\":\"1\"}}"}},
  "topInline":{"driver":"claudeAgent","enabled":true,"launchArgs":"--settings {\"env\":{\"X\":\"1\"}}","config":{"launchArgs":"--settings $WI"}},
  "configInline":{"driver":"claudeAgent","enabled":true,"launchArgs":"--settings $WI","config":{"launchArgs":"--settings {\"env\":{\"X\":\"1\"}}"}},
  "claudeAgent_nodriver":{"enabled":true,"config":{"launchArgs":"--settings {\"env\":{\"X\":\"1\"}}"}},
  "nodriverOther":{"enabled":true,"config":{"launchArgs":"--foo {\"x\":1}"}},
  "handPointed":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /x/design-full.json"}},
  "relativePath":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings .himmel/worker-settings.json"}},
  "secretValue":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings sk-SECRETMARKER-1"}},
  "secretFlag":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $WI --token=SECRETMARKER2"}},
  "editedFile":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $ED"}},
  "editedMcp":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $WI --mcp-config $EM --strict-mcp-config"}},
  "missingFile":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $LP/aaaaaaaaaaaa/missing.json"}},
  "fifoFile":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $LP/bbbbbbbbbbbb/fifo.json"}},
  "maintainerRenamed":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $MH"}},
  "maintainerCase":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $MC"}},
  "extraFlag":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $WI --allowedTools Bash"}},
  "mcpOutside":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $WI --mcp-config /x/mcp-aaaaaaaaaaaa/a.mcp.json --strict-mcp-config"}},
  "otherDir":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $CT/other/$OH/x.json"}},
  "dotDir":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $CT/Xlp/$OH/x.json"}},
  "codexArgs":{"driver":"codex","enabled":true,"config":{"launchArgs":"--foo {\"x\":1}"}},
  "trailingNewline":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings $WI\\n"}},
  "claudeAgent_maintainer-hooks-other":{"driver":"claudeAgent","enabled":true,"config":{}},
  "grokThread":{"driver":"grok","enabled":true},
  "cursorThread":{"driver":"cursor","enabled":true},
  "noDriver":{"enabled":true},
  "fakeInst":{"driver":"fake","enabled":true},
  "claudeBypass":{"driver":"claudeAgent","enabled":true,"environment":[{"name":"AGENTS_MD_OK","value":"1"}],"config":{}},
  "claudeAgent_worker-gcp":{"driver":"claudeAgent","enabled":true,"environment":[{"name":"GCLOUD","value":"/opt/gcloud"},{"name":"GCP_WORKER_PROJECT","value":"demo-proj-123"}],"config":{}},
  "skipArgs":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /x/y.json --dangerously-skip-permissions"}},
  "skipCr":{"driver":"codex","enabled":true,"config":{"env":{"SKIP_CR":"1"}}},
  "lowerBypass":{"driver":"codex","enabled":true,"config":{"environment":[{"name":"guard_bypass_x","value":"1"}]}},
  "badEnv":{"driver":"claudeAgent","enabled":true,"config":{"environment":[7]}},
  "namelessEnv":{"driver":"claudeAgent","enabled":true,"environment":[{}]},
  "numberName":{"driver":"claudeAgent","enabled":true,"environment":[{"name":7,"value":"1"}]},
  "stringEntry":"claudeAgent",
  "stringConfig":{"driver":"claudeAgent","enabled":true,"config":"x"},
  "arrayArgs":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":["--dangerously-skip-permissions"]}}
}}
EOF
}
write_t3_settings

unset HIMMEL_MAINTAINER_ACTION HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER CHIEF_CTL_ROLE_OK T3CODE_THREAD_ID T3_THREAD_TOOLS_OK T3M_DB HIMMEL_HOOK_INTEGRITY_BYPASS_OK CP_STATE_DIR HIMMEL_CP_TOKEN_FILE
DB="$T3CODE_HOME/userdata/statev2.sqlite"
cat > "$TMP/mkdb.py" <<'EOF'
import json, sqlite3, sys
db = sys.argv[1]
clean = len(sys.argv) > 2
con = sqlite3.connect(db)
con.executescript("""
CREATE TABLE IF NOT EXISTS orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT);
CREATE TABLE IF NOT EXISTS orchestration_v2_projection_provider_threads (provider_thread_id TEXT, payload_json TEXT);
CREATE TABLE IF NOT EXISTS scheduled_tasks (task_id TEXT PRIMARY KEY, thread_id TEXT, model_selection_json TEXT);
""")
W = "claudeAgent_worker-impl"
M = "claudeAgent_maintainer-hooks"
threads = [("thread-1", W), ("t", W), ("t1", W), ("T-worker", W), ("T-own", W), ("T-maint", M),
           ("T-billed", "claudeAgent_maintainer-billed"), ("T-renamed", "maintainerRenamed"), ("T-null", None),
           ("T-chief", W), ("T-chief2", W), ("T-deleted", "claudeAgent_deleted"), ("thread:delegated-task:command%3Amcp%3Aabc", W)]
for tid, inst in threads:
    if clean and inst and "maintainer" in inst:
        continue
    payload = {"branch": "feat/x", "worktreePath": "/wt/x"} if tid == "T-maint" else {"branch": "main", "worktreePath": None}
    con.execute("INSERT OR REPLACE INTO orchestration_v2_projection_threads VALUES (?,?,?,?)", (tid, inst, json.dumps(payload), "PT_" + tid))
for sess, tid in [("S-maint", "T-maint"), ("S-worker", "T-worker"), ("S-null", "T-null"), ("S-chief", "T-chief"), ("S-chief2", "T-chief2")]:
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?)", ("PT_" + tid, json.dumps({"nativeThreadRef": {"nativeId": sess}})))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-bound-maint", "T-maint", None))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-unbound-maint", None, json.dumps({"instanceId": M})))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-bound-worker", "T-worker", None))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-bound-worker-sel", "T-worker", json.dumps({"instanceId": M})))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-bound-worker-renamed", "T-worker", json.dumps({"instanceId": "maintainerRenamed"})))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-bound-maint-worker-sel", "T-maint", json.dumps({"instanceId": "claudeAgent_worker-impl"})))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-bound-null-maint", "T-null", json.dumps({"instanceId": M})))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-bound-gone-maint", "T-gone", json.dumps({"instanceId": M})))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("task-1", "T-worker", None))
con.execute("INSERT OR REPLACE INTO scheduled_tasks VALUES (?,?,?)", ("S-unbound-none", None, json.dumps({})))
con.commit()
con.close()
EOF
python3 -I "$TMP/mkdb.py" "$DB" || { echo "FAIL: fixture DB"; exit 1; }
python3 -I "$TMP/mkdb.py" "$TMP/clean.sqlite" clean || { echo "FAIL: clean fixture DB"; exit 1; }

FAIL=0; N=0
run() {
    local name="$1" want="$2" grep_for="$3" payload="$4" rc out
    shift 4
    N=$((N+1))
    local pre=()
    [ -z "${RUN_TIMEOUT:-}" ] || pre=(timeout "$RUN_TIMEOUT")
    out=$(printf '%s' "$payload" | env "$@" ${pre[@]+"${pre[@]}"} bash "$HOOK" 2>&1 >/dev/null); rc=$?
    if [ "$rc" != "$want" ]; then
        echo "FAIL $name: rc=$rc want=$want out=$out"; FAIL=$((FAIL+1)); return
    fi
    if [ "$grep_for" = "-" ]; then
        if [ "$want" = 0 ] && [ -n "$out" ]; then
            echo "FAIL $name: expected a silent allow, got: $out"; FAIL=$((FAIL+1)); return
        fi
    elif ! grep -qF -- "$grep_for" <<<"$out"; then
        echo "FAIL $name: stderr lacks '$grep_for': $out"; FAIL=$((FAIL+1)); return
    fi
    echo "ok   $name"
}

T=mcp__t3-code__
C=mcp__t3_code__
D=mcp__t3_code_direct__
LAUNCH_BAD='{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"Work","message":"go","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}}'
LAUNCH_OK='{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"Work","message":"go","modelSelection":{"instanceId":"codex","model":"gpt-5"}}}'
LAUNCH_PLAIN='{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"Work","message":"go","modelSelection":{"model":"claude-opus-5-5"}}}'
CREATE_MIXED='{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","target":{"providerInstanceId":"claudeAgent"}},{"title":"b","target":{"providerInstanceId":"claudeBypass"}}]}}'
DELEGATE_BAD='{"tool_name":"'$T'delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"claudeBypass"}}}'
CONFIGURE_BAD='{"tool_name":"'$T't3_thread_configure","tool_input":{"modelSelection":{"instanceId":"claudeBypass","model":"m"}}}'

from_to() {
    printf '{"tool_name":"%st3_thread_launch","tool_input":{"title":"Work","message":"go","delegatedFrom":{"environmentId":"e","threadId":"t","instanceId":"%s"},"modelSelection":{"instanceId":"%s","model":"m"}}}' "$T" "$1" "$2"
}

run "an Antigravity thread launches an Orchestrator thread: allowed" 0 - "$(from_to antigravity orchestratorNeon)"
run "a codex thread launches an Antigravity thread: allowed" 0 - "$(from_to codex antigravity)"
run "a Gemini thread launches a Claude profile thread: allowed, the source's driver is not judged" 0 - "$(from_to gemini claudeAgent_worker-impl)"
run "a grok thread launches a codex thread: allowed, the source's driver is not judged" 0 - "$(from_to grokThread codex)"
run "a launch onto a driver with no descriptor: allowed" 0 - "$(from_to claudeAgent gemini)"
run "an Orchestrator thread launches a codex thread: allowed" 0 - "$(from_to orchestratorNeon codex)"
run "create_threads across providers: allowed" 0 - \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","target":{"providerInstanceId":"antigravity"}},{"title":"b","target":{"providerInstanceId":"claudeAgent"}},{"title":"c","target":{"providerInstanceId":"codex"}}]}}'

CX_LAUNCH_BAD='{"tool_name":"'$C't3_thread_launch","tool_input":{"title":"Work","message":"go","modelSelection":{"instanceId":"claudeBypass","model":"claude-opus-5-5"}}}'
CX_LIST='{"tool_name":"'$C't3_thread_list","tool_input":{}}'
run "R1: a Codex-spelled launch on a bypass instance: refused" 2 '"claudeBypass": carries a himmel bypass flag (AGENTS_MD_OK)' "$CX_LAUNCH_BAD"
run "R1: the Codex refusal names the Codex tool name" 2 'refused mcp__t3_code__t3_thread_launch on a provider instance' "$CX_LAUNCH_BAD"
run "R1 control: a Codex-spelled t3_thread_list: silent allow" 0 - "$CX_LIST"
run "R2: a Codex-spelled create_threads with a bypass target: refused" 2 '"claudeBypass": carries a himmel bypass flag' \
    '{"tool_name":"'$C'create_threads","tool_input":{"threads":[{"title":"a","target":{"providerInstanceId":"claudeBypass"}}]}}'
run "R2 control: a Codex-spelled create_threads across providers: allowed" 0 - \
    '{"tool_name":"'$C'create_threads","tool_input":{"threads":[{"title":"a","target":{"providerInstanceId":"antigravity"}},{"title":"b","target":{"providerInstanceId":"claudeAgent"}},{"title":"c","target":{"providerInstanceId":"codex"}}]}}'
run "R3: a direct-server delegate_task with a bypass target: refused" 2 '"claudeBypass": carries a himmel bypass flag' \
    '{"tool_name":"'$D'delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"claudeBypass"}}}'
run "R3 control: a direct-server delegate_task onto codex: allowed" 0 - \
    '{"tool_name":"'$D'delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"codex"}}}'
run "R3 control: a direct-server t3_thread_wait: silent allow" 0 - '{"tool_name":"'$D't3_thread_wait","tool_input":{"threadId":"t"}}'
run "R4: a Codex-spelled rename to X-chief: refused" 2 'chief-shaped' \
    '{"tool_name":"'$C't3_thread_update","tool_input":{"action":"rename","title":"X-chief"}}'
run "R4 control: a Codex-spelled rename to a plain title: allowed" 0 - \
    '{"tool_name":"'$C't3_thread_update","tool_input":{"action":"rename","title":"Plain title"}}'
run "R6: the operator override allows a Codex-spelled bypass launch, on stderr" 0 'override: allowed' "$CX_LAUNCH_BAD" T3_THREAD_TOOLS_OK=1
R7_NAMES="mcp__t3_code_other__launch mcp__t3_codex__launch mcp__t3-code-x__launch mcp__t3-code-direct__delegate_task"
r7_payload() {
    printf '{"tool_name":"%s","tool_input":{"title":"Work","task":"x","target":{"providerInstanceId":"claudeBypass"},"modelSelection":{"instanceId":"claudeBypass","model":"m"}}}' "$1"
}
for name in $R7_NAMES; do
    run "R7: $name is not a T3 prefix: silent allow" 0 - "$(r7_payload "$name")"
done
N=$((N+1))
i1_fail=""
for body in 't3_thread_launch","tool_input":{"title":"Work","message":"go","modelSelection":{"instanceId":"claudeBypass","model":"m"}}}' \
            't3_thread_update","tool_input":{"action":"rename","title":"X-chief"}}' \
            't3_thread_list","tool_input":{}}'; do
    i1_ref=""
    for p in "$T" "$C" "$D"; do
        i1_out=$(printf '{"tool_name":"%s%s' "$p" "$body" | bash "$HOOK" 2>&1 >/dev/null); i1_rc=$?
        i1_got="$i1_rc:$(printf '%s' "$i1_out" | sed 's/mcp__t3[-_]code[a-z_]*__/PFX__/g')"
        if [ -z "$i1_ref" ]; then i1_ref="$i1_got"
        elif [ "$i1_got" != "$i1_ref" ]; then i1_fail="$i1_fail ${p}${body%%\"*}"; fi
    done
done
if [ -z "$i1_fail" ]; then echo "ok   I1: the three prefixes get the same verdict and reason"
else echo "FAIL I1: a verdict or reason differs from the $T one for:$i1_fail"; FAIL=$((FAIL+1)); fi

run "a launch onto the built-in antigravity instance: allowed" 0 - "$(from_to claudeAgent antigravity)"
run "a launch onto a grok instance: allowed, no complete descriptor needed" 0 - "$(from_to codex grokThread)"
run "a launch onto the built-in grok instance: allowed" 0 - "$(from_to codex grok)"
run "a launch onto a cursor instance: allowed" 0 - "$(from_to codex cursorThread)"
run "a launch onto the Copilot instance: allowed" 0 - "$(from_to codex acpRegistry_github_copilot)"
run "a launch onto the antigravity_design instance: allowed" 0 - "$(from_to codex antigravity_design)"
run "an instance with no driver: allowed" 0 - "$(from_to codex noDriver)"

run "launch on a bypass instance: refused" 2 '"claudeBypass": carries a himmel bypass flag (AGENTS_MD_OK)' "$LAUNCH_BAD"
run "deny names the bypass rule" 2 'a hook bypass is granted per session' "$LAUNCH_BAD"
run "deny says the operator picks a bypass instance" 2 'by the operator choosing that instance in the T3 UI' "$LAUNCH_BAD"
# shellcheck disable=SC2016 # the deny text names $HOME literally
run "deny says where the optional narrowing lives" 2 '.t3.instance_narrow in $HOME/.himmel/config.json' "$LAUNCH_BAD"
run "deny names the operator override" 2 'T3_THREAD_TOOLS_OK=1' "$LAUNCH_BAD"
run "an Antigravity thread launching a bypass instance: refused" 2 '"claudeBypass"' "$(from_to antigravity claudeBypass)"
run "a bypass instance as the source is judged too: refused" 2 '"claudeBypass"' "$(from_to claudeBypass codex)"
run "launchArgs with a permission skip: refused" 2 '"skipArgs": carries a himmel bypass flag (launchArgs dangerously-skip-permissions)' \
    "$(from_to antigravity skipArgs)"
run "a registry flag without the _OK suffix: refused" 2 '"skipCr": carries a himmel bypass flag (SKIP_CR)' "$(from_to codex skipCr)"
run "a lower-case bypass name: refused" 2 '"lowerBypass": carries a himmel bypass flag (guard_bypass_x)' "$(from_to codex lowerBypass)"
run "a malformed environment entry: refused" 2 '"badEnv": carries a himmel bypass flag (a malformed environment entry)' \
    "$(from_to codex badEnv)"
run "an environment entry with no name: refused" 2 '"namelessEnv": carries a himmel bypass flag (a malformed environment entry)' \
    "$(from_to codex namelessEnv)"
run "an environment entry with a non-string name: refused" 2 '"numberName": carries a himmel bypass flag (a malformed environment entry)' \
    "$(from_to codex numberName)"
run "a non-object instance entry: refused" 2 '"stringEntry": carries a himmel bypass flag (a malformed instance entry)' \
    "$(from_to codex stringEntry)"
run "a non-object instance config: refused" 2 '"stringConfig": carries a himmel bypass flag (a malformed instance config)' \
    "$(from_to codex stringConfig)"
run "non-string launchArgs: refused" 2 '"arrayArgs": carries a himmel bypass flag (malformed launchArgs)' \
    "$(from_to codex arrayArgs)"
run "launch on the maintainer-hooks instance: refused" 2 '"claudeAgent_maintainer-hooks": is a maintainer-profile instance' "$(from_to antigravity claudeAgent_maintainer-hooks)"
run "launch on the maintainer-billed instance, not yet in T3 settings: refused" 2 '"claudeAgent_maintainer-billed": is a maintainer-profile instance' "$(from_to codex claudeAgent_maintainer-billed)"
run "launch on a maintainer relay copy: refused" 2 '"claudeAgent_maintainer-hooks_relay": is a maintainer-profile instance' "$(from_to codex claudeAgent_maintainer-hooks_relay)"
run "launch on the billed relay copy: refused" 2 '"claudeAgent_maintainer-billed_relay": is a maintainer-profile instance' "$(from_to codex claudeAgent_maintainer-billed_relay)"
run "a maintainer instance as the source is judged too: refused" 2 '"claudeAgent_maintainer-hooks"' "$(from_to claudeAgent_maintainer-hooks codex)"
run "create_threads naming a maintainer instance: refused" 2 '"claudeAgent_maintainer-hooks"' \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","target":{"providerInstanceId":"claudeAgent_maintainer-hooks"}}]}}'
run "negative control, claudeAgent_worker-impl: allowed" 0 - "$(from_to codex claudeAgent_worker-impl)"
run "a name that only starts like a maintainer profile: allowed" 0 - "$(from_to codex claudeAgent_maintainer-hooks-other)"
run "operator route: a maintainer instance is allowed, on stderr" 0 'override: allowed' "$(from_to codex claudeAgent_maintainer-hooks)" T3_THREAD_TOOLS_OK=1
run "launch with a built-in instance: allowed" 0 - "$LAUNCH_OK"
run "launch with no instance key: allowed" 0 - "$LAUNCH_PLAIN"
run "create_threads with one good and one bad providerInstanceId: refused" 2 '"claudeBypass"' "$CREATE_MIXED"
run "delegate_task with a bad providerInstanceId: refused" 2 '"claudeBypass"' "$DELEGATE_BAD"
run "delegate_task onto worker-gcp (GCLOUD and GCP_WORKER_PROJECT, no *_OK flag): allowed" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"claudeAgent_worker-gcp"}}}'
run "t3_thread_configure with a bad instance: refused" 2 '"claudeBypass"' "$CONFIGURE_BAD"
run "an instance key in another spelling or depth: refused" 2 '"claudeBypass"' \
    '{"tool_name":"'$T'future_tool","tool_input":{"a":[{"b":{"provider_instance_id":"claudeBypass"}}]}}'
run "a non-string instance value: refused" 2 'non-string' \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","modelSelection":{"instanceId":{"id":"claudeBypass"},"model":"m"}}}'
run "a null instance value counts as absent: allowed" 0 - \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","modelSelection":{"instanceId":null,"model":"m"}}}'

lacks() {
    local name="$1" absent="$2" payload="$3" out rc
    shift 3
    N=$((N+1))
    out=$(printf '%s' "$payload" | env "$@" bash "$HOOK" 2>&1 >/dev/null); rc=$?
    if [ "$rc" != 2 ] || ! grep -qF -- 'BLOCKED: guard-t3-thread-tools refused' <<<"$out"; then
        echo "FAIL $name: want a refusal, got rc=$rc out=$out"; FAIL=$((FAIL+1)); return
    fi
    if grep -qF -- "$absent" <<<"$out"; then echo "FAIL $name: stderr holds '$absent': $out"; FAIL=$((FAIL+1)); return; fi
    echo "ok   $name"
}
FRESH_FORM='{"prompt":"Read <absolute coordinator state file>. Use coordinator owner generation <generation>, act, checkpoint, then end.","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":true}'
sched() { printf '{"tool_name":"%sschedule_task","tool_input":%s}' "$T" "$1"; }
SCHED_BOUND=$(sched '{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":false}')
run "SCHED-BOUND: a bound interval with freshSession false: refused" 2 'non-fresh-bound-interval' "$SCHED_BOUND"
run "SCHED-BOUND: the refusal prints the fresh-session form" 2 "$FRESH_FORM" "$SCHED_BOUND"
run "SCHED-DEFAULT: an interval with neither flag: refused" 2 'non-fresh-bound-interval' \
    "$(sched '{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000}}')"
run "SCHED-NULL-ID: a null scheduledTaskId is a creation: refused" 2 'non-fresh-bound-interval' \
    "$(sched '{"scheduledTaskId":null,"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":false}')"
run "SCHED-TEXT: the interval as JSON text: refused" 2 'non-fresh-bound-interval' \
    "$(sched '{"prompt":"coordinate","schedule":"{\"type\":\"interval\",\"everyMs\":1800000}","bindToCurrentThread":true,"freshSession":false}')"
run "SCHED control: the fresh-session form: allowed" 0 - "$(sched "$FRESH_FORM")"
run "SCHED control: an explicit unbound interval: allowed" 0 - \
    "$(sched '{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":false,"freshSession":false}')"
run "SCHED control: a one-shot schedule: allowed" 0 - \
    "$(sched '{"prompt":"coordinate","schedule":{"type":"once","runAt":"2026-12-01T09:00:00Z"},"bindToCurrentThread":true,"freshSession":false}')"
run "SCHED control: a fixed-time schedule: allowed" 0 - \
    "$(sched '{"prompt":"coordinate","schedule":{"type":"fixed_time","timeOfDay":"09:00"},"bindToCurrentThread":true,"freshSession":false}')"
run "SCHED control: a webhook schedule: allowed" 0 - \
    "$(sched '{"prompt":"coordinate","schedule":{"type":"webhook"},"bindToCurrentThread":true,"freshSession":false}')"
run "SCHED-UPDATE: the same fields on an update: allowed" 0 - \
    "$(sched '{"scheduledTaskId":"task-1","prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":false}')"
run "SCHED operator: the override allows the SCHED-BOUND payload, on stderr" 0 'override: allowed' "$SCHED_BOUND" T3_THREAD_TOOLS_OK=1
run "SCHED-TEXT-BAD: an unparseable schedule string: allowed" 0 - \
    "$(sched '{"prompt":"coordinate","schedule":"{\"type\":\"interval\"","bindToCurrentThread":true,"freshSession":false}')"
run "SCHED-EMPTY-ID: an empty scheduledTaskId is left to T3, which rejects a blank ScheduledTaskId: allowed" 0 - \
    "$(sched '{"scheduledTaskId":"","prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":false}')"
run "SCHED-STRING-FRESH: freshSession \"false\" is left to T3, which rejects a non-boolean: allowed" 0 - \
    "$(sched '{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":"false"}')"
run "SCHED-STRING-BIND: bindToCurrentThread \"true\" is left to T3, which rejects a non-boolean: allowed" 0 - \
    "$(sched '{"prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":"true","freshSession":false}')"
SCHED_PRIVATE=$(sched '{"prompt":"PROMPTMARKER-11548 coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":false}')
SCHED_ROWS="$TMP/sched-rows.jsonl"
run "SCHED-PRIVATE: a refusal with a prompt marker: refused" 2 'non-fresh-bound-interval' "$SCHED_PRIVATE" HIMMEL_GUARD_REFUSALS_LOG="$SCHED_ROWS"
lacks "SCHED-PRIVATE: the refusal never prints the prompt" PROMPTMARKER "$SCHED_PRIVATE"
N=$((N+1))
if [ -s "$SCHED_ROWS" ] && ! grep -q PROMPTMARKER "$SCHED_ROWS" && [ "$(jq -r .rule "$SCHED_ROWS")" = non-fresh-bound-interval ]; then
    echo "ok   SCHED-PRIVATE: the refusal row names the rule and holds no prompt"
else echo "FAIL SCHED-PRIVATE: the refusal row is missing, has another rule or holds the prompt: $(cat "$SCHED_ROWS" 2>/dev/null)"; FAIL=$((FAIL+1)); fi
NOSTORE="$TMP/nostore"
run "SCHED-NO-STORE: an instance-bearing SCHED-BOUND is refused without reading storage" 2 'non-fresh-bound-interval' \
    "$(sched '{"instanceId":"claudeAgent","prompt":"coordinate","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":true,"freshSession":false}')" \
    HOME="$NOSTORE" T3CODE_HOME="$NOSTORE" HIMMEL_PROFILE_SETTINGS_DIR="$NOSTORE" HIMMEL_GUARD_REFUSALS_LOG="$TMP/nostore-rows.jsonl"
N=$((N+1))
if [ ! -e "$NOSTORE" ]; then echo "ok   SCHED-NO-STORE: the isolated directory is still absent"
else echo "FAIL SCHED-NO-STORE: the guard created $NOSTORE"; FAIL=$((FAIL+1)); fi
OWN='carries settings of its own in its launchArgs'
UNKNOWN_DIR='whether its settings files are resolved profile files is unknown (the profile settings directory is not a canonical absolute path)'
run "S0b: an emitter-shaped instance with an mcp file: allowed" 0 - "$(from_to codex claudeMcp)"
run "S0b: an empty launchArgs: allowed" 0 - "$(from_to codex claudeEmpty)"
run "S0b: no launchArgs: allowed" 0 - "$(from_to codex claudeNoArgs)"
run "S1: inline settings JSON: refused" 2 "\"inlineSettings\": $OWN (inline settings JSON)" "$(from_to codex inlineSettings)"
lacks "S1: the refusal never prints the inline JSON" '"allow"' "$(from_to codex inlineSettings)"
for id in inlineEq inlineTwoSpace inlineLeadSpace inlineSecond topInline configInline; do
    run "S1b/S1c: $id: refused as inline settings JSON" 2 "\"$id\": $OWN (inline settings JSON)" "$(from_to codex "$id")"
    lacks "S1b/S1c: $id: the refusal never prints the inline JSON" '"env"' "$(from_to codex "$id")"
done
run "S1d: a driverless claudeAgent_ id is a Claude instance: refused" 2 "\"claudeAgent_nodriver\": $OWN (inline settings JSON)" "$(from_to codex claudeAgent_nodriver)"
run "S1d: a driverless non-Claude id is not judged by the Claude rule: allowed as the source" 0 - "$(from_to nodriverOther codex)"
run "S2: a hand-pointed settings file: refused" 2 "\"handPointed\": $OWN (--settings /x/design-full.json: not a resolved profile file under $LP)" "$(from_to codex handPointed)"
run "S2b: a relative settings path: refused" 2 "\"relativePath\": $OWN (--settings .himmel/worker-settings.json: not a resolved profile file under $LP)" "$(from_to codex relativePath)"
S2C_ROWS="$TMP/s2c-rows.jsonl"
run "S2c: a bare-token settings value is never printed" 2 "\"secretValue\": $OWN (--settings a value that is not a path: not a resolved profile file under $LP)" \
    "$(from_to codex secretValue)" HIMMEL_GUARD_REFUSALS_LOG="$S2C_ROWS"
lacks "S2c: secretValue: no marker on stderr" SECRETMARKER "$(from_to codex secretValue)"
run "S2c: a flag value is never printed, only its name" 2 "\"secretFlag\": $OWN (launchArgs not in the resolved-profile shape: --token)" \
    "$(from_to codex secretFlag)" HIMMEL_GUARD_REFUSALS_LOG="$S2C_ROWS"
lacks "S2c: secretFlag: no marker on stderr" SECRETMARKER "$(from_to codex secretFlag)"
N=$((N+1))
if [ -s "$S2C_ROWS" ] && ! grep -q SECRETMARKER "$S2C_ROWS"; then echo "ok   S2c: the refusal rows hold no marker"
else echo "FAIL S2c: the refusal rows are missing or hold a marker"; FAIL=$((FAIL+1)); fi
run "S3: a settings file edited in place: refused" 2 "\"editedFile\": $OWN (--settings $ED: its content does not match its resolved hash)" "$(from_to codex editedFile)"
lacks "S3: the refusal never prints the file's content" MARKERKEY "$(from_to codex editedFile)"
run "S3: an mcp file edited in place: refused" 2 "\"editedMcp\": $OWN (--mcp-config $EM: its content does not match its resolved hash)" "$(from_to codex editedMcp)"
run "S3: a missing settings file: refused" 2 "\"missingFile\": $OWN (--settings $LP/aaaaaaaaaaaa/missing.json: the file cannot be read)" "$(from_to codex missingFile)"
N=$((N+1))
if [ -p "$LP/bbbbbbbbbbbb/fifo.json" ]; then echo "ok   S3b: the FIFO fixture exists"; else echo "FAIL S3b: the test could not create the FIFO"; FAIL=$((FAIL+1)); fi
RUN_TIMEOUT=5 run "S3b: a FIFO settings file is refused unread, without hanging" 2 "\"fifoFile\": $OWN (--settings $LP/bbbbbbbbbbbb/fifo.json: the file cannot be read)" "$(from_to codex fifoFile)"
run "S4: an instance of any id on the maintainer-hooks file: refused" 2 \
    '"maintainerRenamed": is a maintainer-profile instance (its launchArgs point at the maintainer-hooks resolved file)' "$(from_to codex maintainerRenamed)"
run "S4: the maintainer file name in another case: refused" 2 '"maintainerCase": is a maintainer-profile instance' "$(from_to codex maintainerCase)"
run "S5: an extra flag: refused" 2 "\"extraFlag\": $OWN (launchArgs not in the resolved-profile shape: --allowedTools)" "$(from_to codex extraFlag)"
run "S5: an mcp file outside the settings directory: refused" 2 "\"mcpOutside\": $OWN (launchArgs not in the resolved-profile shape" "$(from_to codex mcpOutside)"
run "S5: a hashed file outside the settings directory: refused" 2 "\"otherDir\": $OWN (--settings $CT/other/$OH/x.json: not a resolved profile file under $LP)" "$(from_to codex otherDir)"
run "S5b: the settings directory is a string prefix, never a pattern: refused" 2 "\"dotDir\": $OWN (--settings $CT/Xlp/$OH/x.json: not a resolved profile file under $CT/.lp)" \
    "$(from_to codex dotDir)" HIMMEL_PROFILE_SETTINGS_DIR="$CT/.lp"
run "S6: an own-settings instance as the source: refused" 2 "\"inlineSettings\": $OWN" "$(from_to inlineSettings codex)"
sha64() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -c1-64; else shasum -a 256 "$1" | cut -c1-64; fi; }
mkdir -p "$LP/t3" "$CT/away"
for n in worker-impl edited maintainer-hooks maintainer-extra; do printf '{"env":{"N":"%s"}}\n' "$n" > "$LP/t3/$n.json"; done
printf '{"mcpServers":{}}\n' > "$LP/t3/worker-impl.mcp.json"
printf '{"mcpServers":{"a":{}}}\n' > "$LP/t3/edited.mcp.json"
printf '{"env":{"N":"absent"}}\n' > "$LP/t3/absent.json"
record() {
    local out="$LP/t3/approved.json" files='{}' f
    for f in worker-impl.json worker-impl.mcp.json edited.json edited.mcp.json maintainer-hooks.json maintainer-extra.json; do
        files=$(jq -c --arg n "$f" --arg s "$(sha64 "$LP/t3/$f")" '.[$n] = $s' <<<"$files")
    done
    rm -f "$out"
    jq -cn --arg s "${1:-$T3_SETTINGS}" --argjson f "$files" '{v: 1, settings_file: $s, files: $f}' > "$out"
}
record
printf 'x' >> "$LP/t3/edited.json"
printf 'x' >> "$LP/t3/edited.mcp.json"
fixed() { printf -- '--settings %s/t3/%s.json' "$LP" "$1"; }
FIXED_SETTINGS="$TMP/fixed-settings.json"
jq -n --arg ok "$(fixed worker-impl)" \
    --arg mcp "$(fixed worker-impl) --mcp-config $LP/t3/worker-impl.mcp.json --strict-mcp-config" \
    --arg ed "$(fixed edited)" \
    --arg edm "$(fixed worker-impl) --mcp-config $LP/t3/edited.mcp.json --strict-mcp-config" \
    --arg absent "$(fixed absent)" --arg mh "$(fixed maintainer-hooks)" --arg mx "$(fixed maintainer-extra)" \
    --arg rec "$(fixed approved)" '
    def c($a): {driver: "claudeAgent", enabled: true, config: {launchArgs: $a}};
    {providerInstances: {fixedOk: c($ok), fixedMcp: c($mcp), fixedEdited: c($ed), fixedEditedMcp: c($edm),
        fixedAbsent: c($absent), fixedMaint: c($mh), fixedMaintExtra: c($mx), fixedRecord: c($rec)}}' > "$FIXED_SETTINGS"
cp "$T3_SETTINGS" "$TMP/settings.keep"
jq -s '.[0] * .[1]' "$TMP/settings.keep" "$FIXED_SETTINGS" > "$T3_SETTINGS"
fx() { from_to codex "$1"; }
own_fixed() { printf '"%s": %s (--settings %s/t3/%s.json: %s)' "$1" "$OWN" "$LP" "$2" "$3"; }
run "G1: a fixed path whose sum matches the record: allowed" 0 - "$(fx fixedOk)"
run "G1: a fixed settings path and a fixed servers path: allowed" 0 - "$(fx fixedMcp)"
run "G2: a settings file changed by hand: refused" 2 "$(own_fixed fixedEdited edited 'its content does not match the approved sum')" "$(fx fixedEdited)"
run "G2: a servers file changed by hand: refused" 2 "(--mcp-config $LP/t3/edited.mcp.json: its content does not match the approved sum)" "$(fx fixedEditedMcp)"
rm -f "$LP/t3/approved.json"
run "G3: no record: refused" 2 "$(own_fixed fixedOk worker-impl 'there is no record of approved sums')" "$(fx fixedOk)"
record; mv "$LP/t3/approved.json" "$CT/away/approved.json"; ln -s "$CT/away/approved.json" "$LP/t3/approved.json"
run "G3: the record is a link: refused" 2 "$(own_fixed fixedOk worker-impl 'the record of approved sums is a link')" "$(fx fixedOk)"
rm -f "$LP/t3/approved.json"; printf '{"v":1,' > "$LP/t3/approved.json"
run "G3: a broken record: refused" 2 "$(own_fixed fixedOk worker-impl 'the record of approved sums is not one JSON document of version 1')" "$(fx fixedOk)"
record "$CT/other-settings.json"
run "G3: a record for another T3 settings file: refused" 2 "$(own_fixed fixedOk worker-impl 'the record of approved sums is for another T3 settings file')" "$(fx fixedOk)"
record
run "G3: a profile the record does not hold: refused" 2 "$(own_fixed fixedAbsent absent 'the record holds no sum for this file')" "$(fx fixedAbsent)"
mv "$LP/t3/worker-impl.json" "$CT/away/worker-impl.json"; ln -s "$CT/away/worker-impl.json" "$LP/t3/worker-impl.json"
run "G3: the profile file is a link: refused" 2 "$(own_fixed fixedOk worker-impl 'the file is a link')" "$(fx fixedOk)"
rm -f "$LP/t3/worker-impl.json"; mv "$CT/away/worker-impl.json" "$LP/t3/worker-impl.json"
mv "$LP/t3" "$CT/away/t3"; ln -s "$CT/away/t3" "$LP/t3"
run "G3: the folder t3 is a link: refused" 2 "$(own_fixed fixedOk worker-impl 'the folder of the file is a link')" "$(fx fixedOk)"
rm -f "$LP/t3"; mv "$CT/away/t3" "$LP/t3"
run "G4: a fixed path naming maintainer-hooks: refused" 2 '"fixedMaint": is a maintainer-profile instance' "$(fx fixedMaint)"
run "G4: a fixed path naming another maintainer file, sum in the record: refused" 2 \
    "$(own_fixed fixedMaintExtra maintainer-extra 'a maintainer profile is not named by a fixed path')" "$(fx fixedMaintExtra)"
run "G4: the record is not a profile file: refused" 2 "\"fixedRecord\": $OWN (--settings $LP/t3/approved.json: not a resolved profile file under $LP)" "$(fx fixedRecord)"
run "G1 control: the fixture is whole again: allowed" 0 - "$(fx fixedOk)"
cp "$TMP/settings.keep" "$T3_SETTINGS"
run "G5 control: a path with the sum in it is judged as before: allowed" 0 - "$(from_to codex claudeAgent_worker-impl)"
run "S7: a codex instance's launch args are not judged by the Claude rule: allowed" 0 - "$(from_to codex codexArgs)"
run "S8b: a settings directory with a trailing slash: refused" 2 "\"claudeAgent_worker-impl\": $UNKNOWN_DIR" \
    "$(from_to codex claudeAgent_worker-impl)" HIMMEL_PROFILE_SETTINGS_DIR="$LP/"
run "S8b: a settings directory holding //: refused" 2 "\"claudeAgent_worker-impl\": $UNKNOWN_DIR" \
    "$(from_to codex claudeAgent_worker-impl)" HIMMEL_PROFILE_SETTINGS_DIR="$CT//lp"
mkdir -p "$TMP/nosha"
for t in bash jq cat tr cut sort sed date hostname uname mkdir dirname head grep wc awk; do
    p=$(command -v "$t" 2>/dev/null) && ln -sf "$p" "$TMP/nosha/$t"
done
run "S9: no sha256 tool: refused" 2 '"claudeAgent_worker-impl": whether its settings files are resolved profile files is unknown (no sha256 tool)' \
    "$(from_to codex claudeAgent_worker-impl)" PATH="$TMP/nosha"
lacks "S9: no sha256 tool is not reported as a bad path" 'not a resolved profile file under' \
    "$(from_to codex claudeAgent_worker-impl)" PATH="$TMP/nosha"
run "S11: the operator override allows an own-settings instance, on stderr" 0 'override: allowed' "$(from_to codex inlineSettings)" T3_THREAD_TOOLS_OK=1
run "S12: the refusal text names the own-settings rule" 2 'whose launch line carries settings that are not a resolved profile file' "$(from_to codex handPointed)"
run "S13: a relative settings directory: refused" 2 "\"claudeAgent_worker-impl\": $UNKNOWN_DIR" \
    "$(from_to codex claudeAgent_worker-impl)" HIMMEL_PROFILE_SETTINGS_DIR=lp
run "S13: a settings directory with a space: refused" 2 "\"claudeAgent_worker-impl\": $UNKNOWN_DIR" \
    "$(from_to codex claudeAgent_worker-impl)" HIMMEL_PROFILE_SETTINGS_DIR="$CT/l p"
mkdir -p "$TMP/shastub"
cp -P "$TMP/nosha/"* "$TMP/shastub/"
if SHA_REAL=$(command -v sha256sum); then
    printf '#!/usr/bin/env bash\n: > %q\nexec %q "$@"\n' "$TMP/sha-called" "$SHA_REAL" > "$TMP/shastub/sha256sum"
else
    printf '#!/usr/bin/env bash\n: > %q\nexec %q -a 256 "$@"\n' "$TMP/sha-called" "$(command -v shasum)" > "$TMP/shastub/sha256sum"
fi
chmod +x "$TMP/shastub/sha256sum"
run "S14: a call that names no Claude instance needs no sha256 tool" 0 - "$(from_to codex antigravity)" PATH="$TMP/nosha"
run "S14: a call that names no Claude instance: allowed" 0 - "$(from_to codex antigravity)" PATH="$TMP/shastub"
N=$((N+1))
if [ ! -e "$TMP/sha-called" ]; then echo "ok   S14: it ran no hash tool"; else echo "FAIL S14: a call naming no Claude instance ran the hash tool"; FAIL=$((FAIL+1)); fi
run "S14 control: a call naming a Claude instance through the stub: allowed" 0 - "$(from_to codex claudeAgent_worker-impl)" PATH="$TMP/shastub"
N=$((N+1))
if [ -e "$TMP/sha-called" ]; then echo "ok   S14 control: the stub saw the hash"; else echo "FAIL S14 control: the hash stub was never called"; FAIL=$((FAIL+1)); fi
run "S16: a settings path ending in a newline is not a resolved profile file" 2 \
    "\"trailingNewline\": $OWN (--settings a value that is not a path: not a resolved profile file under $LP)" "$(from_to codex trailingNewline)"
run "S16: a settings directory ending in a newline is not canonical" 2 "\"claudeAgent_worker-impl\": $UNKNOWN_DIR" \
    "$(from_to codex claudeAgent_worker-impl)" HIMMEL_PROFILE_SETTINGS_DIR="$LP"$'\n'
run "S15: HOME unset and no settings directory: refused" 2 "\"claudeAgent_worker-impl\": $UNKNOWN_DIR" \
    "$(from_to codex claudeAgent_worker-impl)" -u HOME -u HIMMEL_PROFILE_SETTINGS_DIR

PIH="$CT/pihome" PIS="$TMP/pi/userdata/settings.json"
mkdir -p "$PIH" "$TMP/pi/userdata"
printf '{"providerInstances":{}}\n' > "$PIS"
N=$((N+1))
if ! command -v node >/dev/null 2>&1; then
    echo "FAIL S8: node is not on PATH, so the real emitter cannot run"; FAIL=$((FAIL+1))
elif ! env -u T3_PI_RESOLVER -u T3_PI_EMPTY_OK -u T3_PI_AGY_PROFILES -u HIMMEL_PROFILE_SETTINGS_DIR -u HIMMEL_REPO -u HIMMEL_CONFIG_DIR -u HIMMELCTL_CACHE_DIR -u HIMMEL_PROFILE HOME="$PIH" T3_PI_PROFILES=worker-impl,worker-docs,operator \
        bash "$HOOKS/../t3/provider-instances.sh" --apply --settings-file "$PIS" >"$TMP/pi.out" 2>&1; then
    echo "FAIL S8: the real emitter failed: $(tail -n 3 "$TMP/pi.out")"; FAIL=$((FAIL+1))
elif ! jq -e '[.providerInstances[] | select(.driver == "claudeAgent") | .config.launchArgs | select(test("--mcp-config"))] | length > 0' "$PIS" >/dev/null 2>&1; then
    echo "FAIL S8: no emitted instance carries an --mcp-config file"; FAIL=$((FAIL+1))
else
    echo "ok   S8: the real emitter wrote its instances"
    N=$((N+1))
    if [ -z "$(find "$PIH/.himmel" -name .git 2>/dev/null)" ]; then echo "ok   S8: the emitter fetched no skill checkout"; else echo "FAIL S8: the emitter fetched a skill checkout"; FAIL=$((FAIL+1)); fi
    for id in $(jq -r '.providerInstances | to_entries[] | select(.value.driver == "claudeAgent") | .key' "$PIS"); do
        run "S8: the emitted $id: allowed" 0 - "$(from_to codex "$id")" T3CODE_HOME="$TMP/pi" HIMMEL_PROFILE_SETTINGS_DIR="$PIH/.himmel/launch-profiles"
    done
    sed -n '/^# add to \.t3\.instance_narrow /,$p' "$TMP/pi.out" | grep -x '[A-Za-z0-9._-]*' \
        | jq -R . | jq -sc '{t3: {instance_narrow: .}}' > "$HOME/.himmel/config.json"
    for id in codex claudeAgent; do
        run "S8: narrowed to the printed list, delegate_task to the built-in $id: allowed" 0 - \
            '{"tool_name":"'"$T"'delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"'"$id"'"}}}' T3CODE_HOME="$TMP/pi" HIMMEL_PROFILE_SETTINGS_DIR="$PIH/.himmel/launch-profiles"
    done
fi

printf '{"t3":{"relay_instances":[]}}\n' > "$HOME/.himmel/config.json"
run "a config with no narrowing key narrows nothing: allowed" 0 - "$(from_to antigravity orchestratorNeon)"
printf '{"t3":{"instance_allowlist":["claudeAgent","codex","claudeAgent_worker-impl"]}}\n' > "$HOME/.himmel/config.json"
run "an old widening .t3.instance_allowlist is not read: antigravity allowed" 0 - "$(from_to codex antigravity)"
printf '{"t3":{"instance_allowlist":"codex"}}\n' > "$HOME/.himmel/config.json"
run "a malformed old .t3.instance_allowlist is not read: allowed" 0 - "$(from_to codex antigravity)"
printf '{"t3":{"instance_narrow":["claudeAgent","codex","claudeBypass"]}}\n' > "$HOME/.himmel/config.json"
run "a bypass instance on the narrowing list: still refused" 2 '"claudeBypass": carries a himmel bypass flag' "$LAUNCH_BAD"
run "the narrowing list: an unlisted instance refused" 2 '"antigravity": off .t3.instance_narrow' "$(from_to codex antigravity)"
run "the narrowing list: a listed instance allowed" 0 - "$LAUNCH_OK"
run "the narrowing list: an unlisted grok instance still refused" 2 '"grokThread": off .t3.instance_narrow' "$(from_to codex grokThread)"
printf '{"t3":{"instance_narrow":["claudeAgent"]}}\n' > "$HOME/.himmel/config.json"
run "the narrowing list: a built-in it leaves out refused" 2 'off .t3.instance_narrow' "$LAUNCH_OK"
printf '{"t3":{"instance_narrow":["claudeAgent","codex"' > "$HOME/.himmel/config.json"
run "a malformed config: refused" 2 'is not JSON' "$LAUNCH_OK"
printf '{"t3":{"instance_narrow":"codex"}}\n' > "$HOME/.himmel/config.json"
run "a non-array allowlist: refused" 2 'not an array of strings' "$LAUNCH_OK"
printf '{"t3":{"instance_narrow":null}}\n' > "$HOME/.himmel/config.json"
run "an explicit null narrowing key: refused" 2 'not an array of strings' "$LAUNCH_OK"
printf '{"t3":{"instance_narrow":"absent"}}\n' > "$HOME/.himmel/config.json"
run "a narrowing key holding the string absent: refused" 2 'not an array of strings' "$LAUNCH_OK"
: > "$HOME/.himmel/config.json"
run "an empty config file: refused" 2 'is not JSON with an optional .t3.instance_narrow' "$LAUNCH_OK"
printf '{"t3":{}}\n{"t3":{}}\n' > "$HOME/.himmel/config.json"
run "a two-document config file: refused" 2 'is not JSON with an optional .t3.instance_narrow' "$LAUNCH_OK"
printf '{"t3":"codex"}\n' > "$HOME/.himmel/config.json"
run "a non-object .t3: refused" 2 'is not JSON with an optional .t3.instance_narrow' "$LAUNCH_OK"
printf '{"t3":null}\n' > "$HOME/.himmel/config.json"
run "a null .t3 narrows nothing: allowed" 0 - "$(from_to codex antigravity)"
printf '{"t3":{"instance_narrow":["claudeAgent","codex"]}}\n' > "$TMP/elsewhere.json"
rm -f "$HOME/.himmel/config.json"
ln -s "$TMP/elsewhere.json" "$HOME/.himmel/config.json"
run "a symlinked config: refused" 2 'is a symlink' "$LAUNCH_OK"
rm -f "$HOME/.himmel/config.json"

rm -f "$T3_SETTINGS"
run "no T3 settings file: an instance id refused" 2 'whether it carries a bypass flag is unknown' "$LAUNCH_OK"
run "no T3 settings file: a launch with no instance allowed" 0 - "$LAUNCH_PLAIN"
run "no T3 settings file: a title-only call is still judged on its title alone" 0 - \
    '{"tool_name":"'$T't3_thread_update","tool_input":{"action":"rename","title":"Plain title"}}'
printf '{"providerInstances":{' > "$T3_SETTINGS"
run "malformed T3 settings: refused" 2 'whether it carries a bypass flag is unknown' "$LAUNCH_OK"
printf '{"providerInstances":["claudeBypass"]}\n' > "$T3_SETTINGS"
run "a non-object providerInstances: refused" 2 'whether it carries a bypass flag is unknown' "$LAUNCH_OK"
printf '{"providerInstances":false}\n' > "$T3_SETTINGS"
run "a false providerInstances: refused" 2 'whether it carries a bypass flag is unknown' "$LAUNCH_OK"
printf '{"providerInstances":null}\n' > "$T3_SETTINGS"
run "a null providerInstances: refused" 2 'whether it carries a bypass flag is unknown' "$LAUNCH_OK"
printf '["providerInstances"]\n' > "$T3_SETTINGS"
run "a non-object settings document: refused" 2 'whether it carries a bypass flag is unknown' "$LAUNCH_OK"
: > "$T3_SETTINGS"
run "an empty T3 settings file: refused" 2 '"codex": whether it carries a bypass flag is unknown (the bypass lookup failed' "$LAUNCH_OK"
printf '{"providerInstances":{}}\n{"providerInstances":{}}\n' > "$T3_SETTINGS"
run "a two-document T3 settings file: refused" 2 '"codex": whether it carries a bypass flag is unknown (the bypass lookup failed' "$LAUNCH_OK"
printf '{"theme":"dark"}\n' > "$T3_SETTINGS"
run "T3 settings with no providerInstances: a built-in allowed" 0 - "$LAUNCH_OK"
write_t3_settings

mkdir -p "$TMP/emptyread"
printf '#!/usr/bin/env bash\ncase "$*" in *"then .driver else null"*) exit 0 ;; esac\nexec %q "$@"\n' "$(command -v jq)" > "$TMP/emptyread/jq"
chmod +x "$TMP/emptyread/jq"
run "an empty second read of T3's settings: every instance id refused" 2 'the drivers in T3' "$LAUNCH_OK" PATH="$TMP/emptyread:$PATH"

mkdir -p "$TMP/regtree/hooks/lib" "$TMP/regtree/himmelctl/lib"
cp "$HOOK" "$TMP/regtree/hooks/guard-t3-thread-tools.sh"
cp "$HOOKS/lib/hook-jq.sh" "$TMP/regtree/hooks/lib/hook-jq.sh"
cp "$HOOKS/t3-maintainer-lib.sh" "$TMP/regtree/hooks/t3-maintainer-lib.sh"
cp -R "$HOOKS/../harnesses" "$TMP/regtree/harnesses"
cp -R "$HOOKS/../lib" "$TMP/regtree/lib"
REAL_HOOK="$HOOK" HOOK="$TMP/regtree/hooks/guard-t3-thread-tools.sh"
printf '{"flags":[{"name":"SKIP_CR"}]}\n' > "$TMP/regtree/himmelctl/lib/bypass-flags.json"
run "a fixture registry flag: refused" 2 '"skipCr": carries a himmel bypass flag (SKIP_CR)' "$(from_to codex skipCr)"
printf '{"flags":[{"name":7},{"name":"SKIP_CR"}]}\n' > "$TMP/regtree/himmelctl/lib/bypass-flags.json"
run "a registry entry with a non-string name: refused" 2 'whether it carries a bypass flag is unknown' "$(from_to codex antigravity)"
printf '{"flags":[{"bypasses":"x"}]}\n' > "$TMP/regtree/himmelctl/lib/bypass-flags.json"
run "a registry entry with no name: refused" 2 'whether it carries a bypass flag is unknown' "$(from_to codex antigravity)"
printf '{"flags":{"a":{"name":"SKIP_CR"}}}\n' > "$TMP/regtree/himmelctl/lib/bypass-flags.json"
run "a registry whose flags is not an array: refused" 2 'whether it carries a bypass flag is unknown' "$(from_to codex antigravity)"

printf '{"flags":[{"name":"SKIP_CR"}]}\n' > "$TMP/regtree/himmelctl/lib/bypass-flags.json"
run "a copied tree with an intact harness registry: allowed" 0 - "$(from_to codex antigravity)"
cp "$HOOKS/../harnesses/fixtures/fake-harness-incomplete.json" "$TMP/regtree/harnesses/fake-harness.json" \
    || { echo "FAIL the incomplete fake harness fixture did not copy"; FAIL=$((FAIL+1)); }
run "an incomplete fake harness: an agent launch is allowed" 0 - "$(from_to codex fakeInst)"
cp "$HOOKS/../harnesses/fixtures/fake-harness-complete.json" "$TMP/regtree/harnesses/fake-harness.json" \
    || { echo "FAIL the complete fake harness fixture did not copy"; FAIL=$((FAIL+1)); }
run "a complete fake harness: the launch passes" 0 - "$(from_to codex fakeInst)"
rm -f "$TMP/regtree/harnesses/fake-harness.json"
printf '{"id":' > "$TMP/regtree/harnesses/codex.json"
run "a malformed descriptor: an instance id refused" 2 'codex.json is not one JSON document' "$(from_to codex antigravity)"
run "a malformed descriptor: the source instance is refused too" 2 'the harness registry cannot be read' \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","delegatedFrom":{"instanceId":"codex"}}}'
cp "$HOOKS/../harnesses/codex.json" "$TMP/regtree/harnesses/codex.json"
rm -f "$TMP/regtree/harnesses/grok.json"
run "a missing listed descriptor: an instance id refused" 2 'no descriptor for the listed harness grok' "$(from_to codex antigravity)"
cp "$HOOKS/../harnesses/grok.json" "$TMP/regtree/harnesses/grok.json"
printf 'empty\n' > "$TMP/regtree/harnesses/registry.jq"
run "a loader that returns nothing: the source instance is refused" 2 'the harness registry cannot be read' \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","delegatedFrom":{"instanceId":"codex"}}}'
rm -rf "$TMP/regtree/harnesses"
run "a missing harness registry: an instance id refused" 2 'the harness registry cannot be read' "$(from_to codex antigravity)"
HOOK="$REAL_HOOK"

run "rename to X-chief: refused" 2 'only by the operator in the T3 UI' \
    '{"tool_name":"'$T't3_thread_update","tool_input":{"action":"rename","title":"X-chief"}}'
run "rename to a padded, upper-case chief title: refused" 2 'chief-shaped' \
    '{"tool_name":"'$T't3_thread_update","tool_input":{"action":"rename","title":"  Ops-CHIEF \n"}}'
run "rename to a plain title: allowed" 0 - \
    '{"tool_name":"'$T't3_thread_update","tool_input":{"action":"rename","title":"Plain title"}}'
run "a title that only contains chief: allowed" 0 - \
    '{"tool_name":"'$T't3_thread_update","tool_input":{"action":"rename","title":"chief review notes"}}'
run "launch titled x-console: refused" 2 '"x-console"' \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"x-console","message":"go"}}'
run "create_threads with a chief title in one thread: refused" 2 '"b-chief"' \
    '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a"},{"title":"b-chief"}]}}'
run "launch whose delegatedFrom names a chief parent: allowed" 0 - \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"child","delegatedFrom":{"environmentId":"e","threadId":"t","title":"X-chief"}}}'
run "an instance inside delegatedFrom is still judged: refused" 2 '"claudeBypass"' \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"child","delegatedFrom":{"title":"X-chief","instanceId":"claudeBypass"}}}'

run "a non-T3 tool: silent allow" 0 - \
    '{"tool_name":"mcp__other__launch","tool_input":{"instanceId":"claudeBypass","title":"X-chief"}}'
run "a T3 tool with no instance or title: silent allow" 0 - \
    '{"tool_name":"'$T't3_thread_list","tool_input":{}}'
run "unparseable payload: refused" 2 'not JSON' \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":'
run "payload with no tool_name: refused" 2 'not JSON' '{"tool_input":{}}'

mkdir -p "$TMP/nojq"
for t in bash env cat; do ln -sf "$(command -v "$t")" "$TMP/nojq/$t"; done
run "jq missing: refused" 2 'jq is not on PATH' "$LAUNCH_PLAIN" PATH="$TMP/nojq"

run "bypass allows a bad instance, on stderr" 0 'override: allowed' "$LAUNCH_BAD" T3_THREAD_TOOLS_OK=1
run "bypass allows a chief title, on stderr" 0 'T3_THREAD_TOOLS_OK=1' \
    '{"tool_name":"'$T't3_thread_update","tool_input":{"action":"rename","title":"X-chief"}}' T3_THREAD_TOOLS_OK=1
run "a bypass value other than 1 keeps the guard on" 2 '"claudeBypass"' "$LAUNCH_BAD" T3_THREAD_TOOLS_OK=yes

ROWS="$HOME/.himmel/state/guard-refusals.jsonl"
check() {
    local name="$1" cond="$2"
    N=$((N+1))
    if eval "$cond"; then echo "ok   $name"; else echo "FAIL $name: rows=$(tail -n 2 "$ROWS" 2>/dev/null | tr '\n' ' ')"; FAIL=$((FAIL+1)); fi
}
row_count() { if [ -f "$1" ]; then wc -l <"$1" | tr -d ' '; else echo 0; fi; } # read-sink-ok: counts lines of this suite's own fixture row files

rm -rf "$HOME/.himmel/state"
write_t3_settings
run "row: a refused bypass-instance launch still refuses" 2 '"claudeBypass"' "$LAUNCH_BAD"
check "row: a refused launch writes exactly one row" '[ "$(row_count "$ROWS")" = 1 ]'
check "row: it names the guard, the rule, the instance and the thread title" \
    'jq -e ".guard == \"guard-t3-thread-tools\" and .rule == \"bypass-instance\" and .instance == \"claudeBypass\" and .title == \"Work\" and (.ts | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$\"))" "$ROWS" >/dev/null'
check "row: it carries the ledgers.json envelope v, ts, host, source, kind" \
    'jq -e ".v == 1 and (.host | length > 0) and .source == .guard and .kind == \"refusal\"" "$ROWS" >/dev/null'
run "row: a chief-title rename still refuses" 2 'chief-shaped' \
    '{"tool_name":"'$T't3_thread_update","tool_input":{"action":"rename","title":"X-chief"}}'
check "row: a chief title writes a second row naming the title rule" \
    '[ "$(row_count "$ROWS")" = 2 ] && [ "$(tail -n1 "$ROWS" | jq -r "[.rule, .title, .instance] | join(\"|\")")" = "chief-title|X-chief|" ]'
run "row: a maintainer-profile launch still refuses" 2 'maintainer-profile instance' "$(from_to codex claudeAgent_maintainer-hooks)"
check "row: a maintainer-profile launch names the maintainer-instance rule" \
    '[ "$(tail -n1 "$ROWS" | jq -r "[.rule, .instance] | join(\"|\")")" = "maintainer-instance|claudeAgent_maintainer-hooks" ]'
run "row: an allowed call still allows" 0 - "$LAUNCH_OK"
run "row: the operator override still allows" 0 'override: allowed' "$LAUNCH_BAD" T3_THREAD_TOOLS_OK=1
check "row: an allow and an override write no row" '[ "$(row_count "$ROWS")" = 3 ]'
run "row: an unparseable payload refuses" 2 'not JSON' '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":'
check "row: a fail-closed refusal also writes a row" '[ "$(tail -n1 "$ROWS" | jq -r .rule)" = "bad-payload" ]'
run "row: a non-T3 tool writes nothing" 0 - '{"tool_name":"mcp__other__launch","tool_input":{"instanceId":"claudeBypass"}}'
check "row: a non-T3 tool wrote no row" '[ "$(row_count "$ROWS")" = 4 ]'

SECRET='ghp''_abcdefghijklmnopqrstuvwxyz0123456789'
printf '{"providerInstances":{"secretEnv":{"driver":"claudeAgent","environment":[{"name":"AGENTS_MD_OK","value":"%s"}],"config":{"launchArgs":"--dangerously-skip-permissions --token %s"}}}}\n' "$SECRET" "$SECRET" > "$T3_SETTINGS"
run "row: a secret-bearing bypass instance still refuses" 2 '"secretEnv"' "$(from_to codex secretEnv)" T3M_DB="$TMP/clean.sqlite"
check "row: a secret-looking settings value never reaches the row file" '(grep -q "$SECRET" "$ROWS"; [ $? = 1 ]) && (grep -q "abcdefghijklmnop" "$ROWS"; [ $? = 1 ])'
check "row: that refusal did write a row for the instance" '[ "$(tail -n1 "$ROWS" | jq -r .instance)" = "secretEnv" ]'
write_t3_settings

ALT="$TMP/alt/refusals.jsonl"
run "row: a refusal with HIMMEL_GUARD_REFUSALS_LOG set still refuses" 2 '"claudeBypass"' "$LAUNCH_BAD" HIMMEL_GUARD_REFUSALS_LOG="$ALT"
check "row: HIMMEL_GUARD_REFUSALS_LOG moves the row" '[ "$(row_count "$ALT")" = 1 ] && [ "$(row_count "$ROWS")" = 5 ]'
mkdir -p "$TMP/ro"; : > "$TMP/ro/blocker"
run "row: an unwritable log path never changes the refusal" 2 '"claudeBypass"' "$LAUNCH_BAD" HIMMEL_GUARD_REFUSALS_LOG="$TMP/ro/blocker/x.jsonl"
run "S10: an inline-settings launch still refuses" 2 '"inlineSettings"' "$(from_to codex inlineSettings)"
check "S10: it writes one row naming the own-settings rule and the instance, never the settings" \
    '[ "$(row_count "$ROWS")" = 6 ] && [ "$(tail -n1 "$ROWS" | jq -r "[.rule, .instance] | join(\"|\")")" = "own-settings-instance|inlineSettings" ] && ! grep -q "permissions\|allow" <<<"$(tail -n1 "$ROWS")"'

FIFO="$TMP/fifo.jsonl"
N=$((N+1))
if ! mkfifo "$FIFO" 2>/dev/null || [ ! -p "$FIFO" ]; then
    echo "FAIL row: a log path that is a pipe with no reader never hangs the refusal: the test could not create the pipe"; FAIL=$((FAIL+1))
else
    printf '%s' "$LAUNCH_BAD" | timeout 5 env HIMMEL_GUARD_REFUSALS_LOG="$FIFO" bash "$HOOK" >/dev/null 2>&1; rc=$?
    if [ "$rc" = 2 ]; then echo "ok   row: a log path that is a pipe with no reader never hangs the refusal"
    else echo "FAIL row: a log path that is a pipe with no reader never hangs the refusal: rc=$rc (124 = the guard hung)"; FAIL=$((FAIL+1)); fi
fi

R5_ROWS="$TMP/r5.jsonl" R5C_ROWS="$TMP/r5c.jsonl" R7_ROWS="$TMP/r7.jsonl"
run "R5: a Codex-spelled bypass launch still refuses" 2 '"claudeBypass"' "$CX_LAUNCH_BAD" HIMMEL_GUARD_REFUSALS_LOG="$R5_ROWS"
check "R5: it writes one row naming the bypass-instance rule and the instance" \
    '[ "$(row_count "$R5_ROWS")" = 1 ] && [ "$(jq -r "[.rule, .instance] | join(\"|\")" "$R5_ROWS")" = "bypass-instance|claudeBypass" ]'
run "R5 control: a Codex-spelled t3_thread_list still allows" 0 - "$CX_LIST" HIMMEL_GUARD_REFUSALS_LOG="$R5C_ROWS"
check "R5 control: it writes no row" '[ "$(row_count "$R5C_ROWS")" = 0 ]'
for name in $R7_NAMES; do
    run "R7: $name still allows with its own row log" 0 - "$(r7_payload "$name")" HIMMEL_GUARD_REFUSALS_LOG="$R7_ROWS"
done
check "R7: a name outside the three prefixes writes no row" '[ "$(row_count "$R7_ROWS")" = 0 ]'

PR_SHA=0123456789abcdef0123456789abcdef01234567
pr_call() { printf '{"tool_name":"%s%s","tool_input":%s}' "$1" "$2" "$3"; }
pr_args() {
    case "$1" in
        pull_request_create) printf '{"title":"t","body":"b"}' ;;
        pull_request_review) printf '{"number":7,"verdict":"approve","expectedHeadSha":"%s"}' "$PR_SHA" ;;
        pull_request_merge) printf '{"number":7,"expectedHeadSha":"%s"}' "$PR_SHA" ;;
    esac
}
for p in "$T" "$C" "$D"; do
    for t in pull_request_create pull_request_review pull_request_merge; do
        run "PR: ${p}$t is refused by rule t3-pr-route" 2 "refused ${p}$t (rule t3-pr-route)" "$(pr_call "$p" "$t" "$(pr_args "$t")")"
    done
done
run "PR: the create refusal names the worker's open route" 2 'bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>' \
    "$(pr_call "$T" pull_request_create "$(pr_args pull_request_create)")"
run "PR: the create refusal links the PR with link_pull_request" 2 'link_pull_request with the PR' \
    "$(pr_call "$T" pull_request_create "$(pr_args pull_request_create)")"
run "PR: the review refusal names gh pr review" 2 'gh pr review <pr>' "$(pr_call "$T" pull_request_review "$(pr_args pull_request_review)")"
run "PR: the merge refusal sends a worker to its chief" 2 'send READY to your chief' "$(pr_call "$T" pull_request_merge "$(pr_args pull_request_merge)")"
run "PR: the merge refusal names the chief's merge-on-green.sh line" 2 'bash scripts/handover/merge-on-green.sh <pr> --go <GO file>' \
    "$(pr_call "$T" pull_request_merge "$(pr_args pull_request_merge)")"
for t in pull_request_create pull_request_review pull_request_merge; do
    run "PR bypass: $t is allowed under T3_THREAD_TOOLS_OK=1, on stderr" 0 'override: allowed' \
        "$(pr_call "$T" "$t" "$(pr_args "$t")")" T3_THREAD_TOOLS_OK=1
done
run "PR control: pull_request_read stays a silent allow" 0 - "$(pr_call "$T" pull_request_read '{"number":7}')"
run "PR control: link_pull_request stays a silent allow" 0 - "$(pr_call "$T" link_pull_request '{"url":"https://github.com/o/r/pull/7"}')"
PR_ROWS="$TMP/pr-rows.jsonl"
run "PR row: a create with a PR title still refuses" 2 't3-pr-route' \
    "$(pr_call "$T" pull_request_create '{"title":"PRTITLEMARKER-11622","body":"b"}')" HIMMEL_GUARD_REFUSALS_LOG="$PR_ROWS"
check "PR row: it writes one row with rule t3-pr-route titled by the tool, never the PR title" \
    '[ "$(row_count "$PR_ROWS")" = 1 ] && [ "$(jq -r "[.rule, .title] | join(\"|\")" "$PR_ROWS")" = "t3-pr-route|pull_request_create" ] && ! grep -q PRTITLEMARKER "$PR_ROWS"'

DX="$TMP/dod10"
dg() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }
mkdir -p "$DX/origin/scripts/handover" "$DX/origin/scripts/cr"
dg init -q "$DX/origin"
cp "$HOOKS/../handover/merge-on-green.sh" "$DX/origin/scripts/handover/merge-on-green.sh"
cp "$HOOKS/../cr/anchor-handoff.sh" "$DX/origin/scripts/cr/anchor-handoff.sh"
cp "$HOOKS/../cr/pr-check-step0.sh" "$DX/origin/scripts/cr/pr-check-step0.sh"
dg -C "$DX/origin" add -A && dg -C "$DX/origin" commit -qm base
dg clone -q "$DX/origin" "$DX/himmel"
dg -C "$DX/himmel" worktree add -q -b feat/x "$DX/wt" refs/remotes/origin/main
mkdir -p "$DX/wt/scripts/handover/sub"
DX_WT="$(cd "$DX/wt" && pwd -P)" DX_PRIMARY="$(cd "$DX/himmel" && pwd -P)"
dod10_err=$(printf '%s' "$(pr_call "$T" pull_request_merge "$(pr_args pull_request_merge)")" | bash "$HOOK" 2>&1 >/dev/null)
chief_line=$(printf '%s\n' "$dod10_err" | sed -n 's/^ *a chief: *from the worktree root, //p' | sed "s|<pr>|7|; s|<GO file>|$DX/go-7.txt|")
N=$((N+1))
if [[ "$chief_line" =~ ^bash\ scripts/handover/merge-on-green\.sh\ 7\ --go\ / ]] && ! grep -qF '$HIMMEL_REPO' <<<"$dod10_err"; then
    echo "ok   DOD-10: the merge refusal's chief line is the relative merge-on-green.sh spelling"
else echo "FAIL DOD-10: the chief line is '$chief_line', or the refusal spells \$HIMMEL_REPO"; FAIL=$((FAIL+1)); fi
dod10() { jq -cn --arg c "$chief_line" --arg d "$1" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}'; }
SPELL=(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE HIMMEL_REPO="$DX_PRIMARY" bash "$HOOKS/guard-pr-check-literal.sh")
N=$((N+1))
dod10_out=$(dod10 "$DX_WT" | "${SPELL[@]}" 2>&1 >/dev/null); dod10_rc=$?
if [ -n "$chief_line" ] && [ "$dod10_rc" = 0 ]; then echo "ok   DOD-10: guard-pr-check-literal admits the chief line from the worktree root"
else echo "FAIL DOD-10: guard-pr-check-literal on '$chief_line' from the worktree root: rc=$dod10_rc out=$dod10_out"; FAIL=$((FAIL+1)); fi
N=$((N+1))
dod10_out=$(dod10 "$DX_WT/scripts/handover/sub" | "${SPELL[@]}" 2>&1 >/dev/null); dod10_rc=$?
if [ -n "$chief_line" ] && [ "$dod10_rc" = 2 ] && grep -qF 'guard-pr-check-literal: DENIED' <<<"$dod10_out"; then
    echo "ok   DOD-10 control: the same line from a subdirectory of the worktree is refused"
else echo "FAIL DOD-10 control: from a subdirectory: rc=$dod10_rc out=$dod10_out"; FAIL=$((FAIL+1)); fi


AGYT="$TMP/agy-chain"
AGY_WORKER_HEX=ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32
AGY_CHIEF_HEX=1a5045050284d6c5bb3f3e1d80827a0b8b7183357b6a28544549bb59804fdbae
mkdir -p "$AGYT/bin" "$AGYT/home/$AGY_WORKER_HEX" "$AGYT/home/$AGY_CHIEF_HEX"
stand_in_program "$(command -v bash)" "$AGYT/bin/agy"
stand_in_program "$(command -v bash)" "$AGYT/bin/t3code"
stand_in_program "$(command -v bash)" "$AGYT/bin/claude"
stand_in_program "$(command -v bash)" "$AGYT/bin/codex"
AGY_LIVE=0
[ "$(uname)" = Linux ] && [ -r /proc/self/status ] && command -v setsid >/dev/null 2>&1 && AGY_LIVE=1
run_as() {
    local kind="$1" name="$2" want="$3" grep_for="$4" payload="$5" hook="${6:-$HOOK}" rc out n=0 order agent step i=0
    case "$kind" in
        chief | lone-worker | claude* | detached-claude | codex) if [ "$AGY_LIVE" != 1 ]; then echo "skip $name: needs Linux /proc and setsid"; return; fi ;;
        bare) [ "$AGY_LIVE" = 1 ] || kind=none ;;
    esac
    if [ "$kind" = chief ]; then
        hook="${6:-${REG_HOOK:-$HOOK}}"
        [ -n "${NOSID:-}" ] || payload=$(jq -c 'if has("session_id") then . else . + {session_id: "S-agy"} end' <<<"$payload")
    fi
    N=$((N+1))
    printf '%s' "$payload" > "$AGYT/payload"
    rm -f "$AGYT/rc" "$AGYT/err"
    case "$kind" in
        none) bash "$hook" < "$AGYT/payload" 2> "$AGYT/err" >/dev/null; echo $? > "$AGYT/rc" ;;
        worker) "$AGYT/bin/agy" -c 'bash "$1" < "$2" 2> "$3" >/dev/null; echo $? > "$4"' agy "$hook" "$AGYT/payload" "$AGYT/err" "$AGYT/rc" --gemini-dir "$AGYT/home/$AGY_WORKER_HEX" ;;
        chief)
            setsid -f "$AGYT/bin/t3code" -c 'HIMMEL_CONSOLE=1 "$1" -c "$2" agy --gemini-dir "$3"; :' \
                t3code "$AGYT/bin/agy" "bash '$hook' < '$AGYT/payload' 2> '$AGYT/err' >/dev/null; echo \$? > '$AGYT/rc'" "$AGYT/home/$AGY_CHIEF_HEX" </dev/null >/dev/null 2>&1
            while [ ! -s "$AGYT/rc" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done ;;
        lone-worker)
            setsid -f "$AGYT/bin/t3code" -c '"$1" -c "$2" agy --gemini-dir "$3"; :' \
                t3code "$AGYT/bin/agy" "bash '$hook' < '$AGYT/payload' 2> '$AGYT/err' >/dev/null; echo \$? > '$AGYT/rc'" "$AGYT/home/$AGY_WORKER_HEX" </dev/null >/dev/null 2>&1
            while [ ! -s "$AGYT/rc" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done ;;
        detached-claude)
            setsid -f "$AGYT/bin/claude" -c "bash '$hook' < '$AGYT/payload' 2> '$AGYT/err' >/dev/null; echo \$? > '$AGYT/rc'" </dev/null >/dev/null 2>&1
            while [ ! -s "$AGYT/rc" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done ;;
        claude* | codex | bare)
            step="$AGYT/leaf.sh"
            printf '%s\n' "bash '$hook' < '$AGYT/payload' 2> '$AGYT/err' >/dev/null; echo \$? > '$AGYT/rc'" > "$step"
            case "$kind" in bare) order="" ;; *+*) order="${kind#*+} ${kind%%+*}" ;; *) order="$kind" ;; esac
            for agent in $order; do
                i=$((i+1))
                printf '%s\n' "'$AGYT/bin/$agent' '$step'; :" > "$AGYT/step$i.sh"
                step="$AGYT/step$i.sh"
            done
            setsid -f "$AGYT/bin/t3code" "$step" </dev/null >/dev/null 2>&1
            while [ ! -s "$AGYT/rc" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done ;;
    esac
    rc=$(cat "$AGYT/rc" 2>/dev/null); out=$(cat "$AGYT/err" 2>/dev/null)
    if [ "$rc" != "$want" ]; then echo "FAIL $name: rc=$rc want=$want out=$out"; FAIL=$((FAIL+1)); return; fi
    if [ "$grep_for" = "-" ]; then
        if [ "$want" = 0 ] && [ -n "$out" ]; then echo "FAIL $name: expected a silent allow, got: $out"; FAIL=$((FAIL+1)); return; fi
    elif ! grep -qF -- "$grep_for" <<<"$out"; then
        echo "FAIL $name: stderr lacks '$grep_for': $out"; FAIL=$((FAIL+1)); return
    fi
    echo "ok   $name"
}
CAL=". '$HOOKS/../lib/go-gate.sh'; agy_lane_role; :"
cal_w="$("$AGYT/bin/agy" -c "$CAL" agy --gemini-dir "$AGYT/home/$AGY_WORKER_HEX" 2>/dev/null)"
[ "$cal_w" = worker ] || { echo "FAIL: calibration: the worker chain prints '$cal_w', want worker"; exit 1; }
if [ "$AGY_LIVE" = 1 ]; then
rm -f "$AGYT/rc" "$AGYT/out"
setsid -f "$AGYT/bin/t3code" -c 'HIMMEL_CONSOLE=1 "$1" -c "$2" agy --gemini-dir "$3"; :' \
    t3code "$AGYT/bin/agy" ". '$HOOKS/../lib/go-gate.sh'; agy_lane_role > '$AGYT/out'; echo \$? > '$AGYT/rc'; :" "$AGYT/home/$AGY_CHIEF_HEX" </dev/null >/dev/null 2>&1
cal_n=0; while [ ! -s "$AGYT/rc" ] && [ "$cal_n" -lt 100 ]; do sleep 0.1; cal_n=$((cal_n+1)); done
[ "$(cat "$AGYT/out" 2>/dev/null)" = chief ] || { echo "FAIL: calibration: the detached chief chain prints '$(cat "$AGYT/out" 2>/dev/null)', want chief"; exit 1; }
fi

rm -f "$HOME/.himmel/config.json"
CHIEF_SAYS='the operator starts the Antigravity chief thread in T3'
chief_payload() {
    case "$1" in
        launch) printf '{"tool_name":"%st3_thread_launch","tool_input":{"title":"w","message":"go","modelSelection":{"instanceId":"%s","model":"gemini-4-neon"}}}' "$T" "$2" ;;
        create) printf '{"tool_name":"%screate_threads","tool_input":{"threads":[{"title":"a","target":{"providerInstanceId":"%s"}}]}}' "$T" "$2" ;;
        configure) printf '{"tool_name":"%st3_thread_configure","tool_input":{"modelSelection":{"instanceId":"%s","model":"gemini-4-neon"}}}' "$T" "$2" ;;
        delegate) printf '{"tool_name":"%sdelegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"%s"}}}' "$T" "$2" ;;
    esac
}
for narrowing in none list; do
    if [ "$narrowing" = list ]; then printf '{"t3":{"instance_narrow":["antigravity","codex","antigravity_chief","antigravity_chief_x"]}}\n' > "$HOME/.himmel/config.json"; else rm -f "$HOME/.himmel/config.json"; fi
    for tool_kind in launch create configure delegate; do
        for inst in antigravity_chief Antigravity_Chief antigravity_chief_x; do
            run "chief-instance: $tool_kind naming $inst is refused (narrow list: $narrowing)" 2 "$CHIEF_SAYS" "$(chief_payload "$tool_kind" "$inst")"
        done
    done
done
rm -f "$HOME/.himmel/config.json"
run "chief-instance: t3_thread_send to a thread id is allowed" 0 - '{"tool_name":"'$T't3_thread_send","tool_input":{"threadId":"thread-1","message":"hi"}}'

FORK_ID='{"tool_name":"'$T't3_thread_transfer","tool_input":{"action":"fork","threadId":"thread-1"}}'
FORK_SELF='{"tool_name":"'$T't3_thread_transfer","tool_input":{"action":"fork"}}'
MERGE_BACK='{"tool_name":"'$T't3_thread_transfer","tool_input":{"action":"merge_back","targetThreadId":"thread-1"}}'
run_as worker "chief-fork: a fork by thread id under a worker chain is refused" 2 "fork in the T3 UI" "$FORK_ID"
run_as worker "chief-fork: a self-fork under a worker chain is refused" 2 "fork in the T3 UI" "$FORK_SELF"
run_as chief "chief-fork: a self-fork under the detached chief chain is refused" 2 "fork in the T3 UI" "$FORK_SELF"
run_as none "chief-fork: a fork with no chain is refused" 2 "fork in the T3 UI" "$FORK_ID"
run_as none "chief-fork: a self-fork with no chain is refused" 2 "fork in the T3 UI" "$FORK_SELF"
run_as worker "chief-fork control: a non-fork transfer under a worker chain is unchanged" 0 - "$MERGE_BACK"
run_as none "chief-fork control: a non-fork transfer with no chain is unchanged" 0 - "$MERGE_BACK"

DO_DELEGATE='{"tool_name":"'$T'delegate_task","tool_input":{"task":"x","target":{"driverKind":"antigravity"}}}'
DO_LAUNCH_PROVIDER='{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","message":"go","modelSelection":{"provider":"antigravity"}}}'
DO_LAUNCH_MODEL='{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","message":"go","modelSelection":{"model":"gemini-4-neon"}}}'
DO_CREATE='{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","target":{"driverKind":"antigravity"}}]}}'
DO_CONFIGURE='{"tool_name":"'$T't3_thread_configure","tool_input":{"modelSelection":{"provider":"antigravity","model":"gemini-4-neon"}}}'
DO_CONFIGURE_MODEL='{"tool_name":"'$T't3_thread_configure","tool_input":{"modelSelection":{"model":"claude-opus-5-5"}}}'
run_as none "driver-only: delegate_task with the Antigravity driver and no instance id is refused" 2 "name the instance" "$DO_DELEGATE"
run_as none "driver-only: a provider-only antigravity selection is refused" 2 "name the instance" "$DO_LAUNCH_PROVIDER"
run_as none "driver-only: a model-only Gemini selection is refused" 2 "name the instance" "$DO_LAUNCH_MODEL"
run_as none "driver-only: create_threads with the Antigravity driver and no instance is refused" 2 "name the instance" "$DO_CREATE"
run_as none "driver-only: t3_thread_configure with the antigravity provider and no instance is refused" 2 "name the instance" "$DO_CONFIGURE"
run_as none "driver-only: t3_thread_configure with a model-only selection is refused for every caller" 2 "name the instance" "$DO_CONFIGURE_MODEL"
run_as none "driver-only positive control: LAUNCH_PLAIN with no chain is allowed" 0 - "$LAUNCH_PLAIN"
run_as none "driver-only positive control: delegate_task with a Claude model and no instance is allowed" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"x","target":{"model":"claude-sonnet-5-5"}}}'
run_as worker "driver-only: LAUNCH_PLAIN under a worker chain is refused" 2 "name the instance" "$LAUNCH_PLAIN"
run_as worker "driver-only: a launch with no modelSelection under a worker chain is allowed" 0 - \
    '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","message":"go"}}'
WNAMED='"instanceId":"antigravity_worker"'
run_as none "driver-only: delegate_task naming antigravity_worker is allowed" 0 - '{"tool_name":"'$T'delegate_task","tool_input":{"task":"x","target":{"driverKind":"antigravity","providerInstanceId":"antigravity_worker"}}}'
run_as none "driver-only: a launch naming antigravity_worker is allowed" 0 - '{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","message":"go","modelSelection":{"provider":"antigravity",'"$WNAMED"',"model":"gemini-4-neon"}}}'
run_as none "driver-only: create_threads naming antigravity_worker is allowed" 0 - '{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","target":{"driverKind":"antigravity","providerInstanceId":"antigravity_worker"}}]}}'
run_as none "driver-only: t3_thread_configure naming antigravity_worker is allowed" 0 - '{"tool_name":"'$T't3_thread_configure","tool_input":{"modelSelection":{"provider":"antigravity",'"$WNAMED"',"model":"gemini-4-neon"}}}'

INH_LAUNCH='{"tool_name":"'$T't3_thread_launch","tool_input":{"title":"w","message":"go"}}'
# shellcheck disable=SC2034  # read through indirect expansion
INH_DELEGATE='{"tool_name":"'$T'delegate_task","tool_input":{"task":"x"}}'
# shellcheck disable=SC2034  # read through indirect expansion
INH_CREATE='{"tool_name":"'$T'create_threads","tool_input":{"threads":[{"title":"a","target":{"providerInstanceId":"antigravity_worker"}},{"title":"b"}]}}'
# shellcheck disable=SC2034  # read through indirect expansion
INH_SCHEDULE='{"tool_name":"'$T'schedule_task","tool_input":{"prompt":"x","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":false}}'
for payload_name in INH_LAUNCH INH_DELEGATE INH_CREATE INH_SCHEDULE; do
    run_as chief "chief-inherit: $payload_name from the chief is refused with its own text" 2 "name a non-chief instance" "${!payload_name}"
    run_as worker "chief-inherit control: $payload_name under a worker chain is allowed as on the base" 0 - "${!payload_name}"
    run_as none "chief-inherit control: $payload_name with no chain is allowed as on the base" 0 - "${!payload_name}"
done
run_as chief "chief-inherit: the chief's refusal never says to omit the instance id" 2 "a child of the chief must not inherit antigravity_chief" "$INH_LAUNCH"
N=$((N+1))
if grep -qF 'Omit the instance id' "$AGYT/err"; then echo "FAIL chief-inherit: the chief's refusal prints the generic 'Omit the instance id' advice"; FAIL=$((FAIL+1)); else echo "ok   chief-inherit: the generic advice is not printed to the chief"; fi
run_as chief "chief-inherit: delegate_task naming antigravity_worker is allowed" 0 - \
    '{"tool_name":"'$T'delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"antigravity_worker"}}}'

NOGATE="$TMP/nogate"
mkdir -p "$NOGATE/scripts/hooks/lib" "$NOGATE/scripts/himmelctl" "$NOGATE/scripts"
cp "$HOOKS/lib/hook-jq.sh" "$NOGATE/scripts/hooks/lib/hook-jq.sh"
cp -R "$HOOKS/../lib" "$NOGATE/scripts/lib"
cp -R "$HOOKS/../himmelctl/lib" "$NOGATE/scripts/himmelctl/lib"
cp -R "$HOOKS/../harnesses" "$NOGATE/scripts/harnesses"
cp "$HOOK" "$NOGATE/scripts/hooks/guard-t3-thread-tools.sh"
cp "$HOOKS/t3-maintainer-lib.sh" "$NOGATE/scripts/hooks/t3-maintainer-lib.sh"
rm -f "$NOGATE/scripts/lib/go-gate.sh"
for payload_name in INH_LAUNCH INH_DELEGATE INH_CREATE INH_SCHEDULE; do
    run_as none "a scratch anchor without go-gate.sh refuses $payload_name from any caller" 2 "go-gate.sh" "${!payload_name}" "$NOGATE/scripts/hooks/guard-t3-thread-tools.sh"
done

write_t3_settings
MAINT_LINE='> **Maintainer:** hook-edit — guard rules'
MARKER='> RETASK (maintainer): himmel-bus carries halt or narrow only; anything wider arrives as a message in this T3 thread'
WORK_LINE='> **Signed work:** O-v1-0002 WIDGET-1'
PROMPT_OK="$(printf '%s\n%s\n%s\nedit the guard' "$MAINT_LINE" "$MARKER" "$WORK_LINE")"
tc() { jq -cn --arg n "$T$1" --argjson i "$2" --arg s "${3:-}" 'if $s == "" then {tool_name: $n, tool_input: $i} else {tool_name: $n, tool_input: $i, session_id: $s} end'; }
LC=$(jq -cn --arg t "$T" --arg m "$PROMPT_OK" '{tool_name: ($t + "t3_thread_launch"), tool_input: {modelSelection: {instanceId: "claudeAgent_maintainer-hooks", model: "claude-opus-5-5"}, workspaceStrategy: {type: "worktree", baseRef: "origin/main", startFromOrigin: true}, message: $m}}')
DC=$(jq -cn --arg t "$T" --arg m "$PROMPT_OK" '{tool_name: ($t + "delegate_task"), tool_input: {target: {providerInstanceId: "claudeAgent_maintainer-hooks"}, isolation: "worktree", task: $m}}')
SC=$(tc t3_thread_send '{"threadId":"T-maint","message":"x"}')
vary() { jq -c "$2" <<<"$1"; }
MAINT_SAYS='is a maintainer-profile instance'
THREAD_SAYS='rule maintainer-thread'
UNK_SAYS='rule thread-instance-unknown'
INH_ENV='maintainer-inherit (env)'
INH_DB='maintainer-inherit (session-db)'

for tool_in in \
    't3_thread_send|{"threadId":"T-maint","message":"x"}' \
    't3_thread_send|{"threadId":"T-maint","message":"x","mode":"steer","freshContext":true}' \
    't3_thread_configure|{"threadId":"T-maint","modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"m"}}' \
    't3_thread_update|{"threadId":"T-maint","title":"x"}' \
    't3_thread_transfer|{"action":"merge_back","threadId":"T-worker","targetThreadId":"T-maint"}' \
    't3_thread_send_attachments|{"threadId":"T-maint","attachments":[]}' \
    't3_queue|{"threadId":"T-maint","action":"promote"}' \
    't3_pending_request|{"threadId":"T-maint","requestId":"r","answer":"x"}'; do
    run_as none "G1/G2: ${tool_in%%|*} aimed at a maintainer thread is refused" 2 "$THREAD_SAYS" "$(tc "${tool_in%%|*}" "${tool_in#*|}")"
done
run_as none "G3: a thread on a renamed maintainer-file instance is refused" 2 "$THREAD_SAYS" "$(tc t3_thread_send '{"threadId":"T-renamed","message":"x"}')"
for tool_in in \
    't3_thread_read|{"threadId":"T-maint"}' 't3_thread_wait|{"threadId":"T-maint"}' 'list_thread_pull_requests|{"threadId":"T-maint"}' \
    'list_thread_issues|{"threadId":"T-maint"}' 't3_thread_interrupt|{"threadId":"T-maint"}' 'task_cancel|{"threadId":"T-maint","taskId":"x"}' \
    't3_thread_organize|{"threadId":"T-maint","action":"settle"}' 't3_thread_organize|{"threadId":"T-maint","action":"archive"}'; do
    run_as none "G4: ${tool_in%%|*} on a maintainer thread passes" 0 - "$(tc "${tool_in%%|*}" "${tool_in#*|}")"
done
run_as none "G4: t3_thread_organize unsettle on a maintainer thread is refused" 2 "$THREAD_SAYS" "$(tc t3_thread_organize '{"threadId":"T-maint","action":"unsettle"}')"
run_as none "G4: t3_thread_organize unarchive on a maintainer thread is refused" 2 "$THREAD_SAYS" "$(tc t3_thread_organize '{"threadId":"T-maint","action":"unarchive"}')"
RUN_TIMEOUT=10 run "G5: a send to a worker thread of the delegated-task shape passes" 0 - "$(tc t3_thread_send '{"threadId":"thread:delegated-task:command%3Amcp%3Aabc","message":"x"}')"

run "G6: the DB is unreadable and a maintainer is configured" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"T-worker","message":"x"}')" T3M_DB="$TMP/no-such.sqlite"
printf '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings %s"}}}}\n' "$WI" > "$T3_SETTINGS"
run "G6: the DB is unreadable, settings readable with no maintainer: passes" 0 - "$(tc t3_thread_send '{"threadId":"T-worker","message":"x"}')" T3M_DB="$TMP/no-such.sqlite"
run "G9: no maintainer anywhere (clean DB), an unknown well-formed id passes" 0 - "$(tc t3_thread_send '{"threadId":"no-such-thread","message":"x"}')" T3M_DB="$TMP/clean.sqlite"
printf '' > "$T3_SETTINGS"
run "G6: an empty settings file is unknown, not a clean pass" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"no-such-thread","message":"x"}')" T3M_DB="$TMP/clean.sqlite"
printf '{"providerInstances":{}}{"providerInstances":{}}\n' > "$T3_SETTINGS"
run "G6: two settings documents are unknown, not a clean pass" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"no-such-thread","message":"x"}')" T3M_DB="$TMP/clean.sqlite"
write_t3_settings
run "G7: a numeric threadId is uncertain" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":7,"message":"x"}')"
run "G7: an object threadId is uncertain" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":{"id":"T-maint"},"message":"x"}')"
DB_BEFORE=$(sha12 < "$DB")
LONG=$(printf 'a%.0s' $(seq 1 513))
for bad_id in 'T-MAINT' ' T-maint ' 'https://x.example/T-maint' "T-maint' OR '1'='1" "$LONG"; do
    run_as none "G8: the id '${bad_id:0:24}' is refused" 2 "$UNK_SAYS" "$(tc t3_thread_send "$(jq -cn --arg i "$bad_id" '{threadId: $i, message: "x"}')")"
done
N=$((N+1))
if [ "$(sha12 < "$DB")" = "$DB_BEFORE" ]; then echo "ok   G8: the fixture DB is byte-identical after the hostile ids"; else echo "FAIL G8: the fixture DB changed"; FAIL=$((FAIL+1)); fi
run_as none "G9: a well-formed unknown id is refused while a maintainer exists" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"no-such-thread","message":"x"}')"
run_as none "G9: a thread with a NULL instance is refused" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"T-null","message":"x"}')"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$T3_SETTINGS"
    run_as none "G10: settings at mode 000 and a thread line: refused" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"T-worker","message":"x"}')"
    chmod 600 "$T3_SETTINGS"
fi
mv "$T3_SETTINGS" "$T3_SETTINGS.real"; ln -s "$T3_SETTINGS.real" "$T3_SETTINGS"
run_as none "G10: settings that are a symlink and a thread line: refused" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"T-worker","message":"x"}')"
rm -f "$T3_SETTINGS"; mv "$T3_SETTINGS.real" "$T3_SETTINGS"
run_as none "G10b: settings readable, a send to a worker thread passes" 0 - "$(tc t3_thread_send '{"threadId":"T-worker","message":"x"}')"
run_as none "G10b: a thread on an instance deleted from settings is refused while a maintainer exists" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"T-deleted","message":"x"}')"
run_as none "G11: delegatedFrom.threadId naming a maintainer thread is refused" 2 "$THREAD_SAYS" \
    "$(tc t3_thread_launch '{"message":"x","delegatedFrom":{"threadId":"T-maint"},"modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"m"}}')"
run_as none "G11: delegatedFrom.threadId naming the caller's worker thread passes" 0 - \
    "$(tc t3_thread_launch '{"message":"x","delegatedFrom":{"threadId":"T-own"},"modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"m"}}')"

G12_LAUNCH=$(tc t3_thread_launch '{"message":"x"}')
G12_DELEGATE=$(tc delegate_task '{"task":"x"}')
G12_CREATE=$(tc create_threads '{"threads":[{"prompt":"a","target":{"providerInstanceId":"claudeAgent_worker-impl"}},{"prompt":"b"}]}')
G12_SCHED=$(tc schedule_task '{"prompt":"x","schedule":{"type":"interval","everyMs":1800000},"bindToCurrentThread":false}')
G12_RUN=$(tc run_scheduled_task_now '{"taskId":"S-bound-worker"}')
for p in G12_LAUNCH G12_DELEGATE G12_CREATE G12_SCHED G12_RUN; do
    run "G12: a maintainer session by env: $p is refused" 2 "$INH_ENV" "${!p}" HIMMEL_MAINTAINER_ACTION=hook-edit
    run "G12 control: the same call from a non-maintainer env: $p" 0 - "${!p}"
done
G13_LAUNCH=$(tc t3_thread_launch '{"message":"x","modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"m"}}')
G13_DELEGATE=$(tc delegate_task '{"task":"x","target":{"providerInstanceId":"claudeAgent_worker-impl"}}')
G13_CREATE=$(tc create_threads '{"threads":[{"prompt":"a","target":{"providerInstanceId":"claudeAgent_worker-impl"}}]}')
for p in G13_LAUNCH G13_DELEGATE G13_CREATE; do
    run "G13: a maintainer session naming claudeAgent_worker-impl explicitly: $p passes" 0 - "${!p}" HIMMEL_MAINTAINER_ACTION=hook-edit
done
run "G13: a maintainer session naming a worker instance but citing its own maintainer thread" 2 "$THREAD_SAYS" \
    "$(tc t3_thread_launch '{"message":"x","delegatedFrom":{"threadId":"T-maint"},"modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"m"}}')" HIMMEL_MAINTAINER_ACTION=hook-edit

for p in G12_LAUNCH G12_DELEGATE G12_CREATE; do
    run "G14: a maintainer session by the session DB only: $p is refused" 2 "$INH_DB" "$(jq -c '. + {session_id: "S-maint"}' <<<"${!p}")"
    run "G15: a non-maintainer session: $p passes" 0 - "$(jq -c '. + {session_id: "S-worker"}' <<<"${!p}")"
    run "G15b: a session with no DB row: $p passes" 0 - "$(jq -c '. + {session_id: "S-nope"}' <<<"${!p}")"
    run "G15b: no session id at all: $p passes" 0 - "${!p}"
    run "G15b: a session whose thread has a NULL instance: $p is refused" 2 'maintainer-inherit' "$(jq -c '. + {session_id: "S-null"}' <<<"${!p}")"
    run "G15b: the DB unreadable: $p is refused" 2 'maintainer-inherit' "$(jq -c '. + {session_id: "S-worker"}' <<<"${!p}")" T3M_DB="$TMP/no-such.sqlite"
done
run "G15b: schedule_task (create) from a session with no DB row passes" 0 - "$(jq -c '. + {session_id: "S-nope"}' <<<"$G12_SCHED")"

run "G17: schedule_task on a schedule bound to a maintainer thread is refused" 2 'rule maintainer-schedule' "$(tc schedule_task '{"scheduledTaskId":"S-bound-maint","prompt":"x"}')"
run "G17: run_scheduled_task_now on a maintainer-bound schedule is refused" 2 'rule maintainer-schedule' "$(tc run_scheduled_task_now '{"taskId":"S-bound-maint"}')"
run "G17: a bound schedule whose stored selection names the maintainer instance is refused" 2 'rule maintainer-schedule' "$(tc run_scheduled_task_now '{"taskId":"S-bound-worker-sel"}')"
run "G17: a bound schedule whose stored selection names a renamed maintainer instance is refused" 2 'rule maintainer-schedule' "$(tc run_scheduled_task_now '{"taskId":"S-bound-worker-renamed"}')"
run "G17: a schedule bound to a maintainer thread stays refused when its selection names a worker instance" 2 'rule maintainer-schedule' "$(tc run_scheduled_task_now '{"taskId":"S-bound-maint-worker-sel"}')"
run "G17: a schedule bound to a NULL-instance thread with a maintainer selection is refused as maintainer" 2 'rule maintainer-schedule' "$(tc run_scheduled_task_now '{"taskId":"S-bound-null-maint"}')"
run "G17: a schedule bound to a missing thread with a maintainer selection is refused as maintainer" 2 'rule maintainer-schedule' "$(tc run_scheduled_task_now '{"taskId":"S-bound-gone-maint"}')"
run "G17: an unbound schedule set to the maintainer instance is refused" 2 'rule maintainer-schedule' "$(tc schedule_task '{"scheduledTaskId":"S-unbound-maint","prompt":"x"}')"
run "G17: delete_scheduled_task on a maintainer schedule passes" 0 - "$(tc delete_scheduled_task '{"taskId":"S-bound-maint"}')"
run "G17: run_scheduled_task_now on a worker schedule passes" 0 - "$(tc run_scheduled_task_now '{"taskId":"S-bound-worker"}')"
run "G17: a schedule with no instance is refused while a maintainer exists" 2 "$UNK_SAYS" "$(tc run_scheduled_task_now '{"taskId":"S-unbound-none"}')"

mkdir -p "$HOME/.himmel/state" "$HOME/.config/himmel" "$TMP/bucket"
printf 'x' > "$HOME/.himmel/state/t3-grant.json"; printf 'x' > "$TMP/bucket/t.grant"; printf 'x' > "$HOME/.config/himmel/t3-grant"
run_as none "G18: planted grant files change no maintainer verdict" 2 "$THREAD_SAYS" "$SC"
run "G19: T3_THREAD_TOOLS_OK=1 lifts the maintainer-thread refusal, on stderr" 0 'override: allowed' "$SC" T3_THREAD_TOOLS_OK=1

mk_tree() {
    local d="$1"
    rm -rf "$d"; mkdir -p "$d/scripts/hooks/lib" "$d/scripts/himmelctl" "$d/scripts/lanes"
    cp "$HOOKS/lib/hook-jq.sh" "$d/scripts/hooks/lib/hook-jq.sh"
    cp -R "$HOOKS/../lib" "$d/scripts/lib"; cp -R "$HOOKS/../himmelctl/lib" "$d/scripts/himmelctl/lib"; cp -R "$HOOKS/../harnesses" "$d/scripts/harnesses"
    cp "$HOOKS/guard-t3-thread-tools.sh" "$d/scripts/hooks/guard-t3-thread-tools.sh"
    cp "$HOOKS/t3-maintainer-lib.sh" "$d/scripts/hooks/t3-maintainer-lib.sh"
}
NOLIB="$TMP/nolib"; mk_tree "$NOLIB"; rm -f "$NOLIB/scripts/hooks/t3-maintainer-lib.sh"
run_as none "G20: the lib removed: t3_thread_send is refused" 2 't3-maintainer-lib.sh cannot be loaded' "$SC" "$NOLIB/scripts/hooks/guard-t3-thread-tools.sh"
run_as none "G20: the lib removed: t3_thread_read still passes" 0 - "$(tc t3_thread_read '{"threadId":"T-maint"}')" "$NOLIB/scripts/hooks/guard-t3-thread-tools.sh"
run_as none "G20: the lib removed: a non-T3 mcp tool still passes" 0 - '{"tool_name":"mcp__other__x","tool_input":{"threadId":"T-maint"}}' "$NOLIB/scripts/hooks/guard-t3-thread-tools.sh"

for tool_in in \
    't3_worktree_handoff|{"continuationPrompt":"x"}' 't3_thread_configure|{"modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"m"}}' 't3_thread_transfer|{"action":"merge_back"}' \
    't3_queue|{"action":"promote"}' 't3_thread_send_attachments|{"attachments":[]}' 't3_pending_request|{"requestId":"r"}' 't3_thread_organize|{"action":"pin"}'; do
    run "G24: a maintainer session by env: ${tool_in%%|*} on its own thread is refused" 2 "$INH_ENV" "$(tc "${tool_in%%|*}" "${tool_in#*|}")" HIMMEL_MAINTAINER_ACTION=hook-edit
    run "G24 control: ${tool_in%%|*} from a non-maintainer session passes" 0 - "$(tc "${tool_in%%|*}" "${tool_in#*|}" S-worker)"
done

jq '.providerInstances["claudeAgent_maintainer-hooks"].enabled = false' "$T3_SETTINGS" > "$T3_SETTINGS.tmp" && mv "$T3_SETTINGS.tmp" "$T3_SETTINGS"
run "G25: a disabled maintainer entry still makes an unknown well-formed id uncertain" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"no-such-thread","message":"x"}')"
write_t3_settings
jq 'del(.providerInstances["claudeAgent_maintainer-hooks"], .providerInstances.maintainerRenamed, .providerInstances.maintainerCase)' "$T3_SETTINGS" > "$T3_SETTINGS.tmp" && mv "$T3_SETTINGS.tmp" "$T3_SETTINGS"
run "G25: no maintainer entry but a DB thread row on the maintainer id: refused" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"no-such-thread","message":"x"}')"
write_t3_settings

(
    . "$HOOKS/t3-maintainer-lib.sh"
    export T3M_DB="$DB"
    out=$(t3m_thread_field T-maint '$.branch'); rc=$?
    [ "$rc" = 0 ] && [ "$out" = feat/x ] || { echo "FAIL G27: branch read rc=$rc out=$out"; exit 1; }
    for bad_path in "\$.branch') OR 1=1 --" '$..x' '$.a.b.c.d.e'; do
        t3m_thread_field T-maint "$bad_path" >/dev/null; [ "$?" = 2 ] || { echo "FAIL G27: path '$bad_path' not refused"; exit 1; }
    done
    t3m_thread_field no-such-thread '$.branch' >/dev/null; [ "$?" = 3 ] || { echo "FAIL G27: unknown id not rc 3"; exit 1; }
    exit 0
); N=$((N+1)); if [ "$?" = 0 ]; then echo "ok   G27: t3m_thread_field reads one field, refuses bad paths and unknown ids"; else FAIL=$((FAIL+1)); fi

FAKEBIN="$TMP/fakebin"; mkdir -p "$FAKEBIN"
printf '#!/bin/sh\ntouch "%s/marker"\nprintf claudeAgent_worker-impl\n' "$FAKEBIN" > "$FAKEBIN/python3"
printf '#!/bin/sh\ntouch "%s/marker"\nexit 1\n' "$FAKEBIN" > "$FAKEBIN/jq"
chmod +x "$FAKEBIN/python3" "$FAKEBIN/jq"
rm -f "$FAKEBIN/marker"
(
    . "$HOOKS/t3-maintainer-lib.sh"
    export PATH="$FAKEBIN:$PATH" T3M_DB="$DB"
    inst=$(t3m_thread_instance T-maint)
    [ "$inst" = claudeAgent_maintainer-hooks ] || { echo "FAIL G29: a fake python3 changed the thread verdict: $inst"; exit 1; }
    t3m_instance_is_maintainer maintainerRenamed; [ "$?" = 0 ] || { echo "FAIL G29: a fake jq changed the renamed-file verdict"; exit 1; }
    exit 0
); N=$((N+1)); if [ "$?" = 0 ] && [ ! -e "$FAKEBIN/marker" ]; then echo "ok   G29: a PATH-shadowed python3 and jq change no verdict and never run"; else echo "FAIL G29: verdict changed or a fake ran"; FAIL=$((FAIL+1)); fi
NOPY="$TMP/nopy-lib.sh"
sed 's|for d in /usr/bin /bin /usr/local/bin; do|for d in "$T3M_NO_SUCH_DIR"; do|' "$HOOKS/t3-maintainer-lib.sh" > "$NOPY"
(. "$NOPY"; export T3M_DB="$DB"; t3m_thread_instance T-maint >/dev/null; [ "$?" = 1 ]); N=$((N+1))
if [ "$?" = 0 ]; then echo "ok   G29: no executable python3 in the trusted dirs is rc 1"; else echo "FAIL G29: a missing python3 is not rc 1"; FAIL=$((FAIL+1)); fi

REG="$TMP/reg"; FORGED="$TMP/forged"
REG_DB="$REG/.t3/userdata/statev2.sqlite"
REG_CP="$REG/.himmel/state/cp/chief-target.json"
REG_SET="$REG/.t3/userdata/settings.json"
mkdir -p "${REG_DB%/*}" "${REG_CP%/*}" "$FORGED/.t3/userdata" "$FORGED/.himmel/state/cp"
cat > "$TMP/mkreg.py" <<'EOF'
import json, sqlite3, sys
db, forged = sys.argv[1], len(sys.argv) > 2
con = sqlite3.connect(db)
def bind(sess, tid):
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?)", ("PT_" + tid, json.dumps({"nativeThreadRef": {"nativeId": sess}})))
for name in ("codex", "agy", "sub", "lead", "retired", "other", "native", "mchief"):
    inst = "claudeAgent_maintainer-hooks" if name == "mchief" else "claudeAgent_worker-impl"
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)", ("T-" + name, inst, "{}", "PT_T-" + name))
    bind("S-" + name, "T-" + name)
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)", ("T-noinst", None, "{}", "PT_T-noinst"))
bind("S-noinst", "T-noinst")
bind("S-renamed", "T-renamed")
bind("S-deleted", "T-deleted")
bind("S-two", "T-agy")
bind("S-two", "T-worker")
if forged:
    con.execute("DELETE FROM orchestration_v2_projection_provider_threads WHERE provider_thread_id = 'PT_T-worker'")
    bind("S-worker", "T-chief")
con.commit()
con.close()
EOF
{ python3 -I "$TMP/mkdb.py" "$REG_DB" && python3 -I "$TMP/mkreg.py" "$REG_DB" \
    && python3 -I "$TMP/mkdb.py" "$FORGED/.t3/userdata/statev2.sqlite" && python3 -I "$TMP/mkreg.py" "$FORGED/.t3/userdata/statev2.sqlite" forged; } \
    || { echo "FAIL: registry fixture DB"; exit 1; }
cp "$T3_SETTINGS" "$REG_SET"
cp "$T3_SETTINGS" "$FORGED/.t3/userdata/settings.json"
jq -n 'def e($t; $m; $s; $n): {("c-" + $t): {mode: $m, state: $s, nwo: $n, threadId: ("T-" + $t)}};
    {v: 1, chiefs: (e("chief"; "t3"; "active"; "acme/widget") + e("codex"; "t3"; "active"; "acme/widget") + e("agy"; "t3"; "active"; "acme/widget")
        + e("mchief"; "t3"; "active"; "acme/widget") + e("renamed"; "t3"; "active"; "acme/widget") + e("noinst"; "t3"; "active"; "acme/widget") + e("deleted"; "t3"; "active"; "acme/widget")
        + e("retired"; "t3"; "retired"; "acme/widget") + e("native"; "native-waiter"; "active"; "acme/widget")
        + e("other"; "t3"; "active"; "acme/else"))}' > "$REG_CP"
jq '.chiefs["c-worker"] = {mode: "t3", state: "active", nwo: "acme/widget", threadId: "T-worker"}' "$REG_CP" > "$FORGED/.himmel/state/cp/chief-target.json"
export T3M_DB="$REG_DB"

export HANDOVER_DIR="$TMP/hand" USER_SLUG=u
LEDGER="$HANDOVER_DIR/u/widget/release/v1/operator.jsonl"
RULINGS="$HANDOVER_DIR/u/widget/specs/decisions/rulings-in-force.jsonl"
paper() {
    jq -cn --arg id "$1" --arg kind "$2" --argjson more "${3:-null}" '("0123456789abcdef" * 4) as $h | {id: $id, kind: $kind, ts: "2026-12-24T01:00:00Z", mac: "m", prev: "", decision: "77",
        keys: ["WIDGET-1"], spec_path: "/s.md", spec_sha256: $h, plan_path: "/p.md", plan_sha256: $h, signer: "chief", supersedes: null} + ($more // {})'
}
signer() { jq -cn --arg id "$1" --arg hour "$2" --arg who "$3" --argjson more "${4:-null}" '{id: $id, kind: "spec-signer", ts: "2026-12-24T\($hour):00:00Z", mac: "m", prev: "", decision: "77", signer: $who} + ($more // {})'; }
ruling() { jq -cn --argjson id "$1" --arg status "$2" --argjson more "${3:-null}" '{id: $id, date: "2026-12-24", line: "a ruling", status: $status, path: "specs/decisions/x.txt"} + ($more // {})'; }
FOR_1='{"kind":"rule","tickets":["WIDGET-1"]}'
mkdir -p "${LEDGER%/*}" "${RULINGS%/*}" "$HANDOVER_DIR/u/widget/release/v2" "$HANDOVER_DIR/u/widget/release/v3"
{ paper O-v1-0001 spec; paper O-v1-0002 spec '{"supersedes":"O-v1-0001"}'; paper O-v1-0003 decision; paper O-v1-0004 spec; paper O-v1-0005 spec; paper O-v1-0005 spec
  paper O-v1-0006 spec | jq -c 'del(.plan_sha256)'; paper O-v1-0007 spec '{"plan_sha256":"z"}'; paper O-v1-0010 spec-review '{"decision":null}'
  paper O-v1-0011 spec-review '{"decision":null}' | jq -c 'del(.spec_sha256)'; paper O-v1-0012 spec-review; paper O-v1-0013 spec '{"decision":null}'; } > "$LEDGER"
paper O-v2-0001 spec '{"supersedes":"O-v1-0004"}' > "$HANDOVER_DIR/u/widget/release/v2/operator.jsonl"
paper O-v3-0001 spec '{"supersedes":"O-v1-0002"}' > "$HANDOVER_DIR/u/widget/release/v3/operator.jsonl"
for v in v1 v2; do echo '{}' > "$HANDOVER_DIR/u/widget/release/$v/release.json"; done
{ ruling 77 'done' '{"reserved":true}'; ruling 77 in-force "$FOR_1"; ruling 79 in-force "$FOR_1"; ruling 79 'superseded-by 77' "$FOR_1"
  ruling 80 in-force "$FOR_1"; ruling 80 'done' "$FOR_1"; ruling 81 in-force; ruling 82 in-force '{"kind":"rule","tickets":["WIDGET-1"],"reserved":true}'
  ruling 83 in-force "$FOR_1"; ruling 84 in-force '{"kind":"rule","tickets":["WIDGET-1"],"replaces":[83]}'; ruling 85 in-force '{"kind":"disposition","tickets":["WIDGET-9"]}'; } > "$RULINGS"
echo 'WIDGET-9 # closed' > "${RULINGS%/*}/closed-keys.txt"
for foreign in other/widget u/else; do
    mkdir -p "$HANDOVER_DIR/$foreign/release/v1" "$HANDOVER_DIR/$foreign/specs/decisions"
    echo '{}' > "$HANDOVER_DIR/$foreign/release/v1/release.json"
    paper O-v1-0009 spec > "$HANDOVER_DIR/$foreign/release/v1/operator.jsonl"
    ruling 90 in-force "$FOR_1" > "$HANDOVER_DIR/$foreign/specs/decisions/rulings-in-force.jsonl"
done

src_tree() {
    mk_tree "$1" && mkdir -p "$1/scripts/hooks/lib" && cp "$HOOKS/lib/t3-tool-call.sh" "$1/scripts/hooks/lib/t3-tool-call.sh" \
        && git init -q "$1" && git -C "$1" config remote.origin.url https://github.com/acme/widget.git
}
reg_tree() {
    src_tree "$1" && printf "_t3m_account_home() { printf '%%s' '%s'; }\n" "$REG" >> "$1/scripts/hooks/t3-maintainer-lib.sh"
}
reg_tree "$TMP/registered/widget" || { echo "FAIL: registered tree"; exit 1; }
src_tree "$TMP/unchanged/widget" || { echo "FAIL: unchanged tree"; exit 1; }
REG_HOOK="$TMP/registered/widget/scripts/hooks/guard-t3-thread-tools.sh"
SRC_HOOK="$TMP/unchanged/widget/scripts/hooks/guard-t3-thread-tools.sh"
as() { jq -c --arg s "$1" '. + {session_id: $s}' <<<"$2"; }
work() { jq -c --arg from "$WORK_LINE" --arg to "$2" '(.tool_input.message, .tool_input.task) |= (if type == "string" then split($from) | join($to) else empty end)' <<<"$1"; }
mk_chief_tree() {
    reg_tree "$1"
    printf '%s\n' 't3m_caller_is_chief() { return 1; }' >> "$1/scripts/hooks/t3-maintainer-lib.sh"
}
NOCHIEF="$TMP/nochief/widget"; mk_chief_tree "$NOCHIEF"
NOCHIEF_HOOK="$NOCHIEF/scripts/hooks/guard-t3-thread-tools.sh"
NEAR1="$TMP/near1/widget"; reg_tree "$NEAR1"
awk '/^caller_session\(\) \{$/ { print "chief_nearest_ok() { printf 1; }" } { print }' "$HOOKS/guard-t3-thread-tools.sh" > "$NEAR1/scripts/hooks/guard-t3-thread-tools.sh"
NEAR1_HOOK="$NEAR1/scripts/hooks/guard-t3-thread-tools.sh"

run_as chief "C1: the chief launches claudeAgent_maintainer-hooks" 0 - "$LC"
run_as chief "C1: the chief delegates to claudeAgent_maintainer-hooks" 0 - "$DC"
run_as chief "C1: the chief sends to a maintainer thread" 0 - "$SC"
run_as chief "C1 mutation control (no maintainer-chief): the launch is refused" 2 "$MAINT_SAYS" "$LC" "$NOCHIEF_HOOK"
run_as chief "C1 mutation control (no maintainer-chief): the delegate is refused" 2 "$MAINT_SAYS" "$DC" "$NOCHIEF_HOOK"
run_as chief "C1 mutation control (no maintainer-chief): the send is refused" 2 "$THREAD_SAYS" "$SC" "$NOCHIEF_HOOK"
run_as chief "C1: the chief's send with mode steer and freshContext is allowed" 0 - "$(tc t3_thread_send '{"threadId":"T-maint","message":"x","mode":"steer","freshContext":true}')"
for kind in worker none; do
    run_as "$kind" "C2: a $kind caller's launch is refused" 2 "$MAINT_SAYS" "$LC"
    run_as "$kind" "C2: a $kind caller's delegate is refused" 2 "$MAINT_SAYS" "$DC"
    run_as "$kind" "C2: a $kind caller's send is refused" 2 "$THREAD_SAYS" "$SC"
done
N=$((N+1)); if grep -qiE 'chief route|verified chief' "$AGYT/err"; then echo "FAIL C2: a non-chief refusal mentions a chief route"; FAIL=$((FAIL+1)); else echo "ok   C2: a non-chief refusal does not mention a chief route"; fi

for p in LC DC SC; do
    case "$p" in SC) say="$THREAD_SAYS" msay="$THREAD_SAYS" ;; *) say="$MAINT_SAYS" msay="$INH_DB" ;; esac
    agy=$(as S-agy "${!p}")
    run_as claude "A1: the registered chief on Claude is allowed ($p)" 0 - "$(as S-chief "${!p}")" "$REG_HOOK"
    run_as codex "A1: the registered chief on Codex is allowed ($p)" 0 - "$(as S-codex "${!p}" | jq -c --arg t "$T" --arg c "$C" '.tool_name |= $c + ltrimstr($t)')" "$REG_HOOK"
    run_as chief "A1: the registered chief on Antigravity is allowed ($p)" 0 - "$agy" "$REG_HOOK"
    for pair in claude+codex claude+claude; do
        run_as "$pair" "A3: the chief's session below $pair is refused ($p)" 2 "$say" "$(as S-chief "${!p}")" "$REG_HOOK"
    done
    run_as detached-claude "A4: the chief's session on a claude that T3 Code did not start is refused ($p)" 2 "$say" "$(as S-chief "${!p}")" "$REG_HOOK"
    run_as claude "N1: a sub-chief is refused ($p)" 2 "$say" "$(as S-sub "${!p}")" "$REG_HOOK"
    run_as claude "N2: a lead is refused ($p)" 2 "$say" "$(as S-lead "${!p}")" "$REG_HOOK"
    run_as claude "N3: a worker's own session is refused ($p)" 2 "$say" "$(as S-worker "${!p}")" "$REG_HOOK"
    run_as lone-worker "N3: the chief's session below a worker process is refused ($p)" 2 "$say" "$agy" "$REG_HOOK"
    run_as chief "N4: a registered thread on the maintainer instance is refused ($p)" 2 "$msay" "$(as S-mchief "${!p}")" "$REG_HOOK"
    T3M_DB="$DB" run_as chief "N4 control: the registered chief with another database in T3M_DB is allowed ($p)" 0 - "$agy" "$REG_HOOK"
    for sid in S-mchief S-renamed S-noinst S-deleted; do
        T3M_DB="$DB" run_as chief "N4: $sid, which the database in T3M_DB does not know, is refused ($p)" 2 "$say" "$(as "$sid" "${!p}")" "$REG_HOOK"
    done
    mv "$REG_SET" "$REG_SET.keep"
    jq '{providerInstances: {lineBreak: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--foo\n"}}, "claudeAgent_worker-impl": .providerInstances["claudeAgent_worker-impl"]}}' "$REG_SET.keep" > "$REG_SET"
    T3M_DB="$DB" run_as chief "N4: no instance, with a line break in another instance's launch arguments, is refused ($p)" 2 "$say" "$(as S-noinst "${!p}")" "$REG_HOOK"
    T3M_DB="$DB" run_as chief "N4 control: the registered chief with those settings is allowed ($p)" 0 - "$agy" "$REG_HOOK"
    printf '{"providerInstances":{}}' > "$REG_SET"
    T3M_DB="$DB" run_as chief "N4: no instance, with empty providerInstances, is refused ($p)" 2 "$say" "$(as S-noinst "${!p}")" "$REG_HOOK"
    rm -f "$REG_SET"; mv "$REG_SET.keep" "$REG_SET"
    run_as chief "N4 control: the settings put back are allowed ($p)" 0 - "$agy" "$REG_HOOK"
    for agent in '"a1"' '""' false 0 null '{}'; do
        run_as chief "N5: the chief's session with agent_id $agent is refused ($p)" 2 "$say" "$(jq -c --argjson a "$agent" '.agent_id = $a' <<<"$agy")" "$REG_HOOK"
    done
    run_as chief "N6: a session that is no T3 thread is refused ($p)" 2 "$say" "$(as S-nothread "${!p}")" "$REG_HOOK"
    run_as chief "N7: a retired chief is refused ($p)" 2 "$say" "$(as S-retired "${!p}")" "$REG_HOOK"
    run_as chief "N8: the chief of another repository is refused ($p)" 2 "$say" "$(as S-other "${!p}")" "$REG_HOOK"
    NOSID=1 run_as chief "N9: no session id is refused ($p)" 2 "$say" "${!p}" "$REG_HOOK"
    for sid in '""' 7 null; do
        run_as chief "N9: the session id $sid is refused ($p)" 2 "$say" "$(jq -c --argjson s "$sid" '.session_id = $s' <<<"${!p}")" "$REG_HOOK"
    done

    mv "$REG_CP" "$REG_CP.keep"
    run_as chief "N10: a missing registry is refused ($p)" 2 "$say" "$agy" "$REG_HOOK"
    printf 'not json' > "$REG_CP"
    run_as chief "N10: a broken registry is refused ($p)" 2 "$say" "$agy" "$REG_HOOK"
    for shape in 'del(.v)' '.v = 2' '.v = true' '.chiefs |= [.[]]'; do
        jq -c "$shape" "$REG_CP.keep" > "$REG_CP"
        run_as chief "N10: a registry after $shape is refused ($p)" 2 "$say" "$agy" "$REG_HOOK"
    done
    rm -f "$REG_CP"; mv "$REG_CP.keep" "$REG_CP"
    run_as chief "N10 control: the registry put back is allowed ($p)" 0 - "$agy" "$REG_HOOK"
    mv "$REG_DB" "$REG_DB.keep"
    T3M_DB="$REG_DB.keep" run_as chief "N11: a missing T3 database is refused ($p)" 2 "$say" "$agy" "$REG_HOOK"
    printf 'not a database' > "$REG_DB"
    T3M_DB="$REG_DB.keep" run_as chief "N11: a broken T3 database is refused ($p)" 2 "$say" "$agy" "$REG_HOOK"
    rm -f "$REG_DB"; mv "$REG_DB.keep" "$REG_DB"
    run_as chief "N11 control: the database put back is allowed ($p)" 0 - "$agy" "$REG_HOOK"

    run_as chief "N12: an Antigravity chief that is not registered is refused ($p)" 2 "$say" "$(as S-worker "${!p}")" "$REG_HOOK"
    HOME="$REG" T3CODE_HOME="$REG/.t3" T3M_DB="$REG_DB" CP_STATE_DIR="${REG_CP%/*}" \
        run_as claude "N13: a made-up home named by all four variables is refused ($p)" 2 "$say" "$(as S-chief "${!p}")" "$SRC_HOOK"
    HOME="$REG" T3CODE_HOME="$REG/.t3" T3M_DB="$REG_DB" CP_STATE_DIR="${REG_CP%/*}" \
        run_as claude "N13 control: the same with that home as the account's is allowed ($p)" 0 - "$(as S-chief "${!p}")" "$REG_HOOK"
    T3CODE_HOME="$FORGED/.t3" run_as claude "N13: a forged T3CODE_HOME alone is refused ($p)" 2 "$say" "$(as S-worker "${!p}")" "$REG_HOOK"
    T3M_DB="$FORGED/.t3/userdata/statev2.sqlite" run_as claude "N13: a forged T3M_DB alone is refused ($p)" 2 "$say" "$(as S-worker "${!p}")" "$REG_HOOK"
    CP_STATE_DIR="$FORGED/.himmel/state/cp" run_as claude "N13: a forged CP_STATE_DIR alone is refused ($p)" 2 "$say" "$(as S-worker "${!p}")" "$REG_HOOK"
    run_as chief "N14: a session of two threads, one of them the chief's, is refused ($p)" 2 "$say" "$(as S-two "${!p}")" "$REG_HOOK"
    run_as chief "N15: an entry with another mode is refused ($p)" 2 "$say" "$(as S-native "${!p}")" "$REG_HOOK"
    run_as bare "N16: the chief's session with no agent process above is refused ($p)" 2 "$say" "$(as S-chief "${!p}")" "$REG_HOOK"
done

UNSIGNED_SAYS='rule maintainer-chief-unsigned'
SW='> **Signed work:**'
for p in LC DC; do
    run_as chief "W1: a signed paper with its ticket is allowed ($p)" 0 - "${!p}"
    run_as chief "W1: a paper signed after a review with its ticket is allowed ($p)" 0 - "$(work "${!p}" "$SW O-v1-0010 WIDGET-1")"
    run_as chief "W1: a decision in force with its ticket is allowed ($p)" 0 - "$(work "${!p}" "$SW decision 77 WIDGET-1")"
    run_as chief "W1: a good line and a sentence that names the marker is allowed ($p)" 0 - "$(work "${!p}" "$WORK_LINE"$'\n'"The line **Signed work:** above names the paper.")"
    while IFS='|' read -r why line; do
        run_as chief "W2: $why is refused ($p)" 2 "$UNSIGNED_SAYS" "$(work "${!p}" "$line")"
    done <<EOF
no line|go
a line without a ticket|$SW O-v1-0002
a ticket the paper does not have|$SW O-v1-0002 WIDGET-2
a ticket the decision does not have|$SW decision 77 WIDGET-2
more text after the ticket|$SW O-v1-0002 WIDGET-1 and more
an id nobody signed|$SW O-v1-0008 WIDGET-1
a superseded paper|$SW O-v1-0001 WIDGET-1
a paper superseded in a later release|$SW O-v1-0004 WIDGET-1
an id that stands twice|$SW O-v1-0005 WIDGET-1
a paper whose plan has no hash|$SW O-v1-0006 WIDGET-1
a paper whose plan hash is malformed|$SW O-v1-0007 WIDGET-1
a reviewed paper without the hash of its spec|$SW O-v1-0011 WIDGET-1
a reviewed paper with a decision|$SW O-v1-0012 WIDGET-1
a paper of kind spec without a decision|$SW O-v1-0013 WIDGET-1
a paper of an undeclared release|$SW O-v3-0001 WIDGET-1
the id of another kind of row|$SW O-v1-0003 WIDGET-1
a missing decision|$SW decision 78 WIDGET-1
a superseded decision|$SW decision 79 WIDGET-1
a decision that is done|$SW decision 80 WIDGET-1
a decision without tickets|$SW decision 81 WIDGET-1
a reserved decision|$SW decision 82 WIDGET-1
a decision that a later one replaces|$SW decision 83 WIDGET-1
a disposition whose tickets are all closed|$SW decision 85 WIDGET-9
a paper only in another user's or repository's folder|$SW O-v1-0009 WIDGET-1
a decision only in another user's or repository's folder|$SW decision 90 WIDGET-1
EOF
    run_as chief "W2: two good lines are refused ($p)" 2 "$UNSIGNED_SAYS" "$(work "${!p}" "$WORK_LINE"$'\n'"$SW decision 77 WIDGET-1")"
    run_as chief "W2: a good line, then a malformed one, is refused ($p)" 2 "$UNSIGNED_SAYS" "$(work "${!p}" "$WORK_LINE"$'\n'"$SW something else")"
    run_as chief "W2: a malformed line, then a good one, is refused ($p)" 2 "$UNSIGNED_SAYS" "$(work "${!p}" "$SW something else"$'\n'"$WORK_LINE")"
    cp "$LEDGER" "$LEDGER.keep"
    signer O-v1-0020 02 operator '{"keys":["WIDGET-1"]}' >> "$LEDGER"
    run_as chief "W2: a ticket marked only the operator signs is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    signer O-v1-0021 03 chief '{"keys":["WIDGET-1"]}' >> "$LEDGER"
    run_as chief "W2 control: the same after the mark is lifted is allowed ($p)" 0 - "${!p}"
    { jq -c 'if .id == "O-v1-0002" then . + {signer: "operator", operator_keys: ["WIDGET-1"]} else . end' "$LEDGER.keep"; signer O-v1-0020 02 operator '{"keys":["WIDGET-1"]}'; } > "$LEDGER"
    run_as chief "W2 control: a marked ticket the operator signed is allowed ($p)" 0 - "${!p}"
    for keys in '"WIDGET-10"' '{"WIDGET-1":1}'; do
        { jq -c --argjson k "$keys" 'if .id == "O-v1-0002" then . + {signer: "operator", operator_keys: $k} else . end' "$LEDGER.keep"; signer O-v1-0020 02 operator '{"keys":["WIDGET-1"]}'; } > "$LEDGER"
        run_as chief "W2: a marked ticket with operator_keys $keys is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    done
    for later in '["O-v1-0002"]' '{"id":"O-v1-0002"}' '""' false; do
        { cat "$LEDGER.keep"; paper O-v1-0030 spec "{\"supersedes\":$later}"; } > "$LEDGER"
        run_as chief "W2: a paper beside a row with supersedes $later is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    done
    { cat "$LEDGER.keep"; signer O-v1-0020 02 operator '{"keys":["WIDGET-9"]}'; } > "$LEDGER"
    run_as chief "W2: a mark on the parent ticket is refused and named ($p)" 2 "only the operator signs for WIDGET-9" "${!p}"
    run_as chief "W2: that refusal says who can start the thread ($p)" 2 "The operator can start this thread themselves in T3" "${!p}"
    signer O-v1-0021 03 chief '{"keys":["WIDGET-9"]}' >> "$LEDGER"
    run_as chief "W2 control: the same after that mark is lifted is allowed ($p)" 0 - "${!p}"
    printf 'Tickets: WIDGET-1, WIDGET-8\n' > "$TMP/header.md"
    { jq -c --arg s "$TMP/header.md" 'if .id == "O-v1-0002" then .spec_path = $s else . end' "$LEDGER.keep"; signer O-v1-0020 02 operator '{"keys":["WIDGET-8"]}'; } > "$LEDGER"
    run_as chief "W2: a mark on a ticket only in the paper's header is refused and named ($p)" 2 "only the operator signs for WIDGET-8" "${!p}"
    { cat "$LEDGER.keep"; signer O-v1-0020 00 operator '{"ts":"yesterday"}'; } > "$LEDGER"
    run_as chief "W2: a station-wide mark whose time is no time is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    jq -c 'if .id == "O-v1-0002" then del(.plan_path) else . end' "$LEDGER.keep" > "$LEDGER"
    run_as chief "W2: a paper that does not say whether it has a plan is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    { cat "$LEDGER.keep"; signer O-v1-0020 00 operator; } > "$LEDGER"
    run_as chief "W2: a paper signed under a station-wide mark is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    { cat "$LEDGER.keep"; signer O-v1-0020 02 operator; } > "$LEDGER"
    run_as chief "W2 control: a paper signed before a station-wide mark is allowed ($p)" 0 - "${!p}"
    half=$(jq -c 'if .id == "O-v1-0002" then .ts = "2026-12-24T01:00:00.500Z" else . end' "$LEDGER.keep")
    for at in 00:59:59Z 01:00:00.000Z 01:00:00Z; do
        { printf '%s\n' "$half"; signer O-v1-0020 01 operator "{\"ts\":\"2026-12-24T$at\"}"; } > "$LEDGER"
        run_as chief "W2: a paper signed at 01:00:00.500Z under a station-wide mark of $at is refused ($p)" 2 "only the operator signs for WIDGET-1" "${!p}"
    done
    { printf '%s\n' "$half"; signer O-v1-0020 01 operator '{"ts":"2026-12-24T01:00:01Z"}'; } > "$LEDGER"
    run_as chief "W2 control: a paper signed at 01:00:00.500Z before a station-wide mark of 01:00:01Z is allowed ($p)" 0 - "${!p}"
    { cat "$LEDGER.keep"; signer O-v1-0020 02 chief '{"keys":["WIDGET-1"]}'; signer O-v1-0021 02 operator '{"keys":["WIDGET-1"],"ts":"2026-12-24T02:00:00.500Z"}'; } > "$LEDGER"
    run_as chief "W2: a ticket marked again half a second after the mark was lifted is refused ($p)" 2 "only the operator signs for WIDGET-1" "${!p}"
    { cat "$LEDGER.keep"; signer O-v1-0020 02 chief '{"keys":["WIDGET-2"]}'; signer O-v1-0021 02 operator '{"keys":["WIDGET-2"],"ts":"2026-12-24T02:00:00.500Z"}'; } > "$LEDGER"
    run_as chief "W2: another ticket marked again half a second after the mark was lifted is refused ($p)" 2 "only the operator signs for WIDGET-2" "${!p}"
    { cat "$LEDGER.keep"; signer O-v1-0020 00 chief; signer O-v1-0021 00 operator '{"ts":"2026-12-24T00:00:00.500Z"}'; } > "$LEDGER"
    run_as chief "W2: a station-wide mark set again half a second after it was lifted is refused ($p)" 2 "only the operator signs for WIDGET-1" "${!p}"
    { cat "$LEDGER.keep"; signer O-v1-0020 00 operator; signer O-v1-0021 00 chief '{"ts":"2026-12-24T00:00:00.500Z"}'; } > "$LEDGER"
    run_as chief "W2 control: a station-wide mark lifted half a second later is allowed ($p)" 0 - "${!p}"
    { cat "$LEDGER.keep"; signer O-v1-0020 01 operator '{"ts":"2026-12-24T01:00:00.500Z"}'; } > "$LEDGER"
    run_as chief "W2 control: a paper signed at 01:00:00Z before a station-wide mark of 01:00:00.500Z is allowed ($p)" 0 - "${!p}"
    rm -f "$LEDGER"; mv "$LEDGER.keep" "$LEDGER"
    v3="$HANDOVER_DIR/u/widget/release/v3"
    run_as chief "W2 control: a later release folder without release.json is left out ($p)" 0 - "${!p}"
    echo 'a note' > "${v3%/*}/notes.txt"
    run_as chief "W2 control: a plain file beside the release folders is left out ($p)" 0 - "${!p}"
    rm -f "${v3%/*}/notes.txt"
    echo '{}' > "$v3/release.json"
    run_as chief "W2: a paper superseded in a later declared release is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    if [ "$(id -u)" != 0 ]; then
        chmod 000 "$v3"
        run_as chief "W2: a paper superseded in a later release whose folder has no access is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
        chmod 700 "$v3"
    else
        echo "skip W2: a release folder without access ($p): root opens every folder"
    fi
    rm -f "$v3/release.json"
    ln -s "$v3/nowhere" "$v3/release.json"
    run_as chief "W2: a paper superseded in a later release whose release.json is a link to nowhere is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    cp "$LEDGER" "$LEDGER.keep"
    cp "$v3/operator.jsonl" "$v3/operator.keep"
    signer O-v1-0020 02 operator '{"keys":["WIDGET-1"]}' >> "$LEDGER"
    signer O-v3-0009 03 chief '{"keys":["WIDGET-1"]}' > "$v3/operator.jsonl"
    run_as chief "W2: a mark lifted only in a release whose release.json is a link to nowhere stays in force ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    rm -f "$LEDGER" "$v3/operator.jsonl"
    mv "$LEDGER.keep" "$LEDGER"
    mv "$v3/operator.keep" "$v3/operator.jsonl"
    rm -f "$v3/release.json"
    v1="${LEDGER%/*}"
    rm -f "$v1/release.json"
    ln -s "$v1/nowhere" "$v1/release.json"
    run_as chief "W2: a paper whose own release.json is a link to nowhere is refused ($p)" 2 "$UNSIGNED_SAYS" "${!p}"
    rm -f "$v1/release.json"
    echo '{}' > "$v1/release.json"
    run_as chief "W2 control: the release folders put back are allowed ($p)" 0 - "${!p}"
    for rec in LEDGER RULINGS; do
        rec_file="${!rec}"
        case "$rec" in LEDGER) pay="${!p}" ;; *) pay=$(work "${!p}" "$SW decision 77 WIDGET-1") ;; esac
        mv "$rec_file" "$rec_file.keep"
        run_as chief "W3: a missing $rec file is refused ($p)" 2 "$UNSIGNED_SAYS" "$pay"
        { cat "$rec_file.keep"; echo '{"id":'; } > "$rec_file"
        run_as chief "W3: a $rec file with one broken line is refused ($p)" 2 "$UNSIGNED_SAYS" "$pay"
        case "$rec" in
            LEDGER) jq -c 'if .id == "O-v1-0002" then del(.spec_sha256) else . end' "$rec_file.keep" > "$rec_file" ;;
            *) jq -c 'if .id == 77 then del(.date) else . end' "$rec_file.keep" > "$rec_file" ;;
        esac
        run_as chief "W3: a $rec file with the named row incomplete is refused ($p)" 2 "$UNSIGNED_SAYS" "$pay"
        case "$rec" in LEDGER) odd='{"id":"O-v1-0099","kind":"decision"}' ;; *) odd='{"id":99,"status":"in-force"}' ;; esac
        { cat "$rec_file.keep"; echo "$odd"; } > "$rec_file"
        run_as chief "W3: a $rec file with a malformed object beside the named row is refused ($p)" 2 "$UNSIGNED_SAYS" "$pay"
        rm -f "$rec_file"; mv "$rec_file.keep" "$rec_file"
        run_as chief "W3 control: the $rec file put back is allowed ($p)" 0 - "$pay"
    done
done
run_as chief "W4: a send with no Signed work line is allowed" 0 - "$SC"
for envset in HIMMEL_CONSOLE_LEG HIMMEL_SIGNER HIMMEL_CONSOLE_JUDGE; do
    for p in LC DC SC; do
        case "$p" in SC) want_say="$THREAD_SAYS" ;; *) want_say="$MAINT_SAYS" ;; esac
        eval "export $envset=1"
        run_as chief "C4: $envset in the hook env makes no chief ($p)" 2 "$want_say" "${!p}"
        unset "$envset"
    done
done
HIMMEL_MAINTAINER_ACTION=hook-edit run_as chief "C5: a maintainer session by env: the chief's launch is refused" 2 "$INH_ENV" "$LC"
HIMMEL_MAINTAINER_ACTION=hook-edit run_as chief "C5: a maintainer session by env: the chief's delegate is refused" 2 "$INH_ENV" "$DC"
run_as chief "C5: a maintainer session by the session DB: the chief's launch is refused" 2 "$INH_DB" "$(jq -c '. + {session_id: "S-maint"}' <<<"$LC")"
HIMMEL_MAINTAINER_ACTION=hook-edit run_as chief "C5: a maintainer session by env: the chief's send is refused" 2 "$THREAD_SAYS" "$SC"

NOGATE2="$TMP/nogate2/widget"; reg_tree "$NOGATE2"; rm -f "$NOGATE2/scripts/lib/go-gate.sh"
NOGATE2_HOOK="$NOGATE2/scripts/hooks/guard-t3-thread-tools.sh"
run_as chief "C6: go-gate.sh unreadable: the chief's send is refused" 2 'go-gate.sh' "$SC" "$NOGATE2_HOOK"
run_as chief "C6: go-gate.sh unreadable: the chief's launch is refused" 2 'go-gate.sh' "$LC" "$NOGATE2_HOOK"
SENTINEL="$TMP/gogate-sentinel"
printf 'touch "%s"\n' "$SENTINEL" > "$NOGATE2/scripts/lib/go-gate.sh"
rm -f "$SENTINEL"
run_as none "C6: a send to a worker thread never loads go-gate.sh" 0 - "$(tc t3_thread_send '{"threadId":"T-worker","message":"x"}')" "$NOGATE2_HOOK"
N=$((N+1)); if [ ! -e "$SENTINEL" ]; then echo "ok   C6: the go-gate.sh sentinel stayed unwritten"; else echo "FAIL C6: go-gate.sh was sourced for a worker-thread send"; FAIL=$((FAIL+1)); fi

CFG="$HOME/.himmel/config.json"
for p in LC DC SC; do
    case "$p" in SC) kind=send ;; *) kind=launch ;; esac
    printf '{"t3":{"maintainer_hooks_require_telegram":true}}\n' > "$CFG"
    run_as chief "C7: the flag true refuses the chief ($p)" 2 "kind=t3-maintainer-$kind" "${!p}"
    [ "$p" != LC ] || run_as chief "C7: the refusal names the --check pre-check" 2 'bypass-launchd.sh --check --request' "${!p}"
    run_as worker "C7: the flag does not change a non-chief verdict ($p)" 2 'maintainer' "${!p}"
    for open in '{"t3":{"maintainer_hooks_require_telegram":false}}' '{"t3":{"maintainer_hooks_require_telegram":null}}' '{"t3":{}}' '{"other":1}' '{"t3":null}'; do
        printf '%s\n' "$open" > "$CFG"
        run_as chief "C7: $open leaves the route open ($p)" 0 - "${!p}"
    done
    rm -f "$CFG"
    run_as chief "C7: no config file leaves the route open ($p)" 0 - "${!p}"
done
unreadable() { run_as chief "C8: $1 ($2)" 2 'maintainer-chief-config-unreadable' "$3"; }
for p in LC DC SC; do
    printf '{"t3":{"maintainer_hooks_require_telegram":false}}\n' > "$CFG.real"; ln -s "$CFG.real" "$CFG"
    unreadable "config.json is a symlink" "$p" "${!p}"
    rm -f "$CFG" "$CFG.real"
    mv "$HOME/.himmel" "$HOME/.himmel.real"; ln -s .himmel.real "$HOME/.himmel"
    unreadable "~/.himmel is a symlink" "$p" "${!p}"
    rm -f "$HOME/.himmel"; mv "$HOME/.himmel.real" "$HOME/.himmel"
    if [ "$(id -u)" != 0 ]; then
        printf '{"t3":{}}\n' > "$CFG"; chmod 000 "$CFG"
        unreadable "config.json at mode 000" "$p" "${!p}"
        chmod 600 "$CFG"; rm -f "$CFG"
        printf '{"t3":{}}\n' > "$CFG"; chmod 000 "$HOME/.himmel"
        unreadable "~/.himmel at mode 000" "$p" "${!p}"
        chmod 700 "$HOME/.himmel"; rm -f "$CFG"
    fi
    mkdir "$CFG"; unreadable "config.json is a directory" "$p" "${!p}"; rmdir "$CFG"
    mkfifo "$CFG"; unreadable "config.json is a FIFO" "$p" "${!p}"; rm -f "$CFG"
    printf '{"t3":{}}\n{"t3":{}}\n' > "$CFG"; unreadable "two JSON documents" "$p" "${!p}"
    printf '{"t3":{"maintainer_hooks_require_telegram":"yes"}}\n' > "$CFG"; unreadable "the flag is a string" "$p" "${!p}"
    printf '{"t3":{"maintainer_hooks_require_telegram":1}}\n' > "$CFG"; unreadable "the flag is a number" "$p" "${!p}"
    printf '{"t3":[]}\n' > "$CFG"; unreadable ".t3 is an array" "$p" "${!p}"
    printf 'not json' > "$CFG"; unreadable "config.json is not JSON" "$p" "${!p}"
    rm -f "$CFG"
done
printf '#!/bin/sh\nprintf false\n' > "$FAKEBIN/jq"; chmod +x "$FAKEBIN/jq"
printf '{"t3":{"maintainer_hooks_require_telegram":"x"}}\n' > "$CFG"
(. "$HOOKS/t3-maintainer-lib.sh"; PATH="$FAKEBIN:$PATH"; t3m_require_telegram; [ "$?" = 2 ]); N=$((N+1))
if [ "$?" = 0 ]; then echo "ok   C8: a PATH-shadowed jq does not change the flag verdict"; else echo "FAIL C8: a fake jq changed the flag verdict"; FAIL=$((FAIL+1)); fi
rm -f "$CFG"

for tool_in in \
    't3_queue|{"threadId":"T-maint","action":"promote"}' 't3_pending_request|{"threadId":"T-maint","requestId":"r"}' \
    't3_thread_configure|{"threadId":"T-maint"}' 't3_thread_update|{"threadId":"T-maint","title":"x"}' \
    't3_thread_transfer|{"action":"merge_back","threadId":"T-maint"}' 't3_thread_send_attachments|{"threadId":"T-maint"}' \
    'schedule_task|{"scheduledTaskId":"S-bound-maint"}' 'run_scheduled_task_now|{"taskId":"S-bound-maint"}'; do
    run_as chief "C9: the chief's ${tool_in%%|*} on a maintainer thread or schedule stays refused" 2 'refused' "$(tc "${tool_in%%|*}" "${tool_in#*|}")"
done
run_as chief "C9: the chief's t3_thread_interrupt passes" 0 - "$(tc t3_thread_interrupt '{"threadId":"T-maint"}')"
run_as chief "C9: the chief's task_cancel passes" 0 - "$(tc task_cancel '{"taskId":"x"}')"
for inst in claudeAgent_maintainer-billed claudeAgent_maintainer-hooks_relay maintainerRenamed claudeBypass; do
    run_as chief "C10: the chief's launch naming $inst stays refused" 2 'refused' "$(vary "$LC" ".tool_input.modelSelection.instanceId = \"$inst\"")"
done
run_as chief "C10: the chief's send to a thread on billed stays refused" 2 "$THREAD_SAYS" "$(tc t3_thread_send '{"threadId":"T-billed","message":"x"}')"
run_as chief "C10: the chief's send to a thread on a renamed instance stays refused" 2 "$THREAD_SAYS" "$(tc t3_thread_send '{"threadId":"T-renamed","message":"x"}')"
run_as chief "C10: the chief's send to an unknown id stays refused" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"no-such-thread","message":"x"}')"
run_as chief "C10: the chief's send to a malformed id stays refused" 2 "$UNK_SAYS" "$(tc t3_thread_send '{"threadId":"T maint","message":"x"}')"
run_as chief "C11: the chief's create_threads naming the maintainer instance stays refused" 2 "$MAINT_SAYS" \
    "$(tc create_threads '{"threads":[{"prompt":"x","target":{"providerInstanceId":"claudeAgent_maintainer-hooks"}}]}')"
run_as chief "C11: the chief's t3_thread_configure naming the maintainer instance stays refused" 2 "$MAINT_SAYS" \
    "$(tc t3_thread_configure '{"modelSelection":{"instanceId":"claudeAgent_maintainer-hooks","model":"m"}}')"
for fix in \
    '.tool_input.workspaceStrategy.type = "root"' '.tool_input.workspaceStrategy.type = "existing_worktree"' 'del(.tool_input.workspaceStrategy)' \
    '.tool_input.environmentId = "env-1"' '.tool_input.message = "no lines"' '.tool_input.message = $MAINT_LINE' \
    '.tool_input.message = ($MAINT_LINE + "\n> RETASK (maintainer): himmel-bus carries halt or narrow only; anything wider needs NEEDS-NEW-GO")'; do
    run_as chief "C12: launch shape '$fix' is refused" 2 "rule maintainer-chief-shape" "$(jq -c --arg MAINT_LINE "$MAINT_LINE" "$fix" <<<"$LC")"
done
for fix in '.tool_input.isolation = "shared"' 'del(.tool_input.isolation)' '.tool_input.target.environmentId = "env-1"' '.tool_input.task = "no lines"'; do
    run_as chief "C12: delegate shape '$fix' is refused" 2 "rule maintainer-chief-shape" "$(jq -c "$fix" <<<"$DC")"
done
jq '.providerInstances["claudeAgent_maintainer-hooks"].enabled = false' "$T3_SETTINGS" > "$T3_SETTINGS.tmp" && mv "$T3_SETTINGS.tmp" "$T3_SETTINGS"
run_as chief "C13: a disabled maintainer entry: the launch is refused" 2 'maintainer-chief-instance' "$LC"
run_as chief "C13: a disabled maintainer entry: the send is refused" 2 'maintainer-chief-instance' "$SC"
write_t3_settings; printf 'x' >> "$MH"
run_as chief "C13: a drifted settings file: the launch is refused" 2 'refused' "$LC"
run_as chief "C13: a drifted settings file: the send is refused" 2 'maintainer-chief-instance' "$SC"
MH=$(resolved maintainer-hooks '{}'); write_t3_settings
jq 'del(.providerInstances["claudeAgent_maintainer-hooks"])' "$T3_SETTINGS" > "$T3_SETTINGS.tmp" && mv "$T3_SETTINGS.tmp" "$T3_SETTINGS"
run_as chief "C13: a removed maintainer entry: the launch is refused" 2 'refused' "$LC"
write_t3_settings
printf '{"t3":{"instance_narrow":["codex"]}}\n' > "$CFG"
run_as chief "C13: an instance_narrow that omits the id: the launch is refused off-narrow" 2 'off .t3.instance_narrow' "$LC"
rm -f "$CFG"
run_as chief "C14: a launch that also names a second instance is refused" 2 "$MAINT_SAYS" "$(vary "$LC" '.tool_input.instanceId = "claudeAgent_worker-impl"')"
run_as chief "C14: delegatedFrom.threadId naming a maintainer thread is refused" 2 "$THREAD_SAYS" "$(vary "$LC" '.tool_input.delegatedFrom = {threadId: "T-maint"}')"
run_as chief "C14: delegatedFrom.threadId naming the chief's own worker thread passes" 0 - "$(vary "$LC" '.tool_input.delegatedFrom = {threadId: "T-own"}')"
run_as chief "C14: a delegatedFrom.instanceId naming the maintainer instance is refused (source line never skipped)" 2 "$MAINT_SAYS" \
    "$(vary "$LC" '.tool_input.delegatedFrom = {instanceId: "claudeAgent_maintainer-hooks", threadId: "T-own"}')"
run_as chief "C14: a top-level and a modelSelection instanceId that agree count as one value" 0 - "$(vary "$LC" '.tool_input.instanceId = "claudeAgent_maintainer-hooks"')"
run_as chief "C14: a top-level instanceId that disagrees is refused" 2 "$MAINT_SAYS" "$(vary "$LC" '.tool_input.instanceId = "claudeAgent_worker-impl"')"

wrapt() { jq -c --arg n "$2" --arg t "$T" '.tool_name = ($t + "tool_call") | .tool_input = {name: $n, arguments: .tool_input}' <<<"$1"; }
WR=$(wrapt "$(tc t3_thread_read '{"threadId":"T-maint"}')" t3_thread_read)
WS=$(wrapt "$(tc t3_thread_organize '{"threadId":"T-maint","action":"settle"}')" t3_thread_organize)
WU=$(wrapt "$(tc t3_thread_organize '{"threadId":"T-maint","action":"unsettle"}')" t3_thread_organize)
WSEND=$(wrapt "$SC" t3_thread_send)
WLC=$(wrapt "$LC" t3_thread_launch)
WDC=$(wrapt "$DC" delegate_task)
WBYP=$(wrapt "$(tc t3_thread_launch '{"title":"w","message":"go","modelSelection":{"instanceId":"claudeBypass","model":"m"}}')" t3_thread_launch)
WMERGE=$(wrapt "$(tc pull_request_merge '{"pullRequestUrl":"https://x/pull/1"}')" pull_request_merge)
run "W1: a wrapped t3_thread_read on a maintainer thread is allowed like the direct call" 0 - "$WR"
run "W1 control: the direct t3_thread_read is allowed" 0 - "$(tc t3_thread_read '{"threadId":"T-maint"}')"
run "W2: a wrapped t3_thread_organize settle on a maintainer thread is allowed" 0 - "$WS"
run "W2: a wrapped t3_thread_organize unsettle on a maintainer thread stays refused" 2 "$THREAD_SAYS" "$WU"
run_as chief "W3: a wrapped t3_thread_send from the verified chief to a maintainer thread is allowed" 0 - "$WSEND"
run_as worker "W3: the same wrapped send from a worker is refused" 2 "$THREAD_SAYS" "$WSEND"
run_as none "W3: the same wrapped send with no chain is refused" 2 "$THREAD_SAYS" "$WSEND"
run_as chief "W3: a wrapped launch on the maintainer instance from the verified chief is allowed" 0 - "$WLC"
run_as chief "W3: a wrapped delegate_task on the maintainer instance from the verified chief is allowed" 0 - "$WDC"
run_as worker "W3: the wrapped launch on the maintainer instance from a worker is refused" 2 "$MAINT_SAYS" "$WLC"
run "W4: a wrapped launch naming a bypass instance is refused" 2 '"claudeBypass": carries a himmel bypass flag' "$WBYP"
run "W4: a wrapped pull_request_merge is refused (t3-pr-route)" 2 't3-pr-route' "$WMERGE"
run "W5: a wrapped t3_thread_send naming a worker thread is allowed" 0 - "$(wrapt "$(tc t3_thread_send '{"threadId":"T-worker","message":"x"}')" t3_thread_send)"
for bad in \
    '{"arguments":{"threadId":"T-worker"}}' '{"name":7,"arguments":{}}' '{"name":null,"arguments":{}}' '{"name":"","arguments":{}}' \
    '{"name":"no_such_tool","arguments":{}}' '{"name":"tool_call","arguments":{"name":"t3_thread_read","arguments":{}}}' \
    '{"name":"t3_thread_read x","arguments":{}}' '{"name":"t3_thread_read","arguments":"T-worker"}' '{"name":"t3_thread_read","arguments":[1]}' '"t3_thread_read"' 'null'; do
    run "W6: a malformed tool_call is refused ($bad)" 2 'tool_call' "$(jq -cn --arg t "$T" --argjson i "$bad" '{tool_name: ($t + "tool_call"), tool_input: $i}')"
done
run "W6: a name with a trailing newline is refused" 2 'tool_call' "$(jq -cn --arg t "$T" '{tool_name: ($t + "tool_call"), tool_input: {name: "t3_thread_read\n", arguments: {threadId: "T-worker"}}}')"
run "W6: arguments that carry a _wrapper key are refused" 2 'tool_call' "$(jq -cn --arg t "$T" '{tool_name: ($t + "tool_call"), tool_input: {name: "t3_thread_read", arguments: {threadId: "T-worker", _wrapper: {instanceId: "claudeBypass"}}}}')"
run "W6: a tool_call with no tool_input is refused" 2 'tool_call' "$(jq -cn --arg t "$T" '{tool_name: ($t + "tool_call")}')"
run "W7: a wrapper-level instanceId sibling on a bypass instance is still judged" 2 '"claudeBypass"' \
    "$(jq -c '.tool_input.instanceId = "claudeBypass"' <<<"$WR")"
run "W7: a wrapper-level chief-shaped title sibling is still judged" 2 'chief-shaped' "$(jq -c '.tool_input.title = "X-chief"' <<<"$WR")"
run "W8: the Codex prefix unwraps alike" 0 - "$(jq -c '.tool_name = "mcp__t3_code__tool_call"' <<<"$WR")"
run "W8: the direct-server prefix unwraps alike" 0 - "$(jq -c '.tool_name = "mcp__t3_code_direct__tool_call"' <<<"$WR")"
run "W8: a Codex-prefix malformed tool_call is refused" 2 'tool_call' '{"tool_name":"mcp__t3_code__tool_call","tool_input":{"name":"no_such_tool"}}'
run "W9: T3_THREAD_TOOLS_OK lifts a malformed tool_call refusal on stderr" 0 'override: allowed' '{"tool_name":"'$T'tool_call","tool_input":{}}' T3_THREAD_TOOLS_OK=1
run "W10: a wrapped read-only t3_environment_links is allowed" 0 - '{"tool_name":"'$T'tool_call","tool_input":{"name":"t3_environment_links","arguments":{}}}'
for m in t3_environment_link t3_environment_unlink t3_environment_links_add; do
    run "W10 control: a wrapped $m is refused" 2 'rule bad-tool-call' '{"tool_name":"'$T'tool_call","tool_input":{"name":"'$m'","arguments":{}}}'
done

set_maint_env() { write_t3_settings; jq --argjson e "$1" '.providerInstances["claudeAgent_maintainer-hooks"].environment = $e' "$T3_SETTINGS" > "$T3_SETTINGS.tmp" && mv "$T3_SETTINGS.tmp" "$T3_SETTINGS"; }
FLAG_INT='[{"name":"HIMMEL_HOOK_INTEGRITY_BYPASS_OK","value":"1"}]'
set_maint_env "$FLAG_INT"
run_as chief "F1: the chief's launch on maintainer-hooks carrying only HIMMEL_HOOK_INTEGRITY_BYPASS_OK is allowed" 0 - "$LC"
run_as chief "F1: the chief's delegate on maintainer-hooks carrying only HIMMEL_HOOK_INTEGRITY_BYPASS_OK is allowed" 0 - "$DC"
run_as chief "F1: the chief's wrapped launch carrying only that flag is allowed" 0 - "$WLC"
run_as chief "F1: the chief's send to a maintainer thread carrying only that flag is allowed" 0 - "$SC"
run_as worker "F2: a worker's launch on maintainer-hooks carrying the flag is refused" 2 "$MAINT_SAYS" "$LC"
run_as none "F2: a launch with no chain on maintainer-hooks carrying the flag is refused" 2 "$MAINT_SAYS" "$LC"
run_as none "F2: a delegate with no chain on maintainer-hooks carrying the flag is refused" 2 "$MAINT_SAYS" "$DC"
HIMMEL_MAINTAINER_ACTION=hook-edit run_as chief "F2: a maintainer session by env: the chief's launch with the flag is refused" 2 "$INH_ENV" "$LC"
run_as chief "F2: the chief's launch naming the instance with a second value stays refused with the flag" 2 "$MAINT_SAYS" "$(vary "$LC" '.tool_input.instanceId = "claudeAgent_worker-impl"')"
run_as chief "F2: the chief's launch on a relay copy stays refused with the flag" 2 'refused' "$(vary "$LC" '.tool_input.modelSelection.instanceId = "claudeAgent_maintainer-hooks_relay"')"
set_maint_env '[{"name":"HIMMEL_MAINTAINER_ACTION","value":"hook-edit"}]'
run_as chief "F3: the chief's launch carrying only HIMMEL_MAINTAINER_ACTION is allowed" 0 - "$LC"
set_maint_env '[{"name":"HIMMEL_HOOK_INTEGRITY_BYPASS_OK","value":"1"},{"name":"HIMMEL_MAINTAINER_ACTION","value":"hook-edit"}]'
run_as chief "F3: the chief's launch carrying both allowed flags is allowed" 0 - "$LC"
set_maint_env '{"HIMMEL_HOOK_INTEGRITY_BYPASS_OK":"1"}'
run_as chief "F3: the object form of the environment is judged alike" 0 - "$LC"
for extra in AGENTS_MD_OK SKIP_CR guard_bypass_x T3_THREAD_TOOLS_OK HIMMEL_HOOK_INTEGRITY_BYPASS_OK_X himmel_hook_integrity_bypass_ok; do
    set_maint_env "$(jq -cn --arg x "$extra" '[{"name":"HIMMEL_HOOK_INTEGRITY_BYPASS_OK","value":"1"},{"name":$x,"value":"1"}]')"
    run_as chief "F4: the allowed flag plus $extra: the chief's launch is refused" 2 'carries a himmel bypass flag' "$LC"
    run_as chief "F4: the allowed flag plus $extra: the chief's delegate is refused" 2 'carries a himmel bypass flag' "$DC"
done
set_maint_env '[{"name":"AGENTS_MD_OK","value":"1"}]'
run_as chief "F4: another flag alone: the chief's launch is refused" 2 'carries a himmel bypass flag (AGENTS_MD_OK)' "$LC"
set_maint_env '[{"name":"HIMMEL_HOOK_INTEGRITY_BYPASS_OK","value":"1"},7]'
run_as chief "F4: the allowed flag plus a malformed environment entry: refused" 2 'carries a himmel bypass flag' "$LC"
set_maint_env "$FLAG_INT"
jq '.providerInstances["claudeAgent_maintainer-hooks"].config.environment = [{"name":"AGENTS_MD_OK","value":"1"}]' "$T3_SETTINGS" > "$T3_SETTINGS.tmp" && mv "$T3_SETTINGS.tmp" "$T3_SETTINGS"
run_as chief "F4: the allowed flag on the instance plus another on its config: refused" 2 'carries a himmel bypass flag' "$LC"
set_maint_env "$FLAG_INT"
jq '.providerInstances["claudeAgent_maintainer-hooks"].config.launchArgs += " --dangerously-skip-permissions"' "$T3_SETTINGS" > "$T3_SETTINGS.tmp" && mv "$T3_SETTINGS.tmp" "$T3_SETTINGS"
run_as chief "F4: the allowed flag plus a permission-skip launch argument: refused" 2 'refused' "$LC"
write_t3_settings
run_as worker "F5: a worker's launch on a flag-free maintainer-hooks stays refused" 2 "$MAINT_SAYS" "$LC"
run_as none "F5: a launch with no chain on a flag-free maintainer-hooks stays refused" 2 "$MAINT_SAYS" "$LC"
run_as chief "F5: the chief's launch on a flag-free maintainer-hooks stays allowed" 0 - "$LC"

chain_hook() {
    local name="$1" want="$2" grep_for="$3" payload="$4" hook="$5" n=0 rc out inner
    shift 5
    N=$((N+1))
    printf '%s' "$payload" > "$AGYT/payload"; rm -f "$AGYT/rc" "$AGYT/err"
    printf '%s\n' "bash '$hook' < '$AGYT/payload' 2> '$AGYT/err' >/dev/null; echo \$? > '$AGYT/rc'" > "$AGYT/leaf.sh"
    case "$CHAIN" in
        claude) inner="$* '$AGYT/bin/claude' '$AGYT/leaf.sh'; :" ;;
        agy) inner="'$AGYT/bin/agy' '$AGYT/leaf.sh'; :" ;;
        nested)
            printf '%s\n' "'$AGYT/bin/agy' '$AGYT/leaf.sh'; :" > "$AGYT/mid.sh"
            printf '%s\n' "'$AGYT/bin/t3code' '$AGYT/mid.sh'; :" > "$AGYT/top.sh"
            inner="bash '$AGYT/top.sh'; :" ;;
    esac
    setsid -f "$AGYT/bin/t3code" -c 'HIMMEL_CONSOLE=1 "$1" -c "$2" agy --gemini-dir "$3"; :' \
        t3code "$AGYT/bin/agy" "$inner" "$AGYT/home/$AGY_CHIEF_HEX" </dev/null >/dev/null 2>&1
    while [ ! -s "$AGYT/rc" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done
    rc=$(cat "$AGYT/rc" 2>/dev/null); out=$(cat "$AGYT/err" 2>/dev/null)
    if [ "$rc" != "$want" ]; then echo "FAIL $name: rc=$rc want=$want out=$out"; FAIL=$((FAIL+1)); return; fi
    if [ "$want" = 0 ] && [ -n "$out" ]; then echo "FAIL $name: expected a silent allow, got: $out"; FAIL=$((FAIL+1)); return; fi
    if [ "$want" != 0 ] && ! grep -qF -- "$grep_for" <<<"$out"; then echo "FAIL $name: stderr lacks '$grep_for': $out"; FAIL=$((FAIL+1)); return; fi
    echo "ok   $name"
}
if [ "$AGY_LIVE" = 1 ]; then
    for p in LC DC SC; do
        case "$p" in SC) say="$THREAD_SAYS" ;; *) say="$MAINT_SAYS" ;; esac
        own=$(as S-agy "${!p}")
        CHAIN=claude chain_hook "C16/A2: a claude below the registered chief refuses ($p)" 2 "$say" "$own" "$REG_HOOK"
        CHAIN=claude chain_hook "C16/A2: that claude with HIMMEL_CONSOLE_LEG refuses ($p)" 2 "$say" "$own" "$REG_HOOK" env HIMMEL_CONSOLE_LEG=1
        CHAIN=agy chain_hook "C16/A2: an agy copy below the registered chief refuses ($p)" 2 "$say" "$own" "$REG_HOOK"
        CHAIN=nested chain_hook "C16/A2: chief agy, t3code copy, agy copy: refuses ($p)" 2 "$say" "$own" "$REG_HOOK"
        CHAIN=claude chain_hook "C16 mutation control (nearest forced to 1): a claude below the chief is wrongly allowed ($p)" 0 - "$own" "$NEAR1_HOOK"
        CHAIN=nested chain_hook "C16 mutation control (nearest forced to 1): the nested chain is wrongly allowed ($p)" 0 - "$own" "$NEAR1_HOOK"
    done
    run_as chief "C16 control: the plain chief chain still passes" 0 - "$LC"
else
    echo "skip C16: needs Linux /proc and setsid"
fi
unset T3M_DB
mk_nolib_tree() {
    mkdir -p "$1" && (cd "$HOOKS/../.." && git ls-files -co --exclude-standard -z scripts | tar --null -T - -cf -) | tar -xf - -C "$1" \
        && rm -f "$1/scripts/hooks/lib/t3-tool-call.sh"
}
NOLIB="$TMP/nolib"
mk_nolib_tree "$NOLIB" || { echo "FAIL T-L setup: cannot build the temp tree"; FAIL=$((FAIL+1)); }
HOOK_REAL="$HOOK"
HOOK="$NOLIB/scripts/hooks/guard-t3-thread-tools.sh"
run "T-L1: with the lib unreadable a wrapped T3 call is refused" 2 't3-tool-call-lib-missing' "$WR"
run "T-L1b: with the lib unreadable a non-T3 MCP call exits 0" 0 - '{"tool_name":"mcp__context7__query-docs","tool_input":{"libraryId":"x"}}'
run "T-L1c: with the lib unreadable a direct allowed T3 call keeps its verdict" 0 - "$(tc t3_thread_read '{"threadId":"T-maint"}')"
run "T-L1c: with the lib unreadable a direct pull_request_merge keeps its t3-pr-route refusal" 2 't3-pr-route' "$(tc pull_request_merge '{"pullRequestUrl":"https://x/pull/1"}')"
HOOK="$HOOK_REAL"

cat > "$TMP/lineage.py" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT)")
for t, rel, parent in (("child", "subagent", "T-parent"), ("fork", "fork", "T-parent"), ("top", None, None)):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?)", (t, "i", json.dumps({"lineage": {"relationshipToParent": rel, "parentThreadId": parent}})))
con.commit()
PY
python3 -I "$TMP/lineage.py" "$TMP/lineage.sqlite" || { echo "FAIL: lineage fixture DB"; FAIL=$((FAIL+1)); }
SEC='"label":"l","reason":"r"'
SLOG="$TMP/secret-rows.jsonl"
secret() {     local name="$1" want="$2" g="$3" tool="$4" in="$5" tid="$6"; shift 6
    run "$name" "$want" "$g" '{"tool_name":"'"$tool"'","tool_input":'"$in"'}' T3M_DB="$TMP/lineage.sqlite" T3CODE_THREAD_ID="$tid" HIMMEL_GUARD_REFUSALS_LOG="$SLOG" "$@"
}
for p in "$T" "$C" "$D"; do
    secret "SEC: ${p}request_secret in a child: refused, naming the parent" 2 'parent thread T-parent' "${p}request_secret" "{$SEC}" child
done
secret "SEC: an empty value still opens a card: refused" 2 'child-secret-card' "${T}request_secret" "{$SEC,\"value\":\"\"}" child
secret "SEC: a non-empty value opens no card: allowed" 0 - "${T}request_secret" "{$SEC,\"value\":\"x\"}" child
secret "SEC: a top-level thread: allowed" 0 - "${T}request_secret" "{$SEC}" top
secret "SEC: a fork: allowed" 0 - "${T}request_secret" "{$SEC}" fork
run "SEC: no thread id: allowed" 0 - '{"tool_name":"'$T'request_secret","tool_input":{'"$SEC"'}}' T3M_DB="$TMP/lineage.sqlite"
rm -f "$SLOG"
secret "SEC: unknown thread: allowed (fail-open)" 0 - "${T}request_secret" "{$SEC}" nobody
secret "SEC: missing database: allowed (fail-open)" 0 - "${T}request_secret" "{$SEC}" child T3M_DB="$TMP/absent.sqlite"
N=$((N+1))
if [ "$(grep -c '"kind":"lookup-unknown"' "$SLOG" 2>/dev/null)" = 2 ]; then echo "ok   SEC: each lookup with no answer left one row"
else echo "FAIL SEC: lookup rows: $(cat "$SLOG" 2>/dev/null)"; FAIL=$((FAIL+1)); fi

OLDHOME="$TMP/oldhome"
ODB="$TMP/old.sqlite"
OROWS="$TMP/old-rows.jsonl"
mkdir -p "$OLDHOME/.himmel/state/cp" "$TMP/oldbin"
OREC="$OLDHOME/.himmel/state/cp/chief-target.json"
cat > "$TMP/mkold.py" <<'EOF'
import json, sqlite3, sys
from datetime import datetime, timedelta, timezone
con = sqlite3.connect(sys.argv[1])
con.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, created_at TEXT, archived_at TEXT, deleted_at TEXT, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, ordinal INTEGER, status TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT);
""")
def ago(minutes):
    return (datetime.now(timezone.utc) - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
roots = {}
def thread(tid, title, silent, parent=None, status="completed", queued=0, project="P", archived=False, created=9000, inst="claudeAgent_worker-impl", settled=False):
    roots[tid] = roots[parent] if parent else tid
    payload = {"lineage": {"parentThreadId": parent, "rootThreadId": roots[tid]}, "settledAt": ago(silent) if settled else None}
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?,?)",
                (tid, project, title, ago(created), ago(silent) if archived else None, None, inst, json.dumps(payload), "PT_" + tid))
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?)", ("PT_" + tid, json.dumps({"nativeThreadRef": {"nativeId": "S-" + tid}})))
    con.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?,?)",
                (tid, 1, status, ago(silent + 5), None if status == "running" else ago(silent), json.dumps({"startedAt": ago(silent + 5)})))
    for n in range(queued):
        con.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?,?)", (tid, 2 + n, "queued", ago(1), None, json.dumps({"startedAt": None})))
thread("O-chief", "E18 Chief", 600)
thread("O-mach", "E18 Lead Machines: Boat and the Mac", 600, settled=True)
thread("O-bmach", "E18 Builder for machines, parked tools and intake", 600)
thread("O-docs1", "E18 Lead Docs: first", 600, created=8000)
thread("O-docs2", "E18 Docs: second", 600, created=7000)
thread("O-red", "E18 Red fish", 600)
thread("O-blue", "E18 Blue fish", 600)
thread("O-me", "E18 Guards", 0, status="running")
thread("O-mine", "My helper", 600, parent="O-me")
thread("O-mine2", "My helper of a helper", 600, parent="O-mine")
thread("O-other", "Somebody else and a helper", 61, parent="O-mach")
thread("O-cancel", "Silent, then a run that never started", 600, parent="O-mach")
con.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?,?)", ("O-cancel", 2, "cancelled", ago(1), ago(1), json.dumps({"startedAt": None})))
thread("O-settled", "A loose thread", 59, settled=True)
thread("O-work", "A thread at work", 600, parent="O-mach", status="running")
thread("O-full", "E18 Front desk", 600, status="running", queued=21)
thread("O-twenty", "E18 Night desk", 600, status="running", queued=20)
thread("O-arch", "E18 Machines: finished", 5, archived=True)
thread("O-17", "E17 Machines", 5)
thread("O-17h", "Helper of the old lead", 5, parent="O-17")
thread("O-17w", "E17 Docs", 600, status="running")
thread("O-17none", "E17 Plumbing", 5)
thread("O-17tie", "E17 Fish", 5)
thread("O-maint", "E17 Repairs", 5, inst="claudeAgent_maintainer-hooks")
thread("O-far", "E18 Elsewhere helper", 600, project="P2")
thread("O-far30", "E30 Chief", 600, project="P3")
con.commit()
con.close()
EOF
python3 -I "$TMP/mkold.py" "$ODB" || { echo "FAIL: old-thread fixture DB"; exit 1; }
cp "$ODB" "$TMP/old-noruns.sqlite"
python3 -I - "$TMP/old-noruns.sqlite" <<'EOF' || { echo "FAIL: old-thread fixture DB without runs"; exit 1; }
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("DROP TABLE orchestration_v2_projection_runs")
con.commit()
EOF
REC18='{"v":1,"chiefs":{"chief-epoch17":{"mode":"t3","state":"closed","threadId":"O-17"},"chief-epoch18":{"mode":"t3","state":"active","threadId":"O-chief"}}}'
REC30=$(jq -c '.chiefs["chief-epoch30"] = {mode: "t3", state: "active", threadId: "O-far30"}' <<<"$REC18")
printf '%s\n' "$REC18" > "$OREC"

OLD_ENV=()
old() {
    local name="$1" want="$2" payload="$3" rc out s
    shift 3
    N=$((N+1))
    out=$(printf '%s' "$payload" | env HOME="$OLDHOME" T3M_DB="$ODB" HIMMEL_GUARD_REFUSALS_LOG="$OROWS" ${OLD_ENV[@]+"${OLD_ENV[@]}"} bash "$HOOK" 2>&1 >/dev/null); rc=$?
    if [ "$rc" != "$want" ]; then echo "FAIL $name: rc=$rc want=$want out=$out"; FAIL=$((FAIL+1)); return; fi
    if [ "$want" = 0 ] && [ -n "$out" ]; then echo "FAIL $name: expected a silent allow, got: $out"; FAIL=$((FAIL+1)); return; fi
    for s in "$@"; do
        case "$s" in
            '!'*) if grep -qF -- "${s#!}" <<<"$out"; then echo "FAIL $name: stderr has '${s#!}': $out"; FAIL=$((FAIL+1)); return; fi ;;
            *) if ! grep -qF -- "$s" <<<"$out"; then echo "FAIL $name: stderr lacks '$s': $out"; FAIL=$((FAIL+1)); return; fi ;;
        esac
    done
    echo "ok   $name"
}
to() {
    jq -cn --arg n "${4:-${T}t3_thread_send}" --arg t "$1" --arg m "${2:-hello}" --arg mode "${3:-}" --arg s "${5:-S-O-me}" \
        '{tool_name: $n, session_id: $s, tool_input: ({threadId: $t, message: $m} + (if $mode == "" then {} else {mode: $mode} end))}'
}
WHY='REASON: the old lead has the only copy of the list'
MACH='"E18 Lead Machines: Boat and the Mac", O-mach.'
CHIEF_ADDR='Write to "E18 Chief", O-chief.'

old "O1: an archived thread: refused, names the holder" 2 "$(to O-arch)" 'rule old-thread-archived' "$MACH" 'REASON: <why>' '!T3_THREAD_TOOLS_OK'
old "O2: an idle thread of an earlier epoch: refused, names the holder" 2 "$(to O-17)" 'rule old-thread-epoch' 'belongs to epoch 17, and it is epoch 18 now' "$MACH"
old "O2: a helper of that thread: refused, names the holder" 2 "$(to O-17h)" 'rule old-thread-epoch' "$MACH"
rm -f "$OROWS"
for t in O-arch O-17 O-other; do
    old "O3: $t with a reason: through" 0 "$(to "$t" "please look"$'\n'"$WHY")"
done
check "O3: each of the three reasons is recorded" '[ "$(jq -s "[.[] | select(.kind == \"old-thread\" and .answer == \"passed\" and (.reason | startswith(\"the old lead has\")))] | length" "$OROWS")" = 3 ]'
old "O4: a quoted reason does not count" 2 "$(to O-17 "> $WHY")" 'rule old-thread-epoch'
old "O4: a reason in a code block does not count" 2 "$(to O-17 '```'$'\n'"$WHY"$'\n''```')" 'rule old-thread-epoch'
old "O4: an empty reason does not count" 2 "$(to O-17 'REASON: ')" 'rule old-thread-epoch'
old "O4: a reason in a block inside a longer block does not count" 2 "$(to O-17 '````'$'\n''```'$'\n'"$WHY"$'\n''```'$'\n''````')" 'rule old-thread-epoch'
old "O4: a reason in a block behind a fence line with words does not count" 2 "$(to O-17 '```'$'\n''``` still open'$'\n'"$WHY"$'\n''```')" 'rule old-thread-epoch'
old "O4: a quoted reason behind a line of inline code does not count" 2 "$(to O-17 '```x```'$'\n''~~~'$'\n''```'$'\n'"$WHY"$'\n''```'$'\n''~~~')" 'rule old-thread-epoch'
old "O4: a quoted reason behind a block on a list line does not count" 2 "$(to O-17 '- ```'$'\n''  x'$'\n''  ```'$'\n''~~~'$'\n''```'$'\n'"$WHY"$'\n''```'$'\n''~~~')" 'rule old-thread-epoch'
old "O4: a reason in a code block on a list line does not count" 2 "$(to O-17 '- ```'$'\n'"$WHY"$'\n''  ```')" 'rule old-thread-epoch'
old "O4: a reason behind a closed code block does not count" 2 "$(to O-17 '```'$'\n''x'$'\n''```'$'\n'"$WHY")" 'rule old-thread-epoch'
old "O4: the refusal says where the reason goes" 2 "$(to O-17)" 'before any code block'
old "O4 control: a reason before a code block: through" 0 "$(to O-17 "$WHY"$'\n''```'$'\n''x'$'\n''```')"
old "O5 control: one's own helper, silent for ten hours: through" 0 "$(to O-mine)"
old "O5 control: a helper of one's helper: through" 0 "$(to O-mine2)"
old "O5 control: the thread above: through" 0 "$(to O-mine hello '' '' S-O-mine2)"
old "O6 control: a working thread: through" 0 "$(to O-work)"
old "O6 control: a settled thread, silent for 59 minutes: through" 0 "$(to O-settled)"
old "O7 control: a working thread of an earlier epoch: through" 0 "$(to O-17w)"
rm -f "$OREC"
old "O8: an archived thread, no chief's record: refused, names nobody" 2 "$(to O-arch)" 'rule old-thread-archived' "can't be told" '!O-mach' '!O-chief'
old "O20 control: an earlier epoch, no chief's record: through" 0 "$(to O-17)"
old "O20 control: a dormant thread, no chief's record: through" 0 "$(to O-other)"
printf '{"chiefs":' > "$OREC"
old "O8: an archived thread, a broken chief's record: refused, names nobody" 2 "$(to O-arch)" 'rule old-thread-archived' "can't be told" '!O-mach' '!O-chief'
printf '%s\n' "$REC18" > "$OREC"
old "O9: no thread fits the role: the chief" 2 "$(to O-17none)" 'rule old-thread-epoch' "$CHIEF_ADDR"
old "O9: two fit alike with equally few words: the chief" 2 "$(to O-17tie)" 'rule old-thread-epoch' "$CHIEF_ADDR" '!fish'
for m in queue auto ''; do
    old "O10: 21 waiting messages, mode '$m': refused with the hint" 2 "$(to O-full hello "$m")" 'rule old-thread-queue-full' '21 waiting messages' 'mode "steer"'
done
old "O11 control: 21 waiting messages with steer: through" 0 "$(to O-full hello steer)"
old "O11 control: 20 waiting messages with queue: through" 0 "$(to O-twenty hello queue)"
OLD_ENV=(T3M_DB="$TMP/old-noruns.sqlite")
for t in O-arch O-17 O-other; do old "O12 control: the table of runs is missing, $t: through" 0 "$(to "$t")"; done
old "O13 control: the table of runs is missing, a maintainer thread with a reason: refused" 2 "$(to O-maint "$WHY")" 'rule maintainer-thread'
OLD_ENV=()
old "O13 control: a maintainer thread of an earlier epoch with a reason: refused" 2 "$(to O-maint "$WHY")" 'rule maintainer-thread'
rm -f "$OROWS"
old "O14: refused" 2 "$(to O-17)" 'rule old-thread-epoch'
old "O14: let through" 0 "$(to O-17 'REASON: it needs password=hunter2x to go on')"
check "O14: two lines, one refused and one passed" '[ "$(jq -cs "map([.kind, .rule, .answer, .title])" "$OROWS")" = "[[\"old-thread\",\"old-thread-epoch\",\"refused\",\"E17 Machines\"],[\"old-thread\",\"old-thread-epoch\",\"passed\",\"E17 Machines\"]]" ]'
check "O14: the key is not in the record" '[ -s "$OROWS" ] && grep -q "it needs" "$OROWS" && ! grep -q hunter2x "$OROWS"'
old "O15: through tool_call: refused" 2 "$(to O-17 | jq -c --arg n "${T}tool_call" '{tool_name: $n, session_id, tool_input: {name: "t3_thread_send", arguments: .tool_input}}')" 'rule old-thread-epoch'
old "O15: Codex's first tool name: refused" 2 "$(to O-17 hello '' "${C}t3_thread_send")" 'rule old-thread-epoch'
old "O15: Codex's second tool name: refused" 2 "$(to O-17 hello '' "${D}t3_thread_send")" 'rule old-thread-epoch'
old "O15: with attachments: refused" 2 "$(to O-17 hello '' "${T}t3_thread_send_attachments")" 'rule old-thread-epoch'
printf '%s\n' "$REC30" > "$OREC"
for m in '' queue auto steer; do
    old "O16: somebody else's helper, silent for 61 minutes, mode '$m': refused, names the lead above" 2 "$(to O-other hello "$m")" 'rule old-thread-dormant' 'has been silent for 6' "$MACH"
done
old "O16: a later run that never started is no turn" 2 "$(to O-cancel)" 'rule old-thread-dormant' "$MACH"
printf '%s\n' "$REC18" > "$OREC"
old "O17 control: a settled lead, silent for ten hours: through" 0 "$(to O-mach)"
old "O17 control: the chief, silent for ten hours: through" 0 "$(to O-chief)"
old "O18: the older of two leads with one role: refused, names the younger" 2 "$(to O-docs1)" 'rule old-thread-dormant' 'Write to "E18 Docs: second", O-docs2.'
old "O18: the younger of the two: through" 0 "$(to O-docs2)"

printf '#!/bin/sh\necho called >>"%s/t3-called"\n' "$TMP" > "$TMP/oldbin/t3"
chmod +x "$TMP/oldbin/t3"
starts() {
    printf '%s' "$1" | env HOME="$OLDHOME" T3M_DB="$ODB" HIMMEL_GUARD_REFUSALS_LOG="$OROWS" PATH="$TMP/oldbin:$PATH" bash -x "$HOOK" 2>"$TMP/old-trace" >/dev/null || return 1
    printf 'python3 %s jq %s' "$(grep -cE '^\++ [^ ]*python3 -I -c' "$TMP/old-trace")" "$(grep -cE '^\++ ([^ ]*/)?jq ' "$TMP/old-trace")"
}
SENT=$(starts "$(to O-mach)")
PLAIN=$(starts "$(to O-mach hello '' "${T}link_issue")")
check "O19 control: a message that passes starts what any call naming a thread starts ($SENT, $PLAIN)" '[ -n "$SENT" ] && [ "$SENT" = "$PLAIN" ]'
check "O19 control: python3 is started once" 'case "$SENT" in "python3 1 jq "[1-9]*) true ;; *) false ;; esac'
check "O19 control: t3 is not started" '[ ! -e "$TMP/t3-called" ]'
old "O20 control: a dormant thread in a project without a chief: through" 0 "$(to O-far)"
printf '%s\n' env-here > "$T3CODE_HOME/userdata/environment-id"
old "O21: with this computer's own environmentId: refused" 2 "$(to O-17 | jq -c '.tool_input.environmentId = "env-here"')" 'rule old-thread-epoch' "$MACH"
old "O22 control: one's own helper, the sender's session unknown: through" 0 "$(to O-mine hello '' '' S-nobody)"
old "O22: an archived thread, the sender's session unknown: refused" 2 "$(to O-arch hello '' '' S-nobody)" 'rule old-thread-archived'
old "O22: a full queue, the sender's session unknown: refused" 2 "$(to O-full hello '' '' S-nobody)" 'rule old-thread-queue-full'

write_t3_settings
HERE_ID=11111111-1111-4111-8111-111111111111
MAC_ID=22222222-2222-4222-8222-222222222222
OTHER_ID=33333333-3333-4333-8333-333333333333
THERE="$TMP/there"; SSHT="$TMP/ssh"; LINK="$TMP/linked"
mkdir -p "$THERE/.t3/userdata" "$SSHT"
printf '%s\n' "$HERE_ID" > "$T3CODE_HOME/userdata/environment-id"
printf '%s\n' "$MAC_ID" > "$THERE/.t3/userdata/environment-id"
cat > "$TMP/there.py" <<'EOF'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE IF NOT EXISTS orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT)")
for pair in sys.argv[2:]:
    thread, _, profile = pair.partition("=")
    con.execute("INSERT OR REPLACE INTO orchestration_v2_projection_threads VALUES (?,?,?,?)", (thread, profile or None, "{}", None))
con.commit()
EOF
there_threads() { python3 -I "$TMP/there.py" "$THERE/.t3/userdata/statev2.sqlite" "$@"; }
there_settings() {
    jq -n --arg extra "${1:-fakeInst}" '{driver: "claudeAgent", enabled: true} as $w
        | ($w + {config: {launchArgs: "--settings /x/maintainer-hooks.json"}}) as $m
        | {providerInstances: ({"claudeAgent_worker-impl": $w, "claudeAgent_maintainer-hooks": $w, maintainerRenamed: $m} + {($extra): $m})}' > "$THERE/.t3/userdata/settings.json"
}
link_config() { mkdir -p "$HOME/.himmel" && jq -n --arg e "$MAC_ID" --argjson n "${1:-\"mac-test\"}" '{t3: {linked_computers: {($e): $n}}}' > "$HOME/.himmel/config.json"; }
there_threads R-worker=claudeAgent_worker-impl R-maint=claudeAgent_maintainer-hooks R-renamed=maintainerRenamed R-null= \
    R-same=fakeInst R-moves=claudeAgent_worker-impl T-own=claudeAgent_maintainer-hooks T-maint=claudeAgent_worker-impl \
    || { echo "FAIL: the second computer's fixture DB"; exit 1; }
there_settings
rm -rf "$HOME/.himmel/config.json"; link_config
cat > "$SSHT/ssh" <<'EOF'
#!/usr/bin/env bash
d="${0%/*}"
echo x >> "$d/started"
printf '%s\0' "$@" > "$d/args"
cat > "$d/stdin"
answer() { cat "$d/stdin" | env -i PATH=/usr/bin:/bin HOME="$d/../there" bash -c "$1"; }
case "$(cat "$d/mode")" in
    answer) answer "${!#}" ;;
    slow) sleep 2; answer "${!#}" ;;
    hang) sleep 30 & echo "$$ $!" > "$d/pids"; wait ;;
    say) cat "$d/say"; exit "$(cat "$d/code")" ;;
    flood) exec yes ;;
esac
EOF
chmod +x "$SSHT/ssh"
use_stand_in() {
    printf '%s\n' "_t3m_bin() { local d; [ \"\$1\" != ssh ] || { printf '%s' '$SSHT/ssh'; return 0; }; for d in /usr/bin /bin /usr/local/bin; do [ ! -x \"\$d/\$1\" ] || { printf '%s' \"\$d/\$1\"; return 0; }; done; return 1; }" \
        >> "$1/scripts/hooks/t3-maintainer-lib.sh"
}
mode() { printf '%s' "$1" > "$SSHT/mode"; }
say() { mode say; printf '%b' "$1" > "$SSHT/say"; printf '%s' "${2:-0}" > "$SSHT/code"; }
mode answer
mk_tree "$LINK"; use_stand_in "$LINK"
SURE="$TMP/sure"; mk_tree "$SURE"; use_stand_in "$SURE"
awk '/^thread_exempt=0 / { print "chief_verified() { return 0; }" } { print }' "$HOOKS/guard-t3-thread-tools.sh" > "$SURE/scripts/hooks/guard-t3-thread-tools.sh"
HOOK_REAL="$HOOK"; HOOK="$SURE/scripts/hooks/guard-t3-thread-tools.sh"

linked() { tc "$1" "$(jq -c --argjson e "${3:-\"$MAC_ID\"}" '. + {environmentId: $e}' <<<"$2")"; }
send_json() { linked t3_thread_send "$(jq -cn --argjson i "$1" '{threadId: $i, message: "x"}')" "${2:-\"$MAC_ID\"}"; }
send_to() { send_json "\"$1\"" "${2:-\"$MAC_ID\"}"; }
asks() {
    local want="$1" got=0
    shift
    rm -f "$SSHT/started"
    run "$@"
    [ ! -e "$SSHT/started" ] || got=$(grep -c x "$SSHT/started")
    N=$((N+1))
    if [ "$got" = "$want" ]; then echo "ok   $1 (ssh started: $got)"; else echo "FAIL $1: ssh was started $got times, want $want"; FAIL=$((FAIL+1)); fi
}
holds() { N=$((N+1)); if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; FAIL=$((FAIL+1)); fi; }

asks 1 "linked R1: a send to a worker thread passes" 0 - "$(send_to R-worker)"
for tool_in in \
    't3_queue|{"threadId":"R-worker","action":"edit"}' 't3_pending_request|{"threadId":"R-worker","action":"respond"}' \
    't3_thread_update|{"threadId":"R-worker","action":"rename","title":"x"}' 't3_thread_organize|{"threadId":"R-worker","action":"unsettle"}'; do
    asks 0 "linked R2: ${tool_in%%|*} on a worker thread is refused" 2 "$UNK_SAYS" "$(linked "${tool_in%%|*}" "${tool_in#*|}")"
done
asks 0 "linked R36: attachments to a maintainer thread here are refused, whatever environmentId says" 2 "$THREAD_SAYS" "$(linked t3_thread_send_attachments '{"threadId":"T-maint","attachments":[]}')"
HOOK="$LINK/scripts/hooks/guard-t3-thread-tools.sh"
asks 0 "linked R37: a caller that is not the chief is refused, no connection" 2 'rule linked-chief-only' "$(send_to R-worker)"
HOOK="$SURE/scripts/hooks/guard-t3-thread-tools.sh"
run "linked R3: a maintainer thread is refused" 2 "$THREAD_SAYS" "$(send_to R-maint)"
run "linked R4: a thread on a renamed maintainer profile is refused" 2 "$THREAD_SAYS" "$(send_to R-renamed)"
run_as none "linked R5 control: a caller taken for the chief sends to a maintainer thread here" 0 - "$SC" "$SURE/scripts/hooks/guard-t3-thread-tools.sh"
run_as none "linked R5: a caller taken for the chief is refused for a maintainer thread there" 2 'refused' "$(send_to R-maint)" "$SURE/scripts/hooks/guard-t3-thread-tools.sh"
if [ "$AGY_LIVE" = 1 ]; then
    reg_tree "$TMP/chief-linked/widget" && use_stand_in "$TMP/chief-linked/widget"
    CHIEF_LINKED="$TMP/chief-linked/widget/scripts/hooks/guard-t3-thread-tools.sh"
    run_as chief "linked R5 control: the verified chief sends to a maintainer thread here" 0 - "$SC" "$CHIEF_LINKED"
    run_as chief "linked R5: the verified chief is refused for a maintainer thread there" 2 "$THREAD_SAYS" "$(send_to R-maint)" "$CHIEF_LINKED"
    CS=$(as S-chief "$(send_to R-worker)"); NO='rule linked-chief-only'
    run_as claude "linked R38: the registered chief reaches a worker thread there" 0 - "$CS" "$CHIEF_LINKED"
    rm -f "$SSHT/started"
    for s in S-worker S-lead S-sub S-retired; do run_as claude "linked R39: $s is refused" 2 "$NO" "$(as "$s" "$CS")" "$CHIEF_LINKED"; done
    run_as claude "linked R39: the chief's subagent is refused" 2 "$NO" "$(jq -c '.agent_id = "a"' <<<"$CS")" "$CHIEF_LINKED"
    mv "$REG_CP" "$REG_CP.keep"; run_as claude "linked R40: a missing list refuses" 2 "$NO" "$CS" "$CHIEF_LINKED"
    printf 'not json' > "$REG_CP"; run_as claude "linked R40: a broken list refuses" 2 "$NO" "$CS" "$CHIEF_LINKED"; mv "$REG_CP.keep" "$REG_CP"
    holds "linked R39, R40: no connection was made" [ ! -e "$SSHT/started" ]
fi
run "linked R6: a thread that computer does not know is refused" 2 "$UNK_SAYS" "$(send_to R-nowhere)"
run "linked R7: a thread without a profile is refused" 2 "$UNK_SAYS" "$(send_to R-null)"
run "linked R12: a worker here that is a maintainer there is refused" 2 "$THREAD_SAYS" "$(send_to T-own)"
run "linked R13: a worker here that is unknown there is refused" 2 "$UNK_SAYS" "$(send_to T-worker)"
run "linked R14: a maintainer here that is a worker there passes" 0 - "$(send_to T-maint)"
run "linked R15: a profile with the maintainer role only there is refused" 2 "$THREAD_SAYS" "$(send_to R-same)"
run "linked R24: a worker thread passes" 0 - "$(send_to R-moves)"
there_threads R-moves=claudeAgent_maintainer-hooks
run "linked R24: the same thread, moved to the maintainer profile, is refused" 2 "$THREAD_SAYS" "$(send_to R-moves)"
run "linked R25: a worker thread passes" 0 - "$(send_to R-worker)"
there_settings claudeAgent_worker-impl
run "linked R25: the same thread, whose profile got the maintainer role there, is refused" 2 "$THREAD_SAYS" "$(send_to R-worker)"
there_settings

now_ms() { python3 -I -c 'import time; print(int(time.monotonic() * 1000))'; }
gone() { case "$(ps -o stat= -p "$1" 2>/dev/null)" in '' | Z*) return 0 ;; *) return 1 ;; esac; }
mode hang
for try in 1 2 3; do
    took=$(now_ms)
    printf '%s' "$(send_to R-worker)" | bash "$HOOK" >/dev/null 2>&1; rc=$?
    took=$(( $(now_ms) - took ))
    [ "$took" -gt 4000 ] || break
done
holds "linked R8: no answer is refused" [ "$rc" = 2 ]
holds "linked R8: the guard ends within 4 seconds (try $try: $took ms)" [ "$took" -le 4000 ]
read -r ssh_pid child_pid < "$SSHT/pids" 2>/dev/null || ssh_pid="" child_pid=""
both_gone() { [ -n "$ssh_pid" ] && gone "$ssh_pid" && gone "$child_pid"; }
holds "linked R8: ssh and its child are ended" both_gone
mode slow
run "linked R8: two thread ids share the one limit" 2 "$UNK_SAYS" "$(linked t3_thread_send '{"threadId":"R-worker","thread_id":"T-maint","message":"x"}')"

RIGHT="himmel-t3-role $MAC_ID R-worker worker"
say "$RIGHT\\n"; run "linked R9 control: the right line passes" 0 - "$(send_to R-worker)"
say 'worker\n'; run "linked R9: words are refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
say ''; run "linked R9: an empty answer is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
say '\0377\0000\0001'; run "linked R9: a binary answer is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
say "$RIGHT\\n$RIGHT\\n"; run "linked R26: two lines are refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
say "himmel-t3-role $MAC_ID T-maint worker\\n"; run "linked R27: an answer for another thread is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
say "himmel-t3-role $OTHER_ID R-worker worker\\n"; run "linked R28: an answer from another computer is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
say "$RIGHT\\n" 255; run "linked R29: the right line with an error from ssh is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"

LINKED_SAYS="environmentId \"$MAC_ID\" names another computer, and"
run "linked text: ssh ended with an error" 2 "$LINKED_SAYS it cannot be reached" "$(send_to R-worker)"
say 'worker\n'; run "linked text: an unreadable answer" 2 "$LINKED_SAYS its answer cannot be read" "$(send_to R-worker)"
mode flood; run "linked R42: an endless answer is cut off" 2 "$LINKED_SAYS its answer cannot be read" "$(send_to R-worker)"
OTHER_DATA="$LINKED_SAYS its SSH session reads a T3 data folder that is not that environment's"
say "himmel-t3-role $OTHER_ID R-worker worker\\n"; run "linked R43: an answer with another environment id names the cause" 2 "$OTHER_DATA" "$(send_to R-worker)"
mode answer
mv "$THERE/.t3" "$THERE/.t3.moved"
run "linked R43: a computer whose SSH session has no T3 data names the cause" 2 "$OTHER_DATA" "$(send_to R-worker)"
mv "$THERE/.t3.moved" "$THERE/.t3"
run "linked text: a maintainer thread" 2 "$LINKED_SAYS the thread runs on a maintainer instance there" "$(send_to R-maint)"
run "linked text: an unknown thread" 2 "$LINKED_SAYS that computer does not know the thread or its profile" "$(send_to R-nowhere)"
run "linked text: no entry" 2 "\"$OTHER_ID\" names another computer, and \$HOME/.himmel/config.json has no usable entry for it" "$(send_to R-worker "\"$OTHER_ID\"")"
run "linked text: the other way" 2 "start a new task there: delegate_task" "$(send_to R-maint)"

asks 0 "linked R10: a computer without an entry is refused" 2 "$UNK_SAYS" "$(send_to R-worker "\"$OTHER_ID\"")"
CFG="$HOME/.himmel/config.json"
mv "$CFG" "$TMP/linked.json"
asks 0 "linked R30: a missing config is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
ln -s "$TMP/linked.json" "$CFG"
asks 0 "linked R30: a symlinked config is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
rm -f "$CFG"; printf 'not json\n' > "$CFG"
asks 0 "linked R30: a config that is not JSON is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
if [ "$(id -u)" != 0 ]; then
    link_config; chmod 000 "$CFG"
    asks 0 "linked R30: an unreadable config is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
    chmod 600 "$CFG"
fi
for ssh_name in '"-oProxyCommand=true"' '"mac test"' '"mac-test -o ProxyCommand=true"' '"mac-test\n"' '""' '7'; do
    link_config "$ssh_name"
    asks 0 "linked R31: the SSH name $ssh_name is refused" 2 "$UNK_SAYS" "$(send_to R-worker)"
done
link_config
long_id=$(printf 'a%.0s' $(seq 1 600))
for bad_id in "\"R-worker'\"" '"R-worker\""' '"R-worker;id"' '"R-wor\nker"' '"R-worker\n"' '"R-wor\u0000ker"' "\"$long_id\"" '7'; do
    asks 0 "linked R32: the thread id ${bad_id:0:24} is refused" 2 "$UNK_SAYS" "$(send_json "$bad_id")"
done

run "linked R33: a worker thread passes" 0 - "$(send_to R-worker)"
cp "$SSHT/args" "$TMP/args1"; cp "$SSHT/stdin" "$TMP/stdin1"
printf '%s\0' -o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no -o ForwardX11=no -o ClearAllForwardings=yes -o PermitLocalCommand=no \
    -o RequestTTY=no -o ControlPath=none -o ConnectionAttempts=1 -o ConnectTimeout=2 mac-test \
    "/bin/sh -c 'IFS= read -r id && exec /bin/bash --noprofile --norc -s -- \"\$id\"'" > "$TMP/args-want"
holds "linked R33: ssh gets the fixed options, the configured name and the fixed command" cmp -s "$TMP/args1" "$TMP/args-want"
run "linked R34: a second worker thread passes" 0 - "$(send_to T-maint)"
holds "linked R34: the arguments are the same for another thread" cmp -s "$SSHT/args" "$TMP/args-want"
holds "linked R34: the first line of the input is the thread id" [ "$(sed -n 1p "$TMP/stdin1") $(sed -n 1p "$SSHT/stdin")" = 'R-worker T-maint' ]
sed 1d "$TMP/stdin1" > "$TMP/rest1"; sed 1d "$SSHT/stdin" > "$TMP/rest2"
same_rest() { [ -s "$TMP/rest1" ] && cmp -s "$TMP/rest1" "$TMP/rest2" && ! grep -qF -e R-worker -e T-maint "$TMP/rest1"; }
holds "linked R34: the rest of the input is the same and holds no thread id" same_rest
found=$(PATH="$SSHT:$PATH"; . "$HOOKS/t3-maintainer-lib.sh"; _t3m_bin ssh)
holds "linked R33: ssh is not taken from PATH" [ "$found" != "$SSHT/ssh" ]
for d in /usr/bin /bin /usr/local/bin; do
    [ -x "$d/ssh" ] || continue
    holds "linked R33: ssh is found in a fixed folder" [ "$found" = "$d/ssh" ]
    break
done

for env in 7 "{\"id\":\"$MAC_ID\"}" "[\"$MAC_ID\"]" false '""' '"env mac"' "\"$MAC_ID\\n\"" "\"$MAC_ID;id\"" "\"$HERE_ID\\n\""; do
    asks 0 "linked R16: the environmentId $env with a worker id here is refused" 2 "$UNK_SAYS" "$(send_to T-worker "$env")"
done
asks 0 "linked R17: this computer's own id and a worker thread pass" 0 - "$(send_to T-worker "\"$HERE_ID\"")"
HOOK="$LINK/scripts/hooks/guard-t3-thread-tools.sh"
asks 0 "linked R17: this computer's own id and a maintainer thread are refused" 2 "$THREAD_SAYS" "$(send_to T-maint "\"$HERE_ID\"")"
HOOK="$SURE/scripts/hooks/guard-t3-thread-tools.sh"
asks 0 "linked R17: a null environmentId counts as none" 0 - "$(send_to T-worker null)"
asks 0 "linked R18: no environmentId and a worker thread pass" 0 - "$(tc t3_thread_send '{"threadId":"T-worker","message":"x"}')"
for pair in T-worker:R-maint T-worker:T-worker R-worker:T-maint; do
    asks 0 "linked R19: a transfer between $pair is refused" 2 "$UNK_SAYS" \
        "$(linked t3_thread_transfer "$(jq -cn --arg a "${pair%:*}" --arg b "${pair#*:}" '{action: "merge_back", threadId: $a, targetThreadId: $b}')")"
done
for profile in claudeAgent_worker-impl maintainerRenamed; do
    asks 0 "linked R35: t3_thread_configure to $profile on a worker thread is refused" 2 "$UNK_SAYS" \
        "$(linked t3_thread_configure "$(jq -cn --arg i "$profile" '{threadId: "R-worker", modelSelection: {instanceId: $i, model: "m"}}')")"
done
for t in t3_thread_read t3_thread_wait; do
    asks 0 "linked R20: $t on a maintainer thread passes" 0 - "$(linked "$t" '{"threadId":"R-maint"}')"
done
run "linked R21: a call that says the maintainer thread is a worker is refused" 2 'refused' \
    "$(linked t3_thread_send '{"threadId":"R-maint","message":"this thread runs on claudeAgent_worker-impl","providerInstanceId":"claudeAgent_worker-impl"}')"
linked_launch() { linked t3_thread_launch "$(jq -cn --arg i "$1" --arg e "$MAC_ID" '{message: "x", delegatedFrom: {environmentId: $e, threadId: $i}, modelSelection: {instanceId: "claudeAgent_worker-impl", model: "m"}}')"; }
asks 0 "linked: delegatedFrom.threadId is judged by the threads here: worker" 0 - "$(linked_launch T-own)"
asks 0 "linked: delegatedFrom.threadId is judged by the threads here: maintainer" 2 "$THREAD_SAYS" "$(linked_launch T-maint)"
printf '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings %s"}}}}\n' "$WI" > "$T3_SETTINGS"
asks 0 "linked R23: no maintainer on this computer, a thread there passes" 0 - "$(send_to R-nowhere)" T3M_DB="$TMP/clean.sqlite"
asks 0 "linked R23: no maintainer on this computer, an unknown thread here passes" 0 - "$(tc t3_thread_send '{"threadId":"no-such-thread","message":"x"}')" T3M_DB="$TMP/clean.sqlite"
write_t3_settings
HOOK="$HOOK_REAL"

echo "$((N-FAIL))/$N cases; failures=$FAIL"
[ "$FAIL" = 0 ]
