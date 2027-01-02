// Promise: a setting lands in another project, or a choice is lost, when the user is faster than the server.
import { test, expect, afterEach } from "bun:test";
// @ts-ignore plain browser ES module, no types
import { settingsPage } from "../public/settings-page.js";

const g = globalThis as Record<string, any>, names = ["document", "location", "addEventListener"], kept = names.map((n) => [n, Object.getOwnPropertyDescriptor(g, n)] as const);
afterEach(() => { for (const [n, d] of kept) { if (d) Object.defineProperty(g, n, d); else delete g[n]; } });

const PATH = "a.d", options = ["on", "off", "auto"].map((v) => ({ value: v, label: v }));
const tick = () => new Promise((r) => setTimeout(r, 5));

/** The page at work, against a server that gives each answer only when the test says so. The address picks the project, as in the browser. */
async function pageOn(project: string) {
  const own: Record<string, string | null> = { Alpha: "off", Beta: "on" }, sent: any[] = [], open: { name: string; go: () => void }[] = [], on: Record<string, (e: any) => void> = {};
  const body = (view: string) => ({ project: view, projects: ["Alpha", "Beta"], own: {}, rows: [{ path: PATH, perProject: true, common: null, choice: own[view], layer: own[view] === null ? "default" : "project.conf",
    page: { path: PATH, section: "Tickets and commits", item: "Titles", title: "Titles?", default: "on", options } }] });
  const wait = (name: string) => new Promise<void>((go) => open.push({ name, go }));
  const listen = (name: string, f: (e: any) => void) => { on[name] = f; };
  Object.defineProperty(g, "document", { configurable: true, writable: true, value: { addEventListener: listen, querySelector: () => null, querySelectorAll: () => [], activeElement: null } });
  Object.defineProperty(g, "location", { configurable: true, writable: true, value: { hash: "" } });
  Object.defineProperty(g, "addEventListener", { configurable: true, writable: true, value: () => {} });
  const page = settingsPage({
    get: async (path: string) => {
      if (path.endsWith("/history")) return { ok: true, status: 200, j: { rows: [] } };
      const view = new URL(path, "http://x").searchParams.get("project")!;
      await wait(`load ${view}`);
      return { ok: true, status: 200, j: body(view) };
    },
    post: async (_path: string, b: any) => {
      sent.push(...b.changes.map((c: any) => `${c.project} ${c.value}`));
      await wait("save");
      for (const c of b.changes) own[c.project] = c.value;
      return { ok: true, j: { ...body(b.project), results: b.changes.map((c: any) => ({ project: c.project, path: c.path, ok: true })) } };
    },
    paint: () => page.html(), open: () => true, login: () => "", luna: { load: async () => {}, items: () => [], changes: () => [] },
  });
  const answer = async (name: string) => {
    const at = open.findIndex((o) => o.name === name);
    expect(at, `${name} is asked; open: ${open.map((o) => o.name)}`).toBeGreaterThanOrEqual(0);
    open.splice(at, 1)[0].go();
    await tick();
  };
  const see = () => {
    const html: string = page.html();
    return { project: html.match(/data-for="(\w+)"/)?.[1], value: html.match(/value="(\w+)" checked/)?.[1], bar: html.match(/class="keep"[^>]*data-state="(\w+)"/)?.[1], frozen: /class="set-main" inert/.test(html) };
  };
  const go = (to: string) => page.route(new URLSearchParams({ set: "titles", for: to }));
  /** A field that is frozen takes no choice, as in the browser. */
  const choose = (value: string) => { if (!see().frozen) on.change({ target: { id: "", value, dataset: { setting: PATH } } }); };
  const press = (what: string) => { expect(page.html()).toContain(`data-do="${what}"`); on.click({ target: { closest: (s: string) => (s === "[data-do]" ? { dataset: { do: what } } : null) } }); return tick(); };
  go(project);
  const first = page.load();
  await tick(); await answer(`load ${project}`); await first;
  return { own, sent, answer, see, go, choose, press };
}

test("a save that answers after another project was picked leaves that project alone, and Undo does too", async () => {
  const p = await pageOn("Alpha");
  p.choose("auto");
  await p.press("save");
  p.go("Beta");
  await p.answer("save");
  await p.answer("load Beta");
  expect(p.see()).toMatchObject({ project: "Beta", value: "on" });
  await p.press("undo");
  await p.answer("save");
  expect(p.sent).toEqual(["Alpha auto", "Alpha off"]);
  expect(p.own).toEqual({ Alpha: "off", Beta: "on" });
  expect(p.see()).toMatchObject({ project: "Beta", value: "on" });
});

test("a choice made before the picked project is there belongs to the project whose values are shown", async () => {
  const p = await pageOn("Alpha");
  p.go("Beta");
  await tick();
  expect(p.see()).toMatchObject({ project: "Alpha", value: "off" });
  p.choose("auto");
  await p.answer("load Beta");
  expect(p.see()).toMatchObject({ project: "Beta", value: "on" });
  await p.press("save");
  await p.answer("save");
  expect(p.sent).toEqual(["Alpha auto"]);
  expect(p.own).toEqual({ Alpha: "auto", Beta: "on" });
});

test("no choice is lost while a save runs: the fields wait for the answer, and the next choice is a change again", async () => {
  const p = await pageOn("Alpha");
  p.choose("auto");
  await p.press("save");
  expect(p.see()).toMatchObject({ value: "auto", bar: "saving", frozen: true });
  p.choose("on");
  await p.answer("save");
  expect(p.see()).toMatchObject({ project: "Alpha", value: "auto", bar: "saved", frozen: false });
  p.choose("off");
  expect(p.see()).toMatchObject({ value: "off", bar: "changed" });
  expect(p.sent).toEqual(["Alpha auto"]);
});
