// The Status page: its frame, its reads and its state. app.js makes one and drives it.
import { STATUS_VIEWS, DROPPED, ago, btn, float, fmt, fresh, has, indexOf, jiraLink, list, liveSteps, make, many, pageHead, pctDone, prLink, progress, sourceLine, span, stageOf, stepLabel, unfloat, versionName, versionPick } from "./status.js";
import { CLEAR, breakdown, depth, match, rowsOf, scopeCounts, trailOf } from "./status-breakdown.js";
import { keepStream, ticketPage, ticketTop } from "./status-ticket.js";
import { NOT_SHOWN, VIEW_EVENT, fleetHealth, loadNeeds, needsLine, needsPage, viewSettings } from "./status-notes.js";
import { columns, deskMessages, kept, live, liveData } from "./status-live.js";
import { READY, partitionWork, weigh, withItems } from "./status-items.js";
import { noLedger, nowView, orderChanged, totalLine, writtenLine } from "./status-now.js";
import { dropsFor, listsDropped } from "./status-dropped.js";
import { alertBlock, chiefAlerts } from "./status-alerts.js";
import { machineFigures } from "./status-machines.js";
import { deskFigures } from "./status-desk.js";
import { STALE_LINK } from "./nav.js";
import { startView } from "./status-start.js";
import { waves } from "./status-waves.js";
import { INTRO, workflow } from "./status-workflow.js";
import { followReader } from "./status-follow.js";

/** Live and Waves say how old the list of open work is, unless nobody keeps it. */
function listAge(work, view) {
  if (!work || noLedger(work) || !["live", "waves"].includes(view)) return [];
  const line = writtenLine(work, "ledger", Date.now());
  return [make("span", line.className.includes("w21-warn") ? "w21-warn" : "", line.textContent)];
}

const VIEWS = { now: nowView, breakdown, live, waves, workflow };
const SILENT = "The server does not answer.";
const TICK_MS = 10_000, AGAIN_MS = 2_000, READ_LIMIT_MS = 30_000, PAUSE_MS = 15_000, START_MS = 60_000;
const today = () => Math.floor(Date.now() / 86_400_000);
const KEPT = ["v", "view", "t", "sub", "by", "health", "all", "place", "who", "nb", "nf", "np", "nq", "ds", "dq", "dw", "da", "wm", "wf", "wx", ...Object.keys(CLEAR)];
const LEVEL = ["v", "view", "by", "promise", "group"];

const readAddress = () => {
  const m = /^#\/status(?:\?([^#]*))?$/.exec(location.hash);
  if (!m) return null;
  const p = new URLSearchParams(m[1] ?? ""), ui = Object.fromEntries(KEPT.map((k) => [k, p.get(k) ?? ""]));
  if (ui.view !== "needs" && !Object.hasOwn(VIEWS, ui.view)) ui.view = "";
  if (ui.by !== "prio") ui.by = "promise";
  return ui;
};
const addressOf = (ui) => {
  const p = new URLSearchParams(KEPT.filter((k) => has(ui[k]) && !(k === "by" && ui.by === "promise")).map((k) => [k, String(ui[k])]));
  return `${location.pathname}${location.search}#/status${p.size ? `?${p}` : ""}`;
};
const storage = () => { try { return localStorage; } catch (_) { return null; } };

const signature = (el) => [el.tagName, el.className, el.getAttribute("aria-label") ?? "", JSON.stringify({ ...el.dataset }), el.matches("input,select") ? "" : el.textContent].join("|");
const pathOf = (host, el) => {
  const path = [];
  for (let e = el; e !== host; e = e.parentElement) path.unshift([...e.parentElement.children].indexOf(e));
  return path;
};
const KEEP_OPEN = [".w21-next", ".w21-parked-more"];
/** Where the reader is: the scrolled boxes, the window and the focused control. */
function remember(host) {
  const nth = new Map(), boxes = [], el = host.contains(document.activeElement) && document.activeElement !== host ? document.activeElement : null;
  for (const e of host.querySelectorAll("*")) {
    const cls = e.getAttribute("class") ?? "", n = nth.get(cls) ?? 0;
    nth.set(cls, n + 1);
    if (e.scrollLeft || e.scrollTop) boxes.push([cls, n, e.scrollLeft, e.scrollTop]);
  }
  const text = el?.matches("input") ? [el.selectionStart, el.selectionEnd] : null;
  return { boxes, open: KEEP_OPEN.filter((s) => !!host.querySelector(`${s}[open]`)), x: scrollX, y: scrollY, focus: el && { tag: el.tagName, sig: signature(el), path: pathOf(host, el), text } };
}
function recall(host, was, moved) {
  if (!moved) {
    for (const s of was.open) host.querySelector(s)?.setAttribute("open", "");
    for (const [cls, n, left, top] of was.boxes) {
      const e = [...host.querySelectorAll("*")].filter((x) => (x.getAttribute("class") ?? "") === cls)[n];
      if (e) { e.scrollLeft = left; e.scrollTop = top; }
    }
  }
  if (was.focus) {
    const { tag, sig, path, text } = was.focus, there = path.reduce((e, i) => e?.children[i], host);
    const same = [...host.querySelectorAll(tag)].filter((e) => signature(e) === sig);
    const el = same.includes(there) ? there : same[0] ?? (!moved && there?.tagName === tag ? there : host.querySelector("h1"));
    el?.focus({ preventScroll: true });
    if (text && el?.matches("input")) el.setSelectionRange(...text);
  }
  if (!moved && (scrollX !== was.x || scrollY !== was.y)) scrollTo({ left: was.x, top: was.y, behavior: "instant" });
}

/**
 * @param {{ token: string, onNeeds: (needs: { asks: object[], notReady: object[], notes: object[], owed: object }) => void }} page
 *   Read page.token on every request and never copy it: a tab can sign in after the page was made.
 *   onNeeds runs after every read, a failed one too.
 * @returns {{ render: () => string, mount: () => () => void, load: () => Promise<void> }}
 *   render gives the host element, mount fills it and returns the function that takes it down, load reads the model.
 */
export function statusPage(page) {
  let ui = { ...CLEAR, v: "", view: "", t: "", sub: "", by: "promise", health: "", all: "", place: "", nf: "", np: "", nq: "" };
  let host = null, answer = null, etag = "", closed = null, at = {}, lastKnown = false, failed = "", unknown = "", chain = null, more = {}, moves = {}, movesFor = "", shownModel = null, start = null, startAt = 0;
  let running = null, reads = 0, left = null, again = null, drawnOn = null;
  const asked = { chain: false, more: new Set() };

  const ask = (query, headers = {}) => fetch(`/api/status${query.size ? `?${query}` : ""}`, { headers: { "X-Himmel-Token": page.token, ...headers }, cache: "no-store", signal: AbortSignal.timeout(READ_LIMIT_MS) });
  const queryOf = (v, rest = {}) => new URLSearchParams({ ...(v ? { version: v } : {}), ...rest });
  const versionOf = (m) => m?.version?.name ?? "";
  /** Without a view in the address the page opens on Breakdown where there are tickets but no record of work, else on Now. */
  const land = () => {
    ui.userView = !!answer?.userView;
    if (ui.userView) ui = { ...ui, promise: "", owed: "", view: ui.view === "needs" ? "" : ui.view };
    if (answer && !ui.view) ui.view = !answer.work && (answer.tickets.length || answer.versions.some((v) => v.total)) ? "breakdown" : "now";
  };
  /** GitHub or the open questions are still on their way, so the page asks again. */
  const reading = (m = answer) => m?.owed?.reading ?? (m?.userView && m.sources.github.state === "reading");
  const adopt = () => {
    const now = readAddress();
    if (now) ui = { ...ui, ...now };
    land();
  };
  const compose = () => { shownModel = answer && { ...answer, closed: closed?.tickets ?? null, chain, more, moves }; };

  function crumbsOf(m) {
    const home = [m.version ? versionName(m.version) : "All tickets", () => go({ ...CLEAR, t: "", sub: "", view: "breakdown" })];
    if (ui.view === "needs" && !has(ui.t)) return [home, ["Needs you", null]];
    if (ui.view === "now" && !has(ui.t)) return [home, ["Now", null]];
    const levels = ui.view === "breakdown" || has(ui.t) ? trailOf(m, ui).map(([name, patch]) => [name, () => go({ ...patch, t: "", sub: "" })]) : [];
    return [home, ...levels];
  }
  function prAge(m) {
    const source = m.sources.github, time = Date.parse(at.github ?? source.at ?? "");
    const old = source.stale || source.state !== "ok" || failed;
    const when = Number.isFinite(time) ? `read ${span(Date.now() - time)} ago` : "read time unknown";
    const label = source.state === "error" ? "GitHub unavailable · last good" : "GitHub ·";
    return make("span", old ? "w21-pr-age w21-warn" : "w21-pr-age", `${label} ${when}${old ? " · may be out of date" : ""}`);
  }
  function prCount(m) {
    if (m.sources.github.state === "reading") return [];
    if (!m.openPullRequests && m.sources.github.state === "absent" && fresh(m)) return [];
    if (!m.openPullRequests) return [make("span", "w21-warn", "Open pull request count unavailable")];
    const toggle = btn("w21-lnk", `${many(m.openPullRequests.length, "open pull request")} in this repository`, () => go({ showPrs: !ui.showPrs }));
    toggle.setAttribute("aria-expanded", String(!!ui.showPrs));
    return [toggle, prAge(m)];
  }
  function prList(m) {
    const box = make("section", "w21-order"), rows = m.openPullRequests;
    box.setAttribute("aria-label", "Open pull requests");
    if (!rows.length) box.append(make("p", "", "No open pull requests in this repository."));
    for (const [scope, label] of [["here", m.version ? "This version" : "With a ticket"], ["elsewhere", "Other versions or no version"], ["unlinked", "No known ticket"]]) {
      const group = rows.filter((p) => p.scope === scope);
      if (!group.length) continue;
      const items = make("ul"), now = Date.now();
      for (const p of group) {
        const row = make("li"), stepText = p.pullStep ?? stepLabel(m, p.step);
        const parts = [prLink(m, p), p.draft && !p.pullStep ? "Draft" : "", stepText, p.who && `for ${p.who}`, Number.isFinite(Date.parse(p.since ?? "")) && ago(p.since, now), p.ticket && jiraLink(m, p.ticket)].filter(Boolean);
        row.append(...parts.flatMap((x, i) => (i ? [" · ", x] : [x])));
        items.append(row);
      }
      box.append(make("h2", "", `${label} · ${fmt(group.length)}`), items);
    }
    return box;
  }
  function inColumns(m, seen) {
    const table = withItems(m), zoom = table.stages.find((s) => s.id === seen.zoom && s.id !== "done");
    const cols = zoom ? [zoom] : columns(table, seen), rows = kept(table, seen);
    return (s) => (cols.some((c) => c.id === s.id) ? weigh(rows.filter((t) => stageOf(t.step) === s.id)) : 0);
  }
  function otherVersionsBox(m, otherRows, otherTickets) {
    const box = make("section", "w21-order w21-other-list");
    box.setAttribute("aria-label", "In other versions");
    const items = m.work ? otherRows : otherTickets;
    const grouped = new Map();
    for (const r of items) {
      const v = r.version ?? "none";
      if (!grouped.has(v)) grouped.set(v, []);
      grouped.get(v).push(r);
    }
    const order = [...(m.versions ?? []).map((v) => v.name).filter((n) => grouped.has(n)), ...[...grouped.keys()].filter((n) => !(m.versions ?? []).some((v) => v.name === n))];
    const repo = m.prBase?.split("/").slice(-2).join("/") ?? "";
    const now = Date.now();
    for (const ver of order) {
      const rows = grouped.get(ver), head = make("h2"), ul = make("ul");
      head.append(`${versionName({ name: ver })} · ${fmt(rows.length)} `, btn("w21-lnk", `Open ${versionName({ name: ver })}`, () => go({ v: ver, showOther: false })));
      for (const r of rows) {
        const li = make("li"), info = make("div"), meta = make("small");
        if (m.work) {
          const state = make("span", "", r.stage || (r.state === "open" ? "not started" : r.state));
          const bits = [r.key && btn("w21-lnk", r.key, () => go({ v: ver, t: r.key, showOther: false })), ...r.prs.map((n) => prLink(m, { repo, number: n })), r.who || "Nobody has it", Number.isFinite(Date.parse(r.since ?? "")) && ago(r.since, now)].filter(Boolean);
          meta.append(...bits.flatMap((x, i) => (i ? [" · ", x] : [x])));
          info.append(make("b", "", r.text), meta);
          li.append(info, state);
        } else {
          const state = make("span", "", stepLabel(m, r.step));
          const bits = [btn("w21-lnk", r.key, () => go({ v: ver, t: r.key, showOther: false })), ...(r.prs ?? []).map((p) => prLink(m, p)), Number.isFinite(Date.parse(r.changed ?? "")) && ago(r.changed, now)].filter(Boolean);
          meta.append(...bits.flatMap((x, i) => (i ? [" · ", x] : [x])));
          info.append(make("b", "", r.title), meta);
          li.append(info, state);
        }
        ul.append(li);
      }
      box.append(head, ul);
    }
    return box;
  }
  function followUpCounts(c) {
    if (ui.view !== "breakdown") return [];
    const out = [];
    if (c.remainder) out.push(make("span", "w21-unfinished", `${fmt(c.remainder)} with leftover work`));
    if (c.residual) out.push(make("span", "w21-extras", `${fmt(c.residual)} found in review`));
    return out;
  }
  function countLine(m, seen) {
    const filtered = (ui.view === "breakdown" || (ui.view === "live" && has(ui.dropped))) && KEPT.some((k) => Object.hasOwn(CLEAR, k) && k !== "step" && has(ui[k])), k = m.counts;
    if (ui.view === "live") {
      const d = liveData(m, seen), vName = m.version ? versionName(m.version) : "", inVer = vName ? ` in ${vName}` : "";
      const of = ui.place ? ` in ${ui.place === "none" ? "no place" : `place ${ui.place}`}` : "", by = ui.who ? ` ${ui.who === "none" ? "without an owner" : `with ${ui.who}`}` : "";
      const asTicket = (t) => ({ type: "", priority: "", area: "", labels: [], parent: null, jira: "", promise: 0, owed: 0, ...t });
      const inBand = (t) => (t.sessions ?? []).some((s) => s.kind !== "chief") || stageOf(t.step) !== "todo" || READY.has(t.step);
      const otherSeen = { ...seen, epics: null, promise: "" };
      const otherTickets = m.work ? [] : (m.otherLive ?? []).filter((t) => (d.stage ? stageOf(t.step) === d.stage.id : inBand(t)) && match(asTicket(t), otherSeen));
      const otherCount = m.work ? d.otherRows.length : otherTickets.length;
      const otherBtn = otherCount ? [(() => {
        const b = btn("w21-lnk w21-other-versions", `in other versions: ${fmt(otherCount)}`, () => go({ showOther: !ui.showOther }));
        b.setAttribute("aria-expanded", String(!!ui.showOther));
        return b;
      })()] : [];
      const share = !filtered && !ui.place && !ui.who ? [make("b", "", pctDone(k.done, k.total)), `done · ${fmt(k.done)} of ${fmt(k.total)} tickets`] : [];
      const head = make("span", "w21-live-count");
      if (m.work) {
        if (d.visible < d.tracks) {
          head.append(make("b", "", fmt(d.visible)), d.count === d.tracks
            ? ` of ${fmt(d.tracks)} rows of open work${inVer}${of}${by}`
            : ` of ${fmt(d.tracks)} tracks · ${fmt(d.count)} rows of open work${inVer}${of}${by}`);
        } else if (d.count !== d.tracks) {
          head.append(make("b", "", fmt(d.visible)), ` ${d.visible === 1 ? "track" : "tracks"} · ${fmt(d.count)} rows of open work${inVer}${of}${by}`);
        } else {
          head.append(make("b", "", fmt(d.visible)), ` ${d.visible === 1 ? "row" : "rows"} of open work${inVer}${of}${by}`);
        }
        const parts = d.bands ? [make("span", "", `${fmt(weigh(d.bands.now))} worked on now`), make("span", "", `${fmt(weigh(d.bands.queue))} waiting in a queue`), make("span", "", `${fmt(weigh(d.bands.next))} next in line`)] : [];
        return {
          count: inColumns(m, seen),
          sub: [...share, head, ...parts, ...(m.work.lost ? [make("span", "w21-warn", `${fmt(m.work.lost)} left out`)] : []), ...otherBtn],
          other: ui.showOther && otherCount ? otherVersionsBox(m, d.otherRows, []) : null,
        };
      }
      head.append(make("b", "", fmt(d.visible)), d.visible < d.tracks
        ? ` of ${fmt(d.tracks)} open tickets${inVer}`
        : ` ${d.visible === 1 ? "open ticket" : "open tickets"}${inVer}`);
      return {
        count: inColumns(m, seen),
        sub: [...share, head, ...(k.ciUnknown ? [make("span", "w21-warn", `CI is not known for ${many(k.ciUnknown, "linked pull request")}`)] : []), ...otherBtn],
        other: ui.showOther && otherCount ? otherVersionsBox(m, [], otherTickets) : null,
      };
    }
    if (!filtered) {
      const all = (s) => s.unread ? m.tickets.filter((t) => stageOf(t.step) === s.id).length : liveSteps(s).filter((x) => x.id !== DROPPED).reduce((n, x) => n + (x.count ?? 0), 0);
      const share = [make("b", "", pctDone(k.done, k.total)), `done · ${fmt(k.done)} of ${fmt(k.total)} tickets`];
      if (m.work && ui.view === "waves") return { count: all, sub: [...(ui.place || ui.who ? [] : share), ...totalLine(partitionWork(m).here ?? m.work, ui)], other: null };
      return { count: all, sub: [...share, make("span", "", many(k.open, "open ticket")), ...followUpCounts(k), ...(k.ciUnknown ? [make("span", "w21-warn", `CI is not known for ${many(k.ciUnknown, "linked pull request")}`)] : [])], other: null };
    }
    const c = scopeCounts(m, ui), done = c.stage.done ?? 0;
    const sub = !m.closed ? [make("b", "", fmt(c.open)), "open · the merged ones are still being read", ...followUpCounts(c)]
      : list(ui.hide).includes("done") ? [make("b", "", fmt(c.total)), "tickets in the columns shown", ...followUpCounts(c)]
        : [make("b", "", pctDone(done, c.total)), `done · ${fmt(done)} of ${fmt(c.total)} tickets`, make("span", "", `${fmt(c.open)} open`), ...followUpCounts(c)];
    return { count: (s) => c.stage[s.id] ?? 0, sub, other: null };
  }
  function notStarted(m) {
    const rows = ui.view === "breakdown" && m.closed && !ui.step ? rowsOf(m, ui) : [], still = rows.filter((r) => r.counts.open && !r.counts.moving).length;
    const word = { promise: "promises", prio: "priorities", group: "epics and areas" }[rows[0]?.field];
    return still ? [make("span", "", `${fmt(still)} of ${fmt(rows.length)} ${word} not started`)] : [];
  }
  function orderBox({ title, rows, unread }, drops) {
    const box = make("section", "w21-order");
    const groups = rows.some((r) => r.place) ? [["In front", "front"], ["Behind", "behind"], ["Parked", "parked"]].map(([head, place]) => [head, rows.filter((r) => r.place === place)]) : [[title, rows]];
    if (unread) box.append(make("h2", "", title), make("p", "", "The record of this order could not be read."));
    for (const [head, group] of groups.filter(([, g]) => g.length)) box.append(make("h2", "", head), orderList(group, drops));
    if (drops.rest.length) {
      const rest = make("ol");
      rest.append(...drops.rest);
      box.append(make("h2", "", "Dropped work on no line"), rest);
    }
    return box;
  }
  function orderList(rows, drops) {
    const list = make("ol");
    for (const row of rows) {
      const keys = make("small");
      for (const key of row.keys) {
        const a = make("a", "", key);
        a.href = `#${addressOf({ ...ui, t: key }).split("#")[1]}`;
        keys.append(a);
      }
      const item = make("li"), name = make("div");
      name.append(make("b", "", row.title), ...(row.note ? [make("p", "", row.note)] : []), ...(row.why ? [make("p", "", `${row.state[0].toUpperCase()}${row.state.slice(1)}: ${row.why}`)] : []), ...(row.wait ? [make("p", "", `Waits for ${row.wait}`)] : []), ...(row.onMain ? [make("p", "", row.onMain)] : []), ...drops.under(row).map((text) => make("p", "", text)), keys);
      item.append(name);
      if (row.state) {
        const state = make("span", "", row.state);
        state.dataset.state = row.state;
        item.append(state);
      }
      list.append(item);
    }
    return list;
  }
  function content(m) {
    const seen = { ...ui, epics: indexOf(m).epics, prefs: viewSettings(storage()) }, crumbs = crumbsOf(m), ages = sourceLine(m, at, Date.now(), failed);
    if (has(ui.t)) {
      const { title, trail, sub } = ticketTop(m, seen), from = ui.view === "needs" ? "Needs you" : STATUS_VIEWS.find(([id]) => id === ui.view)[1];
      const back = btn("w21-goback", `← Back to ${from}`, () => go({ t: "", sub: "" }));
      return [pageHead({ ui: seen, go, trail: [...crumbs, ...trail.map(([name, patch]) => [name, patch && (() => go(patch))])], title, sub, tail: [ages], back }), ticketPage(m, seen, go, () => page.token)];
    }
    if (ui.view === "needs") return needsView(seen, crumbs, m.work);
    if (ui.view === "now" && !m.work) return [pageHead({ ui: seen, go, trail: crumbs, title: "Where things stand", sub: [], tail: [ages] }), startView(start, seen, go)];
    if (ui.view === "now") {
      const now = nowView({ ...m, owed: needsOf(true).owed }, seen, go);
      const choice = versionPick(m, go);
      const sub = [...(m.top?.changed ? [make("span", "", orderChanged(m.top.changed, Date.now()))] : []), ...(choice ? [choice] : [])];
      return [pageHead({ ui: seen, go, trail: crumbs, ...(m.top?.heading ? { over: "Where we're heading", title: m.top.heading } : { title: "Where things stand" }), sub, tail: [ages] }), now];
    }
    if (ui.view === "workflow") return [pageHead({ ui: seen, go, trail: [crumbs[0], ["Workflow", null]], title: "How a change ships", sub: [make("span", "", INTRO), ...(m.openPullRequests ? [prAge(m)] : [])], tail: [ages, ...health()] }), workflow({ ...m, follow: readFollowed(ui.wf) }, seen, go)];
    ages.append(...listAge(m.work, ui.view));
    const { count, sub, other } = countLine(m, seen), title = ui.view === "breakdown" && depth(ui) ? crumbs.at(-1)[0] : crumbs[0][0], choice = versionPick(m, go);
    const expanded = [...(ui.showPrs && m.openPullRequests ? [prList(m)] : []), ...(other ? [other] : [])];
    return [pageHead({ ui: seen, go, trail: crumbs, title, sub: [...sub, ...prCount(m), ...notStarted(m), ...(choice ? [choice] : [])], tail: [...expanded, progress(m, count, go), ages, ...health()] }), ...(m.alerts && !m.work ? [alertBlock(m.alerts, seen, go, Date.now(), !m.userView)] : []), make("div", "w21-hint w21-changed", `Last change ${new Date(m.changedAt ?? m.generatedAt).toTimeString().slice(0, 5)}`),...(m.order && ui.view === "breakdown" && !depth(ui) ? [orderBox(m.order, dropsFor(m.order.rows, m.work?.audit?.pieces ?? [], m.version?.name ?? null, listsDropped(m, ui)))] : []), VIEWS[ui.view](m, seen, go)];
  }
  const readFollowed = followReader(() => page.token, () => { if (ui.view === "workflow") draw(); });
  const machines = machineFigures(() => page.token, () => draw()), desk = deskFigures(() => page.token, () => draw());
  const needsOf = (own = false) => {
    if (answer?.userView) return NOT_SHOWN;
    let owed = failed ? { state: "failed", reason: failed } : answer?.owed ?? { state: "ok" };
    if (own && !failed && answer?.work?.lists?.needs && owed.reading?.includes("questions")) {
      const { reading, ...rest } = owed, kept = reading.filter((p) => p !== "questions");
      owed = kept.length ? { ...rest, reading: kept } : rest;
    }
    return { asks: answer?.asks ?? [], notReady: answer?.notReady ?? [], notes: answer?.notes ?? [], owed };
  };
  function needsView(seen, crumbs, work) {
    const needs = needsOf(true);
    return [pageHead({ ui: seen, go, trail: crumbs, title: "Needs you", sub: [needsLine(needs)], tail: work?.lists.needs ? [writtenLine(work, "needs", Date.now())] : [] }), needsPage(needs)];
  }
  function health() {
    const needs = needsOf();
    if (needs.owed.state === "off") return [];
    const parts = [desk.lines(), machines.lines()].filter(Boolean);
    const rented = parts.length ? { early: parts.map((p) => p.early).filter(Boolean).join(" "), rows: parts.flatMap((p) => p.rows) } : null;
    const alerts = chiefAlerts(answer?.alerts, Date.now());
    if (needs.owed.state === "absent" && !needs.notes.length && !needs.notReady.length && !rented && !alerts.length) return [];
    const box = fleetHealth(needs, rented, alerts);
    box.open = ui.health === "1";
    box.ontoggle = () => {
      const open = box.open ? "1" : "";
      if (!host || open === ui.health) return;
      ui.health = open;
      history.replaceState(null, "", addressOf(ui));
    };
    return [box];
  }
  function waiting() {
    if (failed && ui.view === "needs" && !has(ui.t)) return needsView({ ...ui }, [["Needs you", null]]);
    const box = make("div", "w21-none", failed || unknown || (ui.v ? `Reading ${versionName({ name: ui.v })}…` : "Reading the status…"));
    box.setAttribute("role", "status");
    if (unknown) box.append(btn("w21-chip", "Open the running version", () => go({ v: "" })));
    return [make("h1", "", "Status"), box, ...(failed && ui.health === "1" ? health() : [])];
  }
  function draw(moved = false) {
    if (!host) return;
    const was = remember(host);
    drawnOn = today();
    unfloat();
    host.dataset.view = has(ui.t) ? "ticket" : ui.view;
    host.dataset.ready = String(!!shownModel);
    host.replaceChildren(...(shownModel ? content(shownModel) : waiting()));
    keepStream(has(ui.t) && !host.querySelector(".w21-subpage") ? ui.t : "", host);
    const h1 = host.querySelector("h1");
    if (h1) h1.tabIndex = -1;
    recall(host, was, moved);
    if (moved && host.getBoundingClientRect().top < 0) host.scrollIntoView({ block: "start" });
  }
  function redrawAges() {
    if (shownModel?.work && ui.view === "now" && !has(ui.t)) return draw();
    if (shownModel && ui.view === "needs" && !has(ui.t)) return drawnOn === today() ? host?.querySelector(".w21-written")?.replaceWith(writtenLine(shownModel.work, "needs", Date.now())) : draw();
    host?.querySelector(".w21-pr-age")?.replaceWith(prAge(shownModel));
    const old = host?.querySelector(".w21-src");
    if (!old || !shownModel) return draw();
    const now = Date.now();
    old.replaceWith(sourceLine(shownModel, at, now, failed));
    const desks = host.querySelector(".w21-desks");
    if (desks) desks.replaceWith(deskMessages(shownModel, now)[1]);
    for (const e of host.querySelectorAll("[data-since]")) e.textContent = span(now - Date.parse(e.dataset.since));
  }

  function go(patch) {
    const next = { ...ui, ...patch }, differs = (k) => String(next[k] ?? "") !== String(ui[k] ?? ""), changed = KEPT.filter(differs);
    if (LEVEL.some((k) => changed.includes(k)) && !("step" in patch)) next.step = "";
    if (changed.length) {
      if (!("page" in patch)) next.page = 0;
      if (!("shown" in patch)) next.shown = undefined;
    }
    if (changed.includes("t")) {
      next.allSubs = false;
      if (!("sub" in patch)) next.sub = "";
    }
    const before = addressOf(ui), after = addressOf(next), newVersion = changed.includes("v");
    ui = next;
    if (after !== before) history[changed.every((k) => k === "q" || k === "dq" || k === "nq") ? "replaceState" : "pushState"](null, "", after);
    if (newVersion) {
      next.showOther = false;
      answer = closed = null;
      failed = unknown = "";
      compose();
    }
    draw(changed.some((k) => LEVEL.includes(k) || k === "t" || k === "sub"));
    if (newVersion) load();
    else extras();
  }

  /** What only some pages need: the chain file and the titles of one ticket's merged pull requests. */
  function extras() {
    const once = async (flag, get, put) => {
      if (asked[flag]) return;
      asked[flag] = true;
      try {
        const r = await get();
        if (r.ok) put(await r.json());
        else if (r.status !== 404) asked[flag] = false;
      } catch (_) { asked[flag] = false; return; }
      compose();
      draw();
    };
    if (ui.view === "breakdown" || has(ui.t)) once("chain", () => fetch("/chain-w21.json"), (v) => { chain = v; });
    if (has(ui.t) && answer && !asked.more.has(ui.t)) readTicket(ui.t);
    readMoves(has(ui.t) && answer && !answer.tracker && !ui.t.includes("#") ? ui.t : "");
    readStart();
  }
  /** The start view asks for its own part, at most once a minute. */
  async function readStart() {
    if (!host || ui.view !== "now" || has(ui.t) || !answer || answer.work || Date.now() - startAt < START_MS) return;
    startAt = Date.now();
    let got = "failed";
    try {
      const r = await ask(queryOf("", { part: "start" }));
      if (r.ok) got = await r.json();
    } catch (_) { got = "failed"; }
    if (got === "failed" && start) return;
    if (JSON.stringify(got) === JSON.stringify(start)) return;
    start = got;
    if (ui.view === "now") draw();
  }
  async function readTicket(key) {
    asked.more.add(key);
    let got = "failed";
    try {
      const r = await ask(queryOf("", { part: "ticket", t: key }));
      got = r.ok ? await r.json() : r.status === 404 ? "missing" : "failed";
    } catch (_) { got = "failed"; }
    if (got === "failed") asked.more.delete(key);
    const old = more[key];
    if (got === old || (got === "failed" && typeof old === "object") || JSON.stringify(got) === JSON.stringify(old)) return;
    more = { ...more, [key]: got };
    compose();
    if (ui.t === key) draw();
  }

  /** The stage moves of a ticket, asked from Jira each time its page is opened. */
  async function readMoves(key) {
    if (key === movesFor) return;
    movesFor = key;
    if (!key) return;
    let got = "failed";
    try {
      const r = await ask(queryOf("", { part: "history", t: key }));
      if (r.ok) got = (await r.json()).events;
    } catch (_) { got = "failed"; }
    if (got === "failed" && moves[key]) return;
    moves = { ...moves, [key]: got };
    compose();
    if (ui.t === key) draw();
  }

  async function readClosed(v, gen) {
    try {
      const r = await ask(queryOf(v, { part: "closed" }));
      const got = r.ok ? await r.json() : null;
      if (gen === reads && got && Array.isArray(got.tickets)) closed = { v, tag: got.tag, tickets: got.tickets };
    } catch (_) { return; }
  }
  const times = (r) => { try { at = JSON.parse(r.headers.get("X-Himmel-Sources-At")) ?? {}; } catch (_) { at = {}; } at.heard = new Date().toISOString(); };
  const refused = (status) => (status === 401 ? (page.token ? `${STALE_LINK}.` : "This tab is not signed in. Open the address that himmelctl ui printed, or log in at /login.")
    : `The status could not be read: the server answered ${status}.`);

  /** A read failed or has no answer yet: what the page shows stays, and it says so. */
  function lost(why) {
    const was = failed;
    failed = why;
    if (failed === was) redrawAges();
    else draw();
    page.onNeeds?.(needsOf());
  }
  /** A page without content asks once for the last known state. */
  const askedWith = (known) => (known && etag ? { "If-None-Match": etag } : !answer && !lastKnown ? { "X-Himmel-Last-Known": "1" } : {});
  const firstFresh = () => !answer || !!at.kept;
  /** The last known state is whole, so it stays until the fresh one is. */
  const notWhole = (next) => answer && at.kept && reading(next);
  /** The 30 seconds run from the last answer. After a pause, such as a hidden tab, the read has all of them. */
  async function read(v, gen) {
    let r, next = null;
    const known = answer && versionOf(answer) === v, gap = Date.now() - Date.parse(at.heard ?? "");
    const silent = gap < PAUSE_MS ? setTimeout(() => { if (gen === reads && host) lost(SILENT); }, READ_LIMIT_MS - gap) : 0;
    try {
      r = await ask(queryOf(v), askedWith(known));
      if (r.ok) next = await r.json();
    } catch (_) { r = null; }
    clearTimeout(silent);
    if (gen !== reads) return;
    if (r?.status === 400 && !known) {
      unknown = `There is no version ${v}. `;
      draw();
      const needs = await loadNeeds(page.token);
      if (gen === reads) page.onNeeds?.(needs);
      return;
    }
    const was = failed;
    if (!r || (!r.ok && r.status !== 304)) return lost(r ? refused(r.status) : SILENT);
    if (notWhole(next)) return;
    const first = firstFresh(), keptAt = r.headers.get("X-Himmel-Last-Known");
    times(r);
    failed = unknown = "";
    if (keptAt) return showLast(next, keptAt);
    if (r.status === 304) {
      if (has(ui.t)) readTicket(ui.t);
      if (closed?.tag !== answer.closedTag) {
        await readClosed(v, gen);
        if (gen !== reads) return;
        compose();
        draw();
      } else if (was) draw();
      else redrawAges();
    } else {
      const name = versionOf(next);
      const stale = closed?.v !== name || closed.tag !== next.closedTag;
      if (closed?.v !== name) closed = null;
      etag = r.headers.get("ETag") ?? "";
      if (stale && first) {
        answer = next;
        settle(name, v);
      }
      if (stale) await readClosed(name, gen);
      if (gen !== reads) return;
      answer = next;
      asked.more.clear();
      settle(name, v);
    }
    report();
  }
  /** What the server knew last, with its age, while it reads again. One that this page cannot draw is not shown. */
  function showLast(model, when) {
    lastKnown = "new";
    at.kept = at.heard = when;
    answer = model;
    try {
      compose();
      adopt();
      draw();
    } catch (_) {
      answer = null;
      compose();
      draw();
    }
  }
  function report() {
    readStart();
    const needs = needsOf(true);
    if (!needs.owed.reading?.includes("questions")) page.onNeeds?.(needs);
  }
  function settle(name, asked) {
    compose();
    adopt();
    const now = readAddress();
    if (now && (now.v === asked || now.v === name) && (now.v !== name || now.view !== ui.view)) {
      ui.v = name;
      history.replaceState(null, "", addressOf(ui));
    }
    draw();
    extras();
  }
  function load() {
    adopt();
    machines.read();
    desk.read();
    const v = ui.v, token = page.token;
    if (running?.v === v && running.token === token) return running.promise;
    if (answer && v && versionOf(answer) !== v) {
      answer = closed = null;
      unknown = "";
      compose();
      draw();
    }
    const mine = { v, token, promise: read(v, ++reads).finally(() => {
      if (running !== mine) return;
      running = null;
      clearTimeout(again);
      const first = lastKnown === "new";
      if (first) lastKnown = true;
      if (host && !failed && (at.kept || reading())) again = setTimeout(() => { if (document.visibilityState === "visible") load(); }, first ? 0 : AGAIN_MS); // t13b-ok: one shot, cleared with the page
    }) };
    running = mine;
    return mine.promise;
  }

  function mount() {
    host = document.getElementById("w21-status");
    adopt();
    let tipFor = null;
    const show = (target) => {
      const el = target.closest?.("[data-tip]") ?? null;
      if (el === tipFor) return;
      unfloat();
      tipFor = el;
      if (el && (el.dataset.tipAlways || [el, ...el.children].some((x) => x.scrollWidth > x.clientWidth + 1 || x.scrollHeight > x.clientHeight + 1))) float(make("div", "w21-tip", el.dataset.tip), el);
    };
    const over = (e) => show(e.target), focus = (e) => { if (e.target.matches(":focus-visible")) show(e.target); };
    const leave = () => { unfloat(); tipFor = null; };
    const look = () => draw();
    const tick = () => { if (document.visibilityState === "visible") load(); };
    host.addEventListener("mouseover", over);
    host.addEventListener("mouseleave", leave);
    host.addEventListener("focusin", focus);
    host.addEventListener("focusout", leave);
    addEventListener(VIEW_EVENT, look);
    document.addEventListener("visibilitychange", tick);
    const timer = setInterval(tick, TICK_MS); // t13b-ok: a bounded 10 s tick that lives and dies with the open page
    draw();
    if (left?.address === addressOf(ui)) recall(host, left.was, false);
    left = null;
    if (!answer || failed || versionOf(answer) !== ui.v) load();
    else {
      extras();
      if (reading()) load();
    }
    return () => {
      clearInterval(timer);
      clearTimeout(again);
      removeEventListener(VIEW_EVENT, look);
      document.removeEventListener("visibilitychange", tick);
      leave();
      left = { address: addressOf(ui), was: remember(host) };
      queueMicrotask(() => { left = null; if (!host) keepStream(); });
      host = null;
    };
  }

  return { render: () => `<section class="w21-status" id="w21-status" aria-label="Status"></section>`, mount, load };
}
