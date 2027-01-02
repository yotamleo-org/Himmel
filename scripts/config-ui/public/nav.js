// the one page list of the config UI (/) and the AG-UI pages (/agui/), so both documents draw
// the same rail. app.js imports it as /nav.js; agui-web bundles it. The session token rides only the
// fragment of a printed URL (#t=<token>): no link drawn here holds it, and no path or query ever does.
export const GROUPS = [
  { id: "project", label: "Project" },
  { id: "chief", label: "Chief" },
  { id: "maintainer", label: "Maintainer" },
  { id: "system", label: "System" },
];
export const AREAS = [
  { id: "status", label: "Status" },
  { id: "configuration", label: "Configuration" },
  { id: "telemetry", label: "Telemetry" },
];
export const PAGES = [
  { id: "status", label: "Status", group: "project", area: "status" },
  { id: "config", label: "Configure", group: "project", area: "configuration" },
  { id: "fleet", label: "Fleet", group: "chief", area: "telemetry" },
  { id: "toolhealth", label: "Tool health", group: "maintainer", area: "telemetry" },
  { id: "cost", label: "Cost", group: "maintainer", area: "telemetry" },
  { id: "health", label: "Health", group: "system", area: "telemetry" },
  { id: "checks", label: "Checks", group: "system", area: "configuration" },
  { id: "judges", label: "Judges", group: "system", area: "telemetry" },
  { id: "agentsetup", label: "Agent setup", group: "system", area: "configuration" },
];
const areaOf = (id) => PAGES.find((p) => p.id === id)?.area ?? "telemetry";
const WORST_FIRST = ["fail", "warn", "off", "ok"];
const LAYERED = ["chief", "maintainer"];
const LANDS = ["status", "config", "health", "toolhealth", "agentsetup", "cost", "checks", "judges"];

export const TILES = ["project", "secrets", "review", "tracker", "scope", "remote"];
const OLD_PAGE = { setup: { id: "config", tile: "secrets" }, configure: { id: "config" }, board: { id: "status", q: "view=breakdown" }, roadmap: { id: "status", q: "view=breakdown" }, kanban: { id: "status", q: "view=breakdown" }, workflow: { id: "status", q: "view=workflow" }, shift: { id: "status", q: "view=live" }, report: { id: "status", q: "view=now" }, soaks: { id: "health" } };

export const STALE_LINK = "This link's key no longer works, usually because the page was restarted after the link was made. To open a new one, run himmelctl ui in a terminal (himmelctl ui --service url if the page runs as a service) and open the address it prints, or log in at /login";
export const DOCS_URL = "https://yotamleo-org.github.io/Himmel/"; // env-literal-ok: link to the public docs site of the product itself
export const DOCS_PATHS = ["/", "/himmelctl/", "/setup/codex/", "/configuration/", "/cadences/", "/internals/enforcement/", "/setup/profiles/"];
export const docsHref = (path) => DOCS_URL + path.replace(/^\//, "");

const frag = (o) => "#" + new URLSearchParams(o).toString();

export function pageHref({ here, id, run, view }) {
  if (id === "fleet") return "/agui/";
  if (id === "run") return "/agui/" + frag({ run });
  return (here === "console" ? "" : "/") + "#/" + id + (view ? "?view=" + view : "");
}

const keyWorks = async (key) => { try { return (await fetch("/api/mode", { headers: { "X-Himmel-Token": key }, cache: "no-store" })).ok; } catch (_) { return false; } };
/** Links hold no key, so a tab without one asks the other open tabs of these pages for theirs. A tab gives only a key that still works. */
export function shareKey(key, take, works = keyWorks) {
  const tabs = new BroadcastChannel("himmel.key"), until = Date.now() + 2000;
  let asking = !key();
  let closed = false;
  const give = async (mine) => { if (mine && await works(mine) && !closed) tabs.postMessage({ key: mine }); };
  tabs.onmessage = ({ data }) => {
    if (data === "ask") { give(key()); return; }
    if (!asking || key() || Date.now() > until || !/^[0-9a-f]+$/.test(data?.key)) return;
    asking = false;
    take(data.key);
  };
  if (asking) tabs.postMessage("ask");
  return () => { closed = true; tabs.close(); };
}

const decodedOrTyped = (s) => { try { return decodeURIComponent(s); } catch (_) { return s; } };

/** Where an old address of the Board leads. */
export function boardAddress(query, version) {
  const p = new URLSearchParams(query), tab = p.get("tab"), at = p.get("at") || p.get("why")?.split(".")[0];
  const v = version ? decodedOrTyped(version) : p.get("v");
  if (tab === "tidy") return "#/health";
  const to = new URLSearchParams({ view: tab === "chains" ? "waves" : "breakdown" });
  if (tab === "nv") to.set("v", "none");
  else if (v && v !== "all") to.set("v", v);
  if (at) to.set("t", at);
  return "#/status?" + to;
}

export const shownPage = (p, { layers } = {}) => !LAYERED.includes(p.group) || !!(layers && layers[p.id]);

export function navLinks({ here, current, run, layers }) {
  const link = (p) => ({ ...p, href: pageHref({ here, id: p.id, run }), current: p.id === current });
  const kept = current === "run" && !layers ? "fleet" : current;
  const shown = PAGES.filter((p) => shownPage(p, { layers }) || (p.id === kept && LAYERED.includes(p.group))).map(link);
  if (run) shown.splice(shown.findLastIndex((p) => p.group === "chief" || p.group === "project") + 1, 0, link({ id: "run", label: "Run", group: "chief", area: "telemetry" }));
  return [...shown, { id: "docs", label: "Docs", group: "system", href: docsHref("/"), current: false, external: true }];
}

export const railItems = (current, layers) =>
  navLinks({ here: "console", current, run: current === "run" ? "run" : null, layers }).map((l) => l.id);

export function railMarkup({ here = "console", current, layers, run, dots = {}, theme = "dark" }) {
  const links = navLinks({ here, current, run, layers });
  const open = areaOf(current);
  const dot = (d) => (d ? `<span class="st-dot ${d.cls}" title="${d.title}"></span>` : "");
  const worst = (area) => links.filter((l) => l.area === area && dots[l.id]).map((l) => dots[l.id]).sort((x, y) => WORST_FIRST.indexOf(x.cls) - WORST_FIRST.indexOf(y.cls))[0];
  const button = ({ id, label }) => `<button type="button" class="w21-area" data-open-area="${id}"${id === open ? ' aria-current="true"' : ""}>${label}${id === open ? "" : dot(worst(id))}</button>`;
  const alone = (l) => l.area && links.filter((x) => x.area === l.area).length === 1;
  const docs = links.filter((l) => l.external);
  const a = (l) => `<a href="${l.href}" data-page="${l.id}"${l.area ? ` data-area="${l.area}"` : ""}${l.current ? ' aria-current="page"' : ""}${l.external ? ' target="_blank" rel="noopener noreferrer"' : ""}${l.area && (l.area !== open || alone(l)) ? " hidden" : ""}>${l.label}${dot(dots[l.id])}</a>`;
  return `<div class="w21-areas" role="group" aria-label="Areas">${AREAS.map(button).join("")}</div>`
    + `<div class="w21-links">${links.filter((l) => !l.external).map(a).join("")}</div><div class="w21-meta">${docs.map(a).join("")}<button type="button" class="theme-toggle" data-theme-toggle aria-pressed="${theme === "light"}">Light theme</button></div>`;
}

export function openArea(target) {
  const b = target.closest?.("[data-open-area]");
  if (b) document.querySelector(`#pages a[data-area="${b.dataset.openArea}"]`)?.click();
}

export function scrollLinks(row, left) {
  if (row) row.scrollLeft = left ?? (row.querySelector?.("[aria-current]")?.offsetLeft ?? 0) - 20;
}

const ICONS = `
<symbol id="emblem" viewBox="0 0 48 48"><path d="M8 33a16 16 0 0 1 32 0" fill="none" stroke="currentColor" stroke-width="3.2" stroke-linecap="round" opacity=".38"/><path d="M13.5 33a10.5 10.5 0 0 1 21 0" fill="none" stroke="currentColor" stroke-width="3.2" stroke-linecap="round" opacity=".68"/><path d="M19 33a5 5 0 0 1 10 0" fill="none" stroke="currentColor" stroke-width="3.2" stroke-linecap="round"/><path d="M4 33h40" stroke="var(--c-amber)" stroke-width="3.2" stroke-linecap="round"/></symbol>
<symbol id="wordmark" viewBox="-3 -4 141 37"><g fill="none" stroke="currentColor" stroke-width="4.2" stroke-linecap="round" stroke-linejoin="round"><path d="M0 0V30M0 30V18a8 8 0 0 1 16 0V30"/><path d="M24 11V30"/><path d="M32 30V17a7 7 0 0 1 14 0V30M46 17a7 7 0 0 1 14 0V30"/><path d="M68 30V17a7 7 0 0 1 14 0V30M82 17a7 7 0 0 1 14 0V30"/><path d="M103 20H123A10 10 0 1 0 120.07 27.07"/><path d="M132 0V30"/></g><circle cx="24" cy="2.6" r="3.1" fill="var(--c-amber)"/></symbol>
<symbol id="chev" viewBox="0 0 12 12"><path d="M4 2l4 4-4 4" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></symbol>
<symbol id="bell" viewBox="0 0 16 16"><path d="M8 2.2a4 4 0 0 0-4 4v2.5L2.8 11h10.4L12 8.7V6.2a4 4 0 0 0-4-4zM6.6 13.2a1.5 1.5 0 0 0 2.8 0" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></symbol>
<symbol id="env-sandbox" viewBox="0 0 16 16"><rect x="2.5" y="2.5" width="11" height="11" rx="2" fill="none" stroke="currentColor" stroke-width="1.4" stroke-dasharray="2.4 1.9"/></symbol>
<symbol id="env-micro" viewBox="0 0 16 16"><g fill="none" stroke="currentColor" stroke-width="1.4"><rect x="2.5" y="2.5" width="11" height="11" rx="2"/><rect x="6" y="6" width="4" height="4" rx=".8"/></g></symbol>
<symbol id="env-vm" viewBox="0 0 16 16"><g fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"><rect x="2.5" y="2.8" width="11" height="4.4" rx="1.2"/><rect x="2.5" y="8.8" width="11" height="4.4" rx="1.2"/><path d="M5 5h.01M5 11h.01"/></g></symbol>`;

export const drawIcons = (svg) => { svg.innerHTML = ICONS; };

/** off: this is not the operator's view, so nothing here waits for one. */
export function barTools({ open, asks, off = false, panel = null, here = "console" }) {
  const n = (count) => (count == null ? "" : ` <b>${count === "?" ? "?" : Number(count)}</b>`);
  const button = (id, inner) => `<button type="button" class="w21-btn" id="${id}" aria-expanded="${panel === id}" aria-controls="w21-pop">${inner}</button>`;
  return off ? button("w21-view", "View settings") : button("w21-bell", `<svg class="w21-ic" aria-hidden="true"><use href="#bell"/></svg><span class="w21-sr">Notifications</span>${n(open || null)}`)
    + `<a class="w21-btn${asks ? " w21-ask" : ""}" id="w21-needs" href="${pageHref({ here, id: "status", view: "needs" })}">Needs you${n(asks)}</a>`
    + button("w21-view", "View settings");
}

const NEEDS_MS = 60_000;
const today = () => Math.floor(Date.now() / 86_400_000);

export function barControls({ icons, tools, pop, storage, here = "console", token, notes, onStatus = () => false }) {
  let needs = null, panel = null, drawn = null, shownOn = null, stopped = false;
  const counts = () => {
    if (!needs || needs.owed.state === "absent") return { open: null, asks: null };
    if (needs.owed.state === "off") return { off: true };
    if (needs.owed.state === "failed") return { open: "?", asks: "?" };
    return { open: notes.newAsks(needs.asks, storage).length, asks: needs.asks.filter((a) => a.now !== false).length };
  };
  const draw = () => {
    const html = barTools({ ...counts(), panel, here });
    if (html === drawn) return;
    const focused = tools.contains(document.activeElement) ? document.activeElement.id : null;
    drawn = html;
    tools.innerHTML = html;
    if (focused) document.getElementById(focused)?.focus();
  };
  const focusSeen = (ask) => ([...pop.querySelectorAll("[data-seen]")].find((b) => b.dataset.seen === ask) ?? document.getElementById("w21-bell"))?.focus();
  const content = () => (panel === "w21-view" ? notes.settingsPanel(storage, draw) : notes.bellPanel(needs, storage, (ask) => { draw(); focusSeen(ask); }));
  const show = (id) => {
    if (!id && !panel) return;
    const held = document.activeElement?.dataset?.seen;
    panel = id;
    shownOn = today();
    draw();
    pop.replaceChildren(...(panel ? [content()] : []));
    if (held && panel) focusSeen(held);
  };
  const set = (given) => {
    const next = given.owed.state === "failed" && !given.asks.length && needs?.asks.length ? { ...needs, owed: given.owed } : given;
    const changed = JSON.stringify(next) !== JSON.stringify(needs), before = drawn;
    needs = next;
    draw();
    if ((changed || drawn !== before || today() !== shownOn) && panel === "w21-bell") show(panel);
  };
  const read = async () => {
    if (document.visibilityState !== "visible" || onStatus()) return;
    const asked = token();
    let last = null;
    const apply = (next) => {
      if (next === last) return;
      last = next;
      if (!stopped && asked === token() && !onStatus()) set(next);
    };
    apply(await notes.loadNeeds(asked, apply));
  };
  const onClick = (e) => {
    const b = e.target.closest("button");
    if (b) show(b.id === panel ? null : b.id);
  };
  const onKey = (e) => {
    if (e.key !== "Escape" || !panel) return;
    const id = panel;
    show(null);
    document.getElementById(id)?.focus();
  };
  const onRoute = () => show(null);
  tools.addEventListener("click", onClick);
  document.addEventListener("keydown", onKey);
  addEventListener("hashchange", onRoute);
  const timer = setInterval(read, NEEDS_MS); // t13b-ok: a bounded 60 s tick that lives and dies with the open page
  drawIcons(icons);
  draw();
  read();
  const stop = () => {
    stopped = true;
    clearInterval(timer);
    tools.removeEventListener("click", onClick);
    document.removeEventListener("keydown", onKey);
    removeEventListener("hashchange", onRoute);
    show(null);
  };
  return { set, read, stop };
}

export function parseLanding(hash) {
  const p = new URLSearchParams(hash.replace(/^#/, ""));
  const token = p.get("t");
  if (!token || !/^[0-9a-f]+$/.test(token)) return null;
  const old = OLD_PAGE[p.get("page")];
  if (old) return { token, page: old.id, ...(old.tile ? { tile: old.tile } : {}), ...(old.q ? { q: old.q } : {}) };
  const page = LANDS.includes(p.get("page")) ? p.get("page") : "config", view = p.get("view");
  return { token, page, ...(page === "status" && /^\w+$/.test(view ?? "") ? { q: "view=" + view } : {}) };
}

export function landingPage(page, layers) {
  const p = PAGES.find((x) => x.id === page);
  return !layers || !p || shownPage(p, { layers }) ? page : "config";
}

export const THEME_KEY = "himmel-theme";
export function themeStorage() {
  try { return localStorage; } catch (_) { return null; }
}
export function storedTheme(storage) {
  try { return storage && storage.getItem(THEME_KEY) === "light" ? "light" : "dark"; } catch (_) { return "dark"; }
}
export function applyTheme(root, theme) {
  if (theme === "light") root.dataset.theme = "light";
  else delete root.dataset.theme;
  return theme === "light" ? "light" : "dark";
}
export function toggleTheme(root, storage) {
  const next = root.dataset.theme === "light" ? "dark" : "light";
  try { if (storage) storage.setItem(THEME_KEY, next); } catch (_) { }
  return applyTheme(root, next);
}

export function healthDot(v) {
  return { cls: v.cls, title: `health: ${v.word}` };
}

export function fleetDot(fleet, error) {
  if (error) return { cls: "fail", title: `fleet: ${error}` };
  if (!fleet) return { cls: "off", title: "fleet: not read yet" };
  if (fleet.census === "unavailable") return { cls: "fail", title: "fleet: the process census failed" };
  if (fleet.census === "degraded") return { cls: "warn", title: "fleet: some sessions could not be read" };
  return { cls: "ok", title: "fleet: every session read" };
}
