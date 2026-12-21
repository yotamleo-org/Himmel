import { esc } from "./render.js";

export const STATUS_VIEWS = [["breakdown", "Breakdown"], ["live", "Live"], ["waves", "Waves"], ["workflow", "Workflow"]];
export const STATUS_REFRESH_MS = 10_000;
export const WORKFLOW_MODES = [["chain", "Whole chain"], ["main", "Main line"], ["step", "By short step"]];

const age = (ms) => {
  const m = Math.floor(Math.max(0, Number(ms) || 0) / 60_000);
  return m < 1 ? "just now" : m < 120 ? `${m} min ago` : `${Math.floor(m / 60)} h ago`;
};
const seg = (attr, options, value, label) =>
  `<div class="st-seg" role="group" aria-label="${esc(label)}">${options.map(([id, text]) =>
    `<button type="button" class="st-btn" ${attr}="${esc(id)}" aria-pressed="${id === value}">${esc(text)}</button>`).join("")}</div>`;
const pill = (cls, text) => `<span class="pill ${cls}">${esc(text)}</span>`;
const prLabel = (pr) => (pr ? `${esc(pr.repo)}#${esc(pr.number)}${pr.draft ? " (draft)" : ""}` : "—");
const empty = (text) => `<p class="sub st-empty">${esc(text)}</p>`;
const table = (label, head, rows) =>
  `<div class="tw"><table class="tbl" aria-label="${esc(label)}"><thead><tr>${head.map((h) => `<th>${esc(h)}</th>`).join("")}</tr></thead><tbody>${rows.join("")}</tbody></table></div>`;

const holdChips = (holds) => holds.map((h) => pill(h.expired ? "fail" : "off", `${h.kind}${h.expired ? " · review due" : ""}`)).join(" ");

const sourceBanner = (m) => {
  const s = m.source;
  if (s.state === "error") return `<p class="sub st-note" data-source="error">${esc(s.reason || "the state database could not be read")}</p>`;
  const ing = s.lastIngest ? `Last complete ingest ${age(s.lastIngest.ageMs)}${s.stale ? " (stale)" : ""}.` : "No complete ingest is recorded yet (stale).";
  if (s.state === "ok") return `<p class="sub" data-source="ok">${esc(ing)}</p>`;
  return `<p class="sub st-note" data-source="${esc(s.state)}">${esc(/[.!?]$/.test(s.reason || "") ? s.reason : (s.reason || s.state) + ".")} ${esc(ing)}</p>`;
};

const bellPanel = (m) =>
  `<section class="card st-needs" data-panel="needs"><div class="card-h"><h3>Needs you</h3></div>` +
  (m.needs.items.length
    ? `<ul>${m.needs.items.map((i) => `<li data-need="${esc(i.kind)}">${esc(i.label)}</li>`).join("")}</ul>`
    : empty("Nothing needs you right now.")) + `</section>`;

function breakdown(m) {
  const max = Math.max(1, ...m.breakdown.stages.map((s) => s.count));
  const groups = m.breakdown.base.map((b) => `<div class="st-group" data-group="${esc(b.label)}"><b>${esc(b.count)}</b><span>${esc(b.label)}</span></div>`).join("");
  const bars = m.breakdown.stages.map((s) =>
    `<div class="st-bar" data-stage="${esc(s.id)}"><span class="st-bar-l">${esc(s.label)}</span>` +
    `<span class="st-bar-t"><i data-w="${Math.round((100 * s.count) / max)}"></i></span><b class="st-bar-n">${s.reported ? esc(s.count) : "–"}</b></div>`).join("");
  const rows = m.tickets.map((t) =>
    `<tr data-ticket="${esc(t.key)}"><td class="mono">${esc(t.key)}</td><td data-step="${esc(t.step)}">${esc(t.stepLabel)}</td><td>${prLabel(t.pr)}</td>` +
    `<td>${holdChips(t.holds)}</td></tr>`);
  return `<div class="st-groups">${groups}</div><div class="st-bars">${bars}</div>` +
    (m.tickets.length ? table("Tickets", ["Ticket", "Step", "Pull request", "Holds"], rows) : empty("No tickets recorded in the state database."));
}

function live(m) {
  const active = m.live.active.map((t) =>
    `<tr data-ticket="${esc(t.key)}"><td class="mono">${esc(t.key)}</td><td>${esc(t.role)}</td><td>${esc(t.stepLabel)}</td><td>${prLabel(t.pr)}</td></tr>`);
  const prs = m.live.prs.map((p) =>
    `<tr data-pr="${esc(p.repo)}#${esc(p.number)}"><td class="mono">${esc(p.repo)}#${esc(p.number)}</td><td>${esc(p.branch)}</td><td>${esc(p.ticket || "no ticket")}</td><td>${p.is_draft ? "draft" : "open"}</td></tr>`);
  const holds = m.live.holds.map((h) =>
    `<tr data-hold="${esc(h.ticket)}"><td class="mono">${esc(h.ticket)}</td><td>${esc(h.kind)}</td><td>${esc(h.reason)}</td><td>${esc(h.how)}</td><td>${h.expired ? pill("fail", "review due") : pill("ok", "active")}</td></tr>`);
  return `<section class="card"><h3>Working now</h3>${active.length ? table("Active tickets", ["Ticket", "Role", "Step", "Pull request"], active) : empty("No ticket is being worked on.")}</section>` +
    `<section class="card"><h3>Open pull requests</h3>${prs.length ? table("Open pull requests", ["Pull request", "Branch", "Ticket", "State"], prs) : empty("No open pull requests.")}</section>` +
    `<section class="card"><h3>Holds</h3>${holds.length ? table("Holds", ["Ticket", "Kind", "Reason", "How it is kept", "State"], holds) : empty("No active holds.")}</section>`;
}

function waves(m) {
  const w = m.waves;
  const cards = w.waves.map((x) =>
    `<section class="card st-wave" data-wave="${esc(x.doc)}"><h3>${esc(x.order)}. ${esc(x.doc)} ${x.blocked ? pill("fail", `blocked by ${x.held.length}`) : pill("ok", "clear")}</h3>` +
    `<p class="sub">${esc(x.repo)} · ${esc(x.total)} tickets · ${esc(x.inFlight)} in flight · ${esc(x.done)} done</p>` +
    (x.tickets.length ? `<ul>${x.tickets.map((t) => `<li data-ticket="${esc(t.key)}"><span class="mono">${esc(t.key)}</span> ${esc(t.step)}</li>`).join("")}</ul>` : "") + `</section>`).join("");
  const q = w.mergeQueue;
  const tracks = w.tracks.length
    ? table("Priority record", ["Track", "Priority", "Floor", "Merging"], w.tracks.map((t) =>
      `<tr data-track="${esc(t.id)}"><td>${esc(t.title)}</td><td>${esc(t.priority)}</td><td>${esc(t.floor_pct)}%</td><td>${t.blocked ? pill("fail", "held") : pill("ok", "open")}</td></tr>`))
    : "";
  return (cards || empty("No queue document is active.")) +
    `<section class="card" data-panel="capacity"><h3>Merge queue</h3><p class="sub">${esc(q.inFlight)} merging now · ${esc(q.intent)} waiting for test capacity · ${esc(q.unknown)} unsettled</p></section>` +
    (tracks ? `<section class="card"><h3>Priority record</h3>${tracks}</section>` : "");
}

function workflow(m, ui) {
  const stages = m.workflow.stages;
  const mode = WORKFLOW_MODES.some(([id]) => id === ui.mode) ? ui.mode : "chain";
  let body;
  if (mode === "step") {
    const rows = stages.flatMap((s) => s.subs.map((x) =>
      `<tr data-step="${esc(x.id)}"><td>${esc(s.label)}</td><td>${esc(x.label)}</td><td class="n">${x.reported ? esc(x.count) : "not reported"}</td><td class="mono">${esc(x.keys.join(", "))}</td></tr>`));
    body = table("Steps", ["Stage", "Short step", "Tickets", "Which"], rows);
  } else {
    const shown = mode === "main" ? stages.filter((s) => s.mainLine) : stages;
    body = `<ol class="st-chain" data-mode="${mode}">${shown.map((s) =>
      `<li class="st-node" data-stage="${esc(s.id)}"><div class="st-node-h"><b>${esc(s.label)}</b><span class="st-node-n">${s.reported ? esc(s.count) : "–"}</span></div>` +
      (mode === "chain" ? `<ul>${s.subs.map((x) => `<li data-step="${esc(x.id)}">${esc(x.label)} <b>${x.reported ? esc(x.count) : "–"}</b></li>`).join("")}</ul>` : "") +
      `<div class="st-gate" title="${esc(s.gateWhy)}">Gate: ${esc(s.gate)}</div></li>`).join("")}</ol>`;
  }
  return seg("data-st-mode", WORKFLOW_MODES, mode, "Workflow mode") + body;
}

const VIEW = { breakdown, live, waves, workflow };

export function renderStatus(model, ui = {}) {
  if (!model) return `<section class="card"><div class="card-h"><h2>Status</h2></div><p class="sub">loading…</p></section>`;
  const view = VIEW[ui.view] ? ui.view : "breakdown";
  const head = `<div class="card-h st-head"><h2>Status</h2>${seg("data-st-view", STATUS_VIEWS, view, "View")}` +
    `<button type="button" class="st-bell" data-st-bell aria-expanded="${!!ui.bell}" aria-label="Needs you: ${esc(model.needs.count)}">Needs you <b data-bell-count>${esc(model.needs.count)}</b></button></div>`;
  return `<section class="card st-page" data-view="${view}">${head}${sourceBanner(model)}${ui.bell ? bellPanel(model) : ""}<div class="st-body">${VIEW[view](model, ui)}</div></section>`;
}
