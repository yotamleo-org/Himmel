// Promise: every page counts the same open entries, and a read that fails never passes for an empty bell.
import { test, expect, afterEach, beforeEach } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { bellPanel, loadNeeds, needsPage, openNotes, settingsPanel, viewSettings } from "../public/status-notes.js";
import fixture from "./fixtures/status-model.json";

const { notes, asks } = fixture.model;
const KEY = "himmel-status-notes";
const store = (value: string | null) => ({ getItem: (k: string) => (k === KEY ? value : null) });
const ids = (list: { id: string }[]) => list.map((n) => n.id);

const realFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = realFetch; });
const answer = (reply: () => Promise<Response>) => {
  const asked: { url: string; init?: RequestInit }[] = [];
  globalThis.fetch = ((url: string, init?: RequestInit) => { asked.push({ url, init }); return reply(); }) as typeof fetch;
  return asked;
};

test("a resolved entry returns when its text changes", () => {
  const [first, ...rest] = notes;
  const kept = store(JSON.stringify({ [first.id]: { text: first.text, ts: 1 } }));
  expect(ids(openNotes(notes, kept))).toEqual(ids(rest));
  const changed = [{ ...first, text: "2 open pull requests have failing checks", n: 2 }, ...rest];
  expect(ids(openNotes(changed, kept))).toEqual(ids(notes));
});

test("without a readable record of resolved entries, every entry is open", () => {
  const blocked = { getItem: () => { throw new Error("storage is blocked"); } };
  for (const s of [store(null), store("not json"), store("null"), store('{"failing-checks":null}'), blocked, null]) expect(ids(openNotes(notes, s))).toEqual(ids(notes));
});

test("a failed read gives null", async () => {
  answer(() => Promise.reject(new TypeError("server unreachable")));
  expect(await loadNeeds("token")).toBeNull();
  for (const bad of [new Response("unauthorized", { status: 401 }), new Response("not json"), Response.json({ needs: { count: 3 } }), Response.json(null)]) {
    answer(async () => bad);
    expect(await loadNeeds("token")).toBeNull();
  }
});

test("a good read gives the entries, with the token in a header only", async () => {
  const asked = answer(async () => Response.json({ notes, asks }));
  expect(await loadNeeds("token")).toEqual({ notes, asks });
  expect(asked).toEqual([{ url: "/api/status?part=needs", init: { headers: { "X-Himmel-Token": "token" }, cache: "no-store" } }]);
});

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; className = ""; onclick?: () => void; onchange?: () => void; value = ""; href = "";
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  replaceChildren(...kids: (El | string)[]) { this.children = kids; }
  setAttribute() {}
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  all(tag: string): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(c.tag === tag ? [c] : []), ...c.all(tag)])); }
  press(label: string) {
    const b = this.all("button").find((x) => x.textContent === label);
    if (!b?.onclick) throw new Error(`no button "${label}"`);
    b.onclick();
  }
}
const kept = () => {
  const map = new Map<string, string>();
  return { getItem: (k: string) => map.get(k) ?? null, setItem: (k: string, v: string) => void map.set(k, v) };
};
const page = globalThis as unknown as { document: unknown };
const realDocument = page.document;
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { page.document = realDocument; });
const lines = (el: El) => el.all("li").map((l) => l.textContent);

test("the panel lists open and resolved entries", () => {
  const storage = kept();
  let changes = 0;
  const p = bellPanel(notes, storage, () => { changes++; }) as unknown as El;
  expect(lines(p)).toHaveLength(3);
  expect(lines(p)[0]).toContain("1 open pull request has failing checks");
  p.press("Resolve");
  expect(changes).toBe(1);
  expect(lines(p)).toHaveLength(2);
  expect(ids(openNotes(notes, storage))).toEqual(ids(notes.slice(1)));
  p.press("Resolved · 1");
  expect(lines(p)).toHaveLength(1);
  expect(lines(p)[0]).toContain("1 open pull request has failing checks");
  p.press("Bring back");
  expect(changes).toBe(2);
  expect(ids(openNotes(notes, storage))).toEqual(ids(notes));
  expect(p.textContent).toContain("Nothing resolved yet.");
  p.press("Open · 3");
  expect(lines(p)).toHaveLength(3);
});

test("a resolved entry says when it is no longer true, or has changed since", () => {
  const storage = kept();
  storage.setItem(KEY, JSON.stringify({ gone: { text: "An old entry", ts: 1 }, [notes[0].id]: { text: "2 open pull requests have failing checks", ts: 2 } }));
  const p = bellPanel(notes, storage, () => {}) as unknown as El;
  p.press("Resolved · 2");
  expect(lines(p)[0]).toContain("changed since, so it is open again");
  expect(lines(p)[1]).toContain("no longer true");
  p.press("Open · 3");
});

test("the four view settings are kept, and a broken record falls back to the defaults", () => {
  const storage = kept(), plain = { look: "fill", bar: "row", pct: false, per: 0 };
  expect(viewSettings(storage)).toEqual(plain);
  const p = settingsPanel(storage, () => {}) as unknown as El;
  p.press("Heat");
  p.press("Its column");
  p.press("Percent");
  const [per] = p.all("select");
  per.value = "50";
  per.onchange!();
  expect(viewSettings(storage)).toEqual({ look: "heat", bar: "col", pct: true, per: 50 });
  for (const bad of ["null", "[]", "not json", '{"look":"<img>","per":7,"pct":"yes","bar":1}']) {
    storage.setItem("himmel-status-view", bad);
    expect(viewSettings(storage)).toEqual(plain);
  }
});

test("Needs you lists what waits for the operator, or says that nothing does", () => {
  const p = needsPage(asks, Date.parse("2026-01-15T12:00:00Z")) as unknown as El;
  expect(lines(p)).toHaveLength(1);
  expect(p.textContent).toContain("Keep reports for a yearConfirm that a report from last January still opensDue 12 Jan, 3 days late");
  for (const [due, words] of [["2026-01-15", "Due 15 Jan, today"], ["2026-01-14", "Due 14 Jan, 1 day late"], ["2026-01-16", "Due 16 Jan"], ["soon", ""]]) {
    expect((needsPage([{ id: "a", key: null, text: "Look", due }], Date.parse("2026-01-15T12:00:00Z")) as unknown as El).textContent).toBe(`Look${words}`);
  }
  expect(p.all("a").map((a) => a.href)).toEqual(["#/status?t=PROJ-7"]);
  const none = needsPage([]) as unknown as El;
  expect(none.textContent).toContain("Nothing waits for you.");
  expect(none.all("a").map((a) => a.href)).toEqual(["#/board"]);
});

test("the module stays alone, because /agui/ bundles it without the Status page and its stylesheet", () => {
  const src = readFileSync(join(import.meta.dir, "../public/status-notes.js"), "utf8");
  expect(src).not.toMatch(/^\s*import\b|\bimport\(/m);
  const shared = ["w21-seg", "w21-btn", "w21-chip", "w21-panel", "w21-prog", "w21-crumbs", "w21-scroll", "w21-note"];
  for (const name of src.match(/\bw21-[a-z0-9-]+/g) ?? []) expect(shared).toContain(name);
});
