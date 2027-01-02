import { esc } from "./render.js";

export const INITIAL_SHOWN = 5;

const CAUSE = {
  defect: "something in the change has to be fixed",
  ci: "the tests are not green yet",
  "outside-code": "something outside this change is in the way",
  authority: "it needs your ruling",
  "thin-question": "the judge was not given enough to decide",
};
const SHORT_CAUSE = {
  defect: "Fix in the change",
  ci: "Tests not green",
  "outside-code": "Outside the change",
  authority: "Needs your ruling",
  "thin-question": "Not enough to decide",
};
const LABEL = { why: "Why", repair: "Repair", owed: "Still owed", place: "Where", leftover: "Left over" };
const UNNAMED = "not recorded";
const UPPER_TICKET = /\b(?!(?:UTF|SHA|ISO|RFC|CVE|MD|AES)-)[A-Z]{2,}-[0-9]+\b/;
const KNOWN_TICKET = /(?:^|[^a-z0-9])(himmel-[0-9]+)(?=$|[^a-z0-9])/i;
const BRANCH_TICKET = /(?:^|\/)(?!(?:pr|utf|sha|iso|rfc|cve|md|aes|round|step|part|slice|feat|fix|chore|docs|test|ci|build|refactor|perf|revert)-)([a-z]{2,12}-[0-9]+)(?=$|[^a-z0-9])/i;
const EXPLICIT_TICKET = /^(?!(?:UTF|SHA|ISO|RFC|CVE|MD|AES)-)([A-Z][A-Z0-9]*-[0-9]+)$/i;

export const headline = (p) => (p.verdict === "GO" ? "The judge said yes." : `The judge said no${CAUSE[p.cause] ? `: ${CAUSE[p.cause]}` : ""}.`);

export function ticketOf(p) {
  if (typeof p.ticket === "string") {
    const trimmed = p.ticket.trim();
    const exact = trimmed.match(EXPLICIT_TICKET);
    if (exact) return exact[1].toUpperCase();
    const upper = trimmed.match(UPPER_TICKET);
    if (upper) return upper[0];
    const known = trimmed.match(KNOWN_TICKET);
    if (known) return known[1].toUpperCase();
  }
  for (const text of [p.title, p.branch]) {
    if (typeof text !== "string" || !text) continue;
    const upper = text.match(UPPER_TICKET);
    if (upper) return upper[0];
    const known = text.match(KNOWN_TICKET);
    if (known) return known[1].toUpperCase();
  }
  const branch = typeof p.branch === "string" ? p.branch : "";
  const lower = branch.match(BRANCH_TICKET);
  return lower ? lower[1].toUpperCase() : null;
}

const stampOf = (p) => {
  const t = Date.parse(p.writtenAt ?? "");
  return Number.isFinite(t) ? t : -Infinity;
};
const day = (at) => (at ? new Date(at).toLocaleString("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }) : "");
const num = (n) => n.toLocaleString("en-GB");
const pct = (part, all) => (all ? Math.round((100 * part) / all) : 0);
const share = (part, all) => (all ? `${pct(part, all)}%` : "–");
const week = (from) => new Date(`${from}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
const round = (n) => Math.round(n * 10) / 10;
const point = (x) => `<li><strong>${esc(LABEL[x.kind] || x.kind)}:</strong> ${esc(x.text)}${x.state === "filed" ? ' <span class="pill">ticket filed</span>' : ""}</li>`;

function linksHtml(ticket, jiraBase) {
  if (!ticket) return "";
  const board = `<a class="jp-link" data-jp-board href="#/status?t=${encodeURIComponent(ticket)}">${esc(ticket)} · Status</a>`;
  const jira = jiraBase ? `<a class="jp-link" data-jp-jira href="${esc(`${jiraBase}/browse/${encodeURIComponent(ticket)}`)}" target="_blank" rel="noopener noreferrer">Jira ↗</a>` : "";
  return `<div class="jp-links">${board}${jira}</div>`;
}

function card(p, view, jiraBase) {
  const paper = !p.id.startsWith("t3:");
  const open = view.open.has(p.id);
  const text = view.texts.get(p.id);
  const isYes = p.verdict === "GO";
  const ticket = ticketOf(p);
  const title = p.pr ? `${p.repo} #${p.pr}` : (ticket || p.branch || p.repo || "answer");
  const showBranch = p.branch && p.branch !== title;
  const meta = [showBranch ? p.branch : null, p.model].filter(Boolean).map(esc).join(" · ");
  return `<article class="card jp ${isYes ? "jp-yes" : "jp-no"}" data-paper-id="${esc(p.id)}" data-pr="${esc(p.pr ?? "")}" data-verdict="${isYes ? "yes" : "no"}">` +
    `<div class="jp-card-head"><h3><span class="pill ${isYes ? "ok" : "fail"}">${isYes ? "Yes" : "No"}</span><span>${esc(title)}</span></h3>` +
    (p.writtenAt ? `<time class="ro jp-time" datetime="${esc(p.writtenAt)}">${esc(day(p.writtenAt))}</time>` : "") + `</div>` +
    linksHtml(ticket, jiraBase) +
    `<p class="jp-say">${esc(headline(p))}</p>` +
    (meta ? `<p class="ro jp-meta">${meta}</p>` : "") +
    (!paper ? `<p class="ro">Answered in its own session; the text is not copied here.</p></article>` :
    (p.points.length ? `<ul class="jp-points">${p.points.map(point).join("")}</ul>` : `<p class="ro">${isYes ? "The paper lists no open point." : "The reason is in the whole paper."}</p>`) +
    `<details data-paper="${esc(p.id)}"${open ? " open" : ""}><summary>Read the whole paper</summary>` +
    `<pre class="jp-text">${esc(open ? text ?? "loading…" : "")}</pre></details></article>`);
}

function splitWidths(a, b, span, gap, min) {
  const total = a + b;
  if (!total || span <= 0) return [0, 0, 0];
  if (!b) return [span, 0, 0];
  if (!a) return [0, span, 0];
  const g = Math.min(gap, Math.max(0, span - 2));
  const avail = round(span - g);
  const floor = Math.min(min, Math.floor(avail * 5) / 10);
  const first = Math.min(round(avail - floor), Math.max(floor, round((avail * a) / total)));
  return [first, round(avail - first), g];
}

function splitBar(n) {
  const total = n.go + n.nogo;
  const flipped = n.reasons.reduce((sum, r) => sum + r.flipped, 0);
  const W = 400;
  const [noW, yesW, gap] = splitWidths(n.nogo, n.go, W, 3, 6);
  const label = `${num(n.nogo)} no (${share(n.nogo, total)}), ${num(n.go)} yes (${share(n.go, total)}) in ${num(total)} answers`;
  return `<div class="card jn-summary">` +
    `<div class="jn-kpi-row">` +
    `<div class="jn-kpi jn-kpi-no"><strong>${num(n.nogo)}</strong><span>NO · ${share(n.nogo, total)}</span></div>` +
    `<div class="jn-kpi jn-kpi-mid"><strong>${num(total)}</strong><span>answers${flipped ? ` · ${num(flipped)} flipped to yes` : ""}</span></div>` +
    `<div class="jn-kpi jn-kpi-yes"><strong>${num(n.go)}</strong><span>YES · ${share(n.go, total)}</span></div>` +
    `</div>` +
    `<svg class="jn-split" viewBox="0 0 ${W} 14" preserveAspectRatio="none" role="img" aria-label="${esc(label)}">` +
    `<rect class="jn-track" x="0" y="0" width="${W}" height="14" rx="2"/>` +
    (noW ? `<rect class="jn-bar-no" x="0" y="0" width="${noW}" height="14" rx="2"/>` : "") +
    (yesW ? `<rect class="jn-bar-yes" x="${round(noW + gap)}" y="0" width="${yesW}" height="14" rx="2"/>` : "") +
    `</svg></div>`;
}

function weeksChart(weeks) {
  const ordered = [...weeks].reverse();
  if (!ordered.length) return `<article class="card jn-card"><div class="jn-card-head"><h3>By week</h3></div><p class="ro">No weekly data yet.</p></article>`;
  const max = Math.max(1, ...ordered.map((w) => w.go + w.nogo));
  const W = 360, H = 148, top = 20, bottom = 118, chartH = bottom - top, left = 34, right = 8;
  const count = ordered.length;
  const slot = (W - left - right) / count;
  const barW = Math.max(10, Math.min(34, round(slot * 0.62)));
  const stepLabel = count > 7 ? 2 : 1;
  const grid = [0, 0.5, 1].map((f) => {
    const y = round(bottom - f * chartH);
    const val = Math.round(max * f);
    return `<line class="jn-gridline" x1="${left}" y1="${y}" x2="${W - right}" y2="${y}"/>` +
      (f > 0 ? `<text class="jn-axis" x="${left - 4}" y="${y + 3}" text-anchor="end">${esc(num(val))}</text>` : "");
  }).join("");
  const bars = ordered.map((w, i) => {
    const total = w.go + w.nogo;
    const cx = round(left + slot * i + slot / 2);
    const x = round(cx - barW / 2);
    const totalH = total ? Math.max(w.nogo && w.go ? 5 : 4, round((total / max) * chartH)) : 0;
    const [noH, yesDraw] = splitWidths(w.nogo, w.go, totalH, 1, 2);
    const yTop = round(bottom - totalH);
    const yNo = round(bottom - noH);
    const d = week(w.from);
    const showLbl = i === 0 || i === count - 1 || i % stepLabel === 0;
    const tip = `${d}: ${num(w.nogo)} no, ${num(w.go)} yes (${share(w.nogo, total)} no)`;
    return `<g><title>${esc(tip)}</title>` +
      (yesDraw ? `<rect class="jn-bar-yes" x="${x}" y="${yTop}" width="${barW}" height="${yesDraw}" rx="2"/>` : "") +
      (noH ? `<rect class="jn-bar-no" x="${x}" y="${yNo}" width="${barW}" height="${noH}" rx="2"/>` : "") +
      (total ? `<text class="jn-val" x="${cx}" y="${Math.max(10, yTop - 4)}" text-anchor="middle">${esc(share(w.nogo, total))}</text>` : "") +
      (showLbl ? `<text class="jn-axis" x="${cx}" y="${H - 12}" text-anchor="middle">${esc(d)}</text>` : "") +
      `</g>`;
  }).join("");
  const summary = ordered.map((w) => `${week(w.from)} ${w.nogo} no ${w.go} yes`).join("; ");
  return `<article class="card jn-card"><div class="jn-card-head"><h3>By week</h3>` +
    `<div class="jn-legend"><span class="jn-leg"><i class="jn-dot no"></i>No</span><span class="jn-leg"><i class="jn-dot yes"></i>Yes</span></div></div>` +
    `<svg class="jn-weeks" viewBox="0 0 ${W} ${H}" role="img" aria-label="${esc(`Weekly answers, oldest to newest: ${summary}`)}">${grid}${bars}</svg></article>`;
}

function reasonsChart(reasons) {
  const max = Math.max(1, ...reasons.map((r) => r.nogo));
  const W = 240;
  const rows = reasons.map((r) => {
    const label = SHORT_CAUSE[r.cause] || "No reason recorded";
    const noW = r.nogo ? Math.max(4, round((r.nogo / max) * W)) : 0;
    const flipW = r.flipped ? Math.max(4, Math.min(noW, round((r.flipped / max) * W))) : 0;
    const meta = r.flipped ? `${num(r.nogo)} · ${num(r.flipped)} → yes` : num(r.nogo);
    const aria = `${label}: ${num(r.nogo)} no${r.flipped ? `, ${num(r.flipped)} later yes` : ""}`;
    return `<div class="jn-row"><div class="jn-row-head"><span class="jn-row-label">${esc(label)}</span><span class="jn-row-num">${esc(meta)}</span></div>` +
      `<svg class="jn-hbar" viewBox="0 0 ${W} 10" preserveAspectRatio="none" role="img" aria-label="${esc(aria)}">` +
      `<rect class="jn-track" x="0" y="0" width="${W}" height="10" rx="2"/>` +
      (noW ? `<rect class="jn-bar-no" x="0" y="0" width="${noW}" height="10" rx="2"/>` : "") +
      (flipW ? `<rect class="jn-bar-flip" x="0" y="0" width="${flipW}" height="10" rx="2"/>` : "") +
      `</svg></div>`;
  }).join("");
  return `<article class="card jn-card"><div class="jn-card-head"><h3>Why no</h3>` +
    `<div class="jn-legend"><span class="jn-leg"><i class="jn-dot no"></i>No</span><span class="jn-leg"><i class="jn-dot flip"></i>Later yes</span></div></div>` +
    (rows || `<p class="ro">No noes recorded.</p>`) + `</article>`;
}

function modelsChart(models) {
  const max = Math.max(1, ...models.map((m) => m.go + m.nogo));
  const W = 240;
  const rows = models.map((m) => {
    const label = m.model || UNNAMED;
    const total = m.go + m.nogo;
    const span = total ? Math.max(6, round((total / max) * W)) : 0;
    const [noW, yesW, gap] = splitWidths(m.nogo, m.go, span, 2, 3);
    const meta = `${num(m.nogo)} no · ${num(m.go)} yes · ${share(m.nogo, total)}`;
    return `<div class="jn-row"><div class="jn-row-head"><span class="jn-row-label">${esc(label)}</span><span class="jn-row-num">${esc(meta)}</span></div>` +
      `<svg class="jn-hbar" viewBox="0 0 ${W} 10" preserveAspectRatio="none" role="img" aria-label="${esc(`${label}: ${meta}`)}">` +
      `<rect class="jn-track" x="0" y="0" width="${W}" height="10" rx="2"/>` +
      (noW ? `<rect class="jn-bar-no" x="0" y="0" width="${noW}" height="10" rx="2"/>` : "") +
      (yesW ? `<rect class="jn-bar-yes" x="${round(noW + gap)}" y="0" width="${yesW}" height="10" rx="2"/>` : "") +
      `</svg></div>`;
  }).join("");
  return `<article class="card jn-card"><div class="jn-card-head"><h3>By model</h3><span class="jn-note">Different questions</span></div>` +
    (rows || `<p class="ro">No models recorded.</p>`) + `</article>`;
}

function faultsChart(faults) {
  if (!faults) return "";
  const W = 240;
  const pctOf = (s) => {
    const m = String(s ?? "").match(/(\d+(?:\.\d+)?)/);
    return m ? Math.max(0, Math.min(100, Number(m[1]))) : 0;
  };
  const rows = faults.rows.map((r) => {
    const p = pctOf(r.share);
    const barW = p ? Math.max(6, round((p / 100) * W)) : 0;
    return `<div class="jn-row"><div class="jn-row-head"><span class="jn-row-label">${esc(r.kind)}</span><span class="jn-row-num">${esc(r.share)}</span></div>` +
      `<svg class="jn-hbar" viewBox="0 0 ${W} 10" preserveAspectRatio="none" role="img" aria-label="${esc(`${r.kind}: ${r.share}`)}">` +
      `<rect class="jn-track" x="0" y="0" width="${W}" height="10" rx="2"/>` +
      (barW ? `<rect class="jn-bar-flip" x="0" y="0" width="${barW}" height="10" rx="2"/>` : "") +
      `</svg>` +
      (r.catch ? `<div class="ro jn-catch">Catch: ${esc(r.catch)}</div>` : "") + `</div>`;
  }).join("");
  return `<article class="card jn-card"><div class="jn-card-head"><h3>Kinds of faults</h3></div>` +
    `<p class="ro jn-subnote">${esc(faults.note)}</p>${rows}</article>`;
}

function numbers(n, faults) {
  if (!n) return `<p class="sub">The numbers could not be read just now.</p>`;
  const f = faultsChart(faults);
  return `<div class="jn-deck">${splitBar(n)}<div class="jn-grid${f ? "" : " jn-3"}">${weeksChart(n.weeks)}${reasonsChart(n.reasons)}${modelsChart(n.models)}${f}</div></div>`;
}

function visibleLimit(list, limit, view) {
  let end = limit;
  const keep = (id) => {
    if (!id) return;
    const idx = list.findIndex((p) => p.id === id);
    if (idx >= end) end = idx + 1;
  };
  if (view.open) for (const id of view.open) keep(id);
  keep(view.focused);
  return end;
}

function column(kind, label, list, limit, view, jiraBase) {
  const shown = list.slice(0, visibleLimit(list, limit, view));
  const rest = list.length - shown.length;
  const cls = kind === "yes" ? "ok" : "fail";
  const body = shown.length ? shown.map((p) => card(p, view, jiraBase)).join("") : `<p class="ro jp-empty">No ${label} answers.</p>`;
  const more = rest > 0 ? `<button type="button" class="btn jp-more" data-jp-more="${kind}" data-jp-shown="${shown.length}">Show more (${num(rest)} more)</button>` : "";
  return `<section class="jp-col jp-col-${kind}" data-col="${kind}" aria-label="${label} answers">` +
    `<div class="jp-col-head"><h3><span class="pill ${cls}">${label}</span><span class="jp-col-count">${num(list.length)}</span></h3>` +
    (rest > 0 ? `<span class="ro">latest ${num(shown.length)} of ${num(list.length)}</span>` : "") + `</div>` +
    `<div class="jp-list">${body}</div>${more}</section>`;
}

export function renderJudges(model, view) {
  const head = `<section class="jp-page"><div class="jp-head"><h2>Judges</h2><span class="ro" data-jp-status>${view.err ? "Last good read · retrying" : view.kept ? "Last known · reading the newest" : "Auto-refreshes"}</span></div>`;
  if (!model) return `${head}<p class="sub">${view.err ? "The papers could not be read just now." : "loading…"}</p></section>`;
  if (model.state === "absent") return `${head}<p class="sub">No judge has handed in an answer on this computer yet. The first one shows here.</p></section>`;
  if (model.state === "error") return `${head}<p class="sub">The papers could not be read: ${esc(model.reason)}.</p></section>`;
  const sorted = [...model.papers].sort((a, b) => stampOf(b) - stampOf(a));
  const noList = sorted.filter((p) => p.verdict !== "GO");
  const yesList = sorted.filter((p) => p.verdict === "GO");
  const limitNo = view.shown?.no ?? INITIAL_SHOWN;
  const limitYes = view.shown?.yes ?? INITIAL_SHOWN;
  const cols = sorted.length
    ? `<div class="jp-cols">${column("no", "NO", noList, limitNo, view, model.jiraBase)}${column("yes", "YES", yesList, limitYes, view, model.jiraBase)}</div>`
    : `<p class="sub">No paper is in the database yet.</p>`;
  return `${head}${numbers(model.numbers, model.faults)}${cols}</section>`;
}
