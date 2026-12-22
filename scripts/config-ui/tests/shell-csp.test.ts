// Promise: the page policy stays `default-src 'self'`, and nothing the console serves or draws needs more than that.
import { afterAll, expect, test } from "bun:test";
import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildCostModel } from "../cost";
import { renderCost } from "../public/cost.js";
import * as nav from "../public/nav.js";
import { startServer } from "../server";

const PUBLIC = join(import.meta.dir, "../public");
const TOKEN = "a".repeat(64);
const files = (readdirSync(PUBLIC, { recursive: true }) as string[]).filter((f) => /\.(css|js|html|json)$/.test(f)).sort();
const read = (f: string) => readFileSync(join(PUBLIC, f), "utf8");

const REFUSED: [string, RegExp][] = [
  ["a style attribute", /\bstyle=/],
  ["a style attribute set from code", /setAttribute\(\s*["'`]style["'`]/],
  ["an inline stylesheet", /<style\b/],
  ["an inline script", /<script\b(?![^>]*\bsrc=)/],
  ["an inline handler", /<[a-z][^<>]*\son[a-z]+=/],
  ["a data: address", /url\(\s*["']?data:|["'`(]data:(?:image|font|text|application)\//],
];
const breaks = (text: string) => REFUSED.filter(([, re]) => re.test(text)).map(([what]) => what);

const home = mkdtempSync(join(tmpdir(), "shell-csp-"));
const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { PATH: process.env.PATH, HOME: home, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000" } });
afterAll(() => { s.stop(); rmSync(home, { recursive: true, force: true }); });

const costHtml = () => {
  const row = { ts: "2026-12-01T08:00:00.000Z", kind: "phase-cost", source: "transcripts", day: "2026-12-01", role: "chief", session: "s1", phase: "chief", why: "x", model: "claude-opus-5-6", calls: 1, usd: 40, unpriced: 0 };
  return renderCost(buildCostModel([row] as any, "2026-12-01"), { open: ["chief"] });
};

test("the policy header is unchanged and nothing served needs more", async () => {
  for (const path of ["/", "/app.js", "/theme.css", "/fonts/familjen-normal-400-700.woff2"]) {
    const r = await fetch(`http://127.0.0.1:${s.port}${path}`);
    expect(r.status, path).toBe(200);
    expect(r.headers.get("content-security-policy"), path).toBe("default-src 'self'");
    expect(r.headers.get("x-frame-options"), path).toBe("DENY");
  }
  expect(files).toEqual(expect.arrayContaining(["app.js", "cost.js", "index.html", "nav.js", "status-page.js", "theme.css"]));
  expect(files.flatMap((f) => breaks(read(f)).map((what) => `${f}: ${what}`))).toEqual([]);

  const n = nav as any;
  const layers = { shift: true, report: true, fleet: true, toolhealth: true, workflow: true, cost: true };
  const cost = costHtml();
  expect(cost).toContain('class="bar" data-w="100.0"');
  expect(breaks(cost)).toEqual([]);
  for (const here of ["console", "agui"]) {
    for (const html of [n.railMarkup({ here, token: TOKEN, current: "health", layers }), n.barTools({ open: 3, asks: 1, here, token: TOKEN })]) {
      expect(html).not.toBe("");
      expect(breaks(html)).toEqual([]);
    }
  }
});

test("the check reports each thing the policy refuses", () => {
  const planted: Record<string, string> = {
    "a style attribute": '<i style="width:3%">', "a style attribute set from code": 'el.setAttribute("style", w)',
    "an inline stylesheet": "<style>a{}</style>", "an inline script": "<script>run()</script>",
    "an inline handler": '<img src="/x" onerror="run()">', "a data: address": 'src:url("data:font/woff2;base64,AA")',
  };
  expect(Object.keys(planted)).toEqual(REFUSED.map(([what]) => what));
  for (const [what, text] of Object.entries(planted)) expect(breaks(text), what).toEqual([what]);
  expect(breaks('<script type="module" src="/app.js"></script>')).toEqual([]);
});

const TAGS = "a|b|button|details|div|em|g|h[1-6]|i|input|label|li|nav|ol|option|p|path|rect|section|select|small|span|strong|summary|svg|table|tbody|td|th|thead|tr|ul";
const IN_CODE = [
  /\bclass(?:Name)?\s*=\s*(["'`])(.*?)\1/g,
  /setAttribute\(\s*["'`]class["'`]\s*,\s*(["'`])(.*?)\1/g,
  /classList\.(?:add|toggle|remove|replace)\(\s*(["'`])(.*?)\1/g,
  new RegExp(String.raw`\(\s*["'\x60](?:${TAGS})["'\x60]\s*,\s*(["'\x60])(.*?)\1`, "g"),
];
const codeClasses = (js: string) => IN_CODE.flatMap((re) => [...js.matchAll(re)].flatMap((m) => m[2].replace(/\$\{[^}]*\}\S*/g, " ").split(/\s+/).filter(Boolean)));
const sheetClasses = (css: string) => [...css.replace(/\/\*[\s\S]*?\*\//g, "").matchAll(/([^{}]*)\{/g)].flatMap((m) => [...m[1].matchAll(/\.([a-zA-Z_][\w-]*)/g)].map((c) => c[1]));
const foreign = (names: string[]) => [...new Set(names)].filter((c) => !/^(?:w21|pele)-/.test(c));
const isPreW21Table = (f: string) => /export function renderStatus\b/.test(read(f));

test("every class of the Status modules starts with w21- or pele-", () => {
  const modules = files.filter((f) => /^status(-\w+)?\.js$/.test(f) && !isPreW21Table(f));
  expect(modules).toEqual(expect.arrayContaining(["status-breakdown.js", "status-page.js", "status-workflow.js"]));
  for (const f of modules) expect(foreign(codeClasses(read(f))), f).toEqual([]);
  for (const f of ["status.css", "status-flow.css"]) {
    expect(sheetClasses(read(f)).length, f).toBeGreaterThan(0);
    expect(foreign(sheetClasses(read(f))), f).toEqual([]);
  }
});

test("the class check reports a foreign name, in code and in a stylesheet", () => {
  expect(foreign(codeClasses('make("div", "chip w21-on"); `<p class="w21-p ${x} note">`; el.className = "btn"; el.classList.add("on")')).sort()).toEqual(["btn", "chip", "note", "on"]);
  expect(foreign(sheetClasses("/* .old */ .w21-a.on>.pele-b{width:1.5px} @media (max-width:640px){.seg{gap:.5em}}"))).toEqual(["on", "seg"]);
});
