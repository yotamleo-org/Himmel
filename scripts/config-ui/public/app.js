// thin DOM glue. All markup comes from render.js.
import { renderInventory, renderTriage, renderHeader, renderProbe, reviewGateDraft } from "/render.js";
import { renderHealth, verdict, parseView, projectVerdict, chiefLiveFor } from "/health.js";
import { renderToolHealth, toolHealthLoader, toolHealthHref } from "/tool-health.js";
import { renderCost, sizeBars } from "/cost.js";
import { renderChecks } from "/checks.js";
import { renderSoaks } from "/soaks.js";
import { renderJudges } from "/judges.js";
import { statusPage } from "/status-page.js";
import { bellPanel, loadNeeds, newAsks, settingsPanel } from "/status-notes.js";
import { renderAgentSetup } from "/agent-setup.js";
import { apiRolesDraft, renderConfigure as render } from "/setup.js";
import { changesOf, newUi, saveSettings, undoOf } from "/settings.js";
import { lunaPage } from "/luna-page.js";
import { STALE_LINK, applyTheme, barControls, boardAddress, fleetDot, healthDot, landingPage, navLinks, openArea, parseLanding, railMarkup, scrollLinks, shareKey, storedTheme, themeStorage, toggleTheme } from "/nav.js";

const $ = (s) => document.querySelector(s);
const plainFetch = typeof window === "undefined" ? null : window.fetch;
if (plainFetch) window.fetch = async (...args) => {
  const r = await plainFetch(...args);
  if (r && r.status === 503) r.clone().json().then((j) => showNotReady(j && j.error), () => {});
  showKeyStore(r && r.headers && r.headers.get("x-himmel-key-store"));
  return r;
};
function showKeyStore(state) {
  if (state !== "unread" || $("#key-store-unread")) return;
  const el = document.createElement("div");
  el.id = "key-store-unread"; el.className = "nodata"; el.textContent = "The key store or another secret source could not be read. Values held only there are not hidden on these pages. Check with himmel-secrets status, then reload this page.";
  el.setAttribute("role", "alert");
  document.body.prepend(el);
}
function showNotReady(text) {
  if (typeof text !== "string" || !text.startsWith("not ready yet") || $("#not-ready")) return;
  const el = document.createElement("div");
  el.id = "not-ready"; el.className = "nodata"; el.textContent = text;
  el.setAttribute("role", "alert");
  document.body.prepend(el);
}
const themeStore = themeStorage();
let theme = applyTheme(document.documentElement, storedTheme(themeStore));
let layers, layersGen = 0;
const state = { open: new Set(), bundles: {}, filt: { health: null, kind: null, q: "", problems: false }, plans: {}, vm: null, reviewGate: null, apiRoles: null, fleetCap: null, tile: null };
let feed = null;
let lastProbe = null;

const landing = parseLanding(location.hash);
const TAB_KEY = "himmel.fleet-token";
const keptToken = () => { try { return sessionStorage.getItem(TAB_KEY) || ""; } catch (_) { return ""; } };
const keepToken = (t) => { try { sessionStorage.setItem(TAB_KEY, t); return true; } catch (_) { return false; } };
let token = landing ? landing.token : keptToken();
if (landing) keepToken(token);
async function adoptToken() {
  try {
    const r = await fetch("/api/fleet-token", { cache: "no-store" });
    if (!r.ok) return false;
    const t = (await r.json()).token;
    if (typeof t !== "string" || !/^[\w-]+$/.test(t)) return false;
    token = t;
    keepToken(t);
    return true;
  } catch (_) { return false; }
}
if (landing) history.replaceState(null, "", location.pathname + location.search + "#/" + landing.page + (landing.tile ? "?tile=" + landing.tile : landing.q ? "?" + landing.q : ""));
let fleet = { data: null, error: null };

let health = null;
let projects = null;
let otherFeed = null;
let healthView = { mode: "project", project: null, tab: "broken", row: null, tile: null };
let projectsGen = 0, otherGen = 0;
let vmLoadGen = 0;
let healthGen = 0;
let reviewGateLoadGen = 0, reviewGateSaving = false;
let apiRolesLoadGen = 0, apiRolesSaving = false;
let fleetCapLoadGen = 0, fleetCapSaving = false;
const thGet = (path) => async (q) => {
  const r = await fetch(path + (q ? "?" + q : ""), { headers: { "X-Himmel-Token": token }, cache: "no-store" });
  if (!r.ok) throw new Error(`${path} failed (${r.status})`);
  return r.json();
};
const thPaint = () => { if (currentPage.id === "toolhealth") paint(); };
let th = null;
const thLoaders = () => th || (th = Object.fromEntries([["health", "/api/tool-health"], ["inventory", "/api/tool-inventory"], ["reviewers", "/api/reviewers"]].map(([k, path]) => [k, toolHealthLoader({ get: thGet(path), onChange: thPaint })])));
const thUi = { tab: "overview", filters: {}, tool: null, guard: null, sort: "failed", kind: null, src: null, q: "", group: null, all: false, before: false, sorts: {} };
const TH_TABS = ["overview", "station", "map", "hooks", "reviewers"];
let thQuery = null, thReturn = null;
let setup = null, setupGen = 0;
let remote = null, remoteGen = 0;
const setupMsgs = {};
let session = null;
let sawSession = false;
const NEEDS_LOGIN = "log in to save a secret; what you typed was cleared, type it again after you are back";
const NEEDS_LOGIN_REMOVE = "log in to remove a secret; nothing was removed";
let verify = null;
let pagebarOpen = false;
let costModel = null, costErr = false, costGen = 0;
let agentSetup = null, agentSetupErr = false, agentSetupGen = 0;
const costView = { open: [] };
let checksModel = null, checksErr = false, checksGen = 0;
const checksOpen = new Set();
let soaksModel = null, soaksErr = false, soaksGen = 0;
let settings = null, settingsUi = newUi(), settingsGen = 0, inSetList = false;
const luna = lunaPage({ get: (path) => read(path), post: (path, body) => post(path, body), paint: () => { if (currentPage.id === "config") paint(); } });
let judgesModel = null, judgesGen = 0, judgesEtag = "", judgesReading = false;
const JUDGES_REFRESH_MS = 10_000;
const JUDGES_STEP = 10;
const judgesView = { err: false, open: new Set(), texts: new Map(), shown: { no: 5, yes: 5 }, focused: null };
let statusPageOf = null, linksOf = null;
const PAGES = [
  { id: "config", label: "Configure", needsFeed: false, refreshFeed: true, render: (f) => { inSetList = !!document.activeElement?.closest?.(".set-list"); return withLoginButton(render(f, { tile: state.tile, setup, state, msgs: setupMsgs, verify, remote, settings, settingsUi, guests: [luna.group()].filter(Boolean) })); }, afterPaint: () => { if (inSetList) $(".set-list a[aria-current]")?.focus(); }, onVisit: () => { if (state.tile === "remote") loadRemote(); if (state.tile === "project") { loadSettings(); luna.visit(settingsUi.project); } if (!state.vm || !state.vm.data) loadVm(); if (!state.reviewGate || !state.reviewGate.data) loadReviewGate(); if (!state.apiRoles || !state.apiRoles.data) loadApiRoles(); if (!state.fleetCap || !state.fleetCap.data) loadFleetCap(); loadSetup(); } },
  { id: "health", label: "Health", needsFeed: false, refreshFeed: true, render: (f) => pageBar() + healthPage(f), onVisit: () => { if (!health) loadHealth(); loadProjects(); } },
  { id: "toolhealth", label: "Tool health", needsFeed: false, render: () => toolHealthPage(), onVisit: () => loadToolHealth(), afterPaint: () => thFocusBack() },
  { id: "agentsetup", label: "Agent setup", needsFeed: false, render: () => (agentSetupErr && !agentSetup ? renderAgentSetup({ state: "error", rows: [], sources: [] }) : (agentSetupErr ? `<p class="sub">The scan could not be read just now; this is the last good read.</p>` : "") + renderAgentSetup(agentSetup)), onVisit: () => loadAgentSetup() },
  { id: "cost", label: "Cost", needsFeed: false, render: () => (costErr ? `<p class="sub">The cost could not be read just now${costModel ? "; this is the last good read" : ""}.</p>` : "") + renderCost(costModel, { ...costView, err: costErr }), onVisit: () => loadCost(), afterPaint: () => costMount() },
  { id: "status", label: "Status", needsFeed: false, render: () => statusView().render(), onVisit: () => statusView().load(), afterPaint: () => statusMount() },
  { id: "soaks", label: "Soaks & Rollouts", needsFeed: false, render: () => (soaksErr ? `<p class="sub">The soaks could not be read just now${soaksModel ? "; this is the last good read" : ""}.</p>` : "") + renderSoaks(soaksModel, { err: soaksErr }), onVisit: () => loadSoaks() },
  { id: "checks", label: "Checks", needsFeed: false, render: () => renderChecks(checksModel, { err: checksErr, open: checksOpen }), onVisit: () => loadChecks(), afterPaint: () => checksMount() },
  { id: "judges", label: "Judges", needsFeed: false, render: () => renderJudges(judgesModel, judgesView), onVisit: () => loadJudges(), afterPaint: () => judgesMount() },
];
let unmountPage = null;
let currentPage = PAGES[0];
const probeStatus = () => (lastProbe ? renderProbe(lastProbe) : `<p class="sub" id="status">loading…</p>`);

const OLD_ROUTES = { setup: "secrets", configure: null };
const TILE_IDS = ["project", "secrets", "review", "tracker", "scope", "remote"];

function route() {
  let hash = location.hash;
  const board = /^#\/(?:board|roadmap|kanban)(?:\/([^/?#]+))?\/?(?:\?([^#]*))?$/.exec(hash);
  if (board) {
    hash = boardAddress(board[2] ?? "", board[1]);
    history.replaceState(null, "", location.pathname + location.search + hash);
  }
  if (/^#\/workflow(?![\w-])|^#s-/.test(hash) || (!hash.startsWith("#/") && new URLSearchParams(location.search).has("phase"))) {
    hash = "#/status?view=workflow";
    history.replaceState(null, "", location.pathname + location.search + hash);
  }
  if (/^#\/shift(?![\w-])/.test(hash)) {
    hash = "#/status?view=live";
    history.replaceState(null, "", location.pathname + location.search + hash);
  }
  if (/^#\/report(?![\w-])/.test(hash)) {
    hash = "#/status?view=now";
    history.replaceState(null, "", location.pathname + location.search + hash);
  }
  const m = /^#\/(\w+)(?:\/([^/?#]+))?(?:\?([^#]*))?/.exec(hash) || [];
  const old = Object.hasOwn(OLD_ROUTES, m[1]);
  const id = old ? "config" : m[1];
  currentPage = PAGES.find((p) => p.id === id) || PAGES[0];
  const query = new URLSearchParams(m[3] || "");
  const asked = old ? OLD_ROUTES[m[1]] : query.get("tile");
  state.tile = currentPage.id === "config" && TILE_IDS.includes(asked) ? asked : null;
  settingsUi.section = query.get("set");
  if (currentPage.id === "toolhealth") {
    const q = new URLSearchParams(m[3] || ""), was = thUi.tool;
    thUi.tab = TH_TABS.includes(m[2]) ? m[2] : "overview";
    thUi.filters = Object.fromEntries(["days", "team", "lane", "profile"].map((k) => [k, q.get(k) || ""]).filter(([k, v]) => v && (k !== "days" || v === "7" || v === "30")));
    thUi.tool = q.get("tool");
    thUi.guard = q.get("guard");
    thReturn = was && !thUi.tool ? was : null;
  }
  if (currentPage.id === "health") {
    const was = healthView.project;
    healthView = parseView(m[3]);
    if (healthView.project !== was) { otherFeed = null; otherGen++; }
  }
  if (old || id !== currentPage.id) history.replaceState(null, "", location.pathname + location.search + "#/" + currentPage.id + (state.tile ? "?tile=" + state.tile : ""));
  if (unmountPage) { unmountPage(); unmountPage = null; }
  renderPages();
  loadFleet();
  if (currentPage.onVisit) currentPage.onVisit();
  if (feed || currentPage.needsFeed === false) paint();
  else { $("#main").innerHTML = probeStatus(); $("#nav").innerHTML = ""; }
  if (feed && (currentPage.needsFeed !== false || currentPage.refreshFeed)) refreshFeed();
}
addEventListener("hashchange", route);
route();
const bar = barControls({
  icons: $("#w21-icons"), tools: $("#w21-tools"), pop: $("#w21-pop"), storage: themeStore, token: () => token,
  notes: { newAsks, loadNeeds, bellPanel, settingsPanel }, onStatus: () => currentPage.id === "status",
});
loadLayers(landing ? currentPage.id : null);

function renderPages() {
  const dots = { fleet: fleetDot(fleet.data, fleet.error), health: healthDot(verdict(feed, health)) };
  const left = linksOf === currentPage.id ? $("#pages .w21-links")?.scrollLeft : undefined;
  linksOf = currentPage.id;
  $("#pages").innerHTML = railMarkup({ current: currentPage.id, layers, dots, theme });
  scrollLinks($("#pages .w21-links"), left);
}

async function loadLayers(landedPage) {
  const gen = ++layersGen;
  try {
    const r = await fetch("/api/layers", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (gen !== layersGen) return;
    if (r.status === 401) { layers = { fleet: true }; return renderPages(); }
    if (r.ok) {
      const body = await r.json();
      if (gen !== layersGen) return;
      layers = body;
    }
  } catch (_) { }
  if (gen !== layersGen) return;
  const land = landingPage(currentPage.id, layers);
  if (currentPage.id === landedPage && land !== landedPage) { history.replaceState(null, "", location.pathname + location.search + "#/" + land); route(); return; }
  renderPages();
  if (currentPage.id === "health") paint();
}

function pageBar() {
  if (currentPage.id !== "health") return "";
  const ctl = projectPicker();
  const on = healthView.mode === "all" || (healthView.project && projects && healthView.project !== projects.current) ? 1 : 0;
  const fold = ctl ? `<button type="button" class="pb-fold" aria-expanded="${pagebarOpen}" aria-controls="pb-ctl">Filters (${on} on)</button>` : "";
  return `<div class="pagebar${pagebarOpen ? " open" : ""}" id="pagebar" data-page="${currentPage.id}"${ctl ? "" : " hidden"}>${fold}<div class="pb-ctl" id="pb-ctl">${ctl}</div></div>`;
}

function projectPicker() {
  if (!projects) return "";
  const esc = (x) => String(x).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const sel = healthView.mode === "all" ? "*" : healthView.project || projects.current;
  const word = (p) => (p.checkedAt ? projectVerdict(p.counts.project).word : "not checked");
  const opts = projects.projects.map((p) => `<option value="${esc(p.name)}"${sel === p.name ? " selected" : ""}>${esc(p.name)} · ${word(p)}</option>`).join("");
  return `<label class="picker"><span>Project</span><select id="proj" aria-label="Project"><option value="*"${sel === "*" ? " selected" : ""}>All my projects</option>${opts}</select></label>`;
}

function healthPage(f) {
  if (healthView.project && !projects) return probeStatus();
  const cur = projects && projects.current;
  const other = healthView.project && cur && healthView.project !== cur;
  const fleetLink = navLinks({ here: "console", current: "health", layers }).find((l) => l.id === "fleet");
  const shown = other ? (otherFeed && otherFeed !== "none" ? otherFeed : null) : f;
  const view = { ...healthView, projects, project: healthView.project || cur, foreign: Boolean(other), fleetHref: fleetLink && fleetLink.href, unchecked: Boolean(other) && otherFeed === "none", chief: chiefLive(cur), himmelChief: chiefLive("himmel") };
  const legacy = shown && !other && healthView.mode !== "all" ? renderInventory(shown, state) : "";
  return renderHealth(shown, health, view) + legacy + (!shown && !other && healthView.mode !== "all" ? probeStatus() : "");
}
function chiefLive(project) {
  return project ? chiefLiveFor(fleet.data, project) : undefined;
}
const healthHash = (v) => {
  const q = new URLSearchParams();
  if (v.mode === "all") q.set("view", "all"); else if (v.project) q.set("project", v.project);
  if (v.tab === "all") q.set("tab", "all");
  if (v.row) q.set("row", v.row);
  if (v.tile) q.set("tile", v.tile);
  return "#/health" + (q.size ? "?" + q : "");
};
async function loadProjects() {
  const gen = ++projectsGen;
  try {
    const r = await fetch("/api/projects", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (r.ok && gen === projectsGen) projects = await r.json();
  } catch (_) { }
  if (gen !== projectsGen) return;
  loadOther();
  renderPages();
  if (currentPage.id === "health") paint();
}
async function loadOther() {
  const p = healthView.project, g = ++otherGen;
  otherFeed = null;
  if (!p || !projects || p === projects.current) return;
  try {
    const r = await fetch("/api/feed?project=" + encodeURIComponent(p), { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    const j = r.ok ? await r.json() : "none";
    if (g === otherGen) { otherFeed = j; if (currentPage.id === "health") paint(); }
  } catch (_) { if (g === otherGen) { otherFeed = "none"; if (currentPage.id === "health") paint(); } }
}

async function loadFleet() {
  try {
    const r = await fetch("/api/agui/fleet", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    fleet = r.ok ? { data: await r.json(), error: null } : { data: null, error: r.status === 401 ? (token ? STALE_LINK : "the token was refused") : `the server answered ${r.status}` };
  } catch (_) { fleet = { data: null, error: "server unreachable" }; }
  renderPages();
  if (currentPage.id === "health" && (feed || otherFeed)) paint();
}

function paint() {
  const buildOpen = $("#top details")?.open;
  const focusBuild = document.activeElement === $("#top summary");
  const keep = document.activeElement && document.activeElement.id === "q" ? document.activeElement.selectionStart : null;
  const focusK = document.activeElement && document.activeElement.matches && document.activeElement.matches(".row-head") ? document.activeElement.dataset.k : null;
  const focusB = document.activeElement && document.activeElement.matches && document.activeElement.matches(".bhead") ? document.activeElement.dataset.b : null;
  const focusRg = document.activeElement && document.activeElement.matches && document.activeElement.matches("[data-rg]") ? { rg: document.activeElement.dataset.rg, slug: document.activeElement.dataset.slug } : null;
  const focusT = document.activeElement && document.activeElement.matches && document.activeElement.matches("button.tile") ? document.activeElement.dataset.tile : null;
  const focusP = document.activeElement && document.activeElement.matches && document.activeElement.matches("button.dr") ? document.activeElement.dataset.phase : null;
  const focusJ = currentPage.id === "judges" ? captureJudgesFocus() : null;
  if (currentPage.id === "judges") judgesView.focused = focusJ?.id ?? null;
  const setupOpen = [...document.querySelectorAll("#main details[data-setup][open]")].map((d) => d.dataset.setup);
  const typing = [...document.querySelectorAll("input[data-secret],input[data-path],input[data-account]")].map((i) => ({ sel: ["secret", "path", "account"].map((a) => (i.dataset[a] !== undefined ? `input[data-${a}="${i.dataset[a]}"]` : "")).find(Boolean), value: i.value, edited: i.value !== i.defaultValue, had: i === document.activeElement, from: i.selectionStart, to: i.selectionEnd }));
  if (unmountPage) { unmountPage(); unmountPage = null; }
  try { $("#main").innerHTML = currentPage.render(feed); } finally { if (currentPage.id === "judges") judgesView.focused = null; }
  if (currentPage.afterPaint) unmountPage = currentPage.afterPaint();
  for (const d of document.querySelectorAll("#main details[data-setup]")) if (setupOpen.includes(d.dataset.setup)) d.open = true;
  for (const t of typing) { const i = document.querySelector(t.sel); if (i) { if (t.edited) i.value = t.value; if (t.had) { i.focus(); i.setSelectionRange(t.from, t.to); } } }
  $("#nav").innerHTML = "";
  $("#top").innerHTML = renderHeader(feed) + loginBadge();
  const buildDetails = $("#top details");
  if (buildOpen && buildDetails) buildDetails.open = true;
  if (focusBuild) $("#top summary")?.focus();
  renderPages();
  $("#where").textContent = `${location.host} · ${feed && feed.target ? feed.target.scope : "?"} scope`;
  if (focusK !== null) { for (const h of document.querySelectorAll(".row-head")) if (h.dataset.k === focusK) { h.focus(); break; } }
  if (focusB !== null) { for (const h of document.querySelectorAll(".bhead")) if (h.dataset.b === focusB) { h.focus(); break; } }
  if (focusRg !== null) { for (const c of document.querySelectorAll("[data-rg]")) if (c.dataset.rg === focusRg.rg && c.dataset.slug === focusRg.slug) { c.focus(); break; } }
  if (focusT !== null) { for (const t of document.querySelectorAll("button.tile")) if (t.dataset.tile === focusT) { t.focus(); break; } }
  if (focusP !== null) { for (const b of document.querySelectorAll("button.dr")) if (b.dataset.phase === focusP) { b.focus(); break; } }
  if (focusJ) restoreJudgesFocus(focusJ);
  if (keep !== null) { const q = $("#q"); q.focus(); q.setSelectionRange(keep, keep); }
}

function setStatus(t) { const el = $("#status"); if (el) el.textContent = t; else toast(t); }

function toast(t) {
  const el = $("#toast");
  el.textContent = t; el.hidden = false;
  clearTimeout(toast.t);
  toast.t = setTimeout(() => { el.hidden = true; }, 2600);
}

let readOnly = false;
const WRITE_CONTROLS = [
  '[data-act="plan"]', '[data-act="run"]', '[data-act="consent"]', '[data-act="vm-save"]', '[data-act="review-gate-save"]', '[data-act="role-toggle"]', '[data-act="roles-save"]',
  '[data-luna="save"]', '[name^="luna-"]', '[data-power]', '[data-act="settings-save"]', '[data-act="settings-undo"]', '[data-setting]',
  '[data-act="setup-remove"]', '[data-act="setup-verify"]', '[data-act="rebuild-stale"]',
  '[data-vm]', '[data-fc]', '[data-rg]',
  'form[data-setup-form] :is(input,button)', 'form[data-path-form] :is(input,button)', 'form[data-account-form] :is(input,button)', 'form[data-tg-form] :is(input,button)',
].join(",");
function lockWrites() {
  for (const el of document.querySelectorAll(WRITE_CONTROLS)) el.disabled = true;
}
async function loadMode() {
  let readOnlyNow = false;
  try {
    const r = await fetch("/api/mode", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (r.status === 401) session = false;
    if (!r.ok) { if (session === false && (feed || currentPage.needsFeed === false)) paint(); return; }
    readOnlyNow = (await r.json()).readOnly === true;
    const held = r.headers.get("X-Himmel-Session");
    session = readOnlyNow || held === null ? null : held === "1";
    if (session === true) sawSession = true;
  } catch (_) { return; }
  if (feed || currentPage.needsFeed === false) paint();
  if (!readOnlyNow) return;
  readOnly = true;
  $("#read-only-banner").hidden = false;
  document.body.dataset.readOnly = "1";
  lockWrites();
  new MutationObserver(lockWrites).observe($("#main"), { childList: true, subtree: true });
}
loadMode();
function repaintForToken() { loadLayers(); bar.read(); renderPages(); if (feed || currentPage.needsFeed === false) paint(); }
if (!landing) adoptToken().then((ok) => { if (ok) repaintForToken(); });
shareKey(() => token, (key) => { if (keepToken(key)) location.reload(); });

function loginHref() { return "/login?next=" + encodeURIComponent(location.pathname + location.search + location.hash); }
function loginBadge() {
  if (session === null) return "";
  return `<div id="login-state"><span class="k">login</span> ${session ? `logged in · <button class="btn" type="button" data-act="logout">Log out</button>` : `not logged in · <a class="btn" href="${loginHref()}" target="_blank" rel="noopener">Log in</a>`}</div>`;
}
async function logout() {
  const { ok, j } = await post("/api/logout", {});
  session = false;
  token = "";
  try { sessionStorage.removeItem(TAB_KEY); } catch (_) {}
  repaintForToken();
  if (!ok) setStatus(j.error);
  loadMode();
}
function withLoginButton(html) { return [NEEDS_LOGIN, NEEDS_LOGIN_REMOVE].reduce((h, m) => h.split(`role="status">${m}</span>`).join(`role="status">${m} <a class="btn primary" href="${loginHref()}" target="_blank" rel="noopener">Log in</a></span>`), html); }

async function read(path) {
  try { const r = await fetch(path, { headers: { "X-Himmel-Token": token }, cache: "no-store" }); return { ok: r.ok, j: await r.json() }; }
  catch (_) { return { ok: false, j: { error: "the server gave no answer" } }; }
}

async function post(path, body) {
  if (readOnly) return { ok: false, status: 403, j: { error: "read-only: this config UI was started with --read-only" } };
  let r;
  try { r = await fetch(path, { method: "POST", headers: { "X-Himmel-Token": token, "Content-Type": "application/json" }, body: JSON.stringify(body) }); }
  catch (_) { return { ok: false, status: 0, j: { error: `${path} unreachable (is the server still running?)` } }; }
  let j = {};
  try { j = await r.json(); } catch (_) { j = { error: `${path} failed (${r.status})` }; }
  return { ok: r.ok, status: r.status, j };
}

async function fetchFeed(onWait, force) {
  for (let first = true; ; first = false) {
    const r = await fetch(force && first ? "/api/feed?refresh=1" : "/api/feed", { headers: { "X-Himmel-Token": token } });
    if (r.status !== 202) return r;
    let j = {};
    try { j = await r.json(); } catch (_) { }
    lastProbe = j;
    onWait(j);
  }
}

let feedGen = 0;
async function loadFeed(force) {
  const gen = ++feedGen;
  const say = (j) => {
    const s = Math.round((j.elapsedMs || 0) / 1000), p = j.progress;
    return p ? `re-probing ${p.source} (${p.i} of ${p.n})… ${s}s` : `re-probing… ${s}s`;
  };
  try {
    const r = await fetchFeed((j) => { if (gen === feedGen) toast(say(j)); }, force);
    if (r.ok) { const f = await r.json(); if (gen === feedGen) { feed = f; paint(); if (currentPage.id === "health") loadProjects(); } }
    else if (gen === feedGen) toast(`re-probe failed (${r.status})`);
  } catch (_) { if (gen === feedGen) toast("re-probe failed: server unreachable"); }
}

async function refreshFeed() {
  if (!feed) return;
  const gen = feedGen;
  try {
    const r = await fetch("/api/feed", { headers: { "X-Himmel-Token": token } });
    if (r.status !== 200) return;
    const f = await r.json();
    if (gen !== feedGen || !feed) return;
    const fresh = f.generatedAt !== feed.generatedAt, health = currentPage.id === "health";
    if (fresh) feed = f;
    if (fresh || health) paint();
    if (fresh && health) loadProjects();
  } catch (_) { }
}
document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") refreshFeed(); });

const vmDraft = (d) => ({ mode: d.mode, ssh: (d.remote && d.remote.ssh) || "", port: d.remote && d.remote.port !== undefined ? String(d.remote.port) : "", identity: (d.remote && d.remote.identity) || "" });
async function loadVm() {
  const gen = ++vmLoadGen;
  state.vm = { data: null, error: null };
  try {
    const r = await fetch("/api/vm", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    const j = await r.json();
    if (gen !== vmLoadGen) return;
    state.vm = r.ok ? { data: j, error: null, draft: vmDraft(j) } : { data: null, error: j.error || `vm setting failed (${r.status})` };
  } catch (_) { if (gen !== vmLoadGen) return; state.vm = { data: null, error: "vm setting: server unreachable" }; }
  if (currentPage.id === "config") paint();
}
let vmSaving = false;
async function saveVm() {
  const d = state.vm && state.vm.draft;
  if (!d || vmSaving) return;
  vmSaving = true;
  const body = { mode: d.mode };
  if (d.mode === "remote") body.remote = { ssh: d.ssh.trim(), port: d.port.trim(), identity: d.identity.trim() };
  const sent = JSON.stringify(d);
  let res;
  try { res = await post("/api/vm", body); } finally { vmSaving = false; }
  const { ok, j } = res;
  const edited = state.vm.draft && JSON.stringify(state.vm.draft) !== sent;
  state.vm = ok ? { data: j, error: null, draft: edited ? state.vm.draft : vmDraft(j), msg: { ok: true, text: "saved" } } : { ...state.vm, msg: { ok: false, text: j.error || "save failed" } };
  paint();
}

async function loadFleetCap() {
  const gen = ++fleetCapLoadGen;
  state.fleetCap = { data: null, error: null };
  try {
    const r = await fetch("/api/fleet-cap", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    const j = await r.json();
    if (gen !== fleetCapLoadGen) return;
    state.fleetCap = r.ok ? { data: j, error: null, draft: String(j.cap) } : { data: null, error: j.error || `fleet cap failed (${r.status})` };
  } catch (_) { if (gen !== fleetCapLoadGen) return; state.fleetCap = { data: null, error: "fleet cap: server unreachable" }; }
  if (currentPage.id === "config") paint();
}
async function saveFleetCap() {
  const fc = state.fleetCap;
  if (!fc || !fc.data || fleetCapSaving) return;
  fleetCapSaving = true;
  const sent = fc.draft;
  let res;
  try { res = await post("/api/fleet-cap", { cap: sent }); } finally { fleetCapSaving = false; }
  const { ok, j } = res;
  const edited = state.fleetCap && state.fleetCap.draft !== sent;
  state.fleetCap = ok ? { data: j, error: null, draft: edited ? state.fleetCap.draft : String(j.cap), msg: { ok: true, text: edited ? "saved; later edits not saved yet" : "saved" } } : { ...state.fleetCap, msg: { ok: false, text: j.error || "save failed" } };
  paint();
}

async function loadReviewGate() {
  const gen = ++reviewGateLoadGen;
  state.reviewGate = { data: null, error: null };
  try {
    const r = await fetch("/api/review-gate", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    const j = await r.json();
    if (gen !== reviewGateLoadGen) return;
    state.reviewGate = r.ok ? { data: j, error: null, draft: reviewGateDraft(j) } : { data: null, error: j.error || `review gate failed (${r.status})` };
  } catch (_) { if (gen !== reviewGateLoadGen) return; state.reviewGate = { data: null, error: "review gate: server unreachable" }; }
  if (currentPage.id === "config") paint();
}
async function saveReviewGate() {
  const rg = state.reviewGate;
  if (!rg || !rg.draft || reviewGateSaving) return;
  reviewGateSaving = true;
  const sent = JSON.stringify(rg.draft);
  let res;
  try { res = await post("/api/review-gate", { reviewers: rg.draft }); } finally { reviewGateSaving = false; }
  const { ok, j } = res;
  const edited = state.reviewGate && state.reviewGate.draft && JSON.stringify(state.reviewGate.draft) !== sent;
  state.reviewGate = ok ? { data: j, error: null, draft: edited ? state.reviewGate.draft : reviewGateDraft(j), msg: { ok: true, text: edited ? "saved; later edits not saved yet" : "saved" } } : { ...state.reviewGate, msg: { ok: false, text: j.error || "save failed" } };
  paint();
}

async function loadApiRoles(msg) {
  const gen = ++apiRolesLoadGen;
  if (!state.apiRoles || !state.apiRoles.data) state.apiRoles = { data: null, error: null };
  try {
    const r = await fetch("/api/api-roles", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    const j = await r.json();
    if (gen !== apiRolesLoadGen) return;
    state.apiRoles = r.ok ? { data: j, error: null, draft: apiRolesDraft(j), preview: false, msg: msg || null } : { data: null, error: j.error || `role map failed (${r.status})` };
  } catch (_) { if (gen !== apiRolesLoadGen) return; state.apiRoles = { data: null, error: "role map: server unreachable" }; }
  if (currentPage.id === "config") paint();
}
async function saveApiRoles() {
  const ar = state.apiRoles;
  if (!ar || !ar.draft || apiRolesSaving) return;
  apiRolesSaving = true;
  let res;
  try { res = await post("/api/api-roles", ar.draft); } finally { apiRolesSaving = false; }
  if (res.ok) return void loadApiRoles({ ok: true, text: "saved" });
  const errors = Array.isArray(res.j.errors) ? res.j.errors.join(", ") : "";
  state.apiRoles = { ...state.apiRoles, msg: { ok: false, text: errors ? `not saved: ${errors}` : res.j.error || "save failed" } };
  paint();
}
function toggleApiRole(role, letter) {
  const ar = state.apiRoles;
  if (!ar || !ar.draft || apiRolesSaving) return;
  const now = ar.draft[role] || [], next = now.includes(letter) ? now.filter((l) => l !== letter) : [...now, letter].sort();
  if (next.length) ar.draft[role] = next; else delete ar.draft[role];
  ar.msg = null;
  paint();
}

async function loadHealth() {
  const gen = ++healthGen;
  let j;
  try {
    const [r, qr, rr] = await Promise.all([
      fetch("/api/health", { headers: { "X-Himmel-Token": token } }),
      fetch("/api/bank", { headers: { "X-Himmel-Token": token } }).catch(() => null),
      fetch("/api/rollup", { headers: { "X-Himmel-Token": token } }).catch(() => null),
    ]);
    j = r.ok ? await r.json() : null;
    if (!j) toast(`health sources failed (${r.status})`);
    else {
      if (qr && qr.ok) j.quota = await qr.json().catch(() => undefined);
      if (rr && rr.ok) j.rollup = await rr.json().catch(() => undefined);
    }
  } catch (_) { j = null; toast("health sources: server unreachable"); }
  if (gen !== healthGen) return;
  const gone = { state: "error", reason: "health endpoint unreachable" };
  health = j || { bank: gone, workers: gone, monitoring: { state: "error", reason: "health endpoint unreachable" } };
  if (currentPage.needsFeed === false) paint();
}

async function loadSetup() {
  const gen = ++setupGen;
  let data;
  try {
    const r = await fetch("/api/setup", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    data = r.ok ? await r.json() : { error: `setup failed (${r.status})` };
  } catch (_) { data = { error: "server unreachable" }; }
  if (gen !== setupGen) return;
  const stale = data.error && setup && !setup.error;
  if (!stale) setup = data;
  if (currentPage.id === "config") paint();
  if (stale && currentPage.id === "config") toast(`${data.error}: showing the last read, change a setting or reopen the page to retry`);
}
async function loadSettings() {
  const gen = ++settingsGen;
  let data, again = false;
  try {
    const r = await fetch("/api/settings" + (settingsUi.project ? "?project=" + encodeURIComponent(settingsUi.project) : ""), { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    data = await r.json().catch(() => ({ error: `the settings could not be read (${r.status})` }));
    again = r.status === 503;
    if (r.ok) $("#not-ready")?.remove();
  } catch (_) { data = { error: "server unreachable" }; }
  if (gen !== settingsGen) return;
  settings = data;
  if (currentPage.id === "config") paint();
  if (again) setTimeout(() => { if (gen === settingsGen && currentPage.id === "config") loadSettings(); }, 2_000);
}
async function writeSettings(set, undoing) {
  const before = settings.rows, rows = before.filter((r) => Object.hasOwn(set, r.path));
  Object.assign(settingsUi, { saving: true, error: null, results: null, undo: null }); paint();
  const yes = rows.filter((r) => (r.page.options || []).some((o) => o.ask && o.value === set[r.path])).map((r) => r.path);
  const r = await saveSettings(post, settings.project, set, yes);
  settingsUi.saving = false;
  if (r.error) settingsUi.error = r.error;
  else {
    const done = r.results.filter((x) => x.ok).map((x) => x.path);
    for (const p of done) delete settingsUi.draft[p];
    settings.rows = r.rows;
    const effects = [...new Set(rows.filter((x) => done.includes(x.path) && x.page.effect).map((x) => x.page.effect))];
    Object.assign(settingsUi, { results: r.results, titles: Object.fromEntries(rows.map((x) => [x.path, x.page.title.replace(/\?$/, "")])),
      effect: effects.length ? `It counts from ${effects.join(" and ")} on.` : "", undo: undoing || !done.length ? null : undoOf(before, r.rows, r.results) });
  }
  paint();
}
async function loadRemote() {
  const gen = ++remoteGen;
  let data;
  try {
    const r = await fetch("/api/setup/remote", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    data = r.ok ? await r.json() : { error: `remote setup failed (${r.status})` };
  } catch (_) { data = { error: "server unreachable" }; }
  if (gen !== remoteGen) return;
  remote = data;
  if (currentPage.id === "config") paint();
}
async function runVerify() {
  if (verify && verify.state === "running") return;
  verify = { state: "running" };
  paint();
  const { ok, j } = await post("/api/setup/verify", {});
  verify = ok ? j : { state: "error", error: j.error || "the checks failed" };
  if (currentPage.id === "config") paint();
}
async function saveSecret(name, op, input) {
  const body = { name, op };
  if (input) { if (!input.value) { setupMsgs[name] = "type a value first"; return paint(); } body.value = input.value; input.value = ""; }
  const { ok, status, j } = await post("/api/setup/secret", body);
  const needsLogin = (status === 401 && (!token || sawSession)) || (status === 403 && /^service mode: log in/.test(j.error || ""));
  if (needsLogin) session = false;
  const done = op === "set" ? "saved" : "removed";
  setupMsgs[name] = ok ? (j.audit === "failed" ? `${done}, but the audit log write failed: this change is not recorded in actions.jsonl` : done) : needsLogin ? (op === "set" ? NEEDS_LOGIN : NEEDS_LOGIN_REMOVE) : (j.error || "failed");
  const s = ok && setup && setup.secrets && setup.secrets.find((x) => x.name === name);
  if (s) s.status = j.status;
  paint();
  if (ok && session === false) loadMode();
}

function loadToolHealth(force = false) {
  const { health: toolHealth, inventory: toolInventory, reviewers: toolReviewers } = thLoaders();
  const q = new URLSearchParams(thUi.filters).toString();
  if (force || q !== thQuery || (!toolHealth.state.data && !toolHealth.state.loading)) { thQuery = q; toolHealth.load(q); }
  if (force || (!toolInventory.state.data && !toolInventory.state.loading)) toolInventory.load("");
  if (force || (!toolReviewers.state.data && !toolReviewers.state.loading)) toolReviewers.load("");
}
function thFocusBack() {
  for (const el of document.querySelectorAll(".thbar[data-w]")) el.style.setProperty("--w", `${el.dataset.w}%`);
  for (const el of document.querySelectorAll(".thmap[data-cols]")) el.style.setProperty("--cols", el.dataset.cols);
  const back = thReturn && [...document.querySelectorAll("a[data-tool]")].find((a) => a.dataset.tool === thReturn);
  if (back) { back.focus(); thReturn = null; }
}
function toolHealthPage() {
  const l = thLoaders(), inv = l.inventory.state, rv = l.reviewers.state;
  return renderToolHealth({
    ...l.health.state,
    inventory: inv.data ? (inv.error ? { ...inv.data, stale: inv.error } : inv.data) : inv.error ? { state: "error", reason: inv.error } : null,
    reviewers: rv.data ? (rv.error ? { ...rv.data, stale: rv.error } : rv.data) : rv.error ? { state: "error", reason: rv.error } : undefined,
  }, thUi);
}
async function loadAgentSetup() {
  const gen = ++agentSetupGen;
  try {
    const r = await fetch("/api/agent-setup", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (!r.ok) throw new Error(`the server answered ${r.status}`);
    const m = await r.json();
    if (gen !== agentSetupGen) return;
    agentSetup = m; agentSetupErr = false;
  } catch (_) { if (gen !== agentSetupGen) return; agentSetupErr = true; }
  if (currentPage.id === "agentsetup") paint();
}
async function loadCost() {
  const gen = ++costGen;
  try {
    const r = await fetch("/api/cost", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (!r.ok) throw new Error(`the server answered ${r.status}`);
    const m = await r.json();
    if (gen !== costGen) return;
    costModel = m; costErr = false;
  } catch (_) { if (gen !== costGen) return; costErr = true; }
  if (currentPage.id === "cost") paint();
}
function statusView() {
  statusPageOf ??= statusPage({ get token() { return token; }, onNeeds: (n) => bar.set(n) });
  return statusPageOf;
}
function statusMount() { return statusView().mount(); }
async function loadChecks() {
  const gen = ++checksGen;
  try {
    const r = await fetch("/api/checks", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (!r.ok) throw new Error(`the server answered ${r.status}`);
    const m = await r.json();
    if (gen !== checksGen) return;
    checksModel = m; checksErr = false;
  } catch (_) { if (gen !== checksGen) return; checksErr = true; }
  if (currentPage.id === "checks") paint();
}
/** What is open stays open when the page is drawn again. */
function checksMount() {
  for (const d of document.querySelectorAll("details[data-check]")) d.addEventListener("toggle", () => { checksOpen[d.open ? "add" : "delete"](d.dataset.check); });
}
async function loadSoaks() {
  const gen = ++soaksGen;
  try {
    const r = await fetch("/api/soaks", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (!r.ok) throw new Error(`the server answered ${r.status}`);
    const m = await r.json();
    if (gen !== soaksGen) return;
    soaksModel = m; soaksErr = false;
  } catch (_) { if (gen !== soaksGen) return; soaksErr = true; }
  if (currentPage.id === "soaks") paint();
}
const escSel = (v) => (typeof CSS !== "undefined" && CSS.escape ? CSS.escape(v) : String(v).replace(/["\\]/g, "\\$&"));
const paperSig = (p) => JSON.stringify(p);
let judgesPaperSeq = 0;
const judgesPaperGen = new Map();
const hasJudgePaper = (id) => (judgesModel?.papers ?? []).some((p) => p.id === id);
function captureJudgesFocus() {
  const a = document.activeElement;
  if (!a || !a.matches) return null;
  if (a.matches("details[data-paper] > summary")) {
    const id = a.closest?.("details[data-paper]")?.dataset?.paper ?? a.parentNode?.dataset?.paper;
    return id ? { kind: "summary", id } : null;
  }
  if (a.matches("a[data-jp-board], a[data-jp-jira]")) {
    const id = a.closest?.("article[data-paper-id]")?.dataset?.paperId;
    const attr = a.matches("a[data-jp-board]") ? "data-jp-board" : "data-jp-jira";
    return id ? { kind: "link", id, attr } : null;
  }
  if (a.matches("button[data-jp-more]")) {
    const col = a.dataset?.jpMore;
    return col ? { kind: "more", col } : null;
  }
  return null;
}
function restoreJudgesFocus(f) {
  const sel = f.kind === "summary"
    ? `details[data-paper="${escSel(f.id)}"] > summary`
    : f.kind === "link"
      ? `article[data-paper-id="${escSel(f.id)}"] a[${f.attr}]`
      : `button[data-jp-more="${escSel(f.col)}"]`;
  document.querySelector(sel)?.focus?.({ preventScroll: true });
}
function syncJudgesStatus() {
  if (currentPage.id !== "judges") return;
  const status = document.querySelector("[data-jp-status]");
  if (status) status.textContent = judgesView.err ? "Last good read · retrying" : "Auto-refreshes";
  else paint();
}
async function loadJudges() {
  const gen = ++judgesGen;
  judgesReading = true;
  let needPaint = false, needStatus = false;
  const refetch = [];
  try {
    const headers = { "X-Himmel-Token": token };
    if (judgesModel && judgesEtag) headers["If-None-Match"] = judgesEtag;
    const r = await fetch("/api/judges", { headers, cache: "no-store" });
    if (gen !== judgesGen) return;
    if (r.status === 304) {
      if (judgesView.err) { judgesView.err = false; needStatus = true; }
      const ids = new Set((judgesModel?.papers ?? []).map((p) => p.id));
      for (const id of judgesView.open) if (ids.has(id) && !judgesView.texts.has(id)) refetch.push(id);
    } else {
      if (!r.ok) throw new Error(`the server answered ${r.status}`);
      const m = await r.json();
      if (gen !== judgesGen) return;
      if (m.state === "error") {
        judgesView.err = true;
        if (judgesModel?.state === "ok") { needStatus = true; }
        else { judgesEtag = ""; judgesModel = m; needPaint = true; }
      } else {
        const prevSig = new Map((judgesModel?.papers ?? []).map((p) => [p.id, paperSig(p)]));
        judgesEtag = r.headers?.get?.("ETag") || "";
        judgesModel = m; judgesView.err = false;
        const nextSig = new Map((m.papers ?? []).map((p) => [p.id, paperSig(p)]));
        for (const id of new Set([...judgesView.texts.keys(), ...judgesPaperGen.keys()])) {
          if (!nextSig.has(id) || nextSig.get(id) !== prevSig.get(id)) {
            judgesView.texts.delete(id);
            judgesPaperGen.delete(id);
          }
        }
        for (const id of [...judgesView.open]) {
          if (!nextSig.has(id)) judgesView.open.delete(id);
          else if (!judgesView.texts.has(id)) refetch.push(id);
        }
        needPaint = true;
      }
    }
  } catch (_) {
    if (gen !== judgesGen) return;
    judgesView.err = true;
    if (judgesModel?.state === "ok") needStatus = true;
    else needPaint = true;
  } finally {
    if (gen === judgesGen) judgesReading = false;
  }
  if (needPaint && currentPage.id === "judges") paint();
  else if (needStatus) syncJudgesStatus();
  for (const id of refetch) void loadPaper(id);
}
function judgesMount() {
  const tick = () => { if (document.visibilityState === "visible" && currentPage.id === "judges" && !judgesReading) void loadJudges(); };
  document.addEventListener("visibilitychange", tick);
  const timer = setInterval(tick, JUDGES_REFRESH_MS);
  return () => {
    clearInterval(timer);
    document.removeEventListener("visibilitychange", tick);
  };
}
async function loadPaper(id) {
  const gen = ++judgesPaperSeq;
  judgesPaperGen.set(id, gen);
  let text = null;
  try {
    const r = await fetch("/api/judges/paper?id=" + encodeURIComponent(id), { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (r.ok) text = (await r.json()).text;
  } catch (_) {}
  if (judgesPaperGen.get(id) !== gen) return;
  judgesPaperGen.delete(id);
  if (!hasJudgePaper(id)) return;
  if (text !== null) judgesView.texts.set(id, text);
  const pre = document.querySelector(`details[data-paper="${escSel(id)}"][open] pre`);
  if (pre) pre.textContent = text ?? "The paper could not be read.";
}
document.addEventListener("click", (e) => {
  const more = e.target.closest?.("[data-jp-more]");
  if (more) {
    const col = more.dataset.jpMore;
    if (col === "no" || col === "yes") {
      judgesView.shown[col] = Math.max(judgesView.shown[col] || 5, Number(more.dataset.jpShown) || 0) + JUDGES_STEP;
      paint();
    }
    return;
  }
  const d = e.target.closest?.("details[data-paper] > summary")?.parentNode;
  if (!d) return;
  judgesView.open[d.open ? "delete" : "add"](d.dataset.paper);
});
document.addEventListener("toggle", (e) => {
  const id = e.target.dataset && e.target.dataset.paper;
  if (!id) return;
  if (!e.target.open) { judgesView.open.delete(id); return; }
  judgesView.open.add(id);
  if (judgesView.texts.has(id)) e.target.querySelector("pre").textContent = judgesView.texts.get(id);
  else void loadPaper(id);
}, true);
function costMount() {
  const main = $("#main");
  sizeBars(main);
  const onClick = (e) => {
    const b = e.target.closest && e.target.closest("button.dr");
    const id = b && b.dataset.phase;
    if (!id) return;
    costView.open = costView.open.includes(id) ? costView.open.filter((x) => x !== id) : [...costView.open, id];
    paint();
    const again = [...main.querySelectorAll("button.dr")].find((x) => x.dataset.phase === id);
    if (again) again.focus();
  };
  main.addEventListener("click", onClick);
  return () => main.removeEventListener("click", onClick);
}
document.addEventListener("change", (e) => {
  if (e.target.id === "proj") {
    const v = e.target.value;
    location.hash = v === "*" ?"#/health?view=all" : projects && v === projects.current ? "#/health" : "#/health?project=" + encodeURIComponent(v);
    return;
  }
  if (e.target.matches("[data-settings-project]")) {
    settingsUi = { ...newUi(), project: e.target.value, section: settingsUi.section };
    luna.load(settingsUi.project);
    return void loadSettings();
  }
  if (luna.change(e.target)) {
    const { id, name, value } = e.target;
    return void document.querySelector(id ? `#${id}` : `input[name="${name}"][value="${CSS.escape(value)}"]`)?.focus({ preventScroll: true });
  }
  if (e.target.dataset.setting) {
    settingsUi.open = !!document.querySelector(".save details[open]");
    Object.assign(settingsUi, { results: null, error: null, undo: null }).draft[e.target.dataset.setting] = e.target.value;
    const again = e.target.type === "radio" ? `input[name="${e.target.name}"]:checked` : `input[data-setting="${e.target.dataset.setting}"]`;
    paint();
    return void document.querySelector(again)?.focus();
  }
  const rgf = e.target.dataset.rg, rgd = state.reviewGate && state.reviewGate.draft;
  if (rgf && rgd) {
    const x = rgd.find((y) => y.slug === e.target.dataset.slug);
    if (x) {
      x[rgf] = rgf === "mode" || rgf === "model" || rgf === "effort" ? e.target.value : e.target.checked;
      state.reviewGate.msg = null;
      return rgf === "model" ? undefined : paint();
    }
  }
  if (e.target.dataset.fc === "cap" && state.fleetCap && state.fleetCap.data) { state.fleetCap.draft = e.target.value; state.fleetCap.msg = null; return; }
  if (e.target.dataset.vm === "mode" && state.vm && state.vm.draft) { state.vm.draft.mode = e.target.value; state.vm.msg = null; return paint(); }
  const th = e.target.dataset.th;
  if (th === "src" || th === "sort") { thUi[th] = e.target.value || (th === "sort" ? "failed" : null); return paint(); }
  const name = e.target.dataset.toolFilter;
  if (!name) return;
  location.hash = toolHealthHref({ filters: { ...thUi.filters, [name]: e.target.value } }, { tab: thUi.tab, tool: thUi.tool, guard: thUi.guard });
});

function preview(b) {
  const req ={ action: b.dataset.action, target: b.dataset.target };
  if (b.dataset.value) req.value = b.dataset.value;
  return previewReq(b.dataset.k, req);
}
async function previewReq(k, req) {
  const busy = state.plans[k];
  if (busy && (busy.stage === "loading" || busy.stage === "running")) return;
  state.plans[k] = { stage: "loading" }; paint();
  const { ok, j } = await post("/api/preview", req);
  state.plans[k] = ok ? { stage: "plan", req, typed: "", ...j } : { stage: "error", error: j.error || "preview failed", output: j.output };
  paint();
}

async function run(k) {
  const p = state.plans[k];
  if (!p || p.stage !== "plan") return;
  state.plans[k] = { stage: "running", command: p.command }; paint();
  const { ok, j } = await post("/api/run", { previewId: p.previewId, ...p.req, consent: p.typed });
  state.plans[k] = ok ? { stage: "done", ...j } : { stage: "error", error: j.error || "run failed", output: j.output };
  paint();
  if (ok) { loadFeed(); if (currentPage.id === "config") loadSetup(); }
}
async function createAccount(f) {
  const user = f.querySelector('[data-account="user"]').value;
  const pw = f.querySelector('[data-account="password"]'), again = f.querySelector('[data-account="confirm"]');
  const same = pw.value === again.value, password = pw.value;
  pw.value = ""; again.value = "";
  if (!same) { setupMsgs.account = "the two passwords differ"; return paint(); }
  const { ok, j } = await post("/api/setup/account", { user, password });
  setupMsgs.account = ok ? "login created" : (j.error || "failed");
  paint();
  if (ok) loadSetup();
}
async function saveTelegramGroup(group, id) {
  const { ok, status, j } = await post("/api/setup/telegram-group", { group, id });
  const needsLogin = status === 401 || (status === 403 && /^service mode: log in/.test(j.error || ""));
  if (needsLogin) session = false;
  setupMsgs.telegram = ok ? `saved ${group}; restart the bridge for it to take effect` : needsLogin ? NEEDS_LOGIN : (j.error || "failed");
  if (ok) loadSetup();
  paint();
}
document.addEventListener("submit", (e) => {
  const tg = e.target.closest && e.target.closest("[data-tg-form]");
  if (tg) { e.preventDefault(); return void saveTelegramGroup(tg.dataset.group, tg.querySelector("input").value); }
  const a = e.target.closest && e.target.closest("[data-account-form]");
  if (a) { e.preventDefault(); return void createAccount(a); }
  const pf = e.target.closest && e.target.closest("[data-path-form]");
  if (pf) {
    e.preventDefault();
    const target = pf.dataset.target;
    return void previewReq(`setup|${target}`, { action: "config.paths", target, value: pf.querySelector("input").value });
  }
  const f =e.target.closest && e.target.closest("[data-setup-form]");
  if (!f) return;
  e.preventDefault();
  void saveSecret(f.dataset.name, "set", f.querySelector("input"));
});

function toggleBundle(h) {
  state.bundles[h.dataset.b] = { open: h.getAttribute("aria-expanded") !== "true", rank: Number(h.dataset.rank) };
  paint();
}

for (const type of ["click", "auxclick"]) document.addEventListener(type, (e) => {
  const link = e.target.closest && e.target.closest('a[href^="/agui/"]');
  if (token || !link) return;
  e.preventDefault();
  adoptToken().then((ok) => {
    if (!ok) return setStatus("This tab is not signed in, so Fleet is not available here: log in, then open Fleet again.");
    repaintForToken();
    if (type === "click") {
      location.assign(link.getAttribute("href"));
    } else setStatus("Fleet is ready for this tab: open it again.");
  });
});

const ACTS = {
  logout, "setup-verify": runVerify,
  "settings-save": () => writeSettings(Object.fromEntries(changesOf(settings.rows, settingsUi.draft).map((c) => [c.row.path, c.value]))),
  "settings-undo": () => writeSettings(settingsUi.undo, true),
  "settings-discard": () => { settingsUi = { ...newUi(), project: settingsUi.project, section: settingsUi.section }; paint(); },
};
const TILE_LOADS = { remote: loadRemote, project: loadSettings };
document.addEventListener("click", (e) => {
  const b = e.target.closest("[data-act],[data-f],[data-luna],[data-luna-at],[data-luna-dir],[data-power]");
  if (!b) return;
  if (b.dataset.power && luna.flip(settingsUi.section ?? "luna", b.dataset.power)) return void document.querySelector(`[data-power="${b.dataset.power}"]`)?.focus();
  if (luna.click(b)) return;
  if (b.dataset.act === "refresh-toolhealth") return void loadToolHealth(true);
  if (b.dataset.act && b.dataset.act.startsWith("th-")) return void toolHealthClick(b);
  if (b.dataset.act === "vm-save") return void saveVm();
  if (b.dataset.act === "review-gate-save") return void saveReviewGate();
  if (b.dataset.act === "role-toggle") return void toggleApiRole(b.dataset.role, b.dataset.account);
  if (b.dataset.act === "roles-save") return void saveApiRoles();
  if (b.dataset.act === "roles-preview" && state.apiRoles) { state.apiRoles.preview = true; return void paint(); }
  if (b.dataset.act === "roles-cancel" && state.apiRoles && state.apiRoles.data && !apiRolesSaving) { Object.assign(state.apiRoles, { draft: apiRolesDraft(state.apiRoles.data), preview: false, msg: null }); return void paint(); }
  if (b.dataset.act === "fleet-cap-save") return void saveFleetCap();
  if (b.dataset.act === "reveal") {
    e.stopPropagation();
    const field = b.closest("form").querySelector(`input[data-secret="${b.dataset.reveal}"],input[data-account="${b.dataset.reveal}"]`);
    field.type = field.type === "password" ? "text" : "password";
    const shown = field.type === "text";
    b.textContent = shown ? "hide" : "show";
    b.setAttribute("aria-pressed", String(shown));
    b.setAttribute("aria-label", `${shown ? "Hide" : "Show"} ${b.dataset.reveal}`);
    return;
  }
  if (b.dataset.act === "setup-remove") {
    const field = b.closest("[data-setup-form]")?.querySelector("input");
    if (field) field.value = "";
    return void saveSecret(b.dataset.name, "remove", null);
  }
  if (Object.hasOwn(ACTS, b.dataset.act)) return void ACTS[b.dataset.act]();
  if (b.dataset.act === "rebuild-stale") {
    b.disabled = true;
    return void post("/api/rebuild-stale", {}).then((r) => {
      toast(r.ok ? r.j.note : r.j.error);
      if (r.ok) setTimeout(loadHealth, 15000);
      else b.disabled = readOnly;
    });
  }
  if (b.dataset.act === "remote-refresh") { remote = null; paint(); return void loadRemote(); }
  if (b.dataset.act === "refresh-health") { loadHealth(); loadFleet(); return void loadFeed(true); }
  if (b.dataset.act === "open-config") return void (location.hash = "#/health?row=" + encodeURIComponent(b.dataset.id));
  if (b.dataset.act === "health-tab" || b.dataset.act === "health-row" || b.dataset.act === "health-tile") {
    if (b.dataset.act === "health-tile") healthView.tile = b.getAttribute("aria-expanded") === "true" ? "none" : b.dataset.tile;
    else if (b.dataset.act === "health-tab") healthView.tab = b.dataset.tab;
    else healthView.row = healthView.row === b.dataset.id ? null : b.dataset.id;
    history.replaceState(null, "", location.pathname + location.search + healthHash(healthView));
    return paint();
  }
  if (b.dataset.act === "tile") {
    state.tile = state.tile === b.dataset.tile ? null : b.dataset.tile;
    TILE_LOADS[state.tile]?.();
    history.replaceState(null, "", location.pathname + location.search + "#/config" + (state.tile ? "?tile=" + state.tile : ""));
    return paint();
  }
  if (!feed && currentPage.needsFeed !== false) return;
  if (b.dataset.f) { state.filt[b.dataset.f] = state.filt[b.dataset.f] === b.dataset.v ? null : b.dataset.v; return paint(); }
  if (b.dataset.act === "copy") {
    e.stopPropagation();
    const t = b.dataset.cmd;
    try { navigator.clipboard.writeText(t).then(() => toast("Copied: " + t), () => toast(t)); } catch (_) { toast(t); }
    return;
  }
  if (b.dataset.act === "bundle") return toggleBundle(b);
  if (b.dataset.act === "problems") { state.filt.problems = !state.filt.problems; return paint(); }
  if (b.dataset.act === "plan") { e.stopPropagation(); return void preview(b); }
  if (b.dataset.act === "run") return void run(b.dataset.k);
  if (b.dataset.act === "close") { delete state.plans[b.dataset.k]; return paint(); }
  if (b.dataset.act === "toggle" && !e.target.closest(".slot")) {
    const k = b.dataset.k;
    state.open.has(k) ? state.open.delete(k) : state.open.add(k);
    paint();
  }
});
document.addEventListener("input", (e) => {
  const vf = e.target.dataset.vm;
  if (vf && vf !== "mode" && state.vm && state.vm.draft) { state.vm.draft[vf] = e.target.value; return; }
  if (e.target.dataset.fc === "cap" && state.fleetCap && state.fleetCap.data) { state.fleetCap.draft = e.target.value; state.fleetCap.msg = null; return; }
  if (e.target.dataset.rg === "model" && state.reviewGate && state.reviewGate.draft) {
    const x = state.reviewGate.draft.find((y) => y.slug === e.target.dataset.slug);
    if (x) { x.model = e.target.value; state.reviewGate.msg = null; }
    return;
  }
  if (e.target.id === "q") { state.filt.q = e.target.value; paint(); return; }
  if (e.target.id === "th-q") {
    const at = [e.target.selectionStart, e.target.selectionEnd];
    thUi.q = e.target.value;
    paint();
    const i = $("#th-q");
    if (i) { i.focus(); i.setSelectionRange(at[0], at[1]); }
    return;
  }
  if (e.target.dataset.act === "consent") {
    const p = state.plans[e.target.dataset.k];
    if (!p) return;
    p.typed = e.target.value;
    const btn = e.target.closest(".plan").querySelector('[data-act="run"]');
    if (btn) btn.disabled = p.typed !== p.consent.expect;
  }
});
document.addEventListener("keydown", (e) => {
  if (!feed || e.target.matches("input,select")) return;
  if ((e.key === "Enter" || e.key === " ") && e.target.matches(".bhead")) {
    e.preventDefault();
    return toggleBundle(e.target);
  }
  if ((e.key === "Enter" || e.key === " ") && e.target.matches(".row-head")) {
    e.preventDefault();
    const k = e.target.dataset.k;
    state.open.has(k) ? state.open.delete(k) : state.open.add(k);
    paint();
  }
});

(async () => {
  try {
    const r = await fetchFeed((j) => { const el = $("#status"); if (el) el.outerHTML = renderProbe(j); });
    if (r.status === 401 && token) { const el = $("#stale-link-banner"); el.textContent = `${STALE_LINK}.`; el.hidden = false; }
    if (r.status === 401) { setStatus(token ? `${STALE_LINK}.` : "Not authorised: open the URL printed by `himmelctl ui` (it carries the session token), or log in at /login."); return; }
    if (!r.ok) {
      let why = "";
      try { why = (await r.json()).reason || ""; } catch (_) { }
      setStatus(`Feed failed (${r.status})${why ? ": " + why : ""}. It is not run again for five minutes; reload after that.`);
      return;
    }
    feed = await r.json();
    paint();
  } catch (_) { setStatus("Server unreachable (it exits after 30 min idle)."); }
})();

function toolHealthClick(b) {
  const v = b.dataset.v || null, act = b.dataset.act;
  if (act === "th-kind") thUi.kind = v;
  else if (act === "th-group") thUi.group = thUi.group === v ? null : v;
  else if (act === "th-before") thUi.before = !thUi.before;
  else if (act === "th-all") thUi.all = !thUi.all;
  else if (act === "th-pick") { const same = thUi.src === b.dataset.src && thUi.kind === b.dataset.kind; thUi.src = same ? null : b.dataset.src; thUi.kind = same ? null : b.dataset.kind; }
  else if (act === "th-sort") { const t = b.dataset.table, col = Number(b.dataset.col), was = thUi.sorts[t]; thUi.sorts[t] = { col, desc: !!(was && was.col === col && !was.desc) }; }
  else if (act === "th-rescan") return void thLoaders().inventory.load("rescan=1");
  else if (act === "th-reviewers") return void thLoaders().reviewers.load("");
  else if (act === "th-reset") Object.assign(thUi, { kind: null, src: null, q: "", group: null, all: false, before: false });
  else return;
  paint();
}

document.addEventListener("click", (e) => {
  const b = e.target.closest && e.target.closest(".pb-fold");
  if (!b) return;
  pagebarOpen = !pagebarOpen;
  $("#pagebar").classList.toggle("open", pagebarOpen);
  b.setAttribute("aria-expanded", String(pagebarOpen));
});

document.addEventListener("click", (e) => openArea(e.target));

document.addEventListener("click", (e) => {
  if (!(e.target.closest && e.target.closest("[data-theme-toggle]"))) return;
  theme = toggleTheme(document.documentElement, themeStore);
  renderPages();
  $("#pages [data-theme-toggle]")?.focus();
});
