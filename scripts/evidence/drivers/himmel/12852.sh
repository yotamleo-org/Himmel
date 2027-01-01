#!/usr/bin/env bash
# evidence: the cgroup warden caps every app-t3code-agents-*.slice and himmel-batch.slice (CPUWeight, IOWeight, MemoryHigh, MemoryMax) scaled to the host's memory, takes an older processor quota away, puts app-t3code.slice in the idle class, applies them once without touching any scope, and does not repeat them on the next pass.
# not-shown: a real systemd user manager applying the properties, live desktop responsiveness under a 40-session swarm (bun runs the warden: https://bun.sh/docs/cli/run)
# mutate: scripts/station-ops/cgroup-warden.ts::capSlice(o, h.name, h.dir, sliceCaps("agents", host));
# tools: bun
set -u

repo="$PWD"
[ -f "$repo/scripts/station-ops/cgroup-warden.ts" ] || { echo "setup: no warden"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
. "$repo/scripts/lib/prim.sh"
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT

cat >"$w/run.ts" <<EOF
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tick } from "$repo/scripts/station-ops/cgroup-warden";

const G = 1024 ** 3;
const root = join("$w", "cg");
const agents = join(root, "app.slice", "app-t3code.slice", "app-t3code-agents.slice");
const slices: Record<string, string> = {
  "app-t3code.slice": join(root, "app.slice", "app-t3code.slice"),
  "app-t3code-agents-aa.slice": join(agents, "app-t3code-agents-aa.slice"),
  "himmel-batch.slice": join(root, "himmel.slice", "himmel-batch.slice"),
};
for (const d of Object.values(slices)) mkdirSync(d, { recursive: true });
mkdirSync(join(slices["app-t3code-agents-aa.slice"], "t3code-claude-b1.scope"), { recursive: true });
writeFileSync(join(slices["app-t3code-agents-aa.slice"], "t3code-claude-b1.scope", "cgroup.procs"), "1301\n");
const fleet = JSON.parse(readFileSync("$repo/scripts/config-ui/tests/fixtures/agui/cgroup-warden-fleet.json", "utf8"));
const calls: string[][] = [];
const o = {
  env: { HOME: "$w" },
  cgroupRoot: root,
  host: { mem: 46 * G },
  fleet: async () => fleet,
  systemctl: (args: string[]) => {
    calls.push(args);
    const [unit, ...props] = args.slice(args.indexOf("--runtime") + 1);
    for (const p of props) {
      const [k, v] = p.split("=");
      if (!slices[unit]) continue;
      if (k === "MemoryLow") writeFileSync(join(slices[unit], "memory.low"), v + "\n");
      if (k === "MemoryMax") writeFileSync(join(slices[unit], "memory.max"), v + "\n");
      if (k === "MemoryHigh") writeFileSync(join(slices[unit], "memory.high"), v + "\n");
      if (k === "CPUWeight") writeFileSync(join(slices[unit], "cpu.weight"), (v === "idle" ? 0 : v) + "\n");
      if (v === "idle") writeFileSync(join(slices[unit], "cpu.idle"), "1\n");
      if (k === "IOWeight") writeFileSync(join(slices[unit], "io.weight"), "default " + v + "\n");
      if (k === "CPUQuota") writeFileSync(join(slices[unit], "cpu.max"), (v ? Number(v.slice(0, -1)) * 1000 : "max") + " 100000\n");
    }
    return true;
  },
  setOomAdj: () => {},
  journal: () => [],
};
const propsOf = (unit: string) => Object.fromEntries(calls.filter((c) => c.includes(unit)).flatMap((c) => c.slice(c.indexOf(unit) + 1).map((p) => p.split("="))));
await tick(o);
const n = calls.length;
await tick(o);
const a = propsOf("app-t3code-agents-aa.slice");
const b = propsOf("himmel-batch.slice");
const scope = propsOf("t3code-claude-b1.scope");
console.log("agents slice:", JSON.stringify(a));
console.log("batch slice:", JSON.stringify(b));
const bad: string[] = [];
if (a.CPUQuota !== "" || a.CPUWeight !== "15" || a.IOWeight !== "20" || a.MemoryHigh !== String(Math.floor((46 * G * 0.55) / 1048576) * 1048576) || a.MemoryMax !== String(Math.floor((46 * G * 0.7) / 1048576) * 1048576)) bad.push("agents-slice");
if (b.CPUQuota !== "" || b.CPUWeight !== "10" || b.IOWeight !== "15" || b.MemoryHigh !== String(Math.floor((46 * G * 0.26) / 1048576) * 1048576) || b.MemoryMax !== String(Math.floor((46 * G * 0.35) / 1048576) * 1048576)) bad.push("batch-slice");
if (propsOf("app-t3code.slice").CPUWeight !== "idle") bad.push("agents-not-idle");
if ("CPUQuota" in scope) bad.push("scope-quota");
if (calls.length !== n) bad.push("not-idempotent");
console.log(bad.length ? "bad: " + bad.join(" ") : "ok");
process.exit(bad.length ? 1 : 0);
EOF

echo "== two warden passes over an agents slice and the batch slice on a 46 GiB host"
bun "$w/run.ts"
rc=$?
if [ "$rc" = 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: exit $rc"
exit 1
