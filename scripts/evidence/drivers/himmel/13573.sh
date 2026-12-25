#!/usr/bin/env bash
# evidence: on a day whose stored cost counts copied T3 Code sessions more than once, the Cost page says the sum can be too high and the Morning report leaves it out with the reason; the day before keeps its sum in both (https://bun.sh/docs/api/sqlite)
# verify: fix
# mutate: scripts/config-ui/cost.ts::...(copied ? { tooHigh: TOO_HIGH } : {}),
# tools: bun
# not-shown: the live usage store and T3 Code database of a station, and the page in a browser (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
repo="$PWD"
gen="$repo/scripts/handover/generate-morning-briefing.sh"
[ -f "$gen" ] || { echo "setup: no generator at this ref"; exit 2; }
for t in bun jq git; do command -v "$t" >/dev/null 2>&1 || { echo "setup: $t is not on PATH"; exit 2; }; done
w="$(mktemp -d "${TMPDIR:?}/ev-13573.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/home" "$w/conf" "$w/cache" "$w/ho" "$w/usage" "$w/t3/userdata" "$w/repo"
: > "$w/gitconfig"
export HOME="$w/home" GIT_CONFIG_GLOBAL="$w/gitconfig" GIT_CONFIG_NOSYSTEM=1
git init -q "$w/repo" || { echo "setup: no fixture repo"; exit 2; }
git -C "$w/repo" -c user.email=t -c user.name=t commit -q --allow-empty -m init || { echo "setup: no fixture commit"; exit 2; }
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
const { readCostAsync } = await import("$repo/scripts/config-ui/cost.ts");
const { renderCost } = await import("$repo/scripts/config-ui/public/cost.js");
for (const day of ["2026-12-22", "2026-12-23"]) {
  const html = renderCost(await readCostAsync({ HIMMEL_USAGE_STORE: "$w/usage", T3CODE_HOME: "$w/t3", HOME: "$w/home", PATH: process.env.PATH }, day), { open: [] });
  console.log(day + ": " + (html.includes("of this day can be too high") ? "says the sum can be too high" : html.includes("\$20.5 ") ? "shows \$20.5 and says nothing" : "says nothing"));
}
EOF
page="$(bun "$w/page.ts" 2>&1)"
echo "$page"
[ "$page" = "2026-12-22: shows \$20.5 and says nothing
2026-12-23: says the sum can be too high" ] || bad="$bad page"

echo
[ -z "$bad" ] || fail "not as claimed:$bad"
echo "EVIDENCE-CLAIM holds"
