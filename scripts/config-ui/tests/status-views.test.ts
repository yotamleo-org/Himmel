// Promise: Live, Waves and Workflow draw a step nobody reports as a dash, never a zero, and never read a ticket's title as markup.
import { test, expect, beforeAll, afterAll } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { live } from "../public/status-live.js";
import { waves } from "../public/status-waves.js";
import { workflow } from "../public/status-workflow.js";
import fixture from "./fixtures/status-model.json";

const kebab = (k: string) => `data-${k.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}`;
class El {
  attrs = new Map<string, string>();
  children: (El | string)[] = [];
  parsed = false;
  style = { setProperty() {} };
  constructor(public tag: string) {}
  get className() { return this.attrs.get("class") ?? ""; }
  set className(v: string) { this.attrs.set("class", v); }
  get classList() { return { add: (c: string) => { this.className += ` ${c}`; } }; }
  dataset = new Proxy({}, { get: (_, k: string) => this.attrs.get(kebab(k)), set: (_, k: string, v) => { this.attrs.set(kebab(k), String(v)); return true; } }) as Record<string, string>;
  setAttribute(k: string, v: unknown) { this.attrs.set(k, String(v)); }
  getAttribute(k: string) { return this.attrs.get(k) ?? null; }
  removeAttribute(k: string) { this.attrs.delete(k); }
  addEventListener() {}
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  get firstElementChild() { return this.children.find((c) => typeof c !== "string") as El; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  set textContent(text: string) { this.children = [String(text)]; }
  set innerHTML(markup: string) {
    const stack: El[] = [this];
    for (const [, close, tag, attrs, self, text] of markup.matchAll(/<(\/?)([\w-]+)([^>]*?)(\/?)>|([^<]+)/g)) {
      if (text) { stack.at(-1)!.append(text); continue; }
      if (close) { stack.pop(); continue; }
      const el = new El(tag);
      el.parsed = true;
      for (const [, k, v] of attrs.matchAll(/([\w:-]+)="([^"]*)"/g)) el.attrs.set(k, v);
      stack.at(-1)!.append(el);
      if (!self) stack.push(el);
    }
  }
  all(): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [c, ...c.all()])); }
  querySelectorAll(selector: string) {
    const tests = selector.split(",").map((s) => s.trim()).map((s) => {
      const attr = /^\[([\w-]+)="([^"]+)"\]$/.exec(s);
      return attr ? (e: El) => e.attrs.get(attr[1]) === attr[2] : s[0] === "." ? (e: El) => e.className.split(" ").includes(s.slice(1)) : (e: El) => e.tag === s;
    });
    return this.all().filter((e) => tests.some((t) => t(e)));
  }
  querySelector(selector: string) { return this.querySelectorAll(selector)[0] ?? null; }
}
const g = globalThis as any, before = { document: g.document, raf: g.requestAnimationFrame };
beforeAll(() => {
  g.document = { createElement: (tag: string) => new El(tag), createElementNS: (_: string, tag: string) => new El(tag) };
  g.requestAnimationFrame = () => 0;
});
afterAll(() => { g.document = before.document; g.requestAnimationFrame = before.raf; });

const LOOKS = ["all", "main", "lanes", "built"];
const base = JSON.parse(readFileSync(join(import.meta.dir, "../public/chain-w21.json"), "utf8"));
const box = (id: string, name: string, count: string) => `<g class="pele-node" data-id="${id}"><rect class="pele-r" x="-70" y="-25" width="140" height="50"/><text class="pele-label">${count ? `<tspan>${count}</tspan>` : ""}<tspan>${name}</tspan><tspan>Agent·FullVM</tspan></text></g>`;
const look = `<svg class="pele" viewBox="0 0 200 260" width="200" height="260">${box("h1", "Agents reviewing", "")}${box("h2", "Waiting for test machine", "000 tickets")}${box("s8", "Building", "000 tickets")}</svg>`;
const node = (t: string, id: string) => ({ t, c: "built", id, o: 1, who: ["agent"], where: ["vm"], back: [] });
const chain = { ...base, nodes: { h1: node("Agents reviewing", "built/local"), h2: node("Waiting for test machine", "built/vm"), s8: base.nodes.s8 }, looks: { all: look, main: look } };
const model = (over: object = {}) => ({ ...structuredClone(fixture.model), closed: fixture.closed.tickets, chain, chainNotes: null, ...over }) as any;
const text = (el: El | null) => el?.textContent ?? "";

test("desk warnings use the snapshot time and strict thresholds", () => {
  const now = Date.parse("2026-01-01T10:00:00Z");
  const m = model({ generatedAt: new Date(now).toISOString(), desks: [
    { title: "Empty", queue: { count: 0, oldest: null } },
    { title: "<lead>", queue: { count: 20, oldest: now - 1_800_000 } },
    { title: "Review", queue: { count: 21, oldest: now - 60_000 } },
    { title: "Build", queue: { count: 1, oldest: now - 1_800_001 } },
    { title: "Intake", queue: null },
  ] });
  const root: El = live(m, {}, () => {}) as any;
  const rows = root.querySelector(".w21-desks")!.querySelectorAll("li");
  expect(rows.map(text)).toEqual(["<lead> · 20 waiting · oldest 30 min", "⚠ Review · 21 waiting · oldest 1 min", "⚠ Build · 1 waiting · oldest 30 min", "Intake · not known"]);
  expect(rows.filter((r) => r.className === "w21-warn")).toEqual(rows.slice(1, 3));
});

test("a hollow step is a dash in Live and in all four Workflow looks", () => {
  const m = model();
  m.stages.find((s: any) => s.id === "built").steps.forEach((x: any) => Object.assign(x, { live: false, count: null }));
  const hollow = m.stages.flatMap((s: any) => s.steps).filter((x: any) => !x.live && !x.id.startsWith("done/"));
  const head: El = live(m, {}, () => {}) as any, rows = head.querySelectorAll(".w21-nf").map(text);
  expect(rows).toEqual(hollow.map((x: any) => `–${x.label}`));
  expect(text(head.querySelectorAll(".w21-shb")[2])).toBe("Built, no PR–");
  const inside: El = live(m, { zoom: "built" }, () => {}) as any;
  expect(inside.querySelectorAll(".w21-zh").map(text).every((t) => t.startsWith("–"))).toBe(true);
  expect(text(inside.querySelector('[data-band="built"]'))).toContain("Inside “Built, no PR”–");
  for (const wv of LOOKS) {
    const root: El = workflow(m, { wv }, () => {}) as any;
    expect(text(root.querySelector('[data-stage="built"]')), wv).toBe("Built, no PR–");
    for (const id of ["h1", "h2"]) {
      const step = root.querySelector(`[data-id="${id}"], [data-k="${id}"]`);
      expect(text(step), `${wv} ${id}`).toContain("–");
      expect(text(step), `${wv} ${id}`).not.toMatch(/\d/);
    }
    expect(text(root.querySelector('[data-id="s8"], [data-k="s8"]')), wv).toContain("1 ticket");
  }
});

test("a live step with no ticket is a zero, not a dash", () => {
  const m = model(), stage = m.stages.find((s: any) => s.id === "agent");
  stage.steps.find((x: any) => x.id === "agent/building").count = 0;
  for (const wv of LOOKS) expect(text((workflow(m, { wv }, () => {}) as any).querySelector('[data-id="s8"], [data-k="s8"]')), wv).toContain("0 tickets");
});

test("a step whose record was not read is a dash, also in the sum of its stage", () => {
  const built = (count: number | null) => { const m = model(); m.stages.find((s: any) => s.id === "built").steps.find((x: any) => x.id === "built/limit").count = count; m.stages.find((s: any) => s.id === "built").steps.find((x: any) => x.id === "built/limit").live = true; return m; };
  for (const [count, want] of [[null, "–"], [0, "0"]] as const) {
    const head: El = live(built(count), {}, () => {}) as any, inside: El = live(built(count), { zoom: "built" }, () => {}) as any;
    expect(text(head.querySelectorAll(".w21-shb")[2])).toBe(`Built, no PR${want}`);
    expect(inside.querySelectorAll(".w21-zh").map(text)).toContain(`${want}Waiting for a review decision (limit reached)`);
    expect(text((workflow(built(count), { wv: "all" }, () => {}) as any).querySelector('[data-stage="built"]'))).toBe(`Built, no PR${want}`);
  }
});

test("Live lists what is on hold or waits for a signature below its bands, each with a way to the tickets", () => {
  const m = model(), patches: object[] = [], move: Record<string, string> = { "PROJ-3": "todo/held", "PROJ-4": "todo/sign" };
  for (const t of m.tickets) t.step = move[t.key] ?? t.step;
  const root: El = live(m, {}, (p: object) => patches.push(p)) as any, links = root.querySelectorAll(".w21-lnk");
  expect(links.map(text)).toEqual(["1 waits on another ticket", "1 in the backlog", "1 in “Waiting for your signature”", "1 in “On hold”"]);
  (links[3] as any).onclick();
  expect(patches).toEqual([{ view: "breakdown", step: "todo/held" }]);
});

test("a title with markup is text in Live, Waves and Workflow", () => {
  const evil = "<img src=x onerror=alert(1)>", m = model({ chainNotes: { changes: { Building: ["PROJ-8"] } } });
  for (const t of m.tickets) { t.title = `${evil} ${t.key}`; for (const s of t.sessions) s.title = evil; t.note = evil; }
  for (const o of Object.values(m.outside) as any[]) { o.title = evil; o.version = evil; }
  const views: [string, El][] = [
    ["live", live(m, {}, () => {}) as any], ["inside", live(m, { zoom: "agent" }, () => {}) as any], ["waves", waves(m, {}, () => {}) as any],
    ...LOOKS.map((wv): [string, El] => [`workflow ${wv}`, workflow(m, { wv, wn: "s8" }, () => {}) as any]),
  ];
  expect(views[2][1].querySelectorAll(".w21-ndt").map(text).every((t) => t.startsWith(evil))).toBe(true);
  for (const [name, root] of views) {
    expect(root.textContent, name).toContain(evil);
    expect(root.querySelectorAll("img"), name).toEqual([]);
    expect(root.all().filter((e) => e.attrs.has("onerror")), name).toEqual([]);
  }
});

test("a track says what kind of work runs on its ticket, and a chief's session is not work", () => {
  const root: El = live(model(), {}, () => {}) as any, track = (key: string) => text(root.querySelector(`[data-ticket="${key}"]`));
  expect(track("PROJ-2")).toContain("designing");
  expect(track("PROJ-8")).toContain("building");
  expect(track("PROJ-9")).toContain("reviewing");
  expect(track("PROJ-4")).not.toContain("model-b");
  expect(text(root)).toContain("3 pull requests and 2 sessions on other versions or on none.");
  expect(root.querySelectorAll(".w21-lnk").map(text)).toEqual(["1 waits on another ticket", "1 in the backlog"]);
});

test("each band shows 30 tracks and offers more", () => {
  const m = model(), one = m.tickets.find((t: any) => t.key === "PROJ-7");
  m.tickets = Array.from({ length: 45 }, (_, i) => ({ ...one, key: `PROJ-${200 + i}` }));
  const patches: object[] = [], root: El = live(m, {}, (p: object) => patches.push(p)) as any;
  expect(root.querySelectorAll(".w21-rowg")).toHaveLength(30);
  expect(text(root.querySelector(".w21-more"))).toBe("Show more · 15 left");
  (root.querySelector(".w21-more") as any).onclick();
  expect((live(m, patches[0], () => {}) as any).querySelectorAll(".w21-rowg")).toHaveLength(45);
});

test("Waves counts every open ticket in the strip and draws only the tied ones", () => {
  const root: El = waves(model(), {}, () => {}) as any;
  expect([0, 1, 2, 3].map((n) => text(root.querySelector(`[data-wave="${n}"]`)!.querySelector("span")))).toEqual(["8", "2", "1", "1"]);
  expect(root.querySelectorAll(".w21-nd").map((e) => e.dataset.ticket).sort()).toEqual(["PROJ-10", "PROJ-101", "PROJ-11", "PROJ-12", "PROJ-5", "PROJ-8", "PROJ-9"]);
  expect(text(root)).toContain("1 loop: tickets that wait on each other.");
  expect(root.querySelectorAll(".w21-loop")).toHaveLength(1);
  expect(text(root)).toContain("not found, so it holds nothing: PROJ-999");
});

test("Workflow shows the time for each step only when the station wrote it", () => {
  expect((workflow(model(), {}, () => {}) as any).querySelector(".w21-times")).toBeFalsy();
  const stepTimes = { written: "2026-01-02T10:00:00Z", note: "Median minutes.", steps: [{ name: "Merge", before: 192, now: 2.2 }, { name: "Commit", before: null, now: null }] };
  const root: El = workflow(model({ stepTimes }), {}, () => {}) as any;
  expect(root.querySelectorAll("tr").map(text)).toEqual(["StepBeforeNow", "Merge3.2 h2.2 min", "Commit––"]);
});
