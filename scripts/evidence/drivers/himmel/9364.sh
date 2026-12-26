#!/usr/bin/env bash
# evidence: The Morning report timeline caption says "in the tables" rather than "in the tables below" when earlier shifts or chiefs sit outside the 24 h window, because panels keep report section order and Chiefs can appear above Spend per shift (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/config-ui/public/report.js::in the tables, not on this chart
# tools: bun
# not-shown: the layout in a real browser, covered by report.e2e.ts (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/public/report.js ] || fail "no Morning report renderer at this ref"
command -v bun >/dev/null || fail "bun is not installed"

w="$(mktemp -d "${TMPDIR:?}/9364.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/check.mjs" <<'EOF'
const repo = process.argv[2];
const { renderReport } = await import(`${repo}/scripts/config-ui/public/report.js`);
const { parseReport } = await import(`${repo}/scripts/config-ui/reports.ts`);
const md = [
  "# Morning report — 2026-11-05", "",
  "## Chiefs", "",
  "| Chief | Span | PRs merged | Shift |", "|---|---|---|---|",
  "| OLD1 | 09:00 to 10:00 | 1 | night 2026-11-02T20:00+01:00 |",
  "| CUR1 | 20:02 to 20:55 | 1 | night 2026-11-03T20:00+01:00 |", "",
  "## Spend per shift", "",
  "| Shift | Span | PRs merged | Chiefs | Claude usage | Codex tokens | Codex usage | API $ | OpenRouter $ |", "|---|---|---|---|---|---|---|---|---|",
  "| night 2026-11-02T20:00+01:00 | 11-02 20:00 to 11-03 08:00 | 50 | 1 | x | x | x | x | x |",
  "| night 2026-11-03T20:00+01:00 | 11-03 20:00 to 11-04 08:00 | 25 | 1 | x | x | x | x | x |",
  "| day 2026-11-04T08:00+01:00 | 11-04 08:00 to 11-04 20:00 | 16 | 1 | x | x | x | x | x |", "",
].join("\n");
const list = { days: ["2026-11-05"], newest: "2026-11-05", ageHours: 5, today: "2026-11-06", soFar: { day: "2026-11-06", shifts: [] } };
const html = renderReport(list, parseReport(md, "2026-11-05"), { day: "2026-11-05", shiftHref: "#/shift" });
const cap = /<p class="sub rp-tlcap">([^<]*)<\/p>/.exec(html)?.[1] ?? "";
console.log(cap);
if (!cap.includes("in the tables, not on this chart.") || cap.includes("in the tables below")) process.exit(1);
EOF

out="$(bun "$w/check.mjs" "$PWD")" || fail "caption mismatch: $out"
echo "$out"
echo "EVIDENCE-CLAIM holds"
