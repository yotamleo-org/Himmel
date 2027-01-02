// Promise: a step that runs without its preview, with words from the browser, or twice at once goes red here.
import { test, expect, afterEach } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startServer } from "../server";
import type { Step } from "../steps";
// @ts-ignore plain browser ES module, no types
import { previewStep, runStep } from "../public/settings.js";

const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const CTL = `const a = process.argv.slice(2);
require("node:fs").appendFileSync(process.env.STEP_ARGV, a.join(" ") + "\\n");
if (a.includes("--dry-run")) console.log(JSON.stringify({ adds: [a[2]] }));
else { console.log("making the folder"); setTimeout(() => { if (a[2] === "/full") { console.log(JSON.stringify({ error: "The disk is full." })); process.exit(1); } console.log(JSON.stringify({ connected: a[2] })); }, 300); }
`;
const STEPS: Step[] = [{ id: "vault.connect", argv: (a) => (typeof a.vault === "string" && a.vault.startsWith("/") ? ["vault", "connect", a.vault] : { error: "choose a folder" }) }];

function boot(opts: Record<string, unknown> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "steps-")), argv = join(dir, "argv");
  for (const d of ["home", "project"]) mkdirSync(join(dir, d));
  writeFileSync(join(dir, "ctl.js"), CTL);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root: dir, projectRoot: join(dir, "project"), steps: STEPS, ...opts,
    env: { PATH: process.env.PATH, CONFIG_UI_IDLE_MS: "60000", HOME: join(dir, "home"), CONFIG_UI_HIMMELCTL: join(dir, "ctl.js"), STEP_ARGV: argv, HIMMEL_SECRETS_KEYRING: "off" } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  const base = `http://127.0.0.1:${s.port}`;
  const ask = async (path: string, init: RequestInit = {}) => {
    const r = await fetch(base + path, { ...init, headers: { "x-himmel-token": TOKEN, "content-type": "application/json", origin: base } });
    return { ok: r.ok, status: r.status, j: (await r.json().catch(() => ({}))) as Record<string, any> };
  };
  const post = (path: string, body: unknown) => ask(path, { method: "POST", body: JSON.stringify(body) });
  return { post, get: (path: string) => ask(path), ran: () => (existsSync(argv) ? readFileSync(argv, "utf8").trim().split("\n") : []) };
}

test("a step is shown first, runs once after the click, and its result comes back", async () => {
  const h = boot();
  const p = await previewStep(h.post, undefined, "vault.connect", { vault: "/notes" });
  expect(p.plan).toEqual({ adds: ["/notes"] });
  expect(h.ran()).toEqual(["vault connect /notes --dry-run --json"]);
  const seen: string[] = [];
  const r = await runStep(h.post, h.get, undefined, p.previewId, (lines: string[]) => seen.push(...lines), 50);
  expect(r).toEqual({ ok: true, result: { connected: "/notes" }, error: null });
  expect(seen).toContain("making the folder");
  expect(h.ran().at(-1)).toBe("vault connect /notes --json");
  expect((await h.post("/api/step/run", { previewId: p.previewId })).status).toBe(409);
});

test("a step that fails says why, and two never run at once", async () => {
  const h = boot();
  const a = await previewStep(h.post, undefined, "vault.connect", { vault: "/full" });
  const b = await previewStep(h.post, undefined, "vault.connect", { vault: "/notes" });
  let first: ReturnType<typeof runStep> | undefined;
  await new Promise<void>((running) => { first = runStep(h.post, h.get, undefined, a.previewId, () => running(), 50); });
  expect((await runStep(h.post, h.get, undefined, b.previewId)).error).toContain("still running");
  expect(await first).toEqual({ ok: false, result: { error: "The disk is full." }, error: "The disk is full." });
});

test("an unknown step, wrong arguments, an unknown project and a page without login start nothing", async () => {
  const h = boot();
  expect((await previewStep(h.post, undefined, "rm", {})).error).toContain("does not offer");
  expect((await previewStep(h.post, undefined, "vault.connect", { vault: "--yes" })).error).toBe("choose a folder");
  expect((await previewStep(h.post, "../x", "vault.connect", { vault: "/notes" })).error).toBe("no such project");
  expect((await h.post("/api/step/run", { previewId: "made-up" })).status).toBe(409);
  expect(h.ran()).toEqual([]);
  const service = boot({ noIdle: true });
  expect((await service.post("/api/step/preview", { step: "vault.connect", args: { vault: "/notes" } })).ok).toBe(false);
  expect(service.ran()).toEqual([]);
});
