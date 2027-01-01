// The Checks page: what each check gives you, whether it runs here, and how often it stopped something.
import { esc } from "./render.js";

const PILL = { true: ["ok", "on"], false: ["off", "off"], null: ["alert", "not known"] };
const day = (iso) => { const d = new Date(iso); return Number.isNaN(d.getTime()) ? "" : d.toLocaleDateString("en-GB", { day: "numeric", month: "short" }); };
const times = (n) => `${n} time${n === 1 ? "" : "s"}`;

function stopped(c, since) {
  if (!c.stops) return "It never stops anything.";
  if (!c.stopped) return "How often it stopped something is not recorded.";
  const from = since ? ` since ${day(since)}` : "";
  return c.stopped.times ? `It stopped something ${times(c.stopped.times)}${from}, last on ${day(c.stopped.last)}.` : `It stopped nothing${from}.`;
}
function card(c, since, open) {
  const [cls, word] = PILL[String(c.on)];
  const fact = (label, text) => `<dt>${label}</dt><dd>${esc(text)}</dd>`;
  return `<details class="bundle" data-check="${esc(c.id)}"${open.has(c.id) ? " open" : ""}><summary><span class="pill ${cls}">${word}</span> <b>${esc(c.name)}</b> <span class="sub">${esc(c.gives)}</span></summary>` +
    `${c.why ? `<p class="sub">${esc(c.why)}</p>` : ""}<dl>${fact("Example", c.example)}${fact("When it stops you", c.whenStopped)}${c.limits ? fact("What it does not do", c.limits) : ""}${fact("Without it", c.whenOff)}${fact("To switch it off", c.switchOff)}${fact("So far", stopped(c, since))}</dl></details>`;
}

export function renderChecks(model, { err = false, open = new Set() } = {}) {
  const head = `<section class="card"><div class="card-h"><h2>Checks</h2></div>`;
  if (!model) return `${head}<p class="sub">${err ? "The checks could not be read just now." : "loading…"}</p></section>`;
  const on = model.checks.filter((c) => c.on).length;
  return `${head}${err ? `<p class="sub">The checks could not be read just now; this is the last good read.</p>` : ""}` +
    `<p class="sub">What Himmel watches in this project. ${on} of ${model.checks.length} are on. Open one to see an example and what to do when it stops you.</p></section>` +
    model.groups.map((g) => `<section class="card" data-group="${esc(g.id)}"><div class="card-h"><h2>${esc(g.name)}</h2></div>${model.checks.filter((c) => c.group === g.id).map((c) => card(c, model.since, open)).join("")}</section>`).join("");
}
