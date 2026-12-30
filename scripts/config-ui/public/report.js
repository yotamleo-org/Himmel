// the Morning report page. Pure rendering, no DOM: renderReport(list, view, ui) → HTML.
// list = GET /api/reports ({ days, newest, ageHours, today, soFar }), view = GET /api/report?day= (parsed blocks), null while loading.
// ui = { day, shiftHref }: the day the route asks for. The page only reads the dated files the generator wrote; "so far"
// is today's closed shifts read live from shifts.jsonl: it is not a report and nothing here saves it.
import { esc, pageHeader } from "./render.js";

const sec = (id, g, title, body) => `<section id="${id}" class="p ${g}" aria-labelledby="h-${id}"><div class="p-h"><h2 id="h-${id}">${esc(title)}</h2></div>${body}</section>`;
const pg = (html) => `<div class="pg">${html}</div>`;
const none = (what) => `<div class="empty">${esc(what)}</div>`;

const DAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const parts = (day) => { const d = new Date(`${day}T12:00:00Z`); return { wd: DAYS[d.getUTCDay()], d: d.getUTCDate(), mo: MONTHS[d.getUTCMonth()] }; };
const longDay = (day) => { const p = parts(day); return `${p.wd} ${p.d} ${p.mo}`; };
const shortDay = (day) => { const p = parts(day); return `${p.wd.slice(0, 3)} ${p.d} ${p.mo.slice(0, 3)}`; };

const inline = (s) => esc(s).replace(/\*\*(.+?)\*\*/g, "<b>$1</b>").replace(/`(.+?)`/g, "<code>$1</code>").replace(/Backlog: on (?:the Board|Status)/, 'Backlog: on <a href="#/status">Status</a>');
const cell = (s) => (/^not available/.test(s) ? `<span class="dim">${esc(s)}</span>` : inline(s));

const minutes = (hm) => { const m = /^(\d\d):(\d\d)$/.exec(hm || ""); return m ? Number(m[1]) * 60 + Number(m[2]) : null; };
const placed = (from, to, sh) => {
  const s = minutes(from), a = s + 1440 * Math.ceil((sh.open - s) / 1440);
  const z = to === "open" ? sh.close : a + ((minutes(to) - s + 1440) % 1440);
  return { a, z, ok: a < z && z <= sh.close };
};
const lengthOf = (span, sh) => {
  const m = /^(\d\d:\d\d) to (\d\d:\d\d|open)/.exec(span || "");
  if (!m) return "";
  const approx = /\(approx\)/.test(span) ? " (approx)" : "";
  if (m[2] === "open") return `open${approx}`;
  const p = sh ? placed(m[1], m[2], sh) : null;
  return p && p.ok ? `${p.z - p.a} min${approx}` : "";
};
const withLength = (b, shifts) => (b.head[1] === "Span" ? { ...b, head: [b.head[0], b.head[1], "Length", ...b.head.slice(2)], rows: b.rows.map((r) => [r[0], r[1], lengthOf(r[1], shifts.find((x) => x.key === r[3])), ...r.slice(2)]) } : b);

function blockHtml(b, o = {}) {
  if (b.t === "table" && o.chiefs) b = withLength(b, o.shifts || []);
  if (b.t === "p") return `<p class="sub">${inline(b.text)}</p>`;
  if (b.t === "ul") return `<ul class="rp-list">${b.items.map((i) => `<li>${inline(i)}</li>`).join("")}</ul>`;
  if (b.t === "code") return `<pre>${esc(b.text)}</pre>`;
  const table = `<table class="data${o.wide ? " wide" : ""}"><thead><tr>${b.head.map((h) => `<th>${esc(h)}</th>`).join("")}</tr></thead><tbody>${b.rows.map((r) => `<tr>${r.map((c) => `<td>${cell(c)}</td>`).join("")}</tr>`).join("")}</tbody></table>`;
  return o.wide ? `<div class="tw">${table}</div>` : table;
}

const group = (title) => (/shipped|Completed/.test(title) ? "g-ship" : /waits/.test(title) ? "g-wait" : /runs next|In-flight/.test(title) ? "g-run" : /Chiefs/.test(title) ? "g-chief" : "g-carry");
const find = (sections, re) => sections.find((s) => re.test(s.title));
const items = (s) => (s ? s.blocks.filter((b) => b.t === "ul").flatMap((b) => b.items) : []);
const text = (s) => (s ? s.blocks.filter((b) => b.t === "p").map((b) => b.text).join(" ") : "");
const num = (re, str) => { const m = re.exec(str || ""); return m ? m[1] : null; };

function writtenText(view) {
  if (!view.writtenAt || !Number.isFinite(view.ageMin)) return "";
  const h = Math.floor(view.ageMin / 60);
  const ago = view.ageMin < 60 ? `${view.ageMin} min` : h < 48 ? `${h} hour${h === 1 ? "" : "s"}` : `${Math.floor(h / 24)} days`;
  return `written ${h < 24 ? "" : `${shortDay(view.writtenAt.slice(0, 10))} `}${view.writtenAt.slice(11, 16)}, ${ago} ago`;
}
function shippedTile(sections, view, soFar) {
  const said = num(/(\d+)\*{0,2} PRs merged/, text(find(sections, /What shipped/))), written = writtenText(view);
  const shifts = soFar && soFar.day === view.day ? soFar.shifts : [], live = shifts.reduce((a, s) => a + s.shipped, 0);
  if (shifts.length && live > Number(said || 0)) return [String(live), `PRs in ${shifts.length} shift${shifts.length === 1 ? "" : "s"} closed today, live${said ? ` · the report said ${said}` : ""}`];
  return [said || "?", `PRs merged to main${written ? ` · ${written}` : ""}`];
}
function spentTile(spent) {
  const cost = /Cost at list prices[^:]*: (at least )?\*\*\$([\d.]+)\*\* on (\d{4}-\d\d-\d\d)/.exec(items(spent).join("\n"));
  if (cost) return [`$${Math.round(Number(cost[2])).toLocaleString("en-US")}${cost[1] ? "+" : ""}`, `at list prices, ${shortDay(cost[3])}`];
  const bank = num(/\+([\d.]+)\*\* points/, items(spent).join("\n"));
  return bank ? [bank, "weekly usage points"] : ["n/a", "no figure in this report"];
}

function tiles(sections, view, soFar) {
  const waits = find(sections, /What waits/), spent = find(sections, /What it spent/), next = find(sections, /What runs next/);
  const wi = items(waits);
  const openLine = wi.find((i) => /open PR/i.test(i)) || "";
  const gos = num(/\*\*(\d+)\*\* worker\(s\) awaiting/, wi.join("\n")), qs = num(/\*\*(\d+)\*\* worker question/, wi.join("\n"));
  const owed = /(at least )?\*\*(\d+)\*\* item\(s\) need you/.exec(wi.join("\n"));
  const noWorkers = gos === null && qs === null, asks = Number(gos || 0) + Number(qs || 0);
  const unread = wi.some((i) => /^Items that need you: not available/.test(i)), mine = owed ? Number(owed[2]) : 0;
  const waitN = (noWorkers && !mine) || (unread && !asks) ? "?" : `${Math.max(asks, mine)}${unread || noWorkers || (owed && owed[1]) || (asks && mine) ? "+" : ""}`;
  const waitText = [owed && `${owed[1] || ""}${owed[2]} need you`, !(noWorkers && owed) && `${gos || 0} GO · ${qs || 0} question`].filter(Boolean).join(" · ");
  const t = (g, ic, label, n, val) => `<div class="tile ${g}${n === "0" ? " zero" : ""}"><span class="ic" aria-hidden="true">${ic}</span><span class="tname">${esc(label)}</span><span class="num">${esc(n)}</span><span class="tval">${esc(val)}</span></div>`;
  const [shipN, shipText] = shippedTile(sections, view, soFar), [spentN, spentText] = spentTile(spent), written = writtenText(view);
  return `${written ? `<p class="sub" id="written">Report ${esc(written)}</p>` : ""}<div class="tiles t5">${[
    t("g-ship", "✓", "What shipped", shipN, shipText),
    t("g-wait", "!", "Waits on you", waitN, waitText),
    t("g-wait", "⇄", "Open PRs", num(/\*\*(\d+)\*\* open PR/, openLine) || "?", "to review or merge"),
    t("g-carry", "$", "What it spent", spentN, spentText),
    t("g-run", "▶", "What runs next", num(/\*\*(\d+)\*\* In-Progress/, items(next).join("\n")) || "n/a", "tickets in flight"),
  ].join("")}</div>`;
}

const UNIT = 5, CELLS = 1440 / UNIT;
const tableIn = (sections, re) => { const s = find(sections, re); return s ? s.blocks.find((b) => b.t === "table") : null; };
const stamp = (day, md, hm) => {
  const m = /^(\d\d)-(\d\d)$/.exec(md), t = minutes(hm);
  if (!m || t === null) return null;
  const y = Number(day.slice(0, 4)), t0 = Date.parse(`${day}T00:00:00Z`);
  const d = Date.UTC(y, Number(m[1]) - 1, Number(m[2]));
  return ((d - t0 > 2 * 86400000 ? Date.UTC(y - 1, Number(m[1]) - 1, Number(m[2])) : d) - t0) / 60000 + t;
};
function shiftsOf(sections, day) {
  const sp = tableIn(sections, /Spend per shift/), shifts = [];
  for (const r of sp ? sp.rows : []) {
    const m = /^(\d\d-\d\d) (\d\d:\d\d) to (\d\d-\d\d) (\d\d:\d\d)$/.exec(r[1] || "");
    const o = m ? stamp(day, m[1], m[2]) : null, c = m ? stamp(day, m[3], m[4]) : null;
    if (o === null || c === null || c <= o) continue;
    shifts.push({ key: r[0], name: r[0].split(" ")[0], span: r[1], open: o, close: c });
  }
  return shifts;
}
const lane = (label, segs, aria) => {
  const cells = [];
  let at = 0;
  for (const g of segs.slice().sort((a, b) => a.from - b.from)) {
    const from = Math.max(g.from, at);
    if (g.to <= from) continue;
    if (from > at) cells.push(`<td class="cseg gap" colspan="${from - at}"></td>`);
    cells.push(`<td class="cseg${g.fut ? " fut" : ""}" colspan="${g.to - from}" title="${esc(g.title)}">${esc(g.text)}</td>`);
    at = g.to;
  }
  if (at < CELLS) cells.push(`<td class="cseg gap" colspan="${CELLS - at}"></td>`);
  const role = aria === null ? 'aria-hidden="true"' : `role="img" aria-label="${esc(aria)}"`;
  return `<div class="rp-tlr"><span class="rp-tll">${esc(label)}</span><div class="chain" ${role}><table><tbody><tr>${cells.join("")}</tr></tbody></table></div></div>`;
};
const cellOf = (m) => Math.round(Math.min(Math.max(m, 0), 1440) / UNIT);
const clock = (m) => String(Math.floor((((m % 1440) + 1440) % 1440) / 60)).padStart(2, "0");
const hhmm = (m) => `${clock(m)}:${String(((m % 60) + 60) % 60).padStart(2, "0")}`;
const closeSpans = (sections, shifts) => sections.map((s) => (/Chiefs/.test(s.title) ? { ...s, blocks: s.blocks.map((b) => (b.t !== "table" ? b : { ...b, rows: b.rows.map((r) => {
  const sh = shifts.find((x) => x.key === r[3]);
  return sh ? [r[0], (r[1] || "").replace(/^(\d\d:\d\d) to open(.*)$/, `$1 to ${hhmm(sh.close)}$2 (open at the close)`), ...r.slice(2)] : r;
}) })) } : s));
const tag = (name) => (/\d{4}-\d\d-\d\d([A-Za-z]+)-/.exec(name) || [])[1] || name;
function timeline(sections, day, shifts) {
  const ch = tableIn(sections, /Chiefs/);
  if (!shifts.length) return "";
  const w1 = Math.max(...shifts.map((s) => s.close)), w0 = w1 - 1440;
  const inWin = shifts.filter((s) => s.close > w0);
  const bands = inWin.map((s) => ({ from: cellOf(s.open - w0), to: cellOf(s.close - w0), text: `${s.open < w0 ? "◂ " : ""}${s.name}`, title: `${s.name}: ${s.span}` }));
  const segs = [];
  for (const r of ch ? ch.rows : []) {
    const m = /^(\d\d:\d\d) to (\d\d:\d\d|open)/.exec(r[1] || ""), sh = inWin.find((s) => s.key === r[3]);
    if (!m || !sh) continue;
    const p = placed(m[1], m[2], sh);
    if (!(p.ok ? p.a < w1 && p.z > w0 : p.a >= w0 && p.a < w1)) continue;
    const from = Math.min(cellOf(p.a - w0), CELLS - 1);
    segs.push({ from, to: p.ok ? Math.min(Math.max(cellOf(p.z - w0), from + 1), CELLS) : from + 1, text: tag(r[0]), title: `${r[0]}: ${r[1]}`, fut: /\((no end mark|open at the close)\)/.test(r[1]) });
  }
  const lanes = [];
  for (const g of segs.sort((a, b) => a.from - b.from)) {
    const l = lanes.find((x) => x.end <= g.from) || (lanes.push({ end: 0, segs: [] }), lanes[lanes.length - 1]);
    l.segs.push(g);
    l.end = g.to;
  }
  const say = (n, what, names) => `${n} ${what}${n === 1 ? "" : "s"}: ${names.join("; ")}`;
  const when = (m) => new Date(Date.parse(`${day}T00:00:00Z`) + m * 60000).toISOString().slice(5, 16).replace("T", " ");
  const win = `${when(w0)} to ${when(w1)}`;
  const axis = `<div class="rp-tlr"><span class="rp-tll"></span><div class="chain-axis">${[0, 1, 2, 3, 4].map((k) => `<span>${clock(w0 + 360 * k)}</span>`).join("")}</div></div>`;
  const chiefLanes = lanes.map((l, i) => lane(i ? "" : "chiefs", l.segs, i ? null : say(segs.length, "chief", segs.map((c) => c.title)))).join("");
  const later = shifts.length - inWin.length, off = (ch ? ch.rows.length : 0) - segs.length;
  const left = [later && `${later} earlier shift${later === 1 ? "" : "s"}`, off && `${off} chief${off === 1 ? "" : "s"}`].filter(Boolean);
  const cap = `${win}, the 24 h that end when the last shift closed.${left.length ? ` ${left.join(" and ")} ${later + off === 1 ? "is" : "are"} in the tables, not on this chart.` : ""}`;
  return `<div class="rp-tl" role="group" aria-label="${esc(`Shifts and chiefs from ${win}`)}"><p class="sub rp-tlcap">${esc(cap)}</p>${lane("shifts", bands, say(inWin.length, "shift", inWin.map((s) => `${s.name} ${s.span}`)))}${chiefLanes}${axis}</div>`;
}

function selector(list, day, ui) {
  const link = (d, label) => `<a class="chip" href="#/report?day=${encodeURIComponent(d)}" aria-pressed="${d === day}"${d === day ? ' aria-current="page"' : ""}>${esc(label)}</a>`;
  const hasToday = list.days.includes(list.today);
  const shown = list.days.slice(0, 7), older = list.days.slice(7);
  const so = !hasToday && list.today ? link(list.today, "so far") + " " : "";
  const more = older.length ? ` <details class="rp-more"><summary>earlier ▾</summary>${older.map((d) => link(d, shortDay(d))).join(" ")}</details>` : "";
  return `<nav class="rp-days" aria-label="Report day">${so}${shown.map((d) => link(d, shortDay(d))).join(" ")}${more}</nav>`;
}

export function reportBar(list, view, ui) {
  if (!list || list.error || list.reason) return "";
  const day = (view && view.day) || ui.day || list.newest || list.today;
  return `${selector(list, day, ui)}<button type="button" class="chip" data-act="report-refresh">Refresh</button>`;
}

function stale(list) {
  if (list.newest === null || list.ageHours === null || list.ageHours < 36) return "";
  return `<div class="nodata" role="status">No report since ${esc(list.newest)}. The morning-report cadence has not run (doctor: WARN).</div>`;
}

function soFarView(sf, day, ui) {
  const rows = sf.shifts.map((s) => `<tr><td><a href="${esc(ui.shiftHref)}/${encodeURIComponent(s.id)}">${esc(s.name)}</a></td><td>${esc(s.opened.slice(0, 16).replace("T", " "))} to ${esc(s.closed.slice(0, 16).replace("T", " "))}</td><td>${esc(s.why === "cut" ? "clock cut" : "idle hour")}</td><td>${s.chiefs}</td><td>${s.prs}</td></tr>`).join("");
  const body = sf.shifts.length
    ? `<table class="data"><thead><tr><th>Shift</th><th>Span</th><th>Closed by</th><th>Chiefs</th><th>PRs</th></tr></thead><tbody>${rows}</tbody></table>`
    : none("No shift has closed today yet.");
  return `<p class="sub">So far today (${esc(longDay(day))}): the shifts closed since midnight, read live from the shift record. This is not a report and is never saved; the report for today is made by the next morning run.</p>${sec("sofar", "g-chief", "Shifts closed so far", body)}`;
}

export function renderReport(list, view, ui) {
  const head = pageHeader("Morning report", "What the fleet shipped, what it spent and what waits on you, one report per day.");
  if (!list) return pg(`${head}${none("loading…")}`);
  if (list.error) return pg(`${head}<div class="nodata">${esc(list.error)}</div>`);
  if (list.reason) return pg(`${head}<div class="nodata">${esc(list.reason)}</div>`);
  const day = (view && view.day) || ui.day || list.newest || list.today;
  const bar = stale(list);
  if (!view) return pg(`${head}${bar}${none("loading…")}`);
  if (view.state === "none") {
    if (!list.days.length && day === list.today) return pg(`${head}${bar}${none("No report has been made yet. The morning-report cadence writes one a day.")}${soFarView(list.soFar, day, ui)}`);
    if (day === list.today) return pg(`${head}${bar}${soFarView(list.soFar, day, ui)}`);
    return pg(`${head}${bar}<div class="empty" id="no-report"><b>No report was made for ${esc(longDay(day))}</b><br>Nothing was written that day: the cadence did not run, or no shift closed. A later report does not fill it in.</div>`);
  }
  const barText = view.bar.length ? `<div class="sub rp-bar">${view.bar.map((l) => `<div>${inline(l)}</div>`).join("")}</div>` : "";
  const notes = view.notes.length ? `<div class="nodata" role="status" id="degraded"><b>Some inputs were not available for this report:</b><ul class="rp-list">${view.notes.map((n) => `<li>${inline(n)}</li>`).join("")}</ul></div>` : "";
  const shifts = shiftsOf(view.sections, view.day), sections = closeSpans(view.sections, shifts);
  const tl = find(sections, /^TL;DR/);
  const strip = tl ? `<section id="tldr" class="sec rp-tldr" aria-labelledby="h-tldr"><h2 id="h-tldr">${esc(tl.title)}</h2>${tl.blocks.map((b) => blockHtml(b)).join("") || none("nothing in this section")}</section>` : "";
  const panels = sections.map((s, i) => {
    if (s === tl) return "";
    const waits = /What waits/.test(s.title);
    const spend = /Spend per shift/.test(s.title), chiefs = /Chiefs/.test(s.title);
    const blocks = waits ? s.blocks.map((b) => (b.t === "ul" ? { ...b, items: b.items.filter((x) => !/open PR/i.test(x)) } : b)) : s.blocks;
    const open = waits ? items(s).filter((x) => /open PR/i.test(x)) : [];
    const own = open.length ? sec(`open-prs-${i}`, "g-wait", "Open PRs", `<ul class="rp-list">${open.map((x) => `<li>${inline(x)}</li>`).join("")}</ul>`) : "";
    const body = (spend ? timeline(sections, view.day, shifts) : "") + blocks.map((b) => blockHtml(b, { wide: spend || chiefs, chiefs, shifts })).join("");
    return sec(`s-${i}`, group(s.title) + (/Failure review/.test(s.title) ? " fr" : ""), s.title, body || none("nothing in this section")) + own;
  }).join("");
  return pg(`${head}${bar}${barText}${notes}${tiles(sections, view, list.today === view.day ? list.soFar : null)}${strip}${panels}`);
}
