#!/usr/bin/env bash
# evidence: the Morning report counts release progress past 1000 tickets from the Jira mirror, takes its spend from the Cost store, ends a closed shift's chief at the close, points the backlog at Status and says when it was written; its page shows today's live shipped count (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/handover/generate-morning-briefing.sh::&& cost_line="${cost_line:+
# tools: bun
# not-shown: the live Jira, GitHub and usage store of a station, and the page in a browser (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
repo="$PWD"
gen="$repo/scripts/handover/generate-morning-briefing.sh"
[ -f "$gen" ] || { echo "setup: no generator at this ref"; exit 2; }
for t in bun jq git; do command -v "$t" >/dev/null 2>&1 || { echo "setup: $t is not on PATH"; exit 2; }; done
w="$(mktemp -d "${TMPDIR:?}/ev-13211.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/home" "$w/conf" "$w/cache" "$w/ho" "$w/usage" "$w/mirror/ACME" "$w/repo"
: > "$w/gitconfig"
export HOME="$w/home" GIT_CONFIG_GLOBAL="$w/gitconfig" GIT_CONFIG_NOSYSTEM=1
git init -q "$w/repo" || { echo "setup: no fixture repo"; exit 2; }
git -C "$w/repo" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init || { echo "setup: no fixture commit"; exit 2; }

awk -v dir="$w/mirror/ACME" 'BEGIN { for (i = 1; i <= 1200; i++) { f = dir "/ACME-" i ".md"
    printf "---\nkey: \"ACME-%d\"\nstatus: \"%s\"\nfixVersions: [\"v1.1.3\"]\nupdated: \"2026-10-28T10:00:00Z\"\n---\n# ACME-%d: t\n", i, (i <= 1100 ? "Done" : "To Do"), i > f; close(f) } }'
printf 'v1.1.3\tfalse\t\tfalse\n' > "$w/mirror/ACME.versions.tsv"
cat > "$w/jira" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    versions*) printf 'v1.1.3\tfalse\t\tfalse\n' ;;
    *fixVersion*) awk 'BEGIN { for (i = 1; i <= 1000; i++) printf "ACME-%d\tTask\tDone\tx\n", i }' ;;
esac
STUB
chmod +x "$w/jira"
printf '{"kind":"phase-cost","day":"2026-10-28","session":"s1","parent":null,"lane":"claude","class":"chief","model":"claude-opus-5-6","phase":"chief-turns","phase_rule":"v1","calls":2,"in":1,"out":1,"cache_read":0,"cc_5m":0,"cc_1h":0,"usd":3632.1,"mark":"counted"}\n' > "$w/usage/records.jsonl"
printf '{"id":"2026-10-28T08:00+01:00","name":"day","opened":"2026-10-28T08:00+01:00","closed":"2026-10-28T20:00+01:00","why":"cut","zone":"+01:00","shipped":72,"chiefs":[{"name":"IC-chief","bucket":"b","span":{"start":"2026-10-28T09:00+01:00","end":null,"approx":false},"prs":[1]}],"buckets":[],"gap":[]}\n' > "$w/ho/shifts.jsonl"

(cd "$w/repo" && env -u TRACKER -u HIMMEL_UI_READ_MODEL -u HIMMEL_CHIEF_DOC -u HIMMEL_BUCKET_DIR HANDOVER_DIR="$w/ho" HIMMEL_CONFIG_DIR="$w/conf" HIMMELCTL_CACHE_DIR="$w/cache" \
    HIMMEL_LUNA_CONFIG_PATH="$w/none.json" HIMMEL_USAGE_STORE="$w/usage" T3CODE_HOME="$w/no-t3" HIMMEL_JIRA_MIRROR="$w/mirror/ACME" JIRA_PROJECT_KEY="ACME" \
    JIRA_CMD="$w/jira" GH_CMD=false FORGE=none MORNING_SHIFT_CMD="" MORNING_SHIFT_SPEND_CMD="" CLIP_FUNNEL_VAULT="" MORNING_REPORT_LLM=0 MORNING_TODAY=2026-10-28 \
    bash "$gen" --out "$w/ho/morning-report-2026-10-28.md" > "$w/log" 2>&1) || { cat "$w/log"; echo "setup: the generator failed"; exit 2; }
report="$w/ho/morning-report-2026-10-28.md"

bad=""
line() {
    local got
    got="$(grep -m1 -F -- "$2" "$report" | cut -c1-200)"
    echo "$1: ${got:-(no such line)}"
    case "$got" in *"$3"*) ;; *) bad="$bad $1" ;; esac
}
echo "== the report, over a mirror of 1200 tickets and a Jira query that stops at 1000"
line release-progress "Release progress:" "v1.1.3 **1100**/1200 done"
line spend "Cost at list prices" "**\$3632.10** on 2026-10-28"
line closed-span "| IC-chief |" "| 09:00 to 20:00 |"
line backlog "Backlog: on" "Backlog: on Status"
if grep -q '^> Written: 2' "$report"; then echo "written: stamped"; else echo "written: (no such line)"; bad="$bad written"; fi

echo "== the page tile for today, one shift of 72 PRs closed since the report was written"
cat > "$w/page.ts" <<EOF
const { readReport, soFar } = await import("$repo/scripts/config-ui/reports.ts");
const { renderReport } = await import("$repo/scripts/config-ui/public/report.js");
const day = "2026-10-28", list = { days: [day], newest: day, ageHours: 16, today: day, soFar: soFar("$w/ho/shifts.jsonl", day) };
const html = renderReport(list, readReport("$w/ho", day), { day, shiftHref: "#/shift" });
const at = /What shipped<\/span><span class="num">([^<]*)<\/span>/.exec(html);
console.log("shipped " + (at ? at[1] : "none") + ", age " + (/written \d\d:\d\d, \d+ (min|hours?) ago/.test(html) ? "shown" : "missing"));
EOF
page="$(bun "$w/page.ts" 2>&1)"
echo "$page"
[ "$page" = "shipped 72, age shown" ] || bad="$bad page"

echo
[ -z "$bad" ] || fail "not as claimed:$bad"
echo "EVIDENCE-CLAIM holds"
