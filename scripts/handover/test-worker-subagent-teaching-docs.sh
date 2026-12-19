#!/usr/bin/env bash
# Promise: the Agent call a worker is taught is one guard-subagent-model.sh allows; without it workers are denied on every spawn.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="${REPO:-$HERE/../..}"
DOCS="$REPO/docs/handover"
SECTION="$DOCS/worker-sections/subagents.md"
PREFACE="$DOCS/worker-preface.md"
BRIEF="$DOCS/worker-brief-template.md"
HOOK="$REPO/scripts/hooks/guard-subagent-model.sh"
ROUTER="$REPO/scripts/lanes/route.mjs"
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
has() {
    if [ -f "$2" ] && grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1 (missing '$3' in ${2##*/})"; fi
}

. "$HERE/../lib/himmel-tmp.sh" || exit 1
TMP_ROOT="$(himmel_tmp_root)" || exit 1
mkdir -p "$TMP_ROOT"
TMP="$(mktemp -d "$TMP_ROOT/himmel-worker-subagent-docs.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

has "preface points a worker at the subagents section" "$PREFACE" "worker-sections/subagents.md"
has "preface says every non-fork Agent call names a model" "$PREFACE" "every non-fork \`Agent\` call names a \`model\`"
has "brief template routes fan-out workers to the section" "$BRIEF" "worker-sections/subagents.md"
has "section names the guard" "$SECTION" "guard-subagent-model.sh"
has "section names the fork exemption" "$SECTION" 'subagent_type: "fork"'
has "section names the REASON line" "$SECTION" "REASON: <why>"
has "section forbids the operator overrides" "$SECTION" "SUBAGENT_MODEL_OK"

[ -f "$SECTION" ] || { echo "FAIL - $SECTION is missing"; echo "$fails failure(s)"; exit 1; }

call=$(awk '/^```json$/ { f = 1; next } /^```$/ { if (f) exit } f { print }' "$SECTION")
if printf '%s' "$call" | jq -e 'type == "object"' >/dev/null 2>&1; then pass "section carries one JSON example call"; else fail "section carries one JSON example call"; call='{}'; fi

run_hook() {
    local name="$1"
    jq -nc --argjson ti "$2" '{tool_name:"Agent",session_id:"sess-docs",tool_use_id:"toolu_docs",tool_input:$ti}' \
        | env -u ROUTE_GUARD_OK -u HIMMEL_ROUTE_EFFORT_FIELD -u HIMMEL_ROUTE_TRUST -u HIMMEL_ROUTE_CLASS \
              -u HIMMEL_ROUTE_TICKET -u HIMMEL_ROUTE_LEG -u HIMMEL_USAGE_STORE -u CLAUDE_CODE_EFFORT_LEVEL \
              HIMMEL_ROUTE_LEDGER="$TMP/ledger.jsonl" SUBAGENT_MODEL_OK=0 bash "$HOOK" >"$TMP/out-$name" 2>"$TMP/err-$name"
    echo "$?"
}

rc=$(run_hook as-written "$call")
if [ "$rc" = "0" ]; then pass "the example call is allowed by guard-subagent-model.sh"; else fail "the example call is allowed by guard-subagent-model.sh (rc=$rc: $(head -c 300 "$TMP/err-as-written"))"; fi

nomodel=$(printf '%s' "$call" | jq -c 'del(.model)')
rc=$(run_hook no-model "$nomodel")
if [ "$rc" = "2" ]; then pass "the same call without a model is denied"; else fail "the same call without a model is denied (rc=$rc)"; fi

kind=$(printf '%s' "$call" | jq -r '.prompt | split("\n")[0] | sub("^ROUTE: "; "")')
want=$(node "$ROUTER" routes 2>/dev/null | grep "^- $kind: ")
model=$(printf '%s' "$call" | jq -r '.model // ""'); effort=$(printf '%s' "$call" | jq -r '.effort // ""')
case "$want" in
    "- $kind: $model at $effort"*) pass "the example's ROUTE kind '$kind' matches its model and effort in the router" ;;
    *) fail "the example's ROUTE kind '$kind' matches its model and effort in the router (router: '$want', call: $model at $effort)" ;;
esac

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failure(s)"
exit 1
