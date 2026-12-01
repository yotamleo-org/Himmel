#!/usr/bin/env bash
# Tests for guard-subagent-model.sh: a missing model
# is a DENY for every subagent_type except fork, the SUBAGENT_MODEL_OK=1 escape
# hatch, and fail-open on malformed input.
#
# Usage: bash scripts/hooks/test-guard-subagent-model.sh
#
# Platform guard: any POSIX bash 3.2+. Pure bash + jq over a temp sandbox; it
# exercises the bash hook above, so it runs wherever that hook runs.
set -uo pipefail

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline; see test-guard-implementor-dispatch.sh's identical helper for the
# SIGPIPE-under-pipefail rationale.
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/guard-subagent-model.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

# Resolve bash ONCE from the suite's own unmodified PATH, before the
# missing-jq case hands `env` a narrowed one — an env-relative "bash" would
# otherwise be resolved through the NARROWED PATH it is about to test with,
# which can make bash itself unfindable (127) rather than exercising the
# hook's own jq-missing fail-open path. Same lesson as
# test-guard-implementor-dispatch.sh's BASH_ABS.
BASH_ABS=$(command -v bash)
[ -n "$BASH_ABS" ] || { echo "FATAL: cannot resolve bash on PATH" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/himmel-subagent-model-guard.XXXXXX")"
[ -n "$TMP" ] || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "ok   $label (rc=$actual)"
        pass=$((pass + 1))
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        fail=$((fail + 1))
    fi
}

assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F "$needle"; then
        echo "ok   $label"
        pass=$((pass + 1))
    else
        echo "FAIL $label — missing '$needle'"
        echo "  actual: $haystack"
        fail=$((fail + 1))
    fi
}

assert_empty() {
    local label="$1" actual="$2"
    if [ -z "$actual" ]; then
        echo "ok   $label"
        pass=$((pass + 1))
    else
        echo "FAIL $label — expected empty, got: $actual"
        fail=$((fail + 1))
    fi
}

payload() {
    # payload <subagent_type> <model> [prompt]  (type and model may be empty strings)
    jq -nc --arg st "$1" --arg m "$2" --arg p "${3:-p}" \
        '{tool_name:"Agent",session_id:"sess-test",tool_use_id:"toolu_test",tool_input:{subagent_type:$st,description:"d",prompt:$p,model:$m}}'
}

payload_no_model_field() {
    jq -nc --arg st "$1" --arg p "${2:-p}" \
        '{tool_name:"Agent",session_id:"sess-test",tool_use_id:"toolu_test",tool_input:{subagent_type:$st,description:"d",prompt:$p}}'
}

payload_no_subagent_field() {
    jq -nc --arg m "$1" --arg p "${2:-p}" \
        '{tool_name:"Agent",session_id:"sess-test",tool_use_id:"toolu_test",tool_input:{description:"d",prompt:$p,model:$m}}'
}

payload_model_null() {
    # payload_model_null <subagent_type> [prompt] — model is a genuine JSON null
    jq -nc --arg st "$1" --arg p "${2:-p}" \
        '{tool_name:"Agent",session_id:"sess-test",tool_use_id:"toolu_test",tool_input:{subagent_type:$st,description:"d",prompt:$p,model:null}}'
}

payload_subagent_null() {
    # payload_subagent_null <model> [prompt] — subagent_type is a genuine JSON null
    jq -nc --arg m "$1" --arg p "${2:-p}" \
        '{tool_name:"Agent",session_id:"sess-test",tool_use_id:"toolu_test",tool_input:{subagent_type:null,description:"d",prompt:$p,model:$m}}'
}

payload_full() {
    jq -nc --arg st "$1" --arg m "$2" --arg e "$3" --arg p "$4" --arg c "${5:-}" \
        '{tool_name:"Agent",session_id:"sess-test",tool_use_id:"toolu_test",tool_input:({description:"d",prompt:$p}
          + (if $st != "" then {subagent_type:$st} else {} end) + (if $m != "" then {model:$m} else {} end)
          + (if $e != "" then {effort:$e} else {} end))} + (if $c != "" then {cwd:$c} else {} end)'
}

run_hook() {
    local name="$1" json="$2"; shift 2
    # env without -i inherits the operator's ambient environment. Pin every knob
    # the hook reads to its off baseline BEFORE "$@" so an exported value can never
    # leak into a case that doesn't ask for it; a later assignment in "$@" wins.
    printf '%s' "$json" | env -u ROUTE_GUARD_OK -u HIMMEL_ROUTE_EFFORT_FIELD -u HIMMEL_ROUTE_TRUST -u HIMMEL_ROUTE_CLASS -u HIMMEL_ROUTE_TICKET -u HIMMEL_ROUTE_LEG -u HIMMEL_USAGE_STORE -u CLAUDE_CODE_EFFORT_LEVEL HIMMEL_ROUTE_LEDGER="$TMP/ledger.jsonl" SUBAGENT_MODEL_OK=0 "$@" "$BASH_ABS" "$HOOK" >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}

combined_output() {
    cat "$TMP/out-$1" "$TMP/err-$1" 2>/dev/null
}

echo "=== deny cases: any subagent_type but fork, no model ==="

RC1=$(run_hook gp-no-model "$(payload general-purpose '')")
assert_rc "general-purpose with empty model is DENIED (rc=2)" 2 "$RC1"
assert_contains "deny names general-purpose" "general-purpose" "$(cat "$TMP/err-gp-no-model")"
assert_contains "deny tells the operator to pass a model" "explicit model" "$(cat "$TMP/err-gp-no-model")"
assert_contains "deny points at /lanes" "/lanes" "$(cat "$TMP/err-gp-no-model")"
assert_contains "deny names the bypass" "SUBAGENT_MODEL_OK=1" "$(cat "$TMP/err-gp-no-model")"
assert_contains "deny emits a structured deny decision" '"permissionDecision":"deny"' "$(cat "$TMP/out-gp-no-model")"

RC1B=$(run_hook gp-no-model-field "$(payload_no_model_field general-purpose)")
assert_rc "general-purpose with model field entirely absent is DENIED (rc=2)" 2 "$RC1B"

RC1C=$(run_hook gp-whitespace-model "$(payload general-purpose '   ')")
assert_rc "general-purpose with whitespace-only model is DENIED (rc=2)" 2 "$RC1C"

RC1D=$(run_hook no-subagent-no-model "$(payload_no_subagent_field '')")
assert_rc "no subagent_type + no model is DENIED (rc=2)" 2 "$RC1D"

RC1E=$(run_hook explore-no-model "$(payload Explore '')")
assert_rc "typed agent (Explore) with no model is DENIED (rc=2)" 2 "$RC1E"
assert_contains "typed deny names the type" "Explore" "$(cat "$TMP/err-explore-no-model")"

RC1F=$(run_hook judge-ro-no-model "$(payload judge-ro '')")
assert_rc "typed agent (judge-ro) with no model is DENIED (rc=2)" 2 "$RC1F"

RC1G=$(run_hook plugin-agent-no-model "$(payload_no_model_field example-plugin:reviewer)")
assert_rc "plugin-namespaced agent with no model is DENIED (rc=2)" 2 "$RC1G"

# an explicit JSON null model is the same as an omitted one.
NULL_MODEL=$(jq -nc '{tool_name:"Agent",session_id:"s",tool_input:{subagent_type:"Explore",model:null}}')
RC1H=$(run_hook null-model "$NULL_MODEL")
assert_rc "explicit null model is DENIED like an omitted one (rc=2)" 2 "$RC1H"

echo ""
echo "=== explicit JSON null counts as no model (trips, not fail-open) ==="

RC1I=$(run_hook gp-model-null "$(payload_model_null general-purpose)")
assert_rc "general-purpose with model null is DENIED (rc=2)" 2 "$RC1I"
assert_contains "model-null deny names general-purpose" "general-purpose" "$(cat "$TMP/err-gp-model-null")"
assert_contains "model-null deny emits a structured deny decision" '"permissionDecision":"deny"' "$(cat "$TMP/out-gp-model-null")"

RC1J=$(run_hook subagent-null-no-model "$(payload_subagent_null '')")
assert_rc "subagent_type null + empty model is DENIED (rc=2)" 2 "$RC1J"
assert_contains "subagent_type-null deny names the no-type shape" "<no-subagent_type>" "$(cat "$TMP/err-subagent-null-no-model")"

SUBAGENT_NULL_NO_MODEL_FIELD=$(jq -nc '{tool_name:"Agent",session_id:"s",tool_input:{subagent_type:null,description:"d",prompt:"p"}}')
RC1K=$(run_hook subagent-null-model-absent "$SUBAGENT_NULL_NO_MODEL_FIELD")
assert_rc "subagent_type null + model absent is DENIED (rc=2)" 2 "$RC1K"

BOTH_NULL=$(jq -nc '{tool_name:"Agent",session_id:"s",tool_input:{subagent_type:null,model:null}}')
RC1L=$(run_hook both-null "$BOTH_NULL")
assert_rc "both subagent_type and model null is DENIED (rc=2)" 2 "$RC1L"

RC1M=$(run_hook fork-model-null "$(payload_model_null fork)")
assert_rc "fork with model null is allowed (rc=0)" 0 "$RC1M"
assert_empty "fork with model null: no output" "$(combined_output fork-model-null)"

RC1N=$(run_hook gp-model-null-override "$(payload_model_null general-purpose $'ROUTE: research\nx')" SUBAGENT_MODEL_OK=1)
assert_rc "SUBAGENT_MODEL_OK=1 lets a model-null dispatch through (rc=0)" 0 "$RC1N"

RC1O=$(run_hook subagent-null-with-model "$(payload_subagent_null sonnet $'ROUTE: research\nx')")
assert_rc "subagent_type null WITH a model is silent (rc=0)" 0 "$RC1O"
assert_empty "subagent_type null with model: no output" "$(combined_output subagent-null-with-model)"

echo ""
echo "=== no-deny cases ==="

RC3=$(run_hook gp-with-model "$(payload general-purpose sonnet $'ROUTE: research\nx')")
assert_rc "general-purpose WITH a model is silent (rc=0)" 0 "$RC3"
assert_empty "general-purpose with model: no output" "$(combined_output gp-with-model)"

RC4=$(run_hook specialist-with-model "$(payload Explore sonnet)")
assert_rc "typed agent WITH a model is silent (rc=0)" 0 "$RC4"
assert_empty "typed agent with model: no output" "$(combined_output specialist-with-model)"

RC4B=$(run_hook fork-no-model "$(payload fork '')")
assert_rc "fork with no model is allowed (rc=0)" 0 "$RC4B"
assert_empty "fork with no model: no output" "$(combined_output fork-no-model)"

RC4C=$(run_hook fork-no-model-field "$(payload_no_model_field fork)")
assert_rc "fork with model field absent is allowed (rc=0)" 0 "$RC4C"

RC4D=$(run_hook fork-with-model "$(payload fork opus)")
assert_rc "fork with an explicit model is allowed (rc=0)" 0 "$RC4D"

echo ""
echo "=== haiku is a leaf (a Haiku child on a type that keeps the Agent tool) ==="

RC20=$(run_hook gp-haiku "$(payload general-purpose haiku)")
assert_rc "general-purpose + haiku is DENIED (rc=2)" 2 "$RC20"
assert_contains "haiku deny points at haiku-worker" "haiku-worker" "$(cat "$TMP/err-gp-haiku")"
assert_contains "haiku deny names the shape" "general-purpose/haiku" "$(cat "$TMP/err-gp-haiku")"
assert_contains "haiku deny emits a structured deny decision" '"permissionDecision":"deny"' "$(cat "$TMP/out-gp-haiku")"

RC21=$(run_hook gp-haiku-full-id "$(payload general-purpose claude-haiku-5-5)")
assert_rc "general-purpose + claude-haiku-5-5 is DENIED (rc=2)" 2 "$RC21"

RC22=$(run_hook claude-haiku "$(payload claude haiku)")
assert_rc "claude + haiku is DENIED (rc=2)" 2 "$RC22"

RC23=$(run_hook untyped-haiku "$(payload_no_subagent_field haiku)")
assert_rc "no subagent_type + haiku is DENIED (rc=2)" 2 "$RC23"
assert_contains "untyped haiku deny names the no-type shape" "<no-subagent_type>/haiku" "$(cat "$TMP/err-untyped-haiku")"

RC24=$(run_hook empty-type-haiku "$(payload '' claude-haiku-5-5)")
assert_rc "empty subagent_type + claude-haiku-5-5 is DENIED (rc=2)" 2 "$RC24"

RC25=$(run_hook null-type-haiku "$(payload_subagent_null haiku)")
assert_rc "subagent_type null + haiku is DENIED (rc=2)" 2 "$RC25"

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
mkdir -p "$TMP/empty-home"
REPO_DEFS=(CLAUDE_PROJECT_DIR="$REPO_ROOT" HOME="$TMP/empty-home")
for def in haiku-worker edit-runner; do
    have=1; [ -f "$REPO_ROOT/.claude/agents/$def.md" ] && have=0
    assert_rc "the repository defines $def" 0 "$have"
done

RC26=$(run_hook haiku-worker "$(payload haiku-worker haiku)" "${REPO_DEFS[@]}")
assert_rc "haiku-worker + haiku is allowed (rc=0)" 0 "$RC26"
assert_empty "haiku-worker + haiku: no output" "$(combined_output haiku-worker)"

RC27=$(run_hook edit-runner-haiku "$(payload edit-runner haiku)" "${REPO_DEFS[@]}")
assert_rc "edit-runner (no Agent tool) + haiku is allowed (rc=0)" 0 "$RC27"
assert_empty "edit-runner + haiku: no output" "$(combined_output edit-runner-haiku)"

RC28=$(run_hook fork-haiku "$(payload fork haiku)")
assert_rc "fork + haiku is allowed (fork ignores model) (rc=0)" 0 "$RC28"

RC29=$(run_hook gp-sonnet-leaf "$(payload general-purpose sonnet $'ROUTE: research\nx')")
assert_rc "general-purpose + sonnet stays allowed (rc=0)" 0 "$RC29"

RC30=$(run_hook gp-haiku-override "$(payload general-purpose haiku $'ROUTE: extract\nx')" SUBAGENT_MODEL_OK=1)
assert_rc "SUBAGENT_MODEL_OK=1 lets general-purpose + haiku through (rc=0)" 0 "$RC30"

PROJ="$TMP/proj"; UHOME="$TMP/uhome"
mkdir -p "$PROJ/.claude/agents" "$UHOME/.claude/agents"
printf -- '---\nname: inherits-all\nmodel: haiku\n---\nbody\n' > "$PROJ/.claude/agents/inherits-all.md"
printf -- '---\nname: lists-agent\ntools: Read, Agent\n---\nbody\n' > "$PROJ/.claude/agents/lists-agent.md"
printf -- '---\nname: no-agent\ntools: Read, Bash\n---\nbody\n' > "$PROJ/.claude/agents/no-agent.md"
printf -- '---\nname: drops-agent\ndisallowedTools: Agent\n---\nbody\n' > "$PROJ/.claude/agents/drops-agent.md"
printf -- '---\nname: user-inherits\n---\nbody\n' > "$UHOME/.claude/agents/user-inherits.md"
DEFS=(CLAUDE_PROJECT_DIR="$PROJ" HOME="$UHOME")

RC31=$(run_hook def-inherits "$(payload inherits-all haiku)" "${DEFS[@]}")
assert_rc "project agent with no tools line (inherits Agent) + haiku is DENIED (rc=2)" 2 "$RC31"
assert_contains "inherited-Agent deny names the type" "inherits-all/haiku" "$(cat "$TMP/err-def-inherits")"
RC32=$(run_hook def-lists "$(payload lists-agent haiku)" "${DEFS[@]}")
assert_rc "project agent whose tools list Agent + haiku is DENIED (rc=2)" 2 "$RC32"
RC33=$(run_hook def-user "$(payload user-inherits claude-haiku-5-5)" "${DEFS[@]}")
assert_rc "user-scope agent with no tools line + haiku is DENIED (rc=2)" 2 "$RC33"
RC34=$(run_hook def-no-agent "$(payload no-agent haiku)" "${DEFS[@]}")
assert_rc "project agent whose tools omit Agent + haiku is allowed (rc=0)" 0 "$RC34"
RC35=$(run_hook def-drops "$(payload drops-agent haiku)" "${DEFS[@]}")
assert_rc "project agent with disallowedTools Agent + haiku is allowed (rc=0)" 0 "$RC35"
RC36=$(run_hook def-unknown "$(payload some-plugin:agent haiku)" "${DEFS[@]}")
assert_rc "a type with no readable definition + haiku is allowed (rc=0)" 0 "$RC36"
RC37=$(run_hook def-inherits-sonnet "$(payload inherits-all sonnet)" "${DEFS[@]}")
assert_rc "project agent that inherits Agent + sonnet stays allowed (rc=0)" 0 "$RC37"

printf -- '---\nname: yaml-list\ntools:\n  - Read\n  - Agent\n---\nbody\n' > "$PROJ/.claude/agents/yaml-list.md"
printf -- '---\nname: quoted\ntools: "Read, Agent"\n---\nbody\n' > "$PROJ/.claude/agents/quoted.md"
printf -- '---\nname: comment-drop\ndisallowedTools: Bash # Agent stays enabled\n---\nbody\n' > "$PROJ/.claude/agents/comment-drop.md"
printf -- '---\nname: renamed\n---\nbody\n' > "$PROJ/.claude/agents/file-stem.md"
printf -- '---\nname: yaml-drop\ndisallowedTools:\n  - Agent\n---\nbody\n' > "$PROJ/.claude/agents/yaml-drop.md"
RC38=$(run_hook def-yaml-list "$(payload yaml-list haiku)" "${DEFS[@]}")
assert_rc "project agent listing Agent as a YAML list item + haiku is DENIED (rc=2)" 2 "$RC38"
RC39=$(run_hook def-quoted "$(payload quoted haiku)" "${DEFS[@]}")
assert_rc "project agent with a quoted tools value naming Agent + haiku is DENIED (rc=2)" 2 "$RC39"
RC40=$(run_hook def-comment "$(payload comment-drop haiku)" "${DEFS[@]}")
assert_rc "a comment naming Agent on disallowedTools does not drop it: + haiku is DENIED (rc=2)" 2 "$RC40"
RC41=$(run_hook def-renamed "$(payload renamed haiku)" "${DEFS[@]}")
assert_rc "an agent found by its name: field, not its file name, + haiku is DENIED (rc=2)" 2 "$RC41"
RC42=$(run_hook def-yaml-drop "$(payload yaml-drop haiku)" "${DEFS[@]}")
assert_rc "project agent dropping Agent as a YAML list item + haiku is allowed (rc=0)" 0 "$RC42"

printf -- '---\nname: hyphen-drop\ndisallowedTools: mcp__example__run-Agent\n---\nbody\n' > "$PROJ/.claude/agents/hyphen-drop.md"
printf -- '---\nname: col1-list\ntools:\n- Read\n- Agent\n---\nbody\n' > "$PROJ/.claude/agents/col1-list.md"
printf -- '---\nname: tab-sep\ntools:\tRead,\tAgent\n---\nbody\n' > "$PROJ/.claude/agents/tab-sep.md"
RC43=$(run_hook def-hyphen "$(payload hyphen-drop haiku)" "${DEFS[@]}")
assert_rc "a disallowed tool whose name merely ends in -Agent does not drop Agent: + haiku is DENIED (rc=2)" 2 "$RC43"
RC44=$(run_hook def-col1 "$(payload col1-list haiku)" "${DEFS[@]}")
assert_rc "project agent listing Agent as an unindented YAML list item + haiku is DENIED (rc=2)" 2 "$RC44"
RC45=$(run_hook def-tab "$(payload tab-sep haiku)" "${DEFS[@]}")
assert_rc "project agent with tab-separated tools naming Agent + haiku is DENIED (rc=2)" 2 "$RC45"

printf -- '---\nname: wrapped-flow\ntools: [Read,\n  Agent]\n---\nbody\n' > "$PROJ/.claude/agents/wrapped-flow.md"
printf -- '---\nname: wrapped-plain\ntools: Read,\n  Agent\n---\nbody\n' > "$PROJ/.claude/agents/wrapped-plain.md"
printf -- '---\nname: block-scalar\ntools: >-\n  Read, Agent\n---\nbody\n' > "$PROJ/.claude/agents/block-scalar.md"
printf -- '---\nname: comment-between\ntools:\n  - Read\n# a note\n  - Agent\n---\nbody\n' > "$PROJ/.claude/agents/comment-between.md"
printf -- '---\nname: dash-key\ndisallowedTools: Bash\n-notes:\n  - Agent\n---\nbody\n' > "$PROJ/.claude/agents/dash-key.md"
RC46=$(run_hook def-wrapped-flow "$(payload wrapped-flow haiku)" "${DEFS[@]}")
assert_rc "a flow sequence wrapped over two lines naming Agent + haiku is DENIED (rc=2)" 2 "$RC46"
RC47=$(run_hook def-wrapped-plain "$(payload wrapped-plain haiku)" "${DEFS[@]}")
assert_rc "a plain scalar wrapped over two lines naming Agent + haiku is DENIED (rc=2)" 2 "$RC47"
RC48=$(run_hook def-block-scalar "$(payload block-scalar haiku)" "${DEFS[@]}")
assert_rc "a folded block scalar naming Agent + haiku is DENIED (rc=2)" 2 "$RC48"
RC49=$(run_hook def-comment-between "$(payload comment-between haiku)" "${DEFS[@]}")
assert_rc "a column-1 comment between tools items does not end the list: + haiku is DENIED (rc=2)" 2 "$RC49"
RC50=$(run_hook def-dash-key "$(payload dash-key haiku)" "${DEFS[@]}")
assert_rc "an Agent item under a later -notes: key does not drop Agent: + haiku is DENIED (rc=2)" 2 "$RC50"

mkdir -p "$PROJ/.claude/agents/review/deep"
printf -- '---\nname: star-tools\ntools: "*"\n---\nbody\n' > "$PROJ/.claude/agents/star-tools.md"
printf -- "---\nname: star-list\ntools: ['*']\n---\nbody\n" > "$PROJ/.claude/agents/star-list.md"
printf -- '---\nname: nested-inherits\n---\nbody\n' > "$PROJ/.claude/agents/review/deep/nested.md"
printf -- '---\nname: nested-safe\ntools: Read\n---\nbody\n' > "$PROJ/.claude/agents/review/safe.md"
printf -- '---\nname: hash-quoted\ntools: "Read, Bash(echo #1), Agent"\n---\nbody\n' > "$PROJ/.claude/agents/hash-quoted.md"
RC51=$(run_hook def-star "$(payload star-tools haiku)" "${DEFS[@]}")
assert_rc "tools \"*\" grants every tool, Agent included: + haiku is DENIED (rc=2)" 2 "$RC51"
RC52=$(run_hook def-star-list "$(payload star-list haiku)" "${DEFS[@]}")
assert_rc "tools ['*'] grants every tool, Agent included: + haiku is DENIED (rc=2)" 2 "$RC52"
RC53=$(run_hook def-nested "$(payload nested-inherits haiku)" "${DEFS[@]}")
assert_rc "a definition in a subfolder of .claude/agents that keeps Agent + haiku is DENIED (rc=2)" 2 "$RC53"
RC54=$(run_hook def-nested-safe "$(payload nested-safe haiku)" "${DEFS[@]}")
assert_rc "a definition in a subfolder whose tools omit Agent + haiku is allowed (rc=0)" 0 "$RC54"
RC55=$(run_hook def-hash-quoted "$(payload hash-quoted haiku)" "${DEFS[@]}")
assert_rc "a # inside a quoted tools value is not a comment: + haiku is DENIED (rc=2)" 2 "$RC55"

mkdir -p "$TMP/linked"
printf -- '---\nname: linked-def\n---\nbody\n' > "$TMP/linked/real.md"
ln -s "$TMP/linked/real.md" "$PROJ/.claude/agents/linked.md"
printf -- "---\nname: apostrophe\ndisallowedTools: Bash(echo can't) # Agent stays enabled\n---\nbody\n" > "$PROJ/.claude/agents/apostrophe.md"
printf -- '---\nname: star-spec\ndisallowedTools: Bash(git * --help)\n---\nbody\n' > "$PROJ/.claude/agents/star-spec.md"
RC56=$(run_hook def-symlink "$(payload linked-def haiku)" "${DEFS[@]}")
assert_rc "a symlinked definition that keeps Agent + haiku is DENIED (rc=2)" 2 "$RC56"
RC57=$(run_hook def-apostrophe "$(payload apostrophe haiku)" "${DEFS[@]}")
assert_rc "an apostrophe inside an unquoted value does not hide a comment: + haiku is DENIED (rc=2)" 2 "$RC57"
RC58=$(run_hook def-star-spec "$(payload star-spec haiku)" "${DEFS[@]}")
assert_rc "a * inside a Bash(...) specifier does not drop Agent: + haiku is DENIED (rc=2)" 2 "$RC58"
printf -- '---\nname: star-wrapped\ndisallowedTools: >-\n  Bash(git\n  * --help)\n---\nbody\n' > "$PROJ/.claude/agents/star-wrapped.md"
RC59=$(run_hook def-star-wrapped "$(payload star-wrapped haiku)" "${DEFS[@]}")
assert_rc "a * from a specifier wrapped over lines does not drop Agent: + haiku is DENIED (rc=2)" 2 "$RC59"
printf -- '---\nname: agent-wrapped\ndisallowedTools: >-\n  Bash(echo\n  Agent\n  )\n---\nbody\n' > "$PROJ/.claude/agents/agent-wrapped.md"
RC60=$(run_hook def-agent-wrapped "$(payload agent-wrapped haiku)" "${DEFS[@]}")
assert_rc "an Agent word inside a specifier wrapped over lines does not drop Agent: + haiku is DENIED (rc=2)" 2 "$RC60"
printf -- '---\nname: drop-list\ndisallowedTools:\n  - Bash\n  - Agent\n---\nbody\n' > "$PROJ/.claude/agents/drop-list.md"
RC61=$(run_hook def-drop-list "$(payload drop-list haiku)" "${DEFS[@]}")
assert_rc "a disallowedTools list naming Agent drops it: + haiku is allowed (rc=0)" 0 "$RC61"
RC62=$(run_hook gp-haiku-dated "$(payload general-purpose claude-3-5-haiku-20241022)")
assert_rc "general-purpose + a dated id claude-3-5-haiku-20241022 is DENIED (rc=2)" 2 "$RC62"

echo ""
echo "=== escape hatch ==="

RC5=$(run_hook override "$(payload general-purpose '' $'ROUTE: research\nx')" SUBAGENT_MODEL_OK=1)
assert_rc "SUBAGENT_MODEL_OK=1 lets an unnamed-model dispatch through (rc=0)" 0 "$RC5"
assert_empty "override: no stdout" "$(cat "$TMP/out-override")"
assert_contains "override warns about the override itself" "SUBAGENT_MODEL_OK=1" "$(cat "$TMP/err-override")"

echo ""
echo "=== fail-open on malformed / non-Agent input ==="

RC7=$(run_hook malformed "not-json{{{")
assert_rc "malformed input allows (rc=0)" 0 "$RC7"
assert_empty "malformed input: silent" "$(combined_output malformed)"

RC8=$(run_hook empty-input "")
assert_rc "empty stdin allows (rc=0)" 0 "$RC8"
assert_empty "empty stdin: silent" "$(combined_output empty-input)"

NON_AGENT=$(jq -nc '{tool_name:"Bash",session_id:"s",tool_input:{command:"ls"}}')
RC9=$(run_hook non-agent "$NON_AGENT")
assert_rc "non-Agent tool_name allows (rc=0)" 0 "$RC9"
assert_empty "non-Agent tool_name: silent" "$(combined_output non-agent)"

NO_TOOL_INPUT=$(jq -nc '{tool_name:"Agent",session_id:"s"}')
RC10=$(run_hook no-tool-input "$NO_TOOL_INPUT")
assert_rc "missing tool_input allows (rc=0)" 0 "$RC10"
assert_empty "missing tool_input: silent" "$(combined_output no-tool-input)"

echo ""
echo "=== HIMMEL-2653: malformed tool_input fails open, not DENY ==="
# RED control: against the pre-fix hook, .tool_input.model on a payload with
# NO tool_input collapses (via `select(type == "string") // empty`) to the
# same empty string as a genuinely-omitted model — so the hook TRIPS and
# DENIES a payload its own header promises to fail open on. This is the
# headline regression check: it must exit 0 and stay silent.
TOOL_INPUT_NOT_OBJECT=$(jq -nc '{tool_name:"Agent",session_id:"s",tool_input:"nope"}')
RC10C=$(run_hook tool-input-not-object "$TOOL_INPUT_NOT_OBJECT")
assert_rc "non-object tool_input allows (rc=0)" 0 "$RC10C"
assert_empty "non-object tool_input: silent" "$(combined_output tool-input-not-object)"

MODEL_NOT_STRING=$(jq -nc '{tool_name:"Agent",session_id:"s",tool_input:{subagent_type:"general-purpose",model:123}}')
RC10E=$(run_hook model-not-string "$MODEL_NOT_STRING")
assert_rc "non-string model allows (rc=0)" 0 "$RC10E"
assert_empty "non-string model: silent" "$(combined_output model-not-string)"

GENUINE_TRIP=$(jq -nc '{tool_name:"Agent",session_id:"s",tool_input:{subagent_type:"general-purpose"}}')
RC10G=$(run_hook genuine-trip-deny "$GENUINE_TRIP")
assert_rc "genuine trip (real object, omitted model) is DENIED (rc=2)" 2 "$RC10G"

EMPTY_DIR="$TMP/empty-path"
mkdir -p "$EMPTY_DIR"
# Symlink in the real `cat` so the hook's `input=$(cat ...)` still reads the
# payload — an EMPTY_DIR with no `cat` either would make stdin read empty and
# trip the hook's earlier empty-input check instead, passing this assertion
# for the wrong reason without ever exercising the jq-missing fail-open path.
CAT_ABS=$(command -v cat)
[ -n "$CAT_ABS" ] || { echo "FATAL: cannot resolve cat on PATH" >&2; exit 1; }
ln -s "$CAT_ABS" "$EMPTY_DIR/cat"
RC11=$(run_hook no-jq "$(payload general-purpose '')" PATH="$EMPTY_DIR")
assert_rc "missing jq allows (rc=0)" 0 "$RC11"

echo "=== no model named: a repo agent file with a sonnet or haiku pin is allowed ==="
PIN_DIR="$TMP/pin-proj/.claude/agents"
mkdir -p "$PIN_DIR"
printf -- '---\nname: pin-sonnet\ntools: Read, Bash\nmodel: sonnet\n---\n' > "$PIN_DIR/pin-sonnet.md"
printf -- '---\nname: pin-haiku-leaf\nmodel: "haiku"\ndisallowedTools: Agent\n---\n' > "$PIN_DIR/pin-haiku-leaf.md"
printf -- '---\nname: pin-haiku-spawn\nmodel: haiku\n---\n' > "$PIN_DIR/pin-haiku-spawn.md"
printf -- '---\nname: pin-opus\nmodel: opus\n---\n' > "$PIN_DIR/pin-opus.md"
printf -- '---\nname: pin-inherit\nmodel: inherit\n---\n' > "$PIN_DIR/pin-inherit.md"
printf -- '---\nname: pin-none\ntools: Read\n---\n' > "$PIN_DIR/pin-none.md"
printf -- '---\nname: general-purpose\nmodel: sonnet\n---\n' > "$PIN_DIR/general-purpose.md"
PIN_DEFS=(CLAUDE_PROJECT_DIR="$TMP/pin-proj" HOME="$TMP/empty-home")
mkdir -p "$TMP/empty-home"

RC40=$(run_hook pin-sonnet "$(payload_no_model_field pin-sonnet)" "${PIN_DEFS[@]}")
assert_rc "named agent with a sonnet pin and no model is allowed (rc=0)" 0 "$RC40"
RC41=$(run_hook pin-sonnet-empty "$(payload pin-sonnet '')" "${PIN_DEFS[@]}")
assert_rc "named agent with a sonnet pin and an empty model is allowed (rc=0)" 0 "$RC41"
RC42=$(run_hook pin-haiku-leaf "$(payload_no_model_field pin-haiku-leaf)" "${PIN_DEFS[@]}")
assert_rc "named agent with a haiku pin and Agent disallowed is allowed (rc=0)" 0 "$RC42"
RC43=$(run_hook pin-haiku-spawn "$(payload_no_model_field pin-haiku-spawn)" "${PIN_DEFS[@]}")
assert_rc "control: a haiku pin that keeps the Agent tool is DENIED (rc=2)" 2 "$RC43"
RC44=$(run_hook pin-opus "$(payload_no_model_field pin-opus)" "${PIN_DEFS[@]}")
assert_rc "control: an opus pin is DENIED (rc=2)" 2 "$RC44"
RC45=$(run_hook pin-inherit "$(payload_no_model_field pin-inherit)" "${PIN_DEFS[@]}")
assert_rc "control: an inherit pin is DENIED (rc=2)" 2 "$RC45"
RC46=$(run_hook pin-none "$(payload_no_model_field pin-none)" "${PIN_DEFS[@]}")
assert_rc "control: a file with no model key is DENIED (rc=2)" 2 "$RC46"
RC47=$(run_hook pin-missing "$(payload_no_model_field pin-missing)" "${PIN_DEFS[@]}")
assert_rc "control: a type with no agent file is DENIED (rc=2)" 2 "$RC47"
RC48=$(run_hook gp-pinfile "$(payload_no_model_field general-purpose)" "${PIN_DEFS[@]}")
assert_rc "control: general-purpose with no model stays DENIED even with a file (rc=2)" 2 "$RC48"
RC49=$(run_hook explore-pinfile "$(payload Explore '')" "${PIN_DEFS[@]}")
assert_rc "control: Explore with no model stays DENIED (rc=2)" 2 "$RC49"
RC50=$(run_hook gp-haiku-pinfile "$(payload general-purpose haiku)" "${PIN_DEFS[@]}")
assert_rc "control: general-purpose + haiku stays DENIED (rc=2)" 2 "$RC50"
RC51=$(run_hook pin-traversal "$(payload_no_model_field '../pin-sonnet')" "${PIN_DEFS[@]}")
assert_rc "control: a type with a path in it is DENIED (rc=2)" 2 "$RC51"
RC52=$(run_hook repo-ticket-auditor "$(payload_no_model_field ticket-auditor)" "${REPO_DEFS[@]}")
assert_rc "the repo ticket-auditor with no model is allowed (rc=0)" 0 "$RC52"
RC53=$(run_hook repo-edit-runner "$(payload_no_model_field edit-runner)" "${REPO_DEFS[@]}")
assert_rc "the repo edit-runner with no model is allowed (rc=0)" 0 "$RC53"

echo ""
echo "=== route check: a helper call must match its route ==="
RP() { printf 'ROUTE: %s\nx' "$1"; }
errof() { cat "$TMP/err-$1"; }
rows_in() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; } # read-sink-ok: the suite passes only ledger paths under its own temp dir
EF=(HIMMEL_ROUTE_EFFORT_FIELD=1 CLAUDE_CODE_EFFORT_LEVEL=)
NOVAULT=(LUNA_VAULT_PATH= LUNA_VAULT=)

RC=$(run_hook rt-opus-draft "$(payload_full '' opus medium "$(RP draft)")")
assert_rc "an untyped Opus call opening ROUTE: draft is DENIED" 2 "$RC"
assert_contains "the deny names the Sonnet replacement" "model: sonnet" "$(errof rt-opus-draft)"
RC=$(run_hook rt-sonnet-draft "$(payload_full '' sonnet medium "$(RP draft)")")
assert_rc "the same call on sonnet at medium is allowed (negative control)" 0 "$RC"
assert_empty "the allowed call is silent" "$(combined_output rt-sonnet-draft)"
RC=$(run_hook rt-bd "$(payload_full brief-drafter opus '' x)" "${REPO_DEFS[@]}")
assert_rc "a typed brief-drafter call on opus is DENIED" 2 "$RC"
assert_contains "the typed deny names model: sonnet" "model: sonnet" "$(errof rt-bd)"

RC=$(run_hook rt-noroute "$(payload_full '' sonnet medium x)")
assert_rc "an untyped call with no ROUTE line is DENIED" 2 "$RC"
for k in research audit critic-plan implement review; do assert_contains "the no-route deny lists the kind $k" "$k" "$(errof rt-noroute)"; done
RC=$(run_hook rt-gp-noroute "$(payload_full general-purpose sonnet medium x)")
assert_rc "a general-purpose call with no ROUTE line is DENIED" 2 "$RC"
RC=$(run_hook rt-second-line "$(payload_full '' sonnet medium $'x\nROUTE: research')")
assert_rc "a ROUTE line on the second line does not count" 2 "$RC"
RC=$(run_hook rt-tier-line "$(payload_full '' opus medium $'x\nTIER: one verdict-grade call, needs Opus')")
assert_rc "an untyped Opus call with a TIER line and no ROUTE line is DENIED" 2 "$RC"
RC=$(run_hook rt-gp-markers "$(payload_full general-purpose sonnet medium $'x\nESCALATION: one hard call needs taste\nDELTA-JUDGE: 0123abcd')")
assert_rc "ESCALATION and DELTA-JUDGE lines do not route a general-purpose call" 2 "$RC"
RC=$(run_hook rt-implement "$(payload_full '' sonnet medium "$(RP implement)")")
assert_rc "an untyped call opening ROUTE: implement on sonnet at medium is allowed" 0 "$RC"
RC=$(run_hook rt-review "$(payload_full '' sonnet high "$(RP review)")")
assert_rc "an untyped call opening ROUTE: review on sonnet at high is allowed" 0 "$RC"
for m in sonnet opus; do
    RC=$(run_hook rt-critic-$m "$(payload_full '' $m high "$(RP critic-spec)")")
    assert_rc "a ROUTE: critic-spec call at high passes on $m" 0 "$RC"
done
RC=$(run_hook rt-critic-haiku "$(payload_full '' haiku high "$(RP critic-spec)")")
assert_rc "a ROUTE: critic-spec call on haiku is DENIED" 2 "$RC"
RC=$(run_hook rt-critic-med "$(payload_full '' sonnet medium "$(RP critic-spec)")")
assert_rc "a ROUTE: critic-spec call on sonnet at medium is DENIED by the router, not by the leaf check" 2 "$RC"
assert_contains "the router's deny names the route's effort" "high" "$(cat "$TMP/err-rt-critic-med")"

echo "--- fork, unmapped types and the markers leave no row"
for case_name in fork:fork unmapped:some-plugin:agent; do
    n="${case_name%%:*}"; t="${case_name#*:}"; rm -f "$TMP/led-$n.jsonl"
    RC=$(run_hook "rt-$n" "$(payload_full "$t" sonnet medium x)" HIMMEL_ROUTE_LEDGER="$TMP/led-$n.jsonl")
    assert_rc "a $n call with no ROUTE line is allowed" 0 "$RC"
    assert_empty "a $n call leaves no ask row" "$(rows_in "$TMP/led-$n.jsonl" | grep -v '^0$')"
done
rm -f "$TMP/led-esc.jsonl"
RC=$(run_hook rt-esc "$(payload_full judge opus high $'x\nESCALATION: one hard call needs taste')" HIMMEL_ROUTE_LEDGER="$TMP/led-esc.jsonl")
assert_rc "a judge with an ESCALATION line and no ROUTE line is allowed" 0 "$RC"
assert_empty "an ESCALATION judge leaves no row" "$(rows_in "$TMP/led-esc.jsonl" | grep -v '^0$')"
rm -f "$TMP/led-cj.jsonl"
RC=$(run_hook rt-cj "$(payload_full console-judge opus high x)" HIMMEL_ROUTE_LEDGER="$TMP/led-cj.jsonl")
assert_rc "a console-judge call with no ROUTE line is allowed" 0 "$RC"
assert_empty "a console-judge call leaves no row" "$(rows_in "$TMP/led-cj.jsonl" | grep -v '^0$')"

echo "--- judge and hard-call routes"
RC=$(run_hook rt-j3 "$(payload_full '' opus medium $'ROUTE: judge first non-trust abc1234\nx')" "${EF[@]}")
assert_rc "a first non-trust judge opening the J3 line passes on opus at medium" 0 "$RC"
RC=$(run_hook rt-j3-high "$(payload_full '' opus high $'ROUTE: judge first non-trust abc1234\nx')" "${EF[@]}")
assert_rc "the same J3 line at high is DENIED" 2 "$RC"
RC=$(run_hook rt-j1 "$(payload_full judge opus high x)" "${EF[@]}")
assert_rc "a typed judge with no ROUTE line passes at high" 0 "$RC"
RC=$(run_hook rt-j1-med "$(payload_full judge opus medium x)" "${EF[@]}")
assert_rc "a typed judge with no ROUTE line is DENIED at medium" 2 "$RC"
RC=$(run_hook rt-j-pin "$(payload_full judge opus '' x)" "${EF[@]}" "${REPO_DEFS[@]}")
assert_rc "a typed judge with no effort is allowed from its file's pin" 0 "$RC"
RC=$(run_hook rt-delta "$(payload_full judge-ro sonnet high $'x\nDELTA-JUDGE: 0123abcd')")
assert_rc "a judge carrying a DELTA-JUDGE line on sonnet passes" 0 "$RC"
HC=$'ROUTE: hard-call tier-line:operator-ruling: one hard call, needs taste\nESCALATION: one hard call, needs taste'
RC=$(run_hook rt-hard "$(payload_full '' fable high "$HC")")
assert_rc "a ROUTE: hard-call call on fable passes" 0 "$RC"
RC=$(run_hook rt-hard-no "$(payload_full '' fable high $'x\nESCALATION: one hard call, needs taste')")
assert_rc "the same fable call with no ROUTE line is DENIED" 2 "$RC"

echo "--- the effort field"
RC=$(run_hook rt-noeff "$(payload_full '' sonnet '' "$(RP research)")" "${EF[@]}")
assert_rc "with the effort field offered, an untyped call with no effort is DENIED" 2 "$RC"
assert_contains "the no-effort deny names the route effort" "effort: medium" "$(errof rt-noeff)"
RC=$(run_hook rt-eff-level "$(payload_full '' sonnet '' "$(RP research)")" HIMMEL_ROUTE_EFFORT_FIELD=1 CLAUDE_CODE_EFFORT_LEVEL=high)
assert_rc "the same call with CLAUDE_CODE_EFFORT_LEVEL set is allowed" 0 "$RC"
RC=$(run_hook rt-eff-off "$(payload_full '' sonnet '' "$(RP research)")")
assert_rc "outside a launcher session a call with no effort is allowed" 0 "$RC"
RC=$(run_hook rt-eff-wrong "$(payload_full '' sonnet high "$(RP research)")")
assert_rc "a given effort that differs from the route is DENIED even with no effort field" 2 "$RC"

echo "--- the deny texts"
assert_contains "the off-route deny names ROUTE_GUARD_OK" "ROUTE_GUARD_OK" "$(errof rt-opus-draft)"
assert_contains "the off-route deny names the exact effort" "effort: medium" "$(errof rt-opus-draft)"
assert_contains "the no-route deny names ROUTE_GUARD_OK" "ROUTE_GUARD_OK" "$(errof rt-noroute)"
assert_contains "the no-effort deny names ROUTE_GUARD_OK" "ROUTE_GUARD_OK" "$(errof rt-noeff)"
RC=$(run_hook rt-leaf "$(payload_full edit-runner haiku medium x)" HIMMEL_ROUTE_TRUST=yes "${REPO_DEFS[@]}")
assert_rc "an H2 call with HIMMEL_ROUTE_TRUST=yes is DENIED" 2 "$RC"
assert_contains "the leaf-refusal deny names the Sonnet replacement" "research (Sonnet at medium)" "$(errof rt-leaf)"
assert_contains "the leaf-refusal deny names ROUTE_GUARD_OK" "ROUTE_GUARD_OK" "$(errof rt-leaf)"
RC=$(run_hook rt-leaf-no "$(payload_full edit-runner haiku medium x)" HIMMEL_ROUTE_TRUST=no "${REPO_DEFS[@]}")
assert_rc "an H2 call with HIMMEL_ROUTE_TRUST=no is allowed" 0 "$RC"
RC=$(run_hook rt-leaf-unk "$(payload_full edit-runner haiku medium x "$REPO_ROOT")" "${REPO_DEFS[@]}")
assert_rc "with no HIMMEL_ROUTE_TRUST an H2 call in a himmel worktree is allowed: trust is unknown there" 0 "$RC"
all_err="$(cat "$TMP"/err-rt-*)"
for phrase in "cheaper Claude tier" "cheaper tier" "pick a tier"; do
    case "$all_err" in *"$phrase"*) echo "FAIL a route deny text contains '$phrase'"; fail=$((fail + 1)) ;; *) echo "ok   no route deny text contains '$phrase'"; pass=$((pass + 1)) ;; esac
done
RC=$(run_hook rt-step "$(payload_full '' opus medium "$(RP research)")" HIMMEL_ROUTE_TICKET=PROJ-1 HIMMEL_ROUTE_LEG=N1)
assert_contains "with ticket and leg set the off-route deny offers the step form" "ROUTE: research +1 evidence:" "$(errof rt-step)"
RC=$(run_hook rt-nostep "$(payload_full '' opus medium "$(RP research)")")
case "$(errof rt-nostep)" in *"+1"*) echo "FAIL the step form is offered with no ticket and leg"; fail=$((fail + 1)) ;; *) echo "ok   no step form without ticket and leg"; pass=$((pass + 1)) ;; esac
RC=$(run_hook rt-step-judge "$(payload_full judge sonnet high x)" HIMMEL_ROUTE_TICKET=PROJ-1 HIMMEL_ROUTE_LEG=N1)
RC2=$(run_hook rt-step-hard "$(payload_full '' opus high "$HC")" HIMMEL_ROUTE_TICKET=PROJ-1 HIMMEL_ROUTE_LEG=N1)
case "$(errof rt-step-judge)$(errof rt-step-hard)" in *"+1"*) echo "FAIL a judge or hard-call deny offers the step form"; fail=$((fail + 1)) ;; *) echo "ok   a judge or hard-call deny offers no step form"; pass=$((pass + 1)) ;; esac
assert_rc "the judge off-route call is DENIED" 2 "$RC"
assert_rc "the hard-call off-route call is DENIED" 2 "$RC2"
case "$(cat "$TMP"/out-rt-*)" in *updatedInput*) echo "FAIL a hook output carries updatedInput"; fail=$((fail + 1)) ;; *) echo "ok   the hook never rewrites a call: no updatedInput in any output"; pass=$((pass + 1)) ;; esac

echo "--- the bypasses"
RC=$(run_hook rt-sm-ok "$(payload_full '' '' '' "$(RP research)")" SUBAGENT_MODEL_OK=1)
assert_rc "SUBAGENT_MODEL_OK=1 with a call that names no model is allowed" 0 "$RC"
RC=$(run_hook rt-sm-off "$(payload_full '' opus medium "$(RP draft)")" SUBAGENT_MODEL_OK=1)
assert_rc "SUBAGENT_MODEL_OK=1 with an off-route call is still DENIED by the route check" 2 "$RC"
rm -f "$TMP/led-by.jsonl"
RC=$(run_hook rt-bypass "$(payload_full '' opus medium "$(RP audit)")" ROUTE_GUARD_OK=1 HIMMEL_ROUTE_LEDGER="$TMP/led-by.jsonl")
assert_rc "ROUTE_GUARD_OK=1 allows an off-route call" 0 "$RC"
assert_rc "ROUTE_GUARD_OK=1 leaves one bypass row" 1 "$(rows_in "$TMP/led-by.jsonl")"
assert_contains "the bypass row names the kind, session and tool_use_id" "audit sess-test toolu_test" "$(jq -r '[.asked.kind, .session, .tool_use_id] | join(" ")' "$TMP/led-by.jsonl")"
RC=$(run_hook rt-bypass-nomodel "$(payload_full '' '' '' "$(RP research)")" ROUTE_GUARD_OK=1)
assert_rc "ROUTE_GUARD_OK=1 with no model is still DENIED" 2 "$RC"

echo "--- the record"
rm -f "$TMP/led-ask.jsonl"
RC=$(run_hook rt-ask "$(payload_full '' sonnet medium "$(RP research)")" HIMMEL_ROUTE_LEDGER="$TMP/led-ask.jsonl")
assert_rc "an allowed call leaves one ask row" 1 "$(rows_in "$TMP/led-ask.jsonl")"
assert_contains "the ask row carries the session id and tool_use_id" "ask sess-test toolu_test" "$(jq -r '[.event, .session, .tool_use_id] | join(" ")' "$TMP/led-ask.jsonl")"
printf '%s' "$(payload_full '' sonnet medium "$(RP research)")" | env -u HIMMEL_ROUTE_CLASS -u HIMMEL_ROUTE_TRUST -u HIMMEL_ROUTE_TICKET -u HIMMEL_ROUTE_LEG HIMMEL_ROUTE_LEDGER="$TMP/led-ask.jsonl" bash "$SCRIPT_DIR/guard-agent-model.sh" >/dev/null 2>&1
agent_rc=$?
assert_rc "guard-agent-model.sh allowed the same call" 0 "$agent_rc"
assert_rc "guard-agent-model.sh run on the same call writes no row" 1 "$(rows_in "$TMP/led-ask.jsonl")"
assert_rc "the hook script holds no kind name of the table (critic-plan)" 0 "$(grep -c 'critic-plan' "$HOOK")"

echo "--- the class: walk-up and exported"
mkdir -p "$TMP/vault/.obsidian" "$TMP/vault/notes"
RC=$(run_hook rt-vault "$(payload_full edit-runner haiku medium x "$TMP/vault/notes")" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${REPO_DEFS[@]}")
assert_rc "with HIMMEL_ROUTE_CLASS set but empty, a Haiku edit-list call below an .obsidian folder is DENIED" 2 "$RC"
assert_contains "the vault deny names the Sonnet replacement" "research (Sonnet at medium)" "$(errof rt-vault)"
RC=$(run_hook rt-tree "$(payload_full edit-runner haiku medium x "$REPO_ROOT")" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${REPO_DEFS[@]}")
assert_rc "the same call in a himmel worktree is allowed" 0 "$RC"
RC=$(run_hook rt-phi "$(payload_full edit-runner haiku medium x "$REPO_ROOT")" HIMMEL_ROUTE_CLASS=salus "${REPO_DEFS[@]}")
assert_rc "an exported PHI class denies the Haiku edit-list call" 2 "$RC"

echo "--- the two Haiku helper rows: comment-review and ticket-auditor"
mkdir -p "$TMP/spawner/.claude/agents"
printf -- '---\nname: ticket-auditor\nmodel: haiku\neffort: medium\n---\nbody\n' > "$TMP/spawner/.claude/agents/ticket-auditor.md"
for t in himmel-ops:comment-review ticket-auditor; do
    n=${t##*:}
    RC=$(run_hook "hk-$n" "$(payload_full "$t" haiku medium x "$REPO_ROOT")" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${REPO_DEFS[@]}")
    assert_rc "a $t call on haiku is allowed" 0 "$RC"
    RC=$(run_hook "hk-$n-sonnet" "$(payload_full "$t" sonnet medium x "$REPO_ROOT")" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${REPO_DEFS[@]}")
    assert_rc "a $t call on sonnet is DENIED" 2 "$RC"
    assert_contains "the $t sonnet deny names the Haiku replacement" "model: haiku" "$(errof "hk-$n-sonnet")"
    RC=$(run_hook "hk-$n-trust" "$(payload_full "$t" haiku medium x "$REPO_ROOT")" HIMMEL_ROUTE_TRUST=yes "${REPO_DEFS[@]}")
    assert_rc "a $t call on haiku in a trust-path session is DENIED" 2 "$RC"
    assert_contains "the $t trust deny names the Sonnet replacement" "research (Sonnet at medium)" "$(errof "hk-$n-trust")"
    RC=$(run_hook "hk-$n-vault" "$(payload_full "$t" haiku medium x "$TMP/vault/notes")" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${REPO_DEFS[@]}")
    assert_rc "a $t call on haiku in a vault working directory is DENIED" 2 "$RC"
    assert_contains "the $t vault deny names the Sonnet replacement" "research (Sonnet at medium)" "$(errof "hk-$n-vault")"
done
echo "--- the replacement a leaf deny names passes when dispatched"
FORM='open the prompt with ROUTE: research, model: sonnet, effort: medium'
for t in himmel-ops:comment-review ticket-auditor edit-runner haiku-worker; do
    n=${t##*:}
    RC=$(run_hook "rp-$n-deny" "$(payload_full "$t" haiku medium x "$REPO_ROOT")" HIMMEL_ROUTE_TRUST=yes "${REPO_DEFS[@]}")
    assert_rc "trust=yes: a $t leaf call is DENIED" 2 "$RC"
    assert_contains "the $t refusal names the passing form" "$FORM" "$(errof "rp-$n-deny")"
    RC=$(run_hook "rp-$n-yes" "$(payload_full "$t" sonnet medium "$(RP research)" "$REPO_ROOT")" HIMMEL_ROUTE_TRUST=yes "${EF[@]}" "${REPO_DEFS[@]}")
    assert_rc "trust=yes: the named $t replacement is allowed" 0 "$RC"
    RC=$(run_hook "rp-$n-gp" "$(payload_full general-purpose sonnet medium "$(RP research)" "$REPO_ROOT")" HIMMEL_ROUTE_TRUST=yes "${EF[@]}")
    assert_rc "trust=yes: the same form on general-purpose is allowed" 0 "$RC"
    RC=$(run_hook "rp-$n-vault" "$(payload_full "$t" sonnet medium "$(RP research)" "$TMP/vault/notes")" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${REPO_DEFS[@]}")
    assert_rc "in a vault working directory the $t replacement is allowed" 0 "$RC"
    if [ "$t" = haiku-worker ]; then
        RC=$(run_hook "rp-$n-pending" "$(payload_full "$t" sonnet medium x "$REPO_ROOT")" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${REPO_DEFS[@]}")
        assert_rc "with trust unset a $t call on sonnet passes while its row's class is pending" 0 "$RC"
        continue
    fi
    for trust in '' no; do
        RC=$(run_hook "rp-$n-off$trust" "$(payload_full "$t" sonnet medium x "$REPO_ROOT")" HIMMEL_ROUTE_TRUST="$trust" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${REPO_DEFS[@]}")
        assert_rc "trust='$trust': a $t call on sonnet with no ROUTE line is DENIED" 2 "$RC"
        assert_contains "its deny names the passing form for a trust diff" "$FORM" "$(errof "rp-$n-off$trust")"
        RC=$(run_hook "rp-$n-ok$trust" "$(payload_full "$t" sonnet medium "$(RP research)" "$REPO_ROOT")" HIMMEL_ROUTE_TRUST="$trust" HIMMEL_ROUTE_CLASS= "${NOVAULT[@]}" "${EF[@]}" "${REPO_DEFS[@]}")
        assert_rc "trust='$trust': the named $t replacement is allowed" 0 "$RC"
    done
done
RC=$(run_hook rp-haiku "$(payload_full ticket-auditor haiku medium "$(RP research)")" HIMMEL_ROUTE_TRUST=yes "${REPO_DEFS[@]}")
assert_rc "a leaf type opening ROUTE: research on haiku stays DENIED" 2 "$RC"
RC=$(run_hook rp-otherkind "$(payload_full ticket-auditor opus high "$(RP audit)")" HIMMEL_ROUTE_TRUST=yes "${REPO_DEFS[@]}")
assert_rc "a leaf type opening another kind stays DENIED" 2 "$RC"
RC=$(run_hook rp-notleaf "$(payload_full brief-drafter sonnet medium "$(RP research)")" "${REPO_DEFS[@]}")
assert_rc "a type that is not a leaf type stays DENIED on ROUTE: research" 2 "$RC"
RC=$(run_hook rp-cw "$(payload_full closure-writer sonnet '' x)" "${EF[@]}" "${REPO_DEFS[@]}")
assert_rc "a closure-writer call with no effort is allowed from its file's pin" 0 "$RC"

RC=$(run_hook hk-spawner "$(payload_full ticket-auditor haiku medium x)" CLAUDE_PROJECT_DIR="$TMP/spawner" HOME="$TMP/spawner")
assert_rc "a ticket-auditor definition that keeps the Agent tool is DENIED the Haiku row" 2 "$RC"
assert_contains "the spawn-tool deny says a Haiku child never spawns" "never spawns" "$(errof hk-spawner)"

echo "--- the router cannot run, or hangs"
make_repo() {
    mkdir -p "$1/scripts/hooks" "$1/scripts/guardrails"
    cp "$HOOK" "$1/scripts/hooks/"
    cp "$REPO_ROOT"/scripts/hooks/*.js "$1/scripts/hooks/"
    [ ! -d "$REPO_ROOT/scripts/hooks/lib" ] || cp -R "$REPO_ROOT/scripts/hooks/lib" "$1/scripts/hooks/lib"
    cp -R "$REPO_ROOT/scripts/lanes" "$1/scripts/lanes"
    rm -rf "$1/scripts/lanes/bench" "$1/scripts/lanes/tests" "$1/scripts/lanes/srt-poc"
    cp "$REPO_ROOT"/scripts/guardrails/egress-matrix-eval.mjs "$REPO_ROOT"/scripts/guardrails/egress-matrix.json "$REPO_ROOT"/scripts/guardrails/agent-model-policy.json "$1/scripts/guardrails/"
}
run_copy() {
    local name="$1" repo="$2" json="$3"; shift 3
    printf '%s' "$json" | env -u ROUTE_GUARD_OK -u HIMMEL_ROUTE_EFFORT_FIELD -u HIMMEL_ROUTE_TRUST -u HIMMEL_ROUTE_CLASS -u HIMMEL_ROUTE_TICKET -u HIMMEL_ROUTE_LEG -u CLAUDE_CODE_EFFORT_LEVEL HIMMEL_ROUTE_LEDGER="$TMP/led-$name.jsonl" "$@" "$BASH_ABS" "$repo/scripts/hooks/guard-subagent-model.sh" >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}
unchecked_row() { jq -r 'select(.event == "unchecked") | [.tool_use_id, .session] | join(" ")' "$TMP/led-$1.jsonl" 2>/dev/null; }
CALL="$(payload_full '' sonnet medium "$(RP research)")"
make_repo "$TMP/r-gone"; rm -f "$TMP/r-gone/scripts/lanes/route.mjs"; rm -f "$TMP/led-gone.jsonl"
RC=$(run_copy gone "$TMP/r-gone" "$CALL")
assert_rc "a router that is missing allows the call" 0 "$RC"
assert_contains "the stderr line says the check could not run" "route check could not run" "$(cat "$TMP/err-gone")"
RC=$(run_copy gone-bypass "$TMP/r-gone" "$CALL" ROUTE_GUARD_OK=1)
assert_rc "ROUTE_GUARD_OK=1 with a router that is missing allows the call" 0 "$RC"
assert_contains "the bypass says its row could not be recorded" "could not be recorded" "$(cat "$TMP/err-gone-bypass")"
assert_contains "one unchecked row carries the tool_use_id" "toolu_test sess-test" "$(unchecked_row gone)"
assert_contains "the unchecked row carries the ledger envelope" "true" "$(jq -r 'select(.event == "unchecked") | has("v") and has("ts") and has("host") and has("source") and has("kind")' "$TMP/led-gone.jsonl")"
make_repo "$TMP/r-syn"; printf '\nthis is not javascript(\n' >> "$TMP/r-syn/scripts/lanes/route.mjs"; rm -f "$TMP/led-syn.jsonl"
RC=$(run_copy syn "$TMP/r-syn" "$CALL")
assert_rc "a router with a syntax error allows the call" 0 "$RC"
assert_contains "the syntax-error call leaves an unchecked row" "toolu_test sess-test" "$(unchecked_row syn)"
mkdir -p "$TMP/nonode"
for tool in jq cat date mkdir mktemp dirname sed head grep tr sleep kill rm find awk basename wc; do ln -sf "$(command -v $tool)" "$TMP/nonode/$tool"; done
rm -f "$TMP/led-nonode.jsonl"
RC=$(run_copy nonode "$REPO_ROOT" "$CALL" PATH="$TMP/nonode")
assert_rc "node absent from PATH allows the call" 0 "$RC"
assert_contains "the no-node call leaves an unchecked row" "toolu_test sess-test" "$(unchecked_row nonode)"
make_repo "$TMP/r-hang"; printf '#!/bin/sh\nsleep 30\n' > "$TMP/r-hang/scripts/guardrails/graphify-fence.sh"; chmod +x "$TMP/r-hang/scripts/guardrails/graphify-fence.sh"; rm -f "$TMP/led-hang.jsonl"
t0=$(date +%s)
RC=$(run_copy hang "$TMP/r-hang" "$(payload_full edit-runner haiku medium x "$TMP")" "${REPO_DEFS[@]}")
t1=$(date +%s)
assert_rc "a router call that hangs is stopped and the call is allowed" 0 "$RC"
assert_rc "the hung call is stopped after about 10 s, not 30" 1 "$([ $((t1 - t0)) -ge 9 ] && [ $((t1 - t0)) -lt 25 ] && echo 1 || echo 0)"
assert_contains "the hung call leaves one unchecked row" "toolu_test sess-test" "$(unchecked_row hang)"
for lookup in A B C; do
    make_repo "$TMP/r-ledger-$lookup"; rm -f "$TMP/r-ledger-$lookup/scripts/lanes/route.mjs"
done
want_a="$TMP/lk-a/route-ledger.jsonl"; rm -rf "$TMP/lk-a" "$TMP/lk-b" "$TMP/lk-c"
RC=$(run_copy lk-a "$TMP/r-ledger-A" "$CALL" HIMMEL_ROUTE_LEDGER="$want_a")
assert_rc "the HIMMEL_ROUTE_LEDGER lookup writes where route.mjs ledgerPath says" 1 "$(rows_in "$want_a")"
RC=$(run_copy lk-b "$TMP/r-ledger-B" "$CALL" HIMMEL_ROUTE_LEDGER= HIMMEL_USAGE_STORE="$TMP/lk-b")
assert_rc "the HIMMEL_USAGE_STORE lookup writes route-ledger.jsonl in the store" 1 "$(rows_in "$TMP/lk-b/route-ledger.jsonl")"
RC=$(run_copy lk-c "$TMP/r-ledger-C" "$CALL" HIMMEL_ROUTE_LEDGER= HIMMEL_USAGE_STORE= HOME="$TMP/lk-c")
assert_rc "the HOME lookup writes under .himmel/state/usage" 1 "$(rows_in "$TMP/lk-c/.himmel/state/usage/route-ledger.jsonl")"
want_real=$(env HIMMEL_ROUTE_LEDGER= HIMMEL_USAGE_STORE= HOME="$TMP/lk-c" node --input-type=module -e "import('file://$REPO_ROOT/scripts/lanes/route.mjs').then((m) => console.log(m.ledgerPath()))")
assert_contains "route.mjs ledgerPath agrees with the hook's HOME lookup" "$TMP/lk-c/.himmel/state/usage/route-ledger.jsonl" "$want_real"

echo "--- the time row: no bank probe, a large ledger"
mkdir -p "$TMP/slowbin"; printf '#!/bin/sh\ntouch "%s/bun-ran"\nsleep 12\n' "$TMP" > "$TMP/slowbin/bun"; chmod +x "$TMP/slowbin/bun"
awk 'BEGIN { for (i = 0; i < 50000; i++) printf "{\"event\":\"ask\",\"key\":\"k%d\",\"route_id\":\"r%d\",\"rule\":\"H3\"}\n", i, i }' > "$TMP/led-big.jsonl"
t0=$(date +%s)
RC=$(run_hook rt-big "$(payload_full '' sonnet medium "$(RP research)")" HIMMEL_ROUTE_LEDGER="$TMP/led-big.jsonl" PATH="$TMP/slowbin:$PATH")
t1=$(date +%s)
assert_rc "with a 50,000-row ledger the hook allows the call" 0 "$RC"
assert_rc "the hook answers in under 3 s" 1 "$([ $((t1 - t0)) -lt 3 ] && echo 1 || echo 0)"
assert_rc "the bank probe stub never runs" 0 "$([ -e "$TMP/bun-ran" ] && echo 1 || echo 0)"

echo "--- the hook and route.mjs find the same agent file"
FF="$TMP/ff"; mkdir -p "$FF/proj/.claude/agents/sub" "$FF/home/.claude/agents"
printf -- '---\nname: deep-agent\neffort: medium\n---\nbody\n' > "$FF/proj/.claude/agents/sub/deep-agent.md"
printf -- '---\nname: renamed-agent\neffort: medium\n---\nbody\n' > "$FF/proj/.claude/agents/file-name.md"
printf -- '---\neffort: medium\n---\nbody\n' > "$FF/home/.claude/agents/homey.md"
for t in deep-agent renamed-agent homey; do
    RC=$(run_hook ff-$t "$(payload_full "$t" haiku medium x)" CLAUDE_PROJECT_DIR="$FF/proj" HOME="$FF/home")
    router_rc=0
    env CLAUDE_PROJECT_DIR="$FF/proj" HOME="$FF/home" HIMMEL_ROUTE_LEDGER="$TMP/led-ff.jsonl" node "$REPO_ROOT/scripts/lanes/route.mjs" verify --helper --agent-type "$t" --route-line 'ROUTE: draft' --model sonnet --need-effort >/dev/null 2>&1 || router_rc=$?
    assert_rc "the hook (a Haiku deny names the file's type) and route.mjs (a pin) both find $t" "2 0" "$RC $router_rc"
done

echo "--- the two hooks read the same marker lines"
AGENT_GUARD="$SCRIPT_DIR/guard-agent-model.sh"
marker_case() {
    local label="$1" which="$2" want="$3" prompt="$4" got_a got_s out
    rm -f "$TMP/led-mk.jsonl"
    if [ "$which" = E ]; then
        out=$(printf '%s' "$(payload_full judge fable high "$prompt")" | bash "$AGENT_GUARD" 2>&1)
        case "$out" in *"without an escalation marker"*) got_a=0 ;; *) got_a=1 ;; esac
        run_hook mk-e "$(payload_full judge opus high "$prompt")" HIMMEL_ROUTE_LEDGER="$TMP/led-mk.jsonl" >/dev/null
        if [ "$(rows_in "$TMP/led-mk.jsonl")" = 0 ]; then got_s=1; else got_s=0; fi
    else
        if printf '%s' "$(payload_full judge-ro sonnet high "$prompt")" | bash "$AGENT_GUARD" >/dev/null 2>&1; then got_a=1; else got_a=0; fi
        RC=$(run_hook mk-d "$(payload_full judge-ro sonnet high "$prompt")" HIMMEL_ROUTE_LEDGER="$TMP/led-mk.jsonl")
        if [ "$RC" = 0 ]; then got_s=1; else got_s=0; fi
    fi
    assert_rc "$label: guard-agent-model.sh and guard-subagent-model.sh both count it as $want" "$want $want" "$got_a $got_s"
}
marker_case "a plain ESCALATION line" E 1 $'x\nESCALATION: one hard call needs taste'
marker_case "an indented ESCALATION line" E 1 $'x\n   ESCALATION: indented reason here'
marker_case "an ESCALATION line with a carriage return" E 1 $'x\nESCALATION: carriage return reason\r'
marker_case "an ESCALATION mid-sentence" E 0 $'see ESCALATION: mid sentence'
marker_case "an ESCALATION with an empty reason" E 1 $'x\nESCALATION:'
marker_case "a plain DELTA-JUDGE line" D 1 $'x\nDELTA-JUDGE: 0123abcd'
marker_case "an indented DELTA-JUDGE line" D 1 $'x\n  DELTA-JUDGE: 0123abcd'
marker_case "a DELTA-JUDGE line with a carriage return" D 0 $'x\nDELTA-JUDGE: 0123abcd\r'
marker_case "a DELTA-JUDGE mid-sentence" D 0 $'note DELTA-JUDGE: 0123abcd is fine'
marker_case "a DELTA-JUDGE with a 6-hex head" D 0 $'x\nDELTA-JUDGE: 0123ab'

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
