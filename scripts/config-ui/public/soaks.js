// the Soaks & Rollouts page. Pure rendering: renderSoaks(model, view) → HTML; model = GET /api/soaks (null while loading).
// Every figure and every state word comes from the feed, which classifies each soak; nothing is counted or judged here.
import { esc } from "./render.js";

const BADGE = { errored: "fail", "ready-to-flip": "alert", running: "off", promoted: "ok" };
const ORDER = ["errored", "ready-to-flip", "running", "promoted"];
const COUNT = { errored: "erroredCount", "ready-to-flip": "readyToFlipCount", running: "runningCount", promoted: "promotedCount" };

const span = (ms) => {
  const h = Math.max(0, Number(ms) || 0) / 3_600_000;
  return h >= 48 ? `${(h / 24).toFixed(1)}d` : `${h.toFixed(1)}h`;
};
const badge = (state) => `<span class="pill ${BADGE[state] || "off"}" data-state="${esc(state)}">${esc(state)}</span>`;

const summaryBadges = (s) => `<p class="pills" aria-label="Soak summary">` +
  ORDER.map((k) => `<span class="pill ${BADGE[k]}" data-summary="${esc(k)}">${esc(k)} ${esc(s[COUNT[k]] || 0)}</span>`).join(" ") + `</p>`;

const row = (i) =>
  `<tr data-soak="${esc(i.id)}"><td>${esc(i.name)}<div class="sub">${esc(i.detail)}</div></td>` +
  `<td class="n">${esc(span(i.targetMs))}</td><td class="n">${esc(span(i.elapsedMs))} / ${esc(span(i.targetMs))}</td>` +
  `<td class="n">${esc(i.errors)} / ${esc(i.diffs)}</td><td>${badge(i.state)}</td><td>${esc(i.nextAction)}</td></tr>`;

const sourceNote = (m) => {
  const s = m.sources || {};
  const notes = [s.stateDb && s.stateDb.state !== "ok" ? `state database: ${s.stateDb.reason || s.stateDb.state}` : "",
    s.registry && s.registry.state === "error" ? `soak registry: ${s.registry.reason}` : "",
    s.registry && s.registry.skipped ? `soak registry: ${s.registry.skipped} entr${s.registry.skipped === 1 ? "y" : "ies"} skipped as malformed` : ""].filter(Boolean);
  return notes.length ? `<p class="sub" data-note="source">${notes.map(esc).join(" · ")}.</p>` : "";
};

export function renderSoaks(model, view = {}) {
  if (!model) return view.err ? "" : `<section class="card"><div class="card-h"><h2>Soaks &amp; Rollouts</h2></div><p class="sub">loading…</p></section>`;
  const items = [...(model.items || [])].sort((a, b) => ORDER.indexOf(a.state) - ORDER.indexOf(b.state));
  const body = items.length
    ? `<div class="tw"><table class="tbl" aria-label="Soaks and rollouts"><thead><tr><th>Soak</th><th class="n">Target</th><th class="n">Elapsed / goal</th>` +
      `<th class="n">Errors / diffs</th><th>State</th><th>Next action</th></tr></thead><tbody>${items.map(row).join("")}</tbody></table></div>`
    : `<p class="sub">No soak or rollout is running.</p>`;
  return `<section class="card"><div class="card-h"><h2>Soaks &amp; Rollouts</h2></div>` +
    `<p class="sub">Target ${esc(span((model.defaultTargetHours || 0) * 3_600_000))} by default; set HIMMEL_SOAK_TARGET_HOURS or a registry entry to change it.</p>` +
    `${summaryBadges(model.summary || {})}${body}${sourceNote(model)}</section>`;
}
