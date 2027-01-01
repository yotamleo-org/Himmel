#!/usr/bin/env bash
# tools: bun
# verify: fix
# mutate: scripts/config-ui/cost.ts::if (from && dayOf(from) === picked) stepped++;
# evidence: the cost page shows, over the extract, edit-list and relay rules, how many Haiku asks were sent again as the same kind of job to a stronger model: one of three is 33.3% (https://www.anthropic.com/claude/haiku)
# not-shown: real calls to Haiku, replaced by ledger rows the router writes into a scratch folder (https://www.anthropic.com/claude/haiku)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-11705.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.mjs" <<'EOF'
import { spawnSync } from "node:child_process";
const [root, dir] = process.argv.slice(2);
const ledger = dir + "/route-ledger.jsonl";
const route = (...args) => spawnSync(process.execPath, [root + "/scripts/lanes/route.mjs", ...args], { encoding: "utf8", env: { PATH: process.env.PATH, HOME: dir, HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_LANE_POLICY_PATH: dir + "/no-lane-policy.json", HIMMEL_ROUTE_LEDGER: ledger } });
const verify = (line, model, ...more) => route("verify", "--helper", "--route-line", line, "--model", model, "--effort", "medium", "--session", "s1", "--tool-use-id", "s1-" + model, ...more);
verify("ROUTE: extract", "haiku", "--agent-type", "haiku-worker");
verify("ROUTE: extract +1 check:out.txt", "sonnet", "--reason", "the Haiku extract came back incomplete");
route("ask", "--kind", "edit-list", "--no-lanes", "--record", "--session", "s2", "--tool-use-id", "a1");
route("ask", "--kind", "relay", "--no-lanes", "--record", "--session", "s3", "--tool-use-id", "a2");
try {
  const { buildCostModel, buildRouteSection, readRouteLedger } = await import(root + "/scripts/config-ui/cost.ts");
  const { renderCost } = await import(root + "/scripts/config-ui/public/cost.js");
  const rows = readRouteLedger({ HIMMEL_ROUTE_LEDGER: ledger });
  const day = String(rows[0]?.time).slice(0, 10);
  const section = buildRouteSection([], rows, day);
  const rules = [...new Set(rows.filter((r) => r.event === "ask" && r.class === "leaf").map((r) => r.rule))].sort().join(", ");
  const html = renderCost({ ...buildCostModel([], day), route: section }, { open: [] });
  const shown = html.match(/\d+ of \d+ Haiku asks? sent again[^<]*/)?.[0] ?? "no rate line";
  console.log(`Haiku rules: ${rules}`);
  console.log(shown);
  const ok = rules === "H1, H2, W9" && shown === "1 of 3 Haiku asks sent again as the same kind of job to a stronger model in the same session (33.3%); a redo under another kind isn't seen";
  console.log(ok ? "EVIDENCE-CLAIM holds" : "EVIDENCE-CLAIM fails: the rate over the three rules is not shown");
  process.exit(ok ? 0 : 1);
} catch (e) {
  console.log(`EVIDENCE-CLAIM fails: ${e.name} while counting`);
  process.exit(1);
}
EOF
bun "$w/probe.mjs" "$PWD" "$w"
