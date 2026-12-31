import { esc } from "./render.js";

const CAUSE = {
  defect: "something in the change has to be fixed",
  ci: "the tests are not green yet",
  "outside-code": "something outside this change is in the way",
  authority: "it needs your ruling",
  "thin-question": "the judge was not given enough to decide",
};
const LABEL = { why: "Why", repair: "Repair", owed: "Still owed", place: "Where", leftover: "Left over" };

export const headline = (p) => (p.verdict === "GO" ? "The judge said yes." : `The judge said no${CAUSE[p.cause] ? `: ${CAUSE[p.cause]}` : ""}.`);

const day = (at) => (at ? new Date(at).toLocaleString("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }) : "");

const point = (x) => `<li><strong>${esc(LABEL[x.kind] || x.kind)}:</strong> ${esc(x.text)}${x.state === "filed" ? ' <span class="pill">ticket filed</span>' : ""}</li>`;

function card(p, view) {
  const paper = !p.id.startsWith("t3:");
  const open = view.open.has(p.id);
  const text = view.texts.get(p.id);
  return `<article class="card jp" data-pr="${esc(p.pr)}">` +
    `<h3><span class="pill ${p.verdict === "GO" ? "ok" : "fail"}">${p.verdict === "GO" ? "Yes" : "No"}</span> ${p.pr ? `${esc(p.repo)} #${esc(p.pr)}` : esc(p.branch)}</h3>` +
    `<p class="jp-say">${esc(headline(p))}</p>` +
    `<p class="ro">${[paper || p.pr ? p.branch : null, day(p.writtenAt), p.model].filter(Boolean).map(esc).join(" · ")}</p>` +
    (!paper ? `<p class="ro">Answered in its own session; the text is not copied here.</p></article>` :
    (p.points.length ? `<ul class="jp-points">${p.points.map(point).join("")}</ul>` : `<p class="ro">${p.verdict === "GO" ? "The paper lists no open point." : "The reason is in the whole paper."}</p>`) +
    `<details data-paper="${esc(p.id)}"${open ? " open" : ""}><summary>Read the whole paper</summary>` +
    `<pre class="jp-text">${esc(open ? text ?? "loading…" : "")}</pre></details></article>`);
}

const REASON = { ...CAUSE, ci: "the tests were not green yet", "outside-code": "something outside the change was in the way", authority: "it needed your ruling", "thin-question": "the judge was not given enough to decide" };
const UNNAMED = "not recorded";

const num = (n) => n.toLocaleString("en-GB");
const share = (part, all) => (all ? `${Math.round((100 * part) / all)} %` : "–");
const week = (from) => new Date(`${from}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
const table = (heads, rows) => `<table><thead><tr>${heads.map((h) => `<th>${esc(h)}</th>`).join("")}</tr></thead><tbody>${rows.map((r) => `<tr>${r.map((c) => `<td>${esc(c)}</td>`).join("")}</tr>`).join("")}</tbody></table>`;
const answers = (label, x) => [label, num(x.go), num(x.nogo), share(x.nogo, x.go + x.nogo)];

function numbers(n, faults, open) {
  if (!n) return `<p class="sub">The numbers could not be read just now.</p>`;
  const flipped = n.reasons.reduce((sum, r) => sum + r.flipped, 0);
  return `<details class="card jn" data-numbers${open ? " open" : ""}><summary>Numbers: ${num(n.nogo)} no in ${num(n.go + n.nogo)} answers</summary>` +
    `<h3>By week, newest 12</h3>${table(["Week from", "Yes", "No", "No share"], n.weeks.map((w) => answers(week(w.from), w)))}` +
    `<h3>Why the judge said no</h3><p>At least ${num(flipped)} of ${num(n.nogo)} noes later became a yes on the same commit.</p>` +
    table(["Reason", "No", "Later yes"], n.reasons.map((r) => [REASON[r.cause] || "no reason recorded", num(r.nogo), num(r.flipped)])) +
    `<h3>By judge model</h3><p>This does not compare the models: they were not given the same questions.</p>` +
    table(["Judge", "Yes", "No", "No share"], n.models.map((m) => answers(m.model || UNNAMED, m))) +
    (faults ? `<h3>Kinds of faults</h3><p>${esc(faults.note)}</p>${table(["Kind of fault", "Share of noes", "Earliest cheaper catch"], faults.rows.map((r) => [r.kind, r.share, r.catch]))}` : "") +
    `</details>`;
}

export function renderJudges(model, view) {
  const head = `<section class="jp-page"><h2>Judges</h2>`;
  if (!model) return `${head}<p class="sub">${view.err ? "The papers could not be read just now." : "loading…"}</p></section>`;
  if (model.state === "absent") return `${head}<p class="sub">The database has no paper table yet.</p></section>`;
  if (model.state === "error") return `${head}<p class="sub">The papers could not be read: ${esc(model.reason)}.</p></section>`;
  const body = model.papers.length ? model.papers.map((p) => card(p, view)).join("") : `<p class="sub">No paper is in the database yet.</p>`;
  return `${head}<p class="sub">The newest answer per pull request, or per ticket where no pull request is known: the latest 100.${view.err ? " This is the last good read." : ""}</p>${numbers(model.numbers, model.faults, view.numbers)}${body}</section>`;
}
