// The Waves view: open tickets by the depth of their blockers. Wave 0 runs or can start now; each wave waits for the one before it.
import { filters, match } from "./status-breakdown.js";
import { unreadMark } from "./status.js";
import { btn, columns, flowHead, fmt, isOpen, jiraLink, kept, make, many, prLink, stageOf, swatch, tip } from "./status-live.js";

/**
 * layer: the wave of every open ticket and of every open blocker outside the version. loops: the links "blocker>ticket" that
 * close a loop; they are drawn, and do not count for the depth. loose: open tickets tied to no other. edges: every link that holds.
 */
export function layers(tickets, outside) {
  const open = new Map(tickets.filter(isOpen).map((t) => [t.key, t.blockedBy])), layer = new Map(), loops = [], edges = [], tied = new Set();
  const blockers = (key) => (open.get(key) ?? []).filter((b) => open.has(b) || (outside[b] && !outside[b].done));
  for (const key of open.keys()) for (const b of blockers(key)) { edges.push([b, key]); tied.add(b).add(key); }
  const busy = new Set();
  for (const start of open.keys()) {
    if (layer.has(start)) continue;
    const stack = [{ key: start, left: blockers(start), depth: 0 }];
    busy.add(start);
    while (stack.length) {
      const at = stack.at(-1), b = at.left[0];
      if (b === undefined) {
        layer.set(at.key, at.depth);
        busy.delete(at.key);
        stack.pop();
        continue;
      }
      if (!layer.has(b) && !busy.has(b)) {
        busy.add(b);
        stack.push({ key: b, left: blockers(b), depth: 0 });
        continue;
      }
      if (busy.has(b)) loops.push(`${b}>${at.key}`);
      else at.depth = Math.max(at.depth, layer.get(b) + 1);
      at.left.shift();
    }
  }
  return { layer, loops, loose: [...open.keys()].filter((k) => !tied.has(k)).length, edges };
}

const NS = "http://www.w3.org/2000/svg";
const svgEl = (tag, attrs) => {
  const el = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
  return el;
};
const px = (el, at) => { for (const [k, v] of Object.entries(at)) el.style.setProperty(k, `${v}px`); return el; };
const classes = (...list) => list.filter(Boolean).join(" ");
const NW = 224, NH = 86, CW = 296, RH = 106, TOP = 40;

/** Groups of tied tickets, the largest first, each with its own rows. */
function places(nodes, edges, layer) {
  const next = new Map([...nodes].map((k) => [k, []])), up = new Map(), pos = new Map(), seen = new Set(), groups = [];
  for (const [a, b] of edges) {
    next.get(a).push(b);
    next.get(b).push(a);
    if (!up.has(b)) up.set(b, a);
  }
  for (const k of nodes) {
    if (seen.has(k)) continue;
    const group = [], todo = [k];
    seen.add(k);
    while (todo.length) {
      const x = todo.pop();
      group.push(x);
      for (const y of next.get(x)) if (!seen.has(y)) { seen.add(y); todo.push(y); }
    }
    groups.push(group);
  }
  let top = TOP, last = 0;
  for (const group of groups.sort((a, b) => b.length - a.length)) {
    const cols = new Map(), y = (k) => pos.get(up.get(k))?.y ?? 0;
    for (const k of group) {
      const l = layer.get(k);
      if (!cols.has(l)) cols.set(l, []);
      cols.get(l).push(k);
    }
    for (const l of [...cols.keys()].sort((a, b) => a - b)) {
      cols.get(l).sort((a, b) => y(a) - y(b)).forEach((k, i) => pos.set(k, { x: l * CW, y: top + i * RH }));
      last = Math.max(last, l);
    }
    top += Math.max(...[...cols.values()].map((c) => c.length)) * RH + 18;
  }
  return { pos, last, width: last * CW + NW, height: top };
}

function chart(model, ui, go, { layer, loops }, edges, nodes, here, by) {
  const { pos, last, width, height } = places(nodes, edges, layer), loop = new Set(loops);
  const dag = px(make("div", "w21-dag"), { width, height });
  for (let l = 0; l <= last; l++) {
    const h = px(make("div", "w21-wv"), { left: l * CW, width: NW });
    h.append(make("b", "", `Wave ${l}`), l ? `waits on wave ${l - 1}` : "runs or can start now");
    dag.append(h);
  }
  const svg = svgEl("svg", { width, height, "aria-hidden": "true" }), defs = svgEl("defs", {});
  const marker = svgEl("marker", { id: "w21-arrow", viewBox: "0 0 8 8", refX: 7, refY: 4, markerWidth: 7, markerHeight: 7, orient: "auto" });
  marker.append(svgEl("path", { d: "M1 1l6 3-6 3", class: "w21-arrow" }));
  defs.append(marker);
  svg.append(defs);
  const dim = (k) => by.has(k) && !match(by.get(k), ui), paths = [];
  for (const [a, b] of edges) {
    const x1 = pos.get(a).x + NW, y1 = pos.get(a).y + NH / 2, x2 = pos.get(b).x - 2, y2 = pos.get(b).y + NH / 2, dx = Math.max(14, (x2 - x1) / 2);
    const p = svgEl("path", {
      d: `M${x1} ${y1}C${x1 + dx} ${y1} ${x2 - dx} ${y2} ${x2} ${y2}`, "marker-end": "url(#w21-arrow)",
      class: classes("w21-edge", loop.has(`${a}>${b}`) ? "w21-loop" : !here.has(a) && "w21-out", dim(a) && dim(b) && "w21-dim"),
    });
    svg.append(p);
    paths.push([a, b, p]);
  }
  dag.append(svg);
  const unread = new Set(model.stages.filter((s) => s.unread).map((s) => s.id)), cards = new Map(), labels = new Map(model.stages.flatMap((s) => s.steps.map((x) => [x.id, x.label])));
  for (const k of nodes) {
    const t = by.get(k), o = model.outside[k], ghost = !here.has(k), title = t?.title ?? o.title, step = t && (labels.get(t.step) ?? t.step);
    const n = px(make("div", classes("w21-nd", ghost && "w21-out", dim(k) && "w21-dim")), { left: pos.get(k).x, top: pos.get(k).y });
    const name = tip(btn("w21-ndt", title, () => go({ t: k })), title), small = make("small");
    n.dataset.ticket = k;
    small.append(make("span", "", !ghost ? step : t ? `Outside these filters · ${step}` : o.version ? `Other version · ${o.version}` : "In no version"), jiraLink(model, k));
    for (const pr of t?.prs ?? []) small.append(prLink(model, pr));
    n.append(t && unread.has(stageOf(t)) ? unreadMark() : swatch(t ? stageOf(t) : "todo"), name, small);
    cards.set(k, n);
    dag.append(n);
    const hot = (on) => {
      dag.classList.toggle("w21-focus", on);
      n.classList.toggle("w21-hot", on);
      for (const [a, b, p] of paths) {
        if (a !== k && b !== k) continue;
        p.classList.toggle("w21-hot", on);
        cards.get(a === k ? b : a).classList.toggle("w21-hot", on);
      }
    };
    n.onmouseenter = name.onfocus = () => hot(true);
    n.onmouseleave = name.onblur = () => hot(false);
  }
  const frame = make("div", "w21-dagwrap");
  frame.append(dag);
  return frame;
}

export function waves(model, ui, go) {
  const root = make("div", "w21-waves w21-fv"), wrap = make("div", "w21-scroll"), grid = make("div", "w21-grid"), stages = columns(model, ui);
  const all = kept(model, ui), here = new Set(all.map((t) => t.key)), by = new Map(model.tickets.filter(isOpen).map((t) => [t.key, t]));
  grid.style.setProperty("grid-template-columns", `minmax(176px, 1.7fr)${stages.length ? ` repeat(${stages.length}, minmax(76px, 1fr))` : ""}`);
  flowHead(grid, model, ui, go, all);
  wrap.append(grid);
  root.append(filters(model, ui, go), wrap);

  const found = layers(model.tickets, model.outside), edges = found.edges.filter(([, b]) => here.has(b)), nodes = new Set(edges.flat());
  const total = [];
  for (const t of all) total[found.layer.get(t.key)] = (total[found.layer.get(t.key)] ?? 0) + 1;
  const cap = make("div", "w21-cap"), loops = edges.filter(([a, b]) => found.loops.includes(`${a}>${b}`)).length;
  cap.append(make("b", "", "Waves"), `${many(all.length, "open ticket")} in ${many(total.length, "wave")}`);
  if (loops) cap.append(make("span", "w21-stop", `${many(loops, "loop")}: tickets that wait on each other.`));
  const strip = make("div", "w21-wstrip"), running = all.filter((t) => stageOf(t) !== "todo").length;
  [...total].forEach((n = 0, l) => {
    const b = make("div", "w21-wb");
    b.dataset.wave = l;
    b.style.setProperty("flex", `${Math.max(n, all.length / 14)} 0 0`);
    b.append(make("b", "", `Wave ${l}`), make("span", "", fmt(n)));
    if (!l) b.append(btn("", `${fmt(running)} in flight · open Live`, () => go({ view: "live", zoom: "", step: "" })));
    strip.append(b);
  });
  const tied = all.filter((t) => nodes.has(t.key)).length;
  root.append(cap, strip, make("div", "w21-hint", `Wave 0 runs or can start now. It refills from wave 1 as work merges, and empties when the version is done. The chart below shows the ${many(tied, "ticket")} tied to another. ${fmt(all.length - tied)} more wait on nothing here.`));
  if (model.closed) {
    const closed = new Set(model.closed.map((t) => t.key)), missing = new Set(all.flatMap((t) => t.blockedBy).filter((k) => !by.has(k) && !closed.has(k) && !model.outside[k]));
    if (missing.size) root.append(make("div", "w21-hint", `Named as a blocker but not found, so it holds nothing: ${[...missing].join(", ")}`));
  }
  if (!nodes.size) root.append(make("div", "w21-none", "Nothing here waits on anything else."));
  else root.append(chart(model, ui, go, found, edges, nodes, here, by), make("div", "w21-hint", "Dashed box: a blocker outside this version or these filters. Red line: a loop. A step picked in the header keeps its tickets bright and dims the rest."));
  return root;
}
