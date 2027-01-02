// Now for somebody without a record of work: their projects, their last changes with who read them, what was stopped, and what can be set up next.
import { ago, btn, many, make } from "./status.js";
import { block } from "./status-now.js";

const entry = (title, small, side) => {
  const li = make("li"), words = make("div"), right = make("span");
  words.append(make("b", "", title), make("small", "", small));
  if (side) right.append(...side);
  li.append(words, right);
  return li;
};
const since = (at, now) => (Number.isFinite(Date.parse(at ?? "")) ? [ago(at, now), " ago"] : []);
const model = (name) => name.charAt(0).toUpperCase() + name.slice(1);
const readWords = (readers) => (readers.length ? `Read by ${readers.map((r) => `${model(r.model)} (${r.found ? many(r.found, "finding") : "no findings"})`).join(" and ")}` : "No reading recorded");

function setUp(step) {
  const li = make("li"), words = make("div");
  li.dataset.setup = step.id;
  words.append(make("b", "", step.title), make("small", "", step.text));
  if (step.command) {
    const line = make("code", "", step.command), copy = btn("w21-btn", "Copy", async () => {
      try { await navigator.clipboard.writeText(step.command); copy.textContent = "Copied"; } catch (_) { copy.textContent = "Not copied: mark the line and copy it"; }
    });
    copy.setAttribute("aria-label", `Copy: ${step.command}`);
    words.append(line);
    li.append(words, copy);
  } else {
    const a = make("a", "w21-btn", "Set up");
    a.href = step.href;
    a.setAttribute("aria-label", `Set up: ${step.title}`);
    li.append(words, a);
  }
  return li;
}

/** start: the answer of part=start, null while it is read, "failed" when it could not be. */
export function startView(start, ui, go, now = Date.now()) {
  const el = make("div", "w21-now");
  if (!start || start === "failed") {
    const p = make("p", start ? "w21-none w21-warn" : "w21-none", start ? "Your projects could not be read just now." : "Reading your projects…");
    p.setAttribute("role", "status");
    el.append(p);
    return el;
  }
  const { projects, changes, stopped, next } = start, all = ui.all;
  const part = (id, title, rows, lead, count = rows.length) => el.append(block({ id, title, count, lead, written: [], rows, all, go }));
  part("projects", "Your projects", projects.map((p) => entry(p.name, p.current ? "This page is open for it" : "Himmel is set up here", p.last ? ["Last change ", ...since(p.last, now)] : ["No change of yours yet"])), "");
  part("changes", "Your last changes", changes.map((c) => entry(c.title, `${projects.length > 1 ? `${c.project} · ` : ""}${c.main ? "On the main branch" : "Not on the main branch yet"} · ${readWords(c.readers)}`, since(c.at, now))), changes.length ? "" : "Nothing yet. Your next commit shows up here, and who read it.");
  part("stopped", "What was stopped", (stopped ?? []).map((s) => entry(s.why, `${projects.length > 1 ? `${s.project} · ` : ""}${s.times === 1 ? "Once" : `${s.times} times`}`, since(s.at, now))),
    stopped === null ? "Not recorded in your projects yet. The checks still stop what they should; this list just does not know of it." : stopped.length ? "" : "Nothing was stopped.", stopped ? stopped.length : null);
  if (next.length) part("next", "What you can set up next", next.map(setUp), "None of it is needed. Each one adds something to this page or to your work.");
  return el;
}
