// the one page list of the config UI (/) and the AG-UI pages (/agui/), so both documents draw
// the same rail. app.js imports it as /nav.js; agui-web bundles it. The session token rides only the URL
// fragment (#t=<token>), never a path or query, so it never reaches a request line.
export const GROUPS = [
  { id: "project", label: "Project" },
  { id: "chief", label: "Chief" },
  { id: "maintainer", label: "Maintainer" },
  { id: "system", label: "System" },
];
export const PAGES = [
  { id: "status", label: "Status", group: "project" },
  { id: "config", label: "Configure", group: "project" },
  { id: "board", label: "Board", group: "project" },
  { id: "shift", label: "Shift", group: "chief" },
  { id: "report", label: "Morning report", group: "chief" },
  { id: "fleet", label: "Fleet", group: "chief" },
  { id: "toolhealth", label: "Tool health", group: "maintainer" },
  { id: "workflow", label: "Workflow", group: "maintainer" },
  { id: "cost", label: "Cost", group: "maintainer" },
  { id: "health", label: "Health", group: "system" },
  { id: "agentsetup", label: "Agent setup", group: "system" },
];
const LAYERED = ["chief", "maintainer"];
const LANDS = ["status", "shift", "report", "config", "health", "toolhealth", "agentsetup", "board", "workflow", "cost", "soaks"];

export const TILES = ["secrets", "review", "tracker", "scope"];
const OLD_PAGE = { setup: { id: "config", tile: "secrets" }, configure: { id: "config" }, roadmap: { id: "board" }, kanban: { id: "board", q: "v=all" } };

export const DOCS_URL = "https://yotamleo-org.github.io/Himmel/"; // env-literal-ok: link to the public docs site of the product itself
export const DOCS_PATHS = ["/", "/himmelctl/", "/setup/codex/", "/configuration/", "/cadences/", "/internals/enforcement/", "/setup/profiles/"];
export const docsHref = (path) => DOCS_URL + path.replace(/^\//, "");

const frag = (o) => "#" + new URLSearchParams(o).toString();

export function pageHref({ here, token, id, run }) {
  if (id === "fleet") return "/agui/" + frag({ t: token });
  if (id === "run") return "/agui/" + frag({ t: token, run });
  return here === "console" ? "#/" + id : "/" + frag({ t: token, page: id });
}

const TRACKER_PAGES = ["board"];

export const shownPage = (p, { sources, layers } = {}) =>
  !(sources && sources.length === 0 && TRACKER_PAGES.includes(p.id)) && (!LAYERED.includes(p.group) || !!(layers && layers[p.id]));

export function navLinks({ here, token, current, run, sources, layers }) {
  const link = (p) => ({ ...p, href: pageHref({ here, token, id: p.id, run }), current: p.id === current });
  const kept = current === "run" && !layers ? "fleet" : current;
  const shown = PAGES.filter((p) => shownPage(p, { sources, layers }) || (p.id === kept && LAYERED.includes(p.group))).map(link);
  if (run) shown.splice(shown.findLastIndex((p) => p.group === "chief" || p.group === "project") + 1, 0, link({ id: "run", label: "Run", group: "chief" }));
  return [...shown, { id: "docs", label: "Docs", group: "system", href: docsHref("/"), current: false, external: true }];
}

export const railItems = (current, sources, layers) =>
  navLinks({ here: "console", token: "", current, run: current === "run" ? "run" : null, sources, layers }).map((l) => l.id);

export function railMarkup({ here = "console", token, current, sources, layers, run, dots = {}, waiting = 0, needs = 0, theme = "dark" }) {
  const links = navLinks({ here, token, current, run, sources, layers });
  const a = (l) => `<a href="${l.href}" data-page="${l.id}"${l.current ? ' aria-current="page"' : ""}${l.external ? ' target="_blank" rel="noopener noreferrer"' : ""}>${l.label}${dots[l.id] ? `<span class="st-dot ${dots[l.id].cls}" title="${dots[l.id].title}"></span>` : ""}${l.id === "shift" && waiting ? `<span class="sh-badge" title="${waiting} waiting on you">${waiting}</span>` : ""}${l.id === "status" && needs ? `<span class="sh-badge" data-needs-badge title="${needs} need you">${needs}</span>` : ""}</a>`;
  const groups = GROUPS.map((g) => [g, links.filter((l) => l.group === g.id)]).filter(([, ls]) => ls.length)
    .map(([g, ls]) => `<div class="rail-group" role="group" aria-label="${g.label}" data-group="${g.id}"><span class="rail-group-label">${g.label}</span>${ls.map(a).join("")}</div>`);
  return groups.join("") + `<button type="button" class="theme-toggle" data-theme-toggle aria-pressed="${theme === "light"}">Light theme</button>`;
}

export function barTools({ open, asks }) {
  const tool = (id, label, n) => `<button type="button" class="w21-btn" id="${id}">${label}${n ? ` ${Number(n)}` : ""}</button>`;
  return tool("w21-bell", "Notifications", open) + tool("w21-needs", "Needs you", asks) + tool("w21-view", "View settings", 0);
}

export function parseLanding(hash) {
  const p = new URLSearchParams(hash.replace(/^#/, ""));
  const token = p.get("t");
  if (!token || !/^[0-9a-f]+$/.test(token)) return null;
  const old = OLD_PAGE[p.get("page")];
  if (old) return { token, page: old.id, ...(old.tile ? { tile: old.tile } : {}), ...(old.q ? { q: old.q } : {}) };
  return { token, page: LANDS.includes(p.get("page")) ? p.get("page") : "config" };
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
