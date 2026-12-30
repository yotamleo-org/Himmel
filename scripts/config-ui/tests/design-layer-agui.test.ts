import { test, expect } from "bun:test";
import { copyFileSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { drift } from "./design-layer.test";

const SRC = join(import.meta.dir, "../agui-web/src");
const PUBLIC = join(import.meta.dir, "../public");
const css = () => readFileSync(join(SRC, "styles.css"), "utf8");
const rule = (selector: string) => css().replaceAll("}", "}\n").split(`\n${selector}{`)[1]?.split("}")[0] ?? "";

test("the AG-UI stylesheet uses only the shared colours and defined custom properties", () => {
  const dir = mkdtempSync(join(tmpdir(), "design-layer-agui-"));
  try {
    for (const name of ["theme.css", "tokens.css"]) copyFileSync(join(PUBLIC, name), join(dir, name));
    copyFileSync(join(SRC, "styles.css"), join(dir, "styles.css"));
    const inline = readdirSync(SRC).filter((f) => f.endsWith(".tsx"))
      .flatMap((f) => [...readFileSync(join(SRC, f), "utf8").matchAll(/\["(--[\w-]+)" as string\]\s*:/g)])
      .map((m) => `${m[1]}:initial;`).join("");
    writeFileSync(join(dir, "inline.css"), `:root{${inline}}`);
    expect(drift(dir)).toEqual([]);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("every agent name colour meets normal-text contrast in both shared themes", () => {
  const tokens = readFileSync(join(PUBLIC, "tokens.css"), "utf8");
  const palette = [...css().matchAll(/--ag[0-5]:var\(--([\w-]+)\)/g)];
  expect(palette).toHaveLength(6);
  const luminance = (theme: string, token: string) => {
    const hex = tokens.match(new RegExp(`--${theme}-${token}:#([0-9a-fA-F]{6})\\b`))?.[1];
    expect(hex, `${theme}-${token}`).toBeDefined();
    const rgb = hex!.match(/../g)!.map((channel) => {
      const c = parseInt(channel, 16) / 255;
      return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
    });
    return rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722;
  };
  for (const theme of ["l", "d"]) {
    const bg = luminance(theme, "bg");
    for (const [agent, token] of palette) {
      const fg = luminance(theme, token);
      expect((Math.max(fg, bg) + 0.05) / (Math.min(fg, bg) + 0.05), `${theme} ${agent}`).toBeGreaterThanOrEqual(4.5);
    }
  }
});

test("Fleet prose uses the UI font at token sizes, with monospace kept for session data and tables", () => {
  expect(rule("body")).toMatch(/font:var\(--fs-[a-z0-9]+\)\/[^;]+var\(--(?:font-ui|sans)\)/);
  for (const selector of [".fleet-sec>summary", ".fleet-chief h2", ".fleet-chief .fleet-chief-counts", ".fleet-search", ".fleet-chip-btn", ".fleet-clear", ".fleet-more-btn"]) {
    expect(rule(selector), selector).toMatch(/font:[^;]*var\(--(?:font-ui|sans)\)/);
    expect(rule(selector), selector).toMatch(/var\(--fs-[a-z0-9]+\)/);
  }
  for (const selector of [".fleet-name", ".fleet-procs", ".fleet-graph,.fleet-usage"]) {
    expect(rule(selector), selector).toMatch(/font:[^;]*var\(--(?:font-mono|mono)\)/);
  }
});

test("Fleet cards and status pills carry the shared component shape and soft status colours", () => {
  expect(rule(".fleet-row")).toContain("border-radius:10px");
  expect(rule(".fleet-row")).toContain("border:1px solid var(--rule)");
  for (const selector of [".fleet-kind", ".fleet-hops-badge", ".fleet-chip", ".fleet-chip-btn", ".state"]) {
    expect(rule(selector), selector).toContain("border-radius:999px");
  }
  for (const [state, token] of [["running", "ship"], ["waiting", "accent"], ["idle", "beta"], ["blocked", "crit"]]) {
    expect(rule(`.state.${state}`), state).toContain(`background:var(--${token}-soft)`);
  }
});

test("the Chief notes strip holds its header to one line, clamps a card title to two lines and keeps the full text in a data-tip bubble", () => {
  expect(rule(".bd-notes>summary")).toContain("white-space:nowrap");
  expect(rule(".bd-note-title .bd-clip")).toContain("-webkit-line-clamp:2");
  expect(css()).toContain("[data-tip]:hover::after");
  expect(css()).toContain("[data-tip]::after{content:attr(data-tip)");
});

test("the Chief notes strip draws a body as a text child only: no HTML sink, no markup parsed, nothing without sections", async () => {
  const src = readFileSync(join(SRC, "Board.tsx"), "utf8");
  const strip = src.slice(src.indexOf("export function SectionsStrip"), src.indexOf("export const StateChip"));
  expect(strip).toContain("{s.body}</p>");
  expect(strip).toContain("if (!sections.length && !msg) return null;");
  expect(src).not.toMatch(/dangerouslySetInnerHTML|innerHTML|insertAdjacentHTML/);
  const { normalizeBoard } = await import("../agui-web/src/board-model");
  const body = "<img src=x onerror=1>\n<a href=x>go</a>";
  const board = normalizeBoard({ workers: [], needs_you: [], trends: {}, sections: [{ id: "a", title: "<b>t</b>", body, tone: "warn" }] });
  expect(board.sections[0]).toMatchObject({ title: "<b>t</b>", body });
});

test("the Incoming queue draws every string as a text child, keeps queue order and styles itself with shared tokens only", () => {
  const src = readFileSync(join(SRC, "Board.tsx"), "utf8");
  const widget = src.slice(src.indexOf("export function IncomingQueue"), src.indexOf("export const StateChip"));
  expect(widget).toContain("incomingQueueView(queue, boardError)");
  expect(widget).toContain("{r.line}</li>");
  expect(widget).toContain("{view.message}</p>");
  expect(widget).toContain('role="status"');
  expect(widget).not.toMatch(/dangerouslySetInnerHTML|innerHTML|insertAdjacentHTML|\.sort\(|<input|<button|<a |<form/);
  for (const selector of [".bd-incoming", ".bd-incoming>summary", ".bd-incoming-list", ".bd-incoming-row", ".bd-incoming-more"]) {
    const body = rule(selector);
    expect(body, selector).not.toBe("");
    expect(body, selector).not.toMatch(/#[0-9a-fA-F]{3,8}\b|rgb\(/);
  }
});

test("the Fleet page mounts the Incoming queue after the Finished section, on the Fleet tab, and on a failed poll too", () => {
  const src = readFileSync(join(SRC, "Fleet.tsx"), "utf8");
  expect(src).toMatch(/import \{[^}]*\bIncomingQueue\b[^}]*\} from "\.\/Board"/);
  const at = src.indexOf("<IncomingQueue");
  expect(at).toBeGreaterThan(src.indexOf('<Section id="finished"'));
  expect(at).toBeLessThan(src.indexOf("</>}", at));
  expect(src.slice(src.lastIndexOf("{", at), at + 80)).toContain("(board?.queue || boardError) && <IncomingQueue queue={board?.queue} boardError={boardError} />");
});

test("the Incoming queue's real-page proof is present and drives the mounted widget", () => {
  const e2e = readFileSync(join(import.meta.dir, "e2e/board-incoming.e2e.ts"), "utf8");
  expect(e2e).toContain(".bd-incoming-row");
  expect(e2e).toContain("#fleet-sec-finished");
});

test("the Fleet page passes board.sections_error to SectionsStrip and draws it as plain text only", () => {
  const fleet = readFileSync(join(SRC, "Fleet.tsx"), "utf8");
  expect(fleet).toContain("<SectionsStrip sections={board.sections} error={board.sections_error} />");
  const board = readFileSync(join(SRC, "Board.tsx"), "utf8");
  const strip = board.slice(board.indexOf("export function SectionsStrip"), board.indexOf("export function IncomingQueue"));
  expect(strip).toContain("error?: string");
  expect(strip).toContain('className="bd-notes-err quiet"');
  expect(strip).toContain('role="status"');
  expect(strip).not.toMatch(/dangerouslySetInnerHTML|innerHTML|insertAdjacentHTML/);
});
