#!/usr/bin/env bash
# evidence: A chief still open at the close is marked as such on its shift row and drawn hatched on the Morning report chart, while a chief with an end mark draws as before (run with https://bun.sh).
# verify: fix
# tools: bun
# mutate: scripts/config-ui/public/report.js::fut: r[1].includes(
# not-shown: The served page in a browser (https://developer.mozilla.org/), and the report generator's own line, which its suite covers.
set -uo pipefail

setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }
base="$(mktemp -d "$HOME/ev9361.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
cat > "$base/show.ts" <<'TS'
const root = process.argv[2];
const { chiefsOf } = await import(`${root}/scripts/config-ui/shift.ts`);
const { parseReport } = await import(`${root}/scripts/config-ui/reports.ts`);
const { renderReport } = await import(`${root}/scripts/config-ui/public/report.js`);
const at = (s: string) => Date.parse(`2026-10-27T${s}Z`);
const spans = [{ name: "RUNNING", bucket: "b", start: at("09:00"), end: null, approx: false }];
const open = chiefsOf(spans, [], at("08:00"), at("20:00"), at("23:00"), 0).chiefs[0].span.open === true;
const md = ["# Morning Report", "", "## Chiefs", "", "| Chief | Span | PRs merged | Shift |", "|---|---|---|---|",
  "| RUNNING | 09:00 to 20:00 (open at the close) | 0 | day x |", "| DONE | 10:00 to 12:00 | 0 | day x |", "",
  "## 💸 Spend per shift", "", "| Shift | Span | PRs merged |", "|---|---|---|", "| day x | 10-27 08:00 to 10-27 20:00 | 0 |", ""].join("\n");
const list = { days: ["2026-10-27"], newest: "2026-10-27", ageHours: 1, today: "2026-10-28", soFar: { day: "2026-10-28", shifts: [] } };
const html = renderReport(list, parseReport(md, "2026-10-27"), { day: null, shiftHref: "#/shift" });
const cls = (n: string) => new RegExp(`<td class="(cseg[^"]*)" colspan="\\d+" title="${n}: `).exec(html)?.[1] ?? "none";
console.log(`shift row marks the running chief: ${open}`);
console.log(`chart classes: RUNNING=[${cls("RUNNING")}] DONE=[${cls("DONE")}]`);
const ok = open && cls("RUNNING") === "cseg fut" && cls("DONE") === "cseg";
console.log(ok ? "EVIDENCE-CLAIM holds" : "EVIDENCE-CLAIM fails: a chief still open at the close is drawn as a finished one");
process.exit(ok ? 0 : 1);
TS
bun "$base/show.ts" "$PWD"
