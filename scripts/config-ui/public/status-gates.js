// The quality gates of the Workflow view: what each one checks, who does it, and the numbers that are measured. A number nobody measures says so.
import { make } from "./status.js";
import { btn, fmt, press, tint } from "./status-live.js";
import { GATES, REQUIRED, STEPS } from "./status-flow-list.js";

const WORDS = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"];
const SPANS = { day: ["Last 24 hours", "in 24 hours"], week: ["Last 7 days", "in 7 days"] };
const CAUSES = { text: "pull request text", lint: "lint rule", secret: "secret or private words", conflict: "conflict with main", red: "check turned red", version: "new version" };
/** The chosen span stays when the page is drawn again. */
let span = "day";

function cell(name, number, ...lines) {
  const box = make("div", "w21-gv");
  box.append(make("small", "", name));
  if (number) box.append(make("b", "", number));
  box.append(...lines.map((l) => (typeof l === "string" ? make("span", "", l) : l)));
  return box;
}

const time = (s) => (s < 60 ? `${s} s` : `${Math.round(s / 60)} min`);

const sinceWords = (iso) => {
  const d = new Date(iso), clock = d.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
  return d.toDateString() === new Date().toDateString() ? `since ${clock} today` : `since ${d.toLocaleDateString("en-GB", { day: "numeric", month: "long" })}, ${clock}`;
};

/** Only the small checks failed before causes were written down; a review has no cause beside its findings. */
function causesOf({ causes = {}, failed: n }, id) {
  const named = Object.entries(causes).sort(([, a], [, b]) => b - a), rest = n - named.reduce((sum, [, k]) => sum + k, 0);
  return named.length || id === "small" ? [...named.map(([why, k]) => `${fmt(k)} ${CAUSES[why] ?? why}`), ...(rest ? [`${rest} without a written cause`] : [])].join(", ") : "";
}

function failed(c, name) {
  const share = Math.round((100 * c.failed) / c.runs), bar = make("span", "w21-gbar"), fill = make("i");
  fill.style.setProperty("width", `${share}%`);
  bar.append(fill);
  return cell(name, `${share} of 100`, bar, c.text, ...(c.why ? [c.why] : []));
}

function waiting(gate, read) {
  if (typeof gate.waits === "string") return cell("Waiting now", "", gate.waits);
  const [state, text] = gate.waits, { count, why, red } = read(state);
  if (count === null) return cell("Waiting now", "–", why);
  return cell("Waiting now", String(count), gate.id === "checks" && red ? `${text}, ${red} more ${red === 1 ? "is" : "are"} red` : text);
}

/** checks: how the checks of the newest pushes went, or null. runs: what the other gates said in the last day and week, by their id. read: how many stand in a box of the chart. open: shows that box. */
export function gates(checks, runs, read, open) {
  const numbers = (id) => {
    if (id === "checks") return checks && { runs: checks.pushes, failed: checks.failed, middle: checks.minutes * 60, within: checks.within * 60, text: `${checks.failed} of the last ${checks.pushes} pushes` };
    const c = runs?.[span]?.[id];
    if (!c) return null;
    const when = c.since ? sinceWords(c.since) : SPANS[span][1], back = id === "merge";
    return { ...c, why: causesOf(c, id), text: `${fmt(c.failed)} of ${fmt(c.runs)} ${back ? `ready ${c.runs === 1 ? "change" : "changes"} came back` : c.runs === 1 ? "run" : "runs"} ${when}` };
  };
  const nothing = (id) => (id === "checks" ? "the newest pushes are not read" : runs?.reading && id !== "small" && id !== "proof" ? "still being counted" : `no run ${SPANS[span][1]}`);
  const cols = make("div", "w21-gcols"), list = make("ol", "w21-gates");
  cols.setAttribute("aria-hidden", "true");
  cols.append(...["", "Gate", "Who", "How long", "Failed", "Waiting now"].map((t) => make("span", "", t)));
  const draw = () => list.replaceChildren(...GATES.map((gate) => {
    const row = tint(make("li"), STEPS.find((s) => s.id === gate.rows[0].split(".")[0]).c), post = make("i", "w21-gpost"), what = make("div", "w21-gwhat");
    const known = numbers(gate.id);
    row.dataset.gate = gate.id;
    post.setAttribute("aria-hidden", "true");
    what.append(btn("", gate.t, () => open(gate.state)), make("p", "", gate.d));
    row.append(post, what, cell("Who", "", gate.who),
      known && known.middle !== null ? cell("How long", time(known.middle), `nine of ten within ${time(known.within)}`) : cell("How long", "", known ? "no time known" : nothing(gate.id)),
      known ? failed(known, gate.id === "merge" ? "Came back" : "Failed") : cell("Failed", "", nothing(gate.id)),
      waiting(gate, read));
    return row;
  }));
  const choice = make("div", "w21-seg w21-gspan");
  for (const id of Object.keys(SPANS)) {
    const b = press(btn("", SPANS[id][0], () => {
      span = id;
      for (const other of choice.children) press(other, other === b);
      draw();
    }), id === span);
    choice.append(b);
  }
  draw();
  return [
    make("h3", "w21-gh", "Quality gates"),
    make("p", "w21-gsub", `${WORDS[GATES.length]} gates between the code and main. If one fails, the change goes back to its author. Select a gate to see it in the chart.`),
    choice, cols, list,
    make("p", "w21-gsub", `Pull requests from outside contributors and from bots also need your approval. That is one of the ${WORDS[Object.keys(REQUIRED).length].toLowerCase()} GitHub checks.`),
  ];
}
