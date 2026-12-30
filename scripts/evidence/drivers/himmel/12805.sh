#!/usr/bin/env bash
# evidence: one warden pass caps the scope of a top-level builder and of a top-level judge thread, one that has no parent such as an mcp:launch thread, and still leaves the scopes of a chief, a sub-chief, a registry chief and a thread of an unknown role uncapped.
# mutate: scripts/station-ops/cgroup-warden.ts::return of(node && ["builder", "judge"].includes(node.role) ? "worker" : "unknown", threads[0]);
# tools: bun
set -u
# not-shown: real systemd scopes under https://www.freedesktop.org/software/systemd/man/latest/systemd.resource-control.html, the live fleet API, a real out-of-memory kill and a live station via himmelctl cgroup status

repo="$PWD"
[ -f "$repo/scripts/station-ops/cgroup-warden.ts" ] || { echo "setup: no warden"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
bad=""

cat >"$w/probe.ts" <<'TS'
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [repo, w] = process.argv.slice(2);
const { tick } = await import(join(repo, "scripts/station-ops/cgroup-warden.ts"));
const root = join(w, "cg");
const slice = join(root, "app.slice", "app-t3code.slice", "app-t3code-agents.slice", "app-t3code-agents-aa.slice");
const rows = [
  ["builder", "builder", 101], ["judge", "judge", 102], ["chief", "chief", 103], ["sub", "sub-chief", 104], ["registry", "builder", 105], ["maint", "maintainer", 106],
] as const;
mkdirSync(slice, { recursive: true });
writeFileSync(join(slice, "memory.low"), "0\n");
for (const [name, , pid] of rows) {
  const d = join(slice, `t3code-claude-${name}.scope`);
  mkdirSync(d, { recursive: true });
  for (const [f, v] of [["memory.current", 1e9], ["memory.swap.current", 0], ["memory.max", "max"], ["memory.low", 0], ["cgroup.procs", pid]] as const) writeFileSync(join(d, f), `${v}\n`);
}
mkdirSync(join(w, "cp"), { recursive: true });
writeFileSync(join(w, "cp", "chief-target.json"), JSON.stringify({ v: 1, chiefs: { x: { threadId: "t-registry" } }, epochs: {} }));
const capped: string[] = [];
await tick({
  env: { HOME: w, CP_STATE_DIR: join(w, "cp"), HIMMEL_CGROUP_STATE_DIR: join(w, "state") }, cgroupRoot: root, journal: () => [], setOomAdj: () => {},
  fleet: async () => ({
    t3Tree: { chief: null, nodes: rows.map(([name, role]) => ({ threadId: `t-${name}`, parent: null, role, title: `mcp:launch:${name}`, ticket: null })) },
    t3Threads: rows.map(([name, , pid]) => ({ threadId: `t-${name}`, pids: [pid] })),
  }),
  systemctl: (args: string[]) => {
    const unit = args[args.indexOf("--runtime") + 1];
    if (unit.endsWith(".scope") && args.some((a) => a.startsWith("MemoryMax="))) capped.push(unit.replace(/^t3code-claude-|\.scope$/g, ""));
    return true;
  },
});
console.log(`   capped: ${capped.sort().join(",") || "none"}`);
writeFileSync(join(w, "result"), `${capped.sort().join(",")}\n`);
TS

echo "== one warden pass over top-level builder, judge, chief, sub-chief, registry chief and maintainer scopes"
HOME="$w" bun "$w/probe.ts" "$repo" "$w" 2>&1 || bad="$bad probe-failed"
[ "$(cat "$w/result" 2>/dev/null)" = "builder,judge" ] || bad="$bad capped-set"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
