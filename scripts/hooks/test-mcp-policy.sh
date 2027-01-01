#!/usr/bin/env bash
# Tests for scripts/hooks/mcp-policy.sh: MCP call tracking plus
# the gating seam.
#
#   audit: one line per call, no argument content, size cap with rotation.
#   latency: p95 per call under a budget.
#
# Usage: bash scripts/hooks/test-mcp-policy.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$SCRIPT_DIR/mcp-policy.sh"
REGISTRY="$REPO_ROOT/scripts/guardrails/mcp-policy.json"
MATRIX="$REPO_ROOT/scripts/guardrails/egress-matrix.json"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/mcp-policy.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" T3CODE_HOME="$TMP/t3home"
mkdir -p "$HOME" "$T3CODE_HOME"
export MCP_POLICY_AUDIT_LOG="$TMP/audit.jsonl"
unset MCP_POLICY_REGISTRY MCP_POLICY_EGRESS_MATRIX

PASS=0
FAIL=0
ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

run_hook() {
    : > "$MCP_POLICY_AUDIT_LOG"
    ERR=$(printf '%s' "$1" | bash "$HOOK" 2>&1 >/dev/null)
    RC=$?
    LAST=$(tail -n 1 "$MCP_POLICY_AUDIT_LOG" 2>/dev/null || true)
}
call() { printf '{"session_id":"s-test","tool_name":"%s","tool_input":{"q":"SECRET-ARG-%s"}}' "$1" "$$"; }
field() { printf '%s' "$LAST" | jq -r ".$1" 2>/dev/null; }

expect() {
    local name="$1" rc="$2" class="$3" verdict="$4"
    if [ "$RC" = "$rc" ] && [ "$(field class)" = "$class" ] && [ "$(field verdict)" = "$verdict" ]; then
        ok "$name"
    else
        bad "$name (rc=$RC class=$(field class) verdict=$(field verdict) want rc=$rc class=$class verdict=$verdict; stderr=$ERR)"
    fi
}

[ -f "$HOOK" ] || { echo "FAIL hook missing: $HOOK"; exit 1; }

run_hook "$(call mcp__nosuchserver__do_thing)"
expect "observe: unknown server allowed, would-deny" 0 unknown-server deny
run_hook "$(call mcp__qmd__drop_everything)"
expect "observe: unlisted tool on known server allowed, would-deny" 0 unlisted-tool deny
run_hook "$(call mcp__obsidian-vault__obsidian_delete_file)"
expect "shipped: destructive tool on a registered server denied" 2 destructive deny
if [ "$(field mode)" = enforce ]; then ok "shipped: an enforced-class call is audited as enforce"; else bad "enforced-class audit mode=$(field mode)"; fi
case "$ERR" in *allow_destructive*) ok "shipped: destructive deny names allow_destructive" ;; *) bad "destructive deny lacks allow_destructive: $ERR" ;; esac
for t in playwright__browser_run_code_unsafe playwright__browser_evaluate plugin_playwright_playwright__browser_run_code_unsafe; do
    run_hook "$(call "mcp__$t")"
    expect "shipped: mcp__$t denied by the policy alone" 2 destructive deny
done
for t in delete_folder delete_project elements_delete; do
    run_hook "$(call "mcp__claude_ai_Higgsfield__$t")"
    expect "shipped: mcp__claude_ai_Higgsfield__$t denied by the policy alone" 2 destructive deny
done
for srv in t3-code t3_code t3_code_direct; do
    run_hook "$(call "mcp__${srv}__t3_mcp_server_update")"
    expect "shipped: mcp__${srv}__t3_mcp_server_update denied by the policy alone" 2 destructive deny
    if [ "$(field mode)" = enforce ]; then
        ok "shipped: $srv MCP server update is enforced"
    else
        bad "shipped: $srv MCP server update mode=$(field mode), want enforce"
    fi
    run_hook "$(call "mcp__${srv}__t3_project_delete")"
    expect "shipped: mcp__${srv}__t3_project_delete denied by the policy alone" 2 destructive deny
    run_hook "$(call "mcp__${srv}__t3_mcp_servers_read")"
    expect "shipped: mcp__${srv}__t3_mcp_servers_read is a listed read, allowed" 0 read allow
done
# shellcheck source=lib/t3-tool-call.sh
. "$SCRIPT_DIR/lib/t3-tool-call.sh"
missed=$(jq -r --arg known "$T3_KNOWN_TOOLS" --slurpfile p "$REPO_ROOT/scripts/lanes/plugin-profiles.json" '
    .servers as $s | ("t3-code", "t3_code", "t3_code_direct") as $srv
    | (($known | split(" ")) + $p[0].previewBrowserTools | unique) as $named
    | if ($named | length) < 80 then "only \($named | length) names read" else $named[] | select($s[$srv].tools[.] == null) | "\($srv):\(.)" end' "$REGISTRY") || missed="jq failed"
if [ -z "$missed" ]; then ok "shipped: the policy lists every T3 tool the repository names"; else bad "shipped: T3 tools the repository names are missing from $REGISTRY: $(tr '\n' ' ' <<<"$missed")"; fi
for t in playwright__browser_snapshot shadcn__get_audit_checklist context7__query-docs; do
    run_hook "$(call "mcp__$t")"
    expect "shipped: Antigravity server name mcp__$t is a listed read, allowed" 0 read allow
done
run_hook "$(call mcp__playwright__browser_navigate)"
expect "shipped: Antigravity playwright write allowed" 0 write allow
run_hook "$(call mcp__plugin_telegram-himmel_telegram__reply)"
expect "shipped: telegram reply stays allowed (allow_destructive)" 0 destructive allow
run_hook "$(call mcp__obsidian-vault__obsidian_put_content)"
expect "observe: write tool allowed, would-allow" 0 write allow
run_hook '{"tool_name": "mcp__qmd__query", "tool_input": '
expect "observe: malformed JSON allowed, would-deny" 0 malformed deny
run_hook "$(printf '{"session_id":"s","tool_name":"mcp__qmd__\\u001b[31mquery"}')"
expect "observe: ANSI tool_name allowed, would-deny" 0 malformed deny
if grep -q "$(printf '\033')" <<< "$LAST"; then bad "audit line carries a raw ESC"; else ok "audit line strips ESC"; fi
run_hook '{"session_id":"s","tool_name":42}'
expect "observe: non-string tool_name allowed, would-deny" 0 malformed deny
run_hook '{"session_id":"s","tool_name":"mcp__qmd"}'
expect "observe: tool_name without a tool part allowed, would-deny" 0 malformed deny
run_hook ''
expect "observe: empty stdin allowed, would-deny" 0 malformed deny

run_hook "$(call mcp__easel__chart)"
expect "observe: easel chart tool is an explicit read row, would-allow" 0 read allow
run_hook "$(call mcp__easel__other_tool)"
expect "observe: an unlisted easel tool is unlisted-tool, would-deny" 0 unlisted-tool deny

seeded_fail=0
seeded_n=0
while IFS=$'\t' read -r srv tool; do
    seeded_n=$((seeded_n + 1))
    run_hook "$(call "mcp__${srv}__${tool}")"
    if [ "$RC" != 0 ] || [ "$(field class)" != read ] || [ "$(field verdict)" != allow ]; then
        seeded_fail=1
        bad "seeded read tool mcp__${srv}__${tool} (rc=$RC class=$(field class) verdict=$(field verdict))"
    fi
done < <(jq -r '.servers | to_entries[] | .key as $s | (.value.tools // {}) | to_entries[] | select(.value=="read") | [$s, .key] | @tsv' "$REGISTRY")
[ "$seeded_fail" = 0 ] && [ "$seeded_n" -gt 20 ] && ok "every seeded read tool allowed + classed read ($seeded_n)"
[ "$seeded_n" -gt 20 ] || bad "seeded read tools enumerated only $seeded_n"

run_hook "$(call mcp__graphify__query_graph)"
if printf '%s' "$LAST" | jq -e '(.ts|type=="string") and .session=="s-test" and .server=="graphify" and .tool=="query_graph" and .class=="read" and .verdict=="allow" and .mode=="observe" and .egress=="local" and .v==1 and (.host|type=="string") and .source=="mcp-policy" and .kind=="mcp-call"' >/dev/null 2>&1; then
    ok "audit line carries v/ts/host/source/kind/session/server/tool/class/verdict/mode/egress"
else
    bad "audit line shape: $LAST"
fi
if grep -q SECRET-ARG "$MCP_POLICY_AUDIT_LOG"; then bad "audit log carries argument content"; else ok "audit log carries no argument content"; fi
if [ "$(wc -l < "$MCP_POLICY_AUDIT_LOG" | tr -d ' ')" = 1 ]; then ok "exactly one audit line per call"; else bad "audit lines per call: $(wc -l < "$MCP_POLICY_AUDIT_LOG")"; fi

if jq -e '.mode=="observe" and .enforce_classes==["destructive"] and ([.servers[] | select(has("mode") and .mode!="observe")] | length == 0)' "$REGISTRY" >/dev/null; then
    ok "shipped registry: observe everywhere, only the destructive class enforced"
else
    bad "shipped registry mode / enforce_classes differ"
fi
corpus_n=0
corpus_denied=""
while IFS=$'\t' read -r srv tool; do
    corpus_n=$((corpus_n + 1))
    run_hook "$(call "mcp__${srv}__${tool}")"
    if [ "$RC" != 0 ] && { [ "$(field verdict)" != deny ] || [ "$(field class)" != destructive ]; }; then
        corpus_denied="$corpus_denied mcp__${srv}__${tool}"
    fi
done < <(jq -r '.servers | to_entries[] | .key as $s | (.value.tools // {}) | to_entries[] | [$s, .key] | @tsv' "$REGISTRY")
if [ "$corpus_n" -gt 100 ] && [ -z "$corpus_denied" ]; then ok "corpus: zero new denies on allowed calls ($corpus_n registry calls)"; else bad "corpus ($corpus_n calls) new denies:$corpus_denied"; fi
if jq -e '[.servers[] | (.tools // {})[] | select(. != "read" and . != "write" and . != "destructive")] | length == 0' "$REGISTRY" >/dev/null; then
    ok "every tool class is read|write|destructive"
else
    bad "registry has an unknown tool class"
fi
if bad_prov=$(jq -r --slurpfile m "$MATRIX" '[.servers | to_entries[] | select(.value.provider != null) | .value.provider as $p | select(($m[0].providers | has($p)) | not) | .key] | join(",")' "$REGISTRY"); then
    if [ -z "$bad_prov" ]; then ok "every named egress provider exists in egress-matrix.json"; else bad "unknown egress provider on: $bad_prov"; fi
else
    bad "egress provider check: jq failed"
fi

jq '.mode="enforce"
    | .servers["fx-gemini"]={"verdict":"allow","egress":"off-box","provider":"google-gemini","tools":{"ask":"read"}}
    | .servers["fx-denied"]={"verdict":"deny","egress":"local","tools":{"ask":"read"}}
    | .servers["obsidian-vault"].allow_destructive=["obsidian_delete_file"]' "$REGISTRY" > "$TMP/enforce.json"
export MCP_POLICY_REGISTRY="$TMP/enforce.json"
run_hook "$(call mcp__nosuchserver__do_thing)"
expect "enforce: unknown server denied" 2 unknown-server deny
case "$ERR" in *mcp-policy.json*servers*nosuchserver*|*nosuchserver*mcp-policy.json*) ok "enforce: deny names the registry entry to add" ;; *) bad "enforce: deny message lacks the registry entry: $ERR" ;; esac
run_hook "$(call mcp__qmd__drop_everything)"
expect "enforce: unlisted tool denied" 2 unlisted-tool deny
run_hook "$(call mcp__claude_ai_Gmail__send_message)"
expect "enforce: destructive tool denied" 2 destructive deny
run_hook "$(call mcp__obsidian-vault__obsidian_delete_file)"
expect "enforce: destructive tool in allow_destructive allowed" 0 destructive allow
run_hook '{"tool_name": "mcp__qmd__query", "tool_input": '
expect "enforce: malformed JSON denied" 2 malformed deny
run_hook "$(printf '{"session_id":"s","tool_name":"mcp__qmd__\\u001b[31mquery"}')"
expect "enforce: ANSI tool_name denied" 2 malformed deny
run_hook "$(call mcp__fx-gemini__ask)"
expect "enforce: off-box server on an egress-matrix wildcard deny denied" 2 read deny
run_hook "$(call mcp__fx-denied__ask)"
expect "enforce: deny-verdict server denied" 2 read deny
run_hook "$(call mcp__qmd__query)"
expect "enforce: seeded read tool still allowed" 0 read allow

jq '.servers["qmd"].mode="enforce"' "$REGISTRY" > "$TMP/perserver.json"
export MCP_POLICY_REGISTRY="$TMP/perserver.json"
run_hook "$(call mcp__qmd__drop_everything)"
expect "per-server enforce: that server's unlisted tool denied" 2 unlisted-tool deny
run_hook "$(call mcp__nosuchserver__do_thing)"
expect "per-server enforce: unknown server still observe-allowed" 0 unknown-server deny
run_hook "$(call mcp__graphify__drop_everything)"
expect "per-server enforce: other server still observe-allowed" 0 unlisted-tool deny
jq 'del(.enforce_classes)' "$REGISTRY" > "$TMP/noclass.json"
export MCP_POLICY_REGISTRY="$TMP/noclass.json"
run_hook "$(call mcp__obsidian-vault__obsidian_delete_file)"
expect "without enforce_classes a destructive call is observe-allowed" 0 destructive deny

unset MCP_POLICY_REGISTRY
wcall() { printf '{"session_id":"s-test","tool_name":"mcp__%s__tool_call","tool_input":%s}' "$1" "$2"; }
for srv in t3-code t3_code t3_code_direct; do
    run_hook "$(wcall "$srv" '{"name":"t3_mcp_server_update","arguments":{"q":"SECRET-ARG"}}')"
    expect "M-W1: a wrapped t3_mcp_server_update on $srv is a destructive deny" 2 destructive deny
    case "$ERR" in *"mcp__${srv}__t3_mcp_server_update"*"class destructive, mode enforce"*) ok "M-W1: $srv deny names the inner tool" ;; *) bad "M-W1: $srv deny text: $ERR" ;; esac
done
run_hook "$(wcall t3-code '{"name":"pull_request_read","arguments":{}}')"
expect "M-W2: a wrapped read tool is a read allow" 0 read allow
if [ "$(field wrapped)" = true ] && [ "$(field tool)" = pull_request_read ]; then ok "M-W2: the audit row says wrapped and names the inner tool"; else bad "M-W2: audit row $LAST"; fi
for badin in '{"name":7}' '{"arguments":{}}' '{"name":"tool_call"}' '{"name":"a b"}' '"x"' 'null'; do
    run_hook "$(wcall t3-code "$badin")"
    expect "M-W3: a wrapped call with an unreadable name is malformed ($badin)" 0 malformed deny
done
run_hook "$(wcall easel '{"name":"t3_mcp_server_update","arguments":{}}')"
expect "M-W4: a non-T3 server's tool_call is not unwrapped" 0 unlisted-tool deny
if [ "$(field wrapped)" = null ]; then ok "M-W4: no wrapped field on a non-T3 row"; else bad "M-W4: audit row $LAST"; fi

export MCP_POLICY_REGISTRY="$TMP/absent.json"
run_hook "$(call mcp__qmd__query)"
if [ "$RC" = 0 ]; then ok "missing registry: allowed"; else bad "missing registry: rc=$RC"; fi
printf '{not json' > "$TMP/broken.json"
export MCP_POLICY_REGISTRY="$TMP/broken.json"
run_hook "$(call mcp__qmd__query)"
if [ "$RC" = 0 ]; then ok "malformed registry: allowed"; else bad "malformed registry: rc=$RC"; fi
unset MCP_POLICY_REGISTRY

NOJQ="$TMP/nojq-bin"
mkdir -p "$NOJQ"
for b in bash cat date mv mkdir wc tr head tail dirname; do
    p=$(command -v "$b") && ln -sf "$p" "$NOJQ/$b"
done
: > "$MCP_POLICY_AUDIT_LOG"
printf '%s' "$(call mcp__nosuchserver__x)" | PATH="$NOJQ" "$NOJQ/bash" "$HOOK" >/dev/null 2>&1
RC=$?
if [ "$RC" = 0 ]; then ok "jq missing: allowed"; else bad "jq missing: rc=$RC"; fi

export MCP_POLICY_AUDIT_LOG="$TMP/ro/sub/audit.jsonl"
mkdir -p "$TMP/ro" && chmod 500 "$TMP/ro"
printf '%s' "$(call mcp__qmd__query)" | bash "$HOOK" >/dev/null 2>&1
RC=$?
chmod 700 "$TMP/ro"
if [ "$RC" = 0 ]; then ok "unwritable audit dir: allowed"; else bad "unwritable audit dir: rc=$RC"; fi
export MCP_POLICY_AUDIT_LOG="$TMP/audit.jsonl"

jq '.audit.max_bytes=400' "$REGISTRY" > "$TMP/small.json"
export MCP_POLICY_REGISTRY="$TMP/small.json"
: > "$MCP_POLICY_AUDIT_LOG"
rm -f "$MCP_POLICY_AUDIT_LOG.1"
for _ in 1 2 3 4 5 6 7 8; do printf '%s' "$(call mcp__qmd__query)" | bash "$HOOK" >/dev/null 2>&1; done
size=$(wc -c < "$MCP_POLICY_AUDIT_LOG" | tr -d ' ')
if [ -f "$MCP_POLICY_AUDIT_LOG.1" ] && [ "$size" -le 800 ]; then ok "audit log rotates past max_bytes (live $size bytes)"; else bad "no rotation (live $size bytes, .1 present: $([ -f "$MCP_POLICY_AUDIT_LOG.1" ] && echo y || echo n))"; fi
unset MCP_POLICY_REGISTRY

mkdir -p "$TMP/full/.claude" "$TMP/full/.codex"
cp "$REPO_ROOT/.claude/settings.json" "$TMP/full/.claude/"
node "$REPO_ROOT/scripts/codex/hook-chains.mjs" "$REPO_ROOT/.codex/hooks.json" > "$TMP/full/.codex/hooks.json"
for list in .claude/settings.json .codex/hooks.json; do
    missed=$(jq -rn --slurpfile p "$REPO_ROOT/scripts/guardrails/mcp-policy.json" --slurpfile h "$TMP/full/$list" '
        [$h[0].hooks.PreToolUse[] | select(any(.hooks[].command; test("mcp-policy\\.sh"))) | .matcher] as $starts
        | $p[0].servers | to_entries[] | .key as $server | (.value.allow_destructive // []) as $allowed
        | (.value.tools | objects | to_entries[]) | select(.value == "destructive") | .key as $tool
        | select($allowed | index($tool) == null) | "mcp__\($server)__\($tool)" as $name
        | select(any($starts[]; . as $re | $name | test("^(?:" + $re + ")$")) | not) | $name') || missed="jq failed"
    if [ -z "$missed" ]; then ok "$list starts mcp-policy.sh for every tool it refuses"; else bad "$list does not start mcp-policy.sh for: $missed"; fi
done

CHAIN_CMD="$REPO_ROOT/.codex/run-hook.sh"
CHAIN_ARG=$(jq -r '[.hooks.PreToolUse[] | select(.matcher | startswith("mcp__")) | .hooks[].command | capture("--sandbox (?<chain>[^ ]+)\\z").chain][0] // empty' "$REPO_ROOT/.codex/hooks.json")
if [ -z "$CHAIN_ARG" ]; then
    bad ".codex/hooks.json mcp-policy.sh entry could not be extracted"
    CHAIN_ARG="mcp-policy.sh"
fi
for t in mcp__qmd__query mcp__nosuch__thing; do
    : > "$MCP_POLICY_AUDIT_LOG"
    out=$(call "$t" | bash "$CHAIN_CMD" --sandbox "$CHAIN_ARG" 2>&1)
    rc=$?
    lines=$(wc -l < "$MCP_POLICY_AUDIT_LOG" | tr -d ' ')
    if [ "$rc" = 0 ] && ! grep -qi 'deny' <<< "$out" && [ "$lines" = 1 ]; then
        ok "codex chain allows $t and audits it"
    else
        bad "codex chain on $t: rc=$rc audit-lines=$lines out=$(printf '%s' "$out" | head -c 200)"
    fi
done

: > "$MCP_POLICY_AUDIT_LOG"
out=$(call mcp__claude_ai_Gmail__send_message | bash "$CHAIN_CMD" --sandbox "$CHAIN_ARG" 2>&1)
if grep -q 'mcp-policy: refusing' <<< "$out"; then
    ok "codex chain denies a destructive call through mcp-policy"
else
    bad "codex chain allowed a destructive call: $(printf '%s' "$out" | head -c 300)"
fi

budget="${MCP_POLICY_P95_BUDGET_MS:-300}"
input=$(call mcp__obsidian-vault__obsidian_get_file_contents)
: > "$TMP/lat"
for _ in $(seq 1 40); do
    s=$(date +%s%N)
    printf '%s' "$input" | bash "$HOOK" >/dev/null 2>&1
    e=$(date +%s%N)
    echo $(( (e - s) / 1000000 )) >> "$TMP/lat"
done
p95=$(sort -n "$TMP/lat" | awk '{a[NR]=$1} END{i=int(NR*0.95); if (i<1) i=1; print a[i]}')
if [ "$p95" -lt "$budget" ]; then ok "latency p95 ${p95} ms < ${budget} ms"; else bad "latency p95 ${p95} ms >= ${budget} ms"; fi

chain_budget="${MCP_POLICY_CHAIN_P95_BUDGET_MS:-1000}"
: > "$TMP/clat"
for _ in $(seq 1 20); do
    s=$(date +%s%N)
    printf '%s' "$input" | bash "$CHAIN_CMD" --sandbox "$CHAIN_ARG" >/dev/null 2>&1
    e=$(date +%s%N)
    echo $(( (e - s) / 1000000 )) >> "$TMP/clat"
done
cp95=$(sort -n "$TMP/clat" | awk '{a[NR]=$1} END{i=int(NR*0.95); if (i<1) i=1; print a[i]}')
if [ "$cp95" -lt "$chain_budget" ]; then ok "codex chain latency p95 ${cp95} ms < ${chain_budget} ms"; else bad "codex chain latency p95 ${cp95} ms >= ${chain_budget} ms"; fi

echo
echo "mcp-policy: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
