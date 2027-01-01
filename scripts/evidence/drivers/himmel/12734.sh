#!/usr/bin/env bash
# evidence: the cache path passes lint, a higher model needs a recorded reason, egress restrictions still apply to frontier picks and deviations, the helper guard allows any Claude tier, and the T3 guard takes a reason but never one against egress.
# not-shown: live bank balances, guard changes and any model dispatch
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12734.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" || fail "no scratch home"

{
    printf '#!/bin/sh\n'
    for id in haiku sonnet opus fable codex-t3 antigravity-t3; do
        printf "echo '%s funded measured weekly used=1%% free=99%%'\n" "$id"
    done
} > "$w/bin/bun"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/codex"
chmod +x "$w/bin/bun" "$w/bin/codex" || fail "no stubs"
node="$(node -p process.execPath)" || fail "no node to hand in"
ln -s "$node" "$w/bin/node" || fail "node was not linked"

run() { env -i PATH="$w/bin:/usr/bin:/bin" HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/home/no-lane-policy.json" HIMMEL_ROUTE_LEDGER="$w/ledger.jsonl" "$@" 2>&1; }
run node --version >/dev/null || fail "node does not start on the restricted PATH"

ask() { (cd "$src" && run node scripts/lanes/route.mjs ask --kind implement --class "$1"); }
pick() { run node -e 'const a = JSON.parse(process.argv[1]); console.log(a.alias, a.frontier_pick ? a.frontier_pick.model + " " + a.frontier_pick.effort : "none")' "$1"; }

echo "== route.mjs frontier --lint"
lint="$(cd "$src" && run node scripts/lanes/route.mjs frontier --lint)" || fail "frontier --lint failed: $lint"
printf '%s\n' "$lint"

echo "== route.mjs ask --kind implement --class himmel-code"
open="$(pick "$(ask himmel-code)")" || fail "no answer for himmel-code"
echo "   $open"
[ "$open" = "sonnet gpt-6.3-astra medium" ] || fail "expected table route sonnet and pick gpt-6.3-astra medium"

echo "== route.mjs ask --kind implement --class adopter-repo"
denied="$(pick "$(ask adopter-repo)")" || fail "no answer for adopter-repo"
echo "   $denied"
case "$denied" in
    "sonnet gpt-"* | "sonnet gemini-"*) fail "a denied provider was picked" ;;
    "sonnet "*) ;;
    *) fail "the table route moved" ;;
esac

echo "== temp path lint on the moved statusline cache line"
line="$(cd "$src" && grep -h '^[[:space:]]*return .*statusline-usage-cache\.json' scripts/observability/quota-sources.ts scripts/lanes/bank-status-core.mjs 2>/dev/null | head -n 1)"
[ -n "$line" ] || fail "no statusline cache line to replay"
r="$w/lint-repo"
mkdir -p "$r/scripts/lint" "$r/scripts/lanes" || fail "no lint repo"
cp "$src/scripts/lint/check-no-tmp-literal.sh" "$src/scripts/lint/no-tmp-literal-allow.tsv" "$r/scripts/lint/" || fail "no lint copy"
g() { run git -C "$r" "$@"; }
{ g init -q && g config user.name fixture && g config user.email t@localhost && g add scripts && g commit -qm base; } || fail "no base commit"
printf '%s\n' "$line" > "$r/scripts/lanes/bank-status-core.mjs" || fail "no fixture write"
{ g add scripts && g commit -qm moved; } || fail "no moved commit"
(cd "$r" && run TMPDIR="$w" bash scripts/lint/check-no-tmp-literal.sh --range HEAD~1 > "$w/lint.out") || fail "bank-status-core allowlist missing"

verify() { (cd "$src" && run node scripts/lanes/route.mjs verify --helper --route-line 'ROUTE: research' --effort high "$@"); }
why="the review spans two different provider implementations"
echo "== research on Fable high without a reason"
rc=0
verify --model claude-fable-5-2 > "$w/no" || rc=$?
[ "$rc" = 1 ] || fail "expected an off-route refusal"
echo "== same call with a reason"
rc=0
verify --model claude-fable-5-2 "--reason=$why" > "$w/yes" || rc=$?
[ "$rc" = 0 ] || fail "the reason did not allow the deviation"
echo "== Codex on adopter-repo with the same reason"
rc=0
verify --model gpt-6.3-astra --class adopter-repo "--reason=$why" > "$w/deny" || rc=$?
[ "$rc" = 1 ] || fail "expected an egress refusal"
run node -e '
  const rows = require("node:fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(line => JSON.parse(line));
  for (const r of rows) console.log(r.event, r.refusal || r.direction, r.reason || "");
  const [a,b,c] = rows;
  if (rows.length !== 3 || a.refusal !== "no-reason" || b.event !== "deviation" || b.reason !== process.argv[2] ||
      b.direction !== "up" || c.refusal !== "egress") process.exit(1);
' "$w/ledger.jsonl" "$why" || fail "wrong ledger events"

helper() {
    jq -nc --arg m "$1" --arg p "$2" '{tool_name:"Agent",session_id:"ev-12734",tool_use_id:"toolu_ev",tool_input:{subagent_type:"general-purpose",description:"d",prompt:$p,model:$m}}' |
        (cd "$src" && run bash scripts/hooks/guard-subagent-model.sh)
}
echo "== helper guard: Haiku general-purpose on an extract route"
helper haiku 'ROUTE: extract' > "$w/haiku" || { cat "$w/haiku"; fail "the Haiku helper was denied"; }
echo "== helper guard: Fable helper with a REASON: line"
helper fable "$(printf 'ROUTE: research\nREASON: %s' "$why")" > "$w/fable" || { cat "$w/fable"; fail "the reasoned Fable helper was denied"; }

t3() {
    jq -nc --arg p "$2" '{tool_name:"mcp__t3-code__t3_thread_launch",session_id:"ev-12734",tool_use_id:"toolu_t3",tool_input:{title:"t",message:$p,modelSelection:{instanceId:"codex",model:"gpt-6.3-astra",options:[{id:"reasoningEffort",value:"xhigh"}]}}}' |
        (cd "$src" && run TMPDIR="$w" HIMMEL_ROUTE_CLASS="$1" bash scripts/hooks/guard-t3-route.sh)
}
reasoned="$(printf 'ROUTE: implement\nREASON: %s' "$why")"
echo "== T3 guard: an off-route Codex thread with a REASON: line"
t3 himmel-code "$reasoned" > "$w/t3-yes" || { cat "$w/t3-yes"; fail "the reasoned T3 launch was denied"; }
echo "== the same thread without a reason"
rc=0
t3 himmel-code 'ROUTE: implement' > "$w/t3-no" || rc=$?
{ [ "$rc" = 2 ] && grep -qF 'add a line REASON:' "$w/t3-no"; } || { cat "$w/t3-no"; fail "the unreasoned T3 launch was not refused with the fix"; }
echo "== the reasoned thread on adopter-repo"
rc=0
t3 adopter-repo "$reasoned" > "$w/t3-keep" || rc=$?
{ [ "$rc" = 2 ] && grep -qF 'a reason does not lift it' "$w/t3-keep"; } || { cat "$w/t3-keep"; fail "a reason lifted the egress block"; }

echo "EVIDENCE-CLAIM holds"
exit 0
