// The two pictures of how a change ships: the short version from left to right, and the full chart from top to bottom. Both are drawn from the one list of steps.
import { fmt, make } from "./status.js";
import { btn, tint } from "./status-live.js";
import { ENDS, GATES, STEPS, WRONG } from "./status-flow-list.js";

const NS = "http://www.w3.org/2000/svg";
const PHONE = 880;
const GATE_ROWS = new Set(GATES.flatMap((g) => g.rows));
/** The ways back to the worker that the short version shows, in the order of the steps. */
const BRIDGES = [
  { at: "read", ids: ["finding"], word: "a finding", say: "A finding: back to the worker" },
  { at: "upload", ids: ["refused"], word: "refused", say: "Refused: back to the worker" },
  { at: "checks", ids: ["red-check", "conflict"], word: "red or a clash", say: "Red or a clash: back to the worker", bad: true },
  { at: "full", ids: ["red-main"], word: "main is red", say: "Main is red: back to a worker", bad: true },
].sort((a, b) => stepNo(a.at) - stepNo(b.at));

export function stepNo(id) { return STEPS.findIndex((s) => s.id === id); }
const svgEl = (tag, attrs, text) => {
  const el = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, String(v));
  if (text != null) el.textContent = text;
  return el;
};
const box = (tag, cls, ...kids) => {
  const el = make(tag, cls);
  el.append(...kids.filter((k) => k != null && k !== ""));
  return el;
};
const layer = (cls) => svgEl("svg", { class: cls, "aria-hidden": "true" });
const repaired = () => make("small", "w21-way-fix", "being repaired");

/** Where the followed change stands against a step. */
function markOf(id, change) {
  if (!change) return "";
  const at = stepNo(change.at), i = stepNo(id);
  return i < at ? "past" : i === at ? (change.stuck ? "stuck" : "here") : i === at + 1 ? "next" : "later";
}
const MARKS = { here: "is here", stuck: "stuck here", next: "next" };
function badge(id, change) {
  const mark = markOf(id, change), text = mark === "past" ? (change.unseen.includes(id) ? "not recorded" : "✓ done") : MARKS[mark];
  return text ? make("em", "w21-way-mark", text) : null;
}
function mark(el, id, change) {
  const m = markOf(id, change);
  if (m) el.dataset.mark = m;
  return tint(el, STEPS[stepNo(id)].c);
}

const small = (t) => (t.startsWith("GitHub") ? t : t[0].toLowerCase() + t.slice(1));
/** A gate that stands in an earlier step too is asked again here. */
const gateWords = (id) => {
  const names = GATES.filter((g) => g.rows.some((r) => r.startsWith(`${id}.`))).map((g) => small(g.t) + (g.rows[0].startsWith(`${id}.`) ? "" : " again"));
  return names.length ? box("em", "w21-way-gates", make("small", "", names.length === 1 ? "Gate" : "Gates"), names.join(", ")) : null;
};
const bridgeWord = (b, counts) => {
  const [red, clash] = b.ids.map((id) => counts[id]);
  return b.at === "checks" && red != null && clash != null ? `${fmt(red)} red, ${fmt(clash)} clash` : b.word;
};

/** One dash is enough for a step whose numbers cannot be read. */
const said = (lives) => lives.filter((l, i) => !l.why || i === 0);
const liveText = (live) => {
  const el = make("i", "", live.text);
  if (live.why) el.title = live.why;
  return el;
};

/** lives: by step, the words of what stands there now. jump: opens a step in the full chart. */
export function shortVersion(lives, counts, change, jump) {
  const list = make("ol", "w21-way-short"), wrap = box("div", "w21-way-wrap", layer("w21-way-arcs"), list);
  for (const s of STEPS) {
    const bridge = BRIDGES.find((b) => b.at === s.id), card = btn("w21-way-card", null, () => jump(s.id));
    card.dataset.jump = s.id;
    const back = bridge && make("em", "w21-way-back", bridge.at === "checks" && counts["red-check"] != null && counts.conflict != null ? `${bridgeWord(bridge, counts)}: back to the worker` : bridge.say);
    if (bridge?.bad) back.dataset.bad = "1";
    card.append(...[make("b", "", s.t), badge(s.id, change), make("span", "", s.s), ...said(lives[s.id]).map(liveText), s.fix && repaired(), back, gateWords(s.id)].filter(Boolean));
    list.append(box("li", "", mark(card, s.id, change)));
  }
  onLayout(wrap, () => drawBridges(wrap, counts));
  return wrap;
}

function drawBridges(wrap, counts) {
  const svg = wrap.querySelector("svg"), o = wrap.getBoundingClientRect();
  const at = (id) => { const r = wrap.querySelector(`[data-jump="${id}"]`).getBoundingClientRect(); return { x: r.left - o.left, y: r.top - o.top, w: r.width, h: r.height }; };
  const worker = at("build"), below = at(STEPS[stepNo("build") + 1].id).y > worker.y + 20, out = [];
  BRIDGES.forEach((b, i) => {
    const r = at(b.at), g = svgEl("g", b.bad ? { "data-bad": "1" } : {});
    if (below) {
      const x = r.x + r.w, y = r.y + 26, end = worker.y + worker.h - 14 - i * 15, bow = 24 + i * 20;
      g.append(svgEl("path", { d: `M${x} ${y}C${x + bow} ${y} ${x + bow} ${end} ${x + 8} ${end}` }), svgEl("path", { class: "w21-way-tip", d: `M${x + 1} ${end}l8 -4.5v9z` }));
    } else {
      const from = r.x + r.w / 2, to = worker.x + worker.w * (0.82 - i * 0.2), y = worker.y - 2, rx = (from - to) / 2, ry = 30 + i * 32;
      g.append(svgEl("path", { d: `M${from} ${y}A${rx} ${ry} 0 0 0 ${to} ${y - 7}` }), svgEl("path", { class: "w21-way-tip", d: `M${to} ${y}l-4.5 -8h9z` }),
        svgEl("text", { x: from - rx * 0.4, y: y - ry * 0.8 + 3, "text-anchor": "middle" }, bridgeWord(b, counts)));
    }
    out.push(g);
  });
  fill(svg, o, out);
}

const isOpen = (id, ui) => (ui.wm === "all") !== (ui.wx ?? "").split(",").includes(id);
/** The address keeps which steps are turned against the switch. */
export const turned = (id, ui, want = !isOpen(id, ui)) => {
  const others = (ui.wx ?? "").split(",").filter((x) => x && x !== id);
  return (want === (ui.wm === "all") ? others : [...others, id]).join(",");
};

const number = (live, show) => {
  const b = btn("w21-way-n", live.text, () => show(live.id));
  b.dataset.id = live.id;
  if (live.why) b.title = live.why;
  return b;
};

/**
 * lives: by step, what stands there now; at: the same by the name of a box or of a thing that can go wrong, as { id, text }.
 * long: by step, a time that is measured in this project. show: opens what stands behind a number.
 */
export function fullChart({ lives, at, long, change, ui, go, show }) {
  const chart = box("div", "w21-way-chart", layer("w21-way-edges"));
  chart.dataset.mode = ui.wm === "all" ? "all" : "major";
  const boxOf = (step) => ([id, name, more]) => {
    const el = box("div", "w21-way-box", make("b", "", name), more && make("span", "", more), at[`${step}.${id}`] && number(at[`${step}.${id}`], show));
    if (GATE_ROWS.has(`${step}.${id}`)) el.dataset.gate = "1";
    return el;
  };
  const rowOf = (s, r, i) => {
    const grid = (cls) => box("div", cls, ...r.n.map(boxOf(s.id)));
    const el = r.par ? box("div", "w21-way-par", make("small", "", r.cap ?? "at the same time"), grid("w21-way-grid"), r.lane && box("div", "w21-way-lane", ...r.lane.map(boxOf(s.id)))) : grid("w21-way-one");
    if (r.par) el.dataset.n = String(r.n.length);
    if (r.lane) el.dataset.lane = "1";
    el.dataset.row = `${s.id}.${i}`;
    return el;
  };
  const wrongOf = (w) => {
    const head = box("b", "", w.t, at[w.id] && number(at[w.id], show)), el = box("div", "w21-way-wrong", head, make("span", "", w.d), make("em", "", `↩ ${w.ret}`), w.fix && repaired());
    el.dataset.wrong = w.id;
    if (w.bad) el.dataset.bad = "1";
    if (change?.went.includes(w.id)) el.dataset.went = "1";
    return el;
  };
  for (const s of STEPS) {
    const open = isOpen(s.id, ui), sec = make("section", "w21-way-step"), frame = make("div", "w21-way-frame"), toggle = btn("w21-way-tog", s.t, () => go({ wx: turned(s.id, ui) }));
    const line = (el, n) => { el.style.setProperty("grid-row", String(n)); return el; };
    sec.dataset.step = s.id;
    toggle.setAttribute("aria-expanded", String(open));
    const plus = make("u", "", open ? "–" : "+");
    plus.setAttribute("aria-hidden", "true");
    sec.append(line(frame, `1 / ${open ? s.ins.length + 3 : 2}`), box("div", "w21-way-head", toggle, badge(s.id, change) ?? make("em"), box("i", "", ...said(lives[s.id]).map((l) => number(l, show)), s.fix && repaired()), plus, make("span", "", s.s)));
    if (open) {
      const facts = [["Who", s.who], ["Where", s.where], ["How long", long[s.id] ?? (s.long && `${s.long} (measured on 1 January)`)], ["Goes on when", s.out]].filter(([, text]) => text);
      sec.append(line(box("dl", "w21-way-facts", ...facts.map(([t, d]) => box("div", "", make("dt", "", t), make("dd", "", d)))), 2));
      s.ins.forEach((r, i) => {
        const wrong = WRONG.filter((w) => w.at === s.id && w.row === i);
        sec.append(line(box("div", "w21-way-row", rowOf(s, r, i)), i + 3));
        if (wrong.length) sec.append(line(box("div", "w21-way-side", ...wrong.map(wrongOf)), i + 3));
      });
    }
    chart.append(mark(sec, s.id, change));
  }
  onLayout(chart, () => drawEdges(chart, (id) => isOpen(id, ui)));
  if (ui.wm !== "all") return [chart];
  return [chart, box("div", "w21-way-ends", make("h4", "", "It can also end early"), ...ENDS.map((e) => box("p", "", make("b", "", `${e.t}. `), e.d)))];
}

/** Draws once the boxes have their places, and again when one of them changes its size. */
function onLayout(el, draw) {
  if (typeof ResizeObserver !== "function") return;
  const seen = new ResizeObserver(() => { if (el.isConnected) draw(); });
  seen.observe(el);
  for (const part of el.querySelectorAll(".w21-way-card,.w21-way-frame,.w21-way-wrong")) seen.observe(part);
}
function fill(svg, o, kids) {
  svg.replaceChildren(...kids);
  svg.setAttribute("width", o.width);
  svg.setAttribute("height", o.height);
}

const HEADS = { down: "l-4.5 -8h9z", right: "l-8 -4.5v9z", left: "l8 -4.5v9z" };
/** Collects lines, heads and words in one drawing of the chart. */
function pen() {
  const out = [], add = (el, bad) => { if (bad) el.setAttribute("data-bad", "1"); out.push(el); };
  return {
    out,
    line: (d, bad, back) => add(svgEl("path", { d, ...(back ? { "data-back": "1" } : {}) }), bad),
    head: (x, y, to, bad) => add(svgEl("path", { class: "w21-way-tip", d: `M${x} ${y}${HEADS[to]}` }), bad),
    word: (x, y, text, anchor = "middle") => add(svgEl("text", { x, y, "text-anchor": anchor }, text)),
  };
}

function drawEdges(chart, open) {
  const svg = chart.querySelector("svg"), o = chart.getBoundingClientRect(), p = pen(), phone = window.innerWidth <= PHONE;
  const place = (el) => { const q = el.getBoundingClientRect(); return { l: q.left - o.left, r: q.right - o.left, t: q.top - o.top, b: q.bottom - o.top, cx: (q.left + q.right) / 2 - o.left, cy: (q.top + q.bottom) / 2 - o.top }; };
  const frame = (id) => place(chart.querySelector(`[data-step="${id}"] .w21-way-frame`)), row = (id, i) => place(chart.querySelector(`[data-row="${id}.${i}"]`));
  const down = (x, from, to) => { p.line(`M${x} ${from}V${to - 7}`); p.head(x, to, "down"); };
  STEPS.forEach((s, i) => {
    const a = frame(s.id), next = STEPS[i + 1];
    if (next) {
      const b = frame(next.id), x = phone ? a.l + 32 : a.cx;
      down(x, a.b, b.t);
      p.word(x + 12, (a.b + b.t) / 2 + 3, s.go, "start");
    }
    if (!open(s.id)) return;
    s.ins.slice(1).forEach((_, k) => { const from = row(s.id, k); down(phone ? from.l + 18 : a.cx, from.b, row(s.id, k + 1).t); });
    for (const lane of chart.querySelectorAll(`[data-step="${s.id}"] .w21-way-lane`)) [...lane.children].map(place).forEach((q, k, all) => { if (k) down(q.cx, all[k - 1].b, q.t); });
  });
  drawWrong(chart, p, { place, frame, row, phone });
  fill(svg, o, p.out);
}

function drawWrong(chart, p, { place, frame, row, phone }) {
  const shown = WRONG.map((w) => ({ w, el: chart.querySelector(`[data-wrong="${w.id}"]`) })).filter((x) => x.el), crossing = shown.filter((x) => x.w.to !== x.w.at);
  for (const { w, el } of shown) {
    const q = place(el), from = row(w.at, w.row), cross = w.to !== w.at, own = !cross && (w.toRow ?? w.row) === w.row, alone = el.parentNode.children.length < 2;
    const bend = !phone && !alone && (q.cy < from.t + 14 || q.cy > from.b - 14), middle = alone ? from.cy : q.cy, y = phone ? q.t + 20 : own ? middle - 12 : middle, turn = frame(w.at).r + 12;
    p.line(phone ? `M${from.l + 18} ${from.b}V${y}H${q.l - 7}` : bend ? `M${from.r} ${from.cy}H${turn}V${y}H${q.l - 7}` : `M${from.r} ${y}H${q.l - 7}`, w.bad);
    p.head(q.l, y, "right", w.bad);
    if (!phone) p.word(q.l - 52, y - 6, w.lab);
    if (!cross) {
      if (phone) continue;
      const to = own ? { r: from.r, y: y + 24 } : ((v) => ({ r: v.r, y: v.cy }))(row(w.to, w.toRow));
      p.line(own ? `M${q.l} ${to.y}H${to.r + 7}` : `M${q.cx} ${q.t}V${to.y}H${to.r + 7}`, w.bad, true);
      p.head(to.r, to.y, "left", w.bad);
      continue;
    }
    const lane = crossing.findIndex((x) => x.w === w), into = crossing.filter((x) => x.w.to === w.to), to = frame(w.to);
    const x = phone ? frame(w.at).r + 9 + 7 * lane : q.r + 12 + 11 * lane, end = to.t + 16 + (into.length - 1 - into.findIndex((k) => k.w === w)) * 12;
    p.line(`M${q.r} ${q.cy}H${x}V${end}H${to.r + 7}`, w.bad, true);
    p.head(to.r, end, "left", w.bad);
  }
}
