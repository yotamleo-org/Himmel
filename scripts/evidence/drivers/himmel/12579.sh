#!/usr/bin/env bash
# tools: bun
# verify: fix
# mutate: scripts/config-ui/cost.ts::if (from && dayOf(from) === picked) stepped++;
# evidence: one Haiku ask stepped up under another route id, the router's own shape, is counted as one miss (https://www.anthropic.com/claude/haiku)
# not-shown: real calls to Haiku, replaced by ledger rows the router writes into a scratch folder (https://www.anthropic.com/claude/haiku)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-12579.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.mjs" <<'EOF'
import { spawnSync } from "node:child_process";
const [root, dir] = process.argv.slice(2);
const ledger = dir + "/route-ledger.jsonl";
const ask = (id, ...more) => spawnSync(process.execPath, [root + "/scripts/lanes/route.mjs", "ask", "--kind", "edit-list", "--no-lanes", "--record",
  "--session", "s1", "--tool-use-id", id, ...more], { encoding: "utf8", env: { PATH: process.env.PATH, HOME: dir, HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_LANE_POLICY_PATH: dir + "/no-lane-policy.json", HIMMEL_ROUTE_LEDGER: ledger } });
ask("a1");
ask("a2", "--step", "+1", "--authority", "check:out.txt");
try {
  const { buildRouteSection, readRouteLedger } = await import(root + "/scripts/config-ui/cost.ts");
  const rows = readRouteLedger({ HIMMEL_ROUTE_LEDGER: ledger });
  const ids = new Set(rows.map((r) => r.route_id)).size;
  const m = buildRouteSection([], rows, String(rows[0]?.time).slice(0, 10)).haikuMiss;
  console.log(`classes: ${rows.map((r) => r.class).join(", ")} | route ids: ${ids} | Haiku asks: ${m.asks} | stepped up: ${m.stepped}`);
  const ok = ids === 2 && m.asks === 1 && m.stepped === 1;
  console.log(ok ? "EVIDENCE-CLAIM holds" : "EVIDENCE-CLAIM fails: the stepped call with its own route id is not counted");
  process.exit(ok ? 0 : 1);
} catch (e) {
  console.log(`EVIDENCE-CLAIM fails: ${e.name} while counting`);
  process.exit(1);
}
EOF
bun "$w/probe.mjs" "$PWD" "$w"
