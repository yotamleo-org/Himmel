// Now by phase: what is stuck, grouped by what holds it, and what is under way, grouped by the phase it is in.
import { ago, btn, collectOpenPrs, fmt, make, plainTitle, prBucket, prKeyOf, prLink } from "./status.js";

const STUCK_SHOWN = 4, GOING_SHOWN = 5;
const upper = (s) => s.charAt(0).toUpperCase() + s.slice(1);

/** One open pull request as a row. `word` says what the time counts; without that time the row says how long it is open. */
const prRow = (p, word, note = "", since = p.since) => {
  const at = Number.isFinite(Date.parse(since ?? "")) ? since : null;
  return { id: `pr:${prKeyOf(p.repo, p.number)}`, title: plainTitle(p.title ?? "") || `Pull request #${p.number}`, note, side: p.draft ? "draft" : p.ci === "none" ? "no checks yet" : p.ci === "unknown" ? "checks not known" : "", word: at ? word : "open", at: at ?? p.opened ?? null, pr: p, key: p.ticket };
};
const workRow = (x) => ({ id: `work:${x.id}`, title: x.title, note: ["nobody has it", "runs", "running", "being built", "silent", "waits for you"].includes(x.stateLabel) ? "" : upper(x.stateLabel), side: x.stateLabel === "waits for you" ? "for you" : x.silent ? "nothing heard for hours" : "", word: "nothing heard", at: x.silent ? x.since : null, warn: x.silent, prs: x.prs, key: x.keys[0] ?? null });
const oldest = (rows) => rows.sort((a, b) => (Date.parse(a.at ?? "") || Infinity) - (Date.parse(b.at ?? "") || Infinity) || a.pr.number - b.pr.number);

/**
 * Every open pull request once, and every piece of work that no row of a pull request stands for.
 * `all` = this is the version that is being built, so the pull requests on no version count too.
 */
export function phaseGroups(m, items, held, all) {
  const open = collectOpenPrs({ ...m, sources: {} }) ?? [], mine = all ? open : open.filter((p) => p.scope === "here"), holds = new Map(held.map((h) => [h.key, h]));
  const by = new Map(), prs = new Map();
  for (const p of mine) {
    // A hold can stand on the ticket alone; then the checks still give the bucket, and the hold has to win over it.
    const seen = prBucket(p), h = holds.get(prKeyOf(p.repo, p.number)), bucket = h && seen !== "red-check" && seen !== "conflict" ? (h.waitingYou ? "operator" : "hold") : seen;
    prs.set(prKeyOf(p.repo, p.number), bucket);
    by.set(bucket, [...(by.get(bucket) ?? []), p]);
  }
  // Each thing once: a piece whose pull request has a row gets none of its own, and what it waits for goes on that row.
  const kept = [], said = new Map();
  for (const x of items) {
    const at = x.prs.map((p) => prKeyOf(p.repo, p.number)).filter((k) => prs.has(k));
    if (!at.length) kept.push(x);
    else if ((x.bucket === "waits" || x.bucket === "nobody") && x.stateLabel !== "not known") for (const k of at) said.set(k, upper(x.stateLabel));
  }
  const note = (p) => {
    const k = prKeyOf(p.repo, p.number), h = holds.get(k), bucket = prs.get(k);
    if (!h) return said.get(k) ?? "";
    if (bucket === "operator" && h.reason === "Waiting for your approval") return "";
    return bucket === "hold" || bucket === "operator" ? h.reason : `On hold: ${h.reason}`;
  };
  const rows = (bucket, word) => (by.get(bucket) ?? []).map((p) => prRow(p, word, note(p)));
  // The time of a hold is its own. Where only the checks have a time, the row says how long the pull request is open.
  const heldRows = (bucket, word) => (by.get(bucket) ?? []).map((p) => prRow(p, word, note(p), p.hold?.since ?? (prBucket(p) === bucket ? p.since : null)));
  const work = (bucket) => kept.filter((x) => x.bucket === bucket).map(workRow);
  const drafts = (by.get("upload") ?? []).filter((p) => p.draft), fresh = (by.get("upload") ?? []).filter((p) => !p.draft);
  const waits = work("waits"), yours = waits.filter((r) => r.side === "for you").length;
  const stuck = [
    { id: "red", tone: "bad", title: "A check is red", at: "at the checks", lead: "Whoever wrote the change looks for the cause.", rows: oldest(rows("red-check", "red")) },
    { id: "clash", tone: "bad", title: "Clashes with main", at: "at the checks", lead: "Main changed the same lines. Both have to be joined.", rows: oldest(rows("conflict", "clashing")) },
    { id: "hold", tone: "wait", title: "On hold", at: "before the merge", lead: "Stopped on purpose.", rows: oldest(heldRows("hold", "held")) },
    { id: "approval", tone: "wait", title: "Waits for your approval", at: "before the merge", lead: "Nothing goes on before you say yes.", rows: oldest(heldRows("operator", "waiting")) },
    { id: "waits", tone: "wait", title: "Waits for an answer", at: "before building", lead: `An answer or another change has to come first.${yours ? ` ${fmt(yours)} of them ${yours === 1 ? "waits" : "wait"} for you.` : ""}`, rows: waits },
    { id: "nobody", tone: "todo", title: "Has nobody", at: "before building", lead: "Could start now, but nobody has it.", rows: work("nobody") },
  ];
  const going = [
    { id: "build", tone: "agent", title: "Build and prove", lead: "The change and its test are being written. Not uploaded yet, or a draft.", rows: [...work("runs"), ...oldest(drafts.map((p) => prRow(p, "open", note(p))))] },
    { id: "checks", tone: "checks", title: "Checks run", lead: "Uploaded. GitHub tests it now.", rows: oldest([...(by.get("checks") ?? []).map((p) => prRow(p, p.ci === "unknown" ? "open" : "running", note(p), p.ci === "unknown" ? null : p.since)), ...fresh.map((p) => prRow(p, "open", note(p)))]) },
    { id: "green", tone: "go", title: m.handIn ? "Green, not handed in" : "All checks passed", lead: m.handIn ? "Everything passed. It is being read, or waits for somebody to hand it in." : "It can be merged.", rows: oldest(rows("passed", "green")) },
    { id: "queue", tone: "go", title: "Waits to be merged", lead: "Goes in by itself as soon as its last check is green.", rows: oldest(rows("queue", "waiting")) },
  ];
  return { stuck: stuck.filter((g) => g.rows.length), going: going.filter((g) => g.rows.length), elsewhere: open.length - mine.length };
}

/** What could not be read, so that a short list is never taken for a quiet day. */
function unreadWords(m) {
  const s = m.sources?.github, db = m.sources?.db?.state, out = [];
  if (s?.state === "reading") out.push("The pull requests are still being read.");
  else if (s && s.state !== "ok") out.push(m.openPullRequests?.length ? "GitHub could not be read again just now, so the pull requests are as they were before." : "The pull requests cannot be read here, so only pieces of work stand below.");
  if (db === "error") out.push("The state database could not be read, so a hold may be missing.");
  return out;
}

function row(r, m, now) {
  const li = make("li"), text = make("div"), side = make("small", r.warn ? "w21-warn" : ""), bits = [];
  li.dataset.row = r.id;
  text.append(make("span", "", r.title));
  if (r.note) text.append(make("small", "", r.note));
  const age = r.at && Number.isFinite(Date.parse(r.at)) ? ago(r.at, now) : null;
  if (r.side && !(age && r.warn)) bits.push(r.side);
  if (age) {
    const e = make("span", "", `${r.word} for `);
    e.append(age);
    bits.push(e);
  }
  for (const p of r.pr ? [r.pr] : r.prs) bits.push(prLink(m, p));
  if (r.key) {
    const a = make("a", "w21-key", r.key);
    a.href = `#/status?t=${encodeURIComponent(r.key)}`;
    bits.push(a);
  }
  bits.forEach((b, i) => side.append(...(i ? [" · "] : []), b));
  li.append(text, side);
  return li;
}

function group(g, few, m, ui, go, now) {
  const box = make("section", `w21-ph w21-ph-${g.tone}`), head = make("header"), ul = make("ul"), id = `ph-${g.id}`, open = ui.all === id;
  box.dataset.phase = g.id;
  head.append(make("h3", "", g.title), make("b", "", fmt(g.rows.length)), ...(g.at ? [make("span", "w21-ph-at", g.at)] : []), make("p", "", g.lead));
  ul.append(...(open ? g.rows : g.rows.slice(0, few)).map((r) => row(r, m, now)));
  box.append(head, ul);
  if (g.rows.length > few) {
    const b = btn("w21-more", open ? "Show fewer" : `Show all ${fmt(g.rows.length)}`, () => go({ all: open ? "" : id }));
    b.setAttribute("aria-expanded", String(open));
    box.append(b);
  }
  return box;
}

export function phaseView(m, items, held, all, ui, go, now) {
  const groups = phaseGroups(m, items, held, all), el = make("div", "w21-phases"), pair = make("div", "w21-pair"), n = groups.elsewhere, blind = m.openPullRequests == null && m.sources?.github?.state !== "ok";
  for (const text of unreadWords(m)) el.append(make("p", "w21-written w21-warn", text));
  if (n) el.append(make("p", "w21-written", `${fmt(n)} open pull ${n === 1 ? "request belongs" : "requests belong"} to another version or to none, and ${n === 1 ? "is" : "are"} not here.`));
  for (const [id, title, lead, none, few] of [
    ["stuck", "Stuck", "Grouped by what holds it. The right side says where it stands.", "Nothing is stuck.", STUCK_SHOWN],
    ["going", "Under way", "Grouped by phase, in the order a change goes through them.", "Nothing is under way.", GOING_SHOWN],
  ]) {
    const col = make("section"), h = make("h2", "", title), sum = groups[id].reduce((a, g) => a + g.rows.length, 0);
    col.dataset.side = id;
    h.append(" ", make("span", "w21-count", sum || !blind ? fmt(sum) : "–"));
    col.append(h, make("p", "", sum ? lead : blind ? "Not known, because the pull requests cannot be read." : none), ...groups[id].map((g) => group(g, few, m, ui, go, now)));
    pair.append(col);
  }
  el.append(pair);
  return el;
}
