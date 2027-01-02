import { test, expect, afterEach, beforeAll } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { aguiStaleWarning, rebuildAguiIfStale, startServer } from "../server";

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
beforeAll(() => rebuildAguiIfStale(() => {}), 120_000);

test("the rendered Fleet distinguishes unavailable, empty and populated T3 counts", () => {
  const r = Bun.spawnSync(["bun", "-e", `
    import { createElement } from "react";
    import { renderToStaticMarkup } from "react-dom/server";
    import { FleetPage } from "./src/Fleet";
    globalThis.location = { hash: "" };
    const render = (t3Counts) => renderToStaticMarkup(createElement(FleetPage, {
      token: "fixture", state: { fleet: { census: "ok", generatedAt: 0, sessions: [], t3Counts, t3Threads: [] }, error: null }
    }));
    console.log(JSON.stringify([
      render(null),
      render({ total: 0, byProvider: {}, byRole: {}, byProviderRole: {} }),
      render({ total: 3, byProvider: { codex: 3 }, byRole: { chief: 2, judge: 1 }, byProviderRole: { codex: { chief: 2, judge: 1 } } }),
    ]));
  `], { cwd: join(import.meta.dir, "../agui-web") });
  expect(r.exitCode, r.stderr.toString()).toBe(0);
  const [missing, empty, populated] = JSON.parse(r.stdout.toString());
  expect(missing).toContain("T3 provider and role counts unavailable.");
  expect(empty).toContain("0 live T3 threads.");
  expect(populated).toContain('aria-label="Live T3 threads by provider and role"');
  expect(populated).toContain('<th scope="row">codex</th><td>2</td><td>1</td><td>3</td>');
});

test("the Fleet header ages the rows from the server's time, and from the build time without one", () => {
  const r = Bun.spawnSync(["bun", "-e", `
    import { createElement } from "react";
    import { renderToStaticMarkup } from "react-dom/server";
    import { FleetPage } from "./src/Fleet";
    globalThis.location = { hash: "" };
    const at = Date.now(), old = at - 40_000;
    Date.now = () => at;
    const render = (state) => renderToStaticMarkup(createElement(FleetPage, { token: "fixture", state }));
    const fleet = (generatedAt) => ({ census: "ok", generatedAt, sessions: [] });
    console.log(JSON.stringify([
      render({ fleet: fleet(0), asOf: old, error: null, heard: at - 3_000 }),
      render({ fleet: fleet(0), asOf: old, error: "gone" }),
      render({ fleet: fleet(old), error: null }),
    ]));
  `], { cwd: join(import.meta.dir, "../agui-web") });
  expect(r.exitCode, r.stderr.toString()).toBe(0);
  const [served, stopped, headerless] = JSON.parse(r.stdout.toString());
  expect(served).toContain("updated 40s ago · the server answered 3s ago");
  expect(stopped).toContain("Showing the snapshot from 40s ago.");
  expect(headerless).toContain("updated 40s ago");
});

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const BIN = join(import.meta.dir, "..", "..", "himmelctl", "bin.js");
const TOKEN = "t".repeat(64);
const OLD = "0b6e1c2a-3f4d-4e5f-8a9b-0c1d2e3f4a5b";
const NEW = "9f8e7d6c-5b4a-4321-8fed-cba987654321";

let cleanup: (() => void)[] = [];
afterEach(() => { for (const f of cleanup.reverse()) f(); cleanup = []; });

function tmp(prefix: string): string {
  const d = mkdtempSync(join(tmpdir(), prefix));
  cleanup.push(() => rmSync(d, { recursive: true, force: true }));
  return d;
}
function dist(): { dir: string; outside: string } {
  const base = tmp("agui-static-");
  const dir = join(base, "dist");
  mkdirSync(join(dir, "sub"), { recursive: true });
  writeFileSync(join(dir, "index.html"), '<!doctype html><script type="module" src="./index-abc.js"></script>');
  writeFileSync(join(dir, "index-abc.js"), "console.log(1)");
  writeFileSync(join(dir, "index-abc.css"), "body{}");
  const outside = join(base, "secret.js");
  writeFileSync(outside, "SECRET");
  symlinkSync(outside, join(dir, "link.js"));
  symlinkSync(base, join(dir, "up"));
  return { dir, outside };
}
function boot(aguiDist: string) {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, aguiDist, env: { PATH: process.env.PATH, HOME: tmp("agui-home-"), CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" } });
  cleanup.push(() => s.stop());
  return `http://127.0.0.1:${s.port}`;
}

test("GET /agui/ serves dist/index.html with the security headers and no token", async () => {
  const base = boot(dist().dir);
  const r = await fetch(`${base}/agui/`);
  expect(r.status).toBe(200);
  expect(r.headers.get("content-type")).toBe("text/html; charset=utf-8");
  expect(r.headers.get("content-security-policy")).toBe("default-src 'self'");
  expect(r.headers.get("x-frame-options")).toBe("DENY");
  expect(await r.text()).toContain("./index-abc.js");
});

test("hashed assets are served with their types; /agui redirects to /agui/", async () => {
  const base = boot(dist().dir);
  const js = await fetch(`${base}/agui/index-abc.js`);
  expect(js.status).toBe(200);
  expect(js.headers.get("content-type")).toBe("application/javascript; charset=utf-8");
  expect(js.headers.get("content-security-policy")).toBe("default-src 'self'");
  expect((await fetch(`${base}/agui/index-abc.css`)).headers.get("content-type")).toBe("text/css; charset=utf-8");
  const red = await fetch(`${base}/agui`, { redirect: "manual" });
  expect(red.status).toBe(308);
  expect(red.headers.get("location")).toBe("/agui/");
});

test("traversal, a symlink out of dist, a directory and a missing file are 404", async () => {
  const base = boot(dist().dir);
  for (const p of ["..%2fsecret.js", "%2e%2e%2fsecret.js", "..%2f..%2fserver.ts", "link.js", "up/secret.js", "up%2fsecret.js", "sub", "sub/", "nope.js", "%E0%A4%A"]) {
    const r = await fetch(`${base}/agui/${p}`);
    expect([p, r.status]).toEqual([p, 404]);
    expect(await r.text()).not.toContain("SECRET");
  }
});

test("the old maintainer Workflow page is gone: its script and its data answer 404", async () => {
  const base = boot(dist().dir);
  for (const p of ["/workflow.js", "/dev-graph/graph.json", "/dev-graph/dev-graph.js"]) {
    expect([p, (await fetch(base + p)).status]).toEqual([p, 404]);
  }
});

test("the retired Shift page is gone: its script and API answer 404", async () => {
  const base = boot(dist().dir);
  expect((await fetch(`${base}/shift.js`)).status).toBe(404);
  expect((await fetch(`${base}/api/shift`, { headers: { "X-Himmel-Token": TOKEN } })).status).toBe(404);
});

test("the retired Morning report page and report settings are gone: script and APIs answer 404", async () => {
  const base = boot(dist().dir);
  expect((await fetch(`${base}/report.js`)).status).toBe(404);
  for (const p of ["/api/reports", "/api/report?day=2026-10-28", "/api/report-settings"]) {
    expect([p, (await fetch(base + p, { headers: { "X-Himmel-Token": TOKEN } })).status]).toEqual([p, 404]);
  }
});

test("a missing dist answers 404 with the build steps", async () => {
  const base = boot(join(tmp("agui-nodist-"), "dist"));
  const r = await fetch(`${base}/agui/`);
  expect(r.status).toBe(404);
  expect(r.headers.get("content-type")).toBe("text/html; charset=utf-8");
  expect(await r.text()).toContain("bun run build");
});

test("agui_missing_names_first_use: the page a failed first-use build lands on says to run himmelctl ui", async () => {
  const base = boot(join(tmp("agui-nodist-"), "dist"));
  const html = await (await fetch(`${base}/agui/`)).text();
  expect(html).toContain("himmelctl ui");
  expect(html).toMatch(/first use|first time/i);
});

test("agui_missing_read_only_prefix: a missing dist under a read-only prefix names the read-only prefix, not the build step", async () => {
  const ro = tmp("agui-ro-web-");
  mkdirSync(join(ro, "src"), { recursive: true });
  chmodSync(ro, 0o555);
  cleanup.push(() => chmodSync(ro, 0o755));
  const base = bootWeb(join(ro, "dist"), ro);
  const r = await fetch(`${base}/agui/`);
  expect(r.status).toBe(404);
  const html = await r.text();
  expect(html).toMatch(/read-only/i);
  expect(html).not.toContain("bun run build");
  expect(html).not.toContain("himmelctl ui");
});

test("the API stays token-gated", async () => {
  const base = boot(dist().dir);
  expect((await fetch(`${base}/api/agui/${OLD}`)).status).toBe(401);
});

function home(): string {
  const h = tmp("agui-ui-home-");
  const at = Date.now() / 1000;
  for (const [slug, id, age] of [["a", OLD, 600], ["b", NEW, 10]] as const) {
    mkdirSync(join(h, ".claude", "projects", slug), { recursive: true });
    const f = join(h, ".claude", "projects", slug, `${id}.jsonl`);
    writeFileSync(f, "");
    utimesSync(f, at - age, at - age);
  }
  writeFileSync(join(h, ".claude", "projects", "b", "not-a-session.jsonl"), "");
  return h;
}
function uiEnv(h: string) {
  const e: Record<string, string | undefined> = { ...process.env, HOME: h, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" };
  for (const k of Object.keys(e)) if (k === "CLAUDECODE" || k.startsWith("CLAUDE_CODE_")) delete e[k];
  return e;
}
async function oneLine(args: string[], h: string): Promise<string[]> {
  const p = Bun.spawn(["node", BIN, "ui", "--port", "0", ...args], { env: uiEnv(h), stdout: "pipe", stderr: "pipe" });
  try {
    const reader = p.stdout.getReader();
    const dec = new TextDecoder();
    let out = "";
    while (!out.includes("\n")) {
      const { value, done } = await reader.read();
      if (done) break;
      out += dec.decode(value);
    }
    const more = await Promise.race([reader.read().then(({ value }) => dec.decode(value)), sleep(300).then(() => "")]);
    return (out + more).trim().split("\n");
  } finally {
    p.kill("SIGTERM");
    await p.exited;
  }
}

test("himmelctl ui --agui with no session id prints one URL: the AG-UI fleet", async () => {
  const lines = await oneLine(["--agui"], home());
  expect(lines).toHaveLength(1);
  expect(lines[0]).toMatch(/^http:\/\/127\.0\.0\.1:\d+\/agui\/#t=[0-9a-f]{64}$/);
});

for (const [label, args, want] of [["--agui latest", ["--agui", "latest"], NEW], ["--agui <id>", ["--agui", OLD], OLD]] as const) {
  test(`himmelctl ui ${label} prints one URL: the AG-UI run of ${want === NEW ? "the newest" : "that"} session`, async () => {
    const lines = await oneLine([...args], home());
    expect(lines).toHaveLength(1);
    expect(lines[0]).toMatch(new RegExp(`^http://127\\.0\\.0\\.1:\\d+/agui/#t=[0-9a-f]{64}&run=${want}$`));
  });
}

test("himmelctl ui --agui latest with no transcript fails with rc 1", async () => {
  const p = Bun.spawn(["node", BIN, "ui", "--port", "0", "--agui", "latest"], { env: uiEnv(tmp("agui-empty-")), stdout: "pipe", stderr: "pipe" });
  const err = await new Response(p.stderr).text();
  expect(await p.exited).toBe(1);
  expect(err).toMatch(/no session transcript/);
});

test("--agui is refused on a verb other than ui", async () => {
  const p = Bun.spawn(["node", BIN, "report", "--json", "--agui"], { stdout: "ignore", stderr: "pipe" });
  expect(await p.exited).toBe(2);
});

function web(distAge: number, srcAge: number): { dir: string; web: string } {
  const { dir } = dist();
  const w = join(dir, "..", "web");
  mkdirSync(join(w, "src", "deep"), { recursive: true });
  writeFileSync(join(w, "index.html"), "<!doctype html>");
  writeFileSync(join(w, "src", "deep", "App.tsx"), "export {}");
  const at = Date.now() / 1000;
  utimesSync(join(dir, "index.html"), at - distAge, at - distAge);
  utimesSync(join(w, "index.html"), at - 9999, at - 9999);
  utimesSync(join(w, "src", "deep", "App.tsx"), at - srcAge, at - srcAge);
  return { dir, web: w };
}
function bootWeb(aguiDist: string, aguiWeb: string) {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, aguiDist, aguiWeb, env: { PATH: process.env.PATH, HOME: tmp("agui-home-"), CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" } });
  cleanup.push(() => s.stop());
  return `http://127.0.0.1:${s.port}`;
}

test("a dist older than agui-web/src is served with a stale-build banner and named on stderr", async () => {
  const { dir, web: w } = web(3600, 60);
  const html = await (await fetch(`${bootWeb(dir, w)}/agui/`)).text();
  expect(html).toContain('id="agui-stale"');
  expect(html).toContain("bun run build");
  expect(html).toContain("./index-abc.js");
  expect(html.startsWith("<!doctype html>")).toBe(true);
  expect(aguiStaleWarning(dir, w)).toMatch(/^himmelctl: ui: the AG-UI page is an old build .*bun run build/);
});

test("a dist newer than its source has no banner and no warning; assets never get one", async () => {
  const { dir, web: w } = web(60, 3600);
  const base = bootWeb(dir, w);
  expect(await (await fetch(`${base}/agui/`)).text()).not.toContain("agui-stale");
  expect(aguiStaleWarning(dir, w)).toBeNull();
  const old = web(3600, 60);
  expect(await (await fetch(`${bootWeb(old.dir, old.web)}/agui/index-abc.js`)).text()).toBe("console.log(1)");
});

test("a dist older than public/nav.js, public/theme.css or public/status-notes.js is stale", () => {
  for (const f of ["nav.js", "theme.css", "status-notes.js"]) {
    const { dir, web: w } = web(3600, 7200);
    expect(aguiStaleWarning(dir, w)).toBeNull();
    mkdirSync(join(w, "..", "public"), { recursive: true });
    writeFileSync(join(w, "..", "public", f), "");
    expect(aguiStaleWarning(dir, w)).toMatch(/^himmelctl: ui: the AG-UI page is an old build .*bun run build/);
  }
});

function manifest(dir: string, files: string[], age: number) {
  writeFileSync(join(dir, ".agui-sources"), JSON.stringify(files));
  const at = Date.now() / 1000;
  utimesSync(join(dir, "index.html"), at - age, at - age);
}

test("a source file deleted after the build marks the page stale", async () => {
  const { dir, web: w } = web(60, 3600);
  manifest(dir, [join("deep", "App.tsx"), join("deep", "Gone.tsx")], 60);
  expect(aguiStaleWarning(dir, w)).toMatch(/^himmelctl: ui: the AG-UI page is an old build .*bun run build/);
  expect(await (await fetch(`${bootWeb(dir, w)}/agui/`)).text()).toContain('id="agui-stale"');
});

test("a directory touched by a temp file but with every built source present is not stale", () => {
  const { dir, web: w } = web(60, 3600);
  manifest(dir, [join("deep", "App.tsx")], 60);
  writeFileSync(join(w, "src", "deep", ".App.tsx.swp"), "");
  rmSync(join(w, "src", "deep", ".App.tsx.swp"));
  expect(aguiStaleWarning(dir, w)).toBeNull();
  rmSync(join(dir, ".agui-sources"));
  expect(aguiStaleWarning(dir, w)).toBeNull();
  writeFileSync(join(dir, ".agui-sources"), "not json");
  expect(aguiStaleWarning(dir, w)).toBeNull();
});

test("the whole src directory deleted after the build marks the page stale", async () => {
  const { dir, web: w } = web(60, 3600);
  manifest(dir, [join("deep", "App.tsx")], 60);
  expect(aguiStaleWarning(dir, w)).toBeNull();
  rmSync(join(w, "src"), { recursive: true });
  expect(aguiStaleWarning(dir, w)).toMatch(/^himmelctl: ui: the AG-UI page is an old build .*bun run build/);
  expect(await (await fetch(`${bootWeb(dir, w)}/agui/`)).text()).toContain('id="agui-stale"');
});
