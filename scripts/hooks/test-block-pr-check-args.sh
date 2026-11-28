#!/usr/bin/env bash
# Smoke test for scripts/hooks/block-pr-check-args.sh.
#
# Usage: bash scripts/hooks/test-block-pr-check-args.sh
#
# Exit codes:
#   0 - all cases passed
#   1 - at least one case failed
#
# The payload shapes below are not invented: they are the UserPromptExpansion
# stdin schema read out of the installed build (claude.exe 2.1.251) —
# `expansion_type`, `command_name`, `command_args`, `command_source`, `prompt`.
# The published docs name `command_input` and `expanded_prompt` instead; those
# fields do not exist in the binary, so a test written from the docs would have
# passed against a hook that never fires. Case (xi) is the guard against that:
# it feeds the DOC-shaped payload and asserts the hook does not read it as a
# bare invocation.
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/block-pr-check-args.sh"

FAILED=0

run_case() {
    local input="$1"
    local env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        printf '%s' "$input" | env "$env_assign" bash "$HOOK" >/dev/null 2>&1
    else
        printf '%s' "$input" | bash "$HOOK" >/dev/null 2>&1
    fi
    echo "$?"
}

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label - expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

j_exp() {
    local name="$1" args="$2" type="${3:-slash_command}"
    printf '{"hook_event_name":"UserPromptExpansion","expansion_type":%s,"command_name":%s,"command_args":%s,"command_source":"project","prompt":"/pr-check"}' \
        "$(printf '%s' "$type" | jq -Rs .)" \
        "$(printf '%s' "$name" | jq -Rs .)" \
        "$(printf '%s' "$args" | jq -Rs .)"
}

assert_rc "(i) plain repo path"        2 "$(run_case "$(j_exp pr-check '/c/Users/x/other-repo')")"
assert_rc "(ii) relative path"         2 "$(run_case "$(j_exp pr-check '../sibling')")"
assert_rc "(iii) bare word"            2 "$(run_case "$(j_exp pr-check 'simplify')")"
assert_rc "(iv) leading-slash name"    2 "$(run_case "$(j_exp /pr-check '/some/path')")"
assert_rc "(v) apostrophe in path"     2 "$(run_case "$(j_exp pr-check "/repos/o'brien/x")")"
# shellcheck disable=SC2016 # deliberate: literal payload, must not expand
assert_rc "(vi) command substitution"  2 "$(run_case "$(j_exp pr-check '/tmp/$(id)')")"
# shellcheck disable=SC2016 # deliberate: literal payload, must not expand
assert_rc "(vii) backticks"            2 "$(run_case "$(j_exp pr-check '/tmp/`id`')")"
# shellcheck disable=SC2016 # deliberate: literal payload, must not expand
assert_rc "(viii) braced expansion"    2 "$(run_case "$(j_exp pr-check '${HOME}/x')")"
assert_rc "(ix) semicolon chain"       2 "$(run_case "$(j_exp pr-check '/tmp/x;touch /tmp/pwned')")"
assert_rc "(x) newline in argument"    2 "$(run_case "$(j_exp pr-check '/tmp/x
/tmp/y')")"

assert_rc "(A) bare invocation"        0 "$(run_case "$(j_exp pr-check '')")"
assert_rc "(B) trailing space only"    0 "$(run_case "$(j_exp pr-check ' ')")"
assert_rc "(C) tab/newline only"       0 "$(run_case "$(j_exp pr-check '
')")"
assert_rc "(D) other command w/ arg"   0 "$(run_case "$(j_exp worktree 'feat/x')")"
assert_rc "(E) other command bare"     0 "$(run_case "$(j_exp clean '')")"
assert_rc "(F) mcp_prompt w/ arg"      0 "$(run_case "$(j_exp pr-check '/some/path' mcp_prompt)")"

assert_rc "(G) PR_CHECK_ARGS_OK=1"     0 "$(run_case "$(j_exp pr-check '/some/path')" 'PR_CHECK_ARGS_OK=1')"

assert_rc "(H) malformed JSON"         2 "$(run_case 'not json at all')"
assert_rc "(I) empty stdin"            2 "$(run_case '')"

doc_shaped='{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":"pr-check","command_args":"/real/field/path","command_input":"","expanded_prompt":"/pr-check"}'
assert_rc "(xi) real field wins over doc decoys" 2 "$(run_case "$doc_shaped")"
doc_only='{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":"pr-check","command_args":"","command_input":"/doc/field/path","expanded_prompt":"/pr-check /doc/field/path"}'
assert_rc "(xii) doc-only fields are not an argument" 0 "$(run_case "$doc_only")"

drift_no_type='{"hook_event_name":"UserPromptExpansion","command_name":"pr-check","command_args":"/some/path"}'
assert_rc "(xvi) missing expansion_type still BLOCKS"   2 "$(run_case "$drift_no_type")"
drift_new_type='{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command_v2","command_name":"pr-check","command_args":"/some/path"}'
assert_rc "(xvii) renamed expansion_type still BLOCKS"  2 "$(run_case "$drift_new_type")"
drift_no_args='{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":"pr-check"}'
assert_rc "(xviii) missing command_args BLOCKS"         2 "$(run_case "$drift_no_args")"
drift_no_name='{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_args":"/some/path"}'
assert_rc "(xix) missing command_name still BLOCKS"     2 "$(run_case "$drift_no_name")"
null_args='{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":"pr-check","command_args":null}'
assert_rc "(xxii) null command_args BLOCKS"             2 "$(run_case "$null_args")"
null_name='{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":null,"command_args":"/some/path"}'
assert_rc "(xxiii) null command_name BLOCKS"            2 "$(run_case "$null_name")"
null_type='{"hook_event_name":"UserPromptExpansion","expansion_type":null,"command_name":"pr-check","command_args":"/some/path"}'
assert_rc "(xxiv) null expansion_type still BLOCKS"     2 "$(run_case "$null_type")"
num_args='{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":"pr-check","command_args":42}'
assert_rc "(xxv) non-string command_args BLOCKS"        2 "$(run_case "$num_args")"
assert_rc "(xx) other command still allowed"            0 "$(run_case "$(j_exp worktree '/some/path')")"
assert_rc "(xxi) explicit mcp_prompt still allowed"     0 "$(run_case "$(j_exp pr-check '/some/path' mcp_prompt)")"

secret='ZZCANARY7f3a'
msg="$(printf '%s' "$(j_exp pr-check "/tmp/$secret")" | bash "$HOOK" 2>&1 >/dev/null)"
if grep -qF -- "$secret" <<< "$msg"; then
    echo "FAIL (xiii) refusal message echoes the argument back ($secret found in stderr)"
    FAILED=$((FAILED + 1))
else
    echo "PASS (xiii) refusal message does not echo the argument back"
fi
if grep -qF -- "$secret" <<< "prefix $secret suffix"; then
    echo "PASS (xiv) canary grep positive control"
else
    echo "FAIL (xiv) canary grep positive control - the (xiii) check is vacuous"
    FAILED=$((FAILED + 1))
fi
if grep -q 'cwd selects the repo under review' <<< "$msg"; then
    echo "PASS (xv) refusal names the remedy"
else
    echo "FAIL (xv) refusal does not name the remedy"
    FAILED=$((FAILED + 1))
fi
if grep -qiE 'ruling|HIMMEL-[0-9]' <<< "$msg"; then
    echo "FAIL (xxii) refusal cites an internal ruling or ticket number"
    FAILED=$((FAILED + 1))
else
    echo "PASS (xxii) refusal cites no internal ruling or ticket number"
fi

if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$FAILED FAILED"
exit 1
