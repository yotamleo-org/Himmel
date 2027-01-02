import { test, expect } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { renderHealth } from "../public/health.js";
import { renderConfigure } from "../public/setup.js";
import { renderToolHealth } from "../public/tool-health.js";

const PUBLIC = join(import.meta.dir, "../public");
const read = (f: string) => readFileSync(join(PUBLIC, f), "utf8");

test("the main-column grid carries the mockup body size, and the group panel is a shared component", () => {
  const css = read("app.css");
  expect(css).toMatch(/(^|\n)\.pg\{[^}]*display:grid[^}]*\}/);
  expect(css).toMatch(/(^|\n)\.pg\{[^}]*gap:var\(--s3\)[^}]*\}/);
  expect(css).toMatch(/(^|\n)\.pg\{[^}]*font-size:var\(--fs-base\)[^}]*\}/);
  expect(css).toMatch(/(^|\n|,)\.pg>section[,{][^}]*margin:0/);
  expect(css).toMatch(/(^|\n)\.p\{[^}]*border-left:4px solid var\(--gc/);
  expect(css).not.toMatch(/\.sh-tile[\s{,.]/);
});

test("Health's project view: strip and tiles straight in the grid, the open tile as a group panel, no boxed sections", () => {
  const feed = { generatedAt: "2026-10-31T10:00:00Z", target: { project: "himmel" }, rows: [{ id: "g", source: "item", bundle: "guards", health: "fail", installed: { detail: "d" }, fix: { remedy: "", owner: "user" }, control: { class: "display-only" } }] };
  const html = renderHealth(feed, { rollup: { state: "absent" } }, { now: Date.parse("2026-10-31T10:05:00Z") });
  expect(html.startsWith('<div class="pg">')).toBe(true);
  expect(html).not.toMatch(/<section[^>]*class="box/);
  expect(html).toMatch(/<section id="verdict" class="sec"[\s\S]*?class="vhead strip v-fail"/);
  expect(html).toMatch(/<section id="broken" class="p g-chk"/);
  for (const id of ["trends"]) expect(html).toMatch(new RegExp(`<section id="${id}" class="sec"`));
  expect(html).toMatch(/<button type="button" class="tile g-chk"[^>]*><span class="ic"[^>]*>/);
});

test("Configure and Tool health render their main column on the .pg grid", () => {
  const setupState = { plans: {}, reviewGate: { data: { reviewers: [], env: [], overlay: "critics.local.json" } } };
  const pages: [string, string][] = [
    ["Configure", renderConfigure({ rows: [] }, { tile: null, setup: null, state: setupState, msgs: {} })],
    ["Tool health", renderToolHealth(null)],
  ];
  for (const [name, html] of pages) {
    expect(html.startsWith('<div class="pg">'), name).toBe(true);
    expect(html.endsWith("</div>"), name).toBe(true);
  }
});

test("table scroll boxes keep words whole inside .tw", () => {
  const css = read("app.css");
  expect(css).toMatch(/(^|\n)\.tw\{[^}]*overflow-x:auto/);
  expect(css).toMatch(/(^|\n)\.tw th,\.tw td\{[^}]*overflow-wrap:normal/);
  expect(css).toMatch(/(^|\n)\.tw th\{[^}]*white-space:nowrap/);
});

test("the Health project picker sits in the page bar above the page, never in the rail", () => {
  const js = read("app.js");
  expect(js).toMatch(/id: "health"[^\n]*render: \(f\) => pageBar\(\) \+ healthPage\(f\)/);
  expect(js).toMatch(/const ctl = projectPicker\(\);/);
  expect(js).toMatch(/\$\("#pages"\)\.innerHTML = railMarkup\(/);
});
