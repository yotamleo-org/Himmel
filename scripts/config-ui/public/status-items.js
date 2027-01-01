// The rows of the list of open work in the form of tickets, so that Live and Waves draw both alike.
import { inPlace } from "./status-now.js";
import { stageOf } from "./status.js";

const isOpen = (t) => stageOf(t.step) !== "done";

/**
 * One card for each ticket the list names, one for each row without a ticket, and one for each open ticket of the version. An
 * arrow comes from what a row or a ticket waits for. missing: rows a row waits for that are not on the list.
 */
export function cardsOf(work, tickets, outside, allOpenPrs = null) {
  const rows = [...work.dropped, ...work.unstarted, ...work.running, ...work.waiting];
  const cards = new Map(), byRef = new Map(), owner = new Map(), missing = [], done = new Set(tickets.filter((t) => !isOpen(t)).map((t) => t.key));
  for (const [k, o] of Object.entries(outside)) if (o.done) done.add(k);
  const card = (id, key) => cards.get(id) ?? cards.set(id, { id, key, rows: [], prs: new Set(), after: new Set(), ticket: null }).get(id);
  const own = (n, c) => { c.prs.add(n); if (!owner.has(n)) owner.set(n, c.id); };
  for (const r of rows) {
    const c = card(r.key ?? r.ref, r.key);
    c.rows.push(r);
    byRef.set(r.ref, c.id);
    for (const n of [...r.named, ...r.prs]) own(n, c);
  }
  for (const t of tickets.filter(isOpen)) {
    const c = card(t.key, t.key);
    c.ticket = t;
    for (const p of t.prs ?? []) own(p.number, c);
  }
  const open = allOpenPrs ?? (work.offRows && new Set([...work.offRows, ...rows.flatMap((r) => r.prs)]));
  const tie = (c, id, key) => { if (id !== c.id) c.after.add(card(id, key).id); };
  for (const c of [...cards.values()]) {
    for (const b of c.ticket?.blockedBy ?? []) if (!done.has(b) && (cards.has(b) || outside[b])) tie(c, b, b);
    for (const r of c.rows) {
      for (const a of r.after) {
        if ("key" in a) { if (!done.has(a.key)) tie(c, a.key, a.key); }
        else if ("pr" in a) { if (!open || open.has(a.pr)) tie(c, owner.get(a.pr) ?? `#${a.pr}`, null); }
        else if (byRef.has(a.ref)) tie(c, byRef.get(a.ref), null);
        else missing.push([r.ref, a.ref]);
      }
    }
  }
  return { cards, missing };
}

/** The steps a ticket can be taken from. */
export const READY = new Set(["todo/signed", "todo/ready", "todo/part", "todo/last"]);

const distinct = (list) => [...new Set(list)];
const held = (r) => r.tags.length > 0 || (r.state === "waiting" && !r.wakes);
const PR_ORDER = ["checks/unknown", "review/open", "review/conflict", "checks/running", "checks/failing", "checks/parked", "go/green", "go/signed", "go/queue"];
const furthestPr = (prs) => prs.reduce((a, p) => (PR_ORDER.indexOf(p.step) > PR_ORDER.indexOf(a) ? p.step : a), prs[0].step ?? "review/open");
const stepFor = (rows, prs, after) =>
  prs.length ? furthestPr(prs) : rows.some((r) => r.state === "running") ? "agent/building" : after.size || rows.some(held) ? "todo/waits" : "todo/ready";
const noteOf = (rows) => rows.map((r) => [r.waits && `Waits for: ${r.waits}`, r.next && `Next: ${r.next}`].filter(Boolean).join(" · ")).filter(Boolean).join(" / ");

export function partitionWork(model) {
  const { work } = model;
  if (!work) return { here: null, other: [] };
  const ver = model.version?.name ?? null;
  if (!ver) return { here: work, other: [] };
  const fits = (r) => r.version == null || r.version === ver;
  const keep = (rows) => rows.filter(fits);
  const all = [...work.dropped, ...work.unstarted, ...work.running, ...work.waiting];
  return {
    here: { ...work, dropped: keep(work.dropped), unstarted: keep(work.unstarted), running: keep(work.running), waiting: keep(work.waiting) },
    other: all.filter((r) => !fits(r)),
  };
}

export function otherWorkEntry(model, r, otherByKey, openByNum, mergedNums, allOpenPrs = null, doneKeys = null) {
  const t = r.key ? otherByKey.get(r.key) : undefined;
  const open = distinct(r.prs ?? []).filter((n) => !mergedNums.has(n));
  const prs = open.map((number) => openByNum.get(number) ?? { step: "review/open" });
  const after = new Set((r.after ?? []).flatMap((a) => {
    if ("key" in a) return doneKeys?.has(a.key) || model.outside?.[a.key]?.done ? [] : [a.key];
    if ("pr" in a) return (allOpenPrs && !allOpenPrs.has(a.pr)) || mergedNums.has(a.pr) ? [] : [`#${a.pr}`];
    return [a.ref];
  }));
  const step = t ? (prs.length ? furthestPr([...(t.prs ?? []), ...prs]) : t.step) : stepFor([r], prs, after);
  return {
    type: "", priority: "", area: "", labels: [], parent: null, jira: "", promise: 0, owed: 0,
    ...(t ?? {}),
    key: r.key ?? r.ref,
    title: [r.ref, r.text, t?.title].filter(Boolean).join(" "),
    step,
  };
}

const made = new WeakMap();
/**
 * The model with every row of the list on an entry in the form of a ticket: a row joins the ticket it names, and any other row
 * is an entry of its own. What an entry waits for and nobody has on the list is in outside.
 */
export function withItems(model) {
  const { here: work, other } = partitionWork(model);
  if (!work) return model;
  if (made.has(model)) return made.get(model);
  const allOpenPrs = work.offRows && new Set([...work.offRows, ...[...work.dropped, ...work.unstarted, ...work.running, ...work.waiting, ...(work.faster ?? []), ...other].flatMap((r) => r.prs)]);
  const { cards, missing } = cardsOf(work, model.tickets, model.outside, allOpenPrs), outside = { ...model.outside };
  const isMergedPr = (p) => p.pullStep === "Merged" || p.step === "done/merged";
  const mergedNums = new Set((model.openPullRequests ?? []).filter(isMergedPr).map((p) => p.number));
  const openByNum = new Map((model.openPullRequests ?? []).filter((p) => !isMergedPr(p)).map((p) => [p.number, p]));
  const repo = model.prBase?.split("/").slice(-2).join("/") ?? "", tickets = model.tickets.filter((t) => !isOpen(t));
  for (const c of cards.values()) {
    const { id, key, rows, ticket } = c, refs = new Set(rows.map((r) => r.ref));
    if (!ticket && !rows.length) {
      outside[id] ??= { title: key ?? `Pull request ${id}`, type: "", version: null, jira: "", done: false, unlisted: true };
      continue;
    }
    const known = new Set((ticket?.prs ?? []).map((p) => p.number)), open = distinct(rows.flatMap((r) => r.prs)).filter((n) => !known.has(n) && !mergedNums.has(n));
    const prs = [...(ticket?.prs ?? []), ...open.map((number) => openByNum.get(number) ?? { repo, number, draft: work.prState?.[number] === "draft", step: "review/open", ci: "unknown", ticket: key })];
    const blockedBy = distinct([...(ticket?.blockedBy ?? []), ...c.after, ...missing.filter(([ref]) => refs.has(ref)).map(([, b]) => b)]);
    if (ticket) {
      const step = open.length ? furthestPr(prs) : ticket.step;
      tickets.push({ ...ticket, step, blockedBy, prs, ...(rows.length ? { rows, note: ticket.note || noteOf(rows) } : {}) });
      continue;
    }
    const since = rows[0].since ?? "";
    tickets.push({
      key: id, title: rows[0].text, full: distinct(rows.map((r) => r.text)).join(" / "), type: "", priority: "", area: "", labels: [], parent: null, created: since, changed: since,
      step: stepFor(rows, prs, c.after), promise: 0, owed: 0, merged: [], jira: "", note: noteOf(rows), blockedBy, prs, sessions: [], openSubtasks: 0, rows, bare: !key,
    });
  }
  const full = { ...model, tickets, outside, listed: true };
  made.set(model, full);
  return full;
}

/** The entries a place or a person leaves, each with the rows that fit. */
export function inView(model, ui) {
  if (!model.listed || (!ui.place && !ui.who)) return model.tickets;
  const place = inPlace(ui), fits = (r) => place(r) && (!ui.who || (ui.who === "none" ? !r.who : r.who === ui.who));
  return model.tickets.flatMap((t) => {
    const rows = (t.rows ?? []).filter(fits);
    return rows.length ? [{ ...t, rows }] : [];
  });
}

/** How much open work a list of entries stands for: the rows of each, and one for a ticket on no row. */
export const weigh = (entries) => entries.reduce((n, t) => n + (t.rows?.length || 1), 0);

const spot = (t) => Math.min(...(t.rows ?? []).filter((r) => r.place).map((r) => r.place * 1e6 + (r.rank || 999_999)), Number.MAX_SAFE_INTEGER);
export const byPlace = (a, b) => spot(a) - spot(b);

const upper = (s) => s.charAt(0).toUpperCase() + s.slice(1);
const tagsOf = (t) => distinct((t.rows ?? []).flatMap((r) => r.tags));
/** What an entry waits for in its own words, else the name of its step. */
export function says(t, label) {
  const tags = tagsOf(t);
  if (tags.length) return upper(tags.join(", "));
  const waits = t.step === "todo/waits" && !t.blockedBy.length && t.rows?.find((r) => r.waits)?.waits;
  return waits ? `Waits for ${waits}` : label;
}

/** Whose it is and where it stands in the order of work. */
export function whose(t) {
  if (!t.rows?.length) return "";
  const places = distinct(t.rows.map((r) => (r.place ? `Place ${r.place}` : "No place"))), people = distinct(t.rows.map((r) => r.who || "Nobody has it"));
  return [t.rows.length > 1 && `${t.rows.length} rows`, places.join(", "), people.join(", ")].filter(Boolean).join(" · ");
}

/** What an entry tied to no other is waiting for: [id, heading, its words]. */
export const KINDS = [
  ["free", "Can start now"], ["flight", "In flight"], ["person", "Waits for a person", /^waits for a person/], ["run", "Waits for a test run", /^waits for a test run/],
  ["judge", "Waits for a judge", /^waits for a judge/], ["date", "Waits for a date", /^waits (until|for a date)/], ["other", "Waits for something else"], ["later", "In the backlog or needs a design"],
];
export function kindOf(t) {
  if (stageOf(t.step) !== "todo") return "flight";
  const tags = tagsOf(t);
  if (tags.length) return KINDS.find(([, , words]) => words && tags.some((tag) => words.test(tag)))?.[0] ?? "other";
  return READY.has(t.step) ? "free" : /^todo\/(design|backlog)$/.test(t.step) ? "later" : "other";
}
/** The short form for a narrow column. */
export const brief = (t, label) => (tagsOf(t).length ? KINDS.find(([id]) => id === (kindOf({ ...t, step: "todo/waits" })))[1] : label);
