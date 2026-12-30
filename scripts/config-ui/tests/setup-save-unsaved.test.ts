// Promise: saving one Setup secret wipes what was typed into the other secret fields, or reads plain saved when its audit line was not written
import { test, expect, afterEach } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const APP_IMPORT_STUBS: Record<string, unknown> = {
  renderInventory: () => "", renderTriage: () => "", renderHeader: () => "", renderProbe: () => "", reviewGateDraft: () => [],
  renderHealth: () => "", verdict: () => ({ cls: "off", word: "No data" }), parseView: () => ({ mode: "project", project: null, tab: "broken", row: null }), projectVerdict: () => ({ word: "All clear" }), chiefLiveFor: () => undefined,
  renderToolHealth: () => "", toolHealthLoader: () => ({}), toolHealthHref: () => "",
  boardRefreshDue: () => false, driftSince: () => null, placeRows: () => () => {}, renderBoard: () => "", pinsFromSearch: () => [], searchWithPins: () => "", togglePin: () => ({ pins: [], msg: "" }),
  renderWorkflow: () => "", parseWorkflowRoute: () => null, renderCost: () => "", renderSoaks: () => "", renderJudges: () => "", statusPage: () => ({ render: () => "", mount: () => () => {}, load: async () => {} }), newAsks: () => [], loadNeeds: async () => null, bellPanel: () => null, settingsPanel: () => null, sizeBars: () => {}, barControls: () => ({ set() {}, read() {}, stop() {} }), openArea: () => {}, scrollLinks: () => {}, renderAgentSetup: () => "",
  apiRolesDraft: () => null, render: () => "",
  renderShift: () => "",
  renderReport: () => "", reportBar: () => "",
  fleetDot: () => ({ cls: "off", title: "" }), healthDot: () => ({ cls: "off", title: "" }), navLinks: () => [], parseLanding: () => null, railMarkup: () => "",
  STALE_LINK: "", applyTheme: () => "dark", storedTheme: () => "dark", themeStorage: () => null, toggleTheme: () => "dark", landingPage: (p) => p,
};

const restores: (() => void)[] = [];
afterEach(() => { while (restores.length) restores.pop()!(); });

type Field = { dataset: { secret: string }; value: string; defaultValue: string; selectionStart: number; selectionEnd: number; focus(): void; setSelectionRange(): void };
const field = (name: string, value = ""): Field => ({ dataset: { secret: name }, value, defaultValue: "", selectionStart: 0, selectionEnd: 0, focus() {}, setSelectionRange() {} });

async function page(reply: (body: { name: string; op: string }) => { ok: boolean; status: number; json: Record<string, unknown> }) {
  const src = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8")
    .replace(/^import .*$/gm, "").concat("\nglobalThis.__save = saveSecret;\nglobalThis.__msgs = () => setupMsgs;\nglobalThis.__seed = (s) => { setup = s; };\n");
  let live: Field[] = [];
  const names = ["JIRA_EMAIL", "JIRA_API_TOKEN", "JIRA_PROJECT_KEY"];
  const el = () => ({ textContent: "", innerHTML: "", hidden: false, focus() {}, setSelectionRange() {} });
  const main = { ...el(), set innerHTML(_v: string) { live = names.map((n) => field(n)); }, get innerHTML() { return ""; } };
  const g = globalThis as Record<string, unknown>;
  const stubs = {
    ...APP_IMPORT_STUBS,
    document: {
      querySelector: (q: string) => { const m = /^input\[data-secret="([^"]+)"\]$/.exec(q); return m ? live.find((f) => f.dataset.secret === m[1]) ?? null : q === "#main" ? main : el(); },
      querySelectorAll: (q: string) => (q.startsWith("input[data-secret]") ? live : []),
      getElementById: el, activeElement: null, addEventListener() {},
    },
    location: { hash: "#/config?tile=secrets", pathname: "/", search: "", host: "x" }, history: { replaceState() {} },
    fetch: (url: string, init?: { body?: string }) => {
      if (url !== "/api/setup/secret") return new Promise(() => {});
      const r = reply(JSON.parse(init!.body!));
      return Promise.resolve({ ok: r.ok, status: r.status, json: async () => r.json });
    },
  };
  const before = Object.keys({ ...stubs, __save: 0, __msgs: 0, __seed: 0 }).map((n) => [n, n in g, g[n]] as const);
  restores.push(() => { for (const [n, had, v] of before) { if (had) g[n] = v; else delete g[n]; } });
  Object.assign(g, stubs);
  new Function("setInterval", src)(() => 0);
  await new Promise((r) => setTimeout(r, 20));
  (g.__seed as (s: unknown) => void)({ secrets: names.map((name) => ({ name, collect: "file", status: "not-set", feature: "core" })) });
  live = names.map((n) => field(n));
  return {
    fields: () => live,
    save: (name: string) => { const f = live.find((x) => x.dataset.secret === name)!; return (g.__save as (n: string, op: string, i: Field) => Promise<void>)(name, "set", f); },
    msgs: () => (g.__msgs as () => Record<string, string>)(),
  };
}

test("saving one secret keeps what was typed into the other secret fields", async () => {
  const p = await page(() => ({ ok: true, status: 200, json: { name: "JIRA_EMAIL", status: "set" } }));
  p.fields()[0].value = "me@example.com";
  p.fields()[1].value = "typed-not-saved-yet";
  p.fields()[2].value = "PROJ";
  await p.save("JIRA_EMAIL");
  const by = Object.fromEntries(p.fields().map((f) => [f.dataset.secret, f.value]));
  expect(by).toEqual({ JIRA_EMAIL: "", JIRA_API_TOKEN: "typed-not-saved-yet", JIRA_PROJECT_KEY: "PROJ" });
  expect(p.msgs().JIRA_EMAIL).toBe("saved");
});

test("a save whose audit line could not be written says so on that row, and the secret still reads saved", async () => {
  const p = await page(() => ({ ok: true, status: 200, json: { name: "JIRA_EMAIL", status: "set", audit: "failed" } }));
  p.fields()[0].value = "me@example.com";
  await p.save("JIRA_EMAIL");
  expect(p.msgs().JIRA_EMAIL).toMatch(/^saved\b/);
  expect(p.msgs().JIRA_EMAIL).toMatch(/audit/i);
  expect(p.msgs().JIRA_EMAIL).toMatch(/not (?:written|recorded|logged)|fail/i);
});

test("a save whose audit line was written says plain saved", async () => {
  const p = await page(() => ({ ok: true, status: 200, json: { name: "JIRA_EMAIL", status: "set" } }));
  p.fields()[0].value = "me@example.com";
  await p.save("JIRA_EMAIL");
  expect(p.msgs().JIRA_EMAIL).toBe("saved");
});
