// GET /api/agui/fleet load: the archived chief docs are lock-checked in a bounded pool (a queue-lock.sh process
// each; about 600 docs on the station), and concurrent polls share one run.
// The fake tree here is a stub census plus a slow queue-lock.sh that logs when each call starts and ends.
import { test, expect, afterEach } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { foldStats, readFleet } from "../agui/fleet.ts";
import { startServer } from "../server";
import secretsManifest from "../../himmelctl/lib/secrets-manifest.json";

const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

function tree(docs: number, censusSleep = "0.3", sessions: unknown[] = []) {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "agui-fleet-load-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const ui = join(dir, "ui"), handover = join(dir, "handover"), bucket = join(dir, "bucket");
  for (const d of [ui, handover, bucket]) mkdirSync(d, { recursive: true });
  const files = Array.from({ length: docs }, (_, i) => join(bucket, `LOAD${i}-console.md`));
  files.forEach((f, i) => writeFileSync(f, `# LOAD${i} console\n\n## Results\n\n- 09:00 LIVE — lock \`tok${i}\`\n`));
  const lockLog = join(dir, "lock.log"), censusLog = join(dir, "census.log");
  writeFileSync(join(ui, "fleet.sh"), `#!/bin/sh\necho run >> "${censusLog}"\nsleep ${censusSleep}\ncat <<'EOF'\n${JSON.stringify({ census: "ok", sessions, consoleDocs: files })}\nEOF\n`);
  writeFileSync(join(handover, "queue-lock.sh"), `#!/bin/sh\necho S >> "${lockLog}"\nsleep 0.2\necho E >> "${lockLog}"\necho free\n`);
  for (const f of [join(ui, "fleet.sh"), join(handover, "queue-lock.sh")]) chmodSync(f, 0o755);
  const calls = () => { try { return readFileSync(lockLog, "utf8").split("\n").filter(Boolean); } catch { return []; } };
  const runs = () => { try { return readFileSync(censusLog, "utf8").split("\n").filter(Boolean).length; } catch { return 0; } };
  const peak = () => { let n = 0, max = 0; for (const c of calls()) { n += c === "S" ? 1 : -1; max = Math.max(max, n); } return max; };
  return { dir, script: join(ui, "fleet.sh"), calls, runs, peak };
}

test("archived chief docs get their lock read in parallel, bounded, and none is dropped", async () => {
  const t = tree(24);
  const f = await readFleet({ script: t.script, env: { PATH: process.env.PATH }, home: t.dir, now: Date.now(), redact: (s) => s });
  expect(f.sessions.filter((r) => r.role === "console").length).toBe(24);
  expect(t.calls().filter((c) => c === "S").length).toBe(24);
  expect(t.peak()).toBeGreaterThan(1);
  expect(t.peak()).toBeLessThanOrEqual(16);
}, 30_000);

test("running chiefs get their lock read in parallel, although only two transcripts are read at a time", async () => {
  const t = tree(0, "0"), sessions = Array.from({ length: 12 }, (_, i) => ({ pid: String(i + 1), name: `RUN${i}-chief`, model: "opus", doc: join(t.dir, `RUN${i}-chief.md`), status: "" }));
  for (const s of sessions) writeFileSync(s.doc, "## Results\n\n- 09:00 LIVE — lock `tok`\n");
  writeFileSync(t.script, `#!/bin/sh\ncat <<'EOF'\n${JSON.stringify({ census: "ok", sessions })}\nEOF\n`);
  const f = await readFleet({ script: t.script, env: { PATH: process.env.PATH, CLAUDE_SESSIONS_PROC: join(t.dir, "proc") }, home: t.dir, now: Date.now(), redact: (s) => s });
  expect(f.sessions.length).toBe(12);
  expect(t.calls().filter((c) => c === "S").length).toBe(12);
  expect(t.peak()).toBeGreaterThan(2);
});

test("the first fleet poll overlaps the orphan list and archived lock checks", async () => {
  const t = tree(32, "0");
  const orphans = join(t.dir, "orphan-loops.sh");
  writeFileSync(orphans, `#!/bin/sh
touch "$HOME/listing"
until test -f "$HOME/checking"; do sleep 0.01; done
touch "$HOME/overlap"
`);
  writeFileSync(join(t.dir, "handover", "queue-lock.sh"), `#!/bin/sh
touch "$HOME/checking"
until test -f "$HOME/listing"; do sleep 0.01; done
echo free
`);
  chmodSync(orphans, 0o755);
  const blank = Object.fromEntries([...secretsManifest.secrets, ...secretsManifest.stationSecrets].map((s: { name: string }) => [s.name, ""]));
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, fleetScript: t.script, env: { ...blank, PATH: process.env.PATH, HIMMEL_SECRETS_KEYRING: "off", HOME: t.dir, CONFIG_UI_ORPHAN_LOOPS: orphans, CONFIG_UI_IDLE_MS: "60000" } });
  cleanups.push(() => s.stop());
  const r = await fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": TOKEN } });
  expect(r.status).toBe(200);
  const { sessions } = await r.json() as { sessions: { lock: string }[] };
  expect(sessions).toHaveLength(32);
  expect(sessions.every((row) => row.lock === "released")).toBe(true);
  expect(await Bun.file(join(t.dir, "overlap")).exists()).toBe(true);
}, 60_000);

test("requests that arrive while a fleet read is running share it: one census run", async () => {
  const t = tree(2);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, fleetScript: t.script, env: { PATH: process.env.PATH, HOME: t.dir, CONFIG_UI_IDLE_MS: "60000" } });
  cleanups.push(() => s.stop());
  const get = () => fetch(`http://127.0.0.1:${s.port}/api/agui/fleet`, { headers: { "X-Himmel-Token": TOKEN } });
  const [a, b, c] = await Promise.all([get(), get(), get()]);
  expect([a.status, b.status, c.status]).toEqual([200, 200, 200]);
  expect(t.runs()).toBe(1);
  expect((await get()).status).toBe(200);
  expect(t.runs()).toBe(1);
});

// Promise: a page that only says whether the sessions could be read and which chief runs opens no agent's log.
test("the navigation's answer names the running chief and reads no log; the fleet page's answer reads it", async () => {
  const t = tree(0, "0"), run = "0f0e0d0c-1111-4222-8333-444455556666";
  const sessions = ["HIMMEL-1-chief", "OTHER-1-chief"].map((name, i) => ({ pid: String(4242 + i), name, model: "opus", doc: join(t.dir, name + ".md"), status: "" }));
  for (const s of sessions) writeFileSync(s.doc, "## Results\n\n- 09:00 LIVE — lock `tok`\n");
  writeFileSync(t.script, "#!/bin/sh\ncat <<'EOF'\n" + JSON.stringify({ census: "ok", sessions: [...sessions, { pid: "77", name: "builder", model: "opus", doc: "", status: "" }] }) + "\nEOF\n");
  writeFileSync(join(t.dir, "handover", "queue-lock.sh"), '#!/bin/sh\ncase "$2" in *HIMMEL-1*) echo "status: FRESH" ;; *) echo free ;; esac\n');
  for (const d of ["sessions", "projects/p"]) mkdirSync(join(t.dir, ".claude", d), { recursive: true });
  writeFileSync(join(t.dir, ".claude/sessions/4242.json"), JSON.stringify({ sessionId: run }));
  writeFileSync(join(t.dir, ".claude/projects/p", run + ".jsonl"), JSON.stringify({ type: "user", uuid: "u1", timestamp: new Date().toISOString(), message: { role: "user", content: "hello" } }) + "\n");
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, fleetScript: t.script, env: { PATH: process.env.PATH, HOME: t.dir, CLAUDE_SESSIONS_PROC: join(t.dir, "proc"), CONFIG_UI_IDLE_MS: "60000" } });
  cleanups.push(() => s.stop());
  const get = async (query: string) => (await fetch("http://127.0.0.1:" + s.port + "/api/agui/fleet" + query, { headers: { "X-Himmel-Token": TOKEN } })).json();
  const before = foldStats.bytes, census = readFileSync(t.script, "utf8");
  writeFileSync(t.script, "#!/bin/sh\nexit 1\n");
  expect(await get("?part=chiefs")).toEqual({ census: "unavailable", sessions: [] });
  writeFileSync(t.script, census);
  expect(await get("?part=chiefs")).toEqual({ census: "ok", sessions: [{ name: "HIMMEL-1-chief", role: "console", live: true, lock: "held" }, { name: "OTHER-1-chief", role: "console", live: false, lock: "released" }] });
  expect(foldStats.bytes).toBe(before);
  await get("");
  expect(foldStats.bytes).toBeGreaterThan(before);
});
