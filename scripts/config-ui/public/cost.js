// the Cost page. Pure rendering: renderCost(model, view) → HTML; mountCost(root, model) draws it and opens or closes a phase row.
// model = cost.ts's buildCostModel (null while loading), view = { open: [phase ids] }. Every figure comes from the model, which
// reads the phase-cost rows; nothing is added up here. A part no record splits says "not countable yet" and shows no number of its own.
import { esc } from "./render.js";

const MARK = {
  counted: ["counted", "read from a ledger or the session's own usage"],
  derived: ["derived", "a counted total split by phase with the last-tool rule, or T3 helper input split between new and cached like the turn's own input"],
  unpriced: ["no price yet", "a call's model has no price row; its dollars are not counted"],
  nocount: ["not countable yet", "no record splits it"],
  inphase: ["in the phase table", "T3's Claude sessions write transcripts the phase table already counts; tokens shown, dollars not added twice"],
};
const mark = (m) => `<span class="mk ${esc(m)}" title="${esc(MARK[m][1])}">${esc(MARK[m][0])}</span>`;
const usd = (n, digits = 1) => (n == null ? "—" : `$${n.toLocaleString("en-US", { minimumFractionDigits: 1, maximumFractionDigits: digits })}`);
const pct = (n) => (n == null ? "—" : `${n.toFixed(1)}%`);
const bar = (w) => `<span class="bar" data-w="${Math.max(0, Math.min(100, Number(w) || 0)).toFixed(1)}"></span>`;

const partRow = (p) =>
  `<tr class="part" id="${esc(p.id)}"><td>${esc(p.name)}</td><td class="n">${usd(p.usd)}</td><td class="n">${pct(p.share)}</td>` +
  `<td class="barc">${bar(p.share)}</td><td>${mark(p.mark)}</td><td class="mute">${esc(p.note)}</td></tr>`;

function phaseBody(p, top, open) {
  const ids = p.parts.map((x) => x.id).join(" ");
  return `<tbody id="ph-${esc(p.id)}"${open ? ' class="open"' : ""}><tr class="pr0"><td>` +
    `<button type="button" class="dr" data-phase="${esc(p.id)}" aria-expanded="${open}" aria-controls="${esc(ids)}">` +
    `<svg class="chev" viewBox="0 0 12 12" aria-hidden="true" focusable="false"><path d="M4.5 2.5 8 6l-3.5 3.5"/></svg>${esc(p.name)}</button></td>` +
    `<td class="n">${usd(p.usd)}</td><td class="n">${pct(p.share)}</td><td class="barc">${bar(top ? ((p.share || 0) / top) * 100 : 0)}</td>` +
    `<td>${mark(p.mark)}</td><td class="mute">${esc(p.made)}</td></tr>${open ? p.parts.map(partRow).join("") : ""}</tbody>`;
}

const basisNote = (m) => `<p class="sub basis">${esc(m.basis)} ${esc(m.coverageNote)}.</p>`;

const tok = (n) => Number(n || 0).toLocaleString("en-US");
const t3Row = (l) => {
  const t = (n) => (l.mark === "nocount" ? "—" : tok(n));
  return `<tr><td>${esc(l.name)}</td><td class="n">${usd(l.usd)}</td><td class="n">${pct(l.share)}</td><td class="n">${tok(l.turns)}</td><td class="n">${t(l.in)}</td>` +
    `<td class="n">${t(l.out)}</td><td class="n">${t(l.cache_read)}</td><td class="n">${t(l.cache_write)}</td><td>${mark(l.mark)}</td><td class="mute">${esc(l.note)}</td></tr>`;
};
const t3Table = (label, first, lines) =>
  `<h3>${esc(label)}</h3><div class="tw"><table class="tbl" aria-label="T3 Code usage ${esc(label.toLowerCase())}"><thead><tr><th>${esc(first)}</th><th class="n">$</th>` +
  `<th class="n">share</th><th class="n">turns</th><th class="n">input</th><th class="n">output</th><th class="n">cache read</th><th class="n">cache write</th><th>how</th>` +
  `<th class="hs">made of</th></tr></thead><tbody>${lines.map(t3Row).join("")}</tbody></table></div>`;

function renderT3(t3) {
  if (!t3 || t3.state === "nostore") return "";
  if (t3.state === "error")
    return `<section class="card t3"><div class="card-h"><h2>T3 Code</h2></div><p class="sub" role="alert">${esc(t3.reason)}</p></section>`;
  const head = `<div class="card-h"><h2>T3 Code · ${esc(t3.day || "no day")}</h2>`;
  if (t3.state !== "ok")
    return `<section class="card t3">${head}</div><p class="sub">no T3 Code usage for this day</p><p class="sub basis">${esc(t3.basis)}</p></section>`;
  const more = t3.moreThreads ? `<p class="foot">${esc(tok(t3.moreThreads))} smaller threads are not listed.</p>` : "";
  return `<section class="card t3">${head}<span class="big">${usd(t3.usd)} ${mark(t3.mark)}</span></div>` +
    `<p class="sub">${esc(tok(t3.turns))} turns</p><p class="sub">Full T3 total, with the Claude dollars the phase table already counts: ${usd(t3.full)} ${mark(t3.fullMark)}` +
    `${t3.fullUnpriced > 0 ? ` · ${esc(tok(t3.fullUnpriced))} turn${t3.fullUnpriced === 1 ? " without a price row is" : "s without a price row are"} left out` : ""}</p><p class="sub basis">${esc(t3.basis)}</p>` +
    t3Table("By provider", "Provider", t3.providers) + t3Table("By vendor", "Vendor", t3.vendors || []) + t3Table("By model and plan", "Model · plan", t3.models) + t3Table("By thread", "Thread", t3.threads) + more + `</section>`;
}

const driftCell = (l) =>
  l.drift > 0 ? `<td class="n">${esc(tok(l.drift))}</td>` : l.unknown > 0 ? `<td class="n unk">unknown</td>` : l.asked === "not asked" ? `<td class="n mute">not asked</td>` : `<td class="n mute">no drift</td>`;
const pinCell = (l) =>
  l.pinDrift > 0 ? `<td class="n">${esc(tok(l.pinDrift))}</td>` : l.pinUnknown > 0 ? `<td class="n unk">unknown</td>` : l.pinned > 0 ? `<td class="n mute">no pin drift</td>` : `<td class="n mute">no pin</td>`;
const ruleRow = (l) =>
  `<tr><td>${esc(l.name)}${l.baseline ? ` <span class="mk nocount" title="launched before the route ledger's first row">baseline</span>` : ""}</td><td class="n">${esc(tok(l.launches))}</td>` +
  `<td class="n">${pct(l.share == null ? null : l.share * 100)}</td><td class="n">${pct(l.haikuShare == null ? null : l.haikuShare * 100)}${l.flag ? ` <b class="mk over" title="more than 20% of its Haiku calls had a prompt over 100,000 tokens">over 20%</b>` : ""}</td>` +
  `<td>${esc(l.asked)}</td><td>${esc(l.effective)}</td>${driftCell(l)}${pinCell(l)}<td class="n">${esc(tok(l.unknown))}</td></tr>`;
const stepRow = (s) => `<tr><td>${esc(s.authority)}</td><td class="n">${esc(tok(s.steps))}</td><td class="n">${esc(tok(s.chiefs))}</td></tr>`;
function renderRouteTables(r) {
  if (!r || r.state !== "ok") return "";
  const lines = r.lines || [];
  const steps = r.steps || [];
  const noRoute = r.noRoute > 0 ? `<p class="sub">${esc(tok(r.noRoute))} launch${r.noRoute === 1 ? "" : "es"} with no route</p>` : "";
  if (!lines.length && !steps.length) return noRoute;
  const rules = lines.length
    ? `<h3>Asked against effective · ${esc(r.day)}</h3><div class="tw"><table class="tbl" aria-label="Asked against effective, by rule"><thead><tr><th>Rule</th>` +
      `<th class="n">launches</th><th class="n">over 100k</th><th class="n">Haiku over 100k</th><th>asked</th><th>effective</th><th class="n">drift</th><th class="n">pin drift</th><th class="n">unknown</th></tr></thead><tbody>${lines.map(ruleRow).join("")}</tbody></table></div>`
    : "";
  const stepTable = steps.length
    ? `<h3>Steps by authority</h3><div class="tw"><table class="tbl" aria-label="Steps by authority"><thead><tr><th>Authority</th><th class="n">steps</th><th class="n">chiefs</th></tr></thead>` +
      `<tbody>${steps.map(stepRow).join("")}</tbody></table></div>`
    : "";
  const notRecorded = (r.notRecorded || []).length ? `<p class="sub">${esc(r.notRecorded.join("; "))}: not recorded</p>` : "";
  return rules + stepTable + noRoute + notRecorded + (r.basis ? `<p class="sub basis">${esc(r.basis)}</p>` : "");
}

const hoursFrom = (iso, sign) => {
  const t = Date.parse(iso);
  return Number.isNaN(t) ? null : Math.max(0, Math.round(sign * (t - Date.now()) / 3_600_000));
};
const used = (n) => (n == null ? "—" : `${n}%`);
const loginRow = (l) => {
  const reset = hoursFrom(l.reset_at, 1), seen = hoursFrom(l.seen_at, -1);
  return `<tr><td>${esc(String(l.account).slice(0, 8))}</td><td class="n">${used(l.fable_used)}</td><td class="n">${used(l.weekly_used)}</td>` +
    `<td>${reset == null ? "—" : `resets in ${reset}h`}</td><td class="mute">${seen == null ? "—" : `${seen}h ago`}</td></tr>`;
};
const fableWeekRow = (r) =>
  `<tr><td>${esc(String(r.account).slice(0, 8))}</td><td>${esc(r.week ? r.week.slice(0, 10) : "—")}</td><td class="n">${usd(r.fable_usd)}</td><td class="n">${used(r.used_at_reset)}</td>` +
  `<td class="n">${esc(tok(r.spare_runs))} / ${esc(tok(r.routed_runs))} / ${esc(tok(r.unrouted_runs))}</td></tr>`;

function renderFable(fable) {
  if (!fable || fable.state === "nostore") return "";
  const logins = fable.logins || [], rows = fable.rows || [];
  if (!logins.length && !rows.length) return "";
  const current = logins.length
    ? `<h3>Current week</h3><div class="tw"><table class="tbl" aria-label="Fable by login, current week"><thead><tr><th>Login</th><th class="n">Fable used</th>` +
      `<th class="n">weekly used</th><th>reset</th><th>last seen</th></tr></thead><tbody>${logins.map(loginRow).join("")}</tbody></table></div>`
    : "";
  const weeks = rows.length
    ? `<h3>Past weeks</h3><div class="tw"><table class="tbl" aria-label="Fable by login and week"><thead><tr><th>Login</th><th>Week ends</th><th class="n">Fable $</th>` +
      `<th class="n">used at reset</th><th class="n">spare / routed / unrouted runs</th></tr></thead><tbody>${rows.map(fableWeekRow).join("")}</tbody></table></div>`
    : "";
  return `<section class="card"><h2>Fable by login</h2>${current}${weeks}<p class="sub basis">${esc(fable.basis)}</p></section>`;
}

const dollars = (v) => `$${String(v).replace(/(\.\d\d)\d*$/, "$1")}`;
const creditRow = (r) => r.state !== "ok"
  ? `<tr data-credit="${esc(r.account)}" data-state="${esc(r.state)}"><td>${esc(r.account)}</td><td colspan="5" class="mute">` +
    (r.state === "expired" ? `expired ${esc(r.expires_on)}` : `unknown (${esc(r.reason || "no grant reading")})`) + `</td></tr>`
  : `<tr data-credit="${esc(r.account)}" data-state="${r.alert ? "alert" : "ok"}"><td>${esc(r.account)}</td><td>` +
    (r.alert ? '<span class="pill warn">spend before it lapses</span>' : '<span class="pill ok">on track</span>') +
    (r.reading_age_days === undefined ? "" : ` <span class="pill">reading ${esc(r.reading_age_days)}d old</span>`) +
    `</td><td class="n">${esc(dollars(r.remaining_usd))}</td>` +
    `<td>${esc(r.expires_on)} (${esc(r.days_left)}d)</td><td class="n">${esc(dollars(r.burn_usd_per_day))}/d</td>` +
    `<td class="n">${esc(dollars(r.projected_unused_usd))}</td></tr>`;

function renderCredit(credit) {
  if (!credit) return "";
  if (credit.verdict !== "PROCEED")
    return `<section class="card" data-credit-card><h2>API credit</h2><p class="sub">unknown (${esc(credit.reason)})</p></section>`;
  if (!credit.accounts.length) return "";
  return `<section class="card" data-credit-card><h2>API credit</h2><div class="tw"><table class="tbl" aria-label="API credit by account">` +
    `<thead><tr><th>Account</th><th>state</th><th class="n">may spend</th><th>expires</th><th class="n">burn</th><th class="n">projected unused</th></tr></thead>` +
    `<tbody>${credit.accounts.map(creditRow).join("")}</tbody></table></div></section>`;
}

export function renderCost(model, view = {}) {
  const unranked = model?.route?.unranked;
  const miss = model?.route?.haikuMiss;
  const unrankedLine = unranked > 0 ? `<p class="sub">${esc(tok(unranked))} unranked launch${unranked === 1 ? "" : "es"}</p>` : "";
  const missLine = (miss?.asks > 0
    ? `<p class="sub">${esc(tok(miss.stepped))} of ${esc(tok(miss.asks))} Haiku ask${miss.asks === 1 ? "" : "s"} sent again as the same kind of job to a stronger model in the same session (${pct(miss.rate * 100)}); a redo under another kind isn't seen</p>`
    : "") + (miss?.noSession > 0
    ? `<p class="sub">${esc(tok(miss.noSession))} ask${miss.noSession === 1 ? " without a session is" : "s without a session are"} not counted; a relay launch also has a counted one</p>`
    : "");
  const t3Opus = model?.route?.t3Opus || [];
  const t3NoRoute = model?.route?.t3NoRoute || 0;
  const t3NoRouteLine = t3NoRoute > 0 ? `<p class="sub">${esc(tok(t3NoRoute))} T3 launch${t3NoRoute === 1 ? "" : "es"} with no route</p>` : "";
  const t3OpusTable = t3Opus.length
    ? `<h3>Opus T3 threads</h3><div class="tw"><table class="tbl" aria-label="Opus T3 threads by stated kind and launching session"><thead><tr><th>Kind</th><th>Launched by</th><th class="n">threads</th></tr></thead><tbody>` +
      t3Opus.map((l) => `<tr><td>${esc(l.kind)}</td><td>${esc(l.session)}</td><td class="n">${esc(tok(l.threads))}</td></tr>`).join("") + `</tbody></table></div>`
    : "";
  const routeBody = renderRouteTables(model?.route) + unrankedLine + missLine + t3NoRouteLine + t3OpusTable;
  const routes = routeBody ? `<section class="card"><h2>Routing</h2>${routeBody}</section>` : "";
  return renderDaily(model) + renderCostPhases(model, view) + renderCredit(model?.credit) + routes + (model ? renderT3(model.t3) : "") + renderFable(model?.fable) + gapNote(model);
}

function renderDaily(model) {
  const daily = model?.daily;
  if (!daily) return "";
  const parts = daily.providers.map((p) => `${esc(p.name)} ${usd(p.usd, 4)}`).join(" · ");
  const gaps = [...daily.gaps, "Native Codex and Antigravity usage outside T3 Code is excluded", "No 30-day total"];
  return `<section class="card"><div class="card-h"><h2>Recorded cost · ${esc(model.day)}</h2><span class="big">${usd(daily.usd, 4)}</span></div>` +
    `<p class="sub">Usage at list prices, not invoices.</p>${parts ? `<p class="sub">${parts}</p>` : ""}` +
    `<p class="sub basis">${gaps.map(esc).join(". ")}.</p>` +
    `<p class="sub">Unmarked copies can count twice until corrected. Calls without IDs or copied across differently named helper files can count twice even after correction. ` +
    `If the original was never read and all copies moved, the call can be missing. Routing can include copied helper launches.</p>` +
    `<p class="sub">A Claude session already in the usage store is not priced again from T3 Code, so its turns not yet collected are missing; ` +
    `a turn across midnight or without a session ID can count twice.</p>` +
    (model.tooHigh ? `<p class="sub" data-note="too-high">${esc(model.tooHigh)}.</p>` : "") + `</section>`;
}

function gapNote(model) {
  const gaps = model && model.telemetry ? [model.t3, model.route].map((s) => s && s.reason).filter(Boolean) : [];
  return gaps.length ? `<section class="card">${gaps.map((g) => `<p class="sub" data-note="gap">${esc(g)}.</p>`).join("")}</section>` : "";
}

function renderCostPhases(model, view) {
  if (!model) return view.err ? "" : `<section class="card"><div class="card-h"><h2>Cost</h2></div><p class="sub">loading…</p></section>`;
  if (model.state === "nostore" && model.telemetry)
    return `<section class="card"><div class="card-h"><h2>Cost</h2></div><p class="sub">no rows to show from the telemetry store</p>${basisNote(model)}</section>`;
  if (model.state === "nostore")
    return `<section class="card"><div class="card-h"><h2>Cost</h2></div><p class="sub">the usage store has not been built yet: run ` +
      `<code>bash scripts/usage/usage-compute.sh</code>, and again until it says no window remains</p>${basisNote(model)}</section>`;
  if (model.state !== "ok")
    return `<section class="card"><div class="card-h"><h2>Cost</h2></div><p class="sub">${model.daily ? "No Claude phase data for this day" : "no data yet"}</p>${basisNote(model)}</section>`;
  const open = new Set(view.open || []);
  const top = Math.max(0, ...model.phases.map((p) => p.share || 0));
  const models = model.models.map((m) => `${esc(m.model)} ${usd(m.usd)}`).join(" · ");
  return `<section class="card"><div class="card-h"><h2>Claude cost by phase, at list prices · ${esc(model.day)}</h2>` +
    `<span class="big">${usd(model.usd)} ${mark(model.mark)}</span></div>` +
    `<p class="sub">${esc(model.calls.toLocaleString("en-US"))} calls · ${models}</p>${basisNote(model)}` +
    (model.roleNote ? `<p class="nodata">${esc(model.roleNote)}</p>` : "") +
    `<div class="tw"><table class="tbl ph" aria-label="Claude cost by phase, one day"><thead><tr><th>Phase</th><th class="n">$</th><th class="n">share</th>` +
    `<th class="barc"></th><th>how</th><th class="hs">made of</th></tr></thead>` +
    model.phases.map((p) => phaseBody(p, top, open.has(p.id))).join("") +
    `</table></div><p class="foot">Open a phase to see what it is made of. A part's share and bar are of its phase.</p></section>` +
    `<section class="card how"><h2>How the split is made</h2><p>Each API call is priced from its own token counts, per model. A call goes to the phase of ` +
    `the last tool it read the result of: a review script makes the next call "review steps", a test run makes it "tests", and plain reading and editing ` +
    `is "build and other work". Whole sessions go to one phase when their role says so: chief, judge, critic, release manager. The totals are counted; ` +
    `the split between phases is derived.</p></section>`;
}

export function sizeBars(root) {
  for (const el of root.querySelectorAll(".bar[data-w]")) el.style.setProperty("width", `${el.dataset.w}%`);
}

export function mountCost(root, model) {
  const view = { open: [] };
  const paint = () => { root.innerHTML = renderCost(model, view); sizeBars(root); };
  root.addEventListener("click", (e) => {
    const b = e.target && e.target.closest && e.target.closest("button.dr");
    const id = b && b.getAttribute("data-phase");
    if (!id) return;
    view.open = view.open.includes(id) ? view.open.filter((x) => x !== id) : [...view.open, id];
    paint();
  });
  paint();
}
