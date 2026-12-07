#!/usr/bin/env bash
# shellcheck disable=SC2016 # the row checks hand check() their conditions as single-quoted strings it evals
set -uo pipefail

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

PIH="$TMP/pihome" PIS="$TMP/pi/userdata/settings.json"
mkdir -p "$PIH" "$TMP/pi/userdata"
printf '{"providerInstances":{}}\n' > "$PIS"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/agy-none.sh"
N=$((N+1))
if ! command -v node >/dev/null 2>&1; then
    echo "FAIL S8: node is not on PATH, so the real emitter cannot run"; FAIL=$((FAIL+1))
elif ! env -u T3_PI_RESOLVER -u T3_PI_EMPTY_OK HOME="$PIH" T3_PI_PROFILES=worker-impl,worker-docs,operator T3_PI_AGY_PROFILES="$TMP/agy-none.sh" \
        bash "$HOOKS/../t3/provider-instances.sh" --apply --settings-file "$PIS" >"$TMP/pi.out" 2>&1; then
    echo "FAIL S8: the real emitter failed: $(tail -n 3 "$TMP/pi.out")"; FAIL=$((FAIL+1))
elif ! jq -e '[.providerInstances[] | select(.driver == "claudeAgent") | .config.launchArgs | select(test("--mcp-config"))] | length > 0' "$PIS" >/dev/null 2>&1; then
    echo "FAIL S8: no emitted instance carries an --mcp-config file"; FAIL=$((FAIL+1))
else
    echo "ok   S8: the real emitter wrote its instances"
    for id in $(jq -r '.providerInstances | to_entries[] | select(.value.driver == "claudeAgent") | .key' "$PIS"); do
        run "S8: the emitted $id: allowed" 0 - "$(from_to codex "$id")" T3CODE_HOME="$TMP/pi"
    done
    sed -n '/^# add to \.t3\.instance_narrow /,$p' "$TMP/pi.out" | grep -x '[A-Za-z0-9._-]*' \
        | jq -R . | jq -sc '{t3: {instance_narrow: .}}' > "$HOME/.himmel/config.json"
    for id in codex claudeAgent; do
        run "S8: narrowed to the printed list, delegate_task to the built-in $id: allowed" 0 - \
            '{"tool_name":"'"$T"'delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"'"$id"'"}}}' T3CODE_HOME="$TMP/pi"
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

mkdir -p "$TMP/regtree/hooks" "$TMP/regtree/himmelctl/lib"
cp "$HOOK" "$TMP/regtree/hooks/guard-t3-thread-tools.sh"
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
run "row: a secret-bearing bypass instance still refuses" 2 '"secretEnv"' "$(from_to codex secretEnv)"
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
cp "$(command -v bash)" "$AGYT/bin/agy"
cp "$(command -v bash)" "$AGYT/bin/t3code"
AGY_LIVE=0
[ "$(uname)" = Linux ] && [ -r /proc/self/status ] && command -v setsid >/dev/null 2>&1 && AGY_LIVE=1
run_as() {
    local kind="$1" name="$2" want="$3" grep_for="$4" payload="$5" hook="${6:-$HOOK}" rc out n=0
    if [ "$kind" = chief ] && [ "$AGY_LIVE" != 1 ]; then echo "skip $name: needs Linux /proc and setsid"; return; fi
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
mkdir -p "$NOGATE/scripts/hooks" "$NOGATE/scripts/himmelctl" "$NOGATE/scripts"
cp -R "$HOOKS/../lib" "$NOGATE/scripts/lib"
cp -R "$HOOKS/../himmelctl/lib" "$NOGATE/scripts/himmelctl/lib"
cp -R "$HOOKS/../harnesses" "$NOGATE/scripts/harnesses"
cp "$HOOK" "$NOGATE/scripts/hooks/guard-t3-thread-tools.sh"
rm -f "$NOGATE/scripts/lib/go-gate.sh"
for payload_name in INH_LAUNCH INH_DELEGATE INH_CREATE INH_SCHEDULE; do
    run_as none "a scratch anchor without go-gate.sh refuses $payload_name from any caller" 2 "go-gate.sh" "${!payload_name}" "$NOGATE/scripts/hooks/guard-t3-thread-tools.sh"
done
echo "$((N-FAIL))/$N cases; failures=$FAIL"
[ "$FAIL" = 0 ]
