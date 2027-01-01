// The Live view: one track for each piece of open work, in three bands. Waves and Workflow share the small helpers and the header here.
import { READY, brief, byPlace, inView, otherWorkEntry, partitionWork, says, weigh, whose, withItems } from "./status-items.js";
import { filters, match } from "./status-breakdown.js";
import { inPlace } from "./status-now.js";
import { STOP, stageSum, stepCount, unreadMark } from "./status.js";
import { droppedRows } from "./status-dropped.js";

export const make = (tag, cls, text) => {
  const el = document.createElement(tag);
  if (cls) el.className = cls;
  if (text != null) el.textContent = text;
  return el;
};
export const btn = (cls, text, fn) => {
  const b = make("button", cls, text);
  b.type = "button";
  if (fn) b.onclick = fn;
  return b;
};
export const press = (b, on) => (b.setAttribute("aria-pressed", String(!!on)), b);
export const tip = (el, text) => { if (text) el.title = text; return el; };
export const fmt = (n) => n.toLocaleString("en-US");
export const many = (n, word) => `${fmt(n)} ${word}${n === 1 ? "" : "s"}`;
/** Marks the stage; status-flow.css turns the mark into the colour --s. */
export const tint = (el, stage) => { el.dataset.s = stage; return el; };
export const swatch = (stage) => tint(make("span", "w21-sw"), stage);
export const seg = (label, options, value, fn) => {
  const g = make("div", "w21-seg");
  g.setAttribute("role", "group");
  g.setAttribute("aria-label", label);
  for (const [v, text] of options) g.append(press(btn("", text, () => fn(v)), v === value));
  return g;
};
export const pick = (label, options, value, fn) => {
  const s = make("select", "w21-pick");
  s.setAttribute("aria-label", label);
  for (const [v, text] of options) {
    const o = make("option", "", text);
    o.value = v;
    s.append(o);
  }
  s.value = value;
  s.onchange = () => fn(s.value);
  return s;
};
const link = (href, text) => {
  if (!href) return make("span", "w21-mono", text);
  const a = make("a", "w21-mono", text);
  a.href = href;
  a.target = "_blank";
  a.rel = "noopener";
  return a;
};
export const jiraLink = (model, key) => link(model.jiraBase && `${model.jiraBase}/browse/${encodeURIComponent(key)}`, key);
/** The ticket, or the number of a row of the list that has none. */
export const idLink = (model, t) => (t.bare ? link("", t.key) : jiraLink(model, t.key));
export const prLink = (model, pr) => link(model.prBase?.endsWith(`/${pr.repo}`) && `${model.prBase}/pull/${pr.number}`, `PR #${pr.number}`);

export const stageOf = (ticket) => ticket.step.split("/")[0];
export const isOpen = (ticket) => stageOf(ticket) !== "done";
export const picked = (ui) => new Set((ui.step ?? "").split(",").filter(Boolean));
/** What the filters keep, leaving out the step filter: the header counts all steps, also while one of them is picked. */
export const kept = (model, ui) => inView(model, ui).filter((t) => isOpen(t) && match(t, { ...ui, step: "" }));
/** Blocker key -> how many open tickets wait on it, in this version and outside it. */
export function waiting(model) {
  const n = new Map(), add = (keys) => { for (const k of new Set(keys)) n.set(k, (n.get(k) ?? 0) + 1); };
  for (const t of model.tickets) if (isOpen(t)) add(t.blockedBy);
  for (const o of Object.values(model.outside)) if (!o.done) add(o.blockedBy ?? []);
  return n;
}

const GROUPS = [["To do", ["todo"]], ["In progress, no PR", ["agent", "built"]], ["In progress, PR open", ["review", "checks", "go"]]];
const hidden = (ui) => (ui.hide ?? "").split(",").filter(Boolean);
export const columns = (model, ui) => model.stages.filter((s) => s.id !== "done" && !hidden(ui).includes(s.id));

/** The workflow as a header, left to right. A step keeps only its tickets, × hides the column, Inside opens the stage. */
export function flowHead(grid, model, ui, go, tickets) {
  const stages = columns(model, ui), on = picked(ui), of = new Map();
  for (const t of tickets) of.set(t.step, (of.get(t.step) ?? 0) + weigh([t]));
  const choose = (ids, off) => { for (const id of ids) off ? on.delete(id) : on.add(id); go({ step: [...on].join(",") }); };
  grid.append(make("div", "w21-gb", "Tickets by stage"));
  for (const [label, ids] of GROUPS) {
    const n = stages.filter((s) => ids.includes(s.id)).length;
    if (!n) continue;
    const h = make("div", "w21-gb", label);
    h.style.setProperty("grid-column", `span ${n}`);
    grid.append(h);
  }
  grid.append(make("div"));
  for (const s of stages) {
    const live = s.steps.filter((x) => x.live).map((x) => x.id), all = live.length > 0 && live.every((id) => on.has(id));
    const n = live.reduce((sum, id) => sum + (of.get(id) ?? 0), 0), h = tint(make("div", "w21-sh"), s.id);
    const top = press(btn("w21-shb", "", () => live.length && choose(live, all)), all), l = make("span", "w21-l"), bar = make("i");
    bar.style.setProperty("width", `${Math.max(2, Math.round((100 * n) / Math.max(1, weigh(tickets))))}%`);
    l.append(swatch(s.id), s.label);
    top.append(l, make("b", "", stageSum(s, n)), bar);
    if (s.unread) { top.disabled = true; bar.remove(); top.querySelector("b").replaceChildren(unreadMark()); }
    const x = tip(btn("w21-hide", "×", () => go({ hide: [...hidden(ui), s.id].join(","), step: [...on].filter((id) => !live.includes(id)).join(",") })), "Hide this column");
    x.setAttribute("aria-label", `Hide ${s.label}`);
    const inside = tip(btn("w21-zin", "Inside ›", () => go({ view: "live", zoom: s.id, step: "" })), `Look inside “${s.label}”: its steps in order, one track for each ticket.`);
    inside.setAttribute("aria-label", `Look inside ${s.label}`);
    h.append(top, x, inside);
    grid.append(h);
  }
  const lead = make("div");
  lead.append(btn("w21-fewer", ui.lfew ? "Whole workflow" : "Fewer steps", () => go({ lfew: !ui.lfew })));
  if (!ui.lfew) lead.append(make("div", "w21-legend", "A dash: nothing reports this step yet."));
  grid.append(lead);
  for (const s of stages) {
    const col = make("div", "w21-fs");
    for (const x of s.steps) {
      if (x.live) {
        const b = press(btn("w21-ss", "", () => choose([x.id], on.has(x.id))), on.has(x.id));
        const n = of.get(x.id) ?? 0;
        b.append(make("b", "", stepCount(x, n)), make("span", "", x.label));
        if (s.unread) b.querySelector("b").replaceChildren(unreadMark());
        col.append(b);
      } else if (!ui.lfew) {
        const d = tip(make("div", "w21-ss w21-nf"), "Nothing reports this step yet.");
        d.append(make("b", "", "–"), make("span", "", x.label));
        col.append(d);
      }
    }
    grid.append(col);
  }
  if (ui.lfew) return;
  grid.append(make("div", "w21-gt w21-lead", "Gate to pass"));
  for (const s of stages) grid.append(tip(make("div", "w21-gt", s.gate), s.gateWhy));
}

const PRIO = ["Highest", "High", "Medium", "Low", "Lowest"];
const rank = (t) => { const i = PRIO.indexOf(t.priority); return i < 0 ? PRIO.length : i; };
const working = (t) => (t.sessions ?? []).filter((s) => s.kind !== "chief");
const busy = (t) => t.rows?.some((r) => r.busy);

/** A row of the list that waits is in the queue: somebody has it. A ticket on no row that waits is only counted, under rest. */
export function bands(model) {
  const out = { now: [], queue: [], next: [], rest: [] };
  for (const t of model.tickets) {
    if (!isOpen(t)) continue;
    out[working(t).length || busy(t) ? "now" : stageOf(t) !== "todo" ? "queue" : READY.has(t.step) ? "next" : t.rows ? "queue" : "rest"].push(t);
  }
  out.next.sort((a, b) => byPlace(a, b) || rank(a) - rank(b) || a.created.localeCompare(b.created));
  return out;
}

/** [count, line] of the first band. With no readable session store the count is unknown, not zero. */
export function nowLine(model, n) {
  if (model.sources.t3.state !== "ok") return [n ? fmt(n) : "–", n ? "Live sessions cannot be read now. This is the last good read." : "Live sessions cannot be read."];
  return [fmt(n), n ? "A running session names the ticket or its pull request." : "Nobody is working on these tickets."];
}

const KIND = { build: "building", design: "designing", review: "reviewing", other: "session running" };
const INSIDE = {
  todo: "A ticket gets a design, the design is approved, then it is ready to start. A ready ticket can still wait on another, or have parts already merged.",
  agent: "Handed to an agent, who builds it and tests its own work before anyone reviews it. Stuck and paused are side states.",
  built: "The proof runs first, in a sandbox or on a test machine. Then other agents review and the agent fixes. When tests, proof and review all pass on the same change, a pull request opens.",
  review: "A reviewer reads the pull request, the agent answers the comments, and that repeats until it is approved.",
  checks: "CI runs on every new change. A failure goes back to the agent, and CI runs again on the fix.",
  go: "CI passed and the agent says it is ready. A chief starts the final checklist and signs the go.",
};
const FURTHEST = ["go", "checks", "review", "built", "agent", "todo"];
const since = (ms) => new Date(ms).toLocaleString("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });

function track(grid, model, go, waits, cols, colOf, label, t) {
  const r = make("div", "w21-rowg"), cell = make("div", "w21-nmw"), opens = (cls, text) => (t.bare ? make("span", cls, text) : btn(cls, text, () => go({ t: t.key })));
  const name = tip(opens("w21-nm"), t.full ?? t.title), small = make("small"), n = waits.get(t.key), why = [says(t, ""), t.note].filter(Boolean).join(" · ") || (t.bare ? "" : "Open the ticket");
  r.dataset.ticket = t.key;
  name.append(make("span", "w21-nmt", t.title));
  const facts = [t.type, ...t.prs.map((pr) => prLink(model, pr)), idLink(model, t), t.dropped && "dropped before", n && `${n} wait${n === 1 ? "s" : ""} on this`, whose(t)].filter(Boolean);
  small.append(...facts.flatMap((x, i) => (i ? [" · ", x] : [x])));
  cell.append(name, small);
  for (const s of working(t)) cell.append(tip(make("small", "w21-on", [KIND[s.kind], s.model, s.since && `since ${since(s.since)}`].filter(Boolean).join(" · ")), s.title));
  if (busy(t) && !working(t).length) cell.append(make("small", "w21-on", KIND.other));
  const silent = t.rows?.find((x) => x.why === "silent");
  if (silent) cell.append(make("small", "w21-warn", `Marked as running, last word ${since(Date.parse(silent.since))}`));
  const red = t.prs.filter((pr) => pr.ci === "red");
  if (red.length) cell.append(make("small", "w21-stop", `Failing in CI: ${red.map((pr) => `#${pr.number}`).join(", ")}`));
  for (const pr of t.prs) {
    if (!pr.who && !pr.since) continue;
    const bits = [t.prs.length > 1 && `#${pr.number}`, pr.pullStep, pr.who && `waits for ${pr.who}`, Number.isFinite(Date.parse(pr.since ?? "")) && `since ${since(Date.parse(pr.since))}`].filter(Boolean);
    if (bits.length) cell.append(make("small", "w21-pr-meta", bits.join(" · ")));
  }
  r.append(cell);
  let past = true;
  const unread = model.stages.filter((s) => s.unread).map((s) => s.id), span = unread.includes(colOf(t)) ? cols.filter((id) => unread.includes(id)) : [];
  for (const k of cols) {
    if (span.includes(k)) {
      if (k !== span[0]) continue;
      const pill = tint(tip(opens("w21-pill", brief(t, label(t))), why), stageOf(t));
      pill.style.setProperty("grid-column", `span ${span.length}`);
      r.append(pill);
      past = false;
      continue;
    }
    if (k !== colOf(t)) { r.append(make("span", `w21-trk${past ? " w21-past" : ""}`)); continue; }
    past = false;
    const stop = t.step === "todo/waits" ? !t.rows : STOP.has(t.step);
    r.append(tint(tip(opens(`w21-pill${stop ? " w21-stop" : ""}`, brief(t, label(t))), why), stageOf(t)));
  }
  grid.append(r);
}

let dragged = false;
function zoomHead(grid, stage, cols, tickets, ui, go) {
  const lead = make("div", "w21-zl"), on = picked(ui);
  lead.append(btn("w21-goback", "← Whole workflow", () => go({ zoom: "", step: "" })), make("div", "w21-legend", "Tickets by step. Drag a step to reorder, or focus it and press the arrow keys. Click one to keep only its tickets."));
  grid.append(lead);
  const place = (id, to) => {
    if (!to || to === id) return;
    const next = cols.filter((x) => x !== id);
    next.splice(next.indexOf(to) + (cols.indexOf(id) < cols.indexOf(to) ? 1 : 0), 0, id);
    go({ lorder: { ...ui.lorder, [stage.id]: next } });
  };
  for (const id of cols) {
    const step = stage.steps.find((x) => x.id === id);
    const h = press(btn(`w21-zh${step.live ? "" : " w21-nf"}`, "", () => {
      if (dragged || !step.live) return;
      on.has(id) ? on.delete(id) : on.add(id);
      go({ step: [...on].join(",") });
    }), on.has(id));
    h.dataset.col = id;
    h.append(make("b", "", stepCount(step, weigh(tickets.filter((t) => t.step === id)))), make("span", "", step.label));
    if (stage.unread) h.querySelector("b").replaceChildren(unreadMark());
    if (!step.live) tip(h, "Nothing reports this step yet.");
    h.onpointerdown = (down) => {
      if (down.button) return;
      let moved = false;
      const under = (ev) => document.elementFromPoint(ev.clientX, ev.clientY)?.closest(".w21-zh");
      const clear = () => { for (const x of grid.querySelectorAll(".w21-over")) x.classList.remove("w21-over"); };
      const move = (ev) => {
        if (!moved && Math.abs(ev.clientX - down.clientX) < 8) return;
        moved = true;
        h.classList.add("w21-drag");
        clear();
        const o = under(ev);
        if (o && o !== h) o.classList.add("w21-over");
      };
      const stop = (ev) => {
        for (const [type, fn] of [["pointermove", move], ["pointerup", stop], ["pointercancel", stop]]) window.removeEventListener(type, fn);
        h.classList.remove("w21-drag");
        clear();
        if (!moved || ev.type === "pointercancel") return;
        dragged = true;
        setTimeout(() => { dragged = false; }, 0);
        place(id, under(ev)?.dataset.col);
      };
      for (const [type, fn] of [["pointermove", move], ["pointerup", stop], ["pointercancel", stop]]) window.addEventListener(type, fn);
    };
    h.onkeydown = (ev) => {
      const to = cols[cols.indexOf(id) + ({ ArrowLeft: -1, ArrowRight: 1 }[ev.key] ?? NaN)];
      if (!to) return;
      ev.preventDefault();
      place(id, to);
    };
    grid.append(h);
  }
}

export function deskMessages(model, now = Date.parse(model.generatedAt)) {
  const desks = (model.desks ?? []).filter((d) => d.queue?.count !== 0);
  if (!desks.length) return [];
  const list = make("ul", "w21-desks");
  for (const { title, queue } of desks) {
    const age = queue?.oldest == null ? null : Math.max(0, now - queue.oldest);
    const warn = queue?.count > 20 || age > 30 * 60_000;
    const oldest = age == null ? "not known" : `${Math.floor(age / 60_000)} min`;
    const summary = queue ? `${queue.count} waiting · oldest ${oldest}` : "not known";
    list.append(make("li", warn ? "w21-warn" : "", `${warn ? "⚠ " : ""}${title} · ${summary}`));
  }
  return [make("b", "", "Waiting messages"), list];
}

export const LIVE_PAGE = 30;

export function liveData(given, ui) {
  const model = withItems(given), { here, other } = partitionWork(given);
  const stage = model.stages.find((s) => s.id === ui.zoom && s.id !== "done") ?? null;
  const all = kept(model, ui).filter((t) => !stage || stageOf(t) === stage.id), mine = all.filter((t) => match(t, ui));
  const b = stage ? null : bands({ ...model, tickets: mine });
  const list = stage ? mine : [...b.now, ...b.queue, ...b.next];
  const shown = Math.max(ui.lshown ?? 0, LIVE_PAGE);
  const visible = stage
    ? Math.min(mine.length, shown)
    : Math.min(b.now.length, shown) + Math.min(b.queue.length, shown) + Math.min(b.next.length, shown);
  const place = inPlace(ui), otherSeen = { ...ui, epics: null, promise: "" };
  const otherByKey = new Map((given.otherLive ?? []).map((t) => [t.key, t]));
  const isMergedPr = (p) => p.pullStep === "Merged" || p.step === "done/merged";
  const mergedNums = new Set((given.openPullRequests ?? []).filter(isMergedPr).map((p) => p.number));
  const openByNum = new Map((given.openPullRequests ?? []).filter((p) => !isMergedPr(p)).map((p) => [p.number, p]));
  const allOpenPrs = here?.offRows && new Set([...here.offRows, ...[...here.dropped, ...here.unstarted, ...here.running, ...here.waiting, ...(here.faster ?? []), ...other].flatMap((r) => r.prs)]);
  const doneKeys = new Set([...(given.tickets ?? []).filter((t) => !isOpen(t)).map((t) => t.key), ...(given.closed ?? []).map((t) => t.key)]);
  const otherRows = other.filter((r) => {
    if (!place(r) || (ui.who && (ui.who === "none" ? r.who : r.who !== ui.who))) return false;
    const entry = otherWorkEntry(given, r, otherByKey, openByNum, mergedNums, allOpenPrs, doneKeys);
    return (!stage || stageOf(entry) === stage.id) && match(entry, otherSeen);
  });
  return { model, here, stage, all, mine, bands: b, list, count: weigh(list), tracks: list.length, visible, otherRows };
}

export function live(given, ui, go) {
  const { model, here, stage, all, mine, bands: b } = liveData(given, ui), { work } = given;
  const root = make("div", "w21-live w21-fv"), wrap = make("div", "w21-scroll"), grid = make("div", "w21-grid");
  root.append(...deskMessages(given), filters(given, ui, go, here), wrap);
  wrap.append(grid);
  const labels = new Map(model.stages.flatMap((s) => s.steps.map((x) => [x.id, x.label]))), label = (t) => labels.get(t.step) ?? t.step;
  let cols, colOf;
  if (stage) {
    const ids = stage.steps.filter((x) => x.live || !ui.lfew).map((x) => x.id), order = (ui.lorder?.[stage.id] ?? []).filter((id) => ids.includes(id));
    cols = [...order, ...ids.filter((id) => !order.includes(id))];
    colOf = (t) => t.step;
    grid.style.setProperty("grid-template-columns", `minmax(196px, 1.9fr) repeat(${cols.length}, minmax(84px, 1fr))`);
    zoomHead(grid, stage, cols, all, ui, go);
  } else {
    cols = columns(model, ui).map((s) => s.id);
    colOf = stageOf;
    grid.style.setProperty("grid-template-columns", `minmax(196px, 1.9fr)${cols.length ? ` repeat(${cols.length}, minmax(76px, 1fr))` : ""}`);
    flowHead(grid, model, ui, go, all);
  }

  const waits = waiting(model), dir = ui.ldir === -1 ? -1 : 1, changed = (a, b) => b.changed.localeCompare(a.changed);
  const SORTS = {
    step: stage ? (a, b) => cols.indexOf(a.step) - cols.indexOf(b.step) : (a, b) => FURTHEST.indexOf(stageOf(a)) - FURTHEST.indexOf(stageOf(b)),
    changed, jira: (a, b) => rank(a) - rank(b), name: (a, b) => a.title.localeCompare(b.title), blocks: (a, b) => (waits.get(b.key) ?? 0) - (waits.get(a.key) ?? 0),
  };
  const by = (a, b) => dir * (SORTS[ui.lsort] ?? SORTS.step)(a, b) || byPlace(a, b) || changed(a, b);
  const sorter = () => {
    const box = make("span", "w21-sorter"), turn = tip(btn("w21-chip", dir > 0 ? "↓" : "↑", () => go({ ldir: -dir })), dir > 0 ? "In order. Click to reverse." : "Reversed. Click for the normal order.");
    turn.setAttribute("aria-label", dir > 0 ? "Reverse the order" : "Back to the normal order");
    box.append(make("span", "w21-lbl", "Sort"), pick("Sort the tracks", [["step", "Step in the workflow"], ["changed", "Last changed"], ["jira", "Jira priority"], ["name", "Name"], ["blocks", "Most waiting on it"]], ui.lsort ?? "step", (v) => go({ lsort: v })), turn);
    return box;
  };
  const shown = Math.max(ui.lshown ?? 0, LIVE_PAGE);
  let first = true;
  const band = (id, name, count, note, tickets) => {
    const b = make("div", "w21-band");
    b.dataset.band = id;
    b.append(make("b", "", name), make("span", "w21-n", count), make("span", "", note));
    if (first) b.append(sorter());
    first = false;
    grid.append(b);
    for (const t of tickets.slice(0, shown)) track(grid, model, go, waits, cols, colOf, label, t);
    if (tickets.length > shown) grid.append(btn("w21-more w21-wide", `Show more · ${fmt(weigh(tickets.slice(shown)))} left`, () => go({ lshown: shown + 40 })));
  };
  if (stage) {
    band(stage.id, `Inside “${stage.label}”`, stage.unread ? "–" : stageSum(stage, weigh(mine)), INSIDE[stage.id], [...mine].sort(by));
    root.append(...droppedRows(model, { ...ui, step: stage.id }, go));
    return root;
  }

  band("now", "Being worked on now", ...nowLine(model, weigh(b.now)), b.now.sort(by));
  band("queue", "Waiting in a queue", fmt(weigh(b.queue)), `Started${work ? ", opened or waiting for something" : " or opened"}, and no session is on it now.`, b.queue.sort(by));
  band("next", "Next in line", fmt(weigh(b.next)), `Ready to start, ${work ? "in the order of work, then " : ""}by Jira priority, then the oldest first.`, b.next);

  const foot = make("div", "w21-hint w21-rest"), n = (step) => b.rest.filter((t) => t.step === step).length;
  const waitsN = n("todo/waits"), design = n("todo/design"), backlog = n("todo/backlog");
  const add = (count, text, patch) => { if (count) foot.append(btn("w21-lnk", `${fmt(count)} ${text}`, () => go(patch))); };
  add(waitsN, waitsN === 1 ? "waits on another ticket" : "wait on another ticket", { view: "waves", step: "" });
  add(design, design === 1 ? "needs a design" : "need a design", { view: "breakdown", step: "todo/design" });
  add(backlog, "in the backlog", { view: "breakdown", step: "todo/backlog" });
  const named = ["todo/waits", "todo/design", "todo/backlog"];
  for (const x of model.stages.find((s) => s.id === "todo").steps) if (!named.includes(x.id)) add(n(x.id), `in “${x.label}”`, { view: "breakdown", step: x.id });
  const { prs, sessions } = model.counts.elsewhere;
  root.append(foot, make("div", "w21-hint w21-elsewhere", `${many(prs, "pull request")} and ${many(sessions, "session")} on other versions or on none.`), ...droppedRows(model, ui, go));
  if (work?.offRows?.length) {
    const line = make("div", "w21-hint w21-offrows", `${many(work.offRows.length, "open pull request")} on no row of the list: `);
    line.append(...work.offRows.flatMap((n, i) => [i ? ", " : "", link(model.prBase && `${model.prBase}/pull/${n}`, `#${n}`)]));
    root.append(line);
  }
  return root;
}
