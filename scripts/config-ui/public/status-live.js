// The Live view: one track for each ticket, in three bands. Waves and Workflow share the small helpers and the header here.
import { filters, match } from "./status-breakdown.js";
import { unreadMark } from "./status.js";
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
export const prLink = (model, pr) => link(model.prBase?.endsWith(`/${pr.repo}`) && `${model.prBase}/pull/${pr.number}`, `PR #${pr.number}`);

export const stageOf = (ticket) => ticket.step.split("/")[0];
export const isOpen = (ticket) => stageOf(ticket) !== "done";
export const picked = (ui) => new Set((ui.step ?? "").split(",").filter(Boolean));
/** What the filters keep, leaving out the step filter: the header counts all steps, also while one of them is picked. */
export const kept = (model, ui) => model.tickets.filter((t) => isOpen(t) && match(t, { ...ui, step: "" }));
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
  for (const t of tickets) of.set(t.step, (of.get(t.step) ?? 0) + 1);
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
    bar.style.setProperty("width", `${Math.max(2, Math.round((100 * n) / Math.max(1, tickets.length)))}%`);
    l.append(swatch(s.id), s.label);
    top.append(l, make("b", "", live.length ? fmt(n) : "–"), bar);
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
        b.append(make("b", "", n || x.count !== null ? fmt(n) : "–"), make("span", "", x.label));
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
const NEXT = new Set(["todo/signed", "todo/ready", "todo/part", "todo/last"]);
const working = (t) => (t.sessions ?? []).filter((s) => s.kind !== "chief");

export function bands(model) {
  const out = { now: [], queue: [], next: [], rest: [] };
  for (const t of model.tickets) {
    if (!isOpen(t)) continue;
    out[working(t).length ? "now" : stageOf(t) !== "todo" ? "queue" : NEXT.has(t.step) ? "next" : "rest"].push(t);
  }
  out.next.sort((a, b) => rank(a) - rank(b) || a.created.localeCompare(b.created));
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
  const r = make("div", "w21-rowg"), cell = make("div", "w21-nmw"), open = () => go({ t: t.key });
  const name = tip(btn("w21-nm", "", open), t.title), small = make("small", "", `${t.type} · `), n = waits.get(t.key);
  r.dataset.ticket = t.key;
  name.append(make("span", "w21-nmt", t.title));
  for (const pr of t.prs) small.append(prLink(model, pr), " · ");
  small.append(jiraLink(model, t.key));
  if (t.dropped) small.append(" · dropped before");
  if (n) small.append(` · ${n} wait${n === 1 ? "s" : ""} on this`);
  cell.append(name, small);
  for (const s of working(t)) cell.append(tip(make("small", "w21-on", [KIND[s.kind], s.model, s.since && `since ${since(s.since)}`].filter(Boolean).join(" · ")), s.title));
  const red = t.prs.filter((pr) => pr.ci === "red");
  if (red.length) cell.append(make("small", "w21-stop", `Failing in CI: ${red.map((pr) => `#${pr.number}`).join(", ")}`));
  r.append(cell);
  let past = true;
  const unread = model.stages.filter((s) => s.unread).map((s) => s.id), span = unread.includes(colOf(t)) ? cols.filter((id) => unread.includes(id)) : [];
  for (const k of cols) {
    if (span.includes(k)) {
      if (k !== span[0]) continue;
      const pill = tint(tip(btn("w21-pill", label(t), open), "Open the ticket"), stageOf(t));
      pill.style.setProperty("grid-column", `span ${span.length}`);
      r.append(pill);
      past = false;
      continue;
    }
    if (k !== colOf(t)) { r.append(make("span", `w21-trk${past ? " w21-past" : ""}`)); continue; }
    past = false;
    r.append(tint(tip(btn(`w21-pill${["checks/failing", "review/conflict", "todo/waits"].includes(t.step) ? " w21-stop" : ""}`, label(t), open), t.note || "Open the ticket"), stageOf(t)));
  }
  grid.append(r);
}

let dragged = false;
/** Inside one stage: its steps are the columns. Drag one to reorder, click it to keep only its tickets. */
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
    h.append(make("b", "", step.live ? fmt(tickets.filter((t) => t.step === id).length) : "–"), make("span", "", step.label));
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

function deskMessages(model) {
  const desks = (model.desks ?? []).filter((d) => d.queue?.count !== 0);
  if (!desks.length) return [];
  const list = make("ul", "w21-desks");
  const now = Date.parse(model.generatedAt);
  for (const { title, queue } of desks) {
    const age = queue?.oldest == null ? null : Math.max(0, now - queue.oldest);
    const warn = queue?.count > 20 || age > 30 * 60_000;
    const oldest = age == null ? "not known" : `${Math.floor(age / 60_000)} min`;
    const summary = queue ? `${queue.count} waiting · oldest ${oldest}` : "not known";
    list.append(make("li", warn ? "w21-warn" : "", `${warn ? "⚠ " : ""}${title} · ${summary}`));
  }
  return [make("b", "", "Waiting messages"), list];
}

export function live(model, ui, go) {
  const root = make("div", "w21-live w21-fv"), wrap = make("div", "w21-scroll"), grid = make("div", "w21-grid");
  root.append(...deskMessages(model), filters(model, ui, go), wrap);
  wrap.append(grid);
  const stage = model.stages.find((s) => s.id === ui.zoom && s.id !== "done");
  const all = kept(model, ui).filter((t) => !stage || stageOf(t) === stage.id), mine = all.filter((t) => match(t, ui));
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
  const by = (a, b) => dir * (SORTS[ui.lsort] ?? SORTS.step)(a, b) || changed(a, b);
  const sorter = () => {
    const box = make("span", "w21-sorter"), turn = tip(btn("w21-chip", dir > 0 ? "↓" : "↑", () => go({ ldir: -dir })), dir > 0 ? "In order. Click to reverse." : "Reversed. Click for the normal order.");
    turn.setAttribute("aria-label", dir > 0 ? "Reverse the order" : "Back to the normal order");
    box.append(make("span", "w21-lbl", "Sort"), pick("Sort the tracks", [["step", "Step in the workflow"], ["changed", "Last changed"], ["jira", "Jira priority"], ["name", "Name"], ["blocks", "Most waiting on it"]], ui.lsort ?? "step", (v) => go({ lsort: v })), turn);
    return box;
  };
  const shown = Math.max(ui.lshown ?? 0, 30);
  let first = true;
  const band = (id, name, count, note, tickets) => {
    const b = make("div", "w21-band");
    b.dataset.band = id;
    b.append(make("b", "", name), make("span", "w21-n", count), make("span", "", note));
    if (first) b.append(sorter());
    first = false;
    grid.append(b);
    for (const t of tickets.slice(0, shown)) track(grid, model, go, waits, cols, colOf, label, t);
    if (tickets.length > shown) grid.append(btn("w21-more w21-wide", `Show more · ${fmt(tickets.length - shown)} left`, () => go({ lshown: shown + 40 })));
  };
  if (stage) {
    band(stage.id, `Inside “${stage.label}”`, !stage.unread && stage.steps.some((x) => x.live) ? fmt(mine.length) : "–", INSIDE[stage.id], [...mine].sort(by));
    root.append(...droppedRows(model, { ...ui, step: stage.id }, go));
    return root;
  }

  const b = bands({ ...model, tickets: mine });
  band("now", "Being worked on now", ...nowLine(model, b.now.length), b.now.sort(by));
  band("queue", "Waiting in a queue", fmt(b.queue.length), "Started or opened, and no session is on it now.", b.queue.sort(by));
  band("next", "Next in line", fmt(b.next.length), "Ready to start, by Jira priority, then the oldest first.", b.next);

  const foot = make("div", "w21-hint w21-rest"), n = (step) => b.rest.filter((t) => t.step === step).length;
  const waitsN = n("todo/waits"), design = n("todo/design"), backlog = n("todo/backlog");
  const add = (count, text, patch) => { if (count) foot.append(btn("w21-lnk", `${fmt(count)} ${text}`, () => go(patch))); };
  add(waitsN, waitsN === 1 ? "waits on another ticket" : "wait on another ticket", { view: "waves", step: "" });
  add(design, design === 1 ? "needs a design" : "need a design", { view: "breakdown", step: "todo/design" });
  add(backlog, "in the backlog", { view: "breakdown", step: "todo/backlog" });
  const { prs, sessions } = model.counts.elsewhere;
  root.append(foot, make("div", "w21-hint w21-elsewhere", `${many(prs, "pull request")} and ${many(sessions, "session")} on other versions or on none.`), ...droppedRows(model, ui, go));
  return root;
}
