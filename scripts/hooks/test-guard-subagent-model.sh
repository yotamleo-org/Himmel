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

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/guard-subagent-model.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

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
    if grepq "$haystack" -F -- "$needle"; then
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
    jq -nc --arg st "$1" --arg p "${2:-p}" \
        '{tool_name:"Agent",session_id:"sess-test",tool_use_id:"toolu_test",tool_input:{subagent_type:$st,description:"d",prompt:$p,model:null}}'
}

payload_subagent_null() {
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

NULL_MODEL=$(jq -nc '{tool_name:"Agent",session_id:"s",tool_input:{subagent_type:"Explore",model:null}}')
RC1H=$(run_hook null-model "$NULL_MODEL")
assert_rc "explicit null model is DENIED like an omitted one (rc=2)" 2 "$RC1H"

echo ""
echo "=== a reason above the 128 KiB argv limit still reaches the router ==="

big_payload() {
    local i=0
    { printf 'ROUTE: research\n'
      while [ "$i" -lt 200 ]; do printf 'REASON: %s %01000d\n' "$1" 0; i=$((i + 1)); done
    } | jq -Rsc '{tool_name:"Agent",session_id:"sess-test",tool_use_id:"toolu_test",tool_input:{subagent_type:"general-purpose",description:"d",prompt:.,model:"fable"}}'
}

rm -f "$TMP/ledger.jsonl"
RCB1=$(run_hook big-bad-reason "$(big_payload '<why>')")
assert_rc "an oversized invalid reason is DENIED, not fallen open (rc=2)" 2 "$RCB1"

rm -f "$TMP/ledger.jsonl"
RCB2=$(run_hook big-good-reason "$(big_payload 'the review spans two provider implementations')")
assert_rc "an oversized valid reason allows (rc=0)" 0 "$RCB2"
assert_contains "the router judged the oversized reason" '"event":"deviation"' "$(cat "$TMP/ledger.jsonl" 2>/dev/null)"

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
echo "=== G2: Haiku is not a leaf (decision 2074) ==="
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
mkdir -p "$TMP/empty-home"
REPO_DEFS=(CLAUDE_PROJECT_DIR="$REPO_ROOT" HOME="$TMP/empty-home")
X=$'ROUTE: extract\nx'
for case_name in gp:general-purpose claude:claude; do
    n="${case_name%%:*}"; t="${case_name#*:}"
    RC=$(run_hook "g2-$n" "$(payload "$t" haiku "$X")" HIMMEL_ROUTE_CLASS=himmel-code)
    assert_rc "a $t call on haiku is allowed" 0 "$RC"
done
RC=$(run_hook g2-untyped "$(payload_no_subagent_field claude-haiku-5-5 "$X")" HIMMEL_ROUTE_CLASS=himmel-code)
assert_rc "an untyped call on claude-haiku-5-5 is allowed" 0 "$RC"
mkdir -p "$TMP/proj/.claude/agents"
printf -- '---\nname: inherits-all\nmodel: haiku\n---\nbody\n' > "$TMP/proj/.claude/agents/inherits-all.md"
RC=$(run_hook g2-inherits "$(payload inherits-all haiku)" CLAUDE_PROJECT_DIR="$TMP/proj" HOME="$TMP/empty-home")
assert_rc "a project agent that keeps the Agent tool runs on haiku" 0 "$RC"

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
echo "=== malformed tool_input fails open, not DENY ==="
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
assert_rc "a haiku pin that keeps the Agent tool is allowed with no model (rc=0)" 0 "$RC43"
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
RC=$(run_hook rt-gp-reason "$(payload_full general-purpose sonnet medium $'x\nREASON: one hard call needs taste')")
assert_rc "a REASON line is a reason: a general-purpose call with no ROUTE line is allowed" 0 "$RC"
RC=$(run_hook rt-gp-markers "$(payload_full general-purpose sonnet medium $'x\nESCALATION: one hard call needs taste\nDELTA-JUDGE: 0123abcd')")
assert_rc "the retired ESCALATION and DELTA-JUDGE lines are no reason: a general-purpose call with no ROUTE line is DENIED" 2 "$RC"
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

echo "--- fork, unmapped types and the retired escalation marker"
for case_name in fork:fork unmapped:some-plugin:agent; do
    n="${case_name%%:*}"; t="${case_name#*:}"; rm -f "$TMP/led-$n.jsonl"
    RC=$(run_hook "rt-$n" "$(payload_full "$t" sonnet medium x)" HIMMEL_ROUTE_LEDGER="$TMP/led-$n.jsonl")
    assert_rc "a $n call with no ROUTE line is allowed" 0 "$RC"
    assert_empty "a $n call leaves no ask row" "$(rows_in "$TMP/led-$n.jsonl" | grep -v '^0$')"
done
rm -f "$TMP/led-esc.jsonl"
RC=$(run_hook rt-esc "$(payload_full judge fable high $'x\nREASON: the verdict turns on a new ruling')" HIMMEL_ROUTE_LEDGER="$TMP/led-esc.jsonl")
assert_rc "a judge with a REASON line and no ROUTE line is allowed" 0 "$RC"
assert_rc "the reason is a logged deviation" "deviation REASON" "$(jq -r '.event + " " + .reason_source' "$TMP/led-esc.jsonl")"
rm -f "$TMP/led-esc2.jsonl"
RC=$(run_hook rt-esc2 "$(payload_full judge fable high $'x\nESCALATION: the verdict turns on a new ruling')" HIMMEL_ROUTE_LEDGER="$TMP/led-esc2.jsonl")
assert_rc "a judge with only the retired ESCALATION line is DENIED" 2 "$RC"
esc2_dev=""; esc2_jq=0
[ ! -e "$TMP/led-esc2.jsonl" ] || esc2_dev=$(jq -r 'select(.event == "deviation")' "$TMP/led-esc2.jsonl") || esc2_jq=$?
assert_rc "the ledger after the retired ESCALATION line is absent or parses" 0 "$esc2_jq"
assert_empty "the retired ESCALATION line leaves no deviation row" "$esc2_dev"
rm -f "$TMP/led-cj.jsonl"
RC=$(run_hook rt-cj "$(payload_full console-judge opus high x)" HIMMEL_ROUTE_LEDGER="$TMP/led-cj.jsonl")
assert_rc "a console-judge call with no ROUTE line is allowed" 0 "$RC"
assert_empty "a console-judge call leaves no row" "$(rows_in "$TMP/led-cj.jsonl" | grep -v '^0$')"

echo "--- judge and hard-call routes"
RC=$(run_hook rt-j3 "$(payload_full '' opus medium $'ROUTE: judge first non-trust abc1234\nx')" "${EF[@]}")
assert_rc "a first non-trust judge opening the J3 line passes on opus at medium" 0 "$RC"
RC=$(run_hook rt-j3-high "$(payload_full '' opus high $'ROUTE: judge first non-trust abc1234\nx')" "${EF[@]}")
assert_rc "the same J3 line at high is DENIED" 2 "$RC"
RC=$(run_hook rt-j1 "$(payload_full judge opus medium x)" "${EF[@]}")
assert_rc "a typed judge with no ROUTE line passes at medium" 0 "$RC"
RC=$(run_hook rt-j1-high "$(payload_full judge opus high x)" "${EF[@]}")
assert_rc "a typed judge with no ROUTE line is DENIED at high" 2 "$RC"
RC=$(run_hook rt-j0 "$(payload_full judge-ro opus high $'ROUTE: judge first trust abc1234\nx')" "${EF[@]}")
assert_rc "judge-ro on opus at high opening ROUTE: judge first trust passes (J0)" 0 "$RC"
RC=$(run_hook rt-j-pin "$(payload_full judge opus '' x)" "${EF[@]}" "${REPO_DEFS[@]}")
assert_rc "a typed judge with no effort is allowed from its file's pin" 0 "$RC"
RC=$(run_hook rt-delta "$(payload_full judge-ro sonnet high $'ROUTE: judge re-judge finding 0123abcd\nx')")
assert_rc "a judge opening ROUTE: judge re-judge finding on sonnet at high passes (J2)" 0 "$RC"
RC=$(run_hook rt-delta-old "$(payload_full judge-ro sonnet high $'x\nDELTA-JUDGE: 0123abcd')")
assert_rc "a judge carrying only the retired DELTA-JUDGE line on sonnet is DENIED" 2 "$RC"
assert_contains "the DELTA-JUDGE deny names the ROUTE form" "ROUTE: judge re-judge finding <head sha>" "$(errof rt-delta-old)"
assert_contains "the DELTA-JUDGE deny says the line is retired" "retired" "$(errof rt-delta-old)"
RC=$(run_hook rt-delta-old-opus-high "$(payload_full judge opus high $'x\nESCALATION: the verdict turns on a new ruling')" "${EF[@]}")
assert_rc "an Opus judge at an off-route effort (high) with a bare ESCALATION line and no ROUTE line is DENIED (codex-2 of PR 6547)" 2 "$RC"
RC=$(run_hook rt-reason-opus-high "$(payload_full judge opus high $'x\nREASON: the verdict turns on a new ruling')" "${EF[@]}")
assert_rc "an Opus judge at an off-route effort (high) with a usable REASON line and no ROUTE line is allowed" 0 "$RC"
RC=$(run_hook rt-reason-opus-weak "$(payload_full judge opus high $'x\nREASON: n/a')" "${EF[@]}")
assert_rc "an Opus judge at an off-route effort (high) with a placeholder REASON line is DENIED" 2 "$RC"
HC=$'ROUTE: hard-call tier-line:operator-ruling: one hard call, needs taste\nREASON: one hard call, needs taste'
RC=$(run_hook rt-hard "$(payload_full '' fable high "$HC")")
assert_rc "a ROUTE: hard-call call on fable passes" 0 "$RC"
RC=$(run_hook rt-hard-no "$(payload_full '' fable high $'x\nREASON: one hard call, needs taste')")
assert_rc "the same fable call with only a REASON reason is allowed" 0 "$RC"
RC=$(run_hook rt-hard-old "$(payload_full '' fable high $'x\nESCALATION: one hard call, needs taste')")
assert_rc "the same fable call with only the retired ESCALATION line is DENIED" 2 "$RC"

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
RC=$(run_hook rt-step "$(payload_full '' opus medium "$(RP research)")")
assert_contains "the off-route deny offers the step form" "ROUTE: research +1 evidence:" "$(errof rt-step)"
RC=$(run_hook rt-nostep "$(payload_full '' opus medium "$(RP research)")")
assert_contains "with no HIMMEL_ROUTE_* variable the step form is still offered" "ROUTE: research +1 evidence:" "$(errof rt-nostep)"
RC=$(run_hook rt-step-judge "$(payload_full judge sonnet high x)")
RC2=$(run_hook rt-step-hard "$(payload_full '' opus high "$HC")" HIMMEL_ROUTE_LEDGER="$TMP/led-step-hard.jsonl")
assert_rc "a hard-call with legacy reason is allowed" 0 "$RC2"
assert_rc "the legacy reason is logged" "deviation one hard call, needs taste" "$(jq -r '.event + " " + .reason' "$TMP/led-step-hard.jsonl")"
RC2=$(run_hook rt-step-hard-bare "$(payload_full '' opus high 'ROUTE: hard-call')")
case "$(errof rt-step-judge)$(errof rt-step-hard-bare)" in *"+1"*) echo "FAIL a judge or hard-call deny offers the step form"; fail=$((fail + 1)) ;; *) echo "ok   a judge or hard-call deny offers no step form"; pass=$((pass + 1)) ;; esac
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
RC=$(run_hook rp-otherkind "$(payload_full ticket-auditor opus medium "$(RP audit)")" HIMMEL_ROUTE_TRUST=yes "${REPO_DEFS[@]}" HIMMEL_ROUTE_LEDGER="$TMP/rp-otherkind.jsonl")
assert_rc "rp-otherkind matches the stated route" 0 "$RC"
assert_rc "rp-otherkind records the self-declared kind" "self-declared" "$(jq -r '.warnings[] | select(. == "self-declared")' "$TMP/rp-otherkind.jsonl")"
RC=$(run_hook rp-notleaf "$(payload_full brief-drafter sonnet medium "$(RP research)")" "${REPO_DEFS[@]}" HIMMEL_ROUTE_LEDGER="$TMP/rp-notleaf.jsonl")
assert_rc "rp-notleaf matches the stated route" 0 "$RC"
assert_rc "rp-notleaf records the self-declared kind" "self-declared" "$(jq -r '.warnings[] | select(. == "self-declared")' "$TMP/rp-notleaf.jsonl")"
RC=$(run_hook rp-cw "$(payload_full closure-writer sonnet '' x)" "${EF[@]}" "${REPO_DEFS[@]}")
assert_rc "a closure-writer call with no effort is allowed from its file's pin" 0 "$RC"

RC=$(run_hook hk-spawner "$(payload_full ticket-auditor haiku medium x)" CLAUDE_PROJECT_DIR="$TMP/spawner" HOME="$TMP/spawner")
assert_rc "a ticket-auditor definition that keeps the Agent tool runs the Haiku row" 0 "$RC"

echo "--- the router cannot run, or hangs"
make_repo() {
    mkdir -p "$1/scripts/hooks" "$1/scripts/guardrails" "$1/scripts/lib" "$1/scripts/models"
    cp "$HOOK" "$1/scripts/hooks/"
    cp "$REPO_ROOT/scripts/lib/supported-models.cjs" "$REPO_ROOT/scripts/lib/judge-calibration.mjs" "$REPO_ROOT/scripts/lib/policy-home.cjs" "$1/scripts/lib/"
    cp "$REPO_ROOT/scripts/models/supported-models.json" "$1/scripts/models/"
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

echo "--- G1, G3, G6, G7: the reason line"
WHY='REASON: the second provider path needs a stronger reader'
CODE=(HIMMEL_ROUTE_CLASS=himmel-code)
RC=$(run_hook g1-yes "$(payload_full '' fable medium "ROUTE: research"$'\n'"$WHY")" "${CODE[@]}" HIMMEL_ROUTE_LEDGER="$TMP/g1.jsonl")
assert_rc "G1: an off-route fable call with a REASON line is allowed" 0 "$RC"
assert_contains "G1: the deviation is printed" "route-deviation:" "$(errof g1-yes)"
RC=$(run_hook g1-no "$(payload_full '' fable medium "$(RP research)")" "${CODE[@]}")
assert_rc "G1: the same call without the REASON line is DENIED" 2 "$RC"
assert_contains "G1: the deny names REASON:" "REASON:" "$(errof g1-no)"
RC=$(run_hook g1-fence "$(payload_full '' fable medium "ROUTE: research"$'\n```\n'"$WHY"$'\n```')" "${CODE[@]}")
assert_rc "G1: a REASON line inside a code fence does not count" 2 "$RC"
RC=$(run_hook g1-weak "$(payload_full '' fable medium $'ROUTE: research\nREASON: x x x x x x')" "${CODE[@]}")
assert_rc "G1: a junk reason does not count" 2 "$RC"
assert_contains "G1: the deny says why the reason did not count" "distinct words" "$(errof g1-weak)"

RC=$(run_hook g3-yes "$(payload_full '' claude-opus-5-9 medium "ROUTE: research"$'\n'"$WHY")" "${CODE[@]}")
assert_rc "G3: an unregistered Claude id with a reason is allowed" 0 "$RC"
assert_contains "G3: it is warned as unregistered-model" "unregistered-model" "$(errof g3-yes)"
for p in "ROUTE: research"$'\n'"$WHY" "$(RP research)"; do
    RC=$(run_hook g3-gem "$(payload_full '' gemini-9-zircon medium "$p")" "${CODE[@]}")
    assert_rc "G3: a non-Claude model is DENIED in process, with or without a reason" 2 "$RC"
    assert_contains "G3: the deny says unrunnable-in-process" "unrunnable-in-process" "$(errof g3-gem)"
    assert_contains "G3: the deny points to a T3 thread" "T3 thread" "$(errof g3-gem)"
    case "$(errof g3-gem)" in *"not supported"*) echo "FAIL G3: the deny says not supported"; fail=$((fail + 1)) ;; *) echo "ok   G3: the deny never says not supported"; pass=$((pass + 1)) ;; esac
done

RC=$(run_hook g6-yes "$(payload_full '' '' '' "ROUTE: research"$'\n'"$WHY")" "${CODE[@]}")
assert_rc "G6: no model with a reason is allowed" 0 "$RC"
RC=$(run_hook g6-adopter "$(payload_full '' '' '' "ROUTE: research"$'\n'"$WHY")" HIMMEL_ROUTE_CLASS=adopter-repo)
assert_rc "G6: it inherits the caller's Claude lane, so no egress check applies" 0 "$RC"
RC=$(run_hook g6-no "$(payload_full '' '' '' "$(RP research)")" "${CODE[@]}")
assert_rc "G6: no model and no reason is DENIED" 2 "$RC"
RC=$(run_hook g6-weak "$(payload_full '' '' '' $'ROUTE: research\nREASON: x x x x x x')" "${CODE[@]}")
assert_rc "G6: no model and a junk reason is DENIED" 2 "$RC"
assert_contains "G6: that deny asks for a model" "explicit model" "$(errof g6-weak)"

RC=$(run_hook g7 "$(payload_full '' fable medium $'ROUTE: research\nREASON: the verdict turns on a new ruling')" "${CODE[@]}" HIMMEL_ROUTE_LEDGER="$TMP/g7.jsonl")
assert_rc "G7: a REASON line alone allows" 0 "$RC"
assert_rc "G7: the row carries reason_source REASON and the line's text" "REASON the verdict turns on a new ruling" "$(jq -r '.reason_source + " " + .reason' "$TMP/g7.jsonl")"
RC=$(run_hook g7-old "$(payload_full '' fable medium $'ROUTE: research\nESCALATION: the verdict turns on a new ruling')" "${CODE[@]}" HIMMEL_ROUTE_LEDGER="$TMP/g7-old.jsonl")
assert_rc "G7: the retired ESCALATION line alone is DENIED" 2 "$RC"

echo "--- G9a, G9b: the guard's exit table"
make_repo "$TMP/r-stub"
cp -R "$REPO_ROOT/scripts/guardrails/." "$TMP/r-stub/scripts/guardrails/"
cp -R "$REPO_ROOT/scripts/lib/." "$TMP/r-stub/scripts/lib/"
cat > "$TMP/r-stub/scripts/lanes/route.mjs" <<'EOF'
import { appendFileSync, writeSync } from 'node:fs';
const mode = process.env.STUB_MODE;
appendFileSync(process.env.STUB_LOG, process.argv.slice(2).join(' ').replace(/\n/g, ' ') + '\n');
const hang = () => setInterval(() => {}, 1000);
if (process.argv[2] === 'record') process.exit(0);
if (mode === 'refuse-hang') { writeSync(1, 'keep: refuse egress the lane may not see this content\n'); hang(); }
else if (mode === 'pass-hang') { writeSync(1, 'keep: pass\n'); hang(); }
else if (mode === 'hang') hang();
else if (mode === 'refuse') { writeSync(1, 'keep: refuse bank-spent the bank is spent\n{"ok":false,"route":{"refusal":"bank-spent","next":"spent"}}\n'); process.exitCode = 3; }
else writeSync(1, 'keep: pass\n{"ok":true}\n');
EOF
stub() {
    local name="$1" mode="$2" json="$3"; shift 3
    rm -f "$TMP/stub-$name.log"
    run_copy "$name" "$TMP/r-stub" "$json" STUB_MODE="$mode" STUB_LOG="$TMP/stub-$name.log" "$@"
}
SON="$(payload_full '' sonnet medium "$(RP research)")"
GEM="$(payload_full '' gemini-9-zircon medium "$(RP research)")"
RC=$(stub s-ok ok "$(payload_full '' '' '' "ROUTE: research"$'\n'"$WHY")" HIMMEL_ROUTE_CLASS=adopter-repo)
assert_rc "G9a: a no-model call with a router answer and no reason field is DENIED" 2 "$RC"
assert_contains "G9a: a no-model call is sent with --inherit-claude" "--inherit-claude" "$(cat "$TMP/stub-s-ok.log")"
assert_contains "G9a: the guard passes --keep-line" "--keep-line" "$(cat "$TMP/stub-s-ok.log")"
RC=$(stub s-model ok "$SON" HIMMEL_ROUTE_CLASS=himmel-code)
assert_rc "G9a: keep: pass with exit 0 allows" 0 "$RC"
case "$(cat "$TMP/stub-s-model.log")" in *--inherit-claude*|*--escalation*) echo "FAIL G9a: a named-model call sends --inherit-claude or --escalation"; fail=$((fail + 1)) ;; *) echo "ok   G9a: a named-model call sends neither flag"; pass=$((pass + 1)) ;; esac
RC=$(stub s-exit3 refuse "$SON" HIMMEL_ROUTE_CLASS=himmel-code)
assert_rc "G9a: a KEEP refusal (exit 3) is DENIED" 2 "$RC"
assert_contains "G9a: the deny says a reason does not lift it" "does not lift" "$(errof s-exit3)"
RC=$(stub s-ovr refuse "$SON" ROUTE_GUARD_OK=1)
assert_rc "G9a: ROUTE_GUARD_OK=1 allows a call the router would refuse" 0 "$RC"
case "$(cat "$TMP/stub-s-ovr.log")" in "record --bypass"*) echo "ok   G9a: the override records a bypass and makes no verify call"; pass=$((pass + 1)) ;; *) echo "FAIL G9a: the override did not only record"; fail=$((fail + 1)) ;; esac
RC=$(stub s-rh refuse-hang "$SON" HIMMEL_ROUTE_CLASS=himmel-code)
assert_rc "G9b: keep: refuse then a hang is DENIED" 2 "$RC"
RC=$(stub s-ph pass-hang "$GEM" HIMMEL_ROUTE_CLASS=himmel-code)
assert_contains "G9b: keep: pass then a hang leaves an unchecked row" "toolu_test sess-test" "$(unchecked_row s-ph)"
RC=$(stub s-h hang "$GEM" HIMMEL_ROUTE_CLASS=adopter-repo)
assert_rc "G9b: a hang before keep: for a non-Claude model in adopter-repo is DENIED" 2 "$RC"
assert_contains "G9b: the deny reads keep-unchecked" "keep-unchecked" "$(errof s-h)"
mkdir -p "$TMP/salus-tree"; printf 'salus\n' > "$TMP/salus-tree/.himmel-class"
RC=$(stub s-salus hang "$(payload_full '' gemini-9-zircon medium "$(RP research)" "$TMP/salus-tree")" HIMMEL_ROUTE_CLASS=)
assert_contains "G9b: the same hang in a salus cwd is keep-unchecked" "keep-unchecked" "$(errof s-salus)"
RC=$(stub s-claude hang "$SON" HIMMEL_ROUTE_CLASS=adopter-repo)
assert_rc "G9b: the same hang for a Claude model is allowed" 0 "$RC"
assert_contains "G9b: with an unchecked row" "toolu_test sess-test" "$(unchecked_row s-claude)"
RC=$(stub s-code hang "$GEM" HIMMEL_ROUTE_CLASS=himmel-code)
assert_contains "G9b: in himmel-code the hang leaves an unchecked row" "toolu_test sess-test" "$(unchecked_row s-code)"
assert_contains "G9b: and the call is then only unrunnable" "unrunnable-in-process" "$(errof s-code)"
rm -f "$TMP/r-stub/scripts/guardrails/egress-matrix.json"
RC=$(stub s-nomatrix hang "$GEM" HIMMEL_ROUTE_CLASS=himmel-code)
assert_contains "G9b: with the matrix unreadable the same hang is keep-unchecked" "keep-unchecked" "$(errof s-nomatrix)"

echo "--- the two hooks read the same marker lines"
AGENT_GUARD="$SCRIPT_DIR/guard-agent-model.sh"
marker_case() {
    local label="$1" which="$2" want="$3" prompt="$4" got_a got_s
    rm -f "$TMP/led-mk.jsonl"
    if [ "$which" = E ]; then
        if printf '%s' "$(payload_full judge fable high "$prompt")" | bash "$AGENT_GUARD" >/dev/null 2>&1; then got_a=1; else got_a=0; fi
        run_hook mk-e "$(payload_full judge opus high "$prompt")" HIMMEL_ROUTE_LEDGER="$TMP/led-mk.jsonl" >/dev/null
        if jq -e '.reason_source == "REASON"' "$TMP/led-mk.jsonl" >/dev/null 2>&1; then got_s=1; else got_s=0; fi
    elif [ "$which" = X ]; then
        if printf '%s' "$(payload_full judge fable high "$prompt")" | bash "$AGENT_GUARD" >/dev/null 2>&1; then got_a=1; else got_a=0; fi
        run_hook mk-x "$(payload_full judge opus high "$prompt")" HIMMEL_ROUTE_LEDGER="$TMP/led-mk.jsonl" >/dev/null
        if jq -e '.reason_source != null' "$TMP/led-mk.jsonl" >/dev/null 2>&1; then got_s=1; else got_s=0; fi
    else
        if printf '%s' "$(payload_full judge-ro sonnet high "$prompt")" | bash "$AGENT_GUARD" >/dev/null 2>&1; then got_a=1; else got_a=0; fi
        RC=$(run_hook mk-d "$(payload_full judge-ro sonnet high "$prompt")" HIMMEL_ROUTE_LEDGER="$TMP/led-mk.jsonl")
        if [ "$RC" = 0 ]; then got_s=1; else got_s=0; fi
    fi
    assert_rc "$label: guard-agent-model.sh and guard-subagent-model.sh both count it as $want" "$want $want" "$got_a $got_s"
}
marker_case "a plain REASON line" E 1 $'x\nREASON: one hard call needs taste'
marker_case "an indented REASON line" E 1 $'x\n   REASON: indented reason here'
marker_case "a REASON line with a carriage return" E 1 $'x\nREASON: carriage return reason\r'
marker_case "a REASON mid-sentence" E 0 $'see REASON: mid sentence'
marker_case "a REASON with an empty reason" E 0 $'x\nREASON:'
marker_case "a plain retired ESCALATION line" X 0 $'x\nESCALATION: one hard call needs taste'
marker_case "an indented retired ESCALATION line" X 0 $'x\n   ESCALATION: indented reason here'
marker_case "a retired ESCALATION line with a carriage return" X 0 $'x\nESCALATION: carriage return reason\r'
marker_case "a plain ROUTE re-judge finding line" D 1 $'ROUTE: judge re-judge finding 0123abcd\nx'
marker_case "a ROUTE re-judge finding line with a carriage return" D 1 $'ROUTE: judge re-judge finding 0123abcd\r\nx'
marker_case "an indented ROUTE re-judge finding line" D 0 $'  ROUTE: judge re-judge finding 0123abcd\nx'
marker_case "a ROUTE re-judge finding line on the second line" D 0 $'x\nROUTE: judge re-judge finding 0123abcd'
marker_case "a ROUTE re-judge finding mid-sentence" D 0 $'note ROUTE: judge re-judge finding 0123abcd is fine'
marker_case "a plain retired DELTA-JUDGE line" D 0 $'x\nDELTA-JUDGE: 0123abcd'
marker_case "an indented retired DELTA-JUDGE line" D 0 $'x\n  DELTA-JUDGE: 0123abcd'

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
