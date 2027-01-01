// Promise: the bell counts only ready items not yet seen, Needs you and Fleet health say what was not read, and a failed read never passes for an empty list.
import { test, expect, afterEach, beforeEach } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { barControls, barTools, railMarkup } from "../public/nav.js";
import { bellPanel, fleetHealth, loadNeeds, needsLine, needsPage, newAsks, settingsPanel, viewSettings } from "../public/status-notes.js";
import { REDACTED } from "../../himmelctl/lib/redact.js";
import fixture from "./fixtures/status-model.json";

const SEEN = "himmel-status-seen";
const NOW = Date.parse("2026-01-15T12:00:00Z");
const ask = (id: string, x = {}) => ({ id, key: "PROJ-7", text: `Check ${id}`, due: "2026-01-20", todo: "Send the message", why: "Only your own account can do it.", covers: [], also: [] as string[], ...x });
const needs = (x: Partial<{ asks: ReturnType<typeof ask>[]; notReady: object[]; notes: object[]; owed: object }> = {}) => ({ asks: [], notReady: [], notes: [], owed: { state: "ok" }, ...x });
const ids = (list: { id: string }[]) => list.map((n) => n.id);

const realFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = realFetch; });
const answer = (reply: () => Promise<Response>) => {
  const asked: { url: string; init?: RequestInit }[] = [];
  globalThis.fetch = ((url: string, init?: RequestInit) => { asked.push({ url, init }); return reply(); }) as typeof fetch;
  return asked;
};

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; className = ""; onclick?: () => void; onchange?: () => void; value = ""; href = ""; target = ""; rel = "";
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  replaceChildren(...kids: (El | string)[]) { this.children = kids; }
  setAttribute() {}
  focus() { (page.document as { activeElement: unknown }).activeElement = this; }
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
  return { map, getItem: (k: string) => map.get(k) ?? null, setItem: (k: string, v: string) => void map.set(k, v) };
};
const blocked = { getItem: () => { throw new Error("storage is blocked"); }, setItem: () => { throw new Error("storage is blocked"); } };
const page = globalThis as unknown as { document: unknown };
const realDocument = page.document;
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { page.document = realDocument; });
const lines = (el: El) => el.all("li").map((l) => l.textContent);
const bell = (n: ReturnType<typeof needs> | null, storage: object | null = kept(), onChange = () => {}) => bellPanel(n, storage, onChange, () => NOW) as unknown as El;

test("a seen item leaves the bell, and comes back after a new title, step or date", () => {
  const storage = kept(), one = ask("o1"), two = ask("o2");
  let changes = 0;
  const panel = bell(needs({ asks: [one, two] }), storage, () => { changes++; });
  expect(panel.textContent).toContain("New for you");
  expect(lines(panel)).toEqual(["Check o1Due 20 Jan · PROJ-7Mark as seen", "Check o2Due 20 Jan · PROJ-7Mark as seen"]);
  panel.press("Mark as seen");
  expect([changes, lines(panel)]).toEqual([1, ["Check o2Due 20 Jan · PROJ-7Mark as seen"]]);
  expect(ids(newAsks([one, two], storage, NOW))).toEqual(["o2"]);
  for (const changed of [{ text: "Another title" }, { todo: "Another step" }, { mark: "0123456789abcdef" }, { due: "2026-01-21" }]) expect(ids(newAsks([{ ...one, ...changed }], storage, NOW))).toEqual(["o1"]);
  expect(newAsks([{ ...one, why: "It relaxes a guard.", also: ["x"] }], storage, NOW)).toEqual([]);
  expect([...storage.map.keys()]).toEqual([SEEN]);
});

test("a seen item comes back once when it becomes late", () => {
  const storage = kept(), one = ask("o1", { due: "2026-01-15" });
  bell(needs({ asks: [one] }), storage).press("Mark as seen");
  expect(newAsks([one], storage, NOW)).toEqual([]);
  const later = NOW + 86_400_000;
  expect(ids(newAsks([one], storage, later))).toEqual(["o1"]);
  (bellPanel(needs({ asks: [one] }), storage, () => {}, () => later) as unknown as El).press("Mark as seen");
  expect(newAsks([one], storage, later + 5 * 86_400_000)).toEqual([]);
});

test("without a readable record of seen items, every item is new", () => {
  const items = [ask("o1"), ask("o2")];
  const broken = (value: string | null) => ({ getItem: () => value });
  for (const s of [broken(null), broken("not json"), broken("null"), broken("7"), blocked, null]) expect(ids(newAsks(items, s, NOW))).toEqual(["o1", "o2"]);
  const panel = bell(needs({ asks: items }), blocked);
  panel.press("Mark as seen");
  expect(lines(panel)).toHaveLength(2);
});

test("the panel says in words what it could not read, and never that nothing is new", () => {
  expect(bell(needs()).textContent).toContain("Nothing new for you.");
  const unread = bell(null).textContent;
  expect(unread).toContain("Reading…");
  const failed = bell(needs({ asks: [ask("o1")], owed: { state: "failed", reason: "1 line of the owed ledger cannot be read" } }));
  const partly = bell(needs({ owed: { state: "ok", outsideMissing: true } }));
  expect(failed.all("p")[0].textContent).toBe("This list could not be read. See Fleet health");
  expect(partly.all("p")[0].textContent).toBe("Some places could not be read, so this list may be incomplete. See Fleet health");
  for (const el of [failed, partly]) expect(el.all("a").map((a) => a.href)).toEqual(["/#/status?view=breakdown&health=1"]);
  expect(lines(failed)).toHaveLength(1);
  const empty = bell(needs({ owed: { state: "failed" } }));
  for (const el of [bell(null), failed, partly, empty]) expect(el.textContent).not.toContain("Nothing new for you.");
});

test("the panel holds no line about a missing ledger, items still being prepared or the last good read", () => {
  const left = [{ id: "a", key: "PROJ-1", text: "A", reason: "a step row" }];
  const absent = bell(needs({ notReady: left, owed: { state: "absent" } }));
  expect(absent.all("p").map((p) => p.textContent)).toEqual(["Nothing new for you.", "Seen ones stay in Needs you until they are done. Fleet problems are on the Status page, under Fleet health."]);
  const failed = bell(needs({ asks: [ask("o1")], notReady: left, owed: { state: "failed" } })).textContent;
  expect(failed).not.toMatch(/ledger|preparing|last good read/);
});

test("a failed read gives a failed state, never an empty answer that looks read", async () => {
  const failed = { asks: [], notReady: [], notes: [], owed: { state: "failed" } };
  answer(() => Promise.reject(new TypeError("server unreachable")));
  expect(await loadNeeds("token")).toEqual(failed);
  for (const bad of [new Response("unauthorized", { status: 401 }), new Response("not json"), Response.json({ notes: [], asks: [] }), Response.json(null)]) {
    answer(async () => bad);
    expect(await loadNeeds("token")).toEqual(failed);
  }
});

test("a good read gives all four fields, with the token in a header only", async () => {
  const good = needs({ asks: [ask("o1")] }), asked = answer(async () => Response.json(good));
  expect(await loadNeeds("token")).toEqual(good);
  expect(asked).toEqual([{ url: "/api/status?part=needs", init: { headers: { "X-Himmel-Token": "token" }, cache: "no-store", signal: expect.any(AbortSignal) } }]);
});

test("pending questions deliver asks already received and keep them if a retry fails", async () => {
  const partial = needs({ asks: [ask("o1")], owed: { state: "ok", reading: ["questions"] } });
  const seenPartial: unknown[] = [];
  let calls = 0;
  answer(async () => {
    calls++;
    if (calls === 1) return Response.json(partial);
    return new Response("upstream error", { status: 503 });
  });
  const got = await loadNeeds("token", (x: unknown) => seenPartial.push(x));
  expect(seenPartial).toEqual([partial]);
  expect(got).toEqual(partial);
  answer(async () => Response.json(partial));
  await expect(loadNeeds("token", () => { throw new Error("callback boom"); })).rejects.toThrow("callback boom");
});

const numbers = (html: string) => [/id="w21-bell".*?<\/button>/.exec(html)![0], /id="w21-needs".*?<\/a>/.exec(html)![0]].map((part) => /<b>([^<]*)<\/b>/.exec(part)?.[1] ?? null);

test("13213: without the operator's view there is no bell and no Needs you, and no word about a list", async () => {
  const before = globalThis.fetch;
  globalThis.fetch = (async () => Response.json({ userView: true })) as unknown as typeof fetch;
  try { expect(await loadNeeds("t")).toEqual({ asks: [], notReady: [], notes: [], owed: { state: "off" } }); } finally { globalThis.fetch = before; }
  const html = barTools({ off: true, token: "t" });
  expect(html).toContain("View settings");
  expect(html).not.toMatch(/Needs you|w21-bell|Notifications/);
  expect(barTools({ open: 0, asks: 0, token: "t" })).toMatch(/Needs you/);
});

test("the bar shows a question mark for a failed read, and no number when there is nothing to count", () => {
  expect(numbers(barTools({ open: "?", asks: "?" }))).toEqual(["?", "?"]);
  expect(numbers(barTools({ open: null, asks: null }))).toEqual([null, null]);
  expect(numbers(barTools({ open: 0, asks: 2 }))).toEqual([null, "2"]);
});

function mountBar(storage: ReturnType<typeof kept>) {
  const listen = { addEventListener() {}, removeEventListener() {} };
  let click = (_: object) => {};
  const tools = { addEventListener: (_: string, fn: (e: object) => void) => { click = fn; }, removeEventListener() {}, innerHTML: "", contains: () => false }, pop = { children: [] as El[], replaceChildren(...kids: El[]) { this.children = kids; }, querySelectorAll() { return this.children.flatMap((c) => c.all("button")).filter((b) => b.dataset.seen); } };
  const bell = new El("button");
  page.document = { createElement: (tag: string) => new El(tag), activeElement: null, visibilityState: "hidden", getElementById: (id: string) => (id === "w21-bell" ? bell : null), ...listen };
  const real = { add: globalThis.addEventListener, remove: globalThis.removeEventListener };
  Object.assign(globalThis, { addEventListener() {}, removeEventListener() {} });
  const bar = barControls({ icons: { innerHTML: "" }, tools, pop, storage, token: () => "t", notes: { newAsks, loadNeeds, bellPanel, settingsPanel } });
  const stop = () => {
    bar.stop();
    Object.assign(globalThis, { addEventListener: real.add, removeEventListener: real.remove });
  };
  return { bar, tools, pop, bell, stop, press: (id: string) => click({ target: { closest: () => ({ id }) } }) };
}

test("an open bell panel shows a seen item again when it becomes late, although the answer is the same", () => {
  const realNow = Date.now, storage = kept(), given = needs({ asks: [ask("o1", { due: "2026-01-15" })] }), { bar, tools, pop, stop, press } = mountBar(storage);
  const shown = () => pop.children[0].all("li").map((li) => li.dataset.ask);
  try {
    Date.now = () => Date.parse("2026-01-15T12:00:00Z");
    bar.set(given);
    press("w21-bell");
    pop.children[0].press("Mark as seen");
    bar.set(given);
    expect([numbers(tools.innerHTML), shown()]).toEqual([[null, "1"], []]);
    Date.now = () => Date.parse("2026-01-16T12:00:00Z");
    bar.set(given);
    expect([numbers(tools.innerHTML), shown()]).toEqual([["1", "1"], ["o1"]]);
  } finally {
    Date.now = realNow;
    stop();
  }
});

const DUE = Date.parse("2026-01-15T23:59:00Z"), LATE = Date.parse("2026-01-16T00:00:00Z");
const focused = () => (page.document as { activeElement: unknown }).activeElement;

test("13271: an item that becomes late while the panel is open is drawn again, and one click takes it off the bell", () => {
  for (const redrawn of [true, false]) {
    const realNow = Date.now, given = needs({ asks: [ask("o1", { due: "2026-01-15" })] }), { bar, tools, pop, stop, press } = mountBar(kept());
    try {
      Date.now = () => DUE;
      bar.set(given);
      press("w21-bell");
      expect(lines(pop.children[0])).toEqual(["Check o1Due 15 Jan, today · PROJ-7Mark as seen"]);
      Date.now = () => LATE;
      if (redrawn) {
        bar.set(given);
        expect(lines(pop.children[0])).toEqual(["Check o1Due 15 Jan, 1 day late · PROJ-7Mark as seen"]);
      }
      pop.children[0].press("Mark as seen");
      expect([numbers(tools.innerHTML), lines(pop.children[0])]).toEqual([[null, "1"], []]);
      bar.set(given);
      expect([numbers(tools.innerHTML), lines(pop.children[0])]).toEqual([[null, "1"], []]);
    } finally {
      Date.now = realNow;
      stop();
    }
  }
});

test("13271: the focus stays on the button of its item after a redraw, and goes to the bell when that item is gone", () => {
  const { bar, pop, bell, stop, press } = mountBar(kept()), one = ask("o1"), two = ask("o2"), three = ask("o3");
  const button = (id: string) => pop.children[0].all("li").find((li) => li.dataset.ask === id)!.all("button")[0];
  try {
    bar.set(needs({ asks: [one, two] }));
    press("w21-bell");
    const drawn = pop.children[0], held = button("o2");
    held.focus();
    bar.set(needs({ asks: [one, two] }));
    expect(pop.children[0] === drawn && focused() === held).toBe(true);
    bar.set(needs({ asks: [three, one, two] }));
    expect(focused() === button("o2")).toBe(true);
    bar.set(needs({ asks: [three, one] }));
    expect(focused() === bell).toBe(true);
    button("o1").focus();
    button("o1").onclick!();
    expect(focused() === bell).toBe(true);
  } finally {
    stop();
  }
});

test("13271: the panel says when the browser cannot keep that an item was seen", () => {
  const items = needs({ asks: [ask("o1")] }), words = "This browser could not save that, so the item stays here.";
  const panel = bell(items, blocked);
  expect(panel.textContent).not.toContain(words);
  panel.press("Mark as seen");
  expect(lines(panel)).toHaveLength(1);
  expect(panel.textContent).toContain(words);
  const works = bell(items);
  works.press("Mark as seen");
  expect(works.textContent).not.toContain(words);
});

test("the bar counts from what it was given, and keeps the last good list over a failed read", () => {
  const storage = kept(), { bar, tools, pop, stop, press } = mountBar(storage);
  try {
    expect(numbers(tools.innerHTML)).toEqual([null, null]);
    bar.set(needs({ asks: [ask("o1"), ask("o2")], notes: fixture.model.notes }));
    expect(numbers(tools.innerHTML)).toEqual(["2", "2"]);
    storage.setItem(SEEN, "{}");
    bar.set(needs({ asks: [ask("o1")] }));
    expect(numbers(tools.innerHTML)).toEqual(["1", "1"]);
    bar.set(needs({ owed: { state: "failed" } }));
    expect(numbers(tools.innerHTML)).toEqual(["?", "?"]);
    press("w21-bell");
    expect(pop.children[0].all("li").map((li) => li.dataset.ask)).toEqual(["o1"]);
    expect(pop.children[0].textContent).toContain("This list could not be read. See Fleet health");
    bar.set(needs({ owed: { state: "absent" } }));
    expect(numbers(tools.innerHTML)).toEqual([null, null]);
    bar.set(needs());
    expect(numbers(tools.innerHTML)).toEqual([null, "0"]);
  } finally {
    stop();
  }
});

test("no number stands beside the Status tab or the Shift link", () => {
  const html = railMarkup({ token: "ab", current: "status", layers: { chief: true, maintainer: true }, waiting: 4, needs: 4 });
  expect(html).not.toContain("sh-badge");
});

const card = (n: ReturnType<typeof needs> | null, now = NOW) => needsPage(n, now) as unknown as El;

test("a card gives the title, the step, why it is you, the date and the ticket", () => {
  const p = card(needs({ asks: [ask("o1", { due: "2026-01-12" })] }));
  expect(p.all("article").map((a) => a.textContent)).toEqual(["Check o1What to doSend the messageWhy you: Only your own account can do it.Due 12 Jan, 3 days latePROJ-7"]);
  expect(p.all("a").map((a) => a.href)).toEqual(["#/status?t=PROJ-7"]);
  expect(p.textContent).not.toContain("Also open on this ticket");
  const also = card(needs({ asks: [ask("o1", { also: ["Sign the spec", "Rule on the finding"] })] }));
  expect(also.textContent).toContain("Also open on this ticket: Sign the spec · Rule on the finding");
  for (const [due, words] of [["2026-01-15", "Due 15 Jan, today"], ["2026-01-14", "Due 14 Jan, 1 day late"], ["2026-01-16", "Due 16 Jan"]]) expect(card(needs({ asks: [ask("o1", { due })] })).textContent).toContain(words);
  expect(needsLine(needs({ asks: [ask("o1"), ask("o2")] }))).toBe("2 things only you can do. Each one is ready.");
  expect(needsLine(needs({ asks: [ask("o1")] }))).toBe("1 thing only you can do. It is ready.");
  expect(needsLine(needs())).toBe("");
});

const left = [{ id: "a", key: "PROJ-1", text: "A", reason: "a step row" }, { id: "b", key: "PROJ-2", text: "B", reason: "a step row" }];

const point = (id: string, no: string, x = {}) => ({ ...ask(id), key: null, text: `Point ${id}`, due: "", why: "", todo: "", part: "Now, when awake", no, now: true, ...x });

test("the operator's own list keeps its order, its headings and its numbers, and a line to run has a copy button", async () => {
  const command = "cd ~/work &&\nrun --month", copied: string[] = [], nav = Object.getOwnPropertyDescriptor(globalThis, "navigator");
  const list = needs({ asks: [point("a", "1", { todo: `In a terminal: \`${command.replace("\n", "\u2424")}\`, then say what you see.\u2424It takes a minute.` }), point("b", "2"), point("c", "8a", { part: "Later", now: false })] });
  const el = card(list);
  expect(el.all("h2").map((h) => h.textContent)).toEqual(["Now, when awake", "Later"]);
  expect(el.all("h3").map((h) => h.textContent)).toEqual(["1. Point a", "2. Point b", "8a. Point c"]);
  expect(el.all("p").map((p) => p.textContent)).toEqual(["In a terminal:", "Then say what you see.", "It takes a minute."]);
  expect(el.all("code").map((c) => c.textContent)).toEqual([command]);
  const [copy] = el.all("button"), press = copy.onclick as unknown as () => Promise<void>;
  try {
    Object.defineProperty(globalThis, "navigator", { value: { clipboard: { writeText: async (s: string) => { copied.push(s); } } }, configurable: true });
    await press();
    expect([copied, copy.textContent]).toEqual([[command], "Copied"]);
    Object.defineProperty(globalThis, "navigator", { value: {}, configurable: true });
    await press();
    expect(copy.textContent).toContain("Not copied");
  } finally {
    if (nav) Object.defineProperty(globalThis, "navigator", nav); else delete (globalThis as Record<string, unknown>).navigator;
  }
  expect(needsLine(list)).toBe("2 things you can do now, 1 for later.");
});

test("13885: with a point left out, a list with only later points does not say that there is nothing to do now", () => {
  const asks = [point("c", "8a", { part: "Later", now: false })];
  expect(needsLine(needs({ asks }))).toBe("Nothing to do now, 1 for later.");
  expect(needsLine(needs({ asks, owed: { state: "ok", outsideMissing: true } }))).toBe("");
});

test("a line whose end is missing, with hidden characters or with a masked secret has no copy button and says why", () => {
  const rows: [string, string, string][] = [
    ["Type `ok --one` then `back up --from a --to b…", "back up --from a --to b…", "The end of this line is missing here"],
    ["Type `ok --one` then `echo a \u202E;x mr\u202C \u200Bdone`", "echo a <U+202E>;x mr<U+202C> <U+200B>done", "This line has hidden characters"],
    ["Type `ok --one` then `rm -r a\u00a0b\u3000c`", "rm -r a<U+00A0>b<U+3000>c", "This line has hidden characters"],
    ["Type `ok --one` then `echo a\u034Fb`", "echo a<U+034F>b", "This line has hidden characters"],
    [`Type \`ok --one\` then \`login ${REDACTED}\``, `login ${REDACTED}`, "A secret is hidden in this line"],
    ["Type `ok --one` then `echo \u001b[2K\rdone`", "echo <U+001B>[2K<U+000D>done", "This line has hidden characters"],
  ];
  for (const [todo, shown, why] of rows) {
    const el = card(needs({ asks: [point("a", "1", { todo })] }));
    expect(el.all("code").map((c) => c.textContent)).toEqual(["ok --one", shown]);
    expect(el.all("button")).toHaveLength(1);
    expect(el.textContent).toContain(why);
  }
});

test("a line in double backticks has no copy button, so that no part of it passes for the whole", () => {
  const todo = "Type ``echo `date` > stamp`` then stop";
  const el = card(needs({ asks: [point("a", "1", { todo })] }));
  expect(el.all("button")).toHaveLength(0);
  expect(el.all("code").map((c) => c.textContent)).toEqual([todo]);
  expect(el.textContent).toContain("double backticks");
});

test("only what can be done now is counted in the bar and shown in the bell", () => {
  const list = needs({ asks: [point("a", "1"), point("c", "9", { part: "Later", now: false })] }), { bar, tools, stop } = mountBar(kept());
  try {
    bar.set(list);
    expect(numbers(tools.innerHTML)).toEqual(["1", "1"]);
    expect(ids(newAsks(list.asks, null, NOW))).toEqual(["a"]);
  } finally {
    stop();
  }
});

test("with everything read and no card, the page says that nothing needs you, and no more", () => {
  for (const n of [needs(), needs({ notReady: left }), needs({ owed: { state: "absent" } }), needs({ notReady: left, owed: { state: "absent" } })]) {
    expect(card(n).textContent).toBe("Nothing needs you.");
    expect(card(n).all("a")).toEqual([]);
  }
  expect(card(null).textContent).toBe("Reading…");
});

test("a list that was not read, or not completely, gives one sentence with a link, and keeps its cards", () => {
  const rows: [object, string][] = [
    [{ state: "failed", reason: "The server does not answer." }, "This list could not be read. See Fleet health"],
    [{ state: "ok", outsideMissing: true }, "Some places could not be read, so this list may be incomplete. See Fleet health"],
    [{ state: "absent", outsideMissing: true }, "Some places could not be read, so this list may be incomplete. See Fleet health"],
  ];
  for (const [owed, words] of rows) {
    const empty = card(needs({ notReady: left, owed }));
    expect(empty.textContent).toBe(words);
    expect(empty.all("a").map((a) => a.href)).toEqual(["#/status?view=breakdown&health=1"]);
    const held = card(needs({ asks: [ask("o1")], owed }));
    expect(held.all("p")[0].textContent).toBe(words);
    expect(held.all("article")).toHaveLength(1);
  }
});

test("only the cards of a failed read are marked as old, and a ready item is shown as before", () => {
  const marks = (owed: object) => card(needs({ asks: [ask("o1")], owed })).all("article").map((a) => a.dataset.old);
  expect(marks({ state: "failed" })).toEqual(["1"]);
  expect(marks({ state: "ok", outsideMissing: true })).toEqual([undefined]);
  expect(card(needs({ asks: [ask("o1")], notReady: left })).textContent).toBe("Check o1What to doSend the messageWhy you: Only your own account can do it.Due 20 JanPROJ-7");
  expect(needsLine(needs({ asks: [ask("o1")], owed: { state: "absent" } }))).toBe("1 thing only you can do. It is ready.");
  expect(needsLine(needs({ asks: [ask("o1")], owed: { state: "failed" } }))).toBe("");
});

test("Fleet health says why the list was not read, so the link never opens on nothing", () => {
  const rows: [object, string][] = [
    [{ state: "failed", reason: "1 line of the owed ledger cannot be read." }, "This list could not be read: 1 line of the owed ledger cannot be read."],
    [{ state: "failed" }, "This list could not be read."],
    [{ state: "ok", outsideMissing: true }, "Some places could not be read, so this list may be incomplete."],
  ];
  for (const [owed, words] of rows) {
    const box = health(needs({ owed }));
    expect(lines(box)).toEqual([`${words}Chief acts`]);
    expect(box.all("summary")[0].textContent).toBe("Fleet health 1 thing for the chief. You need to do nothing here. The list may be incomplete.");
  }
});

test("a missing ledger is no point for the chief in Fleet health", () => {
  const box = health(needs({ owed: { state: "absent" } }));
  expect(box.all("summary")[0].textContent).toBe("Fleet health nothing to look at.");
  expect(lines(box)).toEqual([]);
});

const KINDS = ["failing-checks", "sources", "unowned-prs", "expired-holds", "chief-decision", "owed-proofs", "malformed"];
const seven = KINDS.map((id) => ({ id, kind: id, tone: "warn", text: `Line of ${id}`, n: 2, refs: ["PROJ-1", "PROJ-2", "PROJ-3", "PROJ-4", "PROJ-5", "PROJ-6"] }));
const health = (n: ReturnType<typeof needs>) => fleetHealth(n) as unknown as El;

test("Fleet health is one closed line, and holds every bell line and the items that are not ready", () => {
  const left = [{ id: "a", key: "PROJ-8", text: "A", reason: "a step row" }, { id: "b", key: null, text: "Send the form", reason: "its question is closed" }];
  const box = health(needs({ notes: seven, notReady: left }));
  expect([box.tag, (box as unknown as { open?: boolean }).open]).toEqual(["details", undefined]);
  expect(box.all("summary")[0].textContent).toBe("Fleet health 8 things for the chief. You need to do nothing here.");
  expect(lines(box)).toEqual([
    ...KINDS.map((id) => `Line of ${id}PROJ-1, PROJ-2, PROJ-3, PROJ-4 and 2 moreChief acts`),
    "2 items are marked for you, but are not readyPROJ-8. The chief has not written what you should do. Send the form. Its question is already closed.Chief acts",
  ]);
  expect(box.all("a").map((a) => a.href)).toContain("#/status?t=PROJ-8");
  const prs = health(needs({ notes: [{ id: "failing-checks", kind: "failing-checks", tone: "bad", text: "1 open pull request has failing checks", n: 1, refs: ["example/repo#9"] }] }));
  expect(prs.all("a").map((a) => a.href)).toEqual(["https://github.com/example/repo/pull/9"]);
  expect(prs.all("summary")[0].textContent).toBe("Fleet health 1 thing for the chief. You need to do nothing here.");
});

test("an empty Fleet health says so, and an incomplete one says that too", () => {
  expect(health(needs()).textContent).toBe("Fleet health nothing to look at.");
  for (const owed of [{ state: "ok", outsideMissing: true }, { state: "failed" }]) expect(health(needs({ owed })).textContent).toContain("The list may be incomplete.");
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

test("the module stays alone, because /agui/ bundles it without the Status page and its stylesheet", () => {
  const src = readFileSync(join(import.meta.dir, "../public/status-notes.js"), "utf8");
  expect(src).not.toMatch(/^\s*import\b|\bimport\(/m);
  const shared = ["w21-seg", "w21-btn", "w21-chip", "w21-panel", "w21-prog", "w21-crumbs", "w21-scroll", "w21-note"];
  for (const name of src.match(/\bw21-[a-z0-9-]+/g) ?? []) expect(shared).toContain(name);
});
