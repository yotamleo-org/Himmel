#!/usr/bin/env bash
# evidence: Morning report wide tables inside .tw prevent mid-word cell and header breaks in app.css, and tool-health-tables.e2e.ts covers Morning report Spend per shift and Chiefs at 390 px and 1280 px plus Workflow Eval (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/config-ui/public/app.css::.tw th,.tw td{overflow-wrap:normal}
# tools: bun
# not-shown: live Chromium layout at 390 px, covered by scripts/config-ui/tests/e2e/tool-health-tables.e2e.ts (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/public/app.css ] || fail "no app.css at this ref"
[ -f scripts/config-ui/tests/e2e/tool-health-tables.e2e.ts ] || fail "no tool-health-tables.e2e.ts at this ref"
command -v bun >/dev/null || fail "bun is not installed"

grep -Fq '.tw th,.tw td{overflow-wrap:normal}' scripts/config-ui/public/app.css || fail "app.css missing .tw th,.tw td overflow-wrap:normal"
grep -Fq '.tw th{white-space:nowrap}' scripts/config-ui/public/app.css || fail "app.css missing .tw th white-space:nowrap"
grep -Fq '#/report' scripts/config-ui/tests/e2e/tool-health-tables.e2e.ts || fail "e2e missing #/report"
grep -Fq '#/workflow/eval' scripts/config-ui/tests/e2e/tool-health-tables.e2e.ts || fail "e2e missing #/workflow/eval"
grep -Fq 'Spend per shift' scripts/config-ui/tests/e2e/tool-health-tables.e2e.ts || fail "e2e missing Spend per shift"

w="$(mktemp -d "${TMPDIR:?}/ev-9405.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/check.mjs" <<'EOF'
const repo = process.argv[2];
const { renderReport } = await import(`${repo}/scripts/config-ui/public/report.js`);
const { parseReport } = await import(`${repo}/scripts/config-ui/reports.ts`);
const md = [
  "# Morning Report", "",
  "## Chiefs", "", "| Chief | Span | PRs merged | Shift |", "|---|---|---|---|",
  "| IH | 01:00 to 07:00 | 2 | night 2026-10-27T20:00+01:00 |", "",
  "## Spend per shift", "",
  "| Shift | Span | PRs merged | Chiefs | Claude usage | Codex tokens | Codex usage | API $ | OpenRouter $ |",
  "|---|---|---|---|---|---|---|---|---|",
  "| night 2026-10-27T20:00+01:00 | 10-27 20:00 to 10-28 08:00 | 2 | 1 | 41% (log) | 3400 tokens | not available | $2.50 | not available |", "",
].join("\n");
const list = { days: ["2026-10-28"], newest: "2026-10-28", ageHours: 2, today: "2026-10-29", soFar: { day: "2026-10-29", shifts: [] } };
const html = renderReport(list, parseReport(md, "2026-10-28"), { day: "2026-10-28", shiftHref: "#/shift" });
const wideCount = (html.match(/<div class="tw"><table class="data wide">/g) || []).length;
console.log(`wide tables in the report: ${wideCount}`);
if (wideCount < 2) process.exit(1);
EOF

out="$(bun "$w/check.mjs" "$PWD")" || fail "report table wrapper check failed: $out"
echo "$out"
echo "EVIDENCE-CLAIM holds"
