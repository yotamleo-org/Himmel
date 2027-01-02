// Promise: for each rented service the Status page says what is left of the plan, how long it lasts and when it renews, and a figure that cannot be read is never a zero.
import { test, expect, afterEach, beforeEach } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { boatPlan, instaboxPlan, lasting, machinesReader, readMachines } from "../machines";
import { machineFigures, machineLines } from "../public/status-machines.js";
import { fleetHealth } from "../public/status-notes.js";

const at = (text: string) => Date.parse(text);
const NOW = at("2027-01-08T12:00:00Z");
const BOAT = { planIncluded: { vmHours: 400, vmHoursRemaining: 120, periodEnd: "2027-01-25T12:00:00Z" } };
const INSTABOX = { cost: { allowanceUSD: 100, costUSD: 29, periodStart: "2027-01-01T00:00:00Z", periodEnd: "2027-02-01T00:00:00Z" } };
const boatRow = (x = {}) => ({ name: "Boat", unit: "hours", read: true, left: 120, total: 400, since: "2026-12-25", renews: "2027-01-25", lasts: "2027-01-14", early: 11, ...x });

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; className = "";
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  all(tag: string): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(c.tag === tag ? [c] : []), ...c.all(tag)])); }
}
const page = globalThis as unknown as { document: unknown };
const realDocument = page.document;
const dirs: string[] = [];
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { page.document = realDocument; while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });

test("the last day comes from the average since the plan renewed", () => {
  const plan = { left: 120, total: 400, from: at("2026-12-25T12:00:00Z"), renews: at("2027-01-25T12:00:00Z") };
  expect(lasting(plan, NOW)).toEqual({ left: 120, total: 400, since: "2026-12-25", renews: "2027-01-25", lasts: "2027-01-14", early: 11 });
  expect(lasting({ ...plan, left: 390 }, NOW)).toMatchObject({ lasts: "2027-01-25", early: 0 });
  expect(lasting({ ...plan, left: 400 }, NOW)).toMatchObject({ lasts: "2027-01-25", early: 0 });
  expect(lasting(plan, at("2026-12-28T11:00:00Z"))).toMatchObject({ lasts: null, early: 0 });
  expect(lasting({ ...plan, left: 0 }, at("2026-12-26T12:00:00Z"))).toMatchObject({ lasts: "2026-12-26", early: 30 });
});

test("a figure that is missing or broken is not read, never a zero", () => {
  expect(boatPlan(JSON.stringify(BOAT))).toEqual({ left: 120, total: 400, from: at("2026-12-25T12:00:00Z"), renews: at("2027-01-25T12:00:00Z") });
  expect(boatPlan(JSON.stringify({ planIncluded: { ...BOAT.planIncluded, periodEnd: "2027-03-31T00:00:00Z" } }))?.from).toBe(at("2027-02-28T00:00:00Z"));
  for (const x of [{ vmHoursRemaining: null }, { vmHoursRemaining: undefined }, { vmHours: 0 }, { vmHoursRemaining: -1 }, { periodEnd: "soon" }]) expect(boatPlan(JSON.stringify({ planIncluded: { ...BOAT.planIncluded, ...x } }))).toBeNull();
  for (const text of ["", "{}", "not JSON"]) expect(boatPlan(text)).toBeNull();
  expect(instaboxPlan(JSON.stringify(INSTABOX), '{"allowance":71}')).toMatchObject({ left: 71, total: 100 });
  expect(instaboxPlan(JSON.stringify(INSTABOX), "")).toBeNull();
});

test("only the services of vm.places are asked, and one that fails does not hide the other", async () => {
  const asked: string[] = [];
  const run = (list: { rc: number; out: string }, boat = { rc: 0, out: JSON.stringify(BOAT) }) => async (cmd: string, args: string[]) => {
    asked.push([cmd, ...args].map((x) => x.split("/").pop()).join(" "));
    if (args[1] === "list") return list;
    if (args[1] === "entry") return { rc: 0, out: '{"kind":"instabox","org":"demo"}' };
    return cmd === "boat" ? boat : cmd === "jq" ? { rc: 0, out: '{"allowance":71}' } : { rc: 0, out: JSON.stringify(INSTABOX) };
  };
  const home = mkdtempSync(join(tmpdir(), "machines-"));
  dirs.push(home);
  const env = { HOME: home }, names = (got: { machines: { name: string; read: boolean }[] }) => got.machines.map((m) => [m.name, m.read]);
  expect(names(await readMachines(env, "/repo", run({ rc: 0, out: "boat\ninstabox\n" }), NOW))).toEqual([["Boat", true], ["InstaBox", true]]);
  expect(asked).toContain("instabox usage --org demo --json");
  expect(names(await readMachines(env, "/repo", run({ rc: 0, out: "boat\ninstabox\n" }, { rc: 1, out: "" }), NOW))).toEqual([["Boat", false], ["InstaBox", true]]);
  expect(names(await readMachines(env, "/repo", run({ rc: 0, out: "local-vm\n" }), NOW))).toEqual([]);
  expect(await readMachines(env, "/repo", run({ rc: 2, out: "" }), NOW)).toEqual({ listed: false, machines: [] });
  expect(names(await readMachines(env, "/repo", run({ rc: 3, out: "" }), NOW))).toEqual([]);
  mkdirSync(join(home, ".himmel", "vm", "boat"), { recursive: true });
  writeFileSync(join(home, ".himmel", "vm", "boat", "config.json"), "{}");
  expect(names(await readMachines(env, "/repo", run({ rc: 3, out: "" }), NOW))).toEqual([["Boat", true]]);
});

test("the services are asked once in ten minutes", async () => {
  let clock = NOW, lists = 0;
  const read = machinesReader({ HOME: "/nowhere" }, "/repo", () => clock, async () => { lists++; return { rc: 0, out: "" }; });
  await Promise.all([read(), read()]);
  clock += 599_000;
  await read();
  expect(lists).toBe(1);
  clock += 1_000;
  await read();
  expect(lists).toBe(2);
});

const shown = (machines: object[], needs = {}, listed = true) => {
  const box = fleetHealth({ asks: [], notReady: [], notes: [], owed: { state: "ok" }, ...needs }, machineLines({ listed, machines })) as unknown as El;
  return { closed: box.all("summary")[0].textContent, heading: box.all("h3").map((h) => h.textContent), lines: box.all("li").map((l) => [l.dataset.tone ?? "", ...l.all("span").map((s) => s.textContent), ...l.all("small").map((s) => s.textContent)]) };
};

test("each service has one line with what is left, how long it lasts and when it renews", () => {
  const insta = { ...boatRow({ name: "InstaBox", unit: "dollars", left: 71.53019, total: 100, since: "2027-01-01", renews: "2027-02-01", lasts: "2027-02-01", early: 0 }) };
  expect(shown([boatRow(), insta])).toEqual({
    closed: "Fleet health Boat runs out 11 days before it renews.",
    heading: ["Rented machines"],
    lines: [
      ["warn", "Boat: 120 of 400 hours left", "Lasts until 14 January at the pace since 25 December, 11 days before it renews on 25 January."],
      ["", "InstaBox: $71.53 of $100.00 left", "Lasts past the renewal on 1 February at the pace since 1 January."],
    ],
  });
  expect(shown([insta]).closed).toBe("Fleet health nothing to look at.");
  expect(shown([boatRow({ lasts: null, early: 0 })]).lines).toEqual([["", "Boat: 120 of 400 hours left", "No pace yet: fewer than 3 days counted. Renews 25 January."]]);
  expect(shown([boatRow({ left: 0, early: 1 })])).toMatchObject({ closed: "Fleet health Boat is used up 1 day before it renews.", lines: [["warn", "Boat: 0 of 400 hours left", "Used up. Renews 25 January."]] });
});

test("a figure that cannot be read says so, and without a service nothing is shown", () => {
  expect(shown([{ name: "InstaBox", unit: "dollars", read: false }]).lines).toEqual([["", "InstaBox: what is left cannot be read just now"]]);
  expect(shown([], {}, false)).toMatchObject({ heading: ["Rented machines"], closed: "Fleet health nothing to look at." });
  expect(shown([])).toEqual({ closed: "Fleet health nothing to look at.", heading: [], lines: [] });
});

test("the machines are not counted as things for the chief", () => {
  const notes = [{ id: "sources", kind: "sources", tone: "warn", text: "One source", n: 1, refs: [] }];
  expect(shown([boatRow()], { notes }).closed).toBe("Fleet health 1 thing for the chief. You need to do nothing here. Boat runs out 11 days before it renews.");
});

test("the page asks again at once when it is signed in, and then not for ten minutes", async () => {
  const realFetch = globalThis.fetch, asked: string[] = [];
  let token = "", changes = 0;
  globalThis.fetch = (async (_url: string, init: { headers: Record<string, string> }) => {
    asked.push(init.headers["X-Himmel-Token"]);
    return init.headers["X-Himmel-Token"] ? Response.json({ listed: true, machines: [boatRow()] }) : new Response("unauthorized", { status: 401 });
  }) as unknown as typeof fetch;
  try {
    const figures = machineFigures(() => token, () => { changes++; });
    await figures.read();
    await figures.read();
    expect([asked, changes, figures.lines()]).toEqual([[""], 0, null]);
    token = "signed-in";
    await figures.read();
    await figures.read();
    expect([asked, changes, figures.lines()?.early]).toEqual([["", "signed-in"], 1, "Boat runs out 11 days before it renews."]);
  } finally { globalThis.fetch = realFetch; }
});
