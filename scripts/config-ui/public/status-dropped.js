// The Dropped work section of Now: every piece of the audits in one state, with counts, a search and filters.
import { btn, fmt, list, make, pick, press } from "./status.js";
import { field } from "./status-breakdown.js";
import { ageWords, block, more, noLedger, writtenLine } from "./status-now.js";

const STATES = { nobody: ["Nobody on it", "nobody on it"], working: ["Being worked on", "being worked on"], waits: ["Has an owner and waits", "waits"], part: ["Part on main", "part on main"], main: ["On main", "on main"], letgo: ["Let go", "let go"] };
const NOTED = { main: "On main with ", letgo: "Let go: " };
const TICKET = /^[A-Z][A-Z0-9]+-\d+$/;
const TICKET_ONLY = ["step", "promise", "group", "type", "prio", "jira", "label", "area", "blocked", "owed"];

function once(pieces) {
  const seen = new Set(), unit = (p) => (!p.ticket ? p.id : p.state === "letgo" ? `${p.ticket} ${p.note}` : p.ticket);
  return pieces.filter((p) => !seen.has(unit(p)) && seen.add(unit(p)));
}

export function droppedCounts(pieces, version) {
  const units = once(pieces);
  const open = units.filter((p) => p.state !== "letgo"), here = version === undefined ? open : open.filter((p) => p.version === version);
  const none = version === undefined || version === "none" || version === null ? [] : open.filter((p) => !p.ticket && p.version === "none");
  const gone = units.filter((p) => p.state === "letgo" && (version === undefined || p.version === version || p.version === "none"));
  return { units, open, here, none, gone, elsewhere: open.length - here.length - none.length };
}

const matches = (p, q) => [p.text, p.key, p.who, p.waits, p.next, p.note, p.audit].join(" ").toLowerCase().includes(q);

function rowOf(p) {
  const li = make("li"), words = make("div"), side = make("span", p.state === "nobody" ? "w21-warn" : "");
  const small = (text) => (text ? [make("small", "", text)] : []), ticket = TICKET.test(p.key);
  li.dataset.work = p.id;
  li.dataset.state = p.state;
  words.append(make("b", "", p.text), ...small(p.who && p.state !== "nobody" && `With ${p.who}`), ...small(p.state === "waits" && `Waits for: ${p.waits || "nothing is named"}`),
    ...small(p.note && `${NOTED[p.state] ?? ""}${p.note}`), ...small(!ticket && p.key), ...more({ id: p.id, waits: p.state === "waits" ? "" : p.waits, next: p.next, key: p.ticket ?? (ticket ? p.key : null) }));
  side.append(make("span", "", STATES[p.state][1]), ...small(p.worth && `worth ${p.worth} of 5`));
  li.append(words, side);
  return li;
}

function searchOf(ui, go) {
  const q = make("input", "w21-find");
  q.type = "search";
  q.placeholder = "Name, number or owner";
  q.value = ui.dq ?? "";
  q.setAttribute("aria-label", "Find a piece of work");
  q.oninput = (e) => { if (!e?.isComposing) go({ dq: q.value }); };
  q.oncompositionend = () => go({ dq: q.value });
  return q;
}

/** An audit's folder name starts with the day it was made. */
function dated(audit, now) {
  const day = /^\d{4}-\d{2}-\d{2}/.exec(audit)?.[0], at = Date.parse(day ?? "");
  if (!Number.isFinite(at)) return audit;
  const days = Math.max(0, Math.floor((now - at) / 86_400_000));
  return `${audit} (dated ${day}, ${days ? `${fmt(days)} ${days === 1 ? "day" : "days"} ago` : "today"})`;
}

export function droppedBlock(work, ui, go, now) {
  const { missing, pieces } = work.audit, { open } = droppedCounts(pieces), q = (ui.dq ?? "").trim().toLowerCase();
  const state = Object.hasOwn(STATES, ui.ds) ? ui.ds : "", audits = [...new Set(pieces.map((p) => p.audit))].sort();
  const da = audits.length > 1 && audits.includes(ui.da) ? ui.da : "";
  const shown = once(pieces.filter((p) => (state ? p.state === state : p.state !== "letgo") && (!ui.dw || String(p.worth) === ui.dw) && (!da || p.audit === da) && (!q || matches(p, q))));
  const chip = (id, label, n) => press(btn("w21-chip", `${label} · ${fmt(n)}`, () => go({ ds: id })), state === id);
  const bar = make("div", "w21-filters");
  bar.append(
    field("State", "", chip("", "All", open.length), ...Object.entries(STATES).map(([id, [label]]) => chip(id, label, once(pieces.filter((p) => p.state === id)).length))),
    field("Find a piece of work", "w21-fld-find", searchOf(ui, go)),
    field("Worth", "w21-fld-sel w21-fld-sm", pick("Worth", [["", "Any"], ...["5", "4", "3", "2", "1"].map((w) => [w, `${w} of 5`])], ui.dw, (dw) => go({ dw }))),
    ...(audits.length > 1 ? [field("Audit", "w21-fld-sel", pick("Audit", [["", "All audits"], ...audits.map((a) => [a, a])], da, (next) => go({ da: next })))] : []),
  );
  const said = [
    ...audits.filter((a) => work.failed?.[`audit:${a}`]).map((a) => make("p", "w21-warn", `${a} could not be read since ${ageWords(now - Date.parse(work.failed[`audit:${a}`]))} ago, so its pieces are as they were before.`)),
    ...(missing ? [make("p", "w21-warn", `${fmt(missing)} ${missing === 1 ? "piece" : "pieces"} of the audit could not be taken in and ${missing === 1 ? "is" : "are"} not counted here.`)] : []),
    ...(state || q || ui.dw || da ?[make("p", "", shown.length ? `${fmt(shown.length)} ${shown.length === 1 ? "piece matches" : "pieces match"}.` : "No piece matches.")] : []),
  ];
  return block({ id: "pieces", title: "Dropped work", count: open.length, lead: `Every piece worth something in ${audits.length > 1 ? "the audits" : "the audit"} ${audits.map((a) => dated(a, now)).join(", ")}. A piece leaves the open part only when it is on main or let go with a reason. What was let go is closed, not done, and shows under Let go.`,
    written: [...(noLedger(work) ? [] : [writtenLine(work, "ledger", now)]), bar, ...said], rows: shown.map(rowOf), all: ui.all, go });
}

/** The pieces on no row of the order join its list, unless a search or a ticket filter puts them in their own blocks. */
export const listsDropped = (model, ui) => !!model.order?.rows.length && !model.order.unread && !(ui.q ?? "").trim() && !TICKET_ONLY.some((k) => list(ui[k]).length);

const namedBy = (rows) => new Set(rows.flatMap((r) => r.keys));

/** under = the pieces of a row's tickets, each said at the first row that names it; rest = a row for each piece of the version on no row, or none where rest is not wanted. */
export function dropsFor(rows, pieces, version, rest = true) {
  const seen = new Set(), named = namedBy(rows);
  const same = (p) => (p.ticket ? `${p.ticket}\n${p.version}\n${p.text}` : p.id);
  const open = pieces.filter((p) => p.state !== "letgo" && !seen.has(same(p)) && seen.add(same(p)));
  const first = new Map(rows.toReversed().flatMap((r) => r.keys.map((k) => [k, r]))), byRow = new Map(rows.map((r) => [r, []]));
  for (const p of open) if (p.ticket) byRow.get(first.get(p.ticket))?.push(p);
  const here = (p) => version === undefined || version === null || p.version === version || (!p.ticket && p.version === "none");
  return {
    under: (row) => byRow.get(row).map((p) => `Dropped: ${p.text} (${STATES[p.state][1]})`),
    rest: rest ? open.filter((p) => !named.has(p.ticket) && here(p)).map(rowOf) : [],
  };
}

export function droppedRows(model, ui, go, listed = false) {
  const audit = model.work?.audit;
  if (!audit) return [];
  const counted = listed ? audit.pieces.filter((p) => !namedBy(model.order.rows).has(p.ticket) || p.state === "letgo") : audit.pieces;
  const { here, none, gone, elsewhere } = droppedCounts(counted, model.version?.name ?? null);
  const q = (ui.q ?? "").trim().toLowerCase(), narrowed = TICKET_ONLY.some((k) => list(ui[k]).length);
  const found = (pieces) => pieces.filter((p) => !q || matches(p, q)), loose = (pieces) => found(pieces).filter((p) => !p.ticket), out = [];
  const add = (id, title, pieces, lead) => {
    if (pieces.length) out.push(block({ id, title, count: pieces.length, lead, written: [], rows: pieces.map(rowOf), all: ui.all, go }));
  };
  const note = (cls, text) => {
    const wrap = make("div", "w21-block");
    wrap.append(make("p", cls, text));
    out.push(wrap);
  };
  if (listed) {
    add("dropped-gone", "Let go", found(gone), "Closed, not done.");
  } else if (narrowed) {
    const n = loose([...here, ...none]).length;
    if (n) note("w21-dropped-narrowed", `${fmt(n)} ${n === 1 ? "piece" : "pieces"} of dropped work without a ticket ${n === 1 ? "is" : "are"} not shown with these filters.`);
  } else {
    add("dropped-here", "Dropped work without a ticket", loose(here), "");
    add("dropped-none", "Dropped work: no version yet", loose(none), "");
    add("dropped-gone", "Let go", found(gone), "Closed, not done.");
  }
  if (elsewhere) note("w21-dropped-else", `${fmt(elsewhere)} more ${elsewhere === 1 ? "piece" : "pieces"} of dropped work ${elsewhere === 1 ? "is" : "are"} in other versions.`);
  if (!out.length) return out;
  const box = make("div", "w21-now");
  box.append(...out);
  return [box];
}
