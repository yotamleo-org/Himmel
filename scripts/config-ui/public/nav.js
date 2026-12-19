// the one page list of the config chief (/) and the AG-UI pages (/agui/), so both documents draw
// the same rail. app.js imports it as /nav.js; agui-web bundles it. The session token rides only the URL
// fragment (#t=<token>), never a path or query, so it never reaches a request line.
export const PAGES = [
  { id: "shift", label: "Shift" },
  { id: "report", label: "Morning report" },
  { id: "fleet", label: "Chief board" },
  { id: "health", label: "Health" },
  { id: "toolhealth", label: "Tool health" },
  { id: "agentsetup", label: "Agent setup" },
  { id: "config", label: "Configure" },
  { id: "board", label: "Board" },
  { id: "workflow", label: "Workflow" },
  { id: "cost", label: "Cost" },
  { id: "soaks", label: "Soaks & Rollouts" },
];
const CHIEF = ["shift", "report", "config", "health", "toolhealth", "agentsetup", "board", "workflow", "cost", "soaks"];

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

export function navLinks({ here, token, current, run, sources }) {
  const shown = sources && sources.length === 0 ? PAGES.filter((p) => !TRACKER_PAGES.includes(p.id)) : PAGES;
  const pages = run ? [...shown, { id: "run", label: "Run" }] : shown;
  return [
    ...pages.map((p) => ({ ...p, href: pageHref({ here, token, id: p.id, run }), current: p.id === current })),
    { id: "docs", label: "Docs", href: docsHref("/"), current: false, external: true },
  ];
}

export const railItems = (current, sources) => [...PAGES.filter((p) => !(sources && sources.length === 0 && TRACKER_PAGES.includes(p.id))).map((p) => p.id), ...(current === "run" ? ["run"] : []), "docs"];

export function railMarkup({ here = "console", token, current, sources, run, dots = {}, waiting = 0 }) {
  return navLinks({ here, token, current, run, sources }).map((l) =>
    `<a href="${l.href}" data-page="${l.id}"${l.current ? ' aria-current="page"' : ""}${l.external ? ' target="_blank" rel="noopener noreferrer"' : ""}>${l.label}${dots[l.id] ? `<span class="st-dot ${dots[l.id].cls}" title="${dots[l.id].title}"></span>` : ""}${l.id === "shift" && waiting ? `<span class="sh-badge" title="${waiting} waiting on you">${waiting}</span>` : ""}</a>`).join("");
}

export function parseLanding(hash) {
  const p = new URLSearchParams(hash.replace(/^#/, ""));
  const token = p.get("t");
  if (!token || !/^[0-9a-f]+$/.test(token)) return null;
  const old = OLD_PAGE[p.get("page")];
  if (old) return { token, page: old.id, ...(old.tile ? { tile: old.tile } : {}), ...(old.q ? { q: old.q } : {}) };
  return { token, page: CHIEF.includes(p.get("page")) ? p.get("page") : "config" };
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
