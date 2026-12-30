// The Workflow view: how one change reaches main today, and where the open pull requests stand in it.
import { make, many, prLink, span } from "./status.js";

const LINE = [
  ["ticket", "Ticket", "One agent takes one ticket and owns that change until it is on main."],
  ["copy", "Own copy of the code", "That agent works in its own copy of the code, so no other agent edits the same files."],
  ["build", "Built and shown to work", "The agent builds the change with a test that fails before and passes after, and shows once that it really works."],
  ["reader", "Reader", "A second agent, running a different AI model family, reads the change for faults and edits nothing."],
  ["repair", "Repair", "The agent that built the change fixes what the reader found, and the reader looks at the fix."],
  ["judge", "Judge", "Another agent says whether the change does what the ticket asks and whether its proof shows that."],
  ["upload", "Upload", "The agent runs a short check and uploads the change to GitHub as a pull request."],
  ["checks", "GitHub’s checks", "GitHub runs three safety scans and the tests of the changed files."],
  ["merge", "Merge", "A program adds the change to main once GitHub’s checks have passed; a change to safety checks waits for the chief first, and one from outside or from a robot for your approval."],
];
const BESIDE = [
  ["The full test run", "GitHub runs the full test run on main after every tenth merge, and once a night if main has changed."],
  ["A red main", "If that run fails, one agent is put on the repair while other changes keep merging."],
  ["A new version", "The chief tags a version only where a whole test run has passed."],
];

const standing = (p) => (p.draft ? ["upload", "Draft"]
  : p.step === "review/conflict" ? ["checks", "Clashes with main"]
    : p.step === "checks/parked" ? ["checks", "Held back"]
      : p.ci === "red" ? ["checks", "A check failed"]
        : p.ci === "green" ? ["merge", "Checks passed"]
          : p.ci === "running" ? ["checks", "Checks running"]
            : ["checks", p.ci === "none" ? "No checks yet" : "Checks not known"]);

const took = (s) => (s ? `From upload until Himmel saw it merged: typically ${span(s.minutes * 60_000)}, over ${many(s.changes, "change")} of the last 24 hours.` : "");

function openAt(model, id) {
  const groups = new Map();
  for (const p of model.openPullRequests ?? []) {
    const [at, word] = standing(p);
    if (at === id) groups.set(word, [...(groups.get(word) ?? []), p]);
  }
  return [...groups].map(([word, prs]) => {
    const box = make("div", "w21-at");
    if (word === "A check failed" || word === "Clashes with main") box.dataset.bad = "1";
    box.append(make("b", "", `${word} · ${many(prs.length, "pull request")}`), ...prs.map((p) => prLink(model, p)));
    return box;
  });
}

export function workflow(model) {
  const root = make("div", "w21-workflow w21-fv"), line = make("ol", "w21-ship"), beside = make("ul", "w21-beside"), open = model.openPullRequests;
  const where = !open ? (model.sources.github.state === "reading" ? "The open pull requests are still being read." : "The open pull requests cannot be read here.") : open.length ? `${many(open.length, "open pull request")} ${open.length === 1 ? "is" : "are"} marked where ${open.length === 1 ? "it stands" : "they stand"} now.` : "No pull request is open now.";
  root.append(make("p", "w21-intro", `Every change takes these ${LINE.length} steps, from top to bottom. ${where}`));
  for (const [id, name, text] of LINE) {
    const step = make("li");
    step.dataset.ship = id;
    step.append(make("h2", "", name), make("p", "", text), make("div", "w21-took", (id === "merge" && took(model.shipped)) || "Time today: not measured."), ...openAt(model, id));
    line.append(step);
  }
  for (const [name, text] of BESIDE) {
    const item = make("li");
    item.append(make("b", "", name), make("p", "", text), make("div", "w21-took", "Time today: not measured."));
    beside.append(item);
  }
  root.append(line, make("h2", "w21-besideh", "Beside this line, on main"), beside);
  return root;
}
