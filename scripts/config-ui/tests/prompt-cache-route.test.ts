// Promise: GET /api/health reads prepared summary.json and history.jsonl from the cache-health state folder without scanning transcripts or spawning processes, and the Health Usage panel renders per-session rows for the last run window with its timestamp, fleet totals, the trend sparkline, and highlights invalidated sessions.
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

const SAMPLE_SUMMARY = {
  schema: 1,
  generated_at: 1767229200,
  written_at: 1767229260,
  window: { since: 1767225600, until: 1767229200 },
  skipped_files: 0,
  fleet: {
    sessions: 2,
    turns: 10,
    cache_read: 281000,
    total_tokens: 377400,
    read_ratio: 281000 / 377400,
    rewrites: { ttl: 1, compacted: 1, invalidated: 1, total: 3 },
    rewrite_tokens: { ttl: 52000, compacted: 20000, invalidated: 21500, total: 93500 },
  },
  sessions: [
    {
      session: "mixed",
      turns: 8,
      ttl_s: 300,
      cache_read: 200500,
      total_tokens: 296180,
      read_ratio: 200500 / 296180,
      rewrites: { ttl: 1, compacted: 1, invalidated: 1, total: 3 },
      rewrite_tokens: { ttl: 52000, compacted: 20000, invalidated: 21500, total: 93500 },
    },
    {
      session: "warm",
      turns: 2,
      ttl_s: 3600,
      cache_read: 80500,
      total_tokens: 81220,
      read_ratio: 80500 / 81220,
      rewrites: { ttl: 0, compacted: 0, invalidated: 0, total: 0 },
      rewrite_tokens: { ttl: 0, compacted: 0, invalidated: 0, total: 0 },
    },
  ],
};

function boot(opts: { summary?: unknown; rawSummary?: string; historyLines?: string[] } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "prompt-cache-route-"));
  const home = join(dir, "home"), root = join(dir, "root"), stateDir = join(dir, "state");
  mkdirSync(home); mkdirSync(root); mkdirSync(stateDir);
  if (opts.rawSummary !== undefined) writeFileSync(join(stateDir, "summary.json"), opts.rawSummary);
  else if (opts.summary !== undefined) writeFileSync(join(stateDir, "summary.json"), JSON.stringify(opts.summary));
  if (opts.historyLines) writeFileSync(join(stateDir, "history.jsonl"), opts.historyLines.join("\n") + "\n");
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
      CACHE_HEALTH_STATE_DIR: stateDir,
    },
  });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return s;
}

const getHealth = async (port: number) => (await fetch(`http://127.0.0.1:${port}/api/health`, { headers: { "X-Himmel-Token": TOKEN } })).json();

test("GET /api/health reads prepared summary.json and history.jsonl, and renderHealth highlights the invalidated session with window timestamp", async () => {
  const hist = [
    JSON.stringify({ ts: 1767220000, overall: 91.2, roles: { worker: 91.2 } }),
    JSON.stringify({ ts: 1767223600, overall: 84.5, roles: { worker: 84.5 } }),
  ];
  const s = boot({ summary: SAMPLE_SUMMARY, historyLines: hist });
  const j = await getHealth(s.port);
  expect(j.promptCache.state).toBe("ok");
  expect(j.promptCache.generated_at).toBe(1767229200);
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
  expect(html).toContain("<h3>Prompt cache · last run window (written 2026-01-01 01:01 UTC)</h3>");
  expect(html).toContain('<tr class="invalidated" data-session="mixed"><td>mixed</td><td>67.7%</td>');
  expect(html).toContain('<tr data-session="warm"><td>warm</td><td>99.1%</td>');
  expect(html).toContain('<span class="pill fail">1</span>');
  expect(html).toContain('<tr class="fleet" data-row="fleet"><td>Fleet total · last run window (2)</td><td>74.5%</td>');
  expect(html).toContain('aria-label="fleet prompt-cache hit rate over time"');
  expect(html).toContain("<polyline");
  expect(html).not.toContain("24h");
  expect(html).not.toContain("24 hours");
});

test("missing or unreadable summary still shows the trend, empty summary shows skipped files, and untrusted names are escaped", async () => {
  const hist = [
    JSON.stringify({ ts: 1767220000, overall: 91.2, roles: { worker: 91.2 } }),
    JSON.stringify({ ts: 1767223600, overall: 84.5, roles: { worker: 84.5 } }),
  ];
  const absentServer = boot({ historyLines: hist });
  const absent = await getHealth(absentServer.port);
  expect(absent.promptCache.state).toBe("absent");
  const absentHtml = renderHealth(null, absent, { tile: "usage" });
  expect(absentHtml).toContain("<h3>Prompt cache · last run window</h3>");
  expect(absentHtml).toContain("No data:");
  expect(absentHtml).toContain('aria-label="fleet prompt-cache hit rate over time"');

  const corruptServer = boot({ rawSummary: "{broken", historyLines: hist });
  const corrupt = await getHealth(corruptServer.port);
  expect(corrupt.promptCache.state).toBe("error");
  expect(renderHealth(null, corrupt, { tile: "usage" })).toContain('aria-label="fleet prompt-cache hit rate over time"');

  const nullRowServer = boot({ summary: { ...SAMPLE_SUMMARY, sessions: [null] }, historyLines: hist });
  const nullRow = await getHealth(nullRowServer.port);
  expect(nullRow.promptCache.state).toBe("error");
  expect(renderHealth(null, nullRow, { tile: "usage" })).toContain('aria-label="fleet prompt-cache hit rate over time"');

  const emptyServer = boot({ summary: { ...SAMPLE_SUMMARY, skipped_files: 1, fleet: { ...SAMPLE_SUMMARY.fleet, sessions: 0, turns: 0, read_ratio: null }, sessions: [] } });
  const empty = await getHealth(emptyServer.port);
  const emptyHtml = renderHealth(null, empty, { tile: "usage" });
  expect(emptyHtml).toContain("No sessions in the last run window.");
  expect(emptyHtml).toContain("1 unreadable skipped");

  const evil = `<img src=x onerror=alert(1)>`;
  const xssHtml = renderHealth(null, {
    bank: { state: "absent" },
    monitoring: { state: "absent" },
    promptCache: {
      state: "ok",
      generated_at: 1767229200,
      window: { since: 1767225600, until: 1767229200 },
      skipped_files: 0,
      fleet: SAMPLE_SUMMARY.fleet,
      sessions: [{ ...SAMPLE_SUMMARY.sessions[0], session: evil }],
      history: [],
    },
  }, { tile: "usage" });
  expect(xssHtml).not.toContain("<img");
  expect(xssHtml).toContain("&lt;img");
});

test("prepared summary with 55 sessions serves and renders all 55 rows and the fleet total", async () => {
  const sessions = Array.from({ length: 55 }, (_, i) => ({
    session: `s${String(i).padStart(2, "0")}`,
    turns: 1,
    ttl_s: 300,
    cache_read: 1000,
    total_tokens: 1110,
    read_ratio: 1000 / 1110,
    rewrites: { ttl: 0, compacted: 0, invalidated: 0, total: 0 },
    rewrite_tokens: { ttl: 0, compacted: 0, invalidated: 0, total: 0 },
  }));
  const many = {
    schema: 1,
    generated_at: 1767229200,
    window: { since: 1767225600, until: 1767229200 },
    skipped_files: 0,
    fleet: {
      sessions: 55,
      turns: 55,
      cache_read: 55000,
      total_tokens: 61050,
      read_ratio: 55000 / 61050,
      rewrites: { ttl: 0, compacted: 0, invalidated: 0, total: 0 },
      rewrite_tokens: { ttl: 0, compacted: 0, invalidated: 0, total: 0 },
    },
    sessions,
  };
  const s = boot({ summary: many });
  const j = await getHealth(s.port);
  expect(j.promptCache.state).toBe("ok");
  expect(j.promptCache.fleet.sessions).toBe(55);
  expect(j.promptCache.sessions).toHaveLength(55);
  const html = renderHealth(null, j, { tile: "usage" });
  expect(html).toContain("Fleet total · last run window (55)");
  expect([...html.matchAll(/data-session="s\d\d"/g)]).toHaveLength(55);
});
