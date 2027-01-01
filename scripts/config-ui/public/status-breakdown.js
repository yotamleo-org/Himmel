// The Breakdown view, and the filter bar and ticket row that every view shares.
import {
  DROPPED, STOP, RUNNING, ago, btn, cap, chev, collectOpenPrs, dayOf, daysOld, dbWords, fmt, fresh, has, indexOf, isHoldTicket, isQueuedPr, trackerWord, jiraLink, link, list, liveSteps, make, many, meaning, openBlockers, outsideOf,
  paint, pct, peek, pick, prBucket, prLink, press, seg, stageOf, stageSum, stepCount, stepLabel, sw, tip, titleOf, typeChip, unreadMark,
} from "./status.js";
import { entry } from "./status-flow-list.js";
import { droppedCounts, droppedRows, listsDropped } from "./status-dropped.js";

const PRIO = ["Highest", "High", "Medium", "Low", "Lowest"];
const NO_AREA = "No area", NO_PRIO = "No priority", NO_STATUS = "No status", RESIDUAL_LABEL = /(^|-)residual(-|$)/;
const areaOf = (t) => t.area || NO_AREA;
const prioOf = (t) => t.priority || NO_PRIO;
const jiraOf = (t) => t.jira || NO_STATUS;
const rank = (p) => (PRIO.indexOf(p) + PRIO.length + 1) % (PRIO.length + 1);

const groupOf = (t, epics) => (t.parent && (!epics || epics.has(t.parent)) ? t.parent : `area:${areaOf(t)}`);

/** Every filter off. A step filter and a hidden column are filters too. */
export const CLEAR = { q: "", step: "", promise: "", group: "", type: "", prio: "", jira: "", label: "", area: "", blocked: "", owed: "", dropped: "", hide: "" };

function kept(t, ui) {
  const q = (ui.q ?? "").trim().toLowerCase();
  return (!q || `${t.key} ${t.title}`.toLowerCase().includes(q)) && !list(ui.hide).includes(stageOf(t.step))
    && (!has(ui.promise) || String(t.promise) === String(ui.promise)) && (!has(ui.group) || groupOf(t, ui.epics) === ui.group)
    && (!ui.type || t.type === ui.type) && (!ui.prio || prioOf(t) === ui.prio) && (!ui.jira || jiraOf(t) === ui.jira)
    && (!ui.label || t.labels.includes(ui.label)) && (!ui.area || areaOf(t) === ui.area) && (!ui.blocked || STOP.has(t.step)) && (!ui.owed || t.owed > 0) && (!ui.dropped || !!t.dropped);
}

/** A ticket closed without being built is not work done: it shows only when its own step is asked for. */
const WF_STEPS = {
  "wf/upload": [entry("upload").t, "review"],
  "wf/conflict": [entry("clash").t, "review"],
  "wf/checks": [entry("checks").t, "checks"],
  "wf/red-check": [entry("red").t, "checks"],
  "wf/passed": ["Green, not handed in", "go"],
  "wf/operator": [entry("approval").t, "go"],
  "wf/queue": [entry("merge.hand").t, "go"],
  "wf/hold": ["Held pull request", "checks"],
};
const PR_BUCKETS = new Set(["upload", "conflict", "checks", "red-check", "passed", "operator", "queue"]);
const wfPrBuckets = (ui) => {
  const steps = list(ui.step);
  if (!steps.length || !steps.every((id) => id.startsWith("wf/") && PR_BUCKETS.has(id.slice(3)))) return null;
  return new Set(steps.map((id) => id.slice(3)));
};
const stepMatch = (ticket, id) => (id === "wf/hold"
  ? (ticket.step === "checks/parked" && isHoldTicket(ticket))
  : id.startsWith("wf/")
    ? (ticket.prs ?? []).some((p) => prBucket(p) === id.slice(3))
    : ticket.step === id);
export function match(ticket, ui) {
  const steps = list(ui.step);
  return (steps.length ? steps.some((id) => stepMatch(ticket, id)) : ticket.step !== DROPPED) && kept(ticket, ui);
}

function tally(tickets) {
  const c = { total: 0, dropped: 0, owed: 0, remainder: 0, residual: 0, stage: {}, step: {} };
  for (const t of tickets) {
    if (t.step === DROPPED) { c.dropped++; continue; }
    const s = stageOf(t.step);
    c.total++;
    c.stage[s] = (c.stage[s] ?? 0) + 1;
    c.step[t.step] = (c.step[t.step] ?? 0) + 1;
    if (t.owed > 0) c.owed++;
    if (s !== "done") {
      if (t.labels.includes("remainder")) c.remainder++;
      else if (t.labels.some((l) => RESIDUAL_LABEL.test(l))) c.residual++;
    }
  }
  c.open = c.total - (c.stage.done ?? 0);
  c.moving = RUNNING.reduce((n, s) => n + (c.stage[s] ?? 0), 0);
  return c;
}

const byPrio = (ui) => ui.by === "prio";
/** Promises are the operator's: everybody else starts from the epics and areas. */
const levels = (ui) => (ui.userView ? (byPrio(ui) ? ["prio", "group"] : ["group"]) : byPrio(ui) ? ["prio", "promise"] : ["promise", "group"]);
export const depth = (ui) => {
  const [first, second] = levels(ui);
  return has(ui[first]) ? (!second || has(ui[second]) ? 2 : 1) : 0;
};
const promiseName = (model, n) => {
  if (String(n) === "0") return "Outside the promises";
  const p = model.promises.find((x) => String(x.n) === String(n));
  return !p ? `Promise ${n}` : model.promises.some((x) => x !== p && x.part === p.part) ? `${p.n}. ${p.text}` : p.part;
};
const promiseText = (model, n) => model.promises.find((p) => String(p.n) === String(n))?.text ?? "";
const sentence = (model, n) => {
  const text = promiseText(model, n);
  return text && !promiseName(model, n).endsWith(text) ? text : "";
};
const placeSentence = (model, t, place) => {
  const name = promiseName(model, t.promise);
  return place === name || place.startsWith(`${name} › `) ? sentence(model, t.promise) : "";
};
const explain = (el, long) => (long ? tip(el, long, true) : el);
const describe = (el, ...long) => {
  if (long.some(Boolean)) el.setAttribute("aria-description", long.filter(Boolean).join(" "));
};
const groupName = (model, g) => (g.startsWith("area:") ? g.slice(5) : titleOf(model, g));
const nameOf = (model, field, v) => (field === "promise" ? promiseName(model, v) : field === "group" ? groupName(model, v) : v);

const valueOf = (field, epics) => (field === "promise" ? (t) => String(t.promise) : field === "group" ? (t) => groupOf(t, epics) : prioOf);

/** The rows of the board at the level that is open: promises or priorities first, then what is inside one. */
export function rowsOf(model, ui) {
  const at = depth(ui), { all, epics } = indexOf(model);
  if (at === 2) return [];
  const field = levels(ui)[at], own = { ...ui, epics }, groups = new Map();
  const value = valueOf(field, epics);
  for (const t of all) {
    if (!kept(t, own)) continue;
    const v = value(t);
    if (!groups.has(v)) groups.set(v, []);
    groups.get(v).push(t);
  }
  const rows = [...groups].map(([v, tickets]) => {
    const c = tally(tickets), kind = field !== "group" ? field : v.startsWith("area:") ? "area" : "epic";
    const elsewhere = kind === "epic" ? Object.values(model.outside).filter((o) => o.parent === v).length : 0;
    return { field, value: v, name: nameOf(model, field, v), kind, elsewhere, counts: c, tickets: tickets.filter((t) => t.step !== DROPPED) };
  }).filter((r) => r.tickets.length);
  const order = field === "promise" ? (r) => (r.value === "0" ? Infinity : Number(r.value)) : field === "prio" ? (r) => rank(r.value) : (r) => -r.counts.open;
  return rows.sort((a, b) => order(a) - order(b) || a.name.localeCompare(b.name));
}

/** The levels that are open, as crumbs: [[name, patch that leads there]]. */
export function trailOf(model, ui) {
  const [first, second] = levels(ui), out = [];
  if (depth(ui) > 0) out.push([nameOf(model, first, ui[first]), { ...(second ? { [second]: "" } : {}), step: "" }]);
  if (second && depth(ui) > 1) out.push([nameOf(model, second, ui[second]), { step: "" }]);
  return out;
}

/** What the heading of Breakdown counts: the tickets of the open level, with the filters that are on. */
export const scopeCounts = (model, ui) => tally(indexOf(model).all.filter((t) => kept(t, ui)));

export const field = (label, cls, ...kids) => {
  const f = make("div", `w21-fld ${cls}`.trim()), row = make("div", "w21-fld-row");
  row.append(...kids);
  f.append(make("span", "w21-lbl", label), row);
  return f;
};
const TOP = 40;
function options(tickets, valuesOf, chosen, name = (v) => v, most = TOP) {
  const n = new Map();
  for (const t of tickets) for (const v of valuesOf(t)) n.set(v, (n.get(v) ?? 0) + 1);
  const top = [...n].sort((a, b) => b[1] - a[1] || String(a[0]).localeCompare(String(b[0]))).slice(0, most);
  if (has(chosen) && !top.some(([v]) => v === chosen)) top.push([chosen, n.get(chosen) ?? 0]);
  return top.map(([v, k]) => [v, `${name(v)} · ${fmt(k)}`]);
}

function filtersOn(model, ui, prMode = false) {
  const on = [];
  if (ui.q) on.push(`“${ui.q}”`);
  if (!prMode) {
    if (has(ui.promise)) on.push(promiseName(model, ui.promise));
    if (has(ui.group)) on.push(groupName(model, ui.group));
    if (ui.type) on.push(ui.type);
    if (ui.prio) on.push(`${ui.prio} priority`);
    if (ui.jira) on.push(`status ${ui.jira}`);
    if (ui.label) on.push(`label ${ui.label}`);
    if (ui.area) on.push(`area ${ui.area}`);
    if (ui.blocked) on.push("Blocked");
    if (ui.owed) on.push("Proof owed");
    if (ui.dropped) on.push("Dropped work");
    for (const h of list(ui.hide)) on.push(`${model.stages.find((s) => s.id === h)?.label ?? h} hidden`);
  }
  if (ui.step) on.push(list(ui.step).map((s) => WF_STEPS[s]?.[0] ?? stepLabel(model, s)).join(", "));
  return on;
}

function searchBox(ui, go, label = "Find a ticket", placeholder = "Name or number") {
  const q = make("input", "w21-find");
  q.type = "search";
  q.placeholder = placeholder;
  q.value = ui.q ?? "";
  q.setAttribute("aria-label", label);
  q.oninput = (e) => { if (!e?.isComposing) go({ q: q.value }); };
  q.oncompositionend = () => go({ q: q.value });
  return q;
}

export function filters(model, ui, go, work = null) {
  const box = make("div", "w21-fbox"), bar = make("div", "w21-filters"), prMode = Boolean(wfPrBuckets(ui)) && !work;
  if (prMode) {
    bar.dataset.mode = "pr";
    bar.append(
      field("Find a pull request", "w21-fld-find", searchBox(ui, go, "Find a pull request", "PR number, ticket or title")),
      field("\u00a0", "w21-fld-end", btn("w21-chip", "Reset filters", () => go({ ...CLEAR }))),
    );
    box.append(bar);
    const on = filtersOn(model, ui, true);
    const line = make("div", "w21-line2");
    line.append(
      make("span", "w21-lbl", `Filters on: ${on.join(" · ")}`),
      btn("w21-chip", "Clear the step filter", () => go({ step: "" })),
      make("span", "w21-lbl", "Ticket filters are hidden while viewing pull requests across the repository."),
    );
    box.append(line);
    return box;
  }
  const { all, epics } = indexOf(model);
  const drill = { hide: ui.hide, promise: ui.promise, group: ui.group, dropped: ui.dropped, epics }, scope = all.filter((t) => t.step !== DROPPED && kept(t, drill));
  const promised = all.filter((t) => t.step !== DROPPED && kept(t, { ...drill, group: "" }));
  const unset = (k) => (v) => go({ [k]: v });
  const chooser = (label, key, any, values, name) => pick(label, [["", any], ...options(scope, values, ui[key], name)], ui[key], unset(key));
  const promises = [...model.promises.map((p) => [String(p.n), promiseName(model, p.n)]), ["0", "Outside the promises"]];
  bar.append(
    field("Find a ticket", "w21-fld-find", searchBox(ui, go)),
    field("Group by", "", seg("Group by", [["promise", ui.userView ? "Epic or area" : "Promise"], ["prio", "Priority"]], byPrio(ui) ? "prio" : "promise", (by) => go({ by, promise: "", group: "", prio: "", step: "" }))),
    ...(ui.userView ? [] : [field("Promise", "w21-fld-sel", pick("Promise", [["", "All promises"], ...promises], ui.promise, (v) => go({ promise: v, group: "", step: "" })))]),
    field("Epic or area", "w21-fld-sel", pick("Epic or area", [["", "All epics and areas"], ...options(promised, (t) => [groupOf(t, epics)], ui.group, (v) => groupName(model, v))], ui.group, (v) => go({ group: v, step: "" }))),
  );
  const types = [...new Set([...options(scope, (t) => [t.type]).map(([v]) => v), ...(ui.type ? [ui.type] : [])])];
  const chip = (text, on, patch, why) => tip(press(btn("w21-chip", text, () => go(patch)), on), why, true);
  bar.append(field("Ticket type", "",
    ...types.map((type) => chip(type, ui.type === type, { type: ui.type === type ? "" : type })),
    chip("Blocked", ui.blocked, { blocked: ui.blocked ? "" : "1" }, "Waiting on another ticket, or its checks fail."),
    ...(ui.userView ? [] : [chip("Proof owed", ui.owed, { owed: ui.owed ? "" : "1" }, "A proof is still owed. Each of these tickets is also counted in its own step.")])));
  const prios = [...new Set([...scope.map(prioOf), ...(ui.prio ? [ui.prio] : [])])].sort((a, b) => rank(a) - rank(b));
  const word = trackerWord(model);
  const later = (label, any) => {
    const s = pick(label, [["", any]], "");
    s.disabled = true;
    return tip(s, "Nothing records this yet.", true);
  };
  bar.append(
    field(`${word} priority`, "w21-fld-sel w21-fld-sm", pick(`${word} priority`, [["", "Any"], ...prios.map((p) => [p, p])], ui.prio, unset("prio"))),
    field(`${word} status`, "w21-fld-sel", chooser(`${word} status`, "jira", "Any status", (t) => [jiraOf(t)])),
    field(`${word} label`, "w21-fld-sel", chooser(`${word} label`, "label", "Any label", (t) => t.labels)),
    field("Area", "w21-fld-sel", chooser("Area", "area", "Any area", (t) => [areaOf(t)])),
    field("Proof runs in", "w21-fld-sel w21-fld-sm", later("Proof runs in", "Anywhere")),
    field("Its test", "w21-fld-sel w21-fld-sm", later("Its test", "Any")),
  );
  if (model.work?.audit) {
    const { here, none } = droppedCounts(model.work.audit.pieces, model.version?.name ?? null);
    bar.append(field("Dropped work", "", chip(`Only dropped work · ${fmt(here.length + none.length)}`, ui.dropped, { dropped: ui.dropped ? "" : "1" }, "What an audit found built or begun and not in use. What was let go is closed and not counted.")));
  }
  const on = filtersOn(model, ui);
  if (work) {
    const rows = [...work.dropped, ...work.unstarted, ...work.running, ...work.waiting];
    const from = (key, none, name) => options(rows, (r) => [String(r[key] || "none")], ui[key], (v) => (v === "none" ? none : name(v)), rows.length);
    const places = from("place", "No place", (v) => `Place ${v}`).sort((a, b) => String(a[0]).localeCompare(String(b[0])));
    bar.append(
      field("Place", "w21-fld-sel w21-fld-sm", pick("Place", [["", "All places"], ...places], ui.place ?? "", unset("place"))),
      field("Person", "w21-fld-sel", pick("Person", [["", "Everybody"], ...from("who", "Nobody has it", (v) => v)], ui.who ?? "", unset("who"))),
    );
    if (ui.place) on.push(ui.place === "none" ? "No place" : `Place ${ui.place}`);
    if (ui.who) on.push(ui.who === "none" ? "Nobody has it" : `With ${ui.who}`);
  }
  if (on.length) bar.append(field("\u00a0", "w21-fld-end", btn("w21-chip", "Reset filters", () => go({ ...CLEAR, ...(work ? { place: "", who: "" } : {}) }))));
  box.append(bar);
  if (on.length) {
    const line = make("div", "w21-line2");
    line.append(make("span", "w21-lbl", `Filters on: ${on.join(" · ")}`));
    for (const s of model.stages.filter((x) => list(ui.hide).includes(x.id))) {
      const b = btn("w21-chip w21-back", "", () => go({ hide: list(ui.hide).filter((h) => h !== s.id).join(",") }));
      b.append(sw(s.id), `${s.label} +`);
      line.append(tip(b, "Show this column again", true));
    }
    if (ui.step) line.append(btn("w21-chip", "Clear the step filter", () => go({ step: "" })));
    box.append(line);
  }
  return box;
}

const asksUnread = (model, ui) => list(ui.step).some((id) => model.stages.some((s) => s.unread && s.id === (WF_STEPS[id]?.[1] ?? stageOf(id))));
export function emptyNote(model, ui, go) {
  const prMode = Boolean(wfPrBuckets(ui)), n = make("div", "w21-none"), on = filtersOn(model, ui, prMode);
  if (asksUnread(model, ui)) {
    n.append("The checks are still being read.");
    return n;
  }
  const noun = prMode ? "pull requests" : "tickets";
  n.append(on.length ? `No ${noun} match. Filters on: ${on.join(", ")}. ` : `No ${noun} here.`);
  if (on.length) n.append(btn("w21-chip", "Reset filters", () => go({ ...CLEAR })));
  return n;
}

const WAITS = {
  "todo/design": { text: "A design", said: true }, "agent/building": { text: "The agent", said: true }, "review/open": { text: "A reviewer", said: true },
  "review/conflict": { text: "A fix", said: true }, "checks/running": { text: "CI", said: true }, "checks/failing": { text: "A fix", said: true },
  "checks/unknown": { text: "GitHub’s answer", said: true }, "go/green": { text: "The chief’s go" }, "go/queue": { text: "Its turn", said: true },
  "todo/sign": { text: "You", said: true }, "todo/locked": { text: "Another agent", said: true }, "todo/proof": { text: "The proof agent", said: true },
  "todo/decide": { text: "The chief" }, "agent/blocked": { text: "The chief" }, "checks/parked": { text: "The chief" }, "go/signed": { text: "The merge" },
};
/** Nobody has the ticket yet: the step says so itself, the column says who or what it takes. */
const FREE = {
  "todo/backlog": { text: "A place in the work", said: true }, "todo/signed": { text: "A free agent", said: true }, "todo/ready": { text: "A free agent", said: true },
  "todo/part": { text: "An agent for the next part", said: true }, "todo/last": { text: "An agent for the last part", said: true },
  "todo/waits": { text: "Reason not known", note: true }, "todo/held": { text: "Reason not known", note: true },
};
function waitOf(model, t) {
  const open = openBlockers(model, t);
  if (open.length && stageOf(t.step) === "todo") return { open };
  if (["todo/waits", "todo/held"].includes(t.step) && t.note) return { text: t.note, note: true };
  return WAITS[t.step] ?? (t.owed > 0 ? { text: "A proof" } : FREE[t.step] ?? { text: "" });
}
function waitingOn(model, t, go) {
  const { open, text } = waitOf(model, t), cell = make("span", "w21-won");
  if (open) {
    const [first] = open;
    cell.append(tip(btn("w21-lnk", first, () => go({ t: first })), titleOf(model, first), true));
    if (open.length > 1) cell.append(` and ${fmt(open.length - 1)} more`);
  } else {
    cell.textContent = text || "–";
    if (!text) cell.className += " w21-dim";
  }
  return cell;
}
function pullRequests(model, t) {
  const cell = make("span", "w21-prs"), prs = t.prs ?? [];
  for (const pr of prs) cell.append(prLink(model, pr));
  if (!prs.length && t.merged.length) cell.append(make("span", "w21-dim", `${fmt(t.merged.length)} merged`));
  if (!prs.length && !t.merged.length) cell.append(make("span", "w21-dim", "–"));
  return cell;
}
const whereOf = (model, t, ui) => {
  const { epics } = indexOf(model), promise = promiseName(model, t.promise), group = groupName(model, groupOf(t, epics));
  return depth(ui) === 2 ? "" : ui.userView ? group : byPrio(ui) ? promise : has(ui.promise) ? group : `${promise} › ${group}`;
};

function placeIn(model, t, ui, under) {
  const where = whereOf(model, t, ui);
  if (under === undefined || where !== under) return under !== undefined && where.startsWith(`${under} › `) ? where.slice(under.length + 3) : where;
  return "";
}

function factsOf(model, t, ui, under) {
  const { open, text, note, said } = waitOf(model, t);
  return {
    step: stepLabel(model, t.step), jira: jiraOf(t), where: placeIn(model, t, ui, under),
    won: open ? null : said ? "" : note || !text ? text : `waiting on ${/^.[a-z ]/.test(text) ? text[0].toLowerCase() + text.slice(1) : text}`,
  };
}
const SAID = ["step", "jira", "won", "where"];
function sharedBy(facts) {
  const [first] = facts;
  return Object.fromEntries(SAID.filter((k) => first[k] !== null && facts.every((f) => f[k] === first[k])).map((k) => [k, { text: first[k] }]));
}

function sameLine(said, heard, step, long) {
  const line = make("span", "w21-same");
  for (const k of SAID) {
    const text = said[k]?.text;
    if (!text || heard.has(text.toLowerCase())) continue;
    heard.add(text.toLowerCase());
    const fact = make("span", k === "step" && STOP.has(step) ? "w21-stop" : "", text);
    line.append(...(line.textContent ? [" · "] : []), k === "where" ? explain(fact, long) : fact);
  }
  return line.textContent ? line : null;
}

/** A ticket as a line. With opts.model it fills the columns of the list; without it, it is the key, the title and the step. */
export function ticketRow(ticket, opts, go) {
  const { model, ui = {}, label, said = {}, gone = [], under } = opts ?? {}, stop = STOP.has(ticket.step) ? " w21-stop" : "";
  const row = make("div", model ? "w21-tk w21-cols" : "w21-tk"), name = btn("w21-nm", ticket.title, () => go({ t: ticket.key }));
  const step = label ?? (model ? stepLabel(model, ticket.step) : ticket.step);
  row.dataset.ticket = ticket.key;
  row.dataset.step = ticket.step;
  if (ticket.dropped) name.append(make("small", "w21-was", "dropped before"));
  if (!model) {
    row.append(make("span", "w21-key", ticket.key), name, make("span", `w21-stp${stop}`, step));
    return row;
  }
  const now = Date.parse(model.generatedAt), where = said.where ? "" : placeIn(model, ticket, ui, under), created = dayOf(ticket.created, now), changed = dayOf(ticket.changed, now);
  if (!said.step) name.append(make("small", `w21-ms${stop}`, step));
  const long = where ? placeSentence(model, ticket, where) : "";
  if (where) name.append(explain(make("small", "w21-wh", where), long));
  describe(name, long);
  if (ui.sort === "changed" && changed) name.append(make("small", "", `changed ${changed}`));
  const column = (key, cls, draw) => (gone.includes(key) ? "" : said[key] ? (key === "won" && !said[key].text ? make("span", `${cls} w21-dim`, "–") : make("span", cls)) : draw());
  row.append(
    sw(stageOf(ticket.step)), typeChip(ticket.type), name, column("step", "w21-stp", () => make("span", `w21-stp${stop}`, step)),
    column("jira", "w21-jst", () => make("span", "w21-jst", jiraOf(ticket))), column("won", "w21-won", () => waitingOn(model, ticket, go)), column("prs", "w21-prs", () => pullRequests(model, ticket)),
    tip(make("span", "w21-age", daysOld(ticket.created, now)), created && `Created ${created}, last changed ${changed}.`, true), jiraLink(model, ticket.key),
  );
  return row;
}

const COLUMNS = [["9px", ""], ["62px", ""], ["2.1", "Ticket"], ["1.05", "Step", "step"], [".8", "Jira status", "jira"], ["1", "Waiting on", "won"], ["86px", "Pull request", "prs"], ["44px", "Age"], ["104px", "Jira"]];
export function listHead(gone = [], word = "Jira") {
  const h = make("div", "w21-tkh");
  for (const [, text, key] of COLUMNS) if (!gone.includes(key)) h.append(make("span", "", text.replace(/^Jira/, word)));
  return h;
}
function widths(gone) {
  const spare = COLUMNS.reduce((n, [width, , key]) => n + (gone.includes(key) && !width.endsWith("px") ? Number(width) : 0), 0);
  return COLUMNS.filter(([, , key]) => !gone.includes(key)).map(([width, text]) => (width.endsWith("px") ? width : `minmax(0,${+(Number(width) + (text === "Ticket" ? spare : 0)).toFixed(2)}fr)`)).join(" ");
}

const FAR = ["go", "checks", "review", "built", "agent", "todo", "done"];
const SORTS = {
  step: (a, b) => FAR.indexOf(stageOf(a.step)) - FAR.indexOf(stageOf(b.step)),
  changed: (a, b) => b.changed.localeCompare(a.changed),
  created: (a, b) => b.created.localeCompare(a.created),
  prio: (a, b) => rank(a.priority) - rank(b.priority),
};
const SORT_NAMES = [["step", "Furthest along"], ["changed", "Last changed"], ["created", "Newest ticket"], ["prio", "Priority"]];
const FIRST = 14, NEXT = 100, GROUP_FIRST = 5;

function groups(model, ui, go, board, tickets, opts) {
  const field = levels(ui)[depth(ui)], value = valueOf(field, ui.epics), split = new Map(), step = ui.prefs?.per || NEXT;
  for (const t of tickets) {
    const v = value(t);
    if (!split.has(v)) split.set(v, []);
    split.get(v).push(t);
  }
  const all = [...new Set([...board.map((r) => r.value), ...split.keys()])].filter((v) => split.has(v)).map((v) => {
    const under = nameOf(model, field, v);
    return { v, under, said: sharedBy(split.get(v).map((t) => factsOf(model, t, ui, under))) };
  });
  const gone = ["step", "jira", "won"].filter((k) => all.every((x) => x.said[k]));
  if (tickets.every((t) => !t.prs?.length && !t.merged.length)) gone.push("prs");
  const whole = Object.fromEntries(SAID.filter((k) => all.every((x) => x.said[k] && x.said[k].text === all[0].said[k]?.text)).map((k) => [k, all[0].said[k]]));
  const wholeLong = whole.where ? placeSentence(model, tickets[0], whole.where.text) : "";
  const heard = new Set(), lead = sameLine(whole, heard, tickets[0].step, wholeLong), one = new Set(tickets.map((t) => stageOf(t.step))).size === 1;
  const longest = Math.min(30, Math.max(...all.map((x) => x.under.length))), digits = fmt(tickets.length).length;
  const top = lead ? [lead, ...(wholeLong ? [make("span", "w21-sr", wholeLong)] : [])] : [], dark = asksUnread(model, ui);
  return { gone, top, list: all.map(({ v, under, said }) => {
    const g = make("div", "w21-grp"), head = make("div", "w21-cap"), mine = split.get(v), state = ui.shown?.[v] ?? {}, shown = state.rows ?? GROUP_FIRST;
    const keep = (patch) => go({ shown: { ...ui.shown, [v]: { ...state, ...patch } } });
    const fold = btn("w21-fold", "", () => keep({ shut: !state.shut }));
    g.dataset.group = v;
    fold.setAttribute("aria-expanded", String(!state.shut));
    const kept = mine.length === 1 && !whole.where ? { ...said, where: undefined } : said;
    const own = Object.fromEntries(Object.entries(kept).filter(([k, fact]) => fact && !whole[k])), place = own.where ? placeSentence(model, mine[0], own.where.text) : "";
    const same = sameLine(own, new Set([...heard, under.toLowerCase()]), mine[0].step, place), long = field === "promise" ? sentence(model, v) : "";
    const share = make("span", "w21-share"), bar = make("i");
    share.setAttribute("aria-hidden", "true");
    if (one) paint(bar, stageOf(mine[0].step));
    bar.style.setProperty("width", `${Math.max(2, Math.round((100 * mine.length) / tickets.length))}%`);
    share.append(bar);
    g.style.setProperty("--name", `${longest}ch`);
    g.style.setProperty("--digits", `${digits}ch`);
    describe(fold, long, place);
    const n = make("span", "w21-n", dark ? "" : fmt(mine.length));
    if (dark) n.append(unreadMark());
    fold.append(chev(), explain(make("b", "", under), long), n, ...(dark ? [] : [share]), ...(same ? [same] : []));
    g.setAttribute("role", "group");
    g.setAttribute("aria-label", `${under}${dark ? "" : ` ${fmt(mine.length)} of ${fmt(tickets.length)}`}${same ? ` · ${same.textContent}` : ""}`);
    head.append(fold);
    g.append(head);
    if (state.shut) return g;
    g.append(...mine.slice(0, shown).map((t) => ticketRow(t, { ...opts, said: kept, gone, under }, go)));
    if (mine.length > shown) g.append(btn("w21-more", dark ? "Show more" : `Show more · ${fmt(mine.length - shown)} left`, () => keep({ rows: shown + step })));
    return g;
  }) };
}

function prMatchesSearch(model, p, q) {
  if (!q) return true;
  const title = p.ticket ? (indexOf(model).by.get(p.ticket)?.title ?? outsideOf(model, p.ticket)?.title ?? "") : "";
  return `#${p.number} ${p.repo}#${p.number} ${p.ticket ?? ""} ${title}`.toLowerCase().includes(q);
}

function prRow(model, p, go) {
  const bucket = prBucket(p);
  const stage = WF_STEPS[`wf/${bucket}`]?.[1] ?? "review";
  const label = WF_STEPS[`wf/${bucket}`]?.[0] ?? stepLabel(model, p.step);
  const row = make("div", "w21-tk w21-pr-row");
  row.dataset.pr = `${p.repo}#${p.number}`;
  row.dataset.bucket = bucket;
  if (p.ticket) row.dataset.ticket = p.ticket;
  const lead = make("span", "w21-prs");
  lead.append(sw(stage), prLink(model, p));
  const name = make("span", "w21-nm");
  const title = p.ticket ? (indexOf(model).by.get(p.ticket)?.title ?? outsideOf(model, p.ticket)?.title ?? p.ticket) : "No linked ticket";
  if (p.ticket) name.append(btn("w21-lnk", `${p.ticket} · ${title}`, () => go({ t: p.ticket })));
  else name.append(make("span", "w21-dim", title));
  const tags = [];
  if (p.draft) tags.push("Draft");
  if ((p.awaitingApproval || p.pullStep === "Waiting for you") && bucket !== "operator") tags.push("Waiting for your approval");
  if (isQueuedPr(p) && bucket !== "queue") tags.push("Handed in");
  if (p.scope === "elsewhere") tags.push("Other version");
  else if (p.scope === "unlinked") tags.push("Unlinked");
  for (const tag of tags) name.append(make("small", "w21-wh", tag));
  const stop = bucket === "conflict" || bucket === "red-check" ? " w21-stop" : "";
  row.append(lead, name, make("span", `w21-stp${stop}`, label));
  return row;
}

function prBucketList(model, ui, go, buckets) {
  const f = make("section", "w21-list");
  const allPrs = collectOpenPrs(model);
  if (allPrs === null) {
    f.append(cap("In these steps", null), make("div", "w21-none", "The open pull requests are still being read."));
    return f;
  }
  const q = (ui.q ?? "").trim().toLowerCase();
  const prs = allPrs.filter((p) => buckets.has(prBucket(p)) && prMatchesSearch(model, p, q));
  f.append(cap("In these steps", prs.length));
  if (!prs.length) {
    f.append(emptyNote(model, ui, go));
    return f;
  }
  f.append(...prs.map((p) => prRow(model, p, go)));
  return f;
}

export function ticketList(model, ui, go, label, tickets, board, extraPrs = []) {
  const f = make("section", "w21-list"), right = make("span", "w21-right"), sort = Object.hasOwn(SORTS, ui.sort ?? "") ? ui.sort : "step", per = ui.prefs?.per ?? 0;
  right.append(make("span", "w21-lbl", "Sort"), pick("Sort", SORT_NAMES, sort, (v) => go({ sort: v, page: 0 })));
  const total = tickets.length + extraPrs.length;
  if (!total) {
    f.append(cap(label, asksUnread(model, ui) ? null : 0, right), emptyNote(model, ui, go));
    return f;
  }
  const rows = [...tickets].sort((a, b) => SORTS[sort](a, b) || SORTS.changed(a, b)), opts = { model, ui };
  if (board && rows.length) {
    const { gone, top, list: parts } = groups(model, ui, go, board, rows, opts);
    f.append(cap(label, asksUnread(model, ui) ? null : total, ...top, right));
    if (gone.length) f.style.setProperty("--tk", widths(gone));
    f.append(listHead(gone, trackerWord(model)), ...parts, ...extraPrs.map((p) => prRow(model, p, go)));
    return f;
  }
  f.append(cap(label, asksUnread(model, ui) ? null : total, right));
  const shown = ui.shown ?? FIRST, pages = per ? Math.ceil(rows.length / per) : 1, page = Math.min(ui.page ?? 0, pages - 1);
  if (rows.length) f.append(listHead([], trackerWord(model)), ...(per ? rows.slice(page * per, (page + 1) * per) : rows.slice(0, shown)).map((t) => ticketRow(t, opts, go)));
  f.append(...extraPrs.map((p) => prRow(model, p, go)));
  if (!per && rows.length > shown) f.append(btn("w21-more", asksUnread(model, ui) ? "Show more" : `Show more · ${fmt(rows.length - shown)} left`, () => go({ shown: shown + NEXT })));
  if (pages > 1) {
    const pager = make("div", "w21-pager"), back = btn("", "Previous", () => go({ page: page - 1 })), next = btn("", "Next", () => go({ page: page + 1 }));
    back.disabled = page === 0;
    next.disabled = page === pages - 1;
    pager.append(back, make("span", "", `Page ${fmt(page + 1)}${asksUnread(model, ui) ? "" : ` of ${fmt(pages)}`}`), next);
    f.append(pager);
  }
  return f;
}

const BASE = [["To do", ["todo"]], ["In progress, no PR", ["agent", "built"]], ["In progress, PR open", ["review", "checks", "go"]], ["Done", ["done"]]];
const toggle = (ui, ids, on) => {
  const now = new Set(list(ui.step));
  for (const id of ids) on ? now.delete(id) : now.add(id);
  return [...now].join(",");
};

function stageHead(model, ui, go, s, c, unread) {
  const picked = new Set(list(ui.step)), ids = liveSteps(s).filter((x) => x.id !== DROPPED).map((x) => x.id), all = ids.length > 0 && ids.every((id) => picked.has(id));
  const h = make("div", "w21-sh"), n = c.stage[s.id] ?? 0, empty = !ids.length, wait = (unread && s.id === "done") || stageSum(s, n) === "–";
  const top = press(btn("w21-shb", "", ids.length ? () => go({ step: toggle(ui, ids, all) }) : null), all), l = make("span", "w21-shl"), bar = make("i");
  h.dataset.stage = s.id;
  top.disabled = empty || !!s.unread;
  paint(bar, s.id);
  bar.style.setProperty("width", `${Math.max(2, Math.round((100 * n) / Math.max(1, c.total)))}%`);
  l.append(sw(s.id), s.label);
  const total = make("b", "", wait || empty ? "–" : ui.prefs?.pct ? pct(n, c.total) : fmt(n));
  if (s.unread) total.replaceChildren(unreadMark());
  top.append(l, total);
  if (!wait && !empty && !s.unread) top.append(bar);
  const hide = btn("w21-hide", "×", () => go({ hide: [...list(ui.hide), s.id].join(","), step: toggle(ui, ids, true) }));
  hide.setAttribute("aria-label", `Hide ${s.label}`);
  h.append(top, tip(hide, "Hide this column", true));
  if (s.id !== "done") {
    const inside = btn("w21-zin", "Inside", () => go({ view: "live", zoom: s.id, step: "" }));
    inside.append(chev());
    inside.setAttribute("aria-label", `Look inside ${s.label}`);
    h.append(tip(inside, `The steps within “${s.label}”, in order, one track for each ticket.`, true));
  }
  return h;
}

const DROPPED_TIP = "Closed as won’t do, a duplicate or delivered elsewhere. Left out of the totals.";
function stepCells(model, ui, go, s, c, unread) {
  const col = make("div", "w21-fs"), picked = new Set(list(ui.step));
  const cell = (id, n, label, on, fn, why, cls = "") => {
    const b = press(btn(`w21-ss${cls}`, "", fn), on);
    b.dataset.step = id;
    b.append(make("b", "", n), make("span", "", label));
    return tip(b, why, true);
  };
  for (const x of s.steps) {
    const flip = () => go({ step: toggle(ui, [x.id], picked.has(x.id)) });
    if (!x.live) {
      const off = make("div", "w21-ss w21-nf");
      off.dataset.step = x.id;
      off.append(make("b", "", "–"), make("span", "", x.label));
      if (!ui.few) col.append(tip(off, `${meaning(model, x.id)} Nothing reports this step yet.`.trim(), true));
    } else if (x.id === DROPPED) {
      if (c.dropped || picked.has(DROPPED)) col.append(cell(x.id, fmt(c.dropped), x.label, picked.has(DROPPED), flip, DROPPED_TIP, " w21-off"));
    } else {
      const n = c.step[x.id] ?? 0;
      const one = cell(x.id, unread && s.id === "done" ? "–" : stepCount(x, n, ui.prefs?.pct ? (k) => pct(k, c.total) : fmt), x.label, picked.has(x.id), flip, meaning(model, x.id));
      if (s.unread) one.querySelector("b").replaceChildren(unreadMark());
      col.append(one);
    }
  }
  if (s.id === "done" && (c.owed || ui.owed)) col.append(cell("done/owed", fmt(c.owed), model.owedLabel, !!ui.owed, () => go({ owed: ui.owed ? "" : "1" }), meaning(model, "done/owed"), " w21-off"));
  return col;
}

function boardHead(model, ui, go, grid, stages, c, unread) {
  const lead = make("div"), shown = new Set(stages.map((s) => s.id));
  grid.append(make("div", "w21-gb", "Tickets by stage"));
  for (const [label, ids] of BASE) {
    const n = ids.filter((id) => shown.has(id)).length;
    if (!n) continue;
    const g = make("div", "w21-gb", label);
    g.style.setProperty("grid-column", `span ${n}`);
    grid.append(g);
  }
  grid.append(make("div"), ...stages.map((s) => stageHead(model, ui, go, s, c, unread)));
  lead.append(btn("w21-flow", ui.few ? "Whole workflow" : "Fewer steps", () => go({ few: !ui.few })));
  if (!ui.few) lead.append(make("div", "w21-legend", "A dash: a step that nothing reports yet."));
  grid.append(lead, ...stages.map((s) => stepCells(model, ui, go, s, c, unread)));
  if (!ui.few) grid.append(make("div", "w21-gt w21-gt-lead", "Gate to pass"), ...stages.map((s) => tip(make("div", "w21-gt", s.gate), s.gateWhy, true)));
}

function rowName(model, r, go, into) {
  const cell = make("div", "w21-nmw"), name = btn("w21-rn", "", () => go(into({}))), small = make("small");
  name.append(make("span", "w21-nmt", r.name));
  if (r.kind === "epic") {
    const o = outsideOf(model, r.value);
    small.append("Epic · ", jiraLink(model, r.value), o?.version ? ` · in ${o.version}` : "", r.elsewhere ? ` · and ${fmt(r.elsewhere)} outside this version` : "");
  } else if (r.kind === "area") small.textContent = "Area · tickets with no epic";
  else if (!r.counts.open) small.textContent = "Everything merged";
  else if (!r.counts.moving) {
    small.textContent = "Nothing started";
    small.className = "w21-warn";
  }
  const long = r.kind === "promise" ? sentence(model, r.value) : "";
  describe(name, long);
  cell.append(tip(name, long || r.name, !!long), small);
  return cell;
}

function board(model, ui, go, rows, unread) {
  const look = ui.prefs?.look ?? "fill", asPct = !!ui.prefs?.pct, column = ui.prefs?.bar === "col";
  const f = make("div"), wrap = make("div", "w21-scroll"), grid = make("div", `w21-grid w21-look-${look}`), stages = model.stages.filter((s) => !list(ui.hide).includes(s.id));
  const c = scopeCounts(model, ui), picked = new Set(list(ui.step).filter((id) => id !== DROPPED));
  grid.style.setProperty("--cols", String(stages.length));
  boardHead(model, ui, go, grid, stages, c, unread);
  wrap.append(grid);
  f.append(wrap);
  if (!rows.length) return f;
  let quiet = 0;
  for (const r of rows) {
    const x = r.counts;
    if (!x.open && !ui.quiet) { quiet++; continue; }
    const row = make("div", x.open ? "w21-rowg" : "w21-rowg w21-quiet"), into = (patch) => ({ [r.field]: r.value, step: "", ...patch });
    const open = (s) => () => go(into({ step: liveSteps(s).filter((q) => q.id !== DROPPED).map((q) => q.id).join(",") }));
    const mine = (s) => () => r.tickets.filter((t) => stageOf(t.step) === s.id);
    const shares = (s) => [[`all ${s.label.toLowerCase()}`, c.stage[s.id] ?? 0], [r.name, x.total]];
    const inPicked = (s) => (s.steps.some((q) => picked.has(q.id)) ? r.tickets.filter((t) => stageOf(t.step) === s.id && picked.has(t.step)).length : null);
    const count = (s, n) => (inPicked(s) === null ? fmt(n) : `${fmt(inPicked(s))} of ${fmt(n)}`);
    const number = (s, n, whole) => (unread && s.id === "done" ? "–" : asPct ? pct(n, whole) : count(s, n));
    row.dataset.row = r.value;
    row.append(rowName(model, r, go, into));
    if (look === "stack") {
      const bar = make("div", "w21-stk");
      for (const s of stages) {
        const n = x.stage[s.id] ?? 0;
        if (!n || s.unread) continue;
        const b = btn(inPicked(s) === null ? "w21-sg" : "w21-sg w21-of", number(s, n, x.total), open(s));
        b.dataset.stage = s.id;
        b.style.setProperty("flex", `${n} 0 0`);
        paint(b, s.id);
        b.setAttribute("aria-label", `${s.label}, ${r.name}: ${count(s, n)}`);
        peek(b, s.id, `${s.label} · ${r.name}`, mine(s), shares(s));
        bar.append(b);
      }
      const hidden = stages.reduce((sum, s) => sum + (s.unread ? x.stage[s.id] ?? 0 : 0), 0);
      if (hidden) {
        const b = make("span", "w21-sg");
        b.append(unreadMark());
        b.style.setProperty("flex", `${hidden} 0 0`);
        bar.append(b);
      }
      row.append(bar);
    } else {
      for (const s of stages) {
        const n = x.stage[s.id] ?? 0, hollow = stageSum(s, n) === "–";
        if (s.unread) {
          const none = make("span", "w21-c w21-c0");
          none.dataset.stage = s.id;
          none.append(unreadMark());
          row.append(none);
          continue;
        }
        if (!n) {
          const none = make("span", "w21-c w21-c0", hollow ? "–" : "");
          none.dataset.stage = s.id;
          row.append(none);
          continue;
        }
        const whole = column ? c.stage[s.id] ?? 0 : x.total, share = Math.min(1, n / Math.max(1, whole)), cell = btn(s.id === "done" ? "w21-c w21-c-done" : "w21-c", "", open(s)), bar = make("i");
        cell.dataset.stage = s.id;
        paint(cell, s.id);
        cell.style.setProperty("--h", String(Math.round(12 + 58 * share)));
        cell.setAttribute("aria-label", `${s.label}, ${r.name}: ${count(s, n)}`);
        bar.style.setProperty("width", `${Math.max(3, Math.round(100 * share))}%`);
        cell.append(bar, make("span", "", number(s, n, whole)));
        peek(cell, s.id, `${s.label} · ${r.name}`, mine(s), shares(s));
        row.append(cell);
      }
    }
    grid.append(row);
  }
  if (quiet) f.append(btn("w21-more", `Show ${fmt(quiet)} more with everything merged`, () => go({ quiet: true })));
  if (ui.step) return f;
  const mark = look === "heat" ? "shade" : "bar";
  f.append(make("div", "w21-hint", look === "stack" ? "Each bar is one row, split by step."
    : column ? `A ${mark} is a cell’s share of its column: the number in the header above it. Hover a number to see both shares.`
      : `A ${mark} is a cell’s share of its row: how far that row has come. Hover a number to see both shares. View settings can switch it to the column.`));
  return f;
}

/** The conclusion of the first view: how many hang, which one the longest and on whom. What has no step is counted apart. */
function waySentence(model, { groups, none, landed }, now) {
  const n = groups.reduce((sum, g) => sum + g.rows.length, 0), k = none.length, open = `so this page cannot say whether ${k === 1 ? "it hangs" : "they hang"}.`, said = make("h2");
  if (n) {
    const [first] = groups[0].rows, dated = Number.isFinite(Date.parse(first.since ?? ""));
    said.append(`${many(n, "pull request")} ${n === 1 ? "hangs" : "hang"}. `, prLink(model, first, ""));
    if (dated) said.append(n === 1 ? " has waited " : " has waited longest: ", ago(first.since, now), `, for ${groups[0].who}.`);
    else said.append(` waits for ${groups[0].who}.`);
    if (k) said.append(` ${fmt(k)} more ${k === 1 ? "has" : "have"} no step recorded yet, ${open}`);
  } else if (k) said.append(`No step is recorded yet for ${many(k, "open pull request")}, ${open}`);
  else if (!landed) said.append("No open pull request is recorded.");
  if (landed) said.append(` ${many(landed, "pull request")} ${landed === 1 ? "is" : "are"} recorded as merged and still listed as open.`);
  return said;
}
function wayRow(model, row, go, now) {
  const el = make("div", "w21-wayrow"), ref = `${row.repo}#${row.number}`, name = btn("w21-nm", row.title ?? row.ticket ?? "No ticket", () => go({ t: row.ticket ?? ref })), said = make("span", "w21-said", row.said ?? "No step recorded yet");
  el.dataset.way = ref;
  if (row.title) name.append(make("small", "", row.ticket));
  if (row.note) said.append(make("small", "", `${row.note}.`));
  el.append(name, prLink(model, row), said);
  if (Number.isFinite(Date.parse(row.since ?? ""))) {
    const waits = make("span", "", `Waiting since ${dayOf(row.since, now)}, `);
    waits.append(ago(row.since, now));
    el.append(waits, make("span", "", `Next: ${row.next}`));
  } else if (row.next) {
    el.append(make("span", "", ""), make("span", "", `Next: ${row.next}`));
  }
  return el;
}
const WAY_FIRST = 5;
/** Which open pull requests hang, by who has to act. */
function hanging(model, ui, go, now) {
  const el = make("section", "w21-way"), { way } = model, bad = fresh(model) ? "" : dbWords(model, !!way);
  el.setAttribute("aria-label", "Which pull requests hang");
  if (!way) {
    el.append(make("h2", "", `This page cannot say which pull requests hang. ${bad}`));
    return el;
  }
  el.append(waySentence(model, way, now));
  if (bad) el.append(make("p", "w21-warn", bad));
  const actorLabel = (who) => (who === "you" ? "You have to act" : `${who[0].toUpperCase()}${who.slice(1)} has to act`);
  const lists = [...way.groups.map((g) => [g.who, actorLabel(g.who), g.rows]), ["", "No step recorded yet", way.none]];
  for (const [who, label, rows] of lists) {
    if (!rows.length) continue;
    const g = make("div", "w21-waygrp"), all = ui.wayAll?.[who];
    g.setAttribute("role", "group");
    g.setAttribute("aria-label", `${label}: ${fmt(rows.length)}`);
    g.append(cap(label, rows.length), ...(all ? rows : rows.slice(0, WAY_FIRST)).map((r) => wayRow(model, r, go, now)));
    if (!all && rows.length > WAY_FIRST) g.append(btn("w21-more", `Show all ${fmt(rows.length)}`, () => go({ wayAll: { ...ui.wayAll, [who]: true } })));
    el.append(g);
  }
  return el;
}

/** One unmerged branch, from the branch rows. */
function branchRow(model, row, go, now, hosts) {
  const el = make("div", "w21-wayrow"), name = row.ticket ? btn("w21-nm", row.name, () => go({ t: row.ticket })) : make("span", "w21-nm", row.name);
  el.dataset.branch = row.name;
  const about = [row.title, hosts > 1 && `on ${row.host}`].filter(Boolean).join(" · ");
  if (about) name.append(make("small", "", about));
  const key = make("span"), since = make("span", "", `Waiting since ${dayOf(row.since, now)}, `);
  if (row.number) key.append(prLink(model, row));
  else if (row.ticket) key.append(jiraLink(model, row.ticket));
  since.append(ago(row.since, now));
  el.append(name, key, make("span", "w21-said", row.who ? `With ${row.who}` : "No owner"), since, make("span", "", `Next: ${row.next}${row.by && `, by ${row.by}`}`));
  return el;
}
/** Every branch that waits. The rows come sorted: without an owner first, then the longest wait. */
function branchWaits(model, ui, go, now) {
  const el = make("section", "w21-way"), rows = model.branches;
  el.setAttribute("aria-label", "Which branches wait");
  if (rows === "unread") {
    el.append(make("h2", "", "This page cannot say which branches wait: the branch rows could not be read."));
    return el;
  }
  const free = rows.filter((r) => !r.who), bad = dbWords(model, true), said = make("h2");
  if (!rows.length) said.append("No branch waits.");
  else {
    const oldest = rows.reduce((a, b) => (Date.parse(b.since) < Date.parse(a.since) ? b : a));
    said.append(`${fmt(rows.length)} ${rows.length === 1 ? "branch waits" : "branches wait"}, ${free.length ? `${fmt(free.length)} with no owner` : "each with an owner"}. The longest wait is `, ago(oldest.since, now), ".");
  }
  el.append(said);
  if (bad) el.append(make("p", "w21-warn", bad));
  const hosts = new Set(rows.map((r) => r.host)).size;
  for (const [id, label, list] of [["free", "No owner", free], ["held", "With an owner", rows.filter((r) => r.who)]]) {
    if (!list.length) continue;
    const g = make("div", "w21-waygrp"), all = ui.wayAll?.[id];
    g.setAttribute("role", "group");
    g.setAttribute("aria-label", `${label}: ${fmt(list.length)}`);
    g.append(cap(label, list.length), ...(all ? list : list.slice(0, WAY_FIRST)).map((r) => branchRow(model, r, go, now, hosts)));
    if (!all && list.length > WAY_FIRST) g.append(btn("w21-more", `Show all ${fmt(list.length)}`, () => go({ wayAll: { ...ui.wayAll, [id]: true } })));
    el.append(g);
  }
  return el;
}

export function breakdown(model, given, go) {
  const ui = { ...given, epics: indexOf(model).epics };
  const el = make("div", "w21-breakdown"), rows = rowsOf(model, ui), unread = !model.closed, buckets = wfPrBuckets(ui);
  if (model.way !== undefined && !depth(ui) && (model.way || !fresh(model))) el.append(hanging(model, ui, go, Date.now()));
  if (model.branches && !depth(ui) && !list(ui.step).length) el.append(branchWaits(model, ui, go, Date.now()));
  if (buckets) {
    el.append(filters(model, ui, go), prBucketList(model, ui, go, buckets));
  } else {
    el.append(filters(model, ui, go), board(model, ui, go, rows, unread));
    if (unread) el.append(make("p", "w21-hint", "The merged tickets are still being read."));
    const split = ui.step && depth(ui) < 2 ? rows : null;
    if (ui.step || !rows.length) {
      const matched = indexOf(model).all.filter((t) => match(t, ui));
      let extraPrs = [];
      const hasTicketFilter = Boolean(has(ui.promise) || has(ui.group) || ui.type || ui.prio || ui.jira || ui.label || ui.area || ui.blocked || ui.owed || ui.dropped);
      if (list(ui.step).includes("wf/hold") && !hasTicketFilter && !list(ui.hide).includes(WF_STEPS["wf/hold"][1])) {
        const allPrs = collectOpenPrs(model) ?? [];
        const holdMatchedKeys = new Set(matched.filter(isHoldTicket).map((t) => t.key));
        const q = (ui.q ?? "").trim().toLowerCase();
        extraPrs = allPrs.filter((p) => prBucket(p) === "hold" && (!p.ticket || !holdMatchedKeys.has(p.ticket)) && prMatchesSearch(model, p, q));
      }
      el.append(ticketList(model, ui, go, ui.step ? "In these steps" : "Tickets", matched, split, extraPrs));
    }
  }
  el.append(...droppedRows(model, ui, go, !depth(ui) && listsDropped(model, ui)));
  return el;
}
