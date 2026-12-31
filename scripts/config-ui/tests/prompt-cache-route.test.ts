// Promise: GET /api/health returns the cache-probe summary and cache-health history, and the Health Usage panel renders per-session rows, fleet totals, the trend sparkline, and highlights invalidated sessions.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { renderHealth } from "../public/health.js";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "t".repeat(64);
const NOW = Date.parse("2026-01-01T01:00:00Z");
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const turn = (id: string, ts: string, input: number, cr: number, cc: number, h1 = false) => JSON.stringify({
  type: "assistant",
  timestamp: ts,
  message: {
    id,
    role: "assistant",
    content: [{ type: "text", text: "x" }],
    usage: {
      input_tokens: input,
      cache_read_input_tokens: cr,
      cache_creation_input_tokens: cc,
      cache_creation: h1 ? { ephemeral_1h_input_tokens: cc, ephemeral_5m_input_tokens: 0 } : { ephemeral_1h_input_tokens: 0, ephemeral_5m_input_tokens: cc },
    },
  },
});

const MIXED_JSONL = [
  turn("m1", "2026-01-01T00:00:00.000Z", 10, 50000, 1000),
  turn("m2", "2026-01-01T00:01:00.000Z", 10, 51000, 200),
  turn("m3", "2026-01-01T00:07:00.000Z", 10, 0, 52000),
  turn("m4", "2026-01-01T00:08:00.000Z", 10, 52000, 500),
  JSON.stringify({ type: "system", subtype: "compact_boundary", timestamp: "2026-01-01T00:08:30.000Z" }),
  turn("m5", "2026-01-01T00:09:00.000Z", 10, 2000, 20000),
  turn("m6", "2026-01-01T00:10:00.000Z", 10, 22000, 300),
  turn("m7", "2026-01-01T00:12:00.000Z", 10, 1000, 21500),
  turn("m8", "2026-01-01T00:13:00.000Z", 10, 22500, 100),
].join("\n") + "\n";

const WARM_JSONL = [
  turn("w1", "2026-01-01T00:00:00.000Z", 10, 40000, 500, true),
  turn("w2", "2026-01-01T00:10:00.000Z", 10, 40500, 200, true),
].join("\n") + "\n";

function boot(files: Record<string, string> = {}, historyLines?: string[]) {
  const dir = mkdtempSync(join(tmpdir(), "prompt-cache-route-"));
  const home = join(dir, "home"), root = join(dir, "root"), probeDir = join(dir, "sessions"), histDir = join(dir, "hist");
  mkdirSync(home); mkdirSync(root); mkdirSync(probeDir); mkdirSync(histDir);
  for (const [name, content] of Object.entries(files)) writeFileSync(join(probeDir, name), content);
  if (historyLines) writeFileSync(join(histDir, "history.jsonl"), historyLines.join("\n") + "\n");
  const s = startServer({
    onIdle: () => {},
    port: 0,
    token: TOKEN,
    now: () => NOW,
    env: {
      PATH: process.env.PATH,
      CONFIG_UI_HIMMELCTL: STUB,
      CONFIG_UI_IDLE_MS: "60000",
      HOME: home,
      HANDOVER_DIR: root,
      HIMMEL_PROMETHEUS_URL: "http://127.0.0.1:1",
      HIMMEL_FLOW_EXPORTER_PORT: "1",
      HIMMEL_CACHE_PROBE_DIR: probeDir,
      CACHE_HEALTH_STATE_DIR: histDir,
    },
  });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return s;
}

const getHealth = async (port: number) => (await fetch(`http://127.0.0.1:${port}/api/health`, { headers: { "X-Himmel-Token": TOKEN } })).json();

test("GET /api/health returns cache-probe summary and rolling history, and renderHealth highlights the invalidated session", async () => {
  const hist = [
    JSON.stringify({ ts: 1767220000, overall: 91.2, roles: { worker: 91.2 } }),
    JSON.stringify({ ts: 1767223600, overall: 84.5, roles: { worker: 84.5 } }),
  ];
  const s = boot({ "mixed.jsonl": MIXED_JSONL, "warm.jsonl": WARM_JSONL }, hist);
  const j = await getHealth(s.port);
  expect(j.promptCache.state).toBe("ok");
  expect(j.promptCache.fleet).toMatchObject({
    sessions: 2,
    turns: 10,
    cache_read: 281000,
    total_tokens: 377400,
    rewrites: { ttl: 1, compacted: 1, invalidated: 1, total: 3 },
    rewrite_tokens: { ttl: 52000, compacted: 20000, invalidated: 21500, total: 93500 },
  });
  expect(j.promptCache.sessions.map((r: { session: string }) => r.session)).toEqual(["mixed", "warm"]);
  expect(j.promptCache.history).toEqual([
    { ts: 1767220000, hit_pct: 91.2 },
    { ts: 1767223600, hit_pct: 84.5 },
  ]);

  const html = renderHealth(null, j, { tile: "usage" });
  expect(html).toContain('id="prompt-cache"');
  expect(html).toContain("<h3>Prompt cache</h3>");
  expect(html).toContain('<tr class="invalidated" data-session="mixed"><td>mixed</td><td>67.7%</td>');
  expect(html).toContain('<tr data-session="warm"><td>warm</td><td>99.1%</td>');
  expect(html).toContain('<span class="pill fail">1</span>');
  expect(html).toContain('<tr class="fleet" data-row="fleet"><td>Fleet total (2)</td><td>74.5%</td>');
  expect(html).toContain('aria-label="fleet prompt-cache hit rate over time"');
  expect(html).toContain("<polyline");
});

test("prompt cache keeps history when absent, shows skipped files when all transcripts are corrupt, and escapes untrusted names", async () => {
  const hist = [
    JSON.stringify({ ts: 1767220000, overall: 91.2, roles: { worker: 91.2 } }),
    JSON.stringify({ ts: 1767223600, overall: 84.5, roles: { worker: 84.5 } }),
  ];
  const s = boot({}, hist);
  const j = await getHealth(s.port);
  expect(j.promptCache.state).toBe("absent");
  const absentHtml = renderHealth(null, j, { tile: "usage" });
  expect(absentHtml).toContain('id="prompt-cache"');
  expect(absentHtml).toContain("No data:");
  expect(absentHtml).toContain('aria-label="fleet prompt-cache hit rate over time"');

  const badServer = boot({ "corrupt.jsonl": "{broken json\n" });
  const badHealth = await getHealth(badServer.port);
  expect(badHealth.promptCache).toMatchObject({ state: "ok", sessions: [], skipped_files: 1 });
  const badHtml = renderHealth(null, badHealth, { tile: "usage" });
  expect(badHtml).toContain("No sessions in the window.");
  expect(badHtml).toContain("1 unreadable skipped");

  const evil = `<img src=x onerror=alert(1)>`;
  const xssHtml = renderHealth(null, {
    bank: { state: "absent" },
    monitoring: { state: "absent" },
    promptCache: {
      state: "ok",
      skipped_files: 0,
      fleet: { sessions: 1, turns: 2, cache_read: 1000, total_tokens: 2000, read_ratio: 0.5, rewrites: { ttl: 0, compacted: 0, invalidated: 1, total: 1 }, rewrite_tokens: { ttl: 0, compacted: 0, invalidated: 1000, total: 1000 } },
      sessions: [{ session: evil, turns: 2, ttl_s: 300, cache_read: 1000, total_tokens: 2000, read_ratio: 0.5, rewrites: { ttl: 0, compacted: 0, invalidated: 1, total: 1 }, rewrite_tokens: { ttl: 0, compacted: 0, invalidated: 1000, total: 1000 } }],
      history: [],
    },
  }, { tile: "usage" });
  expect(xssHtml).not.toContain("<img");
  expect(xssHtml).toContain("&lt;img");
});

test("fleet total includes more than 50 qualifying sessions in the 24-hour window", async () => {
  const many: Record<string, string> = {};
  for (let i = 0; i < 55; i++) many[`s${String(i).padStart(2, "0")}.jsonl`] = turn(`t${i}`, "2026-01-01T00:05:00.000Z", 10, 1000, 100) + "\n";
  const s = boot(many);
  const j = await getHealth(s.port);
  expect(j.promptCache.state).toBe("ok");
  expect(j.promptCache.fleet.sessions).toBe(55);
  expect(j.promptCache.sessions).toHaveLength(55);
});
