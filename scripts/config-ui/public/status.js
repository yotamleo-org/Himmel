// The frame of the Status page, and the small DOM helpers its views share.
export const STATUS_VIEWS = [["now", "Now"], ["breakdown", "Breakdown"], ["live", "Live"], ["waves", "Waves"], ["workflow", "Workflow"]];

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
export const has = (v) => v != null && v !== "";
export const list = (v) => (has(v) ? String(v).split(",") : []);
export const fmt = (n) => n.toLocaleString("en-US");
export const many = (n, word) => `${fmt(n)} ${word}${n === 1 ? "" : "s"}`;
export const pct = (n, total) => {
  const x = total ? (100 * n) / total : 0;
  return (x > 0 && x < 1 ? "<1" : x > 99 && x < 100 ? ">99" : Math.round(x)) + "%";
};
/** One decimal, cut and not rounded, so 100% means that every ticket is done. */
export const pctDone = (done, total) => (total ? Math.floor((1000 * done) / total) / 10 : 0) + "%";

export const unreadMark = () => {
  const e = make("span", "", "–");
  e.append(make("span", "w21-sr", " still being read"));
  return e;
};

export const stageOf = (step) => step.split("/")[0];
export const paint = (e, stage) => {
  const token = `--step-${stage}`;
  e.style.setProperty("--s", `var(${token})`);
  return e;
};
export const sw = (stage) => paint(make("span", "w21-sw"), stage);
export const chev = () => {
  const e = make("span", "w21-chev");
  e.setAttribute("aria-hidden", "true");
  return e;
};
export const link = (href, text, cls = "w21-key") => {
  if (!href) return make("span", cls, text);
  const a = make("a", cls, text);
  a.href = href;
  a.target = "_blank";
  a.rel = "noopener noreferrer";
  return a;
};
/** The tracker in the names of its fields: "Jira status", "GitHub status", "Ticket status". */
export const trackerWord = (model) => ({ github: "GitHub", local: "Ticket", none: "Ticket" })[model.tracker] ?? "Jira";
export const ticketHref = (model, key) => (model.tracker === "github" ? model.prBase && `${model.prBase}/issues/${key.slice(1)}` : !model.tracker && model.jiraBase && `${model.jiraBase}/browse/${encodeURIComponent(key)}`);
export const jiraLink = (model, key) => link(ticketHref(model, key), key);
export const prLink = (model, pr, cls) => {
  const base = model.prBase ?? "", own = !pr.repo || base.endsWith(`/${pr.repo}`);
  const root = !base || own ? base : `${base.split("/").slice(0, 3).join("/")}/${pr.repo.split("/").map(encodeURIComponent).join("/")}`;
  return link(root && `${root}/pull/${pr.number}`, own ? `PR #${pr.number}` : `${pr.repo}#${pr.number}`, cls);
};
export const typeChip = (type) => (type ? make("span", `w21-ty w21-ty-${type.toLowerCase().replace(/[^a-z]+/g, "-")}`, type) : make("span"));
export const cap = (title, n, ...rest) => {
  const c = make("div", "w21-cap");
  c.append(make("b", "", title), n == null ? "" : fmt(n), ...rest);
  return c;
};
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
  s.value = String(value ?? "");
  if (fn) s.onchange = () => fn(s.value);
  return s;
};
/** The full text of a name that does not fit, or with `always` what a control means. */
export const tip = (el, text, always) => {
  if (text) {
    el.dataset.tip = text;
    if (always) el.dataset.tipAlways = "1";
  }
  return el;
};

/** "feat(ci): [PROJ-1] the page opens" is "The page opens" */
export const plainTitle = (title) => {
  const t = title.replace(/^\w+(?:\([^)]*\))?!?:\s*/, "").replace(/\[?\b[A-Z][A-Z0-9]+-\d+\b\]?[:\s]*/g, "").trim();
  return t.charAt(0).toUpperCase() + t.slice(1);
};
export const prKeyOf = (repo, number) => `${String(repo ?? "").toLowerCase()}#${number}`;

const DAY = 86_400_000;
export const dayOf = (iso, now) => {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return d.toLocaleDateString("en-GB", { day: "numeric", month: "short", ...(d.getFullYear() === new Date(now).getFullYear() ? {} : { year: "numeric" }) });
};
export const span = (ms) => {
  const m = Math.floor(Math.max(0, ms) / 60_000);
  return m < 1 ? "less than a minute" : m < 120 ? many(m, "minute") : m < 2880 ? many(Math.floor(m / 60), "hour") : many(Math.floor(m / 1440), "day");
};
/** How long ago, as text that the page keeps up to date between two reads. */
export const ago = (iso, now) => {
  const e = make("span", "", span(now - Date.parse(iso)));
  e.dataset.since = iso;
  return e;
};
export const daysOld = (iso, now) => {
  const ms = now - Date.parse(iso);
  return Number.isFinite(ms) ? `${Math.max(0, Math.floor(ms / DAY))} d` : "–";
};

export const DROPPED = "done/dropped";
export const STOP = new Set(["todo/waits", "todo/held", "todo/locked", "todo/sign", "agent/blocked", "checks/parked", "built/vm", "built/held", "review/conflict", "checks/failing"]);
export const RUNNING = ["agent", "built", "review", "checks", "go"];
export const isQueuedPr = (p) => Boolean(p.handedIn || p.autoMerge || p.inQueue || p.step === "go/queue" || p.note === "Also in the merge queue" || p.note === "Also queued to merge");
export const isMergedPr = (p) => Boolean(p && (p.pullStep === "Merged" || p.step === "done" || (typeof p.step === "string" && p.step.startsWith("done/")) || p.merged === true));
export function prBucket(p) {
  if (isMergedPr(p)) return null;
  const operator = p.awaitingApproval || p.pullStep === "Waiting for you";
  if (p.draft) return !operator && (p.step === "checks/parked" || p.pullStep === "On hold") ? "hold" : "upload";
  if (p.step === "review/conflict") return "conflict";
  if (operator) return "operator";
  if (p.step === "checks/parked") return "hold";
  if (p.ci === "red" || p.step === "checks/failing") return "red-check";
  if (isQueuedPr(p)) return "queue";
  if (p.ci === "green") return "passed";
  if (p.ci === "none" || p.step === "review/open") return "upload";
  return "checks";
}
export const isHoldTicket = (t) => {
  if (!t) return false;
  if (t.step === "todo/waits" || t.step === "todo/held" || t.step === "todo/locked" || t.step === "agent/blocked") return true;
  if (t.step !== "checks/parked") return false;
  return !(t.prs?.length && t.prs.every((p) => prBucket(p) !== "hold"));
};
export function collectOpenPrs(model) {
  if (model.openPullRequests === null || (model.sources?.github && model.sources.github.state !== "ok")) return null;
  if (Array.isArray(model.openPullRequests)) return model.openPullRequests.filter((p) => !isMergedPr(p));
  const seen = new Map();
  for (const t of model.tickets ?? []) {
    for (const p of t.prs ?? []) if (!isMergedPr(p)) seen.set(`${p.repo}#${p.number}`, p);
  }
  for (const p of model.loosePrs ?? []) if (!isMergedPr(p)) seen.set(`${p.repo}#${p.number}`, p);
  return [...seen.values()];
}

const INDEX = new WeakMap();
/** What every view looks up: the shown tickets by key, who waits on whom, the epics and the steps. */
export function indexOf(model) {
  let ix = INDEX.get(model);
  if (ix) return ix;
  const all = [...model.tickets, ...(model.closed ?? [])], by = new Map(all.map((t) => [t.key, t])), waiting = new Map(), epics = new Set();
  const wait = (blocker, key) => { if (waiting.has(blocker)) waiting.get(blocker).push(key); else waiting.set(blocker, [key]); };
  for (const t of all) {
    if (t.type === "Epic") epics.add(t.key);
    for (const b of t.blockedBy ?? []) wait(b, t.key);
  }
  for (const [key, o] of Object.entries(model.outside)) {
    if (o.type === "Epic") epics.add(key);
    for (const b of o.blockedBy ?? []) wait(b, key);
  }
  const steps = new Map(model.stages.flatMap((s) => s.steps.map((x) => [x.id, { ...x, stage: s }])));
  ix = { all, by, waiting, epics, steps };
  INDEX.set(model, ix);
  return ix;
}
export const outsideOf = (model, key) => (Object.hasOwn(model.outside, key) ? model.outside[key] : null);
export const titleOf = (model, key) => indexOf(model).by.get(key)?.title ?? outsideOf(model, key)?.title ?? key;
export const stepLabel = (model, step) => indexOf(model).steps.get(step)?.label ?? step;
/** A blocker that is done, or that nobody knows, holds nothing. */
export const openBlockers = (model, ticket) => (ticket.blockedBy ?? []).filter((k) => {
  const t = indexOf(model).by.get(k);
  return t ? stageOf(t.step) !== "done" : outsideOf(model, k)?.done === false;
});
export const meaning = (model, step) => model.chain?.tips?.steps?.[step] ?? "";
export const liveSteps = (stage) => stage.steps.filter((x) => x.live);
/** The server sends no count for a step that it could not look for; nothing found is then not a zero. */
export const stepCount = (step, n, say = fmt) => (n || step.count !== null ? say(n) : "–");
export const stageSum = (stage, n) => (n || stage.steps.some((x) => x.live && x.count !== null) ? fmt(n) : "–");
export const versionName = (v) => (v.name === "none" ? "No version" : v.name);

/** A peek at the tickets behind a number, drawn on hover by the page. */
export function peek(el, stage, label, tickets, shares = []) {
  el.onmouseenter = () => {
    const pop = make("div", "w21-pop"), head = make("div", "w21-pop-h"), all = tickets();
    head.append(sw(stage), make("span", "", label), make("span", "", many(all.length, "ticket")));
    pop.append(head);
    for (const [of, total] of shares) pop.append(make("div", "w21-pop-s", `${pct(all.length, total)} of ${of} (${fmt(total)})`));
    for (const t of all.slice(0, 5)) pop.append(make("div", "w21-pop-t", t.title));
    pop.append(make("div", "w21-pop-f", all.length > 5 ? `and ${fmt(all.length - 5)} more. Click to list them.` : "Click to list them."));
    float(pop, el);
  };
  el.onmouseleave = unfloat;
}
let floating = null;
export const unfloat = () => { floating?.remove(); floating = null; };
export function float(box, el) {
  const host = el.closest(".w21-status");
  unfloat();
  if (!host) return;
  floating = box;
  host.append(box);
  const r = el.getBoundingClientRect(), w = host.getBoundingClientRect(), below = r.bottom - w.top + 8;
  box.style.setProperty("left", `${Math.max(8, Math.min(r.left - w.left, w.width - box.offsetWidth - 8))}px`);
  box.style.setProperty("top", `${r.bottom + box.offsetHeight + 8 > innerHeight ? Math.max(0, r.top - w.top - box.offsetHeight - 8) : below}px`);
}

const SOURCE = { jira: "The Jira copy", db: "The state database", git: "The git history", t3: "The live sessions", workers: "The CI records of the last hour", promises: "The list of what this version promises", owed: "The owed proofs", github: "The GitHub check results" };
/** Nothing of the record of work is here. What else is missing is then not a fault: the start view offers it. */
export const fresh = (model) => model.sources.db.state === "absent" && !model.work;
const sourceName = (model, id) => (id === "jira" && model.tracker ? (model.tracker === "github" ? "The issues on GitHub" : "The ticket list") : SOURCE[id]);
const why = (s) => (s.reason ? `: ${s.reason.replace(/[.\s]+$/, "")}` : "");
const STATE = { absent: "not there", disabled: "switched off", error: "could not be read", reading: "still being read" };
/** What is wrong with the state database, "" when it was read. `shown` = the page still shows what it gave before. */
export const dbWords = (model, shown) => {
  const s = model.sources.db;
  return s.state === "ok" ? "" : `${SOURCE.db} ${s.state === "error" ? "" : "is "}${STATE[s.state]}${why(s)}.${shown && s.state === "error" ? " This is the last good read." : ""}`;
};
/** Why what stands there is not the newest answer: a read failed, or the newest is still on its way. */
function notNewest(at, now, failed) {
  if (failed) return make("span", "w21-stop", `${failed} This is the last good read.${at.heard ? ` The last good answer came ${span(now - Date.parse(at.heard))} ago.` : ""}`);
  return at.kept ? make("span", "w21-warn", `This is the last known state, ${span(now - Date.parse(at.kept))} old. The newest is being read.`) : "";
}
/** How old every source is, which one is missing, and when the server last answered. `at` holds the newest times the server sent. */
export function sourceLine(model, at, now, failed) {
  const p = make("p", "w21-src"), word = { live: "are", github: "are", ...(model.tracker === "github" ? { jira: "are" } : {}), owed: "are", workers: "are", t3: "are" };
  const add = (id, text, warn) => {
    const e = make("span", warn ? "w21-warn" : "", text);
    e.dataset.source = id;
    e.dataset.state = model.sources[id]?.state ?? "error";
    p.append(e);
  };
  const note = notNewest(at, now, failed);
  if (note) p.append(note);
  const ages = new Map();
  for (const id of Object.keys(SOURCE)) {
    if (!model.sources[id] || (model.sources[id].state === "absent" && fresh(model))) continue;
    const name = sourceName(model, id), s = model.sources[id], time = Date.parse(at[id] ?? s.at ?? ""), old = Number.isFinite(time) ? span(now - time) : null, be = word[id] ?? "is";
    if (s.state !== "ok") add(id, `${name} ${s.state === "error" ? "" : `${be} `}${STATE[s.state]}${why(s)}.${old && s.state === "error" ? ` Shown as read ${old} ago.` : ""}`, s.state !== "absent");
    else if (id === "jira") add(id, old ? `${name} ${be} ${old} old.` : `${name} ${be === "are" ? "do not say how old they are" : "does not say how old it is"}.`, s.stale);
    else if (s.stale) add(id, old ? `${name} ${be} ${old} old.` : `${name} ${be} of unknown age.`, true);
    else if (old) ages.set(old, [...(ages.get(old) ?? []), [name, be]]);
    if (s.state === "ok" && id === "jira" && s.reason) add(id, `${s.reason}.`, true);
  }
  if (model.owed?.reading?.includes("questions")) add("questions", "The open questions are still being read.", true);
  const said = [...ages].map(([old, of]) => {
    const names = of.map(([name], i) => (i ? name.replace(/^The /, "the ") : name)), last = names.pop();
    return `${names.length ? `${names.join(", ")} and ${last} are` : `${last} ${of[0][1]}`} ${old} old.`;
  });
  if (!failed && at.heard) said.push(`The server last answered ${span(now - Date.parse(at.heard))} ago.`);
  if (said.length) p.append(make("span", "w21-ages", said.join(" ")));
  return p;
}

/** The seven stages as one line, the furthest first. `count` gives the tickets of a stage. */
export function progress(model, count, go) {
  const bar = make("div", "w21-prog");
  const part = (stages, n, label, say, words) => {
    const b = btn("", "", () => go({ view: "breakdown", t: "", step: stages.flatMap((s) => liveSteps(s).filter((x) => x.id !== DROPPED).map((x) => x.id)).join(",") }));
    b.style.setProperty("flex", `${n} 0 0`);
    paint(b, stages[0].id);
    b.dataset.stage = stages.map((s) => s.id).join(" ");
    b.setAttribute("aria-label", `${label}: ${say}`);
    bar.append(tip(b, `${label}: ${words}`, true));
  };
  const unread = [...model.stages].reverse().filter((s) => s.unread), together = unread.reduce((n, s) => n + count(s), 0);
  for (const s of [...model.stages].reverse()) {
    if (s.unread) {
      if (s === unread[0] && together) part(unread, together, "Pull request open", "not read yet", "not read yet");
      continue;
    }
    const n = count(s);
    if (n) part([s], n, s.label, fmt(n), many(n, "ticket"));
  }
  return bar;
}

export function versionPick(model, go) {
  if (!model.version || !model.versions.length) return null;
  const options = model.versions.filter((v) => v.total || v.name === model.version.name).map((v) => [v.name, `${versionName(v)} · ${fmt(v.done)} of ${fmt(v.total)} done`]);
  return pick("Version", options, model.version.name, (v) => go({ v }));
}

/**
 * The head of every view. `trail` is [[name, fn or null]], `sub` the nodes under the title.
 */
export function pageHead({ ui, go, trail, title, sub, tail, back, over }) {
  const head = make("header", "w21-head"), bar = make("div", "w21-bar1"), crumbs = make("nav", "w21-crumbs"), views = make("div", "w21-seg w21-views");
  crumbs.setAttribute("aria-label", "Where you are");
  if (back) crumbs.append(back);
  trail.forEach(([name, fn], i) => {
    if (i) crumbs.append(chev());
    crumbs.append(tip(fn && i < trail.length - 1 ? btn("", name, fn) : make("span", "w21-here", name), name));
  });
  views.setAttribute("role", "group");
  views.setAttribute("aria-label", "View");
  for (const [id, label] of STATUS_VIEWS) {
    const b = press(btn("", label, () => go({ view: id, t: "", sub: "" })), ui.view === id && !has(ui.t));
    b.dataset.stView = id;
    views.append(b);
  }
  bar.append(crumbs, views);
  const line = make("div", "w21-sub");
  line.append(...sub);
  head.append(bar, ...(over ? [make("p", "w21-goal", over)] : []), make("h1", "", title), line, ...tail);
  return head;
}
