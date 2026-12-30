// The Workflow view: the chain of steps in four looks. The page passes the drawing as model.chain and this station's own notes as model.chainNotes.
import { stageSum } from "./status.js";
import { btn, fmt, make, many, pick, press, seg, swatch, tint, tip } from "./status-live.js";
import { unreadMark } from "./status.js";

const LOOKS = [["all", "Whole chain"], ["main", "Main line"], ["lanes", "By short step"], ["built", "How built"]];
const WHO = { agent: "Assigned agent", critics: "Reviewers (critics)", judge: "Reviewer (judge)", ci: "CI", chief: "Chief", operator: "You", script: "Automatic", hook: "Automatic" };
const DOER = { ...WHO, agent: "Agent", script: "Script", hook: "Guard" };
const PLACE = { station: "Local machine", worktree: "Worktree", bwrap: "Sandbox", container: "Container", micro: "Micro VM", vm: "Full VM", mac: "Mac", github: "CI runner" };
const DRAWN = Object.fromEntries(Object.values(PLACE).map((name) => [name.replaceAll(" ", ""), name]));
const KINDS = {
  rep: ["Reported", "Tickets are counted in this step.", "None."],
  code: ["In the code, not reported", "The code has this step. Nothing reports it, so no ticket shows in it by itself.", "None."],
  wip: ["Being built", "An agent is on the ticket that adds this step.", "Nothing is being built right now."],
  plan: ["Planned", "A ticket adds this step. Its work has not started.", "Nothing yet."],
};
const ROLES = [
  ["You", "Decide what only you can decide.", ["Sign the designs only you may sign", "Answer what is under Needs you"]],
  ["Chief", "Directs the work. Does not build.", ["Writes the instructions and starts agents", "Runs the final checklist and signs the go", "Decides when a review does not settle"]],
  ["Assigned agent", "Does the ticket. Its profile sets what it may do.", ["Builds, and tests its own work", "Fixes what the review finds", "Says when the change is ready to merge"]],
  ["Independent reviewer (critic)", "Looks for faults.", ["Reads a design before it is approved", "Reads the code before the pull request opens", "Usually from another model family than the agent"]],
  ["Independent reviewer (judge)", "Gives the yes or no on one exact change.", ["Reads only, and writes a signed verdict"]],
  ["Outside reviewer", "A review service outside Himmel.", ["Reads the open pull request", "Its open comments stop the merge"]],
  ["Proof agent", "Runs a proof that is still owed.", ["Reads only", "Recommends close or keep. The chief decides"]],
];

/** Everything the looks ask about a step of the chain, over one model. */
function reader(model) {
  const { tips, inner } = model.chain, notes = model.chainNotes ?? {}, changes = notes.changes ?? model.chain.changes;
  const nodes = Object.fromEntries(Object.entries(model.chain.nodes).map(([id, n]) => [id, { ...n, key: n.key ?? notes.keys?.[id] }]));
  const steps = new Map(model.stages.flatMap((s) => s.steps.map((x) => [x.id, x])));
  const sum = (...ids) => (ids.every((id) => (steps.get(id)?.count ?? null) !== null) ? ids.reduce((n, id) => n + steps.get(id).count, 0) : null);
  const JOINED = { part: () => sum("todo/part", "todo/last"), owedDone: () => (model.closed ? model.closed.filter((t) => t.owed).length : null), "done/owed": () => model.counts.owed };
  const found = new Map([...model.tickets, ...(model.closed ?? [])].map((t) => [t.key, t]));
  const ticket = (key) => found.get(key) ?? model.outside[key];
  const count = (n) => (Object.hasOwn(JOINED, n.id) ? JOINED[n.id]() : sum(n.id));
  const kind = (n) => {
    if (Object.hasOwn(JOINED, n.id) || steps.get(n.id)?.live) return "rep";
    if (!n.planned && !n.key && n.c !== "across") return "code";
    const t = ticket(n.key), status = t?.jira ?? "To Do";
    if (t && (t.done || t.step?.startsWith("done/"))) return "code";
    return status === "To Do" || status === "Backlog" ? "plan" : "wip";
  };
  return {
    nodes, count, kind, ticket,
    label: (n) => { const c = count(n); return c === null ? "–" : many(c, "ticket"); },
    meaning: (n) => tips.steps[n.id]?.[1] ?? n.why ?? "",
    inner: (n) => inner[n.t] ?? [], changes: (n) => changes[n.t] ?? [],
    marks: (n) => (notes.marks?.[n.t] ?? []).map((id) => notes.legend?.[id] ?? [id]),
    legend: Object.values(notes.legend ?? {}), sections: (step) => (notes.sections ?? []).filter((s) => (s.step ?? null) === step),
    who: (n) => [...new Set((n.who ?? []).map((w) => WHO[w]))], where: (n) => (n.where ?? []).map((p) => PLACE[p]),
  };
}

function section({ title, rows }) {
  const box = make("div", "w21-section");
  box.append(make("div", "w21-lbl", title));
  for (const { mark, text } of rows) {
    const line = make("div", "w21-il");
    if (mark) line.append(make("span", "w21-mark", mark));
    line.append(make("span", "w21-ilt", text));
    box.append(line);
  }
  return box;
}

function detail(n, read, model, go) {
  const d = make("div", "w21-sd"), kind = read.kind(n), stage = model.stages.find((s) => s.id === n.c), label = (text) => d.append(make("div", "w21-lbl", text));
  const by = [read.who(n).join(", "), read.where(n).join(", ")].filter(Boolean).join(" · ");
  if (read.meaning(n)) d.append(make("p", "", read.meaning(n)));
  if (by) d.append(make("div", "w21-kcm", by));
  for (const [text, why] of read.marks(n)) d.append(tip(make("div", "w21-mark", text), why));
  for (const s of read.sections(n.t)) d.append(section(s));
  const inner = read.inner(n);
  if (inner.length) label(`${many(inner.length, "step")} inside, in order`);
  for (const [what, who, isModel, where] of inner) {
    const line = make("div", "w21-il"), tags = make("span", "w21-ilc");
    if (DOER[who]) tags.append(make("span", "", DOER[who]));
    if (isModel) tags.append(tip(make("span", "w21-mdl", "Model"), "A language model does this."));
    if (PLACE[where]) tags.append(tip(make("span", "w21-plc", PLACE[where]), "Where it runs."));
    line.append(make("span", "w21-ilt", what), tags);
    d.append(line);
  }
  const planned = read.changes(n);
  if (planned.length) label(`${many(planned.length, "ticket")} would change this step`);
  for (const key of planned) {
    const line = btn("w21-il w21-planned", "", () => go({ t: key }));
    line.append(make("span", "w21-ilt", read.ticket(key)?.title ?? key), make("span", "w21-mono", key));
    d.append(line);
  }
  if (kind !== "rep") label(`${KINDS[kind][0]}. ${KINDS[kind][1]}`);
  else if (n.id.includes("/") && read.count(n) === null) label("Its record could not be read, so nobody knows how many tickets stand here.");
  const row = make("div", "w21-sdr");
  if (n.key) row.append(btn("w21-chip", "Open the ticket that adds it", () => go({ t: n.key })));
  else if (n.id === "part") row.append(btn("w21-chip", `Open ${read.label(n)} in this step`, () => go({ view: "breakdown", step: "todo/part,todo/last" })));
  else if (kind === "rep" && n.id.includes("/")) row.append(btn("w21-chip", `Open ${read.label(n)} in this step`, () => go({ view: "breakdown", step: n.id })));
  else if (stage && stage.id !== "done") row.append(btn("w21-chip", `Look inside “${stage.label}”`, () => go({ view: "live", zoom: stage.id, step: "" })));
  if (row.children.length) d.append(row);
  if (n.back.length) label("Goes back");
  for (const [to, why] of n.back) d.append(make("div", "w21-ilt", `To “${read.nodes[to]?.t ?? to}”${why ? `: ${why}` : ""}`));
  return d;
}

function drawing(look, read, ui, fits, choose) {
  const host = make("div", "w21-pc");
  host.innerHTML = look;
  const svg = host.firstElementChild, NS = "http://www.w3.org/2000/svg";
  svg.removeAttribute("width");
  svg.removeAttribute("height");
  svg.style.setProperty("width", "100%");
  svg.style.setProperty("max-width", `${svg.getAttribute("viewBox").split(" ")[2]}px`);
  for (const g of svg.querySelectorAll(".pele-node")) {
    const id = g.dataset.id, n = read.nodes[id];
    if (!n) continue;
    const kind = read.kind(n), lines = [...g.querySelectorAll("tspan")], rect = g.querySelector("rect");
    g.classList.add(`w21-k-${kind}`);
    tint(g, n.c);
    g.setAttribute("tabindex", "0");
    g.setAttribute("role", "button");
    g.setAttribute("aria-label", [n.t, kind === "rep" ? read.label(n) : KINDS[kind][0], ...read.marks(n).map(([text]) => text)].join(", "));
    if (ui.wn === id) g.classList.add("w21-on");
    if (!fits(n)) g.classList.add("w21-dim");
    const back = lines.findIndex((line) => line.textContent.startsWith("↩")), last = (back < 0 ? lines.length : back) - 1;
    let counted = false;
    lines.forEach((line, i) => {
      if (line.textContent === "000 tickets") {
        line.textContent = read.label(n);
        line.setAttribute("class", "w21-cnt");
        counted = true;
      } else if (i > last) line.setAttribute("class", "w21-bk");
      else if (i === last && n.who?.length) {
        line.textContent = line.textContent.split("·").map((part) => DRAWN[part] ?? part).join(" · ");
        line.setAttribute("class", "w21-mk");
      }
    });
    const tags = [counted ? "" : kind === "plan" || kind === "wip" ? KINDS[kind][0] : read.label(n), ...read.marks(n).map(([text]) => text)].filter(Boolean);
    if (tags.length && rect) {
      const t = document.createElementNS(NS, "text");
      t.setAttribute("class", read.marks(n).length ? "w21-ktag w21-marked" : "w21-ktag");
      t.setAttribute("x", Number(rect.getAttribute("x")) + 1);
      t.setAttribute("y", Number(rect.getAttribute("y")) - 3);
      t.textContent = tags.join(" · ");
      g.append(t);
    }
    g.addEventListener("click", () => choose(id));
    g.addEventListener("keydown", (ev) => { if (ev.key === "Enter" || ev.key === " ") { ev.preventDefault(); choose(id); } });
  }
  return host;
}

function whoDoesWhat() {
  const box = make("div", "w21-aud"), grid = make("div", "w21-rolg");
  box.append(make("div", "w21-wfh", "Who does what"), make("p", "", "A critic and a judge are both independent reviewers. A critic looks for faults. A judge gives the yes or no on one exact change."), grid);
  for (const [name, line, does] of ROLES) {
    const card = make("div", "w21-rol"), list = make("ul");
    for (const text of does) list.append(make("li", "", text));
    card.append(make("b", "", name), make("span", "w21-rll", line), list);
    grid.append(card);
  }
  return box;
}

const took = (m) => (m === null ? "–" : m < 90 ? `${Math.round(m * 10) / 10} min` : `${Math.round(m / 6) / 10} h`);

function stepTimes({ written, note, steps }) {
  const table = make("table", "w21-times"), head = make("tr");
  head.append(make("th", "", "Step"), make("th", "", "Before"), make("th", "", "Now"));
  table.append(head, ...steps.map((s) => {
    const row = make("tr");
    row.append(make("td", "", s.name), make("td", "", took(s.before)), make("td", "", took(s.now)));
    return row;
  }));
  const at = new Date(written).toLocaleString("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
  return [make("div", "w21-wfh", "Time for each step"), table, make("div", "w21-wfnote", `${note} Read ${at}.`)];
}

export function workflow(model, ui, go) {
  const root = make("div", "w21-workflow w21-fv"), strip = make("div", "w21-wfs");
  const inside = (s) => (s.id === "done" ? go({ view: "breakdown", step: "done/merged" }) : go({ view: "live", zoom: s.id, step: "" }));
  const stageCount = (s) => {
    const live = s.steps.filter((x) => x.live && x.id !== "done/dropped");
    return stageSum(s, live.reduce((n, x) => n + x.count, 0));
  };
  for (const s of model.stages) {
    const b = tint(tip(btn("w21-st", "", () => inside(s)), `Open the tickets in “${s.label}”.`), s.id), l = make("span", "w21-l");
    l.append(swatch(s.id), s.label);
    b.dataset.stage = s.id;
    b.append(l, make("b", "", s.unread ? "" : stageCount(s)));
    if (s.unread) b.lastChild.append(unreadMark());
    strip.append(b, tip(make("span", "w21-gate", s.gate), s.gateWhy));
  }
  root.append(make("div", "w21-wfh", "The short version"), strip);
  if (model.stepTimes?.steps.length) root.append(...stepTimes(model.stepTimes));
  if (!model.chain) { root.append(make("div", "w21-none", "Reading the chain of steps.")); return root; }

  const read = reader(model), { nodes } = read, look = LOOKS.some(([id]) => id === ui.wv) ? ui.wv : "all";
  const across = Object.keys(nodes).filter((k) => nodes[k].c === "across"), ids = Object.keys(nodes).filter((k) => nodes[k].c !== "across").sort((a, b) => nodes[a].o - nodes[b].o);
  const fits = (n) => (!ui.wk || read.kind(n) === ui.wk) && (!ui.ww || read.who(n).includes(ui.ww)) && (!ui.wp || (n.where ?? []).includes(ui.wp));
  const choose = (id) => go({ wn: ui.wn === id ? "" : id });
  const card = (id) => {
    const n = nodes[id], kind = read.kind(n), b = tint(press(btn(`w21-kc w21-k-${kind}${fits(n) ? "" : " w21-dim"}`, "", () => choose(id)), ui.wn === id), n.c);
    b.dataset.k = id;
    if (n.id?.includes("/")) b.dataset.step = n.id;
    b.append(make("span", "w21-kcn", kind === "plan" || kind === "wip" ? KINDS[kind][0] : read.label(n)), make("span", "w21-kct", n.t));
    const by = [read.who(n).slice(0, 2).join(", "), read.where(n).slice(0, 2).join(", ")].filter(Boolean).join(" · ");
    if (by) b.append(make("span", "w21-kcm", by));
    for (const [to] of n.back) b.append(make("span", "w21-kcb", `↩ ${nodes[to]?.t ?? to}`));
    for (const [text, why] of read.marks(n)) b.append(tip(make("span", "w21-mark", text), why));
    return b;
  };

  const bar = make("div", "w21-wfbar"), legend = make("div", "w21-wfsum");
  bar.append(make("div", "w21-wfh", `Every step · ${ids.length} steps of one ticket`), seg("Look", LOOKS, look, (v) => go({ wv: v, wn: "" })));
  legend.append(make("span", "w21-lbl", "Show only"));
  for (const [kind, [label, why]] of Object.entries(KINDS)) {
    const n = [...ids, ...across].filter((k) => read.kind(nodes[k]) === kind).length;
    if (!n) continue;
    const b = tip(press(btn("w21-chip", "", () => go({ wk: ui.wk === kind ? "" : kind })), ui.wk === kind), why);
    b.append(make("i", `w21-kd w21-k-${kind}`), `${label} · ${n}`);
    legend.append(b);
  }
  for (const [label, why] of read.legend) legend.append(tip(make("span", "w21-mark", label), why));
  const whos = [...new Set(ids.flatMap((k) => read.who(nodes[k])))], places = Object.entries(PLACE).filter(([p]) => ids.some((k) => (nodes[k].where ?? []).includes(p)));
  const field = (label, options, value, fn) => { const f = make("label", "w21-field"); f.append(make("span", "w21-lbl", label), pick(label, options, value ?? "", fn)); return f; };
  legend.append(field("Who does it", [["", "Anyone"], ...whos.map((w) => [w, w])], ui.ww, (v) => go({ ww: v })), field("Where it runs", [["", "Anywhere"], ...places], ui.wp, (v) => go({ wp: v })));
  root.append(bar, legend, make("div", "w21-wfnote", "Under each name: who does the step and where it runs. No place means it runs on this local machine. A dash: nothing reports the step, or its record could not be read."));

  const stage = make("div", "w21-kw");
  stage.dataset.look = look;
  if (look === "lanes") {
    for (const s of model.stages) {
      const mine = ids.filter((k) => nodes[k].c === s.id);
      if (!mine.length) continue;
      const r = tint(make("div", "w21-lnr"), s.id), h = tip(btn("w21-lnh", "", () => inside(s)), `Open the tickets in “${s.label}”.`), cards = make("div", "w21-lnc"), n = stageCount(s);
      h.append(make("b", "", s.label), make("span", "", n === "–" ? n : `${n} ticket${n === "1" ? "" : "s"}`), make("span", "w21-lnk", "Open"));
      for (const id of mine) cards.append(card(id));
      r.append(h, cards);
      stage.append(r);
    }
  } else if (look === "built") {
    const host = make("div", "w21-bd");
    for (const kind of ["plan", "wip", "code", "rep"]) {
      const [label, why, none] = KINDS[kind], col = make("div", "w21-bdc"), h = tip(make("div", "w21-bdh"), why), mine = [...across, ...ids].filter((k) => read.kind(nodes[k]) === kind);
      h.append(make("i", `w21-kd w21-k-${kind}`), make("b", "", label), make("span", "", fmt(mine.length)));
      col.append(h);
      if (!mine.length) col.append(make("div", "w21-none", none));
      for (const id of mine) {
        const b = card(id);
        if (nodes[id].c === "across") b.append(make("span", "w21-kcb", "Changes every step"));
        col.append(b);
      }
      host.append(col);
    }
    stage.append(make("p", "w21-bdp", "A step moves to the right as it becomes real."), host);
  } else {
    const host = drawing(model.chain.looks[look], read, ui, fits, choose);
    stage.append(host);
    if (look === "main") stage.append(make("div", "w21-wfnote", `The ${host.querySelectorAll(".pele-node").length} steps a ticket passes when nothing goes wrong. The whole chain has ${ids.length}.`));
  }
  if (look !== "built" && across.length) {
    const box = make("div", "w21-acr"), row = make("div", "w21-lnc");
    for (const id of across) row.append(card(id));
    box.append(make("div", "w21-wfh", `Changes every step · ${across.length} planned`), row);
    stage.append(box);
  }
  const at = nodes[ui.wn] && stage.querySelector(`[data-id="${ui.wn}"], [data-k="${ui.wn}"]`);
  if (at) {
    const p = make("div", "w21-spop"), x = btn("w21-x", "×", () => go({ wn: "" }));
    p.dataset.detail = ui.wn;
    x.setAttribute("aria-label", "Close");
    p.append(x, make("b", "", nodes[ui.wn].t), detail(nodes[ui.wn], read, model, go));
    stage.append(p);
    requestAnimationFrame(() => {
      const a = at.getBoundingClientRect(), box = stage.getBoundingClientRect();
      p.style.setProperty("top", `${a.bottom - box.top + 8}px`);
      p.style.setProperty("left", `${Math.max(0, Math.min(a.left - box.left - 40, box.width - p.offsetWidth))}px`);
      p.classList.add("w21-placed");
    });
  }
  root.append(stage, ...read.sections(null).map(section), whoDoesWhat());
  return root;
}
