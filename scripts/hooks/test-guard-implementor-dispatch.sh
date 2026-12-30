#!/usr/bin/env bash
# Tests for the composed lane-routing and bank policies.
# Hermetic: lane availability, usage caches, and override logs use fixtures.
#
# Usage: bash scripts/hooks/test-guard-implementor-dispatch.sh
set -uo pipefail
KEY_PFX=HIMMEL
kp=$(printf "%s" "$KEY_PFX" | tr '[:upper:]' '[:lower:]')

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$SCRIPT_DIR/guard-implementor-dispatch.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

TMP="$(mktemp -d "${TMPDIR:-/tmp}/himmel-impl-guard.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/home"
printf '%s\n' '{"oauthAccount":{"accountUuid":"impl-guard-fixture"}}' > "$TMP/home/.claude.json"

pass=0
fail=0

REG_CLAUDEX="$TMP/claudex.json"
REG_GLM="$TMP/glm.json"
REG_NONE="$TMP/none"
REG_BOTH="$TMP/both.json"
printf '%s\n' '{"lanes":[{"id":"claudex","class":"impl","probe":{"kind":"always"}}]}' > "$REG_CLAUDEX"
printf '%s\n' '{"lanes":[{"id":"glm","class":"impl","probe":{"kind":"always"}}]}' > "$REG_GLM"
printf '%s\n' '{"lanes":[{"id":"sonnet","class":"claude-tier","probe":{"kind":"always"}}]}' > "$REG_NONE"
printf '%s\n' '{"lanes":[{"id":"claudex","class":"impl","probe":{"kind":"always"}},{"id":"glm","class":"impl","probe":{"kind":"always"}}]}' > "$REG_BOTH"

FAKE_REPO_NO_CLAUDEX="$TMP/fake-repo-no-claudex"
mkdir -p "$FAKE_REPO_NO_CLAUDEX/scripts/lanes" "$FAKE_REPO_NO_CLAUDEX/scripts/telegram"
cp "$REPO_ROOT/scripts/lanes/resolve.mjs" "$FAKE_REPO_NO_CLAUDEX/scripts/lanes/resolve.mjs"
cp "$REPO_ROOT/scripts/lanes/probe.mjs" "$FAKE_REPO_NO_CLAUDEX/scripts/lanes/probe.mjs"
cp "$REPO_ROOT/scripts/lanes/bank-status-core.mjs" "$FAKE_REPO_NO_CLAUDEX/scripts/lanes/bank-status-core.mjs"
cp "$REPO_ROOT/scripts/lanes/profile-managed.cjs" "$FAKE_REPO_NO_CLAUDEX/scripts/lanes/profile-managed.cjs"
: > "$FAKE_REPO_NO_CLAUDEX/scripts/telegram/spawn-glm.ts"

FAKE_REPO_NO_BANK="$TMP/fake-repo-no-bank"
mkdir -p "$FAKE_REPO_NO_BANK/scripts/lanes" "$FAKE_REPO_NO_BANK/scripts/telegram"
cp "$REPO_ROOT/scripts/lanes/resolve.mjs" "$FAKE_REPO_NO_BANK/scripts/lanes/resolve.mjs"
cp "$REPO_ROOT/scripts/lanes/probe.mjs" "$FAKE_REPO_NO_BANK/scripts/lanes/probe.mjs"
cp "$REPO_ROOT/scripts/lanes/bank-status-core.mjs" "$FAKE_REPO_NO_BANK/scripts/lanes/bank-status-core.mjs"
cp "$REPO_ROOT/scripts/lanes/profile-managed.cjs" "$FAKE_REPO_NO_BANK/scripts/lanes/profile-managed.cjs"
: > "$FAKE_REPO_NO_BANK/scripts/telegram/spawn-claudex.ts"
: > "$FAKE_REPO_NO_BANK/scripts/telegram/spawn-glm.ts"

FAKE_REPO_FULL="$TMP/fake-repo-full"
mkdir -p "$FAKE_REPO_FULL/scripts/telegram"
for _e in "$REPO_ROOT"/scripts/*; do
    [ "$(basename "$_e")" = telegram ] || ln -s "$_e" "$FAKE_REPO_FULL/scripts/$(basename "$_e")"
done
for _e in "$REPO_ROOT"/scripts/telegram/*; do
    ln -s "$_e" "$FAKE_REPO_FULL/scripts/telegram/$(basename "$_e")"
done
: > "$FAKE_REPO_FULL/scripts/telegram/spawn-claudex.ts"
unset _e

BASH_ABS=$(command -v bash)
if [ -z "$BASH_ABS" ]; then
    echo "FATAL: cannot resolve bash on PATH" >&2
    exit 1
fi
case "$BASH_ABS" in
    /*) ;;
    *) echo "FATAL: bash resolved to a non-absolute path ('$BASH_ABS') — this fixture invokes it after a cd and/or as a shim shebang, both of which need an absolute path" >&2; exit 1 ;;
esac

STUB_PATH_NO_BUN_DIR="$TMP/no-bun-bin"
mkdir -p "$STUB_PATH_NO_BUN_DIR"
for _t in cat jq tr sed grep dirname node stat date awk; do
    _tpath=$(command -v "$_t" 2>/dev/null) || { echo "FATAL: cannot resolve '$_t' on PATH to build the bun-missing allowlist" >&2; exit 1; }
    printf '#!%s\nexec "%s" "$@"\n' "$BASH_ABS" "$_tpath" > "$STUB_PATH_NO_BUN_DIR/$_t"
    chmod +x "$STUB_PATH_NO_BUN_DIR/$_t"
done
unset _t _tpath
STUB_PATH_NO_BUN="$STUB_PATH_NO_BUN_DIR"

_missing=""
for _t in cat jq tr sed grep dirname node stat date awk; do
    PATH="$STUB_PATH_NO_BUN" command -v "$_t" >/dev/null 2>&1 || _missing="$_missing $_t"
done
if PATH="$STUB_PATH_NO_BUN" command -v bun >/dev/null 2>&1; then
    echo "FAIL fixture control: allowlist PATH still resolves bun"
    fail=$((fail + 1))
elif [ -n "$_missing" ]; then
    echo "FAIL fixture control: allowlist PATH missing required tool(s):$_missing"
    fail=$((fail + 1))
else
    echo "PASS fixture control: allowlist PATH resolves no bun and every required tool"
    pass=$((pass + 1))
fi
unset _t _missing

STUB_BUN_DIR="$TMP/stub-bun-bin"
mkdir -p "$STUB_BUN_DIR"
cat > "$STUB_BUN_DIR/bun" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$STUB_BUN_DIR/bun"

BANK_FUNDED_CMD="printf 'claudex funded\\nglm funded\\n'"
BANK_CLAUDEX_SPENT_CMD="printf 'claudex spent\\nglm funded\\n'"
BANK_BOTH_SPENT_CMD="printf 'claudex spent\\nglm spent\\n'"
BANK_CLAUDEX_UNKNOWN_CMD="printf 'claudex unknown unmeasurable\\nglm funded measured\\n'"
BANK_GARBAGE_CMD="printf 'claudex ???\\nglm ???\\n'"
BANK_HANG_CMD="sleep 30"

READY_ALL_CMD="printf 'claudex ready\\nglm ready\\n'"
READY_CLAUDEX_DOWN_CMD="printf 'claudex down\\nglm ready\\n'"
READY_BOTH_DOWN_CMD="printf 'claudex down\\nglm down\\n'"
READY_GARBAGE_CMD="printf 'claudex ???\\nglm ???\\n'"
READY_HANG_CMD="sleep 30"

REG_BOTH_GATED="$TMP/both-gated.json"
printf '%s\n' '{"lanes":[{"id":"claudex","class":"impl","probe":{"kind":"always"},"readiness":{"passesRequired":2}},{"id":"glm","class":"impl","probe":{"kind":"always"},"readiness":{"passesRequired":2}}]}' > "$REG_BOTH_GATED"
LEDGER_CLAUDEX_READY="$TMP/ledger-claudex-ready.jsonl"
printf '%s\n' \
    '{"v":1,"ev":"end","flow":"verify-return","note":"PASS ACME-1 claudex/w1"}' \
    '{"v":1,"ev":"end","flow":"verify-return","note":"PASS ACME-1 claudex/w2"}' \
    > "$LEDGER_CLAUDEX_READY"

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

assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F "$needle"; then
        echo "FAIL $label — unexpectedly contains '$needle'"
        echo "  actual: $haystack"
        fail=$((fail + 1))
    else
        echo "ok   $label"
        pass=$((pass + 1))
    fi
}

payload() {
    jq -nc --arg st "$1" --arg m "$2" --arg d "$3" --arg p "$4" \
        '{tool_name:"Agent",session_id:"sess-test",tool_input:{subagent_type:$st,description:$d,prompt:$p,model:$m}}'
}

payload_no_model() {
    jq -nc --arg st "$1" --arg d "$2" --arg p "$3" \
        '{tool_name:"Agent",session_id:"sess-test",tool_input:{subagent_type:$st,description:$d,prompt:$p}}'
}

large_payload() {
    jq -nc '{tool_name:"Agent",session_id:"sess-test",tool_input:{subagent_type:"general-purpose",description:"large classifier fixture",prompt:("implement the fix "+("padding "*20000)),model:"sonnet"}}'
}

mkcache() {
    printf '{"five_hour":{"utilization":%s,"resets_at":"%s"}}' "$2" "$(( $(date +%s) + 3600 ))" > "$1"
}

mkcache_both() {
    printf '{"five_hour":{"utilization":%s,"resets_at":"%s"},"seven_day":{"utilization":%s,"resets_at":"%s"}}' \
        "$2" "$(( $(date +%s) + 3600 ))" "$3" "$(( $(date +%s) + 3600 ))" > "$1"
}

WG_ON_CFG="$TMP/wg-on"
mkdir -p "$WG_ON_CFG"
printf '{"policy":{"workflowGuards":{"implementor_lane_steering":true}}}\n' > "$WG_ON_CFG/config.json"

run_hook() {
    local name="$1" registry="$2" json="$3"; shift 3
    printf '%s' "$json" | HIMMEL_CONFIG_DIR="$WG_ON_CFG" env -u IMPL_GUARD_OK -u IMPL_GUARD_DISABLE -u IMPL_GUARD_HARD -u IMPL_GUARD_WARN -u IMPL_GUARD_WEEKLY_HARD -u IMPL_GUARD_WEEKLY_WARN -u CADENCE_USAGE_MAX_PCT -u IMPL_GUARD_USAGE_STATUS_CMD -u IMPL_GUARD_USAGE_BUDGET_SECS HOME="$TMP/home" CLAUDE_ACCOUNT_CONFIG="$TMP/home/.claude.json" USAGE_LIFT_FILE="$TMP/no-lift.json" CLAUDE_PROJECT_DIR="$FAKE_REPO_FULL" LANES_REGISTRY="$registry" PATH="$STUB_BUN_DIR:$PATH" IMPL_GUARD_USAGE_STATUS_CMD="$BANK_FUNDED_CMD" IMPL_GUARD_READINESS_CMD="$READY_ALL_CMD" "$@" "$BASH_ABS" "$HOOK" \
        >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}

combined_output() {
    cat "$TMP/out-$1" "$TMP/err-$1" 2>/dev/null
}

echo "=== default OFF lane steering keeps 80%/85% quota hard-cap ==="
CACHE_DEF_LOW="$TMP/cache-def-low.json"
CACHE_DEF_HOT="$TMP/cache-def-hot.json"
mkcache "$CACHE_DEF_LOW" 20
mkcache "$CACHE_DEF_HOT" 85
RC_DEF_ALLOW=$(run_hook def-lane-off "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the guard and commit the changes.')" HIMMEL_CONFIG_DIR="$TMP/none" IMPL_GUARD_CACHE_PATH="$CACHE_DEF_LOW")
assert_rc "default OFF allows Agent implementation even when claudex is available" 0 "$RC_DEF_ALLOW"
RC_DEF_QUOTA=$(run_hook def-quota-still-on "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the guard and commit the changes.')" HIMMEL_CONFIG_DIR="$TMP/none" IMPL_GUARD_CACHE_PATH="$CACHE_DEF_HOT")
assert_rc "default OFF lane steering STILL enforces 80% 5h quota hard-cap" 2 "$RC_DEF_QUOTA"

echo "=== lane-routing policy ==="

RC1=$(run_hook impl-claudex "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the guard and commit the changes.')")
assert_rc "implementation + claudex available refuses" 2 "$RC1"
ERR1=$(cat "$TMP/err-impl-claudex")
assert_contains "claudex refusal names dispatcher" "bun scripts/telegram/spawn-claudex.ts '<prompt>' --name <slug> --timeout-mins <n> --effort high" "$ERR1"
assert_rc "claudex refusal is one line" 1 "$(wc -l < "$TMP/err-impl-claudex" | tr -d ' ')"

RETIRED_REVIEWER="pr-review-""toolkit-himmel:code-reviewer"
RC_RETIRED=$(run_hook retired-reviewer "$REG_CLAUDEX" "$(payload "$RETIRED_REVIEWER" sonnet 'Implement the fix' 'Write the guard and commit the changes.')")
assert_rc "retired reviewer name does not bypass implementation routing" 2 "$RC_RETIRED"
assert_contains "retired reviewer refusal names the claudex dispatcher" "bun scripts/telegram/spawn-claudex.ts" "$(combined_output retired-reviewer)"

RC1JN=$(run_hook impl-judge-ro-new "$REG_CLAUDEX" "$(payload judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
assert_rc "judge-ro (new id, tools Read/Grep/Glob/Bash only) is lane-exempt like Explore even on an implementation-shaped brief" 0 "$RC1JN"

RC1JX=$(run_hook impl-x-judge-ro "$REG_CLAUDEX" "$(payload x-judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
assert_rc "x-judge-ro does not match the judge-ro exemption" 2 "$RC1JX"

JRW_ROOT="$TMP/judge-ro-write-repo"
mkdir -p "$JRW_ROOT/scripts/hooks" "$JRW_ROOT/scripts/lib" "$JRW_ROOT/.claude/agents"
cp "$HOOK" "$JRW_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
cp "$REPO_ROOT/scripts/lib/py-armor.sh" "$REPO_ROOT/scripts/lib/usage-lift.sh" "$REPO_ROOT/scripts/lib/usage-cache-identity.sh" "$JRW_ROOT/scripts/lib/"
printf -- '---\nname: judge-ro\ntools: Read, Grep, Glob, Bash, Write\nmodel: opus\n---\n' > "$JRW_ROOT/.claude/agents/judge-ro.md"
REAL_HOOK="$HOOK"
HOOK="$JRW_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
RC1JW=$(run_hook impl-judge-ro-write "$REG_CLAUDEX" "$(payload judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
HOOK="$REAL_HOOK"
assert_rc "judge-ro whose agent file pins Read/Grep/Glob/Bash/Write is lane-exempt (guard-judge-write-scope.sh confines the Write)" 0 "$RC1JW"

printf -- '---\nname: judge-ro\ntools: Read, Grep, Glob, Bash, Write, Edit\nmodel: opus\n---\n' > "$JRW_ROOT/.claude/agents/judge-ro.md"
HOOK="$JRW_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
RC1JE=$(run_hook impl-judge-ro-edit "$REG_CLAUDEX" "$(payload judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
HOOK="$REAL_HOOK"
assert_rc "judge-ro whose agent file also declares Edit is not lane-exempt" 2 "$RC1JE"

printf -- '---\nname: judge-ro\ntools: Read, Grep, Glob, Bash, Write, WebFetch, WebSearch\nmodel: opus\n---\n' > "$JRW_ROOT/.claude/agents/judge-ro.md"
HOOK="$JRW_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
RC1JF=$(run_hook impl-judge-ro-web "$REG_CLAUDEX" "$(payload judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
HOOK="$REAL_HOOK"
assert_rc "judge-ro whose agent file pins Read/Grep/Glob/Bash/Write/WebFetch/WebSearch is lane-exempt" 0 "$RC1JF"

printf -- '---\nname: judge-ro\ntools: Read, Grep, Glob, Bash, Write, WebFetch, WebSearch, Edit\nmodel: opus\n---\n' > "$JRW_ROOT/.claude/agents/judge-ro.md"
HOOK="$JRW_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
RC1JG=$(run_hook impl-judge-ro-web-edit "$REG_CLAUDEX" "$(payload judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
HOOK="$REAL_HOOK"
assert_rc "judge-ro with the fetch tools plus Edit is not lane-exempt" 2 "$RC1JG"

for narrow in 'Read, Bash' 'Read, Bash, Write' 'Read, Bash, Write, WebFetch, WebSearch'; do
    printf -- '---\nname: judge-ro\ntools: %s\nmodel: opus\n---\n' "$narrow" > "$JRW_ROOT/.claude/agents/judge-ro.md"
    HOOK="$JRW_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
    RC1JNW=$(run_hook impl-judge-ro-narrow "$REG_CLAUDEX" "$(payload judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
    HOOK="$REAL_HOOK"
    assert_rc "judge-ro whose agent file pins $narrow is lane-exempt" 0 "$RC1JNW"
done

for narrow_edit in 'Read, Bash, Edit' 'Read, Bash, Write, WebFetch, WebSearch, Edit'; do
    printf -- '---\nname: judge-ro\ntools: %s\nmodel: opus\n---\n' "$narrow_edit" > "$JRW_ROOT/.claude/agents/judge-ro.md"
    HOOK="$JRW_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
    RC1JNE=$(run_hook impl-judge-ro-narrow-edit "$REG_CLAUDEX" "$(payload judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
    HOOK="$REAL_HOOK"
    assert_rc "judge-ro whose agent file pins $narrow_edit is not lane-exempt" 2 "$RC1JNE"
done

RC1JR=$(run_hook impl-judge-ro-real "$REG_CLAUDEX" "$(payload judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
assert_rc "the real judge-ro.md is lane-exempt" 0 "$RC1JR"

printf -- '---\nname: console-judge-ro\ntools: Read, Grep, Glob, Bash\nmodel: opus\n---\n' > "$JRW_ROOT/.claude/agents/console-judge-ro.md"
HOOK="$JRW_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
RC1JO=$(run_hook impl-console-judge-ro "$REG_CLAUDEX" "$(payload console-judge-ro sonnet 'Judge PR 1513' 'Fix the failing test, commit the changes and write the verdict.')")
HOOK="$REAL_HOOK"
assert_rc "console-judge-ro (old id) is not lane-exempt" 2 "$RC1JO"

RC2=$(run_hook impl-glm "$REG_GLM" "$(payload claude sonnet 'Fix the failing shell test' 'Land the fix.')" IMPL_GUARD_CACHE_PATH="$TMP/no-such-cache.json")
assert_rc "implementation + registered glm never refuses toward dropped glm" 0 "$RC2"
assert_not_contains "registered glm never names spawn-glm" "spawn-glm" "$(combined_output impl-glm)"

RC3=$(run_hook research "$REG_CLAUDEX" "$(payload general-purpose sonnet "Research ${KEY_PFX}-1513" 'Investigate how to fix the routing drift; report findings only, read-only.')")
assert_rc "research-shaped dispatch allowed" 0 "$RC3"
assert_empty "research-shaped dispatch silent" "$(combined_output research)"

RC4=$(run_hook research-then-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet "Investigate and fix ${KEY_PFX}-1513" 'Research the cause and then implement the fix.')")
assert_rc "research followed by implementation refuses" 2 "$RC4"

TABLE_STATS=$'Cluster the tickets by subject and rank by value.\n\n| prefix | commits |\n|---|---|\n| fix: | 112 |\n| feat: | 40 |'
RC4T=$(run_hook table-data "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Cluster backlog' "$TABLE_STATS")")
assert_rc "1608: a table row is NOT stripped (an order in a step table is an order), over-refusal accepted" 2 "$RC4T"

TABLE_ORDER=$'Do the steps below.\n| 1 | Implement the retry in foo.sh |'
RC4TO=$(run_hook table-order "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Steps' "$TABLE_ORDER")")
assert_rc "1608: an order written in a table row refuses" 2 "$RC4TO"

CODE_SPAN=$'Cluster commit churn by theme; the `fix:` share is high.'
RC4S=$(run_hook code-span "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Group churn' "$CODE_SPAN")")
assert_rc "1608: fix: in an inline-code span is allowed" 0 "$RC4S"

FENCED=$'Cluster the churn below by theme.\n```\nfix: 112\nfeat: 40\n```'
RC4F=$(run_hook fenced-data "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Group churn' "$FENCED")")
assert_rc "1608: fix: in a fenced block is allowed" 0 "$RC4F"

UNCLOSED=$'Look at this\n```\nFix the parser bug in parse.sh.'
RC4X=$(run_hook unclosed-fence "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Group churn' "$UNCLOSED")")
assert_rc "1608: an unclosed fence strips nothing (its only signal follows the fence)" 2 "$RC4X"

FENCE4=$'Cluster the churn.\n````\nquote\n```\nmore\n````\nFix the parser bug in parse.sh.\n```'
RC4W=$(run_hook fence-four-inner-three "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Group churn' "$FENCE4")")
assert_rc "1608: a 3-backtick line inside a 4-backtick block does not close it (CommonMark), the order after it refuses" 2 "$RC4W"

TILDE=$'Cluster the churn below by theme.\n~~~\nfix: 112\n~~~'
RC4V=$(run_hook tilde-fence "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Group churn' "$TILDE")")
assert_rc "1608: fix: in a tilde fence is allowed" 0 "$RC4V"

IMPL_PLUS_TABLE=$'Implement the parser change and commit the changes.\n\n| prefix | commits |\n|---|---|\n| fix: | 112 |'
RC4U=$(run_hook impl-plus-table "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Implement parser' "$IMPL_PLUS_TABLE")")
assert_rc "1608: implementation prompt that also has a table still refuses" 2 "$RC4U"
assert_contains "1608: refusal names the Plan route" 'subagent_type: "Plan"' "$(cat "$TMP/err-impl-plus-table")"
assert_rc "1608: refusal stays one line" 1 "$(wc -l < "$TMP/err-impl-plus-table" | tr -d ' ')"

RC4A=$(run_hook resolve-review-findings "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Resolve review findings' 'Resolve the review findings.')")
assert_rc "resolve review findings refuses" 2 "$RC4A"

RC4B=$(run_hook review-address-findings "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Review and address findings' 'Review and address findings.')")
assert_rc "review and address findings refuses" 2 "$RC4B"

RC4C=$(run_hook review-then-resolve "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Review then resolve feedback' 'Review, then resolve feedback.')")
assert_rc "review then resolve feedback refuses" 2 "$RC4C"

RC4D=$(run_hook pure-research "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Research lane routing' 'Research how the lane router picks a model.')")
assert_rc "pure lane-router research remains allowed" 0 "$RC4D"
assert_empty "pure lane-router research remains silent" "$(combined_output pure-research)"

RC81=$(run_hook research-then-edit "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the parser module, then edit the config file.')")
assert_rc "'research X, then edit Y' is governed like a direct implementation dispatch" 2 "$RC81"
assert_contains "'research X, then edit Y' names the claudex dispatcher" "bun scripts/telegram/spawn-claudex.ts" "$(combined_output research-then-edit)"

RC82=$(run_hook investigate-then-modify "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Investigate the routing logic, then modify the config.')")
assert_rc "'investigate X, then modify Y' is governed like a direct implementation dispatch" 2 "$RC82"

RC83=$(run_hook lookat-then-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Router work' 'Look at the router and then fix the parser.')")
assert_rc "'look at A and then fix B' stays governed (unaffected by the gate reorder)" 2 "$RC83"

RC84=$(run_hook investigate-afterwards-implement "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Drift work' 'Investigate the drift; afterwards implement the fix.')")
assert_rc "'investigate; afterwards implement' stays governed (unaffected by the gate reorder)" 2 "$RC84"

RC87=$(run_hook pure-research-acme-1534 "$REG_CLAUDEX" "$(payload general-purpose sonnet "Research ${KEY_PFX}-1534" 'Research the parser module. Report findings only, read-only.')")
assert_rc "pure research with no action transition remains allowed" 0 "$RC87"
assert_empty "pure research with no action transition is silent" "$(combined_output pure-research-acme-1534)"

RC88=$(run_hook fix-colon-in-table "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Cluster tickets' 'Cluster these tickets by subject. | Type | Count |
|---|---|
| fix: | 112 |
| feat: | 70 |
Every open ticket must land in exactly one theme.')")
assert_rc "'fix:' in a table row still refuses (table rows are not stripped)" 2 "$RC88"

RC88P=$(run_hook land-in-theme "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Cluster tickets' 'Cluster these tickets by subject. Every open ticket must land in exactly one theme.')")
assert_rc "'must land in exactly one theme' over-refuses, no modal strip" 2 "$RC88P"

RC88R=$(run_hook land-in-linebreak "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'This PR must land in
main today.')")
assert_rc "'must land in' then a line break then main refuses" 2 "$RC88R"

RC88S=$(run_hook land-in-quoted-main "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' "This PR must land in 'main' or **main** or [main] today.")")
assert_rc "'must land in' with quoted or marked-up main refuses" 2 "$RC88S"

RC88T=$(run_hook land-within-main "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'This PR must land within main today.')")
assert_rc "'must land within main' refuses" 2 "$RC88T"

RC88U=$(run_hook land-origin-space-main "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'This PR must land on origin main today.')")
assert_rc "'must land on origin main' refuses" 2 "$RC88U"

RC88V=$(run_hook land-in-develop "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'This PR must land in develop, then release/2.0, then production.')")
assert_rc "'must land in develop' (non-main target) refuses" 2 "$RC88V"

# shellcheck disable=SC2016 # the backticks are literal prompt text
RC88W=$(run_hook double-backtick "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Cluster the churn' 'Quote it as ``a`b`` then. Fix the parser bug in parse.sh. See `c`.')")
assert_rc "a double-backtick line is not span-stripped, the order after it refuses" 2 "$RC88W"

# shellcheck disable=SC2016 # the backticks are literal prompt text
RC88X=$(run_hook indented-fence "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Cluster the churn' 'Cluster the churn.
    ```
Fix the parser bug in parse.sh.
    ```')")
assert_rc "a 4-space-indented fence strips nothing, the order inside refuses" 2 "$RC88X"

RC88L=$(run_hook land-transitive "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'You must land the change today.')")
assert_rc "'must land the change' (transitive) stays refused beside the 'land in' strip" 2 "$RC88L"

RC88M=$(run_hook land-in-main "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'This PR must land in main today.')")
assert_rc "'must land in main' is an integration order, stays refused" 2 "$RC88M"

# shellcheck disable=SC2016 # the backticks are literal prompt text
RC88N=$(run_hook land-in-main-span "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'This PR must land in `main` today.')")
assert_rc "'must land in main' as a code span stays refused" 2 "$RC88N"

RC88O=$(run_hook land-origin-main "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'This PR must land on origin/main today.')")
assert_rc "'must land on origin/main' stays refused" 2 "$RC88O"

RC88Q=$(run_hook land-main-branch "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Ship work' 'This PR must land in the main branch today.')")
assert_rc "'must land in the main branch' stays refused" 2 "$RC88Q"

RC89=$(run_hook write-summary-readonly "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the parser, then write a summary of findings. Read-only analysis.')")
assert_rc "'then write a summary of findings' (read-only) stays allowed" 0 "$RC89"
assert_empty "'then write a summary of findings' (read-only) is silent" "$(combined_output write-summary-readonly)"

RC90=$(run_hook write-report-no-path "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Investigate the routing logic and write a report.')")
assert_rc "'and write a report' with no path-like object stays allowed" 0 "$RC90"

RC91=$(run_hook write-report-to-path "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the routing logic, then write a report to scripts/router.sh.')")
assert_rc "'then write a report to <path>' is governed -- a file write, not prose" 2 "$RC91"

RC92=$(run_hook write-the-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the parser then write the fix.')")
assert_rc "'then write the fix' is governed -- not a report-type object" 2 "$RC92"

RC93=$(run_hook write-code-for "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Look at the router then write code for the parser.')")
assert_rc "'then write code for B' is governed -- not a report-type object" 2 "$RC93"

RC94=$(run_hook write-summary-and-edit "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the parser, then write the summary and edit the config.')")
assert_rc "'write the summary AND edit Y' is governed -- the edit half still trips followed_by_action" 2 "$RC94"

RC95=$(run_hook write-report-and-write-code "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the parser, then write a report and write code for the fix.')")
assert_rc "'write a report AND write code' is governed -- the second write is a real action" 2 "$RC95"

RC96=$(run_hook write-report-dot-extension "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the parser, then write a report.md.')")
assert_rc "'then write a report.md' is governed -- the extension is a file write, not prose" 2 "$RC96"

RC97=$(run_hook write-report-long-extension "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the parser, then write a report.markdown.')")
assert_rc "'then write a report.markdown' is governed -- a >5-char extension is still a file write" 2 "$RC97"

RC98=$(run_hook write-report-long-phrase-then-path "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Research the parser, then write a report about all of the various nuances and detailed considerations discussed above to scripts/router.sh.')")
assert_rc "'then write a report <60+ char phrase> to <path>' is governed -- the path outlives any fixed window" 2 "$RC98"

RC99=$(run_hook readonly-implement-then-summary "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Read-only review. Assess whether we should implement caching, then write a summary.')")
assert_rc "read-only + implement + exempted 'then write a summary' is governed (J1388A row 1)" 2 "$RC99"

RC100=$(run_hook readonly-implement-summary-then-implement "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Read-only review. Assess whether we should implement caching, then write a summary; after that implement caching in the client.')")
assert_rc "read-only + implement + exempted write + second implement is governed (J1388A row 2)" 2 "$RC100"

RC101=$(run_hook readonly-summary-then-write-code "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Read-only review of the cache layer, then write a summary; afterwards write the code for caching.')")
assert_rc "read-only + exempted write + ';afterwards write the code' is governed (J1388A row 3)" 2 "$RC101"

RC102=$(run_hook readonly-summary-next-write-implementation "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1534 dispatch" 'Read-only task. Review the parser, then write a summary. Next, write the implementation of the retry loop.')")
assert_rc "read-only + exempted write + '. Next, write the implementation' is governed (J1388A row 4)" 2 "$RC102"

RC103=$(run_hook readonly-write-code-second-line "$REG_CLAUDEX" "$(payload general-purpose sonnet 'ACME-1534 dispatch' 'Read-only task. Review the parser, then write the code
  notes are in the ticket.')")
assert_rc "read-only + 'then write the code' (non-report object) is governed (J1388A row 5)" 2 "$RC103"

RC104=$(run_hook readonly-numbered-steps-write-code "$REG_CLAUDEX" "$(payload general-purpose sonnet 'ACME-1534 dispatch' 'Read-only task. Steps:
1. review the parser
2. and write a summary
3. write the code for retries')")
assert_rc "read-only + numbered-list 'write the code for retries' is governed (J1388A row 6)" 2 "$RC104"

RC105=$(run_hook writeup-report "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate why the suite is flaky and write up your findings.')")
assert_rc "'then write up your findings' (no 'up' idiom support, matches main) governed" 2 "$RC105"

RC106=$(run_hook write-overview "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Plan only: design the retry policy and write an overview.')")
assert_rc "'and write an overview' (report brief) allows" 0 "$RC106"
assert_empty "write-overview report brief silent" "$(combined_output write-overview)"

RC107=$(run_hook write-short-summary "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Locate where the lane router reads its config and write a short summary.')")
assert_rc "'and write a short summary' (adjective slot dropped) governed" 2 "$RC107"

RC108=$(run_hook commit-history "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Review the PR description and commit history for the parser module.')")
assert_rc "'commit history' (gate_text strip deleted, matches main) governed" 2 "$RC108"

RC109=$(run_hook edit-distance "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Research the parser and edit distance heuristics used elsewhere.')")
assert_rc "'edit distance' (gate_text strip deleted, matches main) governed" 2 "$RC109"

RC110=$(run_hook commit-history-plus-action "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Then commit the change to the config file. Then commit history matters here.')")
assert_rc "genuine 'then commit' action still governed despite unrelated 'then commit history' elsewhere (codex-1)" 2 "$RC110"

RC111=$(run_hook edit-distance-plus-action "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Then edit the config file. Also and edit distance heuristics come up here.')")
assert_rc "genuine 'then edit' action still governed despite unrelated 'and edit distance' elsewhere (codex-1)" 2 "$RC111"

RC112=$(run_hook write-patch-for-report "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the bug, then write patch for report.')")
assert_rc "'then write patch for report' (genuine implementation, not a report noun phrase) still governed (codex-1 round 2)" 2 "$RC112"

RC110=$(run_hook write-summary-unrelated-later-path "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Research the parser, then write a summary. Also check scripts/router.sh for reference.')")
assert_rc "path in an unrelated LATER sentence governs again (path_scope reverted)" 2 "$RC110"

RC111=$(run_hook write-summary-version-number "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Research the parser, then write a summary mentioning version 1.0 of the API.')")
assert_rc "a version number is not a file extension" 0 "$RC111"
assert_empty "version-number brief silent" "$(combined_output write-summary-version-number)"

RC112=$(run_hook commit-history-still-governed "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the routing logic, then commit the change to history.log.')")
assert_rc "a real path after 'commit' still governs (exclusion stays narrow)" 2 "$RC112"

RC113=$(run_hook write-summary-then-second-write "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Research the parser, then write a summary. Then create the file src/tok.ts.')")
assert_rc "a genuine second write clause chained by 'Then' still governs (whole write_tail veto)" 2 "$RC113"

RC114=$(run_hook modify-bare-object-still-governed "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the routing logic, then modify the config.')")
assert_rc "'then modify <bare object>' still governs (exclusion is phrase-literal, not grammatical)" 2 "$RC114"

RC115=$(run_hook edit-distance-dot-py-still-governed "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the routine, then edit distance.py.')")
assert_rc "'then edit distance.py' (a real file, not the descriptive phrase) still governed (CodeRabbit)" 2 "$RC115"

RC116=$(run_hook write-summary-then-explain-chain-allows "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Research the parser, then write a summary. Then explain the findings.')")
assert_rc "'write a summary. Then explain the findings' (a read-only chain, not a file write) allows (CodeRabbit)" 0 "$RC116"
assert_empty "write-summary-then-explain-chain-allows brief silent" "$(combined_output write-summary-then-explain-chain-allows)"

RC117=$(run_hook write-up-shell-script-still-governed "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the bug, then write up a shell script.')")
assert_rc "'then write up a shell script' (genuine implementation, not a report) still governed (codex-1 round 4)" 2 "$RC117"

RC118=$(run_hook edit-distance-slash-path-still-governed "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the routine, then edit distance/parser.py.')")
assert_rc "'then edit distance/parser.py' (a real path, not the descriptive phrase) still governed (codex-2 round 4)" 2 "$RC118"

RC119=$(run_hook edit-distance-hyphen-path-still-governed "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the routine, then edit distance-parser.py.')")
assert_rc "'then edit distance-parser.py' (a real file, not the descriptive phrase) still governed (codex-1 round 5)" 2 "$RC119"

RC120=$(run_hook j1398a-finding1-later-sentence-target "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Research the tokenizer, then write a summary. Afterwards create src/tok.ts with the new class.')")
assert_rc "J1398A Finding 1 example: write target in a later sentence governs (path_scope reverted)" 2 "$RC120"

RC121=$(run_hook j1398a-finding2-write-up-summary-module "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Explore X and then write up your summary module.')")
assert_rc "J1398A Finding 2 example: 'then write up your summary module' governs ('up' idiom cut)" 2 "$RC121"

RC122=$(run_hook j1398a-finding2-write-up-notes-file "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the bug, then write up my notes file.')")
assert_rc "J1398A Finding 2 example: 'then write up my notes file' governs ('up' idiom cut)" 2 "$RC122"

RC123=$(run_hook j1398a-finding3-edit-distance-thresholds "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Investigate the fuzzy matcher, then edit distance thresholds in config/match.yaml to 0.8.')")
assert_rc "J1398A Finding 3 example: 'then edit distance thresholds in config/match.yaml' governs (gate_text deleted)" 2 "$RC123"

RC124=$(run_hook j1398a-finding3-commit-history-files "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-3784 dispatch" 'Review the branch, then commit history files to the repo.')")
assert_rc "J1398A Finding 3 example: 'then commit history files to the repo' governs (gate_text deleted)" 2 "$RC124"

RC5=$(run_hook worktree "$REG_CLAUDEX" "$(payload general-purpose sonnet "${KEY_PFX}-1513 worker" 'C:/repo/.claude/worktrees/fix-lane; Platforms tested: windows')")
assert_rc "worktree/trailer-shaped dispatch refuses" 2 "$RC5"

RC6=$(run_hook ticket-only "$REG_CLAUDEX" "$(payload general-purpose sonnet "Summarize ${KEY_PFX}-1513" "Summarize ${KEY_PFX}-1513 for the handover.")")
assert_rc "bare ticket ID does not imply implementation" 0 "$RC6"
assert_empty "bare ticket summary silent" "$(combined_output ticket-only)"

RC7=$(run_hook large "$REG_CLAUDEX" "$(large_payload)")
assert_rc "large early-match prompt still classifies" 2 "$RC7"

CACHE_LOW="$TMP/cache-low.json"; mkcache "$CACHE_LOW" 20
RC8=$(run_hook unavailable-low "$REG_NONE" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "lane unavailable + low bank allows" 0 "$RC8"
assert_empty "lane unavailable + low bank silent" "$(combined_output unavailable-low)"

RC9=$(run_hook explore "$REG_CLAUDEX" "$(payload Explore sonnet 'Find implementation sites' 'Explore where to implement the fix; do not edit.')")
assert_rc "Explore agent allowed" 0 "$RC9"
RC10=$(run_hook lane-wrapper "$REG_CLAUDEX" "$(payload himmel-ops:claudex-subagent sonnet "Implement ${KEY_PFX}-1513" 'Implement and commit the guard.')")
assert_rc "claudex lane wrapper allowed" 0 "$RC10"

RC11=$(run_hook plan-low "$REG_CLAUDEX" "$(payload Plan sonnet 'Implementation worker' 'Write the implementation.')" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "Plan is lane-exempt at low bank" 0 "$RC11"
assert_empty "Plan lane exemption is silent at low bank" "$(combined_output plan-low)"

echo ""
echo "=== overrides and fail-open seams ==="

OVERRIDE_LOG="$TMP/override.jsonl"
RC12=$(run_hook override "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write and commit the fix.')" IMPL_GUARD_OK=1 IMPL_GUARD_LOG="$OVERRIDE_LOG")
assert_rc "override allows" 0 "$RC12"
assert_contains "override warns" "explicit session override" "$(cat "$TMP/err-override")"
assert_contains "override audit log records env" '"override":"IMPL_GUARD_OK"' "$(cat "$OVERRIDE_LOG" 2>/dev/null || true)"
assert_contains "override audit log records model" '"model":"sonnet"' "$(cat "$OVERRIDE_LOG" 2>/dev/null || true)"

DISABLE_LOG="$TMP/disable.jsonl"
RC13=$(run_hook disable "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write and commit the fix.')" IMPL_GUARD_DISABLE=1 IMPL_GUARD_LOG="$DISABLE_LOG")
assert_rc "kill switch allows" 0 "$RC13"
assert_contains "kill switch audit log records env" '"override":"IMPL_GUARD_DISABLE"' "$(cat "$DISABLE_LOG" 2>/dev/null || true)"

RC14=$(run_hook malformed "$REG_CLAUDEX" 'not-json{{{')
assert_rc "malformed input allows" 0 "$RC14"

MISSING_ROOT="$TMP/no-repo"
mkdir -p "$MISSING_ROOT"
printf '%s' "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code.')" \
    | env -u IMPL_GUARD_OK -u IMPL_GUARD_DISABLE -u IMPL_GUARD_HARD -u IMPL_GUARD_WARN -u IMPL_GUARD_WEEKLY_HARD -u IMPL_GUARD_WEEKLY_WARN -u CADENCE_USAGE_MAX_PCT -u IMPL_GUARD_USAGE_STATUS_CMD -u IMPL_GUARD_USAGE_BUDGET_SECS HOME="$TMP/home" CLAUDE_ACCOUNT_CONFIG="$TMP/home/.claude.json" USAGE_LIFT_FILE="$TMP/no-lift.json" CLAUDE_PROJECT_DIR="$MISSING_ROOT" HIMMEL_CONFIG_DIR="$WG_ON_CFG" LANES_REGISTRY="$REG_CLAUDEX" IMPL_GUARD_CACHE_PATH="$CACHE_LOW" bash "$HOOK" \
        >"$TMP/out-missing" 2>"$TMP/err-missing"
RC15=$?
assert_rc "missing resolver allows when bank cannot be checked" 0 "$RC15"
assert_contains "missing resolver reports lane fail-open" "lane resolver missing" "$(cat "$TMP/err-missing")"

EMPTY_DIR="$TMP/empty-path"
mkdir -p "$EMPTY_DIR"
env -u IMPL_GUARD_OK -u IMPL_GUARD_DISABLE PATH="$EMPTY_DIR" "$BASH_ABS" "$HOOK" \
    <<< "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code.')" >"$TMP/out-no-jq" 2>"$TMP/err-no-jq"
RC16=$?
assert_rc "missing jq allows" 0 "$RC16"
assert_contains "missing jq reports fail-open" "jq not on PATH" "$(cat "$TMP/err-no-jq")"

echo ""
echo "=== bank-aware policy when no lane is available ==="

CACHE_HARD="$TMP/cache-hard.json"; mkcache "$CACHE_HARD" 85
RC17=$(run_hook bank-hard "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "no lane + live HARD bank refuses" 2 "$RC17"
assert_contains "bank refusal keeps message" "5-hour bank at 85%" "$(cat "$TMP/err-bank-hard")"
assert_not_contains "the bank refusal names no cheaper tier" "cheaper Claude tier" "$(cat "$TMP/err-bank-hard")"
assert_contains "the bank refusal still names /lanes" "/lanes" "$(cat "$TMP/err-bank-hard")"
assert_contains "the bank refusal names the Codex lane" "codex:codex-rescue" "$(cat "$TMP/err-bank-hard")"
RC17B=$(run_hook bank-hard-brief-drafter "$REG_NONE" "$(payload brief-drafter sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "no lane + live HARD bank refuses a write-capable brief-drafter" 2 "$RC17B"
RC17E=$(run_hook bank-hard-edit-runner "$REG_NONE" "$(payload_no_model edit-runner 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "no lane + live HARD bank refuses a write-capable edit-runner with no model" 2 "$RC17E"

CACHE_WARN="$TMP/cache-warn.json"; mkcache "$CACHE_WARN" 70
RC18=$(run_hook bank-warn "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_WARN")
assert_rc "WARN bank allows" 0 "$RC18"
assert_contains "WARN bank emits visible allow decision" '"permissionDecision":"allow"' "$(cat "$TMP/out-bank-warn")"
assert_contains "WARN bank emits permissionDecisionReason" "permissionDecisionReason" "$(cat "$TMP/out-bank-warn")"

RC19=$(run_hook bank-low "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "low bank allows" 0 "$RC19"
assert_empty "low bank silent" "$(combined_output bank-low)"

RC20=$(run_hook bank-missing "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json")
assert_rc "missing cache allows" 0 "$RC20"
assert_contains "missing cache warns" "cache not found" "$(cat "$TMP/err-bank-missing")"

CACHE_STALE="$TMP/cache-stale.json"; mkcache "$CACHE_STALE" 85
touch -d "1 hour ago" "$CACHE_STALE" 2>/dev/null \
    || touch -t "$(date -v -1H +%Y%m%d%H%M.%S 2>/dev/null)" "$CACHE_STALE" 2>/dev/null \
    || true
RC21=$(run_hook bank-stale "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_STALE")
assert_rc "stale cache allows" 0 "$RC21"
assert_contains "stale cache warns" "stale" "$(cat "$TMP/err-bank-stale")"

CACHE_UNKNOWN="$TMP/cache-unknown.json"; mkcache "$CACHE_UNKNOWN" 1783836000
RC22=$(run_hook bank-unknown "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_UNKNOWN")
assert_rc "unusable utilization allows" 0 "$RC22"
assert_contains "unusable utilization warns" "unusable" "$(cat "$TMP/err-bank-unknown")"

CACHE_EXPIRED="$TMP/cache-expired.json"
printf '{"five_hour":{"utilization":85,"resets_at":"%s"}}' "$(( $(date +%s) - 100 ))" > "$CACHE_EXPIRED"
RC23=$(run_hook bank-expired "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_EXPIRED")
assert_rc "expired five_hour window allows" 0 "$RC23"
assert_contains "expired five_hour window warns" "window expired" "$(cat "$TMP/err-bank-expired")"

CACHE_NO_RESET="$TMP/cache-no-reset.json"
printf '%s' '{"five_hour":{"utilization":85}}' > "$CACHE_NO_RESET"
RC24=$(run_hook bank-no-reset "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_NO_RESET")
assert_rc "HARD without resets_at downgrades to allow" 0 "$RC24"
assert_contains "missing resets_at downgrade is visible allow" '"permissionDecision":"allow"' "$(cat "$TMP/out-bank-no-reset")"
assert_contains "missing resets_at downgrade carries reason" "permissionDecisionReason" "$(cat "$TMP/out-bank-no-reset")"

CACHE_FLOAT="$TMP/cache-float.json"; mkcache "$CACHE_FLOAT" 84.5
RC25=$(run_hook bank-float "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_FLOAT")
assert_rc "float utilization compares safely at HARD" 2 "$RC25"

RC26=$(run_hook bank-absent-model "$REG_NONE" "$(payload_no_model general-purpose 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "absent model remains HARD-eligible" 2 "$RC26"
assert_contains "absent-model bank refusal names shape" "general-purpose/<no-model>" "$(cat "$TMP/err-bank-absent-model")"

RC27=$(run_hook bank-noneligible "$REG_NONE" "$(payload custom-worker sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "non-allow-listed worker warns, never HARD-refuses" 0 "$RC27"
assert_contains "non-allow-listed HARD utilization gets advisory" '"permissionDecision":"allow"' "$(cat "$TMP/out-bank-noneligible")"

RC28=$(run_hook plan-hard "$REG_CLAUDEX" "$(payload Plan sonnet 'Implementation worker' 'Write the implementation.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "Plan lane exemption still retains bank HARD guard" 2 "$RC28"
assert_contains "Plan bank refusal names Plan shape" "Plan/sonnet" "$(cat "$TMP/err-plan-hard")"

RC85=$(run_hook plan-research-then-edit-hard "$REG_CLAUDEX" "$(payload Plan sonnet 'Plan worker' 'Research the parser, then edit the config.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "Plan 'research, then edit' now reaches the HARD bank guard" 2 "$RC85"
assert_contains "Plan research-then-edit bank refusal names Plan shape" "Plan/sonnet" "$(combined_output plan-research-then-edit-hard)"

RC86=$(run_hook plan-research-then-edit-low "$REG_CLAUDEX" "$(payload Plan sonnet 'Plan worker' 'Research the parser, then edit the config.')" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "Plan 'research, then edit' at low bank remains allowed" 0 "$RC86"
assert_empty "Plan 'research, then edit' at low bank is silent" "$(combined_output plan-research-then-edit-low)"

CLOSURE_BRIEF='Fix the findings in the spec, commit the changes and write the return.'
for ct in closure-writer closure-critic; do
    RCCL=$(run_hook "closure-lane-$ct" "$REG_CLAUDEX" "$(payload "$ct" sonnet 'Closure round' "$CLOSURE_BRIEF")" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
    assert_rc "$ct (pinned tools line) is lane-exempt with claudex available" 0 "$RCCL"
    assert_empty "$ct lane exemption is silent at low bank" "$(combined_output "closure-lane-$ct")"
    RCCH=$(run_hook "closure-hard-$ct" "$REG_CLAUDEX" "$(payload "$ct" sonnet 'Closure round' "$CLOSURE_BRIEF")" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
    assert_rc "$ct under a HARD bank refusal is still refused" 2 "$RCCH"
    assert_contains "$ct bank refusal names its shape" "$ct/sonnet" "$(combined_output "closure-hard-$ct")"
    RCCO=$(run_hook "closure-hard-opus-$ct" "$REG_NONE" "$(payload "$ct" opus 'Closure round' "$CLOSURE_BRIEF")" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
    assert_rc "$ct on opus with no lane and a HARD bank is refused" 2 "$RCCO"
done

CLT_ROOT="$TMP/closure-tools-repo"
mkdir -p "$CLT_ROOT/scripts/hooks" "$CLT_ROOT/scripts/lib" "$CLT_ROOT/.claude/agents"
cp "$HOOK" "$CLT_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
cp "$REPO_ROOT/scripts/lib/py-armor.sh" "$REPO_ROOT/scripts/lib/usage-lift.sh" "$REPO_ROOT/scripts/lib/usage-cache-identity.sh" "$CLT_ROOT/scripts/lib/"
REAL_HOOK="$HOOK"
closure_exempt_rc() {
    rm -f "$CLT_ROOT/.claude/agents/$2.md"
    [ "$3" = "-" ] || printf -- '---\nname: %s\ntools: %s\nmodel: sonnet\n---\n' "$2" "$3" > "$CLT_ROOT/.claude/agents/$2.md"
    HOOK="$CLT_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
    run_hook "$1" "$REG_CLAUDEX" "$(payload "$2" sonnet 'Closure round' "$CLOSURE_BRIEF")" IMPL_GUARD_CACHE_PATH="$CACHE_LOW"
    HOOK="$REAL_HOOK"
}
assert_rc "closure-writer pinned to Read, Edit is lane-exempt" 0 "$(closure_exempt_rc clw-ok closure-writer 'Read, Edit')"
assert_rc "closure-writer that also grants Write is not exempt" 2 "$(closure_exempt_rc clw-write closure-writer 'Read, Edit, Write')"
assert_rc "closure-writer that also grants Bash is not exempt" 2 "$(closure_exempt_rc clw-bash closure-writer 'Read, Edit, Bash')"
assert_rc "closure-writer with the critic's tools line is not exempt" 2 "$(closure_exempt_rc clw-critic-tools closure-writer 'Read, Bash, Write')"
assert_rc "closure-writer with no agent file is not exempt" 2 "$(closure_exempt_rc clw-missing closure-writer -)"
assert_rc "closure-critic pinned to Read, Bash, Write is lane-exempt" 0 "$(closure_exempt_rc ccr-ok closure-critic 'Read, Bash, Write')"
assert_rc "closure-critic that also grants Edit is not exempt" 2 "$(closure_exempt_rc ccr-edit closure-critic 'Read, Bash, Write, Edit')"
assert_rc "closure-critic with the writer's tools line is not exempt" 2 "$(closure_exempt_rc ccr-writer-tools closure-critic 'Read, Edit')"
assert_rc "closure-critic with no agent file is not exempt" 2 "$(closure_exempt_rc ccr-missing closure-critic -)"

RC29=$(run_hook haiku "$REG_CLAUDEX" "$(payload general-purpose HaIkU 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "Haiku always allows despite lane and HARD bank" 0 "$RC29"
assert_empty "Haiku always-allow is silent" "$(combined_output haiku)"

RC29B=$(run_hook haiku-full-id "$REG_CLAUDEX" "$(payload general-purpose claude-haiku-4-5-20251001 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "full Haiku model identifier also always allows" 0 "$RC29B"
assert_empty "full Haiku identifier always-allow is silent" "$(combined_output haiku-full-id)"

RC29C=$(run_hook haiku-full-id-1m "$REG_CLAUDEX" "$(payload general-purpose 'claude-haiku-4-5-20251001[1m]' 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "[1m]-suffixed full Haiku identifier still always allows" 0 "$RC29C"
assert_empty "[1m]-suffixed Haiku identifier always-allow is silent" "$(combined_output haiku-full-id-1m)"

CACHE_ISO="$TMP/cache-iso.json"
ISO_FUTURE=$(node -e "console.log(new Date(Date.now()+3600000).toISOString())")
printf '{"five_hour":{"utilization":85,"resets_at":"%s"}}' "$ISO_FUTURE" > "$CACHE_ISO"
RC30=$(run_hook bank-iso "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_ISO")
assert_rc "fractional ISO future resets_at authorizes HARD" 2 "$RC30"

echo ""
echo "=== validated operator bank lift ==="
# shellcheck source=../lib/usage-cache-identity.sh
. "$REPO_ROOT/scripts/lib/usage-cache-identity.sh"
LIFT_ACCOUNT=$(CLAUDE_ACCOUNT_CONFIG="$TMP/home/.claude.json" current_account_hash)
LIFT_RESET=$(( $(date +%s) + 3600 ))
LIFT_CACHE="$TMP/lift-cache.json"
LIFT_POLICY="$TMP/lift-policy.json"
LIFT_PAYLOAD=$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')
lift_cache() {
    printf '{"account":"%s","five_hour":{"utilization":%s,"resets_at":%s},"seven_day":{"utilization":%s,"resets_at":%s}}' \
        "$LIFT_ACCOUNT" "$1" "$LIFT_RESET" "$2" "$LIFT_RESET" > "$LIFT_CACHE"
}
lift_policy() {
    local by=''
    [ -n "${4:-}" ] && by=",\"set_by\":\"$4\""
    [ ! -e "$LIFT_POLICY" ] || chmod 600 "$LIFT_POLICY"
    printf '{"window":"seven_day","until":%s,"account":"%s","standing":%s%s}' "$1" "$2" "$3" "$by" > "$LIFT_POLICY"
    chmod 600 "$LIFT_POLICY"
}
lift_hook() {
    run_hook "$1" "$REG_NONE" "$LIFT_PAYLOAD" IMPL_GUARD_CACHE_PATH="$LIFT_CACHE" USAGE_LIFT_FILE="$LIFT_POLICY" "${@:2}"
}
lift_cache 10 90
lift_policy 1 "$LIFT_ACCOUNT" true
assert_rc 'standing lift allows weekly 90' 0 "$(lift_hook lift-standing IMPL_GUARD_WEEKLY_WARN=70)"
assert_contains 'standing lift retains weekly WARN' '7-day bank at 90% (>= WARN 70%)' "$(cat "$TMP/out-lift-standing")"
assert_rc 'explicit weekly HARD overrides standing lift' 2 "$(lift_hook lift-env-weekly IMPL_GUARD_WEEKLY_HARD=85)"
lift_cache 10 100
assert_rc 'no lift retains weekly refusal' 2 "$(lift_hook lift-absent USAGE_LIFT_FILE="$TMP/no-lift.json")"
lift_policy "$LIFT_RESET" deadbeefdeadbeef false
assert_rc 'other-account window lift refuses weekly 100' 2 "$(lift_hook lift-account)"
assert_contains 'other-account window lift is loud' 'weekly budget override (usage lift) invalid (account)' "$(cat "$TMP/err-lift-account")"
lift_policy "$LIFT_RESET" deadbeefdeadbeef true not-the-operator
assert_rc 'other-account standing lift set by another user refuses weekly 100' 2 "$(lift_hook lift-set-by)"
assert_contains 'other-account standing lift set by another user is loud' 'weekly budget override (usage lift) invalid (set_by)' "$(cat "$TMP/err-lift-set-by")"
lift_cache 10 90
lift_policy 1 deadbeefdeadbeef true "$(id -un)"
assert_rc 'followed standing lift allows weekly 90' 0 "$(lift_hook lift-followed)"
lift_cache 90 10
assert_rc 'followed standing lift allows five-hour 90' 0 "$(lift_hook lift-followed-five)"
lift_cache 10 100
lift_policy "$LIFT_RESET" "$LIFT_ACCOUNT" true
chmod 666 "$LIFT_POLICY"
assert_rc 'untrusted lift refuses weekly 100' 2 "$(lift_hook lift-trust)"
assert_contains 'untrusted lift is loud' 'weekly budget override (usage lift) invalid (trust)' "$(cat "$TMP/err-lift-trust")"
lift_policy 1 "$LIFT_ACCOUNT" false
assert_rc 'expired window lift refuses weekly 100' 2 "$(lift_hook lift-expired)"
assert_contains 'expired lift is loud' 'weekly budget override (usage lift) invalid (expired)' "$(cat "$TMP/err-lift-expired")"
printf '%s' '{broken' > "$LIFT_POLICY"
assert_rc 'malformed lift refuses weekly 100' 2 "$(lift_hook lift-parse)"
assert_contains 'malformed lift is loud' 'weekly budget override (usage lift) invalid (parse)' "$(cat "$TMP/err-lift-parse")"
lift_policy "$LIFT_RESET" "$LIFT_ACCOUNT" true
chmod 000 "$LIFT_POLICY"
assert_rc 'unreadable lift refuses weekly 100' 2 "$(lift_hook lift-unreadable)"
assert_contains 'unreadable lift is loud' 'weekly budget override (usage lift) invalid (parse)' "$(cat "$TMP/err-lift-unreadable")"
lift_policy "$LIFT_RESET" "$LIFT_ACCOUNT" true
printf '{"account":"deadbeefdeadbeef","five_hour":{"utilization":10,"resets_at":%s},"seven_day":{"utilization":100,"resets_at":%s}}' "$LIFT_RESET" "$LIFT_RESET" > "$TMP/lift-other-cache.json"
assert_rc 'standing lift rejects other-account cache' 2 "$(lift_hook lift-cache-account IMPL_GUARD_CACHE_PATH="$TMP/lift-other-cache.json")"
lift_cache 10 90
lift_policy "$LIFT_RESET" "$LIFT_ACCOUNT" false
assert_rc 'valid window lift allows weekly 90' 0 "$(lift_hook lift-window)"
lift_cache 90 10
assert_rc 'window lift leaves five-hour default unchanged' 2 "$(lift_hook lift-window-five)"
lift_policy 1 "$LIFT_ACCOUNT" true
assert_rc 'standing lift allows five-hour 90' 0 "$(lift_hook lift-standing-five)"
assert_rc 'explicit five-hour HARD overrides standing lift' 2 "$(lift_hook lift-env-five IMPL_GUARD_HARD=80)"
assert_rc 'explicit cadence ceiling controls standing five-hour' 2 "$(lift_hook lift-cadence CADENCE_USAGE_MAX_PCT=85)"
assert_rc 'hook HARD wins over cadence ceiling' 0 "$(lift_hook lift-precedence CADENCE_USAGE_MAX_PCT=85 IMPL_GUARD_HARD=95)"
assert_rc 'explicit CADENCE_USAGE_MAX_PCT controls standing five-hour' 2 "$(lift_hook lift-usage-cadence CADENCE_USAGE_MAX_PCT=85)"
lift_cache 100 10
assert_rc 'standing lift still refuses full five-hour bank' 2 "$(lift_hook lift-five-full)"
lift_cache 10 100
assert_rc 'standing lift still refuses full weekly bank' 2 "$(lift_hook lift-weekly-full)"

NOVAL_ROOT="$TMP/noval-repo"
mkdir -p "$NOVAL_ROOT/scripts/hooks" "$NOVAL_ROOT/scripts/lib"
cp "$HOOK" "$NOVAL_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
cp "$REPO_ROOT/scripts/lib/py-armor.sh" "$NOVAL_ROOT/scripts/lib/py-armor.sh"
printf '%s\n' '# fixture: sources fine, defines no usage_lift_valid' > "$NOVAL_ROOT/scripts/lib/usage-lift.sh"
lift_cache 10 100
lift_policy 1 "$LIFT_ACCOUNT" true
REAL_HOOK="$HOOK"
HOOK="$NOVAL_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
assert_rc 'lib without validator still refuses weekly 100 (fail closed)' 2 "$(lift_hook lift-noval)"
HOOK="$REAL_HOOK"
if grepq "$(cat "$TMP/err-lift-noval")" -F 'unbound variable'; then
    echo "FAIL lib without validator must not hit an unbound variable"; fail=$((fail + 1))
else
    echo "ok   lib without validator has no unbound variable"; pass=$((pass + 1))
fi
lift_policy 1 "$LIFT_ACCOUNT" true
lift_cache 90 10
assert_rc 'CADENCE_USAGE_MAX_PCT=85 sets the ceiling: a standing lift refuses a five-hour bank at 90' 2 "$(lift_hook lift-usage-cap CADENCE_USAGE_MAX_PCT=85)"
assert_rc 'the retired CADENCE_BANK_MAX_PCT sets no ceiling: a standing lift still admits a five-hour bank at 90' 0 "$(lift_hook lift-retired-cap CADENCE_BANK_MAX_PCT=85)"
lift_cache 100 10
assert_rc 'CADENCE_USAGE_MAX_PCT=150 clamps to 100 and refuses full five-hour' 2 "$(lift_hook lift-cadence-150 CADENCE_USAGE_MAX_PCT=150)"
lift_cache 90 10
assert_rc 'CADENCE_USAGE_MAX_PCT=-5 falls back to default HARD' 2 "$(lift_hook lift-cadence-neg CADENCE_USAGE_MAX_PCT=-5)"
assert_contains 'negative cadence ceiling warns' 'CADENCE_USAGE_MAX_PCT=-5 is not a positive number' "$(cat "$TMP/err-lift-cadence-neg")"
assert_rc 'CADENCE_USAGE_MAX_PCT=abc falls back to default HARD' 2 "$(lift_hook lift-cadence-abc CADENCE_USAGE_MAX_PCT=abc)"
assert_contains 'non-numeric cadence ceiling warns' 'CADENCE_USAGE_MAX_PCT=abc is not a positive number' "$(cat "$TMP/err-lift-cadence-abc")"

echo "=== weekly (seven_day) bank ceiling ==="

CACHE_WEEKLY_HARD="$TMP/cache-weekly-hard.json"; mkcache_both "$CACHE_WEEKLY_HARD" 10 100
RC71=$(run_hook weekly-hard "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_WEEKLY_HARD")
assert_rc "weekly HARD (100) with quiet five-hour (10) denies" 2 "$RC71"
assert_contains "weekly HARD refusal names the 7-day window" "7-day bank at 100% (>= HARD 100%)" "$(cat "$TMP/err-weekly-hard")"
assert_not_contains "the weekly hard refusal names no cheaper tier" "cheaper Claude tier" "$(cat "$TMP/err-weekly-hard")"
assert_contains "the weekly hard refusal still names /lanes" "/lanes" "$(cat "$TMP/err-weekly-hard")"
CACHE_WEEKLY_UNDER="$TMP/cache-weekly-under.json"; mkcache_both "$CACHE_WEEKLY_UNDER" 10 99
RC71U=$(run_hook weekly-under "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_WEEKLY_UNDER")
assert_rc "weekly 99 with quiet five-hour (10) allows" 0 "$RC71U"
assert_not_contains "weekly 99 draws no weekly advisory" "7-day" "$(cat "$TMP/out-weekly-under")"

CACHE_WEEKLY_WARN="$TMP/cache-weekly-warn.json"; mkcache_both "$CACHE_WEEKLY_WARN" 45 74
RC72=$(run_hook weekly-warn "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_WEEKLY_WARN" IMPL_GUARD_WEEKLY_WARN=70)
assert_rc "weekly WARN (74) with quiet five-hour (45) allows" 0 "$RC72"
assert_contains "weekly WARN emits visible allow decision" '"permissionDecision":"allow"' "$(cat "$TMP/out-weekly-warn")"
assert_contains "weekly WARN names the 7-day window" "7-day bank at 74% (>= WARN 70%)" "$(cat "$TMP/out-weekly-warn")"

CACHE_FIVE_HARD_WEEKLY_LOW="$TMP/cache-five-hard-weekly-low.json"; mkcache_both "$CACHE_FIVE_HARD_WEEKLY_LOW" 82 10
RC73=$(run_hook five-hard-weekly-low "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_FIVE_HARD_WEEKLY_LOW")
assert_rc "five-hour HARD (82) with quiet weekly (10) still denies" 2 "$RC73"
assert_contains "regression: refusal names the 5-hour window" "5-hour bank at 82% (>= HARD 80%)" "$(cat "$TMP/err-five-hard-weekly-low")"

RC74=$(run_hook seven-absent "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_HARD")
assert_rc "seven_day absent: five-hour-only path still HARD denies" 2 "$RC74"
assert_contains "seven_day absent: message unchanged" "5-hour bank at 85%" "$(cat "$TMP/err-seven-absent")"
assert_not_contains "seven_day absent: no 7-day chatter leaks into the message" "7-day" "$(cat "$TMP/err-seven-absent")"

CACHE_FIVE_NULL_SEVEN_HARD="$TMP/cache-five-null-seven-hard.json"
printf '{"five_hour":{"utilization":null,"resets_at":"%s"},"seven_day":{"utilization":100,"resets_at":"%s"}}' \
    "$(( $(date +%s) + 3600 ))" "$(( $(date +%s) + 3600 ))" > "$CACHE_FIVE_NULL_SEVEN_HARD"
RC75=$(run_hook five-null-seven-hard "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_FIVE_NULL_SEVEN_HARD")
assert_rc "five_hour unusable (null) does not suppress a usable, tripping seven_day" 2 "$RC75"
assert_contains "independent fail-open: refusal names the 7-day window" "7-day bank at 100% (>= HARD 100%)" "$(cat "$TMP/err-five-null-seven-hard")"

CACHE_BOTH_UNUSABLE="$TMP/cache-both-unusable.json"
printf '%s' '{"five_hour":{"utilization":null},"seven_day":{"utilization":"garbage"}}' > "$CACHE_BOTH_UNUSABLE"
RC76=$(run_hook both-unusable "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_BOTH_UNUSABLE")
assert_rc "both windows unusable fails open" 0 "$RC76"
assert_contains "both-unusable names both windows in the warning" "neither the 5-hour nor the 7-day" "$(cat "$TMP/err-both-unusable")"

echo ""
echo "=== CR round 2: invalid threshold overrides fall back, never suppress ==="

CACHE_BOTH_HARD="$TMP/cache-both-hard.json"; mkcache_both "$CACHE_BOTH_HARD" 90 90
RC77=$(run_hook hard-zero "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_BOTH_HARD" IMPL_GUARD_HARD=0)
assert_rc "IMPL_GUARD_HARD=0 still HARD-refuses via the default threshold" 2 "$RC77"
assert_contains "zero override warns and names the default" "IMPL_GUARD_HARD=0 is not a positive number — using default 80" "$(cat "$TMP/err-hard-zero")"
assert_contains "zero override refusal uses the default 80% threshold" "bank at 90% (>= HARD 80%)" "$(cat "$TMP/err-hard-zero")"

RC78=$(run_hook warn-negative "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_WARN" IMPL_GUARD_WARN=-5)
assert_rc "IMPL_GUARD_WARN=-5 still allows (WARN is advisory)" 0 "$RC78"
assert_contains "negative override warns and names the default" "IMPL_GUARD_WARN=-5 is not a positive number — using default 65" "$(cat "$TMP/err-warn-negative")"
assert_contains "negative override advisory uses the default 65% threshold" "WARN 65%" "$(cat "$TMP/out-warn-negative")"

RC79=$(run_hook weekly-hard-nonnumeric "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_WEEKLY_HARD" IMPL_GUARD_WEEKLY_HARD=notanumber)
assert_rc "IMPL_GUARD_WEEKLY_HARD=notanumber still HARD-refuses via the default" 2 "$RC79"
assert_contains "non-numeric override warns and names the default" "IMPL_GUARD_WEEKLY_HARD=notanumber is not a positive number — using default 100" "$(cat "$TMP/err-weekly-hard-nonnumeric")"
assert_contains "non-numeric override refusal uses the default 100% threshold" "7-day bank at 100% (>= HARD 100%)" "$(cat "$TMP/err-weekly-hard-nonnumeric")"

echo ""
echo "=== CR round 3: explicit HARD->WARN downgrade must survive WARN_T > HARD ==="

CACHE_WARN_GT_HARD="$TMP/cache-warn-gt-hard.json"
printf '%s' '{"five_hour":{"utilization":62}}' > "$CACHE_WARN_GT_HARD"
RC80=$(run_hook downgrade-warn-gt-hard "$REG_NONE" "$(payload general-purpose sonnet 'Implement the fix' 'Write the code.')" IMPL_GUARD_CACHE_PATH="$CACHE_WARN_GT_HARD" IMPL_GUARD_HARD=60 IMPL_GUARD_WARN=65)
assert_rc "HARD-eligible reading with no resets_at, WARN_T>HARD, still allows" 0 "$RC80"
assert_contains "downgrade emits a visible allow decision" '"permissionDecision":"allow"' "$(cat "$TMP/out-downgrade-warn-gt-hard")"
assert_contains "downgrade advisory uses the (higher) WARN threshold" "WARN 65%" "$(cat "$TMP/out-downgrade-warn-gt-hard")"

echo ""
echo "=== a registry-available lane must also be runnable ==="

RC31=$(run_hook bun-missing "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" PATH="$STUB_PATH_NO_BUN" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "credential present but bun missing does not strand the caller" 0 "$RC31"
assert_contains "bun-missing warns why claudex was skipped" "bun is not on PATH" "$(cat "$TMP/err-bun-missing")"

RC32=$(run_hook dispatcher-missing "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" CLAUDE_PROJECT_DIR="$FAKE_REPO_NO_CLAUDEX" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "missing dispatcher script does not strand the caller" 0 "$RC32"
assert_contains "dispatcher-missing warns why claudex was skipped" "dispatcher is missing" "$(cat "$TMP/err-dispatcher-missing")"

RC33=$(run_hook fallback-to-glm "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" CLAUDE_PROJECT_DIR="$FAKE_REPO_NO_CLAUDEX" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "unrunnable claudex never falls back to glm (low bank -> allow)" 0 "$RC33"
assert_not_contains "unrunnable claudex never names the glm dispatcher" "spawn-glm" "$(cat "$TMP/err-fallback-to-glm")"

RC33G=$(run_hook real-registry-zai-no-claudex "$REPO_ROOT/scripts/lanes/lanes.json" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" CLAUDE_PROJECT_DIR="$FAKE_REPO_NO_CLAUDEX" ZAI_API_KEY=fixture-key IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "ZAI_API_KEY set + claudex unrunnable never refuses toward glm" 0 "$RC33G"
assert_not_contains "ZAI_API_KEY set + claudex unrunnable never names spawn-glm" "spawn-glm" "$(combined_output real-registry-zai-no-claudex)"

RC34=$(run_hook both-runnable "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "both lanes runnable still refuses, prefers claudex" 2 "$RC34"
assert_contains "preference-order refusal names the claudex dispatcher" "bun scripts/telegram/spawn-claudex.ts '<prompt>' --name <slug> --timeout-mins <n> --effort high" "$(cat "$TMP/err-both-runnable")"

echo ""
echo "=== a runnable lane must also be FUNDED ==="

RC35=$(run_hook claudex-spent-glm-funded "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_USAGE_STATUS_CMD="$BANK_CLAUDEX_SPENT_CMD" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "spent claudex never falls through to glm (low bank -> allow)" 0 "$RC35"
assert_not_contains "spent-claudex never names the glm dispatcher" "spawn-glm" "$(cat "$TMP/err-claudex-spent-glm-funded")"
assert_contains "spent-claudex warns why claudex was skipped" "bank is spent" "$(cat "$TMP/err-claudex-spent-glm-funded")"
assert_not_contains "spent-claudex does NOT name the claudex dispatcher" "spawn-claudex" "$(cat "$TMP/err-claudex-spent-glm-funded")"

RC36=$(run_hook both-spent "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_USAGE_STATUS_CMD="$BANK_BOTH_SPENT_CMD" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "both lanes spent falls through to the bank guard (low bank -> allow)" 0 "$RC36"
assert_contains "both-spent warns claudex spent" "lane 'claudex' is runnable but its bank is spent" "$(cat "$TMP/err-both-spent")"
assert_not_contains "both-spent emits NO lane refusal" "refusing implementation-shaped" "$(cat "$TMP/err-both-spent")"
RC36U=$(run_hook both-spent-usage "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_USAGE_STATUS_CMD="$BANK_BOTH_SPENT_CMD" IMPL_GUARD_USAGE_BUDGET_SECS=4 IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "IMPL_GUARD_USAGE_STATUS_CMD: both lanes spent falls through (low bank -> allow)" 0 "$RC36U"
assert_contains "IMPL_GUARD_USAGE_STATUS_CMD is the probe the guard runs" "lane 'claudex' is runnable but its bank is spent" "$(cat "$TMP/err-both-spent-usage")"

RC35B=$(run_hook spent-but-rc-nonzero "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_USAGE_STATUS_CMD="printf 'claudex spent\\nglm spent\\n'; exit 3" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "spent+rc!=0 leaves both banks unknown and falls through" 0 "$RC35B"
assert_contains "spent+rc!=0 warns the probe did not finish cleanly" "did not finish cleanly (rc=3)" "$(cat "$TMP/err-spent-but-rc-nonzero")"
assert_contains "spent+rc!=0 names UNKNOWN" "bank UNKNOWN; skipping it" "$(cat "$TMP/err-spent-but-rc-nonzero")"
assert_not_contains "spent+rc!=0 does NOT accept the partial spent verdict" "bank is spent" "$(cat "$TMP/err-spent-but-rc-nonzero")"

RC37=$(run_hook glm-spent-no-claudex "$REG_GLM" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_USAGE_STATUS_CMD="printf 'glm spent\\n'" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "spent glm with no claudex falls through (low bank -> allow)" 0 "$RC37"
assert_not_contains "spent-glm emits NO lane refusal" "refusing implementation-shaped" "$(cat "$TMP/err-glm-spent-no-claudex")"

RC37B=$(run_hook bank-explicit-unknown "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1768" 'Write the code and commit it.')" IMPL_GUARD_USAGE_STATUS_CMD="$BANK_CLAUDEX_UNKNOWN_CMD" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "unknown claudex never skips to measured-funded glm" 0 "$RC37B"
assert_contains "explicit unknown is loud at the gate" "lane 'claudex' bank is UNKNOWN" "$(cat "$TMP/err-bank-explicit-unknown")"
assert_not_contains "explicit unknown never names glm" "spawn-glm" "$(cat "$TMP/err-bank-explicit-unknown")"
assert_not_contains "explicit unknown never treats claudex as funded" "spawn-claudex" "$(cat "$TMP/err-bank-explicit-unknown")"

RC38=$(run_hook bank-helper-missing "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" CLAUDE_PROJECT_DIR="$FAKE_REPO_NO_BANK" IMPL_GUARD_USAGE_STATUS_CMD="" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "missing probe helper leaves both banks unknown and falls through" 0 "$RC38"
assert_contains "missing-helper names UNKNOWN" "bank UNKNOWN; skipping it" "$(cat "$TMP/err-bank-helper-missing")"
assert_not_contains "missing-helper emits no lane refusal" "refusing implementation-shaped" "$(cat "$TMP/err-bank-helper-missing")"

RC39=$(run_hook bank-timeout "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_USAGE_STATUS_CMD="$BANK_HANG_CMD" IMPL_GUARD_USAGE_BUDGET_SECS=1 IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "timed-out probe skips claudex and falls through" 0 "$RC39"
assert_contains "timeout names UNKNOWN" "bank UNKNOWN; skipping it" "$(cat "$TMP/err-bank-timeout")"
assert_not_contains "timeout emits no lane refusal" "refusing implementation-shaped" "$(cat "$TMP/err-bank-timeout")"

RC40=$(run_hook bank-garbage "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the code and commit it.')" IMPL_GUARD_USAGE_STATUS_CMD="$BANK_GARBAGE_CMD" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "garbage probe output skips claudex and falls through" 0 "$RC40"
assert_contains "garbage output names UNKNOWN" "bank UNKNOWN; skipping it" "$(cat "$TMP/err-bank-garbage")"
assert_not_contains "garbage emits no lane refusal" "refusing implementation-shaped" "$(cat "$TMP/err-bank-garbage")"

echo ""
echo "=== a runnable+funded lane must also be READY ==="

RC62=$(run_hook claudex-down-glm-ready "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" IMPL_GUARD_READINESS_CMD="$READY_CLAUDEX_DOWN_CMD" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "down-listed claudex never falls through to glm (low bank -> allow)" 0 "$RC62"
assert_not_contains "down-claudex never names the glm dispatcher" "spawn-glm" "$(cat "$TMP/err-claudex-down-glm-ready")"
assert_contains "down-claudex warns why claudex was skipped" "readiness gate is unmet" "$(cat "$TMP/err-claudex-down-glm-ready")"
assert_not_contains "down-claudex does NOT name the claudex dispatcher" "spawn-claudex" "$(cat "$TMP/err-claudex-down-glm-ready")"

RC63=$(run_hook both-down "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" IMPL_GUARD_READINESS_CMD="$READY_BOTH_DOWN_CMD" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "runnable+funded but down-listed lanes do not veto (low bank -> allow)" 0 "$RC63"
assert_contains "both-down warns claudex gate unmet" "lane 'claudex' is runnable but its readiness gate is unmet" "$(cat "$TMP/err-both-down")"
assert_not_contains "both-down emits NO lane refusal" "refusing implementation-shaped" "$(cat "$TMP/err-both-down")"

RC64=$(run_hook down-but-rc-nonzero "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" IMPL_GUARD_READINESS_CMD="printf 'claudex down\\nglm down\\n'; exit 3" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "down+rc!=0 fails OPEN: claudex stays eligible, hook refuses toward it" 2 "$RC64"
assert_contains "down+rc!=0 warns the probe did not finish cleanly" "did not finish cleanly (rc=3)" "$(cat "$TMP/err-down-but-rc-nonzero")"
assert_contains "down+rc!=0 treats the lane as ready" "treating it as ready (fail-open)" "$(cat "$TMP/err-down-but-rc-nonzero")"
assert_not_contains "down+rc!=0 does NOT accept the partial down verdict" "readiness gate is unmet" "$(cat "$TMP/err-down-but-rc-nonzero")"

RC65=$(run_hook ready-garbage "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" IMPL_GUARD_READINESS_CMD="$READY_GARBAGE_CMD" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "garbage readiness output fail-opens to claudex refusal" 2 "$RC65"
assert_contains "garbage readiness fail-open warns" "unrecognised state" "$(cat "$TMP/err-ready-garbage")"

RC66=$(run_hook ready-timeout "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" IMPL_GUARD_READINESS_CMD="$READY_HANG_CMD" IMPL_GUARD_READINESS_BUDGET_SECS=1 IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "timed-out readiness probe fail-opens to claudex refusal" 2 "$RC66"
assert_contains "readiness timeout fail-open warns" "did not finish cleanly" "$(cat "$TMP/err-ready-timeout")"

RC67=$(run_hook ready-helper-missing "$REG_BOTH" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" CLAUDE_PROJECT_DIR="$FAKE_REPO_NO_BANK" IMPL_GUARD_READINESS_CMD="" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "missing readiness helper fail-opens to claudex refusal" 2 "$RC67"
assert_contains "missing readiness helper warns" "readiness probe is missing" "$(cat "$TMP/err-ready-helper-missing")"

RC68=$(run_hook ready-no-line "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" IMPL_GUARD_READINESS_CMD="printf 'glm ready\\n'" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "readiness output without the lane's line fail-opens to refusal" 2 "$RC68"
assert_contains "missing lane line warns" "returned no 'claudex' line" "$(cat "$TMP/err-ready-no-line")"

RC69=$(run_hook e2e-measured-ready "$REG_BOTH_GATED" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" IMPL_GUARD_READINESS_CMD="" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_CLAUDEX_READY" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "measured 2-pass ledger graduates claudex, refuses toward it" 2 "$RC69"
assert_contains "measured-ready refusal names the claudex dispatcher" "spawn-claudex" "$(cat "$TMP/err-e2e-measured-ready")"

RC70=$(run_hook e2e-measured-down "$REG_BOTH_GATED" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1626" 'Write the code and commit it.')" IMPL_GUARD_READINESS_CMD="" HIMMEL_FLOW_RUNS_LEDGER="$TMP/no-such-ledger.jsonl" IMPL_GUARD_CACHE_PATH="$CACHE_LOW")
assert_rc "no ledger evidence keeps gated lanes down, does not veto" 0 "$RC70"
assert_contains "measured-down warns the gate is unmet" "readiness gate is unmet" "$(cat "$TMP/err-e2e-measured-down")"
assert_not_contains "measured-down emits NO lane refusal" "refusing implementation-shaped" "$(cat "$TMP/err-e2e-measured-down")"

echo ""
echo "=== descriptive fix mentions and plan-shaped briefs ==="

RC41=$(run_hook judgment-no-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Judge doc placement' 'Analysis only. Do not edit any file. Decide whether this doc section belongs in the always-loaded file or a reference. Return a recommendation as text.')")
assert_rc "analysis-only judgment brief with no fix word allows" 0 "$RC41"
assert_empty "analysis-only judgment brief is silent" "$(combined_output judgment-no-fix)"

RC42=$(run_hook judgment-committed-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Judge doc placement' 'Analysis only. Do not edit any file. The parent already committed a fix that expanded the bullet. Return a recommendation as text.')")
assert_rc "judgment brief describing a committed fix allows" 0 "$RC42"
assert_empty "judgment brief describing a committed fix is silent" "$(combined_output judgment-committed-fix)"

RC43=$(run_hook judgment-past-tense-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Judge doc placement' 'Analysis only. Do not edit any file. The earlier work fixed the routing drift. Return a recommendation as text.')")
assert_rc "judgment brief with past-tense fixed allows" 0 "$RC43"
assert_empty "judgment brief with past-tense fixed is silent" "$(combined_output judgment-past-tense-fix)"

RC44=$(run_hook plan-shaped "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Plan the X subsystem' 'Plan only. Do not edit, create, or commit any file. Produce an implementation plan to fix the flaky X suite and return it as text.')")
assert_rc "plan-shaped brief allows" 0 "$RC44"
assert_empty "plan-shaped brief is silent" "$(combined_output plan-shaped)"

RC49=$(run_hook judgment-proposed-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Judge doc placement' 'Read-only. Do not edit any file. The proposed fix is large. Return a recommendation as text.')")
assert_rc "read-only declaration rescues a non-enumerated fix noun" 0 "$RC49"
assert_empty "read-only declaration rescue is silent" "$(combined_output judgment-proposed-fix)"

RC45=$(run_hook bare-implement "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'implement this')")
assert_rc "bare 'implement this' still refuses" 2 "$RC45"

RC46=$(run_hook imperative-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'fix the bug in X')")
assert_rc "imperative 'fix the bug in X' still refuses" 2 "$RC46"

RC47=$(run_hook apply-fix-commit "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'apply the fix and commit')")
assert_rc "imperative 'apply the fix and commit' still refuses" 2 "$RC47"

RC48=$(run_hook readonly-then-implement "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'Read-only first. Do not edit any file. then implement it')")
assert_rc "read-only declaration followed by 'then implement it' still refuses" 2 "$RC48"

RC50=$(run_hook commit-the-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'commit the fix')")
assert_rc "imperative 'commit the fix' still refuses" 2 "$RC50"

RC51=$(run_hook push-the-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'push the fix to the branch')")
assert_rc "imperative 'push the fix to the branch' still refuses" 2 "$RC51"

RC52=$(run_hook readonly-adjective "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'fix the readonly field in the config parser')")
assert_rc "imperative 'fix the readonly field' still refuses" 2 "$RC52"

RC53=$(run_hook read-only-adjective "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'fix the read-only field in the config parser')")
assert_rc "imperative 'fix the read-only field' still refuses" 2 "$RC53"

RC54=$(run_hook readonly-then-imperative "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'Read-only. Do not edit any file. Fix the bug in X.')")
assert_rc "read-only declaration with a clause-head imperative still refuses" 2 "$RC54"

RC55=$(run_hook imperative-at-start "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'Fix the flaky retry loop. Return a summary as text.')")
assert_rc "text-initial imperative with a trailing return-as-text still refuses" 2 "$RC55"

RC56=$(run_hook readonly-please-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'Read-only. Do not edit any file. Please fix the bug in X.')")
assert_rc "read-only declaration with 'Please fix the bug' still refuses" 2 "$RC56"

RC57=$(run_hook readonly-now-implement "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'Read-only. Do not edit any file. Now implement the retry logic.')")
assert_rc "read-only declaration with 'Now implement the retry logic' still refuses" 2 "$RC57"

RC58=$(run_hook readonly-commit-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'Read-only. Do not edit any file. Commit the fix.')")
assert_rc "read-only declaration with 'Commit the fix' still refuses" 2 "$RC58"

RC56=$(run_hook probe-descriptive-allows "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Judge doc placement' 'Analysis only. Do not edit any file. Decide whether this doc section belongs in the always-loaded file or a reference. The parent already committed a fix that expanded the bullet. Return a recommendation as text.')")
assert_rc "descriptive analysis brief with a committed fix allows" 0 "$RC56"
assert_empty "descriptive analysis brief is silent" "$(combined_output probe-descriptive-allows)"

RC57=$(run_hook standalone-implement-blocks "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'Analysis only. Do not edit any file. Implement the new handler and report.')")
assert_rc "analysis-only declaration does not rescue a standalone implement" 2 "$RC57"

RC59=$(run_hook descriptive-prefixed-unfixed "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Review the diff' 'Read-only. Do not edit any file. Review the prefixed log lines and the unfixed test cases. Return a recommendation as text.')")
assert_rc "descriptive prefixed/unfixed brief allows" 0 "$RC59"
assert_empty "descriptive prefixed/unfixed brief is silent" "$(combined_output descriptive-prefixed-unfixed)"

RC60=$(run_hook imperative-fix-prefixed-field "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'fix the prefixed field in the parser')")
assert_rc "imperative 'fix the prefixed field' still refuses" 2 "$RC60"

RC61=$(run_hook readonly-auto-fix "$REG_CLAUDEX" "$(payload general-purpose sonnet 'Do the work' 'Read-only. Do not edit any file. Auto fix the parser.')")
assert_rc "read-only declaration with 'Auto fix the parser' still refuses" 2 "$RC61"

echo ""
echo "=== round guard at the Agent dispatch chokepoint ==="

mk_round_repo() {
    local dir="$1" branch="$2"
    mkdir -p "$dir"
    git -C "$dir" init -q
    git -C "$dir" symbolic-ref HEAD "refs/heads/$branch"
    git -C "$dir" -c user.email=t@t.invalid -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m init
}

round_ledger_path() {
    git -C "$1" rev-parse --path-format=absolute --git-common-dir
}

round_head() { printf '%s' "$1" | cksum | cut -d' ' -f1; }

finding_row() {
    jq -nc --arg b "$1" --arg h "$2" --arg sev "$3" --arg v "$4" --arg id "$5" \
        '{kind:"finding",branch:$b,head:$h,finding_id:$id,severity:$sev,verdict:$v}'
}

avail_row() {
    jq -nc --arg b "$1" --arg h "$2" --arg s "$3" \
        '{kind:"avail",branch:$b,head:$h,status:$s}'
}

payload_cwd() {
    jq -nc --arg st "$1" --arg m "$2" --arg d "$3" --arg p "$4" --arg c "$5" \
        '{tool_name:"Agent",session_id:"sess-test",tool_input:{subagent_type:$st,description:$d,prompt:$p,model:$m,cwd:$c}}'
}

RG_REPO_AD="$TMP/round-repo-ad"
RG_BRANCH_AD="fix/${kp}-9001-round-a"
mk_round_repo "$RG_REPO_AD" "$RG_BRANCH_AD"
RG_H1=$(round_head h1); RG_H2=$(round_head h2); RG_H3=$(round_head h3)
{
    finding_row "$RG_BRANCH_AD" "$RG_H1" crit open f1
    finding_row "$RG_BRANCH_AD" "$RG_H2" imp open f2
    finding_row "$RG_BRANCH_AD" "$RG_H3" crit open f3
} > "$(round_ledger_path "$RG_REPO_AD")/cr-critic-scores.jsonl"

RC_RG_A=$(run_hook round-3-no-invariant "$REG_NONE" "$(payload_cwd general-purpose sonnet "Implement ${KEY_PFX}-9001" 'Write the code and commit it.' "$RG_REPO_AD")" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json" PATH="$PATH")
assert_rc "(a) 3 blocking rounds, no INVARIANT: implementor dispatch refuses" 2 "$RC_RG_A"
assert_contains "(a) refusal names the ticket" "${KEY_PFX}-9001" "$(combined_output round-3-no-invariant)"
assert_contains "(a) refusal cites the round guard" "round guard" "$(combined_output round-3-no-invariant)"

RG_INVARIANT_A2='Write the code and commit it.
INVARIANT:
  Every prior round left the same retry loop uninstrumented; the fix must add a bounded retry with a logged cause on every exit path.
FILES:
  scripts/example.sh'
RC_RG_A2=$(run_hook round-3-invariant-still-refuses "$REG_NONE" "$(payload_cwd general-purpose sonnet "Implement ${KEY_PFX}-9001" "$RG_INVARIANT_A2" "$RG_REPO_AD")" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json" PATH="$PATH")
assert_rc "(a2) 3 blocking rounds + substantive INVARIANT still refuses (escalate, no override wired)" 2 "$RC_RG_A2"
assert_contains "(a2) refusal names the escalation" "consecutive blocking reviews" "$(combined_output round-3-invariant-still-refuses)"

RC_RG_D=$(run_hook round-3-research-exempt "$REG_NONE" "$(payload_cwd general-purpose sonnet "Research ${KEY_PFX}-9001" 'Investigate how to fix the routing drift; report findings only, read-only.' "$RG_REPO_AD")" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json" PATH="$PATH")
assert_rc "(d) research-shaped dispatch at 3 blocking rounds stays exempt" 0 "$RC_RG_D"
assert_empty "(d) research-shaped dispatch is silent (round-guard block never reached)" "$(combined_output round-3-research-exempt)"

RG_REPO_B="$TMP/round-repo-b"
RG_BRANCH_B="fix/${kp}-9002-round-b"
mk_round_repo "$RG_REPO_B" "$RG_BRANCH_B"
RG_H4=$(round_head h4); RG_H5=$(round_head h5)
{
    finding_row "$RG_BRANCH_B" "$RG_H4" crit open f4
    finding_row "$RG_BRANCH_B" "$RG_H5" imp open f5
} > "$(round_ledger_path "$RG_REPO_B")/cr-critic-scores.jsonl"

RG_INVARIANT_B='Write the code and commit it.
INVARIANT:
  Every prior round left the same retry loop uninstrumented; the fix must add a bounded retry with a logged cause on every exit path.
FILES:
  scripts/example.sh'
RC_RG_B=$(run_hook round-2-invariant "$REG_NONE" "$(payload_cwd general-purpose sonnet "Implement ${KEY_PFX}-9002" "$RG_INVARIANT_B" "$RG_REPO_B")" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json" PATH="$PATH")
assert_rc "(b) 2 blocking rounds + substantive INVARIANT: allows" 0 "$RC_RG_B"
assert_contains "(b) round-guard note reaches the transcript" "round guard" "$(combined_output round-2-invariant)"

RG_REPO_C="$TMP/round-repo-c"
RG_BRANCH_C="fix/${kp}-9003-round-c"
mk_round_repo "$RG_REPO_C" "$RG_BRANCH_C"
RG_H6=$(round_head h6); RG_H7=$(round_head h7)
{
    avail_row "$RG_BRANCH_C" "$RG_H6" ok
    finding_row "$RG_BRANCH_C" "$RG_H7" crit disproved f6
} > "$(round_ledger_path "$RG_REPO_C")/cr-critic-scores.jsonl"

RC_RG_C=$(run_hook round-2-clean "$REG_NONE" "$(payload_cwd general-purpose sonnet "Implement ${KEY_PFX}-9003" 'Write the code and commit it.' "$RG_REPO_C")" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json" PATH="$PATH")
assert_rc "(c) 2 reviewed, non-blocking heads allow without an INVARIANT" 0 "$RC_RG_C"

RG_REPO_E="$TMP/round-repo-e"
RG_BRANCH_E="fix/${kp}-9004-round-e"
mk_round_repo "$RG_REPO_E" "$RG_BRANCH_E"
RG_H8=$(round_head h8); RG_H9=$(round_head h9); RG_H10=$(round_head h10)
{
    finding_row "$RG_BRANCH_E" "$RG_H8" crit open f8
    finding_row "$RG_BRANCH_E" "$RG_H9" imp open f9
    avail_row "$RG_BRANCH_E" "$RG_H10" timeout
} > "$(round_ledger_path "$RG_REPO_E")/cr-critic-scores.jsonl"

RG_INVARIANT_E='Write the code and commit it.
INVARIANT:
  Every prior round left the same retry loop uninstrumented; the fix must add a bounded retry with a logged cause on every exit path.
FILES:
  scripts/example.sh'
RC_RG_E=$(run_hook round-avail-nonok-excluded "$REG_NONE" "$(payload_cwd general-purpose sonnet "Implement ${KEY_PFX}-9004" "$RG_INVARIANT_E" "$RG_REPO_E")" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json" PATH="$PATH")
assert_rc "(e) a non-ok avail row does not count toward the trailing round total" 0 "$RC_RG_E"

RG_REPO_G="$TMP/round-repo-g"
RG_BRANCH_G="fix/${kp}-9005-round-g"
mk_round_repo "$RG_REPO_G" "$RG_BRANCH_G"
RG_H11=$(round_head h11); RG_H12=$(round_head h12)
{
    finding_row "$RG_BRANCH_G" "$RG_H11" crit open f11
    finding_row "$RG_BRANCH_G" "$RG_H12" imp open f12
} > "$(round_ledger_path "$RG_REPO_G")/cr-critic-scores.jsonl"

RC_RG_G=$(run_hook round-2-no-invariant "$REG_NONE" "$(payload_cwd general-purpose sonnet "Implement ${KEY_PFX}-9005" 'Write the code and commit it.' "$RG_REPO_G")" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json" PATH="$PATH")
assert_rc "(g) 2 blocking rounds, no INVARIANT: refuses (self-serviceable)" 2 "$RC_RG_G"
assert_contains "(g) refusal tells the dispatcher to add an INVARIANT: section" "INVARIANT:" "$(combined_output round-2-no-invariant)"

BUN_THROW_DIR="$TMP/stub-bun-throw"
mkdir -p "$BUN_THROW_DIR"
cat > "$BUN_THROW_DIR/bun" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$BUN_THROW_DIR/bun"

RC_RG_H=$(run_hook round-runtime-failure "$REG_NONE" "$(payload_cwd general-purpose sonnet "Implement ${KEY_PFX}-9001" 'Write the code and commit it.' "$RG_REPO_AD")" IMPL_GUARD_CACHE_PATH="$TMP/does-not-exist.json" PATH="$BUN_THROW_DIR:$PATH")
assert_rc "(h) round-guard probe crashing (rc=1) fails CLOSED on an implementor dispatch" 2 "$RC_RG_H"
assert_contains "(h) refusal says it is failing CLOSED" "failing CLOSED" "$(combined_output round-runtime-failure)"

echo "=== a missing workflow-guards.sh keeps lane steering on ==="
NOLIB="$TMP/nolib/scripts/hooks"
mkdir -p "$NOLIB"
cp "$HOOK" "$NOLIB/"
cp -R "$(dirname "$HOOK")/lib" "$NOLIB/"
NOLIB_HOOK="$NOLIB/$(basename "$HOOK")"
REAL_HOOK="$HOOK"; HOOK="$NOLIB_HOOK"
RC_NOLIB=$(run_hook nolib-lane "$REG_CLAUDEX" "$(payload general-purpose sonnet "Implement ${KEY_PFX}-1513" 'Write the guard and commit the changes.')" HIMMEL_CONFIG_DIR="$TMP/none" IMPL_GUARD_CACHE_PATH="$CACHE_DEF_LOW")
assert_rc "missing workflow-guards.sh still steers to the lane" 2 "$RC_NOLIB"
assert_contains "missing workflow-guards.sh refusal is the lane steer" "bun scripts/telegram/spawn-claudex.ts" "$(cat "$TMP/err-nolib-lane")"
RC_NOLIB_OK=$(run_hook nolib-allow "$REG_CLAUDEX" "$(payload Explore haiku 'Look around' 'Find where the guard is registered.')" HIMMEL_CONFIG_DIR="$TMP/none" IMPL_GUARD_CACHE_PATH="$CACHE_DEF_LOW")
assert_rc "missing workflow-guards.sh still allows a read-only dispatch" 0 "$RC_NOLIB_OK"
HOOK="$REAL_HOOK"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
