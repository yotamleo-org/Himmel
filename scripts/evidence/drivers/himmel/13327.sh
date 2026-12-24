#!/usr/bin/env bash
# evidence: under Bun (https://bun.sh/docs/api/http), with a session transcript that grows before every poll, six polls of GET /api/agui/fleet on a slow census rebuild the view at most twice, and a session added afterwards still shows up within thirty seconds; with twenty sessions and nothing new, a second Fleet read takes no transcript byte again, the first one has at most two transcripts open at a time, and a transcript of more than five megabytes is read in pieces of at most four, of which the view keeps less than a tenth; the memory watchdog asks for that view once in twelve settled passes five seconds apart, and sets a limit that comes due only after a fresh answer, by the role in that answer
# verify: fix
# mutate: scripts/config-ui/agui/fleet.ts::if (e.type === "TOOL_CALL_RESULT") kept
# not-shown: the live station's rebuild cost, its memory after a restart and the CPU time of the service, more transcripts than the memory limit holds, the Fleet page in a browser, macOS (https://bun.sh), and real systemd scopes under the watchdog
# tools: bun
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-13327.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { appendFileSync, chmodSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const home = join(root, "home"), handovers = join(root, "handovers"), spawns = join(root, "spawns"), census = join(root, "census.json");
const sessions = join(home, ".claude", "sessions"), slug = join(home, ".claude", "projects", "p");
for (const d of [sessions, slug, handovers]) mkdirSync(d, { recursive: true });
const run = (n: number) => `1a000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
let turns = 0;
const turn = () => JSON.stringify({ type: "assistant", timestamp: new Date().toISOString(), message: { id: `m${++turns}`, role: "assistant", usage: { input_tokens: 1, output_tokens: 2 } } }) + "\n";
const setSessions = (...ns: number[]) => {
  for (const n of ns) {
    writeFileSync(join(slug, `${run(n)}.jsonl`), turn());
    writeFileSync(join(sessions, `${4100 + n}.json`), JSON.stringify({ sessionId: run(n), status: "busy" }));
  }
  writeFileSync(census, JSON.stringify({ census: "ok", sessions: ns.map((n) => ({ pid: String(4100 + n), name: `s${n}`, model: "opus", doc: "", status: "" })) }));
};
const script = join(root, "fleet.sh");
writeFileSync(script, `#!/bin/sh\necho x >> '${spawns}'\ncat '${census}'\nsleep 1\n`);
chmodSync(script, 0o755);
setSessions(1);

const { startServer } = await import(pathToFileURL(resolve("scripts/config-ui/server.ts")).href);
const token = "e".repeat(64);
const env = { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: handovers, XDG_STATE_HOME: join(root, "state"), CLAUDE_SESSIONS_PROC: join(root, "proc"), HIMMEL_FLEET_BUS_WAIT_MS: "5000",
  CONFIG_UI_IDLE_MS: "60000", NODE_ENV: "test", CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js") };
const s = startServer({ onIdle: () => {}, port: 0, token, root, fleetScript: script, fleetTtlMs: 0, fleetMaxAgeMs: 60_000, env });
const names = async (): Promise<string> => {
  const r = await fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": token } });
  return ((await r.json()) as { sessions: { name: string }[] }).sessions.map((x) => x.name).sort().join();
};
const grow = () => appendFileSync(join(slug, `${run(1)}.jsonl`), turn());
const count = () => readFileSync(spawns, "utf8").split("\n").filter(Boolean).length;

const problems: string[] = [];
for (let i = 0; i < 6; i++) {
  grow();
  if ((await names()) !== "s1") problems.push("a poll lost the running session");
}
const builds = count();
console.log(`six polls, the transcript grown before each: at most two rebuilds: ${builds <= 2 ? "yes" : "no"}`);
if (builds > 2) problems.push("the view was rebuilt on more than two of six polls");

setSessions(1, 2);
const t = performance.now();
let shown = false;
while (!shown && performance.now() - t < 30_000) {
  grow();
  shown = (await names()) === "s1,s2" && performance.now() - t < 30_000;
  if (!shown) await new Promise((r) => setTimeout(r, 250));
}
console.log(`a session added while the transcript keeps growing shows up: ${shown ? "yes" : "no"}`);
if (!shown) problems.push("a new session never showed up");
s.stop();

const { fold, foldStats, readFleet, realFs, realTail, resetFolds } = await import(pathToFileURL(resolve("scripts/config-ui/agui/fleet.ts")).href);
resetFolds();
const herd = Array.from({ length: 20 }, (_, i) => i + 10);
setSessions(...herd);
const read = async (): Promise<number> => {
  const at = foldStats.bytes;
  const f = await readFleet({ script, env, home, now: Date.now(), redact: (v: string) => v });
  if (f.sessions.length !== herd.length) problems.push(`a Fleet read listed ${f.sessions.length} of ${herd.length} sessions`);
  return foldStats.bytes - at;
};
const first = await read(), second = await read();
console.log(`twenty sessions, nothing new: transcripts read once: ${first > 0 && second === 0 ? "yes" : "no"}`);
if (first === 0) problems.push("the first Fleet read took no transcript byte");
if (second > 0) problems.push("a second Fleet read took transcript bytes again");

resetFolds();
let open = 0, most = 0, reads = 0;
const tail = async (path: string, from: number) => {
  reads++;
  most = Math.max(most, ++open);
  try { return await realTail(path, from); } finally { open--; }
};
await readFleet({ script, env, home, now: Date.now(), redact: (v: string) => v, fsx: { ...realFs, tail } });
console.log(`twenty sessions, first read: each transcript once, at most two at a time: ${reads === herd.length && most <= 2 ? "yes" : "no"}`);
if (reads !== herd.length || most > 2) problems.push("the first Fleet read did not go two transcripts at a time");

const big = join(slug, "big.jsonl"), MB = 1024 * 1024;
writeFileSync(big, Array.from({ length: 1000 }, (_, i) => JSON.stringify({ type: "assistant", timestamp: new Date(1e12 + i).toISOString(), message: { id: `b${i}`, role: "assistant", content: [{ type: "tool_use", id: `c${i}`, name: "Bash", input: { description: "a call" } }] } }) + "\n"
  + JSON.stringify({ type: "user", timestamp: new Date(1e12 + i).toISOString(), message: { role: "user", content: [{ type: "tool_result", tool_use_id: `c${i}`, content: "a result ".repeat(600) }] } }) + "\n").join(""));
let size = 0, largest = 0;
const { view } = await fold(big, async (path: string, from: number) => {
  const r = await realTail(path, from);
  size += r?.chunk.length ?? 0; largest = Math.max(largest, r?.chunk.length ?? 0);
  return r;
});
const held = JSON.stringify(view).length;
console.log(`a transcript of more than five megabytes: pieces of at most four: ${size > 5 * MB && largest <= 4 * MB ? "yes" : "no"}, the view keeps less than a tenth: ${held < size / 10 ? "yes" : "no"}`);
if (size <= 5 * MB || largest > 4 * MB) problems.push("a big transcript was not read in pieces");
if (held >= size / 10) problems.push("the view keeps the tool results");

if (problems.length) { console.log(`PROBLEMS: ${problems.join("; ")}`); process.exit(1); }
process.exit(0);
TS

cat > "$w/warden.ts" <<'TS'
import { mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const { tick } = await import(pathToFileURL(resolve("scripts/station-ops/cgroup-warden.ts")).href);
const base = join(process.argv[2], "warden"), cg = join(base, "cg");
const slice = join(cg, "app.slice", "app-t3code.slice", "app-t3code-agents.slice", "app-t3code-agents-aa.slice");
const dirs: Record<string, string> = { "app-t3code-agents-aa.slice": slice };
const put = (unit: string, file: string, value: string | number) => writeFileSync(join(dirs[unit], file), `${value}\n`);
const threads = [["chief", 101], ["builder", 102]] as const;
for (const [name, pid] of threads) {
  const unit = `t3code-claude-${name}.scope`;
  dirs[unit] = join(slice, unit);
  mkdirSync(dirs[unit], { recursive: true });
  for (const [f, v] of [["memory.current", 1e9], ["memory.swap.current", 0], ["memory.max", "max"], ["memory.low", 0], ["cgroup.procs", pid]] as const) put(unit, f, v);
}
const files: Record<string, (v: string) => [string, string]> = {
  MemoryLow: (v) => ["memory.low", v], MemoryHigh: (v) => ["memory.high", v === "infinity" ? "max" : v], MemoryMax: (v) => ["memory.max", v === "infinity" ? "max" : v],
  CPUWeight: (v) => ["cpu.weight", v], IOWeight: (v) => ["io.weight", `default ${v}`], CPUQuota: (v) => ["cpu.max", `${Number(v.slice(0, -1)) * 1000} 100000`],
};
let clock = Date.parse("2026-12-24T06:00:00Z"), asked = 0, role = "builder";
const log: string[] = [];
const o = {
  env: { HOME: base }, cgroupRoot: cg, host: { cpus: 32, mem: 46 * 1024 ** 3 }, now: () => clock, setOomAdj: () => {}, journal: () => [],
  fleet: async () => {
    asked++;
    log.push("ask");
    return { t3Tree: { nodes: threads.map(([name]) => ({ threadId: name, parent: null, role: name === "builder" ? role : name })) }, t3Threads: threads.map(([name, pid]) => ({ threadId: name, pids: [pid] })) };
  },
  systemctl: (args: string[]) => {
    const [unit, ...props] = args.slice(args.indexOf("--runtime") + 1);
    for (const p of props) { const [k, v] = p.split("="); if (files[k]) put(unit, ...files[k](v)); }
    log.push(`${unit.replace(/^t3code-claude-|\.(scope|slice)$/g, "")}: ${props.map((p) => p.split("=")[0]).join(" ")}`);
    return true;
  },
};
const pass = async () => { log.length = 0; await tick(o); clock += 5_000; return log.join(" "); };

const problems: string[] = [];
await pass();
for (let i = 1; i < 12; i++) await pass();
console.log(`calls for the view in twelve settled passes: ${asked}`);
if (asked !== 1) problems.push(`twelve settled passes asked ${asked} times`);
await pass();
const limit = "builder: MemoryHigh MemoryMax MemorySwapMax CPUWeight";
put("t3code-claude-builder.scope", "memory.max", "max");
const again = await pass();
console.log(`a lost limit of a worker: ${again}`);
if (again !== `ask ${limit}`) problems.push("a lost limit was not set again right after a fresh answer");
put("t3code-claude-builder.scope", "memory.max", "max");
role = "chief";
const promoted = await pass();
console.log(`the same, but the worker is a chief by now: ${promoted}`);
if (!promoted.startsWith("ask ") || !promoted.includes("builder: MemoryLow") || promoted.includes("MemoryMax")) problems.push("the watchdog acted on the old role");
if (problems.length) { console.log(`PROBLEMS: ${problems.join("; ")}`); process.exit(1); }
process.exit(0);
TS

for part in check warden; do
    out="$(HOME="$w" bun "$w/$part.ts" "$w" 2>&1)"
    rc=$?
    printf '%s\n' "$out"
    [ "$rc" -eq 0 ] || fail "$(printf '%s\n' "$out" | grep '^PROBLEMS:' | head -1 | cut -c1-200 || true) (exit $rc)"
done
echo "EVIDENCE-CLAIM holds"
exit 0
