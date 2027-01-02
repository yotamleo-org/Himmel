// The page of one ticket: its steps, its subtasks, what it is tied to and who works on it.
import {
  RUNNING, STOP, btn, cap, dayOf, dbWords, fmt, indexOf, jiraLink, link, make, many, meaning, outsideOf, prLink, span, stageOf, stepLabel, sw, tip, ticketHref, titleOf, trackerWord, typeChip, unreadMark, versionName,
} from "./status.js";
import { listHead, ticketRow } from "./status-breakdown.js";

const PART = /\s*\((?:Slice\s+)?([A-Z]{1,2}\d{1,2})[a-z]?(?![A-Za-z0-9])[^()]{0,30}\)\s*$/;
const STARTS = new Set(["feat", "refactor", "perf"]);
const upper = (s) => s.slice(0, 1).toUpperCase() + s.slice(1);
/** A pull request title as a plain name: without its kind, its ticket keys and its number. */
const plain = (title) => upper(title.replace(/\s*\(#\d+\)\s*$/, "").replace(/^\w+(\([^)]*\))?!?:\s*/, "").replace(/\[[A-Z][A-Z0-9]*-\d+\]\s*/g, "").trim());

/**
 * The pull requests of a ticket as subtasks, the newest first. Where the titles name their part, that name is the subtask.
 * Elsewhere a feature starts one, and the fixes after it join it. `merged` is null when the titles are not read.
 */
export function subtasks(ticket, merged) {
  const prs = (merged ?? ticket.merged.map((number) => ({ number, day: "", title: "" }))).map((m) => {
    const name = plain(m.title);
    return { number: m.number, day: m.day, kind: /^\w*/.exec(m.title)[0], part: PART.exec(name)?.[1] ?? "", name: name.replace(PART, "") || `Pull request #${m.number}` };
  });
  const named = prs.some((p) => p.part), done = [];
  let label = "";
  for (const p of prs.reverse()) {
    const starts = !done.length || !p.kind || (named ? p.part && p.part !== label : STARTS.has(p.kind));
    label = p.part || label;
    if (starts) done.push({ name: named && label ? `${label} · ${p.name}` : p.name, label: named ? label : "", step: "done/merged", parts: [p] });
    else done.at(-1).parts.push(p);
  }
  const out = done.reverse(), open = ticket.prs ?? [], stage = stageOf(ticket.step);
  if (open.length) out.unshift(...open.map((pr) => ({ name: `Pull request #${pr.number}`, label: "", step: pr.step, parts: [{ ...pr, open: true, name: `Pull request #${pr.number}` }] })));
  else if (RUNNING.includes(stage)) out.unshift({ name: "Work in flight, no pull request yet", label: "", step: ticket.step, parts: [] });
  else if (stage === "todo" && out.length) out.unshift({ name: "Remaining work", label: "", step: ticket.step, parts: [] });
  return out;
}

/** Every ticket this one is tied to. `outside` holds the children and the waiting tickets of other versions, each once. */
export function connections(model, key) {
  const { all, by, waiting } = indexOf(model), t = by.get(key), waits = waiting.get(key) ?? [];
  const away = Object.entries(model.outside).filter(([k, o]) => !by.has(k) && (o.parent === key || o.blockedBy?.includes(key))).map(([k]) => k);
  return {
    waitsOn: t?.blockedBy ?? [], neededBy: waits.filter((k) => by.has(k)), children: all.filter((x) => x.parent === key).map((x) => x.key),
    outside: away, parent: t?.parent ?? null,
  };
}

/** True while GitHub has not said which of the unread stages this step is in. */
const unreadAt = (model, step) => model.stages.some((s) => s.unread && s.id === stageOf(step));

function ladder(model, step) {
  const wrap = make("div", "w21-scroll"), g = make("div", "w21-ladder"), span = unreadAt(model, step);
  const at = model.stages.findIndex((s) => (span ? s.unread : s.id === stageOf(step)));
  model.stages.forEach((s, i) => {
    const mine = span ? !!s.unread : i === at, col = make("div", `w21-lad ${mine ? "w21-cur" : i < at ? "w21-past" : "w21-ahead"}`), l = make("div", "w21-shl");
    l.append(sw(s.id), s.label);
    if (span && s.unread) l.append(" ", unreadMark());
    col.append(l);
    col.dataset.stage = s.id;
    for (const x of s.steps) {
      const row = make("div", `w21-f${x.id === step && !span ? " w21-cur" : ""}${x.live ? "" : " w21-nf"}`, x.live ? x.label : `– ${x.label}`);
      row.dataset.step = x.id;
      if (x.id === step && !span) row.setAttribute("aria-current", "step");
      col.append(tip(row, `${meaning(model, x.id)}${x.live ? "" : " Nothing reports this step yet."}`.trim(), true));
    }
    col.append(tip(make("div", "w21-gt", s.gate), s.gateWhy, true));
    g.append(col);
  });
  wrap.append(g);
  return wrap;
}
function means(model, step, note) {
  const m = make("div", "w21-means");
  const said = step === "checks/unknown" && unreadAt(model, step) ? "The pull request is open. GitHub has not answered yet." : meaning(model, step);
  m.append(make("b", "", `${stepLabel(model, step)}. `), said, note ? ` ${note}.` : "");
  return m;
}
const pane = (title, ...kids) => {
  const p = make("section", "w21-pane");
  p.append(make("h2", "", title), ...kids);
  return p;
};
const line = (text, cls = "w21-fact") => make("div", cls, text);

const CI = { green: "checks passed", running: "checks running", red: "checks failing", none: "no checks", unknown: "checks not known" };
function pullRequests(model, t) {
  const p = pane("Open pull requests");
  for (const pr of t.prs ?? []) {
    const row = make("div", "w21-rel");
    row.append(prLink(model, pr), make("small", STOP.has(pr.step) ? "w21-stop" : "", [pr.draft ? "draft" : "", stepLabel(model, pr.step), model.sources.github.state === "reading" ? "" : CI[pr.ci], pr.note ?? ""].filter(Boolean).join(" · ")));
    p.append(row);
  }
  if (!t.prs?.length) p.append(line("None."));
  return p;
}

function runVerdict(r) {
  if (r.proven) return ["Proven green", ""];
  if (r.state === "green") return ["Green (not proven)", "w21-warn"];
  if (r.state === "red") return ["Red", "w21-stop"];
  if (r.state === "running") return ["Running", ""];
  if (r.state === "waiting") return ["Waiting", ""];
  if (r.state === "stopped") return [r.signal ? `Stopped (${r.signal})` : "Stopped", "w21-warn"];
  return ["No result", "w21-warn"];
}

function runsPane(model, more, now) {
  const p = pane("Test runs"), src = model.sources.db, runs = more?.runs;
  p.dataset.pane = "runs";
  if (!more) p.append(line("Reading test runs…"));
  else if (!runs || (!runs.total && src.state !== "ok")) p.append(line(`Test runs cannot be read${src.reason ? `: ${src.reason}` : ""}.`, "w21-fact w21-warn"));
  else if (!runs.total) p.append(line("No test runs recorded — not proven."));
  for (const r of runs?.list ?? []) {
    const row = make("div", "w21-rel");
    row.dataset.run = r.runId;
    row.dataset.state = r.state;
    row.dataset.proven = r.proven ? "true" : "false";
    const [label, cls] = runVerdict(r);
    const ts = Date.parse(r.ended || r.started);
    const parts = [
      r.commit ? r.commit.slice(0, 8) : "no commit",
      r.dirty ? "uncommitted or patch" : "",
      r.place,
      r.total ? `${r.passed}/${r.total} passed` : "",
      r.log ? `log ${r.log}` : "no log",
      Number.isFinite(ts) ? `${span(now - ts)} ago` : "",
    ].filter(Boolean);
    row.append(make("b", cls, label), r.purpose ? make("span", "", ` · ${r.purpose}`) : "", make("small", cls, parts.join(" · ")));
    p.append(row);
  }
  const older = runs ? runs.total - runs.list.length : 0;
  if (older > 0) p.append(line(`${many(older, "older run")} not shown.`));
  return p;
}

const KIND = { build: "Building", review: "Reviewing", design: "Designing", chief: "Directing", other: "Session running" };
function sessions(model, t, now) {
  const p = pane("Who is working on it"), src = model.sources.t3;
  if (src.state !== "ok") p.append(line(`Live sessions cannot be read${src.reason ? `: ${src.reason}` : ""}.`, "w21-fact w21-warn"));
  else if (!t.sessions?.length) p.append(line("No live session."));
  for (const s of t.sessions ?? []) {
    const row = make("div", "w21-ses");
    row.dataset.kind = s.kind;
    row.append(make("b", "", KIND[s.kind]), make("span", "", s.title), make("small", "", [s.role, s.model ?? "model not known", s.since == null ? "start not known" : `started ${span(now - s.since)} ago`].join(" · ")));
    p.append(row);
  }
  return p;
}

let live = null;
/** Closes the open stream, unless it belongs to the ticket `key` names; a kept one is put back after a new `host`. */
export function keepStream(key = "", host = null) {
  if (!live) return;
  if (live.key === key) {
    if (host && !live.box.isConnected) host.after(live.box);
    return;
  }
  live.unmount?.();
  live.box.remove();
  live = null;
}
globalThis.document?.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden") keepStream(); });

/** The stream sits after the page's host, which every redraw empties. */
async function openStream(key, agent, token) {
  keepStream();
  const box = pane("Live stream", line(agent.title)), at = make("div");
  box.dataset.stream = agent.run;
  const close = () => {
    keepStream();
    document.querySelector(`#w21-status [data-run="${agent.run}"]`)?.focus();
  };
  box.append(btn("w21-chip", "Close", close), at);
  const mine = (live = { key, run: agent.run, box });
  document.getElementById("w21-status").after(box);
  box.scrollIntoView({ block: "nearest" });
  try {
    const { mount } = await import("/agui/embed.js");
    if (live === mine) mine.unmount = mount(at, agent.run, token());
  } catch (_) { at.replaceWith(line("The live stream could not be loaded.")); }
}

const clockOf = (t, now) => {
  const at = new Date(t), time = at.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  return at.toDateString() === new Date(now).toDateString() ? time : `${dayOf(at.toLocaleDateString("sv"), now)} ${time}`;
};
function agentsPane(model, key, now, token) {
  const agents = readMore(model, key)?.agents;
  if (!agents) return [];
  const p = pane("Agents");
  p.dataset.list = "agents";
  for (const a of agents.running) {
    const open = () => (live?.run === a.run ? keepStream() : openStream(key, a, token));
    const row = a.run ? btn("w21-rel", a.title, open) : make("div", "w21-rel", a.title);
    if (a.run) row.dataset.run = a.run;
    row.append(make("small", "", [KIND[a.kind], a.model ?? "model not known", a.since == null ? "start not known" : `since ${clockOf(a.since, now)}`, a.run ? "" : "no live stream"].filter(Boolean).join(" · ")));
    p.append(row);
  }
  if (agents.unread) p.append(line("The session runs cannot be read, so there is no stream or history.", "w21-fact w21-warn"));
  else if (!agents.running.length) p.append(line(agents.since == null ? "No finished agent run is on record for it." : `No agent on it since ${clockOf(agents.since, now)}.`));
  return [p];
}

function relation(model, key, go) {
  const t = indexOf(model).by.get(key), o = outsideOf(model, key);
  if (!t && !o) return line(`${key} · not found, so it holds nothing`);
  const b = btn("w21-rel", titleOf(model, key), () => go({ t: key }));
  b.dataset.ticket = key;
  b.append(make("small", o ? "w21-warn" : "", t ? `${key} · ${t.type} · ${stepLabel(model, t.step)}` : `${key} · ${o.type} · ${o.jira} · ${versionName({ name: o.version ?? "none" })}`));
  return b;
}
function relations(model, key, c, go) {
  const p = pane("Connections"), part = (label, keys) => p.append(make("div", "w21-lab", label), ...(keys.length ? keys.map((k) => relation(model, k, go)) : [line("Nothing")]));
  part("Waits on", c.waitsOn);
  part("Needed by", c.neededBy);
  if (c.parent) part("Parent", [c.parent]);
  return p;
}
function outsideList(model, c, go) {
  if (!c.outside.length) return [];
  const f = make("section", "w21-out");
  f.dataset.list = "outside";
  f.append(cap(`Outside this version (${fmt(c.outside.length)})`), ...c.outside.map((k) => relation(model, k, go)));
  return [f];
}
function rows(model, ui, go, label, keys) {
  if (!keys.length) return [];
  const f = make("section", "w21-list"), { by } = indexOf(model);
  f.append(cap(label, keys.length), listHead([], trackerWord(model)), ...keys.map((k) => ticketRow(by.get(k), { model, ui }, go)));
  return [f];
}

const fetched = (model, now) => {
  const at = Date.parse(model.sources.git.at ?? "");
  return Number.isFinite(at) ? `, as fetched ${span(now - at)} ago` : "";
};
function mergedNote(model, count, now) {
  const src = model.sources.git;
  if (src.state !== "ok" && !count) return `Merged pull requests cannot be read${src.reason ? `: ${src.reason}` : ""}.`;
  return count ? "" : `No pull request on main${fetched(model, now)}.`;
}

function subtaskList(model, t, cut, more, ui, go, now) {
  const f = make("section", "w21-subs"), total = cut.reduce((n, s) => n + s.parts.length, 0), none = mergedNote(model, t.merged.length, now);
  f.append(cap("Subtasks", cut.length, ` · ${many(total, "pull request")}`));
  if (typeof more === "string") f.append(line("The titles of the merged pull requests could not be read, so they are listed by number.", "w21-hint w21-warn"));
  if (cut.length) f.append(line(`Newest first. ${cut.some((s) => s.label) ? "These subtasks are named in the pull request titles." : "No title names a part, so a subtask here is one feature and the fixes that followed it."} Work that is planned but not started is not recorded, and neither are the files and lines of a pull request.`, "w21-hint"));
  if (none) f.append(line(none, "w21-none"));
  if (t.openSubtasks) f.append(line(`${many(t.openSubtasks, "subtask")} still open in the state database.`, "w21-hint"));
  const shown = ui.allSubs ? cut : cut.slice(0, 8);
  shown.forEach((s, i) => {
    const n = cut.length - i, row = make("div", "w21-tk w21-subtask"), k = s.parts.length, name = btn("w21-nm", s.name, () => go({ sub: String(n) })), last = s.parts.at(-1);
    const small = s.step === "done/merged" ? `Merged ${last.day ? dayOf(last.day, now) : ""}${k > 1 ? ` · ${k} pull requests` : ""}` : stepLabel(model, s.step);
    name.append(make("small", STOP.has(s.step) ? "w21-stop" : "", small));
    row.dataset.subtask = String(n);
    row.append(sw(stageOf(s.step)), make("span", "w21-key", String(n)), name, k === 1 ? prLink(model, s.parts[0]) : make("span", "w21-key", k ? `${k} PRs` : ""));
    f.append(row);
  });
  if (cut.length > shown.length) f.append(btn("w21-more", `Show all ${fmt(cut.length)} subtasks`, () => go({ allSubs: true })));
  return f;
}
function subtaskPage(model, t, s, now) {
  const el = make("div", "w21-ticket w21-subpage"), three = make("div", "w21-three"), a = pane("This subtask"), b = pane("Pull requests in this subtask");
  const fact = (k, v) => {
    const d = make("div", "w21-fact");
    d.append(make("span", "", k), make("b", "", v));
    a.append(d);
  };
  fact("Part of", t.title);
  fact("Step", stepLabel(model, s.step));
  fact("Pull requests", fmt(s.parts.length));
  if (!s.parts.length) b.append(line("None yet."));
  for (const p of s.parts) {
    const row = make("div", "w21-rel", p.name);
    row.append(make("small", "", p.open ? "open · " : p.day ? `merged ${dayOf(p.day, now)} · ` : "merged · "));
    row.lastChild.append(prLink(model, p));
    b.append(row);
  }
  three.append(a, b);
  el.append(ladder(model, s.step), means(model, s.step), three);
  return el;
}

/** The merged pull requests with their titles, or null while they are not read. */
const readMore = (model, key) => model.more?.[key] ?? null;
const cutOf = (model, t) => subtasks(t, readMore(model, t.key)?.merged ?? null);

/** A pull request in the place of a ticket: owner/name#12. */
const prOf = (key) => {
  const m = /^([\w.-]+\/[\w.-]+)#(\d+)$/.exec(key);
  return m && { repo: m[1], number: Number(m[2]) };
};
const clock = (iso) => new Date(iso).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
/** What the state database recorded about this ticket or pull request, the newest first. */
function record(model, key, now) {
  const more = readMore(model, key);
  if (!more || typeof more === "string") return [];
  const { lines, limit } = more.record ?? {}, el = make("section", "w21-record"), bad = dbWords(model, !!lines);
  el.append(cap("Record", limit ? null : lines?.length));
  if (bad) el.append(line(bad, "w21-hint w21-warn"));
  else if (!lines) el.append(line("The record could not be read just now.", "w21-hint w21-warn"));
  if (limit) el.append(line(`Only the newest ${fmt(limit)} events are listed. Older ones are left out.`, "w21-hint"));
  if (lines && !lines.length) el.append(line("Nothing is recorded about it.", "w21-none"));
  for (const l of lines ?? []) {
    const row = make("div", "w21-ev");
    row.append(make("span", "w21-dim", `${dayOf(l.at, now)}, ${clock(l.at)}`), make("span", "", l.what), make("span", "w21-dim", l.who ?? "by: not recorded"));
    el.append(row);
  }
  return [el];
}

/** Who moved the ticket from which stage to which in Jira, the newest first. */
function stageMoves(model, key, now) {
  if (model.tracker) return [];
  const moves = model.moves?.[key], el = make("section", "w21-record"), known = Array.isArray(moves);
  el.dataset.list = "moves";
  el.append(cap("Stages in Jira", known ? moves.length : null));
  if (!known) el.append(line(moves ? "The stage history could not be read from Jira." : "Reading the stage history…", "w21-hint"));
  else if (!moves.length) el.append(line("It was never moved.", "w21-none"));
  for (const m of known ? [...moves].reverse() : []) {
    const row = make("div", "w21-ev");
    row.append(make("span", "w21-dim", `${dayOf(m.at, now)}, ${clock(m.at)}`), make("span", "", `${m.from || "none"} → ${m.to || "none"}`), make("span", "w21-dim", m.who));
    el.append(row);
  }
  return [el];
}

/** A ticket of another version: what is known of it, what here needs it, and the way to its own version. */
function awayPage(model, ui, go, now, token) {
  const el = make("div", "w21-ticket"), more = readMore(model, ui.t), o = outsideOf(model, ui.t);
  if (more === "missing") {
    el.append(line(`Not found. The ${prOf(ui.t) ? "state database" : model.tracker ? "ticket list" : "Jira copy"} does not know ${ui.t}.`, "w21-none"));
    return el;
  }
  if (more === "failed" && !o) {
    el.append(line(`${ui.t} could not be read just now.`, "w21-none"));
    return el;
  }
  if (!more && !o) {
    el.append(line(`Reading ${ui.t}…`, "w21-none"));
    return el;
  }
  if (prOf(ui.t)) {
    el.append(...record(model, ui.t, now));
    return el;
  }
  const info = typeof more === "object" && more ? more : { ...o, merged: null }, name = versionName({ name: info.version ?? "none" }), c = connections(model, ui.t), three = make("div", "w21-three");
  el.append(line(`This ticket is ${info.version ? `in ${name}` : "in no version"}, not in ${versionName(model.version ?? { name: "this list" })}.`, "w21-means"));
  if (model.versions.some((v) => v.name === (info.version ?? "none"))) el.append(btn("w21-chip w21-openv", `Open in ${name}`, () => go({ v: info.version ?? "none", t: ui.t })));
  const prs = pane("Merged pull requests"), none = info.merged ? mergedNote(model, info.merged.length, now) : "Not read yet.";
  if (none) prs.append(line(none));
  for (const m of info.merged ?? []) {
    const row = make("div", "w21-rel", plain(m.title));
    row.append(make("small", "", `merged ${dayOf(m.day, now)} · `));
    row.lastChild.append(prLink(model, m));
    prs.append(row);
  }
  three.append(prs);
  if (info === more) three.append(runsPane(model, more, now));
  el.append(three, ...record(model, ui.t, now), ...stageMoves(model, ui.t, now), ...rows(model, ui, go, "Waiting on it here", c.neededBy), ...rows(model, ui, go, "Part of it here", c.children), ...agentsPane(model, ui.t, now, token));
  return el;
}

export function ticketPage(model, ui, go, token) {
  const t = indexOf(model).by.get(ui.t), now = Date.now();
  if (!t) return awayPage(model, ui, go, now, token);
  const cut = cutOf(model, t), picked = cut[cut.length - Number(ui.sub)];
  if (ui.sub && picked) return subtaskPage(model, t, picked, now);
  const el = make("div", "w21-ticket"), three = make("div", "w21-three"), c = connections(model, t.key);
  three.append(sessions(model, t, now), pullRequests(model, t), relations(model, t.key, c, go));
  el.append(ladder(model, t.step), means(model, t.step, t.note), three, runsPane(model, readMore(model, t.key), now), ...record(model, t.key, now), ...stageMoves(model, t.key, now), subtaskList(model, t, cut, readMore(model, t.key), ui, go, now), ...rows(model, ui, go, "Jira child tickets", c.children), ...outsideList(model, c, go), ...agentsPane(model, t.key, now, token));
  return el;
}

export const proofLine = (t) => (t.proof ? `Proof runs in: ${t.proof.target}${t.proof.model === null ? "" : t.proof.model ? " · needs a model call" : " · no model call"}` : "");

/** The title and the line under it, and the crumbs, for the page of a ticket. */
export function ticketTop(model, ui) {
  const t = indexOf(model).by.get(ui.t), more = readMore(model, ui.t), o = outsideOf(model, ui.t), far = typeof more === "object" && more ? more : o;
  const pr = prOf(ui.t);
  if (pr) return { title: `Pull request #${pr.number}`, trail: [[`Pull request #${pr.number}`, null]], sub: [prLink(model, pr)] };
  if (!t) return { title: far?.title ?? ui.t, trail: [[far?.title ?? ui.t, null]], sub: far ? [jiraLink(model, ui.t), typeChip(far.type), make("span", "", far.jira), make("span", "w21-warn", versionName({ name: far.version ?? "none" }))] : [] };
  const cut = ui.sub ? cutOf(model, t) : [], s = cut[cut.length - Number(ui.sub)];
  if (s) return { title: s.name, trail: [[t.title, { sub: "" }], [s.name, null]], sub: [make("span", "", "Subtask of"), jiraLink(model, t.key), ...s.parts.slice(0, 3).map((p) => prLink(model, p))] };
  const { epics } = indexOf(model), epic = t.parent && epics.has(t.parent) ? t.parent : null, sub = [jiraLink(model, t.key), typeChip(t.type), ...(t.prs ?? []).map((pr) => prLink(model, pr))];
  sub.push(make("span", STOP.has(t.step) ? "w21-stop" : "", stepLabel(model, t.step)), make("span", "", `${t.jira} in ${trackerWord(model) === "Ticket" ? "the list" : trackerWord(model)}`), make("span", "", t.priority ? `${t.priority} priority` : "No priority"));
  sub.push(epic ? link(ticketHref(model, epic), `Epic: ${titleOf(model, epic)}`, "") : make("span", "", `No epic${t.area ? ` · ${t.area}` : ""}`));
  if (t.proof) sub.push(make("span", "", proofLine(t)));
  if (t.owed) sub.push(make("span", "w21-warn", `${many(t.owed, "proof")} still owed`));
  return { title: t.title, trail: [[t.title, null]], sub };
}
