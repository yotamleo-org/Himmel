// The Waves view: open work by the depth of its blockers. Wave 0 runs or can start now; each wave waits for the one before it.
import { filters, match } from "./status-breakdown.js";
import { KINDS, byPlace, kindOf, says, weigh, whose, withItems } from "./status-items.js";
import { btn, columns, flowHead, fmt, idLink, isOpen, kept, make, many, prLink, stageOf, swatch, tip } from "./status-live.js";
import { chev, ticketHref, trackerWord, unreadMark } from "./status.js";

export { cardsOf } from "./status-items.js";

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
const FAN = 3, DRAWN = 60, FLAT = 20, MORE = 40, OFF_TRACK_SHOWN = 15, HELD_SHOWN = 6;
const REASON_ORDER = [
  ["dropped", "dropped"],
  ["no-version", "no version"],
  ["later-version", "later version"],
  ["other-version", "other version"],
  ["no-line", "not in any line"],
];

export function blockerReasonText(item) {
  if (item.reason === "dropped") return "dropped";
  if (item.reason === "no-version") return "no version";
  if (item.reason === "later-version") return item.version ? `later version (${item.version})` : "later version";
  if (item.reason === "other-version") return item.version ? `other version (${item.version})` : "other version";
  return "not in any line";
}

function boardTicketLink(key, label, cls, go) {
  const a = make("a", cls, label);
  a.setAttribute("href", `#/status?t=${encodeURIComponent(key)}`);
  a.onclick = (e) => {
    if (e && (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || e.button)) return;
    e?.preventDefault?.();
    go({ t: key });
  };
  return a;
}

function jiraOutLink(model, key) {
  const href = ticketHref(model, key);
  if (!href) return null;
  const a = make("a", "w21-mono w21-ot-jira", `${trackerWord(model)} ↗`);
  a.setAttribute("href", href);
  a.setAttribute("target", "_blank");
  a.setAttribute("rel", "noopener noreferrer");
  return a;
}

function offTrackBlock(model, ui, go, here, by) {
  const raw = model.offTrackBlockers ?? [];
  if (!raw.length) return null;
  const filtered = here.size < by.size;
  const needle = (ui.q ?? "").trim().toLowerCase();
  const items = [];
  for (const item of raw) {
    if (!filtered) {
      items.push(item);
      continue;
    }
    const held = item.blocks.filter((k) => here.has(k));
    const selfMatch = needle && (item.key.toLowerCase().includes(needle) || item.title.toLowerCase().includes(needle));
    if (held.length) items.push({ ...item, blocks: held });
    else if (selfMatch) items.push(item);
  }
  if (!items.length) return null;

  const box = make("section", "w21-offtrack");
  box.setAttribute("aria-label", "Off-track blockers");
  if (items.some((x) => x.reason === "dropped")) box.dataset.hasDropped = "1";

  const counts = new Map();
  for (const item of items) counts.set(item.reason, (counts.get(item.reason) ?? 0) + 1);
  const summary = REASON_ORDER.filter(([id]) => counts.has(id)).map(([id, label]) => `${fmt(counts.get(id))} ${label}`).join(" · ");

  const head = make("div", "w21-ot-head");
  head.append(make("b", "", "Off-track blockers"), make("span", "w21-n", fmt(items.length)), make("span", "w21-ot-sum", summary));
  box.append(head);

  const shown = ui.woff ?? OFF_TRACK_SHOWN;
  const list = make("ul", "w21-ot-list");
  for (const item of items.slice(0, shown)) {
    const row = make("li", "w21-ot-row");
    row.dataset.blocker = item.key;
    row.dataset.reason = item.reason;

    const main = make("div", "w21-ot-main");
    const badge = make("span", "w21-ot-badge", blockerReasonText(item));
    badge.dataset.reason = item.reason;
    const title = tip(btn("w21-ot-title", item.title, () => go({ t: item.key })), item.title);
    const links = make("span", "w21-ot-links");
    links.append(boardTicketLink(item.key, `${item.key} · Status`, "w21-mono w21-ot-board", go));
    const jira = jiraOutLink(model, item.key);
    if (jira) links.append(jira);
    if (item.jira) links.append(make("span", "w21-ot-jira-state", item.jira));
    main.append(badge, title, links);

    const holds = make("div", "w21-ot-holds");
    holds.append(make("span", "w21-ot-holds-lbl", "Holds up "));
    const visibleBlocks = item.blocks.slice(0, HELD_SHOWN);
    visibleBlocks.forEach((k, idx) => {
      if (idx) holds.append(", ");
      const target = by.get(k);
      if (target?.bare) holds.append(make("span", "w21-mono", k));
      else holds.append(tip(boardTicketLink(k, k, "w21-mono w21-ot-held", go), target?.title ?? ""));
    });
    if (item.blocks.length > HELD_SHOWN) {
      holds.append(tip(make("span", "w21-ot-more-held", ` +${fmt(item.blocks.length - HELD_SHOWN)} more`), item.blocks.slice(HELD_SHOWN).join(", ")));
    }

    row.append(main, holds);
    list.append(row);
  }
  box.append(list);
  if (items.length > shown) {
    box.append(btn("w21-more", `Show more · ${fmt(items.length - shown)} left`, () => go({ woff: shown + MORE })));
  }
  return box;
}

function groupsOf(nodes, edges) {
  const next = new Map([...nodes].map((k) => [k, []])), seen = new Set(), groups = [];
  for (const [a, b] of edges) {
    next.get(a).push(b);
    next.get(b).push(a);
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
  return groups.sort((a, b) => b.length - a.length);
}

/**
 * A blocker with many cards waiting on it keeps the first few, those that hold back the most themselves. Returns
 * card -> the drawn blocker it is folded under; a card that another drawn card leads to stays.
 */
export function foldFans(nodes, edges, layer, loops, open = []) {
  const loop = new Set(loops), after = new Map(), from = new Map(), cut = new Set(), under = new Map();
  for (const [a, b] of edges) {
    if (loop.has(`${a}>${b}`)) continue;
    after.set(a, [...(after.get(a) ?? []), b]);
    from.set(b, [...(from.get(b) ?? []), a]);
  }
  const holds = (k) => after.get(k)?.length ?? 0;
  for (const [a, list] of after) {
    if (list.length <= FAN + 1 || open.includes(a)) continue;
    for (const b of [...list].sort((x, y) => holds(y) - holds(x)).slice(FAN)) cut.add(`${a}>${b}`);
  }
  for (const k of [...nodes].sort((a, b) => layer.get(a) - layer.get(b))) {
    const ups = from.get(k) ?? [];
    if (!ups.length || ups.some((a) => !under.has(a) && !cut.has(`${a}>${k}`))) continue;
    under.set(k, ups.find((a) => !under.has(a)) ?? under.get(ups[0]));
  }
  return under;
}

/**
 * Each group with its own rows: a card stands beside the first card that waits for it, and what holds back the most comes first.
 * folds: the drawn blocker -> how much is folded under it; that line gets a place too. holds: how many cards wait for a card.
 */
export function places(groups, edges, layer, folds, holds) {
  const up = new Map(), down = new Map(), pos = new Map(), most = (a, b) => (holds.get(b) ?? 0) - (holds.get(a) ?? 0);
  for (const [a, b] of edges) if (layer.get(a) < layer.get(b) && !(layer.get(up.get(b)) >= layer.get(a))) up.set(b, a);
  for (const [b, a] of up) down.set(a, [...(down.get(a) ?? []), b]);
  let top = TOP, last = 0;
  for (const group of groups) {
    const free = [];
    const put = (k, l, from) => {
      const next = (down.get(k) ?? []).sort(most).map((b) => [b, layer.get(b)]);
      if (folds.has(k)) next.push([`+${k}`, l + 1]);
      let row = Math.max(from, free[l] ?? 0);
      next.forEach(([b, at], i) => {
        const got = put(b, at, row);
        if (!i) row = got;
      });
      free[l] = row + 1;
      last = Math.max(last, l);
      pos.set(k, { x: l * CW, y: top + row * RH });
      return row;
    };
    for (const k of group.filter((x) => !up.has(x)).sort(most)) put(k, layer.get(k), 0);
    top += free.reduce((a, b) => Math.max(a, b), 0) * RH + 18;
  }
  return { pos, last, width: last * CW + NW, height: top };
}

function cardMaker(model, ui, go, here, by, offTrackByKey) {
  const unread = new Set(model.stages.filter((s) => s.unread).map((s) => s.id)), labels = new Map(model.stages.flatMap((s) => s.steps.map((x) => [x.id, x.label])));
  return (k, dim = false) => {
    const t = here.get(k) ?? by.get(k), o = model.outside[k], ghost = !here.has(k), title = t?.title ?? o.title, step = t && says(t, labels.get(t.step) ?? t.step), own = t ? whose(t) : "";
    const issue = offTrackByKey.get(k);
    const n = make("div", classes("w21-nd", ghost && "w21-out", issue && "w21-nd-offtrack", dim && "w21-dim")), page = !(t?.bare || k.startsWith("#"));
    const name = tip(page ? btn("w21-ndt", title, () => go({ t: k })) : make("span", "w21-ndt", title), [t?.full ?? title, own && step, own, own && t.note].filter(Boolean).join("\n")), small = make("small");
    n.dataset.ticket = k;
    if (issue) n.dataset.offtrackReason = issue.reason;
    if (!page) name.tabIndex = 0;
    const sub = !ghost
      ? (issue ? `${step} · ${blockerReasonText(issue)}` : step)
      : t
        ? `Outside these filters · ${step}`
        : issue
          ? blockerReasonText(issue)
          : o.version ? `Other version · ${o.version}` : o.unlisted ? "Not on the list" : "In no version";
    small.append(make("span", "", sub));
    if (!k.startsWith("#")) small.append(idLink(model, t ?? { key: k }));
    const prs = t?.prs ?? [];
    for (const pr of own && prs.length > 1 ? prs.slice(0, 1) : prs) small.append(prLink(model, pr));
    if (own && prs.length > 1) small.append(tip(make("span", "", `+${prs.length - 1}`), prs.slice(1).map((p) => `PR #${p.number}`).join(", ")));
    if (own) small.append(make("span", "w21-own", own));
    n.append(t && unread.has(stageOf(t)) ? unreadMark() : swatch(t ? stageOf(t) : "todo"), name, small);
    return n;
  };
}

function chart(ui, go, { layer, loops }, groups, edges, folds, holds, here, by, card) {
  const { pos, last, width, height } = places(groups, edges, layer, folds, holds), loop = new Set(loops);
  const dag = px(make("div", "w21-dag"), { width, height }), heads = make("div", "w21-wvs");
  for (let l = 0; l <= last; l++) {
    const h = px(make("div", "w21-wv"), { left: l * CW, width: NW });
    h.append(make("b", "", `Wave ${l}`), l ? `waits on wave ${l - 1}` : "runs or can start now");
    heads.append(h);
  }
  dag.append(heads);
  const svg = svgEl("svg", { width, height, "aria-hidden": "true" }), defs = svgEl("defs", {});
  const marker = svgEl("marker", { id: "w21-arrow", viewBox: "0 0 8 8", refX: 7, refY: 4, markerWidth: 7, markerHeight: 7, orient: "auto" });
  marker.append(svgEl("path", { d: "M1 1l6 3-6 3", class: "w21-arrow" }));
  defs.append(marker);
  svg.append(defs);
  const dim = (k) => by.has(k) && !match(by.get(k), ui), paths = [];
  for (const [a, b] of [...edges, ...[...folds.keys()].map((k) => [k, `+${k}`])]) {
    const x1 = pos.get(a).x + NW, y1 = pos.get(a).y + NH / 2, x2 = pos.get(b).x - 2, y2 = pos.get(b).y + NH / 2, dx = Math.max(14, (x2 - x1) / 2);
    const p = svgEl("path", {
      d: `M${x1} ${y1}C${x1 + dx} ${y1} ${x2 - dx} ${y2} ${x2} ${y2}`, "marker-end": "url(#w21-arrow)",
      class: classes("w21-edge", loop.has(`${a}>${b}`) ? "w21-loop" : !here.has(a) && "w21-out", dim(a) && (dim(b) || folds.has(a)) && "w21-dim"),
    });
    svg.append(p);
    paths.push([a, b, p]);
  }
  dag.append(svg);
  const cards = new Map();
  for (const [k, n] of folds) cards.set(`+${k}`, px(btn("w21-more w21-fan", `Show more · ${fmt(n)} left`, () => go({ wfans: [...(ui.wfans ?? []), k] })), { left: pos.get(`+${k}`).x, top: pos.get(`+${k}`).y }));
  for (const k of groups.flat()) cards.set(k, px(card(k, dim(k)), { left: pos.get(k).x, top: pos.get(k).y }));
  for (const [k, n] of cards) {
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
    const name = n.querySelector(".w21-ndt") ?? n;
    n.onmouseenter = name.onfocus = () => hot(true);
    n.onmouseleave = name.onblur = () => hot(false);
  }
  const frame = make("div", "w21-dagwrap");
  frame.append(dag);
  return frame;
}

function looseGroups(loose, ui, go, card) {
  const box = make("div", "w21-free"), total = weigh(loose), said = KINDS.map(([id, name]) => [id, name, loose.filter((t) => kindOf(t) === id).sort(byPlace)]).filter(([, , list]) => list.length);
  const head = make("div", "w21-cap");
  head.append(make("b", "", "Tied to nothing"), make("span", "w21-n", fmt(total)), "All of it is wave 0: no other card has to land first.");
  box.append(head);
  box.style.setProperty("--name", `${Math.max(...said.map(([, name]) => name.length))}ch`);
  box.style.setProperty("--digits", `${fmt(total).length}ch`);
  for (const [id, name, list] of said) {
    const state = ui.wfree?.[id] ?? {}, open = state.open ?? loose.length <= FLAT, shown = state.rows ?? FLAT, n = weigh(list);
    const keep = (patch) => go({ wfree: { ...ui.wfree, [id]: { open, ...state, ...patch } } });
    const group = make("div", "w21-grp"), bar = make("div", "w21-cap"), fold = btn("w21-fold", "", () => keep({ open: !open })), share = make("span", "w21-share"), part = make("i");
    group.dataset.free = id;
    fold.setAttribute("aria-expanded", String(open));
    share.setAttribute("aria-hidden", "true");
    part.style.setProperty("width", `${Math.max(2, Math.round((100 * n) / total))}%`);
    share.append(part);
    fold.append(chev(), make("b", "", name), make("span", "w21-n", fmt(n)), share);
    bar.append(fold);
    group.append(bar);
    if (open) {
      const flat = make("div", "w21-flat");
      flat.append(...list.slice(0, shown).map((t) => card(t.key)));
      group.append(flat);
      if (list.length > shown) group.append(btn("w21-more", `Show more · ${fmt(weigh(list.slice(shown)))} left`, () => keep({ rows: shown + MORE })));
    }
    box.append(group);
  }
  return box;
}

const FEW = 6;
export function waves(given, ui, go) {
  const model = withItems(given), { work } = given;
  const root = make("div", "w21-waves w21-fv"), wrap = make("div", "w21-scroll"), grid = make("div", "w21-grid"), stages = columns(model, ui);
  const all = kept(model, ui), here = new Map(all.map((t) => [t.key, t])), by = new Map(model.tickets.filter(isOpen).map((t) => [t.key, t]));
  grid.style.setProperty("grid-template-columns", `minmax(176px, 1.7fr)${stages.length ? ` repeat(${stages.length}, minmax(76px, 1fr))` : ""}`);
  flowHead(grid, model, ui, go, all);
  wrap.append(grid);
  root.append(filters(given, ui, go, work), wrap);

  const found = layers(model.tickets, model.outside), edges = found.edges.filter(([, b]) => here.has(b)), nodes = new Set(edges.flat());
  const total = [];
  for (const t of all) total[found.layer.get(t.key)] = (total[found.layer.get(t.key)] ?? 0) + weigh([t]);
  const cap = make("div", "w21-cap"), loops = edges.filter(([a, b]) => found.loops.includes(`${a}>${b}`)).length, bare = all.filter((t) => !t.rows).length;
  cap.append(make("b", "", "Waves"), `${work ? `${many(weigh(all) - bare, "row")} of open work${bare ? ` and ${many(bare, "ticket")} on no row` : ""}` : many(all.length, "open ticket")} in ${many(total.length, "wave")}`);
  if (loops) cap.append(make("span", "w21-stop", `${many(loops, "loop")}: ${work ? "cards" : "tickets"} that wait on each other.`));
  const strip = make("div", "w21-wstrip"), whole = weigh(all), running = weigh(all.filter((t) => stageOf(t) !== "todo"));
  [...total].forEach((n = 0, l) => {
    const b = make("div", "w21-wb");
    b.dataset.wave = l;
    b.style.setProperty("flex", `${Math.max(n, whole / 14)} 0 0`);
    b.append(make("b", "", `Wave ${l}`), make("span", "", fmt(n)));
    if (!l) b.append(btn("", `${fmt(running)} in flight · open Live`, () => go({ view: "live", zoom: "", step: "" })));
    strip.append(b);
  });
  const tied = weigh(all.filter((t) => nodes.has(t.key))), free = all.filter((t) => !nodes.has(t.key));
  root.append(cap, strip, make("div", "w21-hint", `Wave 0 runs or can start now. It refills from wave 1 as work merges, and empties when the version is done. ${work
    ? `The chart below shows the ${fmt(tied)} tied to another, the ones that hold back the most first. ${fmt(whole - tied)} more are tied to nothing and stand under it.`
    : `The chart below shows the ${many(tied, "ticket")} tied to another. ${fmt(whole - tied)} more wait on nothing here.`}`));
  if (model.closed) {
    const closed = new Set(model.closed.map((t) => t.key)), missing = [...new Set(all.flatMap((t) => t.blockedBy).filter((k) => !by.has(k) && !closed.has(k) && !model.outside[k]))];
    const more = missing.length - FEW;
    if (missing.length) root.append(tip(make("div", "w21-hint", `Named as a blocker but not found, so it holds nothing: ${missing.slice(0, more > 1 ? FEW : undefined).join(", ")}${more > 1 ? ` and ${fmt(more)} more` : ""}`), missing.join(", ")));
  }
  const offTrackPanel = offTrackBlock(model, ui, go, here, by);
  if (offTrackPanel) root.append(offTrackPanel);
  const offTrackByKey = new Map((model.offTrackBlockers ?? []).map((item) => [item.key, item]));
  const card = cardMaker(model, ui, go, here, by, offTrackByKey);
  if (!nodes.size) root.append(make("div", "w21-none", "Nothing here waits on anything else."));
  else {
    const under = foldFans(nodes, edges, found.layer, found.loops, ui.wfans), groups = groupsOf(nodes, edges), room = ui.wdrawn ?? DRAWN, drawn = [], folds = new Map(), holds = new Map();
    const size = (keys) => weigh(keys.flatMap((k) => here.get(k) ?? []));
    for (const [a] of edges) holds.set(a, (holds.get(a) ?? 0) + 1);
    let seen = 0, left = 0;
    for (const group of groups) {
      if (seen >= room) { left += size(group); continue; }
      const now = group.filter((k) => !under.has(k));
      for (const k of group) if (under.has(k)) folds.set(under.get(k), (folds.get(under.get(k)) ?? 0) + size([k]));
      drawn.push(now);
      seen += now.length;
    }
    const shown = new Set(drawn.flat());
    root.append(chart(ui, go, found, drawn, edges.filter(([a, b]) => shown.has(a) && shown.has(b)), folds, holds, here, by, card));
    if (left) root.append(btn("w21-more", `Show more · ${fmt(left)} left`, () => go({ wdrawn: room + MORE })));
    root.append(make("div", "w21-hint", `Dashed box: a blocker outside this version${work ? ", this list" : ""} or these filters. Red line: a loop. A step picked in the header keeps its tickets bright and dims the rest.`));
  }
  if (work && free.length) root.append(looseGroups(free, ui, go, card));
  return root;
}
