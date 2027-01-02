// The quality gates of the Workflow view: what each one checks, who does it, and the numbers that are measured. A number nobody measures says so.
import { make } from "./status.js";
import { btn, tint } from "./status-live.js";
import { GATES, REQUIRED, STEPS } from "./status-flow-list.js";

const WORDS = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"];
const UNKNOWN = "no number yet";

function cell(name, number, ...lines) {
  const box = make("div", "w21-gv");
  box.append(make("small", "", name));
  if (number) box.append(make("b", "", number));
  box.append(...lines.map((l) => (typeof l === "string" ? make("span", "", l) : l)));
  return box;
}

function failed(c) {
  const share = Math.round((100 * c.failed) / c.pushes), bar = make("span", "w21-gbar"), fill = make("i");
  fill.style.setProperty("width", `${share}%`);
  bar.append(fill);
  return cell("Failed", `${share} of 100`, bar, `${c.failed} of the last ${c.pushes} pushes`);
}

function waiting(gate, read) {
  if (!gate.waits) return cell("Waiting now", "", UNKNOWN);
  if (typeof gate.waits === "string") return cell("Waiting now", "", gate.waits);
  const [state, text] = gate.waits, { count, why, red } = read(state);
  if (count === null) return cell("Waiting now", "–", why);
  return cell("Waiting now", String(count), gate.id === "checks" && red ? `${text}, ${red} more ${red === 1 ? "is" : "are"} red` : text);
}

/** checks: how the checks of the newest pushes went, or null. read: how many stand in a box of the chart. open: shows that box. */
export function gates(checks, read, open) {
  const cols = make("div", "w21-gcols"), list = make("ol", "w21-gates");
  cols.setAttribute("aria-hidden", "true");
  cols.append(...["", "Gate", "Who", "How long", "Failed", "Waiting now"].map((t) => make("span", "", t)));
  for (const gate of GATES) {
    const row = tint(make("li"), STEPS.find((s) => s.id === gate.rows[0].split(".")[0]).c), post = make("i", "w21-gpost"), what = make("div", "w21-gwhat");
    const known = gate.id === "checks" ? checks : null;
    row.dataset.gate = gate.id;
    post.setAttribute("aria-hidden", "true");
    what.append(btn("", gate.t, () => open(gate.state)), make("p", "", gate.d));
    row.append(post, what, cell("Who", "", gate.who),
      known ? cell("How long", `${known.minutes} min`, `nine of ten within ${known.within}`) : cell("How long", "", UNKNOWN),
      known ? failed(known) : cell("Failed", "", UNKNOWN),
      waiting(gate, read));
    list.append(row);
  }
  return [
    make("h3", "w21-gh", "Quality gates"),
    make("p", "w21-gsub", `${WORDS[GATES.length]} gates between the code and main. If one fails, the change goes back to its author. Select a gate to see it in the chart.`),
    cols, list,
    make("p", "w21-gsub", `Pull requests from outside contributors and from bots also need your approval. That is one of the ${WORDS[Object.keys(REQUIRED).length].toLowerCase()} GitHub checks.`),
  ];
}
