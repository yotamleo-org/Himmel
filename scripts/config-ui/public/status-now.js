// The first view of the Status page: what is going on, what needs the operator and what nobody has, in sentences, then the lists behind them.
import { btn, fmt, link, make } from "./status.js";
import { unreadList } from "./status-notes.js";
import { alertBlock } from "./status-alerts.js";

const MIN = 60_000, HOUR = 60 * MIN, SHOWN = 8, PARKED_SHOWN = 5;
const FRONT_STATES = ["BEING BUILT", "WAITS FOR YOU", "IN REVIEW", "PART ON MAIN", "NOT KNOWN", "LET GO", "MERGING", "WAITING", "BLOCKED", "MERGED", "NOBODY", "WAITS", "NEXT"];
const FRONT_STATE = new RegExp(`^(${FRONT_STATES.join("|")})(?::\\s*|\\s+[—–-](?:\\s+|$)|$)`);
const FRONT_PRIO = /^(Highest|High|Medium|Low|Lowest)(?:[,;:]\s*|\.\s+|\s*[·—–]\s*|\s+-\s+|\s+(?=\()|\.?$)/i;

export function parseFrontNote(note) {
  const m = FRONT_STATE.exec(note);
  if (!m) return { state: "", priority: "", text: note };
  const after = note.slice(m[0].length), p = FRONT_PRIO.exec(after);
  if (!p) return { state: m[1].toLowerCase(), priority: "", text: after };
  return { state: m[1].toLowerCase(), priority: p[1][0].toUpperCase() + p[1].slice(1).toLowerCase(), text: after.slice(p[0].length) };
}

function frontNote(note) {
  const { state, priority, text } = parseFrontNote(note);
  if (!state) return [make("p", "", note)];
  const tags = make("div", "w21-tags"), label = make("span", "w21-tag", state);
  label.dataset.state = state;
  tags.append(label);
  if (priority) {
    const prio = make("span", "w21-prio", priority);
    prio.dataset.prio = priority;
    tags.append(prio);
  }
  return text ? [tags, make("p", "", text)] : [tags];
}
const OLD = { ledger: 2 * HOUR, needs: 24 * HOUR, order: 24 * HOUR, merged: 24 * HOUR };
const NAMES = { ledger: "The list of open work", needs: "Your own list", order: "The order of work", merged: "The list of merged changes" };

export const ageWords = (ms) => {
  const m = Math.max(0, Math.floor(ms / MIN)), n = m < 60 ? [m, "minute"] : m < 48 * 60 ? [Math.floor(m / 60), "hour"] : [Math.floor(m / 1440), "day"];
  return m < 1 ? "less than a minute" : `${n[0]} ${n[1]}${n[0] === 1 ? "" : "s"}`;
};

/** "Your own list was last written 3 minutes ago." */
export function writtenLine(work, id, now) {
  const at = Date.parse(work.lists[id] ?? ""), old = !Number.isFinite(at) || now - at > OLD[id], failed = Date.parse(work.failed?.[id] ?? "");
  const written = Number.isFinite(at) ? `${NAMES[id]} was last written ${ageWords(now - at)} ago${old ? ". It is old, so this may not be true any more" : ""}.` : `${NAMES[id]} cannot be read here.`;
  const text = Number.isFinite(failed) ? `${written} It could not be read since ${ageWords(now - failed)} ago, so what stands here is from before.` : written;
  const p = make("p", old || Number.isFinite(failed) ? "w21-written w21-warn" : "w21-written", text);
  p.dataset.list = id;
  return p;
}

const pieces = (n) => `${fmt(n)} ${n === 1 ? "piece" : "pieces"} of work`;
const isAre = (n) => (n === 1 ? "is" : "are");
/** "feat(ci): [PROJ-1] the page opens" is "The page opens" */
export const plainTitle = (title) => {
  const t = title.replace(/^\w+(?:\([^)]*\))?!?:\s*/, "").replace(/\[?\b[A-Z][A-Z0-9]+-\d+\b\]?[:\s]*/g, "").trim();
  return t.charAt(0).toUpperCase() + t.slice(1);
};
const sentences = (parts) => parts.filter(Boolean).join(" ");

const PLACES = ["1", "2", "3", "4", "5", "6", "7"];
const placeName = (place) => (place ? `Place ${place}` : "No place");
export const inPlace = (ui) => (r) => !ui.place || (ui.place === "none" ? !r.place : String(r.place) === ui.place);
const GROUPS = [["running", "running"], ["waiting", "waiting"], ["unstarted", "not started"], ["dropped", "without an owner"]];
/** The rows a filter leaves, and what they add up to. */
export function listCounts(work, ui) {
  const place = inPlace(ui), fits = (r) => place(r) && (!ui.who || (ui.who === "none" ? !r.who : r.who === ui.who));
  const parts = GROUPS.map(([id, name]) => [name, work[id].filter(fits).length]);
  const busy = GROUPS.reduce((n, [id]) => n + work[id].filter((r) => r.busy && fits(r)).length, 0);
  return { total: parts.reduce((n, [, count]) => n + count, 0), parts, busy };
}
export function totalLine(work, ui) {
  const { total, parts, busy } = listCounts(work, ui), of = ui.place ? ` in ${ui.place === "none" ? "no place" : `place ${ui.place}`}` : "", by = ui.who ? ` ${ui.who === "none" ? "without an owner" : `with ${ui.who}`}` : "";
  return [make("b", "", fmt(total)), `rows of open work${of}${by}`, ...parts.map(([name, n]) => make("span", "", `${fmt(n)} ${name}`)), make("span", "", `${fmt(busy)} of them worked on now`),
    ...(work.lost ? [make("span", "w21-warn", `${fmt(work.lost)} left out`)] : [])];
}

const canRead = (m) => m.sources.git.state === "ok" && !!m.sources.git.at;
const readToday = (m, now) => canRead(m) && new Date(m.sources.git.at).toDateString() === new Date(now).toDateString();
const hasList = (work, id) => Number.isFinite(Date.parse(work.lists[id] ?? ""));

function askWords(m) {
  const { work, asks } = m, ready = asks.filter((a) => a.now !== false), later = asks.length - ready.length;
  const unread = (work.failed?.needs && `${NAMES.needs} could not be read again, so something may wait for you that is not here.`) || unreadList(m) || (m.owed.state === "absent" && !hasList(work, "needs") ? "There is no list for you on this machine." : "");
  return {
    ready: ready.length, unread, later: later ? `${fmt(later)} more can wait` : "",
    first: ready.length ? `${fmt(ready.length)} ${ready.length === 1 ? "thing waits" : "things wait"} for you now. First: ${ready[0].text}.` : unread ? "" : "Nothing waits for you right now.",
  };
}
const leftOut = (n) => `${pieces(n)} of the list could not be taken in and ${isAre(n)} not on this page.`;
const lostWords = (m) => hasList(m.work, "ledger") && (m.sources.db.state === "error" || !!m.work.failed?.ledger) && `${NAMES.ledger} could not be read again just now, so this is how it was before.`;
const behindWords = (m) => sentences([
  m.work.failed?.order && `${NAMES.order} could not be read again just now, so this is how it was before.`,
  !m.work.failed?.order && m.order?.unread && `${NAMES.order} could not be read, so it is not on this page.`,
  Object.keys(m.work.failed ?? {}).some((id) => id.startsWith("audit:")) && "An audit could not be read again just now, so its pieces are as they were before.",
]);

export function nowWords(m, now = Date.now()) {
  const { work } = m, listed = hasList(work, "ledger"), asked = askWords(m), noList = !listed && `${NAMES.ledger} cannot be read here.`;
  const lost = !noList && lostWords(m), behind = behindWords(m);
  const { running, waiting, merged, dropped, unstarted, faster, lost: left } = work, silent = new Set([...running, ...faster].filter((r) => r.why === "silent").map((r) => r.id)).size, nobody = dropped.length;
  const unowned = faster.filter((r) => !r.who).length;
  const first = faster.find((r) => r.state === "running"), adrift = work.audit?.pieces.some((p) => p.state === "nobody");
  return {
    now: sentences([
      noList || lost,
      (listed || running.length + waiting.length > 0) && `${pieces(running.length)} ${isAre(running.length)} being done, and ${fmt(waiting.length)} ${waiting.length === 1 ? "waits" : "wait"} for something.`,
      unstarted.length && `${pieces(unstarted.length)} ${isAre(unstarted.length)} not started yet.`,
      left && leftOut(left),
      first && `First in line: ${first.text}.`,
      merged.length ? `${fmt(merged.length)} ${merged.length === 1 ? "change was" : "changes were"} merged today, the last one: ${plainTitle(merged[0].title)}.` : readToday(m, now) ? "Nothing was merged today yet." : canRead(m) ? "What was merged today is not known: the list was last read before today." : "What was merged today cannot be read here.",
    ]),
    you: sentences([asked.first, asked.later && `${asked.later}: steps that come later and questions.`, asked.unread]),
    stuck: nobody || silent || noList || lost ? sentences([
      noList || lost,
      behind,
      lost && !nobody && !silent && !left && !unowned && "Nothing was stuck then.",
      nobody && `Nobody works on ${pieces(nobody)} yet. The chief hands them out.`,
      silent && `${pieces(silent)} ${silent === 1 ? "is" : "are"} marked as running, but nothing was heard for over three hours.`,
    ]) : left || unowned || behind ? sentences([
      behind,
      unowned || behind ? "Nothing on the list of open work is stuck." : "Nothing on this page is stuck.",
      unowned && `The order of work names nobody for ${pieces(unowned)}.`,
      left && `It is not known who has the ${pieces(left)} that could not be taken in.`,
    ]) : adrift ? "Nothing that runs was silent for over three hours." : "Nothing. Every piece of work has somebody, and nothing that runs was silent for over three hours.",
  };
}

const opened = new Set();
export function more(r) {
  const said = r.said?.filter(Boolean) ?? [r.waits && `Waits for: ${r.waits}`, r.wakes && `Ends when: ${r.wakes}`, r.next && `Next: ${r.next}`].filter(Boolean);
  if (!said.length && !r.key) return [];
  const box = make("details"), p = make("p", "", said.join(" · "));
  if (r.key) {
    const a = make("a", "w21-key", r.key);
    a.href = `#/status?t=${encodeURIComponent(r.key)}`;
    p.append(said.length ? " · " : "", a);
  }
  box.open = opened.has(r.id);
  box.ontoggle = () => { opened[box.open ? "add" : "delete"](r.id); };
  box.append(make("summary", "", "More"), p);
  return [box];
}

function rowOf(r, now, prBase) {
  const li = make("li"), words = make("div"), side = make("span", r.why ? "w21-warn" : "");
  li.dataset.work = r.id;
  li.dataset.place = String(r.place);
  const marks = [r.busy && make("small", "w21-busy", "A session works on it now"), ...r.prs.map((n) => link(prBase && `${prBase}/pull/${n}`, `#${n}`))].filter(Boolean);
  words.append(make("b", "", r.text), ...(r.who ? [make("small", "", `With ${r.who}`)] : []), ...marks, ...more(r));
  const state = r.why === "nobody" || r.stage === "nobody" ? "nobody has it" : r.why === "silent" ? "silent" : r.stage || (r.state === "open" ? "not started" : r.state);
  side.append(make("span", "", state), make("small", "", r.since ? `last word ${ageWords(now - Date.parse(r.since))} ago` : ""));
  li.append(words, side);
  return li;
}

export function block({ id, title, count, lead, written, rows, all, go }) {
  const box = make("section", "w21-block"), head = make("h2", "", title), ul = make("ul");
  box.dataset.block = id;
  head.append(" ", make("span", "w21-count", count === null ? "–" : fmt(count)));
  const open = all === id, shown = open ? rows : rows.slice(0, SHOWN);
  ul.append(...shown.flatMap((li, i) => (li.dataset.place !== undefined && li.dataset.place !== shown[i - 1]?.dataset.place ? [make("li", "w21-place", placeName(Number(li.dataset.place))), li] : [li])));
  box.append(head, ...(lead ? [make("p", "", lead)] : []), ...written, ul);
  if (rows.length > SHOWN) {
    const b = btn("w21-btn", open ? `Show the first ${SHOWN}` : `Show all ${fmt(rows.length)}`, () => go({ all: open ? "" : id }));
    b.setAttribute("aria-expanded", String(open));
    box.append(b);
  }
  return box;
}

export function placeChips(ui, go) {
  const chips = make("div", "w21-places");
  for (const [value, name] of [["", "All places"], ...PLACES.map((p) => [p, `Place ${p}`]), ["none", "No place"]]) {
    const b = btn("w21-chip", name, () => go({ place: value }));
    b.setAttribute("aria-pressed", String((ui.place ?? "") === value));
    chips.append(b);
  }
  return chips;
}

/** The place filter, the rows by what they do, and the open pull requests no row names. */
export function listBlocks(m, ui, go, now = Date.now()) {
  const { work } = m, el = [];
  el.push(placeChips(ui, go));
  const add = (id, title, rows, lists, lead) => el.push(block({ id, title, count: rows.length || lists.every((list) => hasList(work, list)) ? rows.length : null, lead, written: lists.map((list) => writtenLine(work, list, now)), rows: rows.map((r) => {
    const li = rowOf(r, now, m.prBase);
    if (id === "faster") delete li.dataset.place;
    return li;
  }), all: ui.all, go }));
  const kept = (rows) => rows.filter(inPlace(ui));
  add("dropped", "Dropped or without an owner", kept(work.dropped), ["ledger"], "The chief gives each of these an owner, or lets it go with a reason. You need to do nothing here.");
  if (work.unstarted.length) add("unstarted", "Not started yet", kept(work.unstarted), ["ledger"]);
  if (work.faster.length) add("faster", "Makes our own work faster", kept(work.faster), ["order", "ledger"].filter((list) => work.lists[list]), "What we change about how we work, first things first.");
  add("running", "Running", kept(work.running), ["ledger"]);
  add("waiting", "Waiting for something", kept(work.waiting), ["ledger"]);
  const off = (work.offRows ?? []).map((n) => {
    const li = make("li");
    li.append(link(m.prBase && `${m.prBase}/pull/${n}`, `#${n}`), make("span", "", "on no row"));
    return li;
  });
  el.push(block({ id: "offrows", title: "Open pull requests on no row", count: work.offRows && off.length, lead: work.offRows ? "" : "GitHub cannot be read, so this is not known.", written: [], rows: off, all: ui.all, go }));
  return el;
}

/** The order last changed at 14:05: “phones first”. */
export function orderChanged({ at, why }, now) {
  const when = new Date(at), day = when.toDateString() === new Date(now).toDateString() ? "" : `on ${when.toLocaleDateString("en-GB", { day: "numeric", month: "long" })} `;
  return `The order last changed ${day}at ${when.toTimeString().slice(0, 5)}: “${why}”.`;
}

const openList = (go) => btn("w21-btn", "Open your list", () => go({ view: "needs" }));

function topBlock(m, go, now) {
  const { top, work } = m, asked = askWords(m), box = make("div", "w21-plan");
  const warn = (text) => make("p", "w21-written w21-warn", text);
  const names = (list) => {
    const ul = make("ul");
    ul.append(...list.map((name) => make("li", "", name)));
    return ul;
  };
  const part = (id, title, ...rest) => {
    const s = make("section");
    s.dataset.top = id;
    s.append(make("h2", "", title), ...rest);
    box.append(s);
    return s;
  };
  const stale = m.sources.db.state === "error" ? `${NAMES.order} could not be read again just now, so this is how it was before.` : behindWords(m);
  if (stale) box.append(warn(stale));
  if (work.failed?.ledger) box.append(warn(lostWords(m) || `${NAMES.ledger} cannot be read here.`));
  if (work.lost) box.append(warn(leftOut(work.lost)));
  const front = part("front", "In front now"), cards = make("ol"), later = make("ol");
  for (const [i, line] of top.front.entries()) {
    const li = make("li");
    li.value = i + 1;
    li.append(make("b", "", line.title));
    if (line.note) li.append(...frontNote(line.note));
    (line.now ? cards : later).append(li);
  }
  if (!top.front.length) front.append(make("p", "", "Nothing is in front."));
  if (cards.children.length) front.append(cards);
  if (later.children.length) {
    const next = make("details", "w21-next");
    next.append(make("summary", "", `Next: ${later.children.length} more`), later);
    front.append(next);
  }
  const old = hasList(work, "needs") ? writtenLine(work, "needs", now) : null;
  const you = part("you", "Needs you", ...(asked.first ? [make("p", "", asked.first)] : []), ...(asked.later ? [make("small", "", `${asked.later}.`)] : []), ...(asked.unread ? [warn(asked.unread)] : []),
    ...(old?.className.includes("w21-warn") ? [old] : []), ...(m.asks.length ? [openList(go)] : []));
  if (asked.ready) you.dataset.waits = "1";
  part("moved", "Moved back in the last two days", ...(!top.moved ? [make("p", "", "Not known: a file owns the order of work, so what moved is not recorded here.")] : top.moved.length ? [names(top.moved), make("small", "", "Nothing is lost. They come after what is in front.")] : [make("p", "", "Nothing.")]));
  if (top.parked.length) {
    const shown = top.parked.slice(0, PARKED_SHOWN), rest = top.parked.slice(PARKED_SHOWN);
    if (rest.length) {
      const more = make("details", "w21-parked-more");
      more.append(make("summary", "", `${rest.length} more`), names(rest));
      part("parked", "Parked", names(shown), more);
    } else part("parked", "Parked", names(shown));
  }
  return box;
}

function answerCards(m, go, now) {
  const { work } = m, words = nowWords(m, now), answers = make("div", "w21-answers");
  const oldList = () => (hasList(work, "ledger") && (work.failed?.ledger || now - Date.parse(work.lists.ledger) > OLD.ledger) ?[writtenLine(work, "ledger", now)] : []);
  const answer = (id, title, text, ...more) => {
    const s = make("section");
    s.dataset.answer = id;
    s.append(make("h2", "", title), make("p", "", text), ...more);
    answers.append(s);
  };
  answer("now", "What is going on now", words.now, ...oldList());
  answer("you", "What needs you", words.you, ...(hasList(work, "needs") ? [writtenLine(work, "needs", now)] : []), ...(m.asks.length ? [openList(go)] : []));
  answer("stuck", "What is stuck or dropped", words.stuck, ...oldList());
  return answers;
}

export function nowView(m, ui, go, now = Date.now()) {
  const { work } = m, el = make("div", "w21-now");
  el.append(m.top ? topBlock(m, go, now) : answerCards(m, go, now), ...(m.alerts ? [alertBlock(m.alerts, ui, go, now)] : []), ...listBlocks(m, ui, go, now));
  const mergedRows = work.merged.map((p) => {
    const li = make("li"), text = make("div");
    text.append(make("b", "", plainTitle(p.title)));
    li.append(text, link(m.prBase && `${m.prBase}/pull/${p.number}`, `#${p.number}`));
    return li;
  });
  el.append(block({ id: "merged", title: "Merged today", count: work.merged.length || readToday(m, now) ? work.merged.length : null, lead: work.merged.length || !canRead(m) ? "" : readToday(m, now) ? "Nothing yet." : "Not known: the list was last read before today.", written: [writtenLine({ lists: { merged: m.sources.git.at } }, "merged", now)], rows: mergedRows, all: ui.all, go }));
  return el;
}
