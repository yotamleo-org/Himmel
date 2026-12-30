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
  const open = view.open.has(p.id);
  const text = view.texts.get(p.id);
  return `<article class="card jp" data-pr="${esc(p.pr)}">` +
    `<h3><span class="pill ${p.verdict === "GO" ? "ok" : "fail"}">${p.verdict === "GO" ? "Yes" : "No"}</span> ${esc(p.repo)} #${esc(p.pr)}</h3>` +
    `<p class="jp-say">${esc(headline(p))}</p>` +
    `<p class="ro">${[p.branch, day(p.writtenAt), p.model].filter(Boolean).map(esc).join(" · ")}</p>` +
    (p.points.length ? `<ul class="jp-points">${p.points.map(point).join("")}</ul>` : `<p class="ro">${p.verdict === "GO" ? "The paper lists no open point." : "The reason is in the whole paper."}</p>`) +
    `<details data-paper="${esc(p.id)}"${open ? " open" : ""}><summary>Read the whole paper</summary>` +
    `<pre class="jp-text">${esc(open ? text ?? "loading…" : "")}</pre></details></article>`;
}

export function renderJudges(model, view) {
  const head = `<section class="jp-page"><h2>Judges</h2>`;
  if (!model) return `${head}<p class="sub">${view.err ? "The papers could not be read just now." : "loading…"}</p></section>`;
  if (model.state === "absent") return `${head}<p class="sub">The database has no paper table yet.</p></section>`;
  if (model.state === "error") return `${head}<p class="sub">The papers could not be read: ${esc(model.reason)}.</p></section>`;
  const body = model.papers.length ? model.papers.map((p) => card(p, view)).join("") : `<p class="sub">No paper is in the database yet.</p>`;
  return `${head}<p class="sub">The newest answer for each of the 100 pull requests answered last.${view.err ? " This is the last good read." : ""}</p>${body}</section>`;
}
