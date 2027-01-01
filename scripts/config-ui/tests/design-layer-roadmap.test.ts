import { test, expect } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { drift } from "./design-layer.test";
import { renderBoard, renderKanban } from "../public/roadmap.js";

const PUBLIC = join(import.meta.dir, "../public");
const data = {
  state: "ok", mirror: { count: 1, newest: "2026-10-29" }, cur: 0, next: -1,
  versions: [{ n: "v1.1.3", rel: false, open: [], counts: { todo: 0, prog: 1, rev: 0, ci: 0, done: 0, wont: 0 } }],
  themes: ["Visibility"], planThemes: ["(no theme)"],
  tickets: [{ k: 8141, t: "Shared design layer", s: "In Progress", b: "prog", v: 0, theme: 0, pt: 0, drift: 1, pv: "v1.1.2", worker: null }],
  drift: { now: { drift: 1, unplanned: 0, unthemed: 0 }, trend: [] }, plan: { state: "ok" },
  sync: [{ k: 8141, marker: "LIVE", why: "Worker active", argv: ["comment", "ACME-8141", "LIVE"] }],
  librarian: { staleInProgress: [], drift: [], unthemed: [], releasedOpen: [], duplicates: [] },
};

for (const [name, input, ui] of [
  ["Board", data, {}],
  ["Board Tidy up", data, { tab: "tidy" }],
  ["GitHub Board", { ...data, source: "github" }, {}],
] as const) {
  test(`${name} renders a shared page header and panel section`, () => {
    const html = renderBoard(input, ui);
    expect(html).toMatch(/<header class="ph">/);
    expect(html).toContain("<h1>Board</h1>");
    expect(html).toMatch(/<section[^>]*class="cp[ "]/);
    expect(html).not.toContain('class="box"');
  });
}

test("board statuses and drift use shared pills without losing write controls", () => {
  const html = renderKanban(data, { writes: true });
  expect(html).toMatch(/class="[^"]*\bpill\b[^"]*">In Progress<\/span>/);
  expect(html).toMatch(/class="[^"]*\bpill\b[^"]*">drift<\/span>/);
  expect(html).toContain('draggable="true" data-rm-card="8141"');
  expect(html).toContain('data-rm-theme-key="8141"');
  expect(html).toContain('data-rm-drop="prog"');
});

test("Board lanes use the Chains tab's status chips and keep the write controls; its version chips read like the Chains tab's", () => {
  const html = renderBoard(data, { writes: true }, null);
  expect(html).toMatch(/class="[^"]*\btk\b[^"]*">In Progress<\/span>/);
  expect(html).toMatch(/<a class="vc sel"[^>]*><b>v1\.1\.3<\/b> <small>running<\/small>/);
  expect(html).toContain('draggable="true" data-rm-card="8141"');
  expect(html).toContain('data-rm-drop="prog"');
  expect(renderBoard(data, { tab: "tidy" }, null)).toMatch(/<table class="[^"]*\bdata\b/);
});

test("loading and unavailable states keep the page identity", () => {
  for (const input of [null, { state: "absent", reason: "No mirror" }]) {
    expect(renderBoard(input, {})).toContain("<h1>Board</h1>");
  }
});

test("roadmap spacing uses tokens and the page introduces no colour or variable drift", () => {
  const css = readFileSync(join(PUBLIC, "app.css"), "utf8");
  const rules = [...css.matchAll(/\.rm-[^{]+\{([^}]+)\}/g)].map((m) => m[1]);
  expect(rules.length).toBeGreaterThan(0);
  for (const rule of rules) {
    for (const declaration of rule.split(";")) {
      if (/^(?:gap|padding|margin(?:-[\w]+)?):/.test(declaration)) expect(declaration).not.toMatch(/\dpx/);
    }
  }
  expect(drift(PUBLIC)).toEqual([]);
});

const appCss = () => readFileSync(join(PUBLIC, "app.css"), "utf8");
const firstRule = (sel: string) => new RegExp(`(?:^|[}{])\\s*${sel.replace(/[.[\]()]/g, "\\$&")}\\s*\\{([^}]*)\\}`).exec(appCss())?.[1] ?? "";

test("the board has four columns, with a narrow lane after them", () => {
  expect(firstRule(".rm-board")).toContain("repeat(4");
});

test("a card title clamps to two lines (three on a phone), and the shared bubble shows on hover and on focus, off at 760 px or with no hover", () => {
  const css = appCss();
  expect(firstRule(".rm-title .rm-clip")).toContain("-webkit-line-clamp:2");
  expect(css).toMatch(/@media\s*\(max-width:760px\)\s*\{[^@]*\.rm-title \.rm-clip\{[^}]*-webkit-line-clamp:3/);
  expect(css).toContain("[data-tip]:hover::after");
  expect(css).toMatch(/:focus-visible[^{]*::after/);
  expect(css).toMatch(/@media\s*\(max-width:760px\)\s*,\s*\(hover:none\)\s*\{[^}]*::after[^}]*display:none/);
});
