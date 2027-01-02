// The Workflow view: the short version, the quality gates, one real change to follow, and the full chart. Names, order and ways back come from the one list of steps.
import { collectOpenPrs, fmt, isHoldTicket, isQueuedPr, link, make, many, prBucket, prLink } from "./status.js";
import { CLEAR } from "./status-breakdown.js";
import { btn, seg } from "./status-live.js";
import { GATES, STEPS, entry } from "./status-flow-list.js";
import { followBar, followed } from "./status-follow.js";
import { fullChart, shortVersion, turned } from "./status-chart.js";
import { gates } from "./status-gates.js";

const READY_STEPS = new Set(["todo/ready", "todo/signed", "todo/part", "todo/last"]);
const HOLD_STEPS = new Set(["todo/waits", "todo/held", "todo/locked", "agent/blocked"]);
/** What is counted live. at: the step, the box or the thing that can go wrong that shows the number. say: the number in words where a step shows it. steps: what Breakdown opens. */
export const STATES = [
  { id: "backlog", at: "ready.backlog", steps: ["todo/backlog"] },
  { id: "ready", at: "ready", say: (n) => many(n, "ticket"), steps: [...READY_STEPS] },
  { id: "build", at: "build", say: (n) => many(n, "ticket"), steps: ["agent/building"] },
  { id: "review", at: "read", say: (n) => `${fmt(n)} being reviewed`, steps: [] },
  { id: "upload", at: "upload", say: (n) => `${fmt(n)} not checked yet`, steps: ["wf/upload"] },
  { id: "checks", at: "checks", say: (n) => `${fmt(n)} ${n === 1 ? "runs" : "run"} now`, steps: ["wf/checks"] },
  { id: "passed", at: "merge", t: "Green, not handed in", why: "All checks are green. The code review and the judge found nothing before the upload, so the chief can hand it in.", say: (n) => `${fmt(n)} green, not handed in`, steps: ["wf/passed"] },
  { id: "queue", at: "merge", t: "Handed in", why: "The merge service looks at it every 4 minutes.", say: (n) => `${fmt(n)} handed in`, steps: ["wf/queue"] },
  { id: "merged", at: "merge.main", steps: ["done/merged"] },
  { id: "full-ci", at: "full", say: (n) => `${fmt(n)} ${n === 1 ? "runs" : "run"} now`, steps: [] },
  { id: "hold", at: "hold", steps: [...HOLD_STEPS, "wf/hold"] },
  { id: "finding", at: "finding", steps: [] },
  { id: "draft", at: "draft", steps: [] },
  { id: "operator", at: "approval", steps: ["wf/operator"] },
  { id: "red-check", at: "red", steps: ["wf/red-check"] },
  { id: "conflict", at: "clash", steps: ["wf/conflict"] },
  { id: "red-main", at: "redmain", steps: [] },
].map((s) => ({ t: entry(s.at).t, why: entry(s.at).d, ...s }));
const STATE_BY_ID = Object.fromEntries(STATES.map((s) => [s.id, s]));
const WORDS = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"];
export const INTRO = `From a ticket to your next update in ${WORDS[STEPS.length]} steps, with ${WORDS[GATES.length]} gates on the way.`;

/** The step that a click asked for, until the chart is drawn. */
let wanted = "";
let lastPop = "";

const srcBad = (model, id) => !!model.sources?.[id] && model.sources[id].state !== "ok";

function countFromStages(model, ids) {
  const map = new Map((model.stages ?? []).flatMap((s) => (s.steps ?? []).map((x) => [x.id, x])));
  let sum = 0;
  for (const id of ids) {
    const step = map.get(id);
    if (!step || step.count === null) return null;
    sum += step.count;
  }
  return sum;
}

function byBucket(prs) {
  const groups = { upload: [], checks: [], "red-check": [], conflict: [], passed: [], queue: [], operator: [], hold: [] };
  for (const p of prs) groups[prBucket(p)]?.push(p);
  return groups;
}

/** A held pull request stands under its held ticket; without one it counts by itself. */
function heldPrs(held, holdTickets) {
  const holdTicketKeys = new Set(holdTickets.map((t) => t.key));
  const holdPrsByTicket = new Map();
  const extraHoldPrs = [];
  for (const p of held) {
    if (p.ticket && holdTicketKeys.has(p.ticket)) {
      const list = holdPrsByTicket.get(p.ticket) ?? [];
      list.push(p);
      holdPrsByTicket.set(p.ticket, list);
    } else {
      extraHoldPrs.push(p);
    }
  }
  return { holdPrsByTicket, extraHoldPrs };
}

function mergedOf(model, noTickets) {
  const closedTickets = model.closed;
  const mergedTickets = Array.isArray(closedTickets) ? closedTickets.filter((t) => t.step === "done/merged") : [];
  const mergedCount = closedTickets === null || noTickets
    ? null
    : Array.isArray(closedTickets)
      ? mergedTickets.length
      : (model.counts?.done ?? countFromStages(model, ["done/merged"]));

  return { mergedTickets, mergedCount };
}

function readData(model) {
  const openTickets = model.tickets ?? [];
  const prs = collectOpenPrs(model), prsByBucket = byBucket(prs ?? []);
  const byStep = (set) => openTickets.filter((t) => set.has(t.step));
  const noTickets = srcBad(model, "jira") && srcBad(model, "db");
  const reviewBad = srcBad(model, "t3");
  const reviewTickets = openTickets.filter((t) => (t.sessions ?? []).some((s) => s.kind === "review"));
  const holdTickets = openTickets.filter(isHoldTicket);
  const { holdPrsByTicket, extraHoldPrs } = heldPrs(prsByBucket.hold, holdTickets);
  const holdUnread = prs === null || srcBad(model, "db");
  const { mergedTickets, mergedCount } = mergedOf(model, noTickets);
  const findingUnread = model.reviewFindings === null || srcBad(model, "db");
  const rawFindings = Array.isArray(model.reviewFindings) ? model.reviewFindings : [];
  const findingTicketsSeen = new Set(rawFindings.map((f) => f.ticket).filter(Boolean));
  const extraFixTickets = openTickets.filter((t) => t.step === "built/fix" && !findingTicketsSeen.has(t.key))
    .map((t) => ({ pr: null, repo: "", ticket: t.key, cause: null }));
  const findings = findingUnread ? [] : [...rawFindings, ...extraFixTickets];

  const mainCiUnread = model.mainCi === null;
  const fullRuns = mainCiUnread ? [] : (model.mainCi?.running ?? []);
  const redRuns = mainCiUnread ? [] : (model.mainCi?.red ?? []);
  const lastFullRun = mainCiUnread ? null : (model.mainCi?.last ?? null);

  const entry = (count, unit, extra = {}) => ({ count, unit, tickets: [], prs: [], extraPrs: [], prsByTicket: null, findings: [], runs: [], redRuns: [], lastRun: null, ...extra });
  const prEntry = (id) => entry(prs === null ? null : prsByBucket[id].length, "pull request", { prs: prsByBucket[id] });
  const ticketEntry = (list) => entry(noTickets ? null : list.length, "ticket", { tickets: list });
  const holdCount = holdTickets.length + extraHoldPrs.length;
  const holdUnit = extraHoldPrs.length && holdTickets.length ? "item" : extraHoldPrs.length ? "pull request" : "ticket";

  const items = {
    backlog: ticketEntry(byStep(new Set(["todo/backlog"]))),
    ready: ticketEntry(byStep(READY_STEPS)),
    build: ticketEntry(byStep(new Set(["agent/building"]))),
    review: entry(reviewBad ? null : reviewTickets.length, "ticket", { tickets: reviewTickets }),
    upload: prEntry("upload"),
    checks: prEntry("checks"),
    passed: prEntry("passed"),
    queue: prEntry("queue"),
    merged: entry(mergedCount, "ticket", { tickets: mergedTickets }),
    "full-ci": entry(mainCiUnread ? null : fullRuns.length, "run", { runs: fullRuns, lastRun: lastFullRun }),
    hold: entry(holdUnread ? null : holdCount, holdUnit, { tickets: holdTickets, extraPrs: extraHoldPrs, prsByTicket: holdPrsByTicket }),
    finding: entry(findingUnread ? null : findings.length, "finding", { findings }),
    conflict: prEntry("conflict"),
    draft: entry(prs === null ? null : prsByBucket.upload.filter((p) => p.draft).length, "pull request", { prs: prsByBucket.upload.filter((p) => p.draft) }),
    "red-check": prEntry("red-check"),
    operator: prEntry("operator"),
    "red-main": entry(mainCiUnread ? null : redRuns.length, "run", { redRuns }),
  };

  return { items, prs };
}

function expandBtn(total, unit, all, go) {
  return btn("w21-lnk", all ? "Show fewer" : `Show all ${many(total, unit)}`, () => go({ wa: all ? "" : "1" }));
}

function runLink(model, runId, label) {
  return link(model.prBase && runId ? `${model.prBase}/actions/runs/${runId}` : "", label);
}

function prPopRow(s, p, model, go) {
  const row = make("div", "w21-pop-item");
  row.append(prLink(model, p));
  if (p.draft) row.append(make("span", "w21-pop-tag", "Draft"));
  if (s.id === "queue") {
    const ciTag = p.ci === "green" ? "Checks passed" : p.ci === "running" ? "Checks running" : p.ci === "none" ? "No checks yet" : "Checks unknown";
    row.append(make("span", "w21-pop-tag", ciTag));
  } else if (isQueuedPr(p)) {
    row.append(make("span", "w21-pop-tag", "Handed in"));
  }
  if ((p.awaitingApproval || p.pullStep === "Waiting for you") && s.id !== "operator") row.append(make("span", "w21-pop-tag", "Waiting for your approval"));
  if (p.ticket) row.append(btn("w21-lnk", p.ticket, () => go({ t: p.ticket })));
  if (p.scope === "elsewhere") row.append(make("span", "w21-pop-tag", "Other version"));
  else if (p.scope === "unlinked") row.append(make("span", "w21-pop-tag", "Unlinked"));
  if (p.note && p.note !== "Also in the merge queue") row.append(make("span", "w21-pop-tag", p.note));
  return row;
}

function stateRows(s, d, model, go) {
  const rows = [];
  for (const p of d.prs) rows.push(prPopRow(s, p, model, go));
  for (const t of d.tickets) {
    const row = make("div", "w21-pop-item");
    row.append(btn("w21-lnk", `${t.key} · ${t.title}`, () => go({ t: t.key })));
    for (const p of d.prsByTicket?.get(t.key) ?? []) row.append(prLink(model, p));
    if (s.id === "review") {
      const rev = (t.sessions ?? []).filter((x) => x.kind === "review");
      if (rev.length) row.append(make("span", "w21-pop-tag", rev.map((x) => x.role || "review").join(", ")));
    }
    rows.push(row);
  }
  for (const p of d.extraPrs) rows.push(prPopRow(s, p, model, go));
  for (const f of d.findings) {
    const row = make("div", "w21-pop-item");
    if (f.pr) row.append(prLink(model, { repo: f.repo, number: f.pr }));
    if (f.ticket) row.append(btn("w21-lnk", f.ticket, () => go({ t: f.ticket })));
    if (f.cause) row.append(make("span", "w21-pop-tag", f.cause));
    rows.push(row);
  }
  for (const r of d.runs) {
    const row = make("div", "w21-pop-item");
    row.append(runLink(model, r.id, r.id ? `Run #${r.id}` : r.workflow));
    row.append(make("span", "w21-pop-tag", r.workflow), make("span", "w21-pop-tag", r.status.replaceAll("_", " ")));
    rows.push(row);
  }
  for (const r of d.redRuns) {
    const row = make("div", "w21-pop-item");
    row.append(runLink(model, r.runId, r.runId ? `Run #${r.runId}` : r.id || "Red main"));
    if (r.workflow) row.append(make("span", "w21-pop-tag", r.workflow));
    if (r.commit) row.append(make("span", "w21-pop-tag", r.commit));
    if (r.checks?.length) row.append(make("span", "", r.checks.join(", ")));
    rows.push(row);
  }
  return rows;
}

function detailItems(s, d, model, ui, go) {
  const list = make("div", "w21-pop-list");
  const all = ui.wa === "1";
  const rows = stateRows(s, d, model, go);
  for (const row of all ? rows : rows.slice(0, 12)) list.append(row);
  if (rows.length > 12) list.append(expandBtn(rows.length, d.unit, all, go));
  return list;
}

function unreadReason(s, model) {
  if (s.id === "review") return "Live sessions cannot be read here.";
  if (s.id === "finding") return "The state database cannot be read here.";
  if (s.id === "full-ci" || s.id === "red-main") return "The main-branch CI record could not be read here.";
  if (s.id === "merged" && model.closed === null) return "The merged tickets are still being read.";
  if (srcBad(model, "jira") && srcBad(model, "db")) return "The ticket sources could not be read here.";
  if (model.sources?.github?.state === "reading") return "The open pull requests are still being read.";
  return "Its record could not be read here.";
}

function placePopover(pop, at, stage, id) {
  const fresh = id !== lastPop;
  lastPop = id;
  if (typeof requestAnimationFrame !== "function") return;
  requestAnimationFrame(() => {
    const pos = typeof getComputedStyle === "function" ? getComputedStyle(pop).position : "absolute";
    if (pos !== "absolute") {
      if (fresh) {
        pop.scrollIntoView?.({ block: "nearest" });
        pop.focus?.({ preventScroll: true });
      }
      return;
    }
    if (!at?.getBoundingClientRect || !stage.getBoundingClientRect) {
      pop.style.setProperty("top", "8px");
      pop.style.setProperty("left", "8px");
      pop.classList.add("w21-placed");
      return;
    }
    const a = at.getBoundingClientRect();
    const box = stage.getBoundingClientRect();
    pop.style.setProperty("top", `${Math.max(0, a.bottom - box.top + 8)}px`);
    pop.style.setProperty("left", `${Math.max(0, Math.min(a.left - box.left - 40, box.width - pop.offsetWidth))}px`);
    pop.classList.add("w21-placed");
    if (fresh) pop.scrollIntoView?.({ block: "nearest" });
  });
}

function renderDetail(s, d, model, ui, go) {
  const box = make("div", "w21-sd");
  box.append(make("p", "", s.why));
  if (d.count === null) {
    box.append(make("div", "w21-lbl", unreadReason(s, model)));
  } else {
    box.append(make("div", "w21-lbl", `Now · ${many(d.count, d.unit)}`));
    const rows = detailItems(s, d, model, ui, go);
    box.append(rows.children.length ? rows : make("div", "w21-lbl", "Nothing stands here right now."));
    if (s.id === "full-ci" && d.lastRun) {
      const outcome = d.lastRun.conclusion || d.lastRun.status;
      box.append(make("div", "w21-lbl", `Last recorded full run: ${outcome.replaceAll("_", " ")} (${d.lastRun.workflow}).`));
    }
  }
  const actions = make("div", "w21-sdr");
  if (s.steps.length) actions.append(btn("w21-chip", "Open in Breakdown", () => go({ ...CLEAR, view: "breakdown", step: s.steps.join(",") })));
  if (s.id === "review") actions.append(btn("w21-chip", "Open in Live", () => go({ view: "live", step: "" })));
  if (actions.children.length) box.append(actions);
  return box;
}

function popover(s, data, model, ui, go) {
  const pop = make("div", "w21-spop"), close = btn("w21-x", "×", () => go({ wn: "", wa: "" }));
  pop.dataset.detail = s.id;
  pop.tabIndex = -1;
  pop.setAttribute("role", "region");
  pop.setAttribute("aria-label", s.t);
  close.setAttribute("aria-label", "Close");
  pop.append(close, make("b", "", s.t), renderDetail(s, data.items[s.id], model, ui, go));
  return pop;
}

/** Which number stands where. A step always says its number; a box and a thing that can go wrong only when something stands there. */
function numbers(data, model) {
  const lives = Object.fromEntries(STEPS.map((s) => [s.id, []])), at = {}, counts = {};
  for (const s of STATES) {
    const { count } = data.items[s.id], live = { id: s.id, ...(count === null ? { text: "–", why: unreadReason(s, model) } : {}) };
    counts[s.id] = count;
    if (s.say) lives[s.at].push({ text: count === null ? "" : s.say(count), ...live });
    else if (count !== 0) at[s.at] = { text: s.id === "merged" && count ? many(count, "ticket") : `${count && fmt(count)} now`, ...live };
  }
  return { lives, at, counts };
}

/** The times that are measured in the project that is shown. */
function measured(model) {
  const c = model.prChecks, s = model.shipped;
  return {
    ...(c ? { checks: `Half are done in ${many(c.minutes, "minute")}, nine of ten in ${c.within}` } : {}),
    ...(s ? { merge: `From the upload to main: half in ${many(s.minutes, "minute")}, over ${many(s.changes, "change")} in 24 hours` } : {}),
  };
}

const heading = (title, text) => {
  const box = make("div");
  box.append(make("h3", "w21-gh", title), ...(text ? [make("p", "w21-gsub", text)] : []));
  return box;
};

function scrollTo(root) {
  const id = wanted;
  wanted = "";
  if (!id || typeof requestAnimationFrame !== "function") return;
  requestAnimationFrame(() => root.querySelector(`[data-step="${id}"]`)?.scrollIntoView?.({ block: "start", behavior: "smooth" }));
}

/** model.follow: what the picked change went through, as the server read it. */
export function workflow(model, ui, go) {
  const root = make("div", "w21-workflow w21-fv"), data = readData(model), { lives, at, counts } = numbers(data, model), change = ui.wf ? followed(model, ui.wf, model.follow) : null;
  const jump = (id) => {
    wanted = id;
    go({ wx: turned(id, ui, true), wn: "", wa: "" });
  };
  const show = (id) => go({ wn: ui.wn === id ? "" : id, wa: "" });
  const bar = make("div", "w21-way-bar");
  bar.append(heading("The full chart", "Solid lines go on, dashed lines come back. Boxes with thick sides are gates. Press a step to open or close it, and a number to see what stands there."),
    seg("How much to show", [["", "Major steps only"], ["all", "Everything"]], ui.wm === "all" ? "all" : "", (wm) => go({ wm, wx: "", wn: "", wa: "" })));
  const stage = make("div", "w21-kw");
  stage.append(...fullChart({ lives, at, long: measured(model), change, ui, go, show }));
  const picked = STATE_BY_ID[ui.wn], anchor = picked && stage.querySelector(`[data-id="${picked.id}"]`);
  if (anchor) {
    const pop = popover(picked, data, model, ui, go);
    stage.append(pop);
    placePopover(pop, anchor, stage, picked.id);
  } else {
    lastPop = "";
  }
  root.append(
    heading("The short version", data.prs ? "" : model.sources?.github?.state === "reading" ? "The open pull requests are still being read." : "The open pull requests cannot be read here."),
    shortVersion(lives, counts, change, jump),
    ...gates(model.prChecks, model.gateRuns, (id) => ({ count: counts[id], why: unreadReason(STATE_BY_ID[id], model), red: counts["red-check"] }), (id) => jump(STATE_BY_ID[id].at)),
    followBar(model, change, go), bar, stage,
  );
  scrollTo(root);
  return root;
}
