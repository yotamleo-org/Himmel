// Hermeticity of the config-ui e2e server harness: boot() stubs gh on PATH so GET /api/setup never shells out to the
// host's gh, while keeping tracker=github and tool-inventory's gh --version working, and the Configure scope e2e waits
// for the async panel reads to finish before toggling <details> summaries.
import { test, expect, afterEach } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { boot, type Harness } from "./e2e/fixtures";
// @ts-ignore plain browser ES module, no types
import { apiRolesDraft, renderConfigure } from "../public/setup.js";
// @ts-ignore plain browser ES module, no types
import { reviewGateDraft } from "../public/render.js";

const cleanups: (() => Promise<void> | void)[] = [];
afterEach(async () => { while (cleanups.length) await cleanups.pop()!(); });

const parseLaunch = (url: string) => {
  const m = /^(http:\/\/127\.0\.0\.1:\d+)\/#t=([0-9a-f]{64})$/.exec(url);
  if (!m) throw new Error(`unexpected launch URL: ${url}`);
  return { base: m[1], token: m[2] };
};

test("boot() stubs gh on PATH so GET /api/setup never invokes an ambient gh binary", async () => {
  const dir = mkdtempSync(join(tmpdir(), "e2e-gh-spy-"));
  const spyBin = join(dir, "bin"), spyLog = join(dir, "gh.log");
  mkdirSync(spyBin, { recursive: true });
  writeFileSync(join(spyBin, "gh"), `#!/bin/sh\nprintf '%s\\n' "$*" >> "${spyLog}"\necho 3\n`);
  chmodSync(join(spyBin, "gh"), 0o755);
  const keptPath = process.env.PATH;
  process.env.PATH = `${spyBin}:${keptPath ?? ""}`;
  let h: Harness | undefined;
  cleanups.push(async () => {
    process.env.PATH = keptPath;
    await h?.stop();
    rmSync(dir, { recursive: true, force: true });
  });

  h = await boot({}, { tracker: "jira" });
  const { base, token } = parseLaunch(h.url);
  const headers = { "X-Himmel-Token": token };
  const setup = await (await fetch(`${base}/api/setup`, { headers })).json() as any;
  expect(existsSync(spyLog) ? readFileSync(spyLog, "utf8") : "").toBe("");
  expect(setup.coderabbit.installed).toBe("unknown");
});

test("boot() keeps tracker=github issues and tool-inventory gh --version working under the stub", async () => {
  const h = await boot({}, { tracker: "github" });
  cleanups.push(() => h.stop());
  const { base, token } = parseLaunch(h.url);
  const headers = { "X-Himmel-Token": token };
  const [sources, roadmap, inv] = await Promise.all([
    fetch(`${base}/api/sources`, { headers }).then((r) => r.json()) as Promise<any>,
    fetch(`${base}/api/roadmap`, { headers }).then((r) => r.json()) as Promise<any>,
    fetch(`${base}/api/tool-inventory`, { headers }).then((r) => r.json()) as Promise<any>,
  ]);
  expect(sources.sources).toContain("github");
  expect(roadmap.tickets.map((t: any) => t.id)).toContain("#21");
  expect(inv.clis.find((c: any) => c.name === "gh")?.state).toBe("ok");
});

test("Configure scope reads settle to zero loading placeholders, and settings.e2e.ts waits before clicking summaries", async () => {
  const h = await boot({}, { tracker: "jira" });
  cleanups.push(() => h.stop());
  const { base, token } = parseLaunch(h.url);
  const headers = { "X-Himmel-Token": token };
  const get = (p: string) => fetch(`${base}${p}`, { headers }).then((r) => r.json()) as Promise<any>;
  const [feed, setup, vm, rg, ar, gc, fc, rs, mode] = await Promise.all([
    get("/api/feed"), get("/api/setup"), get("/api/vm"), get("/api/review-gate"),
    get("/api/api-roles"), get("/api/graph-choices"), get("/api/fleet-cap"), get("/api/report-settings"),
    fetch(`${base}/api/mode`, { headers }),
  ]);
  expect(mode.headers.get("x-himmel-session")).toBe("0");
  const state = {
    plans: {},
    vm: { data: vm, error: null },
    reviewGate: { data: rg, error: null, draft: reviewGateDraft(rg) },
    apiRoles: { data: ar, error: null, draft: apiRolesDraft(ar) },
    graph: { data: gc, error: null },
    fleetCap: { data: fc, error: null, draft: String(fc.cap) },
    reports: { data: rs, error: null },
  };
  const html: string = renderConfigure(feed, { tile: "scope", setup, state, msgs: {}, verify: null });
  const text = html.replace(/<[^>]*>/g, " ");
  expect(text).not.toContain("loading");
  expect(html.split('<details class="cat"').length - 1).toBe(6);
  expect(html).toMatch(/data-tile="review"[\s\S]*?<span class="tval">[^<]+<\/span>/);
  const secretsTval = /data-tile="secrets"[\s\S]*?<span class="tval">([^<]*)<\/span>/.exec(html)?.[1] ?? "";
  expect(secretsTval.split(" · ").length).toBeGreaterThanOrEqual(3);

  const spec = readFileSync(join(import.meta.dir, "e2e/settings.e2e.ts"), "utf8");
  const foldBlock = /test\("J3\. the Project scope categories fold[\s\S]*?\n\}\);/.exec(spec)?.[0] ?? "";
  const firstSummaryClick = foldBlock.indexOf('.locator("> summary").click()');
  const settleWait = foldBlock.indexOf('includes("loading")');
  expect(settleWait).toBeGreaterThan(0);
  expect(settleWait).toBeLessThan(firstSummaryClick);
});
