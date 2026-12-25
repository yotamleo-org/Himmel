// The Waves view: open tickets by the depth of their blockers. Wave 0 runs or can start now; each wave waits for the one before it.
import { filters, match } from "./status-breakdown.js";
import { link, unreadMark } from "./status.js";
import { inPlace, placeChips } from "./status-now.js";
import { btn, columns, flowHead, fmt, isOpen, jiraLink, kept, make, many, pick, prLink, stageOf, swatch, tip } from "./status-live.js";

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
function places(nodes, edges, layer, rh = RH) {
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
      cols.get(l).sort((a, b) => y(a) - y(b)).forEach((k, i) => pos.set(k, { x: l * CW, y: top + i * rh }));
      last = Math.max(last, l);
    }
    top += Math.max(...[...cols.values()].map((c) => c.length)) * rh + 18;
  }
  return { pos, last, width: last * CW + NW, height: top };
}

/** The waves side by side: card(k) makes the box of k, look(a, b) the classes of the arrow from a to b. */
function drawing(nodes, edges, layer, card, look, nh = NH) {
  const { pos, last, width, height } = places(nodes, edges, layer, nh + RH - NH);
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
  const paths = [];
  for (const [a, b] of edges) {
    const x1 = pos.get(a).x + NW, y1 = pos.get(a).y + nh / 2, x2 = pos.get(b).x - 2, y2 = pos.get(b).y + nh / 2, dx = Math.max(14, (x2 - x1) / 2);
    const p = svgEl("path", { d: `M${x1} ${y1}C${x1 + dx} ${y1} ${x2 - dx} ${y2} ${x2} ${y2}`, "marker-end": "url(#w21-arrow)", class: classes("w21-edge", look(a, b)) });
    svg.append(p);
    paths.push([a, b, p]);
  }
  dag.append(svg);
  const cards = new Map();
  for (const k of nodes) {
    const n = px(card(k), { left: pos.get(k).x, top: pos.get(k).y }), name = n.querySelector(".w21-ndt");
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

function chart(model, ui, go, { layer, loops }, edges, nodes, here, by) {
  const loop = new Set(loops), dim = (k) => by.has(k) && !match(by.get(k), ui);
  const unread = new Set(model.stages.filter((s) => s.unread).map((s) => s.id)), labels = new Map(model.stages.flatMap((s) => s.steps.map((x) => [x.id, x.label])));
  const card = (k) => {
    const t = by.get(k), o = model.outside[k], ghost = !here.has(k), title = t?.title ?? o.title, step = t && (labels.get(t.step) ?? t.step);
    const n = make("div", classes("w21-nd", ghost && "w21-out", dim(k) && "w21-dim"));
    const name = tip(btn("w21-ndt", title, () => go({ t: k })), title), small = make("small");
    n.dataset.ticket = k;
    small.append(make("span", "", !ghost ? step : t ? `Outside these filters · ${step}` : o.version ? `Other version · ${o.version}` : "In no version"), jiraLink(model, k));
    for (const pr of t?.prs ?? []) small.append(prLink(model, pr));
    n.append(t && unread.has(stageOf(t)) ? unreadMark() : swatch(t ? stageOf(t) : "todo"), name, small);
    return n;
  };
  return drawing(nodes, edges, layer, card, (a, b) => classes(loop.has(`${a}>${b}`) ? "w21-loop" : !here.has(a) && "w21-out", dim(a) && dim(b) && "w21-dim"));
}

/**
 * One card for each ticket the list names, one for each row without a ticket, and one for each open ticket of the version. An
 * arrow comes from what a row or a ticket waits for. missing: rows a row waits for that are not on the list.
 */
export function cardsOf(work, tickets, outside) {
  const rows = [...work.dropped, ...work.unstarted, ...work.running, ...work.waiting];
  const cards = new Map(), byRef = new Map(), owner = new Map(), missing = [], done = new Set(tickets.filter((t) => !isOpen(t)).map((t) => t.key));
  for (const [k, o] of Object.entries(outside)) if (o.done) done.add(k);
  const card = (id, key) => cards.get(id) ?? cards.set(id, { id, key, rows: [], prs: new Set(), after: new Set(), ticket: null }).get(id);
  const own = (n, c) => { c.prs.add(n); if (!owner.has(n)) owner.set(n, c.id); };
  for (const r of rows) {
    const c = card(r.key ?? r.ref, r.key);
    c.rows.push(r);
    byRef.set(r.ref, c.id);
    for (const n of [...r.named, ...r.prs]) own(n, c);
  }
  for (const t of tickets.filter(isOpen)) {
    const c = card(t.key, t.key);
    c.ticket = t;
    for (const p of t.prs ?? []) own(p.number, c);
  }
  const open = work.offRows && new Set([...work.offRows, ...rows.flatMap((r) => r.prs)]);
  const tie = (c, id, key) => { if (id !== c.id) c.after.add(card(id, key).id); };
  for (const c of [...cards.values()]) {
    for (const b of c.ticket?.blockedBy ?? []) if (!done.has(b) && (cards.has(b) || outside[b])) tie(c, b, b);
    for (const r of c.rows) {
      for (const a of r.after) {
        if ("key" in a) { if (!done.has(a.key)) tie(c, a.key, a.key); }
        else if ("pr" in a) { if (!open || open.has(a.pr)) tie(c, owner.get(a.pr) ?? `#${a.pr}`, null); }
        else if (byRef.has(a.ref)) tie(c, byRef.get(a.ref), null);
        else missing.push([r.ref, a.ref]);
      }
    }
  }
  return { cards, missing };
}

/** Whether the group of cards tied to nothing is open, so that a redraw does not close it. */
let looseOpen = false;
/** The list of open work in waves, with the version's open tickets beside it. */
function listWaves(model, ui, go) {
  const { work } = model, root = make("div", "w21-waves w21-fv w21-lw");
  const { cards, missing } = cardsOf(work, model.tickets, model.outside);
  const found = layers([...cards.values()].map((c) => ({ key: c.id, blockedBy: [...c.after], step: "todo/waits" })), {});
  const wave = (id) => found.layer.get(id), filtered = !!(ui.place || ui.who);
  const fits = (r) => inPlace(ui)(r) && (!ui.who || (ui.who === "none" ? !r.who : r.who === ui.who));
  const shown = new Map();
  for (const c of cards.values()) {
    const rows = c.rows.filter(fits);
    if (ui.wave && String(wave(c.id)) !== ui.wave) continue;
    if (rows.length || (!filtered && c.ticket)) shown.set(c.id, rows);
  }
  const edges = found.edges.filter(([, b]) => shown.has(b)), nodes = new Set(edges.flat()), loop = new Set(found.loops);
  const total = [];
  for (const [id, rows] of shown) total[wave(id)] = (total[wave(id)] ?? 0) + rows.length;
  const count = total.reduce((n, x) => n + (x ?? 0), 0), onRows = [...shown.values()].filter((r) => r.length).length, bare = shown.size - onRows;

  const bar = make("div", "w21-places"), everyone = [...new Set([...cards.values()].flatMap((c) => c.rows.map((r) => r.who)).filter(Boolean))].sort();
  const depths = [...new Set([...cards.keys()].map(wave))].sort((a, b) => a - b);
  bar.append(pick("Person", [["", "Everybody"], ["none", "Nobody has it"], ...everyone.map((w) => [w, w])], ui.who ?? "", (who) => go({ who })),
    pick("Wave", [["", "All waves"], ...depths.map((l) => [String(l), `Wave ${l}`])], ui.wave ?? "", (w) => go({ wave: w })));

  const cap = make("div", "w21-cap"), loops = edges.filter(([a, b]) => loop.has(`${a}>${b}`)).length;
  cap.append(make("b", "", "Waves"), `${many(count, "row")} of open work on ${many(onRows, "card")} in ${many(total.filter((n) => n !== undefined).length, "wave")}`);
  if (loops) cap.append(make("span", "w21-stop", `${many(loops, "loop")}: cards that wait on each other.`));
  const strip = make("div", "w21-wstrip");
  total.forEach((n, l) => {
    const b = make("div", "w21-wb");
    b.dataset.wave = l;
    b.style.setProperty("flex", `${Math.max(n, count / 14)} 0 0`);
    b.append(make("b", "", `Wave ${l}`), make("span", "", fmt(n)));
    strip.append(b);
  });
  root.append(placeChips(ui, go), bar, cap, strip);
  const note = (text) => root.append(make("div", "w21-hint", text));
  if (bare) note(`${many(bare, "open ticket")} of this version on no row: with a card, and not in the number of rows.`);
  if (work.lost) note(`${many(work.lost, "row")} of the list could not be taken in and got no card.`);
  if (missing.length) note(`No arrow is drawn for ${many(missing.length, "wait")} on a row that is not on the list: ${missing.map(([a, b]) => `${a} waits for ${b}`).join(", ")}.`);

  const card = (id) => {
    const c = cards.get(id), rows = shown.get(id), all = rows?.length ? rows : c.rows, out = !rows;
    const title = c.ticket?.title ?? all[0]?.text ?? model.outside[id]?.title ?? (id.startsWith("#") ? `Pull request ${id}` : id);
    const n = make("div", classes("w21-nd", out && "w21-out")), small = make("small");
    const name = tip(c.ticket ? btn("w21-ndt", title, () => go({ t: id })) : make("span", "w21-ndt", title), [title, ...all.slice(c.ticket ? 0 : 1).map((r) => r.text)].join(" / "));
    name.tabIndex = 0;
    n.dataset.card = id;
    const say = (text) => text && small.append(make("span", "", text));
    if (c.key) small.append(jiraLink(model, c.key));
    else say(all[0]?.ref);
    say(!c.rows.length ? (c.ticket ? "On no row" : "Not on the list") : out ? "Outside these filters" : "");
    say([...new Set(all.map((r) => (r.place ? `Place ${r.place}` : "No place")))].join(", "));
    say([...new Set(all.map((r) => (r.who ? `With ${r.who}` : "Nobody has it")))].join(", "));
    say(all.length > 1 ? `${all.length} rows` : "");
    for (const pr of c.prs) small.append(link(model.prBase && `${model.prBase}/pull/${pr}`, `#${pr} ${work.prState?.[pr] ?? (work.offRows ? "not open" : "state unknown")}`));
    for (const tag of new Set(all.flatMap((r) => r.tags))) small.append(make("em", "", tag));
    n.append(swatch(c.ticket ? stageOf(c.ticket) : "todo"), name, small);
    return n;
  };
  const loose = [...shown.keys()].filter((id) => !nodes.has(id));
  if (loose.length) {
    const fold = make("details", "w21-loose"), list = make("div");
    fold.append(make("summary", "", `Wave 0: ${many(loose.length, "card")} tied to nothing`), list);
    const fill = () => { if (fold.open && !list.childElementCount) list.append(...loose.map(card)); };
    fold.open = looseOpen;
    fill();
    fold.ontoggle = () => { looseOpen = fold.open; fill(); };
    root.append(fold);
  }
  if (!nodes.size) root.append(make("div", "w21-none", "Nothing here waits on anything else."));
  else root.append(drawing(nodes, edges, found.layer, card, (a, b) => (loop.has(`${a}>${b}`) ? "w21-loop" : !shown.has(a) && "w21-out"), 128));
  return root;
}

export function waves(model, ui, go) {
  if (model.work) return listWaves(model, ui, go);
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
