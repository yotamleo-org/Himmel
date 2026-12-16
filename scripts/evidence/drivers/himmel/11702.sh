#!/usr/bin/env bash
# evidence: a launch older than the route ledger shows the agent pin beside the model the call named and the model that ran
# tools: bun
# not-shown: the live usage store and the rendered browser page; the rows are fixtures handed to the cost model
set -u

# shellcheck disable=SC2016  # the ${} are the script's own
bun -e '
const { buildRouteSection } = await import(process.cwd() + "/scripts/config-ui/cost.ts");
const day = "2026-11-24";
const rows = Array.from({ length: 25 }, (_, i) => ({
  kind: "route-call", day, session: "s", tool_use_id: "t" + i, call: "helper", agent_type: "brief-drafter", ask_source: "call", route_id: "none",
  asked_model: "opus", effective_model: "claude-opus-5-5", effective_effort: "high", drift: "none", pin_tier: "sonnet", pin_drift: "over",
}));
const ledger = [{ event: "ask", route_id: "aaaaaaaaaaaa", rule: "H1", time: "2026-11-25T00:00:00Z" }];
const l = buildRouteSection(rows, ledger, day).lines[0];
console.log(`${l.name} | baseline=${l.baseline} | launches=${l.launches} | asked=${l.asked} | effective=${l.effective} | pin drift=${l.pinDrift}`);
const ok = l.baseline && l.asked === "opus/- (pin sonnet)" && l.effective === "claude-opus-5-5/high" && l.pinDrift === 25;
console.log(ok ? "EVIDENCE-CLAIM holds" : "EVIDENCE-CLAIM fails: the pin is not shown on the baseline line");
process.exit(ok ? 0 : 1);
'
