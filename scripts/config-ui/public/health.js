// the Health page. Pure rendering, no DOM: renderHealth(feed, health, view) → HTML.
// feed = the doctor feed (null until it lands); health = GET /api/health ({bank, workers, monitoring, mode}),
// null while loading. Every value shown comes from its owner (I1): the feed's rows, the bank ledger
// row, workers.sh, Prometheus. The one verdict lives here (I6) and only counts what those sources say.
import { esc } from "./render.js";
import { docsHref } from "./nav.js";

const isTriage = (r) => r.health === "fail" || r.health === "warn";
const ok = (s) => s && s.state === "ok";

const alertsOf = (health) => (health && health.monitoring && ok(health.monitoring.prometheus) ? health.monitoring.prometheus.alerts || [] : null);

export function verdict(feed, health) {
  if (!feed) return { word: "No data", cls: "off", fail: 0, warn: 0, alerts: alertsOf(health) };
  const rows = feed.rows || [];
  const fail = rows.filter((r) => r.health === "fail").length;
  const warn = rows.filter((r) => r.health === "warn").length;
  const alerts = alertsOf(health);
  const page = (alerts || []).some((a) => a.severity === "page");
  const word = fail > 0 || page ? "Act now" : warn > 0 || (alerts || []).length > 0 ? "Needs a look" : "All clear";
  return { word, cls: { "Act now": "fail", "Needs a look": "warn", "All clear": "ok" }[word], fail, warn, alerts };
}

export function projectVerdict(counts) {
  const fail = (counts && counts.fail) || 0, warn = (counts && counts.warn) || 0;
  const word = fail > 0 ? "Act now" : warn > 0 ? "Needs a look" : "All clear";
  return { word, cls: { "Act now": "fail", "Needs a look": "warn", "All clear": "ok" }[word], fail, warn };
}
export const countRows = (rows) => ({ fail: rows.filter((r) => r.health === "fail").length, warn: rows.filter((r) => r.health === "warn").length });

const TILES = ["checks", "usage", "jobs", "search", "none"];
export function parseView(query) {
  const q = new URLSearchParams(query || "");
  const tab = q.get("tab") === "all" ? "all" : "broken";
  const mode = q.get("view") === "all" ? "all" : "project";
  const row = q.get("row") || null;
  const tile = TILES.includes(q.get("tile")) ? q.get("tile") : tab === "all" || row ? "checks" : null;
  return { mode, project: mode === "project" ? q.get("project") || null : null, tab, row, tile };
}

const TILE_NAME = { secrets: "Secrets", review: "Review", tracker: "Tracker", scope: "Project scope" };
export function fixAction(r, foreign = false) {
  const fix = r.fix || {};
  if (fix.by === "configure" && TILE_NAME[fix.tile]) return foreign ? { kind: "elsewhere", tile: fix.tile } : { kind: "configure", tile: fix.tile };
  if (fix.by === "operator" && fix.remedy) return { kind: "copy", cmd: fix.remedy };
  return { kind: "chief" };
}
export function chiefLiveFor(fleetData, key) {
  if (!fleetData || fleetData.census === "unavailable") return undefined;
  const prefix = `${String(key).replace(/\.[0-9a-f]{6}$/, "").toUpperCase()}-`;
  return (fleetData.sessions || []).some((s) => s.role === "console" && s.live !== false && s.state !== "wrapped" && s.lock !== "released"
    && String(s.name).toUpperCase().startsWith(prefix));
}

const chiefLabel = (chief, shared = false) => {
  const who = shared ? "himmel chief" : "chief";
  return chief === true ? `${who} is on it` : chief === false ? `for the ${who} · none running` : `for the ${who}`;
};
const actionHtml = (a, chief, shared = false) => a.kind === "configure" ? `<a class="fixact btn primary" href="#/config?tile=${esc(a.tile)}">Open in Configure</a>`
  : a.kind === "copy" ? `<button class="fixact btn" data-act="copy" data-cmd="${esc(a.cmd)}">Copy command</button>`
  : a.kind === "elsewhere" ? `<span class="fixact chief">set in that project's own UI</span>`
  : `<span class="fixact chief">${esc(chiefLabel(chief, shared))}</span>`;

const nodata = (what) => `<div class="nodata">No data: ${esc(what)}</div>`;
const section = (id, title, sub, body, cls = "box") => `<section id="${id}" class="${cls}" aria-labelledby="h-${id}"><h2 id="h-${id}">${esc(title)}</h2><p class="sub">${esc(sub)}</p>${body}</section>`;

const groupOf = (r) => (r.source === "cadence" ? "job" : r.bundle === "search" ? "srch" : "chk");
const sharedOf = (feed) => ((feed && feed.rows) || []).filter((r) => r.scope === "shared");

const agoText = (iso, now) => {
  const s = Math.round((now - Date.parse(iso)) / 1000);
  return !Number.isFinite(s) ? "" : s < 90 ? "just now" : s < 5400 ? `${Math.round(s / 60)} min ago` : s < 129600 ? `${Math.round(s / 3600)} h ago` : `${Math.round(s / 86400)} d ago`;
};
function verdictHtml(feed, health, now) {
  const v = verdict(feed, health);
  const shared = feed ? sharedOf(feed).filter(isTriage).length : 0;
  const ago = feed && feed.generatedAt ? agoText(feed.generatedAt, now) : "";
  const inputs = !feed ? "the doctor feed is still running" : `${v.fail} fail · ${v.warn} warn · ${v.alerts ? `alerts: ${v.alerts.length} firing` : "alerts not checked"}${ago ? ` · checked ${ago}` : ""}`;
  const n = (h) => ((feed && feed.rows) || []).filter((r) => r.health === h).length;
  const pills = feed ? `<span class="pills"><span class="pill fail">${v.fail} fail</span><span class="pill warn">${v.warn} warn</span>${shared ? `<span class="pill scope">${shared} shared</span>` : ""}<span class="pill ok">${n("ok")} ok</span>${n("off") ? `<span class="pill off">${n("off")} off</span>` : ""}</span>` : "";
  const m = health && health.monitoring;
  const srcErrs = ["prometheus", "exporter"].filter((k) => m && m[k] && m[k].state === "error")
    .map((k) => `<div class="nodata">monitoring ${k} unreachable: ${esc(m[k].reason || "no answer")}</div>`).join("");
  const mon = m && m.state === "absent" ? `<div class="nodata">monitoring tier not running</div>`
    : srcErrs || (m && m.state === "error" ? `<div class="nodata">monitoring unreachable: ${esc(m.reason || "no answer")}</div>` : "");
  const fr = health && health.freshness;
  const staleIds = fr && fr.state === "ok" && fr.stale ? fr.components.filter((c) => c.stale).map((c) => c.id) : [];
  const upd = staleIds.length ? `<div class="stale" role="status" data-testid="update-banner">Rebuild needed for ${esc(staleIds.map((id) => id === "config_ui" ? "Config UI" : "Jira CLI").join(" and "))}. Rebuild now runs every stale step of the updater: it can restart the UI service and update plugins. <button class="btn" data-act="rebuild-stale">Rebuild now</button></div>` : "";
  return `<div class="vhead strip v-${v.cls}"><span class="word st ${v.cls}">${esc(v.word)}</span><span class="inputs">${esc(inputs)}</span>${pills}
    <button class="btn" data-act="refresh-health">refresh</button></div>${upd}${mon}`;
}

const whoText = (a, chief) => a.kind === "configure" ? `You, in Configure → ${TILE_NAME[a.tile]}. The setting is written there.`
  : a.kind === "elsewhere" ? `You, in Configure → ${TILE_NAME[a.tile]}, in the UI that runs in that project. This UI's Configure writes its own project.`
  : a.kind === "copy" ? "You, in your terminal. Only the operator can run this; the chief session cannot."
  : chief === false ? "The chief session, and none is running for this project. Nothing for you to press; the next chief picks it up, and the row leaves this list when a later doctor run finds it ok."
  : "The chief session works every new doctor warn. Nothing for you to press; the row leaves this list when a later doctor run finds it ok.";

function brokenRow(r, open, foreign = false, chief, himmelChief) {
  const a = fixAction(r, foreign), id = r.id, shared = r.scope === "shared", c = shared ? himmelChief : chief;
  const who = open ? `<div class="who"><b>Who fixes it</b><p>${esc(whoText(a, c))}</p>${a.kind === "copy" ? `<code class="remedy">${esc(a.cmd)}</code>` : ""}</div>` : "";
  return `<div class="hrow br" data-id="${esc(id)}"><span class="st ${esc(r.health)}">${esc(r.health)}</span><span class="id">${esc(id)}</span>
    ${shared ? `<span class="scope">shared</span>` : ""}<span class="det">${esc(r.installed && r.installed.detail)}</span>
    ${actionHtml(a, c, shared)}<button class="btn" data-act="health-row" data-id="${esc(id)}" aria-expanded="${open}">${open ? "close" : "who fixes it"}</button>${who}</div>`;
}

const alertHtml = (a, himmelChief) => `<div class="alert"><span class="st ${a.severity === "page" ? "fail" : "warn"}">${esc(a.severity || "alert")}</span><b>${esc(a.alertname)}</b> <span class="det">${esc(a.summary)}</span>
  <span class="scope">shared</span><span class="fixact chief">${esc(chiefLabel(himmelChief, true))}</span></div>`;

function brokenHtml(feed, health, view) {
  if (!feed) return nodata("the doctor feed is still running");
  const rows = (feed.rows || []).filter(isTriage).sort((a, b) => (a.health === "fail" ? 0 : 1) - (b.health === "fail" ? 0 : 1));
  const alerts = alertsOf(health) || [];
  const chief = view.foreign ? undefined : view.chief;
  const rowsHtml = rows.map((r) => brokenRow(r, view.row === r.id, view.foreign, chief, view.himmelChief)).join("");
  return rowsHtml + alerts.map((a) => alertHtml(a, view.himmelChief)).join("") || `<div class="empty">Nothing broken.</div>`;
}

function allHtml(feed) {
  if (!feed) return nodata("the doctor feed is still running");
  const by = new Map();
  for (const r of feed.rows || []) { const k = r.bundle || r.source || "other"; if (!by.has(k)) by.set(k, []); by.get(k).push(r); }
  if (!by.size) return `<div class="empty">The doctor reported no rows.</div>`;
  return [...by].map(([k, rows]) => {
    const bad = rows.filter(isTriage).length;
    return `<details class="bundle"${bad ? " open" : ""}><summary><b>${esc(k)}</b> <span class="ro">${rows.length} checked${bad ? ` · ${bad} to look at` : ""}</span></summary>
      <div class="scroll"><table class="data chk"><thead><tr><th>result</th><th>check</th><th>what it found</th><th>kind</th></tr></thead><tbody>${rows.map((r) =>
        `<tr><td><span class="pill ${esc(r.health)}">${esc(r.health)}</span></td><td class="id">${esc(r.id)}</td><td class="wrap">${esc(r.installed && r.installed.detail)}</td><td class="kind">${esc(r.kind || r.source)}</td></tr>`).join("")}</tbody></table></div></details>`;
  }).join("");
}

function tabsHtml(feed, health, view) {
  const broken = feed ? feed.rows.filter(isTriage).length + (alertsOf(health) || []).length : 0, total = feed ? feed.rows.length : 0;
  const tab = (id, label, n) => `<button class="tab" role="tab" data-act="health-tab" data-tab="${id}" aria-selected="${view.tab === id}">${label} · ${n}</button>`;
  return `<div class="tabs" role="tablist">${tab("broken", "What is broken", broken)}${tab("all", "Every item checked", total)}</div>
    <div role="tabpanel" id="tab-broken"${view.tab === "broken" ? "" : " hidden"}>${brokenHtml(feed, health, view)}</div>
    <div role="tabpanel" id="tab-all"${view.tab === "all" ? "" : " hidden"}>${allHtml(feed)}</div>`;
}

const GROUPS = [["chk", "Checks", "checks", "!"], ["use", "Usage", "usage", "%"], ["job", "Scheduled jobs", "jobs", "⏱"], ["srch", "Search", "search", "⌕"]];
const worst = (rows) => (rows.some((r) => r.health === "fail") ? "fail" : rows.some((r) => r.health === "warn") ? "warn" : "ok");
function tileVal(g, feed, health) {
  const rows = (feed && feed.rows) || [];
  if (g === "use") {
    const b = health && health.bank && health.bank.state === "ok" ? health.bank.row : null;
    return b ? [`Claude ${b.five_hour} % of 5h · ${b.seven_day} % of week`, String(b.verdict || "").toLowerCase(), b.verdict === "PROCEED" ? "ok" : "warn"] : ["no preflight row yet", "no data", "off"];
  }
  if (!feed) return ["waiting for the doctor feed", "no data", "off"];
  if (g === "chk") {
    const v = verdict(feed, health), c = countRows(rows);
    const alerts = v.alerts && v.alerts.length ? ` · alerts: ${v.alerts.length} firing` : "";
    return [`${rows.length} items · ${c.fail + c.warn ? `${c.fail} fail · ${c.warn} warn` : "nothing broken"}${alerts}`, v.word.toLowerCase(), v.cls];
  }
  const l = rows.filter((r) => groupOf(r) === g), c = countRows(l), w = worst(l);
  if (g === "job") return l.length ? [`${l.filter((r) => r.health !== "off").length} of ${l.length} armed`, w, w] : ["no jobs declared", "none", "off"];
  return l.length ? [`${l.length} checked`, c.fail + c.warn ? `${c.fail + c.warn} to look at` : "fresh", w] : ["doctor reports no search rows", "no data", "off"];
}
function tilesHtml(feed, health, open) {
  return `<div class="tiles htiles">${GROUPS.map(([g, name, id, ic]) => {
    const [val, word, cls] = tileVal(g, feed, health);
    return `<button type="button" class="tile g-${g}" data-act="health-tile" data-tile="${id}" aria-expanded="${open === id}"><span class="ic" aria-hidden="true">${ic}</span><span class="tname">${esc(name)}</span><span class="tval">${esc(val)}</span><span class="pill ${esc(cls)}">${esc(word)}</span></button>`;
  }).join("")}</div>`;
}

function sharedPanel(feed, health, view) {
  if (!feed) return section("shared", "Shared", "Problems with the machine or himmel itself. Shown once here, never counted against a project.", nodata("the doctor feed is still running"));
  const rows = sharedOf(feed).filter(isTriage), alerts = alertsOf(health) || [];
  const mini = GROUPS.map(([g, name]) => { const l = rows.filter((r) => groupOf(r) === g); return `<div class="mini"><b>${name}</b><span class="ro">${l.length ? `${l.length} to look at` : "ok"}</span></div>`; }).join("");
  return `<section id="shared" class="box" aria-labelledby="h-shared"><h2 id="h-shared">Shared</h2><p class="sub">Problems with the machine or himmel itself. Shown once here, never counted against a project.</p>
    <div class="minis">${mini}</div>${rows.length || alerts.length ? rows.map((r) => brokenRow(r, view.row === r.id, false, view.chief, view.himmelChief)).join("") + alerts.map((a) => alertHtml(a, view.himmelChief)).join("") : `<div class="empty">Nothing shared is broken.</div>`}</section>`;
}
function projectLine(p, view) {
  const c = (p.counts && p.counts.project) || { fail: 0, warn: 0 }, v = projectVerdict(c);
  const head = p.checkedAt ? `<span class="pill ${v.cls}">${esc(v.word)}</span>` : `<span class="pill off">not checked</span>`;
  const broken = (p.broken || []).map((r) => brokenRow(r, view.row === r.id, !p.current, p.current ? view.chief : undefined, view.himmelChief)).join("");
  const notes = (p.notes || []).map((n) => `<div class="pnote"><span class="st ${esc(n.health)}">${esc(n.health)}</span><span class="id">${esc(n.id)}</span><span class="ro">shared, counted once under Shared: ${esc(n.installed && n.installed.detail)}</span></div>`).join("");
  const guard = p.protected === undefined ? "" : p.protected ? `<span class="pill ok">protected</span>` : `<span class="pill fail">not protected</span>`;
  return `<div class="box prj" data-project="${esc(p.name)}"><div class="phead"><b>${esc(p.name)}</b>${p.current ? `<span class="scope">this UI</span>` : ""}${guard}${head}
    <span class="ro">${p.checkedAt ? `${c.fail} fail · ${c.warn} warn · checked ${esc(String(p.checkedAt).slice(0, 16).replace("T", " "))}` : "no cached check yet: open Health in that project once"}</span>
    <a class="btn" href="#/health?project=${encodeURIComponent(p.name)}">open ▸</a></div>${broken}${notes}</div>`;
}
const rank = (p) => (p.checkedAt ? ((p.counts && p.counts.project && p.counts.project.fail) || 0) * 1000 + ((p.counts && p.counts.project && p.counts.project.warn) || 0) : -1);
function allProjectsHtml(feed, health, view) {
  const ps = [...((view.projects && view.projects.projects) || [])].sort((a, b) => rank(b) - rank(a) || String(a.name).localeCompare(String(b.name)));
  return `<header class="ph"><h1>Health · all my projects</h1><p>Shared problems once, then every given project, worst first.</p></header>
    ${sharedPanel(feed, health, view)}${ps.map((p) => projectLine(p, view)).join("") || `<div class="empty">No projects are given yet.</div>`}`;
}

function jobsHtml(feed) {
  if (!feed) return nodata("the doctor feed is still running");
  const jobs = (feed.rows || []).filter((r) => r.source === "cadence");
  if (!jobs.length) return `<div class="empty">No scheduled jobs are declared.</div>`;
  return jobs.map((r) => {
    const f = r.fires;
    return `<div class="hrow"><span class="st ${esc(r.health)}">${esc(r.health)}</span><span class="id">${esc(r.id.replace(/^cadence:/, ""))}</span>
      <span class="det">${esc(r.installed && r.installed.detail)}</span>
      <span class="ro">${f && f.state === "yes" ? `last fired ${esc(f.at)} · ${esc(f.evidence)}` : esc(f ? f.state : "unverified")}</span></div>`;
  }).join("");
}

function bankHtml(health) {
  const b = health && health.bank;
  let body;
  if (!health) body = nodata("loading");
  else if (b.state === "ok") {
    const r = b.row;
    body = `<div class="kv"><b>${esc(r.verdict)}</b> · five_hour ${esc(r.five_hour)} % · seven_day ${esc(r.seven_day)} %${r.degraded ? " · degraded" : ""}</div>
      <div class="ro">${esc(r.ts)}${r.age !== "" && r.age != null ? ` · ${esc(r.age)} min old` : ""} · read from the usage-preflight ledger, never re-measured here</div>`;
  } else body = nodata(b.reason || "no usage-preflight ledger");
  return `<div class="card" id="bank"><h3>Last subscription usage budget preflight</h3>${body}</div>`;
}

const ageText = (s) => (s == null ? "" : s < 90 ? `${s} s old` : s < 5400 ? `${Math.round(s / 60)} min old` : `${Math.round(s / 3600)} h old`);
function quotaRow(bank, label, w) {
  const age = ageText(w.age_s);
  const cell = w.used_pct == null ? `unknown (${esc(w.reason || "no reading")})` : `${esc(w.used_pct)} % used`;
  const flags = [w.state === "stale" ? "stale" : "", w.possibly_reset ? "possibly reset" : ""].filter(Boolean);
  const resets = w.resets_at ? `resets ${esc(w.resets_at)}` : "";
  return `<div class="hrow"><span class="st ${w.state === "ok" && !w.possibly_reset ? "ok" : "warn"}">${esc(w.state)}</span><span class="id">${esc(bank)} ${esc(label)}</span>
    <span class="det">${cell}${age ? ` · ${esc(age)}` : ""}${flags.length ? ` · ${esc(flags.join(", "))}` : ""}</span><span class="ro">${resets}</span></div>`;
}
function quotaHtml(health) {
  const q = health && health.quota;
  let body;
  if (!health) body = nodata("loading");
  else if (!q) body = nodata("the subscription usage budget windows did not load");
  else body = [
    quotaRow("claude", "5h", q.claude.five_hour), quotaRow("claude", "weekly", q.claude.seven_day),
    quotaRow("codex", "5h", q.codex.five_hour), quotaRow("codex", "weekly", q.codex.weekly),
  ].join("") + `<div class="ro">read from the caches usage-preflight reads, never re-measured here</div>`;
  return `<div class="card" id="quota"><h3>Subscription usage budget windows</h3>${body}</div>`;
}

const fleetLink = (view) => `<p class="ro"><a href="${esc(view.fleetHref || "/agui/")}" target="_blank" rel="noopener noreferrer">open Fleet ▸</a> for the workers.</p>`;
function fleetTrendsHref(view) {
  const base = (view && view.fleetHref) || "/agui/";
  const i = base.indexOf("#");
  const q = new URLSearchParams(i < 0 ? "" : base.slice(i + 1));
  q.set("tab", "trends");
  return (i < 0 ? base : base.slice(0, i)) + "#" + q.toString();
}

const compact = (n) => { const a = Math.abs(n); return a >= 1e6 ? (n / 1e6).toFixed(1) + "M" : a >= 1e4 ? Math.round(n / 1e3) + "k" : String(Math.round(n * 100) / 100); };
const signed = (n) => (n > 0 ? "+" : "") + compact(n);
function sparkSvg(spark, label, unit = "by week") {
  if (!spark || spark.length < 2) return "";
  const vs = spark.map((p) => p.value), lo = Math.min(...vs), hi = Math.max(...vs), W = 120, H = 28;
  const pts = vs.map((v, i) => `${(i / (vs.length - 1) * W).toFixed(1)},${(hi === lo ? H / 2 : H - 2 - (v - lo) / (hi - lo) * (H - 4)).toFixed(1)}`).join(" ");
  return `<svg class="spark" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}" role="img" aria-label="${esc(label)}${unit ? ` ${esc(unit)}` : ""}"><polyline points="${pts}" fill="none" stroke="currentColor" stroke-width="1.5"/></svg>`;
}
function trendCard(c) {
  if (c.state !== "ok") return `<div class="card"><h3>${esc(c.title)}</h3>${nodata("no data yet")}</div>`;
  const d = (x, than) => (x && x.delta !== null ? `<span class="kv">${esc(signed(x.delta))} vs ${than}</span> ` : "");
  return `<div class="card trend"><h3>${esc(c.title)}</h3><div class="ro">${esc(c.metric)}</div>
    ${c.week ? `<div class="big">${esc(compact(c.week.value))} <small>${esc(c.unit)} · ${esc(c.week.key)}</small></div>` : ""}${sparkSvg(c.spark, c.metric)}
    <div>${d(c.week, "last week")}${d(c.version, "last version")}</div><p class="sentence">${esc(c.sentence)}</p></div>`;
}
const JOB_TEXT = {
  off: `The weekly roll-up job is off. <a href="#/config">Switch it on in Configure</a>.`,
  on: "The weekly roll-up job is on and has not run yet.",
  unknown: `No weekly roll-up yet. <a href="${docsHref("/cadences/")}" target="_blank" rel="noopener noreferrer">How to fill it</a>.`,
};
function trendsHtml(health) {
  const r = health && health.rollup;
  if (r && r.state !== "ok" && Object.hasOwn(JOB_TEXT, r.job)) return `<div class="nodata">No data: ${JOB_TEXT[r.job]}</div>`;
  if (!r || r.state !== "ok") return nodata(r && r.reason ? `no data yet (${r.reason})` : "no data yet");
  return `<div class="trends">${r.cards.map(trendCard).join("")}</div>`;
}

function searchHtml(feed) {
  if (!feed) return nodata("the doctor feed is still running");
  const rows = (feed.rows || []).filter((r) => r.bundle === "search");
  if (!rows.length) return nodata("doctor reports no search rows");
  return rows.map((r) => `<div class="hrow"><span class="st ${esc(r.health)}">${esc(r.health)}</span><span class="id">${esc(r.id)}</span><span class="det">${esc(r.installed && r.installed.detail)}</span></div>`).join("");
}

const pct = (r) => (typeof r === "number" && Number.isFinite(r) ? `${(r * 100).toFixed(1)}%` : "—");
const fmtUtc = (sec) => (typeof sec === "number" && Number.isFinite(sec) ? new Date(sec * 1000).toISOString().slice(0, 16).replace("T", " ") + " UTC" : "");
function cacheWindowText(w) {
  if (!w) return "last run window";
  const a = fmtUtc(w.since), b = fmtUtc(w.until);
  return a && b ? `${a} – ${b}` : b ? `until ${b}` : "last run window";
}
function cacheRow(label, r, cls, attr) {
  const rw = r.rewrites || {}, rt = r.rewrite_tokens || {};
  const inv = rw.invalidated || 0;
  const invCell = inv > 0 ? `<span class="pill fail">${esc(inv)}</span>` : esc(inv);
  return `<tr${cls ? ` class="${cls}"` : ""}${attr}><td>${esc(label)}</td><td>${esc(pct(r.read_ratio))}</td><td>${esc(rw.ttl || 0)}</td><td>${esc(rw.compacted || 0)}</td><td>${invCell}</td><td>${esc(compact(rt.total || 0))}</td></tr>`;
}
const cacheTrendHtml = (history) => history && history.length >= 2
  ? `<div class="kv">Fleet trend ${sparkSvg(history.map((p) => ({ value: p.hit_pct })), "fleet prompt-cache hit rate", "over time")}</div>` : "";
function cacheTableHtml(pc) {
  const rows = [...pc.sessions].sort((a, b) => Number((b.rewrites?.invalidated || 0) > 0) - Number((a.rewrites?.invalidated || 0) > 0) || String(a.session).localeCompare(String(b.session)));
  const bodyRows = rows.map((s) => cacheRow(s.session, s, (s.rewrites?.invalidated || 0) > 0 ? "invalidated" : "", ` data-session="${esc(s.session)}"`)).join("");
  const fleetRow = cacheRow(`Fleet total · last run window (${pc.fleet.sessions})`, pc.fleet, "fleet", ` data-row="fleet"`);
  return `<div class="scroll"><table class="data cache"><thead><tr><th>session</th><th>read ratio</th><th>ttl</th><th>compacted</th><th>invalidated</th><th>rewrite tokens</th></tr></thead><tbody>${bodyRows}${fleetRow}</tbody></table></div>`;
}
function cacheNotes(pc, hasTrend) {
  const parts = [cacheWindowText(pc.window), `read from cache-health summary${hasTrend ? " and history" : ""}`];
  if (pc.skipped_files > 0) parts.push(`${pc.skipped_files} unreadable skipped`);
  return parts.join(" · ");
}
function promptCacheHtml(health) {
  const pc = health && health.promptCache;
  const written = pc && pc.state === "ok" ? fmtUtc(pc.written_at ?? pc.generated_at) : "";
  const heading = `Prompt cache · last run window${written ? ` (written ${written})` : ""}`;
  let body;
  if (!health) body = nodata("loading");
  else if (!pc) body = nodata("prompt cache did not load");
  else if (pc.state !== "ok") body = `${cacheTrendHtml(pc.history)}${nodata(pc.reason || "no prompt-cache summary yet")}`;
  else {
    const trend = cacheTrendHtml(pc.history);
    const content = pc.sessions && pc.sessions.length ? cacheTableHtml(pc) : `<div class="empty">No sessions in the last run window.</div>`;
    body = `${trend}${content}<div class="ro">${esc(cacheNotes(pc, Boolean(trend)))}</div>`;
  }
  return `<div class="card" id="prompt-cache"><h3>${esc(heading)}</h3>${body}</div>`;
}

export function renderHealth(feed, health, view = {}) {
  view = { mode: "project", tab: "broken", row: null, ...view };
  if (view.mode === "all") return allProjectsHtml(feed, health, view);
  const name = view.project || (feed && feed.target && feed.target.project) || "this project";
  if (view.unchecked) return `<header class="ph"><h1>Health · ${esc(name)}</h1></header>${nodata(`${name} has not been checked yet; open Health in that project once`)}`;
  const own = view.foreign ? health && { ...health, monitoring: null } : health;
  const v = verdict(feed, own), open = view.tile || (feed && (v.cls === "fail" || v.cls === "warn") ? "checks" : "none");
  const sharedTag = `<span class="scope">shared</span>`;
  const panel = {
    checks: () => section("broken", "Checks", "Worst first. Each row has one fix action; shared rows are the machine's, not this project's.", tabsHtml(feed, own, view), "p g-chk"),
    usage: () => section("usage", "Usage", "Read-only: the newest usage-preflight ledger row, the subscription usage budget windows and prompt-cache reuse.", sharedTag + bankHtml(health) + quotaHtml(health) + promptCacheHtml(health) + fleetLink(view), "p g-use"),
    jobs: () => section("jobs", "Scheduled jobs", "Cadence jobs as the doctor reports them.", sharedTag + jobsHtml(feed), "p g-job"),
    search: () => section("search", "Search", "From the doctor's search rows.", searchHtml(feed), "p g-srch"),
  }[open];
  return `<div class="pg">${[
    `<header class="ph"><h1>Health · ${esc(name)}</h1><p>Is himmel working here, what is broken and who fixes it, from the doctor feed and the monitoring tier.</p></header>`,
    `<section id="verdict" class="sec" aria-label="Is this project working right now?">${verdictHtml(feed, own, view.now ?? Date.now())}${tilesHtml(feed, own, open)}</section>`,
    panel ? panel() : "",
    health && health.rollup?.state !== "off" ? `<section id="trends" class="sec" aria-labelledby="h-trends"><h2 id="h-trends"><a href="${esc(fleetTrendsHref(view))}" target="_blank" rel="noopener noreferrer">Trends</a></h2><p class="sub">Velocity, cost and health by week, from the weekly roll-up; read-only.</p>${trendsHtml(health)}</section>` : "",
  ].join("\n")}</div>`;
}
