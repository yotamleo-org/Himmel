#!/usr/bin/env bash
# evidence: a signed-out config UI tab keeps Fleet on the rail and hides Cost and Tool health, and signing in loads GET /api/layers again so Cost and Tool health appear without a reload.
# not-shown: a real browser, the running server's /api/layers answer and login flow, the AG-UI Shell, and the light theme (the real app.js and nav.js run in node against a stubbed page and server)
# mutate: scripts/config-ui/public/app.js::if (r.status === 401) { layers = { fleet: true }; return renderPages(); }
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
ui="$PWD/scripts/config-ui/public"
[ -f "$ui/app.js" ] && [ -f "$ui/nav.js" ] || fail "no config UI sources"
w="$(mktemp -d "${TMPDIR:?}/ev-13003.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
cp "$ui/nav.js" "$w/nav.mjs" || fail "setup: cannot copy nav.js"

cat > "$w/tab.mjs" <<'JS'
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const [app, navFile, timer] = process.argv.slice(2);
const nav = await import(pathToFileURL(navFile));
const fail = (why) => { console.log(`EVIDENCE-CLAIM fails: ${why}`); process.exit(1); };
process.on("uncaughtException", (e) => fail(`the page script threw ${e.name}`));
process.on("unhandledRejection", (e) => fail(`the page script rejected with ${e && e.name}`));

const none = () => "";
let signedIn = false;
let asked = 0;
const clicks = [];
const els = {};
const el = (k) => (els[k] ??= { textContent: "", innerHTML: "", hidden: false, focus() {}, querySelectorAll: () => [], addEventListener() {}, classList: { toggle() {} }, setAttribute() {} });
const reply = (body) => Promise.resolve(signedIn ? { ok: true, status: 200, json: async () => body } : { ok: false, status: 401, json: async () => ({}) });
const layers = { fleet: true, toolhealth: true, cost: true };

Object.assign(globalThis, {
  renderInventory: none, renderTriage: none, renderHeader: none, renderProbe: none, reviewGateDraft: () => [],
  renderHealth: none, verdict: () => ({ cls: "off", word: "No data" }), parseView: () => ({ mode: "project", project: null, tab: "broken", row: null }), projectVerdict: () => ({ word: "All clear" }), chiefLiveFor: () => undefined,
  renderToolHealth: none, toolHealthLoader: () => ({}), toolHealthHref: none,
  boardRefreshDue: () => false, driftSince: () => null, placeRows: () => () => {}, renderBoard: none, pinsFromSearch: () => [], searchWithPins: none, togglePin: () => ({ pins: [], msg: "" }),
  renderWorkflow: none, parseWorkflowRoute: () => null, renderCost: none, renderSoaks: none, renderAgentSetup: none,
  newUi: () => ({ project: null, section: null, draft: {} }), changesOf: () => [], undoOf: () => ({}), saveSettings: async () => ({}), apiRolesDraft: () => null, render: none,
  statusPage: () => ({ render: none, mount: () => () => {}, load: async () => {} }), openNotes: () => [], newAsks: () => [], loadNeeds: async () => null, bellPanel: () => null, settingsPanel: () => null,
  sizeBars: () => {}, barControls: () => ({ set() {}, read() {}, stop() {} }), openArea: () => {}, shareKey: () => {}, scrollLinks: () => {},
  fleetDot: () => ({ cls: "off", title: "" }), healthDot: () => ({ cls: "off", title: "" }),
  navLinks: nav.navLinks, parseLanding: nav.parseLanding, railMarkup: nav.railMarkup, landingPage: nav.landingPage,
  applyTheme: () => "dark", storedTheme: () => "dark", themeStorage: () => null, toggleTheme: () => "dark",
  document: { querySelector: el, querySelectorAll: () => [], getElementById: el, activeElement: null, documentElement: { dataset: {} }, addEventListener: (t, fn) => { if (t === "click") clicks.push(fn); } },
  location: { hash: "", pathname: "/", search: "", host: "x", assign() {} },
  history: { replaceState() {} },
  addEventListener() {},
  fetch: (url) => {
    if (url === "/api/layers") { asked += 1; return reply(layers); }
    if (url === "/api/fleet-token") return reply({ token: "a".repeat(8) });
    return new Promise(() => {});
  },
});

const page = readFileSync(app, "utf8");
const other = new Proxy(() => other, { get: (_, k) => (k === "then" ? undefined : k === Symbol.toPrimitive ? () => "" : other) });
for (const [, names] of page.matchAll(/^import \{([^}]*)\}/gm)) for (const n of names.split(",")) globalThis[n.trim().split(" as ").pop()] ??= other;

const settle = () => new Promise((r) => setTimeout(r, 50));
const rail = () => [...el("#pages").innerHTML.matchAll(/data-page="([^"]+)"/g)].map((m) => m[1]);
const watched = () => ["fleet", "cost", "toolhealth"].map((id) => `${id}=${rail().includes(id) ? "on" : "off"}`).join(" ");

new Function(timer, page.replace(/^import .*$/gm, ""))(() => 0);
await settle();
console.log(`1. signed out -> rail: ${watched()} (layers asked ${asked})`);
if (!rail().includes("fleet")) fail("Fleet left the rail of a signed-out tab");
if (rail().includes("cost") || rail().includes("toolhealth")) fail("a signed-out tab shows Cost or Tool health before the layers are known");

signedIn = true;
const before = asked;
const link = { getAttribute: () => "/agui/" };
for (const fn of clicks) fn({ type: "click", preventDefault() {}, target: { closest: (s) => (s === 'a[href^="/agui/"]' ? link : null) } });
await settle();
console.log(`2. after signing in -> rail: ${watched()} (layers asked ${asked})`);
if (asked <= before) fail("signing in did not load GET /api/layers again");
if (!["fleet", "cost", "toolhealth"].every((id) => rail().includes(id))) fail("the signed-in rail lacks a present page");

console.log("EVIDENCE-CLAIM holds");
process.exit(0);
JS

node "$w/tab.mjs" "$ui/app.js" "$w/nav.mjs" setInterval # t13b-ok: names the timer the page calls at load, which the driver replaces with a no-op
