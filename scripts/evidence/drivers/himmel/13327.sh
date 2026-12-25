#!/usr/bin/env bash
# evidence: under Bun (https://bun.sh/docs/api/http), with a session transcript that grows before every poll, six polls of GET /api/agui/fleet on a slow census rebuild the view at most twice, and a session added afterwards still shows up within thirty seconds; with twenty sessions and nothing new, a second Fleet read takes no transcript byte again
# verify: fix
# mutate: scripts/config-ui/agui/fleet.ts::folds.set(journal, f);
# not-shown: the live station's rebuild cost and the CPU time of the service, more transcripts than the memory limit holds, the Fleet page in a browser, and macOS (https://bun.sh)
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

const { foldStats, readFleet, resetFolds } = await import(pathToFileURL(resolve("scripts/config-ui/agui/fleet.ts")).href);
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

if (problems.length) { console.log(`PROBLEMS: ${problems.join("; ")}`); process.exit(1); }
process.exit(0);
TS

out="$(bun "$w/check.ts" "$w" 2>&1)"
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || fail "$(printf '%s\n' "$out" | grep '^PROBLEMS:' | head -1 | cut -c1-200 || true) (exit $rc)"
echo "EVIDENCE-CLAIM holds"
exit 0
