// The config UI's read-only mode. With readOnly set at start (himmelctl ui --read-only) the server answers every
// request whose method is not GET or HEAD with 403 before any route runs. Scratch HOME and config only, never the station's.
import { test, expect, afterEach, afterAll } from "bun:test";
import { execFileSync, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import { CLIS } from "../tool-inventory";
import { usePolicyHome } from "./policy-home";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const BIN = join(import.meta.dir, "../../himmelctl/bin.js");
const TOKEN = "t".repeat(64);
const BASE = { panel: [{ slug: "codex", model: "gpt-6.1-sol", provider: "openai-codex", tier: "paid", mode: "hard", required: true }] };
let dir = "";
let stop: (() => void) | null = null;
let restoreHome: (() => void) | null = null;
afterEach(() => {
  stop?.(); stop = null;
  restoreHome?.(); restoreHome = null;
  if (dir) rmSync(dir, { recursive: true, force: true });
  dir = "";
});

const KEEP = new Set(["node", "bun"]);
const scratchBins = new Map<string, string>();
afterAll(() => { for (const b of scratchBins.values()) rmSync(b, { recursive: true, force: true }); });
function pathWithoutProbedClis(path: string | undefined): string {
  const have = scratchBins.get(path ?? "");
  if (have) return have;
  const bin = mkdtempSync(join(tmpdir(), "read-only-path-"));
  const skip = new Set(CLIS.filter((c) => !KEEP.has(c)));
  for (const d of (path ?? "").split(":").filter(Boolean)) {
    let names: string[] = [];
    try { names = readdirSync(d); } catch { continue; }
    for (const n of names) if (!skip.has(n)) { try { symlinkSync(join(d, n), join(bin, n)); } catch {} }
  }
  scratchBins.set(path ?? "", bin);
  return bin;
}

function boot(readOnly: boolean, extraEnv: Record<string, string> = {}) {
  dir = mkdtempSync(join(tmpdir(), "read-only-"));
  mkdirSync(join(dir, "home", ".himmel"), { recursive: true });
  restoreHome = usePolicyHome(join(dir, "home"));
  mkdirSync(join(dir, "station"));
  mkdirSync(join(dir, "handover"));
  writeFileSync(join(dir, "critics.json"), JSON.stringify(BASE, null, 2) + "\n");
  const s = startServer({ onIdle: () => {},
    port: 0, token: TOKEN, feedWaitMs: 500, ...(readOnly ? { readOnly: true } : {}),
    env: { PATH: pathWithoutProbedClis(process.env.PATH), HOME: join(dir, "home"), HIMMEL_POLICY_FOLLOWS_HOME: "1", CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HANDOVER_DIR: join(dir, "handover"),
      HIMMELCTL_REPO_ROOT: join(dir, "station"), HIMMEL_REPORT_CADENCE_ROOT: join(dir, "cad"), CRITICS_BASE_JSON: join(dir, "critics.json"), CRITICS_LOCAL_JSON: join(dir, "critics.local.json"),
      RUN_HOOK_CHAIN_RUN_LOG: join(dir, "hook-runs.jsonl"), RUN_HOOK_CHAIN_SKIP_LOG: join(dir, "hook-chain-skips.jsonl"), ...extraEnv },
  });
  stop = () => s.stop();
  return s.port;
}
function tree(d: string, out: Record<string, string> = {}): Record<string, string> {
  for (const n of readdirSync(d)) {
    const p = join(d, n);
    if (/\/(\.bun|Library\/Caches|\.local\/state\/gh)$/.test(p)) continue;
    const st = statSync(p);
    if (st.isDirectory()) tree(p, out); else out[p] = `${createHash("sha256").update(readFileSync(p)).digest("hex")}:${st.mtimeMs}`;
  }
  return out;
}
const post = (port: number, p: string, body: unknown = {}, method = "POST") => fetch(`http://127.0.0.1:${port}${p}`, {
  method, headers: { "X-Himmel-Token": TOKEN, "Content-Type": "application/json", Origin: `http://127.0.0.1:${port}` }, body: JSON.stringify(body),
});
const get = (port: number, p: string, method = "GET") => fetch(`http://127.0.0.1:${port}${p}`, { method, headers: { "X-Himmel-Token": TOKEN } });

const WRITE_ROUTES: [string, unknown][] = [
  ["/api/login", { user: "u", password: "p" }],
  ["/api/logout", {}],
  ["/api/preview", { action: "x", target: "y" }],
  ["/api/run", { action: "x", target: "y" }],
  ["/api/vm", { vm: {} }],
  ["/api/review-gate", { reviewers: [{ slug: "codex", mode: "hard", required: true, enabled: true, model: "gpt-6.2-test" }] }],
  ["/api/fleet-cap", { cap: 9 }],
  ["/api/config/protected", { path: "policy.limits.fleetCap", value: 2, seen: 3, password: "p" }],
  ["/api/config/key", { name: "JIRA_API_TOKEN", value: "v", password: "p" }],
  ["/api/keys/test", { name: "JIRA_API_TOKEN" }],
  ["/api/keys/connect", { password: "p", confirmed: true }],
  ["/api/setup/secret", { name: "X", value: "v" }],
  ["/api/setup/account", { user: "u", password: "p" }],
  ["/api/setup/verify", {}],
];

for (const [route, body] of WRITE_ROUTES) {
  test(`--read-only: POST ${route} is 403 and the scratch config is unchanged`, async () => {
    const port = boot(true);
    const before = tree(dir);
    const r = await post(port, route, body);
    expect(r.status).toBe(403);
    expect(await r.text()).toContain("read-only");
    expect(tree(dir)).toEqual(before);
  });
}

test("--read-only: PUT, PATCH and DELETE are 403 on a path no route knows, so a route added later is covered", async () => {
  const port = boot(true);
  for (const m of ["PUT", "PATCH", "DELETE", "POST"]) expect((await post(port, "/api/not-a-route-yet", {}, m)).status).toBe(403);
});

test("--read-only: a POST without the token or origin is 403 too, before auth", async () => {
  const port = boot(true);
  expect((await fetch(`http://127.0.0.1:${port}/api/review-gate`, { method: "POST", body: "{}" })).status).toBe(403);
});

test("the addresses of the Board do not exist: none of them reads, moves a ticket or starts a check", async () => {
  const port = boot(false), before = tree(dir);
  for (const r of ["/api/sources", "/api/roadmap", "/api/roadmap/history?key=ACME-1", "/api/board", "/roadmap.js"]) expect([r, (await get(port, r)).status]).toEqual([r, 404]);
  for (const r of ["/api/roadmap/write", "/api/board/drift-refresh"]) expect([r, (await post(port, r, {})).status]).toEqual([r, 404]);
  expect(tree(dir)).toEqual(before);
});

test("--read-only: GET and HEAD still work and GET /api/mode says readOnly", async () => {
  const port = boot(true);
  expect(await (await get(port, "/api/mode")).json()).toEqual({ readOnly: true });
  expect((await get(port, "/api/fleet-cap")).status).toBe(200);
  expect((await get(port, "/api/fleet-cap", "HEAD")).status).not.toBe(403);
});

const GET_ROUTES = ["/api/feed", "/api/projects", "/api/bank", "/api/cost", "/api/fleet-cap", "/api/health", "/api/mode",
  "/api/checks", "/api/reviewers", "/api/review-gate", "/api/rollup", "/api/setup", "/api/layers",
  "/api/tool-health", "/api/tool-inventory", "/api/vm"];

test("--read-only: a GET on every route writes nothing, file bytes and mtimes in the scratch tree are unchanged", async () => {
  const port = boot(true);
  const before = tree(dir);
  await Promise.all(GET_ROUTES.map((r) => get(port, r)));
  await new Promise((res) => setTimeout(res, 300));
  expect(tree(dir)).toEqual(before);
});

test("--read-only: a GET on every route completes when /api/feed takes longer than the 5 s default timeout", async () => {
  const markDir = mkdtempSync(join(tmpdir(), "read-only-feed-"));
  const countFile = join(markDir, "feed-count");
  try {
    const port = boot(true, { STUB_FEED_SLEEP: "5200", STUB_FEED_COUNT: countFile });
    const before = tree(dir);
    const res = await Promise.all(GET_ROUTES.map((r) => get(port, r)));
    const feedRes = res[GET_ROUTES.indexOf("/api/feed")]!;
    expect(feedRes.status).toBe(202);
    expect((await feedRes.json()).state).toBe("running");
    expect(existsSync(countFile)).toBe(true);
    expect(readFileSync(countFile, "utf8").trim()).toBe("run");
    expect(tree(dir)).toEqual(before);
  } finally {
    rmSync(markDir, { recursive: true, force: true });
  }
});

function fakeCodexBin() {
  const bin = mkdtempSync(join(tmpdir(), "read-only-bin-"));
  writeFileSync(join(bin, "codex"), '#!/bin/sh\nd="$HOME/.codex/tmp/arg0-linux/codex-arg07NUxW6"\nmkdir -p "$d" && : > "$d/.lock" && for n in apply_patch applypatch codex-linux-sandbox; do echo x > "$d/$n"; done\necho "codex-cli 0.0.0"\n', { mode: 0o755 });
  return bin;
}

test("a CLI that writes under HOME on --version shows up in the tree comparison, so the sweep below can tell it from a quiet one", () => {
  const bin = fakeCodexBin();
  try {
    dir = mkdtempSync(join(tmpdir(), "read-only-"));
    const before = tree(dir);
    spawnSync(join(bin, "codex"), ["--version"], { env: { PATH: process.env.PATH, HOME: dir } });
    expect(Object.keys(tree(dir)).length - Object.keys(before).length).toBe(4);
  } finally { rmSync(bin, { recursive: true, force: true }); }
});

test("--read-only: a GET on every route writes nothing even when a CLI on the station's PATH writes under HOME on --version", async () => {
  const bin = fakeCodexBin(), path = process.env.PATH;
  process.env.PATH = `${bin}:${path}`;
  try {
    const port = boot(true);
    const before = tree(dir);
    for (const r of ["/api/tool-health", "/api/tool-inventory"]) await get(port, r);
    expect(tree(dir)).toEqual(before);
  } finally { process.env.PATH = path; rmSync(bin, { recursive: true, force: true }); }
});

test("RED control, no flag: the same review-gate POST writes the overlay, and /api/mode says readOnly false", async () => {
  const port = boot(false);
  expect(await (await get(port, "/api/mode")).json()).toEqual({ readOnly: false });
  const r = await post(port, "/api/review-gate", WRITE_ROUTES.find(([p]) => p === "/api/review-gate")![1]);
  expect(r.status).toBe(200);
  expect(existsSync(join(dir, "critics.local.json"))).toBe(true);
});

test("the page carries a hidden read-only banner that app.js shows from GET /api/mode, disables write controls and stops posting", () => {
  const pub = join(import.meta.dir, "../public");
  expect(readFileSync(join(pub, "index.html"), "utf8")).toMatch(/<div id="read-only-banner" role="status" hidden>/);
  const app = readFileSync(join(pub, "app.js"), "utf8");
  expect(app).toContain('fetch("/api/mode"');
  expect(app).toContain('$("#read-only-banner").hidden = false');
  expect(app).toMatch(/async function post\(path, body\) \{\n  if \(readOnly\) return \{ ok: false, status: 403/);
  for (const sel of ['data-act="plan"', 'data-act="run"', 'data-act="vm-save"', 'data-act="review-gate-save"', 'data-act="setup-remove"', 'data-act="setup-verify"', "[data-vm]", "[data-fc]", "[data-rg]", "form[data-setup-form]", "form[data-account-form]", "form[data-path-form]"]) {
    expect(app.slice(app.indexOf("const WRITE_CONTROLS"), app.indexOf("function lockWrites"))).toContain(sel);
  }
});

const ctl = (...args: string[]) => {
  const home = mkdtempSync(join(tmpdir(), "read-only-ctl-"));
  try { return spawnSync("node", [BIN, ...args], { encoding: "utf8", env: { ...process.env, HOME: home } }); } finally { rmSync(home, { recursive: true, force: true }); }
};

test("himmelctl ui --service refuses --read-only: the installed unit would start the server without it", () => {
  const r = ctl("ui", "--allow-agent-session", "--service", "status", "--read-only");
  expect(r.status).toBe(2);
  expect(r.stderr).toContain("--read-only does not apply to --service");
});

test("himmelctl rejects --read-only on a command that is not ui, so ensure --yes --read-only changes nothing", () => {
  const r = ctl("ensure", "--yes", "--read-only", "--dry-run");
  expect(r.status).toBe(2);
  expect(r.stderr).toContain("--read-only is not valid with 'ensure'");
});

test("himmelctl ui help says the default mode can write and describes --read-only", () => {
  const help = execFileSync("node", [BIN, "--help"], { encoding: "utf8" });
  const ui = help.slice(help.indexOf("  ui [--port N]"), help.indexOf("  gaps "));
  expect(ui).toContain("--read-only");
  expect(ui).toContain("CAN WRITE");
  expect(ui).not.toContain("  ui [--port N]           read-only config UI");
});
