// scripts/telegram/alibaba-probe-once.test.ts
// Runner tests. Hermetic: NO live HTTP, NO real fs.
// runProbe's fetch / append / marker / log are all injected spies. Credentials
// in these tests are FAKE ("test-ak"/"test-sk"), never real secret material.
import { expect, test } from "bun:test";
import {
  MIN_PROBE_GAP_S, markerPath, shouldProbe, basicAuthHeader, buildPromQueryUrl,
  runProbe, parseDotenv, loadAlibabaEnv,
} from "./alibaba-probe-once";
import type { QuotaGaugeRecord } from "./quota-gauge";
import { afterAll, beforeAll, describe } from "bun:test";
import { writeFileSync, unlinkSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stubKeyring } from "../config-ui/tests/keyring-stub";
import "../alibaba/create-monitoring-key.test.ts";

const NOW_MS = Date.parse("2026-07-04T12:00:00Z");

const REAL_PROM = JSON.stringify({
  status: "success",
  data: {
    result: [
      { metric: { model: "qwen3-coder-plus", usage_type: "total_tokens", apikey_id: "k1" }, value: [1782800000, "500000"] },
      { metric: { model: "qwen3-coder-plus", usage_type: "input_tokens", apikey_id: "k1" }, value: [1782800000, "300000"] },
      { metric: { model: "qwen3-coder-plus", usage_type: "total_tokens", apikey_id: "k2" }, value: [1782800000, "100000"] },
      { metric: { model: "qwen-plus", usage_type: "total_tokens", apikey_id: "k1" }, value: [1782800000, "250000"] },
    ],
  },
});

const BASE_ENV: Record<string, string | undefined> = {
  ALIBABA_QUOTA_PROM_URL: "https://prom.example/api/v1/query",
  ALIBABA_QUOTA_AK: "test-ak",
  ALIBABA_QUOTA_SK: "test-sk",
};

test("MIN_PROBE_GAP_S is 60", () => {
  expect(MIN_PROBE_GAP_S).toBe(60);
});

test("markerPath: default alongside the ledger; HIMMEL_ALIBABA_PROBE_MARKER override wins", () => {
  const norm = (p: string): string => p.replace(/\\/g, "/");
  expect(norm(markerPath({ HOME: "/tmp/fake-home" }))).toBe("/tmp/fake-home/.himmel/alibaba-probe-lastrun");
  const override = markerPath({ HOME: "/tmp/fake-home", HIMMEL_ALIBABA_PROBE_MARKER: "/tmp/marker" });
  expect(override).toBe("/tmp/marker");
});

test("shouldProbe: null -> true; within gap -> false; >= gap -> true", () => {
  expect(shouldProbe(null, NOW_MS)).toBe(true);
  expect(shouldProbe(NOW_MS - 5_000, NOW_MS)).toBe(false);
  expect(shouldProbe(NOW_MS - (MIN_PROBE_GAP_S * 1000), NOW_MS)).toBe(true);
  expect(shouldProbe(NOW_MS - (MIN_PROBE_GAP_S * 1000 + 1), NOW_MS)).toBe(true);
  expect(shouldProbe(NOW_MS - 59_000, NOW_MS)).toBe(false);
});

test("basicAuthHeader: 'Basic <base64(AK:SK)>' — decodes back to the pair (FAKE creds)", () => {
  const h = basicAuthHeader("test-ak", "test-sk");
  expect(h.startsWith("Basic ")).toBe(true);
  const b64 = h.slice("Basic ".length);
  expect(Buffer.from(b64, "base64").toString()).toBe("test-ak:test-sk");
});

test("buildPromQueryUrl: appends ?query=model_usage; uses & when a query string is present", () => {
  expect(buildPromQueryUrl("https://prom.example/api/v1/query")).toBe("https://prom.example/api/v1/query?query=model_usage");
  expect(buildPromQueryUrl("https://prom.example/api/v1/query?timeout=30s")).toBe("https://prom.example/api/v1/query?timeout=30s&query=model_usage");
});

test("buildPromQueryUrl: appends /api/v1/query to a workspace BASE url (the stored ALIBABA_QUOTA_PROM_URL form; live-verified 2026-07-06)", () => {
  expect(buildPromQueryUrl("https://prom.example/workspaces/ws-123")).toBe("https://prom.example/workspaces/ws-123/api/v1/query?query=model_usage");
  expect(buildPromQueryUrl("https://prom.example/workspaces/ws-123/")).toBe("https://prom.example/workspaces/ws-123/api/v1/query?query=model_usage");
  expect(buildPromQueryUrl("https://prom.example/workspaces/ws-123?timeout=30s")).toBe("https://prom.example/workspaces/ws-123/api/v1/query?timeout=30s&query=model_usage");
});

test("parseDotenv: reads KEY=VAL; strips one surrounding quote pair; skips blanks/comments", () => {
  const tmp = `${import.meta.dir}/.alibaba-probe-fixture.env`;
  writeFileSync(tmp, [
    '# comment',
    'export ALIBABA_QUOTA_AK="real-ak"',
    "ALIBABA_QUOTA_SK='real-sk'",
    "ALIBABA_QUOTA_PROM_URL=https://prom.example/api",
    "BLANK=",
    "TEST_ANTHROPIC_API_KEY=dummy",
    "UNRELATED_API_KEY=dummy-other",
    "ALIBABA_QUOTA_GRANTS={}",
    "NOTHING_HERE",
  ].join("\n"));
  try {
    const out = parseDotenv(tmp);
    expect(out.ALIBABA_QUOTA_AK).toBe("real-ak");
    expect(out.ALIBABA_QUOTA_SK).toBe("real-sk");
    expect(out.ALIBABA_QUOTA_PROM_URL).toBe("https://prom.example/api");
    expect(out.TEST_ANTHROPIC_API_KEY).toBeUndefined();
    expect(out.UNRELATED_API_KEY).toBeUndefined();
    expect(out.ALIBABA_QUOTA_GRANTS).toBe("{}");
    expect(out.BLANK).toBeUndefined();
    expect(out.NOTHING_HERE).toBeUndefined();
  } finally { unlinkSync(tmp); }
});

test("runProbe skip-noenv: any missing var -> skip-noenv, silent, no fetch/append/marker", async () => {
  let fetched = 0, appended = 0, committed = 0, logged = 0;
  const outcome = await runProbe({
    env: { ...BASE_ENV, ALIBABA_QUOTA_SK: undefined },
    nowMs: NOW_MS, markerMs: null,
    fetchJson: async () => { fetched++; return { status: "ok", body: REAL_PROM }; },
    append: () => { appended++; },
    commitMarker: () => { committed++; },
    log: () => { logged++; },
  });
  expect(outcome).toBe("skip-noenv");
  expect([fetched, appended, committed, logged]).toEqual([0, 0, 0, 0]);
});

test("runProbe skip-fresh: within the gap -> skip-fresh, silent, no fetch/append/marker", async () => {
  let fetched = 0, appended = 0, committed = 0, logged = 0;
  const outcome = await runProbe({
    env: BASE_ENV,
    nowMs: NOW_MS, markerMs: NOW_MS - 5_000,
    fetchJson: async () => { fetched++; return { status: "ok", body: REAL_PROM }; },
    append: () => { appended++; },
    commitMarker: () => { committed++; },
    log: () => { logged++; },
  });
  expect(outcome).toBe("skip-fresh");
  expect([fetched, appended, committed, logged]).toEqual([0, 0, 0, 0]);
});

test("runProbe skip-429: HTTP 429 -> backoff; marker committed; NO append; one stderr line", async () => {
  let fetched = 0, appended = 0, committed = 0, logged = 0;
  const outcome = await runProbe({
    env: BASE_ENV, nowMs: NOW_MS, markerMs: null,
    fetchJson: async () => { fetched++; return { status: "rate_limited" }; },
    append: () => { appended++; },
    commitMarker: () => { committed++; },
    log: () => { logged++; },
  });
  expect(outcome).toBe("skip-429");
  expect([fetched, committed, logged]).toEqual([1, 1, 1]);
  expect(appended).toBe(0);
});

test("runProbe skip-error: transport error / non-2xx -> skip-error; marker committed; one stderr line", async () => {
  let appended = 0, committed = 0, logged = 0;
  let o1 = await runProbe({
    env: BASE_ENV, nowMs: NOW_MS, markerMs: null,
    fetchJson: async () => ({ status: "error", message: "HTTP 502" }),
    append: () => { appended++; },
    commitMarker: () => { committed++; },
    log: () => { logged++; },
  });
  expect(o1).toBe("skip-error");
  let o2 = await runProbe({
    env: BASE_ENV, nowMs: NOW_MS, markerMs: null,
    fetchJson: async () => { throw new Error("ENETUNREACH"); },
    append: () => { appended++; },
    commitMarker: () => { committed++; },
    log: () => { logged++; },
  });
  expect(o2).toBe("skip-error");
  expect([appended, committed, logged]).toEqual([0, 2, 2]);
});

test("runProbe appended (ok): default grants applied -> derived used_pct; marker committed; no stderr", async () => {
  const rows: QuotaGaugeRecord[] = [];
  let committed = 0, logged = 0;
  const outcome = await runProbe({
    env: BASE_ENV, nowMs: NOW_MS, markerMs: null,
    fetchJson: async () => ({ status: "ok", body: REAL_PROM }),
    append: (r) => rows.push(r),
    commitMarker: () => { committed++; },
    log: () => { logged++; },
  });
  expect(outcome).toBe("appended");
  expect(committed).toBe(1);
  expect(logged).toBe(0);
  expect(rows.length).toBe(2);
  const coder = rows.find((r) => r.tier === "qwen3-coder-plus")!;
  expect(coder.used_pct).toBe(60);
  expect(coder.source).toBe("alibaba-prometheus");
});

test("runProbe appended (ok): ALIBABA_QUOTA_GRANTS override flows through resolveGrants", async () => {
  const rows: QuotaGaugeRecord[] = [];
  const outcome = await runProbe({
    env: { ...BASE_ENV, ALIBABA_QUOTA_GRANTS: '{"qwen-plus": 500000}' },
    nowMs: NOW_MS, markerMs: null,
    fetchJson: async () => ({ status: "ok", body: REAL_PROM }),
    append: (r) => rows.push(r),
  });
  expect(outcome).toBe("appended");
  const plus = rows.find((r) => r.tier === "qwen-plus")!;
  expect(plus.used_pct).toBe(50);
  const coder = rows.find((r) => r.tier === "qwen3-coder-plus")!;
  expect(coder.used_pct).toBe(60);
});

test("runProbe appended (ok, garbled body): ONE invisible row + one stderr line", async () => {
  const rows: QuotaGaugeRecord[] = [];
  let logged = 0;
  const outcome = await runProbe({
    env: BASE_ENV, nowMs: NOW_MS, markerMs: null,
    fetchJson: async () => ({ status: "ok", body: "not json{" }),
    append: (r) => rows.push(r),
    log: () => { logged++; },
  });
  expect(outcome).toBe("appended");
  expect(rows.length).toBe(1);
  expect(rows[0].source).toBe("invisible");
  expect(rows[0].used_pct).toBeNull();
  expect(logged).toBe(1);
});

describe("loadAlibabaEnv looks in the keyring before .env", () => {
  const TOUCHED = ["PATH", "KSTUB_STORE", "KSTUB_LOCKED", "DBUS_SESSION_BUS_ADDRESS",
    "ALIBABA_QUOTA_AK", "ALIBABA_QUOTA_SK", "HIMMEL_SECRETS_KEYRING", "CREDENTIALS_DIRECTORY"];
  const saved: Record<string, string | undefined> = {};
  let dir: string;
  let stub: ReturnType<typeof stubKeyring>;

  beforeAll(() => {
    for (const k of TOUCHED) saved[k] = process.env[k];
    dir = mkdtempSync(join(tmpdir(), "abp-test-"));
    stub = stubKeyring(dir);
    Object.assign(process.env, stub.env, { KSTUB_LOCKED: "false" });
    for (const k of ["ALIBABA_QUOTA_AK", "ALIBABA_QUOTA_SK", "HIMMEL_SECRETS_KEYRING", "CREDENTIALS_DIRECTORY"]) delete process.env[k];
    for (const tool of ["secret-tool", "busctl"]) {
      const where = Bun.which(tool, { PATH: process.env.PATH }) ?? "";
      if (!where.startsWith(join(dir, "kbin"))) throw new Error(`${tool} resolves to ${where}, not the stub dir`);
    }
  });
  afterAll(() => {
    for (const k of TOUCHED) { if (saved[k] === undefined) delete process.env[k]; else process.env[k] = saved[k]; }
    rmSync(dir, { recursive: true, force: true });
  });

  test("S0-R1 a pair held only in the keyring, no .env line, is served", () => {
    stub.put("ALIBABA_QUOTA_AK", "dummy-s0-ak");
    stub.put("ALIBABA_QUOTA_SK", "dummy-s0-sk");
    const root = mkdtempSync(join(dir, "root-"));
    writeFileSync(join(root, ".env"), "ALIBABA_QUOTA_PROM_URL=https://prom.example\n");
    const env = loadAlibabaEnv(root);
    expect(env.ALIBABA_QUOTA_AK).toBe("dummy-s0-ak");
    expect(env.ALIBABA_QUOTA_SK).toBe("dummy-s0-sk");
    expect(env.ALIBABA_QUOTA_PROM_URL).toBe("https://prom.example");
  });

  test("S0-R2 a pair in both the keyring and .env resolves to the keyring value", () => {
    writeFileSync(stub.store, "");
    stub.put("ALIBABA_QUOTA_AK", "dummy-keyring-ak");
    stub.put("ALIBABA_QUOTA_SK", "dummy-keyring-sk");
    const root = mkdtempSync(join(dir, "root-"));
    writeFileSync(join(root, ".env"), "ALIBABA_QUOTA_AK=dummy-dotenv-ak\nALIBABA_QUOTA_SK=dummy-dotenv-sk\n");
    const env = loadAlibabaEnv(root);
    expect(env.ALIBABA_QUOTA_AK).toBe("dummy-keyring-ak");
  });

  test("an exported value still beats the keyring", () => {
    process.env.ALIBABA_QUOTA_AK = "dummy-exported-ak";
    try {
      const root = mkdtempSync(join(dir, "root-"));
      expect(loadAlibabaEnv(root).ALIBABA_QUOTA_AK).toBe("dummy-exported-ak");
    } finally { delete process.env.ALIBABA_QUOTA_AK; }
  });
});
