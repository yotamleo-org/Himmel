// The Workflow view: today's state chart with main line, side ways, live counts and clickable details.
import { collectOpenPrs, isHoldTicket, isQueuedPr, link, make, many, prBucket, prLink, span } from "./status.js";
import { CLEAR } from "./status-breakdown.js";
import { btn, fmt, pick, press, seg, swatch, tint, tip } from "./status-live.js";

const openBreakdown = (go, step) => go({ ...CLEAR, view: "breakdown", step });

const NS = "http://www.w3.org/2000/svg";
const LOOKS = [["all", "Whole chain"], ["main", "Main line"], ["lanes", "By short step"], ["built", "How built"]];
const KINDS = {
  rep: ["Reported", "Live tickets, pull requests or runs are counted here.", "None."],
  code: ["In the code, not reported", "Part of today’s flow, not reported by the model yet.", "None."],
};
const PLACES = {
  local: "Local machine",
  worktree: "Worktree",
  host: "Test host",
  ci: "CI runner",
  github: "GitHub",
};
const READY_STEPS = new Set(["todo/ready", "todo/signed", "todo/part", "todo/last"]);
const HOLD_STEPS = new Set(["todo/waits", "todo/held", "todo/locked", "agent/blocked"]);
const READY_LIST = [...READY_STEPS];
const HOLD_LIST = [...HOLD_STEPS, "wf/hold"];
const STAGES = [
  { id: "todo", label: "To do", gate: "Ready to start", gateWhy: "A worker takes one ticket in its own worktree.", step: ["todo/backlog", ...READY_LIST, ...HOLD_LIST].join(",") },
  { id: "agent", label: "Building", gate: "Tests & proof pass", gateWhy: "The change has a test that fails before and passes after, plus end-to-end proof.", step: "agent/building" },
  { id: "built", label: "Reviewing", gate: "Reader & judge clean", gateWhy: "A read-only reader from another model family and a read-only judge find nothing left to fix.", step: "", openStage: true },
  { id: "review", label: "Pull request", gate: "No conflicts", gateWhy: "The branch is pushed, opened as a pull request and merges cleanly with main.", step: "wf/upload,wf/conflict" },
  { id: "checks", label: "PR checks", gate: "Checks green", gateWhy: "Safety scans, lint and affected tests in pr.yml all pass.", step: "wf/checks,wf/red-check" },
  { id: "go", label: "Ready to merge", gate: "Auto-merged", gateWhy: "Green pull requests enter the merge queue; outside or robot changes wait for your approval.", step: "wf/passed,wf/queue,wf/operator" },
  { id: "done", label: "On main", gate: "Full run green", gateWhy: "The full suite runs on main after every tenth merge and nightly.", step: "done/merged" },
];
const STATES = [
  { id: "backlog", t: "Backlog", c: "todo", col: 0, row: 0, reported: true, who: ["Chief"], where: ["local"], steps: ["todo/backlog"], why: "Not pulled into active work yet.", back: [] },
  { id: "ready", t: "Ready to start", c: "todo", col: 0, row: 1, reported: true, who: ["Chief"], where: ["local"], steps: READY_LIST, why: "Ready for one worker to take in its own copy of the code.", back: [] },
  { id: "build", t: "Build and prove", c: "agent", col: 0, row: 2, reported: true, who: ["Worker"], where: ["worktree", "host"], steps: ["agent/building"], why: "One worker owns the ticket in its own worktree, writes a test that fails before and passes after, runs the proof on a test machine and shows it works end to end.", back: [] },
  { id: "review", t: "Reader and judge", c: "built", col: 0, row: 3, reported: true, who: ["Reader", "Judge"], where: ["worktree"], steps: [], why: "Two read-only sub-agents run side by side: a reader from another model family checks the diff, and a judge checks the change and its proof against the ticket.", back: [] },
  { id: "upload", t: "Pull request opened", c: "review", col: 0, row: 4, reported: true, who: ["Worker"], where: ["github"], steps: ["wf/upload"], why: "The worker pushes the branch, opens the pull request and runs gh pr merge --squash --auto.", back: [] },
  { id: "checks", t: "PR checks", c: "checks", col: 0, row: 5, reported: true, who: ["GitHub Actions"], where: ["ci"], steps: ["wf/checks"], why: "pr.yml runs three safety scans (secret-scan, leak-classes, security-scan), lint on the changed lines and the affected tests for the changed files.", back: [] },
  { id: "passed", t: "Checks passed", c: "go", col: 0, row: 6, reported: true, who: ["GitHub"], where: ["github"], steps: ["wf/passed"], why: "All pull request checks passed and the pull request is not yet in the merge queue.", back: [] },
  { id: "queue", t: "Merge queue", c: "go", col: 0, row: 7, reported: true, who: ["GitHub"], where: ["github"], steps: ["wf/queue"], why: "Pull requests queued in merge-when-green or with auto-merge armed wait here to squash-merge into main.", back: [] },
  { id: "merged", t: "Merged on main", c: "done", col: 0, row: 8, reported: true, who: ["GitHub"], where: ["github"], steps: ["done/merged"], why: "Squash-merged into main and the ticket is done.", back: [] },
  { id: "full-ci", t: "Full test run on main", c: "done", col: 0, row: 9, reported: true, who: ["GitHub Actions"], where: ["ci"], steps: [], why: "main-full.yml runs the full ci.yml test suite on main after every tenth merge and once a night if main moved. A new version is tagged only where a full run passed.", back: [] },
  { id: "hold", t: "On hold", c: "todo", col: 1, row: 1, reported: true, who: ["Chief"], where: ["local"], steps: HOLD_LIST, why: "Waiting on another ticket, a file held by another worker, a blocked start or a hold on the ticket or pull request.", back: [["ready", "the blocker merges or the hold lifts"]] },
  { id: "finding", t: "Review finding", c: "built", col: 1, row: 3, reported: true, who: ["Worker", "Reader"], where: ["worktree"], steps: [], why: "The reader or judge found a problem. The worker fixes it, checks again and sends the fix back to the one who found it.", back: [["review", "fixed and re-checked"]] },
  { id: "conflict", t: "Conflict with main", c: "review", col: 1, row: 4, reported: true, bad: true, who: ["Worker"], where: ["worktree"], steps: ["wf/conflict"], why: "Main changed the same lines. The worker merges main in, resolves the conflict and checks run again.", back: [["checks", "conflicts resolved and pushed"]] },
  { id: "red-check", t: "Red check", c: "checks", col: 1, row: 5, reported: true, bad: true, who: ["Worker"], where: ["worktree"], steps: ["wf/red-check"], why: "A safety scan, lint or test check failed. The worker fixes the cause, pushes a new commit and PR checks run again.", back: [["checks", "fix pushed"]] },
  { id: "operator", t: "Waiting for the operator", c: "go", col: 1, row: 6, reported: true, who: ["You"], where: ["github"], steps: ["wf/operator"], why: "Only a change from outside or from a robot account waits for your approval before merging.", back: [["passed", "approved"]] },
  { id: "red-main", t: "Red main", c: "done", col: 1, row: 9, reported: true, bad: true, who: ["Worker"], where: ["worktree"], steps: [], why: "The full test run on main failed. One worker is put on the repair while other green pull requests keep merging; the repair PR re-runs the full suite on main.", back: [["full-ci", "repair pull request merged"]] },
];
const STATE_BY_ID = Object.fromEntries(STATES.map((s) => [s.id, s]));
const STAGE_BY_ID = Object.fromEntries(STAGES.map((s) => [s.id, s]));
const ROLES = [
  ["Worker", "Owns one ticket in its own worktree until it is on main.", ["Writes the change with a test that fails before and passes after", "Runs the proof on a test machine and shows it works end to end", "Fixes findings, pushes, opens the pull request and arms auto-merge"]],
  ["Reader", "Read-only sub-agent from another model family.", ["Reads the diff for faults and edits nothing", "Checks the worker’s fix when something was found"]],
  ["Judge", "Read-only sub-agent alongside the reader.", ["Checks whether the change does what the ticket asks and the proof shows it"]],
  ["GitHub Actions", "Automatic checks on pull requests and on main.", ["Runs three safety scans, lint and affected tests in pr.yml", "Runs the full test suite on main after every tenth merge and nightly"]],
  ["You", "Decide what only you can decide.", ["Approve pull requests from outside authors or robot accounts", "Answer what is under Needs you"]],
];

const localUi = { wv: "all", wn: "", ws: "", wk: "", ww: "", wp: "", wa: "" };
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

function readData(model) {
  const openTickets = model.tickets ?? [];
  const closedTickets = model.closed;
  const prs = collectOpenPrs(model);
  const prsByBucket = { upload: [], checks: [], "red-check": [], conflict: [], passed: [], queue: [], operator: [], hold: [] };
  if (prs) {
    for (const p of prs) {
      const bucket = prBucket(p);
      if (bucket && prsByBucket[bucket]) prsByBucket[bucket].push(p);
    }
  }
  const byStep = (set) => openTickets.filter((t) => set.has(t.step));
  const noTickets = srcBad(model, "jira") && srcBad(model, "db");
  const reviewBad = srcBad(model, "t3");
  const reviewTickets = openTickets.filter((t) => (t.sessions ?? []).some((s) => s.kind === "review"));
  const holdTickets = openTickets.filter(isHoldTicket);
  const holdTicketKeys = new Set(holdTickets.map((t) => t.key));
  const holdPrsByTicket = new Map();
  const extraHoldPrs = [];
  for (const p of prsByBucket.hold) {
    if (p.ticket && holdTicketKeys.has(p.ticket)) {
      const list = holdPrsByTicket.get(p.ticket) ?? [];
      list.push(p);
      holdPrsByTicket.set(p.ticket, list);
    } else {
      extraHoldPrs.push(p);
    }
  }
  const holdUnread = prs === null || srcBad(model, "db");
  const mergedTickets = Array.isArray(closedTickets) ? closedTickets.filter((t) => t.step === "done/merged") : [];
  const mergedCount = closedTickets === null || noTickets
    ? null
    : Array.isArray(closedTickets)
      ? mergedTickets.length
      : (model.counts?.done ?? countFromStages(model, ["done/merged"]));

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
    "red-check": prEntry("red-check"),
    operator: prEntry("operator"),
    "red-main": entry(mainCiUnread ? null : redRuns.length, "run", { redRuns }),
  };

  const countLabel = (s) => {
    const d = items[s.id];
    if (!s.reported || d.count === null) return "–";
    return many(d.count, d.unit);
  };
  const stageTotal = (stageId) => {
    const mine = STATES.filter((s) => s.c === stageId && s.reported);
    if (!mine.length) return null;
    let total = 0;
    for (const s of mine) {
      const c = items[s.id].count;
      if (c === null) return null;
      total += c;
    }
    return total;
  };
  const kindOf = (s) => (s.reported ? "rep" : "code");
  return { items, prs, countLabel, stageTotal, kindOf };
}

function svgEl(tag, attrs = {}, text) {
  const el = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, String(v));
  if (text != null) el.textContent = text;
  return el;
}

function drawArrow(edges, d, head, cls = "pele-edge", label = null) {
  const g = svgEl("g", { class: cls });
  g.append(svgEl("path", { d }), svgEl("path", { class: "pele-marker", d: head }));
  if (label) {
    const t = svgEl("text", { class: "pele-edge-label", x: label.x, y: label.y, "text-anchor": label.anchor ?? "middle" }, label.text);
    g.append(t);
  }
  edges.append(g);
}

const arrowDown = (x, y) => `M${x},${y}L${x - 3.5},${y - 7}L${x + 3.5},${y - 7}Z`;
const arrowRight = (x, y) => `M${x},${y}L${x - 7},${y - 3.5}L${x - 7},${y + 3.5}Z`;
const arrowLeft = (x, y) => `M${x},${y}L${x + 7},${y - 3.5}L${x + 7},${y + 3.5}Z`;

function subLine(s) {
  const who = s.who.join(", ");
  const where = s.where.map((p) => PLACES[p]).filter((p) => p !== who).slice(0, 1).join(", ");
  return [who, where].filter(Boolean).join(" · ");
}

function drawNode(nodesG, s, x, y, w, h, data, ui, fits, choose) {
  const kind = data.kindOf(s);
  const countText = data.countLabel(s);
  const g = svgEl("g", {
    class: `pele-node w21-k-${kind}${ui.wn === s.id ? " w21-on" : ""}${fits(s) ? "" : " w21-dim"}`,
    transform: `translate(${x},${y})`,
    tabindex: "0",
    role: "button",
    "aria-label": `${s.t}, ${kind === "rep" ? countText : KINDS[kind][0]}`,
  });
  g.dataset.id = s.id;
  if (s.bad) g.dataset.bad = "1";
  tint(g, s.c);
  g.append(svgEl("rect", { class: "pele-r", x: 0, y: 0, width: w, height: h, rx: 6 }));
  const txt = svgEl("text", { class: "pele-label", "text-anchor": "middle" });
  txt.append(
    svgEl("tspan", { class: "w21-cnt", x: w / 2, y: 21 }, countText),
    svgEl("tspan", { class: "w21-ttl", x: w / 2, y: 43 }, s.t),
    svgEl("tspan", { class: "w21-mk", x: w / 2, y: 62 }, subLine(s)),
  );
  g.append(txt);
  g.addEventListener("click", () => choose(s.id));
  g.addEventListener("keydown", (ev) => {
    if (ev.key === "Enter" || ev.key === " ") {
      ev.preventDefault();
      choose(s.id);
    }
  });
  nodesG.append(g);
}

function drawChart(look, data, ui, fits, choose) {
  const isMain = look === "main";
  const NW = 180;
  const NH = 74;
  const ROW = isMain ? 102 : 110;
  const PAD = isMain ? 16 : 36;
  const W = isMain ? 260 : 424;
  const leftX = isMain ? 40 : 6;
  const rightX = 238;
  const cx = leftX + NW / 2;
  const H = PAD + 9 * ROW + NH + 18;
  const rowY = (r) => PAD + r * ROW;

  const host = make("div", "w21-pc");
  const svg = svgEl("svg", {
    class: `pele pele-flowchart ${isMain ? "pele-root-main" : "pele-root"}`,
    viewBox: `0 0 ${W} ${H}`,
    role: "graphics-document document",
    "aria-roledescription": "flowchart",
  });
  svg.style.setProperty("width", "100%");
  svg.style.setProperty("max-width", `${isMain ? 320 : 520}px`);

  if (!isMain) {
    const heads = svgEl("g", { class: "w21-ch-heads" });
    heads.append(
      svgEl("text", { x: cx, y: 18, "text-anchor": "middle" }, "Main line"),
      svgEl("text", { x: rightX + NW / 2, y: 18, "text-anchor": "middle" }, "Side ways"),
    );
    svg.append(heads);
  }

  const edges = svgEl("g", { class: "pele-edges" });
  const mainLabels = { 5: "green", 6: "queued", 7: "auto-merge", 8: "10th / night" };
  for (let r = 0; r < 9; r++) {
    const y1 = rowY(r) + NH;
    const y2 = rowY(r + 1);
    const lbl = mainLabels[r] ? { x: cx + 8, y: (y1 + y2) / 2 + 3, anchor: "start", text: mainLabels[r] } : null;
    drawArrow(edges, `M${cx},${y1}L${cx},${y2 - 5}`, arrowDown(cx, y2), "pele-edge", lbl);
  }

  if (!isMain) {
    const x1 = leftX + NW;
    const x2 = rightX;
    const midX = (x1 + x2) / 2;
    const sidePairs = [
      [1, "blocked", "cleared", false],
      [3, "finding", "fixed", false],
      [5, "fails", "re-pushed", true],
      [6, "outside", "approved", false],
      [9, "main red", "repair", true],
    ];
    for (const [r, fwd, back, bad] of sidePairs) {
      const y = rowY(r);
      const yFwd = y + 24;
      const yBack = y + 52;
      drawArrow(edges, `M${x1},${yFwd}L${x2 - 5},${yFwd}`, arrowRight(x2, yFwd), bad ? "pele-edge w21-edge-bad" : "pele-edge", { x: midX, y: yFwd - 5, text: fwd });
      drawArrow(edges, `M${x2},${yBack}L${x1 + 5},${yBack}`, arrowLeft(x1, yBack), "pele-edge w21-edge-back", { x: midX, y: yBack + 13, text: back });
    }
    const yBuild = rowY(2) + 14;
    const yHoldBot = rowY(1) + NH;
    const holdCx = rightX + NW / 2;
    drawArrow(edges, `M${x1},${yBuild}C${midX + 14},${yBuild} ${holdCx},${yBuild} ${holdCx},${yHoldBot + 5}`, `M${holdCx},${yHoldBot}L${holdCx - 3.5},${yHoldBot + 7}L${holdCx + 3.5},${yHoldBot + 7}Z`, "pele-edge w21-edge-back");

    const yUp = rowY(4) + 37;
    drawArrow(edges, `M${x1},${yUp}L${x2 - 5},${yUp}`, arrowRight(x2, yUp), "pele-edge w21-edge-bad", { x: midX, y: yUp - 6, text: "conflict" });
    const yConfBot = rowY(4) + NH;
    const yChkTop = rowY(5) + 10;
    const yMid45 = yConfBot + 19;
    drawArrow(edges, `M${holdCx},${yConfBot}C${holdCx},${yMid45} ${midX + 8},${yMid45} ${x1 + 5},${yChkTop}`, arrowLeft(x1, yChkTop), "pele-edge w21-edge-back", { x: midX + 30, y: yMid45 - 4, text: "resolved" });
  }

  const nodesG = svgEl("g", { class: "pele-nodes" });
  const visible = isMain ? STATES.filter((s) => s.col === 0) : STATES;
  for (const s of visible) {
    const x = s.col === 0 ? leftX : rightX;
    drawNode(nodesG, s, x, rowY(s.row), NW, NH, data, ui, fits, choose);
  }
  svg.append(edges, nodesG);
  host.append(svg);
  return host;
}

const took = (s) => (s ? `From upload to merged: typically ${span(s.minutes * 60_000)}, over ${many(s.changes, "change")} merged in the last 24 hours.` : "");

function expandBtn(total, unit, all, go) {
  return btn("w21-lnk", all ? "Show fewer" : `Show all ${many(total, unit)}`, () => go({ wa: all ? "" : "1" }));
}

function runLink(model, runId, label) {
  return link(model.prBase && runId ? `${model.prBase}/actions/runs/${runId}` : "", label);
}

function prPopRow(s, p, model, go, tag) {
  const row = make("div", "w21-pop-item");
  row.append(prLink(model, p));
  if (tag) row.append(make("span", "w21-pop-tag", tag));
  if (p.draft) row.append(make("span", "w21-pop-tag", "Draft"));
  if (s.id === "queue") {
    const ciTag = p.ci === "green" ? "Checks passed" : p.ci === "running" ? "Checks running" : p.ci === "none" ? "No checks yet" : "Checks unknown";
    row.append(make("span", "w21-pop-tag", ciTag));
  } else if (isQueuedPr(p)) {
    row.append(make("span", "w21-pop-tag", "In merge queue"));
  }
  if ((p.awaitingApproval || p.pullStep === "Waiting for you") && s.id !== "operator") row.append(make("span", "w21-pop-tag", "Waiting for your approval"));
  if (p.ticket) row.append(btn("w21-lnk", p.ticket, () => go({ t: p.ticket })));
  if (p.scope === "elsewhere") row.append(make("span", "w21-pop-tag", "Other version"));
  else if (p.scope === "unlinked") row.append(make("span", "w21-pop-tag", "Unlinked"));
  if (p.note && p.note !== "Also in the merge queue") row.append(make("span", "w21-pop-tag", p.note));
  return row;
}

function stateRows(s, d, model, go, stateTag = "") {
  const rows = [];
  for (const p of d.prs) rows.push(prPopRow(s, p, model, go, stateTag));
  for (const t of d.tickets) {
    const row = make("div", "w21-pop-item");
    if (stateTag) row.append(make("span", "w21-pop-tag", stateTag));
    row.append(btn("w21-lnk", `${t.key} · ${t.title}`, () => go({ t: t.key })));
    for (const p of d.prsByTicket?.get(t.key) ?? []) row.append(prLink(model, p));
    if (s.id === "review") {
      const rev = (t.sessions ?? []).filter((x) => x.kind === "review");
      if (rev.length) row.append(make("span", "w21-pop-tag", rev.map((x) => x.role || "review").join(", ")));
    }
    rows.push(row);
  }
  for (const p of d.extraPrs) rows.push(prPopRow(s, p, model, go, stateTag));
  for (const f of d.findings) {
    const row = make("div", "w21-pop-item");
    if (stateTag) row.append(make("span", "w21-pop-tag", stateTag));
    if (f.pr) row.append(prLink(model, { repo: f.repo, number: f.pr }));
    if (f.ticket) row.append(btn("w21-lnk", f.ticket, () => go({ t: f.ticket })));
    if (f.cause) row.append(make("span", "w21-pop-tag", f.cause));
    rows.push(row);
  }
  for (const r of d.runs) {
    const row = make("div", "w21-pop-item");
    if (stateTag) row.append(make("span", "w21-pop-tag", stateTag));
    row.append(runLink(model, r.id, r.id ? `Run #${r.id}` : r.workflow));
    row.append(make("span", "w21-pop-tag", r.workflow), make("span", "w21-pop-tag", r.status.replaceAll("_", " ")));
    rows.push(row);
  }
  for (const r of d.redRuns) {
    const row = make("div", "w21-pop-item");
    if (stateTag) row.append(make("span", "w21-pop-tag", stateTag));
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

function renderDetail(s, data, model, ui, go) {
  const box = make("div", "w21-sd");
  const d = data.items[s.id];
  const by = [s.who.join(", "), s.where.map((p) => PLACES[p]).join(", ")].filter(Boolean).join(" · ");
  box.append(make("p", "", s.why));
  if (by) box.append(make("div", "w21-kcm", by));
  if (d.count === null) {
    box.append(make("div", "w21-lbl", unreadReason(s, model)));
  } else {
    box.append(make("div", "w21-lbl", `Live now · ${data.countLabel(s)}`));
    const itemsEl = detailItems(s, d, model, ui, go);
    if (itemsEl.children.length) box.append(itemsEl);
    else box.append(make("div", "w21-lbl", "Nothing stands in this state right now."));
    if (s.id === "full-ci" && d.lastRun) {
      const outcome = d.lastRun.conclusion || d.lastRun.status;
      box.append(make("div", "w21-lbl", `Last recorded full run: ${outcome.replaceAll("_", " ")} (${d.lastRun.workflow}).`));
    }
  }
  if ((s.id === "passed" || s.id === "queue" || s.id === "merged") && model.shipped) {
    box.append(make("div", "w21-took", took(model.shipped)));
  }
  const actions = make("div", "w21-sdr");
  if (s.steps.length) actions.append(btn("w21-chip", "Open in Breakdown", () => openBreakdown(go, s.steps.join(","))));
  if (s.id === "review") actions.append(btn("w21-chip", "Open in Live", () => go({ view: "live", step: "" })));
  if (actions.children.length) box.append(actions);
  if (s.back.length) {
    box.append(make("div", "w21-lbl", "Goes back"));
    for (const [to, why] of s.back) box.append(make("div", "w21-ilt", `To “${STATE_BY_ID[to]?.t ?? to}”: ${why}`));
  }
  return box;
}

function renderStageDetail(st, data, model, ui, go) {
  const box = make("div", "w21-sd");
  const mine = STATES.filter((s) => s.c === st.id);
  const total = data.stageTotal(st.id);
  box.append(make("p", "", st.gateWhy));
  if (total === null) {
    box.append(make("div", "w21-lbl", "Some records for this step could not be read here."));
  } else {
    box.append(make("div", "w21-lbl", `Live now · ${many(total, "item")}`));
    const list = make("div", "w21-pop-list");
    const rows = mine.flatMap((s) => stateRows(s, data.items[s.id], model, go, s.t));
    const all = ui.wa === "1";
    for (const row of all ? rows : rows.slice(0, 12)) list.append(row);
    if (rows.length > 12) list.append(expandBtn(rows.length, "item", all, go));
    if (list.children.length) box.append(list);
    else box.append(make("div", "w21-lbl", "Nothing stands in this step right now."));
  }
  const actions = make("div", "w21-sdr");
  if (st.id === "built") actions.append(btn("w21-chip", "Open in Live", () => go({ view: "live", step: "" })));
  if (st.id === "done") actions.append(btn("w21-chip", "Open merged tickets in Breakdown", () => openBreakdown(go, "done/merged")));
  if (actions.children.length) box.append(actions);
  return box;
}

function renderCard(s, data, ui, fits, choose) {
  const kind = data.kindOf(s);
  const b = tint(press(btn(`w21-kc w21-k-${kind}${fits(s) ? "" : " w21-dim"}`, "", () => choose(s.id)), ui.wn === s.id), s.c);
  b.dataset.k = s.id;
  if (s.bad) b.dataset.bad = "1";
  if (s.steps[0]) b.dataset.step = s.steps[0];
  b.append(make("span", "w21-kcn", data.countLabel(s)), make("span", "w21-kct", s.t));
  const by = subLine(s);
  if (by) b.append(make("span", "w21-kcm", by));
  for (const [to] of s.back) b.append(make("span", "w21-kcb", `↩ ${STATE_BY_ID[to]?.t ?? to}`));
  return b;
}

function openStage(st, data, ui, go) {
  const doneHasCi = st.id === "done" && ((data.items["full-ci"].count ?? 0) > 0 || (data.items["red-main"].count ?? 0) > 0);
  if (st.openStage || doneHasCi) go({ ws: ui.ws === st.id ? "" : st.id, wn: "", wa: "" });
  else if (st.step) openBreakdown(go, st.step);
  else go({ view: "live", zoom: st.id, step: "" });
}

function renderShortStrip(data, ui, go) {
  const strip = make("div", "w21-wfs");
  for (let i = 0; i < STAGES.length; i++) {
    const st = STAGES[i];
    const total = data.stageTotal(st.id);
    const b = tint(tip(btn("w21-st", "", () => openStage(st, data, ui, go)), `Open “${st.label}”.`), st.id);
    const l = make("span", "w21-l");
    l.append(swatch(st.id), st.label);
    b.dataset.stage = st.id;
    b.append(l, make("b", "", total === null ? "–" : fmt(total)));
    strip.append(b);
    if (i < STAGES.length - 1) strip.append(tip(make("span", "w21-gate", st.gate), st.gateWhy));
  }
  return strip;
}

function renderBar(data, ui, go, look) {
  const bar = make("div", "w21-wfbar");
  const legend = make("div", "w21-wfsum");
  bar.append(
    make("div", "w21-wfh", `Every state · ${STATES.length} states of one change`),
    seg("Look", LOOKS, look, (v) => go({ wv: v, wn: "", ws: "", wa: "" })),
  );
  legend.append(make("span", "w21-lbl", "Show only"));
  for (const [kind, [label, why]] of Object.entries(KINDS)) {
    const n = STATES.filter((s) => data.kindOf(s) === kind).length;
    const b = tip(press(btn("w21-chip", "", () => go({ wk: ui.wk === kind ? "" : kind })), ui.wk === kind), why);
    b.append(make("i", `w21-kd w21-k-${kind}`), `${label} · ${n}`);
    legend.append(b);
  }
  const whos = [...new Set(STATES.flatMap((s) => s.who))];
  const field = (label, options, value, fn) => {
    const f = make("label", "w21-field");
    f.append(make("span", "w21-lbl", label), pick(label, options, value ?? "", fn));
    return f;
  };
  legend.append(
    field("Who does it", [["", "Anyone"], ...whos.map((w) => [w, w])], ui.ww, (v) => go({ ww: v })),
    field("Where it runs", [["", "Anywhere"], ...Object.entries(PLACES)], ui.wp, (v) => go({ wp: v })),
  );
  return [bar, legend];
}

function renderLanes(data, ui, go, fits, choose) {
  const out = [];
  for (const st of STAGES) {
    const mine = STATES.filter((s) => s.c === st.id);
    if (!mine.length) continue;
    const row = tint(make("div", "w21-lnr"), st.id);
    const total = data.stageTotal(st.id);
    const h = tip(btn("w21-lnh", "", () => openStage(st, data, ui, go)), `Open “${st.label}”.`);
    h.dataset.stage = st.id;
    h.append(make("b", "", st.label), make("span", "", total === null ? "–" : many(total, "item")), make("span", "w21-lnk", "Open"));
    const cards = make("div", "w21-lnc");
    for (const s of mine) cards.append(renderCard(s, data, ui, fits, choose));
    row.append(h, cards);
    out.push(row);
  }
  return out;
}

function renderBuilt(data, ui, fits, choose) {
  const host = make("div", "w21-bd");
  for (const kind of ["rep", "code"]) {
    const [label, why, none] = KINDS[kind];
    const col = make("div", "w21-bdc");
    const h = tip(make("div", "w21-bdh"), why);
    const mine = STATES.filter((s) => data.kindOf(s) === kind);
    h.append(make("i", `w21-kd w21-k-${kind}`), make("b", "", label), make("span", "", fmt(mine.length)));
    col.append(h);
    if (!mine.length) col.append(make("div", "w21-none", none));
    for (const s of mine) col.append(renderCard(s, data, ui, fits, choose));
    host.append(col);
  }
  return [make("p", "w21-bdp", "States with live counts on the left; states not reported yet on the right."), host];
}

function renderRoles() {
  const box = make("div", "w21-aud");
  const grid = make("div", "w21-rolg");
  box.append(make("div", "w21-wfh", "Who does what"), grid);
  for (const [name, line, does] of ROLES) {
    const card = make("div", "w21-rol");
    const ul = make("ul");
    for (const text of does) ul.append(make("li", "", text));
    card.append(make("b", "", name), make("span", "w21-rll", line), ul);
    grid.append(card);
  }
  return box;
}

function statusNote(model, prs) {
  if (prs === null) {
    return model.sources?.github?.state === "reading"
      ? "The open pull requests are still being read."
      : "The open pull requests cannot be read here.";
  }
  if (!prs.length) return "No pull request is open now.";
  return `${many(prs.length, "open pull request")} ${prs.length === 1 ? "stands" : "stand"} in the chart now.`;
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
  });
}

function fill(root, model, ui, go) {
  const data = readData(model);
  const look = LOOKS.some(([id]) => id === ui.wv) ? ui.wv : "all";
  const fits = (s) => (!ui.wk || data.kindOf(s) === ui.wk) && (!ui.ww || s.who.includes(ui.ww)) && (!ui.wp || s.where.includes(ui.wp));
  const choose = (id) => go({ wn: ui.wn === id ? "" : id, ws: "", wa: "" });

  const strip = renderShortStrip(data, ui, go);
  const kids = [
    make("div", "w21-wfh", "The short version"),
    strip,
    ...renderBar(data, ui, go, look),
    make("div", "w21-wfnote", `${statusNote(model, data.prs)} Click any state to open its tickets, pull requests or runs.`),
  ];
  if (model.shipped) kids.push(make("div", "w21-took", took(model.shipped)));

  const stage = make("div", "w21-kw");
  stage.dataset.look = look;
  if (look === "lanes") {
    stage.append(...renderLanes(data, ui, go, fits, choose));
  } else if (look === "built") {
    stage.append(...renderBuilt(data, ui, fits, choose));
  } else {
    const chart = drawChart(look, data, ui, fits, choose);
    stage.append(chart);
    if (look === "main") stage.append(make("div", "w21-wfnote", "The 10 steps a change passes when nothing goes wrong. Switch to Whole chain to see all 6 side ways."));
  }

  const picked = STATE_BY_ID[ui.wn];
  const pickedStage = !picked ? STAGE_BY_ID[ui.ws] : null;
  if (picked) {
    const at = stage.querySelector(`[data-id="${picked.id}"], [data-k="${picked.id}"]`);
    if (at) {
      const pop = make("div", "w21-spop");
      const x = btn("w21-x", "×", () => go({ wn: "", ws: "", wa: "" }));
      pop.dataset.detail = picked.id;
      pop.tabIndex = -1;
      pop.setAttribute("role", "region");
      pop.setAttribute("aria-label", picked.t);
      x.setAttribute("aria-label", "Close");
      pop.append(x, make("b", "", picked.t), renderDetail(picked, data, model, ui, go));
      stage.append(pop);
      placePopover(pop, at, stage, picked.id);
    }
  } else if (pickedStage) {
    const at = stage.querySelector(`[data-stage="${pickedStage.id}"]`) ?? strip.querySelector(`[data-stage="${pickedStage.id}"]`);
    const pop = make("div", "w21-spop");
    const x = btn("w21-x", "×", () => go({ wn: "", ws: "", wa: "" }));
    pop.dataset.detail = `stage:${pickedStage.id}`;
    pop.tabIndex = -1;
    pop.setAttribute("role", "region");
    pop.setAttribute("aria-label", pickedStage.label);
    x.setAttribute("aria-label", "Close");
    pop.append(x, make("b", "", pickedStage.label), renderStageDetail(pickedStage, data, model, ui, go));
    stage.append(pop);
    placePopover(pop, at, stage, `stage:${pickedStage.id}`);
  } else {
    lastPop = "";
  }
  kids.push(stage, renderRoles());
  root.replaceChildren(...kids);
}

export function workflow(model, givenUi, givenGo) {
  const root = make("div", "w21-workflow w21-fv");
  if (givenUi !== undefined && typeof givenGo === "function") {
    fill(root, model, givenUi, givenGo);
    return root;
  }
  const state = givenUi ? { ...localUi, ...givenUi } : localUi;
  const go = (patch) => {
    if (typeof givenGo === "function" && ("view" in patch || "t" in patch || "step" in patch || "zoom" in patch)) {
      givenGo(patch);
      return;
    }
    Object.assign(state, patch);
    fill(root, model, state, go);
  };
  fill(root, model, state, go);
  return root;
}
