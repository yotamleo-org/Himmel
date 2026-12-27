#!/usr/bin/env bash
# evidence: usage-compute.sh counts the calls of a thread that was continued in a second session file once: 4 calls at their price and 4 turns, and the new call has the phase of the last copied tool call; for days stored before that, the Cost page and the Morning report still say that the sum can be too high (https://bun.sh/docs/api/sqlite)
# verify: fix
# mutate: scripts/usage/phase-call-state.mjs::if (isCopied(r)) { leaveOut(message); continue; }
# tools: bun
# not-shown: the rows a store already holds, which scripts/usage/correct-copies.mjs corrects and its own suite covers; live session files, the live usage store, the page in a browser, and macOS (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
repo="$PWD"
[ -f "$repo/scripts/handover/generate-morning-briefing.sh" ] || { echo "setup: no generator at this ref"; exit 2; }
for t in bun jq git; do command -v "$t" >/dev/null 2>&1 || { echo "setup: $t is not on PATH"; exit 2; }; done
w="$(mktemp -d "${TMPDIR:?}/ev-13573.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/home" "$w/conf" "$w/cache" "$w/ho" "$w/usage" "$w/t3/userdata" "$w/repo"
: > "$w/gitconfig"
export HOME="$w/home" GIT_CONFIG_GLOBAL="$w/gitconfig" GIT_CONFIG_NOSYSTEM=1
git init -q "$w/repo" || { echo "setup: no fixture repo"; exit 2; }
git -C "$w/repo" -c user.email=t -c user.name=t commit -q --allow-empty -m init || { echo "setup: no fixture commit"; exit 2; }
mkdir -p "$w/tree" || { echo "setup: no scratch tree"; exit 2; }
tar --exclude=node_modules -cf - scripts | tar -xf - -C "$w/tree" || { echo "setup: no copy of the sources"; exit 2; }
printf '%s\n' 'export const uiReadsTelemetry = () => false;' \
    'export const readPhaseCostTelemetry = () => { throw new Error("the telemetry read model is not part of this check"); };' > "$w/tree/scripts/telemetry/read.mjs"
gen="$w/tree/scripts/handover/generate-morning-briefing.sh"
cat > "$w/t3/make.js" <<'JS'
const { Database } = require("bun:sqlite");
const db = new Database(process.argv.at(-1));
for (const t of ["provider_turns (thread_id, provider_thread_id, run_attempt_id, completed_at, payload_json)", "threads (thread_id, title)", "provider_threads (provider_thread_id, provider_session_id, payload_json)",
  "provider_sessions (provider_session_id, model)", "run_attempts (attempt_id, run_id)", "runs (run_id, payload_json)"]) db.run(`CREATE TABLE orchestration_v2_projection_${t}`);
db.run("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?,?,?,?,?)", ["t", "p", null, "2026-12-23T10:00:00Z", JSON.stringify({ nativeTurnRef: { driver: "claudeAgent" } })]);
JS
bun "$w/t3/make.js" "$w/t3/userdata/statev2.sqlite" || { echo "setup: no fixture T3 database"; exit 2; }
for d in "2026-12-22 20.5" "2026-12-23 9000"; do
    printf '{"kind":"phase-cost","day":"%s","session":"s1","parent":null,"lane":"claude","class":"worker","model":"claude-opus-5-6","phase":"build","phase_rule":"v1","calls":2,"in":1,"out":1,"cache_read":0,"cc_5m":0,"cc_1h":0,"usd":%s,"mark":"counted"}\n' "${d% *}" "${d#* }"
done > "$w/usage/records.jsonl"

(cd "$w/repo" && env -u TRACKER -u HIMMEL_UI_READ_MODEL -u HIMMEL_CHIEF_DOC -u HIMMEL_BUCKET_DIR HANDOVER_DIR="$w/ho" HIMMEL_CONFIG_DIR="$w/conf" HIMMELCTL_CACHE_DIR="$w/cache" \
    HIMMEL_USAGE_STORE="$w/usage" T3CODE_HOME="$w/t3" JIRA_CMD=false GH_CMD=false FORGE=none MORNING_SHIFT_CMD="" MORNING_SHIFT_SPEND_CMD="" CLIP_FUNNEL_VAULT="" MORNING_REPORT_LLM=0 \
    MORNING_TODAY=2026-12-23 bash "$gen" --out "$w/ho/report.md" > "$w/log" 2>&1) || { cat "$w/log"; echo "setup: the generator failed"; exit 2; }

bad=""
echo "== the Morning report of 23 December"
got="$(grep -m1 -F "Cost at list prices" "$w/ho/report.md")"
echo "${got:-(no cost line)}"
case "$got" in *"**\$20.50** on 2026-12-22"*"left out for 2026-12-23, because copied T3 Code sessions"*) ;; *) bad="$bad report" ;; esac

echo "== the Cost page"
cat > "$w/page.ts" <<EOF
const { readCostAsync } = await import("$w/tree/scripts/config-ui/cost.ts");
const { renderCost } = await import("$w/tree/scripts/config-ui/public/cost.js");
for (const day of ["2026-12-22", "2026-12-23"]) {
  const html = renderCost(await readCostAsync({ HIMMEL_USAGE_STORE: "$w/usage", T3CODE_HOME: "$w/t3", HOME: "$w/home", PATH: process.env.PATH }, day), { open: [] });
  console.log(day + ": " + (html.includes("of this day can be too high") ? "says the sum can be too high" : html.includes("\$20.5 ") ? "shows \$20.5 and says nothing" : "says nothing"));
}
EOF
page="$(bun "$w/page.ts" 2>&1)"
echo "$page"
[ "$page" = "2026-12-22: shows \$20.5 and says nothing
2026-12-23: says the sum can be too high" ] || bad="$bad page"


echo "== the usage records: 4 calls were made, 3 of them stand in both session files"
p="$w/projects/slug"
mkdir -p "$p"
: > "$w/ledger.jsonl"
title() { printf '{"type":"custom-title","customTitle":"EVA-1-N%s-x"}\n' "$1"; }
call() {
    printf '{"type":"assistant","timestamp":"2026-11-04T10:00:0%s.000Z","requestId":"req_%s","message":{"id":"msg_%s","model":"claude-opus-5-5","content":[%s],"usage":{"input_tokens":1000000,"output_tokens":0}}%s}\n' "$1" "$1" "$1" "$2" "$3"
}
thread() {
    call 1 '{"type":"text","text":"x"}' "$1"
    call 2 '{"type":"text","text":"x"}' "$1"
    call 3 '{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"git commit -m x"}}' "$1"
}
collect() {
    TZ=UTC bash scripts/usage/usage-compute.sh --projects "$w/projects" --ledger "$w/ledger.jsonl" --store "$w/store" > "$w/log" 2>&1 || { tail -n 3 "$w/log"; echo "setup: usage-compute.sh did not finish"; exit 2; }
}
{ title 1; thread ''; } > "$p/original.jsonl"
collect
{ title 2; thread ',"forkedFrom":{"sessionId":"original","messageUuid":"x"}'; call 4 '{"type":"text","text":"x"}' ''; } > "$p/continued.jsonl"
collect
rows="$(bash scripts/usage/usage-read.sh --store "$w/store" --phase-cost | jq -c 'select(.calls != 0)')"
got="$(jq -rs '(map(select(.session == "original").usd) | add) as $three
    | "\(map(.calls) | add) calls, priced as \((map(.usd) | add) / $three * 3 | round); continued file: \([.[] | select(.session == "continued") | "\(.phase) \(.calls)"] | join(", "))"' <<< "$rows")
$(bash scripts/usage/usage-read.sh --store "$w/store" --ticket EVA-1 | jq '.totals.leg.turns') turns in the ticket record"
echo "$got"
[ "$got" = "4 calls, priced as 4; continued file: ship 1
4 turns in the ticket record" ] || bad="$bad records"

echo
[ -z "$bad" ] || fail "not as claimed:$bad"
echo "EVIDENCE-CLAIM holds"
